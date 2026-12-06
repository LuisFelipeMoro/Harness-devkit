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
cat > "$rd/a.sh" <<'EOF'
X=1
check "a: own check" 0 0
EOF
cat > "$rd/b.sh" <<'EOF'
[ -z "${X+x}" ]
check "b: X is unset in this process" 0 $?
EOF
rv_run "$rd" 1
check "verify runner: each part runs in a fresh process and the totals add up" 0 "$RV_RC" \
    "$(tail -n 1 "$RV_OUT")" "verify tests: 2 passed, exit=0"

# ── a failing part fails the whole run ──
rd=$(rv_fixture failing)
printf 'check "ok: passes" 0 0\n' > "$rd/ok.sh"
printf 'check "bad: fails" 0 1\n' > "$rd/bad.sh"
rv_run "$rd" 1
got=$RV_RC
grep -qF 'FAIL: bad: fails' "$RV_OUT" || got=99
check "verify runner: a failing part fails the whole run" 1 "$got" \
    "$(tail -n 1 "$RV_OUT")" "exit=1"

# ── a named part runs alone ──
rd=$(rv_fixture named)
printf 'check "a: one check" 0 0\n' > "$rd/a.sh"
printf 'check "b: first" 0 0\ncheck "b: second" 0 0\n' > "$rd/b.sh"
rv_run "$rd" 1 a
got=$RV_RC
[ "$(grep -c '^verify tests: ' "$RV_OUT")" = 2 ] || got=99
check "verify runner: a named part runs alone" 0 "$got" \
    "$(tail -n 1 "$RV_OUT")" "verify tests: 1 passed, exit=0"

# ── unknown part name refused, listing the parts ──
rd=$(rv_fixture unknown)
printf 'check "a: ok" 0 0\n' > "$rd/a.sh"
printf 'check "b: ok" 0 0\n' > "$rd/b.sh"
rv_run "$rd" 1 nope
got=$RV_RC
grep -qF 'parts: a b' "$RV_ERR" || got=99
check "verify runner: an unknown part name is refused" 2 "$got"

# ── part name with a path refused ──
rv_run "$rd" 1 ../a
check "verify runner: a part name with a path is refused" 2 "$RV_RC"

# ── full run below the floor fails ──
rd=$(rv_fixture floor)
printf 'check "f: first" 0 0\ncheck "f: second" 0 0\n' > "$rd/a.sh"
rv_run "$rd" 3
got=$RV_RC
grep -qF 'below the floor' "$RV_OUT" || got=99
check "verify runner: a full run below the check floor fails" 1 "$got"

# ── one fixture variable without the other refused before any part runs ──
rd=$(rv_fixture misuse)
printf 'check "m: would run" 0 0\n' > "$rd/a.sh"
env -u DEVKIT_VERIFY_PARTS_DIR DEVKIT_VERIFY_MIN_CHECKS=1 bash "$RUNNER" nope \
    >"$W/rv.out" 2>"$W/rv.err"
got=$?
grep -qF 'DEVKIT_VERIFY_PARTS_DIR' "$W/rv.err" || got=99
check "verify runner: one fixture variable without the other is refused" 2 "$got"

# ── a part sees the repo root through the shared header ──
rd=$(rv_fixture root)
cat > "$rd/a.sh" <<'EOF'
[ -f "$ROOT/CHANGELOG.md" ] && [ -f "$V/break-run.sh" ]
check "a: ROOT and V resolve" 0 $?
EOF
rv_run "$rd" 1
check "verify runner: a part sees the repo root through the shared header" 0 "$RV_RC" \
    "$(tail -n 1 "$RV_OUT")" "verify tests: 1 passed, exit=0"

# ── each part gets its own TMPDIR ──
rd=$(rv_fixture tmpdir)
cat > "$rd/a.sh" <<'EOF'
[ ! -e "$TMPDIR/mark" ]
check "a: no mark from another part" 0 $?
: > "$TMPDIR/mark"
EOF
cat > "$rd/b.sh" <<'EOF'
[ ! -e "$TMPDIR/mark" ]
check "b: no mark from another part" 0 $?
: > "$TMPDIR/mark"
EOF
rv_run "$rd" 1
check "verify runner: each part gets its own TMPDIR" 0 "$RV_RC" \
    "$(tail -n 1 "$RV_OUT")" "verify tests: 2 passed, exit=0"

# ── a part's FAIL line is printed before the part ends ──
# slow.sh fails a check, then waits (≤ 20 s) for DEVKIT_TEST_GO. This test polls the
# runner's streamed output for the FAIL line while the part is still waiting, then
# releases the part. No fixed sleep: the poll ends as soon as the line appears.
rd=$(rv_fixture streaming)
cat > "$rd/slow.sh" <<'EOF'
check "slow: fails early" 0 1
i=0
while [ ! -e "$DEVKIT_TEST_GO" ] && [ "$i" -lt 200 ]; do sleep 0.1; i=$((i + 1)); done
EOF
SO="$W/stream.out"
GO="$W/go-file"
rm -f "$GO"
DEVKIT_TEST_GO="$GO" DEVKIT_VERIFY_PARTS_DIR="$rd" DEVKIT_VERIFY_MIN_CHECKS=1 \
    bash "$RUNNER" >"$SO" 2>&1 &
RP=$!
seen=0
i=0
while [ "$i" -lt 200 ]; do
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
printf 'exit 3\n' > "$rd/die.sh"
rv_run "$rd" 1
got=$RV_RC
grep -qF 'ended without a summary line' "$RV_OUT" || got=99
check "verify runner: a part that dies without its summary line fails the run" 1 "$got"
