# shellcheck shell=bash
# ── break-run.sh: mutate-run-restore with proof the row failed for itself ───
cat > "$W/br_check.sh" <<'EOF'
#!/usr/bin/env bash
# Exits 0 either way and only prints the verdict: mirrors the harness `check`
# helpers this repo already uses, where a row's own PASS/FAIL is carried in
# the text, not the process exit code — so evidence must come from the
# needle, never from run_rc alone (F2's "accept any non-zero test exit").
if grep -q '^ENABLED=yes$' "$1"; then
    echo "PASS: guard-enabled"
else
    echo "FAIL: guard-enabled"
fi
exit 0
EOF
chmod +x "$W/br_check.sh"

# Every fixture in this section lives under $W, deliberately outside any git
# repository — plain scratch files break-run.sh's own mutate/restore/marker
# mechanics are exercised against, never meant to model "the repo under
# test". break-run.sh's containment check resolves its cwd-fallback
# base only when the invoking shell's cwd isn't itself a repo; without these
# wrappers every fixture here would instead be judged against the real repo
# this suite runs from and refused as "outside" it. `run_br` runs
# break-run.sh with cwd=$W without disturbing this script's own cwd; `bg_br`
# does the same for a backgrounded run, needed so `$!` still names
# break-run.sh's own pid directly (a subshell wrapper would make `$!` name
# the subshell instead, breaking every `pgrep -P` below it). The one
# exception is the "path outside the repository" row itself, which needs a
# real repo and manages its own cd.
run_br() { ( cd "$W" && bash "$V/break-run.sh" "$@" ); }
bg_br() {
    cd "$W" || exit
    bash "$V/break-run.sh" "$@" &
    bg_br_pid=$!
    cd - >/dev/null || exit
}

br1="$W/br1"
mkdir -p "$br1"
printf 'X=1\nX=1\n' > "$br1/dup.txt"
before=$(cat "$br1/dup.txt")
out=$(run_br --file "$br1/dup.txt" --old "X=1" --new "X=2" --row "whatever" -- true 2>&1); rc=$?
check "break-run: ambiguous pattern refused" 2 "$rc" "$out" "occurs 2"
after=$(cat "$br1/dup.txt")
[ "$before" = "$after" ] && pass=$((pass + 1)) || { echo "FAIL: break-run: ambiguous pattern refused — file was modified despite refusal"; fail=1; }
[ ! -f "$br1/dup.txt.devkit-break" ] && pass=$((pass + 1)) || { echo "FAIL: break-run: ambiguous pattern refused — marker left behind"; fail=1; }

br2="$W/br2"
mkdir -p "$br2"
printf 'Y=1\n' > "$br2/f.txt"
out=$(run_br --file "$br2/f.txt" --old "X=1" --new "X=2" --row "whatever" -- true 2>&1); rc=$?
check "break-run: absent pattern refused" 2 "$rc" "$out" "occurs 0"

# A sibling whose name merely starts with the row's (r10, or r1's own sub-case) is a different
# check. The command outlives the loop's first poll so the early stop would fire on a substring match.
es4="$W/es4"
mkdir -p "$es4"
printf 'ENABLED=yes\n' > "$es4/cfg.txt"
es_out=$(DEVKIT_GATE_TIMEOUT=20 run_br --file "$es4/cfg.txt" --old "ENABLED=yes" --new "ENABLED=no" --row "r1" \
    -- bash -c 'echo "FAIL: r1: sub case — exit 1 (want 0)"; echo "FAIL: r10 — exit 1 (want 0)"; sleep 2; exit 1' 2>&1); es_rc=$?
check "break-run: a longer check name that starts with the row name does not count as the row failing" 1 "$es_rc"
case "$es_out" in
    *"falsification proven"*) echo "FAIL: break-run: a longer check name that starts with the row name does not count as the row failing: sibling taken as proof"; fail=1 ;;
    *) pass=$((pass + 1)) ;;
esac

br3="$W/br3"
mkdir -p "$br3"
printf 'ENABLED=yes\n' > "$br3/cfg.txt"
out=$(run_br --file "$br3/cfg.txt" --old "ENABLED=yes" --new "ENABLED=no" --row "guard-enabled" -- bash "$W/br_check.sh" "$br3/cfg.txt" 2>&1); rc=$?
check "break-run: passes only when the row fails by name" 0 "$rc" "$out" "FAIL: guard-enabled"
restored=$(cat "$br3/cfg.txt")
[ "$restored" = "ENABLED=yes" ] && pass=$((pass + 1)) || { echo "FAIL: break-run: passes only when the row fails by name — file not restored"; fail=1; }
[ ! -f "$br3/cfg.txt.devkit-break" ] && pass=$((pass + 1)) || { echo "FAIL: break-run: passes only when the row fails by name — marker left behind"; fail=1; }

br4="$W/br4"
mkdir -p "$br4"
printf 'ENABLED=yes\n' > "$br4/cfg.txt"
out=$(run_br --file "$br4/cfg.txt" --old "ENABLED=yes" --new "ENABLED=no" --row "guard-enabled" -- bash -c 'exit 1' 2>&1); rc=$?
check "break-run: unnamed failure is not evidence" 1 "$rc"
if printf '%s\n' "$out" | grep -qx "FAIL: guard-enabled"; then
    echo "FAIL: break-run: unnamed failure is not evidence — falsely treated a silent failure as evidence"
    fail=1
else
    pass=$((pass + 1))
fi
restored4=$(cat "$br4/cfg.txt")
[ "$restored4" = "ENABLED=yes" ] && pass=$((pass + 1)) || { echo "FAIL: break-run: unnamed failure is not evidence — file not restored"; fail=1; }

