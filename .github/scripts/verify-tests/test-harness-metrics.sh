# shellcheck shell=bash
# ── harness-metrics.py: the five Harness health signals, counted where they can be ──
mkrun() {  # mkrun <repo> <slug> <mode> <json list of stage overrides> — writes docs/plans/<slug>/run-state.json
    mkdir -p "$1/docs/plans/$2" || return 1
    python3 - "$1/docs/plans/$2/run-state.json" "$3" "$4" <<'PY'
import datetime, json, os, sys
path, mode, overrides = sys.argv[1], sys.argv[2], json.loads(sys.argv[3])
now = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
base_stage = dict(stage="code", status="ok", exit_code=0, subtype="success", model="sonnet", cost_usd=0.0,
                  input_tokens=0, output_tokens=0, cache_read=0, cache_creation=0, turns=1,
                  session_id="s", sentinel=None, wall_s=1, finished_at=now)
stages = [{**base_stage, **o} for o in overrides]
slug = os.path.basename(os.path.dirname(path))
state = dict(schema=1, plan=f"docs/plans/{slug}/plan.md", slug=slug, branch=f"feat/{slug}", base="main",
             mode=mode, stages=stages, status="done", stop_reason=None)
with open(path, "w", encoding="utf-8") as fh:
    json.dump(state, fh)
PY
}
# A diagnostic a human reads quarterly, never a gate. What matters here is that a count
# is a count of the reference's own definition, and that a signal the artifacts cannot
# answer says "needs judgement" instead of printing a number nobody measured.
HM="$ROOT/plugins/coding-pipeline/scripts/harness-metrics.py"
hm="$W/hm-repo"
mkdir -p "$hm" && cd "$hm" || exit
g() { git -c user.email=t@t -c user.name=t "$@"; }
git init -q -b main
mkdir -p src docs/plans/cart
printf 'package a\n' > src/a.go
cat > docs/plans/cart/plan.md <<'MD'
# Plan — cart
## Requirements & ACs
- AC1 — total is the sum of line prices
- AC2 — an empty cart totals zero
## Test Case table
| Test Name | Input / Precondition | Expected Observable Result | AC | Why It Matters | Falsified By |
|---|---|---|---|---|---|
| `TestTotalSums` | two lines | 3 | AC1 | money | drop the add |
| `TestEmptyIsZero` | no lines | 0 | AC2 | money | return 1 |
## Review log
- round 1: 8/10
MD
g add -A && g commit -q -m "chore: plan"
hm_base=$(git rev-parse HEAD)
git checkout -q -b feat/cart
sed -i.bak 's/^- AC2 — an empty cart totals zero/- AC2 — an empty cart totals 0/' docs/plans/cart/plan.md && rm -f docs/plans/cart/plan.md.bak
g commit -q -am "docs: AC2 wording before any code"
printf 'package a\nfunc A() {}\n' > src/a.go; printf 'package a\n' > src/b.go
g add -A && g commit -q -m "feat(cart): totals"
printf 'package a\nfunc B() {}\n' > src/b.go
g commit -q -am "fix(cart): b on the branch"
sed -i.bak 's/^- AC1 — total is the sum of line prices/- AC1 — total is the sum of line prices, rounded half-even/' docs/plans/cart/plan.md && rm -f docs/plans/cart/plan.md.bak
g commit -q -am "docs: AC1 changed after code"
printf -- '- round 2: 9/10\n' >> docs/plans/cart/plan.md
g commit -q -am "docs: review log only"
cat > docs/plans/cart/evidence.md <<'MD'
## T1
TestTotalSums ← broke src/a.go:2 → FAILED: expected 3 got 2 → restored → GREEN
Gap found: rounding mode was not in the table
Gap found: none
MD
g add -A && g commit -q -m "docs: evidence"
git checkout -q main
g merge -q --no-ff -m "Merge branch 'feat/cart'" feat/cart
printf 'package a\nfunc A() { _ = 1 }\n' > src/a.go
g commit -q -am "fix(cart): total after the merge"
printf 'x\n' > other.txt; g add other.txt; g commit -q -m "fix: unrelated file"
printf 'tmp\n' > tmp.txt; g add tmp.txt; g commit -q -m "chore: tmp"
g revert --no-edit HEAD >/dev/null
cat > PROGRESS.md <<'MD'
# PROGRESS
## Done
- [cart] T1 — CI green
## Failed
- [cart] pre-push coverage gate failed at 80%
- [cart] unit test flaked locally
- [cart] CI lint job failed on unused import
## Next
- [cart] nothing
MD
out=$(python3 "$HM" --base "$hm_base" 2>&1); rc=$?
check "harness-metrics: rework counts files touched by 2+ commits" 0 "$rc" "$out" "4 file(s) touched by 2+ commits"
check "harness-metrics: rework counts fix commits that touch a merged feature's files" 0 "$rc" "$out" "1 fix commit(s) after a feature merge"
check "harness-metrics: rework counts reverts" 0 "$rc" "$out" "1 revert(s)"
check "harness-metrics: question timing counts only AC edits after code started" 0 "$rc" "$out" "1 AC edit(s) after code started"
check "harness-metrics: question timing counts Gap found lines that are not none" 0 "$rc" "$out" "1 Gap found"
check "harness-metrics: sensor escape counts Failed entries caught at pre-push or CI" 0 "$rc" "$out" "2 of 3 Failed entries"
check "harness-metrics: test honesty counts rows without valid falsification evidence" 0 "$rc" "$out" "1 of 2 Test Case rows"
check "harness-metrics: scope creep is judgement, not a guessed number" 0 "$rc" "$out" "| Scope creep | n/a — needs judgement:"
check "harness-metrics: says it is a diagnostic, never a gate" 0 "$rc" "$out" "diagnostics, never gates"
rm -f PROGRESS.md
out=$(python3 "$HM" --base "$hm_base" 2>&1); rc=$?
check "harness-metrics: no PROGRESS.md leaves sensor escape to judgement" 0 "$rc" "$out" "| Sensor escape | n/a — needs judgement:"
# T7 / AC9: sensor escape counts `- Failed:` bullets in `## [` entries (a "none" label is not a failure)
# and still reads a legacy `## Failed` section. Each fixture carries only the shape its row names.
cat > PROGRESS.md <<'MD'
# PROGRESS
## Done
## [cart] T1 — pre-push caught it
- Failed: pre-push dup-gate red
## [cart] T2 — clean
- Failed: none
MD
out=$(python3 "$HM" --base "$hm_base" 2>&1); rc=$?
check "harness-metrics: sensor escape counts Failed bullets in entries" 0 "$rc" "$out" "1 of 1 Failed entries"
cat > PROGRESS.md <<'MD'
# PROGRESS
## Done
- [cart] T1 — CI green
## Failed
- [cart] CI lint job failed on unused import
MD
out=$(python3 "$HM" --base "$hm_base" 2>&1); rc=$?
check "harness-metrics: sensor escape still reads a Failed section" 0 "$rc" "$out" "1 of 1 Failed entries"
rm -f PROGRESS.md
cd - >/dev/null || exit
mkdir -p "$W/hm-not-git"
out=$(cd "$W/hm-not-git" && GIT_CEILING_DIRECTORIES="$W" python3 "$HM" 2>&1); rc=$?
check "harness-metrics: outside a git repository is UNMEASURED" 2 "$rc" "$out" "not a git repository"

# ── Cache hit row: prefix stability over the run-state stages in the window ──
hmc1="$W/hmc1"; mkdir -p "$hmc1" && (cd "$hmc1" && git init -q -b main && git -c user.email=t@t -c user.name=t commit -q --allow-empty -m base)
mkrun "$hmc1" run-c sequential '[{"input_tokens": 10, "cache_read": 900, "cache_creation": 90}]'
out=$(cd "$hmc1" && python3 "$HM" 2>&1); rc=$?
check "harness-metrics: cache hit from run-state" 0 "$rc" "$out" "| Cache hit (driven stages) | 90.0% (n=1 stages) |"
hmc0="$W/hmc0"; mkdir -p "$hmc0" && (cd "$hmc0" && git init -q -b main && git -c user.email=t@t -c user.name=t commit -q --allow-empty -m base)
out=$(cd "$hmc0" && python3 "$HM" 2>&1); rc=$?
check "harness-metrics: cache hit no runs" 0 "$rc" "$out" "| Cache hit (driven stages) | n/a — no driven runs |"

