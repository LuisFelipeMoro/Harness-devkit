# shellcheck shell=bash
# ── headless runner: classify, argv, sentinels, state ───────────────────────
# headless.py is driven through python3 with an injected fake runner — the real
# `claude` is never called. Each snippet prints the observed values on one line;
# the needle is that exact line, so a wrong status fails by its own row name.
HL_DIR="$ROOT/plugins/coding-pipeline/scripts"
hl_py() {  # hl_py — reads a snippet on stdin; headless.py is importable from HL_DIR
    PYTHONDONTWRITEBYTECODE=1 python3 -c 'import sys; sys.path.insert(0, sys.argv[1]); exec(sys.stdin.read())' "$HL_DIR" 2>&1
}

out=$(hl_py <<'PY'
from headless import classify
payload = {'subtype': 'success', 'result': "You've hit your 5-hour limit"}
print(f"status={classify(1, payload)}")
PY
); rc=$?
check "headless: classify limit" 0 "$rc" "$out" "status=limit"

out=$(hl_py <<'PY'
from headless import classify
payload = {'subtype': 'success', 'result': "You've hit your weekly limit"}
print(f"status={classify(0, payload)}")
PY
); rc=$?
check "headless: classify limit on exit 0" 0 "$rc" "$out" "status=limit"

out=$(hl_py <<'PY'
from headless import classify
print(f"status={classify(1, {'subtype': 'success', 'result': 'boom'})}")
PY
); rc=$?
check "headless: exit 1 without limit text" 0 "$rc" "$out" "status=error"

out=$(hl_py <<'PY'
from headless import classify
result = "Working on it.\nYou've hit your 5-hour limit\nNEEDS_USER: x"
print(f"status={classify(0, {'subtype': 'success', 'result': result})}")
PY
); rc=$?
check "headless: limit beats needs_user" 0 "$rc" "$out" "status=limit"

out=$(hl_py <<'PY'
from headless import classify, last_sentinel
result = "Two plans are open.\nNEEDS_USER: which plan?"
status = classify(0, {'subtype': 'success', 'result': result})
print(f"status={status} sentinel={last_sentinel(result, 'NEEDS_USER')}")
PY
); rc=$?
check "headless: classify needs_user" 0 "$rc" "$out" "status=needs_user sentinel=NEEDS_USER: which plan?"

out=$(hl_py <<'PY'
from headless import classify
print(f"status={classify(1, {'subtype': 'error_max_budget_usd', 'result': ''})}")
PY
); rc=$?
check "headless: classify budget" 0 "$rc" "$out" "status=budget"

out=$(hl_py <<'PY'
import subprocess
from headless import run_stage
def timed_out(argv, cwd):
    raise subprocess.TimeoutExpired(argv, 3600)
def missing(argv, cwd):
    raise FileNotFoundError(2, "No such file or directory", "claude")
kw = dict(budget_usd=3.0, tmp_dir=".", allowed_tools="Bash")
t = run_stage("code", "P", "sonnet", ".", runner=timed_out, **kw)
m = run_stage("code", "P", "sonnet", ".", runner=missing, **kw)
print(f"timeout={t.status}:{t.reason} missing={m.status}:{m.reason}")
PY
); rc=$?
check "headless: timeout and missing binary" 0 "$rc" "$out" "timeout=error:timeout after 3600s missing=error:claude not found"

# ── T6: reason field, schema 2 (schema 1 still read), anchored limit line, typed reader ──
# hl_state <root> <schema> <stage overrides JSON> — one run-state record at <root>/docs/plans/x/
hl_state() {
    mkdir -p "$1/docs/plans/x" && python3 - "$1/docs/plans/x/run-state.json" "$2" "$3" <<'PY'
import json, sys
path, schema, over = sys.argv[1], int(sys.argv[2]), json.loads(sys.argv[3])
stage = dict(stage="code", status="ok", exit_code=0, subtype="success", reason="", model="sonnet",
             cost_usd=0.5, input_tokens=1, output_tokens=1, cache_read=0, cache_creation=0, turns=1,
             session_id="s", sentinel=None, wall_s=1, finished_at="2026-11-18T00:00:00+00:00")
if schema == 1:
    del stage["reason"]
if schema == 3:
    stage["head"] = "f00dfeed"
stage.update(over)
state = dict(schema=schema, plan="docs/plans/x/plan.md", slug="x", branch="feat/x", base="main",
             mode="sequential", stages=[stage], status="done", stop_reason=None)
with open(path, "w", encoding="utf-8") as fh:
    json.dump(state, fh)
PY
}

