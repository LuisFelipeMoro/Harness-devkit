# shellcheck shell=bash
# ── bench ───────────────────────────────────────────────────────────────────
# bench/run.py is loaded from its file and driven with an injected fake runner,
# so the real `claude` is never called. Results go to a temp directory.
br_py() {  # br_py <root> — snippet on stdin; run.py is loaded by file path
    PYTHONDONTWRITEBYTECODE=1 python3 -c 'import sys; exec(sys.stdin.read())' "$1" 2>&1
}

out=$(br_py "$ROOT" <<'PY'
import importlib.util, io, os, re, sys, tempfile
root = sys.argv[1]
spec = importlib.util.spec_from_file_location("bench_run", os.path.join(root, "bench", "run.py"))
mod = importlib.util.module_from_spec(spec); spec.loader.exec_module(mod)
calls = []
def fake(argv, cwd):
    calls.append(argv)
    return 0, "", ""
buf, err = io.StringIO(), io.StringIO()
with tempfile.TemporaryDirectory() as tmp:
    out = os.path.join(tmp, "results")
    rc = mod.main(["--arms", "B-haiku", "--reps", "1", "--fixtures", "go-gap", "--out", out],
                  runner=fake, stdout=buf, stderr=err)
    runs = re.search(r"runs=(\d+)", buf.getvalue())
    usd = re.search(r"estimated cost: USD ([0-9.]+)", buf.getvalue())
    print(f"exit={rc} runs={runs.group(1) if runs else 'none'} cost={usd.group(1) if usd else 'none'} "
          f"calls={len(calls)} written={os.path.exists(out)}")
PY
); rc=$?
check "bench: refuses without yes" 0 "$rc" "$out" "exit=2 runs=1 cost=0.28 calls=0 written=False"

out=$(br_py "$ROOT" <<'PY'
import importlib.util, io, json, os, sys, tempfile
root = sys.argv[1]
spec = importlib.util.spec_from_file_location("bench_run", os.path.join(root, "bench", "run.py"))
mod = importlib.util.module_from_spec(spec); spec.loader.exec_module(mod)
PAYLOAD = {"type": "result", "subtype": "success", "is_error": False, "total_cost_usd": 0.1,
           "num_turns": 1, "session_id": "s",
           "usage": {"input_tokens": 1, "output_tokens": 1, "cache_read_input_tokens": 0,
                     "cache_creation_input_tokens": 0}}
def fake(argv, cwd):
    # Rep 2 of go-gap fails its code stage; rep 1 writes a file so the stage changed something.
    stage = argv[2].split(" ", 1)[0]
    if stage == "/code":
        if "/go-gap-r2/" in cwd:
            return 1, "", "simulated failure"
        open(os.path.join(cwd, "marker.txt"), "w").write("code stage output\n")
        text = "CODER DONE"
    elif stage == "/validate-code":
        text = "VERDICT_LINE: READY 8.80"
    else:
        text = "REVIEW_SCORE: 9.0 pass"
    return 0, json.dumps({**PAYLOAD, "result": text}), ""
buf, err = io.StringIO(), io.StringIO()
with tempfile.TemporaryDirectory() as tmp:
    out = os.path.join(tmp, "results")
    rc = mod.main(["--arms", "B-haiku", "--reps", "2", "--yes", "--fixtures", "go-gap", "--out", out],
                  runner=fake, stdout=buf, stderr=err)
    if rc != 0:
        print(f"rc={rc} {err.getvalue().strip()}")
    else:
        with open(os.path.join(out, "B-haiku.summary.json"), encoding="utf-8") as fh:
            agg = json.load(fh)["aggregates"]
        sc = agg["score"]
        print(f"pass_rate={agg['pass_rate']:.2f} score={sc['median']:.2f}/{sc['min']:.2f}/{sc['max']:.2f} "
              f"flipped={json.dumps(agg['flipped'])}")
PY
); rc=$?
check "bench: aggregates and flips" 0 "$rc" "$out" 'pass_rate=0.50 score=8.80/8.80/8.80 flipped=["go-gap"]'

out=$(br_py "$ROOT" <<'PY'
import json, os, re, sys
root = sys.argv[1]
fx = os.path.join(root, "bench", "fixtures")
dirs = sorted(d for d in os.listdir(fx) if os.path.isdir(os.path.join(fx, d)))
bad = [] if len(dirs) == 6 else [f"count={len(dirs)}"]
for d in dirs:
    p = os.path.join(fx, d)
    if not os.path.isdir(os.path.join(p, "seed")):
        bad.append(f"{d}: no seed/")
    with open(os.path.join(p, "plan.md"), encoding="utf-8") as fh:
        if not re.search(r"^Status: approved\b", fh.read(), re.M):
            bad.append(f"{d}: plan.md not approved")
    try:
        with open(os.path.join(p, "expected.json"), encoding="utf-8") as fh:
            exp = json.load(fh)
    except (OSError, ValueError):
        bad.append(f"{d}: expected.json unreadable")
        continue
    if not isinstance(exp, dict) or set(exp) != {"gates_green", "plan_gap", "depth"}:
        bad.append(f"{d}: expected.json fields")
    elif (not isinstance(exp["gates_green"], bool) or not isinstance(exp["plan_gap"], bool)
          or exp["depth"] not in ("cosmetic", "light", "standard", "full")):
        bad.append(f"{d}: expected.json values")
print("fixtures=6 ok" if not bad else "bad: " + "; ".join(bad))
PY
); rc=$?
check "bench: fixtures complete" 0 "$rc" "$out" "fixtures=6 ok"