br5="$W/br5"
mkdir -p "$br5"
printf 'ENABLED=yes\n' > "$br5/cfg.txt"
pristine5=$(cat "$br5/cfg.txt")
# `bash -c 'kill -TERM $$'` (the prior version of this row) signals the
# subshell's own PID, never break-run.sh — the mutation restores through the
# ordinary EXIT path regardless of whether break-run.sh's own INT/TERM trap
# exists, so that row was unfalsifiable and duplicated "unnamed failure is
# not evidence". This version signals break-run.sh's own PID (via $!) while
# it is genuinely blocked on its test command, so removing its `trap ...
# INT TERM` (break-run.sh:~123) changes the observable exit code from the
# deliberate 2 to a raw signal-death 143 — that is what this row falsifies.
bg_br --file "$br5/cfg.txt" --old "ENABLED=yes" --new "ENABLED=no" --row "guard-enabled" -- sleep 60 >/dev/null 2>&1
br5_pid=$bg_br_pid

# Poll (bounded — 5s max) for the pristine-copy marker: it appears only once
# break-run.sh has mutated the file and is blocked running the test command,
# which is the one moment a TERM sent to $br5_pid actually exercises its
# INT/TERM handler instead of racing its startup.
br5_tries=0
while [ ! -f "$br5/cfg.txt.devkit-break" ] && [ "$br5_tries" -lt 300 ]; do
    sleep 0.1
    br5_tries=$((br5_tries + 1))
done

if [ ! -f "$br5/cfg.txt.devkit-break" ]; then
    echo "FAIL: break-run: restores after interruption — marker never appeared, could not signal mid-run"
    fail=1
    kill -TERM "$br5_pid" 2>/dev/null
    wait "$br5_pid" 2>/dev/null
else
    # Best-effort: also reap the still-running `sleep 60` child so nothing
    # outlives this test — bounded regardless (it self-exits within 5s).
    br5_child=$(pgrep -P "$br5_pid" 2>/dev/null | head -1)
    kill -TERM "$br5_pid"
    wait "$br5_pid"
    br5_rc=$?
    [ -n "$br5_child" ] && kill -TERM "$br5_child" 2>/dev/null
    check "break-run: restores after interruption" 2 "$br5_rc"
    restored5=$(cat "$br5/cfg.txt")
    [ "$restored5" = "$pristine5" ] && pass=$((pass + 1)) || { echo "FAIL: break-run: restores after interruption — file not restored"; fail=1; }
    [ ! -f "$br5/cfg.txt.devkit-break" ] && pass=$((pass + 1)) || { echo "FAIL: break-run: restores after interruption — marker left behind"; fail=1; }
fi

# ── break-run.sh: symlink target is refused ──────────────────────────────────
# A --file that is a symlink must be refused before any copy or mutation —
# following it would let a killed run corrupt whatever the link points to,
# including a target outside the repository entirely.
brsym="$W/brsym"
mkdir -p "$brsym"
printf 'ENABLED=yes\n' > "$brsym/target.txt"
target_before=$(cat "$brsym/target.txt")
ln -s "$brsym/target.txt" "$brsym/link.txt"
out=$(run_br --file "$brsym/link.txt" --old "ENABLED=yes" --new "ENABLED=no" --row "guard-enabled" -- true 2>&1); rc=$?
check "break-run: symlink target is refused" 2 "$rc" "$out" "symlink"
target_after=$(cat "$brsym/target.txt")
[ "$target_before" = "$target_after" ] && pass=$((pass + 1)) || { echo "FAIL: break-run: symlink target is refused — link target was modified despite refusal"; fail=1; }
[ ! -f "$brsym/link.txt.devkit-break" ] && pass=$((pass + 1)) || { echo "FAIL: break-run: symlink target is refused — marker left behind"; fail=1; }

# ── break-run.sh: path outside the repository is refused ────────────────────
# A falsification tool must only ever touch the code under test — refuse any
# --file whose real path resolves outside the git toplevel (or outside cwd
# when not in a repo), before any copy or mutation.
brout="$W/brout"
mkrepo "$brout"
printf 'ENABLED=yes\n' > "$W/brout-outside.txt"
outside_before=$(cat "$W/brout-outside.txt")
cd "$brout" || exit
out=$(bash "$V/break-run.sh" --file "../brout-outside.txt" --old "ENABLED=yes" --new "ENABLED=no" --row "guard-enabled" -- true 2>&1); rc=$?
check "break-run: path outside the repository is refused" 2 "$rc" "$out" "outside"
cd - >/dev/null || exit
outside_after=$(cat "$W/brout-outside.txt")
[ "$outside_before" = "$outside_after" ] && pass=$((pass + 1)) || { echo "FAIL: break-run: path outside the repository is refused — file outside the repo was modified"; fail=1; }
[ ! -f "$W/brout-outside.txt.devkit-break" ] && pass=$((pass + 1)) || { echo "FAIL: break-run: path outside the repository is refused — marker left behind"; fail=1; }

