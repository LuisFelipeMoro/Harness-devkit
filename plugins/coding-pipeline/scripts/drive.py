#!/usr/bin/env python3
"""Drive /code, /validate-code and /review-code for one approved plan, one fresh session each.

The manual flow asks a human to start every skill and to read every verdict. The driver does
the same three steps as separate `claude -p` sessions (ADR-2: validators never inherit the
coder's transcript, so implementer != validator holds), and stops on every rule a human would
stop on. Its state lives in docs/plans/{slug}/run-state.json, written after every stage, so a
stopped run can be resumed from a named stage without redoing committed work.

Refusals happen before any stage is dispatched: plan Status is not `approved`; the slug (the
plan's parent directory name) does not match ^[a-z0-9-]+$; HEAD is detached; the branch is main
or master; `git status` lists a path outside docs/ (tracked or untracked), because those would be
committed as the code stage; --resume-from names no schema-valid run-state.json; another drive.py
run holds the plan's run-state.lock. A refusal never reaches the runner, so no `claude` call is made
and no state is written. Under the lock, interrupted run-state.json.*.tmp files are swept.

Stages advance only on green: after code, a non-empty change outside docs/ that commits on the
feature branch (only paths outside docs/ are staged, ADR-5 / G5); after validate, the last
VERDICT_LINE reads `PRODUCTION READY`; after review, the last REVIEW_SCORE ends in `pass`; after
security, the last SECURITY_VERDICT is exactly `APPROVED` and the stage left HEAD and the worktree
(outside docs/) as it found them. Any other outcome stops the run with `stop_reason` recorded. A
usage limit stops it and is never retried (SEC-4). A full run ends at `awaiting_push` after the
security stage (exit 0) and pushes nothing. Only `--resume-from pr --confirm-push` pushes the branch
and opens a draft PR, and only for the HEAD the security stage approved (ADR-4, SEC-2).

Usage: drive.py --plan <docs/plans/{slug}/plan.md> [--model sonnet] [--mode sequential]
                [--budget-usd 8] [--resume-from code|validate|review|security|pr] [--confirm-push]
Exit 0 — the run reached awaiting_push, or the pr stage finished.
Exit 1 — stopped by a rule (the reason is printed and recorded in run-state.json).
Exit 2 — refused before any stage ran: a precondition failed, or the arguments were malformed.
"""
from __future__ import annotations

import contextlib
import errno
import fcntl
import fnmatch
import json
import math
import os
import re
import shutil
import subprocess
import sys
import tempfile
import unicodedata
from collections.abc import Callable
from dataclasses import dataclass
from datetime import datetime, timezone

from headless import (
    CLIS,
    DEFAULT_BUDGET_USD,  # the per-stage cap: headless owns it, bench reads the same value
    DEFAULT_TIMEOUT_S,
    Runner,
    RunState,
    StageResult,
    last_sentinel,
    load_runs,
    result_text,
    run_stage,
    write_state,
)

SLUG_RE = re.compile(r"[a-z0-9-]+")  # fullmatch of this is ^[a-z0-9-]+$ with no trailing newline
MODEL_RE = re.compile(r"[a-z0-9][a-z0-9.-]{0,39}")
MODES = ("inline", "single", "sequential", "parallel")
MODEL_STAGES = ("code", "validate", "review", "security")  # each one a fresh claude session
STAGES = MODEL_STAGES + ("pr",)  # pr runs no model: it pushes and opens the draft PR (ADR-4)
MAINLINES = ("main", "master")
FLAGS = ("--plan", "--model", "--mode", "--budget-usd", "--resume-from", "--confirm-push", "--harness")
BOOL_FLAGS = ("--confirm-push",)  # takes no value
DEFAULT_MODEL = "sonnet"
DEFAULT_MODE = "sequential"
DEFAULT_HARNESS = "claude"  # the --harness key; a key of headless.CLIS
HARNESSES_DIR = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "harnesses")  # <key>/harness.json
USAGE = (
    "usage: drive.py --plan <docs/plans/{slug}/plan.md> [--model sonnet] [--mode sequential] "
    "[--budget-usd 8] [--resume-from code|validate|review|security|pr] [--confirm-push] "
    "[--harness claude|opencode|codex|deepseek]"
)
PR_TITLE_MAX = 72  # SEC-2: the PR title, from the plan heading, is capped at this many characters
PR_BODY = "pr-body.md"  # the ship receipt, written into the plan directory before gh pr create
PLAN_HEADING = "# Plan — "  # the title prefix the plan heading carries; the rest becomes the PR title
GH_NO_PR = "no pull requests found"  # gh pr view's stderr when the branch has no PR
RECEIPT_LINE_MAX = 120  # a verdict line longer than this is not copied into the PR body
# G1: the only tools a stage is granted. No WebFetch, no WebSearch; destructive-guard.sh stays active.
ALLOWED_TOOLS = "Bash,Agent,Glob,Grep,Skill,Read(~/.claude/**)"
STAGE_COMMAND = {
    "code": "/code",
    "validate": "/validate-code",
    "review": "/review-code",
    "security": "/security-audit",
}
# C4 answers keys, in table order. run_mode is the only key the driver varies.
ANSWERS_TEMPLATE = (
    "plan_not_approved=stop; uncommitted=stop; run_mode={mode}; fix_rounds_exhausted=stop; "
    "validate_low_score=stop; review_post=no; review_language=English; review_style=short; "
    "review_low_score=stop"
)
NEEDS_USER_RULE = (
    "A question with no key in Answers: print NEEDS_USER: <question> as the plain last line and stop. Never guess."
)
SECURITY_VERDICT_RULE = (
    "Print SECURITY_VERDICT: <APPROVED | APPROVED WITH CONDITIONS | BLOCKED> as the plain last line of your reply."
)
VERDICT_RE = re.compile(r"VERDICT_LINE: (PRODUCTION READY|READY WITH CONDITIONS|NOT READY) (\d+(?:\.\d+)?)(?:/10)?")
STOP_REASON_MAX = 300  # ≤ 300 chars, per AC11
COMMIT_TAIL_MAX = 240  # hook output kept in a rejected-commit stop reason, tail only
# Basenames the code stage never commits (AC11b, SEC-5): a credential written through Bash bypasses
# secret-write-guard, which sees only Write and Edit, so the commit is the last place to stop it.
DENY_LIST = (".env", ".env.*", ".envrc", "*.pem", "*.key", "id_rsa*", "*.p12")
# AC15 (SEC-3): exact basenames exempt from DENY_LIST — templates hold placeholders, not secrets.
ENV_TEMPLATES = (".env.example", ".env.sample", ".env.template")
RUN_LOCK = "run-state.lock"  # per plan; held by one drive.py run at a time (AC18)
STALE_TMP = "run-state.json.*.tmp"  # interrupted write_state temp files (AC18, SEC-5)

