# shellcheck shell=bash
# ── estimate-run.py: /code run options from the plan's Tasks table ──────────
# The user picks a run mode from these numbers, so a mis-parsed table or a
# parallel-safety call that misses a shared file is a wrong choice made on
# the script's word. A table it cannot read must say so (exit 2), never print
# an estimate for zero rows.
ER="$ROOT/plugins/coding-pipeline/scripts/estimate-run.py"
cat > "$W/est-plan.md" <<'MD'
## Tasks
| ID | Task | Files | Test rows | Language | Tier | Depends on |
|---|---|---|---|---|---|---|
| T1 | money | `a/money.go`, `a/money_test.go` | TestA, TestB | Go 1.26 | Backend | — |
| T2 | coupon | `b/coupon.go` | TestC | Go 1.26 | Backend | — |
| T3 | totals | `c/totals.go` | TestD | Go 1.26 | Backend | T1, T2 |
| T4 | docs | `b/coupon.go`, `docs/x.md` | TestE | Go 1.26 | Backend | — |
MD
out=$(python3 "$ER" --plan "$W/est-plan.md" 2>&1); rc=$?
check "estimate-run: parses the Tasks table" 0 "$rc" "$out" "4 rows · 5 files · 5 test rows"
# A Tasks row that does not match the header must stop the estimate, not be counted as a row.
printf '%s\n' '## Tasks' '| ID | Task | Files | Test rows | Language | Tier | Depends on |' '|---|---|---|---|---|---|---|' '| T1 | money | `a/money.go` | TestA | Go 1.26 | Backend |' > "$W/est-bad.md"
bad_out=$(python3 "$ER" --plan "$W/est-bad.md" 2>&1); bad_rc=$?
check "estimate-run: a malformed Tasks row exits 2 UNMEASURED" 2 "$bad_rc" "$bad_out" "ESTIMATE: UNMEASURED — malformed Tasks row"
check "estimate-run: lists the independent disjoint rows as parallel-safe" 0 "$rc" "$out" "Parallel-safe: T1, T2"
check "estimate-run: a row with a dependency is not parallel-safe" 0 "$rc" "$out" "T3 — depends on T1, T2"
check "estimate-run: a row sharing a file is not parallel-safe" 0 "$rc" "$out" "T4 — shares b/coupon.go with T2"
inline_row=$(printf '%s\n' "$out" | grep '^| Inline' || true)
seq_row=$(printf '%s\n' "$out" | grep '^| Sequential coders' || true)
check "estimate-run: a mode with no measured constant is labelled assumed" 0 "$rc" "$inline_row" "| assumed |"
check "estimate-run: a mode mixing measured and assumed constants is partly measured" 0 "$rc" "$seq_row" "| partly measured |"
# 4 rows × (coder 137k measured + main 5k) = 568k, spread by the measured coder range 59k–215k.
check "estimate-run: sequential range comes from the measured coder dispatch" 0 "$rc" "$seq_row" "245k–891k"
check "estimate-run: fix rounds carry the measured rework factors" 0 "$rc" "$out" "full ×1.5 measured (n=3)"
check "estimate-run: names the downstream validation cost by depth" 0 "$rc" "$out" "/validate-code — light: qa 99k · standard/full: qa + stress 184k"
# The label rule itself: measured only when every constant a mode uses is measured.
out=$(python3 - "$ER" "$W/est-plan.md" <<'PY' 2>&1
import importlib.util, sys
sys.dont_write_bytecode = True
spec = importlib.util.spec_from_file_location("er", sys.argv[1])
er = importlib.util.module_from_spec(spec)
spec.loader.exec_module(er)
er.MAIN_PER_ROW = er.Const(5_000, 2)
er.main(["--plan", sys.argv[2]])
print("BASIS-ALL-ASSUMED:", er.basis([er.Const(1, 0), er.Const(2, 0)]))
print("BASIS-ALL-MEASURED:", er.basis([er.Const(1, 1), er.Const(2, 4)]))
PY
); rc=$?
seq_row=$(printf '%s\n' "$out" | grep '^| Sequential coders' || true)
check "estimate-run: a mode whose every constant is measured is labelled measured" 0 "$rc" "$seq_row" "| measured |"
check "estimate-run: basis of all-assumed constants is assumed" 0 "$rc" "$out" "BASIS-ALL-ASSUMED: assumed"
check "estimate-run: basis of all-measured constants is measured" 0 "$rc" "$out" "BASIS-ALL-MEASURED: measured"
cat > "$W/est-bad.md" <<'MD'
| ID | Task | Files | Test rows | Language | Tier | Depends on |
|---|---|---|---|---|---|---|
| T1 | money | `a.go` | TestA | Go |
MD
out=$(python3 "$ER" --plan "$W/est-bad.md" 2>&1); rc=$?
check "estimate-run: malformed Tasks row is UNMEASURED" 2 "$rc" "$out" "malformed Tasks row"
printf '# Plan\nno tasks here\n' > "$W/est-none.md"
out=$(python3 "$ER" --plan "$W/est-none.md" 2>&1); rc=$?
check "estimate-run: plan without a Tasks table is UNMEASURED" 2 "$rc" "$out" "no Tasks table"
cat > "$W/est-dep.md" <<'MD'
| ID | Task | Files | Test rows | Language | Tier | Depends on |
|---|---|---|---|---|---|---|
| T1 | money | `a.go` | TestA | Go | Backend | T9 |
MD
out=$(python3 "$ER" --plan "$W/est-dep.md" 2>&1); rc=$?
check "estimate-run: unknown dependency is UNMEASURED" 2 "$rc" "$out" "unknown task 'T9'"
# Two coders on a directory and a file inside it, or on a glob and a file it matches, edit the
# same file in parallel; an exact string compare of the Files cells calls them disjoint.
cat > "$W/est-overlap.md" <<'MD'
| ID | Task | Files | Test rows | Language | Tier | Depends on |
|---|---|---|---|---|---|---|
| T1 | pkg | `src/` | TestA | Go | Backend | — |
| T2 | file | `./src/a.go` | TestB | Go | Backend | — |
| T3 | glob | `lib/*.go` | TestC | Go | Backend | — |
| T4 | inglob | `lib/b.go` | TestD | Go | Backend | — |
| T5 | sibling | `srcx/c.go` | TestE | Go | Backend | — |
| T6 | dirnoslash | `docs` | TestF | Go | Backend | — |
| T7 | indir | `docs/x.md` | TestG | Go | Backend | — |
| T8 | filefirst | `pkg/x.go` | TestH | Go | Backend | — |
| T9 | dirlater | `pkg/` | TestI | Go | Backend | — |
MD
out=$(python3 "$ER" --plan "$W/est-overlap.md" 2>&1); rc=$?
check "estimate-run: a file inside a claimed directory clashes (./ and trailing slash normalised)" 0 "$rc" "$out" "T2 — shares ./src/a.go with T1"
check "estimate-run: a file matched by a claimed glob clashes" 0 "$rc" "$out" "T4 — shares lib/b.go with T3"
check "estimate-run: a directory without trailing slash still contains its files" 0 "$rc" "$out" "T7 — shares docs/x.md with T6"
check "estimate-run: a directory claimed after a file inside it clashes" 0 "$rc" "$out" "T9 — shares pkg/ with T8"
check "estimate-run: a name-prefix sibling (src/ vs srcx/) stays parallel-safe" 0 "$rc" "$out" "Parallel-safe: T1, T3, T5, T6, T8"
# AC21: an (append) entry only adds lines, so two rows that share a file only as append may run
# together; a plain claim on either side of a shared file still clashes.
cat > "$W/est-append.md" <<'MD'
| ID | Task | Files | Test rows | Language | Tier | Depends on |
|---|---|---|---|---|---|---|
| T1 | a | `a.sh, pins.py (append)` | TestA | Go | Backend | — |
| T2 | b | `b.sh, pins.py (append)` | TestB | Go | Backend | — |
MD
out=$(python3 "$ER" --plan "$W/est-append.md" 2>&1); rc=$?
check "estimate-run: rows sharing a file only as append stay parallel-safe" 0 "$rc" "$out" "Parallel-safe: T1, T2"
cat > "$W/est-append.md" <<'MD'
| ID | Task | Files | Test rows | Language | Tier | Depends on |
|---|---|---|---|---|---|---|
| T1 | a | `pins.py` | TestA | Go | Backend | — |
| T2 | b | `pins.py (append)` | TestB | Go | Backend | — |
MD
out=$(python3 "$ER" --plan "$W/est-append.md" 2>&1); rc=$?
check "estimate-run: a plain claim still clashes with an append claim" 0 "$rc" "$out" "T2 — shares pins.py with T1"

