#!/usr/bin/env bash
# break-run.sh — mutate exactly one literal occurrence in a file, run a test
# command against the mutation, and prove the row failed for itself — then
# always restore the file, however the run ends.
#
# WHY: two failure classes this tool exists to close. (F4) a hand-edited break
# whose pattern occurs more than once (or not at all) can silently land on the
# wrong line — the command still runs, still exits non-zero for some unrelated
# reason, and "proves" nothing about the row it claims to falsify. (F3) an
# agent that dies mid-break — killed, crashed, context cut — can leave the
# mutation sitting in the tree with no marker explaining why. Refusing an
# ambiguous pattern up front, and restoring from a pristine copy on every exit
# path (normal, interrupted, or a restore that itself fails loudly instead of
# silently), makes a falsification pass unable to leave the working tree worse
# than it found it.
#
# Usage: break-run.sh --file <f> --old <literal> --new <literal> --row "<name>" -- <test cmd...>
# Exit 0 — the run's combined output has a line that is exactly `FAIL: <row>` or
#          starts with `FAIL: <row> — ` (the row failed for itself: real
#          falsification evidence). A longer name that merely starts with the
#          row's (`FAIL: <row>0`, `FAIL: <row>: <case>`) is a different check, so
#          a check name must not contain ` — `: it would read as this separator.
# Exit 1 — the run passed despite the mutation, or failed without ever naming
#          the row — neither is evidence the row's check was exercised.
# Exit 2 — misuse (bad args, <file> missing, --old not present exactly once)
#          or the post-run restore did not reproduce the pristine copy.
#
# The test command runs as the leader of its own process group; a timeout or
# interrupt stops that whole group (TERM, 5 s wall clock, KILL). A process that
# leaves the group (setsid, daemonising) is out of reach of the stop.
set -u

usage() {
    echo 'usage: break-run.sh --file <f> --old <literal> --new <literal> --row "<name>" -- <test cmd...>' >&2
    exit 2
}

file=""
old=""
new=""
row=""
cmd=()
while [ $# -gt 0 ]; do
    case "$1" in
        --file)
            [ $# -ge 2 ] || usage
            file="$2"
            shift 2
            ;;
        --old)
            [ $# -ge 2 ] || usage
            old="$2"
            shift 2
            ;;
        --new)
            [ $# -ge 2 ] || usage
            new="$2"
            shift 2
            ;;
        --row)
            [ $# -ge 2 ] || usage
            row="$2"
            shift 2
            ;;
        --)
            shift
            cmd=("$@")
            break
            ;;
        *)
            usage
            ;;
    esac
done

