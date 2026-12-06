# shellcheck shell=bash
# ── tasks_state.py: init / status / verify (tasks.json row state, T2) ──────
TS="$ROOT/plugins/coding-pipeline/scripts/tasks_state.py"
tsd="$W/tasks-state"; mkdir -p "$tsd"

check_tasks_plan() {  # check_tasks_plan <plan.md> <ID[:dep,dep]>... — writes a plan with a Tasks table
    local plan="$1" spec id deps
    shift
    {
        printf '%s\n' '# Plan' '' '## Tasks' '| ID | Task | Files | Test rows | Language | Tier | Depends on |' '|---|---|---|---|---|---|---|'
        for spec in "$@"; do
            id=${spec%%:*}; deps=-
            case "$spec" in *:*) deps=${spec#*:} ;; esac
            printf '| %s | task | `f/file.go` | TestX | Go 1.26 | Backend | %s |\n' "$id" "$deps"
        done
    } > "$plan"
}

check_tasks_edit() {  # check_tasks_edit <tasks.json> <restamp 0|1> <python stmt on rows> — a state the tool did not write
    python3 -c '
import hashlib, json, sys
p, restamp, stmt = sys.argv[1], sys.argv[2] == "1", sys.argv[3]
doc = json.load(open(p, encoding="utf-8"))
rows = doc["rows"]
exec(stmt)
if restamp:
    text = json.dumps(doc["rows"], sort_keys=True, separators=(",", ":"))
    doc["sum"] = hashlib.sha256(text.encode("utf-8")).hexdigest()
with open(p, "w", encoding="utf-8") as f:
    f.write(json.dumps(doc, indent=2, ensure_ascii=False) + "\n")
' "$@"
}

d="$tsd/init-order"; mkdir -p "$d"; check_tasks_plan "$d/plan.md" T1 T2 T3:T1
out=$(python3 "$TS" init "$d/plan.md" 2>&1); rc=$?
python3 - "$d/tasks.json" <<'PY'
import json, sys
doc = json.load(open(sys.argv[1], encoding="utf-8"))
assert doc["schema"] == 1
assert [r["id"] for r in doc["rows"]] == ["T1", "T2", "T3"]
assert all(r["status"] == "todo" for r in doc["rows"])
PY
bad=$(( rc != 0 || $? != 0 ))
check "tasks-state: init writes one todo row per Tasks row in plan order" 0 "$bad"

d="$tsd/init-append"; mkdir -p "$d"; check_tasks_plan "$d/plan.md" T1 T2 T3
python3 "$TS" init "$d/plan.md" >/dev/null 2>&1
check_tasks_edit "$d/tasks.json" 1 "rows[0]['status']='done'; rows[0]['evidence']='M: PASS'"
check_tasks_plan "$d/plan.md" T1 T2 T3 T4:T1
out=$(python3 "$TS" init "$d/plan.md" 2>&1); rc=$?
python3 - "$d/tasks.json" <<'PY'
import json, sys
doc = json.load(open(sys.argv[1], encoding="utf-8"))
rows = doc["rows"]
assert [r["id"] for r in rows] == ["T1", "T2", "T3", "T4"]
assert rows[0]["status"] == "done" and rows[0]["evidence"] == "M: PASS"
assert rows[3]["status"] == "todo"
PY
bad=$(( rc != 0 || $? != 0 ))
check "tasks-state: init on an existing file appends new plan rows and keeps statuses" 0 "$bad"

d="$tsd/init-gone"; mkdir -p "$d"; check_tasks_plan "$d/plan.md" T1 T2
python3 "$TS" init "$d/plan.md" >/dev/null 2>&1
cp "$d/tasks.json" "$d/before.json"
check_tasks_plan "$d/plan.md" T1
out=$(python3 "$TS" init "$d/plan.md" 2>&1); rc=$?
bad=0; [ "$rc" = 1 ] || bad=1
case "$out" in *T2*) ;; *) bad=1 ;; esac
cmp -s "$d/tasks.json" "$d/before.json" || bad=1
check "tasks-state: init refuses when a stored row is gone from the plan" 0 "$bad" "$out" "T2"

