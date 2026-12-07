# shellcheck shell=bash
# ── drive: refusals before any stage, and --resume-from state ───────────────
HL_DIR="$ROOT/plugins/coding-pipeline/scripts"
hl_py() {  # hl_py — reads a snippet on stdin; headless.py is importable from HL_DIR
    PYTHONDONTWRITEBYTECODE=1 python3 -c 'import sys; sys.path.insert(0, sys.argv[1]); exec(sys.stdin.read())' "$HL_DIR" 2>&1
}
br_py() {  # br_py <root> — snippet on stdin; run.py is loaded by file path
    PYTHONDONTWRITEBYTECODE=1 python3 -c 'import sys; exec(sys.stdin.read())' "$1" 2>&1
}
# drive.py runs in temp git repos. `claude` is a fake on PATH that leaves a
# marker if it is ever called, so "no runner call" is observed, not assumed.
# DR_RC is 99 when the marker exists, so a refused row that called claude fails.
DR_PY="$ROOT/plugins/coding-pipeline/scripts/drive.py"
DR_BIN="$W/drive-bin"
mkdir -p "$DR_BIN"
printf '#!/usr/bin/env bash\ntouch "$DRIVE_MARK"\nexit 9\n' > "$DR_BIN/claude"
chmod +x "$DR_BIN/claude"

dr_repo() {  # dr_repo <dir> <branch> — a repo with one commit on <branch>
    mkdir -p "$1" && cd "$1" || exit
    git init -q -b "$2"
    # drive.py commits with the repo's own identity; a CI runner has none, so the fixture sets one.
    git config user.email t@t
    git config user.name t
    printf 'base\n' > base.txt
    git -c user.email=t@t -c user.name=t add base.txt
    git -c user.email=t@t -c user.name=t commit -q -m base
    cd - >/dev/null || exit
}
dr_plan() {  # dr_plan <repo> <slug> <status> — an untracked plan under docs/plans/<slug>/
    mkdir -p "$1/docs/plans/$2"
    printf '# Plan — fixture\n\nStatus: %s · Branch: feat/x\n' "$3" > "$1/docs/plans/$2/plan.md"
}
dr_go() {  # dr_go <repo> <drive args...> — sets DR_OUT and DR_RC
    local repo="$1" mark="$W/claude-called"
    shift
    rm -f "$mark"
    DR_OUT=$(cd "$repo" && PYTHONDONTWRITEBYTECODE=1 DRIVE_MARK="$mark" PATH="$DR_BIN:$PATH" \
        python3 "$DR_PY" "$@" 2>&1); DR_RC=$?
    [ -e "$mark" ] && DR_RC=99
    return 0
}

r="$W/dr-draft"; dr_repo "$r" feat/x; dr_plan "$r" alpha draft
dr_go "$r" --plan docs/plans/alpha/plan.md
check "drive: refuses unapproved plan" 2 "$DR_RC" "$DR_OUT" "drive: REFUSED — plan Status is 'draft'"

r="$W/dr-main"; dr_repo "$r" main; dr_plan "$r" alpha approved
dr_go "$r" --plan docs/plans/alpha/plan.md
dr_rc_main=$DR_RC; dr_out_main=$DR_OUT
r="$W/dr-master"; dr_repo "$r" master; dr_plan "$r" alpha approved
dr_go "$r" --plan docs/plans/alpha/plan.md
[ "$dr_rc_main" = 2 ] && [ "$DR_RC" = 2 ]; rc=$?
check "drive: refuses main and master" 0 "$rc" "$dr_out_main$DR_OUT" "drive: REFUSED — branch 'main' is a mainline"
case "$DR_OUT" in *"branch 'master' is a mainline"*) ;; *) rc=1 ;; esac
check "drive: refuses main and master" 0 "$rc" "$DR_OUT" "branch 'master' is a mainline"

r="$W/dr-dirty"; dr_repo "$r" feat/x; dr_plan "$r" alpha approved
mkdir -p "$r/src" && printf 'package x\n' > "$r/src/x.go"
dr_go "$r" --plan docs/plans/alpha/plan.md
check "drive: refuses dirty tree" 2 "$DR_RC" "$DR_OUT" "drive: REFUSED — uncommitted paths outside docs/: src/x.go"

r="$W/dr-slug"; dr_repo "$r" feat/x; dr_plan "$r" "Bad Slug" approved
dr_go "$r" --plan "docs/plans/Bad Slug/plan.md"
check "drive: refuses bad slug" 2 "$DR_RC" "$DR_OUT" "drive: REFUSED — plan slug 'Bad Slug' does not match"

r="$W/dr-bad-state"; dr_repo "$r" feat/x; dr_plan "$r" alpha approved
printf '{"schema":2}\n' > "$r/docs/plans/alpha/run-state.json"
dr_go "$r" --plan docs/plans/alpha/plan.md --resume-from validate
check "drive: resume-from malformed state" 2 "$DR_RC" "$DR_OUT" "is not a schema-valid record"

r="$W/dr-no-state"; dr_repo "$r" feat/x; dr_plan "$r" alpha approved
dr_go "$r" --plan docs/plans/alpha/plan.md --resume-from validate
check "drive: resume-from missing state" 2 "$DR_RC" "$DR_OUT" "nothing to resume from"

# ── drive: stage loop, commit, stops, never pushes ──────────────────────────
# The stages run through the real headless.run_stage path. `claude` on PATH is a fake: it logs
# each call's argv (NUL-separated) and replays the canned payload for its stage. `git` on PATH is
# a spy: it logs every git call and makes `commit` fail with DRIVE_GIT_FAIL_COMMIT on stderr when
# set; otherwise it runs the real git. The real claude is never run.
DS_BIN="$W/drive-spy-bin"
DS_REAL_GIT="$(command -v git)"
mkdir -p "$DS_BIN"
cat > "$DS_BIN/claude" <<'EOF'
#!/usr/bin/env bash
# fake claude: log this call's argv, write the stage's change if asked, replay its canned payload
n=$(( $(cat "$DRIVE_SPY/count" 2>/dev/null || echo 0) + 1 ))
echo "$n" > "$DRIVE_SPY/count"
printf '%s\0' "$@" > "$DRIVE_SPY/call-$n.argv"
case "$2" in
    /validate-code*) stage=validate ;;
    /review-code*) stage=review ;;
    /security-audit*) stage=security ;;
    *) stage=code ;;
esac
if [ -f "$DRIVE_FIX/$stage.write" ]; then
    while IFS= read -r p; do
        mkdir -p "$(dirname "$p")" && echo "change" > "$p"
    done < "$DRIVE_FIX/$stage.write"
fi
cat "$DRIVE_FIX/$stage.json"
EOF
cat > "$DS_BIN/git" <<'EOF'
#!/usr/bin/env bash
# git spy: log every call; a commit fails with hook output when DRIVE_GIT_FAIL_COMMIT is set
printf '%s\n' "$*" >> "$DRIVE_GIT_LOG"
if [ "$1" = commit ] && [ -n "${DRIVE_GIT_FAIL_COMMIT:-}" ]; then
    echo "$DRIVE_GIT_FAIL_COMMIT" >&2
    exit 1
fi
if [ "$1" = branch ] && [ -n "${DRIVE_GIT_FAIL_BRANCH:-}" ]; then
    echo "fatal: cannot set upstream" >&2
    exit 1
fi
exec "$DRIVE_REAL_GIT" "$@"
EOF
chmod +x "$DS_BIN/claude" "$DS_BIN/git"