# git(args, cwd) -> (returncode, stdout, stderr). Tests inject a fake; the default runs real git.
GitFn = Callable[[list[str], str], tuple[int, str, str]]
# gh(args, cwd) -> (returncode, stdout, stderr). Same shape as GitFn; the default runs the gh CLI.
GhFn = Callable[[list[str], str], tuple[int, str, str]]


class Refused(Exception):
    """A precondition failed. Reported as `drive: REFUSED — <reason>`, exit 2, nothing dispatched."""


class UsageError(Exception):
    """The arguments do not parse. Reported with the usage line, exit 2."""


_TIER_VALUE = re.compile(r"[A-Za-z0-9._/:][A-Za-z0-9._/:-]*")  # one argv token that cannot read as a flag


def _cli_model(harness: str, alias: str) -> str:
    """The --model value the harness's CLI receives: the alias through its harness.json model_tiers (AC2).

    claude takes the alias as written. An empty model_tiers (DeepSeek) passes nothing, since its CLI takes no
    model. A malformed harness.json, a non-model tier value, or an alias the non-empty map lacks is a
    UsageError, raised before any stage runs.
    """
    if harness == DEFAULT_HARNESS:
        return alias
    path = os.path.join(HARNESSES_DIR, harness, "harness.json")
    try:
        with open(path, encoding="utf-8") as fh:
            doc = json.load(fh)
    except (OSError, ValueError) as exc:
        raise UsageError(f"cannot read {path} (model_tiers): {exc}") from exc
    tiers = doc.get("model_tiers") if isinstance(doc, dict) else None
    if not isinstance(tiers, dict):
        raise UsageError(f"{path}: model_tiers must be a JSON object")
    if not tiers:
        return ""
    for key, value in tiers.items():
        if not isinstance(value, str) or not _TIER_VALUE.fullmatch(value):
            raise UsageError(f"{path}: model_tiers[{key!r}] must be one bare model name, got {value!r}")
    if alias not in tiers:
        known = ", ".join(sorted(tiers))
        raise UsageError(f"--model {alias!r} is not a tier of harness {harness!r}; known aliases: {known}")
    return tiers[alias]


@dataclass(frozen=True)
class Options:
    plan: str  # absolute path to plan.md
    model: str  # the --model alias as given
    cli_model: str  # what the harness's CLI receives: the alias through model_tiers (see _cli_model)
    mode: str
    budget_usd: float
    resume_from: str | None
    confirm_push: bool  # --confirm-push: the human's go-ahead for the pr stage (ADR-4)
    harness: str  # --harness: a key of headless.CLIS; the stages run through that CLI


@dataclass(frozen=True)
class Context:
    root: str  # git work-tree top level
    branch: str
    base: str  # HEAD commit the run starts from
    slug: str
    plan_dir: str