d="$tsd/init-unsafe-none"; mkdir -p "$d"; check_tasks_plan "$d/plan.md" 'T1;x'
out=$(python3 "$TS" init "$d/plan.md" 2>&1); rc=$?
bad=0; [ "$rc" = 1 ] || bad=1; [ -e "$d/tasks.json" ] && bad=1
case "$out" in *"T1;x"*) ;; *) bad=1 ;; esac
d="$tsd/init-unsafe-existing"; mkdir -p "$d"; check_tasks_plan "$d/plan.md" T1
python3 "$TS" init "$d/plan.md" >/dev/null 2>&1; cp "$d/tasks.json" "$d/before.json"
check_tasks_plan "$d/plan.md" 'T1;x'
out2=$(python3 "$TS" init "$d/plan.md" 2>&1); rc2=$?
[ "$rc2" = 1 ] || bad=1
case "$out2" in *"T1;x"*) ;; *) bad=1 ;; esac
cmp -s "$d/tasks.json" "$d/before.json" || bad=1
check "tasks-state: row id with unsafe characters refused" 0 "$bad" "$out" "T1;x"

d="$tsd/s1/demo"; mkdir -p "$d"; check_tasks_plan "$d/plan.md" T1 T2 T3:T2 T4:T1
python3 "$TS" init "$d/plan.md" >/dev/null 2>&1
check_tasks_edit "$d/tasks.json" 1 "rows[0]['status']='done'; rows[1]['status']='in_progress'"
out=$(python3 "$TS" status "$d/plan.md" 2>&1); rc=$?
bad=0; [ "$rc" = 0 ] || bad=1
[ "$out" = "[demo] 1/4 done · in_progress: T2 · failed: — · next: T4" ] || bad=1
check "tasks-state: status line counts and names next row" 0 "$bad" "$out" "next: T4"

d="$tsd/verify-pass"; mkdir -p "$d"; check_tasks_plan "$d/plan.md" T1 T2 T3:T1
python3 "$TS" init "$d/plan.md" >/dev/null 2>&1
out=$(python3 "$TS" verify "$d/plan.md" 2>&1); rc=$?
check "tasks-state: verify passes a consistent file" 0 "$rc" "$out" "TASKS: PASS"

d="$tsd/verify-reordered"; mkdir -p "$d"; check_tasks_plan "$d/plan.md" T1 T2 T3
python3 "$TS" init "$d/plan.md" >/dev/null 2>&1
check_tasks_edit "$d/tasks.json" 1 "rows[0], rows[1] = rows[1], rows[0]"
out=$(python3 "$TS" verify "$d/plan.md" 2>&1); rc=$?
check "tasks-state: verify fails a reordered file" 1 "$rc" "$out" "TASKS: FAIL"

d="$tsd/verify-status"; mkdir -p "$d"; check_tasks_plan "$d/plan.md" T1 T2
python3 "$TS" init "$d/plan.md" >/dev/null 2>&1
check_tasks_edit "$d/tasks.json" 1 "rows[0]['status']='passed'"
out_s=$(python3 "$TS" verify "$d/plan.md" 2>&1); rc_s=$?
d="$tsd/verify-field"; mkdir -p "$d"; check_tasks_plan "$d/plan.md" T1 T2
python3 "$TS" init "$d/plan.md" >/dev/null 2>&1
check_tasks_edit "$d/tasks.json" 1 "rows[0]['note']='x'"
out_f=$(python3 "$TS" verify "$d/plan.md" 2>&1); rc_f=$?
bad=0; [ "$rc_s" = 1 ] || bad=1; [ "$rc_f" = 1 ] || bad=1
case "$out_s" in *"TASKS: FAIL"*) ;; *) bad=1 ;; esac
case "$out_f" in *"TASKS: FAIL"*) ;; *) bad=1 ;; esac
check "tasks-state: verify fails an unknown status or field" 0 "$bad" "$out_s" "TASKS: FAIL"

d="$tsd/verify-outside"; mkdir -p "$d"; check_tasks_plan "$d/plan.md" T1 T2
python3 "$TS" init "$d/plan.md" >/dev/null 2>&1
check_tasks_edit "$d/tasks.json" 0 "rows[0]['status']='done'"
out=$(python3 "$TS" verify "$d/plan.md" 2>&1); rc=$?
check "tasks-state: verify fails when rows changed outside the tool" 1 "$rc" "$out" "tasks.json changed outside tasks_state.py"

d="$tsd/verify-none"; mkdir -p "$d"; check_tasks_plan "$d/plan.md" T1
out=$(python3 "$TS" verify "$d/plan.md" 2>&1); rc=$?
check "tasks-state: verify without tasks.json is unmeasured" 2 "$rc" "$out" "TASKS: UNMEASURED"