# Inspects one run: argv facts from the claude spy, and the run-state record.
cat > "$W/ds-inspect.py" <<'PY'
import glob, json, os, sys
spy, state_path = sys.argv[1], sys.argv[2]
calls = []
for path in glob.glob(os.path.join(spy, "call-*.argv")):
    with open(path, "rb") as fh:
        calls.append((int(os.path.basename(path)[5:-5]), fh.read().decode("utf-8").split("\0")[:-1]))
calls = [argv for _, argv in sorted(calls)]
GRANT = "Bash,Agent,Glob,Grep,Skill,Read(~/.claude/**)"
ANSWERS = ("Answers: plan_not_approved=stop; uncommitted=stop; run_mode=sequential; "
           "fix_rounds_exhausted=stop; validate_low_score=stop; review_post=no; "
           "review_language=English; review_style=short; review_low_score=stop")
def value(argv, flag):
    i = argv.index(flag) if flag in argv else -1
    return argv[i + 1] if 0 <= i < len(argv) - 1 else None
def prompt(argv):
    return argv[argv.index("-p") + 1]
def stage(argv):
    return {"/code": "code", "/validate-code": "validate", "/review-code": "review", "/security-audit": "security"}.get(prompt(argv).split(" ")[0], "?")
grant = bool(calls) and all(
    value(a, "--permission-mode") == "acceptEdits"
    and value(a, "--allowedTools") == GRANT
    and not ({"--dangerously-skip-permissions", "--bare"} & set(a))
    for a in calls)
answers = bool(calls) and all(ANSWERS in prompt(a) for a in calls)
resume = sum(1 for a in calls for x in a if x.startswith("--resume"))
state, recs = "none", 0
if os.path.exists(state_path):
    with open(state_path, encoding="utf-8") as fh:
        data = json.load(fh)
    state, recs = data["status"], len(data["stages"])
print(f"calls={len(calls)} stages={','.join(stage(a) for a in calls)} resume={resume} "
      f"grant={'ok' if grant else 'bad'} answers={'ok' if answers else 'bad'} state={state} recs={recs}")
PY

ds_fix() {  # ds_fix <fix-dir> <stage> <result text> [subtype] — the canned payload one stage returns
    python3 -c '
import json, os, sys
d, stage, text, subtype = sys.argv[1:5]
payload = {"type": "result", "subtype": subtype, "is_error": False, "result": text,
           "session_id": "s-" + stage, "total_cost_usd": 0.25, "num_turns": 4,
           "usage": {"input_tokens": 10, "output_tokens": 20,
                     "cache_read_input_tokens": 30, "cache_creation_input_tokens": 5}}
with open(os.path.join(d, stage + ".json"), "w", encoding="utf-8") as fh:
    fh.write(json.dumps(payload) + "\n")
' "$1" "$2" "$3" "${4:-success}"
}
ds_new() {  # ds_new <name> <branch> — a repo with an approved plan and a happy-path fixture; sets DS_*
    local base="$W/ds-$1"
    rm -rf "$base"
    DS_R="$base/repo"; DS_FIX="$base/fix"; DS_SPY="$base/spy"; DS_GLOG="$base/git.log"
    mkdir -p "$DS_FIX"
    dr_repo "$DS_R" "$2"; dr_plan "$DS_R" alpha approved
    ds_fix "$DS_FIX" code "Implemented alpha."
    ds_fix "$DS_FIX" validate "Validated alpha.
VERDICT_LINE: PRODUCTION READY 8.5"
    ds_fix "$DS_FIX" review "Reviewed alpha.
REVIEW_SCORE: 9 pass"
    ds_fix "$DS_FIX" security "Audited alpha.
SECURITY_VERDICT: APPROVED"
    echo "src/a.go" > "$DS_FIX/code.write"
    DS_FAIL=""
    DS_GH_VIEW=""
}
ds_go() {  # ds_go <drive args...> — run drive.py in DS_R with the spies first on PATH; sets DS_OUT, DS_RC
    rm -rf "$DS_SPY"; mkdir -p "$DS_SPY"; : > "$DS_GLOG"
    DS_OUT=$(cd "$DS_R" && PYTHONDONTWRITEBYTECODE=1 DRIVE_FIX="$DS_FIX" DRIVE_SPY="$DS_SPY" \
        DRIVE_GIT_LOG="$DS_GLOG" DRIVE_REAL_GIT="$DS_REAL_GIT" DRIVE_GIT_FAIL_COMMIT="$DS_FAIL" \
        DRIVE_GH_VIEW="${DS_GH_VIEW:-}" PATH="$DS_BIN:$PATH" python3 "$DR_PY" "$@" 2>&1); DS_RC=$?
}
ds_happy() { ds_new happy feat/x; ds_go --plan docs/plans/alpha/plan.md; }
ds_facts() { python3 "$W/ds-inspect.py" "$DS_SPY" "$DS_R/docs/plans/alpha/run-state.json"; }
ds_calls() { ls "$DS_SPY" 2>/dev/null | grep -c '^call-'; }
ds_commits() { git -C "$DS_R" rev-list --count HEAD; }
ds_stop() { python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("stop_reason") or "")' "$DS_R/docs/plans/alpha/run-state.json"; }

ds_new detached feat/x; git -C "$DS_R" checkout -q --detach
ds_go --plan docs/plans/alpha/plan.md
[ "$DS_RC" = 2 ] && [ "$(ds_calls)" = 0 ]; rc=$?
check "drive: refuses detached HEAD" 0 "$rc" "$DS_OUT" "drive: REFUSED — HEAD is detached"

ds_new docs-only feat/x
mkdir -p "$DS_R/docs/plans/alpha" && printf 'notes\n' > "$DS_R/docs/plans/alpha/notes.md"
rm -f "$DS_FIX/code.write"
ds_go --plan docs/plans/alpha/plan.md
rc=1; case "$DS_OUT" in *"drive: REFUSED"*) ;; *) rc=0 ;; esac
check "drive: docs-only changes allowed" 0 "$rc" "$(ds_facts) $DS_OUT" "calls=1 stages=code"

ds_happy
check "drive: answers line" 0 "$DS_RC" "$(ds_facts)" "answers=ok"

ds_happy
check "drive: exact grant" 0 "$DS_RC" "$(ds_facts)" "grant=ok"

ds_new resume feat/x
ds_fix "$DS_FIX" validate "VERDICT_LINE: NOT READY 4.0"
ds_go --plan docs/plans/alpha/plan.md
cp "$DS_R/docs/plans/alpha/run-state.json" "$W/ds-resume-before.json"
ds_fix "$DS_FIX" validate "VERDICT_LINE: PRODUCTION READY 8.5"
ds_go --plan docs/plans/alpha/plan.md --resume-from validate
same=$(python3 -c 'import json,sys; a=json.load(open(sys.argv[1]))["stages"][0]; b=json.load(open(sys.argv[2]))["stages"][0]; print("same" if a == b else "changed")' "$W/ds-resume-before.json" "$DS_R/docs/plans/alpha/run-state.json")
[ "$DS_RC" = 0 ] && [ "$(ds_calls)" = 3 ] && [ "$same" = same ]; rc=$?
check "drive: resume-from validate" 0 "$rc" "$DS_OUT $(ds_facts) code_record=$same" "calls=3 stages=validate,review,security resume=0 grant=ok answers=ok state=awaiting_push recs=4 code_record=same"

# AC12b: a resume past the code stage needs a code commit, a code record, and (for review) a validate record.
ds_new nothing feat/x; rm -f "$DS_FIX/code.write"
ds_go --plan docs/plans/alpha/plan.md
setup=$(ds_stop)
ds_go --plan docs/plans/alpha/plan.md --resume-from validate
[ "$setup" = "code stage changed nothing" ] && [ "$DS_RC" = 2 ] && [ "$(ds_calls)" = 0 ]; rc=$?
check "drive: resume refused when code committed nothing" 0 "$rc" "$DS_OUT" "--resume-from validate: HEAD is still the recorded base; the code stage committed nothing"