def parse_args(argv: list[str]) -> Options:
    """Hand-parsed argv, as estimate-run.py does: every value is checked before use."""
    values: dict[str, str] = {}
    confirm = False
    it = iter(argv)
    for arg in it:
        if arg not in FLAGS:
            raise UsageError(f"unknown argument {arg!r}")
        if arg in BOOL_FLAGS:
            confirm = True
            continue
        value = next(it, None)
        if value is None:
            raise UsageError(f"{arg} needs a value")
        values[arg] = value
    if "--plan" not in values:
        raise UsageError("--plan is required")
    model = values.get("--model", DEFAULT_MODEL)
    if MODEL_RE.fullmatch(model) is None:
        raise UsageError(f"--model {model!r} is not a model alias")
    mode = values.get("--mode", DEFAULT_MODE)
    if mode not in MODES:
        raise UsageError(f"--mode must be one of {', '.join(MODES)}")
    budget = _budget(values.get("--budget-usd"))
    harness = values.get("--harness", DEFAULT_HARNESS)
    if harness not in CLIS:  # a typo must not fall back to claude and spend a budget on it
        raise UsageError(f"--harness {harness!r} is not one of {', '.join(CLIS)}")
    cli_model = _cli_model(harness, model)
    resume = values.get("--resume-from")
    if resume is not None and resume not in STAGES:
        raise UsageError(f"--resume-from must be one of {', '.join(STAGES)}")
    # The push is the human's decision (ADR-4): only the pr resume can carry the confirmation.
    if confirm and resume != "pr":
        raise UsageError("--confirm-push needs --resume-from pr: the push is confirmed only after the security stage")
    if resume == "pr" and not confirm:
        raise UsageError("--resume-from pr needs --confirm-push: nothing is pushed without the human's confirmation")
    return Options(
        plan=os.path.abspath(values["--plan"]),
        model=model,
        cli_model=cli_model,
        mode=mode,
        budget_usd=budget,
        resume_from=resume,
        confirm_push=confirm,
        harness=harness,
    )


def _budget(raw: str | None) -> float:
    if raw is None:
        return DEFAULT_BUDGET_USD
    try:
        value = float(raw)
    except ValueError:
        raise UsageError(f"--budget-usd {raw!r} is not a number") from None
    if not math.isfinite(value) or value <= 0:
        raise UsageError("--budget-usd must be a positive number")
    return value


def _run(argv: list[str], cwd: str, timeout_s: int) -> tuple[int, str, str]:
    """Run argv in cwd. A program that cannot start is returncode -1, which every caller stops on."""
    try:
        proc = subprocess.run(
            argv,
            cwd=cwd,
            capture_output=True,
            text=True,
            encoding="utf-8",
            errors="replace",
            stdin=subprocess.DEVNULL,
            timeout=timeout_s,
            check=False,
        )
    except (OSError, subprocess.TimeoutExpired):
        return -1, "", ""
    return proc.returncode, proc.stdout, proc.stderr


def _git(args: list[str], cwd: str) -> tuple[int, str, str]:
    """Run git in cwd. A git that cannot start is returncode -1, which every caller refuses on."""
    return _run(["git", *args], cwd, 60)


def _gh(args: list[str], cwd: str) -> tuple[int, str, str]:
    """Run the gh CLI in cwd. Argument lists only, never a shell (SEC-2)."""
    return _run(["gh", *args], cwd, 120)


def _plan_status(text: str) -> str | None:
    """The first `Status:` value in the plan header, or None when the plan has none."""
    match = re.search(r"^Status:[ \t]*(\S+)", text, re.MULTILINE)
    return match.group(1) if match else None


def _foreign_paths(porcelain_z: str) -> list[str]:
    """Paths `git status --porcelain -z` lists that are not under docs/.

    With -z, a rename or copy entry is followed by its source path as a separate field; both
    sides are checked, so a file moved out of docs/ still counts as a foreign change.
    """
    fields = porcelain_z.split("\0")
    paths: list[str] = []
    i = 0
    while i < len(fields):
        entry = fields[i]
        i += 1
        if len(entry) < 4:
            continue
        code, path = entry[:2], entry[3:]
        paths.append(path)
        if ("R" in code or "C" in code) and i < len(fields):
            paths.append(fields[i])
            i += 1
    return [p for p in paths if not p.startswith("docs/")]


def check_preconditions(opts: Options, git: GitFn) -> Context:
    """Every AC10 refusal, in order. Returns the context when all of them pass."""
    try:
        with open(opts.plan, encoding="utf-8", errors="replace") as fh:
            text = fh.read()
    except OSError as exc:
        raise Refused(f"cannot read plan {opts.plan}: {type(exc).__name__}") from None

    status = _plan_status(text)
    if status != "approved":
        raise Refused(f"plan Status is {status!r}, not 'approved'")

    plan_dir = os.path.dirname(opts.plan)
    slug = os.path.basename(plan_dir)
    if not SLUG_RE.fullmatch(slug):
        raise Refused(f"plan slug {slug!r} does not match ^[a-z0-9-]+$")

    rc, root, _err = git(["rev-parse", "--show-toplevel"], plan_dir)
    if rc != 0 or not root.strip():
        raise Refused("cannot read git state: the plan is not inside a git work tree")
    root = root.strip()

    rc, branch, _err = git(["rev-parse", "--abbrev-ref", "HEAD"], plan_dir)
    if rc != 0 or not branch.strip():
        raise Refused("cannot read the current branch")
    branch = branch.strip()
    if branch == "HEAD":
        raise Refused("HEAD is detached; check out a feature branch first, the code stage commits on it")
    if branch in MAINLINES:
        raise Refused(f"branch {branch!r} is a mainline; drive runs on a feature branch")

    rc, base, _err = git(["rev-parse", "HEAD"], plan_dir)
    if rc != 0 or not base.strip():
        raise Refused("cannot read the HEAD commit")

    rc, porcelain, _err = git(["status", "--porcelain", "-z", "--untracked-files=all"], root)
    if rc != 0:
        raise Refused("cannot read git status")
    foreign = _foreign_paths(porcelain)
    if foreign:
        shown = ", ".join(foreign[:3]) + (" …" if len(foreign) > 3 else "")
        raise Refused(f"uncommitted paths outside docs/: {shown}")

    return Context(root=root, branch=branch, base=base.strip(), slug=slug, plan_dir=plan_dir)