# Real node and git, real temp-dir seeds: the TS gate must run node's test runner
# for a passing and a failing suite, the doc gate must read the diff against main,
# and a non-markdown change or a missing node must stay UNMEASURED (None).
out=$(br_py "$ROOT" <<'PY'
import importlib.util, os, pathlib, subprocess, sys, tempfile
root = sys.argv[1]
spec = importlib.util.spec_from_file_location("bench_run", os.path.join(root, "bench", "run.py"))
mod = importlib.util.module_from_spec(spec); spec.loader.exec_module(mod)
PASS_T = 'import { it } from "node:test";\nimport assert from "node:assert/strict";\n\nit("adds", () => { assert.equal(1 + 1, 2); });\n'
FAIL_T = PASS_T.replace("assert.equal(1 + 1, 2)", "assert.equal(1 + 1, 3)")
def write(path, text):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8") as fh:
        fh.write(text)
def git(repo, *args):
    subprocess.run(["git", "-c", "user.email=t@t", "-c", "user.name=t", "-c", "commit.gpgsign=false", *args],
                   cwd=repo, check=True, capture_output=True, stdin=subprocess.DEVNULL)
def ts_seed(base, test_text):
    write(os.path.join(base, "package.json"), '{"name": "seed", "private": true, "type": "module"}\n')
    write(os.path.join(base, "src", "x.test.ts"), test_text)
    return pathlib.Path(base)
def repo_on_branch(base, files):
    os.makedirs(base, exist_ok=True)
    git(base, "init", "-q", "-b", "main")
    write(os.path.join(base, "README.md"), "seed\n")
    git(base, "add", "-A"); git(base, "commit", "-q", "-m", "seed")
    git(base, "checkout", "-q", "-b", "feat/x")
    for name, text in files.items():
        write(os.path.join(base, name), text)
    git(base, "add", "-A"); git(base, "commit", "-q", "-m", "change")
    return pathlib.Path(base)
with tempfile.TemporaryDirectory() as tmp:
    ts_ok = mod.gate_green(ts_seed(os.path.join(tmp, "ts-ok"), PASS_T))
    ts_red = mod.gate_green(ts_seed(os.path.join(tmp, "ts-red"), FAIL_T))
    doc = mod.gate_green(repo_on_branch(os.path.join(tmp, "doc"), {"NOTES.md": "# notes\n"}))
    third = mod.gate_green(repo_on_branch(os.path.join(tmp, "third"), {"x.go": "package x\n"}))
    saved = os.environ["PATH"]
    os.environ["PATH"] = os.path.join(tmp, "no-bin")  # node cannot be found
    try:
        no_node = mod.gate_green(ts_seed(os.path.join(tmp, "ts-nonode"), PASS_T))
    finally:
        os.environ["PATH"] = saved
    print(f"ts={ts_ok} ts_red={ts_red} doc={doc} third={third} no_node={no_node}")
PY
); rc=$?
check "bench: scores ts and doc seeds" 0 "$rc" "$out" "ts=True ts_red=False doc=True third=None no_node=None"

out=$(br_py "$ROOT" <<'PY'
import importlib.util, os, sys
root = sys.argv[1]
spec = importlib.util.spec_from_file_location("bench_run", os.path.join(root, "bench", "run.py"))
mod = importlib.util.module_from_spec(spec); spec.loader.exec_module(mod)
s = "VERDICT_LINE: NOT READY 4.0/10"
print(f"score={mod.verdict_score(s)} verdict={mod.verdict_name(s)}")
PY
); rc=$?
check "bench: verdict score tolerates /10" 0 "$rc" "$out" "score=4.0 verdict=NOT READY"

out=$(br_py "$ROOT" <<'PY'
import importlib.util, io, json, os, sys, tempfile
root = sys.argv[1]
spec = importlib.util.spec_from_file_location("bench_run", os.path.join(root, "bench", "run.py"))
mod = importlib.util.module_from_spec(spec); spec.loader.exec_module(mod)
PAYLOAD = {"type": "result", "subtype": "success", "is_error": False, "total_cost_usd": 0.1,
           "num_turns": 1, "session_id": "s",
           "usage": {"input_tokens": 1, "output_tokens": 1, "cache_read_input_tokens": 0,
                     "cache_creation_input_tokens": 0}}
BIG = "".join(str(i % 10) for i in range(2000))
TEXTS = {"code": BIG, "validate": BIG[:1960] + "\nVERDICT_LINE: PRODUCTION READY 8.80",
         "review": BIG[:1500] + "\nREVIEW_SCORE: 9.0 pass"}
def fake(argv, cwd):
    stage = argv[2].split(" ", 1)[0]
    if stage == "/code":
        open(os.path.join(cwd, "marker.txt"), "w").write("code stage output\n")
        text = TEXTS["code"]
    elif stage == "/validate-code":
        text = TEXTS["validate"]
    else:
        text = TEXTS["review"]
    return 0, json.dumps({**PAYLOAD, "result": text}), ""
buf, err = io.StringIO(), io.StringIO()
with tempfile.TemporaryDirectory() as tmp:
    out = os.path.join(tmp, "results")
    rc = mod.main(["--arms", "B-haiku", "--reps", "1", "--yes", "--fixtures", "go-gap", "--out", out],
                  runner=fake, stdout=buf, stderr=err)
    if rc != 0:
        print(f"rc={rc} {err.getvalue().strip()}")
    else:
        with open(os.path.join(out, "B-haiku.summary.json"), encoding="utf-8") as fh:
            run = json.load(fh)["runs"][0]
        tails_ok = all(st.get("result_tail") == TEXTS[st["stage"]][-500:] for st in run["stages"])
        longest = max(len(st.get("result_tail", "")) for st in run["stages"])
        print(f"verdict={run.get('verdict')} tails={'ok' if tails_ok else 'bad'} max={longest}")
PY
); rc=$?
check "bench: run records verdict and result tail" 0 "$rc" "$out" "verdict=PRODUCTION READY tails=ok max=500"