ds_happy
python3 -c 'import json,sys; p=sys.argv[1]; d=json.load(open(p)); d["stages"]=[]; json.dump(d, open(p,"w"))' "$DS_R/docs/plans/alpha/run-state.json"
ds_go --plan docs/plans/alpha/plan.md --resume-from validate
[ "$DS_RC" = 2 ] && [ "$(ds_calls)" = 0 ]; rc=$?
check "drive: resume refused without code record" 0 "$rc" "$DS_OUT" "--resume-from validate: the recorded run has no code stage record"

ds_happy
python3 -c 'import json,sys; p=sys.argv[1]; d=json.load(open(p)); d["stages"]=[s for s in d["stages"] if s["stage"]=="code"]; json.dump(d, open(p,"w"))' "$DS_R/docs/plans/alpha/run-state.json"
ds_go --plan docs/plans/alpha/plan.md --resume-from review
[ "$DS_RC" = 2 ] && [ "$(ds_calls)" = 0 ]; rc=$?
check "drive: resume-from review refused without validate record" 0 "$rc" "$DS_OUT" "--resume-from review: the recorded run has no validate stage record"

ds_new conditions feat/x; ds_fix "$DS_FIX" validate "VERDICT_LINE: READY WITH CONDITIONS 7.6"
ds_go --plan docs/plans/alpha/plan.md
setup=$(ds_stop)
ds_go --plan docs/plans/alpha/plan.md --resume-from review
[ "$setup" = "validate verdict READY WITH CONDITIONS 7.6" ] && [ "$DS_RC" = 0 ] && [ "$(ds_calls)" = 2 ]; rc=$?
check "drive: resume-from review after conditions" 0 "$rc" "$DS_OUT $(ds_facts)" "calls=2 stages=review,security resume=0 grant=ok answers=ok state=awaiting_push recs=4"

ds_new happy feat/x; c0=$(ds_commits); ds_go --plan docs/plans/alpha/plan.md
[ "$DS_RC" = 0 ] && [ "$(ds_commits)" = $((c0 + 1)) ] && [ "$(ds_calls)" = 4 ]; rc=$?
check "drive: happy path four fresh stages" 0 "$rc" "$DS_OUT $(ds_facts)" "calls=4 stages=code,validate,review,security resume=0 grant=ok answers=ok state=awaiting_push recs=4"

ds_new conditions feat/x; ds_fix "$DS_FIX" validate "VERDICT_LINE: READY WITH CONDITIONS 7.6"
ds_go --plan docs/plans/alpha/plan.md
[ "$DS_RC" = 1 ] && [ "$(ds_calls)" = 2 ]; rc=$?
check "drive: stops on conditions" 0 "$rc" "$DS_OUT" "STOPPED — validate verdict READY WITH CONDITIONS 7.6"

ds_new nosentinel feat/x; ds_fix "$DS_FIX" validate "Validated alpha; looks fine."
ds_go --plan docs/plans/alpha/plan.md
[ "$DS_RC" = 1 ] && [ "$(ds_calls)" = 2 ]; rc=$?
check "drive: stops on missing sentinel" 0 "$rc" "$DS_OUT" "STOPPED — no VERDICT_LINE"

ds_new block feat/x; ds_fix "$DS_FIX" review "REVIEW_SCORE: 6 block"
ds_go --plan docs/plans/alpha/plan.md
[ "$DS_RC" = 1 ] && [ "$(ds_calls)" = 3 ]; rc=$?
check "drive: stops on review block" 0 "$rc" "$DS_OUT" "STOPPED — review block: REVIEW_SCORE: 6 block"

ds_new limit feat/x; ds_fix "$DS_FIX" code "You've hit your limit · resets 5am"
ds_go --plan docs/plans/alpha/plan.md
[ "$DS_RC" = 1 ] && [ "$(ds_calls)" = 1 ]; rc=$?
check "drive: halts on limit" 0 "$rc" "$DS_OUT" "STOPPED — usage limit: stopped, not retried"

ds_new needsuser feat/x; ds_fix "$DS_FIX" code "NEEDS_USER: which plan?"
ds_go --plan docs/plans/alpha/plan.md
[ "$DS_RC" = 1 ] && [ "$(ds_calls)" = 1 ]; rc=$?
check "drive: stops on needs_user" 0 "$rc" "$DS_OUT" "STOPPED — needs user: which plan?"

ds_new emptydiff feat/x; rm -f "$DS_FIX/code.write"; c0=$(ds_commits)
ds_go --plan docs/plans/alpha/plan.md
[ "$DS_RC" = 1 ] && [ "$(ds_commits)" = "$c0" ] && [ "$(ds_calls)" = 1 ]; rc=$?
check "drive: stops on empty code diff" 0 "$rc" "$DS_OUT" "STOPPED — code stage changed nothing"

ds_new rejected feat/x; DS_FAIL="BLOCKED x"; c0=$(ds_commits)
ds_go --plan docs/plans/alpha/plan.md
DS_FAIL=""
reason=$(ds_stop)
[ "$DS_RC" = 1 ] && [ "$(ds_commits)" = "$c0" ] && [ "${#reason}" -le 300 ] \
    && case "$reason" in "commit rejected: "*"BLOCKED x") true ;; *) false ;; esac; rc=$?
check "drive: stops on rejected commit" 0 "$rc" "$DS_OUT $reason" "STOPPED — commit rejected: BLOCKED x"

ds_new scope feat/x
mkdir -p "$DS_R/docs/plans/alpha/validation" && printf 'qa\n' > "$DS_R/docs/plans/alpha/validation/qa.md"
ds_go --plan docs/plans/alpha/plan.md
committed=$(git -C "$DS_R" diff-tree --no-commit-id --name-only -r HEAD)
[ "$DS_RC" = 0 ] && [ "$committed" = "src/a.go" ]; rc=$?
check "drive: commit stages only outside docs" 0 "$rc" "$DS_OUT $committed" "src/a.go"

# AC11b / SEC-5: a credential the code stage wrote through Bash is never committed. The env-file
# name is assembled from pieces so this script's own text holds no literal env-file name.
DS_SECRET="config/$(printf '.%s.local' env)"
ds_new deny feat/x; c0=$(ds_commits)
printf 'src/a.go\n%s\n' "$DS_SECRET" > "$DS_FIX/code.write"
ds_go --plan docs/plans/alpha/plan.md
staged=$(git -C "$DS_R" diff --cached --name-only)
reason=$(ds_stop)
[ "$DS_RC" = 1 ] && [ "$(ds_commits)" = "$c0" ] && [ -z "$staged" ] && [ -f "$DS_R/$DS_SECRET" ] \
    && [ "$(ds_calls)" = 1 ] \
    && case "$reason" in "staged file matches deny list: $DS_SECRET") true ;; *) false ;; esac; rc=$?
check "drive: refuses to commit a deny-listed file" 0 "$rc" "$DS_OUT $reason staged=[$staged]" "STOPPED — staged file matches deny list: $DS_SECRET"

ds_happy
rc=1; [ "$DS_RC" = 0 ] && ! grep -q '^push' "$DS_GLOG" && rc=0
check "drive: never pushes" 0 "$rc" "$DS_OUT $(cat "$DS_GLOG")" "commit -m"

