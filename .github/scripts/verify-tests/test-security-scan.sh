# shellcheck shell=bash
# ── security-scan: "0 candidates" must mean scanned, not skipped ────────────
out=$(bash "$V/security-scan.sh" "" 2>&1); rc=$?
check "security-scan: empty path is UNMEASURED, not 0 candidates" 2 "$rc" "$out" "UNMEASURED"
bash "$V/security-scan.sh" "$W/does-not-exist" >/dev/null 2>&1; rc=$?
check "security-scan: missing path is UNMEASURED" 2 "$rc"
# Prose that names a dangerous call is not a call; code that makes one is.
mkdir -p "$W/sec"
printf 'Never use eval( on input.\n' > "$W/sec/guide.md"
printf 'const r = eval(userInput);\n' > "$W/sec/app.js"
out=$(bash "$V/security-scan.sh" "$W/sec" 2>&1); rc=$?
check "security-scan: code hit reported" 0 "$rc" "$out" "app.js:1"
case "$out" in *guide.md*) echo "FAIL: security-scan: markdown prose reported as a candidate"; fail=1 ;; *) pass=$((pass + 1)) ;; esac

# ── security-scan --diff: diff-scoped candidates ────────────────
# TV-S0a: positional mode unchanged on code hit — reuses the "$W/sec" fixture
# built above (guide.md + app.js), no need to recreate it.
out=$(bash "$V/security-scan.sh" "$W/sec" 2>&1); rc=$?
check "security-scan: positional mode unchanged on code hit" 0 "$rc" "$out" "app.js:1"

# TV-S0b: empty path still UNMEASURED (preserved test)
out=$(bash "$V/security-scan.sh" "" 2>&1); rc=$?
check "security-scan: empty path still UNMEASURED" 2 "$rc" "$out" "UNMEASURED"

# Scans only changed files
repo1="$W/repo1"
mkrepo "$repo1"
cd "$repo1" || exit
# Switch to release/x-abc and add old.js
git checkout -q release/x-abc || exit
printf 'eval(x)\n' > old.js
git -c user.email=t@t -c user.name=t add old.js
git -c user.email=t@t -c user.name=t commit -q -m "release with old.js"
# Switch to feat/abc-s1 and add new.js
git checkout -q feat/abc-s1 || exit
printf 'fetch(url)\n' > new.js
git -c user.email=t@t -c user.name=t add new.js
git -c user.email=t@t -c user.name=t commit -q -m "feat: add new.js"
# Add another file with a security pattern to test multiple commits
printf 'eval(x)\n' > newer.js
git -c user.email=t@t -c user.name=t add newer.js
git -c user.email=t@t -c user.name=t commit -q -m "feat: add newer.js"
out=$(bash "$V/security-scan.sh" --diff release/x-abc 2>&1); rc=$?
check "security-scan --diff: scans only changed files" 0 "$rc" "$out" "new.js:1"
case "$out" in *newer.js:1*) pass=$((pass + 1)) ;; *) echo "FAIL: security-scan --diff: scans only changed files — missing newer.js:1"; fail=1 ;; esac
case "$out" in *old.js*) echo "FAIL: security-scan --diff: scans only changed files — old.js (outside the diff) leaked into output"; fail=1 ;; *) pass=$((pass + 1)) ;; esac
cd - >/dev/null || exit

# Empty diff is UNMEASURED
repo2="$W/repo2"
mkrepo "$repo2"
cd "$repo2" || exit
out=$(bash "$V/security-scan.sh" --diff release/x-abc 2>&1); rc=$?
check "security-scan --diff: empty diff is UNMEASURED" 2 "$rc" "$out" "empty diff"
cd - >/dev/null || exit

# Only-deleted diff is UNMEASURED
repo2b="$W/repo2b"
mkrepo "$repo2b"
cd "$repo2b" || exit
# On feat/abc-s1, delete base.txt (exists on both branches from mkrepo)
git checkout -q feat/abc-s1 || exit
git rm -q base.txt
git -c user.email=t@t -c user.name=t commit -q -m "feat: remove base.txt"
out=$(bash "$V/security-scan.sh" --diff release/x-abc 2>&1); rc=$?
check "security-scan --diff: only-deleted diff is UNMEASURED" 2 "$rc" "$out" "empty diff"
cd - >/dev/null || exit