out=$(br_py "$ROOT" <<'PY'
import importlib.util, io, json, os, subprocess, sys, tempfile
root = sys.argv[1]
spec = importlib.util.spec_from_file_location("bench_run", os.path.join(root, "bench", "run.py"))
mod = importlib.util.module_from_spec(spec); spec.loader.exec_module(mod)
def timed_out(argv, cwd):
    raise subprocess.TimeoutExpired(argv, 1)
buf, err = io.StringIO(), io.StringIO()
with tempfile.TemporaryDirectory() as tmp:
    out = os.path.join(tmp, "results")
    mod.main(["--arms", "B-haiku", "--reps", "1", "--yes", "--fixtures", "go-gap", "--out", out],
             runner=timed_out, stdout=buf, stderr=err)
    with open(os.path.join(out, "B-haiku.summary.json"), encoding="utf-8") as fh:
        st = json.load(fh)["runs"][0]["stages"][0]
    print(f"reason_ok={st.get('reason', '').startswith('timeout after')} subtype={st.get('subtype')!r}")
PY
); rc=$?
check "bench: stage record carries reason" 0 "$rc" "$out" "reason_ok=True subtype=''"

# ── bench: selftest, isolated check runner, malformed task, added lines (T4, AC4, AC9, SEC-1) ──
BENCH="$ROOT/plugins/coding-pipeline/scripts/bench.py"
SCRIPTS_DIR="$ROOT/plugins/coding-pipeline/scripts"
bd="$W/bench"; mkdir -p "$bd"

out=$(python3 -I "$BENCH" --selftest 2>&1); rc=$?
check "bench: selftest passes good and fails bad" 0 "$rc" "$out" "BENCH: SELFTEST OK — 6 tasks"

mk_bench_task() {  # mk_bench_task <plugin-root> <id> <check-body> — one-file seed/good/bad fixture
    local root="$1" id="$2" body="$3" d
    d="$root/bench/tasks/$id"
    mkdir -p "$d/seed" "$d/good" "$d/bad" "$root/scripts"
    cp "$BENCH" "$root/scripts/bench.py"; cp "$SCRIPTS_DIR/headless.py" "$root/scripts/headless.py"
    printf '{"id": "%s", "prompt": "fixture"}\n' "$id" > "$d/task.json"
    printf 'x = 1\n' > "$d/seed/app.py"
    printf 'x = 2\n' > "$d/good/app.py"
    printf 'x = 3\n' > "$d/bad/app.py"
    printf '%s\n' "$body" > "$d/check.py"
}

r="$bd/cannot"; mk_bench_task "$r" always-pass 'import sys; sys.exit(0)'
out=$(python3 -I "$r/scripts/bench.py" --selftest 2>&1); rc=$?
check "bench: selftest names a check that cannot fail" 1 "$rc" "$out" "always-pass"

r="$bd/malformed"; mkdir -p "$r/scripts" "$r/bench/tasks/broken"; cp "$BENCH" "$r/scripts/bench.py"; cp "$SCRIPTS_DIR/headless.py" "$r/scripts/headless.py"
printf '{' > "$r/bench/tasks/broken/task.json"
mk_bench_task "$r" healthy 'import sys; sys.exit(0 if "x = 2" in open("app.py").read() else 1)'
out=$(python3 -I "$r/scripts/bench.py" --selftest 2>&1); rc=$?
check "bench: malformed task is unmeasured" 2 "$rc" "$out" "BENCH: UNMEASURED — task"

r="$bd/isolated"; mk_bench_task "$r" sleeper 'import time; time.sleep(120)'
cat > "$bd/iso.py" <<'PY'
import sys, time
sys.path.insert(0, sys.argv[1])
import bench
root = sys.argv[2]
task = bench.Task(id="sleeper", prompt="fixture", root=root)
t0 = time.monotonic()
passed = bench.run_check(task, root + "/seed")
elapsed = time.monotonic() - t0
print(f"passed={passed} elapsed={elapsed:.0f}")
sys.exit(0 if passed is False and elapsed < 90 else 1)
PY
out=$(python3 -I "$bd/iso.py" "$r/scripts" "$r/bench/tasks/sleeper" 2>&1); rc=$?
check "bench: check runs isolated with timeout" 0 "$rc" "$out" "passed=False"

r="$bd/minenv"; mk_bench_task "$r" minenv 'x'
realhome="$bd/realhome"; mkdir -p "$realhome"
cat > "$r/bench/tasks/minenv/check.py" <<PY
import os, sys
ok = "ANTHROPIC_API_KEY" not in os.environ and "CLAUDE_CONFIG_DIR" not in os.environ
ok = ok and os.environ.get("HOME") != "$realhome"
sys.exit(0 if ok else 1)
PY
cat > "$bd/minenv.py" <<'PY'
import sys
sys.path.insert(0, sys.argv[1])
import bench
task = bench.Task(id="minenv", prompt="fixture", root=sys.argv[2])
passed = bench.run_check(task, sys.argv[2] + "/seed")
print(f"passed={passed}")
sys.exit(0 if passed is True else 1)
PY
out=$(env ANTHROPIC_API_KEY=sk-test CLAUDE_CONFIG_DIR="$bd/cfg" HOME="$realhome" python3 -I "$bd/minenv.py" "$r/scripts" "$r/bench/tasks/minenv" 2>&1); rc=$?
check "bench: check gets a minimal env" 0 "$rc" "$out" "passed=True"

r="$bd/pgroup"; mk_bench_task "$r" pgroup 'x'
cat > "$r/bench/tasks/pgroup/check.py" <<PY
import subprocess, time
grand = subprocess.Popen(["sleep", "120"])
with open("$bd/grand.pid", "w", encoding="utf-8") as fh:
    fh.write(str(grand.pid))
import time
time.sleep(120)
PY
cat > "$bd/pgroup.py" <<'PY'
import os, signal, sys, time
sys.path.insert(0, sys.argv[1])
import bench
task = bench.Task(id="pgroup", prompt="fixture", root=sys.argv[2])
t0 = time.monotonic()
passed = bench.run_check(task, sys.argv[2] + "/seed", timeout_s=5)  # wide margin: startup must not flake on a loaded machine
elapsed = time.monotonic() - t0
with open(sys.argv[3], encoding="utf-8") as fh:
    pid = int(fh.read())
