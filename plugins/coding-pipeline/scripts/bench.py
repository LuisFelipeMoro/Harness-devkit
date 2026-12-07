#!/usr/bin/env python3
"""Maintainer bench for the devkit guides: seeded tasks judged by hidden checks.

Holds the task loader, the isolated check runner, the selftest, the added-line count, the
pure statistics, the arms, the isolation probe, and the live `--plan` / `--run` path. Live
sessions go through headless.run_stage with an injectable runner, so tests never start a real
`claude`. Maintainer tool for a devkit checkout only (not staged by install-global.sh).
"""
from __future__ import annotations

import argparse
import difflib
import json
import math
import os
import random
import shutil
import shlex
import signal
import statistics
import subprocess
import sys
import tempfile
from dataclasses import asdict, dataclass
from datetime import datetime, timezone

# -I drops the script directory from sys.path, so the sibling module is added explicitly.
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import headless  # noqa: E402

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
TASKS_ROOT = os.path.normpath(os.path.join(SCRIPT_DIR, "..", "bench", "tasks"))
CHECK_TIMEOUT_S = 60
REQUIRED_DIRS = ("seed", "good", "bad")
TEST_DIRS = frozenset({"tests", "test", "__tests__"})
PLUGIN_DIR = os.path.normpath(os.path.join(SCRIPT_DIR, ".."))
PLUGIN_STANDARDS = os.path.join(PLUGIN_DIR, "STANDARDS.md")
PLUGIN_MANIFEST = os.path.join(PLUGIN_DIR, ".claude-plugin", "plugin.json")
DEFAULT_OUT = os.path.normpath(os.path.join(PLUGIN_DIR, "..", "..", "docs", "bench"))
LIVE_TOOLS = "Read,Edit,Write,Glob,Grep"  # SEC-3: no Bash, no network tools
SESSION_TIMEOUT_S = 900
DEFAULT_MODEL = "sonnet"
DEFAULT_SESSION_USD = 1.0
DEFAULT_RUNS = 3
DEFAULT_ARMS = ("none", "devkit")
LOADED_LOG = ".bench-loaded"
PROBE_PROMPT = "Reply with the single word ok."
RETRY_HINT = " — retry with --config-dir <empty logged-in dir>"
ARM_NAMES = ("none", "devkit", "candidate")
# Hook command: records the path of every instruction file the session loads. Any failure
# records UNKNOWN, so an unreadable hook payload reads as a contaminated load, never a clean one.
_RECORD_CODE = (
    "import json,sys\n"
    "try:\n"
    " p=json.load(sys.stdin).get('file_path') or 'UNKNOWN'\n"
    "except Exception:\n"
    " p='UNKNOWN'\n"
    "open(sys.argv[1],'a',encoding='utf-8').write(str(p)+'\\n')\n"
)


@dataclass(frozen=True)
class Task:
    id: str
    prompt: str
    root: str  # holds seed/, good/, bad/ and check.py


@dataclass(frozen=True)
class Row:
    task: str
    arm: str
    run: int
    status: str
    passed: bool
    cost_usd: float
    output_tokens: int
    turns: int
    wall_s: int
    added_lines: int


@dataclass(frozen=True)
class Arm:
    name: str
    standards: str | None  # source file copied to <workspace>/CLAUDE.md; None for no standards
    plugin_dir: str | None  # --plugin-dir; None for no plugin


def load_tasks(root: str) -> list[Task]:
    """Every task directory under root, sorted by name.

    Raises ValueError on any malformed task or an empty set: a task that cannot be
    measured must stop the bench, never be skipped.
    """
    if not os.path.isdir(root):
        raise ValueError(f"no tasks directory at {root}")
    tasks = []
    for name in sorted(os.listdir(root)):
        path = os.path.join(root, name)
        if os.path.isdir(path):
            tasks.append(_load_one(path))
    if not tasks:
        raise ValueError(f"no tasks under {root}")
    return tasks