# ── break-run.sh: concurrent run on the same file is refused ────────────────
# A plain `cp -p` over an existing marker let a second run silently overwrite
# the first run's pristine copy — the one thing standing between an
# interrupted run and a permanently mutated file.
brconc="$W/brconc"
mkdir -p "$brconc"
printf 'ENABLED=yes\n' > "$brconc/cfg.txt"
printf 'PRISTINE-FROM-RUN-ONE\n' > "$brconc/cfg.txt.devkit-break"
marker_before=$(cat "$brconc/cfg.txt.devkit-break")
out=$(run_br --file "$brconc/cfg.txt" --old "ENABLED=yes" --new "ENABLED=no" --row "guard-enabled" -- true 2>&1); rc=$?
check "break-run: concurrent run on the same file is refused" 2 "$rc" "$out" "held by another run"
marker_after=$(cat "$brconc/cfg.txt.devkit-break")
[ "$marker_before" = "$marker_after" ] && pass=$((pass + 1)) || { echo "FAIL: break-run: concurrent run on the same file is refused — first run's pristine copy was overwritten"; fail=1; }
rm -f "$brconc/cfg.txt.devkit-break"

# ── break-run.sh: interrupted run leaves no temp output ─────────────────────
# The test command's output is buffered through a mktemp file so on_interrupt
# can kill the still-running command first; an interrupted run must not leave
# that temp file behind — they accumulated under repeated
# interrupts.
brtmp="$W/brtmp"
mkdir -p "$brtmp"
printf 'ENABLED=yes\n' > "$brtmp/cfg.txt"
tmpdir_for_test="${TMPDIR:-/tmp}"
before_tmp=$(find "$tmpdir_for_test" -maxdepth 1 -name 'break-run.out.*' 2>/dev/null | sort)
bg_br --file "$brtmp/cfg.txt" --old "ENABLED=yes" --new "ENABLED=no" --row "guard-enabled" -- sleep 60 >/dev/null 2>&1
brtmp_pid=$bg_br_pid
brtmp_tries=0
while [ ! -f "$brtmp/cfg.txt.devkit-break" ] && [ "$brtmp_tries" -lt 300 ]; do
    sleep 0.1
    brtmp_tries=$((brtmp_tries + 1))
done
if [ ! -f "$brtmp/cfg.txt.devkit-break" ]; then
    echo "FAIL: break-run: interrupted run leaves no temp output — marker never appeared, could not signal mid-run"
    fail=1
    kill -TERM "$brtmp_pid" 2>/dev/null
    wait "$brtmp_pid" 2>/dev/null
else
    brtmp_child=$(pgrep -P "$brtmp_pid" 2>/dev/null | head -1)
    kill -TERM "$brtmp_pid"
    wait "$brtmp_pid"
    brtmp_rc=$?
    [ -n "$brtmp_child" ] && kill -TERM "$brtmp_child" 2>/dev/null
    check "break-run: interrupted run leaves no temp output" 2 "$brtmp_rc"
    after_tmp=$(find "$tmpdir_for_test" -maxdepth 1 -name 'break-run.out.*' 2>/dev/null | sort)
    if [ "$before_tmp" = "$after_tmp" ]; then
        pass=$((pass + 1))
    else
        echo "FAIL: break-run: interrupted run leaves no temp output — leftover break-run.out.* file(s) in $tmpdir_for_test"
        fail=1
    fi
fi

# ── break-run.sh: CRLF file keeps its line endings ───────────────────────────
# Only the matched literal on the mutated line may change — a text-mode
# read/write without newline="" would translate every "\r\n" in the file to
# "\n" on read and never put the "\r" back on write, corrupting every other
# line's ending as a side effect of mutating just one of them.
cat > "$W/crlf_check.py" <<'PY'
import sys
with open(sys.argv[1], "rb") as fh:
    data = fh.read()
lines = data.split(b"\n")
ok = len(lines) >= 3 and lines[0] == b"A=1\r" and lines[2] == b"C=3\r"
print("CRLF-OK" if ok else "CRLF-BAD")
PY
brcrlf="$W/brcrlf"
mkdir -p "$brcrlf"
printf 'A=1\r\nB=2\r\nC=3\r\n' > "$brcrlf/f.txt"
cp -p "$brcrlf/f.txt" "$brcrlf/f.orig"
out=$(run_br --file "$brcrlf/f.txt" --old "B=2" --new "B=9" --row "crlf-check" -- python3 "$W/crlf_check.py" "$brcrlf/f.txt" 2>&1); rc=$?
check "break-run: CRLF file keeps its line endings" 1 "$rc" "$out" "CRLF-OK"
if cmp -s "$brcrlf/f.orig" "$brcrlf/f.txt"; then
    pass=$((pass + 1))
else
    echo "FAIL: break-run: CRLF file keeps its line endings — file not byte-identical to its pristine copy after restore"
    fail=1
fi
[ ! -f "$brcrlf/f.txt.devkit-break" ] && pass=$((pass + 1)) || { echo "FAIL: break-run: CRLF file keeps its line endings — marker left behind"; fail=1; }

# ── break-run.sh: failed restore keeps the backup ────────────────────────────
# The marker is the only pristine copy. If cp/cmp cannot put it back (here:
# the test command itself makes the target read-only), deleting the marker
# on the way out would leave the mutated file as the only copy in existence.
brfail="$W/brfail"
mkdir -p "$brfail"
printf 'ENABLED=yes\n' > "$brfail/cfg.txt"
out=$(run_br --file "$brfail/cfg.txt" --old "ENABLED=yes" --new "ENABLED=no" --row "restore-fail" -- bash -c 'chmod 444 "$1"' _ "$brfail/cfg.txt" 2>&1); rc=$?
chmod 644 "$brfail/cfg.txt" 2>/dev/null
check "break-run: failed restore keeps the backup" 2 "$rc" "$out" "RESTORE FAILED"
if [ -f "$brfail/cfg.txt.devkit-break" ]; then
    pass=$((pass + 1))
else
    echo "FAIL: break-run: failed restore keeps the backup — pristine copy marker not kept"
    fail=1
