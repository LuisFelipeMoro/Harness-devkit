#!/usr/bin/env bash
# The arithmetic half of the Verdict agent.
#
# Hard-gate check, weighted score and threshold lookup are a table and three
# multiplications. Spending a sonnet dispatch on them buys nothing and costs a
# chance to get the arithmetic wrong — which is the one failure mode a verdict
# cannot afford, because nobody downstream re-checks it.
#
# What this does NOT do is the Verdict Self-Check: whether each PASS is backed by
# a named artifact, whether every AC is accounted for, whether findings came from
# an agent other than the author. That is judgment and stays with the agent, which
# now reads this output instead of re-deriving it.
#
# Thresholds come from references/thresholds.md — change them there, not here.
#
# Usage (one mode is mandatory; a call without one is usage, exit 2):
#
#   verdict.sh --no-review --stress S --qa Q [--critical-security N] [--critical-other N] \
#              [--hard-gate-fail "name,name"] [--reviewer-block]
#     /validate-code: Stress 35% + QA 30% renormalised over 65; Stress floor
#     applies; --review and --roster are rejected (the review is /review-code's gate).
#
#   verdict.sh --no-review --no-stress --qa Q [...]
#     /validate-code at light depth (classify-diff: no Stress trigger, <= 2 source
#     files): QA 30% renormalised over 30 — stress was not dispatched, so no stress
#     score is accepted or invented and the Stress floor has no lens to apply to.
#
#   verdict.sh --roster cosmetic --classify-exit N [--hard-gate-fail ...] [...]
#     /validate-code at cosmetic depth: gates only, no score flags.
#     --classify-exit is mandatory; non-zero is always NOT READY.
set -u

stress=""; qa=""; review=""
crit_sec=0; crit_other=0; gate_fail=""; blocked=0
roster=""; classify_exit=""; no_review=0; no_stress=0

while [ $# -gt 0 ]; do
    case "$1" in
        --review)            review="$2"; shift 2 ;;
        --stress)            stress="$2"; shift 2 ;;
        --qa)                qa="$2"; shift 2 ;;
        --critical-security) crit_sec="$2"; shift 2 ;;
        --critical-other)    crit_other="$2"; shift 2 ;;
        --hard-gate-fail)    gate_fail="$2"; shift 2 ;;
        --reviewer-block)    blocked=1; shift ;;
        --roster)            roster="$2"; shift 2 ;;
        --classify-exit)     classify_exit="$2"; shift 2 ;;
        --no-review)         no_review=1; shift ;;
        --no-stress)         no_stress=1; shift ;;
        *) echo "unknown arg: $1" >&2; exit 2 ;;
    esac
done

usage() {
    echo "usage: verdict.sh --no-review --stress N --qa N [...]" >&2
    echo "       verdict.sh --no-review --no-stress --qa N [...]" >&2
    echo "       verdict.sh --roster cosmetic --classify-exit N [...]" >&2
    exit 2
}

valid_score() {
    case "$1" in
        ''|*[!0-9.]*|*.*.*|.) return 1 ;;
        *) return 0 ;;
    esac
}

if [ "$no_stress" = 1 ] && [ "$no_review" != 1 ]; then usage; fi

if [ "$no_review" = 1 ]; then
    # /validate-code: the review lens belongs to /review-code, a separate skill.
    if [ -n "$roster" ] || [ -n "$review" ] || [ -z "$qa" ]; then usage; fi
    if [ "$no_stress" = 1 ]; then
        [ -z "$stress" ] || usage
    else
        [ -n "$stress" ] || usage
        valid_score "$stress" || usage
    fi
    valid_score "$qa" || usage
elif [ "$roster" = cosmetic ]; then
    case "$classify_exit" in
        ''|*[!0-9]*) usage ;;
    esac
    if [ -n "$review" ] || [ -n "$stress" ] || [ -n "$qa" ]; then usage; fi
else
    usage
fi

python3 - "$stress" "$qa" "$crit_sec" "$crit_other" "$gate_fail" "$blocked" "$classify_exit" "$no_review" "$no_stress" <<'PY'
import sys


