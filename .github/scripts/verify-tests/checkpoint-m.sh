# shellcheck shell=bash
# ── checkpoint-m.sh: missing spec row fails ──────────────────────────────────
cp1="$W/cp1"
mkrepo "$cp1"
cd "$cp1" || exit
printf 'func TestRowA(t *testing.T) {}\n' > impl_test.go
cat > "$W/cp1-spec.md" <<'MD'
| Test Name | Input | Expected |
|---|---|---|
| `TestRowA` | a | b |
| `TestRowB` | a | b |
MD
out=$(bash "$V/checkpoint-m.sh" --base release/x-abc --spec "$W/cp1-spec.md" --tests impl_test.go --expect impl_test.go 2>&1); rc=$?
check "checkpoint-m: missing spec row fails" 1 "$rc" "$out" "M: FAIL spec-rows"
case "$out" in *TestRowB*) pass=$((pass + 1)) ;; *) echo "FAIL: checkpoint-m: missing spec row fails — missing row name TestRowB in output"; fail=1 ;; esac
cd - >/dev/null || exit

# ── checkpoint-m.sh: bats and check harness names count ──────────────────────
cp2="$W/cp2"
mkrepo "$cp2"
cd "$cp2" || exit
cat > cp2_test.sh <<'EOF'
@test "RowBats" {
  true
}
check "RowCheck" 0 0
EOF
write_dup_filler filler.go
cat > "$W/cp2-spec.md" <<'MD'
| Test Name | Input | Expected |
|---|---|---|
| `RowBats` | a | b |
| `RowCheck` | a | b |
MD
out=$(bash "$V/checkpoint-m.sh" --base release/x-abc --spec "$W/cp2-spec.md" --tests cp2_test.sh --expect cp2_test.sh filler.go 2>&1); rc=$?
check "checkpoint-m: bats and check harness names count" 0 "$rc" "$out" "M: PASS"
cd - >/dev/null || exit

# ── checkpoint-m.sh: extra file fails ────────────────────────────────────────
cp3="$W/cp3"
mkrepo "$cp3"
cd "$cp3" || exit
printf 'func TestX(t *testing.T) {}\n' > a_test.go
printf 'stray\n' > b.go
cat > "$W/cp3-spec.md" <<'MD'
| Test Name | Input | Expected |
|---|---|---|
| `TestX` | a | b |
MD
out=$(bash "$V/checkpoint-m.sh" --base release/x-abc --spec "$W/cp3-spec.md" --tests a_test.go --expect a_test.go 2>&1); rc=$?
check "checkpoint-m: extra file fails" 1 "$rc" "$out" "M: FAIL file-set"
case "$out" in *"extra b.go"*) pass=$((pass + 1)) ;; *) echo "FAIL: checkpoint-m: extra file fails — missing 'extra b.go' in output"; fail=1 ;; esac
cd - >/dev/null || exit

# ── checkpoint-m.sh: missing expected file fails ─────────────────────────────
cp4="$W/cp4"
mkrepo "$cp4"
cd "$cp4" || exit
printf 'func TestY(t *testing.T) {}\n' > y_test.go
cat > "$W/cp4-spec.md" <<'MD'
| Test Name | Input | Expected |
|---|---|---|
| `TestY` | a | b |
MD
out=$(bash "$V/checkpoint-m.sh" --base release/x-abc --spec "$W/cp4-spec.md" --tests y_test.go --expect y_test.go never_touched.go 2>&1); rc=$?
check "checkpoint-m: missing expected file fails" 1 "$rc" "$out" "M: FAIL file-set"
case "$out" in *"missing never_touched.go"*) pass=$((pass + 1)) ;; *) echo "FAIL: checkpoint-m: missing expected file fails — missing 'missing never_touched.go' in output"; fail=1 ;; esac
cd - >/dev/null || exit

