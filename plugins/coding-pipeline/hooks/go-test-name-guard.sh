#!/usr/bin/env bash
# PreToolUse(Write|apply_patch) — block creating a Go test file that is not named after its source.
#
# A new `*_test.go` must pair with a source file in its directory (`foo.go` ->
# `foo_test.go`). The rule lives in git-hooks/go-test-name.sh, shared with
# checkpoint-m and pre-commit so the three gates cannot drift. That script judges
# paths that exist, so the guard asks it about a throwaway mirror of the target
# directory: file names only, nothing written into the tree. Existing files are
# never judged, because renaming them is the coder's call. An apply_patch payload
# names several files, one per line; every one is judged.
# Exit 2 blocks the call and prints the shared script's message on stderr, and
# only when the shared script exits 1 (its naming verdict). Every other outcome
# exits 0 silently: shared script not found, scratch mirror not made, shared
# script exiting anything but 0 or 1. A guard fault must never block every
# test-file Write (fail open, A05).
set -u
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=./hook-lib.sh
. "$SCRIPT_DIR/hook-lib.sh"

# block <message> — the agent learns the naming rule at the moment it writes.
block() {
    echo "BLOCKED $1" >&2
    exit 2
}

devkit_hook_enabled "pre:write:go-test-name" || exit 0

# scratch_verdict <shared> <abs> <rel> — runs the shared naming script on a mirror of the
# target directory. It runs in a subshell so the mirror is removed on every exit path.
# Prints the shared script's message and exits 1 only on its naming verdict; every other
# outcome exits 0 (fail open).
scratch_verdict() {
    local shared="$1" abs="$2" rel="$3" reldir realdir f out rc
    # SCRATCH is global on purpose: the EXIT trap runs after this function's locals are gone.
    SCRATCH=""
    trap '[ -z "$SCRATCH" ] || rm -rf "$SCRATCH"' EXIT
    SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/go-test-name.XXXXXX")" || exit 0
    # Mirror the target directory by name only, so the shared script sees the same
    # siblings and the same relative path it would see in the tree.
    reldir="$(dirname "$rel")"
    mkdir -p "$SCRATCH/$reldir" || exit 0
    realdir="$(dirname "$abs")"
    for f in "$realdir"/*.go; do
        [ -f "$f" ] && : > "$SCRATCH/$reldir/$(basename "$f")"
    done
    : > "$SCRATCH/$rel" || exit 0
    out="$(cd "$SCRATCH" && bash "$shared" "$rel" 2>&1)"
    rc=$?
    if [ "$rc" -eq 1 ]; then
        printf '%s' "$out"
        exit 1
    fi
    exit 0
}

# check_path <file_path> <cwd> — exits 2 (via block) when the path is a new Go test file
# the shared script rejects. Returns 0 for every other path and for an internal fault on
# this path (fail open), so the remaining paths of the same call are still judged.
check_path() {
    local target="$1" cwd="$2" abs rel shared="" cand out rc
    case "$target" in
        *_test.go) ;;
        *) return 0 ;;
    esac

    case "$target" in
        /*) abs="$target" ;;
        *) abs="$cwd/$target" ;;
    esac
    # Lexical normalisation: `..` must not let the mirror escape its scratch dir, and a
    # doubled slash must not hide the cwd prefix.
    abs="$(python3 -c 'import os, sys; print(os.path.normpath(sys.argv[1]))' "$abs" 2>/dev/null)"
    [ -n "$abs" ] || return 0

    # Only creation is judged: an existing file is rewritten or renamed by the coder's choice.
    [ -e "$abs" ] && return 0

    for cand in "$SCRIPT_DIR/../git-hooks/go-test-name.sh" "${HOME:-}/.claude/git-hooks/go-test-name.sh"; do
        if [ -n "${HOME:-}" ] || [ "$cand" != "/.claude/git-hooks/go-test-name.sh" ]; then
            if [ -f "$cand" ]; then
                shared="$cand"
                break
            fi
        fi
    done
    [ -n "$shared" ] || return 0

    case "$abs" in
        "$cwd"/*) rel="${abs#"$cwd"/}" ;;
        *) rel="${abs#/}" ;;
    esac

    out="$(scratch_verdict "$shared" "$abs" "$rel")"
    rc=$?
    [ "$rc" -eq 0 ] || block "$out"
    return 0
}

input=$(cat)
# One line per touched path: an apply_patch payload joins its paths with newlines.
targets="$(devkit_field "$input" file_path)"
cwd="$(devkit_field "$input" cwd)"
[ -n "$cwd" ] || cwd="$PWD"
cwd="$(python3 -c 'import os, sys; print(os.path.normpath(sys.argv[1]))' "$cwd" 2>/dev/null)"
[ -n "$cwd" ] || cwd="/"
while IFS= read -r target; do
    check_path "$target" "$cwd"
done <<< "$targets"
exit 0
