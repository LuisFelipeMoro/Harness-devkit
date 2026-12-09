#!/usr/bin/env bash
# PreToolUse(Write|Edit|MultiEdit|apply_patch) — block a hand edit of a plan's tasks.json.
#
# tasks.json holds the status of every Tasks row and its embedded checksum. Only
# scripts/tasks_state.py may write it: a hand edit can drop or reorder rows, or
# forge a status the next session would trust. The match is on the normalised absolute
# path, one directory level under docs/plans (parent dir resolved, so a symlinked dir cannot bypass it), so ordinary json files are never judged.
# An apply_patch payload names several files, one per line; every one is judged in ONE
# python3 call, so the guard stays inside the 3 s hook timeout. A timed-out hook does not
# block, so a patch over PATH_CAP paths is blocked outright rather than judged late.
# Exit 2 blocks the call and prints the reason on stderr. Every other outcome exits 0:
# a path that does not match, a malformed payload, or an internal fault. A guard fault
# must never block every Write (fail open, SEC-4).
set -u
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=./hook-lib.sh
. "$SCRIPT_DIR/hook-lib.sh"

# The most paths one call may name. Above it the guard cannot judge them all within the 3 s hook
# timeout (a timed-out hook does not block), so the call is refused with the cap named.
# go-test-name-guard.sh has its own, tighter limits (PATH_CAP new test files, WORK_BUDGET units of
# mirrored work) for the same reason: it builds a scratch mirror per call, where this guard makes
# one python3 call.
PATH_CAP=200

# block [message] — the agent learns the rule at the moment it tries the edit.
block() {
    echo "BLOCKED ${1:-tasks.json is written only by scripts/tasks_state.py (init / set) — a hand edit can drop or reorder rows.}" >&2
    exit 2
}

devkit_hook_enabled "pre:write:tasks-state" || exit 0

input=$(cat)
# One line per touched path: an apply_patch payload joins its paths with newlines.
targets="$(devkit_field "$input" file_path)"
cwd="$(devkit_field "$input" cwd)"
[ -n "$cwd" ] || cwd="$PWD"

count="$(printf '%s\n' "$targets" | grep -c .)"
if [ "$count" -gt "$PATH_CAP" ]; then
    block "apply_patch names $count paths, over the $PATH_CAP-path cap this guard judges per call — split the patch so every path is judged."
fi

# find_protected reads every target on stdin and prints the first one that is a plan's
# tasks.json: a pre-filter (case-insensitive, since macOS folds case), then the parent
# directory is resolved and the whole path case-folded. A path that faults is skipped, so
# the rest of the call is still judged (fail open).
find_protected() {
    python3 -I -c '
import fnmatch, os, sys
cwd = sys.argv[1]
for target in sys.stdin.read().split("\n"):
    if not target.lower().endswith("tasks.json"):
        continue
    try:
        ab = target if target.startswith("/") else os.path.join(cwd, target)
        d, b = os.path.split(ab)
        ab = os.path.join(os.path.realpath(d), b).casefold()
    except Exception:
        continue
    if not fnmatch.fnmatchcase(ab, "*/docs/plans/*/tasks.json"):
        continue
    # One directory level under plans. The LAST docs/plans/ marks the plan, so a checkout
    # whose own path holds docs/plans/ cannot hide a plan file.
    tail = ab.rsplit("/docs/plans/", 1)[1]
    if "/" in tail.rsplit("/", 1)[0]:
        continue
    print(target)
    break
' "$cwd" 2>/dev/null
}

hit="$(printf '%s\n' "$targets" | find_protected)" || hit=""
if [ -n "$hit" ]; then
    block
fi
exit 0