# Newline in file name is scanned: a `tr '\0' '\n'` split
# on the NUL-separated git diff list turns one file with an embedded newline
# into two missing paths, silently dropping it out of the scan.
repo2c="$W/repo2c"
mkrepo "$repo2c"
cd "$repo2c" || exit
nlfile=$'evil\nline.js'
printf 'eval(x)\n' > "$nlfile"
git -c user.email=t@t -c user.name=t add -- "$nlfile"
git -c user.email=t@t -c user.name=t commit -q -m "feat: add file with newline in name"
out=$(bash "$V/security-scan.sh" --diff release/x-abc 2>&1); rc=$?
check "security-scan --diff: newline in file name is scanned" 0 "$rc" "$out" "line.js"
cd - >/dev/null || exit

# Symlink in diff is never silent: grep does not follow a
# file symlink, so handing one to grep like any other file reads as 0
# candidates instead of surfacing it for adjudication.
repo2d="$W/repo2d"
mkrepo "$repo2d"
cd "$repo2d" || exit
ln -s ../outside.js link.js
git -c user.email=t@t -c user.name=t add link.js
git -c user.email=t@t -c user.name=t commit -q -m "feat: add symlink"
out=$(bash "$V/security-scan.sh" --diff release/x-abc 2>&1); rc=$?
check "security-scan --diff: symlink in diff is never silent" 0 "$rc" "$out" "[SYMLINK] "
case "$out" in *link.js*) pass=$((pass + 1)) ;; *) echo "FAIL: security-scan --diff: symlink in diff is never silent — link.js path missing from [SYMLINK] output"; fail=1 ;; esac
cd - >/dev/null || exit

# Pathspec limits the scan: a pathspec argument after the
# base must actually narrow the diff, not be accepted and silently ignored.
repo2e="$W/repo2e"
mkrepo "$repo2e"
cd "$repo2e" || exit
mkdir -p a b
printf 'eval(x)\n' > a/x.js
printf 'eval(x)\n' > b/y.js
git -c user.email=t@t -c user.name=t add a/x.js b/y.js
git -c user.email=t@t -c user.name=t commit -q -m "feat: add a and b"
out=$(bash "$V/security-scan.sh" --diff release/x-abc -- a 2>&1); rc=$?
check "security-scan --diff: pathspec limits the scan" 0 "$rc" "$out" "a/x.js:1"
case "$out" in *b/y.js*) echo "FAIL: security-scan --diff: pathspec limits the scan — b/y.js leaked outside the 'a' pathspec"; fail=1 ;; *) pass=$((pass + 1)) ;; esac
cd - >/dev/null || exit

# git diff failure is reported: a real `git diff` failure
# must not be read as an empty diff. Stub `git` on PATH so every subcommand
# passes through to the real binary except `diff`, which exits 128.
repo2f="$W/repo2f"
mkrepo "$repo2f"
cd "$repo2f" || exit
realgit="$(command -v git)"
stubdir="$W/stubbin"
mkdir -p "$stubdir"
cat > "$stubdir/git" <<STUB
#!/usr/bin/env bash
if [ "\$1" = "diff" ]; then
    exit 128
fi
exec "$realgit" "\$@"
STUB
chmod +x "$stubdir/git"
out=$(PATH="$stubdir:$PATH" bash "$V/security-scan.sh" --diff release/x-abc 2>&1); rc=$?
check "security-scan --diff: git diff failure is reported" 2 "$rc" "$out" "git diff failed"
cd - >/dev/null || exit

# Dirty tree is UNMEASURED
repo3="$W/repo3"
mkrepo "$repo3"
cd "$repo3" || exit
printf 'untracked\n' > untracked.js
out=$(bash "$V/security-scan.sh" --diff release/x-abc 2>&1); rc=$?
check "security-scan --diff: dirty tree is UNMEASURED" 2 "$rc" "$out" "uncommitted"
cd - >/dev/null || exit

# Path with space
repo4="$W/repo4"
mkrepo "$repo4"
cd "$repo4" || exit
printf 'eval(x)\n' > 'a b.js'
git -c user.email=t@t -c user.name=t add 'a b.js'
git -c user.email=t@t -c user.name=t commit -q -m "add space"
out=$(bash "$V/security-scan.sh" --diff release/x-abc 2>&1); rc=$?
check "security-scan --diff: path with space" 0 "$rc" "$out" "a b.js:1"
cd - >/dev/null || exit

# Rename scans new path
repo5="$W/repo5"
mkrepo "$repo5"
cd "$repo5" || exit
# Switch to feat/abc-s1, add old.js and rename it
printf 'eval(x)\n' > old.js
git -c user.email=t@t -c user.name=t add old.js
git -c user.email=t@t -c user.name=t commit -q -m "add old.js"
git mv old.js moved.js
git -c user.email=t@t -c user.name=t commit -q -m "rename"
out=$(bash "$V/security-scan.sh" --diff release/x-abc 2>&1); rc=$?
check "security-scan --diff: rename scans new path" 0 "$rc" "$out" "moved.js:1"
cd - >/dev/null || exit

