# shellcheck shell=bash
# Tests for the runner itself (.github/scripts/test-verify.sh). Each case drives the
# real runner against a fixture parts dir (DEVKIT_VERIFY_PARTS_DIR + DEVKIT_VERIFY_MIN_CHECKS),
# so the runner's own contract — fresh processes, streamed output, sums, floor,
# misuse refusals — is proven without touching the real parts.

RUNNER="$ROOT/.github/scripts/test-verify.sh"
RV="$W/runner-fixtures"

rv_fixture() {  # rv_fixture <name> — fresh empty fixture parts dir; prints its path
    local d="$RV/$1"
    rm -rf "$d"; mkdir -p "$d"; printf '%s\n' "$d"
}

rv_run() {  # rv_run <parts-dir> <min-checks> [args...] — runner in fixture mode → $RV_RC, $RV_OUT, $RV_ERR
    local pd="$1" min="$2"
    shift 2
    RV_OUT="$W/rv.out"; RV_ERR="$W/rv.err"
    DEVKIT_VERIFY_PARTS_DIR="$pd" DEVKIT_VERIFY_MIN_CHECKS="$min" \
        bash "$RUNNER" "$@" >"$RV_OUT" 2>"$RV_ERR"
    RV_RC=$?
}

# ── fresh process per part; totals add up ──
rd=$(rv_fixture fresh)
cat > "$rd/test-a.sh" <<'EOF'
X=1
check "a: own check" 0 0
EOF
cat > "$rd/test-b.sh" <<'EOF'
[ -z "${X+x}" ]
check "b: X is unset in this process" 0 $?
EOF
rv_run "$rd" 1
check "verify runner: each part runs in a fresh process and the totals add up" 0 "$RV_RC" \
    "$(tail -n 1 "$RV_OUT")" "verify tests: 2 passed, exit=0"

# ── a failing part fails the whole run ──
rd=$(rv_fixture failing)
printf 'check "ok: passes" 0 0\n' > "$rd/test-ok.sh"
printf 'check "bad: fails" 0 1\n' > "$rd/test-bad.sh"
rv_run "$rd" 1
got=$RV_RC
grep -qF 'FAIL: bad: fails' "$RV_OUT" || got=99
check "verify runner: a failing part fails the whole run" 1 "$got" \
    "$(tail -n 1 "$RV_OUT")" "exit=1"

# ── a named part runs alone ──
rd=$(rv_fixture named)
printf 'check "a: one check" 0 0\n' > "$rd/test-a.sh"
printf 'check "b: first" 0 0\ncheck "b: second" 0 0\n' > "$rd/test-b.sh"
rv_run "$rd" 1 a
got=$RV_RC
[ "$(grep -c '^verify tests: ' "$RV_OUT")" = 2 ] || got=99
check "verify runner: a named part runs alone" 0 "$got" \
    "$(tail -n 1 "$RV_OUT")" "verify tests: 1 passed, exit=0"

# ── unknown part name refused, listing the parts ──
rd=$(rv_fixture unknown)
printf 'check "a: ok" 0 0\n' > "$rd/test-a.sh"
printf 'check "b: ok" 0 0\n' > "$rd/test-b.sh"
rv_run "$rd" 1 nope
got=$RV_RC
grep -qF 'parts: a b' "$RV_ERR" || got=99
check "verify runner: an unknown part name is refused" 2 "$got"

# ── part name with a path refused ──
# Part names are basenames, so the allowlist refuses every name with a '/' on its own. Only the
# name regex stands between a name and the parts dir for a name the allowlist accepts, so the
# fixture holds x.y.sh (name x.y: in the allowlist, refused by the regex). A run that reaches it
# would write MARK. sub/x.sh sits at the path a path-shaped name would reach; it must never run.
rd=$(rv_fixture pathname)
MARK="$W/rv-pathname-mark"
mkdir -p "$rd/sub"
printf ': > "%s"\ncheck "x: would run" 0 0\n' "$MARK" > "$rd/test-x.y.sh"
printf ': > "%s"\ncheck "sub: would run" 0 0\n' "$MARK" > "$rd/sub/test-x.sh"
got=2
for arg in ../a sub/x x.y; do
    rm -f "$MARK"
    rv_run "$rd" 1 "$arg"
    if [ -e "$MARK" ]; then got=99
    elif [ "$RV_RC" != 2 ] && [ "$got" = 2 ]; then got=$RV_RC; fi
done
check "verify runner: a part name with a path is refused" 2 "$got"

