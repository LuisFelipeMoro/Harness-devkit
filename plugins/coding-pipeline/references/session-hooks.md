# Session hooks

The session-level sensors. Each row is a hook in `hooks/hooks.json`: deterministic, no model in the loop. Advisories are delivered as JSON `additionalContext`; a harness that does not read it drops them. Delivery per harness: Codex reads it from stdout JSON of PreToolUse and PostToolUse (plain stdout is ignored, so the adapter never stderr-wraps a script that prints it); DeepSeek's bridge reads it for PostToolUse only and ignores it on PreToolUse; the OpenCode plugin appends it to the tool result text, a PreToolUse advisory arriving with the same call's result. Dial them with `DEVKIT_HOOK_PROFILE` or `DEVKIT_DISABLED_HOOKS` (see `STANDARDS.md` § Harness Model).

| Hook | Event | Id (for `DEVKIT_DISABLED_HOOKS`) | Does |
|---|---|---|---|
| `env-guard.sh` | PreToolUse | `pre:read:env-guard` | Blocks any read of `.env` / `.envrc` |
| `read-guard.sh` | PreToolUse(Read\|Bash) | `pre:read:read-guard` | Blocks a whole read (no `offset`/`limit`) or a Bash `cat`/`less`/`more` of a text file over `DEVKIT_READ_MAX_BYTES` (32768); the block points to `grep -n` or LSP, then a read with `offset`/`limit`. Plan artifacts, `PROGRESS.md` and devkit guides are exempt |
| `destructive-guard.sh` | PreToolUse(Bash) | `pre:bash:destructive-guard` | Blocks force-push, remote branch deletion, `reset --hard` on a mainline, root/home recursive deletes, `curl \| sh`, `chmod 777`, destructive DDL run through a database client |
| `gate-filter.sh` | PreToolUse(Bash) | `pre:bash:gate-filter` | Opt-in (`DEVKIT_GATE_FILTER=1`) because Claude Code cannot pre-check the rewritten compound command and needs a broad Bash allow (auto/bypass or driver grant); rewrites a simple test/lint gate command so only failures and a 20-line tail reach context; full output kept in a file named in the last line |
| `secret-write-guard.sh` | PreToolUse(Write/Edit) | `pre:write:secret-guard` | Blocks writing a recognisable live credential into the tree |
| `go-test-name-guard.sh` | PreToolUse(Write) | `pre:write:go-test-name` | Blocks creating a `*_test.go` with no same-named source beside it (go.md naming rule); existing files are not judged |
| `tasks-state-guard.sh` | PreToolUse(Write/Edit) | `pre:write:tasks-state` | Blocks hand edits of a plan's `tasks.json` (parent dir resolved, basename case-folded); only `scripts/tasks_state.py` writes it |
| `go-edit-check.sh` | PostToolUse(Write/Edit) | `post:write:go-edit-check` | After a `.go` write, runs `gofmt -l` on the file and `go vet` on its package and reports findings; never blocks or edits |
| `session-tracker.sh` | PostToolUse | `post:session-tracker` | Records which source files changed and whether any gate command ran |
| `context-budget.sh` | PostToolUse | `post:context-budget` | Reads context fill from the session transcript; warns at 60%, calls the 80% ceiling |
| `dispatch-budget.sh` | PreToolUse(Agent\|Task) | `pre:agent:dispatch-budget` | Counts subagent dispatches, warns once past the session budget |
| `precompact-snapshot.sh` | PreCompact | `pre:compact:snapshot` | Records branch, dirty files, last commits and PROGRESS.md freshness before compaction; never blocks |
| `delivery-gate.sh` | Stop | `stop:delivery-gate` | Refuses to call a session done when source changed and no test/lint/typecheck ever ran; also warns on leftover `*.devkit-break` markers and `in_progress` rows in tasks.json |
| `pr-review-responder.sh` | PostToolUse(Bash) | — | After a push, tells the model how many PR comments are open and to run `/pr-fix`; silent when none are open |
| `session-bootstrap.sh` | SessionStart | — | Injects `PROGRESS.md` and computed row status from each unfinished plan's tasks.json; carries the Lessons of entries it omits; after compaction also the snapshot, and re-arms the context latches |