# Only md/tests is UNMEASURED
repo6="$W/repo6"
mkrepo "$repo6"
cd "$repo6" || exit
printf '# doc\n' > x.md
printf 'test\n' > a_test.go
git -c user.email=t@t -c user.name=t add x.md a_test.go
git -c user.email=t@t -c user.name=t commit -q -m "docs"
out=$(bash "$V/security-scan.sh" --diff release/x-abc 2>&1); rc=$?
check "security-scan --diff: only md/tests is UNMEASURED" 2 "$rc" "$out" "no scannable source"
cd - >/dev/null || exit

# STRESS-TRIGGER yes on route
mkdir -p "$W/route"
printf 'app.get("/x"\n' > "$W/route/app.js"
out=$(bash "$V/security-scan.sh" "$W/route" 2>&1); rc=$?
check "security-scan: STRESS-TRIGGER yes on route" 0 "$rc" "$out" "STRESS-TRIGGER: yes (AUTH-SURFACE)"

# STRESS-TRIGGER no on pure logic
mkdir -p "$W/logic"
printf 'const a = b + 1;\n' > "$W/logic/app.js"
out=$(bash "$V/security-scan.sh" "$W/logic" 2>&1); rc=$?
check "security-scan: STRESS-TRIGGER no on pure logic" 0 "$rc" "$out" "STRESS-TRIGGER: no"

# SHARED-STATE tag
mkdir -p "$W/shared"
printf 'var mu sync.Mutex\n' > "$W/shared/lock.go"
out=$(bash "$V/security-scan.sh" "$W/shared" 2>&1); rc=$?
check "security-scan: SHARED-STATE tag" 0 "$rc" "$out" "[SHARED-STATE]"
case "$out" in *"STRESS-TRIGGER: yes (SHARED-STATE)"*) pass=$((pass + 1)) ;; *) fail=1 ;; esac

out=$(bash "$V/security-scan.sh" --diff -x 2>&1); rc=$?
check "security-scan --diff: rejects option-shaped base" 2 "$rc" "$out" "invalid base ref"

out=$(bash "$V/security-scan.sh" --diff 'a;touch' 2>&1); rc=$?
check "security-scan --diff: rejects metacharacter base" 2 "$rc" "$out" "invalid base ref"
[ ! -e "$W/pwn" ] || { fail=1; }

out=$(bash "$V/security-scan.sh" --diff 'main..HEAD' 2>&1); rc=$?
check "security-scan --diff: rejects range base" 2 "$rc" "$out" "invalid base ref"

out=$(bash "$V/security-scan.sh" --diff release/nope 2>&1); rc=$?
check "security-scan --diff: unknown ref" 2 "$rc" "$out" "unknown base ref"

# ── cosmetic must not trust extension/location alone ────

# security-scan --include-docs: the flag classify-diff's cosmetic content check
# depends on — default mode filters `.md:` lines for the Reviewer's own noise
# reduction, and that filter would hide exactly the code this flag needs to see.
mkdir -p "$W/docsec"
printf 'eval(x)\n' > "$W/docsec/x.md"
out=$(bash "$V/security-scan.sh" --include-docs "$W/docsec/x.md" 2>&1); rc=$?
check "security-scan --include-docs scans markdown" 0 "$rc" "$out" "x.md:1"

# A style-extension file holding real code must not pass cosmetic just because
# of its name .
repo_c16="$W/repo_c16"
mkrepo "$repo_c16"
cd "$repo_c16" || exit
printf "require('child_process').exec(x);\n" > evil.css
git -c user.email=t@t -c user.name=t add evil.css
git -c user.email=t@t -c user.name=t commit -q -m "feat: add evil.css"
out=$(bash "$V/classify-diff.sh" --diff release/x-abc --declared cosmetic 2>&1); rc=$?
check "classify: code in a style extension is not cosmetic" 1 "$rc" "$out" "ESCALATE cosmetic → full"
cd - >/dev/null || exit

# A rename to a style extension disguises whatever the origin file actually was
#  — diff-lib's own listing only ever shows the new path.
repo_c17="$W/repo_c17"
mkrepo "$repo_c17"
cd "$repo_c17" || exit
mkdir -p src
printf 'function handler() { return 1; }\n' > src/handler.ts
git -c user.email=t@t -c user.name=t add src/handler.ts
git -c user.email=t@t -c user.name=t commit -q -m "feat: add handler.ts (shared by release and feat)"
git branch -f release/x-abc HEAD
git mv src/handler.ts src/handler.css
git -c user.email=t@t -c user.name=t commit -q -m "feat: rename handler.ts to handler.css"
out=$(bash "$V/classify-diff.sh" --diff release/x-abc --declared cosmetic 2>&1); rc=$?
check "classify: rename to a style extension is not cosmetic" 1 "$rc" "$out" "ESCALATE cosmetic → light"
cd - >/dev/null || exit

