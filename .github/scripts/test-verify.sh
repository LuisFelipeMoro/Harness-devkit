#!/usr/bin/env bash
# Runs the verify test parts (.github/scripts/verify-tests/test-*.sh), each in its own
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
    MIN_CHECKS=726
fi
case "$MIN_CHECKS" in
    ''|*[!0-9]*) echo "FAIL: DEVKIT_VERIFY_MIN_CHECKS must be a whole number" >&2; exit 2 ;;
esac

# Discovery: every test-<part>.sh in the parts dir, sorted. The test- prefix is what
# the sensors recognise as a test file; the shared header _lib.sh never matches it.
ALL_PARTS=""
for f in "$PARTS_DIR"/test-*.sh; do
    [ -f "$f" ] || continue
    name="${f##*/}"
    name="${name#test-}"
    name="${name%.sh}"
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

# Parallel width. Empty counts as unset; anything else that is not a positive whole
# number is refused before any part runs, so a typo never runs unbounded or serial.
JOBS="${DEVKIT_VERIFY_JOBS:-4}"
case "$JOBS" in
    0*|*[!0-9]*)
        echo "FAIL: DEVKIT_VERIFY_JOBS must be a positive whole number, got '$JOBS'" >&2
        echo "usage: DEVKIT_VERIFY_JOBS=<n> bash .github/scripts/test-verify.sh [part ...]   (n >= 1, default 4)" >&2
        exit 2 ;;
esac

RUN_TMP="$(mktemp -d "${TMPDIR:-/tmp}/devkit-verify-run.XXXXXX")" || exit 1
[ -n "$RUN_TMP" ] || exit 1
trap 'rm -rf "$RUN_TMP"' EXIT

NAMES=($SELECTED)  # word-split under set -f: a name is never a glob
N=${#NAMES[@]}
TOTAL_PASS=0
TOTAL_FAIL=0

# Sums one part's last summary line. A part that ended without one is a failure,
# never a silent zero.
account() {  # account <name>
    local name="$1" summary parsed passed part_exit
    summary="$(grep '^verify tests: ' "$RUN_TMP/$name.out" | tail -n 1)"
    parsed="$(printf '%s\n' "$summary" | sed -n 's/^verify tests: \([0-9][0-9]*\) passed, exit=\([0-9][0-9]*\)$/\1 \2/p')"
    if [ -z "$parsed" ]; then
        echo "FAIL: part $name ended without a summary line"
        TOTAL_FAIL=1
        return 0
    fi
    passed="${parsed% *}"
    part_exit="${parsed#* }"
    TOTAL_PASS=$((TOTAL_PASS + passed))
    if [ "$part_exit" != 0 ]; then
        TOTAL_FAIL=1
    fi
    return 0
}

# in_group <cmd...> — exec <cmd> as the leader of its own process group. python calls
# setpgid(0,0) then execs, so the pid it keeps is also the pgid (the break-run.sh idiom).
# Every part runs through it, so an interrupt signals the part AND everything it started.
in_group() {
    python3 -c 'import os, sys
os.setpgid(0, 0)
os.execvp(sys.argv[1], sys.argv[1:])' "$@"
}

# part_cmd <name> — runs one part as the leader of its own group. The part writes its own
# pid (== its pgid) first, so an interrupt can find the group while the part is running.
# Callers run it inside a subshell, so the TMPDIR export never leaks into the runner.
part_cmd() {  # part_cmd <name>
    local name="$1"
    TMPDIR="$RUN_TMP/$name"
    export TMPDIR
    in_group bash -c 'echo $$ >"$3"; . "$1"; . "$2"; echo "verify tests: $pass passed, exit=$fail"' \
        _ "$REAL_PARTS/_lib.sh" "$PARTS_DIR/test-$name.sh" "$RUN_TMP/$name.pid" </dev/null
}

# JOBS=1: one part at a time, output teed line by line as it is produced. The subshell
# holds the part's group leader and reaps it as soon as the part ends.
run_streamed() {  # run_streamed <name>
    local name="$1"
    mkdir -p "$RUN_TMP/$name" || exit 1
    ( part_cmd "$name" 2>&1 | tee "$RUN_TMP/$name.out" ) &
    wait $!
    : >"$RUN_TMP/$name.done"
}

# JOBS>1: the part runs in the background; its output goes to a file and a .done
# marker is written when it ends, so the reader can print it later, in part order.
start_part() {  # start_part <name>
    local name="$1"
    mkdir -p "$RUN_TMP/$name" || exit 1
    (
        part_cmd "$name" >"$RUN_TMP/$name.out" 2>&1
        : >"$RUN_TMP/$name.done"
    ) &
}

# stop_group <pgid> — TERM the whole group, poll until it is gone or 5 s of wall clock have
# passed (date +%s, so a wide tree cannot stretch the bound), then KILL the group. A group
# that is already gone is not an error: its launcher writes the marker either way.
stop_group() {  # stop_group <pgid>
    local pgid="$1" deadline
    {
        kill -TERM -- "-$pgid" 2>/dev/null || kill -TERM "$pgid" 2>/dev/null
        deadline=$(( $(date +%s) + 5 ))
        while kill -0 -- "-$pgid" 2>/dev/null && [ "$(date +%s)" -lt "$deadline" ]; do
            sleep 0.1
        done
        kill -KILL -- "-$pgid" 2>/dev/null
        kill -KILL "$pgid" 2>/dev/null
    } 2>/dev/null
    return 0
}

# Interrupt: stop every part still running — its whole process group, so grandchildren and
# deeper ones go too — let the launchers finish writing their markers, then exit; the EXIT
# trap removes RUN_TMP.
stop_parts() {  # stop_parts <exit-code>
    local i=0 name pid
    while [ "$i" -lt "$N" ]; do
        name="${NAMES[$i]}"
        i=$((i + 1))
        [ -e "$RUN_TMP/$name.done" ] && continue
        [ -f "$RUN_TMP/$name.pid" ] || continue
        pid="$(cat "$RUN_TMP/$name.pid")"
        case "$pid" in ''|*[!0-9]*) continue ;; esac
        stop_group "$pid"
    done
    wait 2>/dev/null
    exit "$1"
}
trap 'stop_parts 130' INT
trap 'stop_parts 143' TERM