fi
rm -f "$brfail/cfg.txt.devkit-break"

# ── break-run.sh: interrupted run kills its test command ─────────────────────
# Repeated interrupts must not leak processes: a foreground `$(cmd)` leaves
# the test command running to its own natural end even after break-run.sh
# itself has been signalled and exited.
brkill="$W/brkill"
mkdir -p "$brkill"
printf 'ENABLED=yes\n' > "$brkill/cfg.txt"
bg_br --file "$brkill/cfg.txt" --old "ENABLED=yes" --new "ENABLED=no" --row "guard-enabled" -- sleep 60 >/dev/null 2>&1
brkill_pid=$bg_br_pid
brkill_tries=0
while [ ! -f "$brkill/cfg.txt.devkit-break" ] && [ "$brkill_tries" -lt 300 ]; do
    sleep 0.1
    brkill_tries=$((brkill_tries + 1))
done
# The marker appears once break-run.sh has created it, but its `sleep 60`
# child is forked slightly later — after the mutation and the out_tmp
# mktemp both run — so a single pgrep right on the marker's heels can race
# ahead of the fork and find nothing. Poll a bounded extra 5s for the child
# to actually appear before concluding it never was.
brkill_child=""
brkill_tries3=0
while [ -z "$brkill_child" ] && [ "$brkill_tries3" -lt 50 ]; do
    brkill_child=$(pgrep -P "$brkill_pid" 2>/dev/null | head -1)
    [ -n "$brkill_child" ] && break
    sleep 0.1
    brkill_tries3=$((brkill_tries3 + 1))
done
if [ -z "$brkill_child" ]; then
    echo "FAIL: break-run: interrupted run kills its test command — marker never appeared, could not locate the sleep 60 child"
    fail=1
    kill -TERM "$brkill_pid" 2>/dev/null
    wait "$brkill_pid" 2>/dev/null
else
    kill -TERM "$brkill_pid"
    wait "$brkill_pid" 2>/dev/null
    brkill_gone=0
    brkill_tries2=0
    while [ "$brkill_tries2" -lt 100 ]; do
        kill -0 "$brkill_child" 2>/dev/null || { brkill_gone=1; break; }
        sleep 0.1
        brkill_tries2=$((brkill_tries2 + 1))
    done
    if [ "$brkill_gone" -eq 1 ]; then
        pass=$((pass + 1))
    else
        echo "FAIL: break-run: interrupted run kills its test command — sleep 60 child (pid $brkill_child) survived the interrupt"
        fail=1
        kill -TERM "$brkill_child" 2>/dev/null
    fi
fi

# ── gate runs cannot hang (AC19): checkpoint-m --gates and break-run watchdog ──
# Each fixture reuses the all-green shape (cp11) so only the gates command differs.
cp_gates_fixture() {  # cp_gates_fixture <name> — leaves cwd in a passing repo
    local n="$1"
    mkrepo "$W/$n"
    cd "$W/$n" || exit
    printf 'func TestOK(t *testing.T) {}\n' > filler_test.go
    write_dup_filler filler.go
    cat > "$W/$n-spec.md" <<'MD'
| Test Name | Input | Expected |
|---|---|---|
| `TestOK` | a | b |
MD
}
cp_gates() {  # cp_gates <name> <gates cmd> — runs checkpoint-m.sh, stdin closed
    bash "$V/checkpoint-m.sh" --base release/x-abc --spec "$W/$1-spec.md" --tests filler_test.go \
        --expect filler_test.go filler.go --gates "$2" 2>&1 </dev/null
}

cp_gates_fixture cp13
t0=$(date +%s)
out=$(DEVKIT_GATE_TIMEOUT=1 cp_gates cp13 "sleep 20"); rc=$?
t1=$(date +%s)
check "checkpoint-m: gates timeout is unmeasured" 2 "$rc" "$out" "M: UNMEASURED — gates: TIMEOUT after 1s"
[ $((t1 - t0)) -lt 8 ] && pass=$((pass + 1)) || { echo "FAIL: checkpoint-m: gates timeout is unmeasured — took $((t1 - t0))s"; fail=1; }
cd - >/dev/null || exit

# stdin of the checkpoint is a FIFO a `sleep 15` holds open read-write and never writes to
cp_gates_fixture cp14
mkfifo "$W/cp14.fifo"
sleep 15 <>"$W/cp14.fifo" &
holder=$!
t0=$(date +%s)
out=$(DEVKIT_GATE_TIMEOUT=10 bash "$V/checkpoint-m.sh" --base release/x-abc --spec "$W/cp14-spec.md" --tests filler_test.go \
    --expect filler_test.go filler.go --gates "cat >/dev/null" 2>&1 <"$W/cp14.fifo"); rc=$?
t1=$(date +%s)
kill "$holder" 2>/dev/null; wait "$holder" 2>/dev/null
check "checkpoint-m: gates get closed stdin" 0 "$rc" "$out" "M: PASS"
[ $((t1 - t0)) -lt 8 ] && pass=$((pass + 1)) || { echo "FAIL: checkpoint-m: gates get closed stdin — took $((t1 - t0))s"; fail=1; }
cd - >/dev/null || exit

cp_gates_fixture cp15
bad=""
for v in abc 0 -3 1e3; do
    out=$(DEVKIT_GATE_TIMEOUT="$v" cp_gates cp15 "sleep 2"); rc=$?
    case "$out" in *"M: PASS"*) [ "$rc" = 0 ] || bad="$bad $v" ;; *) bad="$bad $v" ;; esac
