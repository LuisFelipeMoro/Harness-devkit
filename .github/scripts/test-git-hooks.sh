#!/usr/bin/env bash
# Behaviour tests for the git-hook Sensors (pre-commit / pre-push).
#
# CI already runs shellcheck and `bash -n` over these files, which proves they
# parse — not that they gate. Two defect classes survive a syntax check and are
# what this suite exists for:
#
#   1. Stack misrouting. A project matched by the wrong block runs another
#      stack's tools and never reaches its own.
#   2. A gate that prints a number it never compares, or that skips silently when
#      the number cannot be read. Both render as a pass, which is worse than
#      having no gate at all — the absence is at least visible.
#
# Every external the hooks shell out to is stubbed, so a case exercises the
# hook's own logic and never the machine's toolchain.
set -u
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
HOOKS="$ROOT/plugins/coding-pipeline/git-hooks"
# Per-run: a fixed path let two concurrent runs (CI shards, an agent and a human)
# rm -rf each other's fixtures mid-case.
WORK="$(mktemp -d "${TMPDIR:-/tmp}/devkit-githook-tests.XXXXXX")"
fail=0
pass=0


# fixture <name> — fresh directory with every external stubbed to a silent
# success. A case overwrites the specific stub whose output it is testing.
fixture() {
    local dir="$WORK/$1" bin
    bin="$dir/.stub-bin"
    mkdir -p "$bin"
    for t in cargo cargo-audit cargo-tarpaulin composer mvn npx npm flutter lcov dart go govulncheck \
             golangci-lint ktlint; do
        printf '#!/bin/sh\nexit 0\n' > "$bin/$t"
        chmod +x "$bin/$t"
    done
    printf '#!/bin/sh\nexit 0\n' > "$dir/gradlew"
    chmod +x "$dir/gradlew"
    printf '%s' "$dir"
}

# Deliberately NOT the caller's PATH. Prepending the stub dir to it leaves the real
# tools reachable further down, so a case asserting a tool is *absent* silently
# starts testing the machine instead of the hook — these tests passed until jscpd
# was installed on the author's box, then failed for a reason having nothing to do
# with the hook. /usr/bin and /bin carry git, python3 and the coreutils the hooks
# need; everything optional lives in /usr/local, /opt/homebrew or an npm prefix and
# stays out of reach unless a fixture stubs it explicitly.
run_hook() {        # run_hook <hook> <fixture-dir> — echoes output, returns exit code
    local hook="$1" dir="$2"
    # stdin is /dev/null: a hook that reads it must see EOF, never the open pipe
    # of whoever launched this suite (an open one hung a gate sweep for 2h38m).
    ( cd "$dir" && PATH="$dir/.stub-bin:/usr/bin:/bin" bash "$HOOKS/$hook" 2>&1 </dev/null )
}

expect_exit() {     # expect_exit <name> <hook> <fixture-dir> <want-exit>
    local name="$1" hook="$2" dir="$3" want="$4" got
    run_hook "$hook" "$dir" >/dev/null 2>&1; got=$?
    if [ "$got" = "$want" ]; then
        pass=$((pass + 1))
    else
        echo "FAIL: $name — $hook exited $got, expected $want"
        fail=1
    fi
}

expect_says() {     # expect_says <name> <hook> <fixture-dir> <yes|no> <substring>
    local name="$1" hook="$2" dir="$3" want="$4" needle="$5" out saw
    out="$(run_hook "$hook" "$dir")"
    case "$out" in *"$needle"*) saw=yes ;; *) saw=no ;; esac
    if [ "$saw" = "$want" ]; then
        pass=$((pass + 1))
    else
        echo "FAIL: $name — expected '$needle' present=$want, got present=$saw"
        fail=1
    fi
}

# ── Gradle routing: `android {}` may live in either DSL ──────────────────────
# Checking only build.gradle sends a Kotlin-DSL Android project down the Java
# branch, where `jacocoTestReport` is not even a registered task.
d="$(fixture kts-android)"
printf 'android {\n}\n' > "$d/build.gradle.kts"
mkdir -p "$d/build/reports/kover"
printf '<report name="app"><counter type="LINE" missed="5" covered="95"/></report>\n' \
    > "$d/build/reports/kover/report.xml"
expect_says "kts android reaches kotlin gates"  pre-push   "$d" yes "Kotlin Android"
expect_says "kts android skips java gates"      pre-push   "$d" no  "Java/Gradle"
expect_says "kts android reaches detekt"        pre-commit "$d" yes "Kotlin: detekt"
expect_says "kts android skips checkstyle"      pre-commit "$d" no  "Java/Gradle: checkstyle"

d="$(fixture groovy-android)"
printf 'android {\n}\n' > "$d/build.gradle"
mkdir -p "$d/build/reports/kover"
printf '<report name="app"><counter type="LINE" missed="5" covered="95"/></report>\n' \
    > "$d/build/reports/kover/report.xml"
expect_says "groovy android still routes to kotlin" pre-push "$d" yes "Kotlin Android"

d="$(fixture plain-gradle)"
printf 'plugins { id "java" }\n' > "$d/build.gradle"
mkdir -p "$d/build/reports/jacoco/test"
printf 'GROUP,PACKAGE,CLASS,IM,IC,BM,BC,LINE_MISSED,LINE_COVERED\napp,x,Foo,1,9,0,0,5,95\n' \
    > "$d/build/reports/jacoco/test/jacocoTestReport.csv"
expect_says "non-android gradle routes to java" pre-push "$d" yes "Java/Gradle"
expect_says "non-android gradle skips kotlin"   pre-push "$d" no  "Kotlin Android"

# ── Coverage gates must be able to fail ─────────────────────────────────────
# Each language: one run below its declared minimum, one at or above it, and —
# where the number is parsed out of tool output — one where it cannot be read.
# The unreadable case is the one that silently passed before.

# Rust ≥ 85%
d="$(fixture rust-low)"
printf '[package]\nname = "x"\n' > "$d/Cargo.toml"
printf '#!/bin/sh\n[ "$1" = tarpaulin ] && echo "70.00%% coverage, 7/10 lines covered"\nexit 0\n' \
    > "$d/.stub-bin/cargo"; chmod +x "$d/.stub-bin/cargo"
expect_exit "rust below threshold blocks" pre-push "$d" 1