# ── full run below the floor fails ──
rd=$(rv_fixture floor)
printf 'check "f: first" 0 0\ncheck "f: second" 0 0\n' > "$rd/test-a.sh"
rv_run "$rd" 3
got=$RV_RC
grep -qF 'below the floor' "$RV_OUT" || got=99
check "verify runner: a full run below the check floor fails" 1 "$got"

# ── one fixture variable without the other refused before any part runs ──
rd=$(rv_fixture misuse)
printf 'check "m: would run" 0 0\n' > "$rd/test-a.sh"
env -u DEVKIT_VERIFY_PARTS_DIR DEVKIT_VERIFY_MIN_CHECKS=1 bash "$RUNNER" nope \
    >"$W/rv.out" 2>"$W/rv.err"
got=$?
grep -qF 'DEVKIT_VERIFY_PARTS_DIR' "$W/rv.err" || got=99
check "verify runner: one fixture variable without the other is refused" 2 "$got"

# ── a part sees the repo root through the shared header ──
rd=$(rv_fixture root)
cat > "$rd/test-a.sh" <<'EOF'
[ -f "$ROOT/CHANGELOG.md" ] && [ -f "$V/break-run.sh" ]
check "a: ROOT and V resolve" 0 $?
EOF
rv_run "$rd" 1
check "verify runner: a part sees the repo root through the shared header" 0 "$RV_RC" \
    "$(tail -n 1 "$RV_OUT")" "verify tests: 1 passed, exit=0"

# ── each part gets its own TMPDIR ──
rd=$(rv_fixture tmpdir)
cat > "$rd/test-a.sh" <<'EOF'
[ ! -e "$TMPDIR/mark" ]
check "a: no mark from another part" 0 $?
: > "$TMPDIR/mark"
EOF
cat > "$rd/test-b.sh" <<'EOF'
[ ! -e "$TMPDIR/mark" ]
check "b: no mark from another part" 0 $?
: > "$TMPDIR/mark"
EOF
rv_run "$rd" 1
check "verify runner: each part gets its own TMPDIR" 0 "$RV_RC" \
    "$(tail -n 1 "$RV_OUT")" "verify tests: 2 passed, exit=0"

# ── a part's FAIL line is printed before the part ends ──
# slow.sh fails a check, then waits (≤ 60 s) for DEVKIT_TEST_GO. The test polls the runner's
# streamed output for the FAIL line for at most 10 s, far less than the part waits, so a runner
# that holds output until the part ends cannot pass by timing: the poll only ends early on the
# line. GO is created only after the line was seen while the part was still waiting.
rd=$(rv_fixture streaming)
cat > "$rd/test-slow.sh" <<'EOF'
check "slow: fails early" 0 1
i=0
while [ ! -e "$DEVKIT_TEST_GO" ] && [ "$i" -lt 600 ]; do sleep 0.1; i=$((i + 1)); done
EOF
SO="$W/stream.out"
GO="$W/go-file"
rm -f "$GO"
DEVKIT_VERIFY_JOBS=1 DEVKIT_TEST_GO="$GO" DEVKIT_VERIFY_PARTS_DIR="$rd" DEVKIT_VERIFY_MIN_CHECKS=1 \
    bash "$RUNNER" >"$SO" 2>&1 &
RP=$!
seen=0
i=0
while [ "$i" -lt 100 ]; do
    if grep -qF 'FAIL: slow: fails early' "$SO" 2>/dev/null; then seen=1; break; fi
    sleep 0.1; i=$((i + 1))
done
early=0
if [ "$seen" = 1 ] && [ ! -e "$GO" ]; then early=1; fi
if [ "$seen" != 1 ]; then kill "$RP" 2>/dev/null; fi
: > "$GO"
wait "$RP" 2>/dev/null
if [ "$early" = 1 ]; then got=0; else got=1; fi
check "verify runner: a part's FAIL line is printed before the part ends" 0 "$got"

# ── a part that dies without its summary line fails the run ──
rd=$(rv_fixture dies)
printf 'check "ok: passes" 0 0\n' > "$rd/test-a.sh"
printf 'exit 3\n' > "$rd/test-die.sh"
rv_run "$rd" 1
got=$RV_RC
grep -qF 'FAIL: part die ended without a summary line' "$RV_OUT" || got=99
check "verify runner: a part that dies without its summary line fails the run" 1 "$got"