def classify_verdict(score, crit_other, reasons):
    """Shared by the --no-review paths — thresholds.md — Scores."""
    if reasons:
        return "NOT READY"
    if score >= 8.0 and crit_other == 0:
        return "PRODUCTION READY"
    if score >= 6.5 and crit_other <= 1:
        reasons.append(f"overall {score:.2f}" + (f" with {crit_other} non-security CRITICAL" if crit_other else ""))
        return "READY WITH CONDITIONS"
    reasons.append(f"{crit_other} non-security CRITICAL issues")
    return "NOT READY"


def hard_reasons(gate_fail, crit_sec):
    """Blocking regardless of score — shared by every path. thresholds.md — Hard gates."""
    reasons = []
    if gate_fail:
        reasons.append("hard gate FAIL: " + ", ".join(g.strip() for g in gate_fail))
    if crit_sec > 0:
        reasons.append(f"{crit_sec} unmitigated CRITICAL security issue(s)")
    return reasons


def floor_reasons(lenses):
    """Story floor: the average can hide one failing lens. lenses = [(name, score or None)]."""
    return [f"{name} {v} below story floor 7" for name, v in lenses if v is not None and v < 7]


def scored_verdict(score, lenses, gate_fail, crit_sec, crit_other):
    """--no-review: hard reasons, overall floor, lens floors, then classify."""
    reasons = hard_reasons(gate_fail, crit_sec)
    score = round(score, 2)  # classify on the figure that is printed, not on float noise
    if score < 6.5:
        reasons.append(f"overall {score:.2f} < 6.5")
    reasons += floor_reasons(lenses)
    return classify_verdict(score, crit_other, reasons), reasons


def finish(verdict, reasons):
    for r in reasons:
        print(f"  - {r}")
    print()
    print("Computed from thresholds.md. The agent still owes the Verdict Self-Check:")
    print("  Evidence · Traceability · Independence · Residual risk · Actionability (1-5 each).")
    sys.exit(0 if verdict == "PRODUCTION READY" else 1)


stress_s, qa_s = sys.argv[1:3]
crit_sec, crit_other = int(sys.argv[3]), int(sys.argv[4])
gate_fail = [g for g in sys.argv[5].split(",") if g.strip()]
blocked = sys.argv[6] == "1"
classify_exit_s = sys.argv[7]
no_review = sys.argv[8] == "1"
no_stress = sys.argv[9] == "1"

if no_review:
    # references/thresholds.md — Scores, without the Review lens: Stress 35 and QA 30
    # renormalised over 65, so the code verdict neither waits for nor invents a review.
    # --no-stress (light depth): QA 30 renormalised over 30 — the lens that was
    # not dispatched contributes nothing, rather than a score nobody produced.
    stress = None if no_stress else float(stress_s)
    qa = float(qa_s)
    score = qa if no_stress else (stress * 0.35 + qa * 0.30) / 0.65
    if blocked:
        score = min(score, 5.0)
    verdict, reasons = scored_verdict(score, [("Stress", stress)], gate_fail, crit_sec, crit_other)
    print(f"VERDICT: {verdict}")
    if verdict != "NOT READY" or not gate_fail:
        if stress is None:
            print(f"Overall Score: {score:.2f}/10  (QA {qa} x30%, renormalised — no review or stress lens)")
        else:
            print(f"Overall Score: {score:.2f}/10  (Stress {stress} x35% · QA {qa} x30%, renormalised — no review lens)")
    finish(verdict, reasons)

# ── cosmetic roster — references/thresholds.md — Roster ───────────────────
# No lens exists to average — a gate failure or an unverified roster is
# the only way a cosmetic story is anything but PRODUCTION READY.
classify_exit = int(classify_exit_s)
reasons = []
if classify_exit != 0:
    reasons.append(f"roster not verified (classify-diff exit {classify_exit})")
reasons += hard_reasons(gate_fail, crit_sec)

verdict = "NOT READY" if reasons else "PRODUCTION READY"
print(f"VERDICT: {verdict}")
print("Overall Score: n/a (cosmetic — gates only)")
for r in reasons:
    print(f"  - {r}")
sys.exit(0 if verdict == "PRODUCTION READY" else 1)
PY
