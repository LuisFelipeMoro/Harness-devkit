#!/usr/bin/env bash
# Shared helpers for devkit hooks. Sourced, never executed.
#
# Profiles let an operator dial the sensors without editing hooks.json:
#   DEVKIT_HOOK_PROFILE=off       — every optional hook is inert
#   DEVKIT_HOOK_PROFILE=standard  — default; guards block, advisory hooks warn
#   DEVKIT_HOOK_PROFILE=strict    — advisory hooks block too
#   DEVKIT_DISABLED_HOOKS=id,id   — disable individual hooks by id
#
# A hook that cannot parse its input must exit 0. Failing open on a parse error
# is deliberate: a guard that blocks every tool call because of a payload shape
# change is worse than the risk it guards against.

# The one definition of a "gate command": a test runner, linter, type checker or
# vulnerability scan that can fail the build. Each user applies its own boundary:
# session-tracker matches it word-bounded anywhere in the command, gate-filter
# only at the start of a simple command (see plugins/coding-pipeline/hooks/gate-filter.sh).
# shellcheck disable=SC2034  # read by the hooks that source this file
DEVKIT_GATE_RE='(go test|golangci-lint|go vet|govulncheck|npm (run )?test|pnpm (run )?test|yarn test|vitest|jest|tsc|eslint|pytest|ruff check|cargo test|cargo clippy|mvn test|gradle test|phpunit|phpstan|flutter test|dart analyze)'

devkit_profile() {
    printf '%s' "${DEVKIT_HOOK_PROFILE:-standard}"
}

# devkit_hook_enabled <hook-id> — exit 1 when this hook should not run.
devkit_hook_enabled() {
    [ "$(devkit_profile)" = "off" ] && return 1
    case ",${DEVKIT_DISABLED_HOOKS:-}," in
        *",$1,"*) return 1 ;;
    esac
    return 0
}

# devkit_field <json> <dotted.path> [more paths...] — first non-empty wins.
# Reads both the current payload shape (tool_input.*) and the flat shape, so a
# hook keeps working across harness payload revisions.
#
# Codex sends file edits as tool `apply_patch`, with the whole patch text in
# tool_input.command. For that payload the write guards see the same fields as
# on Claude: file_path/path is each touched path (newline-joined), content,
# new_string and edits are the added (+) lines, and command is empty, so a patch
# body is never read as a shell command. A patch that does not parse (no
# `*** Begin Patch` first line) yields no fields, and the guards fail open.
devkit_field() {
    local json="$1"; shift
    printf '%s' "$json" | python3 -c '
import sys, json
try:
    d = json.load(sys.stdin)
except Exception:
    sys.exit(0)

def patch_view(d):
    # (paths, added) for an apply_patch payload, None for anything else.
    if not isinstance(d, dict) or d.get("tool_name") != "apply_patch":
        return None
    ti = d.get("tool_input") or {}
    text = ti.get("command") if isinstance(ti, dict) else None
    paths, added = [], []
    if not isinstance(text, str):
        return paths, added
    lines = text.lstrip().split("\n")  # leading blank lines are not part of the patch
    if lines[0].strip() != "*** Begin Patch":
        return paths, added
    in_add = False
    for line in lines[1:]:
        if line == "*** End Patch":
            break
        if line.startswith("*** Add File: ") or line.startswith("*** Update File: "):
            in_add = True
            paths.append(line.split(": ", 1)[1].strip())
        elif line.startswith("*** Delete File: "):
            in_add = False
            paths.append(line.split(": ", 1)[1].strip())
        elif line.startswith("*** Move to: "):
            paths.append(line.split(": ", 1)[1].strip())
        elif in_add and line.startswith("+"):
            added.append(line[1:])
    return [p for p in paths if p], added

pv = patch_view(d)
ti = d.get("tool_input") or {}
if pv is not None:
    paths, added = pv
    patch_fields = {
        "file_path": "\n".join(paths), "path": "\n".join(paths),
        "content": "\n".join(added), "new_string": "\n".join(added),
        "edits": "\n".join(added), "command": "",
    }
for path in sys.argv[1:]:
    if pv is not None and path in patch_fields:
        cur = patch_fields[path]
        if cur:
            print(cur)
            break
        continue
    cur = d
    for part in path.split("."):
        cur = cur.get(part) if isinstance(cur, dict) else None
        if cur is None:
            break
    if cur in (None, ""):
        cur = ti.get(path) if isinstance(ti, dict) else None
    if isinstance(cur, (dict, list)):
        cur = json.dumps(cur)
    if cur not in (None, ""):
        print(cur)
        break
' "$@" 2>/dev/null
}

# devkit_state_dir <json> — per-session scratch dir, created on demand.
devkit_state_dir() {
    local sid
    sid="$(devkit_field "$1" session_id)"
    [ -n "$sid" ] || sid="nosession"
    # Session ids come from the harness; keep only path-safe characters.
    sid="$(printf '%s' "$sid" | tr -cd 'A-Za-z0-9_-')"
    local dir="${TMPDIR:-/tmp}/harness-devkit/${sid:-nosession}"
    # A pre-planted symlink or a folder another user owns would redirect or leak the writes.
    if [ -L "${dir%/*}" ] || [ -L "$dir" ]; then return 1; fi
    mkdir -p "$dir" 2>/dev/null || return 1
    if [ ! -O "$dir" ] || [ ! -O "${dir%/*}" ]; then return 1; fi
    # Snapshots hold branch names, file paths and commit subjects; TMPDIR is not
    # per-user on every system.
    chmod 700 "$dir" 2>/dev/null
    chmod 700 "${dir%/*}" 2>/dev/null
    printf '%s' "$dir"
}

# devkit_context <PreToolUse|PostToolUse> <text> — print one advisory the model reads.
# Claude Code feeds a hook's plain stdout to the transcript, not to the model; only
# hookSpecificOutput.additionalContext reaches it. Both arguments go to Python as argv,
# so the text is never interpolated into code; json.dumps escapes quotes and newlines.
# No python3: prints nothing and returns 0, because an advisory must never block a tool call.
devkit_context() {
    python3 -c '
import json, os, sys
event = sys.argv[1]
# argv decodes bad bytes to lone surrogates, which cannot be printed: replace them visibly instead of dropping the advisory.
text = os.fsencode(sys.argv[2]).decode("utf-8", "replace")
print(json.dumps({"hookSpecificOutput": {"hookEventName": event, "additionalContext": text}}, ensure_ascii=False))
' "$1" "$2" 2>/dev/null || return 0
}