d="$(fixture rust-ok)"
printf '[package]\nname = "x"\n' > "$d/Cargo.toml"
printf '#!/bin/sh\n[ "$1" = tarpaulin ] && echo "85.00%% coverage, 17/20 lines covered"\nexit 0\n' \
    > "$d/.stub-bin/cargo"; chmod +x "$d/.stub-bin/cargo"
expect_exit "rust at threshold passes" pre-push "$d" 0

d="$(fixture rust-unreadable)"
printf '[package]\nname = "x"\n' > "$d/Cargo.toml"
printf '#!/bin/sh\n[ "$1" = tarpaulin ] && echo "no coverage data"\nexit 0\n' \
    > "$d/.stub-bin/cargo"; chmod +x "$d/.stub-bin/cargo"
expect_exit "rust unmeasured coverage blocks" pre-push "$d" 1

# PHP ≥ 80%
php_stub() {        # php_stub <fixture-dir> <lines-percent>
    mkdir -p "$1/vendor/bin"
    printf '#!/bin/sh\nprintf "  Lines:    %s%%%% (7/10)\\n"\nexit 0\n' "$2" > "$1/vendor/bin/phpunit"
    chmod +x "$1/vendor/bin/phpunit"
}
d="$(fixture php-low)";  printf '{}\n' > "$d/composer.json"; php_stub "$d" "70.00"
expect_exit "php below threshold blocks" pre-push "$d" 1
d="$(fixture php-ok)";   printf '{}\n' > "$d/composer.json"; php_stub "$d" "80.00"
expect_exit "php at threshold passes" pre-push "$d" 0

# Java ≥ 85% — Maven reads JaCoCo's csv, Gradle the same file under build/
jacoco_csv() {      # jacoco_csv <path> <missed> <covered>
    mkdir -p "$(dirname "$1")"
    printf 'GROUP,PACKAGE,CLASS,IM,IC,BM,BC,LINE_MISSED,LINE_COVERED\napp,x,Foo,1,9,0,0,%s,%s\n' \
        "$2" "$3" > "$1"
}
d="$(fixture mvn-low)"; printf '<project/>\n' > "$d/pom.xml"
jacoco_csv "$d/target/site/jacoco/jacoco.csv" 30 70
expect_exit "maven below threshold blocks" pre-push "$d" 1

d="$(fixture mvn-ok)"; printf '<project/>\n' > "$d/pom.xml"
jacoco_csv "$d/target/site/jacoco/jacoco.csv" 5 95
expect_exit "maven at threshold passes" pre-push "$d" 0

d="$(fixture gradle-low)"; printf 'plugins { id "java" }\n' > "$d/build.gradle"
jacoco_csv "$d/build/reports/jacoco/test/jacocoTestReport.csv" 30 70
expect_exit "gradle below threshold blocks" pre-push "$d" 1

# Kotlin Android ≥ 85% — Kover emits a JaCoCo-shaped xml
kover_xml() {       # kover_xml <dir> <missed> <covered>
    mkdir -p "$1/build/reports/kover"
    printf '<report name="app"><counter type="LINE" missed="%s" covered="%s"/></report>\n' \
        "$2" "$3" > "$1/build/reports/kover/report.xml"
}
d="$(fixture kover-low)"; printf 'android {\n}\n' > "$d/build.gradle.kts"; kover_xml "$d" 30 70
expect_exit "kotlin below threshold blocks" pre-push "$d" 1
d="$(fixture kover-ok)";  printf 'android {\n}\n' > "$d/build.gradle.kts"; kover_xml "$d" 5 95
expect_exit "kotlin at threshold passes" pre-push "$d" 0

# Go and Flutter already compared their numbers; neither could fail when the
# number came back empty, which is the same hole one step later.
d="$(fixture go-unreadable)"
printf 'module x\n' > "$d/go.mod"
printf '#!/bin/sh\nexit 0\n' > "$d/.stub-bin/go"; chmod +x "$d/.stub-bin/go"
expect_exit "go unmeasured coverage blocks" pre-push "$d" 1

d="$(fixture flutter-unreadable)"
printf 'name: x\n' > "$d/pubspec.yaml"
printf '#!/bin/sh\necho "no valid records found"\nexit 0\n' > "$d/.stub-bin/lcov"
chmod +x "$d/.stub-bin/lcov"
expect_exit "flutter unmeasured coverage blocks" pre-push "$d" 1

# ── Duplication gate (all stacks) ───────────────────────────────────────────
# Copy-paste passes every other Sensor in the hook — lint, types and coverage are
# all clean on a perfect duplicate. The hook itself does not decide anything here:
# it runs jscpd, then honours dup-attribution.py's verdict (whose own split logic
# is tested in test-dup-attribution.sh). What these cases prove is the wiring —
# that the verdict is actually obeyed in both directions, that the gate speaks for
# repos with no stack markers at all, and that a missing tool degrades loudly
# instead of vanishing.

# dup_fixture <name> — a fixture that is also a git repo with a base commit, so
# the hook can resolve a merge-base and attribute at all.
dup_fixture() {
    local dir; dir="$(fixture "$1")"
    ( cd "$dir" || exit 1
      git init -q .; git config user.email t@t; git config user.name t
      git config commit.gpgsign false
      seq 1 40 | sed 's/^/legacy line /' > legacy.txt
      git add -A >/dev/null && git commit -qm base
      git branch -M main
      seq 1 30 | sed 's/^/new line /' > new.txt
      git add -A >/dev/null && git commit -qm delivery )
    printf '%s' "$dir"
}

# dup_stub <dir> <fileA> <startA> <endA> — a jscpd that writes the report the
# hook will read. The clone's location is what decides the verdict.
dup_stub() {
    local dir="$1"
    python3 - "$dir/canned-report.json" "$2" "$3" "$4" <<'PYEOF'
import json, sys
out, f, a, b = sys.argv[1:]
json.dump({"statistics": {"total": {"lines": 200}},
           "duplicates": [{"lines": int(b) - int(a) + 1,
                           "firstFile": {"name": f, "start": int(a), "end": int(b)},
                           "secondFile": {"name": "legacy.txt", "start": 1, "end": 20}}]},
          open(out, "w"))
PYEOF
    # Honours --output like jscpd does: the gate picks a per-run directory.
    printf '#!/bin/sh\nwhile [ $# -gt 0 ]; do [ "$1" = --output ] && out="$2"; shift; done\nmkdir -p "$out"\ncp "%s/canned-report.json" "$out/jscpd-report.json"\nexit 0\n' \
        "$dir" > "$dir/.stub-bin/jscpd"
    chmod +x "$dir/.stub-bin/jscpd"
}

