# shellcheck shell=bash
# ── mutation-scan.py: surviving mutants on changed Go lines ─────────────────
# The scan feeds qa the lines no test protects, so a path mismatch, a failed run or an
# expired time limit that read as "clean" would hide exactly the gaps it exists to find.
# selene is not installed here: a stub `selene` on PATH writes a fixture database.
MS="$V/mutation-scan.py"
MSB="$W/ms-bin"
mkdir -p "$MSB"
cat > "$MSB/selene" <<'STUB'
#!/usr/bin/env bash
# Stub of selene's CLI: honours -db, records that it started, then plays the scenario in SEL_*.
db=""
while [ $# -gt 0 ]; do
    case "$1" in -db) db="$2"; shift ;; esac
    shift
done
[ -z "${SEL_MARK:-}" ] || : > "$SEL_MARK"
if [ -n "${SEL_STRAGGLER:-}" ]; then   # leaves a long job in selene's group, then carries on and exits 0
    sleep 43 >/dev/null 2>&1 &
    echo $! > "$SEL_STRAGGLER"
fi
if [ -n "${SEL_FLOOD:-}" ]; then   # prints past any cap, then idles: only a group kill ends it
    head -c 200000 /dev/zero | tr '\0' x
    sleep 41
fi
[ "${SEL_EXIT:-0}" = 0 ] || { echo "baseline failed" >&2; exit "$SEL_EXIT"; }
python3 - "$db" "${SEL_ROWS:-}" "${SEL_NOTABLE:-}" <<'PY'
import sqlite3, sys
db, rows, notable = sys.argv[1:4]
con = sqlite3.connect(db)
table = "other" if notable else "selene"
con.execute(f"CREATE TABLE {table} (id INTEGER, mutator TEXT, file TEXT, package TEXT, function_name TEXT, line INTEGER, col INTEGER, status TEXT, killed_by TEXT)")
for row in filter(None, rows.split(";")):
    status, f, line, mutator, fn = row.split("|")
    con.execute(f"INSERT INTO {table} VALUES (1, ?, ?, 'p', ?, ?, 1, ?, '')", (mutator, f, fn, int(line), status))
con.commit()
PY
if [ "${SEL_EXPIRED:-}" = 1 ]; then echo '{"timebox_expired": true}'; else echo '{"timebox_expired": false}'; fi
STUB
chmod +x "$MSB/selene"

mkgit() {   # mkgit <dir> — repo with main and a feat branch checked out
    mkdir -p "$1" && ( cd "$1" && git init -q -b main && git -c user.email=t@t -c user.name=t commit -q --allow-empty -m base )
}
gcommit() { ( cd "$1" && git add -A && git -c user.email=t@t -c user.name=t commit -q -m "$2" ); }

# main holds lines 1-4 of p/a.go; feat adds lines 5-8.
ms1="$W/ms1"; mkgit "$ms1"
mkdir -p "$ms1/p"
printf 'package p\n\nfunc A() int {\n\treturn 1\n' > "$ms1/p/a.go"
gcommit "$ms1" "old"
( cd "$ms1" && git checkout -q -b feat/x )
printf '}\n\nfunc B() int {\n\treturn 2\n}\n' >> "$ms1/p/a.go"
gcommit "$ms1" "new"

run_ms() {   # run_ms <repo> <rows> — stub on PATH, results in out/rc
    out=$(cd "$1" && PATH="$MSB:$PATH" SEL_ROWS="$2" python3 "$MS" --diff main 2>&1); rc=$?
}

run_ms "$ms1" "survived|p/a.go|6|conditionals|B"
check "mutation-scan: names a survivor on a changed line" 1 "$rc" "$out" "MUTANT: SURVIVED p/a.go:6 conditionals B"
run_ms "$ms1" "uncovered|p/a.go|8|arithmetic|B"
check "mutation-scan: names an uncovered mutant on a changed line" 1 "$rc" "$out" "MUTANT: UNCOVERED p/a.go:8 arithmetic B"
run_ms "$ms1" "survived|p/a.go|4|arithmetic|A;killed|p/a.go|6|x|B"
check "mutation-scan: ignores a survivor on an old line" 0 "$rc" "$out" ""
case "$out" in *MUTANT*) pass=$((pass - 1)); echo "FAIL: mutation-scan: ignores a survivor on an old line — printed '$out'"; fail=1 ;; esac

