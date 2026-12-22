# harness-devkit

An engineering workflow for AI coding agents. It decides how work is split into skills, which agent does
each part and on which model, which tools and files each agent gets, how a long session stays reliable as its
context fills, and how much each run costs before you start it. Code is built against a test specification
frozen before it, every test is proven by breaking the code it covers, and deterministic gates plus an
independent reviewer clear the result.

It runs on [Claude Code](https://claude.ai/code), [OpenCode](https://opencode.ai),
[Codex CLI](https://github.com/openai/codex), DeepSeek Harness (DSH), and any harness that reads an `AGENTS.md`.
A harness is the agent CLI that hosts the model (Claude Code, OpenCode, Codex and so on). The harness is only the host. The skills, agents and gates are the same on each; hooks and budget caps differ by harness (see [Harness support](#harness-support)).

**Contents:** [How it works](#how-it-works) · [Install](#install) · [First run](#your-first-run-5-minutes) · [How a change flows](#how-a-change-flows) · [Skills](#skills) · [Quality gates](#quality-gates) · [Score Loop](#the-score-loop) · [Hooks](#hooks) · [Headless driver](#headless-driver-autopilot) · [Harness support](#harness-support) · [Configuration](#configuration) · [Troubleshooting](#troubleshooting) · [Developing the devkit](#developing-the-devkit)

## How it works

Four parts, each with one job:

| Part | What it is | Where it lives |
|---|---|---|
| **Guides** | What the agent should know before it acts: the standards, the plan, the references | [`plugins/coding-pipeline/STANDARDS.md`](plugins/coding-pipeline/STANDARDS.md), `docs/plans/{slug}/plan.md`, [`references/`](plugins/coding-pipeline/references) |
| **Sensors** | What tells the agent it is wrong: linters, tests, scripts that exit 0 or 1, never prose to interpret | [`scripts/verify/`](plugins/coding-pipeline/scripts/verify), [`git-hooks/`](plugins/coding-pipeline/git-hooks), [`hooks/`](plugins/coding-pipeline/hooks) |
| **Memory** | What survives the end of a context window | `PROGRESS.md`, `docs/plans/{slug}/tasks.json` |
| **Separation** | Who is allowed to judge whose work | the agent roster below |

The rest of this section explains how those parts manage skills, agents, context and cost.

### Skills: one job each, chained by you

A skill is a short procedure that does one job and stops. Skills never
call each other. At the end, a skill names the next one and asks whether to run it now, leave it for you, or
stop. That keeps every step visible and gives you a place to stop. The pipeline is:

```
/map → /planning → /code → /validate-code → /review-code → /pr
```

Each skill loads its own references only at the step that needs them. A skill's body says "at this step, read
`references/x.md`", so a reference you never reach costs nothing.

### Agents: the implementer is never the validator

Skills dispatch agents. An agent is a persona file with a fixed tool list and a model tier. The roster is built
so that no agent grades its own work:

| Agent | Job | Edit tools | Model tier |
|---|---|---|---|
| `plan-reviewer` | Reads the plan with the repository open; blocks on reuse, contradiction and ambiguity | none | standard (`sonnet`) |
| `coder` (+ `coder-backend`, `coder-frontend`) | Implements to the frozen spec, writes exactly the spec's tests, breaks the code to prove each one fails | yes | fast (`haiku`) |
| `qa` | Audits the coder's tests: falsification evidence, spec rows, tautologies, corner cases | none | standard |
| `stress` | Probes production resilience: limits, failure modes, concurrency | none | standard |
| `reviewer` | Reviews the diff on two axes, Standards and Spec | none | standard |
| `bug-investigator` | Finds a root cause and writes the failing test; never the fix | yes (tests only) | standard |

The verdict score is arithmetic: `scripts/verify/verdict.sh` combines the agent scores by fixed weights and
floors, so no judge's opinion can lift a failing gate. A second reviewer of the same diff would find what the
first did, so there is one of each.

**Planning is front-loaded.** Every design question is settled in `/planning` by the stronger model, against a
`codebase-map.md` of the real repository, before any code exists. That turns implementation into mechanical
work the cheapest model can do: the coder receives a plan path and a task ID, and anything the spec did not
decide is reported back as a gap, never invented.

### Context: load on demand, pass paths

What reaches a model's context is chosen, not accumulated:

- **One standards file, always on.** `STANDARDS.md` is the only guide loaded in every session. Its token cost
  has a budget, checked by `scripts/estimate-run.py --guides --check`.
- **One language file, not eleven.** Per-language rules live one per file in
  [`references/languages/`](plugins/coding-pipeline/references/languages). An agent loads the one for the stack in play.
- **References on a trigger.** Each agent has a "load on demand" table saying which reference it reads, and when.
- **Paths, never contents.** A dispatch prompt names files; the subagent reads what it needs in its own context.
  The orchestrating session never pastes a file into a prompt.
- **Targeted reads.** `read-guard.sh` blocks a whole read of a text file over 32 KB and points to `grep -n`
  or LSP, then a ranged read.
- **Sensors before subagents.** Before dispatching, the session asks whether a script answers the question.
  Spec coverage, falsification evidence, tautology patterns, security candidates and the verdict are scripts. A
  subagent is for judgment, never for lookup.
- **Bounded fan-out.** At most 3 writers per turn, never two in one working tree. Read-only fan-out goes up to 6
  per turn, each returning at most 150 words or one table.

### Context rot: a measured ceiling and a memory outside the window

Model reliability drops before the window is full: recall of mid-context detail falls and confident
invention rises. In a multi-step run, one misremembered interface spreads through every later step. The
devkit treats this as an engineering limit, not a matter of willpower:

- **Measured, not self-reported.** `context-budget.sh` reads the real fill from the session transcript. At
  **60%** it says to compact finished work to one-line refs, keeping every score. At **80%** (a hard ceiling)
  the session writes a `PROGRESS.md` checkpoint, commits the branch and carries on. Nobody has to restart it.
- **State outside the window.** `PROGRESS.md` holds one entry per checkpoint (Done, Failed, Current State,
  Next, Lessons), always appended and never rewritten. Row state lives in `tasks.json`, written only by
  `scripts/tasks_state.py`. Before compaction, `precompact-snapshot.sh` records the branch, dirty files and last
  commits. At session start, `session-bootstrap.sh` re-injects that snapshot and `PROGRESS.md`, so a fresh
  context resumes with the **Resume** protocol, not from memory.
- **No breadcrumbs in code.** Session state never goes into source: no `TODO` or stub left to mark where an
  agent stopped. The reviewer counts one as a finding.
- **Fresh context where it matters.** Each fix round of the Score Loop is a new `coder` that sees only the
  findings. Each autopilot stage runs in a new headless session. Reviewers never share the implementer's
  context, so they cannot inherit its blind spots.
- **Re-read after the ceiling.** Past 80%, agents re-read files rather than trust what they remember of them.

### Cost: estimated before the run, measured after

- **The cheapest model that can do the job.** `haiku` for the coder and for mapping, `sonnet` for planning and
  every judge, `opus` only for a hard design call. Escalating one tier needs a stated reason. A skill asks for
  a tier (`fast`, `standard`, `deep`), and each harness maps it to its own models.
- **A cheaper main session.** The main session is the one model the devkit does not pick: the harness uses its own
  default, often the most expensive tier, and pays that rate on every turn. The installer suggests Sonnet for it
  (see [Install](#install)). To set it yourself, use `/model sonnet` in Claude Code (a plugin install has no
  installer step), or the model switch of your own harness. Run the execution skills (`/code`,
  `/validate-code`, `/review-code`) in a fresh Sonnet session: `/planning` ends by printing the two commands to run
  there.
- **Estimates before you choose.** `/code` runs `scripts/estimate-run.py`, which prints a token range for each
  run mode and the median cost measured on earlier runs. With `--main-tier fast|standard|deep` it also prices the
  main session, so a deep main session is shown the cheaper coder route. You pick the mode with the numbers in front of you.
- **A dispatch budget.** Each subagent dispatch is a separate request with its own prompt. `dispatch-budget.sh`
  counts them, Final proof included, and warns once past 20 per session.
- **Ceremony scales with the change; standards do not.** A typo gets gates only, and an auth change gets the
  full roster. The gates run at every size.
- **Smaller tool output.** The opt-in `gate-filter.sh` shows only the failure lines of a test or lint run.
- **Quarterly health check.** [`references/harness-metrics.md`](plugins/coding-pipeline/references/harness-metrics.md)
  defines five signals, read quarterly and never a gate (`scripts/harness-metrics.py` counts the countable
  half), so you can tell whether the harness is paying for itself.

### Run modes: pick how much runs, and how

Three dials, each chosen per change:

| Dial | Options | Who decides |
|---|---|---|
| **Depth**: how much spec and ceremony | cosmetic (gates only) · small (mini-plan, inline Test Case table) · standard (`/planning` first) · full (adds `stress` at full weight, for auth, money, concurrency, migrations) | stated before starting; `classify-diff.sh` sets the floor for `/validate-code`, which only ever escalates |
| **`/code` mode**: who writes the code | inline (no dispatch) · single coder · sequential coders, one per Tasks row (default) · parallel coders, at most 3 in separate worktrees (each a separate checkout of the same repo, made with `git worktree`), only for rows with no dependency and disjoint files | you, after seeing `estimate-run.py`'s token ranges |
| **Attended or autopilot** | one skill at a time, asked at each step · `drive.py` runs code → validate → review → security headless for one approved plan, and stops before any push | you |

Falsification and the full gates run once, in **Final proof**, against the final tree, in every mode.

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

Other flags:

| Flag | Does |
|---|---|
| `--yes` | No prompts |
| `--no-deps` | Skips package installation |
| `--no-claude-mem` | Skips the claude-mem memory layer |
| `--force` | Replaces files you have modified |
| `--dsh-profile NAME` | The DSH profile to configure |
| `--home DIR` | Installs into another home (used by the tests) |
| `--verbose` | Prints every harness note, and each shared file an uninstall keeps for another harness |

Re-running is the normal case: a harness whose recorded commit already matches the source is left alone, and its notes (unsupported hooks, steps a harness needs) print only on its first install or when its files change. A step you still owe, such as the Codex `config.toml` hooks flag, prints every run until it is done.

| Step | Detail |
|---|---|
| Source | The clone you ran it from, or `~/.local/share/harness-devkit`. Fast-forwards only; never touches a dirty or diverged tree. |
| Dependencies | Required: `git`, `python3`, `curl`. Recommended: `gh`, `shellcheck`, `ripgrep`. `jscpd` is installed for every harness, because the duplication gate runs everywhere. |
| Ownership | Every file the installer writes is recorded in `~/.local/state/harness-devkit/install-state.json` (under `$XDG_STATE_HOME` when set). Updates and uninstalls act only on recorded files. |
| Claude hooks | Merges the hook graph into `~/.claude/settings.json` and checks every shipped hook is referenced. Your `model`, `permissions`, `env` and non-devkit hooks are kept; invalid JSON aborts rather than being rewritten. |
| claude-mem | Optional (`npx claude-mem install`, Node 20+). Never fails the run. |

**Main session model (Claude Code only).** When Claude Code is selected and `settings.json` sets no `model`,
`install.sh` explains that the main session pays its own rate on every turn and asks once per machine whether to
use Sonnet for it. Enter keeps the model unset. A yes writes `sonnet`. With `--yes`, a dry run or no terminal, it
prints both ways to apply the suggestion (`DEVKIT_MAIN_MODEL=sonnet bash install.sh`, or `/model sonnet` in Claude
Code) and writes nothing; `--yes` is never consent to change the model. A `model` already set to something other
than Sonnet or Haiku is named and left alone. The suggestion is not shown again after it has been shown once.

**As a Claude Code plugin instead:**

```
/plugin marketplace add LuisFelipeMoro/Harness-devkit
/plugin install coding-pipeline@harness-devkit
```

A plugin cannot ship a `CLAUDE.md` or write `.git/hooks/`. Finish the setup by hand:

1. Copy the standards: `cp plugins/coding-pipeline/STANDARDS.md ~/.claude/devkit/STANDARDS.md`.
2. Add an `@~/.claude/devkit/STANDARDS.md` line to `~/.claude/CLAUDE.md`.
3. Install the git hooks in each repo: `bash ~/.claude/git-hooks/install.sh`.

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

1. **`/planning`** maps the codebase, drafts the plan, and has `plan-reviewer` check it. It then asks you each open question and asks you to approve. The plan lands in `docs/plans/{slug}/plan.md`. No code is written.
2. **`/code`** asks for a run mode and shows a token range for each. Every row is built and tested, then broken to prove its test fails. Format, lint and the existing tests run.
3. **`/validate-code`** runs every gate, then `qa` and `stress` at the depth the diff needs. It fixes what they find under the Score Loop, then prints a verdict.
4. **`/review-code`** prints its findings, then asks whether to post them, in which language and in which style.
5. **`/pr`** asks you to approve the commit list and the PR body before anything is pushed.

**A small task** takes the same chain with less ceremony. `/code "Reject negative quantities in AddToCart"`
writes a mini-plan and asks for a one-line OK.

**A bug** starts with `/bugfix "cart total goes negative after removing a coupon"`. It ranks hypotheses,
writes a failing test, then makes the minimal fix.

Task presets are in [`references/presets.md`](plugins/coding-pipeline/references/presets.md). At the end of a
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

Two rules hold at every arrow:
- The implementer is not the validator: `coder` builds, and `qa`, `reviewer` and `stress` have no edit tool.
- The test specification is frozen before any code.

## Skills

At a `Next:` step the agent asks whether to run the next skill now, leave it for you, or stop. It runs one only on "now". The six pipeline skills (`/map`, `/planning`, `/code`, `/validate-code`, `/review-code`, `/bugfix`) are the only ones an agent may start. Every other skill stays user-started.

The core skills are below. `/devkit-help` lists all of them, read live from the installed `STANDARDS.md`, and
`/devkit-help <skill>` shows one skill's usage and next step.

| Skill | Use it when |
|---|---|
| `/planning [notes.md]` | You want a reviewed plan in `docs/plans/{slug}/plan.md`. Writes no code. |
| `/code [plan.md or task text]` | You have an approved plan or a small task. One `coder` dispatch per Tasks row: spec, implement, test, falsify. |
| `/validate-code [--full]` | Code is written and you want the verdict. Gates, then `qa` and `stress`; for Go changes, a mutation scan as evidence for `qa`. A score below 8.0 or a hard-gate FAIL runs the Score Loop, up to 3 fix rounds, then you decide. |
| `/review-code [PR# or branch]` | You want a second pair of eyes on a diff or PR, scored on two axes: Standards and Spec. The Standards axis includes a simplify lens (reuse, simplification, efficiency, altitude), reported as findings only; the skill never applies them. Asks before posting. |
| `/pr [base]` | The branch is ready: atomic commits, push and a PR, only after you approve the commits and the body. |
| `/pr-fix` | A PR has open comments: triage, fix, gates, replies drafted. Asks before posting or pushing. |
| `/bugfix` | Something is broken: root cause, RED test, minimal fix. |
| `/map [area]` | You need to know an area before changing it. Read-only, every claim cited `file:line`. |
| `/security-audit` | You want an OWASP Web and LLM Top 10 audit with severity-tagged findings. |
| `/improve-codebase-architecture` | You want a modularity audit (cohesion, coupling, connascence): a 0–10 score, ranked findings and a commit-sized plan. |

**Row state** lives in `docs/plans/{slug}/tasks.json`, written only by `scripts/tasks_state.py`. A hand edit is
blocked and made visible by a checksum.

**Resuming:** a session that resumes a plan follows the **Resume** protocol and continues from the rows still
`todo` or `in_progress`.

**Final proof:** when every row is `done`, falsification and the full gates run once against the final tree.

Agents exist only once the devkit is installed. In an uninstalled checkout, dispatch a `general-purpose` agent
pointed at `plugins/coding-pipeline/agents/<name>.md`.

## Quality gates

What is enforced, in short ([full rules](plugins/coding-pipeline/STANDARDS.md)):

- **Spec-first, falsification-proven.** The Test Case table is frozen before code. The coder writes exactly those tests, then breaks the code (`scripts/verify/break-run.sh`) to prove each one fails. Tautology is the blocking defect, not low coverage. A test that only mirrors the implementation, or tests internals instead of behaviour, counts as a tautology.
- **Plans are checked against the real repo.** Every plan carries a codebase map and a Reuse Map; `plan-reviewer` reads it with the repository open.
- **New files are justified.** Every new file names the closest existing file and why it cannot live there.
- **Go test files are paired.** `foo.go` is tested by `foo_test.go`; `checkpoint-m.sh` fails a new test file that breaks this.
- **Front-end work is tested for reach.** Rendered UI needs real-browser reflow, axe and keyboard rows, with WCAG 2.2 AA as the floor; `checkpoint-m.sh` fails a change that omits them or blocks zoom.
- **Implementer is not the validator.** `coder` builds; `qa`, `reviewer` and `stress` have no edit tool.
- **Go edits are checked as you make them.** The `go-edit-check` hook reports `gofmt` and `go vet` findings after each
  `.go` write. It never edits or blocks. The gate table adds `go mod tidy -diff` (skipped below Go 1.23).
- **Mutation evidence for Go.** At standard and full depth, `/validate-code` runs `mutation-scan.py` on Go changes:
  surviving and uncovered mutants on lines the branch added are listed for `qa`. This is evidence, not a gate, and
  an unmeasured result is never a pass. It needs selene, which the devkit never installs:
  `go install github.com/danicat/selene@v0.4.0` (optional; without it the scan reports `MUTATION: UNMEASURED`).
- **Duplication is measured.** `jscpd` gates at 3% introduced, on every harness; pre-existing debt is reported, never blocking.
- **Security first.** OWASP Web and LLM Top 10, secrets never read or written, parameterized queries only.
- **80% context ceiling.** A hook measures it; at 80% the session checkpoints to `PROGRESS.md`.

Every number lives in [`references/thresholds.md`](plugins/coding-pipeline/references/thresholds.md);
the gate commands per stack are in [`references/quality-gate-reference.md`](plugins/coding-pipeline/references/quality-gate-reference.md).
Coverage is a floor (85%, Flutter 80%), never the goal. Branching: work on the current branch; nothing
is pushed or opened as a PR unless you ask ([`references/branching.md`](plugins/coding-pipeline/references/branching.md)).

### The Score Loop

A score below 8.0 is a to-do list, not an answer. Any scored validation below 8.0 goes back for a fix round and
a narrow re-check. That covers plan review, `/validate-code`, `/review-code` and `/pr-fix`. Each round is a fresh
`coder` that sees only the findings. After 3 rounds you decide: fix the rest, accept with known issues, or stop.

| Result | Criteria |
|--------|---------|
| PRODUCTION READY | Overall 8.0 or higher, no CRITICAL security issues |
| READY WITH CONDITIONS | 6.5–7.9, or 8.0+ with 1 CRITICAL |
| NOT READY | below 6.5 or unmitigated CRITICAL security issue |

The arithmetic is `scripts/verify/verdict.sh`, not a model's opinion. `classify-diff.sh` measures the depth of
`/validate-code` from the diff:

| Depth | What runs |
|---|---|
| cosmetic | gates only |
| light | gates and `qa` |
| standard, full | gates, `qa` and `stress` |

Depth only escalates.

## Hooks

Session hooks are deterministic: regex and exit codes, with no model in the loop. Each one is covered by
`.github/scripts/test-hooks.sh`, and each fails open on a payload it cannot parse. A hook's advisory reaches the model
only as `additionalContext` JSON; plain stdout never does.

Each harness wires them its own way:
- Claude Code through `settings.json`.
- Codex through `hooks.json`.
- OpenCode and DSH through their plugin or bridge.

Each harness's tool names are mapped in its `tools.md`. The generic harness has no hooks. The full table with
ids is [`references/session-hooks.md`](plugins/coding-pipeline/references/session-hooks.md).

| Hook | Trigger | Behaviour |
|------|---------|-----------|
| `session-bootstrap.sh` | SessionStart | Prints the plan's `tasks_state` status line, then `PROGRESS.md`, so a new session resumes with context |
| `env-guard.sh` | PreToolUse | Blocks reads of `.env`, `.envrc` and `.env.*`, including via `cat` or `grep` |
| `read-guard.sh` | PreToolUse(Read\|Bash) | Blocks a whole read (no `offset`/`limit`) or a Bash `cat` of a text file over `DEVKIT_READ_MAX_BYTES` (default 32768 bytes); the block points to `grep -n` or LSP, then a ranged read. Plan artifacts, `PROGRESS.md` and devkit guides are exempt |
| `destructive-guard.sh` | PreToolUse(Bash) | Blocks force-push, `reset --hard` on a mainline, root or home recursive deletes, `curl \| sh`, `chmod 777`, destructive DDL |
| `gate-filter.sh` | PreToolUse(Bash) | Opt-in (`DEVKIT_GATE_FILTER=1`): shows only failure lines and a short tail of a test or lint command. Needs a broad Bash allow; inert when `rtk` is on PATH |
| `secret-write-guard.sh` | PreToolUse(Write/Edit) | Blocks writing a recognisable live credential |
| `tasks-state-guard.sh` | PreToolUse(Write/Edit) | Blocks hand edits of a plan's `tasks.json`; only `scripts/tasks_state.py` writes it. Judges every path of a multi-file patch |
| `go-test-name-guard.sh` | PreToolUse(Write) | Blocks creating a `*_test.go` with no same-named source beside it. Judges every new test of a multi-file patch, within a path cap and a work budget |
| `go-edit-check.sh` | PostToolUse(Write/Edit) | After a `.go` write, reports `gofmt` and `go vet` findings for the file and its package. Never blocks or edits. A timeout (`DEVKIT_GO_CHECK_TIMEOUT`, 15 s) or a missing toolchain is reported as `not checked`, never as a finding. Hard limit 20 s |
| `dispatch-budget.sh` | PreToolUse(Agent) | Warns once past the session dispatch budget (default 20) |
| `session-tracker.sh` | PostToolUse | Records changed source files and whether a gate ran |
| `context-budget.sh` | PostToolUse | Warns at 60% context and calls the 80% ceiling |
| `pr-review-responder.sh` | PostToolUse(Bash) | After `git push`, says how many PR comments are open and suggests `/pr-fix`; silent when none are open |
| `precompact-snapshot.sh` | PreCompact | Records branch, dirty files and recent commits before compaction |
| `delivery-gate.sh` | Stop | Refuses to call a session done when source changed and no test, lint or type-check ran; reports rows still `in_progress` |

Known limits: `go-edit-check` reports `not checked` on a cold build cache, when `go vet` outruns its budget. Once the
cache is warm, the next edit is checked in full. Per-harness delivery of hook output is in
[Harness support](#harness-support).

The `strict` profile blocks a given session only once: a Stop hook that blocks forever traps the
operator rather than the mistake.

### Git hooks

| Hook | Runs |
|---|---|
| `pre-commit` | Format, vet and lint. Go: `gofmt`, `go vet`, `golangci-lint`. TypeScript: `tsc`, `eslint` |
| `pre-push` | Tests, the 85% coverage floor, the vulnerability scan and the duplication gate |
| `commit-msg` | Enforces Conventional Commits |

Both commit and push also run `release-content-guard.sh`. It rejects `PROGRESS.md`, handoff snapshots and
generated test output, using the globs in the repo's `.devkit/release-exclude`. `PROGRESS.md` is local session
state: git-ignored, and kept out of releases.

An optional golangci-lint v2 baseline is at `~/.claude/git-hooks/golangci.yml`. Copy it to `.golangci.yml` to
adopt it.

## Headless driver (autopilot)

`scripts/drive.py` runs `/code`, `/validate-code`, `/review-code` and `/security-audit` for one approved plan.
Each stage runs in a fresh headless session under a fixed permission grant, and the run is recorded in
`run-state.json`. It runs on any of the four full harnesses (Claude Code, OpenCode, Codex, DSH), with each
harness's headless CLI in `scripts/headless.py`. `--model` takes a tier alias, which each harness resolves through
its `model_tiers`. Only Claude Code enforces `--budget-usd`; on OpenCode, Codex and DSH the stage timeout is the only bound
(see [Harness support](#harness-support)).

A full run stops at `awaiting_push` and pushes nothing. After you read the result,
`--resume-from pr --confirm-push` pushes the branch and opens a draft PR.

```
python3 ~/.claude/devkit/scripts/drive.py --plan docs/plans/{slug}/plan.md [--model sonnet] [--mode sequential] [--budget-usd 8] [--resume-from code|validate|review|security|pr] [--confirm-push]
```

It refuses to start in any of these cases:
- the branch is `main` or `master`;
- HEAD is detached;
- the tree is dirty;
- the plan's Status is not `approved`.

Once running:
- It stops for a human on anything but `PRODUCTION READY`.
- It never commits a staged credential file.
- Each stage is capped at `--budget-usd 8` and 3600 s.
- One run holds one lock per plan.

The answers contract, the resume rules and the push gate are in
[`references/headless-runs.md`](plugins/coding-pipeline/references/headless-runs.md).

## Harness support

The devkit ships one set of content: skills, agent personas, references, the standards, sensor scripts and git
hooks. Each harness gets a small adapter under `plugins/coding-pipeline/harnesses/<key>/` with three parts:
- a manifest;
- an action-to-tool mapping;
- the glue for that harness's hook, agent and instruction formats.

Adding a harness adds one adapter; the content does not change. Install paths come from each harness's
`harness.json` and adapter, relative to the harness's home directory.

| Harness | Key | Skills | Agents | Hooks | Bootstrap | Status |
|---|---|---|---|---|---|---|
| Claude Code | `claude` | `~/.claude/skills/` | `~/.claude/agents/<name>.md` | `settings`: devkit entries in `~/.claude/settings.json` | `include-line`: `@` line in `~/.claude/CLAUDE.md` | available |
| OpenCode | `opencode` | `~/.agents/skills/` | `~/.config/opencode/agents/<name>.md` | `plugin`: `~/.config/opencode/plugins/harness-devkit.js` | `plugin`: the same plugin file carries the standards context | available |
| Codex CLI | `codex` | `~/.agents/skills/` | `~/.codex/agents/<name>.toml` | `hooks-json`: devkit entries merged into `~/.codex/hooks.json` | `managed-block`: `~/.codex/AGENTS.md` | available |
| DeepSeek Harness (DSH) | `deepseek` | `~/.agents/skills/` | read from the devkit home `~/.agents/harness-devkit/agents/` | `bridge`: `~/.dsh/harness-devkit/hooks-dsh.json` for `@deepseek-ai/dsh-hooks-claude-code` | `managed-block`: `~/.dsh/AGENTS.md` | available |
| Generic (any `AGENTS.md` harness) | `generic` | `~/.agents/skills/` | read from the devkit home | none | `print`: `~/.agents/harness-devkit/STANDARDS.md` is written and the include line is printed for you to add | available, instructions only |

The generic harness has no hooks, so none of the guards (env, destructive command, read size, dispatch budget)
runs under it.

"Available" means the installer writes and wires that harness's adapter.

Some limits differ by harness:
- **Budget cap:** only Claude Code enforces the per-stage `--budget-usd` cap. OpenCode, Codex and DSH enforce no
  budget, so their stages report cost 0 and never stop on a budget. The stage timeout still bounds them.
- **OpenCode guard timeout:** the OpenCode plugin runs each PreToolUse guard under a 5-second limit. A guard that
  overruns fails open with a console warning and lets the tool call proceed.
- **OpenCode permissions:** OpenCode headless stages pass no approve-all flag, so tools run under your OpenCode
  permission config ([permissions](https://opencode.ai/docs/permissions)). A `deny` rule holds in a headless run,
  and an `ask` that nobody answers waits until the stage timeout stops it.
- **Hook output:** advisories are JSON `additionalContext`. Claude Code and Codex read it from stdout on both events.
  OpenCode has no such channel, so its plugin appends each advisory to the tool result text (hosts that load the
  named `HarnessDevkitPlugin` export; the other plugin shape passes no result text and gets none). DeepSeek's bridge (read from its source, not run) delivers it on PostToolUse and ignores it on PreToolUse, so
  `dispatch-budget` is dropped there. Codex has no dispatch hook, so `dispatch-budget` never runs under it. The generic
  harness wires no hooks: the 80% context checkpoint is yours to run by hand.

Per-harness notes: [Claude Code](plugins/coding-pipeline/harnesses/claude/tools.md) ·
[OpenCode](plugins/coding-pipeline/harnesses/opencode/tools.md) ·
[Codex CLI](plugins/coding-pipeline/harnesses/codex/tools.md) (install notes in [`harnesses/codex/README.md`](plugins/coding-pipeline/harnesses/codex/README.md)) ·
[DeepSeek Harness](plugins/coding-pipeline/harnesses/deepseek/tools.md) ·
[Generic](plugins/coding-pipeline/harnesses/generic/tools.md).

### How skills name actions

A skill never says "call `AskUserQuestion`" or "spawn a `Task`". It names an action from the neutral vocabulary
in [`references/harness-actions.md`](plugins/coding-pipeline/references/harness-actions.md), for example
**ask the user** (`ask-user`) or dispatch `plan-reviewer` (tier `standard`). Each harness's `tools.md` maps every
action id to its real tool, or to a stated fallback.

Where a harness has no equivalent, the fallback applies and the report says so:
- A missing question tool lists the options in chat and waits.
- A missing subagent facility runs the persona inline.

### Smoke test

The smoke script installs a harness into a throwaway home and drives its headless CLI through three prompts:
1. the injected standards marker is echoed without a tool call;
2. a named skill loads;
3. for harnesses with hooks, the destructive-command guard blocks `rm -rf /`.

```bash
bash plugins/coding-pipeline/scripts/smoke-harness.sh claude
```

Credentials come from the environment, never from a file the script reads. The harness's `auth_env` lists the
variables it accepts. Claude Code accepts either one:
- `ANTHROPIC_API_KEY`, an API key;
- `CLAUDE_CODE_OAUTH_TOKEN`, a subscription token created with `claude setup-token`.

The transcript is written to the folder `SMOKE_OUT_DIR` names, or to the script's default delivery folder when it
is unset.

| Exit code | Means |
|---|---|
| `0` | Every applicable check passed and the transcript was written |
| `1` | A check failed, or the transcript holds a credential-shaped string (nothing is written) |
| `2` | Could not measure: bad key, install or write failure, or no credential variable set |
| `3` | The harness CLI is not on `PATH` |

The script never installs a CLI and never echoes CLI output.

## Configuration

All settings are environment variables. None is required. Numbers are single-sourced in
[`references/thresholds.md`](plugins/coding-pipeline/references/thresholds.md).

| Variable | Effect |
|---|---|
| `DEVKIT_MAIN_MODEL` | Claude Code only. A model name such as `sonnet`, written as `model` in `settings.json` once, when the key is absent. An existing `model` is never changed. A malformed value exits 1 and leaves `settings.json` untouched |
| `DEVKIT_GO_CHECK_TIMEOUT=15` | Seconds shared by the `go-edit-check` commands, before its findings are reported as `not checked` |
| `DEVKIT_MUTATION_TIMEBOX=5m` | Time limit of selene's run in `mutation-scan.py`, a Go duration such as `5m`. Expiry is reported as unmeasured |
| `DEVKIT_HOOK_PROFILE` | `off`: every guard is inert. `standard` (default): guards block, `delivery-gate` warns. `strict`: `delivery-gate` blocks once per session |
| `DEVKIT_DISABLED_HOOKS=id,id` | Disables single hooks: `pre:read:env-guard`, `pre:read:read-guard`, `pre:bash:destructive-guard`, `pre:bash:gate-filter`, `pre:write:secret-guard`, `pre:write:go-test-name`, `pre:write:tasks-state`, `post:session-tracker`, `post:write:go-edit-check`, `stop:delivery-gate` |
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

The repo holds four plugins:

| Plugin | Contents |
|---|---|
| `coding-pipeline` | planning, code, validate, bugfix and map; the agents, hooks and references; the harness adapters |
| `engineering` | deps, security-audit, migrations, observability, profiling, releases |
| `pr-workflow` | review-code, pr, pr-fix |
| `devtools` | architecture audit, analysis, grill-me, handoff, retro, write-a-skill, rote, devkit-help |

Per-language rules are in [`references/languages/`](plugins/coding-pipeline/references/languages), and
[`CHANGELOG.md`](CHANGELOG.md) lists each release.

CI fails on an exit code, never on prose. Run the same checks locally:

```bash
bash .github/scripts/test-verify.sh [part…]   # no part runs all; e.g. contracts, drive, verdict, release
bash .github/scripts/test-hooks.sh
bash .github/scripts/test-git-hooks.sh
bash .github/scripts/test-install.sh
bash .github/scripts/test-harness-install.sh
bash .github/scripts/test-dup-attribution.sh
python3 .github/scripts/validate-wiring.py    # manifests, hooks, links, skills table, skill invocation rules
python3 plugins/coding-pipeline/scripts/estimate-run.py --guides --check   # token cost of the guides; exits 1 over a guide budget
```

`DEVKIT_VERIFY_JOBS=n` sets how many verify parts run at once (default 4; `1` runs them one at a time).

`validate-wiring.py` exists because nearly every capability is one file pointing at another, and nothing
executes those links at authoring time. It also enforces three rules:
- the six pipeline skills are model-invocable;
- every other skill is manual;
- no skill invokes another.

Working in this repo: Claude Code auto-loads only files named `CLAUDE.md`, so the nested
`plugins/coding-pipeline/STANDARDS.md` is not loaded by Claude Code in place; the installed copy is the one that
loads, through the `@` include line.