def _load_one(path: str) -> Task:
    name = os.path.basename(path)
    try:
        with open(os.path.join(path, "task.json"), encoding="utf-8") as fh:
            data = json.load(fh)
    except (OSError, ValueError) as exc:
        raise ValueError(f"{name}: task.json unreadable ({exc})") from exc
    if not isinstance(data, dict):
        raise ValueError(f"{name}: task.json is not an object")
    tid, prompt = data.get("id"), data.get("prompt")
    if tid != name or not isinstance(prompt, str) or not prompt:
        raise ValueError(f"{name}: task.json needs id equal to the directory name and a non-empty prompt")
    for sub in REQUIRED_DIRS:
        if not os.path.isdir(os.path.join(path, sub)):
            raise ValueError(f"{name}: missing {sub}/")
    if not os.path.isfile(os.path.join(path, "check.py")):
        raise ValueError(f"{name}: missing check.py")
    return Task(id=tid, prompt=prompt, root=path)


def _skip_special(directory: str, names: list[str]) -> list[str]:
    """copytree filter: drops FIFOs, sockets and devices. Directories, regular files and
    symlinks (copied as links, never followed) are kept."""
    skipped = []
    for name in names:
        path = os.path.join(directory, name)
        if os.path.islink(path) or os.path.isdir(path) or os.path.isfile(path):
            continue
        skipped.append(name)
    return skipped


def _check_exit(task: Task, workspace: str, timeout_s: int) -> int | None:
    """Exit code of the task's check against a copy of workspace; None when it timed out.

    The check runs isolated (-I), with stdin closed, output discarded (SEC-2), cwd in a
    throwaway copy and only PATH and an empty HOME in its environment, because the code it
    judges is untrusted (SEC-1). It leads its own process group, which is killed as a group on
    timeout. Only the exit code is read.
    """
    with tempfile.TemporaryDirectory() as tmp:
        copy = os.path.join(tmp, "ws")
        shutil.copytree(workspace, copy, symlinks=True, ignore=_skip_special)
        home = os.path.join(tmp, "home")
        os.mkdir(home)
        env = {"PATH": os.environ.get("PATH", "/usr/bin:/bin"), "HOME": home}
        proc = subprocess.Popen(
            [sys.executable, "-I", os.path.join(task.root, "check.py"), copy],
            cwd=copy,
            env=env,
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            start_new_session=True,
        )
        try:
            return proc.wait(timeout=timeout_s)
        except subprocess.TimeoutExpired:
            # Grandchildren share the check's session; killing only the direct child leaves them running.
            os.killpg(proc.pid, signal.SIGKILL)
            proc.wait()
            return None


def run_check(task: Task, workspace: str, timeout_s: int = CHECK_TIMEOUT_S) -> bool:
    """True only when the check exits 0 within timeout_s; a timeout or any other exit is False."""
    return _check_exit(task, workspace, timeout_s) == 0


def _overlay_exit(task: Task, overlay: str) -> int | None:
    with tempfile.TemporaryDirectory() as tmp:
        ws = os.path.join(tmp, "ws")
        shutil.copytree(os.path.join(task.root, "seed"), ws)
        shutil.copytree(os.path.join(task.root, overlay), ws, dirs_exist_ok=True)
        return _check_exit(task, ws, CHECK_TIMEOUT_S)


def selftest(tasks: list[Task]) -> list[str]:
    """Ids whose check does not exit 0 on good/ or does not exit exactly 1 on bad/.

    A timeout counts as a failure: a check that hangs has not shown it can fail.
    """
    failing = []
    for task in tasks:
        if _overlay_exit(task, "good") != 0 or _overlay_exit(task, "bad") != 1:
            failing.append(task.id)
    return failing


def _is_test_file(rel: str) -> bool:
    parts = rel.split(os.sep)
    name = parts[-1]
    stem = name.split(".", 1)[0]
    return (
        any(part in TEST_DIRS for part in parts[:-1])
        or stem.startswith("test_")
        or stem.endswith("_test")
        or ".test." in name
        or ".spec." in name
    )


def _read_lines(path: str) -> list[str]:
    with open(path, encoding="utf-8", errors="replace") as fh:
        return fh.read().splitlines()