# ── drive: security stage (AC11) ────────────────────────────────────────────
# SECURITY_VERDICT advances only when it reads exactly APPROVED. The stage may not move HEAD or
# write outside docs/. ds_last prints the final run-state record as stage:status.
ds_last() { python3 -c 'import json,sys; s=json.load(open(sys.argv[1]))["stages"][-1]; print(s["stage"] + ":" + s["status"])' "$DS_R/docs/plans/alpha/run-state.json"; }
ds_status() { python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["status"])' "$DS_R/docs/plans/alpha/run-state.json"; }

ds_new sec-approved feat/x
ds_go --plan docs/plans/alpha/plan.md
approved_out="$DS_OUT $(ds_facts) last=$(ds_last)"
[ "$DS_RC" = 0 ] && [ "$(ds_calls)" = 4 ] && [ "$(ds_last)" = security:ok ] \
    && [ "$(ds_status)" = awaiting_push ] && case "$DS_OUT" in *"--resume-from pr --confirm-push"*) true ;; *) false ;; esac; rc=$?
# The same row also covers a verdict other than APPROVED: REJECTED must stop the run at
# security, with no pr hand-off in its output.
ds_new sec-rejected feat/x; ds_fix "$DS_FIX" security "Audited alpha.
SECURITY_VERDICT: REJECTED"
ds_go --plan docs/plans/alpha/plan.md
rejected_out="$DS_OUT $(ds_facts) last=$(ds_last)"
[ "$DS_RC" = 1 ] && [ "$(ds_calls)" = 4 ] && [ "$(ds_last)" = security:ok ] \
    && [ "$(ds_stop)" = "security verdict REJECTED" ] \
    && case "$DS_OUT" in *"--resume-from pr"*) false ;; *) true ;; esac; rej=$?
[ "$rc" = 0 ] && [ "$rej" = 0 ]; rc=$?
check "drive: security stage advances only on SECURITY_VERDICT: APPROVED" 0 "$rc" "approved: $approved_out rejected: $rejected_out" "calls=4 stages=code,validate,review,security resume=0 grant=ok answers=ok state=awaiting_push recs=4 last=security:ok"

ds_new sec-conditions feat/x; ds_fix "$DS_FIX" security "Audited alpha.
SECURITY_VERDICT: APPROVED WITH CONDITIONS"
ds_go --plan docs/plans/alpha/plan.md
[ "$DS_RC" = 1 ] && [ "$(ds_calls)" = 4 ] && [ "$(ds_last)" = security:ok ] \
    && [ "$(ds_stop)" = "security verdict APPROVED WITH CONDITIONS" ]; rc=$?
check "drive: APPROVED WITH CONDITIONS stops the run at security" 0 "$rc" "$DS_OUT $(ds_facts)" "STOPPED — security verdict APPROVED WITH CONDITIONS"

ds_new sec-missing feat/x; ds_fix "$DS_FIX" security "Audited alpha; looks fine."
ds_go --plan docs/plans/alpha/plan.md
[ "$DS_RC" = 1 ] && [ "$(ds_calls)" = 4 ] && [ "$(ds_stop)" = "no SECURITY_VERDICT" ]; rc=$?
check "drive: a missing security verdict stops the run" 0 "$rc" "$DS_OUT $(ds_facts)" "STOPPED — no SECURITY_VERDICT"

ds_new sec-tree feat/x; ds_fix "$DS_FIX" security "Audited alpha.
SECURITY_VERDICT: APPROVED"
echo "src/x.go" > "$DS_FIX/security.write"
ds_go --plan docs/plans/alpha/plan.md
[ "$DS_RC" = 1 ] && [ "$(ds_calls)" = 4 ] && [ "$(ds_stop)" = "security stage modified the tree" ]; rc=$?
check "drive: a security stage that changes the tree stops the run" 0 "$rc" "$DS_OUT $(ds_facts)" "STOPPED — security stage modified the tree"

# AC11: --resume-from security needs a recorded review that ended ok and passed. A review that
# ended needs_user is refused before any stage is dispatched.
ds_happy
python3 -c 'import json,sys; p=sys.argv[1]; d=json.load(open(p)); [s.update(status="needs_user") for s in d["stages"] if s["stage"]=="review"]; json.dump(d, open(p,"w"))' "$DS_R/docs/plans/alpha/run-state.json"
ds_go --plan docs/plans/alpha/plan.md --resume-from security
[ "$DS_RC" = 2 ] && [ "$(ds_calls)" = 0 ]; rc=$?
check "drive: --resume-from security needs a passing review record" 0 "$rc" "$DS_OUT" "--resume-from security: the recorded review stage ended needs_user"

# ── drive: pr stage (AC12, SEC-2) ───────────────────────────────────────────
# A full run ends at awaiting_push and pushes nothing. `--resume-from pr --confirm-push` pushes the
# audited branch to a bare origin (never force) and opens a draft PR through a fake gh on PATH that
# logs its argv. No row touches a real remote or a real gh.
ds_origin() {  # ds_origin <name> — a bare origin wired to DS_R; sets DS_ORIGIN
    DS_ORIGIN="$W/ds-$1-origin.git"; rm -rf "$DS_ORIGIN"
    git init -q --bare "$DS_ORIGIN"
    git -C "$DS_R" remote add origin "$DS_ORIGIN"
}
ds_awaiting() {  # ds_awaiting <name> — a happy run to awaiting_push with a bare origin; sets DS_R, DS_ORIGIN, DS_OUT, DS_RC
    ds_new "$1" feat/x; ds_origin "$1"
    ds_go --plan docs/plans/alpha/plan.md
}
ds_gh_calls() {  # one line per gh call, its argv joined by spaces
    local f
    for f in "$DS_SPY"/gh-*.argv; do
        [ -e "$f" ] && { tr '\0' ' ' < "$f"; printf '\n'; }
    done
}
ds_origin_ref() { git -C "$DS_ORIGIN" rev-parse --verify -q refs/heads/feat/x || true; }
cat > "$DS_BIN/gh" <<'EOF'
#!/usr/bin/env bash
# fake gh: log each call's argv (NUL-separated); pr view answers from DRIVE_GH_VIEW; pr create copies its body file
n=$(( $(cat "$DRIVE_SPY/gh-count" 2>/dev/null || echo 0) + 1 ))
echo "$n" > "$DRIVE_SPY/gh-count"
printf '%s\0' "$@" > "$DRIVE_SPY/gh-$n.argv"
if [ "$1" = pr ] && [ "$2" = view ]; then
    if [ -n "${DRIVE_GH_VIEW:-}" ]; then echo "$DRIVE_GH_VIEW"; exit 0; fi
    echo 'no pull requests found for branch "feat/x"' >&2; exit 1
fi
if [ "$1" = pr ] && [ "$2" = create ]; then
    body=""; prev=""
    for a in "$@"; do [ "$prev" = --body-file ] && body="$a"; prev="$a"; done
    [ -n "$body" ] && cp "$body" "$DRIVE_SPY/pr-body.md"
    echo "https://github.com/example/repo/pull/7"; exit 0
fi
exit 3
EOF
chmod +x "$DS_BIN/gh"

ds_awaiting pr-stop
rc=1; [ "$DS_RC" = 0 ] && [ "$(ds_status)" = awaiting_push ] && [ -z "$(ds_origin_ref)" ] \
    && [ ! -e "$DS_SPY/gh-1.argv" ] && case "$DS_OUT" in *"--resume-from pr --confirm-push"*) true ;; *) false ;; esac && rc=0
check "drive: a full run stops before push and prints the confirm command" 0 "$rc" "$DS_OUT origin=[$(ds_origin_ref)]" "--resume-from pr --confirm-push"

ds_new confirm-only feat/x
ds_go --plan docs/plans/alpha/plan.md --confirm-push
[ "$DS_RC" = 2 ] && [ "$(ds_calls)" = 0 ]; rc=$?
check "drive: --confirm-push without --resume-from pr is refused" 0 "$rc" "$DS_OUT" "--confirm-push needs --resume-from pr"