# Module in a subfolder: selene records module-relative or absolute paths, never the repo-relative one.
ms2="$W/ms2"; mkgit "$ms2"
mkdir -p "$ms2/mod/p"
printf 'module m\n\ngo 1.24\n' > "$ms2/mod/go.mod"
printf 'package p\n' > "$ms2/mod/p/a.go"
gcommit "$ms2" "old"
( cd "$ms2" && git checkout -q -b feat/x )
printf 'func A() int {\n\treturn 1\n}\n\nfunc B() int {\n\treturn 2\n}\n' >> "$ms2/mod/p/a.go"
gcommit "$ms2" "new"
ms2abs="$(cd "$ms2" && pwd -P)"
run_ms "$ms2" "survived|p/a.go|3|conditionals|A;survived|$ms2abs/mod/p/a.go|7|arithmetic|B"
check "mutation-scan: matches module-relative paths as well as absolute ones" 1 "$rc" "$out" "MUTANT: SURVIVED mod/p/a.go:3 conditionals A"
case "$out" in *"MUTANT: SURVIVED mod/p/a.go:7 arithmetic B"*) ;; *) pass=$((pass - 1)); echo "FAIL: mutation-scan: matches module-relative paths as well as absolute ones — absolute form not reported"; fail=1 ;; esac

# Missing tool: the installed PATH has no selene, and nothing here may install one.
out=$(cd "$ms1" && python3 "$MS" --diff main 2>&1); rc=$?
check "mutation-scan: a missing tool is unmeasured" 2 "$rc" "$out" "go install github.com/danicat/selene"

# A time limit that expired: the partial mutants first, then UNMEASURED.
out=$(cd "$ms1" && PATH="$MSB:$PATH" SEL_EXPIRED=1 SEL_ROWS="survived|p/a.go|6|conditionals|B" python3 "$MS" --diff main 2>&1); rc=$?
check "mutation-scan: an expired time limit is unmeasured" 2 "$rc" "$out" "MUTANT: SURVIVED p/a.go:6 conditionals B
MUTATION: UNMEASURED"

out=$(cd "$ms1" && PATH="$MSB:$PATH" SEL_EXIT=1 python3 "$MS" --diff main 2>&1); rc=$?
check "mutation-scan: a selene failure is unmeasured" 2 "$rc" "$out" "MUTATION: UNMEASURED — selene exited 1"

# Output past the cap: the group is killed at once (not left to the 60 s grace) and the reason names the size.
ms_t0=$(date +%s)
out=$(cd "$ms1" && PATH="$MSB:$PATH" SEL_FLOOD=1 DEVKIT_MUTATION_MAX_OUTPUT=10000 python3 "$MS" --diff main 2>&1); rc=$?
ms_dt=$(( $(date +%s) - ms_t0 ))
[ "$ms_dt" -le 20 ] || rc=96   # killed on overflow, not after the grace period
for _ in 1 2 3 4 5 6 7 8 9 10; do
    [ "$(ps -ax -o command | grep -c '[s]leep 41')" = 0 ] && break
    sleep 0.5
done
[ "$(ps -ax -o command | grep -c '[s]leep 41')" = 0 ] || rc=95   # selene's group must be gone
check "mutation-scan: oversized selene output is unmeasured" 2 "$rc" "$out" "MUTATION: UNMEASURED — selene printed"
case "$out" in *"bytes of output, over the 10000-byte cap"*) ;; *) pass=$((pass - 1)); echo "FAIL: mutation-scan: oversized selene output is unmeasured — reason does not name the size: $out"; fail=1 ;; esac

# A job selene leaves running in its group must not outlive the scan, even when selene itself exits 0.
ms_pf="$W/ms-straggler.pid"; rm -f "$ms_pf"
out=$(cd "$ms1" && PATH="$MSB:$PATH" SEL_STRAGGLER="$ms_pf" SEL_ROWS="survived|p/a.go|6|conditionals|B" python3 "$MS" --diff main 2>&1); rc=$?
ms_pid="$(cat "$ms_pf" 2>/dev/null)"
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
    [ -n "$ms_pid" ] && ! kill -0 "$ms_pid" 2>/dev/null && break
    sleep 0.5
done
if [ -n "$ms_pid" ] && kill -0 "$ms_pid" 2>/dev/null; then rc=94; kill -KILL "$ms_pid" 2>/dev/null; fi   # straggler left alive
[ -n "$ms_pid" ] || rc=93   # the stub never recorded a pid
check "mutation-scan: a straggler in selene's group dies with the leader" 1 "$rc" "$out" "MUTANT: SURVIVED"

# A non-ASCII digit passes str.isdigit but not int(): a crash must read as a missing measurement.
out=$(cd "$ms1" && PATH="$MSB:$PATH" DEVKIT_MUTATION_MAX_OUTPUT='²' python3 "$MS" --diff main 2>&1); rc=$?
check "mutation-scan: a non-ASCII digit in the output cap is unmeasured" 2 "$rc" "$out" "MUTATION: UNMEASURED"
case "$out" in *Traceback*) pass=$((pass - 1)); echo "FAIL: mutation-scan: a non-ASCII digit in the output cap is unmeasured — traceback: $out"; fail=1 ;; esac

