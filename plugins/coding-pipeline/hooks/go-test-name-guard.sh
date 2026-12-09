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
# over one mirror, so the guard stays inside the 3 s hook timeout. A patch creating over
# PATH_CAP test files, or whose work (see WORK_BUDGET) is over budget, is blocked outright,
# since a timed-out hook does not block.
# Exit 2 blocks the call and prints the reason on stderr: the shared script's naming verdict
# (exit 1), the PATH_CAP or WORK_BUDGET refusal, or a directory collision the mirror cannot
# keep apart.
# Every other outcome exits 0 silently: shared script not found, scratch mirror not made,
# shared script exiting anything but 0 or 1. A guard fault must never block every
# test-file Write (fail open, A05).
set -u
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=./hook-lib.sh
. "$SCRIPT_DIR/hook-lib.sh"

# The most new test files one call may create. Above it the guard cannot judge them all within the
# 3 s hook timeout (a timed-out hook does not block), so the call is refused with the cap named. Only
# creations are judged, so ordinary files in the same patch never count. tasks-state-guard.sh keeps
# its own 200-path cap for the same reason; this one is lower because each new test brings a mirror
# entry and its directory's sibling work, which WORK_BUDGET bounds in turn.
PATH_CAP=100

# The most work one call may judge, in units: one per new test file, plus one per sibling *.go entry
# (test files included) of each directory a new test sits in, since the mirror makes a file for every
# one of them. Measured on the scratch copy, idle, /bin/bash 3.2, macOS, median-of-three: 100 new tests
# in 100 directories of 24 sources (work 2500) 1.30 s; 1 directory of 2400 platform-split sources with
# 50 new paired tests (work 2450) 1.27 s; 1 directory of 2499 sources with 1 new test (work 2500) 1.02 s.
# 2500 keeps every judged shape under the 1.5 s idle bound. Like PATH_CAP, it exists so one call
# finishes inside the 3 s hook timeout; tasks-state-guard.sh's 200-path cap has the same purpose.
WORK_BUDGET=2500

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

