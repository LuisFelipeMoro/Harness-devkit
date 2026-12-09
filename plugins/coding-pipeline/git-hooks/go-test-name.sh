#!/usr/bin/env bash
# go-test-name.sh — a Go test file is named after the source file it tests.
#
# Go groups a package by directory, so a `*_test.go` whose `<stem>.go` is not in
# the same directory is a test filed under the wrong name: it is found by the
# next agent only by accident, and it invites a second test file for a source
# that already has one. The rule is go.md:119; this script is its one
# implementation, shared by checkpoint-m.sh, the pre-commit hook and the
# PreToolUse Write guard so the three gates never drift apart.
#
# Pairing: the stem is the file name minus `_test.go`, minus a trailing
# `_integration` or `_e2e`. A stem is paired when `<dir>/<stem>.go` exists, or
# when `<dir>/<stem>_*.go` exists (a platform split with no bare source). `main`,
# `export` and `example` stems are exempt, as are a directory holding no
# non-test `.go` file (test-only) and any path under `testdata/` or `vendor/`.
#
# Usage: go-test-name.sh <path>...
# Exit 0 — every path is paired, exempt, or not a `*_test.go`.
# Exit 1 — one or more paths are unpaired. One line per breach on stdout:
#          `go-test-name: <path> — no <stem>.go in <dir>; rename it after the
#          source it tests or add the tests to <candidates>`
#          where <candidates> lists the other `*_test.go` files in that
#          directory, or `its source's _test.go` when there are none.
# Exit 2 — misuse (no path given). Never read as a pass.
set -u
# Globs match hidden names too, as the find calls this replaces did.
shopt -s dotglob

usage() {
    echo "usage: go-test-name.sh <path>..." >&2
    exit 2
}

# One call judges many paths, often several in one directory, so each directory is listed once
# and the listing kept for the rest of the call: a glob of a 5000-entry directory costs ~10 ms, and
# a breach names the directory's tests on every line. Bash 3.2 has no associative arrays: the
# cached directories and their listings are parallel indexed arrays, searched in turn.
cache_dirs=()
cache_idx=()
cache_src=()
cache_tests=()

# dir_listing <dir> — sets LISTING_IDX, LISTING_SRC and LISTING_TESTS from the directory, reading
# it only on the first call for it. LISTING_IDX holds, one per line, every
# underscore prefix of each regular non-test *.go name: `foo_bar_linux.go` gives `foo_bar` and
# `foo`, the stems that `<stem>_*.go` pairs. LISTING_SRC is 1 when the directory holds a non-test
# *.go entry. LISTING_TESTS holds every *_test.go entry as "\n<name>", in glob order. -e or -L,
# not -f, for the entries that only need existing: a directory or a dangling link named *.go
# counts, as it did under find.
dir_listing() {
    local dir="$1" c name p i=0 n=${#cache_dirs[@]} tests=() idx=()
    while [ "$i" -lt "$n" ]; do
        if [ "${cache_dirs[$i]}" = "$dir" ]; then
            LISTING_IDX="${cache_idx[$i]}"
            LISTING_SRC="${cache_src[$i]}"
            LISTING_TESTS="${cache_tests[$i]}"
            return 0
        fi
        i=$((i + 1))
    done
    LISTING_IDX=""
    LISTING_SRC=0
    LISTING_TESTS=""
    for c in "$dir"/*_test.go; do
        { [ -e "$c" ] || [ -L "$c" ]; } || continue
        tests+=("${c##*/}")
    done
    [ "${#tests[@]}" -eq 0 ] || printf -v LISTING_TESTS '\n%s' "${tests[@]}"
    # The first non-test entry settles has_src, so a source-bearing directory is read in one step.
    for c in "$dir"/*.go; do
        { [ -e "$c" ] || [ -L "$c" ]; } || continue
        case "${c##*/}" in *_test.go) continue ;; esac
        LISTING_SRC=1
        break
    done
    # Only a name with an underscore has a prefix to pair, so the glob skips every other name.
    for c in "$dir"/*_*.go; do
        [ -f "$c" ] || continue
        name="${c##*/}"
        case "$name" in *_test.go) continue ;; esac
        # Removing the last `_...` each round yields every underscore prefix. The name ends in
        # .go, so no underscore sits in that suffix and each prefix leaves a `_` to match after it.
        p="$name"
        while :; do
            case "$p" in *_*) ;; *) break ;; esac
            p="${p%_*}"
            idx+=("$p")
        done
    done
    # Bash 3.2 appends a string in time quadratic in its length, so the names are joined once.
    [ "${#idx[@]}" -eq 0 ] || printf -v LISTING_IDX '%s\n' "${idx[@]}"
    cache_dirs+=("$dir")
    cache_idx+=("$LISTING_IDX")
    cache_src+=("$LISTING_SRC")
    cache_tests+=("$LISTING_TESTS")
}