# ── checkpoint-m.sh: rename must list both paths ─────────────────────────────
cp5="$W/cp5"
mkrepo "$cp5"
cd "$cp5" || exit
printf 'func TestZ(t *testing.T) {}\n' > a_test.go
git -c user.email=t@t -c user.name=t add a_test.go
git -c user.email=t@t -c user.name=t commit -q -m "add a_test.go (shared by release and feat)"
git branch -f release/x-abc HEAD
git mv a_test.go b_test.go
cat > "$W/cp5-spec.md" <<'MD'
| Test Name | Input | Expected |
|---|---|---|
| `TestZ` | a | b |
MD
out=$(bash "$V/checkpoint-m.sh" --base release/x-abc --spec "$W/cp5-spec.md" --tests b_test.go --expect b_test.go 2>&1); rc=$?
check "checkpoint-m: rename must list both paths" 1 "$rc" "$out" "M: FAIL file-set"
case "$out" in *"a_test.go"*) pass=$((pass + 1)) ;; *) echo "FAIL: checkpoint-m: rename must list both paths — the old path a_test.go is not named in output"; fail=1 ;; esac
cd - >/dev/null || exit

# ── checkpoint-m.sh: deletion must be listed ─────────────────────────────────
cp6="$W/cp6"
mkrepo "$cp6"
cd "$cp6" || exit
printf 'stray\n' > old.go
git -c user.email=t@t -c user.name=t add old.go
git -c user.email=t@t -c user.name=t commit -q -m "add old.go (shared by release and feat)"
git branch -f release/x-abc HEAD
git rm -q old.go
printf 'func TestW(t *testing.T) {}\n' > w_test.go
cat > "$W/cp6-spec.md" <<'MD'
| Test Name | Input | Expected |
|---|---|---|
| `TestW` | a | b |
MD
out=$(bash "$V/checkpoint-m.sh" --base release/x-abc --spec "$W/cp6-spec.md" --tests w_test.go --expect w_test.go 2>&1); rc=$?
check "checkpoint-m: deletion must be listed" 1 "$rc" "$out" "M: FAIL file-set"
case "$out" in *"old.go"*) pass=$((pass + 1)) ;; *) echo "FAIL: checkpoint-m: deletion must be listed — the deleted path old.go is not named in output"; fail=1 ;; esac
cd - >/dev/null || exit

# ── checkpoint-m.sh: unexpected commit fails ─────────────────────────────────
cp7="$W/cp7"
mkrepo "$cp7"
cd "$cp7" || exit
printf 'func TestC(t *testing.T) {}\n' > c_test.go
git -c user.email=t@t -c user.name=t add c_test.go
git -c user.email=t@t -c user.name=t commit -q -m "feat: add c_test.go"
cat > "$W/cp7-spec.md" <<'MD'
| Test Name | Input | Expected |
|---|---|---|
| `TestC` | a | b |
MD
out=$(bash "$V/checkpoint-m.sh" --base release/x-abc --spec "$W/cp7-spec.md" --tests c_test.go --expect c_test.go 2>&1); rc=$?
check "checkpoint-m: unexpected commit fails" 1 "$rc" "$out" "M: FAIL commits"
cd - >/dev/null || exit

# ── checkpoint-m.sh: leftover break marker fails ─────────────────────────────
cp8="$W/cp8"
mkrepo "$cp8"
cd "$cp8" || exit
printf 'func TestM(t *testing.T) {}\n' > m_test.go
printf 'leftover\n' > m_test.go.devkit-break
cat > "$W/cp8-spec.md" <<'MD'
| Test Name | Input | Expected |
|---|---|---|
| `TestM` | a | b |
MD
out=$(bash "$V/checkpoint-m.sh" --base release/x-abc --spec "$W/cp8-spec.md" --tests m_test.go --expect m_test.go m_test.go.devkit-break 2>&1); rc=$?
check "checkpoint-m: leftover break marker fails" 1 "$rc" "$out" "M: FAIL break-marker"
case "$out" in *"m_test.go.devkit-break"*) pass=$((pass + 1)) ;; *) echo "FAIL: checkpoint-m: leftover break marker fails — missing marker path in output"; fail=1 ;; esac
cd - >/dev/null || exit