out=$(hl_py <<'PY'
import subprocess
from headless import run_stage
def timed_out(argv, cwd):
    raise subprocess.TimeoutExpired(argv, 5)
r = run_stage("code", "P", "sonnet", ".", budget_usd=3.0, tmp_dir=".", allowed_tools="Bash",
              timeout_s=5, runner=timed_out)
print(f"reason={r.reason!r} subtype={r.subtype!r}")
PY
); rc=$?
check "headless: unrun reason in reason field" 0 "$rc" "$out" "reason='timeout after 5s' subtype=''"

out=$(hl_py <<'PY'
import json, os, shutil, tempfile
from headless import RunState, StageResult, write_state
stage = StageResult(stage="code", status="ok", exit_code=0, subtype="success", reason="", model="sonnet",
                    cost_usd=1.5, input_tokens=10, output_tokens=20, cache_read=30, cache_creation=40,
                    turns=3, session_id="s1", sentinel=None, wall_s=12, finished_at="2026-11-18T00:00:00+00:00")
state = RunState(plan="p", slug="x", branch="b", base="m", mode="sequential", stages=[stage],
                 status="running", stop_reason=None)
root = tempfile.mkdtemp(prefix="hl-schema2-")
try:
    path = os.path.join(root, "run-state.json")
    write_state(path, state)
    with open(path, encoding="utf-8") as fh:
        rec = json.load(fh)
    print(f"schema={rec['schema']} reason_on_every_stage={all('reason' in s for s in rec['stages'])}")
finally:
    shutil.rmtree(root, ignore_errors=True)
PY
); rc=$?
check "headless: state written as schema 3" 0 "$rc" "$out" "schema=3 reason_on_every_stage=True"

hl_s1="$W/hl-schema1"; hl_state "$hl_s1" 1 '{}'
out=$(hl_py <<PY
from headless import load_runs
runs = load_runs("$hl_s1")
print(f"runs={len(runs)} reasons={[s.reason for r in runs for s in r.stages]}")
PY
); rc=$?
check "headless: schema 1 record still read" 0 "$rc" "$out" "runs=1 reasons=['']"

# AC11: schema 3 records each stage's head; schema 1 and 2 records still read, with head "".
hl_s2="$W/hl-schema2-read"; hl_state "$hl_s2" 2 '{}'
hl_s3="$W/hl-schema3-read"; hl_state "$hl_s3" 3 '{}'
out=$(hl_py <<PY
import os, shutil, tempfile
from headless import load_runs, RunState, StageResult, write_state
def heads(root):
    return [s.head for r in load_runs(root) for s in r.stages]
stage = StageResult(stage="code", status="ok", exit_code=0, subtype="success", reason="", model="sonnet",
                    cost_usd=0.5, input_tokens=1, output_tokens=1, cache_read=0, cache_creation=0,
                    turns=1, session_id="s", sentinel=None, wall_s=1, finished_at="2026-11-18T00:00:00+00:00",
                    head="abc123")
state = RunState(plan="docs/plans/x/plan.md", slug="x", branch="feat/x", base="main", mode="sequential",
                 stages=[stage], status="done", stop_reason=None)
rt_root = tempfile.mkdtemp(prefix="hl-head-")
try:
    os.makedirs(os.path.join(rt_root, "docs", "plans", "x"))
    write_state(os.path.join(rt_root, "docs", "plans", "x", "run-state.json"), state)
    roundtrip = heads(rt_root)
finally:
    shutil.rmtree(rt_root, ignore_errors=True)
s1, s2, s3 = heads("$hl_s1"), heads("$hl_s2"), heads("$hl_s3")
print(f"roundtrip={roundtrip} s1={s1} s2={s2} s3={s3}")
PY
); rc=$?
check "headless: schema 3 records the stage head and still reads schema 1 and 2" 0 "$rc" "$out" "roundtrip=['abc123'] s1=[''] s2=[''] s3=['f00dfeed']"

out=$(hl_py <<'PY'
import json
from headless import run_stage
def res(text):
    payload = json.dumps({"subtype": "success", "result": text, "total_cost_usd": 0.1,
                          "num_turns": 1, "session_id": "s"})
    return run_stage("code", "P", "sonnet", ".", budget_usd=3.0, tmp_dir=".", allowed_tools="Bash",
                     runner=lambda argv, cwd: (0, payload, ""))
print(f"status={res('If you hit your limit, retry later.').status}")
PY
); rc=$?
check "headless: limit text mid-sentence is not a limit" 0 "$rc" "$out" "status=ok"