# --new may legitimately be the empty string (the break deletes the matched
# literal outright) — only --file, --old, --row and a non-empty test command
# are mandatory.
[ -n "$file" ] || usage
[ -n "$old" ] || usage
[ -n "$row" ] || usage
[ ${#cmd[@]} -gt 0 ] || usage

# A symlinked --file is refused outright, before any read, copy or mutation:
# following it would let a killed run corrupt whatever the link points to,
# including a target outside the repository entirely. -L is checked ahead of
# -f so a broken symlink (target missing) still reports "is a symlink"
# rather than the generic "no such file".
if [ -L "$file" ]; then
    echo "break-run: refused — '$file' is a symlink, symlink targets are never followed" >&2
    exit 2
fi
[ -f "$file" ] || { echo "break-run: usage — no such file '$file'" >&2; exit 2; }

# A falsification tool must only ever touch the code under test — refuse a
# --file whose real (symlink-resolved) path falls outside the git toplevel,
# or outside the current directory when this isn't a git repo at all.
file_real=$(python3 -c '
import os, sys
print(os.path.realpath(sys.argv[1]))
' "$file") || { echo "break-run: could not resolve path of '$file'" >&2; exit 2; }
if base_dir=$(git rev-parse --show-toplevel 2>/dev/null); then
    :
else
    base_dir=$(pwd)
fi
base_real=$(python3 -c '
import os, sys
print(os.path.realpath(sys.argv[1]))
' "$base_dir") || { echo "break-run: could not resolve containment base" >&2; exit 2; }
case "$file_real" in
    "$base_real"|"$base_real"/*) ;;
    *)
        echo "break-run: refused — '$file' resolves outside $base_real" >&2
        exit 2
        ;;
esac

# Exact literal occurrence count, never a regex count: --old is ordinary
# source text and may hold `.`, `*`, `(`, `[` — characters a regex engine
# would reinterpret. python3's str.count is a byte-for-byte literal count.
# newline="" on every open: the default text-mode universal-newline
# translation would read a CRLF line ending as "\n" and, on write, drop the
# "\r" for good — silently rewriting every line ending in the file instead
# of the one matched literal. newline="" passes line endings through as
# ordinary bytes, so only --old's own bytes ever change.
count=$(OLD="$old" python3 -c '
import os, sys
with open(sys.argv[1], "r", encoding="utf-8", errors="surrogateescape", newline="") as fh:
    data = fh.read()
print(data.count(os.environ["OLD"]))
' "$file") || { echo "break-run: could not read '$file' to count occurrences" >&2; exit 2; }

if [ "$count" -ne 1 ]; then
    echo "break-run: refused — '--old' occurs $count time(s) in $file (want exactly 1)" >&2
    exit 2
fi

# start_group <out> <cmd...> — run <cmd> with stdin closed and stdout+stderr in <out>, as the
# leader of its own process group (the python wrapper calls setpgid(0,0) then execs, so the
# pid it leaves in $grp_pid is also the pgid). Sets grp_pid.
start_group() {
    local of="$1"
    shift
    python3 -c 'import os, sys
os.setpgid(0, 0)
os.execvp(sys.argv[1], sys.argv[1:])' "$@" </dev/null >"$of" 2>&1 &
    grp_pid=$!
}

# stop_group <pgid> — TERM the whole group, poll it until it is gone or 5 s of wall clock have
# passed (date +%s, so a wide tree cannot stretch the bound), then KILL the group unconditionally
# and wait. Stderr is silenced throughout so bash's `Killed` job notice never reaches the output.
stop_group() {
    local pgid="$1" deadline
    {
        kill -TERM -- "-$pgid" 2>/dev/null || kill -TERM "$pgid" 2>/dev/null
        deadline=$(( $(date +%s) + 5 ))
        while kill -0 -- "-$pgid" 2>/dev/null && [ "$(date +%s)" -lt "$deadline" ]; do
            sleep 0.1
        done
        kill -KILL -- "-$pgid" 2>/dev/null
        kill -KILL "$pgid" 2>/dev/null
        wait "$pgid"
    } 2>/dev/null
    return 0
}

# gate_timeout — DEVKIT_GATE_TIMEOUT when it is a positive integer, else 900,
# so a typo in the variable can never turn every gate into an instant timeout.
gate_timeout() {
    local t="${DEVKIT_GATE_TIMEOUT:-900}"
    case "$t" in
        ''|*[!0-9]*) t=900 ;;
    esac
    [ "$t" -gt 0 ] || t=900
    printf '%s' "$t"
}

cmd_pid=""  # set once the test command is backgrounded — see on_interrupt below
# row_failed — reads the run's output on stdin; succeeds when a line is exactly
# `FAIL: <row>` or starts with `FAIL: <row> — `. A literal comparison on purpose:
# the row is data, never a pattern, and ENVIRON (not -v) keeps backslashes verbatim.
row_failed() {
    NEEDLE="FAIL: $row" awk '
        BEGIN { n = ENVIRON["NEEDLE"]; sep = n " — "; l = length(sep) }
        $0 == n || substr($0, 1, l) == sep { found = 1; exit }
        END { exit !found }'
}
out_tmp=""  # set once the test command's output file is created — see cleanup below
marker="$file.devkit-break"
# Atomic O_EXCL create: a plain `cp -p` over an existing marker let a second
# concurrent run silently overwrite the first run's pristine copy — the one
# thing standing between an interrupted run and a permanently mutated file.
# O_EXCL refuses outright (exit 3) when the marker already exists; copystat
# still carries $file's own permissions onto the marker, so the restore path
# below is unchanged: it still `cp -p`s the marker back over $file.
python3 -c '
import os, shutil, sys
src, dst = sys.argv[1], sys.argv[2]
try:
    fd = os.open(dst, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
except FileExistsError:
    sys.exit(3)
with os.fdopen(fd, "wb") as out, open(src, "rb") as inp:
    shutil.copyfileobj(inp, out)
shutil.copystat(src, dst)
' "$file" "$marker"
marker_rc=$?
if [ "$marker_rc" -eq 3 ]; then
    echo "break-run: refused — '$marker' held by another run" >&2
    exit 2
elif [ "$marker_rc" -ne 0 ]; then
    echo "break-run: could not create pristine copy $marker" >&2
    exit 2
fi

# Single restore path for every way this script can end: falls through
# normally, `exit`s explicitly below, or is interrupted mid-run. A restore
# that fails is reported loudly and forces exit 2 — a marker left behind on a
# failed restore is the one outcome this script must never produce silently.
cleanup() {
    local rc=$?
    if [ -n "$out_tmp" ] && [ -f "$out_tmp" ]; then
        rm -f "$out_tmp"
    fi
    if [ -f "$marker" ]; then
        # The marker is the only pristine copy left. A restore that fails —
        # cp cannot write $file, or the post-copy cmp does not match — must
        # never delete it: that copy is the one thing standing between this
        # run and a permanently mutated file. Keep it and fail loudly instead.
        if ! cp -p "$marker" "$file" 2>/dev/null; then
            echo "break-run: RESTORE FAILED — pristine copy kept at $marker" >&2
            exit 2
        fi
        if ! cmp -s "$marker" "$file"; then
            echo "break-run: RESTORE FAILED — pristine copy kept at $marker" >&2
            exit 2
        fi
        rm -f "$marker"
    fi
    exit "$rc"
}
trap cleanup EXIT
# INT/TERM: kill the still-running test command first — a long-running
# command (e.g. `sleep 30`) must not outlive an interrupted break-run.sh —
# then translate the signal into a plain `exit 2` so cleanup's own EXIT trap
# performs the one restore path above, instead of duplicating it here.
on_interrupt() {
    [ -n "$cmd_pid" ] && stop_group "$cmd_pid"
    exit 2
}
trap on_interrupt INT TERM

OLD="$old" NEW="$new" python3 -c '
import os, sys
path = sys.argv[1]
with open(path, "r", encoding="utf-8", errors="surrogateescape", newline="") as fh:
    data = fh.read()
with open(path, "w", encoding="utf-8", errors="surrogateescape", newline="") as fh:
    fh.write(data.replace(os.environ["OLD"], os.environ["NEW"], 1))
' "$file" || {
    echo "break-run: mutation failed applying to $file" >&2
    exit 2
}

# Backgrounded and waited on explicitly (never a synchronous command
# substitution) so on_interrupt has a real pid to kill: a foreground `$(...)`
# leaves the test command running until it exits on its own even after
# break-run.sh itself has been signalled.
out_tmp=$(mktemp "${TMPDIR:-/tmp}/break-run.out.XXXXXX") || {
    echo "break-run: could not create temp output file" >&2
    exit 2
}
# stdin is /dev/null and DEVKIT_GATE_TIMEOUT bounds the run: a test command
# that never ends must not leave the file mutated, or the caller waiting.
start_group "$out_tmp" "${cmd[@]}"
cmd_pid=$grp_pid
run_limit=$(gate_timeout)
run_waited=0
needle="FAIL: $row"
early=0
while kill -0 "$cmd_pid" 2>/dev/null && [ "$run_waited" -lt "$run_limit" ]; do
    sleep 1
    run_waited=$((run_waited + 1))
    # The row has failed for itself: stop the rest of the group instead of paying for the
    # remaining suite. Only this row's own FAIL line matches (row_failed); a sibling
    # whose name merely starts with the row's does not.
    if row_failed <"$out_tmp"; then
        early=1
        break
    fi
done
if [ "$early" -eq 1 ]; then
    stop_group "$cmd_pid"
    cmd_pid=""
    run_out=$(cat "$out_tmp")
    rm -f "$out_tmp"
    printf '%s\n' "$run_out"
    echo "break-run: row '$row' failed for itself (falsification proven)"
    exit 0
fi
if kill -0 "$cmd_pid" 2>/dev/null; then
    stop_group "$cmd_pid"
    echo "break-run: TIMEOUT after ${run_limit}s" >&2
    exit 2
fi
# The pid is cleared right after the wait: a late signal must not reach a reaped, possibly
# reused pid. The group id outlives the leader while any member does, so one KILL stops a
# descendant left behind (harmless when the group is empty).
wait "$cmd_pid"
run_rc=$?
cmd_pid=""
kill -KILL -- "-$grp_pid" 2>/dev/null
run_out=$(cat "$out_tmp")
rm -f "$out_tmp"
printf '%s\n' "$run_out"

if printf '%s\n' "$run_out" | row_failed; then
    echo "break-run: row '$row' failed for itself (falsification proven)"
    exit 0
fi

if [ "$run_rc" -eq 0 ]; then
    echo "break-run: FAIL — test command passed despite the mutation (row '$row' not falsified)" >&2
else
    echo "break-run: FAIL — test command failed but never printed '$needle' (row '$row' not falsified)" >&2
fi
exit 1