# A clone in new.txt — a file this delivery added — is the delivery's own.
d="$(dup_fixture dup-introduced)"; dup_stub "$d" new.txt 1 30
expect_exit "introduced duplication blocks the push" pre-push "$d" 1
expect_says "…and names the offending pair"          pre-push "$d" yes "Introduced by this delivery"

# The same-sized clone, entirely inside code the delivery never touched, must not.
# Blocking here is what makes a team disable the hook on day one.
d="$(dup_fixture dup-preexisting)"; dup_stub "$d" legacy.txt 21 40
expect_exit "pre-existing duplication does not block" pre-push "$d" 0
expect_says "…and is reported as debt"                pre-push "$d" yes "Pre-existing debt"
expect_says "clean run reaches the end"               pre-push "$d" yes "pre-push gates passed"
expect_says "duplication gate is stack-agnostic"      pre-push "$d" yes "Duplication"

# Every optional tool in this hook warns when absent rather than blocking; a hook
# that dies on a machine without jscpd gets uninstalled, which costs every gate.
d="$(fixture dup-missing)"
expect_exit "missing jscpd does not block"  pre-push "$d" 0
expect_says "missing jscpd says UNENFORCED" pre-push "$d" yes "duplication UNENFORCED"

# ── dup-gate.sh --worktree (what /validate-code runs before anything is committed) ──
# gate_check <name> <0|1 result> — for cases that need arguments or post-conditions
# run_hook cannot express.
gate_check() {
    if [ "$2" = "0" ]; then pass=$((pass + 1)); else echo "FAIL: $1"; fail=1; fi
}
run_gate() {        # run_gate <fixture-dir> [args] — exit code of dup-gate.sh
    local dir="$1"; shift
    ( cd "$dir" && PATH="$dir/.stub-bin:/usr/bin:/bin" bash "$HOOKS/dup-gate.sh" "$@" >/dev/null 2>&1 )
}

# The assertions below (through the missing-jscpd check) capture `rc=$?` right
# after each command and branch on it, instead of `cmd; [ "$?" = ... ]` /
# `gate_check ... $?` — shellcheck flags the latter shape (SC2181-style:
# checking $? in a separate statement, then letting a later command's exit
# status leak into `gate_check`'s argument). No behaviour change.
#
# Attribution reads base...HEAD, so a clone that is only on disk is invisible to it
# unless the snapshot commits it. This is the whole reason the flag exists.
d="$(dup_fixture dup-wip)"
seq 1 30 | sed 's/^/wip line /' > "$d/wip.txt"
dup_stub "$d" wip.txt 1 30
before_status="$(git -C "$d" status --porcelain)"; before_head="$(git -C "$d" rev-parse HEAD)"
run_gate "$d" --worktree; rc=$?
if [ "$rc" = "1" ]; then ok=0; else ok=1; fi
gate_check "worktree mode blocks a clone that is not committed yet" "$ok"

# A gate is a read: the caller's tree, index, HEAD and worktree list come back as
# they were. A leaked worktree or commit is a mutation nobody asked for.
if [ "$(git -C "$d" status --porcelain)" = "$before_status" ] \
    && [ "$(git -C "$d" rev-parse HEAD)" = "$before_head" ] \
    && [ "$(git -C "$d" worktree list | wc -l | tr -d ' ')" = "1" ]; then
    ok=0
else
    ok=1
fi
gate_check "worktree mode leaves the repo exactly as it found it" "$ok"

# Without the flag the gate measures commits — what pre-push is about to send —
# so local work in progress is not charged to the push.
run_gate "$d"; rc=$?
if [ "$rc" = "0" ]; then ok=0; else ok=1; fi
gate_check "default mode does not charge uncommitted work" "$ok"

# From a subdirectory the snapshot must still place new files at their repo path;
# a cwd-relative untracked list dropped sub/wip.txt at the snapshot root, where
# the clone the report names does not exist.
d="$(dup_fixture dup-subdir)"
mkdir -p "$d/sub"; seq 1 30 | sed 's/^/sub line /' > "$d/sub/wip.txt"
dup_stub "$d" sub/wip.txt 1 30
( cd "$d/sub" && PATH="$d/.stub-bin:/usr/bin:/bin" bash "$HOOKS/dup-gate.sh" --worktree >/dev/null 2>&1 ); rc=$?
if [ "$rc" = "1" ]; then ok=0; else ok=1; fi
gate_check "worktree mode from a subdirectory snapshots files at their repo path" "$ok"

# Called explicitly, a missing tool is exit 2, never 0: /validate-code must be able
# to tell "clean" from "never measured".
d="$(fixture dup-gate-missing)"
run_gate "$d" --worktree; rc=$?
if [ "$rc" = "2" ]; then ok=0; else ok=1; fi
gate_check "missing jscpd exits 2 (UNENFORCED), not a pass" "$ok"