done
check "checkpoint-m: invalid gate timeout falls back to default" 0 "$([ -z "$bad" ] && echo 0 || echo 1)" "$bad" ""
cd - >/dev/null || exit

# br_timeout fixtures live under $W like every other break-run row
br6="$W/br6"
mkdir -p "$br6"
printf 'ENABLED=yes\n' > "$br6/cfg.txt"
cp "$br6/cfg.txt" "$br6/cfg.orig"
t0=$(date +%s)
out=$(DEVKIT_GATE_TIMEOUT=1 run_br --file "$br6/cfg.txt" --old "ENABLED=yes" --new "ENABLED=no" --row "guard-enabled" -- sleep 20 2>&1); rc=$?
t1=$(date +%s)
check "break-run: test command timeout restores and reports" 2 "$rc" "$out" "break-run: TIMEOUT after 1s"
cmp -s "$br6/cfg.txt" "$br6/cfg.orig" && [ ! -f "$br6/cfg.txt.devkit-break" ] && [ $((t1 - t0)) -lt 8 ] \
    && pass=$((pass + 1)) || { echo "FAIL: break-run: test command timeout restores and reports — file not restored, marker left, or took $((t1 - t0))s"; fail=1; }

# Every row below names its sleep with a per-run unique argument, so a match can only be
# this run's own child, never another process on the machine; survivors are always reaped.
br7="$W/br7"
mkdir -p "$br7"
printf 'ENABLED=yes\n' > "$br7/cfg.txt"
u7="$$$RANDOM"
printf '#!/usr/bin/env bash\nsleep 47.%s\ntrue\n' "$u7" > "$br7/slow.sh"
DEVKIT_GATE_TIMEOUT=1 run_br --file "$br7/cfg.txt" --old "ENABLED=yes" --new "ENABLED=no" --row "guard-enabled" -- bash "$br7/slow.sh" >/dev/null 2>&1
sleep 1
if pgrep -f "sleep 47.$u7" >/dev/null 2>&1; then
    echo "FAIL: break-run: timeout kills the test command's children — a 'sleep 47.$u7' survived"; fail=1
    pkill -f "sleep 47.$u7" 2>/dev/null
else
    pass=$((pass + 1))
fi

# run_bounded <limit s> <outfile> <cmd...> — run with stdin closed, KILL it if it outlives the limit
# (sets bounded_rc, 124 on expiry), so a hung watchdog fails its row instead of hanging the suite.
run_bounded() {
    local lim="$1" of="$2" p n=0
    shift 2
    "$@" </dev/null >"$of" 2>&1 &
    p=$!
    while kill -0 "$p" 2>/dev/null && [ "$n" -lt $((lim * 5)) ]; do sleep 0.2; n=$((n + 1)); done
    if kill -0 "$p" 2>/dev/null; then
        pkill -KILL -P "$p" 2>/dev/null
        kill -KILL "$p" 2>/dev/null
        wait "$p" 2>/dev/null
        bounded_rc=124
    else
        wait "$p"
        bounded_rc=$?
    fi
}

# a command that ignores TERM (and passes that on to its child) must still die: TERM, 5 s, KILL
br8="$W/br8"
mkdir -p "$br8"
printf 'ENABLED=yes\n' > "$br8/cfg.txt"
cp "$br8/cfg.txt" "$br8/cfg.orig"
u8="$$$RANDOM"
printf '#!/usr/bin/env bash\ntrap "" TERM\nsleep 18.%s\n' "$u8" > "$br8/stubborn.sh"
t0=$(date +%s)
DEVKIT_GATE_TIMEOUT=1 run_bounded 25 "$br8/out" bash -c 'cd "$1" && shift && exec bash "$@"' _ "$W" "$V/break-run.sh" \
    --file "$br8/cfg.txt" --old "ENABLED=yes" --new "ENABLED=no" --row "guard-enabled" -- bash "$br8/stubborn.sh"
rc=$bounded_rc; out=$(cat "$br8/out")
t1=$(date +%s)
check "break-run: TERM-ignoring test command is killed and the file restored" 2 "$rc" "$out" "break-run: TIMEOUT after 1s"
if cmp -s "$br8/cfg.txt" "$br8/cfg.orig" && [ ! -f "$br8/cfg.txt.devkit-break" ] && [ $((t1 - t0)) -lt 12 ] \
    && ! pgrep -f "sleep 18.$u8" >/dev/null 2>&1; then
    pass=$((pass + 1))
else
    echo "FAIL: break-run: TERM-ignoring test command is killed and the file restored — file not restored, marker left, survivor, or took $((t1 - t0))s"; fail=1
fi
pkill -f "sleep 18.$u8" 2>/dev/null

cp_gates_fixture cp16
u16="$$$RANDOM"
printf '#!/usr/bin/env bash\ntrap "" TERM\nsleep 17.%s\n' "$u16" > "$W/stubborn-gate.sh"
t0=$(date +%s)
DEVKIT_GATE_TIMEOUT=1 run_bounded 25 "$W/cp16.out" bash "$V/checkpoint-m.sh" --base release/x-abc --spec "$W/cp16-spec.md" \
    --tests filler_test.go --expect filler_test.go filler.go --gates "bash $W/stubborn-gate.sh"
rc=$bounded_rc; out=$(cat "$W/cp16.out")
t1=$(date +%s)
check "checkpoint-m: TERM-ignoring gate is killed" 2 "$rc" "$out" "M: UNMEASURED — gates: TIMEOUT after 1s"
if [ $((t1 - t0)) -lt 12 ] && ! pgrep -f "sleep 17.$u16" >/dev/null 2>&1; then
    pass=$((pass + 1))