out=$(hl_py <<'PY'
import json
from headless import run_stage
def res(text):
    payload = json.dumps({"subtype": "success", "result": text, "total_cost_usd": 0.1,
                          "num_turns": 1, "session_id": "s"})
    return run_stage("code", "P", "sonnet", ".", budget_usd=3.0, tmp_dir=".", allowed_tools="Bash",
                     runner=lambda argv, cwd: (0, payload, ""))
print(f"status={res('Working.\nYou' + chr(39) + 've hit your 5-hour limit').status}")
PY
); rc=$?
check "headless: limit line opening a later line still a limit" 0 "$rc" "$out" "status=limit"

hl_bad="$W/hl-badcost"; hl_state "$hl_bad" 2 '{"cost_usd": "x"}'
out=$(hl_py <<PY
import contextlib, io
from headless import load_runs
err = io.StringIO()
with contextlib.redirect_stderr(err):
    runs = load_runs("$hl_bad")
msg = err.getvalue()
print(f"returned={len(runs)} named={'UNMEASURED' in msg and 'cost_usd is str, expected int|float' in msg}")
PY
); rc=$?
check "headless: wrong field type skips record" 0 "$rc" "$out" "returned=0 named=True"

hl_st="$W/hl-badstatus"; hl_state "$hl_st" 2 '{"status": "maybe"}'
out=$(hl_py <<PY
import contextlib, io
from headless import load_runs
err = io.StringIO()
with contextlib.redirect_stderr(err):
    runs = load_runs("$hl_st")
msg = err.getvalue()
named = 'UNMEASURED' in msg and "status is 'maybe'" in msg
print(f"returned={len(runs)} named={named}")
PY
); rc=$?
check "headless: unknown status skips record" 0 "$rc" "$out" "returned=0 named=True"

hl_bool="$W/hl-bool"; hl_state "$hl_bool" 2 '{"turns": true}'
out=$(hl_py <<PY
import contextlib, io
from headless import load_runs
err = io.StringIO()
with contextlib.redirect_stderr(err):
    runs = load_runs("$hl_bool")
msg = err.getvalue()
print(f"returned={len(runs)} named={'UNMEASURED' in msg and 'turns is bool, expected int' in msg}")
PY
); rc=$?
check "headless: bool rejected as int" 0 "$rc" "$out" "returned=0 named=True"

out=$(hl_py <<'PY'
from headless import run_stage
payload = '{"result": "x", "usage": {"input_tokens": 1e999}, "total_cost_usd": 0}'
r = run_stage("code", "P", "sonnet", ".", budget_usd=3.0, tmp_dir=".", allowed_tools="Bash",
              runner=lambda argv, cwd: (0, payload, ""))
print(f"status={r.status} input_tokens={r.input_tokens}")
PY
); rc=$?
check "headless: non-finite usage number recorded as zero" 0 "$rc" "$out" "status=ok input_tokens=0"

out=$(hl_py <<'PY'
import json, os, shutil, tempfile
from headless import RunState, run_stage, write_state
payload = '{"result": "x", "total_cost_usd": NaN, "num_turns": 1, "session_id": "s"}'
r = run_stage("code", "P", "sonnet", ".", budget_usd=3.0, tmp_dir=".", allowed_tools="Bash",
              runner=lambda argv, cwd: (0, payload, ""))
root = tempfile.mkdtemp(prefix="hl-nonfinite-")
try:
    path = os.path.join(root, "run-state.json")
    state = RunState(plan="p", slug="x", branch="b", base="m", mode="sequential", stages=[r],
                     status="running", stop_reason=None)
    write_state(path, state)
    with open(path, encoding="utf-8") as fh:
        text = fh.read()
    def refuse(token):
        raise ValueError(f"non-standard JSON constant {token}")
    json.loads(text, parse_constant=refuse)
    print(f"cost={r.cost_usd} strict=ok")
finally:
    shutil.rmtree(root, ignore_errors=True)
PY
); rc=$?
check "headless: non-finite cost recorded as zero" 0 "$rc" "$out" "cost=0.0 strict=ok"

out=$(hl_py <<'PY'
from headless import build_argv
a = build_argv("P", "sonnet", 3.0, "/t", "Bash,Read", None)
print(f"argv2={a[2]} allowed_after={a.index('--allowedTools') > 2}")
PY
); rc=$?
check "headless: prompt before flags" 0 "$rc" "$out" "argv2=P allowed_after=True"