# ── parts run concurrently and print in order ──
# p1 waits (bounded) for p2 to start, so the check passes only if p2 runs while p1 is
# still going — proven by a rendezvous, not by a timing bound.
rd=$(rv_fixture parallel)
RVGO="$W/rv-parallel-go"
rm -f "$RVGO"
cat > "$rd/test-p1.sh" <<'PART'
echo "block p1"
i=0
while [ ! -e "$DEVKIT_TEST_RV" ] && [ "$i" -lt 200 ]; do sleep 0.1; i=$((i + 1)); done
[ -e "$DEVKIT_TEST_RV" ]
check "p1: p2 started while p1 was still running" 0 $?
PART
cat > "$rd/test-p2.sh" <<'PART'
echo "block p2"
: > "$DEVKIT_TEST_RV"
check "p2: runs" 0 0
PART
cat > "$rd/test-p3.sh" <<'PART'
echo "block p3"
check "p3: runs" 0 0
PART
DEVKIT_TEST_RV="$RVGO" DEVKIT_VERIFY_JOBS=3 DEVKIT_VERIFY_PARTS_DIR="$rd" DEVKIT_VERIFY_MIN_CHECKS=3 \
    bash "$RUNNER" >"$W/rv.out" 2>"$W/rv.err"
got=$?
[ "$(grep '^block p' "$W/rv.out")" = "$(printf 'block p1\nblock p2\nblock p3')" ] || got=99
[ "$(tail -n 1 "$W/rv.out")" = "verify tests: 3 passed, exit=0" ] || got=98
check "verify runner: parts run concurrently and print in order" 0 "$got"

# ── one job runs parts one at a time ──
# Each part logs start, sleeps, logs end. Serial order is exact: start/end pairs never overlap.
rd=$(rv_fixture serial)
for p in p1 p2 p3; do
    printf 'echo "start %s" >>"$DEVKIT_TEST_LOG"\nsleep 0.3\necho "end %s" >>"$DEVKIT_TEST_LOG"\ncheck "%s: ran" 0 0\n' \
        "$p" "$p" "$p" > "$rd/test-$p.sh"
done
LOG="$W/serial.log"
rm -f "$LOG"
DEVKIT_TEST_LOG="$LOG" DEVKIT_VERIFY_JOBS=1 DEVKIT_VERIFY_PARTS_DIR="$rd" DEVKIT_VERIFY_MIN_CHECKS=3 \
    bash "$RUNNER" >"$W/rv.out" 2>"$W/rv.err"
got=$?
[ "$(cat "$LOG")" = "$(printf 'start p1\nend p1\nstart p2\nend p2\nstart p3\nend p3')" ] || got=99
[ "$(tail -n 1 "$W/rv.out")" = "verify tests: 3 passed, exit=0" ] || got=98
check "verify runner: one job runs parts one at a time" 0 "$got"

# ── a bad job count is refused before any part runs ──
rd=$(rv_fixture badjobs)
MARK="$W/rv-badjobs-mark"
printf ': > "%s"\ncheck "a: would run" 0 0\n' "$MARK" > "$rd/test-a.sh"
got=2
for v in 0 x -2; do
    rm -f "$MARK"
    # bounded: a runner that accepts a bad count hangs in its parallel loop, and must fail
    # this check rather than the suite. The wrapper keeps stderr in rv.err (run_bounded
    # merges a command's streams into its outfile, so the wrapper re-splits them).
    run_bounded 20 "$W/rv.out" bash -c 'exec 2>"$1"; shift; exec "$@"' _ "$W/rv.err" \
        env DEVKIT_VERIFY_JOBS="$v" DEVKIT_VERIFY_PARTS_DIR="$rd" DEVKIT_VERIFY_MIN_CHECKS=1 bash "$RUNNER"
    rc=$bounded_rc
    if [ "$rc" = 124 ] || [ "$rc" != 2 ] || [ -e "$MARK" ] || ! grep -qF 'usage: DEVKIT_VERIFY_JOBS=' "$W/rv.err"; then got=99; fi
done
check "verify runner: a bad job count is refused" 2 "$got"

# ── a part without a summary fails the parallel run ──
rd=$(rv_fixture parallel-dies)
printf 'check "a: ok" 0 0\n' > "$rd/test-a.sh"
printf 'exit 3\n' > "$rd/test-b.sh"
printf 'check "c: ok" 0 0\n' > "$rd/test-c.sh"
DEVKIT_VERIFY_JOBS=3 DEVKIT_VERIFY_PARTS_DIR="$rd" DEVKIT_VERIFY_MIN_CHECKS=1 \
    bash "$RUNNER" >"$W/rv.out" 2>"$W/rv.err"
got=$?
grep -qF 'FAIL: part b ended without a summary line' "$W/rv.out" || got=99
[ "$(tail -n 1 "$W/rv.out")" = "verify tests: 2 passed, exit=1" ] || got=98
check "verify runner: a part without a summary fails the parallel run" 1 "$got"

