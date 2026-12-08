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

# The most new test files one call may create. Above it the guard cannot judge them all within its
# timeout, so the call is refused with the cap named. Only creations are judged, so ordinary files
# in the same patch never count. tasks-state-guard.sh is cheaper and keeps 200.
PATH_CAP=100

# The most work one call may judge, in units of one file read or written. Per judged directory:
# its *.go files (the glob that lists it), plus for each new test there its walk over the
# directory's tests (the breach text names every one). Measured on the scratch copy, idle, bash
# 3.2, macOS: 100 new tests in 100 directories of 40 sources (work 4100) 0.79 s; 100 tests in 100
# directories of 49 sources (work 5000) 0.84 s; 1 directory of 2500 sources with 50 tests (work
# 5000) 0.54 s; 50 directories of 100 sources with 100 tests (work 5200) 0.71 s. 5000 keeps the
# at-cap shape judged and every measured shape under the 1.5 s idle bound.
WORK_BUDGET=5000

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
# the mirror is removed on every exit path. Prints the reason and exits 1 on the shared script's
# naming verdict or on the WORK_BUDGET refusal; every other outcome exits 0 (fail open).
judge_all() {
    local shared="$1" pairs="$2" abs rel reldir realdir dir out rc i k cur c name p stems s bn r idx saved_ifs prefixes field
    local rels=() dstems=() dnew=() dirs=() realdirs=() reldirs=() sibs=() tsts=() work=0
    # SCRATCH is global on purpose: the EXIT trap runs after this function's locals are gone.
    SCRATCH=""
    trap '[ -z "$SCRATCH" ] || rm -rf "$SCRATCH"' EXIT
    SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/go-test-name.XXXXXX")" || exit 0
    # First pass: each target directory is recorded once, however many of its files the patch
    # names, so its mirror directory is made by one mkdir rather than one fork apiece. Each
    # target keeps its directory index and its stem (the name the shared script pairs by).
    while IFS= read -r abs && IFS= read -r rel; do
        case "$rel" in
            */*) reldir="${rel%/*}" ;;
            *) reldir="." ;;
        esac
        idx=-1
        i=0
        if [ "${#reldirs[@]}" -gt 0 ]; then
            for r in "${reldirs[@]}"; do
                if [ "$r" = "$reldir" ]; then
                    idx=$i
                    break
                fi
                i=$((i + 1))
            done
        fi
        if [ "$idx" -lt 0 ]; then
            realdir="${abs%/*}"
            [ -n "$realdir" ] || realdir="/"
            reldirs+=("$reldir")
            dirs+=("$SCRATCH/$reldir")
            realdirs+=("$realdir")
            dstems+=($'\n')
            dnew+=(0)
            idx=$((${#reldirs[@]} - 1))
        fi
        # The stem a target pairs by: its name minus _test.go, then a trailing _integration or _e2e.
        bn="${rel##*/}"
        s="${bn%_test.go}"
        s="${s%_integration}"
        s="${s%_e2e}"
        rels+=("$rel")
        dnew[$idx]=$((dnew[$idx] + 1))
        dstems[$idx]="${dstems[$idx]}|$s"$'\n'
    done <<< "$pairs"
    [ "${#rels[@]}" -gt 0 ] || exit 0
    # The work is measured per judged directory: its *.go siblings (a glob each), plus each new
    # test's walk over the directory's tests (the breach text names them all). Counted by glob
    # before any mirror entry is made, so a patch over WORK_BUDGET is refused whatever its path count.
    shopt -s nullglob
    k=0
    for realdir in "${realdirs[@]}"; do
        sibs=("$realdir"/*.go)
        tsts=("$realdir"/*_test.go)
        work=$((work + ${#sibs[@]} + dnew[k] * (${#tsts[@]} + dnew[k])))
        k=$((k + 1))
    done
    shopt -u nullglob
    if [ "$work" -gt "$WORK_BUDGET" ]; then
        printf '%s' "go-test-name: the new test files of this patch cost $work units to judge in their directories, over the $WORK_BUDGET-unit work budget this guard judges per call — split the patch so every new test file is judged."
        exit 1
    fi
    mkdir -p "${dirs[@]}" || exit 0
    # Mirror: every sibling *_test.go (the shared script names them), the source a target pairs
    # with (its stem's file, or a platform part `<stem>_*.go`), and one source sibling so the
    # directory is not test-only. Any other source cannot change a verdict or its text, and a
    # file creation is the costly step, so the rest is not copied. Underscore names are indexed
    # once per directory; a stem is then one line lookup, not a pass over every sibling.
    shopt -s nullglob
    k=0
    for realdir in "${realdirs[@]}"; do
        cur=$k
        k=$((k + 1))
        dir="${dirs[$cur]}"
        stems="${dstems[$cur]}"
        prefixes=$'\n'
        for c in "$realdir"/*_*.go; do
            [ -f "$c" ] || continue
            name="${c##*/}"
            case "$name" in *_test.go) continue ;; esac
            p="$name"
            while :; do
                case "$p" in *_*) ;; *) break ;; esac
                p="${p%_*}"
                prefixes="$prefixes$p"$'\n'
            done
        done
        for c in "$realdir"/*_test.go; do
            [ -f "$c" ] && : > "$dir/${c##*/}"
        done
        for c in "$realdir"/*.go; do
            [ -f "$c" ] || continue
            name="${c##*/}"
            case "$name" in *_test.go) continue ;; esac
            : > "$dir/$name"
            break
        done
        # Each stem is stored as "|<stem>", so no line is empty and the empty stem survives the split.
        saved_ifs="$IFS"
        IFS=$'\n'
        set -f
        for field in $stems; do
            IFS="$saved_ifs"
            set +f
            s="${field#|}"
            [ -f "$realdir/$s.go" ] && : > "$dir/$s.go"
            case $'\n'"$prefixes" in
                *$'\n'"$s"$'\n'*)
                    for c in "$realdir/$s"_*.go; do
                        [ -f "$c" ] || continue
                        name="${c##*/}"
                        case "$name" in *_test.go) continue ;; esac
                        : > "$dir/$name"
                    done
                    ;;
            esac
            set -f
            IFS=$'\n'
        done
        set +f
        IFS="$saved_ifs"
    done
    shopt -u nullglob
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