else
    echo "FAIL: checkpoint-m: TERM-ignoring gate is killed — survivor or took $((t1 - t0))s"; fail=1
fi
pkill -f "sleep 17.$u16" 2>/dev/null

# AC21: the stop is bounded by the clock over the whole process group, however wide or busy the tree
br10="$W/br10"
mkdir -p "$br10"
printf 'ENABLED=yes\n' > "$br10/cfg.txt"
cp "$br10/cfg.txt" "$br10/cfg.orig"
u10="$$$RANDOM"
printf '#!/usr/bin/env bash\ntrap "" TERM\nfor _ in $(seq 1 200); do sleep 13.%s & done\nwait\n' "$u10" > "$br10/wide.sh"
t0=$(date +%s)
DEVKIT_GATE_TIMEOUT=1 run_bounded 40 "$br10/out" bash -c 'cd "$1" && shift && exec bash "$@"' _ "$W" "$V/break-run.sh" \
    --file "$br10/cfg.txt" --old "ENABLED=yes" --new "ENABLED=no" --row "guard-enabled" -- bash "$br10/wide.sh"
rc=$bounded_rc; out=$(cat "$br10/out")
t1=$(date +%s)
check "break-run: wide TERM-ignoring tree is stopped within the bound" 2 "$rc" "$out" "break-run: TIMEOUT after 1s"
if cmp -s "$br10/cfg.txt" "$br10/cfg.orig" && [ ! -f "$br10/cfg.txt.devkit-break" ] && [ $((t1 - t0)) -lt 12 ] \
    && ! pgrep -f "sleep 13.$u10" >/dev/null 2>&1; then
    pass=$((pass + 1))
else
    echo "FAIL: break-run: wide TERM-ignoring tree is stopped within the bound — file not restored, marker left, survivor, or took $((t1 - t0))s"; fail=1
fi
pkill -f "sleep 13.$u10" 2>/dev/null

cp_gates_fixture cp18
u18="$$$RANDOM"
printf '#!/usr/bin/env bash\ntrap "" TERM\nfor _ in $(seq 1 200); do sleep 12.%s & done\nwait\n' "$u18" > "$W/wide-gate.sh"
t0=$(date +%s)
DEVKIT_GATE_TIMEOUT=1 run_bounded 40 "$W/cp18.out" bash "$V/checkpoint-m.sh" --base release/x-abc --spec "$W/cp18-spec.md" \
    --tests filler_test.go --expect filler_test.go filler.go --gates "bash $W/wide-gate.sh"
rc=$bounded_rc; out=$(cat "$W/cp18.out")
t1=$(date +%s)
check "checkpoint-m: wide TERM-ignoring gate tree is stopped within the bound" 2 "$rc" "$out" "M: UNMEASURED — gates: TIMEOUT after 1s"
if [ $((t1 - t0)) -lt 12 ] && ! pgrep -f "sleep 12.$u18" >/dev/null 2>&1; then
    pass=$((pass + 1))
else
    echo "FAIL: checkpoint-m: wide TERM-ignoring gate tree is stopped within the bound — survivor or took $((t1 - t0))s"; fail=1
fi
pkill -f "sleep 12.$u18" 2>/dev/null

br11="$W/br11"
mkdir -p "$br11"
printf 'ENABLED=yes\n' > "$br11/cfg.txt"
cp "$br11/cfg.txt" "$br11/cfg.orig"
u11="$$$RANDOM"
printf '#!/usr/bin/env bash\ntrap "" TERM\nwhile :; do sleep 11.%s & sleep 0.1; done\n' "$u11" > "$br11/respawn.sh"
t0=$(date +%s)
DEVKIT_GATE_TIMEOUT=1 run_bounded 40 "$br11/out" bash -c 'cd "$1" && shift && exec bash "$@"' _ "$W" "$V/break-run.sh" \
    --file "$br11/cfg.txt" --old "ENABLED=yes" --new "ENABLED=no" --row "guard-enabled" -- bash "$br11/respawn.sh"
rc=$bounded_rc
t1=$(date +%s)
if [ "$rc" = 2 ] && [ $((t1 - t0)) -lt 12 ] && cmp -s "$br11/cfg.txt" "$br11/cfg.orig" \
    && [ ! -f "$br11/cfg.txt.devkit-break" ] && ! pgrep -f "sleep 11.$u11" >/dev/null 2>&1; then
    pass=$((pass + 1))
else
    echo "FAIL: break-run: descendants spawned during the stop are stopped — rc=$rc, file not restored, survivor, or took $((t1 - t0))s"; fail=1
fi
pkill -f "sleep 11.$u11" 2>/dev/null

br12="$W/br12"
mkdir -p "$br12"
printf 'ENABLED=yes\n' > "$br12/cfg.txt"
u12="$$$RANDOM"
printf '#!/usr/bin/env bash\ntrap "" TERM\nsleep 10.%s\n' "$u12" > "$br12/stubborn.sh"
DEVKIT_GATE_TIMEOUT=1 run_bounded 25 "$br12/out" bash -c 'cd "$1" && shift && exec bash "$@"' _ "$W" "$V/break-run.sh" \
    --file "$br12/cfg.txt" --old "ENABLED=yes" --new "ENABLED=no" --row "guard-enabled" -- bash "$br12/stubborn.sh"
out=$(cat "$br12/out")
if [ "$bounded_rc" = 2 ] && ! printf '%s\n' "$out" | grep -q 'Killed'; then
    pass=$((pass + 1))