# ── Run mode weighted by the main session's price (AC5, AC6) ─────────────────
# Inline runs every row's work in the main session, so it is priced at the main tier; a coder
# runs at fast. One row, 2 files, 3 tests: Inline is 36.2k main tokens, Sequential is 137k
# coder tokens plus 5k main. Weights are the dated MAIN_PRICE constant in estimate-run.py.
cat > "$W/est-one.md" <<'MD'
## Tasks
| ID | Task | Files | Test rows | Language | Tier | Depends on |
|---|---|---|---|---|---|---|
| T1 | money | `a/money.go`, `a/money_test.go` | TestA, TestB, TestC | Go 1.26 | Backend | — |
MD
cat > "$W/est-three.md" <<'MD'
## Tasks
| ID | Task | Files | Test rows | Language | Tier | Depends on |
|---|---|---|---|---|---|---|
| T1 | a | `a.go` | TestA | Go 1.26 | Backend | — |
| T2 | b | `b.go` | TestB | Go 1.26 | Backend | — |
| T3 | c | `c.go` | TestC | Go 1.26 | Backend | — |
MD
out=$(python3 "$ER" --plan "$W/est-one.md" --main-tier deep 2>&1); rc=$?
check "estimate-run: deep main session prefers a coder for one small row" 0 "$rc" "$out" "Sequential coders (recommended)"
out=$(python3 "$ER" --plan "$W/est-one.md" --main-tier standard 2>&1); rc=$?
check "estimate-run: standard main session keeps inline for one small row" 0 "$rc" "$out" "Inline (recommended)"
out=$(python3 "$ER" --plan "$W/est-three.md" --main-tier fast 2>&1); rc=$?
bad=0
[ "$rc" = 0 ] || bad=1
case "$out" in *"Inline (recommended)"*) bad=1 ;; esac
check "estimate-run: price never unlocks inline past the size rule" 0 "$bad"
out=$(python3 "$ER" --plan "$W/est-one.md" 2>&1); rc=$?
bad=0
[ "$rc" = 0 ] || bad=1
case "$out" in *"Inline (recommended)"*) ;; *) bad=1 ;; esac
case "$out" in *"price not considered"*) ;; *) bad=1 ;; esac
check "estimate-run: no main tier keeps the token rule" 0 "$bad"
out=$(python3 "$ER" --plan "$W/est-one.md" --main-tier gpt 2>&1); rc=$?
check "estimate-run: unknown main tier is a usage error" 2 "$rc" "$out" "unknown --main-tier 'gpt'"
out=$(python3 "$ER" --plan "$W/est-one.md" 2>&1); rc=$?
check "estimate-run: names the final proof dispatch" 0 "$rc" "$out" "Final proof adds at least 1 coder dispatch"

