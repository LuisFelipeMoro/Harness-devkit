# shellcheck shell=bash
# ── spec-coverage / falsification: names that share a prefix ────────────────
# `TestParsesToken` and `TestParsesTokenWithExpiry` is an ordinary naming pair.
# A substring match lets the longer one satisfy the shorter one's row — a PASS
# with a specified test never written.
cat > "$W/story.md" <<'MD'
| Test Name | Input | Expected |
|---|---|---|
| `TestParsesToken` | a | b |
| `TestParsesTokenWithExpiry` | a | b |
MD
mkdir -p "$W/only-long" "$W/both"
printf 'func TestParsesTokenWithExpiry(t *testing.T) {}\n' > "$W/only-long/x_test.go"
printf 'func TestParsesToken(t *testing.T) {}\nfunc TestParsesTokenWithExpiry(t *testing.T) {}\n' > "$W/both/x_test.go"

out=$(bash "$V/spec-coverage.sh" "$W/story.md" "$W/only-long" 2>&1); rc=$?
check "spec-coverage: prefix-sharing test does not cover the shorter row" 1 "$rc" "$out" "MISSING ROW: TestParsesToken"
out=$(bash "$V/spec-coverage.sh" "$W/story.md" "$W/both" 2>&1); rc=$?
check "spec-coverage: both implemented passes" 0 "$rc" "$out" "2/2"

printf 'TestParsesTokenWithExpiry: FAIL expected 3 got 2\n' > "$W/done-long.txt"
out=$(bash "$V/falsification.sh" "$W/done-long.txt" "$W/story.md" 2>&1); rc=$?
check "falsification: evidence for the longer name is not evidence for the shorter" 1 "$rc" "$out" "NO EVIDENCE: TestParsesToken"
printf 'TestParsesToken: FAIL expected 1 got 0\nTestParsesTokenWithExpiry: FAIL expected 3 got 2\n' > "$W/done-both.txt"
bash "$V/falsification.sh" "$W/done-both.txt" "$W/story.md" >/dev/null 2>&1; rc=$?
check "falsification: evidence for both passes" 0 "$rc"

# ── spec-coverage.sh: a row named inside any test helper counts ─────────────
# Dogfooding checkpoint-m.sh on a repository whose tests name rows inside
# `expect_says "<name>" …` and inside `echo "FAIL: <name> — …"` produced
# false "missing row" lines — spec-coverage.sh knew only language patterns
# plus `check "…"` and bats `@test "…"`, never a generic quoted-literal call.
# `gate_check("<name>"` pins a second dogfooding finding: the keyword can
# land as a SUFFIX after `_` (`gate_check`), where `\b` never fires because
# `_` is itself a word character — the matcher has to treat the keyword as a
# substring of the identifier, not just its start.
cat > "$W/sc-helper-spec.md" <<'MD'
| Test Name | Input | Expected |
|---|---|---|
| `helper-quoted row` | a | b |
| `helper-fail row` | a | b |
| `dup-gate: base resolution shared with the release guard` | a | b |
MD
mkdir -p "$W/sc-helper"
cat > "$W/sc-helper/helper_test.sh" <<'EOF'
expect_says "helper-quoted row" "some value"
echo "FAIL: helper-fail row — detail message"
gate_check "dup-gate: base resolution shared with the release guard" "$ok"
EOF
out=$(bash "$V/spec-coverage.sh" "$W/sc-helper-spec.md" "$W/sc-helper" 2>&1); rc=$?
check "spec-coverage: a row named inside any test helper counts" 0 "$rc" "$out" "3/3"

# ── spec-coverage.sh: a longer name does not satisfy a shorter row ──────────
# The prefix lesson (TestParsesToken vs TestParsesTokenWithExpiry) has to
# survive the wider matcher too, not just the original language patterns.
cat > "$W/sc-helper2-spec.md" <<'MD'
| Test Name | Input | Expected |
|---|---|---|
| `x fails` | a | b |
MD
mkdir -p "$W/sc-helper2"
cat > "$W/sc-helper2/helper2_test.sh" <<'EOF'
echo "FAIL: x fails loudly — detail"
EOF
out=$(bash "$V/spec-coverage.sh" "$W/sc-helper2-spec.md" "$W/sc-helper2" 2>&1); rc=$?
check "spec-coverage: a longer name does not satisfy a shorter row" 1 "$rc" "$out" "MISSING ROW: x fails"

# ── spec-coverage.sh: a row named only in a comment does not count ──────────
# The generic matcher (quoted-literal + `FAIL: <name>` extraction) reads every
# line of every file, so a row's name sitting inside a comment — dead code
# that never runs — satisfied it just as well as a real call. spec-coverage
# proves a row is *named*; a comment is not a test.
cat > "$W/sc-comment-spec.md" <<'MD'
| Test Name | Input | Expected |
|---|---|---|
| `comment-only row` | a | b |
MD
mkdir -p "$W/sc-comment"
cat > "$W/sc-comment/comment_test.sh" <<'EOF'
# FAIL: comment-only row — this line is commented out and never runs
EOF
out=$(bash "$V/spec-coverage.sh" "$W/sc-comment-spec.md" "$W/sc-comment" 2>&1); rc=$?
check "spec-coverage: a row named only in a comment does not count" 1 "$rc" "$out" "MISSING ROW: comment-only row"

# ── spec-coverage.sh: an unrelated string literal does not count ────────────
# The old generic matcher counted ANY quoted literal in the file — an
# unrelated log line could satisfy a row that was never actually tested.
# Only `FAIL: <name>` or a quoted name that is the first
# argument of a test-shaped call (check/expect/assert/test/it/describe/
# should/verify/run in the callee name) may satisfy a row.
cat > "$W/sc-unrelated-spec.md" <<'MD'
| Test Name | Input | Expected |
|---|---|---|
| `x fails` | a | b |
MD
mkdir -p "$W/sc-unrelated"
cat > "$W/sc-unrelated/unrelated_test.go" <<'EOF'
logger.Info("x fails")
EOF
out=$(bash "$V/spec-coverage.sh" "$W/sc-unrelated-spec.md" "$W/sc-unrelated" 2>&1); rc=$?
check "spec-coverage: an unrelated string literal does not count" 1 "$rc" "$out" "MISSING ROW: x fails"