# A disguised rename whose original file is dangerous must not settle for the
# rename's own light classification — the (c) content check has to run on the
# doc/style file that still exists post-rename, and any security-scan
# candidate wins over the rename escalation (content wins over the rename rule).
repo_c21="$W/repo_c21"
mkrepo "$repo_c21"
cd "$repo_c21" || exit
mkdir -p src
printf "require('child_process').exec(x);\n" > src/run.ts
git -c user.email=t@t -c user.name=t add src/run.ts
git -c user.email=t@t -c user.name=t commit -q -m "feat: add run.ts (shared by release and feat)"
git branch -f release/x-abc HEAD
git mv src/run.ts src/run.css
git -c user.email=t@t -c user.name=t commit -q -m "feat: rename run.ts to run.css"
out=$(bash "$V/classify-diff.sh" --diff release/x-abc --declared cosmetic 2>&1); rc=$?
check "classify: disguised rename with dangerous content is full" 1 "$rc" "$out" "ESCALATE cosmetic → full"
cd - >/dev/null || exit

# Markdown is filtered by security-scan's default mode; classify-diff's
# cosmetic check must reach past that with --include-docs or code in a .md
# file passes as documentation.
repo_c18="$W/repo_c18"
mkrepo "$repo_c18"
cd "$repo_c18" || exit
printf 'app.post("/admin", handler);\n' > notes.md
git -c user.email=t@t -c user.name=t add notes.md
git -c user.email=t@t -c user.name=t commit -q -m "feat: add notes.md"
out=$(bash "$V/classify-diff.sh" --diff release/x-abc --declared cosmetic 2>&1); rc=$?
check "classify: code in markdown is not cosmetic" 1 "$rc" "$out" "→ full"
cd - >/dev/null || exit

# pubspec.yaml is Flutter's dependency manifest — D3 amendment's explicit list.
repo_c19="$W/repo_c19"
mkrepo "$repo_c19"
cd "$repo_c19" || exit
printf 'name: x\n' > pubspec.yaml
printf 'void main() {}\n' > main.dart
git -c user.email=t@t -c user.name=t add pubspec.yaml main.dart
git -c user.email=t@t -c user.name=t commit -q -m "feat: add pubspec and dart file"
out=$(bash "$V/classify-diff.sh" --diff release/x-abc --declared light 2>&1); rc=$?
check "classify: pubspec.yaml is a dependency manifest" 1 "$rc" "$out" "→ standard"
cd - >/dev/null || exit

# A missing tautology-scan.py must fail closed with UNMEASURED, never a raw
# Python traceback (the "never a traceback" contract).
stubV2="$W/stubverify16"
mkdir -p "$stubV2"
cp "$V/classify-diff.sh" "$stubV2/classify-diff.sh"
cp "$V/diff-lib.sh" "$stubV2/diff-lib.sh"
cp "$V/security-scan.sh" "$stubV2/security-scan.sh"
chmod +x "$stubV2/classify-diff.sh"
repo_c20="$W/repo_c20"
mkrepo "$repo_c20"
cd "$repo_c20" || exit
mkdir -p ui
printf 'button { color: red; }\n' > ui/button.css
git -c user.email=t@t -c user.name=t add ui/button.css
git -c user.email=t@t -c user.name=t commit -q -m "feat: style tweak"
out=$(bash "$stubV2/classify-diff.sh" --diff release/x-abc --declared cosmetic 2>&1); rc=$?
check "classify: missing tautology-scan is unmeasured, not a traceback" 2 "$rc" "$out" "UNMEASURED"
case "$out" in *Traceback*) echo "FAIL: classify: missing tautology-scan is unmeasured, not a traceback — a Python Traceback leaked into output"; fail=1 ;; *) pass=$((pass + 1)) ;; esac
cd - >/dev/null || exit

# TV-C7: invalid base rejected the same way as every other diff-scoped sensor
out=$(bash "$V/classify-diff.sh" --diff 'a;b' --declared light 2>&1); rc=$?
check "classify: invalid base" 2 "$rc" "$out" "invalid base ref"

