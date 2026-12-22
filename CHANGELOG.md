# Changelog

## [5.1.0] — 2026-12-22

A cheaper main session, compiler feedback after each Go edit, mutation evidence for Go changes, and a simplify lens in the two review skills. Not breaking: the installer changes the main-session model only on a yes, and nothing else in an existing install moves.

### Added

- **Main-session model suggestion.** When Claude Code has no `model` set, `install.sh` asks once per machine whether to use Sonnet for the main session, and says why. A yes writes `sonnet` through `DEVKIT_MAIN_MODEL`. `--yes`, a dry run and a non-interactive run print both ways to apply it and write nothing. `wire-claude-settings.py` writes `DEVKIT_MAIN_MODEL` only when `model` is absent.
- **`estimate-run.py --main-tier <fast|standard|deep>`.** Prices the main session, so the run-mode recommendation weighs the main session's rate against the coder's. Without it the output says `price not considered`. The estimate and the dispatch-budget derivation count the Final proof coder dispatch.
- **`go-edit-check` hook** (`post:write:go-edit-check`). After a `.go` write it runs `gofmt -l` on the file and `go vet` on its package, and reports findings to the model. It never blocks or edits. It runs with `GOPROXY=off` and `GOTOOLCHAIN=local`. A timeout, a missing toolchain or an environment problem is reported as `not checked`, never as a finding.
- **`go mod tidy -diff` gate.** Check-only, skipped below Go 1.23.
- **`scripts/verify/mutation-scan.py`.** Names surviving and uncovered selene mutants on lines the branch added. `/validate-code` runs it at standard and full depth when the diff has Go. It is evidence for `qa`, not a hard gate. An unmeasured result is never a pass.
- **Simplify lens.** `reviewer` and `/review-code`'s Standards axis read every changed hunk for reuse, simplification, efficiency and altitude, and name the simpler form. `/improve-codebase-architecture` shows the same lens per finding. Both are findings only; neither edits code.
- **Fresh-session commands.** `/planning` prints the `/model sonnet` line and the `/code` line to run in a fresh standard-tier session.

### Changed

- **Advisories reach the model.** `context-budget`, `dispatch-budget` and `pr-review-responder` now emit their message as `additionalContext` JSON. Plain stdout never reached the model. A dispatch that trips both the prompt-size and the session warning gets one object with both messages.
- **The 80% ceiling text** tells the model to commit the branch, and to push only when the user has asked.
- **`pr-review-responder` is silent with no open comments.** It used to suggest `/pr-fix` at 0, which triggers a run with nothing to fix.
- **Guide wording is trimmed** within each guide's token budget (`references/thresholds.md`). `STANDARDS.md` does not grow.
- **Unrun gates stay out of PR text.** A comment `/review-code` posts never names a gate or sensor the review could not run; those lines stay in the terminal output.

### Fixed

- **Codex advisories were dropped.** The Codex adapter redirected every PreToolUse command to stderr, which moved the new JSON advisories off stdout, the only place Codex reads `additionalContext` from. A script that emits `additionalContext` is no longer wrapped; blocking guards keep the wrapper.
- **OpenCode now delivers advisories and file paths.** On hosts that load the `HarnessDevkitPlugin` export, the plugin appends hook advisories (PostToolUse, and PreToolUse for the same call) to the tool result, and passes OpenCode's `filePath` argument as `file_path`, so `go-edit-check` sees the edited file.

### Verified

- `mutation-scan.py` was run end to end against a real selene v0.4.0 on a scratch Go module: surviving and uncovered mutants are reported with exit 1, a clean or empty diff reports `UNMEASURED` or passes.
- The Codex and DeepSeek delivery rules above were read from the Codex hooks documentation and the DeepSeek bridge source; neither harness was run.

### Known limits

- OpenCode has no `additionalContext` channel, so the plugin appends each advisory to the tool result text; a tool whose host passes no result text gets none.
- DeepSeek's bridge (`@deepseek-ai/dsh-hooks-claude-code` 0.0.1-rc.5, read from its source) delivers PostToolUse `additionalContext` and ignores it on PreToolUse, so a PreToolUse advisory is dropped there.
- Codex has no dispatch hook, so `dispatch-budget` never runs there.
- `go-edit-check` reports `not checked` on a cold build cache when `go vet` runs past its 15 s budget.
- The mutation scan is evidence only; its 5-minute timebox and the rule for promoting it to a gate are in `references/thresholds.md`.

### Credits