# ── checkpoint-m.sh: reports every cheap-check failure at once─────────────────────────
cp9="$W/cp9"
mkrepo "$cp9"
cd "$cp9" || exit
printf 'func TestN(t *testing.T) {}\n' > filler_test.go
write_dup_filler filler.go
cat > "$W/cp9-spec.md" <<'MD'
| Test Name | Input | Expected |
|---|---|---|
| `TestN` | a | b |
| `TestNeverWritten` | a | b |
MD
# Two cheap failures (file-set, spec-rows). --gates false would be a third, but the gate chain is
# skipped once a cheaper check has failed: it is the slow part and must be rerun after the fix.
out=$(bash "$V/checkpoint-m.sh" --base release/x-abc --spec "$W/cp9-spec.md" --tests filler_test.go --expect filler_test.go filler.go never_here.go --gates false 2>&1); rc=$?
check "checkpoint-m: reports every cheap-check failure at once" 1 "$rc" "$out" "M: FAIL (2)"
check "checkpoint-m: gates skipped after an earlier failure" 1 "$rc" "$out" "M: gates SKIPPED — an earlier check failed"
# The summary line "M: FAIL (2)" itself starts with "M: FAIL " — matched
# separately (a check name followed by an em-dash) so it is never counted
# as one of the individual failures it is summarising.
fail_lines=$(printf '%s\n' "$out" | grep -cE '^M: FAIL [a-z-]+ — ')
[ "$fail_lines" = "2" ] && pass=$((pass + 1)) || { echo "FAIL: checkpoint-m: reports every cheap-check failure at once — expected 2 'M: FAIL' lines, got $fail_lines"; fail=1; }
cd - >/dev/null || exit

# ── checkpoint-m.sh: gates command failure is reported ───────────────────────
cp10="$W/cp10"
mkrepo "$cp10"
cd "$cp10" || exit
printf 'func TestG(t *testing.T) {}\n' > g_test.go
# The filler clears the dup check: gates run only when every cheaper check passed.
write_dup_filler g.go
cat > "$W/cp10-spec.md" <<'MD'
| Test Name | Input | Expected |
|---|---|---|
| `TestG` | a | b |
MD
out=$(bash "$V/checkpoint-m.sh" --base release/x-abc --spec "$W/cp10-spec.md" --tests g_test.go --expect g_test.go g.go --gates false 2>&1); rc=$?
check "checkpoint-m: gates command failure is reported" 1 "$rc" "$out" "M: FAIL gates"
cd - >/dev/null || exit

# ── checkpoint-m.sh: all green passes ────────────────────────────────────────
cp11="$W/cp11"
mkrepo "$cp11"
cd "$cp11" || exit
printf 'func TestOK(t *testing.T) {}\n' > filler_test.go
write_dup_filler filler.go
cat > "$W/cp11-spec.md" <<'MD'
| Test Name | Input | Expected |
|---|---|---|
| `TestOK` | a | b |
MD
out=$(bash "$V/checkpoint-m.sh" --base release/x-abc --spec "$W/cp11-spec.md" --tests filler_test.go --expect filler_test.go filler.go --gates true 2>&1); rc=$?
check "checkpoint-m: all green passes" 0 "$rc" "$out" "M: PASS"
cd - >/dev/null || exit