def added_source_lines(seed: str, workspace: str, skip: frozenset[str] = frozenset()) -> int:
    """Lines workspace adds to non-test files relative to seed. Test files are not counted:
    tests are a positive signal, so they must not read as bloat. `skip` names workspace-relative
    files the bench itself wrote (the probe log, the arm's CLAUDE.md); they are never the agent's."""
    total = 0
    for dirpath, _dirnames, filenames in os.walk(workspace):
        for name in filenames:
            full = os.path.join(dirpath, name)
            if os.path.islink(full) or not os.path.isfile(full):
                continue  # SEC-1: a planted link or FIFO is never read (a FIFO would block)
            rel = os.path.relpath(full, workspace)
            if rel in skip or _is_test_file(rel):
                continue
            new = _read_lines(full)
            seed_path = os.path.join(seed, rel)
            old = _read_lines(seed_path) if os.path.isfile(seed_path) else []
            matcher = difflib.SequenceMatcher(None, old, new, autojunk=False)
            for tag, _i1, _i2, j1, j2 in matcher.get_opcodes():
                if tag in ("insert", "replace"):
                    total += j2 - j1
    return total


BOOTSTRAP_RESAMPLES = 2000


def geomean_ratio_ci(
    ratios: list[float], n: int = BOOTSTRAP_RESAMPLES, seed: int = 0
) -> tuple[float, float, float]:
    """(point, lo, hi): geometric mean of ratios with a 95% percentile bootstrap interval.

    Deterministic for a given seed, so a rerun reproduces the report. Raises ValueError on
    an empty list or a non-positive ratio: a ratio that cannot be measured is not 1.0.
    """
    if not ratios or any(r <= 0 for r in ratios):
        raise ValueError("geomean needs a non-empty list of positive ratios")
    logs = [math.log(r) for r in ratios]
    point = math.exp(sum(logs) / len(logs))
    rng = random.Random(seed)
    draws = sorted(
        math.exp(sum(rng.choice(logs) for _ in logs) / len(logs)) for _ in range(n)
    )
    lo = draws[int(0.025 * (n - 1))]
    hi = draws[int(0.975 * (n - 1))]
    # The percentile interval can miss the point estimate on a small sample; the
    # reported interval must always contain the number it qualifies.
    return point, min(lo, point), max(hi, point)


def sign_test(better: int, worse: int) -> float:
    """Two-sided exact binomial sign-test p-value; ties are excluded by the caller."""
    n = better + worse
    if n == 0:
        return 1.0
    k = min(better, worse)
    tail = sum(math.comb(n, i) for i in range(k + 1)) / 2**n
    return min(1.0, 2 * tail)


# Every metric the summary ratios, as (label, Row attribute). Adding one here adds its line.
METRICS = (
    ("cost", "cost_usd"),
    ("output tokens", "output_tokens"),
    ("turns", "turns"),
    ("wall time", "wall_s"),
    ("added lines", "added_lines"),
)


def _has_ok(ok: list[Row], task: str, arm: str) -> bool:
    return any(r.task == task and r.arm == arm for r in ok)


def _ok_median(ok: list[Row], task: str, arm: str, attr: str) -> float | None:
    """Median of attr over the ok sessions of task in arm; None when there are none."""
    values = [getattr(r, attr) for r in ok if r.task == task and r.arm == arm]
    return statistics.median(values) if values else None


def _metric_line(
    ok: list[Row], measured: list[str], arm: str, baseline: str, label: str, attr: str
) -> str:
    """One ratio line: per-task median ratio against the baseline, geometric mean with its
    bootstrap interval and the sign test. A task whose baseline or arm median is not positive
    has no ratio: it is skipped and counted, never divided by zero."""
    ratios, skipped = [], 0
    for task in measured:
        base = _ok_median(ok, task, baseline, attr)
        arm_median = _ok_median(ok, task, arm, attr)
        if base is None or arm_median is None or base <= 0 or arm_median <= 0:
            skipped += 1
            continue
        ratios.append(arm_median / base)
    if not ratios:
        return f"- {label}: UNMEASURED — no ratio to report · {skipped} skipped"
    point, lo, hi = geomean_ratio_ci(ratios)
    better = sum(1 for r in ratios if r < 1)
    worse = sum(1 for r in ratios if r > 1)
    p = sign_test(better, worse)
    return (
        f"- {label} ×{point:.2f} (95% CI ×{lo:.2f}–×{hi:.2f}) · "
        f"better {better} / worse {worse}, p={p:.3f} · {skipped} skipped"
    )


