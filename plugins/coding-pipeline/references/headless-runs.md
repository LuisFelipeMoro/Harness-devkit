# Headless runs — the answers contract

Loaded only by a run where **ask the user** (`ask-user`) is unavailable (a non-interactive harness-CLI stage).
An interactive run never reads this file; its questions go to the user as they always have.

## Answers line

The prompt carries one line, built by the caller from the closed key list below:

`Answers: run_mode=sequential; review_post=no; review_language=English; …`

- Format: `Answers:` then `key=value` pairs separated by `; `. One value per key, no spaces inside a key.
- A key the skill asks and the line does not carry → the skill prints `NEEDS_USER: <question>` and stops.
- A value outside the key's listed values → the same: `NEEDS_USER: <question>` and stop.
- Never guess a default, never pick the first option, never answer from memory of an earlier run.

## Keys

| Key | Values | Skill step it answers |
|---|---|---|
| `plan_not_approved` | `stop` · `proceed` | code/SKILL.md step 1 (plan `Status` is not `approved`) |
| `uncommitted` | `stop` · `continue` | code/SKILL.md step 2 (uncommitted changes outside `docs/`) |
| `run_mode` | `inline` · `single` · `sequential` · `parallel` | code/SKILL.md step 4 (mode choice) |
| `fix_rounds_exhausted` | `stop` | code/SKILL.md step 6; validation-loop.md (fix round limit) |
| `validate_low_score` | `stop` · `accept` | validate-code validation-loop.md outcome table (score < 8.0 after the Score Loop's 3 rounds) |
| `review_post` | `no` · `inline` · `summary` | review-code SKILL.md step 6 (post to PR) |
| `review_language` | `English` · `Português (BR)` | review-code SKILL.md step 6 (language) |
| `review_style` | `short` · `suggestions` | review-code SKILL.md step 6 (style) |
| `review_low_score` | `stop` | review-code diff-verdict-and-rules.md (review score < 8.0 or CRITICAL, after the Score Loop's 3 rounds) |

A key with value `stop` means the skill ends the run at that step and reports why. It is never
a reason to continue with a guess.

## Questions with no key

Asks that are not in the table — several plans to choose from, a mini-plan to approve, a missing
Design section, a spec path to supply — have no key. Print `NEEDS_USER: <question>` as the last
line and stop. The caller treats that line as a human decision.

## Sentinels

A headless skill prints exactly one sentinel as its **last line**. The caller reads only the last
occurrence in the stage's final result.

| Skill | Last line | Values |
|---|---|---|
| `/validate-code` | `VERDICT_LINE: <verdict> <score>` | `<verdict>` is one of `PRODUCTION READY` · `READY WITH CONDITIONS` · `NOT READY` (the exact strings `scripts/verify/verdict.sh` emits); `<score>` is the verdict's score |
| `/review-code` | `REVIEW_SCORE: <score> <pass\|block>` | `pass` exactly when the verdict table in `diff-verdict-and-rules.md` passes (score ≥ 8.0 and no CRITICAL); `block` otherwise |
| `/security-audit` | `SECURITY_VERDICT: <verdict>` | `<verdict>` is one of `APPROVED` · `APPROVED WITH CONDITIONS` · `BLOCKED` (the same word as its Verdict line); the driver advances only on exactly `APPROVED` |

`NEEDS_USER: <question>` (above) is a further sentinel. Any skill may print it at any step.

A skill that reaches its final step without a sentinel line has failed the contract: the caller
stops the run on the missing line. Do not print a sentinel to mark a stop that is not a verdict.

The sentinel is the plain last line: no markdown, bold, backticks or blockquote around it.

## Driver

`scripts/drive.py` runs `/code` → `/validate-code` → `/review-code` → `/security-audit` as four fresh
headless sessions of the harness CLI picked with `--harness` (default `claude`) for one approved plan, then stops at `awaiting_push`. It is opt-in: the manual
skill flow is unchanged.

    python3 scripts/drive.py --plan docs/plans/{slug}/plan.md [--model sonnet] [--mode sequential] \
        [--budget-usd 8] [--resume-from code|validate|review|security|pr] [--confirm-push]

- `--model` defaults to `sonnet`; `--mode` is one of `inline`, `single`, `sequential`, `parallel`.
- `--resume-from <stage>` reruns from that stage and keeps the earlier recorded results. It needs a
  schema-valid `docs/plans/{slug}/run-state.json` (schema 3, which records each stage's `head`; schemas 1 and 2 still read).
- A stage advances only on green: `validate` on `VERDICT_LINE: PRODUCTION READY`, `review` on
  `REVIEW_SCORE: … pass`, `security` on `SECURITY_VERDICT: APPROVED`. A security stage that changes
  HEAD or the worktree outside `docs/` stops the run. Any other outcome stops it with the reason recorded.

Exit codes: `0` the run reached `awaiting_push`, or the `pr` stage finished · `1` stopped by a rule
(reason printed and recorded in run-state.json) · `2` refused before any stage ran, or malformed arguments.

Preconditions, all checked before any session starts (refusal prints `drive: REFUSED — <reason>`):
the plan `Status` is `approved`; the slug (the plan's directory name) matches `^[a-z0-9-]+$`; the
branch is not `main` or `master`; `git status` lists nothing outside `docs/`, tracked or untracked;
a `--resume-from` run has a valid run-state.json.

A usage-limit stop halts without a retry.

### Push: `awaiting_push` and `--confirm-push`

A full run ends at status `awaiting_push` (exit 0) after the security stage. Nothing is pushed and
no PR is opened. The driver prints the exact command to continue:

    python3 scripts/drive.py --plan docs/plans/{slug}/plan.md --resume-from pr --confirm-push

- The `pr` stage pushes the branch (`git push -u`, never force) and opens a **draft** PR. Its body is
  the ship receipt: the HEAD sha, the `VERDICT_LINE`, `REVIEW_SCORE` and `SECURITY_VERDICT` lines, and the plan path.
- A PR already open for the branch is reported, not duplicated.
- `--confirm-push` without `--resume-from pr` is refused (exit 2); so is `--resume-from pr` without `--confirm-push`.
- HEAD moved since the security stage is refused before anything runs (exit 2); rerun from `security`.
- No `gh` on PATH stops the run (exit 1) before the push, with the reason to install `gh` and rerun.

The `pr` resume is refused unless the last recorded stage is an approved `security` stage of an
`awaiting_push` run (or an earlier `pr` attempt that stopped), so the push always follows the audited HEAD.

## Bench (maintainer)

`scripts/bench.py` measures the guides: each seeded task runs under three arms (`none`, `devkit`,
`candidate`), judged by a hidden check. It is a maintainer tool for a devkit checkout only; the
installer does not stage it.

    python3 scripts/bench.py --plan --runs 3 --arms none,devkit --session-usd 1.0
    python3 scripts/bench.py --run --max-total-usd 40 --session-usd 1.0 --runs 3 [--out docs/bench]

- `--plan` prints the session count and the worst-case cost (task sessions plus one probe per arm)
  and starts nothing.
- `--run` refuses without `--max-total-usd`, and when the worst case exceeds it. The cap is checked
  before the first session. Every session also gets `--max-budget-usd <--session-usd>`, no Bash
  (`Read,Edit,Write,Glob,Grep`), and a workspace outside every git repo.
- Before any task, one isolation probe runs per arm. A `none` arm that loads any instruction file,
  or a standards arm that does not load its own `CLAUDE.md`, refuses the run (exit 2).
- Config dir fallback: when `--setting-sources project,local` does not isolate on your install, log
  in once with `CLAUDE_CONFIG_DIR=<empty dir> claude`, then run `--config-dir <that dir>`. The
  variable is set before the probe, so every session inherits it.
- Output: `rows.jsonl` and `summary.md` hold numbers, ids, arm names and statuses only.

Exit codes: `0` ok · `1` selftest failure · `2` refused, unmeasured or usage.