alive = True
deadline = time.monotonic() + 5  # reaping of an orphan by init is asynchronous
while time.monotonic() < deadline:
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        alive = False
        break
    time.sleep(0.1)
try:
    os.kill(pid, signal.SIGKILL)  # leaves no fixture process behind when the break is in place
except ProcessLookupError:
    pass
print(f"passed={passed} elapsed={elapsed:.0f} alive={alive}")
sys.exit(0 if passed is False and not alive and elapsed < 30 else 1)
PY
rm -f "$bd/grand.pid"
out=$(python3 -I "$bd/pgroup.py" "$r/scripts" "$r/bench/tasks/pgroup" "$bd/grand.pid" 2>&1); rc=$?
check "bench: timeout kills the check's process group" 0 "$rc" "$out" "alive=False"

r="$bd/planted"; mk_bench_task "$r" planted 'import sys; sys.exit(0)'
pw="$bd/planted-ws"; rm -rf "$pw"; cp -R "$r/bench/tasks/planted/seed" "$pw"
head -c 1048576 /dev/zero | tr '\0' 'x' > "$bd/planted-target.txt"
ln -s "$bd/planted-target.txt" "$pw/big.txt"; mkfifo "$pw/pipe.py"
# Each bench call runs in its own interpreter under a hard timeout, so a stall is a FAIL result, never a hung suite.
# The link targets a bounded 1 MB file: the unbounded case is the FIFO, which a break that reads it blocks on.
cat > "$bd/planted.py" <<'PY'
import subprocess, sys
RUN = ("import sys; sys.path.insert(0, sys.argv[1]); import bench\n"
       "task = bench.Task(id='planted', prompt='fixture', root=sys.argv[2])\n"
       "print('passed=%s' % bench.run_check(task, sys.argv[3]))")
ADDED = ("import sys; sys.path.insert(0, sys.argv[1]); import bench\n"
         "print('added=%d' % bench.added_source_lines(sys.argv[2], sys.argv[3]))")

def child(code, args):
    try:
        p = subprocess.run([sys.executable, "-I", "-c", code, *args],
                           capture_output=True, text=True, timeout=10)
    except subprocess.TimeoutExpired:
        return "stalled"
    return p.stdout.strip() if p.returncode == 0 else "error(rc=%d)" % p.returncode

scripts, task_root, workspace, seed = sys.argv[1:5]
run = child(RUN, [scripts, task_root, workspace])
added = child(ADDED, [scripts, seed, workspace])
print(f"{run} {added}")
sys.exit(0 if run == "passed=True" and added == "added=0" else 1)
PY
out=$(python3 -I "$bd/planted.py" "$r/scripts" "$r/bench/tasks/planted" "$pw" "$r/bench/tasks/planted/seed" 2>&1); rc=$?
check "bench: planted symlink or FIFO does not stall" 0 "$rc" "$out" "passed=True"

r="$bd/mutate"; mk_bench_task "$r" mutate 'x'
cat > "$r/bench/tasks/mutate/check.py" <<'PY'
import os, sys
for d in (os.getcwd(), sys.argv[1]):
    with open(os.path.join(d, "marker.txt"), "w", encoding="utf-8") as fh:
        fh.write("written\n")
try:
    import planted  # noqa: F401
except ImportError:
    sys.exit(0)
sys.exit(3)
PY
printf 'MARK = 1\n' > "$r/bench/tasks/mutate/planted.py"
mut="$bd/mutate-ws"; rm -rf "$mut"; cp -R "$r/bench/tasks/mutate/seed" "$mut"
cat > "$bd/mutate.py" <<'PY'
import hashlib, os, sys
sys.path.insert(0, sys.argv[1])
import bench

def snapshot(path):
    entries = []
    for dirpath, dirnames, filenames in os.walk(path):
        for name in dirnames + filenames:
            full = os.path.join(dirpath, name)
            rel = os.path.relpath(full, path)
            if os.path.isfile(full) and not os.path.islink(full):
                with open(full, "rb") as fh:
                    entries.append((rel, hashlib.sha256(fh.read()).hexdigest()))
            else:
                entries.append((rel, "dir-or-link"))
    return sorted(entries)

task = bench.Task(id="mutate", prompt="fixture", root=sys.argv[2])
before = snapshot(sys.argv[3])
passed = bench.run_check(task, sys.argv[3])
intact = snapshot(sys.argv[3]) == before
print(f"passed={passed} intact={intact}")
sys.exit(0 if passed is True and intact else 1)
PY
out=$(python3 -I "$bd/mutate.py" "$r/scripts" "$r/bench/tasks/mutate" "$mut" 2>&1); rc=$?
check "bench: check cannot mutate the workspace or load planted modules" 0 "$rc" "$out" "passed=True intact=True"

a="$bd/added"; mkdir -p "$a/seed"
printf 'x = 1\n' > "$a/seed/app.py"
printf 'def test_a():\n    pass\n' > "$a/seed/test_app.py"
cp -R "$a/seed" "$a/ws"
printf 'a = 1\nb = 2\nc = 3\n' >> "$a/ws/app.py"
printf 't1 = 1\nt2 = 2\nt3 = 3\nt4 = 4\nt5 = 5\nt6 = 6\nt7 = 7\nt8 = 8\nt9 = 9\nt10 = 10\n' >> "$a/ws/test_app.py"
cat > "$bd/added.py" <<'PY'
import sys
sys.path.insert(0, sys.argv[1])
import bench
n = bench.added_source_lines(sys.argv[2], sys.argv[3])
print(f"added={n}")
sys.exit(0 if n == 3 else 1)
PY
out=$(python3 -I "$bd/added.py" "$SCRIPTS_DIR" "$a/seed" "$a/ws" 2>&1); rc=$?
check "bench: added lines skip tests" 0 "$rc" "$out" "added=3"