out=$(hl_py <<'PY'
from headless import last_sentinel
result = "VERDICT_LINE: NOT READY 4.0\nfix the gap\nVERDICT_LINE: PRODUCTION READY 8.9"
print(f"last={last_sentinel(result, 'VERDICT_LINE')}")
PY
); rc=$?
check "headless: last sentinel wins" 0 "$rc" "$out" "last=VERDICT_LINE: PRODUCTION READY 8.9"

out=$(hl_py <<'PY'
from headless import last_sentinel
results = [
    "done\n`VERDICT_LINE: PRODUCTION READY 8.5`",
    "done\n**VERDICT_LINE: NOT READY 4.0**",
    "done\n> VERDICT_LINE: READY WITH CONDITIONS 7.6",
]
print("|".join(str(last_sentinel(r, 'VERDICT_LINE')) for r in results))
PY
); rc=$?
check "headless: sentinel tolerates markdown wrapping" 0 "$rc" "$out" "VERDICT_LINE: PRODUCTION READY 8.5|VERDICT_LINE: NOT READY 4.0|VERDICT_LINE: READY WITH CONDITIONS 7.6"

out=$(hl_py <<'PY'
import os, shutil, sys, tempfile
from unittest import mock
from headless import RunState, StageResult, load_runs, write_state
def state(status):
    stage = StageResult(stage="code", status=status, exit_code=0, subtype="success", reason="", model="sonnet",
                        cost_usd=1.5, input_tokens=10, output_tokens=20, cache_read=30, cache_creation=40,
                        turns=3, session_id="s1", sentinel=None, wall_s=12, finished_at="2026-11-12T00:00:00+00:00")
    return RunState(plan="docs/plans/x/plan.md", slug="x", branch="feat/x-s1", base="abc",
                    mode="sequential", stages=[stage], status="running", stop_reason=None)
root = tempfile.mkdtemp(prefix="hl-atomic-")
try:
    plan_dir = os.path.join(root, "docs", "plans", "x")
    os.makedirs(plan_dir)
    path = os.path.join(plan_dir, "run-state.json")
    a, b = state("ok"), state("limit")
    try:
        write_state(path, a)
        first = load_runs(root) == [a]
    except OSError:
        first = False
    crashed = False
    with mock.patch("headless.os.replace", side_effect=OSError("simulated crash")):
        try:
            write_state(path, b)
        except OSError:
            crashed = True
    kept = load_runs(root) == [a]
    try:
        write_state(path, b)
        replaced = load_runs(root) == [b]
    except OSError:
        replaced = False
    leftovers = [n for n in os.listdir(plan_dir) if n.endswith(".tmp")]
    ok = first and crashed and kept and replaced and not leftovers
    print("atomic=ok" if ok else f"atomic=FAIL first={first} crashed={crashed} kept={kept} replaced={replaced} leftovers={leftovers}")
    sys.exit(0 if ok else 1)
finally:
    shutil.rmtree(root, ignore_errors=True)
PY
); rc=$?
check "headless: atomic state write" 0 "$rc" "$out" "atomic=ok"

out=$(hl_py <<'PY'
import contextlib, io, os, shutil, tempfile
from headless import load_runs
root = tempfile.mkdtemp(prefix="hl-malformed-")
try:
    plan_dir = os.path.join(root, "docs", "plans", "x")
    os.makedirs(plan_dir)
    with open(os.path.join(plan_dir, "run-state.json"), "w", encoding="utf-8") as fh:
        fh.write('{"schema":2}')
    err = io.StringIO()
    with contextlib.redirect_stderr(err):
        runs = load_runs(root)
    print(f"loaded={len(runs)} unmeasured={'UNMEASURED — ' in err.getvalue() and 'fields' in err.getvalue()}")
finally:
    shutil.rmtree(root, ignore_errors=True)
PY
); rc=$?
check "headless: rejects malformed state" 0 "$rc" "$out" "loaded=0 unmeasured=True"

