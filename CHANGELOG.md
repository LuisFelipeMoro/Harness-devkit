# Changelog

## [3.6.0] — 2026-12-02

Lean guides: the devkit measures what its guides cost and what they buy, and the guides are held to a token budget.

### Added

- **Guide benchmark (`plugins/coding-pipeline/scripts/bench.py`, maintainer tool).** A/B runs of the devkit's own guides on isolated arms with hidden `check.py` tasks. `--selftest` and `--plan` make no API call; a live run needs `--max-total-usd` and refuses when the worst-case cost exceeds it. Checkout only: it refuses to run from a flat install and is not staged there.
- **Symbol index (`scripts/symbol-index.py`).** Prints the top-level names per directory, shared-looking directories first, within a character budget. `/map` and plan-review PR1 use it to find reusable code before a new symbol is planned. It is staged by `install-global.sh`.
- **Order of options (CD9).** Before a hand-rolled line, the order is: reuse from the repo, then stdlib or platform, then an installed dependency, then one readable line, then minimum code.
- **`Not checked:` line.** Coder handoffs and `CODER DONE` and review reports name what was not verified.
- **Recorded shortcuts.** A `shortcut: <limit>, <upgrade trigger>` comment is a recorded decision, exempt from the session-state marker rule (PE15), and `scripts/verify/debt-ledger.sh` lists them.
- **Guide budgets (`## Guide budgets` in `references/thresholds.md`).** `estimate-run.py --guides --check` fails CI when a guide grows past its own token budget. A graph file without a row is unmeasured, never a pass.
- **`/retro` growth cap.** A guide edit shows its token delta, a CLAUDE.md addition must remove or move at least as many tokens, and a Prune category (or `Prune: nothing found`) is required. The guide check runs after each applied edit and reverts it on failure.

### Changed

- **Slimmer `CLAUDE.md`.** Content that a check or a reference already states is removed or pointed at. `coder.md` no longer restates the Security Defaults.
- **Context budget hook.** `context-budget.sh` reads the transcript on a stride rather than on every tool call.
- **Repo `claudeMdExcludes`.** The nested `plugins/coding-pipeline/CLAUDE.md` is no longer loaded a second time when working in this repository.

## [3.5.0] — 2026-11-26