# platform_paired <dir> <stem> — 0 when a non-test regular *.go in <dir> is named `<stem>_*.go`,
# judged from the LISTING_IDX that dir_listing set. The stem is matched as a literal line of that
# index, never as a glob: a glob character in a test's name matches only itself (SEC-6). A stem
# holding a newline cannot be one line of the index, so it is matched by glob instead.
platform_paired() {
    local c
    case "$2" in
        *$'\n'*)
            for c in "$1/$2"_*.go; do
                [ -f "$c" ] || continue
                case "$c" in *_test.go) ;; *) return 0 ;; esac
            done
            return 1
            ;;
    esac
    case $'\n'"$LISTING_IDX" in
        *$'\n'"$2"$'\n'*) return 0 ;;
    esac
    return 1
}

# check_path <path> — prints one breach line and returns 1 when unpaired. It forks nothing:
# the PreToolUse guard runs this under a 3 s timeout, and a fork per path (dirname, basename,
# find, grep, sed) overran it on a 200-path patch. Names come from parameter expansion and
# globs, which give the same text the external tools did.
check_path() {
    local path="$1" dir stem bn where name saved_ifs
    case "$path" in
        *_test.go) ;;
        *) return 0 ;;
    esac
    case "/$path" in
        */testdata/*|*/vendor/*) return 0 ;;
    esac
    [ -f "$path" ] || return 0
    # dirname: text before the last slash, trailing slashes dropped, "/" kept, "." when none.
    case "$path" in
        */*) dir="${path%/*}" ;;
        *) dir=. ;;
    esac
    dir="${dir%"${dir##*[!/]}"}"
    [ -n "$dir" ] || dir=/
    bn="${path##*/}"
    stem="${bn%_test.go}"
    case "$stem" in
        main|export|example) return 0 ;;
    esac
    stem="${stem%_integration}"
    stem="${stem%_e2e}"
    [ -f "$dir/$stem.go" ] && return 0
    # A platform-split package has foo_linux.go and foo_windows.go but no foo.go.
    dir_listing "$dir"
    platform_paired "$dir" "$stem" && return 0
    # A test-only directory has no source file to pair with.
    [ "$LISTING_SRC" -eq 1 ] || return 0
    # The other test files, in the glob's order, joined ", ". The directory's listing names this
    # path itself (it exists, and it is a *_test.go), so it is walked and left out. Splitting on
    # newlines with globbing off makes each name one word.
    where=""
    saved_ifs="$IFS"
    IFS=$'\n'
    set -f
    for name in $LISTING_TESTS; do
        [ "$name" = "$bn" ] && continue
        where="$where${where:+, }$name"
    done
    set +f
    IFS="$saved_ifs"
    [ -n "$where" ] || where="its source's _test.go"
    # An empty stem (mix/_test.go) reads `no .go in mix`; pre-v5 printed `_test.go.go` here.
    echo "go-test-name: $path — no $stem.go in $dir; rename it after the source it tests or add the tests to $where"
    return 1
}

[ $# -gt 0 ] || usage

breaches=0
for p in "$@"; do
    check_path "$p" || breaches=$((breaches + 1))
done

[ "$breaches" -eq 0 ] && exit 0
exit 1