out=$(hl_py <<'PY'
import json, os, shutil, tempfile
from headless import RunState, run_stage, write_state
payload = json.dumps({"subtype": "success", "result": "Did the work. SECRET-x in the log.",
                      "total_cost_usd": 0.5, "num_turns": 2, "session_id": "s1"})
stage = run_stage("code", "P", "sonnet", ".", budget_usd=3.0, tmp_dir=".", allowed_tools="Bash",
                  runner=lambda argv, cwd: (0, payload, ""))
state = RunState(plan="p", slug="x", branch="b", base="m", mode="sequential",
                 stages=[stage], status="running", stop_reason=None)
root = tempfile.mkdtemp(prefix="hl-fields-")
try:
    path = os.path.join(root, "run-state.json")
    write_state(path, state)
    with open(path, encoding="utf-8") as fh:
        text = fh.read()
    rec = json.loads(text)
    top = {"schema", "plan", "slug", "branch", "base", "mode", "stages", "status", "stop_reason"}
    per_stage = {"stage", "status", "exit_code", "subtype", "reason", "model", "cost_usd", "input_tokens",
                 "output_tokens", "cache_read", "cache_creation", "turns", "session_id", "sentinel",
                 "wall_s", "finished_at", "head"}
    keys_ok = set(rec) == top and all(set(s) == per_stage for s in rec["stages"])
    print(f"keys={'declared' if keys_ok else 'MISMATCH'} secret={'absent' if 'SECRET-x' not in text else 'LEAKED'}")
finally:
    shutil.rmtree(root, ignore_errors=True)
PY
); rc=$?
check "headless: state holds only declared fields" 0 "$rc" "$out" "keys=declared secret=absent"

# The default runner's stage PATH carries $(go env GOPATH)/bin when go is on PATH
# and the directory exists, because golangci-lint and govulncheck live there. A
# fake go prints a real GOPATH; with no go on PATH the PATH passes through unchanged.
out=$(hl_py <<'PY'
import os, shlex, shutil, tempfile
from unittest import mock
import headless

root = tempfile.mkdtemp(prefix="hl-gopath-")
try:
    gopath = os.path.join(root, "gp")
    os.makedirs(os.path.join(gopath, "bin"))
    stubs = os.path.join(root, "stubs")
    empty = os.path.join(root, "empty")
    os.makedirs(stubs)
    os.makedirs(empty)
    go = os.path.join(stubs, "go")
    with open(go, "w", encoding="utf-8") as fh:
        fh.write("#!/bin/sh\necho " + shlex.quote(gopath) + "\n")
    os.chmod(go, 0o755)
    seen = []

    def capture(argv, cwd, *, timeout_s, env, stdin_text=None):
        seen.append(env["PATH"])
        return 0, "{}", ""

    with mock.patch.object(headless, "_subprocess_runner", capture):
        os.environ["PATH"] = stubs + os.pathsep + empty
        headless.run_stage("code", "P", "sonnet", root, budget_usd=1.0, tmp_dir=root,
                           allowed_tools="Bash")
        os.environ["PATH"] = empty
        headless.run_stage("code", "P", "sonnet", root, budget_usd=1.0, tmp_dir=root,
                           allowed_tools="Bash")
    with_go = seen[0].split(os.pathsep)[0] == os.path.join(gopath, "bin")
    no_go = seen[1] == empty
    print(f"gopath={'ok' if with_go else 'MISSING'} nogo={'ok' if no_go else 'CHANGED'}")
finally:
    shutil.rmtree(root, ignore_errors=True)
PY
); rc=$?
check "headless: stage PATH includes GOPATH bin" 0 "$rc" "$out" "gopath=ok nogo=ok"

# ── headless: extra claude flags reach build_argv (bench arms, T2, AC3) ──
# The default argv must stay byte-identical to the pre-change list, because drive stages depend on it.
H_DIR="$ROOT/plugins/coding-pipeline/scripts"
python3 -I - "$H_DIR" <<'PY'
import sys
sys.path.insert(0, sys.argv[1])
import headless
want = ["claude", "-p", "p", "--output-format", "json", "--model", "m",
        "--max-budget-usd", "1.50", "--permission-mode", "acceptEdits",
        "--add-dir", "/t", "--allowedTools", "Read"]
sys.exit(0 if headless.build_argv("p", "m", 1.5, "/t", "Read", None) == want else 1)
PY
check "headless: build_argv default argv unchanged" 0 "$?"

python3 -I - "$H_DIR" <<'PY'
import sys
sys.path.insert(0, sys.argv[1])
import headless
extra = ["--setting-sources", "project,local"]
argv = headless.build_argv("p", "m", 1.5, "/t", "Read", None, extra_args=extra)
sys.exit(0 if argv[-2:] == extra and argv[:2] == ["claude", "-p"] else 1)
PY
check "headless: build_argv appends extra_args last" 0 "$?"