def summarize(rows: list[Row], baseline: str = "none") -> str:
    """Markdown report. Ratios use ok sessions only: non-ok sessions are counted and named,
    never averaged in. For each non-baseline arm, every METRICS ratio against the baseline; a
    task with no ok run in either arm is dropped and named. Every arm reports its hidden-check
    pass rate over all its sessions. Holds only numbers, ids and arm names (SEC-2)."""
    if baseline not in {r.arm for r in rows}:
        raise ValueError(f"no rows for baseline arm {baseline}")
    ok = [r for r in rows if r.status == "ok"]
    tasks = sorted({r.task for r in rows})
    arms = [baseline] + sorted({r.arm for r in rows if r.arm != baseline})
    lines = [
        "# Bench summary", "", f"Baseline: `{baseline}`",
        f"Ratios use ok sessions only: excluded {len(rows) - len(ok)} non-ok sessions.", "",
    ]
    for arm in arms:
        lines.append(f"## {arm}")
        if arm != baseline:
            measured = []
            for task in tasks:
                if _has_ok(ok, task, baseline) and _has_ok(ok, task, arm):
                    measured.append(task)
                    continue
                gap = [name for name in (baseline, arm) if not _has_ok(ok, task, name)]
                lines.append(f"- dropped: {task} — no ok runs in {', '.join(gap)}")
            for label, attr in METRICS:
                lines.append(_metric_line(ok, measured, arm, baseline, label, attr))
        arm_rows = [r for r in rows if r.arm == arm]
        passed = sum(1 for r in arm_rows if r.passed)
        lines.append(f"- pass rate: {passed}/{len(arm_rows)} hidden checks passed")
        lines.append("")
    return "\n".join(lines)


def _is_checkout() -> bool:
    """True when this file sits in a devkit checkout (AC4b): the plugin manifest is present."""
    return os.path.isfile(PLUGIN_MANIFEST)


def build_arms(names: list[str], candidate: str | None) -> list[Arm]:
    """The named arms in order. `candidate` needs its file; an unknown name is a usage error."""
    arms = []
    for name in names:
        if name == "none":
            arms.append(Arm("none", None, None))
        elif name == "devkit":
            arms.append(Arm("devkit", PLUGIN_STANDARDS, PLUGIN_DIR))
        elif name == "candidate":
            if candidate is None or not os.path.isfile(candidate):
                raise ValueError("--arms includes candidate but --candidate FILE is missing")
            arms.append(Arm("candidate", candidate, PLUGIN_DIR))
        else:
            raise ValueError(f"unknown arm {name!r}; choose from {', '.join(ARM_NAMES)}")
    return arms


def arm_argv(arm: Arm, settings_path: str) -> list[str]:
    """Extra claude flags for one arm (AC6): sources limited to project and local, the probe
    settings file, and the plugin dir for an arm that has one."""
    argv = ["--setting-sources", "project,local", "--settings", settings_path]
    if arm.plugin_dir is not None:
        argv += ["--plugin-dir", arm.plugin_dir]
    return argv


def prepare_workspace(arm: Arm, workspace: str, seed: str | None = None) -> None:
    """A fresh workspace: the seed files (when given), then the arm's CLAUDE.md copy (AC6)."""
    if seed is None:
        os.makedirs(workspace)
    else:
        shutil.copytree(seed, workspace)
    if arm.standards is not None:
        shutil.copyfile(arm.standards, os.path.join(workspace, "CLAUDE.md"))


def _write_settings(path: str, log: str) -> None:
    """Settings for one session: SessionStart creates the log (so a silent hook reads as
    UNMEASURED, not clean); InstructionsLoaded appends each instruction file path to it."""
    touch = ": >> " + shlex.quote(log)
    record = f"{shlex.quote(sys.executable)} -I -c {shlex.quote(_RECORD_CODE)} {shlex.quote(log)}"

    def hook(command: str) -> list[dict[str, object]]:
        return [{"matcher": "", "hooks": [{"type": "command", "command": command}]}]

    settings = {"hooks": {"SessionStart": hook(touch), "InstructionsLoaded": hook(record)}}
    with open(path, "w", encoding="utf-8") as fh:
        json.dump(settings, fh)