d="$tsd/init-symlink"; mkdir -p "$d"; check_tasks_plan "$d/plan.md" T1
echo "outside" > "$d/outside.json"; cp "$d/outside.json" "$d/before.json"
ln -s outside.json "$d/tasks.json"
out=$(python3 "$TS" init "$d/plan.md" 2>&1); rc=$?
out_set=$(python3 "$TS" set "$d/plan.md" T1 in_progress 2>&1); rc_set=$?
bad=0; [ "$rc" = 2 ] || bad=1; [ "$rc_set" = 2 ] || bad=1; cmp -s "$d/outside.json" "$d/before.json" || bad=1
case "$out_set" in *symlink*) ;; *) bad=1 ;; esac
check "tasks-state: symlinked tasks.json refused" 0 "$bad" "$out" "symlink"

d="$tsd/s2/demo"; mkdir -p "$d"; check_tasks_plan "$d/plan.md" T1 T2 T3:T2
python3 "$TS" init "$d/plan.md" >/dev/null 2>&1
check_tasks_edit "$d/tasks.json" 1 "rows[0]['status']='done'; rows[1]['status']='failed'; rows[1]['evidence']='stopped'"
out=$(python3 "$TS" status "$d/plan.md" 2>&1); rc=$?
bad=0; [ "$rc" = 0 ] || bad=1
[ "$out" = "[demo] 1/3 done · in_progress: — · failed: T2 · next: —" ] || bad=1
check "tasks-state: status line lists failed rows" 0 "$bad" "$out" "failed: T2"

# ── tasks_state.py set: transitions, deps, evidence, head, lock (tasks.json row state, T3) ──
check_row_field() {  # check_row_field <tasks.json> <ID> <field> — prints one stored field of that row
    python3 - "$@" <<'PY'
import json, sys
doc = json.load(open(sys.argv[1], encoding="utf-8"))
print(next(r[sys.argv[3]] for r in doc["rows"] if r["id"] == sys.argv[2]))
PY
}

check_sum_matches() {  # check_sum_matches <tasks.json> — true when the embedded sum is the canonical hash of its rows and no .sum file exists
    python3 - "$1" <<'PY'
import hashlib, json, os, sys
p = sys.argv[1]
doc = json.load(open(p, encoding="utf-8"))
want = hashlib.sha256(json.dumps(doc["rows"], sort_keys=True, separators=(",", ":")).encode("utf-8")).hexdigest()
sys.exit(0 if doc.get("sum") == want and not os.path.lexists(p + ".sum") else 1)
PY
}

d="$tsd/set-deps"; mkdir -p "$d"; check_tasks_plan "$d/plan.md" T1 T2 T3:T1
python3 "$TS" init "$d/plan.md" >/dev/null 2>&1
out=$(python3 "$TS" set "$d/plan.md" T3 in_progress 2>&1); rc=$?
bad=0; [ "$rc" = 1 ] || bad=1
case "$out" in *"T3 depends on T1 (todo)"*) ;; *) bad=1 ;; esac
check "tasks-state: in_progress refused while a dependency is not done" 0 "$bad" "$out" "T3 depends on T1"

d="$tsd/set-pass"; mkdir -p "$d"; check_tasks_plan "$d/plan.md" T1
python3 "$TS" init "$d/plan.md" >/dev/null 2>&1
python3 "$TS" set "$d/plan.md" T1 in_progress >/dev/null 2>&1
out=$(python3 "$TS" set "$d/plan.md" T1 done --evidence "looks fine" 2>&1); rc=$?
bad=0; [ "$rc" = 1 ] || bad=1; [ "$(check_row_field "$d/tasks.json" T1 status)" = in_progress ] || bad=1
check "tasks-state: done refused without M: PASS evidence" 0 "$bad" "$out" "M: PASS"

d="$tsd/set-illegal"; mkdir -p "$d"; check_tasks_plan "$d/plan.md" T1
python3 "$TS" init "$d/plan.md" >/dev/null 2>&1
out=$(python3 "$TS" set "$d/plan.md" T1 done --evidence "M: PASS" 2>&1); rc=$?
bad=0; [ "$rc" = 1 ] || bad=1; [ "$(check_row_field "$d/tasks.json" T1 status)" = todo ] || bad=1
check "tasks-state: illegal transition todo to done refused" 0 "$bad" "$out" "illegal transition todo → done"