else
    echo "FAIL: break-run: no job notice after a kill — rc=$bounded_rc, output: $out"; fail=1
fi
pkill -f "sleep 10.$u12" 2>/dev/null
cd - >/dev/null || exit

# wait_for_child <unique sleep arg> — poll (bounded, ~10 s) until the child exists
wait_for_child() {
    local n=0
    while ! pgrep -f "$1" >/dev/null 2>&1 && [ "$n" -lt 50 ]; do sleep 0.2; n=$((n + 1)); done
    pgrep -f "$1" >/dev/null 2>&1
}

br9="$W/br9"
mkdir -p "$br9"
printf 'ENABLED=yes\n' > "$br9/cfg.txt"
cp "$br9/cfg.txt" "$br9/cfg.orig"
u9="$$$RANDOM"
printf '#!/usr/bin/env bash\nsleep 16.%s\n' "$u9" > "$br9/child.sh"
bg_br --file "$br9/cfg.txt" --old "ENABLED=yes" --new "ENABLED=no" --row "guard-enabled" -- bash "$br9/child.sh" >/dev/null 2>&1
if wait_for_child "sleep 16.$u9"; then
    kill -TERM "$bg_br_pid" 2>/dev/null
    wait "$bg_br_pid" 2>/dev/null; rc=$?
    if [ "$rc" = 2 ] && cmp -s "$br9/cfg.txt" "$br9/cfg.orig" && [ ! -f "$br9/cfg.txt.devkit-break" ] \
        && ! pgrep -f "sleep 16.$u9" >/dev/null 2>&1; then
        pass=$((pass + 1))
    else
        echo "FAIL: break-run: interrupt stops the test command's children — rc=$rc, file not restored, or the child survived"; fail=1
    fi
else
    echo "FAIL: break-run: interrupt stops the test command's children — the child never started"; fail=1
    kill -KILL "$bg_br_pid" 2>/dev/null
fi
pkill -f "sleep 16.$u9" 2>/dev/null

cp_gates_fixture cp17
u17="$$$RANDOM"
printf '#!/usr/bin/env bash\nsleep 15.%s\n' "$u17" > "$W/child-gate.sh"
bash "$V/checkpoint-m.sh" --base release/x-abc --spec "$W/cp17-spec.md" --tests filler_test.go \
    --expect filler_test.go filler.go --gates "bash $W/child-gate.sh" </dev/null >/dev/null 2>&1 &
cp17_pid=$!
if wait_for_child "sleep 15.$u17"; then
    kill -TERM "$cp17_pid" 2>/dev/null
    wait "$cp17_pid" 2>/dev/null; rc=$?
    if [ "$rc" = 2 ] && ! pgrep -f "sleep 15.$u17" >/dev/null 2>&1; then
        pass=$((pass + 1))
    else
        echo "FAIL: checkpoint-m: interrupt stops the gate tree — rc=$rc or the gate's child survived"; fail=1
    fi
else
    echo "FAIL: checkpoint-m: interrupt stops the gate tree — the gate never started"; fail=1
    kill -KILL "$cp17_pid" 2>/dev/null
fi
pkill -f "sleep 15.$u17" 2>/dev/null
cd - >/dev/null || exit

# AC22: a descendant left in the command's group after a NORMAL exit is stopped before the run returns
br13="$W/br13"
mkdir -p "$br13"
printf 'ENABLED=yes\n' > "$br13/cfg.txt"
cp "$br13/cfg.txt" "$br13/cfg.orig"
u13="$$$RANDOM"
printf '#!/usr/bin/env bash\nsleep 14.%s &\nexit 0\n' "$u13" > "$br13/leave.sh"
bash -c 'cd "$1" && shift && exec bash "$@"' _ "$W" "$V/break-run.sh" \
    --file "$br13/cfg.txt" --old "ENABLED=yes" --new "ENABLED=no" --row "guard-enabled" -- bash "$br13/leave.sh" </dev/null >/dev/null 2>&1
if cmp -s "$br13/cfg.txt" "$br13/cfg.orig" && [ ! -f "$br13/cfg.txt.devkit-break" ] && ! pgrep -f "sleep 14.$u13" >/dev/null 2>&1; then
    pass=$((pass + 1))
else
    echo "FAIL: break-run: descendant left after a normal exit is stopped — file not restored, marker left, or a 'sleep 14.$u13' survived"; fail=1
fi
pkill -f "sleep 14.$u13" 2>/dev/null

cp_gates_fixture cp19
u19="$$$RANDOM"
printf '#!/usr/bin/env bash\nsleep 9.%s &\nexit 0\n' "$u19" > "$W/leave-gate.sh"
out=$(cp_gates cp19 "bash $W/leave-gate.sh"); rc=$?
check "checkpoint-m: descendant left after a normal gate exit is stopped" 0 "$rc" "$out" "M: PASS"
if ! pgrep -f "sleep 9.$u19" >/dev/null 2>&1; then
    pass=$((pass + 1))
else
    echo "FAIL: checkpoint-m: descendant left after a normal gate exit is stopped — a 'sleep 9.$u19' survived"; fail=1
fi
pkill -f "sleep 9.$u19" 2>/dev/null

# PATH holds the tools checkpoint-m needs, minus python3
cp_gates_fixture cp20
nopy="$W/nopy-bin"
mkdir -p "$nopy"
for t in git bash dirname awk grep sed cat rm mktemp find sort tr head tail cut date sleep kill env; do
    tp=$(command -v "$t" 2>/dev/null) && [ -x "$tp" ] && ln -sf "$tp" "$nopy/$t"