run_ms "$ms1" "survived|other/z.go|6|conditionals|Z"
check "mutation-scan: rows that match no changed file are unmeasured" 2 "$rc" "$out" "MUTATION: UNMEASURED — selene's results name none of the changed Go files"
run_ms "$ms1" ""
check "mutation-scan: an empty result for a Go diff is unmeasured" 2 "$rc" "$out" "MUTATION: UNMEASURED — selene recorded no mutants for this diff"

out=$(cd "$ms1" && PATH="$MSB:$PATH" SEL_NOTABLE=1 python3 "$MS" --diff main 2>&1); rc=$?
check "mutation-scan: an unreadable database is unmeasured" 2 "$rc" "$out" "MUTATION: UNMEASURED"

# Uncommitted edit to a changed Go file: base...HEAD line numbers would no longer match the file.
ms3="$W/ms3"; cp -R "$ms1" "$ms3"
printf '// edited\n' >> "$ms3/p/a.go"
mark="$W/ms3-started"
out=$(cd "$ms3" && PATH="$MSB:$PATH" SEL_MARK="$mark" python3 "$MS" --diff main 2>&1); rc=$?
[ ! -e "$mark" ] || rc=97   # selene must never have started
check "mutation-scan: uncommitted Go changes are unmeasured" 2 "$rc" "$out" "MUTATION: UNMEASURED — uncommitted changes"

# An untracked note outside the Go files (a plan's notes.md) must not stop the scan.
ms6="$W/ms6"; cp -R "$ms1" "$ms6"
mkdir -p "$ms6/docs/plans/x" && printf 'notes\n' > "$ms6/docs/plans/x/notes.md"
out=$(cd "$ms6" && PATH="$MSB:$PATH" SEL_ROWS="survived|p/a.go|6|conditionals|B" python3 "$MS" --diff main 2>&1); rc=$?
check "mutation-scan: untracked non-Go files do not block the scan" 1 "$rc" "$out" "MUTANT: SURVIVED p/a.go:6 conditionals B"

ms4="$W/ms4"; mkgit "$ms4"
( cd "$ms4" && git checkout -q -b feat/x && printf 'x\n' > README.md )
gcommit "$ms4" "docs"
out=$(cd "$ms4" && PATH="$MSB:$PATH" python3 "$MS" --diff main 2>&1); rc=$?
check "mutation-scan: a diff without Go is unmeasured" 2 "$rc" "$out" "MUTATION: UNMEASURED"

mark="$W/ms5-started"
out=$(cd "$ms1" && PATH="$MSB:$PATH" SEL_MARK="$mark" python3 "$MS" --diff --output=x 2>&1); rc=$?
[ ! -e "$mark" ] || rc=97   # selene must never have started
check "mutation-scan: refuses an option-like base" 2 "$rc" "$out" "UNMEASURED"

# A git-controlled file name with a newline must not split a MUTANT line (or forge a second one).
ms7="$W/ms7"; mkgit "$ms7"
mkdir -p "$ms7/p"
printf 'package p\n' > "$ms7/p/base.go"
gcommit "$ms7" "old"
( cd "$ms7" && git checkout -q -b feat/x )
ms7name="$(printf 'p/b\nMUTANT: SURVIVED forged.go:1 x y.go')"
printf 'package p\n\nfunc B() int {\n\treturn 2\n}\n' > "$ms7/$ms7name"
gcommit "$ms7" "new"
run_ms "$ms7" "survived|$ms7name|4|conditionals|B"
ms7lines="$(printf '%s\n' "$out" | grep -c '^MUTANT:')"
ms7rc="$rc"
case "$out" in *'\n'*) ms7esc=escaped ;; *) ms7esc=raw ;; esac
check "mutation-scan: file names are escaped in MUTANT lines" 1 "$ms7rc" "$out" "MUTANT: SURVIVED p/b\\nMUTANT: SURVIVED forged.go:1 x y.go:4"
check "mutation-scan: file names are escaped in MUTANT lines" 1 "$ms7lines" "$out" ""
check "mutation-scan: file names are escaped in MUTANT lines" 0 "$([ "$ms7esc" = escaped ] && echo 0 || echo 1)" "$out" ""

# ── validate-code wires the scan as evidence ────────────────────────────────
rc=0
grep -qF 'scripts/verify/mutation-scan.py --diff $BASE` — evidence for qa, never in `--hard-gate-fail`' "$ROOT/plugins/coding-pipeline/skills/validate-code/SKILL.md" || rc=1
grep -qF 'Each `MUTANT:` line in the gate output (`mutation-scan.py`' "$ROOT/plugins/coding-pipeline/agents/qa.md" || rc=1
[ -f "$V/mutation-scan.py" ] || rc=1
check "validate-code: mutation scan is wired as evidence" 0 "$rc"