def _probe_verdict(arm: Arm, workspace: str, log: str) -> str | None:
    """None when the arm loaded exactly what it should; otherwise the typed refusal line."""
    if not os.path.isfile(log):
        return "BENCH: UNMEASURED — isolation probe wrote nothing"
    with open(log, encoding="utf-8") as fh:
        loaded = [line.strip() for line in fh if line.strip()]
    if arm.standards is None:
        if loaded:
            return f"BENCH: REFUSED — arm {arm.name} loaded {loaded[0]}{RETRY_HINT}"
        return None
    expected = os.path.realpath(os.path.join(workspace, "CLAUDE.md"))
    if not any(os.path.realpath(path) == expected for path in loaded):
        return f"BENCH: REFUSED — arm {arm.name} did not load {expected}{RETRY_HINT}"
    for path in loaded:
        if os.path.realpath(path) != expected:
            return f"BENCH: REFUSED — arm {arm.name} loaded {path}{RETRY_HINT}"
    return None


def probe_isolation(
    arms: list[Arm],
    runner: headless.Runner | None,
    *,
    model: str = DEFAULT_MODEL,
    session_usd: float = DEFAULT_SESSION_USD,
) -> str | None:
    """One probe session per arm, before any task (AC7). Returns the first refusal or
    UNMEASURED line, or None when every arm proves its isolation."""
    for arm in arms:
        with tempfile.TemporaryDirectory(prefix="bench-probe-") as root:
            workspace = os.path.join(root, "ws")
            scratch = os.path.join(root, "tmp")
            os.makedirs(scratch)
            prepare_workspace(arm, workspace)
            settings = os.path.join(root, "settings.json")
            log = os.path.join(workspace, LOADED_LOG)
            _write_settings(settings, log)
            headless.run_stage(
                "bench", PROBE_PROMPT, model, workspace,
                budget_usd=session_usd, tmp_dir=scratch, allowed_tools=LIVE_TOOLS,
                timeout_s=SESSION_TIMEOUT_S, runner=runner, extra_args=arm_argv(arm, settings),
                cli=headless.CLIS["claude"],  # bench arms are Claude-only: the flags are claude's
            )
            verdict = _probe_verdict(arm, workspace, log)
        if verdict is not None:
            return verdict
    return None


def worst_case_usd(tasks: int, arms: int, runs: int, session_usd: float) -> float:
    """Every task session plus one probe per arm, each at the full per-session cap (AC5)."""
    return (tasks * arms * runs + arms) * session_usd


def plan_text(tasks: list[Task], arms: list[Arm], runs: int, session_usd: float) -> str:
    """The session matrix and worst-case cost, printed before anything is spent (AC5)."""
    sessions = len(tasks) * len(arms) * runs + len(arms)
    worst = worst_case_usd(len(tasks), len(arms), runs, session_usd)
    lines = [
        f"BENCH: PLAN — {sessions} sessions ({len(tasks)} tasks × {len(arms)} arms × {runs} runs"
        f" + {len(arms)} probes) · worst case ${worst:.2f} at ${session_usd:.2f} per session",
    ]
    for arm in arms:
        lines.append(f"  {arm.name}: {len(tasks) * runs} task sessions + 1 probe")
    lines.append("nothing started")
    return "\n".join(lines)


def _inside_git_repo(path: str) -> bool:
    """True when path or any ancestor holds a .git entry (SEC-3: sessions stay outside repos)."""
    here = os.path.abspath(path)
    while True:
        if os.path.exists(os.path.join(here, ".git")):
            return True
        parent = os.path.dirname(here)
        if parent == here:
            return False
        here = parent


