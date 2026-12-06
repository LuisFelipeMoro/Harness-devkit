#!/usr/bin/env bash
# Runs the verify test parts (.github/scripts/verify-tests/*.sh), each in its own
# bash process with its own TMPDIR, streams their output as it happens and sums
# the checks. The final line is read by CI and humans and its format is fixed:
#   verify tests: N passed, exit=E
# Usage: test-verify.sh [part ...]   (no argument runs every part and the floor)
set -u

D="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REAL_PARTS="$D/verify-tests"

# The fixture pair is honoured only together, so a real run can never lower its
# floor through the environment (SEC-1). An empty value counts as unset.
if [ -n "${DEVKIT_VERIFY_PARTS_DIR:-}" ] && [ -n "${DEVKIT_VERIFY_MIN_CHECKS:-}" ]; then
    PARTS_DIR="$DEVKIT_VERIFY_PARTS_DIR"
    MIN_CHECKS="$DEVKIT_VERIFY_MIN_CHECKS"
elif [ -n "${DEVKIT_VERIFY_PARTS_DIR:-}" ] || [ -n "${DEVKIT_VERIFY_MIN_CHECKS:-}" ]; then
    echo "FAIL: DEVKIT_VERIFY_PARTS_DIR and DEVKIT_VERIFY_MIN_CHECKS must be set together" >&2
    exit 2
else
    PARTS_DIR="$REAL_PARTS"
    MIN_CHECKS=717
fi
case "$MIN_CHECKS" in
    ''|*[!0-9]*) echo "FAIL: DEVKIT_VERIFY_MIN_CHECKS must be a whole number" >&2; exit 2 ;;
esac

# Discovery: every *.sh in the parts dir, sorted, except the shared header.
ALL_PARTS=""
for f in "$PARTS_DIR"/*.sh; do
    [ -f "$f" ] || continue
    name="${f##*/}"
    name="${name%.sh}"
    [ "$name" = _lib ] && continue
    ALL_PARTS="$ALL_PARTS $name"
done
set -f  # names are word-split below; a name must never glob

# Arguments are part names: allowlisted by the discovered parts, shaped
# [a-z0-9][a-z0-9-]*. Every argument is checked before any part runs.
if [ $# -eq 0 ]; then
    FULL=1
    SELECTED="$ALL_PARTS"
else
    FULL=0
    SELECTED=""
    for name in "$@"; do
        case "$name" in
            ''|[!a-z0-9]*|*[!a-z0-9-]*)
                echo "FAIL: part name '$name' is malformed; parts:$ALL_PARTS" >&2; exit 2 ;;
        esac
        case " $ALL_PARTS " in
            *" $name "*) ;;
            *) echo "FAIL: unknown part '$name'; parts:$ALL_PARTS" >&2; exit 2 ;;
        esac
        SELECTED="$SELECTED $name"
    done
fi

RUN_TMP="$(mktemp -d "${TMPDIR:-/tmp}/devkit-verify-run.XXXXXX")" || exit 1
[ -n "$RUN_TMP" ] || exit 1
trap 'rm -rf "$RUN_TMP"' EXIT INT TERM

# Each part: fresh bash, the real header, then the part; its output is teed line by
# line (never captured whole) and its last summary line is read back for the sum.
TOTAL_PASS=0
TOTAL_FAIL=0
for name in $SELECTED; do
    PDIR="$RUN_TMP/$name"
    mkdir -p "$PDIR" || exit 1
    OUT="$RUN_TMP/$name.out"
    TMPDIR="$PDIR" bash -c '. "$1"; . "$2"; echo "verify tests: $pass passed, exit=$fail"' \
        _ "$REAL_PARTS/_lib.sh" "$PARTS_DIR/$name.sh" 2>&1 | tee "$OUT"

    SUMMARY="$(grep '^verify tests: ' "$OUT" | tail -n 1)"
    PARSED="$(printf '%s\n' "$SUMMARY" | sed -n 's/^verify tests: \([0-9][0-9]*\) passed, exit=\([0-9][0-9]*\)$/\1 \2/p')"
    if [ -z "$PARSED" ]; then
        echo "FAIL: part $name ended without a summary line"
        TOTAL_FAIL=1
        continue
    fi
    PASSED="${PARSED% *}"
    PART_EXIT="${PARSED#* }"
    TOTAL_PASS=$((TOTAL_PASS + PASSED))
    if [ "$PART_EXIT" != 0 ]; then
        TOTAL_FAIL=1
    fi
done

# The floor applies to a full run only: a named part is a subset by design.
if [ "$FULL" = 1 ] && [ "$TOTAL_PASS" -lt "$MIN_CHECKS" ]; then
    echo "FAIL: check count $TOTAL_PASS is below the floor $MIN_CHECKS"
    TOTAL_FAIL=1
fi

echo "verify tests: $TOTAL_PASS passed, exit=$TOTAL_FAIL"
exit "$TOTAL_FAIL"