# ── Measured $ column: median code cost per run mode, from run-state.json ──
# The run-state reader is headless.load_runs, read from the working directory. A fixture
# run-state.json is written in the schema headless.py checks, so the reader is the real one.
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

mc1="$W/mc1"; mkrun "$mc1" run-a sequential '[{"cost_usd": 0.30}]' && mkrun "$mc1" run-b sequential '[{"cost_usd": 0.40}, {"stage": "validate", "cost_usd": 5.00}]'
out=$(cd "$mc1" && python3 "$ER" --plan "$W/est-plan.md" 2>&1); rc=$?
seq_row=$(printf '%s\n' "$out" | grep '^| Sequential coders' || true)
check "estimate-run: measured column from run-state" 0 "$rc" "$seq_row" '| $0.35 (n=2) |'
dash=$(printf '%s\n' "$out" | grep -E '^\| (Inline|Single coder|Parallel coders)' | grep -c '| — (n=0) |' || true)
[ "$dash" = 3 ] && pass=$((pass + 1)) || { echo "FAIL: estimate-run: measured column from run-state — other modes did not read '— (n=0)' ($dash of 3)"; fail=1; }

mc0="$W/mc0"; mkdir -p "$mc0"
out=$(cd "$mc0" && python3 "$ER" --plan "$W/est-plan.md" 2>&1); rc=$?
check "estimate-run: measured column absent runs" 0 "$rc" "$out" "| Mode | Coder dispatches | Tokens | Basis | Measured $ | Notes |"
dash=$(printf '%s\n' "$out" | grep -E '^\| (Inline|Single coder|Sequential coders|Parallel coders)' | grep -c '| — (n=0) |' || true)
[ "$dash" = 4 ] && pass=$((pass + 1)) || { echo "FAIL: estimate-run: measured column absent runs — rows not all '— (n=0)' ($dash of 4)"; fail=1; }