- Ideas, paraphrased (no code copied): **godoctor**, for compiler feedback after each edit and for mutation testing as a sensor, and **danicat/selene** (`github.com/danicat/selene`, pinned at v0.4.0), the optional mutation tester. The devkit never installs selene. Check each project's licence before taking any code from it.

## [5.0.0] — 2026-12-09

**BREAKING**

- **Standards file renamed.** `plugins/coding-pipeline/CLAUDE.md` is now `plugins/coding-pipeline/STANDARDS.md`, installed as `~/.claude/devkit/STANDARDS.md`. The `@` include line in `~/.claude/CLAUDE.md` must point at the new path; the installer does not rewrite it.
- **Product renamed to harness-devkit.** Names and paths move from `claude-devkit` to `harness-devkit`: the managed clone is `~/.local/share/harness-devkit`, the plugin marketplace is `harness-devkit`, and hook state lives under `${TMPDIR}/harness-devkit/`. No migration: remove the old `~/.local/share/claude-devkit` clone and the old state directory by hand.
- **Codex installer scripts removed.** `install-codex.sh` and `generate-codex-agents.sh` are deleted. Codex is installed with `harness_install.py --harness codex`, through `install.sh --harness codex`.
- **New install-state file.** The ownership record lives at `~/.local/state/harness-devkit/install-state.json` (under `$XDG_STATE_HOME` when set). No migration: the 5.0 installer does not read or convert any older record.

### Added

- **Harness registry and adapters.** `plugins/coding-pipeline/harnesses/<key>/` holds a `harness.json` manifest, a `tools.md` action mapping and an `adapter.py` for `claude`, `opencode`, `codex`, `deepseek` and `generic`. `harness_install.py` is the stdlib-only install core: plan, apply, uninstall and `--check`.
- **Installer harness selection.** `install.sh` offers an interactive multi-select, and takes `--harness claude,opencode`, `--all`, `--uninstall <key>`, `--check`, `--dry-run`, `--force` (replace user-modified files) and `--home` (a target home for tests).
- **Uninstall.** `--uninstall <key>` removes exactly what the install state records for that harness, and releases any shared file another harness still references.
- **Headless runners per harness.** `headless.py` drives each full harness's CLI (`claude`, `opencode`, `codex`, `deepseek`), so `drive.py` runs on any of the four.
- **`scripts/smoke-harness.sh <key>`.** Installs a harness into a temporary home and drives its CLI through three prompts: the standards marker, a named skill load, and a destructive-command block. Credentials come from the environment (`ANTHROPIC_API_KEY`, or `CLAUDE_CODE_OAUTH_TOKEN` from `claude setup-token`).
- **Neutral action vocabulary.** `references/harness-actions.md` names the actions skills use (`ask-user`, `dispatch-subagent`, `track-tasks`, and so on). Each harness maps them in `tools.md`.
- **Contract checks.** `agent_frontmatter.py` validates agent frontmatter for every harness; `test-contracts.sh` and `test-harness-install.sh` pin the adapters and the installer.
- **Codex `apply_patch` normalization.** Codex's `Edit`, `Write` and `MultiEdit` hook matchers map to `apply_patch` (`harnesses/codex/harness.json` `tool_names`), so the hook matchers name the tool Codex actually calls.
- **OpenCode plugin.** `harnesses/opencode/harness-devkit.js` bridges the tool hooks and carries its own test file.
- **Model tiers in `drive.py`.** `--model` resolves through the harness's `harness.json` `model_tiers` before any stage runs: OpenCode gets the provider/model string, and Codex gets `-c model_reasoning_effort=<tier>`. An unknown alias, a malformed `harness.json`, or an empty or flag-shaped tier value is a usage error (exit 2). The installer ships `harness.json` beside `tools.md`.

### Changed