# ── checkpoint-m.sh: a crashed sub-sensor is unmeasured, not pass ───────────
# dup-gate exiting 127 (command not found / crashed) is neither the
# documented 0 (pass), 1 (fail) nor 2 (UNENFORCED) — it must never fall
# through to "M: PASS" the way only checking `-eq 1` would let it.
cp12="$W/cp12"
mkrepo "$cp12"
cd "$cp12" || exit
printf 'func TestOK(t *testing.T) {}\n' > ok_test.go
cat > "$W/cp12-spec.md" <<'MD'
| Test Name | Input | Expected |
|---|---|---|
| `TestOK` | a | b |
MD
cat > "$W/stub-dup-gate-crash.sh" <<'EOF'
#!/usr/bin/env bash
exit 127
EOF
chmod +x "$W/stub-dup-gate-crash.sh"
out=$(DEVKIT_DUP_GATE="$W/stub-dup-gate-crash.sh" bash "$V/checkpoint-m.sh" --base release/x-abc --spec "$W/cp12-spec.md" --tests ok_test.go --expect ok_test.go 2>&1); rc=$?
check "checkpoint-m: a crashed sub-sensor is unmeasured, not pass" 2 "$rc" "$out" "UNMEASURED"
case "$out" in *"M: PASS"*) echo "FAIL: checkpoint-m: a crashed sub-sensor is unmeasured, not pass — printed M: PASS despite dup-gate exit 127"; fail=1 ;; *) pass=$((pass + 1)) ;; esac
cd - >/dev/null || exit

# ── checkpoint-m.sh: a new Go test file names the source file it tests ──────
cat > "$W/tfn-spec.md" <<'MD'
| Test Name | Input | Expected |
|---|---|---|
| `TestRow` | a | b |
MD
# These fixtures are one-liners, too small for dup-gate to measure, and duplication is not what they test.
printf 'exit 0\n' > "$W/tfn-dup-ok.sh"
tfn_run() {  # tfn_run <fixture> <commit|worktree> <path>... — creates each path, then runs the checkpoint
    local dir="$W/tfn-$1" mode="$2" p
    shift 2
    mkrepo "$dir"
    cd "$dir" || exit
    for p in "$@"; do
        mkdir -p "$(dirname "$p")"
        printf 'func TestRow(t *testing.T) {}\n' > "$p"
    done
    if [ "$mode" = commit ]; then
        git -c user.email=t@t -c user.name=t add -A
        git -c user.email=t@t -c user.name=t commit -q -m "fixture"
    fi
    out=$(DEVKIT_DUP_GATE="$W/tfn-dup-ok.sh" bash "$V/checkpoint-m.sh" --base release/x-abc --spec "$W/tfn-spec.md" --tests "$@" --expect "$@" --allow-commits 2>&1); rc=$?
    cd "$ROOT" || exit
}
tfn_run orphan commit other.go orphan_test.go
check "checkpoint-m: new test file with no same-name source fails" 1 "$rc" "$out" "M: FAIL test-file-name"
tfn_run pair commit cart.go cart_test.go
check "checkpoint-m: new test file beside its source passes" 0 "$rc" "$out" "M: PASS"
tfn_run otherdir commit a/cart.go b/other.go b/cart_test.go
check "checkpoint-m: same name in another directory does not count" 1 "$rc" "$out" "M: FAIL test-file-name"
tfn_run benchfuzz commit other.go bench_test.go fuzz_test.go
check "checkpoint-m: bench file fails" 1 "$rc" "$out" "bench_test.go — no bench.go"
check "checkpoint-m: fuzz file fails" 1 "$rc" "$out" "fuzz_test.go — no fuzz.go"
tfn_run exempt commit other.go main_test.go export_test.go example_test.go
check "checkpoint-m: main export and example test files are exempt" 0 "$rc" "$out" "M: PASS"
tfn_run integration commit store.go store_integration_test.go
check "checkpoint-m: integration suffix pairs with its source" 0 "$rc" "$out" "M: PASS"
tfn_run ghost commit other.go ghost_integration_test.go
check "checkpoint-m: integration suffix with no source fails" 1 "$rc" "$out" "M: FAIL test-file-name"
# Each tree holds a source file too, so only the path skip can pass them, not the test-only exemption.
tfn_run ignored commit testdata/other.go testdata/orphan_test.go vendor/x/other.go vendor/x/orphan_test.go
check "checkpoint-m: testdata and vendor are ignored" 0 "$rc" "$out" "M: PASS"
tfn_run testonly commit stress/stress_test.go
check "checkpoint-m: test-only directory is exempt" 0 "$rc" "$out" "M: PASS"
tfn_run uncommitted worktree other.go orphan_test.go
check "checkpoint-m: uncommitted new test file is checked" 1 "$rc" "$out" "M: FAIL test-file-name"
tfn_pre="$W/tfn-pre"
mkrepo "$tfn_pre"
cd "$tfn_pre" || exit
printf 'func TestRow(t *testing.T) {}\n' > old_test.go
printf 'package x\n' > other.go
git -c user.email=t@t -c user.name=t add -A
git -c user.email=t@t -c user.name=t commit -q -m "misnamed before this change"
printf '// edited\n' >> old_test.go
out=$(DEVKIT_DUP_GATE="$W/tfn-dup-ok.sh" bash "$V/checkpoint-m.sh" --base HEAD --spec "$W/tfn-spec.md" --tests old_test.go --expect old_test.go 2>&1); rc=$?
cd "$ROOT" || exit
check "checkpoint-m: pre-existing misnamed test file is not flagged" 0 "$rc" "$out" "M: PASS"

