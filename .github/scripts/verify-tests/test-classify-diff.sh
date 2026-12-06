# shellcheck shell=bash
# ── classify-diff.sh: verifies a declared roster against the real diff ─

# Style-only diff passes cosmetic
repo_c1="$W/repo_c1"
mkrepo "$repo_c1"
cd "$repo_c1" || exit
mkdir -p ui
printf 'button { color: red; }\n' > ui/button.css
git -c user.email=t@t -c user.name=t add ui/button.css
git -c user.email=t@t -c user.name=t commit -q -m "feat: style tweak"
out=$(bash "$V/classify-diff.sh" --diff release/x-abc --declared cosmetic 2>&1); rc=$?
check "classify: style-only diff passes cosmetic" 0 "$rc" "$out" "required=cosmetic"
cd - >/dev/null || exit

# A .ts handler declared cosmetic is never trusted at face value
repo_c2="$W/repo_c2"
mkrepo "$repo_c2"
cd "$repo_c2" || exit
mkdir -p src
printf 'function add(a, b) { return a + b; }\n' > src/handler.ts
git -c user.email=t@t -c user.name=t add src/handler.ts
git -c user.email=t@t -c user.name=t commit -q -m "feat: add handler"
out=$(bash "$V/classify-diff.sh" --diff release/x-abc --declared cosmetic 2>&1); rc=$?
check "classify: .ts handler declared cosmetic escalates" 1 "$rc" "$out" "ROSTER: ESCALATE cosmetic → light"
cd - >/dev/null || exit

# An auth route forces full regardless of the declared roster
repo_c3="$W/repo_c3"
mkrepo "$repo_c3"
cd "$repo_c3" || exit
mkdir -p src
printf 'app.post("/login", handler);\n' > src/r.ts
git -c user.email=t@t -c user.name=t add src/r.ts
git -c user.email=t@t -c user.name=t commit -q -m "feat: add login route"
out=$(bash "$V/classify-diff.sh" --diff release/x-abc --declared standard 2>&1); rc=$?
check "classify: auth route escalates to full" 1 "$rc" "$out" "ESCALATE standard → full"
cd - >/dev/null || exit

# Empty diff is unmeasured, never a silent "cosmetic passes"
repo_c4="$W/repo_c4"
mkrepo "$repo_c4"
cd "$repo_c4" || exit
out=$(bash "$V/classify-diff.sh" --diff release/x-abc --declared light 2>&1); rc=$?
check "classify: empty diff is unmeasured" 2 "$rc" "$out" "UNMEASURED"
cd - >/dev/null || exit

# Never de-escalates: a declared roster above what the diff needs is kept, not lowered
repo_c5="$W/repo_c5"
mkrepo "$repo_c5"
cd "$repo_c5" || exit
mkdir -p ui
printf 'button { color: blue; }\n' > ui/button.css
git -c user.email=t@t -c user.name=t add ui/button.css
git -c user.email=t@t -c user.name=t commit -q -m "feat: style tweak 2"
out=$(bash "$V/classify-diff.sh" --diff release/x-abc --declared full 2>&1); rc=$?
check "classify: never de-escalates" 0 "$rc" "$out" "required=cosmetic declared=full"
case "$out" in *"declared roster kept"*) pass=$((pass + 1)) ;; *) echo "FAIL: classify: never de-escalates — missing 'declared roster kept'"; fail=1 ;; esac
cd - >/dev/null || exit

# light is bounded at <= 2 non-test source files
repo_c6="$W/repo_c6"
mkrepo "$repo_c6"
cd "$repo_c6" || exit
mkdir -p src
printf 'const a = 1;\n' > src/a.ts
printf 'const b = 2;\n' > src/b.ts
printf 'const c = 3;\n' > src/c.ts
git -c user.email=t@t -c user.name=t add src/a.ts src/b.ts src/c.ts
git -c user.email=t@t -c user.name=t commit -q -m "feat: add three files"
out=$(bash "$V/classify-diff.sh" --diff release/x-abc --declared light 2>&1); rc=$?
check "classify: 3 source files needs standard" 1 "$rc" "$out" "ESCALATE light → standard"
cd - >/dev/null || exit

# A new dependency is never light, even with a single source file
repo_c7="$W/repo_c7"
mkrepo "$repo_c7"
cd "$repo_c7" || exit
mkdir -p src
printf '{"name":"x","version":"1.0.0"}\n' > package.json
printf 'const a = 1;\n' > src/a.ts
git -c user.email=t@t -c user.name=t add package.json src/a.ts
git -c user.email=t@t -c user.name=t commit -q -m "feat: add dependency and file"
out=$(bash "$V/classify-diff.sh" --diff release/x-abc --declared light 2>&1); rc=$?
check "classify: dependency manifest needs standard" 1 "$rc" "$out" "→ standard"
cd - >/dev/null || exit

# Tests-only diff still needs a reviewer, so it is never cosmetic
repo_c8="$W/repo_c8"
mkrepo "$repo_c8"
cd "$repo_c8" || exit
printf 'func TestX(t *testing.T) {}\n' > a_test.go
git -c user.email=t@t -c user.name=t add a_test.go
git -c user.email=t@t -c user.name=t commit -q -m "feat: add test"
out=$(bash "$V/classify-diff.sh" --diff release/x-abc --declared cosmetic 2>&1); rc=$?
check "classify: tests-only diff is light" 1 "$rc" "$out" "→ light"
cd - >/dev/null || exit

# Locale copy stays cosmetic
repo_c9="$W/repo_c9"
mkrepo "$repo_c9"
cd "$repo_c9" || exit
mkdir -p locales
printf '{"hello":"world"}\n' > locales/en.json
git -c user.email=t@t -c user.name=t add locales/en.json
git -c user.email=t@t -c user.name=t commit -q -m "feat: add locale"
out=$(bash "$V/classify-diff.sh" --diff release/x-abc --declared cosmetic 2>&1); rc=$?
check "classify: locale json is cosmetic" 0 "$rc" "$out" "declared=cosmetic"
cd - >/dev/null || exit

# Unknown declared roster is a usage error, not a silent default. Run inside a
# repo with a genuinely cosmetic diff so an unvalidated roster would otherwise
# reach real classification and exit 0 — never let a coincidental "unknown base
# ref" elsewhere in the arg set mask an unchecked roster value.
repo_c10="$W/repo_c10"
mkrepo "$repo_c10"
cd "$repo_c10" || exit
mkdir -p ui
printf 'button { color: green; }\n' > ui/button.css
git -c user.email=t@t -c user.name=t add ui/button.css
git -c user.email=t@t -c user.name=t commit -q -m "feat: style tweak 3"
out=$(bash "$V/classify-diff.sh" --diff release/x-abc --declared huge 2>&1); rc=$?
check "classify: unknown declared roster" 2 "$rc"
cd - >/dev/null || exit