# dup_tree <name> <file>... — a git repo whose committed files are the given paths
# (parent directories created), and a jscpd stub that reports 0 lines. The stub's
# bin dir sits beside the repo, not inside it: the gate measures every file in the
# tree, so a stub inside it would be counted as the delivery's own source.
dup_tree() {
    local name="$1" dir bin f
    shift
    dir="$WORK/$name" bin="$WORK/$name-bin"
    mkdir -p "$dir" "$bin"
    ( cd "$dir" || exit 1
      git init -q .; git config user.email t@t; git config user.name t
      git config commit.gpgsign false
      for f in "$@"; do mkdir -p "$(dirname "$f")"; printf 'x\n' > "$f"; done
      git add -A >/dev/null && git commit -qm base )
    cat > "$bin/jscpd" <<'STUB'
#!/bin/sh
while [ $# -gt 0 ]; do [ "$1" = --output ] && out="$2"; shift; done
mkdir -p "$out"
printf '%s\n' '{"statistics":{"total":{"lines":0}},"duplicates":[]}' > "$out/jscpd-report.json"
exit 0
STUB
    chmod +x "$bin/jscpd"
    printf '%s' "$dir"
}

# A tree with nothing jscpd would scan (README.md is ignored by the gate) has no
# duplication to measure: a real zero, so it passes and says so.
d="$(dup_tree dup-docs-only README.md)"
out="$( cd "$d" && PATH="$WORK/dup-docs-only-bin:/usr/bin:/bin" bash "$HOOKS/dup-gate.sh" 2>&1 )"; rc=$?
if [ "$rc" = "0" ] && printf '%s' "$out" | grep -q "no source files to measure"; then ok=0; else ok=1; fi
gate_check "dup-gate: docs-only tree passes" "$ok"

# The same 0-line report beside real source is an unmeasured gate, not a pass.
d="$(dup_tree dup-zero-source a.go)"
out="$( cd "$d" && PATH="$WORK/dup-zero-source-bin:/usr/bin:/bin" bash "$HOOKS/dup-gate.sh" 2>&1 )"; rc=$?
if [ "$rc" = "1" ] && printf '%s' "$out" | grep -q "counted 0 lines"; then ok=0; else ok=1; fi
gate_check "dup-gate: zero lines with source still fails" "$ok"

# The no-source walk never reads an ignored tree: node_modules/sub is unreadable, so
# a walk that descends into it prints "Permission denied" — the gate must not.
d="$(dup_tree dup-prune-ignored README.md node_modules/sub/x.js)"
chmod 000 "$d/node_modules/sub"
out="$( cd "$d" && PATH="$WORK/dup-prune-ignored-bin:/usr/bin:/bin" bash "$HOOKS/dup-gate.sh" 2>&1 )"; rc=$?
chmod 700 "$d/node_modules/sub"
if [ "$rc" = "0" ] && printf '%s' "$out" | grep -q "no source files to measure" \
    && ! printf '%s' "$out" | grep -q "Permission denied"; then ok=0; else ok=1; fi
gate_check "dup-gate: no-source walk prunes ignored dirs" "$ok"

# Pruning an ignored tree must not hide real source that sits beside it.
d="$(dup_tree dup-prune-source node_modules/a.js src/b.go)"
out="$( cd "$d" && PATH="$WORK/dup-prune-source-bin:/usr/bin:/bin" bash "$HOOKS/dup-gate.sh" 2>&1 )"; rc=$?
if [ "$rc" = "1" ] && printf '%s' "$out" | grep -q "counted 0 lines" \
    && ! printf '%s' "$out" | grep -q "no source files to measure"; then ok=0; else ok=1; fi
gate_check "dup-gate: source beside ignored dirs still found" "$ok"

# The source walk stops at the first scannable file. It must stop find cleanly: git runs hooks with SIGPIPE
# ignored, so a find still writing into a closed pipe prints "find: stdout: …" (EPIPE) on every push. The tree
# holds enough names to overflow a pipe buffer, so find is still writing when the walk returns.
d="$(dup_tree dup-walk-epipe src/a.go)"
( cd "$d" && mkdir -p many && i=0 && while [ "$i" -lt 2500 ]; do : > "many/source_file_with_a_long_enough_name_$i.go"; i=$((i + 1)); done )
out="$( cd "$d" && PATH="$WORK/dup-walk-epipe-bin:/usr/bin:/bin" bash -c 'trap "" PIPE; exec bash "$0" --worktree' "$HOOKS/dup-gate.sh" 2>&1 )"; rc=$?
if [ "$rc" = "1" ] && printf '%s' "$out" | grep -q "counted 0 lines" \
    && ! printf '%s' "$out" | grep -q "find:"; then ok=0; else ok=1; fi
gate_check "dup-gate: source walk stops find without an EPIPE message" "$ok"

# ── release-content-guard.sh: PROGRESS.md, handoff snapshots and
# generated test output must never enter a commit or a push ─────────────────
# guard_repo <name> — a git repo carrying the real .devkit/release-exclude
# (committed), so the guard has patterns to check against.
guard_repo() {
    local dir; dir="$(fixture "$1")"
    ( cd "$dir" || exit 1
      git init -q .; git config user.email t@t; git config user.name t
      git config commit.gpgsign false
      mkdir -p .devkit
      cp "$ROOT/.devkit/release-exclude" .devkit/release-exclude
      git add -A >/dev/null && git commit -qm base
      git branch -M main )
    printf '%s' "$dir"
}

# expect_exit_says <name> <hook> <dir> <want-exit> <needle> — one row, one
# assertion: both the exit code and that the offending path was actually named.
expect_exit_says() {
    local name="$1" hook="$2" dir="$3" want="$4" needle="$5" out got ok
    out="$(run_hook "$hook" "$dir")"; got=$?
    ok=1
    [ "$got" = "$want" ] || ok=0
    case "$out" in *"$needle"*) ;; *) ok=0 ;; esac
    if [ "$ok" = 1 ]; then pass=$((pass + 1)); else
        echo "FAIL: $name — exit $got (want $want), missing '$needle' — got: $out"; fail=1
    fi
}

d="$(guard_repo guard-progress)"
printf 'session notes\n' > "$d/PROGRESS.md"
( cd "$d" && git add PROGRESS.md )
expect_exit_says "release-guard: PROGRESS.md cannot be committed" pre-commit "$d" 1 "PROGRESS.md"

d="$(guard_repo guard-handoff)"
mkdir -p "$d/docs"; printf 'snapshot\n' > "$d/docs/handoff-2026-01-01.md"
( cd "$d" && git add docs/handoff-2026-01-01.md )
expect_exit_says "release-guard: handoff doc cannot be committed" pre-commit "$d" 1 "docs/handoff-2026-01-01.md"

d="$(guard_repo guard-coverage)"
printf 'mode: atomic\n' > "$d/coverage.out"
( cd "$d" && git add coverage.out && git commit -qm "oops: generated coverage" )
expect_exit_says "release-guard: generated test output cannot be pushed" pre-push "$d" 1 "coverage.out"

d="$(guard_repo guard-static-tests)"
mkdir -p "$d/tests"
printf 'def test_x(): pass\n' > "$d/tests/test_x.py"
printf 'func TestX(t *testing.T) {}\n' > "$d/a_test.go"
printf 'echo hi\n' > "$d/test-x.sh"
( cd "$d" && git add tests/test_x.py a_test.go test-x.sh )
expect_exit "release-guard: static test sources pass" pre-commit "$d" 0

d="$(fixture guard-install)"
( cd "$d" && git init -q . >/dev/null )
( cd "$d" && bash "$ROOT/plugins/coding-pipeline/git-hooks/install.sh" >/dev/null 2>&1 )
if [ -x "$d/.git/hooks/release-content-guard.sh" ]; then
    pass=$((pass + 1))
else
    echo "FAIL: release-guard: installed beside the hooks — .git/hooks/release-content-guard.sh missing or not executable"
    fail=1
fi