def load_prior(opts: Options, ctx: Context, git: GitFn) -> RunState | None:
    """The recorded run for this slug, read through headless.load_runs (the one run-state parser).

    A missing or schema-invalid file yields None; load_runs reports an invalid one on stderr.
    A resume past the code stage is refused unless the code stage ran and committed (AC12b):
    validating an empty diff must not reach /pr.
    """
    state_path = os.path.join(ctx.plan_dir, "run-state.json")
    prior = next((run for run in load_runs(ctx.root) if run.slug == ctx.slug), None)
    if opts.resume_from is not None and prior is None:
        if not os.path.exists(state_path):
            raise Refused(f"--resume-from {opts.resume_from}: no run-state.json at {state_path}; nothing to resume from")
        raise Refused(f"--resume-from {opts.resume_from}: run-state.json at {state_path} is not a schema-valid record")
    if opts.resume_from in ("validate", "review", "security", "pr") and prior is not None:
        _check_resume_record(opts.resume_from, prior, ctx, git)
    return prior


def _check_resume_record(stage: str, prior: RunState, ctx: Context, git: GitFn) -> None:
    """Refuse a resume whose recorded run shows the code stage did not run and commit, or no validate."""
    recorded = {run.stage for run in prior.stages}
    if "code" not in recorded:
        raise Refused(f"--resume-from {stage}: the recorded run has no code stage record; the code stage never ran")
    code_status = [run.status for run in prior.stages if run.stage == "code"][-1]
    if code_status != "ok":
        raise Refused(f"--resume-from {stage}: the recorded code stage ended {code_status}; rerun from code")
    rc, head, _err = git(["rev-parse", "HEAD"], ctx.root)
    if rc != 0 or not head.strip():
        raise Refused("cannot read the HEAD commit")
    if head.strip() == prior.base:
        raise Refused(f"--resume-from {stage}: HEAD is still the recorded base; the code stage committed nothing")
    ancestry, _out, _err = git(["merge-base", "--is-ancestor", prior.base, "HEAD"], ctx.root)
    if ancestry == 1:
        raise Refused(f"--resume-from {stage}: HEAD does not descend from the recorded base {prior.base}; the branch was rewritten")
    if ancestry != 0:
        raise Refused("cannot check ancestry of the recorded base")
    if stage in ("review", "security", "pr") and "validate" not in recorded:
        raise Refused(f"--resume-from {stage}: the recorded run has no validate stage record; {stage} would skip validation")
    if stage in ("security", "pr"):
        _check_review_passed(stage, prior)
    if stage == "pr":
        _check_pr_resume(prior, ctx, git)


def _last_record(stages: list[StageResult], name: str) -> StageResult | None:
    """The most recent record of stage `name`, or None when the run has none."""
    return next((run for run in reversed(stages) if run.stage == name), None)


def _check_pr_resume(prior: RunState, ctx: Context, git: GitFn) -> None:
    """Refuse a pr resume unless the recorded security stage approved exactly the HEAD about to be pushed (AC12, SEC-2).

    The last record must be the security stage of an awaiting_push run, or a pr record: a pr stage that
    stopped (no gh, a rejected push) is resumed the same way once fixed. The branch must be the recorded one.
    """
    if not prior.stages:
        raise Refused("--resume-from pr: the recorded run has no stage records")
    last = prior.stages[-1]
    if last.stage == "security" and prior.status != "awaiting_push":
        raise Refused(f"--resume-from pr: the recorded run is {prior.status}, not awaiting_push; rerun from security")
    if last.stage not in ("security", "pr"):
        raise Refused(f"--resume-from pr: the last recorded stage is {last.stage}; the security stage must finish first")
    security = _last_record(prior.stages, "security")
    if security is None:
        raise Refused("--resume-from pr: the recorded run has no security stage record; the security stage never ran")
    if security.status != "ok":
        raise Refused(f"--resume-from pr: the recorded security stage ended {security.status}; rerun from security")
    reason = _security_verdict(security.sentinel or "")
    if reason is not None:
        raise Refused(f"--resume-from pr: the recorded security stage did not approve ({reason})")
    rc, head, _err = git(["rev-parse", "HEAD"], ctx.root)
    current = head.strip()
    if rc != 0 or not current:
        raise Refused("cannot read the HEAD commit")
    if security.head != current:
        audited = security.head[:12] or "no recorded commit"
        raise Refused(
            f"--resume-from pr: head mismatch — the security stage audited {audited}, HEAD is {current[:12]}; "
            "rerun from security"
        )
    if prior.branch != ctx.branch:
        raise Refused(f"--resume-from pr: the run was recorded on {prior.branch}, HEAD is on {ctx.branch}")


def _check_review_passed(stage: str, prior: RunState) -> None:
    """Refuse a security resume unless the recorded review stage ended ok with a passing REVIEW_SCORE (AC11)."""
    reviews = [run for run in prior.stages if run.stage == "review"]
    if not reviews:
        raise Refused(f"--resume-from {stage}: the recorded run has no review stage record; {stage} would skip review")
    review = reviews[-1]
    if review.status != "ok":
        raise Refused(f"--resume-from {stage}: the recorded review stage ended {review.status}; rerun from review")
    reason = _review_score(review.sentinel or "")
    if reason is not None:
        raise Refused(f"--resume-from {stage}: the recorded review did not pass ({reason})")