`/improve-codebase-architecture` runs a modularity audit (cohesion, coupling and connascence, after *Fundamentals of Software Architecture*, ch. 3). The audit is folded into the existing report rather than added as a second skill, and its connascence vocabulary is a shared reference the code reviewer also uses (#40).

### Added

- **Modularity audit in `/improve-codebase-architecture`.** Cohesion is counted from co-change in `git log`, each commit cited by short sha and subject. Coupling and connascence lenses are added to the read-only map. The report gives a 0–10 score against an anchored rubric (clamped to 0–10, never inflated), at most 7 findings ranked by impact with a step up for any that crosses a module boundary, a plan of commit-sized steps each with its validation, a "Not worth changing now" section, and up to 8 project rules: a lint config snippet for a mechanical rule, one CLAUDE.md line for a judgement call. Nothing is written outside `/tmp` until you pick a plan step.
- **`references/connascence.md`.** The nine connascence forms, their strength, locality and degree, and which reviewer row files each one.
- **Reviewer rule PE16: connascence across a module boundary.** MAJOR in `reviewer`, HIGH in the `/review-code` checklist. It covers Meaning, Position, Algorithm, Execution and Identity, and is filed instead of the in-module row (RD2/RD4, PE4, PE5, PE7, magic numbers), so one defect is never counted twice. Name and Type across a boundary are never filed; Timing stays with the stress lens.
- **Code smell: Grab-bag Module.** A `utils`, `helpers` or `common` module whose members change for unrelated reasons, filed as PE2.

### Changed

- **PE5 positional parameters** flags three or more positional parameters only when all share a type or a swap of their order would still compile. A two-parameter `copy(src, dst)` is not filed.

### Fixed

- `connascence.md` no longer maps Type and Value to reviewer rows that do not describe them.
- Step 4 of `/improve-codebase-architecture` cites the impact table by its current name. Step 2 is split into bullets, so the credential rule (cite by `file:symbol`, never quote the value) stands on its own line.

## [3.4.0] — 2026-11-22

Multi-session `/code` runs resume from facts instead of prose. The design follows Anthropic, "Effective harnesses for long-running agents" (https://www.anthropic.com/research/effective-harnesses-for-long-running-agents) and its companion quickstart (https://github.com/anthropics/claude-quickstarts/tree/main/autonomous-coding): a JSON row list where only the status may change, a fixed resume ritual at session start, and a final proof before the run is called done.

### Added

- **Row state in `tasks.json`.** `scripts/tasks_state.py` (`init`, `set`, `status`, `verify`) keeps one row per Tasks row in `docs/plans/{slug}/tasks.json`, with a checksum embedded in the same file (`sum`), so rows and stamp are one atomic write. Only the allowed status transitions are accepted, so a row cannot be edited into a state the tool did not write (AC1–AC4).
- **`hooks/tasks-state-guard.sh`** (id `pre:write:tasks-state`, PreToolUse on Write/Edit) blocks direct writes to `tasks.json`, resolving a symlinked plan directory and ignoring case. Row state changes only through `tasks_state.py` (AC5).
- **Bootstrap row status.** `session-bootstrap.sh` prints one `tasks_state` status line before the PROGRESS block. When it drops old entries to fit the cap, it keeps their `- Lessons:` lines (AC6, AC7).
- **`/code` § Resume and § Final proof.** Resume: `tasks_state.py init` runs before the first dispatch, each row is set `in_progress` and then `done`, and a resumed session continues from the rows still `todo` or `in_progress`. Final proof: once every row is `done`, falsification and the full gates run once after the last row (AC11, AC17).
- **`delivery-gate` clean-state check.** The Stop hook resolves the repo root from the payload `cwd` (AC8) and reports rows still `in_progress`, so a session cannot end silently on half-finished row state.
- **Gates line in the plan header.** `references/plan-template.md` gains `Gates: {command}` on a second header line, and planning Phase 4 fills it (AC12).
- **Auto-compact window.** The flat install (`scripts/install-global.sh`) sets `autoCompactWindow` to 300000 in `~/.claude/settings.json` when the key is absent, and never overwrites an existing value. `context-budget.sh` reads the compact window from the environment and settings, so the checkpoint fires before compaction. Plugin installs write no settings; the README and `references/context-budget.md` say to run `/autocompact 300k` (AC15).
- **Decision questions.** A question put to the user offers at least three options, each with its trade-off (AC16).

### Changed

- `references/progress-file.md` documents the entry format the hooks and the real `PROGRESS.md` use (AC10).
- Pipeline skills (`/map`, `/planning`, `/code`, `/validate-code`, `/review-code`, `/bugfix`) are model-invocable behind a question: at a `Next:` step Claude asks run now / you run it later / stop, and `validate-wiring.py` enforces the split (AC24).
- Falsification and the full gates run once per run, after the last row (Final proof), not after every row. Per-row checks remain the coder's `break-run.sh` evidence (AC17).

### Fixed

- **Gate runs can no longer wait forever.** A background gate sweep hung 2h38m in `pre-push`'s `cat` on a stdin pipe that never closed. `pre-push` now reads git's ref lines with a bounded loop (`DEVKIT_PUSH_STDIN_TIMEOUT`, default 10 s per line) and falls back to base resolution when none arrive. `checkpoint-m.sh --gates` and `break-run.sh` run their command with stdin from `/dev/null` under a `DEVKIT_GATE_TIMEOUT` watchdog (default 900 s): the process tree is killed, `break-run.sh` restores the file, and the run exits 2. `/code` and `/validate-code` state that background runs close stdin and that an output file unchanged for 10 minutes is a stall (AC19).
- A crash between the two writes of `tasks.json` and its checksum could wedge a plan. The checksum now lives inside `tasks.json`, so one atomic write cannot leave rows and stamp apart; `status` also refuses a file changed outside the tool, the guard resolves symlinked plan directories and case variants, and evidence strips Unicode line separators and bidi controls.
- `harness-metrics.py` read 0 of 0 for sensor escapes on real `PROGRESS.md` files. The sensor escape count now reads `- Failed:` bullets inside `## [` entries (AC9).
- Final proof passes each row's `Language` to its FINAL-PROOF dispatch (one per Language or test suite), names prose evidence lines `wiring:`, and routes a test that does not fail to step 5 as `NOT FALSIFIED`.

## [3.3.0] — 2026-11-18

### Added

- **Score Loop.** A scored validation whose overall score is below 8.0 goes back for a fix round, then a narrow re-check, until it reaches 8.0. It covers the plan review (`/planning`), `/validate-code`, `/review-code` and `/pr-fix`. Each round dispatches a fresh `coder` with the findings only. After 3 fix rounds the human decides: fix the remaining gaps, accept with known issues, or stop. The procedure is in `references/quality-gate-reference.md` § Score Loop; the numbers are in `references/thresholds.md`.
- `/pr-fix` has a reviewer pass. After the picked comments are fixed and their gates are green, `reviewer` scores the fix diff only. A score below 8.0, or a CRITICAL finding, goes to a coder round.
- `scripts/verify/lang-detect.sh` maps the languages in a diff to their rule files. `/review-code` runs it and passes the result to `reviewer`, which prints one `Language` line per detected language, so the review shows which rules it applied. A Next.js config at the root selects `nextjs` in place of `react`.
- Go topic files `references/go-error-handling.md`, `references/go-safety.md` and `references/go-services.md`, linked from `references/languages/go.md`. They hold the error handling, defensive safety and service rules, plus the `os.Root` idiom for file access under a root (`go-services.md`, `go-modern-idioms.md`). Each rule's severity is written once, in `go.md`'s Review Flags.
- `/planning` and `plan-reviewer` judge the plan against the Go patterns at design time. A design that contradicts the language rules is MAJOR under PR3.
- `git-hooks/golangci.yml`, a golangci-lint v2 baseline, is offered, not forced. Adopt it with `cp ~/.claude/git-hooks/golangci.yml .golangci.yml`. Pre-commit keeps using the repo's own config.
- Error handling rules for nine languages: Java, TypeScript, Rust, PHP, Flutter, React, Next.js, Kotlin and HTMX. Kotlin and HTMX carry a `## Error Handling` section; the other seven add their rule to the existing sections.

### Changed

- Session dispatch budget default 14 → 20 (`dispatch-budget.sh`, overridable with `DEVKIT_DISPATCH_BUDGET`).
- Plan review allows 3 fix rounds after the first review, then the Score Loop question.
- `/validate-code` and `/review-code` run up to 3 fix rounds under the Score Loop, each a `coder` dispatch with a narrow re-check.
- Run-state schema 2: `StageResult` gains `reason`, which records why a stage did not run to an exit. Schema 1 files still read.
- Per-stage caps live once in `headless.py`: `$8` budget (was $3) and 3600 s timeout (was 1800 s). `drive.py --budget-usd` defaults to `8`.
- The headless answers for `validate_low_score` and `review_low_score` now read "after the Score Loop's 3 rounds".
- Prose-only Test Case rows are marked `n/a — Markdown, wiring check` and get a wiring check instead of a break. `falsification.sh` counts them as `wiring-checked`, and QA treats a code row marked that way as MAJOR.

### Fixed

- `pre-commit` called `golangci-lint run --fast` on every Go commit. golangci-lint v2 rejects `--fast` with exit 3, which blocked every Go commit. It now uses `run --fast-only` on v2 and `run --fast` on v1.
- `drive.py --resume-from validate|review` refuses when the recorded code stage did not end `ok`, and when HEAD no longer descends from the recorded base.
- `drive.py` holds an exclusive lock on `docs/plans/{slug}/run-state.lock` for the whole run, so a second run on the same plan is refused. It also removes stale `run-state.json.*.tmp` files left by a killed write.
- `drive.py` accepts `.env.example`, `.env.sample` and `.env.template` in a commit. Every other deny-list match is still refused.
- `StageResult.reason` carries the stop reason, and `drive` reports `stage error: {reason}`.
- The usage-limit stop matches only a limit message that opens a line, so ordinary text that mentions the limit no longer stops a run.
- The run-state reader checks field types and rejects a malformed file loudly.
- `dup-gate.sh` prunes `.git`, `node_modules`, `vendor`, `dist`, `build`, `target`, `.worktrees` and `testdata` from its search, so it never descends into them.
- `gate-filter.sh` writes its log under the devkit state directory, the same one the other hooks use. It still fails open.
- `go-test-name.sh` matches the platform-split source name literally, so glob characters in a test file name can no longer fake a pairing.

### Removed

- The 3.2.0 Known issues are closed: the `go-test-name.sh` glob match, and the `drive.py` run-state race and stale temp files.


### Measured

- Bench run `bench/results/20261119T112324Z` (arm B-sonnet: code, validate and review on sonnet; 6 fixtures × 1 rep; total cost $4.32, median $0.77 per run): gates green on 5 of 6 fixtures (pass rate 0.83), review score median 8.0 (7.0–8.0), no fixture flipped.
- Per fixture: doc-cosmetic pass (cosmetic, no verdict) · go-concurrency pass, NOT READY 8.0 · go-gap pass, NOT READY 8.0 · go-simple pass, NOT READY 8.0 · ts-validator pass, NOT READY 7.0 · ts-handler NOT READY, stopped at the code stage with `NEEDS_USER`.
- Every NOT READY came from the environment, not from a gate or a score: `security-scan` reported `UNMEASURED — uncommitted changes are outside the diff` inside the driver's validate stage, and an UNMEASURED gate is reported, never looped on (Score Loop). The same pattern as the 3.2.0 run.
- ts-handler: the fixture plan names its rows `it("…")`, while `spec-coverage.sh` extracts the bare string from `it("…")`, so checkpoint M reports the rows missing; the coder asked rather than rename the frozen rows. Pre-existing (neither file changed in 3.3.0); it passed in the 3.2.0 run.

### Known issues

- `bench/fixtures/ts-handler/plan.md` row names (`it("…")`) do not match what `spec-coverage.sh` extracts, so the fixture can stop at checkpoint M.
- In the driver's validate stage `security-scan.sh` reports UNMEASURED on the uncommitted working tree, so a headless run cannot reach `PRODUCTION READY` yet.

## [3.2.0] — 2026-11-15

### Added

- `hooks/gate-filter.sh` rewrites a simple test or lint gate command so only the failures and a file path reach context. It is opt-in with `DEVKIT_GATE_FILTER=1`, and it is opt-in because Claude Code's permission check cannot pre-check the rewritten compound command, so it needs a broad Bash allow. It does nothing when rtk is installed.
- Go test-file naming is enforced at three points: plan time (`plan-template.md`, and `plan-reviewer` PR4 as MAJOR), code time (`coder.md`), and commit or checkpoint time through `git-hooks/go-test-name.sh`, which `checkpoint-m.sh` and the git pre-commit hook share. The new PreToolUse Write guard `hooks/go-test-name-guard.sh` (id `pre:write:go-test-name`) blocks creating an unpaired `*_test.go` and names the existing test file to extend.
- `references/headless-runs.md` sets the answers contract for running `/code`, `/validate-code` and `/review-code` headless: nine keys, `NEEDS_USER:` and the `VERDICT_LINE` and `REVIEW_SCORE` sentinels.
- `scripts/headless.py` and the opt-in driver `scripts/drive.py` run one fresh `claude -p` session per stage under a fixed permission grant, and keep `run-state.json`. The driver stops on NOT READY, on conditions, on a block, on the usage limit, on `NEEDS_USER:`, on an empty diff, and on a rejected commit. It refuses main, master, a detached HEAD, a dirty tree and an unapproved plan. It never pushes and never opens a PR. Before the code-stage commit it lists the staged paths and refuses any whose basename matches the deny list (`.env`, `.env.*`, `.envrc`, `*.pem`, `*.key`, `id_rsa*`, `*.p12`): it unstages them, records the path in `stop_reason`, and exits 1 without committing.
- `estimate-run.py` has a Measured $ column and `harness-metrics.py` has a Cache hit row, both read from `run-state.json`.
- `bench/` is a golden-set benchmark with six fixtures. It is for maintainers and is not installed.

### Changed

- SessionStart output is kept at 9,500 characters or fewer. The oldest PROGRESS.md entries are dropped first, and the snapshot is kept whole.
- `/validate-code` writes the full qa and stress returns to `docs/plans/{slug}/validation/` and prints a summary.
- Headless stages get `$(go env GOPATH)/bin` on PATH.

### Fixed

- `dup-gate.sh` no longer fails a tree with no scannable source.
- `git-hooks/install.sh` copies `go-test-name.sh`.
- `drive.py --resume-from validate|review` refuses with exit 2 before any stage runs when the recorded run has no code record, when HEAD still equals the recorded base (the code stage committed nothing), or, for `review`, when there is no validate record.

### Measured

- Eval E1 (bench, sonnet, 3 reps, 18 runs, $11.97) gates green on 5 of 6 fixtures in at least 2 of 3 reps.
- E1b (1 rep, $4.48) confirmed sentinel parsing after the fix. Every E1b validate stage still ended NOT READY, from the environment: Go tools missing from the headless PATH, no offline TypeScript toolchain, and the dup-gate docs-only false FAIL. The PATH and dup-gate fixes above shipped without a rerun, so the driver has not yet completed an end-to-end `PRODUCTION READY` run. The rest of G9 was waived by the maintainer after E1.

### Known issues

- `git-hooks/go-test-name.sh` matches a stem as a `find -name` glob, so a test file whose name contains `*` or `[` can pass the pairing check.
- `drive.py` takes no lock, so two drivers on one plan race on run-state.json and the branch, and a killed write can leave a stale `run-state.json.<pid>.tmp`.

## [3.1.3] — 2026-11-05

### Changed

- `/review-code` posts comments that read like a person wrote them. Severity labels, emoji and axis or OWASP tags no longer appear in anything posted to GitHub. The terminal review is unchanged, and severity still decides between "request changes" and a comment.
- `posting.md` has a new Voice section: start with what breaks, then the fix, in one to three sentences with one point per comment, and let the wording carry how serious it is.
- The style question now offers Short and With suggestions. Terse, Detailed and Conventional Comments are gone.
- The posted summary is a short paragraph: what has to change, what is worth a look, what couldn't be checked. It no longer has the score, severity counts or gate table. Plan gaps are also posted as a short paragraph, and only when something is missing.

### Fixed

- `output-format.md` no longer carries an inline-comment template starting with `[SEVERITY]`, which contradicted the new rules.

## [3.1.2] — 2026-11-04

### Added

- `checkpoint-m.sh` now enforces two front-end rules: `M: FAIL viewport-zoom` on an added line that blocks zoom, and `M: FAIL ui-rows` when rendered UI changes and the Test Case table names no `320`, `axe` or `keyboard` row. Cosmetic depth skips `ui-rows`.

### Changed

- `maximum-scale` is only a defect below 2, because WCAG 1.4.4 asks for 200%. The earlier rule also flagged `maximum-scale=5`.
- The reflow test also asserts that no visible element passes the viewport's right edge, since `overflow-x: hidden` on the root hid overflow from the first assertion.
- `coder-backend.md` says table-driven only where the logic repeats, matching the Go table limits.
- HTMX non-semantic HTML is now MAJOR, matching React and HTML/CSS.
- `flutter.md` states that Flutter's 48dp tap-target guideline is stricter than the web floor.

### Fixed

- The Go test file check wrongly failed `foo_test.go` in a platform-split package (`foo_linux.go`, no `foo.go`), `foo_e2e_test.go`, and an existing test file that was only renamed.
- `test-git-hooks.sh` failed on any machine with the devkit installed, because `dup-gate.sh` found the installed `base-lib.sh` in `~/.claude`.

## [3.1.1] — 2026-11-04

### Added

- Go test files are paired with their source: `foo.go` is tested by `foo_test.go` in the same directory, benchmarks and fuzz targets included. `checkpoint-m.sh` fails a new test file that breaks this; existing files are never flagged.
- Go rules from the Uber Go Style Guide: `TestMyFunction_WhatIsBeingTested` names, `tests`/`tt`/`give`/`want` in tables, no branching tables, `t.Fatal` instead of `panic` in test setup, with matching review flags.
- `go.md` states the order for all Go code: correctness, readability, simplification, optimization.
- `qa` checks that a test file's name says what it tests, in every language.
- Responsive layout and accessibility rules for front-end work, with WCAG 2.2 AA as the floor: `frontend-hardening-reference.md` §9 sets the rules and review flags, and plans for rendered UI now need real-browser reflow, axe and keyboard rows. The React, Next.js, HTMX, HTML/CSS and Flutter guides gain stack-specific rows.

### Changed

- `div onClick` in React is now MAJOR, because a keyboard cannot reach it.

### Fixed

- `plan-template.md` and `bug-investigator.md` gave two conflicting Go test-name examples. Both now use the one form.

## [3.1.0] — 2026-11-04

### Added

- A new file now needs a reason. Plans carry a `### New files` table under Tasks, mini-plans included: each new path names the closest existing file and why it cannot live there. `plan-reviewer` checks it under PR2, and `reviewer` and `/review-code` check the diff under the new CD8 row. Test files beside new source files, migrations, manifests and generated code are exempt.

### Fixed

- `CLAUDE.md` said `plan-reviewer` blocks on PR1–PR10; the agent defines PR1–PR11.

## [3.0.0] — 2026-10-24

Breaking. The devkit is now used, not routed: every skill is started by you, does one job, never
calls another skill, and ends by suggesting the next one. What the devkit enforces (spec-first and
falsification, CD1-CD7, the principal-engineer bar, quality gates, security defaults, the language
files) is unchanged, and no agent or reference lost content. Token savings come from manual
invocation, no skill chaining, and on-demand loading, never from trimming rules.

### Migration

Upgrading from 2.x (`install.sh` / `install-global.sh`) retires the old skills, agents and
`orchestrator-bash-guard.sh`: each is moved to `~/.claude/devkit/retired/<ts>/`, never deleted, and only when
its bytes match a version the devkit shipped (`scripts/retired-2x.sha256`), printing each move with its
destination, and the hook's `settings.json` entry is dropped. Your own skills, agents and hooks are never
touched — one that shares a retired name is kept in place and reported `kept (not the devkit's)`.

| Before | Now |
|---|---|
| `/multi-agent`, `/task` | `/planning` then `/code` |
| `/planning`, `/analysis`, `/architecture` | `/planning` (optionally from your own notes file) |
| `/quality-gate`, `/code-review-gate` | `/validate-code`, then `/review-code` |
| `/pr-review` | `/review-code` |
| `/checkcomments` | `/pr-fix --list` |
| PR comment handling after a push | `/pr-fix` |
| `/bug-fix` | `/bugfix` |
| (new) | `/map`, `/deps`, `/pr`, `/retro`, `/devkit-help` |

### Added

- `/code`, `/validate-code`, `/review-code`, `/pr-fix`, `/bugfix`, `/map`, `/deps`; `/planning` accepts a base plan or notes file and normalises it into `references/plan-template.md`.
- `/code` run modes: **inline**, **single coder**, **sequential coders** (one per Tasks row) and **parallel coders** (independent rows in worktrees, at most 3 writers). `scripts/estimate-run.py --plan <plan.md>` prints dispatches and a token range per mode — labelled `measured` only when every constant it uses is measured, else `partly measured` or `assumed` — plus the measured fix-round factors and the downstream `/validate-code` and `/review-code` cost, and names the parallel-safe rows; you pick a mode, or override per row. Gates and falsification run in every mode.
- `/review-code` always prints findings first, then asks whether to post, in which language and in which style.
- `/bugfix` asks about the symptom, repro, fix depth and branch before investigating.
- Every agent has a "References — load on demand" table: one language file up front, every other reference read only when its trigger fires. Dispatch prompts pass paths, never contents.
- `references/branching.md`: work on the current branch, cut `feat/{slug}` (or `fix/{slug}`) from `main`, never push or open a PR unasked.
- Plans live at `docs/plans/{slug}/plan.md` with `codebase-map.md` and `evidence.md` beside them.
- `install-global.sh` now stages `scripts/verify/*`, `estimate-run.py` and `harness-metrics.py` to `~/.claude/devkit/scripts/`; before this, a flat install left those paths unresolved. `CLAUDE.md` documents how plugin-relative paths resolve.
- `/pr`: commits the branch as atomic conventional commits (repo hooks honoured; `.devkit/release-exclude` paths never staged), then pushes and opens the PR with `gh` only after you approve the commit list and the body. Body template in `skills/pr/references/pr-body.md`: Summary (smallest clear view), Evidence (before → after, plus the `/validate-code` gate line), Merge Danger (one-way / two-way door, blast radius), plan link. Asks the PR language.
- `/retro`: a retrospective on the current (or a named) session proposing severity-ordered improvements to the agent environment — navigation pointers, deterministic checks for mechanical mistakes, reviewer rules for judgement calls, `CLAUDE.md` bloat and no-ops, tool economy against the context and dispatch budgets, information access. Applies only what you select. `/retro --metrics` runs `scripts/harness-metrics.py`, which counts the five Harness health signals of `references/harness-metrics.md` from the plans, `evidence.md`, `PROGRESS.md` and git history (rework, reverts, fix commits after a feature merge, AC edits after code started, `Gap found` lines, pre-push/CI escapes, rows without falsification evidence) and prints `n/a — needs judgement` for what is not persisted; diagnostics, never gates.
- `/devkit-help`: lists every skill grouped by job, read live from the installed `CLAUDE.md` skills table (a skill in no group lands under Other, so the list cannot drift from the real set); `/devkit-help flows` prints the typical flows; `/devkit-help <skill>` prints that skill's usage, Input/Output/Boundary and `Next:` line. Read-only, no dispatch. Named so because `/help` is a Claude Code built-in.
- README: a Quick start with three worked examples (small `/code` change, a feature through `/pr`, a `/bugfix`) and what each step asks you.
- New references: `references/code-smells.md` (Fowler smell baseline), `references/grilling.md` (frontier rounds), `improve-codebase-architecture/references/deep-modules.md`, `write-a-skill/references/writing-for-agents.md`.
- Validator checks: the skills table in `CLAUDE.md` resolves and is complete, every skill is manual, no skill invokes another, every agent says `load on demand`, no persona names or pointers to removed skills.

### Changed

- All skills carry `disable-model-invocation: true` and a one-sentence description plus a `Usage:` example; trigger-phrase lists are gone.
- `CLAUDE.md`: the routing table and "always invoke the skill" rule become a manual "Skills (invoke manually)" table; Proportionality is "ceremony scales, standards do not".
- Agents keep their full rules with persona names and pipeline plumbing removed (story, roster, orchestrator, Tuner, release branch). The old skills' references moved intact into the new skills' `references/`; the plan template now carries the old Architect content (security architecture, OWASP table, ADRs, data flow, API contracts).
- `/validate-code` dispatches qa and stress (by depth, below); the verdict is `verdict.sh --no-review` (Stress 35% · QA 30%, renormalised) plus an inline self-check, not an agent. `/review-code` is a separate gate with its own pass/block; neither waits on the other.
- `scripts/verify/verdict.sh` gains `--no-review` (rejects `--review` and `--roster`; Stress floor kept) and `--no-review --no-stress` (QA alone, renormalised over 30; rejects a stress score), with tests.
- `/validate-code` sets its depth from `scripts/verify/classify-diff.sh` before the gates: cosmetic dispatches nothing (verdict `--roster cosmetic`), light dispatches `qa` only (`--no-stress`), standard and full dispatch `qa` + `stress`. Depth only escalates — an unmeasured classification is full, `--full` forces full, nothing lowers it — and the depth and its reason are printed first. Gates and sensors run at every depth.
- `references/delivery-and-worktree.md` now describes worktrees as the parallel-coders mode, not a mandatory delivery model.
- `pr-review-responder.sh` only reports the open-comment count and suggests `/pr-fix`; `delivery-gate.sh` suggests `/validate-code`.
- `/bugfix` diagnosis loop: `bug-investigator` first builds a tight feedback loop (one command, already run, red on the exact symptom, deterministic, fast, agent-runnable, from an ordered menu of loop types), reproduces and minimises, then checkpoints 3–5 ranked falsifiable hypotheses that `/bugfix` shows you before testing, without blocking. Probes change one variable at a time, debug logs are tagged `[DEBUG-xxxx]` and grepped away, performance bugs get a baseline and bisection, secrets are redacted, and the regression test is written only at a seam that reproduces the real pattern — a missing seam is reported as a finding, with the loop as the RED evidence. A cleanup checklist closes the run. RED before the fix is unchanged.
- `/review-code` reports two axes side by side, never merged or reranked: **Standards** (the repo's documented standards, the devkit rules and a Fowler code-smell baseline, each smell a labelled judgement call) and **Spec** (missing, unrequested and implemented-but-wrong requirements, each quoting its spec line). Spec source order: `--spec` path → matching plan → issue refs in commits → PR body / request → ask. `--split` runs one parallel reviewer per axis; the default stays one dispatch.
- `/grill-me` and `/planning`'s grill step ask in rounds: the design tree's whole frontier per round, numbered, each with a recommended answer worded so "yes" accepts it; facts are looked up, never asked; done when the frontier is empty and you confirm.
- `/planning` Tasks rows are vertical tracer-bullet slices, prefactoring first, with explicit `Depends on` edges; wide refactors run expand → migrate in batches → contract.
- `/write-a-skill` adds guidance on context pointers, context vs cognitive load, the information hierarchy, progressive disclosure by branch, co-location, sprawl and per-step completion criteria.
- `/improve-codebase-architecture` words findings in the deep-module vocabulary (module, interface, depth, seam, adapter, leverage, locality) and can design a chosen interface twice.
- Plugin versions are 3.0.0.

### Removed

- Skills: `multi-agent`, `task`, `analysis`, `architecture`, `quality-gate`, `code-review-gate`, `pr-review`, `checkcomments`, `bug-fix`.
- Agents: `analyst`, `pm`, `scrum-master`, `orchestrator`, `tuner`, `architect`, `devops`.
- `orchestrator-bash-guard.sh`, `scripts/delivery-state.sh`, and the roster, release-branch-per-delivery and story-PR machinery.
- `scripts/bench-context.py`. Its measured costs (coder, qa, stress, reviewer, subagent baseline) and rework factors moved into `estimate-run.py` constants with their provenance and `measured (n=…)` / `assumed` labels; its guide-token measurement is `estimate-run.py --guides` (with `--json` and `--baseline`); its roster and manifest model went with the pipeline it described.

### Credits

- Ideas adapted from mattpocock/skills (diagnosis loop, two-axis review and smell baseline, grilling rounds, tracer-bullet slicing, writing for agents, deep modules, retro, PR body), rewritten to the devkit's conventions.

## [2.8.1] — 2026-10-17

### Changed

- **/multi-agent and /task recommend the thin orchestrator.** When the session is not running as
  `claude --agent orchestrator`, they print the exact relaunch commands once and never block:
  `/multi-agent` always, `/task` only when the blast radius is big. The main session carried most of
  the delivery's cost (measured on one delivery).

## [2.8.0] — 2026-10-16

Go idioms that are checked against the module's own Go version, a latency method that starts with a
trace, a fan-out rule that lets read-only work run wider than writes, and an opt-in stance on agent
teams, plus leaner dispatches. Five stories, each judged on its own.

### Added

- **Version-gated Go idioms.** `references/go-modern-idioms.md` tabulates Go 1.18–1.26 idioms. Each
  row carries its minimum Go version and applies only when the module's `go` directive reaches it.
- **Advisory modernize gate.** `go fix -diff` (Go ≥ 1.26) is a row in both quality-gate references.
  QA and `/quality-gate` report it as ADVISORY or skipped; it never fails a gate. A wiring check rejects an unpinned fetch.
- **Named contract rows.** `validate-wiring.py` gains `contract_check(name, …)`, so a failing row
  prints `FAIL: <name>` and can be falsified with `break-run.sh`.
- **Trace-first latency budget.** `references/latency-budget.md` traces one slow request before it
  picks a fix by layer. `/performance-profiling` routes to it when latency is spread across services. Fixes chosen from the budget return to steps 4–5, so a characterization test pins current behaviour before the first change.
- **Cross-layer fixes.** The performance-profiling fixes table gains five rows: pool sizing, owned
  caches, chained service calls, async off-path work, and payload size. There are no millisecond
  thresholds; targets come from the service's SLO.
- **Architect design fields.** The Architect template gains a remote-calls-per-request field and a
  cache-owner field, so latency is decided at design time.
- **Agent teams, documented and off.** `references/agent-teams.md` records what the experimental
  flag does to dispatch and the only way the devkit tolerates it: read-only lanes, with the flag
  never set by the installer. CLAUDE.md points to it.
- **Leaner dispatches.** Pipeline agents declare a `tools:` allowlist: a measured probe fell from
  41.5k to 14.9k tokens of inherited tool definitions. Dispatch rules forbid resuming an agent
  except for a QA re-audit, because a resumed transcript replays in full. Small doc-only manifest
  rows bundle into one row. An opt-in thin orchestrator (`claude --agent orchestrator`) keeps the
  main session off file reads, and `bench-context.py --manifest` prints a main-session estimate.

### Changed

- **Validators cannot edit.** qa, reviewer, stress, verdict and plan-reviewer list no Edit or Write
  tool, and `validate-wiring.py` (`tools_check`) fails the build if one gains either. They keep Bash
  for running gates, so this is a tools-list rule, not a sandbox.
- **Read-only fan-out has its own width.** Writers stay at three per turn. Read-only subagents (no
  Edit or Write tools, a no-mutation prompt, no mutating shell command) get a separate width in
  `thresholds.md`. Contracts are frozen before fan-out, read-only dispatches may run in the
  background while the gate chain stays in the foreground, and every dispatch still counts toward
  the session budget. The escalation ladder applies to writers only.
- **Model aliases are named as the source of truth.** The model table pins no version: the
  `opus`, `sonnet` and `haiku` aliases resolve to the newest model in each family, and the two skills
  that restate the table defer to it.

### Credits

- Idea sources, paraphrased (no text copied): **JetBrains/go-modern-guidelines** (Apache-2.0) for the Go idiom table, and **danicat/skills** (Apache-2.0) for the read-only fan-out, contract-convergence and return-cap rules.

### Versions

| Plugin | Version | Why |
|---|---|---|
| `coding-pipeline` | 2.7.1 → **2.8.0** | Go idioms and advisory modernize gate, latency budget, read-only fan-out width, agent-teams reference. Additive: no rule a consumer relies on is removed. |
| `engineering` | 1.5.1 → **1.6.0** | Advisory modernize row in the gate reference, guarded against an unpinned fetch. |

## [2.7.1] — 2026-09-25

### Fixed

- **Installing from inside a git worktree aborted half-way.** `git-hooks/install.sh` copied hooks to
  `<toplevel>/.git/hooks/`, but in a linked worktree `.git` is a file, so `cp` failed with "Not a
  directory" and `set -e` stopped the whole devkit install at step 3/5. Hooks now go to the repo's
  common git dir (`git rev-parse --git-common-dir`), which every worktree shares, and the success
  message prints where they actually landed.

### Versions

| Plugin | Version | Why |
|---|---|---|
| `coding-pipeline` | 2.7.0 → **2.7.1** | Hook installer fix. |

## [2.7.0] — 2026-09-25

Half the subagent dispatches for the same guarantees, and a set of guards that close the ways a
pipeline run went wrong while it was being built. The first half is a measured change to the story
loop; the second is what running that loop on real work taught.

### The study: where does a delivery's cost go?

**Question.** A delivery spends tokens in two places: the guides each dispatch loads, and the number
of dispatches. v2.6.0 measured the first and cut it 3.5%; the dispatch graph was untouched at 40 per
five-story delivery. Which of the two is worth changing?

**Method.** `scripts/bench-context.py` models the dispatch graph and the guide tokens each path
loads, run against the v2.6.0 tree and the new one. Per-agent costs come from real dispatches, not
estimates: every agent run in this release was logged with its token count.

**Result.**

| Per five-story delivery | v2.6.0 | 2.7.0 | Change |
|---|---:|---:|---:|
| Subagent dispatches (uniform roster) | 40 | 20 | −50% |
| Subagent dispatches (mixed rosters) | — | 18 | |
| Guide tokens loaded | 244,170 | 216,309 | −11.4% |

The mechanical sensors read far less than an agent would: a security scan prints 365 tokens where
the changed files are 66k (182×), a tautology scan 65 where a 38-file test suite is 52k (797×), the
duplication gate 91 where raw jscpd output is 6.8k (75×).

**Why it moved.** Dispatches fell because work that was agent judgment became arithmetic or a
sensor: the verdict is `verdict.sh`, not an agent; story generation for a one-row manifest is a
template fill; the story-level PR review read the same diff the Reviewer had already read; Stress
runs only when the diff warrants it. Validation reads the story's diff, not the tree.

**What the model does not show.** Fix rounds. The estimate counts first passes; on stories that ran
the full roster, rework added 40–60% on top. The guide-token saving also shrank from −14.2% to
−11.4% once the rules below were written into every agent's guide — a deliberate trade of tokens
for guarantees, measured rather than assumed.

### Added

- **Rosters.** Each story declares a roster — `cosmetic`, `light`, `standard`, `full` — and it
  decides which agents run. Mechanical gates run on every roster without exception.
  `classify-diff.sh` checks the declaration against the real diff and only ever escalates: a file
  that looks like style but holds code, a rename that disguises code as style, a symlink, or a
  deleted source file cannot lower the roster.
- **One-command mechanical checkpoint.** `checkpoint-m.sh` runs every mechanical check a story must
  pass and reports every failure at once: spec rows by exact name, the exact changed-file set
  (renames count both paths, deletions count), no commits beyond the base, no leftover
  falsification markers, the roster, the repository's gate command and duplication. A sub-check
  that cannot measure fails closed. No agent validates code this checkpoint has failed.
- **Self-restoring falsification.** `break-run.sh` applies one literal mutation — refused unless it
  matches exactly once — requires the named test to fail by its own name, and restores the file
  byte for byte on every exit it can trap, keeping the pristine copy if a restore ever fails. It
  refuses symlinks and paths outside the repository and locks the file against concurrent runs.
- **Release-content guard.** Session memory, handoff notes and generated test output are rejected
  from commits and pushes by path, from patterns in a committed `.devkit/release-exclude`. Every
  published commit is checked, merge commits included; a git failure blocks instead of passing.
- **Execution-options checkpoint.** After a plan is approved, `bench-context.py --manifest` shows
  the operator dispatches and a token range per option — with first-pass and with-rework figures,
  each cost labelled measured or assumed — and no code starts until one is chosen.
- **Oversized-prompt warning.** `dispatch-budget.sh` warns when a single agent prompt is too long or
  names too many files; oversized prompts were the cause of every agent stall observed.

### Changed

- The story loop validates the story's own diff, dispatches by roster, runs the Reviewer and Stress
  in parallel after QA, and re-checks narrowly after a fix. The verdict is `verdict.sh`.
- Agent guides carry scope rules: edit only the listed files, never revert work you did not make,
  probe only under `$TMPDIR`, falsify through `break-run.sh`, make every error path fail closed and
  test it. An agent's report is a claim; the evidence is what the checkpoint reproduces.
- `PROGRESS.md` is local session memory: git-ignored and never committed.

### Lessons behind the guards

Each failure class below was observed while building this release; each has a guard or a rule.

| Failure | Guard |
|---|---|
| An agent reported work or evidence that did not exist | `checkpoint-m.sh` checks rows by name and the exact file set; the orchestrator reproduces evidence with `break-run.sh` |
| A test failed without naming itself, or passed for the wrong reason | `break-run.sh` accepts only a failure that names the row |
| An agent died mid-test and left code deliberately broken | Break markers; the checkpoint fails while one exists |
| A mutation hit a comment instead of code and proved nothing | `break-run.sh` refuses a pattern that is not unique |
| An agent committed, reverted or created files outside its scope | Exact file-set and commit checks; scope rules in every guide |
| A check that could not measure reported a pass | Every sensor exits 2 (unmeasured) on a failure it cannot see past |
| A classifier trusted a file's name over its content | Content is scanned before a roster is ever lowered |
| Oversized prompts stalled agents | The prompt-size warning; split large dispatches |
| Estimates ignored rework | Rework factors in the execution-options table |
| A timing bound held only on an idle machine | Test waits are sized for a loaded machine |
| Session notes shipped in a release | The release-content guard |

**Still open:** an agent told to work in a worktree can edit the main checkout instead. A guard that
refuses edits outside the active worktree is the next change.

### Versions

| Plugin | Version | Why |
|---|---|---|
| `coding-pipeline` | 2.6.0 → **2.7.0** | Rosters, new verify scripts and guards (features). |
| `devtools` | 1.3.0 → **1.3.1** | `handoff` docs: `PROGRESS.md` is git-ignored, never committed. |
| `engineering` | 1.5.1 | Unchanged. |
| `pr-workflow` | 1.5.1 | Unchanged. |

## [2.6.0] — 2026-09-22

Token and dispatch cost, cut without weakening a guarantee. Three rules the devkit stated and never
enforced now have sensors, the mechanical half of three agent audits became scripts, and the 80%
context ceiling stopped needing a human to act on it.

### Added

- **Context and dispatch sensors.** `hooks/context-budget.sh` reads real context fill from the
  session transcript (prompt + cache + the last turn's output, subagent turns skipped) and warns at
  60% / calls the ceiling at 80%. The model no longer reports a number it cannot measure.
  `hooks/dispatch-budget.sh` counts subagent dispatches per session and warns once past 14
  (3 per story × 3 + 3 planning + 2 delivery). Neither ever blocks.
- **Autonomous context loop.** At 80% the instruction is now *checkpoint and continue*: update
  `PROGRESS.md`, commit and push, carry on. The new `PreCompact` hook `precompact-snapshot.sh`
  records branch, dirty files, last commits and whether `PROGRESS.md` went stale; on
  `source=compact`, `session-bootstrap.sh` re-injects it for the same session only and re-arms the
  60/80 latches. The window is inferred (usage past 200k means 1M) unless `DEVKIT_CONTEXT_WINDOW` is
  set. No step waits for a person to open a new session.
- **Mechanical verifiers** in `scripts/verify/`: `spec-coverage.sh`, `falsification.sh`,
  `tautology-scan.py`, `security-scan.sh`, `verdict.sh`. Each replaces the lookup half of a QA,
  Reviewer or Verdict pass and prints what it does *not* cover, so the judgment half stays with the
  agent. Unreadable input exits 2 (UNMEASURED) — never a PASS. Measured read-avoidance: 22× to 797×.
- **`git-hooks/dup-gate.sh`** — the one owner of jscpd's flags and line-level attribution. pre-push
  calls it; `--worktree` measures uncommitted work in a throwaway worktree, so `/quality-gate` gives
  pre-push's verdict before anything is committed.
- **`references/thresholds.md`** — every numeric gate in one place. The coverage floor had been
  restated in 18 files and had already drifted in one.
- `scripts/bench-context.py` (guide tokens per delivery) and `.github/scripts/test-verify.sh`,
  wired into CI: the verify scripts replaced model passes, so nothing else checks them.

### Changed

- Seven guides told agents to run raw repo-wide `jscpd`, which counts markdown and pre-existing
  debt and disagreed with the hook. They now point at `dup-gate.sh`.
- `qa.md`, `reviewer.md` and `verdict.md` delegate their mechanical checks to the scripts; the
  security test-case table loads on a scan hit or an I/O/auth surface, and QA states which.
- `verdict.sh` enforces the per-story floor (Reviewer and Stress ≥ 7) that the average could hide.

### Fixed

- `install-global.sh` aborted under `set -e` when any directory — a gitignored `__pycache__` —
  sat in `git-hooks/`, silently skipping every step after it, settings wiring included. Only files
  are copied now.
- The git-hook test suite and the duplication report used fixed temp paths; concurrent runs deleted
  each other's files. Both are per-run now.

## [2.5.1] — 2026-09-07

### Fixed

- **`destructive-guard` treated every remote ref deletion as a branch deletion.** Deleting a remote
  tag tripped the branch-deletion block, which surfaced while cutting v2.5.0: the guard refused a
  legitimate tag cleanup, and working around it would have defeated the point of having it. The two
  are different risks — a deleted branch can take unmerged commits with it, while a deleted tag is
  recovered by re-tagging the same SHA.

  Tag deletion is now allowed only when every deleted ref is spelled out as `refs/tags/`. The
  explicit form is the operator stating intent, so the ambiguous shorthands stay blocked: `-d`,
  `--delete <name>` and `:<name>` all still fail, as does any refspec touching `refs/heads/` —
  including a mixed push that would delete a tag and a branch together. Falsified by reverting the
  guard and observing the two allow-cases turn red. Hook tests: 42, up from 37.

## [2.5.0] — 2026-09-07

Two sources: the GopherCon Latam 2026 workshop material (concurrency + modern Go testing) and the
`skill-optimizer` standard from the skills.danicat.dev catalogue.

### Added

- **Go concurrency rules for the defects `-race` cannot see.** Transaction races (check-and-act
  split across two critical sections), lock ordering by stable id, never holding a mutex across
  I/O, cloning before returning references to guarded state, the `Locked` suffix with
  `+checklocks`, result channels buffered to sender count, `defer` placed at acquisition,
  `errgroup` closures using `gctx` rather than the outer context, and atomics limited to a single
  read-modify-write. A data race is caught by the race detector; a transaction race has every
  access synchronised and the sequence wrong, so a green `-race` run is not evidence against it.

- **A `Concurrency Tool Fit` table** naming the right primitive per problem and the
  overengineering signals — an actor where a mutex suffices, a pipeline whose stages relay values,
  `errgroup` where no goroutine returns an error. This is CD2 expressed in Go primitives, wired to
  one MINOR review flag.

- **Modern Go testing rules**: no `time.Sleep`, test-scoped contexts, cleanup registered at
  acquisition, `b.Loop` with `b.ReportAllocs()`, `benchstat` over `-count=10` runs rather than
  eyeballed single runs, fuzz corpus discipline (diverse seeds, `t.Skip` for out-of-domain input,
  panic-safety separated from property targets, committed crash files), `fstest.TestFS` and
  `iotest.TestReader` contract tests, deterministic failure stubs, and goroutine-leak assertions
  around a close-once-plus-drain `Stop`.

- **A toolchain capability table in `go.md`, carrying no version numbers.** Each rule states its
  invariant; the mechanism is selected by a `go doc` detection command with a named fallback. Three
  of the five version claims in the source material were wrong — `T.Context` is Go 1.24 rather than
  1.21, `T.ArtifactDir` is 1.26 rather than 1.24, and `synctest.Run` was the 1.24 experimental
  spelling, replaced by `synctest.Test` at GA in 1.25 and removed in 1.26. A rule naming
  `synctest.Run` today produces code that does not compile. An exit code does not rot the way a
  version number does.

- **`references/prose-standards.md`** — a nine-row catalogue of AI tells for agent-authored prose,
  run as an editorial pass by `/handoff` and `/release-management` and carried as one NIT row in
  the Reviewer. It applies to docs, PR bodies and CHANGELOG entries, never to code comments, which
  the stricter why-not-what rule already governs. It is not a gate: prose quality has no exit code.

- **`allowed-tools` on the two genuinely read-only skills**, `checkcomments` and `quality-gate`,
  both scoped to `[Bash]` since each shells out without mutating state. `technical-analysis` and
  `business-analysis` were considered and excluded — both write an HTML file, so annotating them
  read-only would have broken their contracts.

- **Two wiring checks in `validate-wiring.py`**: every skill named in the routing table resolves to
  a real skill, and every skill description carries at least one trigger phrase. Both were verified
  by breaking them, observing the failure, and restoring.

### Changed

- **Trigger phrases now live in one place.** They were stored twice — the routing table in
  `CLAUDE.md` and each `SKILL.md` description — and all 23 pairs disagreed. Nine skills carried
  zero phrases in their own description while the routing table listed 5 to 16 each, so
  `security-review` was reachable by "threat model", "auth bypass" and "CVE" only through a file
  that skill discovery never reads. Descriptions are now the source of truth and the routing table
  lists task to skill, which removes roughly 940 tokens from every session in every project.

- **Sleep-based tests now block.** `qa.md` stated "no real sleeps" inside a non-blocking test-quality
  section. That clause moved into the blocking audit block as **timing-coupled test**, so one rule
  owns the defect at one severity. **This fails suites that pass today** — a test whose correctness
  depends on wall-clock duration proves the machine was fast enough, and that is the flakiness this
  Harness keeps paying for. Probabilistic failure injection joins it as a blocking finding.

- **Every PR opens as a draft** and is promoted with `gh pr ready` once its review returns no
  findings, on both the delivery path and the hotfix path. On the hotfix path promotion is gated on
  the existing single review pass; that pass was not converted into a loop.

### Fixed

- **`write-a-skill` required a tool that cannot run.** It made SkillSpec a completion condition and
  allowed skipping it only when "not installed". The binary here is installed and cannot execute —
  an arm64 build on an Intel host. The condition now covers "cannot execute" and names the
  fallback.

- **Nine pointers to files that do not exist.** Seven skills advertised `skill.spec.yml` and
  `deps.toml` as a machine-checkable contract; two more referenced them from Rules bullets. No such
  file exists in the repo, they are gitignored, and the generator cannot run. The sentence claiming
  Claude never loads them was itself loaded on every invocation of those skills.

- **`write-a-skill` enforced rules that most skills broke.** The "Use when" prefix was required and
  9 of 23 skills did not use it; trigger phrases were capped at 2–5 and 13 of 23 exceeded it, up to
  10. Both rules were retired in favour of the Tier 1 token budget, which is now checkable.
  `rote`'s description also lost the imperative it duplicated from its own body.

### Known limitations

- The fallback named in `write-a-skill` is shallower than SkillSpec. `validate-wiring.py` checks
  link resolution and trigger-phrase presence; it does not check behavior contracts, implicit
  dependencies, or prose density. A skill authored after this release clears a weaker bar than the
  skill file promises.

- `business-analysis` still hard-codes Brazilian Portuguese output. Parameterising it was planned
  and deliberately not shipped: it is a maintainer question about intended behaviour, and closing it
  by picking a default is the author answering a question that was not theirs.

## [2.4.3] — 2026-08-31

### Fixed

- **`test-git-hooks.sh` was testing the machine, not the hook.** `run_hook` prepended the stub
  directory to the *caller's* `PATH`, leaving the real binaries reachable further down — so every
  case asserting a tool is absent silently depended on that tool not being installed. The suite was
  green until `jscpd` was installed on the author's machine, then failed nine assertions for a
  reason with nothing to do with the hooks. It now runs against `<stubs>:/usr/bin:/bin`, which
  carries git, python3 and the coreutils the hooks need while keeping anything from
  `/usr/local`, `/opt/homebrew` or an npm prefix out of reach unless a fixture stubs it explicitly.
  Verified green both with `jscpd` installed and with it hidden, and falsified by reverting to the
  caller's `PATH`.

- **`install.sh --dry-run` printed `npm install -gjscpd`** — a copy-pasteable command missing its
  space. The real install path was always correct; only the dry-run message was wrong.

### Changed

- **The engineering standards are no longer `@`-imported by the repo's own `CLAUDE.md`.** Anyone
  who installed the devkit already has that identical file imported globally, so working on the
  devkit itself loaded ~6,560 tokens of it twice per session. The repo file now points at the
  canonical path and tells an uninstalled contributor how to get it. This changes nothing for any
  other repository, where the file was only ever loaded once.

- **Both install routes documented as first-class, with their difference stated honestly.** A
  Claude Code plugin cannot write to `.git/hooks/` and cannot ship a `CLAUDE.md`. The skills and
  agents restate inline the rules they depend on, so the plugin route works correctly standalone —
  what it does not carry is the repo-wide contract (Coding Discipline, Proportionality, Security
  Defaults, and the objectives that break ties). The README now says so and gives the three lines
  that add it, alongside `install.sh` for a machine configured end to end. Neither route is going
  away.

- `marketplace.json` still described an 11-agent pipeline without the Plan Reviewer.


## [2.4.2] — 2026-08-31

### Changed

- **`reviewer.md` audited against its own new rule** — *additions must earn their tokens* — after it
  grew 2,894 → 5,972 tokens in one release. It loads on every review, so that growth was the
  session's worst token regression and had not been audited itself. Now 5,614: **358 tokens removed,
  zero rules removed.** Verified identical before and after: every PE/RD/CD identifier, all six hard
  gates, all nine security deep-dive sections, the scoring bands and the output block.

  What went, all of it duplication or prose restating a rule stated elsewhere: the Language-Specific
  section restated the specialist mandate and version policy that live in the language file the
  Reviewer is about to load (now a pointer plus the two severities the language file does not
  assign); the Design & Durability closing paragraph restated the slop/overengineering table twelve
  lines above it; the Reuse section restated the `jscpd` command that `quality-gate-reference.md`
  owns; and the Principal Engineer Standard and Correctness procedure were compressed without losing
  a property, a step, or a severity.

  What deliberately stayed: the three lines in the closing `Rules:` block that repeat the cost test,
  the linter rule and the idiom rule. Terminal repetition of the governing constraint is
  load-bearing for adherence, and trading that for ~90 tokens is the wrong side of quality-over-speed.


## [2.4.1] — 2026-08-31

### Fixed

- **The duplication scan was reading `.git/`.** jscpd's ignore list omitted it, so git's own
  sample hooks were counted as duplication — noise in the debt report, and a polluted denominator
  under every percentage the gate prints. Found by running the gate end-to-end against real jscpd
  output rather than the hand-written report fixtures the suites use: the stubbed tests prove the
  attribution logic and the hook's wiring, but they stub the invocation itself, so an ignore-list
  defect is structurally invisible to them. That limitation is now stated in the suite instead of
  left to be rediscovered.


## [2.4.0] — 2026-08-31

### Added

- **Duplication attribution — pre-existing debt no longer blocks a push it did not cause.**
  A repo-wide percentage answers the wrong question: on any codebase with history it is dominated
  by debt the current change never touched, so the gate either fails on day one (and gets disabled,
  taking the real finding with it) or is set so loose it never fires. `git-hooks/dup-attribution.py`
  now splits jscpd's clones by *who wrote them*, **line-level, not file-level**: a duplicated line
  counts against the delivery only when it lies in a range the diff actually added, so touching one
  function in a 900-line legacy file does not make its other clones yours. Introduced duplication
  blocks; pre-existing is reported as debt to route to a follow-up. With no merge-base the gate says
  `ATTRIBUTION UNAVAILABLE` and gates everything — loud, never a silent skip.

- **Blast radius became a measurement instead of a guess.** It is the number the whole delivery is
  sized and split on, and it was previously one line in the codebase map. Now: enumerate with
  find-references rather than estimate, one line per caller (`file:line — what it assumes — does the
  change hold?`), one hop past the direct callers for anything changing an error value, nil-ness,
  ordering or type width, and **the non-code callers counted too** — serialized payloads, DB
  columns, API consumers, generated clients, dashboards, alert queries, which `find-references`
  structurally cannot see. It becomes a table in the delivery file, rows in each story, a verified
  check in the Plan Reviewer (PR9, now MAJOR — *verify it, do not read it*), and the second step of
  the Reviewer's correctness procedure.

- **PR sizing, because review is where defects are actually caught.** Reviewer effectiveness
  collapses with diff size for an agent exactly as for a human: past a few hundred lines reading
  becomes skimming, and the resulting approval means nothing. Manifest rows now carry a
  `Projected diff` and are sized ≤ 200 lines (target) / 400 (soft ceiling) / 800 (hard — split, not
  justified). The Plan Reviewer gains PR11 for stories that cannot be reviewed at their planned
  size, and `/pr-review` measures the diff **first** and reports > 800 as a finding rather than
  absorbing it silently. Mechanical bulk mixed with logic is a finding at any size — 40 lines of
  logic inside 600 mechanical ones is the worst diff there is, and worse than either half alone.

- **One story, one branch, one PR, one review.** Story branches were optional and had no PR of their
  own; a whole delivery arrived as a single unreviewable diff. `feat/{key}-{story-slug}` is now the
  default unit of review, cut from the release branch with its own PR into it, where `/pr-review`
  runs with that story's ACs, Test Case table, Reuse Map and Blast Radius in context — the review
  with the tightest spec and the smallest diff. The release PR to `main` is the second review with a
  different job: cross-story duplication and drift from the plan, which no story review can see.
  Merges are `--no-ff` so each story stays legible as a unit, and the delivery can be read commit by
  commit instead of reconstructed from one giant merge.

- **`install.sh` installs the gate tools.** `jscpd` ships via npm, so it cannot ride the system
  package manager list. `--check` now reports it, and the installer offers it. Absent, the hook says
  UNENFORCED rather than blocking — a hook that dies on a fresh machine gets uninstalled, and that
  costs every gate rather than one.

### Changed

- **Every language file reaches Go's bar.** Go had a `Structure and Idiom` section with a named
  authority chain (Uber Go Style → ardanlabs → Effective Go); the other ten had nothing, so the
  devkit was measurably better at Go than at Java, and better at backend than frontend. All eleven
  now carry an authority chain and an idiom table: **Java** Effective Java 3e → Google Java Style;
  **TypeScript** Google TS Style Guide → `typescript-eslint` recommended-type-checked; **React**
  react.dev Rules of React → Testing Library principles; **Next.js** App Router docs (Server
  Components + caching); **PHP** PER Coding Style 2.0 → PHPStan level 9; **Rust** Rust API
  Guidelines → `clippy::pedantic`; **Kotlin** Kotlin Coding Conventions → Now in Android;
  **Flutter** Effective Dart; **htmx** htmx docs → *Hypermedia Systems*; **HTML/CSS** WHATWG →
  WAI-ARIA APG. `htmx.md` also gained the Linting Commands section it had been missing.

- **`go.md` deepened well past the others** (69 → 155 lines), with sections the file did not have at
  all: **Concurrency** (goroutine ownership, context threading, `errgroup` fan-out, channel
  direction, mutex placement, bounded work, `goleak`), a Go-specific **Security** table
  (constant-time comparison, `html/template` vs `text/template`, `ReadHeaderTimeout`/Slowloris,
  `MaxBytesReader`, `filepath.Clean` **plus** a containment check, zip slip, SSRF via a guarded
  `DialContext`, TLS `MinVersion`, `exec.Command` without a shell, gosec G115 narrowing conversions,
  JWT algorithm assertion), **Performance and Allocation**, **Testing Idiom** (`t.Parallel`,
  `t.Helper`, `httptest`, golden files, fuzz targets, `-race` always), **Module and Build Hygiene**,
  and **Observability**. 26 new review flags with severities. Lazy loading means this costs nothing
  to a story in another language.

- **Specialist mandate + version policy, in every language file and in the Coder and Reviewer.**
  For a story's language the agent is a specialist, not a generalist transliterating another
  language's habits — code that runs but that the language's own community would reject at review is
  a defect. Target the current stable release, confirmed via context7 rather than from memory; when
  the project pins an older version, code to *that* version's idiom and say so at handoff, because
  an API newer than the pin is a defect here, not an improvement. Libraries may be updated when the
  story needs it and the change is non-breaking; a major-version bump is its own story. The Reviewer
  flags use of a post-pin API as MAJOR — it builds on the author's machine and fails on the pinned
  toolchain.

- **Lazy language loading stays one file, and the stale figure is fixed.** The files are now 60–90
  lines (was "~45"), and the full set is ~790 — so loading one to use one is worth restating: the
  Coder and Reviewer load exactly the language in play, never the index.

- **CLAUDE.md opens with what the Harness optimises for**, priority-ordered, as the tie-breaker when
  two rules collide: confidence → production-ready → airtight plans → readability → language best
  practice → scalable and secure → token efficiency. Token efficiency is last deliberately: it is a
  constraint on *how* the other six are achieved, never a reason to skip one. Additions to that file
  must earn their tokens against one of the seven.

### Testing

- New suite `test-dup-attribution.sh` (11 assertions), wired into CI. It proves the split in both
  directions — a clone the delivery wrote blocks, an identical clone it did not does not — plus the
  line-level case that decides whether the gate is usable at all: a clone sitting in a file the
  delivery *did* touch, at lines the diff never went near, must not block.
- `test-git-hooks.sh` 25 → 27, rewritten for the new contract: the hook's job is now to honour the
  attribution verdict, and both directions are proven, on fixtures that are real git repos.
- Every assertion in both suites was falsified before commit — attribute-everything-to-debt,
  treat-everything-as-introduced, file-level instead of line-level, threshold never compared,
  no-baseline gating nothing, unreadable report passing, verdict ignored, gate nested inside the Go
  block. Each break was caught by the assertion written for it.


## [2.3.0] — 2026-08-31

### Added

- **Codebase discovery before architecture** (planning Phase 0.5). The Architect used to design
  from the PRD alone — as if the repository were empty — which is where duplicated components
  originate: a plan that never saw the existing rate limiter specifies a new one, and no gate
  downstream can compare the two. A read-only `haiku` pass now writes
  `docs/deliveries/{key}/codebase-map.md` first: blast radius · reusable symbols · **prior art**
  (the near-miss is the duplication risk) · conventions · extension points · contracts in force ·
  test conventions, every entry cited `file:line`. Greenfield repos record the empty result
  rather than skipping — "nothing exists yet" is a fact the plan needs stated, not inferred.

- **Reuse Map in the delivery file.** Every planned component now carries a decided row —
  `reuse: file:line` / `extend: file:line` / `new:` with the closest existing thing named and why
  it does not fit. A `new` with no citation is unjustified: "nothing similar exists" is a claim
  about the codebase and needs the same evidence as any other. The Scrum Master copies the
  relevant rows (plus the layer's convention exemplar) into each story, so the Coder is told what
  to reuse instead of being left to search for prior art on her own.

- **Plan Reviewer agent — Priya** (`agents/plan-reviewer.md`, `sonnet`, planning Phase 2.5).
  `/grill-me` interrogates a plan from inside the context that wrote it and never opens the
  repository, so a plan could survive it intact and still specify a component that already
  exists, an interface whose real signature differs, or an AC with two readings — each cheap
  here and expensive after the Coder has built to it. Priya is a fresh reader **with the
  codebase open**, and she runs *before* human validation: PR1 already exists · PR2 reuse not
  declared · PR3 contradicts existing code · PR4 convention breach · PR5 ambiguous AC (CD7 caught
  at plan time) · PR6 unfalsifiable Test Case row · PR7 untraced requirement · PR8 decision
  deferred into code · PR9 blast radius unstated · PR10 not independently testable. Any MAJOR
  returns the plan to the Architect; max 2 rounds, then the remainder goes to the human as
  questions rather than looping.

- **Duplication gate, ≤ 3%, all stacks.** `jscpd --threshold 3 --min-lines 8` in `pre-push`
  (language-agnostic, before any per-stack gate), in the QA gate list, in the story Definition of
  Done, and as a Reviewer hard gate. A perfect duplicate lints clean, types clean and covers
  clean — no other sensor in the harness can see it, and no reviewer reliably reads two files at
  once, so it surfaced only as rework weeks later. jscpd owns the comparison itself (it exits
  non-zero on the threshold), so this hook has no percentage to print-but-never-compare — the
  failure mode the 2.2.1 coverage gates were written to close. Per-repo tuning belongs in a
  committed `.jscpd.json`; loosening the hook's flags is not tuning. Missing tool WARNs rather
  than blocking, matching every other optional tool here.

- **PR review as the pipeline's terminal step.** `/pr-review` existed but no pipeline ever called
  it, and the story-scoped Reviewer never sees the delivery as one diff — so cross-story
  duplication and drift from the plan were structurally invisible. `/task` and `/multi-agent` now
  run it on the PR they open. It gained a **Gaps block** (posted as a general comment, since it
  has no line to attach to): unimplemented ACs · spec drift · missing Test Case rows · Reuse Map
  departures · duplication % · untraced changes.

### Changed

- **The Reviewer now receives the acceptance contract**, not just the diff. Both pipeline loops
  dispatched it with "full code, language-specific checks" — no story, no ACs, no delivery file —
  which silently fired the Reviewer's own escape clause and disabled CD1, CD3 and CD7 on every
  run. That is how a diff that builds the wrong thing scores 8/10. It now gets the story, the
  Reuse Map, and `codebase-map.md`, and states explicitly which checks are disabled if they are
  ever missing.

- **Correctness became a procedure instead of a one-line list.** It had ~40 lines of security
  checklist against a single line for logic. Now five ordered steps: trace every AC to a
  `file:line` and read that path · read the existing callers of every changed exported symbol ·
  check the diff against the delivery file's data-flow diagram · walk the boundaries (empty, zero,
  one, max, one-past-max, nil, duplicate, out-of-order, concurrent) · follow one error to its exit.

- **The Reviewer reviews at a principal-engineer bar, in any language** — *would I own this in
  three years, after the author has left and the requirements have moved twice?* Priority order
  **correct → legible → durable → small**, judged in the code's own idiom rather than another
  language's habits. New `Reuse & Duplication` (RD1–RD6) and `Design & Durability` (PE1–PE14:
  mixed abstraction levels, responsibility sprawl, leaky abstractions, temporal coupling, boolean
  parameters, primitive obsession on invariants, shared mutable state, hidden side effects,
  context-stripped errors, untestable seams, deep nesting, what-comments, invented conventions,
  speculative generality) categories, mirrored into the `/pr-review` checklist.

  **Slop and overengineering are symmetric findings** — a copy-pasted block and an interface with
  one implementation are both filed, because both ship "for flexibility" and neither is flexible.
  And strictness is not volume: every finding must pass the **cost test** (name the future change
  it makes harder, or the concrete way it breaks), style the linter owns is never a finding, and a
  category with more than ~5 findings reports the 3 that matter plus the pattern behind the rest.
  Twenty nits bury three MAJORs, and a review nobody finishes reading changes nothing.

### Testing

- `test-git-hooks.sh`: 19 → 25 assertions. The duplication gate is proven to block above
  threshold, to pass a clean repo, to warn (not block) when jscpd is absent, and to run outside
  any stack block. Each was falsified before commit — swallow the exit code, force a failure,
  make the missing-tool branch block, and nest the gate inside the Go block; every break was
  caught by the assertion written for it.


## [2.2.1] — 2026-08-31

### Fixed

- **Coverage gates that could not fail.** `pre-push` announced "tests + coverage" for Rust,
  PHP, Java (Maven and Gradle) and Kotlin and then compared nothing — the threshold existed
  only in `quality-gate-reference.md`. Five languages had a declared minimum and a sensor
  incapable of enforcing it, which reads as green. Each now parses a real number and blocks
  below it: Rust ≥85% via `cargo tarpaulin`, PHP ≥80% from `--coverage-text`, Java ≥85% from
  JaCoCo's csv, Kotlin Android ≥85% from Kover's xml (one parser — Kover emits JaCoCo's shape).

  The same hole one step later: Go and Flutter *did* compare their numbers but passed silently
  when the number came back empty. `coverage_gate` now refuses an unmeasured gate outright.
  Flutter's percentage extraction also moved off `grep -oP`, which BSD grep has no PCRE for and
  this hook ships to macOS.

  Where the measuring tool is absent entirely the hooks still WARN rather than block — the
  file's existing convention for `govulncheck` and `cargo-audit` — but the warning now says
  UNENFORCED out loud instead of printing nothing.

- **Android projects on the Kotlin DSL got no Gradle gates at all.** Both hooks detected Android
  with `grep 'android {' build.gradle`, which fails on a `build.gradle.kts`-only project. In
  `pre-push` the inverted copy of that test then routed such a project into the **Java** branch,
  where `jacocoTestReport` is not a registered task; in `pre-commit` the Java block correctly
  excluded it and the Kotlin block never claimed it, so nothing ran. One `is_android_gradle`
  helper per hook now checks both DSLs.

- **`/handoff` never wrote the one section meant to outlive the delivery.** CLAUDE.md and
  `coding-pipeline/references/progress-file.md` define `PROGRESS.md` as
  Done/Failed/Current State/Next/**Lessons**, and assign `Lessons` to `/handoff` explicitly.
  The handoff skill's schema line and its own divergent copy of `progress-file.md` both stopped
  at `Next`, so the cheapest cross-session memory the harness has was specified everywhere and
  written nowhere. The skill now requires it, and the mirror carries the section plus the
  precedence header the `engineering` mirror already uses (canonical wins on conflict).

### Added

- **`.github/scripts/test-git-hooks.sh` — 19 assertions across `pre-commit` / `pre-push`.**
  CI ran shellcheck and `bash -n` over these files, proving they parse, never that they gate.
  Both defect classes above survive a syntax check. Fixtures stub every external the hooks shell
  out to, so a case exercises the hook's own logic and not the machine's toolchain; each
  language is asserted below its minimum, at it, and — where the number is parsed from tool
  output — with it unreadable. Wired into the `hooks` CI job.

  Written RED-first against the unfixed hooks (11 failures reproducing both defects), then every
  fix falsified in turn: the `.kts` arm removed from each helper, `coverage_gate`'s comparison
  deleted, its empty-value guard deleted, and the Kover xml parser stubbed out — each break
  observed to fail exactly the assertions that encode it, then restored.

## [2.2.0] — 2026-08-30

### Added

- **Go reference gained a Structure and Idiom table** — error inspection with `errors.Is` /
  `errors.As` rather than string matching, concrete types or generics instead of
  `interface{}` / `any`, the `cmd/` · `internal/` · `business/` · `foundation/` layout, the
  preferred dependency set, package naming, safe zero values, `init()` avoidance, and the
  reflection restriction. The file already named Uber Go Style and ardanlabs/service as its
  authorities but carried none of the structural rules those authorities are consulted for.

- **Next.js reference gained a bundle-growth review flag** (`@next/bundle-analyzer`).

  Both gaps were found by diffing a real operator's personal `CLAUDE.md` against the shipped
  references: 52 per-language rules were compared, and these six were the only ones the devkit
  could not account for. They are the reason a personal standards file could not simply be
  replaced by the devkit `@include` — the rules load on demand now, so it can.

## [2.1.1] — 2026-08-30

### Fixed

- **`destructive-guard` blocked legitimate commands.** Two checks matched a substring appearing
  anywhere in the command rather than the command's structure, and both fired during real use:

  - The force-push check scanned the whole line for a space-plus sequence, so a push followed by
    `&& echo 1 + 2` was refused over an unrelated plus sign. The check now extracts only the
    `git push` invocation, cut at the first `;`, `&`, or `|`, and inspects that segment. The same
    fix stops a `-f` belonging to a *later* command in the line from reading as a force push.
  - The DDL check matched `DROP TABLE` anywhere, so grepping for that string in a migrations
    directory was refused for reading about DDL rather than running any. It now also requires a
    database client (`psql`, `mysql`, `sqlite3`, `mongosh`, and similar) in the command.

  Precision is not a nicety for a guard: one that fires on safe commands trains the operator to
  disable it, and a disabled guard blocks nothing at all. Both false positives were found by the
  guard blocking this session's own tool calls.

- Coverage widened while tightening: the short `-f` flag, a force refspec (`+branch`), and a
  delete refspec (`:branch`) are now caught, none of which the previous `--force`-only match
  detected reliably.

  Seven test cases added (37 total), each falsified — every check removed in turn, the suite
  observed to fail on its own assertion, then restored. One mutation confirmed the segment
  extraction is load-bearing: scanning the whole line again made `rm -rf ./build` trip the
  force-flag check.

## [2.1.0] — 2026-08-30

### Added

- **Change Discipline is now a review sensor, not just prose.** Coding Discipline rules 1–3
  and 6 had no enforcement path: nothing in the review chain ever failed a diff for scope
  creep, so "surgical changes" was aspirational. `coding-pipeline/references/change-discipline.md`
  defines CD1–CD7 — untraceable change, single-use abstraction, unrequested surface,
  unreachable-state handling, pre-existing dead code deleted unasked, self-inflicted orphan,
  silently-resolved ambiguity — each with a severity for both consumers and a worked ❌/✅
  pair. The operational test: every changed line must trace to a sentence of the request.

  Wired into all three review paths: `coding-pipeline:reviewer` (new review category),
  `pr-workflow`'s `review-checklist.md` (mirrored table), and `engineering:code-review-gate`,
  whose Reviewer payload now carries **the original request verbatim** — without it CD1, CD3,
  and CD7 are unjudgeable, and the reviewer is told to say so rather than infer intent from
  the diff under test.

- **Proportionality section in `CLAUDE.md`** — the standards previously read as uniformly
  "non-negotiable" with no guidance for a typo fix, so ceremony got applied by feel. Now
  explicit: ceremony scales with the change, standards never do. Security defaults, quality
  gates, spec-first discipline for behaviour changes, CD1–CD7, and never-merge-to-main apply
  at every size; the four lanes (Trivial → inline spec-first → `/task` → `/multi-agent`)
  scale artifacts. The lane is stated before starting; an unstated lane defaults to the
  heavier one. Lanes do not loosen skill routing.

- **"Is the Harness working?" section in `CLAUDE.md`** — five signals countable from artifacts
  the devkit already produces (scope-creep findings, question timing, rework, sensor escape,
  test honesty), with an explicit anti-Goodhart clause: they are human-read diagnostics, never
  targets and never a gate. A stretch of healthy readings is licence to remove ceremony.

### Changed

- Coding Discipline rules 2 and 3 carry their operational tests inline, pointing at the CD ids.

## [2.0.0] — 2026-08-30

### Changed — BREAKING

- **`bmad_v6` plugin renamed to `coding-pipeline`.** The pipeline used BMAD v6 as its
  starting point, but it has diverged far enough that the name was actively misleading:
  delivery worktrees and release branches, spec-first falsification instead of TDD, a
  per-agent model-tier table, an independent Reviewer/Stress/Verdict chain, and a Tuner and
  DevOps stage that BMAD has no equivalent of. The name now describes what the plugin is
  rather than where it came from.

  Namespaces move with it: `bmad_v6:coder` → `coding-pipeline:coder` (all 18 agents), and
  `/bmad_v6:<skill>` → `/coding-pipeline:<skill>` (all 6 pipeline skills).

- **Two pipeline skills renamed to remove the stutter** the new plugin name introduced:
  - `multi-agent-coding-pipeline` → `multi-agent` (`/coding-pipeline:multi-agent`)
  - `task-coding-pipeline` → `task` (`/coding-pipeline:task`)

  `analysis`, `planning`, `architecture`, and `bug-fix` are unchanged.

- **`references/bmad-artifacts.md` → `references/pipeline-artifacts.md`.** Same schemas and
  handoff contracts; the artifacts were never BMAD's.

- Marketplace and plugin descriptions rewritten to drop the BMAD framing, and the demo
  asset `assets/pipeline-ui.html` relabelled (its `bmad-*` CSS classes are now `plan-*`).

### Added — session sensors (deterministic, no model in the loop)

Ideas mined from [affaan-m/ecc](https://github.com/affaan-m/ecc) and adapted to this harness
rather than imported. ECC's catalog breadth was deliberately not taken; only the mechanisms that
close a gap the devkit already had were.

- **`destructive-guard.sh`** (PreToolUse → Bash) blocks force-push, remote branch deletion,
  `reset --hard`/`clean -fd` on a checked-out mainline, recursive deletes aimed at `/` or `$HOME`,
  `curl | sh`, `chmod 777`, and `DROP`/`TRUNCATE` issued from the shell. "A delivery ends in a PR,
  never a rewritten remote branch" was a Guide with no Sensor behind it; now it has one.

- **`secret-write-guard.sh`** (PreToolUse → Write/Edit) blocks writing a recognisable live
  credential into the tree. `env-guard` covered reading secrets; nothing covered writing one.
  Only provider-specific high-entropy prefixes are matched — a generic `password\s*=` rule would
  fire on documentation and fixtures, and a guard that cries wolf gets switched off.

- **`session-tracker.sh` + `delivery-gate.sh`** (PostToolUse / Stop) record which source files
  changed and whether any test, lint, or type-check ever ran, then refuse to call the session done
  when code changed and no gate did. CLAUDE.md already required `/engineering:code-review-gate`
  after every coding task; that requirement held only when the model remembered it.

- **Hook profiles.** `DEVKIT_HOOK_PROFILE=off|standard|strict` and
  `DEVKIT_DISABLED_HOOKS=<id>,<id>`. `strict` makes `delivery-gate` block — but only once per
  session, because a Stop hook that blocks forever traps the operator rather than the mistake.

- **`.github/scripts/test-hooks.sh`** — 30 behaviour assertions covering both directions for every
  guard (blocks what it must, stays out of the way otherwise) plus malformed-payload fail-open.
  Every case was falsified: the guard's logic was removed, the suite observed RED, then restored.
  Two delivery-gate tests were rewritten during that pass — they asserted only an exit code, and
  a warn and a clean pass both exit 0, so deleting the logic left them green.

- **`.github/scripts/validate-wiring.py`** — walks marketplace ↔ plugin manifests, hooks.json ↔
  scripts, every in-repo markdown link and path reference, and every `plugin:agent` reference.
  Each is a file pointing at another file that nothing executes at authoring time, so a rename
  breaks them silently. Both scripts run as CI jobs.

### Fixed

- **`env-guard.sh` had stopped blocking anything.** It read `file_path`/`command` from the top
  level of the hook payload only, while Claude Code sends them nested under `tool_input`. Every
  `.env` read had been passing the guard. Payload access now goes through a shared
  `hook-lib.sh` helper that accepts both shapes, and the regression is covered by six assertions.

- **Five `SKILL.md` files linked to `skill.spec.yml` and `deps.toml` as clickable relative
  links.** Both are git-ignored skillspec artifacts, so the links were dead in every clone and
  install. They now read as plain backticked filenames, matching how `pr-workflow`'s skills
  already referenced them.

- **`install-global.sh` copied `references/*.md` with a flat glob**, which would have shipped the
  new per-language index without the files it points at.

### Added — machine bootstrap

- **`install.sh` at the repo root.** One command takes a bare machine to a configured setup:
  detect the OS (macOS, Linux, WSL) and architecture, pick the package manager (Homebrew, apt,
  dnf, yum, pacman, zypper, apk), install what is missing, resolve the source tree, copy the
  devkit into `~/.claude`, wire the hooks, and record the installed commit. Flags: `--check`
  (report only, writes nothing), `--yes`, `--no-deps`, `--dry-run`, `--home DIR`.

  Re-running is the expected case, not the exception. The installed commit is recorded in
  `~/.claude/devkit/install-state.json` and compared against the source commit, so a second run
  reports "up to date" instead of redoing work. When run from inside a checkout it uses that
  checkout and fast-forwards it if it is behind its remote — but never touches a tree that is
  dirty or has diverged, because resolving that is the operator's call, not an installer's.
  Run from outside a checkout, it clones to `~/.local/share/claude-devkit`.

  It does not pipe anything into a shell. The devkit's own `destructive-guard` blocks
  `curl | sh`, and an installer that breaks its own rule is not worth shipping: the Claude Code
  installer is fetched to a file, its path shown, and executed only after confirmation — and
  `npm` is preferred where available so nothing is downloaded at all.

- **`wire-claude-settings.py`.** The hook wiring used to be printed as JSON for the operator to
  paste by hand, which meant a machine could have every guard installed and none of them active.
  It is now merged into `~/.claude/settings.json` directly, with the hook graph read from the
  plugin's own `hooks.json` so the two cannot drift.

  The merge is conservative because that file holds the operator's permissions and model config:
  unrelated keys and non-devkit hooks are preserved, devkit entries are replaced rather than
  appended (re-running never double-registers a hook), entries pointing at scripts the devkit no
  longer ships are dropped — which is what heals the `bmad_v6` → `coding-pipeline` rename — and a
  `settings.json` that is not valid JSON aborts the install instead of being overwritten.

- **claude-mem wired into the bootstrap.** [claude-mem](https://github.com/thedotmack/claude-mem)
  persists context across sessions, which is the same Memory leg `PROGRESS.md` serves from the
  other end: `PROGRESS.md` is the deliberate record a pipeline writes at each checkpoint,
  claude-mem compresses and replays the conversation itself. Installed with
  `npx claude-mem install` rather than a global npm install, because its own docs are explicit
  that the global install does not register its hooks.

  Treated as optional throughout: a preflight gates on Node >= 20 and `npx`, an already-installed
  copy is left alone, `--no-claude-mem` opts out, and a failure warns instead of aborting — a
  third-party tool must never take the devkit install down with it. The preflight is a separate
  function from the install so the gating is testable without a network call.

- **`install.sh` verifies its own work.** After the copy, it asserts every shipped hook script is
  referenced by `settings.json` and fails loudly otherwise. Staging the scripts and activating
  them are separate steps, and a machine with all seven guards on disk and none referenced is a
  silent failure worth catching.

- **`.github/scripts/test-install.sh`** — 20 assertions against a throwaway `HOME`, covering the
  merge semantics, the platform detection helpers, `--check` making no changes, the state file,
  and the up-to-date path. All 18 mutations were observed RED before the suite was accepted.

  Three defects surfaced during that falsification pass and were fixed: `install.sh` wired the
  hooks a second time after `install-global.sh` had already done it (dead duplication, now a
  verification step); sourcing `install.sh` leaked its `set -euo pipefail` into the test shell, so
  a failing assertion aborted the suite instead of reporting; and `detects_os` put a
  `$(detect_os)` call inside its own failure message, where the command substitution reset `$?`
  before it could be asserted — the test could not fail.

### Removed

- **`plugin.sh`.** A thin wrapper around `claude plugin marketplace add` / `install`, which is
  done directly in Claude Code. The README documents those two commands for anyone who prefers
  the plugin manager; the installer deliberately stays out of it.

- **`assets/pipeline-ui.html`.** Nothing referenced it, it re-implemented the agent personas as
  inline prompt strings that had already drifted from `agents/*.md`, and it called
  `api.anthropic.com` directly from a browser page — a shape this devkit tells people not to
  ship. Recoverable from history if it is ever wanted back.

### Changed — token and validation

- **`references/language-rules-reference.md` (343 lines, 11 languages) split into
  `references/languages/<language>.md`.** Agents were already told to "load only the section for
  the story's Language", but a section of one file costs the whole file — ~340 lines to read ~40.
  Each language file now repeats the test rule, the context7 rule, and the frontend-hardening
  rule so a single-file load is self-sufficient; the old path is now a 40-line index.

- **Architect gained a brownfield spec-mining step.** When a delivery modifies existing code, the
  behaviour it has today is an unwritten spec, and the Test Case table only covers what is being
  added — so anything the change silently alters is untested by construction. The architecture now
  inventories current observable behaviour with its callers and a Preserve/Change/Drop
  disposition, and folds it into the frozen table (Preserve rows become characterization rows and
  still need a falsifying break; Change rows need two entries; Drop rows need the caller search).

- **Verdict gained a five-axis self-check** — Evidence, Traceability, Independence, Residual risk,
  Actionability — with the rule that any axis below 5 must name the specific gap. A verdict is the
  one artifact nobody downstream re-checks. Evidence or Independence below 3 blocks PRODUCTION
  READY; Traceability below 3 is NOT READY.

- **Loop Integrity added to `quality-gate-reference.md`**, applying to every fix loop: the verifier
  may never be moved to reach it (lowering a coverage threshold, adding `skip`, weakening an
  assertion, downgrading a lint rule, editing a frozen Test Case row to match the code, widening a
  type to `any` — all blocking defects, not fixes); an iteration whose failing test, gate, and
  message are identical to the previous one stops the loop instead of spending the budget; and
  compaction happens at story boundaries, never between a story's dispatch and its Verdict.

- **`PROGRESS.md` gained a `Lessons` section** — the only part meant to outlive the delivery. A
  rule plus the evidence that produced it, project-scoped, deleted when it turns out to be wrong.

- The Bug-Fix Loop Protocol's "tests are written RED-first" rule is now scoped to that loop
  explicitly, where every iteration is fixing a known defect. Stated unscoped, it contradicted the
  spec-first discipline that governs everywhere else.

### Versions

| Plugin | Version | Why |
|---|---|---|
| `coding-pipeline` | 1.3.0 → **2.0.0** | Renamed from `bmad_v6`; skill names changed. Breaking for every install. |
| `engineering` | 1.1.2 → **1.2.0** | Depends on the renamed namespace (`coding-pipeline:reviewer`, coverage-threshold reference). |
| `devtools` | 1.1.1 → **1.2.0** | Dispatches `coding-pipeline:rote-adapter`. |
| `pr-workflow` | 1.1.0 | Unchanged. |

### Upgrading

There is no alias mechanism for renamed plugins, so an existing install must be replaced:

```
/plugin uninstall bmad_v6@claude-devkit
/plugin install coding-pipeline@claude-devkit
```

Anything that hardcodes the old namespace needs updating — most commonly a personal
`~/.claude/CLAUDE.md` skill table and the `enabledPlugins` key in `~/.claude/settings.json`.
Historical entries below intentionally keep their original `bmad_v6` paths; they describe
the tree as it was at the time.

## [1.3.0] — 2026-08-30

### Changed

- **TDD replaced with spec-first testing across every pipeline, agent, and skill.**
  Code is no longer written test-first. Instead the test specification is frozen *before*
  the code and the tests are written *after* it, then proven by falsification. Four steps:
  **Spec** (Architect freezes a Test Case table) → **Implement** (Coder builds to it) →
  **Test** (Coder writes exactly those rows) → **Falsify** (Coder breaks each code path,
  observes the test fail on its own assertion, restores).

  **Why this changed.** Red→Green→Refactor was dropped after real usage showed it wasn't
  paying for itself. It burns a large amount of tokens — every acceptance criterion costs an
  extra write-run-read cycle before any implementation exists, plus the RED output quoted
  back into context, multiplied across every story in a pipeline — and the code quality it
  bought did not measurably exceed what a tight plan plus a rigorous post-hoc test pass
  produces. Worse, agent-driven TDD degraded into writing whatever test would go red fastest,
  which is a bias toward shallow tests, not good ones. The leverage was never in the ordering;
  it was in deciding *what to assert and why*. So that decision moved upstream into the
  architecture, where it is made once on `opus` and reused, instead of being re-derived
  per-AC on `haiku` at execution time.

  **What replaces the RED guarantee.** Test-first's one real guarantee is that a test was
  observed to fail. Falsification restores it after the fact and more cheaply: apply the
  break the spec names, confirm the assertion fails, revert. One run per test, no
  implementation-blocking cycle.

  **Tautology is now the blocking defect; coverage is only a floor.** A green suite at 90%
  coverage that survives having its guards deleted fails the audit. QA scores a tautological
  or unfalsified test as MAJOR, capping the score at 4 — the same weight as a failing gate —
  and coverage above target never compensates. Tests added purely to move the percentage are
  explicitly rejected, and coverage-driven additions are re-audited as the highest-risk source
  of tautologies.

  **Bug fixes keep test-first**, and are the only exception: the RED reproduction test is what
  proves the root cause was found rather than guessed, so it is written and observed failing
  before the fix. There the RED *is* the falsification, obtained for free.

  Files: `plugins/bmad_v6/CLAUDE.md` (new "Spec-First Test Discipline" section replacing
  "TDD Discipline"); `architect.md` (Test Case Specification gains **Expected Observable
  Result**, **Why It Matters**, and **Falsified By** columns — the table is now the
  highest-leverage section of the architecture); `scrum-master.md` (story carries all columns
  verbatim; a row missing any of the three is an incomplete story; DoD checks rows +
  falsification + no tautologies); `coder.md` (Phase 1 TDD Cycle replaced by Phase 1 Implement
  → Phase 2 Write specified tests → Phase 3 Falsify; `CODER DONE` now reports spec coverage
  and one evidence line per test); `coder-backend.md`/`coder-frontend.md` (security and
  contract tests falsified by deleting the control); `qa.md` (audit lens 1 is now falsification
  evidence with mandatory spot-checks, lens 2 is an expanded tautology hunt, score table gains
  a Spec + Falsification column); `reviewer.md`, `verdict.md`, `tuner.md`; both pipeline
  skills + `task-coding-pipeline/references/loop.md`; `bug-fix/SKILL.md` (documents the
  exception); `engineering:observability` and `engineering:database-migration` (assert-then-
  falsify instead of RED-first; observability's `test-first-and-checklist.md` renamed to
  `test-and-checklist.md`); `engineering:code-review-gate`, `engineering:quality-gate`,
  `pr-workflow:pr-review` (TDD-compliance check → test-falsifiability check, with new HIGH
  findings for expected values re-derived from the implementation and for security tests that
  pass with the control removed); plus `references/` (`bmad-artifacts.md`,
  `language-rules-reference.md`, `output-format.md`, `progress-file.md`,
  `quality-gate-reference.md`, `spec-driven-reference.md`), `README.md`, and both plugin
  manifests.

### Added

- **`references/frontend-hardening-reference.md` — enforcement-integrity checks for frontend
  work.** Distilled from a post-merge review cycle on a production checkout frontend, where
  every pattern in it was a defect that *passed a green pipeline*: the lint ran, the tests were
  green, coverage met the floor, the docs claimed the gate was enforced — and the control was
  not actually in effect. Eight sections: config-merge shadowing (a rule silently replaced by a
  later block), security rules left at `warn` instead of `error`, vacuous tests, missing
  boundary-format cases on validators, ReDoS via overlapping regex character classes, fragile
  coverage config, dead CI files as phantom gates, and enforcement that runs only in CI rather
  than locally.

  This pairs directly with the spec-first change above — both target controls that *look*
  enforced but cannot fail. Wired in as mandatory for any web stack in `coder-frontend.md`,
  as `[FH]`-tagged review flags in `language-rules-reference.md`, as a QA audit lens in
  `qa.md` (canonical-only validators, vacuous loops, spies no `expect` reads), as a
  design-time obligation in `architect.md`, and into both `quality-gate-reference.md` copies.

- **`architecture.md` replaced by a keyed delivery file.** The pipeline no longer writes
  `architecture.md` to the project root. It now writes
  `docs/deliveries/delivery-{slug}-{key}.md`, where the key is the first 6 hex chars of the
  SHA-256 of the feature name. Two problems went away: the devkit was overwriting the host
  repo's own `architecture.md` — a file that usually documents the whole system, not one
  feature — and a single fixed filename meant two deliveries against the same repo fought over
  it. The delivery file opens with a signature header (`Delivery-Key`, Status, base commit,
  release branch, worktree path), and manifests, stories, and `api-spec.yaml` are keyed
  alongside it under `docs/deliveries/{key}/`. `PROGRESS.md` stays at the repo root with every
  entry prefixed `[{key}]` so concurrent deliveries interleave readably.

  Because the key is a pure function of the feature name, re-running a pipeline for the same
  feature resolves to the same delivery and **resumes** it rather than forking a duplicate. The
  trade-off is that two genuinely independent passes at one feature need distinct names.

  If the repo has its own `architecture.md`, the Architect now reads it as context and never
  modifies it.

- **Per-delivery git worktree and a branching model that never touches `main`.** Each pipeline
  run creates `.worktrees/dlv-{key}/` on branch `release/{slug}-{key}`, and everything —
  stories, gates, QA, review — happens in there, leaving the human's main working tree free.
  An existing worktree for a key means resume, not recreate.

  Branching: every delivery gets a release branch; per-story `feature/{key}-{story-slug}`
  branches are optional and merged back with `--no-ff` when a story is substantial enough to
  keep in history; `/bug-fix` instead cuts `hotfix/{slug}` straight from `main` with no
  delivery file, release branch, or worktree. **The pipeline never commits or merges to
  `main`** — its terminal step is opening a PR from a `release/*` or `hotfix/*` branch, and it
  asks before the first push.

  **Behavior change**: `multi-agent-coding-pipeline`'s "Parallel Coding" phase is now
  sequential. One worktree per delivery means stories share a working tree, so two concurrent
  Coder subagents would overwrite each other; story N is green and merged before story N+1 is
  dispatched. Read-only Explore/mapping subagents still run in parallel. This trades
  wall-clock for the cross-story isolation the worktree exists to provide.

  New reference: `plugins/bmad_v6/references/delivery-and-worktree.md` (key derivation, header
  block, setup/resume/teardown commands, branch table, PR rules). Wired into `architect.md`,
  `scrum-master.md`, `coder.md`, `devops.md`, `CLAUDE.md`, both pipeline skills +
  `task-coding-pipeline/references/loop.md`, `bug-fix/SKILL.md`, `planning/SKILL.md` +
  `references/phases.md`, `architecture/SKILL.md`, `references/` (`bmad-artifacts.md`,
  `output-format.md`, `presets.md`, `progress-file.md`), `README.md`, and `.gitignore`
  (`/.worktrees/`).

### Fixed

- **Consistency audit across the whole devkit** after the two changes above. Gaps closed:
  - **Brief and PRD had the same collision `architecture.md` did.** `product-brief.md` and
    `PRD.md` were written to the repo root, so a second delivery clobbered the first's. Both
    are now keyed under `docs/deliveries/{key}/`, along with manifests and stories.
  - **`api-spec.yaml` location settled at the project root.** The new delivery reference had
    put it under `docs/deliveries/{key}/`, contradicting seven agents that check the project
    root. Root wins: it is the application's shared, cumulative API contract, tooling expects a
    fixed path, and worktree isolation already gives each delivery its own checkout — two
    deliveries touching the same endpoints surface as a merge conflict at PR time, as they
    should.
  - **`/release-management` no longer appears to contradict "never merge to `main`".** It now
    states it is the step *after* a human merges the delivery PR — it tags an already-merged
    `main` — and that `release/{slug}-{key}` branches are a different thing from "cutting a
    release". It must not be used to get delivery work onto `main`.
  - **`/handoff` now records the delivery identity** (key, delivery file, release branch,
    worktree, next story). Without the key a resumed session derives a fresh one and forks the
    work. Its `PROGRESS.md` schema copy also gained the `[{key}]` entry prefix and the
    falsification tie, matching `bmad_v6/references/progress-file.md`.
  - **Verdict gained a gate** asserting all work sits on `release/*` or `hotfix/*` and nothing
    on `main`.
  - **Stress Tester's regression-test instruction clarified** — a stress-found failure mode is
    written test-first like a bug fix, and the reference now says why (the RED proves the mode
    was reproduced, not assumed) rather than reading as leftover TDD.
  - **"Architecture + Manifest" retained-context wording** updated to "the delivery file +
    Manifest" in four places.
  - **README pipeline diagram** gained the Delivery Setup and Delivery Close phases, marks
    implementation SEQUENTIAL, and shows the keyed artifact paths.
  - **`AGENTS.md` and `codex/harness-adapter.md`** now state both conventions for non-Claude
    harnesses; the adapter notes delivery isolation is plain `git` and should port cleanly,
    with sequencing still the unvalidated part.
  - Verified: every relative `.md` link in the repo resolves, every `SKILL.md` is under 100
    lines, both plugin manifests parse, and the global/codex installers use globs so the new
    reference files ship without a manifest edit.

  - **Broken skill path in all three pipeline entry points.** `multi-agent-coding-pipeline`,
    `task-coding-pipeline`, and its `references/loop.md` each instructed the orchestrator to
    "load and follow `skills/planning.md`" — a file that does not exist. The planning skill is
    `skills/planning/SKILL.md`. Every pipeline run was pointed at a missing file at its first
    planning step. Fixed in all three.
  - **Four unreachable reference files removed** — nothing loaded them and all predated the
    June restructure, so they drifted without any signal:
    `bmad_v6/references/api-integration.md` (taught raw `fetch` calls against the Messages API
    with a stale `claude-sonnet-4-6` model id, while agents actually dispatch via the Task
    tool), `bmad_v6/references/arch-report-reference.md` and
    `bmad_v6/references/rote-reference.md` (both outranked by the live copies under
    `devtools/`), and `engineering/skills/security-review/references/scope-and-checklists.md`
    (a superseded subset — 28 of its 42 content lines were already inlined verbatim in that
    skill's `SKILL.md`, which never referenced it).
  - **`multi-agent-coding-pipeline` description undercounted its own agents** — "all 9 agents"
    while `plugin.json`, `marketplace.json`, and `README.md` all say 11. Corrected to 11
    (Tuner and DevOps were missing from the list).
  - **`/checkcomments` was missing from the CLAUDE.md skill table** — the only one of the 23
    skills absent, so it would never be routed to by the trigger-phrase rule.

- **`plugins/bmad_v6/.claude-plugin/plugin.json` version corrected to `1.3.0`.** It had been
  left at `1.2.0` through the `1.2.1` release, so the manifest under-reported the installed
  version by two releases. Note the git tags lag further still — the last tag is `v1.1.2`, so
  `1.2.0`, `1.2.1`, and `1.3.0` are recorded here in the CHANGELOG but untagged.

- **`multi-agent-coding-pipeline` epic-loop detail extracted to `references/loop.md`.** Adding
  the delivery-setup phase pushed `SKILL.md` from 98 to 115 lines, past the devkit's own
  "under 100 lines, overflow to `references/`" rule. Steps A–F now live in
  `skills/multi-agent-coding-pipeline/references/loop.md` (mirroring what
  `task-coding-pipeline` already did), leaving a 69-line `SKILL.md` with a phase summary and a
  link. No behavior change.

## [1.2.1] — 2026-08-06

### Changed

- **Model tiering rebalanced: heavy reasoning on planning, `haiku` on code execution.**
  The Model assignment table (`plugins/bmad_v6/CLAUDE.md`) previously ran all
  planning/validation agents on `sonnet` and every code-writing agent (`coder` + tier
  overlays, `tuner`, `devops`) on `opus`. Now: `opus` is reserved for the Architect's
  design pass only (system design, ADRs, tech-stack calls — the one artifact everything
  downstream depends on); `sonnet` keeps the rest of planning/validation (Analyst, PM,
  Scrum Master, Bug Investigator diagnosis, QA audit, Reviewer, Stress, Verdict, pipeline
  orchestrators); `coder` (+ backend/frontend overlays), `tuner`, and `devops` move to
  `haiku`. Updated in agent frontmatter, `CLAUDE.md`'s table, both pipeline `SKILL.md`
  files (`multi-agent-coding-pipeline`, `task-coding-pipeline`), `bug-fix`'s dispatch
  (`SKILL.md` + `references/dispatch.md`), `README.md`, and `codex/harness-adapter.md`.
- **Architecture and story artifacts made airtight so `haiku` execution stays mechanical.**
  A cheaper Coder only works if it isn't asked to design anything. `architect.md` now
  requires a field-by-field table for every data structure (`### Data Structures`) and a
  new `### Test Case Specification` section enumerating the exact test cases — one row per
  AC, edge case, and non-N/A OWASP mitigation, with a literal test name Coder copies
  verbatim. `scrum-master.md`'s story template carries a new `### Test Cases` section
  filtered from that spec, and the Definition of Done now checks against table rows instead
  of ACs directly. `coder.md`'s RED phase changed from "write a test that encodes the AC's
  intent" to "execute the next row from the Test Cases table" — the design decision moved
  upstream to Architect/Scrum Master. `coder-backend.md`/`coder-frontend.md` reframe their
  TDD category checklists as gap-detection rather than design guidance. `qa.md` gained a
  spec-completeness check (every Test Cases row implemented) ahead of its existing
  intent/tautology/corner-case audit lenses.

## [1.2.0] — 2026-07-03

### Added

- **Database selection reference for the Architect.** `references/db-selection-reference.md` —
  a PACELC-classified comparison of 15 databases (Cassandra, MongoDB, DynamoDB, CockroachDB,
  Spanner, PostgreSQL, Redis, etcd, Riak, Neo4j, Elasticsearch, FoundationDB, ScyllaDB,
  Couchbase, YugabyteDB) with use cases and refactor-risk notes. `architect.md` loads it only
  when a feature introduces a new datastore or an existing one takes on a materially different
  use case — not part of every Architecture Document.
- **Frontend design-quality checklist (anti-AI-slop).** `references/frontend-design-reference.md`,
  condensed from [Impeccable](https://github.com/pbakaus/impeccable) (Apache 2.0): absolute
  bans (gradient text, glassmorphism-as-default, side-stripe borders, identical card grids,
  eyebrow-on-every-section, etc.) plus color/typography/layout/motion rules. `coder-frontend.md`
  carries the hard-ban shortlist inline and loads the full reference only for stories that
  create or materially redesign visual surface. Quinn's frontend audit lens (`qa.md`)
  spot-checks the same bans as a MINOR/aesthetic finding, never a gate blocker.
- **`/frontend-design` dispatch wired into the task and epic pipelines.** Before dispatching
  the frontend coder on a story that creates/redesigns visual surface,
  `multi-agent-coding-pipeline` and `task-coding-pipeline` now invoke Anthropic's
  `frontend-design` skill for a design plan (palette, type pairing, layout concept, signature
  element) and pass it into the coder's dispatch prompt. Skipped for backend-only and
  non-visual frontend work — zero overhead otherwise. Doesn't change the TDD cycle: tests
  still come first, the plan only governs visual direction.

## [1.1.2] — 2026-07-02

### Fixed

- **Agent model tier pinned in frontmatter.** Pipeline agents (`analyst`, `pm`, `architect`,
  `scrum-master`, `bug-investigator`, `qa`, `reviewer`, `stress`, `verdict`, `coder` +
  overlays, `tuner`, `devops`, `rote-adapter`) had no `model:` field, so the Agent tool fell
  back to inheriting the parent session's model on every spawn regardless of the CLAUDE.md
  model-assignment table. Now pinned (`sonnet` for reasoning/validation, `opus` for
  code-writing). Also fixes `DevOps` being listed `opus` in CLAUDE.md but `sonnet` in both
  pipeline `SKILL.md` files — standardized on `opus` (it writes IaC files).
- **`bug-fix`'s Phase 3 only ran the test command** — no lint, typecheck, or build — so a fix
  could reach Reviewer with a broken build. Now runs the full gate set (same as the other
  pipelines), with reloop-to-fix on any failure via the existing Bug-Fix Loop Protocol.
- **Missing build gate for React SPA.** Only Next.js had a `next build` gate; `tsc --noEmit`
  doesn't catch bundler-only failures (unresolved imports, case-sensitive path mismatches).
  Added to `quality-gate-reference.md`, Quinn's gate list, and the `pre-push` git hook.
- **`env-guard.sh` only fired on the `Read` tool.** `cat .env`, `grep SECRET .env`, and nested
  `bash -c "cat .env"` all bypassed the "never read `.env`" rule entirely. Now covers
  `Read|Bash|Grep|Glob`; regex hardened to catch `.env` anywhere in a command string, not
  just as a suffix.
- **Indirect prompt-injection surface in `pr-review-responder.sh`.** Untrusted GitHub PR
  comment bodies were piped straight into Claude's context with no delimiter, immediately
  followed by an "ACTION REQUIRED" directive Claude is instructed to obey — exploitable by
  anyone who can comment on the PR. Now wrapped in explicit untrusted-content markers.
- **`engineering/quality-gate` depended on a `bmad_v6`-only reference file**
  (`quality-gate-reference.md`), the same class of bug fixed for the Reviewer agent ref in
  1.1.1 but missed here — breaks when `engineering` is installed standalone. Gave it its own
  trimmed local copy instead of a hard cross-plugin dependency.
- **`security-review` did its full-codebase scan inline** instead of dispatching a read-only
  Explore/haiku sub-agent like `improve-codebase-architecture` does for identical-shaped
  work — burning main-thread context on pure grunt work. Now dispatches the same way.
- **Missing Contract blocks.** `multi-agent-coding-pipeline` and `security-review` had no
  explicit Input/Output/Boundary/Done-when block, unlike their sibling skills — a SkillSpec
  HIGH finding (agent follow-through risk). Added, matching the existing pattern.

## [1.1.1] — 2026-07-01

### Fixed

- **Cross-plugin agent references now resolve under the plugin install.** Two skills pointed
  at `agents/<name>.md` for an agent that lives in a *different* plugin, so the relative path
  dangled once installed via the plugin manager (all 18 agents ship in `bmad_v6`):
  - `engineering/code-review-gate` → the **Reviewer** (its Phase 2 gate). Now dispatches the
    `bmad_v6:reviewer` subagent (falls back to `reviewer` in a flat `~/.claude/agents` install)
    instead of reading `agents/reviewer.md`. This was the quality-gate wiring bug — the gate
    could skip its independent Reviewer under the plugin install.
  - `devtools/rote-adapter` → the `bmad_v6:rote-adapter` subagent, same treatment.

  In-plugin references (all `bmad_v6` pipeline skills) were already correct and are unchanged.
  Git and Claude Code hooks invoke no agents by design (exit-code sensors + shell), so they were
  not affected.

## [1.1.0] — 2026-07-01

### SkillSpec validation pass — all 23 skills

Ran every `SKILL.md` through [SkillSpec](https://github.com/modiqo/skillspec) `doctor`, which
scores **agent follow-through risk** (the chance an agent skips, reorders, improvises, or
finishes without proof given a skill's shape), and acted on the findings:

- **Leaner activation bodies** — heavy tables, templates, and examples moved out of the
  always-loaded `SKILL.md` into on-demand `references/*` (net −1236/+278 lines across the 23
  skills). Lower per-session context cost, same coverage.
- **Sharper discovery** — descriptions rewritten use-case-first; trigger phrases preserved.
- **Tidier structure** — labeled code fences, critical rules lifted toward the top.

Only the files Claude actually reads (`SKILL.md` + linked `references/`) are committed. The
SkillSpec contract scaffolding (`skill.spec.yml`, `deps.toml`, `source/`, `imports/`,
`resources/`, `.skillspec/`) is tool-only — Claude never loads it — and is `.gitignore`d.

### `write-a-skill` now self-validates

The `/write-a-skill` skill gained a mandatory **Validate** step: after scaffolding, it runs the
new skill through `skillspec doctor`, adapts the `SKILL.md` for any actionable finding, and
re-runs until clean — a skill is not "done" until SkillSpec has run and its findings are
resolved or explicitly justified. Finding-to-fix map in `references/skillspec-validation.md`.

### Fixed

- **`install-global.sh` (Option C flat install) rewritten for the multi-plugin layout.**
  The old script only looked at `bmad_v6` and expected flat `skills/*.md`, so against the
  current marketplace (4 plugins, directory-format `skills/<name>/SKILL.md`) it installed
  **zero skills** and missed three plugins. It now walks every plugin — installing all 23
  skills and 18 agents — and copies only the files Claude reads (`SKILL.md` + `references/`),
  skipping SkillSpec tool scaffolding.

### Housekeeping

- `.gitignore` added for SkillSpec tool artifacts and `.claude/settings.local.json`
  (machine-local permissions/state, now untracked).

## [1.0.0] — 2026-06-26

First tagged release. It combines the TDD-first + Harness foundation with an
efficiency/specialization pass (stack-aware coders, leaner context, self-dogfooding).
Highlights below.

### Specialized coders (shared core + thin overlays)
The single Coder is now a shared TDD **core** plus one of two thin tier overlays, chosen by
the story's tier:
- **Backend** (`coder-backend`) — Go/Java/JS-TS/PHP/Rust/server-Kotlin; table-driven, integration,
  race, security tests; api-spec **producer**.
- **Frontend** (`coder-frontend`) — React/Next.js/HTMX/HTML-CSS/Flutter/Kotlin-Android; Testing
  Library/Playwright, a11y, **SSR/RSC** (server render + hydration tests); api-spec **consumer**.

Dispatch is **stack-aware**: the orchestrator spawns only the coder(s) the story needs (a
backend-only repo never spawns a frontend coder), and each loads **only the detected
language's** rules — never all of them. Full-stack stories are split BE/FE around the
`api-spec.yaml` contract. QA stays a **single tier-aware auditor** — no agent sprawl.

### Leaner, drift-free context
- The two ~95%-identical `CLAUDE.md` files are deduped — the repo-root one now `@include`s the
  canonical plugin copy. One source, no drift.
- The heavy per-language standard tables left `CLAUDE.md` (loaded every session) and consolidated
  into the single `language-rules-reference.md`, loaded on demand. `CLAUDE.md` is ~50% lighter.
- Coverage thresholds now have one declared source of truth (`quality-gate-reference.md`).

### External dependencies dropped
- `superpowers:test-driven-development` reference removed — the Coder does TDD itself now; a
  direct change writes the failing test first, then runs `/code-review-gate`. `superpowers:using-git-worktrees`
  → native `git worktree`.
- Skill-routing trigger phrases in both `CLAUDE.md` files broadened and modernized; `/rote`
  (run) split from `/rote-adapter` (create).

### Harness wiring & self-CI
- Hooks now auto-install via the plugin manifest (`hooks/hooks.json`) — the SessionStart memory
  hook and env-guard are active by default, not a manual settings paste.
- The devkit dogfoods its own Sensors: a CI workflow runs shellcheck + bash syntax + JSON
  validation on the toolkit itself.
- All four plugins now carry a `version`.

### TDD-first, Harness-strict foundation

Rebuilds the devkit around two ideas: every line of code is driven by a test written
*first*, and the whole toolkit behaves like a proper agentic **Harness** (Guides, Sensors,
Memory, Orchestration). Here's what changed and why it matters day to day.

### The big shift: tests come first now

The pipeline used to be test-*after* — Amelia (Coder) wrote the implementation and was
forbidden to touch tests, then Quinn (QA) wrote tests against the finished code. That's
backwards, and it let untested-by-design code slip through.

- **Amelia now owns the full Red → Green → Refactor loop.** She writes the failing test
  first, watches it fail for the right reason, writes the least code to make it pass,
  then refactors under green. She owns both the test files and the implementation.
- **Quinn stopped writing tests and became the auditor.** Because the person who wrote
  the code is blind to what they skipped, Quinn now does the adversarial review: *does
  this test actually prove anything?* She hunts tautological and over-mocked tests
  (the ones that can never fail), demands the missing corner cases (boundaries, nulls,
  overflow, unicode, concurrency, time, error paths), and checks that no existing test
  was weakened to make a change pass. Gaps route back to Amelia via a new
  `QA→CODER TEST GAP` signal — Quinn never writes the test herself.

### Plans get stress-tested before anyone writes code

- `/grill-me` is now a **mandatory** step in planning, not an optional offer. Every plan
  gets poked for holes — missing error cases, auth gaps, undecided edge cases — while
  changes are still cheap.
- The architect no longer invents an answer to fill a gap. If the requirements support a
  decision, it's decided and written into the architecture. If they don't, it becomes an
  explicit open question for the human. Nothing ambiguous gets deferred into the
  implementation anymore — that's treated as a planning error.

### The toolkit is now a real Harness

- **Guides** — both `CLAUDE.md` files gained a Harness contract and a TDD discipline
  section, so the rules are stated up front instead of implied.
- **Sensors** — the existing git hooks (lint in error-mode, tests + coverage gate) are
  now explicitly framed as exit-code sensors: they block on failure and return a code,
  never prose to argue with.
- **Memory** — brand new. A `PROGRESS.md` at the repo root records what's done, what
  failed, and the current state. A new `session-bootstrap.sh` SessionStart hook reads it
  so a fresh session resumes with context instead of starting blind. Pipelines and
  `/handoff` keep it up to date.
- **Orchestration** — the implementer-is-not-the-validator split is now explicit, and the
  acceptance contract (ACs + Definition of Done) is frozen before any code is written.

### Right model for the right job

Agents now pick a model by task instead of defaulting to one tier: `haiku` for read-only
exploration and quick questions, `sonnet` for planning, reasoning, validation and long
sessions, `opus` for actually writing code. Cheaper where it can be, stronger where it
counts.

### Code-producing skills are test-first too

- **Database migrations** — write the migration test first (up applies, down fully
  reverses, idempotent), watch it go red, then write the SQL.
- **Observability** — assert the log fields and spans with an in-memory sink before
  instrumenting.
- **Performance profiling** — pin current behaviour with a characterization test before
  optimizing, so a speedup can't silently change results.
- **Quality gate / code-review gate / PR review** — all now check for tests-first
  evidence and reject tautological or absent tests for shipped behaviour.
- **rote-adapter** — define the acceptance test (which call, what a valid response looks
  like) before generating the adapter.

### Docs

- README, role diagrams, and the spec-driven workflow were rewritten to match the new
  Coder-builds / QA-audits reality, plus the new SessionStart hook and `PROGRESS.md`.

### Left alone on purpose

Read-only and non-coding pieces (analyst, PM, requirement analysis, business/technical
analysis, grill-me, rote, the rote API specialists, checkcomments, security-review,
release-management, write-a-skill) were not forced into a TDD shape that doesn't fit them.