- **Content is harness-neutral.** Skills, agent bodies and references name actions (`references/harness-actions.md`), not Claude tool names; each harness's `tools.md` carries the mapping.
- **jscpd installs for every harness.** The duplication gate is not Claude-only (AC19).
- **Codex guide moved** from `plugins/coding-pipeline/codex/harness-adapter.md` to `plugins/coding-pipeline/harnesses/codex/README.md`.
- **README rewritten** as harness-devkit: how skills, agents, context, context rot, cost and run modes are managed, then install, the pipeline, gates, hooks and the support matrix.
- **OpenCode headless stages drop `--auto`.** That flag approved every tool call. Stages now run under the user's OpenCode permission config, so deny rules hold, and an unanswered ask ends at the stage timeout.
- **Write guards judge every path of a patch.** `tasks-state-guard` and `go-test-name-guard` judge all paths of a multi-file `apply_patch` in one pass. Above the cap the patch is blocked with the limit named: 200 paths, and for the Go guard 100 new test files. The Go guard also refuses a patch whose work exceeds 2500 units (new tests plus their directories' `.go` entries). `go-test-name.sh` forks no helper per path, so the guards finish inside the 3 s hook timeout.
- **CI actions pinned by commit SHA**, with a contract check that fails on a tag-pinned `uses:` line.
- **Tautology rule widened.** A test that mirrors the implementation, or tests internals rather than behaviour, is a MAJOR finding like an asserted literal or a mocked-away system under test. `qa` counts a surviving mutant on a changed line as a gap.

### Fixed

- **`install.sh --dry-run` works for every harness.** The Claude adapter refused a dry run, so a default dry run exited 1; it now plans without running `install-global.sh` and counts what the copy would write. Dry runs report `would install|update at <commit> — N to write, M unchanged, K to remove`, never "installed … written". A Claude dry run does not count the `settings.json` wiring or the `CLAUDE.md` include line.
- **No `find: stdout` message on push.** `dup-gate.sh` stopped reading `find` at the first source file while `find` was still writing; git runs hooks with SIGPIPE ignored, so every push printed `find: stdout: Undefined error: 0` (macOS). The walk now drains the rest with `cat`.
- **Quiet re-runs.** `install.sh` repeated every harness's notes on each run, even with nothing to install. Notes now print on a harness's first install, when its files change, or with the new `--verbose` flag. The Codex `config.toml` hooks-flag hint still prints every run while the flag is off. The generic harness's reference line follows the same rule, and "Restart Claude Code" prints only when `settings.json` changed. An uninstall that keeps shared files for another harness prints one count line instead of one line per file (167 per harness); `--verbose` lists them.

### Known limits

- `install.sh` is 691 lines: the machine bootstrap and selection UI. The install and uninstall logic lives in `harness_install.py`.
- **Session guards fail open on timeout.** A hook that exceeds its 3 s timeout does not block. The caps and work budget keep the measured worst case near 1.5 s.
- **Spawned CLIs inherit the full environment.** Headless runners pass `os.environ` through unchanged.
- **No secret, SAST or workflow scanners run in this repo's CI** (gitleaks, semgrep, zizmor).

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

## Earlier releases

3.4.0 and older, folded. Full text is in git history (`git log -p -- CHANGELOG.md`).

- **3.4.0**: row state in `tasks.json` (`scripts/tasks_state.py`, checksum in the same file), the Resume protocol and Final proof, the `delivery-gate` clean-state check, and the auto-compact window (`autoCompactWindow` 300k), after the effective-harnesses-for-long-running-agents paper; gate runs time out under `DEVKIT_GATE_TIMEOUT`.

- **3.3.0**: the Score Loop (a scored validation below 8.0 goes back for up to 3 fix rounds, then you decide) across plan review, `/validate-code`, `/review-code` and `/pr-fix`, a reviewer pass on `/pr-fix` fixes, `lang-detect.sh`, the Go topic files, error-handling rules for nine languages, and the dispatch budget default raised to 20.
- **3.2.0**: opt-in `gate-filter.sh` (`DEVKIT_GATE_FILTER=1`), Go test-file naming enforced at plan, code and commit time, the headless answers contract, `headless.py` and the opt-in `drive.py` driver with `run-state.json`, and the `bench/` golden set.
- **3.1.x**: new files must be justified (CD8), the Go test-file pairing rule, the front-end floor (WCAG 2.2 AA, zoom not blocked) with the `ui-rows` check, and guide corrections.
- **3.0.0** (breaking): skills are started by you, do one job, never call another skill and end by suggesting the next one. Spec-first and falsification, CD1-CD7, the quality gates and the language files were unchanged.
- **2.x**: Harness model (guides, sensors, memory, separation), session hooks, `PROGRESS.md`, plan-reviewer and the Reuse Map, `break-run.sh` falsification, read-only fan-out with its own width, and model aliases as the source of truth.
- **1.x**: the first tagged release (2026-06-26), with spec-first tests, the shared coder core with backend and frontend overlays, stack-aware dispatch and one language file loaded per task.

### Credits

- Idea sources, paraphrased (no text copied): **JetBrains/go-modern-guidelines** (Apache-2.0) for the Go idiom table, and **danicat/skills** (Apache-2.0) for the read-only fan-out, contract-convergence and return-cap rules.