def build_prompt(stage: str, opts: Options, ctx: Context, base: str) -> str:
    """The stage's skill command, the Answers line (C4 keys) and the NEEDS_USER rule.

    `base` is the commit the run started from: the security stage audits `base..HEAD`.
    """
    if stage == "review":
        command = f"{STAGE_COMMAND[stage]} {ctx.branch} --spec {opts.plan}"
    elif stage == "security":
        command = f"{STAGE_COMMAND[stage]} {base}..HEAD"
    else:
        command = f"{STAGE_COMMAND[stage]} {opts.plan}"
    answers = ANSWERS_TEMPLATE.format(mode=opts.mode)
    prompt = f"{command}\nAnswers: {answers}\n{NEEDS_USER_RULE}"
    if stage == "security":
        prompt += f"\n{SECURITY_VERDICT_RULE}"
    return prompt


def _tail(text: str) -> str:
    """One line, the last COMMIT_TAIL_MAX characters: hook output for a stop reason."""
    return " ".join(text.split())[-COMMIT_TAIL_MAX:]


def _after(sentinel: str, name: str) -> str:
    """The text after `<name>:` in a bare sentinel line."""
    return sentinel[len(name) + 1 :].strip()


def _denied(path: str) -> bool:
    """True when the path's basename matches DENY_LIST, except the exact ENV_TEMPLATES names."""
    name = os.path.basename(path)
    if name in ENV_TEMPLATES:
        return False
    return any(fnmatch.fnmatchcase(name, pattern) for pattern in DENY_LIST)


def _code_stage(ctx: Context, git: GitFn) -> str | None:
    """Commit the code stage's change outside docs/. None when committed; else the stop reason."""
    rc, porcelain, _err = git(["status", "--porcelain", "-z", "--untracked-files=all"], ctx.root)
    if rc != 0:
        return "cannot read git status after the code stage"
    if not _foreign_paths(porcelain):
        return "code stage changed nothing"
    rc, _out, err = git(["add", "-A", "--", ".", ":(exclude)docs/**"], ctx.root)
    if rc != 0:
        return f"git add failed: {_tail(err)}"
    rc, staged, err = git(["diff", "--cached", "--name-only", "-z"], ctx.root)
    if rc != 0:
        return f"cannot list staged paths: {_tail(err)}"
    for path in filter(None, staged.split("\0")):
        if _denied(path):
            rc, _out, err = git(["reset", "-q"], ctx.root)
            if rc != 0:
                return f"staged file matches deny list: {path}; git reset failed: {_tail(err)}"
            return f"staged file matches deny list: {path}"
    rc, out, err = git(["commit", "-m", f"feat({ctx.slug}): /code stage (drive.py)"], ctx.root)
    if rc != 0:
        return "commit rejected: " + _tail(out + err)
    return None


def _validate_verdict(text: str) -> str | None:
    """None when the last VERDICT_LINE reads PRODUCTION READY; else the stop reason."""
    line = last_sentinel(text, "VERDICT_LINE")
    if line is None:
        return "no VERDICT_LINE"
    match = VERDICT_RE.fullmatch(line)
    if match is None:
        return "unreadable VERDICT_LINE"
    verdict, score = match.group(1), match.group(2)
    if verdict != "PRODUCTION READY":
        return f"validate verdict {verdict} {score}"
    return None


def _review_score(text: str) -> str | None:
    """None when the last REVIEW_SCORE ends in pass; else the stop reason."""
    line = last_sentinel(text, "REVIEW_SCORE")
    if line is None:
        return "no REVIEW_SCORE"
    fields = line.split()
    verdict = fields[-1] if fields else ""
    if verdict == "pass":
        return None
    if verdict == "block":
        return f"review block: {line}"
    return "unreadable REVIEW_SCORE"


def _security_verdict(text: str) -> str | None:
    """None when the last SECURITY_VERDICT is exactly APPROVED; else the stop reason. No prefix match (AC11)."""
    line = last_sentinel(text, "SECURITY_VERDICT")
    if line is None:
        return "no SECURITY_VERDICT"
    verdict = _after(line, "SECURITY_VERDICT")
    if verdict != "APPROVED":
        return f"security verdict {verdict or '(empty)'}"
    return None


def _security_tree(pre_head: str, ctx: Context, git: GitFn) -> str | None:
    """None when the security stage left HEAD and the worktree outside docs/ as it found them (AC11, SEC-3)."""
    rc, head, _err = git(["rev-parse", "HEAD"], ctx.root)
    if rc != 0 or not head.strip():
        return "cannot read HEAD after the security stage"
    rc, porcelain, _err = git(["status", "--porcelain", "-z", "--untracked-files=all"], ctx.root)
    if rc != 0:
        return "cannot read git status after the security stage"
    if head.strip() != pre_head or _foreign_paths(porcelain):
        return "security stage modified the tree"
    return None


def _head(root: str, git: GitFn) -> str | None:
    """The HEAD sha, or None when git could not say. The caller stops on None: nothing unmeasured passes."""
    rc, out, _err = git(["rev-parse", "HEAD"], root)
    sha = out.strip()
    return sha if rc == 0 and sha else None


