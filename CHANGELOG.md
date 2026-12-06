# Changelog

## [4.0.0] — 2026-12-06

**BREAKING**

- `/security-review` is now `/security-audit`, a production-readiness audit (risk map, scanner sensors, OWASP Top 10:2025, API and ASVS, go-live checklist). A flat install keeps the old directory: delete `~/.claude/skills/security-review/` after upgrading.
- Run-state schema 3 (adds the security stage head and the pr stage). It reads schemas 1 to 3.
- `verdict.sh` legacy modes are removed; the three live modes (`--no-review`, `--no-stress`, `--roster`) are unchanged.
- The installer's 2.x retire step is removed, with `retired-2x.sha256`.

### Added

- **`/security-audit`** with ten topic references under `plugins/engineering/skills/security-audit/references/`; it ends with a `SECURITY_VERDICT:` sentinel.
- **Autopilot security and pr stages (`drive.py`).** The security stage runs after review and is read-only. The pr stage stops before any push; `--confirm-push` pushes the approved HEAD and opens a draft PR with a receipt (`awaiting_push`, `--resume-from pr`).
- **Read guard hook (`hooks/read-guard.sh`).** A whole read of a file over `DEVKIT_READ_MAX_BYTES` (default 32768) is blocked and points to a targeted read.
- **`references/browser-verification.md`.** Isolated headless profile, telemetry off, localhost or named staging only.
- **Orphan-reference check.** `validate-wiring.py` fails a reference file that no shipped file names.

### Changed

- **Faster verification.** `test-verify.sh` is split into parts under `.github/scripts/verify-tests/` with a runner that fixes a check floor. `break-run.sh` stops the test group at the first FAIL of the broken row, and coders use the narrowest test selector per runner.
- **Fast Final proof.** Gates run once, falsification runs per part in at most 3 parallel worktrees, and the merge is ff-only first.
- **Slimmer `CLAUDE.md`** (6,828 to 6,021 tokens). Orchestration detail moves to its owning skill, the skills table moves to `/devkit-help`, and the security rules stay verbatim.
- **Repo AI config is followed** (`AGENTS.md`, `.claude/rules`).
- **Judges treat the implementer's rationale as a claim**, never as evidence (`qa`, `reviewer`, `plan-reviewer`, `bug-investigator`).
- **OWASP Top 10:2025 IDs** replace the 2021 IDs across the guides.
- **README rewritten** for v4. `references/pipeline-artifacts.md` is removed.

### Fixed

- `session-bootstrap.sh` skips empty lessons when it carries omitted entries.
- `tautology-scan` with `--diff` reads added lines only; `checkpoint-m.sh` fails fast on its gates; `plan-reviewer` PR7 edge cases.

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

## Earlier releases

3.2.0 and older, folded. Full text is in git history (`git log -p -- CHANGELOG.md`).

- **3.2.0**: opt-in `gate-filter.sh` (`DEVKIT_GATE_FILTER=1`), Go test-file naming enforced at plan, code and commit time, the headless answers contract, `headless.py` and the opt-in `drive.py` driver with `run-state.json`, and the `bench/` golden set.
- **3.1.x**: new files must be justified (CD8), the Go test-file pairing rule, the front-end floor (WCAG 2.2 AA, zoom not blocked) with the `ui-rows` check, and guide corrections.
- **3.0.0** (breaking): skills are started by you, do one job, never call another skill and end by suggesting the next one. Spec-first and falsification, CD1-CD7, the quality gates and the language files were unchanged.
- **2.x**: Harness model (guides, sensors, memory, separation), session hooks, `PROGRESS.md`, plan-reviewer and the Reuse Map, `break-run.sh` falsification, read-only fan-out with its own width, and model aliases as the source of truth.
- **1.x**: the first tagged release (2026-06-26), with spec-first tests, the shared coder core with backend and frontend overlays, stack-aware dispatch and one language file loaded per task.

### Credits

- Idea sources, paraphrased (no text copied): **JetBrains/go-modern-guidelines** (Apache-2.0) for the Go idiom table, and **danicat/skills** (Apache-2.0) for the read-only fan-out, contract-convergence and return-cap rules.