# ── headless: HarnessCLI registry (T10, AC13) ──
# Each non-Claude CLI normalises its stdout to the Claude-shaped payload; the fixtures follow the
# event rules in the plan's headless runners section. No real opencode/codex/dsh is run here.
out=$(hl_py <<'PY'
from headless import CLIS
want = ["claude", "-p", "p", "--output-format", "json", "--model", "m",
        "--max-budget-usd", "1.50", "--permission-mode", "acceptEdits",
        "--add-dir", "/t", "--allowedTools", "Read"]
argv = CLIS["claude"].build_argv("p", "m", 1.5, "/t", "Read", None, None)
print("same" if argv == want else f"differs={argv}")
PY
); rc=$?
check "runner_claude_argv_unchanged" 0 "$rc" "$out" "same"

out=$(hl_py <<'PY'
import json
from headless import CLIS
lines = [
    {"type": "step_start", "sessionID": "ses_1"},
    {"type": "text", "sessionID": "ses_1", "part": {"text": "first"}},
    {"type": "tool_use", "sessionID": "ses_2"},
    {"type": "text", "sessionID": "ses_1", "part": {"text": "final answer"}},
]
p = CLIS["opencode"].to_payload("\n".join(json.dumps(l) for l in lines) + "\n")
print(f"result={p['result']} session={p['session_id']}")
PY
); rc=$?
check "runner_opencode_parses_json" 0 "$rc" "$out" "result=final answer session=ses_1"

out=$(hl_py <<'PY'
import json
from headless import CLIS
lines = [
    {"type": "thread.started", "thread_id": "thr_1"},
    {"type": "item.completed", "item": {"type": "agent_message", "text": "first message"}},
    {"type": "item.completed", "item": {"type": "agent_message", "text": "second message"}},
    {"type": "turn.completed"},
    {"type": "item.completed", "item": {"type": "reasoning", "text": "private chain of thought"}},
]
p = CLIS["codex"].to_payload("\n".join(json.dumps(l) for l in lines) + "\n")
print(f"result={p['result']} session={p['session_id']} turns={p['num_turns']}")
PY
); rc=$?
check "runner_codex_parses_json" 0 "$rc" "$out" "result=second message session=thr_1 turns=1"

out=$(hl_py <<'PY'
import json
from headless import CLIS
lines = [
    {"type": "session", "sessionId": "sess-9"},
    {"type": "status", "phase": "turn_end"},
    {"type": "final", "text": "done here"},
]
p = CLIS["deepseek"].to_payload("\n".join(json.dumps(l) for l in lines) + "\n")
print(f"result={p['result']} session={p['session_id']} turns={p['num_turns']}")
PY
); rc=$?
check "runner_deepseek_parses_json" 0 "$rc" "$out" "result=done here session=sess-9 turns=1"

out=$(hl_py <<'PY'
import os, tempfile
from headless import CLIS, run_stage
os.environ["PATH"] = tempfile.mkdtemp()  # an empty PATH: opencode cannot be found
r = run_stage("code", "P", "sonnet", ".", budget_usd=1.0, tmp_dir=tempfile.mkdtemp(),
              allowed_tools="Bash", cli=CLIS["opencode"])
print(f"status={r.status} reason={r.reason}")
PY
); rc=$?
check "runner_missing_binary_error" 0 "$rc" "$out" "status=error reason=opencode not found"

hx_bin="$W/hl-codex-bin"
mkdir -p "$hx_bin"
printf '#!/bin/sh\necho "this is not json"\n' > "$hx_bin/codex"
chmod +x "$hx_bin/codex"
out=$(PATH="$hx_bin:$PATH" hl_py <<'PY'
import tempfile
from headless import CLIS, run_stage
r = run_stage("code", "P", "sonnet", ".", budget_usd=1.0, tmp_dir=tempfile.mkdtemp(),
              allowed_tools="Bash", cli=CLIS["codex"])
print(f"status={r.status} subtype={r.subtype}")
PY
); rc=$?
check "runner_unparseable_output_error" 0 "$rc" "$out" "status=error subtype=unparsable output"

# ── sl1: a timed-out CLI takes its background children down with it ──
# The fake CLI backgrounds a sleeper and records its pid; the timeout must kill the sleeper too.
out=$(hl_py <<'PY'
import os, signal, subprocess, tempfile, time
import headless
d = tempfile.mkdtemp()
script = os.path.join(d, "fake_cli.sh")
with open(script, "w") as f:
    f.write('sleep 60 &\necho $! > "' + d + '/child.pid"\nsleep 60\n')
try:
    headless._subprocess_runner(["bash", script], d, timeout_s=3, env=dict(os.environ))
    state = "no-timeout"
except subprocess.TimeoutExpired:
    state = "timeout"
pid = int(open(os.path.join(d, "child.pid")).read().strip())
dead, deadline = False, time.time() + 5
while time.time() < deadline:
    try:
        os.kill(pid, 0)
        time.sleep(0.05)
    except ProcessLookupError:
        dead = True
        break
if not dead:
    os.kill(pid, signal.SIGKILL)
print(f"state={state} child={'dead' if dead else 'alive'}")
PY
); rc=$?
check "sl1_timeout_kills_group" 0 "$rc" "$out" "state=timeout child=dead"