def _advance(stage: str, result: StageResult, text: str, ctx: Context, git: GitFn, pre_head: str) -> str | None:
    """None when the stage advanced; else the rule that stopped the run. `pre_head` is HEAD before the security stage."""
    if result.status == "limit":
        return "usage limit: stopped, not retried"
    if result.status == "needs_user":
        question = last_sentinel(text, "NEEDS_USER")
        return f"needs user: {_after(question, 'NEEDS_USER') if question else 'question unreadable'}"
    if result.status == "budget":
        return f"per-stage budget exhausted (--budget-usd): {stage}"
    if result.status == "error":
        return f"stage error: {result.reason or result.subtype or f'exit {result.exit_code}'}"
    if stage == "code":
        return _code_stage(ctx, git)
    if stage == "validate":
        return _validate_verdict(text)
    if stage == "review":
        return _review_score(text)
    return _security_tree(pre_head, ctx, git) or _security_verdict(text)


def _stop(state: RunState, state_path: str, reason: str) -> int:
    """Record the stop (≤ 300 chars) in run-state.json, print it, and return exit 1."""
    state.status = "stopped"
    state.stop_reason = reason[:STOP_REASON_MAX]
    write_state(state_path, state)
    print(f"drive: STOPPED — {state.stop_reason}", file=sys.stderr)
    return 1


def run_stages(
    opts: Options, ctx: Context, prior: RunState | None, runner: Runner | None, git: GitFn, gh: GhFn
) -> int:
    """The stage loop: code -> validate -> review -> security, each a fresh session, stopping on any rule.

    --resume-from keeps the recorded results of the stages before the named one and reruns from it.
    run-state.json is written after every stage. A full run ends at awaiting_push: nothing is pushed.
    `--confirm-push` (a pr resume only) runs the pr stage, which pushes and opens the draft PR.
    """
    cli = CLIS[opts.harness]
    if cli.key != "claude":  # only the Claude CLI takes --max-budget-usd; say so instead of implying a cap
        print(f"drive: budget not enforced on {cli.key}", file=sys.stderr)
    start = STAGES.index(opts.resume_from) if opts.resume_from else 0
    # A pr resume keeps every record, so the earlier pr outcome stays in the history; other resumes drop the stages they rerun.
    keep = STAGES if opts.resume_from == "pr" else STAGES[:start]
    kept = [s for s in prior.stages if s.stage in keep] if prior is not None else []
    base = prior.base if (prior is not None and start > 0) else ctx.base
    state = RunState(
        plan=opts.plan,
        slug=ctx.slug,
        branch=ctx.branch,
        base=base,
        mode=opts.mode,
        stages=kept,
        status="running",
        stop_reason=None,
    )
    state_path = os.path.join(ctx.plan_dir, "run-state.json")
    tmp_dir = tempfile.mkdtemp(prefix=f"drive-{ctx.slug}-")
    try:
        for stage in MODEL_STAGES[start:]:  # empty for a pr resume: the pr stage runs no model
            seen: list[str] = []
            pre_head = ""
            if stage == "security":
                pre = _head(ctx.root, git)
                if pre is None:
                    return _stop(state, state_path, "cannot read HEAD before the security stage")
                pre_head = pre
            result = run_stage(
                stage,
                build_prompt(stage, opts, ctx, base),
                opts.cli_model,
                ctx.root,
                budget_usd=opts.budget_usd,
                tmp_dir=tmp_dir,
                allowed_tools=ALLOWED_TOOLS,
                timeout_s=DEFAULT_TIMEOUT_S,
                runner=runner,  # None: run_stage's default runner, the one prod path
                on_stdout=seen.append,
                cli=cli,
            )
            state.stages.append(result)
            write_state(state_path, state)
            reason = _advance(stage, result, result_text(seen[0] if seen else "", cli), ctx, git, pre_head)
            # HEAD once the stage finished: the code stage's commit is included, and the security
            # stage's head is the one an --resume-from pr would have to match (AC11, AC12).
            head = _head(ctx.root, git)
            if head is None and reason is None:
                reason = f"cannot read HEAD after the {stage} stage"
            result.head = head or ""
            write_state(state_path, state)
            if reason is not None:
                return _stop(state, state_path, reason)
        if opts.confirm_push:
            return _pr_stage(opts, ctx, state, state_path, git, gh)
        state.status = "awaiting_push"
        state.stop_reason = None
        write_state(state_path, state)
        print(
            "drive: awaiting_push — code, validate, review and security advanced; nothing pushed, no PR opened. "
            f"To push and open the draft PR: drive.py --plan {opts.plan} --resume-from pr --confirm-push"
        )
        return 0
    finally:
        shutil.rmtree(tmp_dir, ignore_errors=True)


def _timestamp() -> str:
    return datetime.now(timezone.utc).isoformat(timespec="seconds")


def _pr_record(status: str, head: str, reason: str) -> StageResult:
    """The pr stage's record. No model ran, so cost and tokens are zero; `head` is the sha the stage handled."""
    return StageResult(
        stage="pr",
        status=status,
        exit_code=0 if status == "ok" else -1,
        subtype="",
        reason=reason[:STOP_REASON_MAX],
        model="",
        cost_usd=0.0,
        input_tokens=0,
        output_tokens=0,
        cache_read=0,
        cache_creation=0,
        turns=0,
        session_id="",
        sentinel=None,
        wall_s=0,
        finished_at=_timestamp(),
        head=head,
    )