# ── an interrupt stops every process a part started, not only its direct children ──
# The part starts a grandchild (bash -c 'sleep 300; :' <marker>) that is orphaned to
# init by a subshell, so it is no direct child of the part. Only a process-group TERM
# reaches it. The runner is TERMed once the grandchild exists; a bounded poll then
# checks that nothing matching the marker remains and that the run dir is gone.
rd=$(rv_fixture interrupt)
cat > "$rd/test-spawn.sh" <<'EOF'
( bash -c 'sleep 300; :' "$DEVKIT_TEST_INTR_MARK" & )
sleep 300
EOF
printf 'check "b: quick" 0 0\n' > "$rd/test-quick.sh"
INTR_MARK="devkit-intr-$$"
INTR_TMP="$W/intr-tmp"
rm -rf "$INTR_TMP"; mkdir -p "$INTR_TMP"
TMPDIR="$INTR_TMP" DEVKIT_TEST_INTR_MARK="$INTR_MARK" DEVKIT_VERIFY_JOBS=2 \
    DEVKIT_VERIFY_PARTS_DIR="$rd" DEVKIT_VERIFY_MIN_CHECKS=1 \
    bash "$RUNNER" >"$W/intr.out" 2>"$W/intr.err" &
INTR_RP=$!
i=0; up=0
while [ "$i" -lt 100 ]; do
    if pgrep -f "$INTR_MARK" >/dev/null 2>&1; then up=1; break; fi
    sleep 0.1; i=$((i + 1))
done
kill -TERM "$INTR_RP" 2>/dev/null
# A zombie still answers kill -0, so the runner's state is read from ps instead.
i=0
while [ "$i" -lt 100 ]; do
    st="$(ps -o state= -p "$INTR_RP" 2>/dev/null)"
    case "$st" in ''|Z*) break ;; esac
    sleep 0.1; i=$((i + 1))
done
case "$st" in ''|Z*) runner_gone=1 ;; *) runner_gone=0; kill -KILL "$INTR_RP" 2>/dev/null ;; esac
wait "$INTR_RP" 2>/dev/null
INTR_RC=$?
i=0; survivor=1
while [ "$i" -lt 100 ]; do
    if ! pgrep -f "$INTR_MARK" >/dev/null 2>&1; then survivor=0; break; fi
    sleep 0.1; i=$((i + 1))
done
left_dir=0
[ -z "$(ls -A "$INTR_TMP")" ] || left_dir=1
got=0
[ "$up" = 1 ] || got=97
[ "$runner_gone" = 1 ] || got=96
[ "$INTR_RC" = 143 ] || got=98
[ "$survivor" = 0 ] || got=99
[ "$left_dir" = 0 ] || got=95
# Kill any survivor so a failing run never leaks a process.
pkill -KILL -f "$INTR_MARK" 2>/dev/null
check "verify runner: an interrupt stops every process a part started" 0 "$got"

# ── part files carry a test-file name the sensors recognise ──
# Every real part is test-<part>.sh and matches tautology-scan's TEST_FILE; a part still runs by
# its bare name (lang-detect, the cheapest, stands in for contracts); and debt-ledger --diff skips
# a test-<part>.sh fixture holding a trigger-less shortcut marker (a fixture is not source debt).
got=0
python3 -B - "$V/tautology-scan.py" "$ROOT/.github/scripts/verify-tests" <<'PY' || got=1
import glob, importlib.util, os, sys
spec = importlib.util.spec_from_file_location("tautology_scan", sys.argv[1])
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)
parts = [os.path.basename(p) for p in glob.glob(os.path.join(sys.argv[2], "*.sh"))]
sys.exit(0 if parts and all(n == "_lib.sh" or (n.startswith("test-") and mod.TEST_FILE.search(n)) for n in parts) else 1)
PY
bash "$RUNNER" lang-detect >"$W/rv.out" 2>&1 || got=2
grep -q '^verify tests: [1-9][0-9]* passed, exit=0$' "$W/rv.out" || got=3
pn="$W/part-name"
rm -rf "$pn"; mkdir -p "$pn"
(
    cd "$pn" && git init -q -b main && git config user.email t@t && git config user.name t \
        && printf 'x\n' > base.txt && git add base.txt && git commit -q -m base \
        && mkdir -p verify-tests && printf '# shortcut: no trigger here\n' > verify-tests/test-x.sh \
        && git add verify-tests && git commit -q -m add
) >/dev/null 2>&1 || got=4
base=$(git -C "$pn" rev-parse HEAD~1)
(cd "$pn" && bash "$V/debt-ledger.sh" --diff "$base" >"$W/rv.dl" 2>&1) || got=5
check "verify runner: part files carry a test-file name the sensors recognise" 0 "$got"