# ── rv1 (review round 1): prompt after `--`, error signals reach the record ──
# rv1_opencode_prompt_after_separator — a prompt that starts with `-` must not parse as a flag (finding 4).
out=$(hl_py <<'PY'
from headless import CLIS
fresh = CLIS["opencode"].build_argv("-rf /", "m", 1.0, "/t", "Bash", None, None)
resumed = CLIS["opencode"].build_argv("-rf /", "m", 1.0, "/t", "Bash", "ses_1", None)
ok = fresh[-2:] == ["--", "-rf /"] and resumed[-2:] == ["--", "-rf /"]
print("sep" if ok else f"differs={fresh} {resumed}")
PY
); rc=$?
check "rv1_opencode_prompt_after_separator" 0 "$rc" "$out" "sep"

out=$(hl_py <<'PY'
from headless import CLIS
fresh = CLIS["codex"].build_argv("-rf /", "m", 1.0, "/t", "Bash", None, None)
resumed = CLIS["codex"].build_argv("-rf /", "m", 1.0, "/t", "Bash", "thr_1", None)
ok = fresh[-2:] == ["--", "-rf /"] and resumed[-2:] == ["--", "-rf /"]
print("sep" if ok else f"differs={fresh} {resumed}")
PY
); rc=$?
check "rv1_codex_prompt_after_separator" 0 "$rc" "$out" "sep"

# rv1_clean_stream_stays_ok — a stream with no error signal still reads as ok (guards over-broad fixes).
out=$(hl_py <<'PY'
import json
from headless import CLIS, run_stage
lines = [{"type": "text", "sessionID": "ses_1", "part": {"text": "all good"}}]
body = "\n".join(json.dumps(l) for l in lines) + "\n"
r = run_stage("code", "P", "m", ".", budget_usd=1.0, tmp_dir=".", allowed_tools="Bash",
              runner=lambda a, c: (0, body, ""), cli=CLIS["opencode"])
print(f"status={r.status} subtype={r.subtype}")
PY
); rc=$?
check "rv1_clean_stream_stays_ok" 0 "$rc" "$out" "status=ok subtype=success"

# rv1_opencode_error_event — an error event fails the stage even though text parsed and exit was 0.
out=$(hl_py <<'PY'
import json
from headless import CLIS, run_stage
lines = [
    {"type": "text", "sessionID": "ses_1", "part": {"text": "partial answer"}},
    {"type": "error", "sessionID": "ses_1", "error": {"name": "APIError"}},
]
body = "\n".join(json.dumps(l) for l in lines) + "\n"
r = run_stage("code", "P", "m", ".", budget_usd=1.0, tmp_dir=".", allowed_tools="Bash",
              runner=lambda a, c: (0, body, ""), cli=CLIS["opencode"])
print(f"status={r.status} subtype={r.subtype}")
PY
); rc=$?
check "rv1_opencode_error_event" 0 "$rc" "$out" "status=error subtype=error"

# rv1_codex_turn_failed — codex's turn.failed event fails the stage on exit 0.
out=$(hl_py <<'PY'
import json
from headless import CLIS, run_stage
lines = [
    {"type": "thread.started", "thread_id": "thr_1"},
    {"type": "item.completed", "item": {"type": "agent_message", "text": "half done"}},
    {"type": "turn.failed"},
]
body = "\n".join(json.dumps(l) for l in lines) + "\n"
r = run_stage("code", "P", "m", ".", budget_usd=1.0, tmp_dir=".", allowed_tools="Bash",
              runner=lambda a, c: (0, body, ""), cli=CLIS["codex"])
print(f"status={r.status} subtype={r.subtype}")
PY
); rc=$?
check "rv1_codex_turn_failed" 0 "$rc" "$out" "status=error subtype=error"