# Installing from inside a linked worktree: there `.git` is a file, not a
# directory, so a hard-coded "$top/.git/hooks" path makes cp fail and, under
# set -e, aborts the whole devkit install half-way. Hooks live in the common
# git dir, shared by every worktree, which is where they must land.
d="$(fixture install-worktree)"
( cd "$d" && git init -q . && git -c user.email=t@t -c user.name=t commit -q --allow-empty -m base \
    && git worktree add -q wt >/dev/null 2>&1 )
rc=0
out="$(cd "$d/wt" && bash "$ROOT/plugins/coding-pipeline/git-hooks/install.sh" 2>&1)" || rc=$?
if [ "$rc" = "0" ] && [ -x "$d/.git/hooks/pre-commit" ] && [ -x "$d/.git/hooks/release-content-guard.sh" ]; then
    pass=$((pass + 1))
else
    echo "FAIL: install: hooks install from a linked worktree — exit $rc, hooks missing from the common git dir: $out"
    fail=1
fi

# Every tracked file of the real devkit repo, restaged in a throwaway repo —
# a dry run over `git ls-files` that must pass: the guard must not false-fire
# on the repo's own real sources or docs that merely mention PROGRESS.md.
d="$(guard_repo guard-self)"
while IFS= read -r f; do
    mkdir -p "$d/$(dirname "$f")"
    cp "$ROOT/$f" "$d/$f" 2>/dev/null || : > "$d/$f"
done < <(git -C "$ROOT" ls-files)
( cd "$d" && git add -A )
expect_exit "release-guard: this repository passes its own guard" pre-commit "$d" 0

# ── pre-push reads git's own ref-line protocol: guard exactly what is being
# published, not a merge-base guess ───────────────────────────────────────────
zero_sha="0000000000000000000000000000000000000000"

# run_push <dir> <local-sha> <remote-sha> — feeds one git pre-push stdin ref
# line (<local ref> <local sha1> <remote ref> <remote sha1>), exactly the shape
# git itself pipes in; echoes output, returns exit code.
run_push() {
    local dir="$1" lsha="$2" rsha="$3"
    ( cd "$dir" && printf 'refs/heads/main %s refs/heads/main %s\n' "$lsha" "$rsha" \
        | PATH="$dir/.stub-bin:/usr/bin:/bin" bash "$HOOKS/pre-push" origin "$dir" 2>&1 )
}

# A silent, open stdin (a FIFO a `sleep 15` holds open read-write and never
# writes to, so even a regressed hook ends once it exits) must not hang the hook: the bounded read gives up and the fallback
# base resolution still catches the offending commit.
d="$(guard_repo push-silent-stdin)"
( cd "$d" && printf 'mode: atomic\n' > coverage.out && git add coverage.out && git commit -qm "oops: coverage" )
mkfifo "$d/silent.fifo"
sleep 15 <>"$d/silent.fifo" &
holder=$!
t0="$(date +%s)"
out="$( cd "$d" && DEVKIT_PUSH_STDIN_TIMEOUT=1 PATH="$d/.stub-bin:/usr/bin:/bin" bash "$HOOKS/pre-push" origin "$d" 2>&1 <"$d/silent.fifo" )"; got=$?
t1="$(date +%s)"
kill "$holder" 2>/dev/null; wait "$holder" 2>/dev/null
ok=1; [ "$got" = "1" ] || ok=0
case "$out" in *"coverage.out"*) ;; *) ok=0 ;; esac
[ $((t1 - t0)) -lt 8 ] || ok=0
if [ "$ok" = 1 ]; then pass=$((pass + 1)); else
    echo "FAIL: pre-push: silent open stdin does not hang — exit $got after $((t1 - t0))s, got: $out"; fail=1
fi

# Every piped ref line is read, not just the first: the offending range is the
# second line, the first range is clean.
d="$(guard_repo push-two-lines)"
( cd "$d" && printf 'clean\n' > c1.txt && git add c1.txt && git commit -qm "clean one" )
sha1="$(cd "$d" && git rev-parse HEAD)"
base_sha="$(cd "$d" && git rev-parse HEAD~1)"
( cd "$d" && printf 'mode: atomic\n' > coverage.out && git add coverage.out && git commit -qm "oops: coverage" )
sha2="$(cd "$d" && git rev-parse HEAD)"
out="$( cd "$d" && printf 'refs/heads/a %s refs/heads/a %s\nrefs/heads/main %s refs/heads/main %s\n' "$sha1" "$base_sha" "$sha2" "$sha1" \
    | PATH="$d/.stub-bin:/usr/bin:/bin" bash "$HOOKS/pre-push" origin "$d" 2>&1 )"; got=$?
ok=1; [ "$got" = "1" ] || ok=0
case "$out" in *"coverage.out"*) ;; *) ok=0 ;; esac
if [ "$ok" = 1 ]; then pass=$((pass + 1)); else
    echo "FAIL: pre-push: every piped ref line is read — exit $got, got: $out"; fail=1
fi

# New branch (remote sha all zeros): every commit `git rev-list <lsha> --not
# --remotes` finds is checked on its own, not just the tip's net diff — an
# offending file two commits back, under an otherwise-clean tip, is still caught.
d="$(guard_repo guard-newbranch)"
( cd "$d" && printf 'session notes\n' > PROGRESS.md && git add PROGRESS.md && git commit -qm "oops: progress"
  printf 'clean\n' > c.txt && git add c.txt && git commit -qm "clean tail commit" )
lsha="$(cd "$d" && git rev-parse HEAD)"
out="$(run_push "$d" "$lsha" "$zero_sha")"; got=$?
ok=1; [ "$got" = "1" ] || ok=0
case "$out" in *"PROGRESS.md"*) ;; *) ok=0 ;; esac
if [ "$ok" = 1 ]; then pass=$((pass + 1)); else
    echo "FAIL: release-guard: pre-push checks every pushed commit — exit $got, got: $out"; fail=1
fi

# Merge commits must be checked too: `git diff-tree` prints nothing for a
# merge commit unless told to diff it against each parent — the commonest
# integration flow (resolve a conflict, commit the merge) let offending
# content ride a new-branch push straight through.
d="$(guard_repo guard-merge-resolution)"
( cd "$d" || exit 1
  printf 'base line\n' > shared.txt
  git add shared.txt && git commit -qm "add shared file"
  git checkout -q -b branch-a
  printf 'branch-a line\n' > shared.txt
  git commit -qam "branch-a edits shared line"
  git checkout -q main
  git checkout -q -b branch-b
  printf 'branch-b line\n' > shared.txt
  git commit -qam "branch-b edits shared line"
  git checkout -q branch-a
  git merge branch-b -q >/dev/null 2>&1
  printf 'resolved line\n' > shared.txt
  printf 'session notes from merge resolution\n' > PROGRESS.md
  git add -f PROGRESS.md shared.txt
  git commit -qm "merge branch-b into branch-a: resolve conflict" )