r="$tsd/set-head"; d="$r/demo"; mkdir -p "$d"; git -C "$r" init -q
git -C "$r" -c user.email=t@t -c user.name=t commit -q --allow-empty -m base
check_tasks_plan "$d/plan.md" T1
python3 "$TS" init "$d/plan.md" >/dev/null 2>&1
python3 "$TS" set "$d/plan.md" T1 in_progress >/dev/null 2>&1
out=$(python3 "$TS" set "$d/plan.md" T1 done --evidence "M: PASS" 2>&1); rc=$?
want=$(git -C "$r" rev-parse --short HEAD)
bad=0; [ "$rc" = 0 ] || bad=1; [ -n "$want" ] || bad=1
[ "$(check_row_field "$d/tasks.json" T1 head)" = "$want" ] || bad=1
[ "$(check_row_field "$d/tasks.json" T1 evidence)" = "M: PASS" ] || bad=1
case "$(check_row_field "$d/tasks.json" T1 updated)" in ????-??-??T??:??:??Z) ;; *) bad=1 ;; esac
check "tasks-state: done records HEAD sha and evidence" 0 "$bad"

d="$tsd/set-regress"; mkdir -p "$d"; check_tasks_plan "$d/plan.md" T1
python3 "$TS" init "$d/plan.md" >/dev/null 2>&1
check_tasks_edit "$d/tasks.json" 1 "rows[0]['status']='done'; rows[0]['evidence']='M: PASS'"
out1=$(python3 "$TS" set "$d/plan.md" T1 todo 2>&1); rc1=$?
out2=$(python3 "$TS" set "$d/plan.md" T1 todo --evidence "MISSING ROW x" 2>&1); rc2=$?
bad=0; [ "$rc1" = 1 ] || bad=1; [ "$rc2" = 0 ] || bad=1; [ "$(check_row_field "$d/tasks.json" T1 status)" = todo ] || bad=1
check "tasks-state: done to todo regression needs evidence" 0 "$bad" "$out1" "evidence"

d="$tsd/set-long"; mkdir -p "$d"; check_tasks_plan "$d/plan.md" T1
python3 "$TS" init "$d/plan.md" >/dev/null 2>&1
python3 "$TS" set "$d/plan.md" T1 in_progress >/dev/null 2>&1; cp "$d/tasks.json" "$d/before.json"
long=$(python3 -c 'print("M: PASS" + "x" * 294, end="")')
out=$(python3 "$TS" set "$d/plan.md" T1 done --evidence "$long" 2>&1); rc=$?
bad=0; [ "${#long}" = 301 ] || bad=1; [ "$rc" = 2 ] || bad=1; cmp -s "$d/tasks.json" "$d/before.json" || bad=1
check "tasks-state: evidence over 300 chars refused" 0 "$bad" "$out" "300"

d="$tsd/set-ctrl"; mkdir -p "$d"; check_tasks_plan "$d/plan.md" T1
python3 "$TS" init "$d/plan.md" >/dev/null 2>&1
python3 "$TS" set "$d/plan.md" T1 in_progress >/dev/null 2>&1
ev=$(printf 'M: PASS\033[31m\nX')
out=$(python3 "$TS" set "$d/plan.md" T1 done --evidence "$ev" 2>&1); rc=$?
bad=0; [ "$rc" = 0 ] || bad=1; [ "$(check_row_field "$d/tasks.json" T1 evidence)" = "M: PASS[31mX" ] || bad=1
check "tasks-state: control characters stripped from evidence" 0 "$bad" "$out"

d="$tsd/set-locked"; mkdir -p "$d"; check_tasks_plan "$d/plan.md" T1
python3 "$TS" init "$d/plan.md" >/dev/null 2>&1; cp "$d/tasks.json" "$d/before.json"
python3 -c '
import fcntl, sys, time
f = open(sys.argv[1], "a+")
fcntl.flock(f, fcntl.LOCK_EX)
print("held", flush=True)
time.sleep(30)
' "$d/tasks.json.lock" > "$d/holder.out" 2>&1 &
holder=$!
for _ in $(seq 1 100); do grep -q held "$d/holder.out" 2>/dev/null && break; sleep 0.1; done
out=$(DEVKIT_TASKS_LOCK_TIMEOUT=0.2 python3 "$TS" set "$d/plan.md" T1 in_progress 2>&1); rc=$?
kill "$holder" 2>/dev/null; wait "$holder" 2>/dev/null
bad=0; [ "$rc" = 2 ] || bad=1; cmp -s "$d/tasks.json" "$d/before.json" || bad=1
check "tasks-state: set refuses while another writer holds the lock" 0 "$bad" "$out" "TASKS: locked"