done
out=$(PATH="$nopy" "$nopy/bash" "$V/checkpoint-m.sh" --base release/x-abc --spec "$W/cp20-spec.md" --tests filler_test.go \
    --expect filler_test.go filler.go --gates "true" 2>&1 </dev/null); rc=$?
check "checkpoint-m: missing python3 is unmeasured" 2 "$rc" "$out" "M: UNMEASURED — gates: python3 not found"
cd - >/dev/null || exit

# The race window is milliseconds, so the clears are checked by reading: each wait is followed by its pid being cleared.
wiring_ok=1
grep -A4 'wait "\$cmd_pid"' "$V/break-run.sh" | grep -q '^cmd_pid=""' || wiring_ok=0
grep -A5 'wait "\$gates_pid"' "$V/checkpoint-m.sh" | grep -q '^ *gates_pid=""' || wiring_ok=0
if [ "$wiring_ok" = 1 ]; then
    pass=$((pass + 1))
else
    echo "FAIL: watchdog pids cleared after wait — cmd_pid / gates_pid is not cleared right after its wait"; fail=1
fi

# watchdog helpers identical in both scripts (ADR-7, AC23 b). start_group, stop_group and
# gate_timeout are copied into break-run.sh and checkpoint-m.sh by design; the span from the
# start_group comment through the end of gate_timeout must stay byte-identical. The check reads
# DEVKIT_WD_BREAK_RUN when set, so a falsification run points it at a scratch copy of break-run.sh.
wd_span() { awk '/^# start_group/{p=1} p{print} p && /^gate_timeout\(\)/{g=1} g && /^}/{exit}' "$1"; }
wd_a="${DEVKIT_WD_BREAK_RUN:-$V/break-run.sh}"
wd_span "$wd_a" > "$W/wd-break-run.txt"
wd_span "$V/checkpoint-m.sh" > "$W/wd-checkpoint.txt"
if [ -s "$W/wd-break-run.txt" ] && cmp -s "$W/wd-break-run.txt" "$W/wd-checkpoint.txt"; then
    pass=$((pass + 1))
else
    echo "FAIL: watchdog helpers identical in both scripts — the break-run.sh and checkpoint-m.sh copies differ or the span is missing"; fail=1
fi


# ── break-run.sh: early stop at the first FAIL of the broken row ────────────
# The group is stopped as soon as its output carries `FAIL: <row>`, not run to its natural end.
es1="$W/es1"
mkdir -p "$es1"
printf 'ENABLED=yes\n' > "$es1/cfg.txt"
es_t0=$(date +%s)
es_out=$(DEVKIT_GATE_TIMEOUT=20 run_br --file "$es1/cfg.txt" --old "ENABLED=yes" --new "ENABLED=no" --row "r1" -- bash -c 'echo "FAIL: r1"; sleep 30' 2>&1); es_rc=$?
es_t1=$(date +%s)
check "break-run: stops the test command as soon as the row fails" 0 "$es_rc" "$es_out" "row 'r1' failed for itself"
if [ $((es_t1 - es_t0)) -lt 10 ] && [ "$(cat "$es1/cfg.txt")" = "ENABLED=yes" ] && [ ! -f "$es1/cfg.txt.devkit-break" ]; then
    pass=$((pass + 1))
else
    echo "FAIL: break-run: stops the test command as soon as the row fails — took $((es_t1 - es_t0))s, or file not restored, or marker left behind"; fail=1
fi

es2="$W/es2"
mkdir -p "$es2"
printf 'ENABLED=yes\n' > "$es2/cfg.txt"
es_pidfile="$W/es2-child.pid"
# The child pid is written before the FAIL line, so once break-run sees the needle the pid file exists.
DEVKIT_GATE_TIMEOUT=20 run_br --file "$es2/cfg.txt" --old "ENABLED=yes" --new "ENABLED=no" --row "r1" \
    -- bash -c "sleep 31 & echo \$! > '$es_pidfile'; echo 'FAIL: r1'; wait" >/dev/null 2>&1; es_rc=$?
check "break-run: early stop leaves no process from the group behind" 0 "$es_rc"
es_child=$(cat "$es_pidfile" 2>/dev/null)
es_gone=0
for _ in 1 2 3 4 5 6 7 8 9 10; do   # bounded poll: a killed child may linger as a zombie until reaped
    if [ -n "$es_child" ] && ! kill -0 "$es_child" 2>/dev/null; then es_gone=1; break; fi
    sleep 0.5
done
[ "$es_gone" = 1 ] && pass=$((pass + 1)) || { echo "FAIL: break-run: early stop leaves no process from the group behind — child pid '$es_child' survived"; fail=1; }

es3="$W/es3"
mkdir -p "$es3"
printf 'ENABLED=yes\n' > "$es3/cfg.txt"
es_t0=$(date +%s)
es_out=$(DEVKIT_GATE_TIMEOUT=20 run_br --file "$es3/cfg.txt" --old "ENABLED=yes" --new "ENABLED=no" --row "r1" -- bash -c 'echo "FAIL: other"; sleep 2; exit 1' 2>&1); es_rc=$?
es_t1=$(date +%s)
check "break-run: another row's failure does not stop the run early" 1 "$es_rc" "$es_out" "never printed 'FAIL: r1'"
if [ $((es_t1 - es_t0)) -ge 2 ] && [ "$(cat "$es3/cfg.txt")" = "ENABLED=yes" ]; then
    pass=$((pass + 1))
else
    echo "FAIL: break-run: another row's failure does not stop the run early — took $((es_t1 - es_t0))s (want >= 2s), or file not restored"; fail=1
fi
