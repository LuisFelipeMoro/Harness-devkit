# shellcheck shell=bash
# ── verdict.sh: a call needs a mode; a malformed score is usage, not a traceback ──
out=$(bash "$V/verdict.sh" --stress 8 --qa 8 2>&1); rc=$?
check "verdict: a call without a mode is refused as usage" 2 "$rc" "$out" "usage"
bash "$V/verdict.sh" --no-review --stress 1.2.3 --qa 9 >/dev/null 2>&1; rc=$?
check "verdict: malformed score is a usage error, not a traceback" 2 "$rc"

# ── verdict.sh --no-review: /validate-code's verdict stands without a review score ──
# /review-pr is a separate skill with its own pass/block, so the code verdict renormalises
# Stress and QA instead of waiting for — or inventing — a reviewer score.
out=$(bash "$V/verdict.sh" --no-review --stress 9 --qa 9 2>&1); rc=$?
check "verdict: no-review with qa and stress over floor is PRODUCTION READY" 0 "$rc" "$out" "Overall Score: 9.00/10"
out=$(bash "$V/verdict.sh" --no-review --stress 10 --qa 6 2>&1); rc=$?
check "verdict: no-review renormalises stress 35 and qa 30 over 65" 0 "$rc" "$out" "Overall Score: 8.15/10"
out=$(bash "$V/verdict.sh" --no-review --stress 6.9 --qa 10 2>&1); rc=$?
check "verdict: no-review keeps the stress floor" 1 "$rc" "$out" "below story floor"
out=$(bash "$V/verdict.sh" --no-review --stress 9 --qa 9 --hard-gate-fail lint 2>&1); rc=$?
check "verdict: no-review hard gate fail is NOT READY" 1 "$rc" "$out" "hard gate FAIL: lint"
bash "$V/verdict.sh" --no-review --review 9 --stress 9 --qa 9 >/dev/null 2>&1; rc=$?
check "verdict: no-review rejects a review score" 2 "$rc"
bash "$V/verdict.sh" --no-review --stress 9 >/dev/null 2>&1; rc=$?
check "verdict: no-review without qa is usage" 2 "$rc"
bash "$V/verdict.sh" --no-review --qa 9 >/dev/null 2>&1; rc=$?
check "verdict: no-review without stress or --no-stress is usage" 2 "$rc"

# ── verdict.sh --no-review --no-stress: /validate-code at light depth ──────────
# classify-diff found no Stress trigger in a ≤ 2-file change, so stress is not
# dispatched; the score is QA alone (30 renormalised over 30), never a stress score
# nobody produced, and the stress floor has no lens to apply to.
out=$(bash "$V/verdict.sh" --no-review --no-stress --qa 9 2>&1); rc=$?
check "verdict: no-stress scores qa alone" 0 "$rc" "$out" "Overall Score: 9.00/10"
check "verdict: no-stress says which lenses are absent" 0 "$rc" "$out" "no review or stress lens"
out=$(bash "$V/verdict.sh" --no-review --no-stress --qa 7.5 2>&1); rc=$?
check "verdict: no-stress below 8 is READY WITH CONDITIONS" 1 "$rc" "$out" "Overall Score: 7.50/10"
out=$(bash "$V/verdict.sh" --no-review --no-stress --qa 9 --hard-gate-fail lint 2>&1); rc=$?
check "verdict: no-stress hard gate fail is NOT READY" 1 "$rc" "$out" "hard gate FAIL: lint"
out=$(bash "$V/verdict.sh" --no-review --no-stress --qa 9 --critical-security 1 2>&1); rc=$?
check "verdict: no-stress unmitigated CRITICAL security is NOT READY" 1 "$rc" "$out" "VERDICT: NOT READY"
bash "$V/verdict.sh" --no-review --no-stress --stress 9 --qa 9 >/dev/null 2>&1; rc=$?
check "verdict: no-stress rejects a stress score" 2 "$rc"
bash "$V/verdict.sh" --no-stress --stress 8 --qa 8 >/dev/null 2>&1; rc=$?
check "verdict: no-stress without no-review is usage, never silently ignored" 2 "$rc"
bash "$V/verdict.sh" --no-review --no-stress >/dev/null 2>&1; rc=$?
check "verdict: no-stress without qa is usage" 2 "$rc"