# ── estimate-run.py --guides: guide token cost, measured from the files ──────
# The devkit's guide-cost measurement. A fixture tree with files of a
# known size pins the arithmetic (360 chars = 100 tokens at 3.6 chars/token); the
# real tree pins the dispatch graph to files that exist, so a renamed agent or
# reference fails here instead of being counted as zero.
gr="$W/guides/plugins/coding-pipeline"
mk_guide() { mkdir -p "$(dirname "$1")"; python3 -c "import sys; open(sys.argv[1],'w').write('x' * int(sys.argv[2]))" "$1" "$2"; }
for f in STANDARDS.md agents/coder.md agents/coder-backend.md agents/qa.md agents/stress.md agents/reviewer.md \
         agents/plan-reviewer.md agents/bug-investigator.md references/languages/go.md \
         skills/map/references/map-procedure.md skills/planning/SKILL.md skills/code/SKILL.md \
         skills/validate-code/SKILL.md skills/bugfix/SKILL.md; do mk_guide "$gr/$f" 360; done
mk_guide "$W/guides/plugins/pr-workflow/skills/review-code/SKILL.md" 360
out=$(python3 "$ER" --guides --root "$gr" 2>&1); rc=$?
check "estimate-run --guides: always-on STANDARDS.md is counted per session" 0 "$rc" "$out" "| STANDARDS.md (every session) | 100 |"
check "estimate-run --guides: a skill's total is its SKILL.md plus each dispatch's guides" 0 "$rc" "$out" "| /validate-code (full depth) | 100 | 2 | 400 | 500 |"
check "estimate-run --guides: a dispatch's guides sum every file it loads" 0 "$rc" "$out" "| coder (core + backend overlay + one language file) | 400 |"
python3 "$ER" --guides --root "$gr" --json > "$W/guides-before.json" 2>&1
mk_guide "$gr/STANDARDS.md" 720
out=$(python3 "$ER" --guides --root "$gr" --baseline "$W/guides-before.json" 2>&1); rc=$?
check "estimate-run --guides: baseline delta is printed" 0 "$rc" "$out" "| always-on / session | 100 | 200 | +100 |"
rm -f "$gr/agents/qa.md"
out=$(python3 "$ER" --guides --root "$gr" 2>&1); rc=$?
check "estimate-run --guides: a missing guide is UNMEASURED, never counted as zero" 2 "$rc" "$out" "agents/qa.md"
# Flat install: ~/.claude/devkit holds STANDARDS.md; agents, references and skills sit one level up.
fl="$W/flat/.claude"
mk_guide "$fl/devkit/STANDARDS.md" 360
for f in agents/coder.md agents/coder-backend.md agents/qa.md agents/stress.md agents/reviewer.md \
         agents/plan-reviewer.md agents/bug-investigator.md references/languages/go.md \
         skills/map/references/map-procedure.md skills/planning/SKILL.md skills/code/SKILL.md \
         skills/validate-code/SKILL.md skills/bugfix/SKILL.md skills/review-code/SKILL.md; do mk_guide "$fl/$f" 360; done
out=$(python3 "$ER" --guides --root "$fl/devkit" 2>&1); rc=$?
check "estimate-run --guides: resolves a flat install's layout" 0 "$rc" "$out" "| /review-code | 100 | 1 | 300 | 400 |"
out=$(python3 "$ER" --guides 2>&1); rc=$?
check "estimate-run --guides: every guide in the real dispatch graph exists" 0 "$rc" "$out" "| STANDARDS.md (every session) |"