def _session(
    task: Task, arm: Arm, run: int, *, model: str, session_usd: float, runner: headless.Runner | None
) -> Row:
    """One task session in a fresh workspace, judged by the hidden check and measured (AC8)."""
    seed = os.path.join(task.root, "seed")
    with tempfile.TemporaryDirectory(prefix="bench-session-") as root:
        workspace = os.path.join(root, "ws")
        scratch = os.path.join(root, "tmp")
        os.makedirs(scratch)
        prepare_workspace(arm, workspace, seed=seed)
        settings = os.path.join(root, "settings.json")
        _write_settings(settings, os.path.join(workspace, LOADED_LOG))
        stage = headless.run_stage(
            "bench", task.prompt, model, workspace,
            budget_usd=session_usd, tmp_dir=scratch, allowed_tools=LIVE_TOOLS,
            timeout_s=SESSION_TIMEOUT_S, runner=runner, extra_args=arm_argv(arm, settings),
            cli=headless.CLIS["claude"],  # bench arms are Claude-only: the flags are claude's
        )
        passed = run_check(task, workspace)
        skip = frozenset({LOADED_LOG} | ({"CLAUDE.md"} if arm.standards is not None else set()))
        added = added_source_lines(seed, workspace, skip)
    return Row(
        task=task.id, arm=arm.name, run=run, status=stage.status, passed=passed,
        cost_usd=stage.cost_usd, output_tokens=stage.output_tokens, turns=stage.turns,
        wall_s=stage.wall_s, added_lines=added,
    )


def _new_run_dir(out_dir: str) -> str:
    """A fresh <out_dir>/<UTC stamp> directory. os.mkdir either creates it or fails, so a run in
    the same second as another takes a -2, -3 suffix; an existing run is never written over."""
    os.makedirs(out_dir, exist_ok=True)
    stamp = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%SZ")
    n = 1
    while True:
        path = os.path.join(out_dir, stamp if n == 1 else f"{stamp}-{n}")
        try:
            os.mkdir(path)
            return path
        except FileExistsError:
            n += 1


def _session_order(tasks: list[Task], arms: list[Arm], runs: int) -> list[tuple[Task, Arm, int]]:
    return [(task, arm, run) for task in tasks for arm in arms for run in range(1, runs + 1)]