if [ "$JOBS" = 1 ]; then
    i=0
    while [ "$i" -lt "$N" ]; do
        run_streamed "${NAMES[$i]}"
        account "${NAMES[$i]}"
        i=$((i + 1))
    done
else
    LAUNCHED=0   # parts started so far (indexes below this have been launched)
    PRINTED=0    # parts whose output has been printed and summed, in part order
    while [ "$PRINTED" -lt "$N" ]; do
        # Running = launched, not yet finished. Parts before PRINTED are all finished.
        running=0
        i=$PRINTED
        while [ "$i" -lt "$LAUNCHED" ]; do
            [ -e "$RUN_TMP/${NAMES[$i]}.done" ] || running=$((running + 1))
            i=$((i + 1))
        done
        while [ "$LAUNCHED" -lt "$N" ] && [ "$running" -lt "$JOBS" ]; do
            start_part "${NAMES[$LAUNCHED]}"
            LAUNCHED=$((LAUNCHED + 1))
            running=$((running + 1))
        done
        # Print the next part in order only once it has finished; otherwise wait.
        if [ "$PRINTED" -lt "$LAUNCHED" ] && [ -e "$RUN_TMP/${NAMES[$PRINTED]}.done" ]; then
            cat "$RUN_TMP/${NAMES[$PRINTED]}.out"
            account "${NAMES[$PRINTED]}"
            PRINTED=$((PRINTED + 1))
        else
            sleep 0.1
        fi
    done
fi

# The floor applies to a full run only: a named part is a subset by design.
if [ "$FULL" = 1 ] && [ "$TOTAL_PASS" -lt "$MIN_CHECKS" ]; then
    echo "FAIL: check count $TOTAL_PASS is below the floor $MIN_CHECKS"
    TOTAL_FAIL=1
fi

echo "verify tests: $TOTAL_PASS passed, exit=$TOTAL_FAIL"
exit "$TOTAL_FAIL"