# ── estimate-run.py --guides --check: each guide judged on its own size against its budget ──
# CI's growth gate. A guide that grows past its row fails; a row that is missing, or a table
# that is absent, reads as UNMEASURED (exit 2) — never as a pass. Fixtures hold every graph
# file, empty except the ones a case sizes, so only the named file moves the number.
GCK="$W/gcheck/plugins/coding-pipeline"
GCK_GRAPH="STANDARDS.md agents/coder.md agents/coder-backend.md agents/qa.md agents/stress.md agents/reviewer.md agents/plan-reviewer.md agents/bug-investigator.md references/languages/go.md skills/map/references/map-procedure.md skills/planning/SKILL.md skills/code/SKILL.md skills/validate-code/SKILL.md skills/bugfix/SKILL.md"
mk_gck() {  # mk_gck <claude-chars> <coder-chars> — the whole graph, two files sized, the rest empty
    local x
    rm -rf "$W/gcheck"
    for x in $GCK_GRAPH; do mk_guide "$GCK/$x" 0; done
    mk_guide "$W/gcheck/plugins/pr-workflow/skills/review-code/SKILL.md" 0
    mk_guide "$GCK/STANDARDS.md" "$1"
    mk_guide "$GCK/agents/coder.md" "$2"
}
mk_budgets() {  # mk_budgets <file> <default> [<plugin/rel>=<budget>|omit ...] — a budget table over the graph
    local f="$1" d="$2" x k pair val
    shift 2
    { printf '# Thresholds\n\n## Guide budgets\n\n| Guide | Budget (tokens) |\n|---|---:|\n'
      for x in $GCK_GRAPH pr-workflow/skills/review-code/SKILL.md; do
          case "$x" in pr-workflow/*) k="$x" ;; *) k="coding-pipeline/$x" ;; esac
          val="$d"
          for pair in "$@"; do
              [ "${pair%%=*}" = "$k" ] && val="${pair#*=}"
          done
          [ "$val" = omit ] || printf '| %s | %s |\n' "$k" "$val"
      done; } > "$f"
}
GCKB="$W/gcheck-budgets"
mkdir -p "$GCKB"
mk_gck 360 360
out=$(python3 "$ER" --guides --root "$GCK" 2>&1); rc=$?
check "estimate-run: dispatch totals include STANDARDS.md" 0 "$rc" "$out" "| coder (core + backend overlay + one language file) | 200 |"
mk_gck 360 360; mk_budgets "$GCKB/ok.md" 1000
out=$(python3 "$ER" --guides --check --root "$GCK" --budgets "$GCKB/ok.md" 2>&1); rc=$?
check "estimate-run: check passes within budget" 0 "$rc" "$out" "GUIDES: within budget (15 guides)"
# One check covers the over-budget path: the named file fails with exit 1, and a file within its row stays silent.
mk_gck 360 720; mk_budgets "$GCKB/tight.md" 1000 coding-pipeline/agents/coder.md=100
out=$(python3 "$ER" --guides --check --root "$GCK" --budgets "$GCKB/tight.md" 2>&1); rc=$?
bad=0
[ "$rc" = 1 ] || bad=1
case "$out" in *"GUIDES: OVER BUDGET — coding-pipeline/agents/coder.md 200 > 100"*) ;; *) bad=1 ;; esac
case "$out" in *"STANDARDS.md 100 >"*) bad=1 ;; esac
check "estimate-run: check fails over budget" 0 "$bad"
mk_gck 3600 360; mk_budgets "$GCKB/own.md" 1100 coding-pipeline/agents/coder.md=150
out=$(python3 "$ER" --guides --check --root "$GCK" --budgets "$GCKB/own.md" 2>&1); rc=$?
check "estimate-run: check judges own file size, not dispatch total" 0 "$rc" "$out" "GUIDES: within budget"
mk_gck 360 360; mk_budgets "$GCKB/noqa.md" 1000 coding-pipeline/agents/qa.md=omit
out=$(python3 "$ER" --guides --check --root "$GCK" --budgets "$GCKB/noqa.md" 2>&1); rc=$?
check "estimate-run: graph file without budget is unmeasured" 2 "$rc" "$out" "GUIDES: UNMEASURED — no budget for coding-pipeline/agents/qa.md"
printf '# Thresholds\n\n## Limits\n\n| Thing | Limit |\n|---|---|\n' > "$GCKB/none.md"
out=$(python3 "$ER" --guides --check --root "$GCK" --budgets "$GCKB/none.md" 2>&1); rc=$?
check "estimate-run: check unmeasured without table" 2 "$rc" "$out" "GUIDES: UNMEASURED — no ## Guide budgets table in"
# real tree within budget — the shipped guides against the shipped table; CI's growth gate on the real files.
out=$(python3 "$ER" --guides --check --root "$ROOT/plugins/coding-pipeline" 2>&1); rc=$?
check "estimate-run: real tree within budget" 0 "$rc" "$out" "GUIDES: within budget"
# retro: budget rule and prune category — /retro may not grow a guide past its row, and must
# either propose a Prune candidate or say what it checked for none.
RETRO="$ROOT/plugins/devtools/skills/retro/SKILL.md"
rb=0
grep -qF -- '--guides --check' "$RETRO" || rb=1
grep -qF -- '--baseline' "$RETRO" || rb=1
grep -qw -- 'Prune' "$RETRO" || rb=1
grep -qw -- 'net' "$RETRO" || rb=1
check "retro: budget rule and prune category" 0 "$rb"
# thresholds: guide budgets table — the table holds a row for each file /retro edits outside the graph.
TH="$ROOT/plugins/coding-pipeline/references/thresholds.md"
tb=0
for g in 'coding-pipeline/agents/coder-frontend.md' 'coding-pipeline/skills/map/SKILL.md' 'devtools/skills/retro/SKILL.md'; do
    grep -qF -- "| $g |" "$TH" || tb=1
done
check "thresholds: guide budgets table" 0 "$tb"