# ── 3.1.2: review findings on the test file check ───────────────────────────
tfn_run platform commit foo_linux.go foo_windows.go foo_test.go
check "checkpoint-m: test file pairs with a platform-split source" 0 "$rc" "$out" "M: PASS"
tfn_run e2e commit store.go store_e2e_test.go
check "checkpoint-m: e2e suffix pairs with its source" 0 "$rc" "$out" "M: PASS"
tfn_run e2eghost commit other.go ghost_e2e_test.go
check "checkpoint-m: e2e suffix with no source fails" 1 "$rc" "$out" "M: FAIL test-file-name"
tfn_mv="$W/tfn-mv"
mkrepo "$tfn_mv"
cd "$tfn_mv" || exit
printf 'func TestRow(t *testing.T) {}\nfunc helperA() {}\nfunc helperB() {}\nfunc helperC() {}\n' > old_test.go
printf 'package x\n' > other.go
git -c user.email=t@t -c user.name=t add -A
git -c user.email=t@t -c user.name=t commit -q -m "misnamed before this change"
git mv old_test.go moved_test.go
out=$(DEVKIT_DUP_GATE="$W/tfn-dup-ok.sh" bash "$V/checkpoint-m.sh" --base HEAD --spec "$W/tfn-spec.md" --tests moved_test.go --expect old_test.go moved_test.go 2>&1); rc=$?
cd "$ROOT" || exit
check "checkpoint-m: renamed test file is not judged as new" 0 "$rc" "$out" "M: PASS"