# AC22: classify on the 2-decimal score that is printed — (8*0.35+8*0.30)/0.65 is 7.999999999999998 as a float
out=$(bash "$V/verdict.sh" --no-review --stress 8 --qa 8 2>&1); rc=$?
check "verdict: equal scores at the bar are production ready" 0 "$rc" "$out" "VERDICT: PRODUCTION READY"
out=$(bash "$V/verdict.sh" --no-review --stress 8 --qa 7.9 2>&1); rc=$?
check "verdict: just under the bar stays conditional" 1 "$rc" "$out" "VERDICT: READY WITH CONDITIONS"

# verdict: unknown roster value is usage
bash "$V/verdict.sh" --roster huge --classify-exit 0 >/dev/null 2>&1; rc=$?
check "verdict: unknown roster value is usage" 2 "$rc"

# ── verdict.sh --roster cosmetic / --classify-exit (D2) ────────────────

out=$(bash "$V/verdict.sh" --roster cosmetic --classify-exit 0 2>&1); rc=$?
check "verdict: cosmetic gates-only passes" 0 "$rc" "$out" "n/a (cosmetic — gates only)"

out=$(bash "$V/verdict.sh" --roster cosmetic --classify-exit 0 --hard-gate-fail lint 2>&1); rc=$?
check "verdict: cosmetic with gate fail is NOT READY" 1 "$rc" "$out" "hard gate FAIL: lint"

out=$(bash "$V/verdict.sh" --roster cosmetic --classify-exit 0 --review 9 2>&1); rc=$?
check "verdict: cosmetic rejects a score" 2 "$rc"

out=$(bash "$V/verdict.sh" --roster cosmetic --classify-exit 1 2>&1); rc=$?
check "verdict: unverified roster is NOT READY" 1 "$rc" "$out" "roster not verified (classify-diff exit 1)"

bash "$V/verdict.sh" --roster cosmetic >/dev/null 2>&1; rc=$?
check "verdict: roster requires classify-exit" 2 "$rc"

# ── verdict.sh: the three live v3 modes are unchanged ──────────────────────
# Expected exit codes and stdout are the v3.6.0 output (commit bc82a8c), hard-coded
# here — the old script is not run inside the test. Any drift in exit or stdout fails.
v3vd_want_1='VERDICT: PRODUCTION READY
Overall Score: 8.46/10  (Stress 8.0 x35% · QA 9.0 x30%, renormalised — no review lens)

Computed from thresholds.md. The agent still owes the Verdict Self-Check:
  Evidence · Traceability · Independence · Residual risk · Actionability (1-5 each).'
v3vd_want_2='VERDICT: READY WITH CONDITIONS
Overall Score: 7.00/10  (QA 7.0 x30%, renormalised — no review or stress lens)
  - overall 7.00

Computed from thresholds.md. The agent still owes the Verdict Self-Check:
  Evidence · Traceability · Independence · Residual risk · Actionability (1-5 each).'
v3vd_want_3='VERDICT: PRODUCTION READY
Overall Score: n/a (cosmetic — gates only)'
v3vd_want_4='VERDICT: NOT READY
Overall Score: n/a (cosmetic — gates only)
  - hard gate FAIL: lint'
v3vd_bad=0
v3vd_mode() {  # v3vd_mode <want-exit> <want-stdout> <verdict.sh args...>
    local v3vd_want_rc="$1" v3vd_want_out="$2" v3vd_got_out v3vd_got_rc
    shift 2
    v3vd_got_out=$(bash "$V/verdict.sh" "$@" 2>&1); v3vd_got_rc=$?
    if [ "$v3vd_got_rc" != "$v3vd_want_rc" ] || [ "$v3vd_got_out" != "$v3vd_want_out" ]; then
        v3vd_bad=$((v3vd_bad + 1))
        echo "  v3 mode drift: verdict.sh $* — exit $v3vd_got_rc (want $v3vd_want_rc)"
        printf '%s\n' "$v3vd_got_out" | sed 's/^/    got: /'
    fi
}
v3vd_mode 0 "$v3vd_want_1" --no-review --stress 8 --qa 9
v3vd_mode 1 "$v3vd_want_2" --no-review --no-stress --qa 7
v3vd_mode 0 "$v3vd_want_3" --roster cosmetic --classify-exit 0
v3vd_mode 1 "$v3vd_want_4" --roster cosmetic --classify-exit 0 --hard-gate-fail lint
check "verdict: the three v3 modes are unchanged" 0 "$v3vd_bad"