# ── bench: pure statistics and summary (T5, AC8, SEC-2) ─────────────────────
cat > "$bd/stats.py" <<'PY'
import dataclasses
import json
import os
import sys
import tempfile

sys.path.insert(0, sys.argv[1])
import bench  # noqa: E402

mode = sys.argv[2]


def row(task, arm, cost, status="ok", passed=True, added=0, output_tokens=1, turns=1, wall_s=1):
    return bench.Row(task=task, arm=arm, run=0, status=status, passed=passed, cost_usd=cost,
                     output_tokens=output_tokens, turns=turns, wall_s=wall_s, added_lines=added)


if mode == "rows":
    names = [f.name for f in dataclasses.fields(bench.Row)]
    want = ["task", "arm", "run", "status", "passed", "cost_usd",
            "output_tokens", "turns", "wall_s", "added_lines"]
    text = bench.summarize([row("t0", "none", 1.0), row("t0", "devkit", 0.5)])
    fields_ok = names == want
    canary_ok = "SECRET-CANARY" not in text

    # End to end: a live run whose model output carries the canary must write none of it.
    def canary_runner(argv, cwd):
        with open(os.path.join(cwd, bench.LOADED_LOG), "a", encoding="utf-8") as fh:
            if os.path.isfile(os.path.join(cwd, "CLAUDE.md")):
                fh.write(os.path.join(cwd, "CLAUDE.md") + "\n")
        payload = {"result": "SECRET-CANARY", "total_cost_usd": 0.1,
                   "usage": {"output_tokens": 3}, "num_turns": 1, "subtype": "success"}
        return 0, json.dumps(payload), ""

    out = tempfile.mkdtemp()
    code = bench.execute(tasks=bench.load_tasks(bench.TASKS_ROOT)[:1],
                         arms=bench.build_arms(["none", "devkit"], None),
                         runs=1, session_usd=0.5, max_total_usd=100.0, model="sonnet", out_dir=out,
                         runner=canary_runner)
    def read_out(name):
        stamps = [d for d in os.listdir(out) if os.path.isdir(os.path.join(out, d))]
        path = os.path.join(out, stamps[0], name) if len(stamps) == 1 else ""
        return open(path, encoding="utf-8").read() if os.path.isfile(path) else ""
    rows_text, summary_text = read_out("rows.jsonl"), read_out("summary.md")
    # Every written row must carry exactly the Row fields, in order: the keys actually
    # serialized, not the dataclass declaration.
    row_lines = [ln for ln in rows_text.splitlines() if ln.strip()]
    keys_ok = bool(row_lines) and all(list(json.loads(ln)) == want for ln in row_lines)
    e2e_ok = (code == 0 and rows_text.count("\n") == 2 and keys_ok
              and "SECRET-CANARY" not in rows_text and "SECRET-CANARY" not in summary_text)
    print(f"fields_ok={fields_ok} canary_absent={canary_ok} e2e_canary_absent={e2e_ok}")
    sys.exit(0 if fields_ok and canary_ok and e2e_ok else 1)

if mode == "summary":
    rows = []
    for i in range(5):
        rows.append(row(f"t{i}", "none", 1.0))
        rows.append(row(f"t{i}", "devkit", 2.0 if i == 4 else 0.5))
    text = bench.summarize(rows)
    print(text)
    sys.exit(0 if "×0.66" in text and "better 4 / worse 1, p=0.375" in text else 1)

if mode == "boot":
    ratios = [0.41, 0.55, 0.62, 0.7, 0.83, 0.9, 1.07, 1.3, 1.58, 2.1, 0.47, 0.96]
    a = bench.geomean_ratio_ci(ratios)
    b = bench.geomean_ratio_ci(ratios)
    ok = a == b and a[1] <= a[0] <= a[2]
    print(f"same={a == b} lo={a[1]:.3f} point={a[0]:.3f} hi={a[2]:.3f}")
    sys.exit(0 if ok else 1)

if mode == "nonok":
    # Each arm has two ok runs and one error run at cost 0: ratios use the ok runs only.
    rows = [row("t0", "none", 1.0), row("t0", "none", 3.0),
            row("t0", "none", 0.0, status="error", passed=False),
            row("t0", "devkit", 0.5), row("t0", "devkit", 0.5),
            row("t0", "devkit", 0.0, status="error", passed=False)]
    text = bench.summarize(rows)
    ok = "cost ×0.25" in text and "excluded 2 non-ok sessions" in text
    print(f"nonok_ok={ok}")
    sys.exit(0 if ok else 1)

if mode == "dropped":
    rows = [row("t0", "none", 1.0), row("t0", "devkit", 0.5),
            row("t1", "none", 1.0), row("t1", "devkit", 0.5),
            row("t3", "none", 1.0), row("t3", "devkit", 0.0, status="error", passed=False)]
    text = bench.summarize(rows)
    cost = next((ln for ln in text.splitlines() if ln.startswith("- cost ")), "")
    ok = "dropped: t3" in text and "cost ×0.50" in text and cost.endswith("· 0 skipped")
    print(f"dropped_ok={ok}")
    sys.exit(0 if ok else 1)

if mode == "zerobase":
    rows = [row("t0", "none", 1.0, added=0), row("t0", "devkit", 0.5, added=3),
            row("t1", "none", 1.0, added=2), row("t1", "devkit", 0.5, added=4)]
    text = bench.summarize(rows)
    added = next((ln for ln in text.splitlines() if ln.startswith("- added lines ")), "")
    ok = "cost ×0.50" in text and "added lines ×2.00" in text and added.endswith("· 1 skipped")
    print(f"zerobase_ok={ok}")
    sys.exit(0 if ok else 1)