# rv1_failed_exit_subtype — a non-zero exit is recorded as an error subtype, not as "success".
out=$(hl_py <<'PY'
import json
from headless import CLIS, run_stage
lines = [{"type": "item.completed", "item": {"type": "agent_message", "text": "looks fine"}}]
body = "\n".join(json.dumps(l) for l in lines) + "\n"
r = run_stage("code", "P", "m", ".", budget_usd=1.0, tmp_dir=".", allowed_tools="Bash",
              runner=lambda a, c: (1, body, ""), cli=CLIS["codex"])
print(f"status={r.status} subtype={r.subtype}")
PY
); rc=$?
check "rv1_failed_exit_subtype" 0 "$rc" "$out" "status=error subtype=error"


# rv2_codex_nonfatal_error_ok — codex may emit a non-fatal `error` event (a reconnect notice) in a run that still
# succeeds; only codex's turn.failed fails a codex stage, so this stage is ok (finding 1).
out=$(hl_py <<'PY'
import json
from headless import CLIS, run_stage
lines = [
    {"type": "thread.started", "thread_id": "thr_1"},
    {"type": "error", "message": "reconnecting to the model"},
    {"type": "item.completed", "item": {"type": "agent_message", "text": "done"}},
    {"type": "turn.completed"},
]
body = "\n".join(json.dumps(l) for l in lines) + "\n"
r = run_stage("code", "P", "m", ".", budget_usd=1.0, tmp_dir=".", allowed_tools="Bash",
              runner=lambda a, c: (0, body, ""), cli=CLIS["codex"])
print(f"status={r.status} subtype={r.subtype}")
PY
); rc=$?
check "rv2_codex_nonfatal_error_ok" 0 "$rc" "$out" "status=ok subtype=success"

# rv2_deepseek_error_line_ignored — DeepSeek documents no `error` event type, so an error-typed line does not fail
# a stage whose final text arrived (finding 1).
out=$(hl_py <<'PY'
import json
from headless import CLIS, run_stage
lines = [
    {"type": "session", "sessionId": "sess-9"},
    {"type": "error", "message": "unrelated notice"},
    {"type": "final", "text": "done here"},
]
body = "\n".join(json.dumps(l) for l in lines) + "\n"
r = run_stage("code", "P", "m", ".", budget_usd=1.0, tmp_dir=".", allowed_tools="Bash",
              runner=lambda a, c: (0, body, ""), cli=CLIS["deepseek"])
print(f"status={r.status} subtype={r.subtype}")
PY
); rc=$?
check "rv2_deepseek_error_line_ignored" 0 "$rc" "$out" "status=ok subtype=success"

# rv2_claude_exit1_subtype_kept — a Claude record that exits 1 with an empty subtype keeps that subtype, so drive's
# halt message reads "exit 1" (finding 2). The override is for the non-Claude CLIs only.
out=$(hl_py <<'PY'
import json
from headless import run_stage
payload = json.dumps({"subtype": "", "result": "boom", "total_cost_usd": 0, "num_turns": 0, "session_id": "s"})
r = run_stage("code", "P", "sonnet", ".", budget_usd=1.0, tmp_dir=".", allowed_tools="Bash",
              runner=lambda a, c: (1, payload, ""))
print(f"status={r.status} subtype={r.subtype!r}")
PY
); rc=$?
check "rv2_claude_exit1_subtype_kept" 0 "$rc" "$out" "status=error subtype=''"

# ── H1 (AC1, M1): OpenCode is built without an approve-all flag; the prompt stays after `--` ──
out=$(hl_py <<'PY'
from headless import CLIS
fresh = CLIS["opencode"].build_argv("P", "m", 1.0, "/t", "Bash", None, None)
resumed = CLIS["opencode"].build_argv("P", "m", 1.0, "/t", "Bash", "ses_1", None)
ok = all("--auto" not in argv and argv[-2:] == ["--", "P"] for argv in (fresh, resumed))
print(f"no_auto={ok}")
PY
); rc=$?
check "hd_opencode_argv_no_auto" 0 "$rc" "$out" "no_auto=True"

# ── S-L (review round 1, finding 3): a codex resume keeps the reasoning-effort override ──
# sl_codex_resume_keeps_effort — the resumed argv names the session and carries the tier as the effort override.
out=$(hl_py <<'PY'
from headless import CLIS
resumed = CLIS["codex"].build_argv("P", "high", 1.0, "/t", "Bash", "thr_1", None)
ok = ("resume" in resumed and resumed[resumed.index("resume") + 1] == "thr_1"
      and resumed[resumed.index("-c") + 1] == "model_reasoning_effort=high" and "-m" not in resumed)
print("resume_effort=" + str(ok))
PY
); rc=$?
check "sl_codex_resume_keeps_effort" 0 "$rc" "$out" "resume_effort=True"