lsha="$(cd "$d" && git rev-parse HEAD)"
out="$(run_push "$d" "$lsha" "$zero_sha")"; got=$?
ok=1; [ "$got" = "1" ] || ok=0
case "$out" in *"PROGRESS.md"*) ;; *) ok=0 ;; esac
if [ "$ok" = 1 ]; then pass=$((pass + 1)); else
    echo "FAIL: release-guard: merge resolution content is checked on a new-branch push — exit $got, got: $out"; fail=1
fi

# Existing branch: uses exactly <remote sha>..<local sha>. Content already on
# the remote (before rsha) is never re-flagged; only the delta is checked, and
# an offending file inside that delta is still caught.
d="$(guard_repo guard-remoterange)"
( cd "$d" && printf 'session notes\n' > PROGRESS.md && git add PROGRESS.md && git commit -qm "already on remote" )
rsha="$(cd "$d" && git rev-parse HEAD)"
( cd "$d" && printf 'mode: atomic\n' > coverage.out && git add coverage.out && git commit -qm "oops: coverage"
  printf 'clean\n' > c.txt && git add c.txt && git commit -qm "clean tail commit" )
lsha="$(cd "$d" && git rev-parse HEAD)"
out="$(run_push "$d" "$lsha" "$rsha")"; got=$?
ok=1; [ "$got" = "1" ] || ok=0
case "$out" in *"coverage.out"*) ;; *) ok=0 ;; esac
case "$out" in *"PROGRESS.md"*) ok=0 ;; esac
if [ "$ok" = 1 ]; then pass=$((pass + 1)); else
    echo "FAIL: release-guard: pre-push uses the remote sha range — exit $got, got: $out"; fail=1
fi

# A git failure (not an offending path) must read as UNMEASURED, never as
# clean — a `< <(...)` process substitution swallows git's own exit status,
# so a failed `git diff-tree` (corrupt object, transient error) silently
# looked like an empty, harmless path list. Stub `git` so
# every subcommand passes through to the real binary except `diff-tree`,
# which exits 128 the way a real failure would.
d="$(guard_repo guard-gitfail)"
( cd "$d" && printf 'clean\n' > c.txt && git add c.txt && git commit -qm "clean commit" )
gitfail_sha="$(cd "$d" && git rev-parse HEAD)"
realgit="$(command -v git)"
cat > "$d/.stub-bin/git" <<STUB
#!/usr/bin/env bash
if [ "\$1" = "diff-tree" ]; then
    exit 128
fi
exec "$realgit" "\$@"
STUB
chmod +x "$d/.stub-bin/git"
out="$(cd "$d" && PATH="$d/.stub-bin:/usr/bin:/bin" bash "$HOOKS/release-content-guard.sh" --commits "$gitfail_sha" 2>&1)"; got=$?
ok=1
[ "$got" = "2" ] || ok=0
case "$out" in *"$gitfail_sha"*) ;; *) ok=0 ;; esac
case "$out" in *"UNMEASURED"*) ;; *) ok=0 ;; esac
if [ "$ok" = 1 ]; then pass=$((pass + 1)); else
    echo "FAIL: release-guard: a git failure is unmeasured, not clean — exit $got (want 2), got: $out"; fail=1
fi

# Octopus merges (3+ parents) must be checked exactly like a 2-parent merge:
# `git diff-tree -m` diffs each parent separately, so a merge with more than
# one non-first parent must still surface content only introduced by the
# merge commit itself (verified by hand once; this
# pins it in the suite). Three branches each add their own file (no
# overlapping paths, so the octopus merge is conflict-free), then coverage.out
# is staged and committed as part of the merge itself.
d="$(guard_repo guard-octopus)"
( cd "$d" || exit 1
  git checkout -q -b branch-a
  printf 'a\n' > a.txt
  git add a.txt && git commit -qm "branch-a adds a.txt"
  git checkout -q main
  git checkout -q -b branch-b
  printf 'b\n' > b.txt
  git add b.txt && git commit -qm "branch-b adds b.txt"
  git checkout -q main
  git checkout -q -b branch-c
  printf 'c\n' > c.txt
  git add c.txt && git commit -qm "branch-c adds c.txt"
  git checkout -q branch-a
  git merge branch-b branch-c --no-commit -q >/dev/null 2>&1
  printf 'mode: atomic\n' > coverage.out
  git add -f coverage.out
  git commit -qm "octopus merge: branch-a + branch-b + branch-c, adds coverage.out" )
octopus_parents="$(cd "$d" && git rev-list --parents -n1 HEAD | wc -w | tr -d ' ')"
lsha="$(cd "$d" && git rev-parse HEAD)"
out="$(run_push "$d" "$lsha" "$zero_sha")"; got=$?
ok=1
[ "$got" = "1" ] || ok=0
[ "$octopus_parents" = "4" ] || ok=0
case "$out" in *"coverage.out"*) ;; *) ok=0 ;; esac
if [ "$ok" = 1 ]; then pass=$((pass + 1)); else
    echo "FAIL: release-guard: octopus merge content is checked — exit $got (want 1), parents=$octopus_parents (want 4), got: $out"; fail=1
fi

# A clean merge (2 parents, source files only) must not be blocked — no false
# positive from checking merge commits with -m.
d="$(guard_repo guard-clean-merge)"
( cd "$d" || exit 1
  git checkout -q -b branch-a
  printf 'a\n' > a.txt
  git add a.txt && git commit -qm "branch-a adds a.txt"
  git checkout -q main
  git checkout -q -b branch-b
  printf 'b\n' > b.txt
  git add b.txt && git commit -qm "branch-b adds b.txt"
  git checkout -q branch-a
  git merge branch-b -q --no-edit )
lsha="$(cd "$d" && git rev-parse HEAD)"
out="$(run_push "$d" "$lsha" "$zero_sha")"; got=$?
if [ "$got" = "0" ]; then pass=$((pass + 1)); else
    echo "FAIL: release-guard: clean merge is not blocked — exit $got (want 0), got: $out"; fail=1
fi