# A symlink named like a style file is not classified by its name
repo_c12="$W/repo_c12"
mkrepo "$repo_c12"
cd "$repo_c12" || exit
mkdir -p src
printf 'function handler() { return 1; }\n' > src/handler.ts
git -c user.email=t@t -c user.name=t add src/handler.ts
git -c user.email=t@t -c user.name=t commit -q -m "feat: add handler (shared by release and feat)"
git branch -f release/x-abc HEAD
ln -s src/handler.ts theme.css
git -c user.email=t@t -c user.name=t add theme.css
git -c user.email=t@t -c user.name=t commit -q -m "feat: add disguised symlink"
out=$(bash "$V/classify-diff.sh" --diff release/x-abc --declared cosmetic 2>&1); rc=$?
check "classify: symlink named like a style file is not cosmetic" 1 "$rc" "$out" "ROSTER: ESCALATE cosmetic → light"
cd - >/dev/null || exit

# Deleting a source file is a behaviour change, not a cosmetic no-op, and must
# not be read as an empty diff (diff-lib's --diff-filter=d hides deletions).
repo_c13="$W/repo_c13"
mkrepo "$repo_c13"
cd "$repo_c13" || exit
mkdir -p src
printf 'function old() { return 1; }\n' > src/old.ts
git -c user.email=t@t -c user.name=t add src/old.ts
git -c user.email=t@t -c user.name=t commit -q -m "feat: add old.ts (shared by release and feat)"
git branch -f release/x-abc HEAD
git rm -q src/old.ts
git -c user.email=t@t -c user.name=t commit -q -m "feat: remove old.ts"
out=$(bash "$V/classify-diff.sh" --diff release/x-abc --declared cosmetic 2>&1); rc=$?
check "classify: deleting a source file is not cosmetic" 1 "$rc" "$out" "ROSTER: ESCALATE cosmetic → light"
case "$out" in *"empty diff"*) echo "FAIL: classify: deleting a source file is not cosmetic — read as empty diff instead of a deletion"; fail=1 ;; *) pass=$((pass + 1)) ;; esac
cd - >/dev/null || exit

# Newline in a source file name must not be split into two missing paths
# (the newline-split false-clean class). A second plain file sits
# alongside it so a name split (1 real file -> 2 bogus paths) is observable:
# correctly read, this diff has 2 non-test source files (<= 2, light); split,
# it has 3 (> 2, standard) -- a real threshold difference, not just a re-run
# of the already-falsified check on the shared library.
repo_c14="$W/repo_c14"
mkrepo "$repo_c14"
cd "$repo_c14" || exit
nlfile=$'a\nb.ts'
printf 'return 1;\n' > "$nlfile"
printf 'const c = 1;\n' > other.ts
git -c user.email=t@t -c user.name=t add other.ts -- "$nlfile"
git -c user.email=t@t -c user.name=t commit -q -m "feat: add file with newline in name"
out=$(bash "$V/classify-diff.sh" --diff release/x-abc --declared cosmetic 2>&1); rc=$?
check "classify: newline in a source file name escalates" 1 "$rc" "$out" "→ light"
cd - >/dev/null || exit

# security-scan coming back UNMEASURED must propagate, never read as "no trigger".
# classify-diff.sh, diff-lib.sh and tautology-scan.py are copied into an isolated
# scripts dir so only security-scan.sh (the one it calls by its own path) is stubbed.
stubV="$W/stubverify15"
mkdir -p "$stubV"
cp "$V/classify-diff.sh" "$stubV/classify-diff.sh"
cp "$V/diff-lib.sh" "$stubV/diff-lib.sh"
cp "$V/tautology-scan.py" "$stubV/tautology-scan.py"
cat > "$stubV/security-scan.sh" <<'STUB'
#!/usr/bin/env bash
echo "SECURITY-SCAN: UNMEASURED — stubbed failure for classify-diff test" >&2
exit 2
STUB
chmod +x "$stubV/security-scan.sh" "$stubV/classify-diff.sh"
repo_c15="$W/repo_c15"
mkrepo "$repo_c15"
cd "$repo_c15" || exit
mkdir -p src
printf 'function f() { return 1; }\n' > src/f.ts
git -c user.email=t@t -c user.name=t add src/f.ts
git -c user.email=t@t -c user.name=t commit -q -m "feat: add source file"
out=$(bash "$stubV/classify-diff.sh" --diff release/x-abc --declared light 2>&1); rc=$?
check "classify: security-scan unmeasured propagates" 2 "$rc" "$out" "stubbed failure for classify-diff test"
cd - >/dev/null || exit
# ══════════════════════════════════════════════════════════════════════════
# verdict.sh roster checks.
# Keep this section contiguous — a second, separate batch appends
# classify-diff rows and a merge should not have to interleave the two.
# ══════════════════════════════════════════════════════════════════════════

