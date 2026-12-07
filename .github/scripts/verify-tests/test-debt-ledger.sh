# shellcheck shell=bash
# ── debt-ledger: shortcut markers (T8) ───────────────────────────────────────
DL="$V/debt-ledger.sh"
dl="$W/debt"; mkdir -p "$dl"
dlrepo() { mkdir -p "$1" && git -C "$1" init -q -b main && git -C "$1" config user.email t@t && git -C "$1" config user.name t; }
dlcommit() { git -C "$1" add -A && git -C "$1" commit -qm "$2"; }

d="$dl/t1"; dlrepo "$d"
printf 'x = 1  # shortcut: 1k rows, move to SQL when >1k\n' > "$d/app.py"; dlcommit "$d" m
out=$(bash "$DL" --root "$d" 2>&1); rc=$?
rc2=0
case "$out" in *"app.py:1 — 1k rows — move to SQL when >1k"*"1 shortcuts, 0 with no trigger."*) ;; *) rc2=9 ;; esac
[ "$rc" = 0 ] || rc2=9
check "debt-ledger: lists shortcuts with trigger" 0 "$rc2"

d="$dl/t2"; dlrepo "$d"
printf 'y = 2  // shortcut: in-memory only\n' > "$d/app.py"; dlcommit "$d" m
out=$(bash "$DL" --root "$d" 2>&1); rc=$?
check "debt-ledger: no-trigger fails" 1 "$rc" "$out" "no-trigger"

d="$dl/t3"; dlrepo "$d"
printf '# shortcut: <limit>, <trigger>\n' > "$d/README.md"
printf 'doc = "the shortcut: convention"\n' > "$d/app.py"; dlcommit "$d" m
out=$(bash "$DL" --root "$d" 2>&1); rc=$?
check "debt-ledger: prose mention ignored" 0 "$rc" "$out" "0 shortcuts, 0 with no trigger."

d="$dl/t4"; dlrepo "$d"
printf 'x = 1  # shortcut: in-memory, single process, move to Redis at 2 workers\n' > "$d/app.py"; dlcommit "$d" m
out=$(bash "$DL" --root "$d" 2>&1); rc=$?
check "debt-ledger: limit with commas splits at last comma" 0 "$rc" "$out" "app.py:1 — in-memory, single process — move to Redis at 2 workers"

d="$dl/t5"; dlrepo "$d"
mkdir -p "$d/scripts"
printf '# shortcut: no trigger\n' > "$d/test_app.py"
printf '# shortcut: no trigger\n' > "$d/scripts/test-run.sh"; dlcommit "$d" m
out=$(bash "$DL" --root "$d" 2>&1); rc=$?
check "debt-ledger: test files skipped" 0 "$rc" "$out" "0 shortcuts, 0 with no trigger."

mkdir -p "$dl/nogit"
out=$(bash "$DL" --root "$dl/nogit" 2>&1); rc=$?
check "debt-ledger: not a git repo" 2 "$rc" "$out" "not a git repository"

d="$dl/t8"; dlrepo "$d"
printf 'x = 1  # shortcut: x, trigger\n' > "$d/a\$(touch x).py"; dlcommit "$d" m
out=$(bash "$DL" --root "$d" 2>&1); rc=$?
rc2=0
case "$out" in *'$('*) rc2=9 ;; esac
case "$out" in *"0 shortcuts, 0 with no trigger."*) ;; *) rc2=9 ;; esac
[ "$rc" = 0 ] || rc2=9
[ -e "$d/x" ] && rc2=9
check "debt-ledger: unsafe path skipped" 0 "$rc2"

# A UTF-8 locale makes bash ranges like A-Z match accented letters; the allowlist must stay byte-exact.
d="$dl/t9"; dlrepo "$d"
printf 'x = 1  # shortcut: x, trigger\n' > "$d/$(printf 'caf\303\251').py"; dlcommit "$d" m
out=$(LC_ALL=en_US.UTF-8 bash "$DL" --root "$d" 2>/dev/null); rc=$?
check "debt-ledger: non-ASCII path skipped in a UTF-8 locale" 0 "$rc" "$out" "0 shortcuts, 0 with no trigger."

d="$dl/t6"; dlrepo "$d"
printf 'a = 1\n# shortcut: no trigger\n' > "$d/app.py"; dlcommit "$d" A
A=$(git -C "$d" rev-parse HEAD)
printf 'b = 2\n# shortcut: cap 10, raise when >10\n' >> "$d/app.py"; dlcommit "$d" B
out=$(bash "$DL" --root "$d" --diff "$A" 2>&1); rc=$?
rc2=9
case "$out" in *"pre-existing:"*) [ "$rc" = 0 ] && rc2=0 ;; esac
printf '# shortcut: second no trigger\n' >> "$d/app.py"; dlcommit "$d" C
out=$(bash "$DL" --root "$d" --diff "$A" 2>&1); rc=$?
[ "$rc" = 1 ] || rc2=9
check "debt-ledger: diff fails only on new no-trigger" 0 "$rc2"

d="$dl/t7"; dlrepo "$d"
printf 'x = 1\n' > "$d/app.py"; dlcommit "$d" m
out=$(bash "$DL" --root "$d" --diff no-such-ref 2>&1); rc=$?
check "debt-ledger: diff unknown base is unmeasured" 2 "$rc" "$out" "DEBT: UNMEASURED"

rc=0
grep -q 'debt-ledger\.sh --diff \$BASE' "$ROOT/plugins/coding-pipeline/skills/validate-code/SKILL.md" || rc=9
grep -q 'debt-ledger' "$ROOT/plugins/coding-pipeline/skills/validate-code/SKILL.md" && grep -q 'UNMEASURED' "$ROOT/plugins/coding-pipeline/skills/validate-code/SKILL.md" || rc=9
check "validate-code: runs debt ledger" 0 "$rc"

rc=0
for f in plugins/coding-pipeline/STANDARDS.md plugins/coding-pipeline/references/context-budget.md plugins/coding-pipeline/agents/reviewer.md plugins/pr-workflow/skills/review-code/references/review-checklist.md plugins/coding-pipeline/agents/coder.md; do
    grep -q 'shortcut: <limit>, <upgrade trigger>\|shortcut: <limit>, <trigger>' "$ROOT/$f" || rc=9
    grep -q 'TODO' "$ROOT/$f" || rc=9
done
check "shortcut: marker rule exempts shortcut" 0 "$rc"