ds_awaiting pr-noconfirm
ds_go --plan docs/plans/alpha/plan.md --resume-from pr
[ "$DS_RC" = 2 ] && [ "$(ds_calls)" = 0 ] && [ -z "$(ds_origin_ref)" ]; rc=$?
check "drive: --resume-from pr without --confirm-push is refused" 0 "$rc" "$DS_OUT" "--resume-from pr needs --confirm-push"

ds_awaiting pr-moved
git -C "$DS_R" -c user.email=t@t -c user.name=t commit -q --allow-empty -m later
ds_go --plan docs/plans/alpha/plan.md --resume-from pr --confirm-push
[ "$DS_RC" = 2 ] && [ -z "$(ds_origin_ref)" ] && [ ! -e "$DS_SPY/gh-1.argv" ]; rc=$?
check "drive: --resume-from pr refuses when HEAD moved since the security stage" 0 "$rc" "$DS_OUT" "head mismatch"

ds_awaiting pr-push
audited=$(git -C "$DS_R" rev-parse HEAD)
ds_go --plan docs/plans/alpha/plan.md --resume-from pr --confirm-push
pushed=$(git -C "$DS_ORIGIN" rev-parse --verify -q refs/heads/feat/x || true)
body=$(cat "$DS_SPY/pr-body.md" 2>/dev/null || true)
gh_argv=$(ds_gh_calls)
rc=1; [ "$DS_RC" = 0 ] && [ "$pushed" = "$audited" ] && case "$gh_argv" in *"pr create --draft"*) true ;; *) false ;; esac \
    && case "$body" in *"HEAD: $audited"*"VERDICT_LINE: PRODUCTION READY 8.5"*"REVIEW_SCORE: 9 pass"*"SECURITY_VERDICT: APPROVED"*"Plan: docs/plans/alpha/plan.md"*) true ;; *) false ;; esac && rc=0
check "drive: confirmed pr stage pushes the branch and opens a draft PR with the receipt" 0 "$rc" "$DS_OUT $gh_argv" "draft PR opened"

pushes=$(grep '^push' "$DS_GLOG" || true)
forced=$(grep -E '^push.*(--force|( -f( |$)))' "$DS_GLOG" || true)
rc=1; [ -n "$pushes" ] && [ -z "$forced" ] && rc=0
check "drive: push never uses force" 0 "$rc" "$pushes" "push origin $audited:refs/heads/feat/x"

# The push names the audited sha, never the branch: a commit landing after the HEAD check must not
# reach the remote. The upstream is set by a separate call, and its failure is only a warning.
rc1=1; [ "$pushes" = "push origin $audited:refs/heads/feat/x" ] \
    && [ "$(grep -c '^branch --set-upstream-to origin/feat/x$' "$DS_GLOG")" = 1 ] && rc1=0
ds_awaiting pr-upstream-warn
DRIVE_GIT_FAIL_BRANCH=1 ds_go --plan docs/plans/alpha/plan.md --resume-from pr --confirm-push
rc2=1; [ "$DS_RC" = 0 ] && case "$DS_OUT" in *"warning: could not set upstream"*"draft PR opened"*) rc2=0 ;; esac
rc=$((rc1 + rc2))
check "drive: push sends the audited commit, not the branch tip" 0 "$rc" "$pushes $DS_OUT" "push origin $audited:refs/heads/feat/x"

ds_awaiting pr-exists; DS_GH_VIEW="https://github.com/example/repo/pull/3"
ds_go --plan docs/plans/alpha/plan.md --resume-from pr --confirm-push
DS_GH_VIEW=""
gh_argv=$(ds_gh_calls)
[ "$DS_RC" = 0 ] && case "$DS_OUT" in *"PR already open"*"/pull/3"*) true ;; *) false ;; esac \
    && case "$gh_argv" in *"pr create"*) false ;; *) true ;; esac; rc=$?
check "drive: an existing PR for the branch is reported, not duplicated" 0 "$rc" "$DS_OUT $gh_argv" "PR already open"

ds_awaiting pr-nogh
ds_nogh="$W/ds-pr-nogh-bin"; rm -rf "$ds_nogh"; mkdir -p "$ds_nogh"
for t in bash env python3; do ln -s "$(command -v "$t")" "$ds_nogh/$t"; done
ln -s "$DS_BIN/git" "$ds_nogh/git"
: > "$DS_GLOG"; rm -rf "$DS_SPY"; mkdir -p "$DS_SPY"
DS_OUT=$(cd "$DS_R" && PYTHONDONTWRITEBYTECODE=1 DRIVE_SPY="$DS_SPY" DRIVE_GIT_LOG="$DS_GLOG" \
    DRIVE_REAL_GIT="$DS_REAL_GIT" PATH="$ds_nogh" python3 "$DR_PY" --plan docs/plans/alpha/plan.md \
    --resume-from pr --confirm-push 2>&1); DS_RC=$?
pushes=$(grep '^push' "$DS_GLOG" || true)
rc=1; ! PATH="$ds_nogh" command -v gh >/dev/null 2>&1 && [ "$DS_RC" = 1 ] && [ -z "$pushes" ] && [ -z "$(ds_origin_ref)" ] \
    && [ "$(ds_status)" = stopped ] && rc=0
check "drive: a missing gh CLI stops the pr stage with a clear reason" 0 "$rc" "$DS_OUT" "gh CLI not found on PATH"

ds_awaiting pr-title
printf '# Plan — \033[31mred %s\n\nStatus: approved · Branch: feat/x\n' "$(printf 'x%.0s' $(seq 1 200))" > "$DS_R/docs/plans/alpha/plan.md"
ds_go --plan docs/plans/alpha/plan.md --resume-from pr --confirm-push
title=$(python3 -c 'import sys; a = open(sys.argv[1], "rb").read().split(b"\0"); print(a[a.index(b"--title") + 1].decode())' "$DS_SPY/gh-2.argv" 2>/dev/null || true)
ok=$(python3 -c 'import sys, unicodedata; t = sys.argv[1]; bad = any(unicodedata.category(c)[0] == "C" for c in t)
print("ok" if t.startswith("feat(alpha): ") and len(t) <= 72 and not bad else "bad")' "$title" 2>/dev/null || true)
rc=1; [ "$DS_RC" = 0 ] && [ "$ok" = ok ] && rc=0
check "drive: the PR title is stripped of control characters and capped" 0 "$rc" "$DS_OUT title=[$title]" "draft PR opened"

# ── drive: resume ancestry, failed code record, driver lock, stale tmp, template exemption ──
# AC9 / AC18 / AC15 / SEC-3 / SEC-5. Every git call here sets its own identity, so nothing relies
# on a global or repo config (CI runs with user.useConfigOnly=true).
gitc() { git -c user.email=t@t -c user.name=t "$@"; }
# Env-file names are assembled from pieces so this script's own text holds no literal env name.
ENV_TPL="$(printf '.env.%s' example)"
ENV_LOOK="$(printf '.env.%s' examples)"

ds_happy
python3 -c 'import json,sys; p=sys.argv[1]; d=json.load(open(p)); d["stages"][0]["status"]="error"; json.dump(d, open(p,"w"))' "$DS_R/docs/plans/alpha/run-state.json"
ds_go --plan docs/plans/alpha/plan.md --resume-from validate
[ "$DS_RC" = 2 ] && [ "$(ds_calls)" = 0 ]; rc=$?
check "drive: resume refused when code record failed" 0 "$rc" "$DS_OUT" "--resume-from validate: the recorded code stage ended error; rerun from code"

ds_happy
base_sha=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["base"])' "$DS_R/docs/plans/alpha/run-state.json")
git -C "$DS_R" checkout -q -b other "$base_sha"
gitc -C "$DS_R" commit -q --allow-empty -m other
other_sha=$(git -C "$DS_R" rev-parse HEAD)
git -C "$DS_R" checkout -q feat/x
python3 -c 'import json,sys; p=sys.argv[1]; d=json.load(open(p)); d["base"]=sys.argv[2]; json.dump(d, open(p,"w"))' "$DS_R/docs/plans/alpha/run-state.json" "$other_sha"
ds_go --plan docs/plans/alpha/plan.md --resume-from validate
[ "$DS_RC" = 2 ] && [ "$(ds_calls)" = 0 ]; rc=$?
check "drive: resume refused when HEAD does not descend from base" 0 "$rc" "$DS_OUT" "--resume-from validate: HEAD does not descend from the recorded base $other_sha; the branch was rewritten"