# Branch deletion (local sha all zeros): nothing is being published, so the
# guard is skipped even though the deleted branch's history has offending
# content — a deletion push must never be blocked.
d="$(guard_repo guard-deletion)"
( cd "$d" && printf 'session notes\n' > PROGRESS.md && git add PROGRESS.md && git commit -qm "oops: progress" )
rsha="$(cd "$d" && git rev-parse HEAD)"
out="$(run_push "$d" "$zero_sha" "$rsha")"; got=$?
if [ "$got" = "0" ]; then pass=$((pass + 1)); else
    echo "FAIL: release-guard: branch deletion push is skipped — exit $got, got: $out"; fail=1
fi

# A path nested under a subdirectory must be caught exactly like one at the
# repo root — the defaults in .devkit/release-exclude are depth-agnostic.
d="$(guard_repo guard-nested-coverage)"
mkdir -p "$d/backend"
printf 'mode: atomic\n' > "$d/backend/coverage.out"
( cd "$d" && git add backend/coverage.out )
expect_exit_says "release-guard: nested generated output is caught" pre-commit "$d" 1 "backend/coverage.out"

# ── shared base resolution (RD2): dup-gate.sh must depend on base-lib.sh, not
# carry its own re-typed copy of the base-resolution loop — moving the shared
# file aside has to visibly degrade dup-gate.sh's attribution, or the two never
# shared anything to begin with.
d="$(fixture dup-shared-base)"
( cd "$d" && git init -q . && git config user.email t@t && git config user.name t && git config commit.gpgsign false
  printf 'hi\n' > a.txt && git add -A && git commit -qm base )
base_lib_real="$HOOKS/base-lib.sh"
mv "$base_lib_real" "$base_lib_real.disabled"
# HOME points away from a real install: dup-gate.sh falls back to the copy under
# ~/.claude, which would otherwise hide the moved file on a machine with the devkit.
out="$( cd "$d" && HOME="$d" PATH="$d/.stub-bin:/usr/bin:/bin" bash "$HOOKS/dup-gate.sh" 2>&1 )"
mv "$base_lib_real.disabled" "$base_lib_real"
case "$out" in *"base-lib.sh not found"*) ok=0 ;; *) ok=1 ;; esac
gate_check "dup-gate: base resolution shared with the release guard" "$ok"

d="$(guard_repo guard-extend)"
printf '*.tmp\n' >> "$d/.devkit/release-exclude"
printf 'scratch\n' > "$d/x.tmp"
( cd "$d" && git add x.tmp .devkit/release-exclude )
expect_exit_says "release-guard: patterns come from the committed file" pre-commit "$d" 1 "x.tmp"

# ── pre-commit: a staged new Go test must be named after its source ─────────
# gtn_repo <name> — a git repo with foo.go committed as the base; the fixture's
# stubs stay untracked because each case stages only what it is testing.
gtn_repo() {
    local d
    d="$(fixture "$1")"
    ( cd "$d" && git init -q . && git config user.email t@t && git config user.name t \
        && printf 'package x\n' > foo.go && git add foo.go && git commit -q -m base )
    printf '%s' "$d"
}

d="$(gtn_repo gtn-unpaired)"
printf 'package x\n' > "$d/bar_test.go"
( cd "$d" && git add bar_test.go )
expect_exit_says "pre-commit: blocks staged unpaired go test" pre-commit "$d" 1 "go-test-name:"

d="$(gtn_repo gtn-paired)"
printf 'package x\n' > "$d/foo_test.go"
( cd "$d" && git add foo_test.go )
expect_exit "pre-commit: allows staged paired go test" pre-commit "$d" 0

# A misnamed test already committed is name debt, not this commit's: only the
# added paths are judged, so an edit to it must pass.
d="$(gtn_repo gtn-modified)"
printf 'package x\n' > "$d/bar_test.go"
( cd "$d" && git add bar_test.go && git commit -q -m "misnamed test before this change" \
    && printf '// edited\n' >> bar_test.go && git add bar_test.go )
expect_exit "pre-commit: ignores modified test file" pre-commit "$d" 0

# ── go-test-name.sh: the stem is a literal file-name part, never a glob ─────
# A glob character in a test's name must not match a different source's name, so
# foo*_test.go is not paired by foobar_linux.go (SEC-6).
d="$WORK/gtn-glob-stem"; mkdir -p "$d"
printf 'package x\n' > "$d/foo*_test.go"; printf 'package x\n' > "$d/foobar_linux.go"
out="$( cd "$d" && bash "$HOOKS/go-test-name.sh" 'foo*_test.go' 2>&1 )"; rc=$?
if [ "$rc" = "1" ] && printf '%s' "$out" | grep -qF "go-test-name: foo*_test.go"; then ok=0; else ok=1; fi
gate_check "go-test-guard: glob stem matched literally" "$ok"

# A platform split (foo_linux.go with no foo.go) still pairs the plain test.
d="$WORK/gtn-platform-split"; mkdir -p "$d"
printf 'package x\n' > "$d/foo_test.go"; printf 'package x\n' > "$d/foo_linux.go"
out="$( cd "$d" && bash "$HOOKS/go-test-name.sh" foo_test.go 2>&1 )"; rc=$?
if [ "$rc" = "0" ] && [ -z "$out" ]; then ok=0; else ok=1; fi
gate_check "go-test-guard: platform split still pairs" "$ok"

# The breach text names the directory's other tests, sorted, with the path's own file left out.
# With no other test it says so: its source's _test.go. Both are the exact words a fixer reads.
d="$WORK/gtn-candidates"; mkdir -p "$d"
printf 'package x\n' > "$d/x.go"
for t in a_test.go b_test.go c_test.go; do printf 'package x\n' > "$d/$t"; done
out="$( cd "$d" && bash "$HOOKS/go-test-name.sh" b_test.go 2>&1 )"; rc=$?
if [ "$rc" = "1" ] && [ "$out" = "go-test-name: b_test.go — no b.go in .; rename it after the source it tests or add the tests to a_test.go, c_test.go" ]; then ok=0; else ok=1; fi
gate_check "go-test-guard: breach names the other tests, own file left out" "$ok"