if mode == "metrics":
    rows = []
    for i in range(3):
        rows.append(bench.Row(task=f"t{i}", arm="none", run=1, status="ok", passed=True,
                              cost_usd=1.0, output_tokens=10, turns=4, wall_s=20, added_lines=5))
        rows.append(bench.Row(task=f"t{i}", arm="devkit", run=1, status="ok", passed=False,
                              cost_usd=0.5, output_tokens=20, turns=2, wall_s=10, added_lines=10))
    text = bench.summarize(rows)
    want = ["- cost ×0.50", "- output tokens ×2.00", "- turns ×0.50", "- wall time ×0.50",
            "- added lines ×2.00", "- pass rate: 3/3", "- pass rate: 0/3"]
    missing = [w for w in want if w not in text]
    print(f"metrics_ok={not missing} missing={missing}")
    sys.exit(0 if not missing else 1)
PY
out=$(python3 -I "$bd/stats.py" "$SCRIPTS_DIR" rows 2>&1); rc=$?
check "bench: rows hold numbers only" 0 "$rc" "$out" "fields_ok=True canary_absent=True e2e_canary_absent=True"
out=$(python3 -I "$bd/stats.py" "$SCRIPTS_DIR" summary 2>&1); rc=$?
check "bench: summary geomean and sign test" 0 "$rc" "$out" "better 4 / worse 1, p=0.375"
out=$(python3 -I "$bd/stats.py" "$SCRIPTS_DIR" boot 2>&1); rc=$?
check "bench: bootstrap interval is deterministic" 0 "$rc" "$out" "same=True"
out=$(python3 -I "$bd/stats.py" "$SCRIPTS_DIR" nonok 2>&1); rc=$?
check "bench: non-ok sessions excluded from ratios" 0 "$rc" "$out" "nonok_ok=True"
out=$(python3 -I "$bd/stats.py" "$SCRIPTS_DIR" dropped 2>&1); rc=$?
check "bench: task with zero ok runs is dropped and named" 0 "$rc" "$out" "dropped_ok=True"
out=$(python3 -I "$bd/stats.py" "$SCRIPTS_DIR" zerobase 2>&1); rc=$?
check "bench: zero baseline median skips that ratio" 0 "$rc" "$out" "zerobase_ok=True"
out=$(python3 -I "$bd/stats.py" "$SCRIPTS_DIR" metrics 2>&1); rc=$?
check "bench: summary reports every metric and pass rate" 0 "$rc" "$out" "metrics_ok=True"

# ── bench: arms, isolation probe, config-dir, cost guard, live CLI (T6, AC4b–AC7, AC5, SEC-3) ──
cat > "$bd/t6.py" <<'PY'
import json
import os
import sys
import tempfile

sys.path.insert(0, sys.argv[1])
import bench  # noqa: E402

mode = sys.argv[2]


def fake(kind, record=None):
    """A runner that stands in for claude: it writes the probe log as the hooks would."""
    def runner(argv, cwd):
        if record is not None:
            record.append({"argv": argv, "env": os.environ.get("CLAUDE_CONFIG_DIR")})
        if kind == "nolog":
            return 0, "", ""
        has_md = os.path.isfile(os.path.join(cwd, "CLAUDE.md"))
        with open(os.path.join(cwd, bench.LOADED_LOG), "a", encoding="utf-8") as fh:
            if kind == "contaminated" and not has_md:
                fh.write(os.path.expanduser("~/.claude/CLAUDE.md") + "\n")
            elif has_md and kind != "silent-devkit":
                fh.write(os.path.join(cwd, "CLAUDE.md") + "\n")
        payload = {"result": "done", "total_cost_usd": 0.1, "usage": {"output_tokens": 3},
                   "num_turns": 1, "subtype": "success"}
        return 0, json.dumps(payload), ""
    return runner


def run(kind, record=None, config_dir=None):
    return bench.execute(tasks=bench.load_tasks(bench.TASKS_ROOT)[:1],
                         arms=bench.build_arms(["none", "devkit"], None), runs=1, session_usd=0.5,
                         max_total_usd=100.0, model="sonnet", out_dir=tempfile.mkdtemp(),
                         config_dir=config_dir, runner=fake(kind, record))


devkit = bench.build_arms(["devkit"], None)[0]
none = bench.build_arms(["none"], None)[0]

if mode == "argv":
    a = bench.arm_argv(none, "/x/settings.json")
    b = bench.arm_argv(devkit, "/x/settings.json")
    ok = (a[a.index("--setting-sources") + 1] == "project,local" and "--settings" in a
          and "--plugin-dir" not in a and "--plugin-dir" in b and "--settings" in b
          and b[b.index("--setting-sources") + 1] == "project,local")
    sys.exit(0 if ok else 1)

if mode == "workspace":
    tmp = tempfile.mkdtemp()
    ws = os.path.join(tmp, "ws")
    bench.prepare_workspace(devkit, ws)
    with open(os.path.join(ws, "CLAUDE.md"), "rb") as fh, open(bench.PLUGIN_STANDARDS, "rb") as src:
        same = fh.read() == src.read()
    ws2 = os.path.join(tmp, "ws2")
    bench.prepare_workspace(none, ws2)
    sys.exit(0 if same and not os.path.exists(os.path.join(ws2, "CLAUDE.md")) else 1)

if mode == "config":
    record = []
    code = run("clean", record, config_dir="/x/cfg-dir")
    ok = code == 0 and len(record) >= 4 and all(r["env"] == "/x/cfg-dir" for r in record)
    print(f"sessions={len(record)} config_ok={ok}")
    sys.exit(0 if ok else 1)

if mode == "nobash":
    record = []
    code = run("clean", record)
    ok = code == 0 and bool(record)
    for r in record:
        argv = r["argv"]
        i = argv.index("--allowedTools")
        ok = ok and argv[i + 1] == "Read,Edit,Write,Glob,Grep" and "--max-budget-usd" in argv
    print(f"sessions={len(record)} nobash_ok={ok}")
    sys.exit(0 if ok else 1)