d="$tsd/set-sum"; mkdir -p "$d"; check_tasks_plan "$d/plan.md" T1 T2
python3 "$TS" init "$d/plan.md" >/dev/null 2>&1
bad=0; check_sum_matches "$d/tasks.json" || bad=1
python3 "$TS" set "$d/plan.md" T1 in_progress >/dev/null 2>&1 || bad=1
check_sum_matches "$d/tasks.json" || bad=1
python3 "$TS" verify "$d/plan.md" >/dev/null 2>&1 || bad=1
check "tasks-state: init and set write a matching embedded sum" 0 "$bad"

d="$tsd/one-file"; mkdir -p "$d"; check_tasks_plan "$d/plan.md" T1
bad=0
python3 "$TS" init "$d/plan.md" >/dev/null 2>&1 || bad=1
python3 "$TS" set "$d/plan.md" T1 in_progress >/dev/null 2>&1 || bad=1
python3 "$TS" set "$d/plan.md" T1 done --evidence "M: PASS" >/dev/null 2>&1 || bad=1
python3 - "$d/tasks.json" <<'PY' || bad=1
import json, os, sys
doc = json.load(open(sys.argv[1], encoding="utf-8"))
assert sorted(doc) == ["plan", "rows", "schema", "slug", "sum"], sorted(doc)
assert not os.path.lexists(sys.argv[1] + ".sum")
PY
check "tasks-state: rows and sum live in one atomic file" 0 "$bad"

d="$tsd/status-forged"; mkdir -p "$d"; check_tasks_plan "$d/plan.md" T1 T2
python3 "$TS" init "$d/plan.md" >/dev/null 2>&1
check_tasks_edit "$d/tasks.json" 0 "rows[0]['status']='done'"
out=$(python3 "$TS" status "$d/plan.md" 2>&1); rc=$?
check "tasks-state: status refuses a forged file" 1 "$rc" "$out" "tasks.json changed outside tasks_state.py"

d="$tsd/set-unicode"; mkdir -p "$d"; check_tasks_plan "$d/plan.md" T1
python3 "$TS" init "$d/plan.md" >/dev/null 2>&1
python3 "$TS" set "$d/plan.md" T1 in_progress >/dev/null 2>&1
ev=$(printf 'M: PASS\xe2\x80\xa8X\xe2\x80\xaeY\xe2\x81\xa6Z')
out=$(python3 "$TS" set "$d/plan.md" T1 done --evidence "$ev" 2>&1); rc=$?
bad=0; [ "$rc" = 0 ] || bad=1; [ "$(check_row_field "$d/tasks.json" T1 evidence)" = "M: PASSXYZ" ] || bad=1
check "tasks-state: unicode separators and bidi controls stripped from evidence" 0 "$bad" "$out"

d="$tsd/set-restore"; mkdir -p "$d"; check_tasks_plan "$d/plan.md" T1
python3 "$TS" init "$d/plan.md" >/dev/null 2>&1
python3 "$TS" set "$d/plan.md" T1 in_progress >/dev/null 2>&1
out1=$(python3 "$TS" set "$d/plan.md" T1 failed 2>&1); rc1=$?
out2=$(python3 "$TS" set "$d/plan.md" T1 failed --evidence "stopped" 2>&1); rc2=$?
out3=$(python3 "$TS" set "$d/plan.md" T1 in_progress 2>&1); rc3=$?
out4=$(python3 "$TS" set "$d/plan.md" T1 todo 2>&1); rc4=$?
out5=$(python3 "$TS" set "$d/plan.md" T1 todo --evidence "MISSING ROW x" 2>&1); rc5=$?
bad=0; [ "$rc1" = 1 ] || bad=1; [ "$rc2" = 0 ] || bad=1; [ "$rc3" = 0 ] || bad=1
[ "$rc4" = 1 ] || bad=1; [ "$rc5" = 0 ] || bad=1; [ "$(check_row_field "$d/tasks.json" T1 status)" = todo ] || bad=1
check "tasks-state: failed and restore transitions follow the table" 0 "$bad" "$out1" "evidence"

