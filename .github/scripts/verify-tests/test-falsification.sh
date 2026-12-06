# shellcheck shell=bash
# ── falsification: a prose-only row gets a wiring check, not a break (AC30) ──
# A Falsified By cell starting `n/a — Markdown` needs a `wiring:` line naming the
# row and no assertion. Every other row keeps the assertion rule. The keyword
# checks read the evidence text after the row name, so a name such as "...needs
# an assertion" cannot satisfy them on its own.
cat > "$W/story-mixed.md" <<'MD'
| Test Name | Input | Expected | AC | Why It Matters | Falsified By |
|---|---|---|---|---|---|
| `falsification: markdown row accepts wiring evidence` | a | b | AC30 | c | n/a — Markdown, wiring check |
| `falsification: code row still needs an assertion` | a | b | AC30 | c | delete the guard |
MD
cat > "$W/story-prose.md" <<'MD'
| Test Name | Input | Expected | AC | Why It Matters | Falsified By |
|---|---|---|---|---|---|
| `falsification: markdown row without wiring evidence fails` | a | b | AC30 | c | n/a — Markdown, wiring check |
MD
cat > "$W/story-code.md" <<'MD'
| Test Name | Input | Expected | AC | Why It Matters | Falsified By |
|---|---|---|---|---|---|
| `falsification: code row still needs an assertion` | a | b | AC30 | c | delete the guard |
MD
printf '%s\n' \
    'falsification: markdown row accepts wiring evidence ← wiring: paths resolve · validate-wiring OK · verify 1 passed' \
    'falsification: code row still needs an assertion ← FAIL expected 1 got 0' > "$W/ev-mixed.txt"
printf 'falsification: code row still needs an assertion ← wiring: paths resolve · validate-wiring OK\n' > "$W/ev-code-wiring.txt"
printf 'falsification: markdown row without wiring evidence fails ← FAIL expected 1 got 0\n' > "$W/ev-assert-only.txt"
: > "$W/ev-none.txt"

out=$(bash "$V/falsification.sh" "$W/ev-mixed.txt" "$W/story-mixed.md" 2>&1); rc=$?
check "falsification: markdown row accepts wiring evidence" 0 "$rc" "$out" "1 falsified · 1 wiring-checked"
out=$(bash "$V/falsification.sh" "$W/ev-code-wiring.txt" "$W/story-code.md" 2>&1); rc=$?
check "falsification: code row still needs an assertion" 1 "$rc" "$out" "NO ASSERTION QUOTED"
out=$(bash "$V/falsification.sh" "$W/ev-none.txt" "$W/story-prose.md" 2>&1); rc=$?
check "falsification: markdown row without wiring evidence fails" 1 "$rc" "$out" "NO EVIDENCE: falsification: markdown row without wiring evidence fails"
out=$(bash "$V/falsification.sh" "$W/ev-assert-only.txt" "$W/story-prose.md" 2>&1); rc=$?
check "falsification: markdown row without wiring evidence fails" 1 "$rc" "$out" "NO WIRING EVIDENCE: falsification: markdown row without wiring evidence fails"