ds_happy
ds_go --plan docs/plans/alpha/plan.md --resume-from validate
[ "$DS_RC" != 2 ] && [ "$(ds_calls)" = 3 ]; rc=$?
check "drive: resume allowed when HEAD descends from base" 0 "$rc" "$DS_OUT $(ds_facts)" "calls=3 stages=validate,review,security"

ds_new locked feat/x
lock_ready="$W/drive-lock-ready"; rm -f "$lock_ready"
python3 -c 'import fcntl,os,sys,time; fd=os.open(sys.argv[1], os.O_RDWR|os.O_CREAT); fcntl.flock(fd, fcntl.LOCK_EX); print("ready", flush=True); time.sleep(60)' \
    "$DS_R/docs/plans/alpha/run-state.lock" > "$lock_ready" &
lock_pid=$!
for _ in $(seq 1 100); do grep -q ready "$lock_ready" 2>/dev/null && break; sleep 0.1; done
ds_go --plan docs/plans/alpha/plan.md
kill "$lock_pid" 2>/dev/null; wait "$lock_pid" 2>/dev/null
[ "$DS_RC" = 2 ] && [ "$(ds_calls)" = 0 ]; rc=$?
check "drive: second driver refused while lock held" 0 "$rc" "$DS_OUT" "another drive.py run holds"

ds_new stale feat/x
printf 'partial\n' > "$DS_R/docs/plans/alpha/run-state.json.99999.tmp"
ds_go --plan docs/plans/alpha/plan.md
[ "$DS_RC" = 0 ] && [ ! -e "$DS_R/docs/plans/alpha/run-state.json.99999.tmp" ]; rc=$?
check "drive: stale run-state tmp removed" 0 "$rc" "$DS_OUT" "drive: removed stale run-state.json.99999.tmp"

ds_new symlink feat/x
outside="$W/ds-symlink/outside.txt"; printf 'keep\n' > "$outside"
ln -s "$outside" "$DS_R/docs/plans/alpha/run-state.json.1.tmp"
ds_go --plan docs/plans/alpha/plan.md
[ -L "$DS_R/docs/plans/alpha/run-state.json.1.tmp" ] && [ "$(cat "$outside")" = keep ]; rc=$?
check "drive: stale tmp cleanup leaves symlink target" 0 "$rc" "$DS_OUT"

sw_file="$W/drive-sweep-file"; printf 'x\n' > "$sw_file"
sw_out=$(PYTHONDONTWRITEBYTECODE=1 python3 -c '
import sys
sys.path.insert(0, sys.argv[1])
import drive
try:
    drive.sweep_stale_tmp(sys.argv[2])
except drive.Refused as exc:
    print(f"refused: {exc}")
    sys.exit(0)
print("no refusal")
sys.exit(1)
' "$(dirname "$DR_PY")" "$sw_file" 2>&1); sw_rc=$?
check "drive: sweep error refused" 0 "$sw_rc" "$sw_out" "cannot sweep stale run-state tmp"

ds_new envtpl feat/x
printf 'src/a.go\n%s\n' "$ENV_TPL" > "$DS_FIX/code.write"
ds_go --plan docs/plans/alpha/plan.md
committed=$(git -C "$DS_R" diff-tree --no-commit-id --name-only -r HEAD)
[ "$DS_RC" = 0 ] && [ "$(ds_calls)" = 4 ] && printf '%s\n' "$committed" | grep -qxF "$ENV_TPL"; rc=$?
check "drive: commits env template file" 0 "$rc" "$DS_OUT $committed" "$ENV_TPL"

ds_new lookalike feat/x; c0=$(ds_commits)
printf 'src/a.go\n%s\n' "$ENV_LOOK" > "$DS_FIX/code.write"
ds_go --plan docs/plans/alpha/plan.md
reason=$(ds_stop)
[ "$DS_RC" = 1 ] && [ "$(ds_commits)" = "$c0" ] \
    && case "$reason" in "staged file matches deny list: $ENV_LOOK") true ;; *) false ;; esac; rc=$?
check "drive: template exemption is exact" 0 "$rc" "$DS_OUT $reason" "STOPPED — staged file matches deny list: $ENV_LOOK"

rx="$ROOT/.devkit/release-exclude"
grep -qxF '**/run-state.lock' "$rx" && grep -qxF '**/run-state.json.*.tmp' "$rx"; rc=$?
check "release-exclude: run-state lock and tmp" 0 "$rc"

# drive: a stage that never ran to an exit stops the run with its reason, not an empty subtype (AC11)
dr_rs="$W/dr-reason"; rm -rf "$dr_rs"
( dr_repo "$dr_rs/repo" feat/x && dr_plan "$dr_rs/repo" alpha approved )
out=$(hl_py <<PY
import json, os, subprocess
import drive
os.chdir("$dr_rs/repo")
def timed_out(argv, cwd):
    raise subprocess.TimeoutExpired(argv, 3600)
rc = drive.main(["--plan", "docs/plans/alpha/plan.md"], runner=timed_out)
with open("docs/plans/alpha/run-state.json", encoding="utf-8") as fh:
    stop = json.load(fh)["stop_reason"]
print(f"rc={rc} stop={stop}")
PY
); rc=$?
check "drive: stage error stop shows reason" 0 "$rc" "$out" "rc=1 stop=stage error: timeout after 3600s"

# ── T7: run_stage reports stdout; drive takes caps and stdout from headless's public API ──
out=$(hl_py <<'PY'
from headless import run_stage
collected = []
S = '{"type": "result", "subtype": "success", "is_error": false, "result": "done", "total_cost_usd": 0.1}'
def fake(argv, cwd):
    return 0, S, ""
r = run_stage("code", "P", "sonnet", ".", budget_usd=1.0, tmp_dir=".", allowed_tools="Bash",
              runner=fake, on_stdout=collected.append)
print(f"collected_ok={collected == [S]} status={r.status}")
PY
); rc=$?
check "headless: run_stage reports stdout" 0 "$rc" "$out" "collected_ok=True status=ok"

out=$(python3 - "$ROOT/plugins/coding-pipeline/scripts/drive.py" <<'PY'
import ast, sys
tree = ast.parse(open(sys.argv[1], encoding="utf-8").read())
private = sorted(a.name for n in ast.walk(tree) if isinstance(n, ast.ImportFrom) and n.module == "headless"
                 for a in n.names if a.name.startswith("_"))
print(f"private={private}")
PY
); rc=$?
check "drive: imports no private headless names" 0 "$rc" "$out" "private=[]"

