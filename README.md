# harness-devkit

One devkit for the agent harnesses you use: [Claude Code](https://claude.ai/code), [OpenCode](https://opencode.ai),
[Codex CLI](https://github.com/openai/codex), DeepSeek Harness (DSH), and any harness that reads an `AGENTS.md`.
You start a skill, it does one job, and it ends by asking whether to run the next one. Code is built against a
test specification frozen before it, each test is proven by breaking the code it covers, and gates plus an
independent reviewer clear the result. For one approved plan, an opt-in driver can run the whole chain
unattended and stop before anything is pushed.

**Contents:** [What it is](#what-it-is) · [Install](#install) · [Support matrix](#support-matrix) · [How skills name actions](#how-skills-name-actions) · [Smoke test](#smoke-test) · [First run](#your-first-run-5-minutes) · [How a change flows](#how-a-change-flows) · [Skills](#skills) · [Quality gates](#quality-gates) · [Score Loop](#the-score-loop) · [Hooks](#hooks) · [Headless driver](#headless-driver-autopilot) · [Configuration](#configuration) · [Troubleshooting](#troubleshooting) · [Developing the devkit](#developing-the-devkit)

## What it is

harness-devkit ships one set of content: skills, agent personas, references, the engineering standards
(`plugins/coding-pipeline/STANDARDS.md`), sensor scripts and git hooks. The content names *actions*
(ask the user, dispatch a subagent, track tasks), never a harness's tool names. Each supported harness gets a
small adapter under `plugins/coding-pipeline/harnesses/<key>/`: a manifest, an action-to-tool mapping, and the
glue for that harness's hook, agent and instruction formats. Adding a harness adds one adapter; the content does
not change.

## Install

One command per machine, on macOS, Linux or WSL. It installs what is missing, then installs the devkit into the
harnesses you choose.

```bash
git clone https://github.com/LuisFelipeMoro/Harness-devkit
cd Harness-devkit
bash install.sh
```

With no flags, `install.sh` shows a multi-select of the harnesses it can find on `PATH`. Pick any subset.

| Command | Does |
|---|---|
| `bash install.sh` | Interactive multi-select of harnesses; installs the ones you pick |
| `bash install.sh --harness claude,opencode` | Installs exactly these keys, no prompt for the selection |
| `bash install.sh --all` | Installs every registered harness |
| `bash install.sh --uninstall codex` | Removes what the install state records for that harness, and nothing else |
| `bash install.sh --check` | Reports what is installed and what is stale or missing; writes nothing |
| `bash install.sh --dry-run` | Prints every action it would take; writes nothing |

Other flags: `--yes` (no prompts), `--no-deps` (skip package installation), `--no-claude-mem` (skip the
claude-mem memory layer), `--force` (replace files you have modified), `--dsh-profile NAME` (the DSH profile to
configure), `--home DIR` (install into another home, used by the tests). Re-running is the normal case: a harness
whose recorded commit already matches the source is left alone.

| Step | Detail |
|---|---|
| Source | The clone you ran it from, or `~/.local/share/harness-devkit`. Fast-forwards only; never touches a dirty or diverged tree. |
| Dependencies | Required: `git`, `python3`, `curl`. Recommended: `gh`, `shellcheck`, `ripgrep`. `jscpd` is installed for every harness, because the duplication gate runs everywhere. |
| Ownership | Every file the installer writes is recorded in `~/.local/state/harness-devkit/install-state.json` (under `$XDG_STATE_HOME` when set). Updates and uninstalls act only on recorded files. |
| Claude hooks | Merges the hook graph into `~/.claude/settings.json` and checks every shipped hook is referenced. Your `model`, `permissions`, `env` and non-devkit hooks are kept; invalid JSON aborts rather than being rewritten. |
| claude-mem | Optional (`npx claude-mem install`, Node 20+). Never fails the run. |

**As a Claude Code plugin instead:**

```
/plugin marketplace add LuisFelipeMoro/Harness-devkit
/plugin install coding-pipeline@harness-devkit
```

A plugin cannot ship a `CLAUDE.md` or write `.git/hooks/`. Copy the standards with
`cp plugins/coding-pipeline/STANDARDS.md ~/.claude/devkit/STANDARDS.md`, add an `@~/.claude/devkit/STANDARDS.md`
line to `~/.claude/CLAUDE.md`, and install the git hooks per repo with `bash ~/.claude/git-hooks/install.sh`.

## Support matrix

Install paths come from each harness's `plugins/coding-pipeline/harnesses/<key>/harness.json` (its `skills_dir`,
`hooks.shape` and `bootstrap`) and its adapter. Paths are relative to the harness's home directory.

| Harness | Key | Skills | Agents | Hooks | Bootstrap | Status |
|---|---|---|---|---|---|---|
| Claude Code | `claude` | `~/.claude/skills/` | `~/.claude/agents/<name>.md` | `settings`: devkit entries in `~/.claude/settings.json` | `include-line`: `@` line in `~/.claude/CLAUDE.md` | supported — Verified on Claude Code (live smoke) |
| OpenCode | `opencode` | `~/.agents/skills/` | `~/.config/opencode/agents/<name>.md` | `plugin`: `~/.config/opencode/plugins/harness-devkit.js` | `plugin`: the same plugin file carries the standards context | beta — matches prior-art patterns (superpowers, GSD, ECC, openai/codex), not live-tested |
| Codex CLI | `codex` | `~/.agents/skills/` | `~/.codex/agents/<name>.toml` | `hooks-json`: devkit entries merged into `~/.codex/hooks.json` | `managed-block`: `~/.codex/AGENTS.md` | beta — matches prior-art patterns (superpowers, GSD, ECC, openai/codex), not live-tested |
| DeepSeek Harness (DSH) | `deepseek` | `~/.agents/skills/` | read from the devkit home `~/.agents/harness-devkit/agents/` | `bridge`: `~/.dsh/harness-devkit/hooks-dsh.json` for `@deepseek-ai/dsh-hooks-claude-code` | `managed-block`: `~/.dsh/AGENTS.md` | beta — matches prior-art patterns (superpowers, GSD, ECC, openai/codex), not live-tested |
| Generic (any `AGENTS.md` harness) | `generic` | `~/.agents/skills/` | read from the devkit home | none | `print`: `~/.agents/harness-devkit/STANDARDS.md` is written and the include line is printed for you to add | instructions only |

Read the Status column as the claim it is. Only Claude Code has a recorded live smoke run. The other three
full harnesses ship adapters checked against the patterns other repos already use for them; they are not live-run.
The generic harness has no hooks, so none of the guards (env, destructive command, read size, dispatch budget)
runs under it. Its per-harness tool mapping is in [`harnesses/generic/tools.md`](plugins/coding-pipeline/harnesses/generic/tools.md).

Two limits differ by harness. Only Claude Code enforces the per-stage `--budget-usd` cap: OpenCode, Codex and DSH
enforce no budget, so their stages report cost 0 and never stop on a budget. Their stages are still bounded by the
timeout. The OpenCode plugin runs each PreToolUse guard under a 5-second limit; a guard that overruns fails open with
a console warning and lets the tool call proceed, so a slow guard is a visible warning rather than a block.

OpenCode headless stages pass no approve-all flag: tools run under your OpenCode permission config
([permissions](https://opencode.ai/docs/permissions)). A `deny` rule holds in a headless run, and an `ask` that nobody
answers waits until the stage timeout stops it.

Per-harness notes: [Claude Code](plugins/coding-pipeline/harnesses/claude/tools.md) ·
[OpenCode](plugins/coding-pipeline/harnesses/opencode/tools.md) ·
[Codex CLI](plugins/coding-pipeline/harnesses/codex/tools.md) (install notes in [`harnesses/codex/README.md`](plugins/coding-pipeline/harnesses/codex/README.md)) ·
[DeepSeek Harness](plugins/coding-pipeline/harnesses/deepseek/tools.md) ·
[Generic](plugins/coding-pipeline/harnesses/generic/tools.md).

## How skills name actions

A skill never says "call `AskUserQuestion`" or "spawn a `Task`". It names an action from the neutral vocabulary
in [`references/harness-actions.md`](plugins/coding-pipeline/references/harness-actions.md), for example
**ask the user** (`ask-user`) or dispatch `plan-reviewer` (tier `standard`). Each harness maps every action id to
its real tool, or to a stated fallback, in its `tools.md`. Where a harness has no equivalent, the fallback
applies and the report says so: a missing question tool lists the options in chat and waits; a missing subagent
facility runs the persona inline.

Model tiers (`fast`, `standard`, `deep`) are mapped the same way, so a skill asks for a tier and each harness
picks its own model.

## Smoke test

A harness counts as supported only after a recorded live run. The smoke script installs a harness into a
throwaway home and drives its headless CLI through three prompts: the injected standards marker is echoed without a
tool call, a named skill loads, and, for harnesses with hooks, the destructive-command guard blocks `rm -rf /`.

```bash
bash plugins/coding-pipeline/scripts/smoke-harness.sh claude
```

Credentials come from the environment, never from a file the script reads. Claude Code accepts either
`ANTHROPIC_API_KEY` (an API key) or `CLAUDE_CODE_OAUTH_TOKEN` (a subscription token, created with
`claude setup-token`); the harness's `auth_env` lists the accepted variables. The transcript is written to the
folder `SMOKE_OUT_DIR` names, or to the script's default delivery folder when it is unset.

Exit codes: `0` every applicable check passed and the transcript was written; `1` a check failed, or the transcript
holds a credential-shaped string (nothing is written); `2` could not measure (bad key, install or write failure,
or no credential variable set); `3` the harness CLI is not on `PATH`. The script never installs a CLI and never
echoes CLI output.

## Your first run (5 minutes)

Open your harness in your repo and list the skills with `/devkit-help`. The examples below use the slash form;
a harness without slash commands starts the same skill by name, and the generic harness reads
`plugins/coding-pipeline/STANDARDS.md` and follows the same steps by hand. Then take a feature through the chain.
The skill asks before anything that matters.

```
/planning notes/webhooks.md
/code docs/plans/webhook-delivery/plan.md
/validate-code docs/plans/webhook-delivery/plan.md
/review-code
/pr
```

1. **`/planning`** maps the codebase, drafts the plan, has `plan-reviewer` check it, then asks you each open question and asks you to approve. The plan lands in `docs/plans/{slug}/plan.md`. No code is written.
2. **`/code`** asks for a run mode, with a token range for each. Every row is built, tested, then broken to prove the test fails; format, lint and existing tests run.
3. **`/validate-code`** runs every gate, then `qa` and `stress` at the depth the diff needs, fixes under the Score Loop, and prints a verdict.
4. **`/review-code`** prints findings, then asks whether to post them, in which language and style.
5. **`/pr`** asks you to approve the commit list and the PR body before anything is pushed.

A small task takes the same chain with less ceremony: `/code "Reject negative quantities in AddToCart"`
writes a mini-plan and asks for a one-line OK. For a bug, start with `/bugfix "cart total goes negative
after removing a coupon"`: it ranks hypotheses, writes a failing test, then makes the minimal fix.
Task presets: [`references/presets.md`](plugins/coding-pipeline/references/presets.md). At the end of a
session, `/retro` turns what went wrong into environment fixes.

## How a change flows

```mermaid
flowchart LR
    N[notes or idea] --> P["/planning<br/>map, plan, plan-reviewer, you approve"]
    B[bug report] --> BF["/bugfix<br/>RED test, minimal fix"]
    T[small task] --> C
    P --> C["/code<br/>spec, implement, test, falsify"]
    P -. "approved plan" .-> D["drive.py<br/>autopilot"]
    D -. "stops at awaiting_push" .-> PR
    BF --> V
    C --> V["/validate-code<br/>gates, qa, stress, verdict"]
    V -- "score below 8.0 or a gate FAIL" --> L(("Score Loop<br/>fresh coder, narrow re-check<br/>3 rounds, then you decide"))
    L --> V
    V -- "score 8.0 or higher" --> R["/review-code<br/>Standards and Spec axes"]
    R -- "score below 8.0 or CRITICAL" --> L
    R --> PR["/pr<br/>you approve commits and body"]
    PR --> F["/pr-fix<br/>triage review comments"]
```

Two rules hold at every arrow. The implementer is not the validator: `coder` builds, and `qa`,
`reviewer` and `stress` cannot edit files. And the test specification is frozen before any code.

## Skills

At a `Next:` step the agent asks whether to run the next skill now, leave it for you, or stop; it runs one only on "now". The six pipeline skills (`/map`, `/planning`, `/code`, `/validate-code`, `/review-code`, `/bugfix`) are the only ones an agent may start. Every other skill stays user-started.

The core skills are below. `/devkit-help` lists all of them, read live from the installed `STANDARDS.md`, and
`/devkit-help <skill>` shows one skill's usage and next step.

| Skill | Use it when |
|---|---|
| `/planning [notes.md]` | You want a reviewed plan in `docs/plans/{slug}/plan.md`. Writes no code. |
| `/code [plan.md or task text]` | You have an approved plan or a small task. One `coder` dispatch per Tasks row: spec, implement, test, falsify. |
| `/validate-code [--full]` | Code is written and you want the verdict. Gates, then `qa` and `stress`; a score below 8.0 or a hard-gate FAIL runs the Score Loop, up to 3 fix rounds, then you decide. |
| `/review-code [PR# or branch]` | You want a second pair of eyes on a diff or PR, scored on two axes: Standards and Spec. Asks before posting. |
| `/pr [base]` | The branch is ready: atomic commits, push and a PR, only after you approve the commits and the body. |
| `/pr-fix` | A PR has open comments: triage, fix, gates, replies drafted. Asks before posting or pushing. |
| `/bugfix` | Something is broken: root cause, RED test, minimal fix. |
| `/map [area]` | You need to know an area before changing it. Read-only, every claim cited `file:line`. |
| `/security-audit` | You want an OWASP Web and LLM Top 10 audit with severity-tagged findings. |
| `/improve-codebase-architecture` | You want a modularity audit (cohesion, coupling, connascence): a 0–10 score, ranked findings and a commit-sized plan. |

`/code` asks for one of four modes (inline, single coder, sequential coders by default, or up to 3
parallel coders in worktrees) and shows a measured token range for each
(`scripts/estimate-run.py --plan <path>`). Gates and falsification run in every mode.

Row state lives in `docs/plans/{slug}/tasks.json`, written only by `scripts/tasks_state.py`; a hand
edit is blocked and made visible by a checksum. A session that resumes a plan follows the **Resume**
protocol and continues from the rows still `todo` or `in_progress`. When every row is `done`,
**Final proof** runs falsification and the full gates once against the final tree.

Agents receive file paths, never pasted contents, and load references on demand: one language file up
front, everything else only when its trigger fires. They exist only once the devkit is installed;
in an uninstalled checkout, dispatch a `general-purpose` agent pointed at `plugins/coding-pipeline/agents/<name>.md`.

## Quality gates

What is enforced, in short ([full rules](plugins/coding-pipeline/STANDARDS.md)):

- **Spec-first, falsification-proven.** The Test Case table is frozen before code. The coder writes exactly those tests, then breaks the code (`scripts/verify/break-run.sh`) to prove each one fails. Tautology is the blocking defect, not low coverage.
- **Plans are checked against the real repo.** Every plan carries a codebase map and a Reuse Map; `plan-reviewer` reads it with the repository open.
- **New files are justified.** Every new file names the closest existing file and why it cannot live there.
- **Go test files are paired.** `foo.go` is tested by `foo_test.go`; `checkpoint-m.sh` fails a new test file that breaks this.
- **Front-end work is tested for reach.** Rendered UI needs real-browser reflow, axe and keyboard rows, with WCAG 2.2 AA as the floor; `checkpoint-m.sh` fails a change that omits them or blocks zoom.
- **Implementer is not the validator.** `coder` builds; `qa`, `reviewer` and `stress` cannot edit files.
- **Duplication is measured.** `jscpd` gates at 3% introduced, on every harness; pre-existing debt is reported, never blocking.
- **Security first.** OWASP Web and LLM Top 10, secrets never read or written, parameterized queries only.
- **80% context ceiling.** A hook measures it; at 80% the session checkpoints to `PROGRESS.md`.

Every number lives in [`references/thresholds.md`](plugins/coding-pipeline/references/thresholds.md);
the gate commands per stack are in [`references/quality-gate-reference.md`](plugins/coding-pipeline/references/quality-gate-reference.md).
Coverage is a floor (85%, Flutter 80%), never the goal. Branching: work on the current branch; nothing
is pushed or opened as a PR unless you ask ([`references/branching.md`](plugins/coding-pipeline/references/branching.md)).

### The Score Loop

A score below 8.0 is a to-do list, not an answer. Any scored validation (plan review, `/validate-code`,
`/review-code`, `/pr-fix`) below 8.0 goes back for a fix round and a narrow re-check. Each round is a
fresh `coder` that sees only the findings. After 3 rounds you decide: fix the rest, accept with known
issues, or stop.

| Result | Criteria |
|--------|---------|
| PRODUCTION READY | Overall 8.0 or higher, no CRITICAL security issues |
| READY WITH CONDITIONS | 6.5–7.9, or 8.0+ with 1 CRITICAL |
| NOT READY | below 6.5 or unmitigated CRITICAL security issue |

The arithmetic is `scripts/verify/verdict.sh`, not a model's opinion. `/validate-code` depth is
measured from the diff by `classify-diff.sh`: cosmetic runs gates only, light adds `qa`, standard and
full add `stress`. Depth only escalates.

## Hooks

Session hooks are deterministic (regex and exit codes, no model in the loop), each covered by
`.github/scripts/test-hooks.sh`, and fail open on a payload they cannot parse. Claude Code wires them through
`settings.json`; Codex through `hooks.json`; OpenCode and DSH through their plugin or bridge, with each
harness's tool names mapped in its `tools.md`. The full table with ids is
[`references/session-hooks.md`](plugins/coding-pipeline/references/session-hooks.md). The generic harness has none.

| Hook | Trigger | Behaviour |
|------|---------|-----------|
| `session-bootstrap.sh` | SessionStart | Prints the plan's `tasks_state` status line, then `PROGRESS.md`, so a new session resumes with context |
| `env-guard.sh` | PreToolUse | Blocks reads of `.env`, `.envrc` and `.env.*`, including via `cat` or `grep` |
| `read-guard.sh` | PreToolUse(Read\|Bash) | Blocks a whole read (no `offset`/`limit`) or a Bash `cat` of a text file over `DEVKIT_READ_MAX_BYTES` (default 32768 bytes); the block points to `grep -n` or LSP, then a ranged read. Plan artifacts, `PROGRESS.md` and devkit guides are exempt |
| `destructive-guard.sh` | PreToolUse(Bash) | Blocks force-push, `reset --hard` on a mainline, root or home recursive deletes, `curl \| sh`, `chmod 777`, destructive DDL |
| `gate-filter.sh` | PreToolUse(Bash) | Opt-in (`DEVKIT_GATE_FILTER=1`): shows only failure lines and a short tail of a test or lint command. Needs a broad Bash allow; inert when `rtk` is on PATH |
| `secret-write-guard.sh` | PreToolUse(Write/Edit) | Blocks writing a recognisable live credential |
| `tasks-state-guard.sh` | PreToolUse(Write/Edit) | Blocks hand edits of a plan's `tasks.json`; only `scripts/tasks_state.py` writes it |
| `go-test-name-guard.sh` | PreToolUse(Write) | Blocks creating a `*_test.go` with no same-named source beside it |
| `dispatch-budget.sh` | PreToolUse(Agent) | Warns once past the session dispatch budget (default 20) |
| `session-tracker.sh` | PostToolUse | Records changed source files and whether a gate ran |
| `context-budget.sh` | PostToolUse | Warns at 60% context and calls the 80% ceiling |
| `pr-review-responder.sh` | PostToolUse(Bash) | After `git push`, says how many PR comments are open and suggests `/pr-fix` |
| `precompact-snapshot.sh` | PreCompact | Records branch, dirty files and recent commits before compaction |
| `delivery-gate.sh` | Stop | Refuses to call a session done when source changed and no test, lint or type-check ran; reports rows still `in_progress` |

The `strict` profile blocks a given session only once: a Stop hook that blocks forever traps the
operator rather than the mistake.

### Git hooks

`pre-commit` runs format, vet and lint (Go: `gofmt`, `go vet`, `golangci-lint`; TypeScript: `tsc`,
`eslint`). `pre-push` runs tests, the 85% coverage floor, the vulnerability scan and the duplication
gate. `commit-msg` enforces Conventional Commits. Both commit and push also run
`release-content-guard.sh`, which rejects `PROGRESS.md`, handoff snapshots and generated test output
using the globs in the repo's `.devkit/release-exclude`. `PROGRESS.md` is local session state,
git-ignored, and stays out of releases. An optional golangci-lint v2 baseline is at
`~/.claude/git-hooks/golangci.yml`; copy it to `.golangci.yml` to adopt it.

## Headless driver (autopilot)

`scripts/drive.py` runs `/code`, `/validate-code`, `/review-code` and `/security-audit` for one
approved plan, each stage in a fresh headless session under a fixed permission grant, and records
the run in `run-state.json`. It runs on any of the four full harnesses (Claude Code, OpenCode, Codex, DSH); each
harness's headless CLI is in `scripts/headless.py`. A full run stops at `awaiting_push` and pushes nothing. After
you read the result, `--resume-from pr --confirm-push` pushes the branch and opens a draft PR.

```
python3 ~/.claude/devkit/scripts/drive.py --plan docs/plans/{slug}/plan.md [--model sonnet] [--mode sequential] [--budget-usd 8] [--resume-from code|validate|review|security|pr] [--confirm-push]
```

It refuses to start on main or master, on a detached HEAD, on a dirty tree, or on a plan whose Status is
not `approved`. It stops for a human on anything but `PRODUCTION READY`, and never commits a staged
credential file. Each stage is capped at `--budget-usd 8` and 3600 s, and one run holds one lock per
plan. The answers contract, resume rules and push gate:
[`references/headless-runs.md`](plugins/coding-pipeline/references/headless-runs.md).

## Configuration

All settings are environment variables. None is required. Numbers are single-sourced in
[`references/thresholds.md`](plugins/coding-pipeline/references/thresholds.md).

| Variable | Effect |
|---|---|
| `DEVKIT_HOOK_PROFILE` | `off`: every guard is inert. `standard` (default): guards block, `delivery-gate` warns. `strict`: `delivery-gate` blocks once per session |
| `DEVKIT_DISABLED_HOOKS=id,id` | Disables single hooks: `pre:read:env-guard`, `pre:read:read-guard`, `pre:bash:destructive-guard`, `pre:bash:gate-filter`, `pre:write:secret-guard`, `pre:write:go-test-name`, `pre:write:tasks-state`, `post:session-tracker`, `stop:delivery-gate` |
| `DEVKIT_READ_MAX_BYTES` | Size above which `read-guard.sh` blocks a whole read. Default 32768 |
| `DEVKIT_GATE_FILTER=1` | Turns on `gate-filter.sh` (off by default) |
| `DEVKIT_GATE_TIMEOUT=900` | Seconds before `checkpoint-m.sh --gates` and `break-run.sh` kill a gate that never ends. `DEVKIT_PUSH_STDIN_TIMEOUT=10` bounds `pre-push`'s read of git's ref lines |
| `DEVKIT_GATE_RE` | Regex of commands treated as a gate by `gate-filter.sh` and `session-tracker.sh` |
| `DEVKIT_DISPATCH_BUDGET` | Subagent dispatches per session before the one-time warning. Default 20 |
| `DEVKIT_PROMPT_MAX_CHARS`, `DEVKIT_PROMPT_MAX_FILES` | Size at which a dispatch prompt is flagged. Defaults 6000 characters, 8 files |
| `DEVKIT_CONTEXT_WINDOW`, `DEVKIT_CONTEXT_WARN`, `DEVKIT_CONTEXT_CEILING` | Context window in tokens, and the warning and ceiling fractions (0.60, 0.80) |
| `DEVKIT_DUP_MAX` | Duplication percentage the gate allows to be introduced. Default 3 |
| Auto-compact window | A flat Claude Code install sets `autoCompactWindow` to 300000 in `~/.claude/settings.json` when absent. A plugin install writes no settings: run `/autocompact 300k` instead. It keeps the context checkpoint ahead of compaction |
| `DEVKIT_HOME`, `DEVKIT_REPO` | Install only: where the managed clone lives (default `~/.local/share/harness-devkit`) and where it is cloned from |
| `SMOKE_OUT_DIR` | Smoke test only: the folder the transcript is written to, overriding the script's default |

## Troubleshooting

**A hook blocked my command.** The message names the rule. Add its id to `DEVKIT_DISABLED_HOOKS` to turn that hook off, or set `DEVKIT_HOOK_PROFILE=off` for the session.

**The agent refuses to read a `.env` file.** That is `env-guard.sh`, by design. Pass secrets another way.

**A Read was blocked as too large.** That is `read-guard.sh`. Use `grep -n` or LSP to find the lines, then read with `offset` and `limit`, or raise `DEVKIT_READ_MAX_BYTES`.

**The agent says it cannot call `reviewer`, `qa` or `coder`.** The agents exist only when the devkit is installed for that harness. Run `bash install.sh --check` to see what is missing.

**The session ended with a "run a gate" warning.** `delivery-gate.sh` saw changed source and no test, lint or type-check. Run `/validate-code` or any gate command.

**`gate-filter.sh` does nothing.** It is opt-in and inert when `rtk` is on PATH.

**`drive.py` exits 2 straight away.** Another run holds `docs/plans/{slug}/run-state.lock`. Wait for it, or check that no `drive.py` process is alive.

**`drive.py` stopped and will not resume.** Resuming past the code stage needs that stage recorded as `ok` and committed, and HEAD must still descend from the recorded base. Fix the cause or rerun from `--resume-from code`.

**A commit was rejected for `PROGRESS.md`.** `release-content-guard.sh` keeps session files out of commits; the patterns are in `.devkit/release-exclude`.

**Every Go commit is rejected by pre-commit.** Reinstall the git hooks with `bash ~/.claude/git-hooks/install.sh`.

**The context warning keeps appearing.** At 60%, compact finished work; at 80%, the session checkpoints and continues. See [`references/context-budget.md`](plugins/coding-pipeline/references/context-budget.md).

**`install.sh --check` reports a harness as stale or unrecorded.** The install state at `~/.local/state/harness-devkit/install-state.json` does not match the files on disk. Re-run `bash install.sh --harness <key>`; use `--force` only to replace files you have modified on purpose.

## Developing the devkit

The repo holds four plugins: `coding-pipeline` (planning, code, validate, bugfix, map; agents, hooks,
references, and the harness adapters), `engineering` (deps, security-audit, migrations, observability, profiling,
releases), `pr-workflow` (review-code, pr, pr-fix) and `devtools` (architecture audit, analysis, grill-me,
handoff, retro, write-a-skill, rote, devkit-help). Per-language rules are in
[`references/languages/`](plugins/coding-pipeline/references/languages), and
[`CHANGELOG.md`](CHANGELOG.md) lists each release.

CI fails on an exit code, never on prose. Run the same checks locally:

```bash
bash .github/scripts/test-verify.sh [part…]   # no part runs all; e.g. contracts, drive, verdict, release
bash .github/scripts/test-hooks.sh
bash .github/scripts/test-git-hooks.sh
bash .github/scripts/test-install.sh
bash .github/scripts/test-harness-install.sh
bash .github/scripts/test-dup-attribution.sh
python3 .github/scripts/validate-wiring.py    # manifests, hooks, links, skills table, 60-line skills
python3 plugins/coding-pipeline/scripts/estimate-run.py --guides   # token cost of the guides
```

`DEVKIT_VERIFY_JOBS=n` sets how many verify parts run at once (default 4; `1` runs them one at a time).

`validate-wiring.py` exists because nearly every capability is one file pointing at another, and
nothing executes those links at authoring time. It also enforces that the six pipeline skills are
model-invocable, every other skill is manual, every skill is at most 60 lines, and no skill invokes
another.

Working in this repo: Claude Code auto-loads only files named `CLAUDE.md`, so the nested
`plugins/coding-pipeline/STANDARDS.md` is not loaded by Claude Code in place; the installed copy is the one that
loads, through the `@` include line.