d="$WORK/gtn-fallback"; mkdir -p "$d/fb"
printf 'package x\n' > "$d/fb/util.go"; printf 'package x\n' > "$d/fb/foo_test.go"
out="$( cd "$d" && bash "$HOOKS/go-test-name.sh" fb/foo_test.go 2>&1 )"; rc=$?
if [ "$rc" = "1" ] && [ "$out" = "go-test-name: fb/foo_test.go — no foo.go in fb; rename it after the source it tests or add the tests to its source's _test.go" ]; then ok=0; else ok=1; fi
gate_check "go-test-guard: lone unpaired test names its source's _test.go" "$ok"

# An empty stem (mix/_test.go) reads "no .go in mix", never "_test.go.go"; a leading ./ is kept.
d="$WORK/gtn-empty-stem"; mkdir -p "$d/mix" "$d/mix2"
printf 'package x\n' > "$d/mix/other.go"; printf 'package x\n' > "$d/mix2/other.go"
printf 'package x\n' > "$d/mix/_test.go"; printf 'package x\n' > "$d/mix2/_test.go"
out="$( cd "$d" && bash "$HOOKS/go-test-name.sh" mix/_test.go 2>&1 )"; rc=$?
if [ "$rc" = "1" ] && printf '%s' "$out" | grep -qF "no .go in mix;" && ! printf '%s' "$out" | grep -qF "_test.go.go"; then ok=0; else ok=1; fi
gate_check "go-test-guard: empty stem reads no .go in mix" "$ok"
out="$( cd "$d" && bash "$HOOKS/go-test-name.sh" ./mix2/_test.go 2>&1 )"; rc=$?
if [ "$rc" = "1" ] && printf '%s' "$out" | grep -qF "no .go in ./mix2;"; then ok=0; else ok=1; fi
gate_check "go-test-guard: empty stem keeps a leading ./ in the directory" "$ok"

# ── pre-commit: golangci-lint's fast flag follows its major version ─────────
# golangci-lint v2 has no --fast, so one flag for both majors blocked every Go
# commit. Each case records the argv the hook hands golangci-lint; the stub
# prints the version line the case names.

# golangci_test_fixture <name> <version-line> — a git repo with a staged,
# formatted Go file; gofmt prints nothing, golangci-lint reports <version-line>
# for `version` and records its argv for `run`.
golangci_test_fixture() {
    local d
    d="$(fixture "$1")"
    printf '%s\n' "$2" > "$d/golangci-version"
    printf '#!/bin/sh\nexit 0\n' > "$d/.stub-bin/gofmt"
    chmod +x "$d/.stub-bin/gofmt"
    sed "s|@DIR@|$d|g" > "$d/.stub-bin/golangci-lint" <<'STUB'
#!/bin/sh
if [ "$1" = version ]; then cat "@DIR@/golangci-version"; exit 0; fi
printf '%s\n' "$*" > "@DIR@/argv.txt"
exit 0
STUB
    chmod +x "$d/.stub-bin/golangci-lint"
    ( cd "$d" && git init -q . && git config user.email t@t && git config user.name t \
        && printf 'module x\n\ngo 1.22\n' > go.mod \
        && printf 'package x\n\nfunc F() {}\n' > x.go \
        && git add go.mod x.go && git commit -q -m base \
        && printf 'package x\n\nfunc G() {}\n' > y.go && git add y.go )
    printf '%s' "$d"
}

# golangci_test_argv <name> <fixture-dir> <want-argv> — the hook exits 0 and the
# golangci-lint run received exactly <want-argv>.
golangci_test_argv() {
    local name="$1" dir="$2" want="$3" rc got=""
    run_hook pre-commit "$dir" >/dev/null 2>&1; rc=$?
    [ -f "$dir/argv.txt" ] && got="$(cat "$dir/argv.txt")"
    if [ "$rc" = "0" ] && [ "$got" = "$want" ]; then
        pass=$((pass + 1))
    else
        echo "FAIL: $name — exit $rc, golangci-lint run argv '$got' (want '$want')"
        fail=1
    fi
}

d="$(golangci_test_fixture gl-v2 'golangci-lint has version 2.13.2')"
golangci_test_argv "pre-commit: golangci v2 uses fast-only" "$d" "run --fast-only"

d="$(golangci_test_fixture gl-v1 'golangci-lint has version 1.64.8')"
golangci_test_argv "pre-commit: golangci v1 keeps fast" "$d" "run --fast"

d="$(golangci_test_fixture gl-unknown 'garbage')"
golangci_test_argv "pre-commit: unknown version runs plain" "$d" "run"

# No --config in the argv: the offered template is never forced on a repo, so a
# repo without .golangci.yml is linted with golangci-lint's own defaults.
d="$(golangci_test_fixture gl-no-config 'golangci-lint has version 2.13.2')"
[ ! -e "$d/.golangci.yml" ] || { echo "FAIL: pre-commit: never forces devkit config — fixture has a .golangci.yml"; fail=1; }
golangci_test_argv "pre-commit: never forces devkit config" "$d" "run --fast-only"

# ── golangci.yml: the offered baseline is a valid v2 config with the 16 linters ─
# Config file, not a hook: the check is validity, not a break. The names are read
# from the file; `config verify` runs only when a v2 binary is present. With none,
# the row prints UNMEASURED and does not count as a pass.
golangci_test_template() {
    local f="$HOOKS/golangci.yml" n bin="" ver="" missing=""
    grep -qxF 'version: "2"' "$f" || missing=" version-key"
    for n in govet staticcheck errcheck errorlint nilerr forcetypeassert gosec bodyclose \
             sqlclosecheck contextcheck noctx copyloopvar unused ineffassign revive modernize; do
        grep -qxF "    - $n" "$f" || missing="$missing $n"
    done
    if [ -n "$missing" ]; then
        echo "FAIL: golangci template: baseline linters — missing:$missing"; fail=1; return
    fi
    pass=$((pass + 1))

    if command -v golangci-lint >/dev/null 2>&1; then bin="golangci-lint"
    elif [ -x "$HOME/go/bin/golangci-lint" ]; then bin="$HOME/go/bin/golangci-lint"; fi
    [ -n "$bin" ] && ver="$("$bin" version 2>/dev/null || true)"
    case "$ver" in
        *"version 2."*) ;;
        *) echo "UNMEASURED: golangci template config verify — no v2 golangci-lint binary"; return ;;
    esac
    if "$bin" config verify --config "$f" >/dev/null 2>&1; then
        pass=$((pass + 1))
    else
        echo "FAIL: golangci template: baseline linters — '$bin config verify' rejected $f"; fail=1
    fi
}
golangci_test_template

rm -rf "$WORK"
echo "git-hook tests: $pass passed, exit=$fail"
exit $fail