dr_b="$W/dr-t7"; rm -rf "$dr_b"
( dr_repo "$dr_b/repo" feat/x && dr_plan "$dr_b/repo" alpha approved )
out=$(hl_py <<PY
import os, subprocess
import drive
os.chdir("$dr_b/repo")
seen = []
def record_then_stop(argv, cwd):
    seen.append(argv)
    raise subprocess.TimeoutExpired(argv, 1)
rc = drive.main(["--plan", "docs/plans/alpha/plan.md"], runner=record_then_stop)
i = seen[0].index("--max-budget-usd")
print(f"budget={seen[0][i + 1]}")
PY
); rc=$?
check "drive: default budget 8" 0 "$rc" "$out" "budget=8.00"

out=$(hl_py <<PY
import json, os, subprocess
import drive
os.chdir("$dr_b/repo")
def timed_out(argv, cwd):
    raise subprocess.TimeoutExpired(argv, 1)
rc = drive.main(["--plan", "docs/plans/alpha/plan.md"], runner=timed_out)
with open("docs/plans/alpha/run-state.json", encoding="utf-8") as fh:
    stop = json.load(fh)["stop_reason"]
print(f"rc={rc} stop={stop}")
PY
); rc=$?
check "drive: stage timeout 3600" 0 "$rc" "$out" "rc=1 stop=stage error: timeout after 3600s"

out=$(python3 - "$ROOT" <<'PY'
import os, sys
root = sys.argv[1]
bad = []
for f in ["plugins/coding-pipeline/scripts/drive.py",
          "plugins/coding-pipeline/references/headless-runs.md", "README.md"]:
    text = open(os.path.join(root, f), encoding="utf-8").read()
    if "[--budget-usd 8]" not in text or "--budget-usd 3" in text:
        bad.append(f)
for f in ["bench/arms.json", "bench/README.md"]:
    text = open(os.path.join(root, f), encoding="utf-8").read()
    if "capped at USD 3" in text or "capped at USD 8" not in text:
        bad.append(f)
print(f"stale={bad}")
PY
); rc=$?
check "drive: budget default stated as 8 everywhere" 0 "$rc" "$out" "stale=[]"

out=$(br_py "$ROOT" <<'PY'
import importlib.util, os, sys
root = sys.argv[1]
spec = importlib.util.spec_from_file_location("bench_run", os.path.join(root, "bench", "run.py"))
mod = importlib.util.module_from_spec(spec); spec.loader.exec_module(mod)
import headless
caps_ok = (mod.STAGE_BUDGET_USD == headless.DEFAULT_BUDGET_USD == 8.0
           and mod.STAGE_TIMEOUT_S == headless.DEFAULT_TIMEOUT_S == 3600)
print(f"caps_ok={caps_ok}")
PY
); rc=$?
check "bench: caps follow headless defaults" 0 "$rc" "$out" "caps_ok=True"

# ── drive: --harness routes the stages through that CLI (T10, AC13) ──
# A fake codex on PATH is the only harness that runs; the claude spy must log no call.
ds_new harness feat/x
hx_bin="$W/drive-codex-bin"
mkdir -p "$hx_bin"
printf '#!/usr/bin/env bash\ntouch "$DRIVE_CODEX_MARK"\ncat "$DRIVE_CODEX_FIX"\n' > "$hx_bin/codex"
chmod +x "$hx_bin/codex"
printf '%s\n' '{"type":"thread.started","thread_id":"t1"}' \
    '{"type":"item.completed","item":{"type":"agent_message","text":"Implemented alpha."}}' \
    '{"type":"turn.completed"}' > "$W/codex-fixture.jsonl"
rm -rf "$DS_SPY"; mkdir -p "$DS_SPY"; : > "$DS_GLOG"; rm -f "$W/codex-called"
DS_OUT=$(cd "$DS_R" && PYTHONDONTWRITEBYTECODE=1 DRIVE_FIX="$DS_FIX" DRIVE_SPY="$DS_SPY" \
    DRIVE_GIT_LOG="$DS_GLOG" DRIVE_REAL_GIT="$DS_REAL_GIT" DRIVE_GIT_FAIL_COMMIT="" \
    DRIVE_CODEX_MARK="$W/codex-called" DRIVE_CODEX_FIX="$W/codex-fixture.jsonl" \
    PATH="$hx_bin:$DS_BIN:$PATH" python3 "$DR_PY" --plan docs/plans/alpha/plan.md --harness codex 2>&1); DS_RC=$?
[ -e "$W/codex-called" ] && [ "$(ds_calls)" = 0 ]; rc=$?
check "drive_harness_flag_selects_runner" 0 "$rc" "$DS_OUT"

r="$W/dr-harness"; dr_repo "$r" feat/x; dr_plan "$r" alpha approved
dr_go "$r" --plan docs/plans/alpha/plan.md --harness nope
check "drive_unknown_harness_exits_2" 2 "$DR_RC" "$DR_OUT" "is not one of claude, opencode, codex, deepseek"

# ── H1 (AC2): --model is resolved through harness.json model_tiers before any stage runs ──
# hd_run <cli> <repo> <drive args...> — a fake <cli> first on PATH records its argv one per line to
# $W/hd-<cli>.argv and touches $W/hd-<cli>.mark. Sets HD_OUT and HD_RC; both files are cleared first.
hd_run() {
    local cli="$1" repo="$2" bin="$W/hd-$1-bin"
    shift 2
    mkdir -p "$bin"
    cat > "$bin/$cli" <<'FAKE'
#!/usr/bin/env bash
printf '%s\n' "$@" > "$HD_ARGV"
touch "$HD_MARK"
FAKE
    chmod +x "$bin/$cli"
    rm -f "$W/hd-$cli.argv" "$W/hd-$cli.mark"
    HD_OUT=$(cd "$repo" && PYTHONDONTWRITEBYTECODE=1 HD_ARGV="$W/hd-$cli.argv" HD_MARK="$W/hd-$cli.mark" \
        PATH="$bin:$PATH" python3 "$DR_PY" "$@" 2>&1); HD_RC=$?
}

r="$W/hd-opencode"; dr_repo "$r" feat/x; dr_plan "$r" alpha approved
hd_run opencode "$r" --plan docs/plans/alpha/plan.md --harness opencode --model sonnet
awk 'prev == "-m" && $0 == "anthropic/claude-sonnet-5-5" { f = 1 } { prev = $0 } END { exit !f }' "$W/hd-opencode.argv" 2>/dev/null; rc=$?
check "hd_drive_opencode_model_resolved" 0 "$rc"

r="$W/hd-codex"; dr_repo "$r" feat/x; dr_plan "$r" alpha approved
hd_run codex "$r" --plan docs/plans/alpha/plan.md --harness codex --model opus
awk 'prev == "-c" && $0 == "model_reasoning_effort=high" { f = 1 } $0 == "-m" { m = 1 } { prev = $0 } END { exit !(f && !m) }' \
    "$W/hd-codex.argv" 2>/dev/null; rc=$?
check "hd_drive_codex_effort" 0 "$rc"

r="$W/hd-unknown"; dr_repo "$r" feat/x; dr_plan "$r" alpha approved
hd_run opencode "$r" --plan docs/plans/alpha/plan.md --harness opencode --model gpt9
case "$HD_OUT" in *"'opencode'"*"haiku, opus, sonnet"*) named=1 ;; *) named=0 ;; esac
[ "$HD_RC" = 2 ] && [ "$named" = 1 ] && [ ! -e "$W/hd-opencode.mark" ]; rc=$?
check "hd_drive_unknown_alias_rejected" 0 "$rc"