def _pr_stop(state: RunState, state_path: str, head: str, reason: str) -> int:
    """Record a failed pr stage with its reason, then stop the run (exit 1)."""
    state.stages.append(_pr_record("error", head, reason))
    return _stop(state, state_path, reason)


def _pr_done(state: RunState, state_path: str, head: str) -> int:
    """Record the pr stage as ok and close the run as done (exit 0)."""
    state.stages.append(_pr_record("ok", head, ""))
    state.status = "done"
    state.stop_reason = None
    write_state(state_path, state)
    return 0


def _control(ch: str) -> bool:
    """True for control, format, surrogate, private-use and unassigned characters, and line/paragraph separators."""
    category = unicodedata.category(ch)
    return category[0] == "C" or category in ("Zl", "Zp")


def pr_title(slug: str, plan_text: str) -> str:
    """`feat(<slug>): <plan heading>`, control characters removed, at most PR_TITLE_MAX characters (SEC-2).

    The plan heading is untrusted text bound for a remote. The sanitiser runs on the whole title, so the
    cap counts the characters the PR shows.
    """
    heading = next(
        (line[len(PLAN_HEADING):].strip() for line in plan_text.splitlines() if line.startswith(PLAN_HEADING)), ""
    )
    raw = f"feat({slug}): {heading}" if heading else f"feat({slug})"
    kept = "".join(ch for ch in raw if not _control(ch))
    return " ".join(kept.split())[:PR_TITLE_MAX].rstrip()


def receipt_text(head: str, verdicts: list[str], plan_rel: str) -> str:
    """The PR body: the audited sha, the three verdict lines and the plan path, nothing else (SEC-2)."""
    lines = ["Ship receipt (drive.py)", f"HEAD: {head}", *verdicts, f"Plan: {plan_rel}"]
    return "\n".join(lines) + "\n"


def _write_text(path: str, text: str) -> None:
    """Write through a temp file and os.replace, so a symlink at `path` is replaced, never followed (SEC-5)."""
    tmp = f"{path}.{os.getpid()}.tmp"
    try:
        with open(tmp, "w", encoding="utf-8") as fh:
            fh.write(text)
        os.replace(tmp, path)
    except BaseException:
        with contextlib.suppress(FileNotFoundError):
            os.unlink(tmp)
        raise


def _verdict_lines(state: RunState) -> list[str] | None:
    """The recorded VERDICT_LINE, REVIEW_SCORE and SECURITY_VERDICT lines, or None when any is unreadable."""
    lines: list[str] = []
    for stage, name in (("validate", "VERDICT_LINE"), ("review", "REVIEW_SCORE"), ("security", "SECURITY_VERDICT")):
        record = _last_record(state.stages, stage)
        line = record.sentinel if record is not None and record.sentinel else ""
        if not line.startswith(f"{name}:") or len(line) > RECEIPT_LINE_MAX or not line.isprintable() or not line.isascii():
            return None
        lines.append(line)
    return lines


@dataclass(frozen=True)
class _PrInputs:
    """What the pr stage checks before it pushes: the audited sha, the receipt verdicts and the PR title."""

    audited_sha: str
    verdicts: list[str]
    title: str


def _pr_preflight(opts: Options, ctx: Context, state: RunState, state_path: str, head: str) -> _PrInputs | int:
    """The checks before any push. Returns the inputs, or the exit code of the stop it recorded.

    Order: gh must be on PATH first, so a push never happens with no way to open its PR; the HEAD must be
    the one the security stage approved; the receipt's verdict lines and the plan title must be readable.
    """
    if shutil.which("gh") is None:
        return _pr_stop(state, state_path, head, "gh CLI not found on PATH; install gh, then rerun with --resume-from pr --confirm-push")
    audited = _last_record(state.stages, "security")
    if audited is None or audited.head != head:
        return _pr_stop(state, state_path, head, "HEAD moved since the security stage; rerun from security")
    verdicts = _verdict_lines(state)
    if verdicts is None:
        return _pr_stop(state, state_path, head, "cannot read the recorded verdict lines for the receipt")
    try:
        with open(opts.plan, encoding="utf-8", errors="replace") as fh:
            plan_text = fh.read()
    except OSError as exc:
        return _pr_stop(state, state_path, head, f"cannot read the plan for the PR title: {type(exc).__name__}")
    return _PrInputs(audited_sha=audited.head, verdicts=verdicts, title=pr_title(ctx.slug, plan_text))


def _push_audited(ctx: Context, state: RunState, state_path: str, git: GitFn, head: str, audited_sha: str) -> int | None:
    """Push the audited commit and set the upstream. None on success; the stop's exit code when the push fails.

    The audited sha, not the branch name: a commit that lands after the HEAD check above must not reach the remote.
    """
    rc, out, err = git(["push", "origin", f"{audited_sha}:refs/heads/{ctx.branch}"], ctx.root)
    if rc != 0:
        return _pr_stop(state, state_path, head, f"git push failed: {_tail(err or out) or 'no output'}")
    rc, out, err = git(["branch", "--set-upstream-to", f"origin/{ctx.branch}"], ctx.root)
    if rc != 0:
        print(f"drive: warning: could not set upstream for {ctx.branch}: {_tail(err or out) or 'no output'}", file=sys.stderr)
    return None