if mode == "stamp":
    import datetime as dt
    import re

    class FrozenClock:
        """The same UTC second for every call, so the two runs below collide on purpose."""
        @staticmethod
        def now(tz=None):
            return dt.datetime(2026, 12, 2, 12, 0, 0, tzinfo=dt.timezone.utc)

    bench.datetime = FrozenClock
    out = tempfile.mkdtemp()
    kw = dict(tasks=bench.load_tasks(bench.TASKS_ROOT)[:1], arms=bench.build_arms(["none"], None),
              runs=1, session_usd=0.5, max_total_usd=100.0, model="sonnet", out_dir=out,
              runner=fake("clean"))
    bench.execute(**kw)
    first = sorted(os.listdir(out))[0]
    with open(os.path.join(out, first, "rows.jsonl"), encoding="utf-8") as fh:
        first_rows = fh.read()
    bench.execute(**kw)
    names = sorted(os.listdir(out))
    dirs_ok = len(names) == 2 and all(
        os.path.isfile(os.path.join(out, n, f)) for n in names for f in ("rows.jsonl", "summary.md"))
    stamp_ok = all(re.fullmatch(r"20261202T120000Z(-\d+)?", n) for n in names)
    with open(os.path.join(out, first, "rows.jsonl"), encoding="utf-8") as fh:
        untouched = fh.read() == first_rows
    ok = dirs_ok and stamp_ok and untouched
    print(f"stamp_ok={ok} dirs={names}")
    sys.exit(0 if ok else 1)

if mode == "survive":
    calls = []

    def flaky(argv, cwd):
        calls.append(1)
        with open(os.path.join(cwd, bench.LOADED_LOG), "a", encoding="utf-8"):
            pass
        if len(calls) == 3:  # call 1 is the probe, call 2 session 1, call 3 session 2
            raise RuntimeError("mid-run failure")
        payload = {"result": "done", "total_cost_usd": 0.1, "usage": {"output_tokens": 3},
                   "num_turns": 1, "subtype": "success"}
        return 0, json.dumps(payload), ""

    out = tempfile.mkdtemp()
    raised = False
    try:
        bench.execute(tasks=bench.load_tasks(bench.TASKS_ROOT)[:1],
                      arms=bench.build_arms(["none"], None), runs=2, session_usd=0.5,
                      max_total_usd=100.0, model="sonnet", out_dir=out, runner=flaky)
    except RuntimeError:
        raised = True
    stamps = os.listdir(out)
    kept = []
    if len(stamps) == 1:
        with open(os.path.join(out, stamps[0], "rows.jsonl"), encoding="utf-8") as fh:
            kept = [json.loads(ln) for ln in fh if ln.strip()]
    ok = raised and len(kept) == 1 and kept[0]["run"] == 1 and kept[0]["status"] == "ok"
    print(f"survive_ok={ok} raised={raised} kept={len(kept)}")
    sys.exit(0 if ok else 1)

if mode == "refuse":
    sys.exit(0 if run(sys.argv[3]) == 2 else 1)
PY
out=$(python3 -I "$bd/t6.py" "$SCRIPTS_DIR" argv 2>&1); rc=$?
check "bench: arm argv isolates every arm" 0 "$rc" "$out"

out=$(python3 -I "$bd/t6.py" "$SCRIPTS_DIR" workspace 2>&1); rc=$?
check "bench: devkit arm workspace carries standards" 0 "$rc" "$out"

out=$(python3 -I "$BENCH" --plan --runs 2 --arms none,devkit --session-usd 0.5 2>&1); rc=$?
check "bench: plan prints matrix and worst case" 0 "$rc" "$out" '26 sessions (6 tasks × 2 arms × 2 runs + 2 probes) · worst case $13.00'

out=$(python3 -I "$BENCH" --run 2>&1); rc=$?
check "bench: run refuses without total cap" 2 "$rc" "$out" "BENCH: REFUSED"

out=$(python3 -I "$BENCH" --run --max-total-usd 1 --session-usd 0.5 2>&1); rc=$?
check "bench: run refuses when worst case exceeds cap" 2 "$rc" "$out" "BENCH: REFUSED — worst case"

r="$bd/outside"; mkdir -p "$r/scripts"; cp "$BENCH" "$r/scripts/bench.py"; cp "$SCRIPTS_DIR/headless.py" "$r/scripts/headless.py"
out=$(python3 -I "$r/scripts/bench.py" --run --max-total-usd 100 2>&1); rc=$?
check "bench: run outside a checkout refuses" 2 "$rc" "$out" "BENCH: REFUSED — --run needs a devkit checkout"

out=$(python3 -I "$bd/t6.py" "$SCRIPTS_DIR" stamp 2>&1); rc=$?
check "bench: run writes into a UTC stamp dir" 0 "$rc" "$out" "stamp_ok=True"

out=$(python3 -I "$bd/t6.py" "$SCRIPTS_DIR" survive 2>&1); rc=$?
check "bench: rows survive a mid-run failure" 0 "$rc" "$out" "survive_ok=True"

out=$(python3 -I "$bd/t6.py" "$SCRIPTS_DIR" config 2>&1); rc=$?
check "bench: config-dir reaches every session env" 0 "$rc" "$out" "config_ok=True"

out=$(python3 -I "$bd/t6.py" "$SCRIPTS_DIR" refuse contaminated 2>&1); rc=$?
check "bench: probe refuses contaminated baseline" 0 "$rc" "$out" "BENCH: REFUSED — arm none loaded"

out=$(python3 -I "$bd/t6.py" "$SCRIPTS_DIR" refuse silent-devkit 2>&1); rc=$?
check "bench: probe refuses standards arm that loaded nothing" 0 "$rc" "$out" "BENCH: REFUSED — arm devkit"

out=$(python3 -I "$bd/t6.py" "$SCRIPTS_DIR" refuse nolog 2>&1); rc=$?
check "bench: probe with no log is unmeasured" 0 "$rc" "$out" "BENCH: UNMEASURED — isolation probe wrote nothing"

