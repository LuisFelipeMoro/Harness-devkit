#!/usr/bin/env bash
# PreToolUse(Write|Edit|MultiEdit) — block a hand edit of a plan's tasks.json.
#
# tasks.json holds the status of every Tasks row and its embedded checksum. Only
# scripts/tasks_state.py may write it: a hand edit can drop or reorder rows, or
# forge a status the next session would trust. The match is on the normalised absolute
# path, one directory level under docs/plans (parent dir resolved, so a symlinked dir cannot bypass it), so ordinary json files are never judged.
# An apply_patch payload names several files, one per line; every one is judged, so a
# plan file cannot hide behind a harmless first path.
# Exit 2 blocks the call and prints the reason on stderr. Every other outcome exits 0:
# a path that does not match, a malformed payload, or an internal fault. A guard fault
# must never block every Write (fail open, SEC-4).
set -u
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=./hook-lib.sh
. "$SCRIPT_DIR/hook-lib.sh"

# block — the agent learns the tool-ownership rule at the moment it tries the edit.
block() {
    echo "BLOCKED tasks.json is written only by scripts/tasks_state.py (init / set) — a hand edit can drop or reorder rows." >&2
    exit 2
}

devkit_hook_enabled "pre:write:tasks-state" || exit 0

# check_path <file_path> <cwd> — exits 2 (via block) when the path is a plan's tasks.json.
# Returns 0 for every other path and for an internal fault on this path (fail open), so the
# remaining paths of the same call are still judged.
check_path() {
    local target="$1" cwd="$2" abs tail seg
    # Cheap pre-filter, case-insensitive: macOS filesystems fold case, so TASKS.JSON is the same file.
    case "$(printf '%s' "$target" | tr '[:upper:]' '[:lower:]')" in
        *tasks.json) ;;
        *) return 0 ;;
    esac
    case "$target" in
        /*) abs="$target" ;;
        *) abs="$cwd/$target" ;;
    esac
    # Resolve the parent directory (symlinks, `..`, doubled slashes) so neither a symlinked
    # plan dir nor a lexical trick hides the plan path; the whole resolved path is case-folded
    # because a case-insensitive filesystem treats DOCS/Plans as docs/plans.
    abs="$(python3 -c 'import os, sys
d, b = os.path.split(sys.argv[1])
print(os.path.join(os.path.realpath(d), b).casefold())' "$abs" 2>/dev/null)" || return 0
    [ -n "$abs" ] || return 0

    case "$abs" in
        */docs/plans/*/tasks.json) ;;
        *) return 0 ;;
    esac

    # One directory level under plans: the `*` above also matches slashes, so the segment
    # between `docs/plans/` and the file name must hold no further slash. The LAST docs/plans/
    # is the plan's: a checkout whose own path holds docs/plans/ must not hide a plan file.
    tail="${abs##*/docs/plans/}"
    seg="${tail%/*}"
    case "$seg" in
        */*) return 0 ;;
    esac

    block
}

input=$(cat)
# One line per touched path: an apply_patch payload joins its paths with newlines.
targets="$(devkit_field "$input" file_path)"
cwd="$(devkit_field "$input" cwd)"
[ -n "$cwd" ] || cwd="$PWD"
while IFS= read -r target; do
    check_path "$target" "$cwd"
done <<< "$targets"
exit 0