# judge_all <shared> <pairs> — runs the shared naming script once over a scratch mirror of every
# target directory. The mirror holds one entry per sibling *.go (the shared script sees the same
# names and kinds it would in the tree) plus the new test files; the shared script alone decides
# pairing, so this guard carries no naming rule. Runs in a subshell so the mirror is removed on
# every exit path. Prints the reason and exits 1 on the shared script's naming verdict or on the
# WORK_BUDGET refusal; every other outcome exits 0 (fail open). Each helper takes its inputs as
# arguments and answers on stdout or by exit status: none writes a variable it did not declare.
judge_all() {
    local shared="$1" pairs="$2" dirmap work rel n=0
    local rels=()
    while IFS= read -r rel; do
        n=$((n + 1))
        # pairs alternates absolute and relative paths; the relative one is every second line.
        [ $((n % 2)) -eq 0 ] && rels+=("$rel")
    done <<< "$pairs"
    [ "${#rels[@]}" -gt 0 ] || exit 0
    dirmap="$(target_dirs "$pairs")"
    work="$(patch_work "${#rels[@]}" "$dirmap")"
    if [ "$work" -gt "$WORK_BUDGET" ]; then
        printf '%s' "go-test-name: the new test files of this patch cost $work units to judge (the sibling .go files of their directories plus the new test files), over the $WORK_BUDGET-unit work budget this guard judges per call — split the patch so every new test file is judged."
        exit 1
    fi
    # SCRATCH is global on purpose: the EXIT trap runs after this function's locals are gone.
    SCRATCH=""
    trap '[ -z "$SCRATCH" ] || rm -rf "$SCRATCH"' EXIT
    SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/go-test-name.XXXXXX")" || exit 0
    build_mirror "$SCRATCH" "$dirmap" "${rels[@]}" || exit 0
    run_shared "$shared" "$SCRATCH" "${rels[@]}"
}

# target_dirs <pairs> — prints each distinct judged directory once, as two lines: its path relative
# to cwd ("." for cwd itself), then its real absolute path. The collision check in new_test_pairs
# guarantees one real directory per relative directory.
target_dirs() {
    local abs rel reldir realdir r known
    local seen=()
    while IFS= read -r abs && IFS= read -r rel; do
        case "$rel" in
            */*) reldir="${rel%/*}" ;;
            *) reldir="." ;;
        esac
        known=0
        if [ "${#seen[@]}" -gt 0 ]; then
            for r in "${seen[@]}"; do
                [ "$r" = "$reldir" ] && known=1 && break
            done
        fi
        [ "$known" -eq 1 ] && continue
        seen+=("$reldir")
        # A test directly under / has an empty ${abs%/*}; emit "/" so the record is never empty.
        realdir="${abs%/*}"
        [ -n "$realdir" ] || realdir="/"
        printf '%s\n%s\n' "$reldir" "$realdir"
    done <<< "$1"
}

# patch_work <new-tests> <dirmap> — prints the cost: one unit per new test file, plus one per
# sibling *.go entry (test files included) of every judged directory. Counted by glob before any
# mirror entry is made, so a patch over WORK_BUDGET is refused whatever its path count.
patch_work() {
    local work="$1" reldir realdir sibs
    shopt -s nullglob dotglob
    while IFS= read -r reldir && IFS= read -r realdir; do
        sibs=("$realdir"/*.go)
        work=$((work + ${#sibs[@]}))
    done <<< "$2"
    shopt -u nullglob dotglob
    printf '%s\n' "$work"
}

# mirror_entry <src> <dst> <scratch> — makes <dst> the kind of entry <src> is, for every test the
# shared script runs on it: a regular file, a directory, or (for a dangling link) a link to nothing.
mirror_entry() {
    if [ -f "$1" ]; then
        : > "$2"
    elif [ -e "$1" ]; then
        mkdir "$2"
    elif [ -L "$1" ]; then
        ln -s "$3/no-such-target" "$2"
    fi
}

# build_mirror <scratch> <dirmap> <rel>... — the scratch copy: every judged directory's sibling *.go
# entries, then the new test files. Nothing is paired here; the shared script reads the mirror
# exactly as it would the tree. Exit status 1 on any fault.
build_mirror() {
    local scratch="$1" dirmap="$2" reldir realdir c rel
    shift 2
    shopt -s nullglob dotglob
    while IFS= read -r reldir && IFS= read -r realdir; do
        mkdir -p "$scratch/$reldir" || return 1
        for c in "$realdir"/*.go; do
            mirror_entry "$c" "$scratch/$reldir/${c##*/}" "$scratch" || return 1
        done
    done <<< "$dirmap"
    shopt -u nullglob dotglob
    for rel in "$@"; do
        : > "$scratch/$rel" || return 1
    done
    return 0
}

# run_shared <shared> <scratch> <rel>... — the shared naming script over every new test, run inside
# the mirror. Exit 1 with its breach text when it names one; any other outcome (0, or a fault) passes.
run_shared() {
    local shared="$1" scratch="$2" out rc
    shift 2
    out="$(cd "$scratch" && bash "$shared" "$@" 2>&1)"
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

pairs="$(printf '%s\n' "$targets" | new_test_pairs "$cwd")"
pairs_rc=$?
if [ "$pairs_rc" -eq 3 ]; then
    block "go-test-name: two new test files in this patch resolve to one directory from two real locations, so they cannot be judged together; split the patch."
fi
[ "$pairs_rc" -eq 0 ] || exit 0
[ -n "$pairs" ] || exit 0

# Two lines per new test file (absolute, then relative). Only creations cost the guard, so
# only they count toward the cap: a patch of ordinary files is never refused for its length.
new_lines="$(printf '%s\n' "$pairs" | grep -c .)"
new_count=$((new_lines / 2))
if [ "$new_count" -gt "$PATH_CAP" ]; then
    block "go-test-name: apply_patch creates $new_count new test files, over the $PATH_CAP-path cap this guard judges per call — split the patch so every new test file is judged."
fi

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