def _open_pr(opts: Options, ctx: Context, state: RunState, state_path: str, gh: GhFn, head: str, inputs: _PrInputs) -> int:
    """Report the PR already open for the branch, or create a draft with the receipt as its body (only when none exists)."""
    rc, url_out, err = gh(["pr", "view", ctx.branch, "--json", "url", "-q", ".url"], ctx.root)
    url = url_out.strip()
    if rc == 0:
        if not url:
            return _pr_stop(state, state_path, head, "gh pr view returned no URL")
        print(f"drive: PR already open for {ctx.branch}: {url}")
        return _pr_done(state, state_path, head)
    if GH_NO_PR not in err:
        return _pr_stop(state, state_path, head, f"gh pr view failed: {_tail(err) or 'no output'}")

    plan_rel = os.path.relpath(os.path.realpath(opts.plan), ctx.root)
    body_path = os.path.join(ctx.plan_dir, PR_BODY)
    try:
        _write_text(body_path, receipt_text(head, inputs.verdicts, plan_rel))
    except OSError as exc:
        return _pr_stop(state, state_path, head, f"cannot write the receipt: {exc.strerror or type(exc).__name__}")
    rc, created_out, err = gh(
        ["pr", "create", "--draft", "--head", ctx.branch, "--title", inputs.title, "--body-file", body_path], ctx.root
    )
    created_lines = created_out.strip().splitlines()
    created = created_lines[-1].strip() if created_lines else ""
    if rc != 0 or not created:
        return _pr_stop(state, state_path, head, f"gh pr create failed: {_tail(err or created_out) or 'no output'}")
    print(f"drive: draft PR opened for {ctx.branch}: {created}")
    return _pr_done(state, state_path, head)


def _pr_stage(opts: Options, ctx: Context, state: RunState, state_path: str, git: GitFn, gh: GhFn) -> int:
    """Push the audited branch and open a draft PR. Runs only after --confirm-push (ADR-4, SEC-2).

    The stage is three steps, each with its own stop: preflight (gh, audited HEAD, receipt inputs), push
    of the audited sha (never force, never the branch tip), then open the PR unless one already exists.
    """
    head = _head(ctx.root, git)
    if head is None:
        return _stop(state, state_path, "cannot read HEAD before the pr stage")
    inputs = _pr_preflight(opts, ctx, state, state_path, head)
    if isinstance(inputs, int):
        return inputs
    pushed = _push_audited(ctx, state, state_path, git, head, inputs.audited_sha)
    if pushed is not None:
        return pushed
    return _open_pr(opts, ctx, state, state_path, gh, head, inputs)


def acquire_run_lock(ctx: Context) -> int:
    """Take an exclusive non-blocking flock on the plan's run-state.lock (AC18).

    The descriptor is never closed, so the lock lasts until this process exits; the OS releases it
    on any exit, kill included. The descriptor is non-inheritable (PEP 446), so no `claude` child holds it.
    """
    lock_path = os.path.join(ctx.plan_dir, RUN_LOCK)
    try:
        fd = os.open(lock_path, os.O_RDWR | os.O_CREAT | getattr(os, "O_NOFOLLOW", 0), 0o644)
    except OSError as exc:
        raise Refused(f"cannot open {lock_path}: {type(exc).__name__}") from None
    try:
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except OSError as exc:
        os.close(fd)
        if exc.errno in (errno.EAGAIN, errno.EWOULDBLOCK):
            raise Refused(f"another drive.py run holds {lock_path}") from None
        raise Refused(f"cannot lock {lock_path}: {type(exc).__name__}") from None
    return fd


def sweep_stale_tmp(plan_dir: str) -> None:
    """Delete interrupted run-state temp files: regular files only, never following a symlink (SEC-5).

    Any OSError while listing or removing is a refusal, not a traceback, so the exit-2 contract holds (AC18b).
    """
    try:
        with os.scandir(plan_dir) as entries:
            for entry in entries:
                if fnmatch.fnmatchcase(entry.name, STALE_TMP) and entry.is_file(follow_symlinks=False):
                    os.remove(entry.path)
                    print(f"drive: removed stale {entry.name}")
    except OSError as exc:
        error = exc.strerror or type(exc).__name__
        raise Refused(f"cannot sweep stale run-state tmp in {plan_dir}: {error}") from None


def main(
    argv: list[str], *, git: GitFn | None = None, runner: Runner | None = None, gh: GhFn | None = None
) -> int:
    try:
        opts = parse_args(argv)
    except UsageError as exc:
        print(f"drive: {exc}", file=sys.stderr)
        print(USAGE, file=sys.stderr)
        return 2
    git_fn = git or _git
    gh_fn = gh or _gh
    try:
        ctx = check_preconditions(opts, git_fn)
        _run_lock = acquire_run_lock(ctx)  # binding the fd keeps the flock held until this process exits
        sweep_stale_tmp(ctx.plan_dir)
        prior = load_prior(opts, ctx, git_fn)
    except Refused as exc:
        print(f"drive: REFUSED — {exc}", file=sys.stderr)
        return 2
    return run_stages(opts, ctx, prior, runner, git_fn, gh_fn)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