out=$(python3 -I "$bd/t6.py" "$SCRIPTS_DIR" nobash 2>&1); rc=$?
check "bench: sessions get no Bash" 0 "$rc" "$out" "nobash_ok=True"

# symbol-index.py — AC10 (format, budget, order, skips, languages), NFR-2, SEC-4, AC11 (wiring)
SYM="$ROOT/plugins/coding-pipeline/scripts/symbol-index.py"
sd="$W/symidx"; mkdir -p "$sd"

t1="$sd/t1"; mkdir -p "$t1/pkg"
printf 'def load_user():\n    pass\n\n\nclass Cart:\n    pass\n\n\ndef nested_helper():\n    def inner():\n        pass\n' > "$t1/pkg/cart.py"
printf 'def only_in_test():\n    pass\n' > "$t1/pkg/test_cart.py"
out=$(python3 -I "$SYM" "$t1" 2>&1); rc=$?
case "$out" in *only_in_test*|*inner*) rc=9 ;; esac
check "symbol-index: lists top-level names per dir" 0 "$rc" "$out" "pkg/: load_user, Cart, nested_helper"

t2="$sd/t2"; for i in 0 1 2 3 4 5 6 7 8 9; do mkdir -p "$t2/module_number_$i"; printf 'def function_name_number_%s_long():\n    pass\n' "$i" > "$t2/module_number_$i/mod.py"; done
out=$(python3 -I "$SYM" "$t2" --budget 120 2>&1); rc=$?
[ "${#out}" -le 120 ] || rc=9
case "$out" in *"more folders not listed)") ;; *) rc=9 ;; esac
check "symbol-index: respects budget" 0 "$rc" "$out" "more folders not listed)"

t3="$sd/t3"; mkdir -p "$t3/lib" "$t3/scripts"
printf 'def keep():\n    pass\n' > "$t3/lib/util.py"
printf 'def gone():\n    pass\n' > "$t3/lib/test_util.py"
printf 'gone2() {\n  :\n}\n' > "$t3/scripts/test-run.sh"
out=$(python3 -I "$SYM" "$t3" 2>&1); rc=$?
case "$out" in *gone*) rc=9 ;; esac
check "symbol-index: test files skipped by basename" 0 "$rc" "$out" "lib/: keep"

t4="$sd/t4"; for d in zeta lib alpha; do mkdir -p "$t4/$d"; printf 'def fn_%s():\n    pass\n' "$d" > "$t4/$d/m.py"; done
out=$(python3 -I "$SYM" "$t4" 2>&1); rc=$?
case "$out" in *"lib/:"*"alpha/:"*) ;; *) rc=9 ;; esac
case "$out" in *"lib/:"*"zeta/:"*) ;; *) rc=9 ;; esac
check "symbol-index: shared dirs first" 0 "$rc" "$out" "lib/:"

t5="$sd/t5"; mkdir -p "$t5/all"
printf 'def sym_py():\n    pass\n' > "$t5/all/a.py"
printf 'export function sym_ts(): void {}\n' > "$t5/all/b.ts"
printf 'package main\n\nfunc SymGo() {}\n' > "$t5/all/c.go"
printf 'pub fn sym_rs() {}\n' > "$t5/all/d.rs"
printf 'public class SymJava {}\n' > "$t5/all/e.java"
printf 'class SymKt {}\n' > "$t5/all/f.kt"
printf '<?php\nfunction sym_php() {}\n' > "$t5/all/g.php"
printf 'sym_sh() {\n  :\n}\n' > "$t5/all/h.sh"
out=$(python3 -I "$SYM" "$t5" 2>&1); rc=$?
for n in sym_py sym_ts SymGo sym_rs SymJava SymKt sym_php sym_sh; do
    case "$out" in *"$n"*) ;; *) rc=9 ;; esac
done
check "symbol-index: every language regex matches" 0 "$rc" "$out" "sym_php"

out=$(python3 -I -c '
import subprocess, sys, time
t = time.monotonic()
r = subprocess.run([sys.executable, "-I", sys.argv[1], sys.argv[2]], capture_output=True)
el = time.monotonic() - t
print("SYMIDX_TIMING_OK" if r.returncode == 0 and el <= 3.0 else f"SYMIDX_TIMING_FAIL rc={r.returncode} elapsed={el:.2f}")
' "$SYM" "$ROOT" 2>&1); rc=$?
check "symbol-index: runs within 3 s on this repo" 0 "$rc" "$out" "SYMIDX_TIMING_OK"

t7="$sd/t7"; mkdir -p "$t7"
printf 'def safe_name():\n    pass\n' > "$t7/safe.py"
printf 'def evil_name():\n    pass\n' > "$t7/a\$(touch x).py"
out=$(python3 -I "$SYM" "$t7" 2>&1); rc=$?
case "$out" in *evil_name*|*'$('*) rc=9 ;; esac
case "$out" in *safe_name*) ;; *) rc=9 ;; esac
check "symbol-index: unsafe path skipped" 0 "$rc" "$out" "safe_name"

touch "$sd/not-a-dir"
out=$(python3 -I "$SYM" "$sd/not-a-dir" 2>&1); rc=$?
check "symbol-index: not a directory" 2 "$rc" "$out" "not a directory"

map_skill="$ROOT/plugins/coding-pipeline/skills/map/SKILL.md"
map_proc="$ROOT/plugins/coding-pipeline/skills/map/references/map-procedure.md"
pr1="$ROOT/plugins/coding-pipeline/agents/plan-reviewer.md"
rc=0
grep -q 'symbol-index\.py' "$map_skill" && grep -q 'symbol-index\.txt' "$map_skill" || rc=9
grep -q 'symbol-index\.py' "$map_proc" && grep -q 'symbol-index\.txt' "$map_proc" || rc=9
grep -q 'symbol-index\.txt' "$pr1" || rc=9
check "symbol-index: wiring in map and PR1" 0 "$rc"