def execute(
    *,
    tasks: list[Task],
    arms: list[Arm],
    runs: int,
    session_usd: float,
    max_total_usd: float | None,
    model: str,
    out_dir: str,
    config_dir: str | None = None,
    runner: headless.Runner | None = None,
) -> int:
    """The live run: cost guard, config-dir, isolation probe, every session, then the outputs.

    Writes into a fresh <out_dir>/<UTC stamp>/: rows.jsonl gets each row as its session completes
    (flushed and fsynced, so a late failure keeps every paid session), and summary.md is written
    from the rows at the end. Rows hold numbers, ids, arm names and statuses only. A session that
    raises is reported and re-raised: the rows already written stay on disk. Returns 0, or 2
    when refused or unmeasured. Nothing starts until the cap and the probe have both passed.
    """
    if max_total_usd is None:
        print("BENCH: REFUSED — --run needs --max-total-usd (a total cost cap)")
        return 2
    worst = worst_case_usd(len(tasks), len(arms), runs, session_usd)
    if worst > max_total_usd + 1e-9:
        print(f"BENCH: REFUSED — worst case ${worst:.2f} exceeds --max-total-usd ${max_total_usd:.2f}")
        return 2
    if _inside_git_repo(tempfile.gettempdir()):
        print("BENCH: REFUSED — sessions need a workspace outside every git repo")
        return 2
    if config_dir is not None:
        os.environ["CLAUDE_CONFIG_DIR"] = config_dir  # AC6b: every session and the probe inherit it
    verdict = probe_isolation(arms, runner, model=model, session_usd=session_usd)
    if verdict is not None:
        print(verdict)
        return 2
    run_dir = _new_run_dir(out_dir)
    rows_path = os.path.join(run_dir, "rows.jsonl")
    rows: list[Row] = []
    with open(rows_path, "w", encoding="utf-8") as fh:
        for task, arm, run in _session_order(tasks, arms, runs):
            try:
                row = _session(task, arm, run, model=model, session_usd=session_usd, runner=runner)
            except BaseException as exc:  # Ctrl-C too: say how many paid rows are on disk
                print(f"BENCH: UNMEASURED — session {task.id}/{arm.name}/{run} raised "
                      f"{type(exc).__name__} · {len(rows)} rows kept in {rows_path}")
                raise
            rows.append(row)
            fh.write(json.dumps(asdict(row)) + "\n")
            fh.flush()
            os.fsync(fh.fileno())
    summary_path = os.path.join(run_dir, "summary.md")
    with open(summary_path, "w", encoding="utf-8") as fh:
        fh.write(summarize(rows, baseline="none") + "\n")
    print(f"BENCH: DONE — {len(rows)} sessions · {rows_path} · {summary_path}")
    return 0


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(prog="bench.py", description="Devkit guide bench (maintainer tool).")
    parser.add_argument("--selftest", action="store_true",
                        help="prove each shipped check exits 0 on good/ and 1 on bad/; makes no API call")
    parser.add_argument("--plan", action="store_true",
                        help="print the session matrix and worst-case cost; starts nothing")
    parser.add_argument("--run", action="store_true",
                        help="run live sessions (needs --max-total-usd; maintainer checkout only)")
    parser.add_argument("--max-total-usd", type=float, default=None, help="total cost cap for --run")
    parser.add_argument("--session-usd", type=float, default=DEFAULT_SESSION_USD,
                        help="cost cap per session (--max-budget-usd)")
    parser.add_argument("--runs", type=int, default=DEFAULT_RUNS, help="runs per task and arm")
    parser.add_argument("--model", default=DEFAULT_MODEL, help="model alias for every session")
    parser.add_argument("--arms", default=",".join(DEFAULT_ARMS),
                        help="comma list from none,devkit,candidate; must include none")
    parser.add_argument("--candidate", default=None, help="CLAUDE.md file for the candidate arm")
    parser.add_argument("--tasks", default=None, help="comma list of task ids (default: all)")
    parser.add_argument("--out", default=DEFAULT_OUT, help="directory for rows.jsonl and summary.md")
    parser.add_argument("--config-dir", default=None,
                        help="CLAUDE_CONFIG_DIR for every session (fallback when setting sources do not isolate)")
    args = parser.parse_args(argv)
    modes = [args.selftest, args.plan, args.run]
    if sum(modes) != 1:
        parser.error("choose one mode: --selftest, --plan or --run")
    if args.run and not _is_checkout():
        print("BENCH: REFUSED — --run needs a devkit checkout")
        return 2
    if args.session_usd <= 0 or args.runs < 1:
        parser.error("--session-usd must be positive and --runs at least 1")
    try:
        tasks = load_tasks(TASKS_ROOT)
    except ValueError as exc:
        print(f"BENCH: UNMEASURED — task: {exc}")
        return 2
    if args.selftest:
        return _selftest_mode(tasks)
    names = [n.strip() for n in args.arms.split(",") if n.strip()]
    try:
        arms = build_arms(names, args.candidate)
    except ValueError as exc:
        parser.error(str(exc))
    if args.run and "none" not in names:
        parser.error("--arms must include none: it is the baseline every ratio is taken against")
    if args.tasks is not None:
        wanted = [t.strip() for t in args.tasks.split(",") if t.strip()]
        known = {t.id for t in tasks}
        unknown = [t for t in wanted if t not in known]
        if unknown:
            parser.error(f"unknown task id(s): {', '.join(unknown)}")
        tasks = [t for t in tasks if t.id in wanted]
    if args.plan:
        print(plan_text(tasks, arms, args.runs, args.session_usd))
        return 0
    return execute(
        tasks=tasks, arms=arms, runs=args.runs, session_usd=args.session_usd,
        max_total_usd=args.max_total_usd, model=args.model, out_dir=args.out,
        config_dir=args.config_dir,
    )


def _selftest_mode(tasks: list[Task]) -> int:
    try:
        failing = selftest(tasks)
    except OSError as exc:
        print(f"BENCH: UNMEASURED — cannot run a check: {exc}")
        return 2
    for tid in failing:
        print(f"BENCH: SELFTEST FAILED — {tid}: check must exit 0 on good/ and exactly 1 on bad/")
    if failing:
        return 1
    print(f"BENCH: SELFTEST OK — {len(tasks)} tasks")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
