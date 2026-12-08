#!/usr/bin/env bash
# PreToolUse(Write|apply_patch) — block creating a Go test file that is not named after its source.
#
# A new `*_test.go` must pair with a source file in its directory (`foo.go` ->
# `foo_test.go`). The rule lives in git-hooks/go-test-name.sh, shared with
# checkpoint-m and pre-commit so the three gates cannot drift. That script judges
# paths that exist, so the guard asks it about a throwaway mirror of the target
# directories: file names only, nothing written into the tree. Existing files are
# never judged, because renaming them is the coder's call. An apply_patch payload
# names several files, one per line; every new one is judged in ONE shared-script call
# over one mirror, so the guard stays inside the 3 s hook timeout. A patch over
# PATH_CAP paths is blocked outright, since a timed-out hook does not block.
# Exit 2 blocks the call and prints the reason on stderr: the shared script's naming verdict
# (exit 1), the PATH_CAP refusal, or a directory collision the mirror cannot keep apart.
# Every other outcome exits 0 silently: shared script not found, scratch mirror not made,
# shared script exiting anything but 0 or 1. A guard fault must never block every
# test-file Write (fail open, A05).
set -u
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=./hook-lib.sh
. "$SCRIPT_DIR/hook-lib.sh"

# The most paths one call may name. Above it the guard cannot judge them all within its
# timeout, so the call is refused with the cap named. Each judged path costs a mirror entry per
# sibling source in its directory, so the cap sits where 200 new tests in 40-source directories
# measured 2.4 s idle; 100 measures 1.24 s. tasks-state-guard.sh is cheaper and keeps 200.
PATH_CAP=100

# block <message> — the agent learns the naming rule at the moment it writes.
block() {
    echo "BLOCKED $1" >&2
    exit 2
}

devkit_hook_enabled "pre:write:go-test-name" || exit 0

# new_test_pairs <cwd> reads every target on stdin and prints, for each new `*_test.go` (one
# that does not exist yet), two lines: its normalised absolute path, then its path relative
# to cwd (or without the leading slash when outside cwd). Existing files print nothing.
# Exit 3 when two targets land in one relative directory from two real directories: the
# mirror could not keep their siblings apart, so the caller blocks rather than guess.
new_test_pairs() {
    python3 -I -c '
import os, sys
cwd = os.path.normpath(sys.argv[1])
seen = {}
for target in sys.stdin.read().split("\n"):
    if not target.endswith("_test.go"):
        continue
    ab = os.path.normpath(target if target.startswith("/") else os.path.join(cwd, target))
    # Only creation is judged: renaming an existing file is a choice its author makes.
    if os.path.exists(ab):
        continue
    rel = ab[len(cwd) + 1:] if ab.startswith(cwd + "/") else ab.lstrip("/")
    reldir = os.path.dirname(rel) or "."
    if seen.setdefault(reldir, os.path.dirname(ab)) != os.path.dirname(ab):
        sys.exit(3)
    print(ab)
    print(rel)
' "$1" 2>/dev/null
}

# judge_all <shared> <pairs> — runs the shared naming script once over a mirror of every
# target directory. The mirror holds each directory's sibling .go names plus the targets, so
# the shared script sees the same pairing it would see in the tree. It runs in a subshell so
# the mirror is removed on every exit path. Prints the shared script's message and exits 1
# only on its naming verdict; every other outcome exits 0 (fail open).
judge_all() {
    local shared="$1" pairs="$2" abs rel reldir realdir f out rc k
    local rels=() dirs=() realdirs=() mirrored=$'\n'
    # SCRATCH is global on purpose: the EXIT trap runs after this function's locals are gone.
    SCRATCH=""
    trap '[ -z "$SCRATCH" ] || rm -rf "$SCRATCH"' EXIT
    SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/go-test-name.XXXXXX")" || exit 0
    # First pass: each target directory is named once, however many of its files the patch
    # names, so every mirror directory is made by one mkdir rather than one fork apiece.
    while IFS= read -r abs && IFS= read -r rel; do
        case "$rel" in
            */*) reldir="${rel%/*}" ;;
            *) reldir="." ;;
        esac
        rels+=("$rel")
        case "$mirrored" in
            *$'\n'"$reldir"$'\n'*) ;;
            *)
                mirrored="$mirrored$reldir"$'\n'
                realdir="${abs%/*}"
                [ -n "$realdir" ] || realdir="/"
                dirs+=("$SCRATCH/$reldir")
                realdirs+=("$realdir")
                ;;
        esac
    done <<< "$pairs"
    [ "${#rels[@]}" -gt 0 ] || exit 0
    mkdir -p "${dirs[@]}" || exit 0
    for k in "${!dirs[@]}"; do
        for f in "${realdirs[$k]}"/*.go; do
            [ -f "$f" ] && : > "${dirs[$k]}/${f##*/}"
        done
    done
    for rel in "${rels[@]}"; do
        : > "$SCRATCH/$rel" || exit 0
    done
    out="$(cd "$SCRATCH" && bash "$shared" "${rels[@]}" 2>&1)"
    rc=$?
    if [ "$rc" -eq 1 ]; then
        printf '%s' "$out"
        exit 1
    fi
    exit 0
}

input=$(cat)
# One line per touched path: an apply_patch payload joins its paths with newlines.
targets="$(devkit_field "$input" file_path)"
cwd="$(devkit_field "$input" cwd)"
[ -n "$cwd" ] || cwd="$PWD"

count="$(printf '%s\n' "$targets" | grep -c .)"
if [ "$count" -gt "$PATH_CAP" ]; then
    block "go-test-name: apply_patch names $count paths, over the $PATH_CAP-path cap this guard judges per call — split the patch so every new test file is judged."
fi

pairs="$(printf '%s\n' "$targets" | new_test_pairs "$cwd")"
pairs_rc=$?
if [ "$pairs_rc" -eq 3 ]; then
    block "go-test-name: two new test files in this patch resolve to one directory from two real locations, so they cannot be judged together; split the patch."
fi
[ "$pairs_rc" -eq 0 ] || exit 0
[ -n "$pairs" ] || exit 0

shared=""
for cand in "$SCRIPT_DIR/../git-hooks/go-test-name.sh" "${HOME:-}/.claude/git-hooks/go-test-name.sh"; do
    if [ -n "${HOME:-}" ] || [ "$cand" != "/.claude/git-hooks/go-test-name.sh" ]; then
        if [ -f "$cand" ]; then
            shared="$cand"
            break
        fi
    fi
done
[ -n "$shared" ] || exit 0

out="$(judge_all "$shared" "$pairs")"
rc=$?
[ "$rc" -eq 0 ] || block "$out"
exit 0
