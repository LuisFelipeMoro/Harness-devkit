#!/usr/bin/env bash
# debt-ledger.sh — lists every `shortcut:` decision marker and fails on any that
# names no upgrade trigger.
#
# WHY: a shortcut is a recorded ceiling, "in-memory, single process — move to
# Redis at 2 workers". The limit is the decision; the trigger says when to
# revisit it. A marker with no trigger is a deferral nobody will come back to,
# so it must stay visible and must not pass silently.
#
# Usage: debt-ledger.sh [--root DIR] [--diff BASE]
# Exit 0 — every counted marker names a trigger (M = 0).
# Exit 1 — at least one counted marker has no trigger (M > 0).
#          With --diff, only markers on lines added since BASE count toward M;
#          older ones print under `pre-existing:` and never fail.
# Exit 2 — root is not a directory, not a git repo, invalid or unknown base, or
#          git itself failed. Printed as `DEBT: UNMEASURED`, never a pass.
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=/dev/null
source "$SCRIPT_DIR/diff-lib.sh"

usage() { echo "usage: debt-ledger.sh [--root DIR] [--diff BASE]" >&2; exit 2; }

root="."
diff_mode=0
base=""
while [ $# -gt 0 ]; do
    case "$1" in
        --root)
            [ $# -ge 2 ] || usage
            root="$2"; shift 2 ;;
        --diff)
            [ $# -ge 2 ] || usage
            diff_mode=1; base="$2"; shift 2 ;;
        *) usage ;;
    esac
done

[ -d "$root" ] || { echo "DEBT: UNMEASURED — root is not a directory: $root" >&2; exit 2; }
cd "$root" || exit 2

if ! git rev-parse --show-toplevel >/dev/null 2>&1; then
    echo "DEBT: UNMEASURED — not a git repository" >&2
    exit 2
fi
top="$(git rev-parse --show-toplevel)" || exit 2

# Base validation (charset, unknown ref, uncommitted changes, empty diff) is
# diff-lib.sh's job, shared with every diff-scoped sensor.
if [ "$diff_mode" = 1 ]; then
    diff_files "DEBT" "$base" || exit 2
fi

# Test files are skipped by the same pattern tautology-scan.py uses, matched
# against the basename so `scripts/test-run.sh` is caught as well as `test_app.py`.
load_test_file_re "DEBT" || exit 2

# A marker: `#`, `//`, `/*` or `--`, optional space, then `shortcut:` — anywhere
# on the line, so it may trail code. Prose that merely contains the word
# (`the shortcut: convention`) has no comment prefix and does not match.
GREP_RE='(#|//|/\*|--)[[:space:]]?shortcut:'
MARKER_RE='(#|//|/\*|--)[[:space:]]?shortcut:(.*)$'
# SEC-4: the same path character class symbol-index.py uses (SAFE_PATH). A path outside it is
# skipped: never echoed, never counted. Written as a bracket expression with `]` and `[` first.
SAFE_PATH_RE='^[][A-Za-z0-9._@+/()$-]+$'

# is_safe_path <path> — byte-exact under any locale: in a UTF-8 locale bash ranges such as A-Z
# also match accented letters, which would widen the SEC-4 allowlist.
is_safe_path() {
    local LC_ALL=C
    [[ "$1" =~ $SAFE_PATH_RE ]]
}

# trim <text> — strip leading and trailing whitespace.
trim() {
    local s="$1"
    s="${s#"${s%%[![:space:]]*}"}"
    s="${s%"${s##*[![:space:]]}"}"
    printf '%s' "$s"
}

tmp="$(mktemp "${TMPDIR:-/tmp}/debt-ledger.XXXXXX")" || {
    echo "DEBT: UNMEASURED — could not create temp file" >&2
    exit 2
}
trap 'rm -f "$tmp"' EXIT

# -z: NUL after the path and after the line number, so a path containing a colon
# cannot be split into the wrong file:line.
git grep -n -z --full-name -I -E -e "$GREP_RE" > "$tmp" 2>/dev/null
grc=$?
if [ "$grc" -gt 1 ]; then
    echo "DEBT: UNMEASURED — git grep failed" >&2
    exit 2
fi

# added_set <path> — the new-file line numbers added since BASE, as " n n n ".
# Parsed from -U0 hunk headers, so each entry is a line present in HEAD.
added_set() {
    local path="$1" diff_txt dl spec start count i added=" "
    diff_txt="$(git -C "$top" diff -U0 --no-color "$base...HEAD" -- ":(literal)$path")" || {
        echo "DEBT: UNMEASURED — git diff failed for $path" >&2
        return 2
    }
    while IFS= read -r dl; do
        case "$dl" in
            "@@ "*)
                spec="${dl#*+}"
                spec="${spec%% @@*}"
                start="${spec%%,*}"
                count=1
                case "$spec" in *,*) count="${spec#*,}" ;; esac
                i=0
                while [ "$i" -lt "$count" ]; do
                    added="$added$((start + i)) "
                    i=$((i + 1))
                done ;;
        esac
    done <<EOF
$diff_txt
EOF
    printf '%s' "$added"
}

total=0
missing=0
new_rows=""
pre_rows=""
last_path=""
added=" "

while IFS= read -r -d '' path && IFS= read -r -d '' lineno && IFS= read -r content; do
    is_safe_path "$path" || continue
    case "$path" in *.md) continue ;; esac
    if [[ "$(basename "$path")" =~ $TEST_FILE_RE ]]; then
        continue
    fi

    if ! [[ "$content" =~ $MARKER_RE ]]; then
        echo "DEBT: UNMEASURED — marker in $path:$lineno did not parse" >&2
        exit 2
    fi
    text="$(trim "${BASH_REMATCH[2]}")"
    case "$text" in
        *'*/') text="$(trim "${text%\*/}")" ;;
    esac

    # Split at the LAST comma: the limit may itself contain commas, the trigger
    # is what follows the last one. No comma, or an empty trigger, is no-trigger.
    case "$text" in
        *,*)
            limit="$(trim "${text%,*}")"
            trigger="$(trim "${text##*,}")" ;;
        *)
            limit="$text"
            trigger="" ;;
    esac
    shown="$trigger"
    [ -n "$shown" ] || shown="no-trigger"
    row="$path:$lineno — $limit — $shown"

    new=1
    if [ "$diff_mode" = 1 ]; then
        if [ "$path" != "$last_path" ]; then
            last_path="$path"
            added="$(added_set "$path")" || exit 2
        fi
        case "$added" in
            *" $lineno "*) new=1 ;;
            *) new=0 ;;
        esac
    fi

    total=$((total + 1))
    if [ "$new" = 1 ]; then
        new_rows="$new_rows$row"$'\n'
        [ -n "$trigger" ] || missing=$((missing + 1))
    else
        pre_rows="$pre_rows  $row"$'\n'
    fi
done < "$tmp"

printf '%s' "$new_rows"
if [ -n "$pre_rows" ]; then
    echo "pre-existing:"
    printf '%s' "$pre_rows"
fi
echo "$total shortcuts, $missing with no trigger."

[ "$missing" -gt 0 ] && exit 1
exit 0