# ── checkpoint-m.sh: zoom blocking and rendered UI rows ─────────────────────
cat > "$W/ui-full.md" <<'MD'
| Test Name | Input | Expected |
|---|---|---|
| `TestRow_320_axe_keyboard` | a | b |
MD
ui_run() {  # ui_run <fixture> <spec> <path|content>... — writes each file, then runs the checkpoint
    local dir="$W/ui-$1" spec="$2" item path paths
    shift 2
    mkrepo "$dir"
    cd "$dir" || exit
    printf 'func TestRow(t *testing.T) {}\nfunc TestRow_320_axe_keyboard(t *testing.T) {}\n' > main_test.go
    paths=(main_test.go)
    for item in "$@"; do
        path="${item%%|*}"
        mkdir -p "$(dirname "$path")"
        printf '%s\n' "${item#*|}" > "$path"
        paths+=("$path")
    done
    out=$(DEVKIT_DUP_GATE="$W/tfn-dup-ok.sh" bash "$V/checkpoint-m.sh" --base release/x-abc --spec "$spec" --tests main_test.go --expect "${paths[@]}" 2>&1); rc=$?
    cd "$ROOT" || exit
}
ui_run zoomno "$W/ui-full.md" 'index.html|<meta name="viewport" content="width=device-width, user-scalable=no">'
check "checkpoint-m: user-scalable=no fails" 1 "$rc" "$out" "M: FAIL viewport-zoom"
ui_run zoomone "$W/ui-full.md" 'index.html|<meta name="viewport" content="maximum-scale=1">'
check "checkpoint-m: maximum-scale below 2 fails" 1 "$rc" "$out" "M: FAIL viewport-zoom"
ui_run zoomfive "$W/ui-full.md" 'index.html|<meta name="viewport" content="maximum-scale=5">'
check "checkpoint-m: maximum-scale of 5 passes" 0 "$rc" "$out" "M: PASS"
ui_run zoomnext "$W/ui-full.md" 'app/layout.tsx|export const viewport = { userScalable: false }'
check "checkpoint-m: nextjs userScalable false fails" 1 "$rc" "$out" "M: FAIL viewport-zoom"
ui_run zoomtest "$W/ui-full.md" 'page.test.tsx|const blocked = "user-scalable=no"'
check "checkpoint-m: zoom string in a test file is not flagged" 0 "$rc" "$out" "M: PASS"
zoom_old="$W/ui-zoomold"
mkrepo "$zoom_old"
cd "$zoom_old" || exit
printf 'func TestRow_320_axe_keyboard(t *testing.T) {}\n' > main_test.go
printf '<meta name="viewport" content="user-scalable=no">\n<p>old</p>\n' > index.html
git -c user.email=t@t -c user.name=t add -A
git -c user.email=t@t -c user.name=t commit -q -m "zoom blocked before this change"
printf '<p>new</p>\n' >> index.html
out=$(DEVKIT_DUP_GATE="$W/tfn-dup-ok.sh" bash "$V/checkpoint-m.sh" --base HEAD --spec "$W/ui-full.md" --tests main_test.go --expect index.html 2>&1); rc=$?
cd "$ROOT" || exit
check "checkpoint-m: zoom block already at base is not flagged" 0 "$rc" "$out" "M: PASS"
ui_run uimissing "$W/tfn-spec.md" 'ui/button.css|button { color: red; }'
check "checkpoint-m: rendered UI with no reach rows fails" 1 "$rc" "$out" "M: FAIL ui-rows"
check "checkpoint-m: ui-rows names each missing word" 1 "$rc" "$out" "names 'keyboard'"
ui_run uifull "$W/ui-full.md" 'ui/button.css|button { color: red; }'
check "checkpoint-m: rendered UI with reach rows passes" 0 "$rc" "$out" "M: PASS"
# The test file sits before the base: a cosmetic diff holds the stylesheet alone, or the roster check escalates it.
ui_cos="$W/ui-cosmetic"
mkrepo "$ui_cos"
cd "$ui_cos" || exit
printf 'func TestRow(t *testing.T) {}\n' > main_test.go
git -c user.email=t@t -c user.name=t add -A
git -c user.email=t@t -c user.name=t commit -q -m "test file before the base"
ui_cos_base=$(git rev-parse HEAD)
mkdir -p ui
printf 'button { color: red; }\n' > ui/button.css
git -c user.email=t@t -c user.name=t add -A
git -c user.email=t@t -c user.name=t commit -q -m "style only"
out=$(DEVKIT_DUP_GATE="$W/tfn-dup-ok.sh" bash "$V/checkpoint-m.sh" --base "$ui_cos_base" --spec "$W/tfn-spec.md" --tests main_test.go --expect ui/button.css --declared cosmetic --allow-commits 2>&1); rc=$?
cd "$ROOT" || exit
check "checkpoint-m: cosmetic depth skips ui-rows" 0 "$rc" "$out" "M: PASS"
ui_run uigo "$W/tfn-spec.md" 'cart.go|package cart'
check "checkpoint-m: non-UI change needs no reach rows" 0 "$rc" "$out" "M: PASS"