# The claude argv is the same with the flag and without it, and carries --model sonnet. The --add-dir
# temp path differs per run, so it is normalised; every other token must match.
# One repo for both runs: the prompt carries the repo path, so a second repo would differ in the prompt.
r="$W/hd-claude-repo"; dr_repo "$r" feat/x; dr_plan "$r" alpha approved
hd_run claude "$r" --plan docs/plans/alpha/plan.md --harness claude --model sonnet
cp "$W/hd-claude.argv" "$W/hd-claude-explicit.argv" 2>/dev/null
hd_run claude "$r" --plan docs/plans/alpha/plan.md --model sonnet
cp "$W/hd-claude.argv" "$W/hd-claude-default.argv" 2>/dev/null
out=$(PYTHONDONTWRITEBYTECODE=1 python3 -I - "$W/hd-claude-explicit.argv" "$W/hd-claude-default.argv" 2>&1 <<'PY'
import sys
def norm(path):
    argv = open(path, encoding="utf-8").read().split("\n")
    argv[argv.index("--add-dir") + 1] = "TMP"
    return argv
a, b = norm(sys.argv[1]), norm(sys.argv[2])
print("same=" + str(a == b) + " model=" + a[a.index("--model") + 1])
PY
); rc=$?
check "hd_drive_claude_argv_unchanged" 0 "$rc" "$out" "same=True model=sonnet"


# ── H4 (AC5): a missing or unreadable harness.json is a usage error that names the file ──
# drive.py reads harnesses/ beside its own scripts/, so each variant is a copy of scripts/ with a harnesses/
# tree that lacks the file, holds bad JSON, or lacks model_tiers. The fake opencode from hd_run must not run.
r="$W/hj-repo"; dr_repo "$r" feat/x; dr_plan "$r" alpha approved
hj_bad=0
for variant in missing invalid nokey; do
    fx="$W/hj-$variant"; rm -rf "$fx"; mkdir -p "$fx/harnesses/opencode"
    cp -R "$ROOT/plugins/coding-pipeline/scripts" "$fx/scripts"
    case "$variant" in
        invalid) printf '{not json' > "$fx/harnesses/opencode/harness.json" ;;
        nokey) printf '{}' > "$fx/harnesses/opencode/harness.json" ;;
    esac
    rm -f "$W/hj-$variant.mark"
    hj_out=$(cd "$r" && PYTHONDONTWRITEBYTECODE=1 HD_ARGV="$W/hj-$variant.argv" HD_MARK="$W/hj-$variant.mark" \
        PATH="$W/hd-opencode-bin:$PATH" python3 "$fx/scripts/drive.py" --plan docs/plans/alpha/plan.md \
        --harness opencode --model sonnet 2>&1); hj_rc=$?
    case "$hj_out" in *"harnesses/opencode/harness.json"*) hj_named=1 ;; *) hj_named=0 ;; esac
    case "$hj_out" in *Traceback*) hj_named=0 ;; esac
    if [ "$hj_rc" = 2 ] && [ "$hj_named" = 1 ] && [ ! -e "$W/hj-$variant.mark" ]; then :; else hj_bad=1; fi
done
check "hd_drive_missing_harness_json_usage" 0 "$hj_bad"

# ── S-L (review round 1, findings 1-3): harness.json shape, tier values, empty model_tiers ──
# sl_run <name> <harness.json text> <model> — a copy of scripts/ whose harnesses/opencode/harness.json holds
# <text>; drive.py runs against it with the fake opencode from hd_run. Sets SL_OUT, SL_RC; SL_MARK is touched
# only if the runner is reached.
sl_run() {
    local name="$1" text="$2" model="$3" fx="$W/sl-$1" r="$W/sl-repo-$1"
    rm -rf "$fx" "$r"; mkdir -p "$fx/harnesses/opencode"
    cp -R "$ROOT/plugins/coding-pipeline/scripts" "$fx/scripts"
    printf '%s' "$text" > "$fx/harnesses/opencode/harness.json"
    dr_repo "$r" feat/x; dr_plan "$r" alpha approved
    rm -f "$W/sl-$name.mark"
    SL_OUT=$(cd "$r" && PYTHONDONTWRITEBYTECODE=1 HD_ARGV="$W/sl-$name.argv" HD_MARK="$W/sl-$name.mark" \
        PATH="$W/hd-opencode-bin:$PATH" python3 "$fx/scripts/drive.py" --plan docs/plans/alpha/plan.md \
        --harness opencode --model "$model" 2>&1); SL_RC=$?
}

# sl_drive_harness_json_bad_shape — a non-object top level or a non-object model_tiers is a usage error naming
# the file, never an uncaught TypeError.
bad_shape=0
for variant in toplist tiersstring; do
    case "$variant" in
        toplist) text='[]' ;;
        tiersstring) text='{"model_tiers": "abc"}' ;;
    esac
    sl_run "$variant" "$text" sonnet
    case "$SL_OUT" in *"harnesses/opencode/harness.json"*) named=1 ;; *) named=0 ;; esac
    case "$SL_OUT" in *Traceback*) named=0 ;; esac
    if [ "$SL_RC" = 2 ] && [ "$named" = 1 ] && [ ! -e "$W/sl-$variant.mark" ]; then :; else bad_shape=1; fi
done
check "sl_drive_harness_json_bad_shape" 0 "$bad_shape"

# sl_drive_tier_value_rejected — a tier value that is not a bare model name is a usage error that names the
# alias, and no runner is reached. The value reaches argv, so it must be one token that cannot read as a flag.
bad_value=0
for value in "high -c sandbox_mode=x" "--x" ""; do
    sl_run value "{\"model_tiers\": {\"sonnet\": \"$value\"}}" sonnet
    case "$SL_OUT" in *"model_tiers['sonnet']"*) named=1 ;; *) named=0 ;; esac
    case "$SL_OUT" in *Traceback*) named=0 ;; esac
    if [ "$SL_RC" = 2 ] && [ "$named" = 1 ] && [ ! -e "$W/sl-value.mark" ]; then :; else bad_value=1; fi
done
check "sl_drive_tier_value_rejected" 0 "$bad_value"

# sl_drive_deepseek_no_model — DeepSeek's model_tiers is empty, so the dsh argv carries no model flag and the
# code stage still runs through it.
r="$W/sl-deepseek"; dr_repo "$r" feat/x; dr_plan "$r" alpha approved
sl_bin="$W/sl-deepseek-bin"; mkdir -p "$sl_bin"
cat > "$sl_bin/dsh" <<'FAKE'
#!/usr/bin/env bash
printf '%s\n' "$@" > "$SL_ARGV"
touch "$SL_MARK"
FAKE
chmod +x "$sl_bin/dsh"
rm -f "$W/sl-dsh.argv" "$W/sl-dsh.mark"
SL_OUT=$(cd "$r" && PYTHONDONTWRITEBYTECODE=1 SL_ARGV="$W/sl-dsh.argv" SL_MARK="$W/sl-dsh.mark" \
    PATH="$sl_bin:$PATH" python3 "$DR_PY" --plan docs/plans/alpha/plan.md --harness deepseek --model haiku 2>&1); SL_RC=$?
out=$(PYTHONDONTWRITEBYTECODE=1 python3 -I - "$W/sl-dsh.argv" "$r/docs/plans/alpha/run-state.json" 2>&1 <<'PY'
import json, sys
argv = open(sys.argv[1], encoding="utf-8").read().split("\n")
state = json.load(open(sys.argv[2], encoding="utf-8"))
no_model = not any(a in ("-m", "--model") or a.startswith("model") for a in argv) and "haiku" not in argv
ran = any(s.get("stage") == "code" for s in state.get("stages", []))
print(f"no_model={no_model} code_ran={ran}")
PY
); rc=$?
[ -e "$W/sl-dsh.mark" ] || rc=1
check "sl_drive_deepseek_no_model" 0 "$rc" "$out" "no_model=True code_ran=True"
