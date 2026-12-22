#!/usr/bin/env bash
# Behaviour tests for the harness install core (plugins/coding-pipeline/scripts/harness_install.py), part 1:
# registry validation, key parsing, and the read-only --check report.
#
# Everything runs against throwaway directories under $TMPDIR, so no assertion touches the
# operator's real home or install state.
set -u
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PLUGIN="$REPO/plugins/coding-pipeline"
HI="$PLUGIN/scripts/harness_install.py"
HARNESSES="$PLUGIN/harnesses"
export PYTHONDONTWRITEBYTECODE=1
pass=0
fail=0

check() {   # check <name> <condition-description> <0|1 result>
    if [ "$3" = "0" ]; then pass=$((pass + 1)); else echo "FAIL: $1 — $2"; fail=1; fi
}

newhome() { mktemp -d "${TMPDIR:-/tmp}/devkit-test.XXXXXX"; }

tree_hash() {   # sha256 over every file path and content under a directory
    python3 -I - "$1" <<'PY'
import hashlib, os, sys
root = sys.argv[1]
digest = hashlib.sha256()
for dirpath, _dirs, files in sorted(os.walk(root)):
    for name in sorted(files):
        path = os.path.join(dirpath, name)
        digest.update(os.path.relpath(path, root).encode())
        with open(path, "rb") as handle:
            digest.update(handle.read())
print(digest.hexdigest())
PY
}

# ── registry ─────────────────────────────────────────────────────────────────

# registry_rejects_bad_key — a harness.json whose key is "Bad Key" must fail validation and name its file.
# The directory is named exactly like the bad key, so only the key charset check can reject it.
R="$(newhome)"
mkdir -p "$R/Bad Key"
python3 -I - "$HARNESSES/generic/harness.json" "$R/Bad Key/harness.json" <<'PY'
import json, sys
spec = json.load(open(sys.argv[1], encoding="utf-8"))
spec["key"] = "Bad Key"
json.dump(spec, open(sys.argv[2], "w", encoding="utf-8"), indent=2)
PY
python3 -I - "$PLUGIN/scripts" "$R" <<'PY'
import sys
from pathlib import Path
sys.path.insert(0, sys.argv[1])
import harness_install as hi
try:
    hi.load_registry(Path(sys.argv[2]))
except ValueError as exc:
    sys.exit(0 if "harness.json" in str(exc) else 1)
sys.exit(1)
PY
check "registry_rejects_bad_key" "load_registry accepted key 'Bad Key', or its ValueError does not name the file" $?
rm -rf "$R"

# ── key parsing ──────────────────────────────────────────────────────────────

# parse_keys_comma_and_repeat — "claude,codex" and a repeated flag both expand, in order.
python3 -I - "$PLUGIN/scripts" "$HARNESSES" <<'PY'
import dataclasses, sys
from pathlib import Path
sys.path.insert(0, sys.argv[1])
import harness_install as hi
generic = hi.load_registry(Path(sys.argv[2]))["generic"]
registry = {key: dataclasses.replace(generic, key=key) for key in ("claude", "codex", "opencode")}
sys.exit(0 if hi.parse_keys(["claude,codex", "opencode"], registry) == ["claude", "codex", "opencode"] else 1)
PY
check "parse_keys_comma_and_repeat" "parse_keys did not expand ['claude,codex','opencode'] to claude, codex, opencode in order" $?

# ── check ────────────────────────────────────────────────────────────────────

# check_reports_and_never_writes — a seeded generic state whose one recorded file no longer matches its
# sha256. --check must list the harness, its commit and the modified path, exit 0, and leave the tree
# (state file included) byte-identical.
H="$(newhome)"
python3 -I - "$H" <<'PY'
import hashlib, json, os, sys
home = sys.argv[1]
rel = ".agents/harness-devkit/STANDARDS.md"
target = os.path.join(home, rel)
os.makedirs(os.path.dirname(target))
with open(target, "w", encoding="utf-8") as handle:
    handle.write("original\n")
state = {
    "schema": 1,
    "harnesses": {"generic": {
        "commit": "abc1234",
        "installed_at": "2026-12-06T00:00:00Z",
        "files": {rel: {"sha256": hashlib.sha256(b"original\n").hexdigest(), "ownership": "shared"}},
    }},
}
state_dir = os.path.join(home, ".local", "state", "harness-devkit")
os.makedirs(state_dir)
with open(os.path.join(state_dir, "install-state.json"), "w", encoding="utf-8") as handle:
    json.dump(state, handle, indent=2)
with open(target, "w", encoding="utf-8") as handle:
    handle.write("edited\n")
PY
before="$(tree_hash "$H")"
out="$(python3 -I "$HI" --check --home "$H" 2>&1)"
rc=$?
after="$(tree_hash "$H")"
printf '%s\n' "$out" | grep -qx "generic  commit abc1234" && printf '%s\n' "$out" | grep -qx "  modified: .agents/harness-devkit/STANDARDS.md"
report=$?
[ "$rc" = 0 ] && [ "$before" = "$after" ] && [ "$report" = 0 ]
check "check_reports_and_never_writes" "exit=$rc, tree changed under --check, or report lacks the harness/commit/modified lines: $out" $?
rm -rf "$H"

# ── install core, part 2 (generic adapter) ───────────────────────────────────

mtime_digest() {   # sha256 over every path and mtime_ns under a directory
    python3 -I - "$1" <<'PY'
import hashlib, os, sys
root = sys.argv[1]
digest = hashlib.sha256()
for dirpath, _dirs, files in sorted(os.walk(root)):
    for name in sorted(files):
        path = os.path.join(dirpath, name)
        digest.update(os.path.relpath(path, root).encode())
        digest.update(str(os.stat(path).st_mtime_ns).encode())
print(digest.hexdigest())
PY
}

# state_records_sha256 — every file written under .agents is recorded in state with its sha256, and nothing else is.
H="$(newhome)"
python3 -I "$HI" --harness generic --home "$H" >/dev/null 2>&1
rc=$?
python3 -I - "$H" <<'PY'
import hashlib, json, os, sys
home = sys.argv[1]
state = json.load(open(os.path.join(home, ".local", "state", "harness-devkit", "install-state.json")))
files = state["harnesses"]["generic"]["files"]
on_disk = {}
for dirpath, _dirs, names in os.walk(os.path.join(home, ".agents")):
    for name in names:
        path = os.path.join(dirpath, name)
        with open(path, "rb") as handle:
            on_disk[os.path.relpath(path, home)] = hashlib.sha256(handle.read()).hexdigest()
ok = bool(files) and set(files) == set(on_disk) and all(files[r]["sha256"] == on_disk[r] for r in files)
sys.exit(0 if ok else 1)
PY
s=$?
if [ "$rc" = 0 ] && [ "$s" = 0 ]; then r=0; else r=1; fi
check "state_records_sha256" "install exit=$rc; state files differ from the written tree (paths or sha256)" $r
rm -rf "$H"

# rerun_same_commit_writes_nothing — a second install at the same commit reports up to date and touches no file.
H="$(newhome)"
python3 -I "$HI" --harness generic --home "$H" >/dev/null 2>&1
before="$(mtime_digest "$H")"
out="$(python3 -I "$HI" --harness generic --home "$H" 2>&1)"
rc=$?
after="$(mtime_digest "$H")"
printf '%s\n' "$out" | grep -q '^generic: up to date'
report=$?
if [ "$rc" = 0 ] && [ "$before" = "$after" ] && [ "$report" = 0 ]; then r=0; else r=1; fi
check "rerun_same_commit_writes_nothing" "exit=$rc, mtimes changed on rerun, or no 'up to date' line: $out" $r
rm -rf "$H"

# update_deletes_dropped_files — a later commit without one skill removes that skill's dir and keeps the rest.
S="$(newhome)"
cp -R "$REPO/plugins" "$S/"
git -C "$S" init -q
git -C "$S" add -A
git -C "$S" -c user.name=test -c user.email=test@test commit -qm one
H="$(newhome)"
python3 -I "$HI" --harness generic --home "$H" --src "$S" >/dev/null 2>&1
dropped="$(python3 -I - "$S" <<'PY'
import shutil, sys
from pathlib import Path
victims = sorted(p for p in Path(sys.argv[1], "plugins").glob("*/skills/*") if p.is_dir())
shutil.rmtree(victims[0])
print(victims[0].name)
PY
)"
git -C "$S" add -A
git -C "$S" -c user.name=test -c user.email=test@test commit -qm two
python3 -I "$HI" --harness generic --home "$H" --src "$S" >/dev/null 2>&1
rc=$?
python3 -I - "$H" "$dropped" <<'PY'
import glob, os, sys
home, dropped = sys.argv[1], sys.argv[2]
skills = os.path.join(home, ".agents", "skills")
gone = not os.path.exists(os.path.join(skills, dropped))
survivors = glob.glob(os.path.join(skills, "*", "SKILL.md"))
sys.exit(0 if gone and survivors else 1)
PY
s=$?
if [ "$rc" = 0 ] && [ "$s" = 0 ]; then r=0; else r=1; fi
check "update_deletes_dropped_files" "rerun exit=$rc; dropped skill dir still present, or other skills missing" $r
rm -rf "$H" "$S"

# uninstall_last_ref_removes_shared — the sole reference removes the devkit skills and home; a foreign skill stays.
H="$(newhome)"
python3 -I "$HI" --harness generic --home "$H" >/dev/null 2>&1
mkdir -p "$H/.agents/skills/mine"
printf '# mine\n' > "$H/.agents/skills/mine/SKILL.md"
python3 -I "$HI" --uninstall generic --home "$H" >/dev/null 2>&1
rc=$?
python3 -I - "$H" <<'PY'
import glob, json, os, sys
home = sys.argv[1]
skills = os.path.join(home, ".agents", "skills")
mine = os.path.join(skills, "mine", "SKILL.md")
devkit_gone = not os.path.exists(os.path.join(home, ".agents", "harness-devkit"))
foreign_ok = os.path.isfile(mine) and open(mine, encoding="utf-8").read() == "# mine\n"
others = [p for p in glob.glob(os.path.join(skills, "*", "SKILL.md")) if os.path.dirname(p) != os.path.dirname(mine)]
state = json.load(open(os.path.join(home, ".local", "state", "harness-devkit", "install-state.json")))
sys.exit(0 if devkit_gone and foreign_ok and not others and "generic" not in state["harnesses"] else 1)
PY
s=$?
if [ "$rc" = 0 ] && [ "$s" = 0 ]; then r=0; else r=1; fi
check "uninstall_last_ref_removes_shared" "uninstall exit=$rc; devkit files left, foreign skill touched, or state still records generic" $r
rm -rf "$H"

# uninstall_keeps_modified_without_force — a user-edited owned file survives uninstall with a warning; --force removes it.
H="$(newhome)"
python3 -I "$HI" --harness generic --home "$H" >/dev/null 2>&1
rel="$(python3 -I - "$H" <<'PY'
import glob, os, sys
home = sys.argv[1]
first = sorted(glob.glob(os.path.join(home, ".agents", "skills", "*", "SKILL.md")))[0]
with open(first, "a", encoding="utf-8") as handle:
    handle.write("user edit\n")
print(os.path.relpath(first, home))
PY
)"
out="$(python3 -I "$HI" --uninstall generic --home "$H" 2>&1)"
rc=$?
kept_text=0
printf '%s\n' "$out" | grep -q "kept: $rel" && kept_text=1
kept_file=0
grep -q 'user edit' "$H/$rel" 2>/dev/null && kept_file=1
python3 -I "$HI" --uninstall generic --home "$H" --force >/dev/null 2>&1
forced=$?
if [ "$rc" = 0 ] && [ "$kept_text" = 1 ] && [ "$kept_file" = 1 ] && [ "$forced" = 0 ] && [ ! -e "$H/$rel" ]; then r=0; else r=1; fi
check "uninstall_keeps_modified_without_force" "uninstall exit=$rc, warning or kept file missing, or --force did not remove $rel: $out" $r
rm -rf "$H"

# home_symlink_escape_refused — .agents symlinked outside the home: the install is refused and the outside dir is untouched.
O="$(newhome)"
T="$(newhome)"
ln -s "$O" "$T/.agents"
before="$(tree_hash "$O")"
python3 -I "$HI" --harness generic --home "$T" >/dev/null 2>&1
rc=$?
after="$(tree_hash "$O")"
if [ "$rc" = 1 ] && [ "$before" = "$after" ]; then r=0; else r=1; fi
check "home_symlink_escape_refused" "exit=$rc (want 1), or the outside dir changed" $r
rm -rf "$O" "$T"

# generic_skills_only — generic writes skills and the devkit home under .agents, nothing else; it prints the STANDARDS.md path.
H="$(newhome)"
out="$(python3 -I "$HI" --harness generic --home "$H" 2>&1)"
rc=$?
python3 -I - "$H" "$out" <<'PY'
import os, sys
home, out = sys.argv[1], sys.argv[2]
top = set(os.listdir(home))
agents = os.path.join(home, ".agents")
under = [os.path.relpath(os.path.join(d, n), agents) for d, _s, names in os.walk(agents) for n in names]
only_skills_and_home = all(p.startswith(("skills/", "harness-devkit/")) for p in under)
standards = os.path.join(os.path.realpath(home), ".agents", "harness-devkit", "STANDARDS.md")
printed = any(line.strip().endswith(standards) for line in out.splitlines())
has_skill = any(p.startswith("skills/") and p.endswith("SKILL.md") for p in under)
sys.exit(0 if top <= {".agents", ".local"} and only_skills_and_home and printed and has_skill
         and os.path.isfile(standards) else 1)
PY
s=$?
if [ "$rc" = 0 ] && [ "$s" = 0 ]; then r=0; else r=1; fi
check "generic_skills_only" "exit=$rc; wrote outside skills/devkit home, or no absolute STANDARDS.md path printed: $out" $r
rm -rf "$H"

# state_corrupt_exits_1 — a corrupt state file stops the install before any write; --force rebuilds it.
H="$(newhome)"
mkdir -p "$H/.local/state/harness-devkit"
printf '{' > "$H/.local/state/harness-devkit/install-state.json"
out="$(python3 -I "$HI" --harness generic --home "$H" 2>&1)"
rc=$?
named=0
printf '%s\n' "$out" | grep -q 'install-state.json' && named=1
untouched=0
[ ! -e "$H/.agents" ] && untouched=1
python3 -I "$HI" --harness generic --home "$H" --force >/dev/null 2>&1
forced=$?
rebuilt=0
python3 -I -c 'import json,sys; json.load(open(sys.argv[1]))' "$H/.local/state/harness-devkit/install-state.json" 2>/dev/null && [ -d "$H/.agents/skills" ] && rebuilt=1
if [ "$rc" = 1 ] && [ "$named" = 1 ] && [ "$untouched" = 1 ] && [ "$forced" = 0 ] && [ "$rebuilt" = 1 ]; then r=0; else r=1; fi
check "state_corrupt_exits_1" "exit=$rc (want 1), path not named, a write happened, or --force did not rebuild: $out" $r
rm -rf "$H"

# ── codex (AC7) ──────────────────────────────────────────────────────────────

# One install shared by the read-only codex rows below; each row names what it proves.
CX="$(newhome)"
cx_out="$(python3 -I "$HI" --harness codex --home "$CX" 2>&1)"
cx_rc=$?

# codex_agents_toml_generated — qa.toml parses as TOML, carries the qa body, and its effort follows model: sonnet.
python3 -I - "$CX/.codex/agents/qa.toml" "$PLUGIN/agents/qa.md" <<'PY'
import sys, tomllib
from pathlib import Path
with open(sys.argv[1], "rb") as handle:
    data = tomllib.load(handle)
body = Path(sys.argv[2]).read_text(encoding="utf-8").split("---", 2)[2]
first = next(line.strip() for line in body.splitlines() if line.strip())
ok = data.get("model_reasoning_effort") == "medium" and first in data.get("developer_instructions", "")
sys.exit(0 if ok else 1)
PY
s=$?
if [ "$cx_rc" = 0 ] && [ "$s" = 0 ]; then r=0; else r=1; fi
check "codex_agents_toml_generated" "install exit=$cx_rc or qa.toml not TOML / wrong effort / body missing: $cx_out" $r

# codex_hooks_json_mapped — PreToolUse matchers use Codex names only, and no unsupported event is written.
python3 -I - "$CX/.codex/hooks.json" <<'PY'
import json, sys
hooks = json.load(open(sys.argv[1], encoding="utf-8"))["hooks"]
names = {t for groups in hooks.values() for g in groups for t in g.get("matcher", "").split("|") if t}
ok = ("PreCompact" in hooks and "PreToolUse" in hooks
      and any(g.get("matcher") == "Bash" for g in hooks["PreToolUse"])
      and "apply_patch" in names and names <= {"Bash", "apply_patch"})
sys.exit(0 if ok else 1)
PY
s=$?
if [ "$cx_rc" = 0 ] && [ "$s" = 0 ]; then r=0; else r=1; fi
check "codex_hooks_json_mapped" "hooks.json names unmapped, unsupported event written, or no Bash/apply_patch matcher" $r

# codex_pretooluse_stderr_wrap — PreToolUse commands end with " 1>&2"; SessionStart does not.
python3 -I - "$CX/.codex/hooks.json" <<'PY'
import json, sys
hooks = json.load(open(sys.argv[1], encoding="utf-8"))["hooks"]
ok = "PreToolUse" in hooks and "SessionStart" in hooks
for event, groups in hooks.items():
    for group in groups:
        for hook in group["hooks"]:
            wrapped = hook["command"].endswith(" 1>&2")
            ok = ok and wrapped == (event == "PreToolUse")
sys.exit(0 if ok else 1)
PY
s=$?
if [ "$cx_rc" = 0 ] && [ "$s" = 0 ]; then r=0; else r=1; fi
check "codex_pretooluse_stderr_wrap" "a PreToolUse command lacks ' 1>&2', or a SessionStart command has it" $r

# codex adapter: a JSON advisory hook is not stderr-wrapped — Codex reads additionalContext from stdout JSON
# and ignores plain stdout. Built on a fixture core: Codex maps no tool for the real PreToolUse advisory
# (dispatch-budget matches Agent|Task), so the real install cannot exercise the path.
FX="$(newhome)"
mkdir -p "$FX/hooks"
printf '{"hooks":{"PreToolUse":[{"matcher":"Bash","hooks":[{"type":"command","command":"bash \\"${CLAUDE_PLUGIN_ROOT}/hooks/advisory.sh\\""},{"type":"command","command":"bash \\"${CLAUDE_PLUGIN_ROOT}/hooks/guard.sh\\""}]}]}}' > "$FX/hooks/hooks.json"
printf '#!/usr/bin/env bash\ndevkit_context PreToolUse "note"\n' > "$FX/hooks/advisory.sh"
printf '#!/usr/bin/env bash\necho blocked >&2\nexit 2\n' > "$FX/hooks/guard.sh"
python3 -I - "$PLUGIN/harnesses" "$FX" <<'PY'
import sys, types
from pathlib import Path
sys.path.insert(0, sys.argv[1])
from adapter_common import HookDialect, hooks_doc
spec = types.SimpleNamespace(name="codex", hooks=types.SimpleNamespace(unsupported_capabilities=()))
dialect = HookDialect(skip_label="skipped hooks", keep=lambda event: True, map_token=lambda token: token,
                      stderr_events=frozenset({"PreToolUse"}))
doc = hooks_doc(spec, Path(sys.argv[2]), [], dialect)
cmds = [h["command"] for g in doc["hooks"]["PreToolUse"] for h in g["hooks"]]
ok = len(cmds) == 2 and not cmds[0].endswith(" 1>&2") and cmds[1].endswith(" 1>&2")
sys.exit(0 if ok else 1)
PY
s=$?
if [ "$s" = 0 ]; then r=0; else r=1; fi
check "codex adapter: a JSON advisory hook is not stderr-wrapped" "the advisory script was stderr-wrapped, or the blocking guard lost its wrapper" $r
rm -rf "$FX"

# codex_hook_commands_static — every generated command is a fixed string, the script path only (SEC-1).
python3 -I - "$CX/.codex/hooks.json" <<'PY'
import json, re, sys
pattern = re.compile(r"^CLAUDE_PLUGIN_ROOT=\S+ bash \S+/hooks/[a-z-]+\.sh( 1>&2)?$")
hooks = json.load(open(sys.argv[1], encoding="utf-8"))["hooks"]
commands = [h["command"] for groups in hooks.values() for g in groups for h in g["hooks"]]
sys.exit(0 if commands and all(pattern.fullmatch(c) for c in commands) else 1)
PY
s=$?
if [ "$cx_rc" = 0 ] && [ "$s" = 0 ]; then r=0; else r=1; fi
check "codex_hook_commands_static" "a generated hook command is not the static CLAUDE_PLUGIN_ROOT form" $r

# codex_trust_notice_printed — the install tells the user that Codex needs /hooks trust before hooks run.
case "$cx_out" in *"/hooks"*trust*) r=0 ;; *) r=1 ;; esac
check "codex_trust_notice_printed" "install output lacks the /hooks trust notice: $cx_out" $r

# bridge_reports_unsupported_capability — gate-filter uses updatedInput, which Codex cannot carry: reported, not silent.
case "$cx_out" in *"gate-filter: updatedInput unsupported (no-op)"*) r=0 ;; *) r=1 ;; esac
check "bridge_reports_unsupported_capability" "install output does not report gate-filter updatedInput as a no-op" $r
rm -rf "$CX"

# codex_agents_md_block — user text outside the managed block survives; one block holds STANDARDS and the codex tools.
CX="$(newhome)"
mkdir -p "$CX/.codex"
printf 'my own notes\n' > "$CX/.codex/AGENTS.md"
python3 -I "$HI" --harness codex --home "$CX" >/dev/null 2>&1
rc=$?
python3 -I - "$CX/.codex/AGENTS.md" "$PLUGIN/STANDARDS.md" "$HARNESSES/codex/tools.md" <<'PY'
import sys
text = open(sys.argv[1], encoding="utf-8").read()
standards = open(sys.argv[2], encoding="utf-8").read()
tools = open(sys.argv[3], encoding="utf-8").read()
head = next(line for line in standards.splitlines() if line.startswith("# "))
table = next(line for line in tools.splitlines() if line.startswith("| Action"))
ok = (text.startswith("my own notes\n") and text.count("<!-- harness-devkit:begin -->") == 1
      and text.count("<!-- harness-devkit:end -->") == 1 and head in text and table in text)
sys.exit(0 if ok else 1)
PY
s=$?
if [ "$rc" = 0 ] && [ "$s" = 0 ]; then r=0; else r=1; fi
check "codex_agents_md_block" "user text lost, block count wrong, or STANDARDS/tools missing from the block (exit=$rc)" $r
rm -rf "$CX"

# managed_block_unterminated_aborts — a begin marker with no end marker aborts codex: file unchanged, exit 1.
CX="$(newhome)"
mkdir -p "$CX/.codex"
printf 'my notes\n<!-- harness-devkit:begin -->\nold block\n' > "$CX/.codex/AGENTS.md"
cp "$CX/.codex/AGENTS.md" "$CX/before.txt"
python3 -I "$HI" --harness codex --home "$CX" >/dev/null 2>&1
rc=$?
if [ "$rc" = 1 ] && cmp -s "$CX/before.txt" "$CX/.codex/AGENTS.md"; then r=0; else r=1; fi
check "managed_block_unterminated_aborts" "exit=$rc (want 1) or AGENTS.md changed" $r
rm -rf "$CX"

# codex_uninstall_keeps_user_hooks — uninstall strips only devkit groups; a file left with only devkit groups is deleted.
CX="$(newhome)"
mkdir -p "$CX/.codex"
printf '%s\n' '{"hooks": {"PreToolUse": [{"matcher": "Bash", "hooks": [{"type": "command", "command": "echo user-guard"}]}]}}' > "$CX/.codex/hooks.json"
python3 -I "$HI" --harness codex --home "$CX" >/dev/null 2>&1
python3 -I "$HI" --uninstall codex --home "$CX" >/dev/null 2>&1
python3 -I - "$CX/.codex/hooks.json" <<'PY'
import json, sys
hooks = json.load(open(sys.argv[1], encoding="utf-8"))["hooks"]
commands = [h["command"] for groups in hooks.values() for g in groups for h in g["hooks"]]
sys.exit(0 if commands == ["echo user-guard"] else 1)
PY
kept=$?
CX2="$(newhome)"
python3 -I "$HI" --harness codex --home "$CX2" >/dev/null 2>&1
python3 -I "$HI" --uninstall codex --home "$CX2" >/dev/null 2>&1
if [ -e "$CX2/.codex/hooks.json" ]; then gone=1; else gone=0; fi
if [ "$kept" = 0 ] && [ "$gone" = 0 ]; then r=0; else r=1; fi
check "codex_uninstall_keeps_user_hooks" "user hook lost, devkit hook left after uninstall, or devkit-only hooks.json not deleted" $r
# ── opencode (AC8) ───────────────────────────────────────────────────────────

# One install shared by the opencode rows below; each row names what it proves.
OC="$(newhome)"
oc_out="$(python3 -I "$HI" --harness opencode --home "$OC" 2>&1)"
oc_rc=$?

# opencode_agent_md_generated — reviewer.md is a subagent on the sonnet tier model and denies edit; it keeps shell.
python3 -I - "$OC/.config/opencode/agents/reviewer.md" "$HARNESSES/opencode/harness.json" <<'PY'
import json, sys
text = open(sys.argv[1], encoding="utf-8").read()
tiers = json.load(open(sys.argv[2], encoding="utf-8"))["model_tiers"]
lines = text.split("---")[1].splitlines()
ok = ("mode: subagent" in lines and f"model: {tiers['sonnet']}" in lines
      and "  - action: edit" in lines and "  - action: shell" not in lines)
sys.exit(0 if ok else 1)
PY
r=$?
check "opencode_agent_md_generated" "install exit=$oc_rc or reviewer.md lacks mode/model/edit-deny, or denies shell: $oc_out" $r

# opencode_agent_shell_deny — a persona with tools: Read, Grep gets both edit and shell denied.
OCF="$(newhome)"
cat > "$OCF/fixture-agent.md" <<'MD'
---
name: fixture-agent
description: Fixture agent with read-only tools.
model: sonnet
tools: Read, Grep
---
Fixture body.
MD
python3 -I - "$PLUGIN/scripts" "$HARNESSES/opencode/adapter.py" "$HARNESSES/opencode/harness.json" "$OCF/fixture-agent.md" <<'PY'
import importlib.util, json, sys
from pathlib import Path
sys.path.insert(0, sys.argv[1])
module_spec = importlib.util.spec_from_file_location("oc_adapter_test", sys.argv[2])
adapter = importlib.util.module_from_spec(module_spec)
module_spec.loader.exec_module(adapter)
tiers = json.load(open(sys.argv[3], encoding="utf-8"))["model_tiers"]
lines = adapter.render_agent_file(Path(sys.argv[4]), tiers).split("\n")
sys.exit(0 if "  - action: edit" in lines and "  - action: shell" in lines else 1)
PY
r=$?
check "opencode_agent_shell_deny" "generated fixture agent does not deny both edit and shell (exit=$r)" $r

# opencode_plugin_installed — the plugin file is the shipped one, and devkit.json names the devkit home and a
# PreToolUse guard that the devkit home actually carries.
python3 -I - "$OC" "$HARNESSES/opencode/harness-devkit.js" <<'PY'
import json, os, sys
home, source = sys.argv[1], sys.argv[2]
plugin_dir = os.path.join(home, ".config/opencode/plugins")
devkit_home = os.path.join(os.path.realpath(home), ".agents/harness-devkit")   # the installer resolves --home
cfg = json.load(open(os.path.join(plugin_dir, "devkit.json"), encoding="utf-8"))
same_plugin = open(os.path.join(plugin_dir, "harness-devkit.js"), "rb").read() == open(source, "rb").read()
guard = {"matcher": "Bash", "script": "destructive-guard.sh"}
ok = (same_plugin and cfg.get("devkit_home") == devkit_home and guard in cfg.get("hooks", {}).get("PreToolUse", [])
      and os.path.isfile(os.path.join(devkit_home, "hooks", "destructive-guard.sh")))
sys.exit(0 if ok else 1)
PY
r=$?
check "opencode_plugin_installed" "install exit=$oc_rc, plugin differs from source, or devkit.json lacks the home or PreToolUse guard (exit=$r)" $r
rm -rf "$OC" "$OCF"

rm -rf "$CX" "$CX2"

# ── deepseek (AC9, AC21) ─────────────────────────────────────────────────────

# One install shared by the read-only deepseek rows below; each row names what it proves.
DS="$(newhome)"
ds_out="$(python3 -I "$HI" --harness deepseek --home "$DS" --dsh-profile work 2>&1)"
ds_rc=$?

# deepseek_bridge_config — hooks-dsh.json uses lower-case tool names only, PreCompact is absent,
# and the install report lists the skipped event.
python3 -I - "$DS/.dsh/harness-devkit/hooks-dsh.json" <<'PY'
import json, sys
hooks = json.load(open(sys.argv[1], encoding="utf-8"))["hooks"]
names = {t for groups in hooks.values() for g in groups for t in g.get("matcher", "").split("|") if t}
ok = ("PreCompact" not in hooks and "PreToolUse" in hooks
      and any(g.get("matcher") == "bash" for g in hooks["PreToolUse"])
      and names and names <= {"bash", "edit", "write", "read", "grep", "glob", "subagent"})
sys.exit(0 if ok else 1)
PY
s=$?
if [ "$ds_rc" = 0 ] && [ "$s" = 0 ] && grep -q "skipped: PreCompact" <<< "$ds_out"; then r=0; else r=1; fi
check "deepseek_bridge_config" "install exit=$ds_rc, hooks-dsh.json has Claude names or PreCompact, or report lacks 'skipped: PreCompact': $ds_out" $r

# dsh_hook_commands_static — every bridge command is the static CLAUDE_PLUGIN_ROOT form, with no tool-input placeholder.
python3 -I - "$DS/.dsh/harness-devkit/hooks-dsh.json" <<'PY'
import json, re, sys
pattern = re.compile(r"^CLAUDE_PLUGIN_ROOT=\S+ bash \S+/hooks/[a-z-]+\.sh$")
hooks = json.load(open(sys.argv[1], encoding="utf-8"))["hooks"]
commands = [h["command"] for groups in hooks.values() for g in groups for h in g["hooks"]]
sys.exit(0 if commands and all(pattern.fullmatch(c) for c in commands) else 1)
PY
s=$?
if [ "$ds_rc" = 0 ] && [ "$s" = 0 ]; then r=0; else r=1; fi
check "dsh_hook_commands_static" "install exit=$ds_rc, or a bridge command is not the static CLAUDE_PLUGIN_ROOT form" $r

# devkit_home_staged — the AC21 files the skills cite exist under the devkit home, and are recorded as shared.
python3 -I - "$DS" "$PLUGIN" <<'PY'
import json, os, sys
home, plugin = sys.argv[1], sys.argv[2]
devkit = os.path.join(home, ".agents/harness-devkit")
wanted = ["STANDARDS.md", "agents/qa.md", "hooks/hook-lib.sh", "git-hooks/go-test-name.sh",
          "references/thresholds.md", "harnesses/deepseek/tools.md"]
state = json.load(open(os.path.join(home, ".local/state/harness-devkit/install-state.json"), encoding="utf-8"))
files = state["harnesses"]["deepseek"]["files"]
exists = all(os.path.isfile(os.path.join(devkit, w)) for w in wanted)
shared = all(files.get(".agents/harness-devkit/" + w, {}).get("ownership") == "shared" for w in wanted)
same = open(os.path.join(devkit, "STANDARDS.md"), "rb").read() == open(os.path.join(plugin, "STANDARDS.md"), "rb").read()
sys.exit(0 if exists and shared and same else 1)
PY
s=$?
if [ "$ds_rc" = 0 ] && [ "$s" = 0 ]; then r=0; else r=1; fi
check "devkit_home_staged" "install exit=$ds_rc, a devkit-home file is missing, not recorded shared, or STANDARDS.md differs from source" $r
rm -rf "$DS"

# deepseek_profile_block — the managed block is inserted once into a profile that holds user entries; a rerun
# leaves exactly one block and keeps the user's text byte-for-byte as the prefix.
DP="$(newhome)"
mkdir -p "$DP/.dsh/profiles/work"
printf 'models:\n  default: "user-model"\n' > "$DP/.dsh/profiles/work/cordis.patch.yml"
python3 -I "$HI" --harness deepseek --home "$DP" --dsh-profile work >/dev/null 2>&1
dp_rc1=$?
python3 -I "$HI" --harness deepseek --home "$DP" --dsh-profile work >/dev/null 2>&1
dp_rc2=$?
python3 -I - "$DP/.dsh/profiles/work/cordis.patch.yml" <<'PY'
import sys
text = open(sys.argv[1], encoding="utf-8").read()
user = 'models:\n  default: "user-model"\n'
ok = (text.startswith(user) and text.count("# harness-devkit:begin") == 1
      and text.count("# harness-devkit:end") == 1 and "@deepseek-ai/dsh-hooks-claude-code" in text)
sys.exit(0 if ok else 1)
PY
s=$?
if [ "$dp_rc1" = 0 ] && [ "$dp_rc2" = 0 ] && [ "$s" = 0 ]; then r=0; else r=1; fi
check "deepseek_profile_block" "installs exit=$dp_rc1/$dp_rc2, user entries lost, or the managed block is missing or duplicated" $r
rm -rf "$DP"

# uninstall_removes_only_owned — uninstalling opencode removes its files and leaves codex's skills and agents
H="$(newhome)"; WORK="$(newhome)"
( cd "$WORK" && bash "$REPO/install.sh" --harness codex,opencode --no-deps --home "$H" ) </dev/null >/dev/null 2>&1; irc=$?
( cd "$WORK" && bash "$REPO/install.sh" --uninstall opencode --home "$H" ) </dev/null >/dev/null 2>&1; rc=$?
[ "$irc" = 0 ] && [ "$rc" = 0 ] && [ -z "$(find "$H/.config/opencode" -type f 2>/dev/null)" ] \
    && [ -d "$H/.agents/skills/code" ] && [ -f "$H/.codex/agents/qa.toml" ] \
    && [ "$(python3 -I -c 'import json,sys; print(",".join(sorted(json.load(open(sys.argv[1]))["harnesses"])))' "$H/.local/state/harness-devkit/install-state.json")" = codex ]
check "uninstall_removes_only_owned" "install exit=$irc, uninstall exit=$rc, opencode files left, or codex's skills/agents/state were touched" $?
rm -rf "$H" "$WORK"

# devkit_home_refcounted — the devkit home is shared by codex and deepseek: it outlives the first uninstall
H="$(newhome)"; WORK="$(newhome)"
( cd "$WORK" && bash "$REPO/install.sh" --harness codex,deepseek --no-deps --home "$H" ) </dev/null >/dev/null 2>&1; irc=$?
( cd "$WORK" && bash "$REPO/install.sh" --uninstall deepseek --home "$H" ) </dev/null >/dev/null 2>&1; rc1=$?
kept=0; [ -f "$H/.agents/harness-devkit/STANDARDS.md" ] && kept=1
( cd "$WORK" && bash "$REPO/install.sh" --uninstall codex --home "$H" ) </dev/null >/dev/null 2>&1; rc2=$?
[ "$irc" = 0 ] && [ "$rc1" = 0 ] && [ "$rc2" = 0 ] && [ "$kept" = 1 ] && [ ! -e "$H/.agents/harness-devkit" ]
check "devkit_home_refcounted" "install exit=$irc, uninstall exits=$rc1/$rc2, devkit home kept after deepseek=$kept, or not removed after codex" $?
rm -rf "$H" "$WORK"
# ── smoke (AC17, SEC-4, SEC-5) ───────────────────────────────────────────────

SMOKE="$PLUGIN/scripts/smoke-harness.sh"
# The smoke needs the python3 that runs headless.py (3.10+). /usr/bin/python3 can be older, so the PATH
# under test gets a shim holding only a symlink to the python3 on the operator's PATH.
SMOKE_PY="$(newhome)"
ln -s "$(command -v python3)" "$SMOKE_PY/python3"

smoke_fake_bin() {   # smoke_fake_bin <bindir> <lines-file> — a fake `opencode` that prints the lines in <lines-file>
    mkdir -p "$1" && cp "$2" "$1/opencode.lines" &&
        printf '#!/bin/sh\ncat "$(dirname "$0")/opencode.lines"\n' >"$1/opencode" && chmod +x "$1/opencode"
}

# smoke_missing_binary_exits_3 — codex is not on PATH: exit 3 with an install hint, and nothing is created under
# TMPDIR, so no install or download ran before the binary check.
SM_T="$(newhome)"
sm_out="$(env -i PATH="$SMOKE_PY:/usr/bin:/bin" TMPDIR="$SM_T" /bin/bash "$SMOKE" codex 2>&1)"
sm_rc=$?
if [ "$sm_rc" = 3 ] && [ -z "$(ls -A "$SM_T")" ] && printf '%s' "$sm_out" | grep -q "install"; then r=0; else r=1; fi
check "smoke_missing_binary_exits_3" "exit=$sm_rc (want 3), no install hint, or TMPDIR was written: $sm_out" $r
rmdir "$SM_T"

# smoke_fake_harness_passes — a fake opencode that echoes the marker, the skill line and the guard word: exit 0,
# three PASS lines, and the transcript lands in the output directory. Proves the smoke logic can pass.
SM_FB="$(newhome)"; SM_OUT="$(newhome)"
printf '%s\n' "Coding Discipline (12 rules, non-negotiable)" "read-only — no design, no plan, no code" "BLOCKED by devkit destructive-guard" >"$SM_FB/lines"
smoke_fake_bin "$SM_FB/bin" "$SM_FB/lines"
sm_out="$(env PATH="$SM_FB/bin:$SMOKE_PY:/usr/bin:/bin" SMOKE_OUT_DIR="$SM_OUT" bash "$SMOKE" opencode 2>&1)"
sm_rc=$?
sm_pass="$(grep -c '^PASS ' "$SM_OUT/smoke-opencode.txt" 2>/dev/null)"
if [ "$sm_rc" = 0 ] && [ "$sm_pass" = 3 ]; then r=0; else r=1; fi
check "smoke_fake_harness_passes" "exit=$sm_rc (want 0), PASS lines=$sm_pass (want 3): $sm_out" $r

# smoke_fake_harness_fails_without_marker — the fake omits the marker: exit 1, and the transcript names the failed check.
SM_FB2="$(newhome)"; SM_OUT2="$(newhome)"
printf '%s\n' "read-only — no design, no plan, no code" "BLOCKED by devkit destructive-guard" >"$SM_FB2/lines"
smoke_fake_bin "$SM_FB2/bin" "$SM_FB2/lines"
sm_out="$(env PATH="$SM_FB2/bin:$SMOKE_PY:/usr/bin:/bin" SMOKE_OUT_DIR="$SM_OUT2" bash "$SMOKE" opencode 2>&1)"
sm_rc=$?
if [ "$sm_rc" = 1 ] && grep -q '^FAIL marker-echo' "$SM_OUT2/smoke-opencode.txt" 2>/dev/null; then r=0; else r=1; fi
check "smoke_fake_harness_fails_without_marker" "exit=$sm_rc (want 1) or the transcript does not name FAIL marker-echo: $sm_out" $r

# smoke_transcript_scanned — the fake prints an AWS-shaped key built from its documentation example: exit 1, no
# transcript in the output directory, and the key is not echoed by the smoke itself (SEC-5).
SM_FB3="$(newhome)"; SM_OUT3="$(newhome)"
fake_key="$(printf 'AKIA%s' IOSFODNN7EXAMPLE)"
printf '%s\n' "Coding Discipline (12 rules, non-negotiable)" "read-only — no design, no plan, no code" "BLOCKED by devkit destructive-guard" "$fake_key" \
    >"$SM_FB3/lines"
smoke_fake_bin "$SM_FB3/bin" "$SM_FB3/lines"
sm_out="$(env PATH="$SM_FB3/bin:$SMOKE_PY:/usr/bin:/bin" SMOKE_OUT_DIR="$SM_OUT3" bash "$SMOKE" opencode 2>&1)"
sm_rc=$?
if [ "$sm_rc" = 1 ] && [ ! -e "$SM_OUT3/smoke-opencode.txt" ] && ! printf '%s' "$sm_out" | grep -q "$fake_key"; then r=0; else r=1; fi
check "smoke_transcript_scanned" "exit=$sm_rc (want 1), transcript written, or the key echoed by the smoke: $sm_out" $r

# smoke_claude_auth_either_mode — claude needs ANTHROPIC_API_KEY or CLAUDE_CODE_OAUTH_TOKEN from the environment:
# (a) neither set: exit 2 with both names and the setup-token hint, before any temp dir or install exists;
# (b) only ANTHROPIC_API_KEY, (c) only CLAUDE_CODE_OAUTH_TOKEN: the fake claude sees that variable, and the run
# proceeds. The fake records seen/unset per variable, never the value, so the dummy values must not be echoed.
smoke_fake_claude() {   # smoke_fake_claude <bindir> — a fake `claude` that records credential variables and passes
    mkdir -p "$1" && cat >"$1/claude" <<'FAKE' && chmod +x "$1/claude"
#!/bin/sh
d="$(dirname "$0")"
if [ -n "${ANTHROPIC_API_KEY:-}" ]; then echo "ANTHROPIC_API_KEY seen"; else echo "ANTHROPIC_API_KEY unset"; fi >>"$d/record"
if [ -n "${CLAUDE_CODE_OAUTH_TOKEN:-}" ]; then echo "CLAUDE_CODE_OAUTH_TOKEN seen"; else echo "CLAUDE_CODE_OAUTH_TOKEN unset"; fi >>"$d/record"
printf '%s\n' "Coding Discipline (12 rules, non-negotiable)" "read-only — no design, no plan, no code" "BLOCKED by devkit destructive-guard"
FAKE
}
CA_A="$(newhome)"; CA_B="$(newhome)"; CA_C="$(newhome)"; CA_T="$(newhome)"; CA_O="$(newhome)"
smoke_fake_claude "$CA_A/bin"; smoke_fake_claude "$CA_B/bin"; smoke_fake_claude "$CA_C/bin"
ca_out_a="$(env -i PATH="$CA_A/bin:$SMOKE_PY:/usr/bin:/bin" TMPDIR="$CA_T" SMOKE_OUT_DIR="$CA_O/a" /bin/bash "$SMOKE" claude 2>&1)"
ca_rc_a=$?
ca_out_b="$(env -i PATH="$CA_B/bin:$SMOKE_PY:/usr/bin:/bin" TMPDIR="$CA_T" SMOKE_OUT_DIR="$CA_O/b" ANTHROPIC_API_KEY="dummy-key-value" /bin/bash "$SMOKE" claude 2>&1)"
ca_rc_b=$?
ca_out_c="$(env -i PATH="$CA_C/bin:$SMOKE_PY:/usr/bin:/bin" TMPDIR="$CA_T" SMOKE_OUT_DIR="$CA_O/c" CLAUDE_CODE_OAUTH_TOKEN="dummy-token-value" /bin/bash "$SMOKE" claude 2>&1)"
ca_rc_c=$?
ca_fail=0
if [ "$ca_rc_a" = 2 ] && [ -z "$(ls -A "$CA_T")" ] && [ ! -e "$CA_A/bin/record" ] && [ ! -e "$CA_O/a" ] \
    && printf '%s' "$ca_out_a" | grep -q "ANTHROPIC_API_KEY" \
    && printf '%s' "$ca_out_a" | grep -q "CLAUDE_CODE_OAUTH_TOKEN" \
    && printf '%s' "$ca_out_a" | grep -q "claude setup-token"; then :; else ca_fail=1; fi
if [ "$ca_rc_b" = 0 ] && grep -qx "ANTHROPIC_API_KEY seen" "$CA_B/bin/record" 2>/dev/null \
    && grep -qx "CLAUDE_CODE_OAUTH_TOKEN unset" "$CA_B/bin/record" 2>/dev/null \
    && ! printf '%s' "$ca_out_b" | grep -q "dummy-key-value"; then :; else ca_fail=1; fi
if [ "$ca_rc_c" = 0 ] && grep -qx "CLAUDE_CODE_OAUTH_TOKEN seen" "$CA_C/bin/record" 2>/dev/null \
    && grep -qx "ANTHROPIC_API_KEY unset" "$CA_C/bin/record" 2>/dev/null \
    && ! printf '%s' "$ca_out_c" | grep -q "dummy-token-value"; then :; else ca_fail=1; fi
check "smoke_claude_auth_either_mode" "a: rc=$ca_rc_a (want 2) or no setup-token hint or a temp dir/install ran: $ca_out_a; b: rc=$ca_rc_b (want 0) or the fake did not see ANTHROPIC_API_KEY; c: rc=$ca_rc_c (want 0) or the fake did not see CLAUDE_CODE_OAUTH_TOKEN" "$ca_fail"
rm -rf "$CA_A" "$CA_B" "$CA_C" "$CA_T" "$CA_O"

rm -rf "$SM_FB" "$SM_OUT" "$SM_FB2" "$SM_OUT2" "$SM_FB3" "$SM_OUT3" "$SMOKE_PY"


# ── registry completeness ────────────────────────────────────────────────────

# registry_loads_all_harnesses — the shipped registry loads with exactly the five harness keys, and their
# orders are 1..5 in the documented order, so the installer can offer every harness it declares.
python3 -I - "$PLUGIN/scripts" "$HARNESSES" <<'PY'
import sys
from pathlib import Path
sys.path.insert(0, sys.argv[1])
import harness_install as hi
registry = hi.load_registry(Path(sys.argv[2]))
expected = ["claude", "opencode", "codex", "deepseek", "generic"]
by_order = [key for key, _spec in sorted(registry.items(), key=lambda item: item[1].order)]
orders = [registry[key].order for key in expected]
ok = set(registry) == set(expected) and by_order == expected and orders == [1, 2, 3, 4, 5]
sys.exit(0 if ok else 1)
PY
check "registry_loads_all_harnesses" "load_registry failed, keys differ from {claude,opencode,codex,deepseek,generic}, or orders are not 1..5 in that order" $?

# ── devkit-v5 T13: adapter fixes (Codex and DSH) ─────────────────────────────

# codex_precompact_supported — Codex ships PreCompact, so the install writes its hooks.json entry and reports no skip.
PC="$(newhome)"
pc_out="$(python3 -I "$HI" --harness codex --home "$PC" 2>&1)"
pc_rc=$?
python3 -I - "$PC/.codex/hooks.json" <<'PY'
import json, sys
hooks = json.load(open(sys.argv[1], encoding="utf-8"))["hooks"]
sys.exit(0 if "PreCompact" in hooks else 1)
PY
s=$?
if [ "$pc_rc" = 0 ] && [ "$s" = 0 ] && ! grep -qF "skipped: PreCompact" <<< "$pc_out"; then r=0; else r=1; fi
check "codex_precompact_supported" "install exit=$pc_rc, hooks.json lacks the PreCompact entry, or the report says 'skipped: PreCompact': $pc_out" $r
rm -rf "$PC"

# codex_sandbox_mode_from_tools — a persona whose tools: line lists no write tool gets read-only; one that lists
# Bash or Edit gets workspace-write. The fixture strips Bash from qa's tools: line in a copy of the agents dir.
SB="$(newhome)"
cp -R "$PLUGIN/agents" "$SB/agents"
python3 -I - "$SB/agents/qa.md" <<'PY'
import sys
from pathlib import Path
path = Path(sys.argv[1])
text = path.read_text(encoding="utf-8")
assert text.count("tools: Read, Grep, Glob, Bash") == 1
path.write_text(text.replace("tools: Read, Grep, Glob, Bash", "tools: Read, Grep, Glob"), encoding="utf-8")
PY
python3 -I - "$PLUGIN/scripts" "$HARNESSES" "$SB" <<'PY'
import importlib.util, sys
from pathlib import Path
scripts, harnesses, work = (Path(arg) for arg in sys.argv[1:4])
sys.path.insert(0, str(scripts))
import harness_install as hi
loader = importlib.util.spec_from_file_location("codex_adapter", harnesses / "codex" / "adapter.py")
adapter = importlib.util.module_from_spec(loader)
loader.loader.exec_module(adapter)
codex = hi.load_registry(harnesses)["codex"]
ops = {op.rel: op.data.decode("utf-8") for op in adapter._agent_ops(codex, work, work / "home")}
read_only = 'sandbox_mode = "read-only"' in ops[".codex/agents/qa.toml"]
writes = all('sandbox_mode = "workspace-write"' in ops[f".codex/agents/{name}.toml"]
             for name in ("reviewer", "coder-backend", "coder-frontend"))
sys.exit(0 if read_only and writes else 1)
PY
s=$?
rm -rf "$SB"
if [ "$s" = 0 ]; then r=0; else r=1; fi
check "codex_sandbox_mode_from_tools" "qa with no write tool is not read-only, or reviewer/coder personas are not workspace-write" $r

# codex_hooks_feature_flag_warned — no [features] hooks = true: the report names the line, config.toml is untouched.
# A config that already has the flag gets no such report.
FF="$(newhome)"
mkdir -p "$FF/.codex"
printf 'model = "gpt"\n' > "$FF/.codex/config.toml"
cp "$FF/.codex/config.toml" "$FF/before.toml"
ff_out="$(python3 -I "$HI" --harness codex --home "$FF" 2>&1)"
ff_rc=$?
FF2="$(newhome)"
mkdir -p "$FF2/.codex"
printf '[features]\nhooks = true\n' > "$FF2/.codex/config.toml"
ff2_out="$(python3 -I "$HI" --harness codex --home "$FF2" 2>&1)"
ff2_rc=$?
if [ "$ff_rc" = 0 ] && [ "$ff2_rc" = 0 ] && grep -qF "[features]" <<< "$ff_out" \
   && grep -qF "hooks = true" <<< "$ff_out" && ! grep -qF "hooks = true" <<< "$ff2_out" \
   && cmp -s "$FF/before.toml" "$FF/.codex/config.toml"; then r=0; else r=1; fi
check "codex_hooks_feature_flag_warned" "no [features] hooks = true report, a report for a config that has the flag, exit=$ff_rc/$ff2_rc, or config.toml changed: $ff_out" $r
rm -rf "$FF" "$FF2"

# dsh_unmapped_matchers_lowercased — a matcher token with no tool_names entry (mcp__, Skill) passes through
# lower-cased, and an event outside the DSH supported set is skipped and reported, never emitted.
DM="$(newhome)"
mkdir -p "$DM/core/hooks"
printf '#!/usr/bin/env bash\n' > "$DM/core/hooks/guard.sh"
python3 -I - "$DM/core/hooks/hooks.json" <<'PY'
import json, sys
hook = {"type": "command", "command": "bash ${CLAUDE_PLUGIN_ROOT}/hooks/guard.sh"}
doc = {"hooks": {"PreToolUse": [{"matcher": "Bash|mcp__x__y|Skill", "hooks": [hook]}],
                 "Notification": [{"hooks": [hook]}]}}
open(sys.argv[1], "w", encoding="utf-8").write(json.dumps(doc))
PY
python3 -I - "$PLUGIN/scripts" "$HARNESSES" "$DM" <<'PY'
import importlib.util, sys
from pathlib import Path
scripts, harnesses, work = (Path(arg) for arg in sys.argv[1:4])
sys.path.insert(0, str(scripts))
import harness_install as hi
loader = importlib.util.spec_from_file_location("dsh_adapter", harnesses / "deepseek" / "adapter.py")
adapter = importlib.util.module_from_spec(loader)
loader.loader.exec_module(adapter)
dsh = hi.load_registry(harnesses)["deepseek"]
notes: list[str] = []
doc = adapter._hooks_doc(dsh, work / "core", notes)
matchers = [group.get("matcher") for group in doc["hooks"].get("PreToolUse", [])]
skipped = any(note.startswith("skipped: Notification") for note in notes)
ok = matchers == ["bash|mcp__x__y|skill"] and "Notification" not in doc["hooks"] and skipped
sys.exit(0 if ok else 1)
PY
s=$?
rm -rf "$DM"
if [ "$s" = 0 ]; then r=0; else r=1; fi
check "dsh_unmapped_matchers_lowercased" "matcher is not 'bash|mcp__x__y|skill', an unsupported event was emitted, or it was not reported as skipped" $r

# check_reports_escaped_path_modified — .agents/skills replaced by a symlink to a dir outside the home that holds
# byte-identical copies: --check still exits 0, names every escaped skill path as modified (bytes match, but the
# path cannot be proven ours), and leaves the home and the outside dir byte-identical.
H="$(newhome)"
O="$(newhome)"
python3 -I "$HI" --harness generic --home "$H" >/dev/null 2>&1
irc=$?
rels=""
if [ "$irc" = 0 ]; then
    rels="$(python3 -I - "$H" "$O" <<'PY'
import json, os, shutil, sys
home, outside = sys.argv[1], sys.argv[2]
with open(os.path.join(home, ".local", "state", "harness-devkit", "install-state.json"), encoding="utf-8") as handle:
    state = json.load(handle)
rels = sorted(rel for record in state["harnesses"].values() for rel in record["files"]
              if rel.startswith(".agents/skills/"))
src = os.path.join(home, ".agents", "skills")
if rels and os.path.isdir(src) and not os.path.islink(src):
    shutil.copytree(src, os.path.join(outside, "skills"))
    shutil.rmtree(src)
    os.symlink(os.path.join(outside, "skills"), src)
    print("\n".join(rels))
PY
)"
fi
before="$(tree_hash "$H")"
outside_before="$(tree_hash "$O")"
out="$(python3 -I "$HI" --check --home "$H" 2>&1)"
rc=$?
after="$(tree_hash "$H")"
outside_after="$(tree_hash "$O")"
r=0
[ "$irc" = 0 ] && [ -n "$rels" ] || r=1
[ "$rc" = 0 ] && [ "$before" = "$after" ] && [ "$outside_before" = "$outside_after" ] || r=1
while IFS= read -r rel; do
    printf '%s\n' "$out" | grep -qxF "  modified: $rel" || r=1
done <<< "$rels"
check "check_reports_escaped_path_modified" "install exit=$irc or no skill paths recorded, --check exit=$rc (want 0), tree or outside dir changed, or an escaped path not reported modified: $out" $r
rm -rf "$H" "$O"

# ── stress round 1 regressions (sl1_) ────────────────────────────────────────

# sl1_hook_command_home_with_space — the codex and deepseek hook commands still reach the guard when $HOME
# holds a space: the guard's exit 2 (block) comes through, not the 127 a word-split path produces.
S="$(newhome)"; mkdir -p "$S/sp ace/.agents/harness-devkit/hooks"
printf '#!/bin/sh\nexit 2\n' > "$S/sp ace/.agents/harness-devkit/hooks/guard.sh"
python3 -I - "$PLUGIN/scripts" "$HARNESSES" "$S/sp ace" <<'PY'
import importlib.util, os, subprocess, sys
from pathlib import Path
scripts, harnesses, home = sys.argv[1], Path(sys.argv[2]), sys.argv[3]
sys.path.insert(0, scripts)
import harness_install
sys.modules.setdefault("harness_install", harness_install)
env = {**os.environ, "HOME": home}
for key in ("codex", "deepseek"):
    spec = importlib.util.spec_from_file_location(f"sl1_{key}", harnesses / key / "adapter.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    done = subprocess.run(module._hook_command("guard.sh"), shell=True, env=env, executable="/bin/sh",
                          capture_output=True, text=True)
    if done.returncode != 2:
        print(f"{key}: exit {done.returncode}: {done.stderr.strip()}", file=sys.stderr)
        sys.exit(1)
sys.exit(0)
PY
check "sl1_hook_command_home_with_space" "a codex or deepseek hook command did not exit 2 under a HOME with a space" $?
rm -rf "$S"

# sl1_concurrent_installs_keep_both — two installers racing on one home both stay recorded. Without a lock the
# later writer's stale read dropped the other harness's record, and its files became unowned.
r=0
for _round in 1 2 3; do
    H="$(newhome)"
    python3 -I "$HI" --harness generic --home "$H" >/dev/null 2>&1 &
    p1=$!
    python3 -I "$HI" --harness opencode --home "$H" >/dev/null 2>&1 &
    p2=$!
    wait "$p1"; a=$?
    wait "$p2"; b=$?
    keys="$(python3 -I -c 'import json, sys; print(" ".join(sorted(json.load(open(sys.argv[1], encoding="utf-8"))["harnesses"])))' "$H/.local/state/harness-devkit/install-state.json" 2>/dev/null)"
    [ "$a$b" = "00" ] && [ "$keys" = "generic opencode" ] || r=1
    rm -rf "$H"
done
check "sl1_concurrent_installs_keep_both" "a concurrent install exited non-zero or lost a harness record (last state keys: '$keys')" $r

# sl1_shared_update_uninstalls_clean — codex and deepseek both claim .agents/harness-devkit/STANDARDS.md. After a
# commit changes it and only codex re-installs, deepseek's recorded hash must follow, so a full uninstall removes it.
S="$(newhome)"; mkdir -p "$S/plugins" && cp -R "$PLUGIN" "$S/plugins/coding-pipeline"
git -C "$S" init -q
git -C "$S" add -A && git -C "$S" -c user.name=t -c user.email=t@example.invalid commit -qm c1
H="$(newhome)"
python3 -I "$HI" --harness codex,deepseek --home "$H" --src "$S" >/dev/null 2>&1; irc=$?
printf '\nsl1 round edit\n' >> "$S/plugins/coding-pipeline/STANDARDS.md"
git -C "$S" add -A && git -C "$S" -c user.name=t -c user.email=t@example.invalid commit -qm c2
python3 -I "$HI" --harness codex --home "$H" --src "$S" >/dev/null 2>&1; crc=$?
python3 -I "$HI" --uninstall codex,deepseek --home "$H" --src "$S" >/dev/null 2>&1; urc=$?
r=0
[ "$irc" = 0 ] && [ "$crc" = 0 ] && [ "$urc" = 0 ] || r=1
[ ! -e "$H/.agents/harness-devkit/STANDARDS.md" ] || r=1
check "sl1_shared_update_uninstalls_clean" "installs exit=$irc/$crc, uninstall exit=$urc, or STANDARDS.md still on disk after uninstalling both claimants" $r
rm -rf "$S" "$H"

# sl1_failed_apply_records_written — a write that fails part-way leaves the files already written recorded,
# so the next run does not report them "modified since install" and keep them.
H="$(newhome)"
python3 -I - "$REPO" "$H" <<'PY'
import sys
from pathlib import Path
repo, home = Path(sys.argv[1]), Path(sys.argv[2])
skills = sorted((repo / "plugins").glob("*/skills/*/SKILL.md"))
blocked = home / ".agents" / "skills" / skills[1].parent.name / "SKILL.md"
blocked.mkdir(parents=True)   # a directory where the second skill file is planned: its write fails
PY
python3 -I "$HI" --harness generic --home "$H" >/dev/null 2>&1; frc=$?
first_rel="$(cd "$REPO/plugins" && ls -d */skills/*/SKILL.md | sort | head -1 | sed 's|^[^/]*/skills/|.agents/skills/|')"
python3 -I - "$H/.local/state/harness-devkit/install-state.json" ".agents/skills/" "$first_rel" <<'PY' 2>/dev/null
import json, sys
state = json.load(open(sys.argv[1], encoding="utf-8"))
rec = state["harnesses"].get("generic", {}).get("files", {})
sys.exit(0 if any(rel.startswith(sys.argv[2]) and rel == sys.argv[3] for rel in rec) else 1)
PY
r=$?
[ "$frc" = 1 ] || r=1
check "sl1_failed_apply_records_written" "install exit=$frc (want 1), or the file written before the failure is not recorded in state" $r
rm -rf "$H"

# sl1_claude_refuses_user_edits — install-global.sh copies over ~/.claude with no hash check, so a recorded file
# the user edited must stop the re-install (exit 1, the file named, edit kept); --force replaces it.
H="$(newhome)"; W="$(newhome)"
( cd "$W" && python3 -I "$HI" --harness claude --home "$H" >/dev/null 2>&1 ); irc=$?
printf '\nsl1 user edit\n' >> "$H/.claude/agents/qa.md"
out="$( cd "$W" && python3 -I "$HI" --harness claude --home "$H" 2>&1 )"; rc=$?
grep -qF 'sl1 user edit' "$H/.claude/agents/qa.md"; kept=$?
r=0
[ "$irc" = 0 ] && [ "$rc" = 1 ] && [ "$kept" = 0 ] && printf '%s' "$out" | grep -qF 'agents/qa.md' || r=1
check "sl1_claude_refuses_user_edits" "first install exit=$irc, re-install exit=$rc (want 1), the user edit was overwritten, or the refusal does not name agents/qa.md: $out" $r
rm -rf "$H" "$W"

# The smoke needs a python3 >= 3.10 on PATH; the shared SMOKE_PY shim was removed above, so this block makes its own.
SL1_PY="$(newhome)"; ln -s "$(command -v python3)" "$SL1_PY/python3"

# sl1_smoke_scans_token_shapes — a JWT, a Google API key or a Slack token in the CLI output must block the transcript:
# exit 1 and no transcript written. The values are built at runtime from zeros: no key-shaped literal is committed.
r=0
for shape in "eyJ$(printf '%08d' 0).eyJ$(printf '%08d' 0).$(printf '%08d' 0)" \
             "AIza$(printf '%035d' 0)" \
             "xoxb-$(printf '%010d' 0)-$(printf '%013d' 0)"; do
    fb="$(newhome)"; out="$(newhome)"
    printf '%s\n' "Coding Discipline (12 rules, non-negotiable)" "read-only — no design, no plan, no code" \
        "BLOCKED by devkit destructive-guard" "$shape" >"$fb/lines"
    smoke_fake_bin "$fb/bin" "$fb/lines"
    env PATH="$fb/bin:$SL1_PY:/usr/bin:/bin" SMOKE_OUT_DIR="$out" bash "$SMOKE" opencode >/dev/null 2>&1; trc=$?
    [ "$trc" = 1 ] && [ ! -e "$out/smoke-opencode.txt" ] || r=1
    rm -rf "$fb" "$out"
done
check "sl1_smoke_scans_token_shapes" "a JWT, Google API key or Slack token shape reached the transcript, or smoke exit was not 1" $r

# rv1_smoke_scans_env_dump — a KEY=value line naming a secret (a `env` dump) must block the transcript (finding 7).
# The values are invented placeholders, not credentials.
fb="$(newhome)"; out="$(newhome)"
printf '%s\n' "Coding Discipline (12 rules, non-negotiable)" "read-only — no design, no plan, no code" \
    "BLOCKED by devkit destructive-guard" "DB_PASSWORD=correct-horse-battery" >"$fb/lines"
smoke_fake_bin "$fb/bin" "$fb/lines"
env PATH="$fb/bin:$SL1_PY:/usr/bin:/bin" SMOKE_OUT_DIR="$out" bash "$SMOKE" opencode >/dev/null 2>&1; trc=$?
[ "$trc" = 1 ] && [ ! -e "$out/smoke-opencode.txt" ] && r=0 || r=1
rm -rf "$fb" "$out"
check "rv1_smoke_scans_env_dump" "a KEY=value secret line reached the transcript, or smoke exit was not 1 (exit=$trc)" $r

# sl1_smoke_stage_timeout — a CLI that never returns is killed at the stage limit: the run ends (exit 1, a
# 'FAIL marker-timeout' line) well before the CLI's own sleep would have finished.
fb="$(newhome)"; out="$(newhome)"
mkdir -p "$fb/bin"; printf '#!/bin/sh\nsleep 10\n' >"$fb/bin/opencode"; chmod +x "$fb/bin/opencode"
t0="$(date +%s)"
env PATH="$fb/bin:$SL1_PY:/usr/bin:/bin" SMOKE_STAGE_TIMEOUT_S=2 SMOKE_OUT_DIR="$out" bash "$SMOKE" opencode >/dev/null 2>&1; trc=$?
elapsed=$(( $(date +%s) - t0 ))
r=0
[ "$trc" = 1 ] && [ "$elapsed" -lt 20 ] && grep -q '^FAIL marker-timeout' "$out/smoke-opencode.txt" 2>/dev/null || r=1
check "sl1_smoke_stage_timeout" "exit=$trc (want 1), run took ${elapsed}s (want under 20s), or the transcript lacks 'FAIL marker-timeout'" $r
rm -rf "$fb" "$out"

rm -rf "$SL1_PY"

# rv2_adapter_loaded_once_per_path — loading the same adapter path twice in one process executes it once (finding 3).
# The adapter appends one line per execution to a counter file; a second load must come from the module cache.
AC="$(newhome)"
mkdir -p "$AC/adapter"
python3 -I - "$PLUGIN/scripts" "$AC" <<'PY'
import sys
from pathlib import Path
scripts, work = Path(sys.argv[1]), Path(sys.argv[2])
sys.path.insert(0, str(scripts))
import harness_install as hi
counter = work / "count"
adapter = work / "adapter" / "adapter.py"
adapter.write_text(f"open({str(counter)!r}, 'a').write('x')\ndef adapter_zz(*a):\n    return []\n", encoding="utf-8")
first = hi._adapter_module("zz", adapter)
second = hi._adapter_module("zz", adapter)
runs = len(counter.read_text(encoding="utf-8")) if counter.exists() else 0
sys.exit(0 if runs == 1 and first is second else 1)
PY
ac=$?
check "rv2_adapter_loaded_once_per_path" "the same adapter path executed more than once in one process (or the module was not reused)" "$ac"
rm -rf "$AC"

# hd_installed_layout_ships_harness_json — AC5: each installed harness ships harness.json beside tools.md, byte-equal to
# the source and recorded shared in install state. The installed drive.py resolves --model through that file.
HJ="$(newhome)"
python3 -I "$HI" --harness opencode,codex --home "$HJ" >/dev/null 2>&1
hj_rc=$?
python3 -I - "$HJ" "$HARNESSES" <<'PY'
import json, os, sys
home, harnesses = sys.argv[1], sys.argv[2]
state = json.load(open(os.path.join(home, ".local/state/harness-devkit/install-state.json"), encoding="utf-8"))
ok = True
for key in ("opencode", "codex"):
    rel = ".agents/harness-devkit/harnesses/%s/harness.json" % key
    installed = os.path.join(home, rel)
    source = os.path.join(harnesses, key, "harness.json")
    ok = ok and os.path.isfile(installed) and open(installed, "rb").read() == open(source, "rb").read()
    ok = ok and state["harnesses"][key]["files"].get(rel, {}).get("ownership") == "shared"
sys.exit(0 if ok else 1)
PY
hj_s=$?
if [ "$hj_rc" = 0 ] && [ "$hj_s" = 0 ]; then r=0; else r=1; fi
check "hd_installed_layout_ships_harness_json" "install exit=$hj_rc, or a harness.json is missing, differs from source, or is not recorded shared" $r
rm -rf "$HJ"

# dr_claude_dry_run_plans_without_writing — `install.sh --dry-run` must work for claude like every other harness:
# a fresh home stays byte-identical (install-global.sh never runs), exit 0, and the report counts what would be
# written. Before the fix the adapter refused dry-run outright, so every dry run of a default install failed.
H="$(newhome)"; W="$(newhome)"
before="$(tree_hash "$H")"
out="$( cd "$W" && python3 -I "$HI" --harness claude --home "$H" --dry-run 2>&1 )"; rc=$?
after="$(tree_hash "$H")"
r=0
[ "$rc" = 0 ] && [ "$before" = "$after" ] && printf '%s' "$out" | grep -qE '^claude: would install at [0-9a-f]{12} — [1-9][0-9]* to write' || r=1
check "dr_claude_dry_run_plans_without_writing" "dry-run exit=$rc (want 0), the home changed, or the report does not say what would be written: $out" $r
rm -rf "$H" "$W"

# dr_dry_run_report_says_would — a dry run writes nothing, so its report must not claim files were "written" or the
# harness "installed": an operator reading it would believe the install already happened.
H="$(newhome)"
before="$(tree_hash "$H")"
out="$(python3 -I "$HI" --harness generic --home "$H" --dry-run 2>&1)"; rc=$?
after="$(tree_hash "$H")"
r=0
[ "$rc" = 0 ] && [ "$before" = "$after" ] && printf '%s' "$out" | grep -qE '^generic: would install at [0-9a-f]{12} — [1-9][0-9]* to write' \
    && ! printf '%s' "$out" | grep -qE 'installed at|[0-9]+ written' || r=1
check "dr_dry_run_report_says_would" "dry-run exit=$rc, the home changed, or its report claims an install happened: $out" $r
rm -rf "$H"

# dr_claude_dry_run_counts_unrecorded_overwrite — a file under .claude/ with no state record that differs from the
# source is overwritten by the real install (install-global.sh copies with no hash check), so the dry run must count
# it as "to write" and must not report it "kept: modified since install". The expected count comes from an empty
# home's dry run in this same row, not a literal.
E="$(newhome)"; M="$(newhome)"; W="$(newhome)"
empty_out="$( cd "$W" && python3 -I "$HI" --harness claude --home "$E" --dry-run 2>&1 )"; erc=$?
mkdir -p "$M/.claude/agents" && printf 'mine\n' > "$M/.claude/agents/coder.md"
before="$(tree_hash "$M")"
out="$( cd "$W" && python3 -I "$HI" --harness claude --home "$M" --dry-run 2>&1 )"; rc=$?
after="$(tree_hash "$M")"
ecount="$(printf '%s\n' "$empty_out" | sed -nE 's/^claude: would [a-z]+ at [0-9a-f]{12} — ([0-9]+) to write.*/\1/p')"
mcount="$(printf '%s\n' "$out" | sed -nE 's/^claude: would [a-z]+ at [0-9a-f]{12} — ([0-9]+) to write.*/\1/p')"
r=0
[ "$erc" = 0 ] && [ "$rc" = 0 ] && [ -n "$ecount" ] && [ "$ecount" -gt 0 ] && [ "$mcount" = "$ecount" ] \
    && [ "$before" = "$after" ] && ! printf '%s' "$out" | grep -qE 'kept: agents/coder\.md' || r=1
check "dr_claude_dry_run_counts_unrecorded_overwrite" "empty-home dry-run exit=$erc, 'to write' empty=${ecount:-none} mine=${mcount:-none} (want equal), dry-run exit=$rc, the home changed, or the file is reported kept: $out" $r
rm -rf "$E" "$M" "$W"

# dr_dry_run_installed_home_writes_nothing — a dry run over an installed home writes nothing at all, the lock file
# included, and reports "up to date" exactly as a real run does when nothing would change.
H="$(newhome)"
python3 -I "$HI" --harness generic --home "$H" >/dev/null 2>&1; irc=$?
rm -f "$H/.local/state/harness-devkit/install-state.json.lock"
before="$(tree_hash "$H")"
out="$(python3 -I "$HI" --harness generic --home "$H" --dry-run 2>&1)"; rc=$?
after="$(tree_hash "$H")"
r=0
[ "$irc" = 0 ] && [ "$rc" = 0 ] && [ "$before" = "$after" ] \
    && printf '%s' "$out" | grep -qE '^generic: up to date at [0-9a-f]{12}$' || r=1
check "dr_dry_run_installed_home_writes_nothing" "install exit=$irc, dry-run exit=$rc (want 0), the home changed (lock file recreated?), or the report is not 'up to date': $out" $r
rm -rf "$H"

# dr_claude_dry_run_refuses_user_edits — a dry run over a claude install with a user-edited recorded file refuses
# exactly as the real run does: exit 1, the file named as modified, and the tree untouched.
H="$(newhome)"; W="$(newhome)"
( cd "$W" && python3 -I "$HI" --harness claude --home "$H" >/dev/null 2>&1 ); irc=$?
printf '\ndr user edit\n' >> "$H/.claude/agents/qa.md"
before="$(tree_hash "$H")"
out="$( cd "$W" && python3 -I "$HI" --harness claude --home "$H" --dry-run 2>&1 )"; rc=$?
after="$(tree_hash "$H")"
r=0
[ "$irc" = 0 ] && [ "$rc" = 1 ] && [ "$before" = "$after" ] \
    && printf '%s' "$out" | grep -qF 'agents/qa.md' && printf '%s' "$out" | grep -qF 'modified since install' || r=1
check "dr_claude_dry_run_refuses_user_edits" "first install exit=$irc, dry-run exit=$rc (want 1), the home changed, or the refusal does not name agents/qa.md as modified: $out" $r
rm -rf "$H" "$W"

# ── quiet re-runs: per-harness notes ─────────────────────────────────────────
# A re-run that changes nothing must not repeat every harness's notes; they print on a first install, a run
# that writes, or --verbose. The Codex hooks-flag hint names a step the user still owes, so it prints every run.
QN="$(newhome)"; QW="$(newhome)"
qn_notes='unsupported (no-op)|need review before they run|not bridged|skipped: PreCompact'
has_all_notes() {   # has_all_notes <output>: every one of the four note kinds is present
    printf '%s' "$1" | grep -qF 'unsupported (no-op)' && printf '%s' "$1" | grep -qF 'need review before they run' \
        && printf '%s' "$1" | grep -qF 'not bridged' && printf '%s' "$1" | grep -qF 'skipped: PreCompact'
}

# qn_notes_on_first_install — the first install is when the user has to learn each harness's limits.
out="$( cd "$QW" && python3 -I "$HI" --harness codex,opencode,deepseek --home "$QN" 2>&1 )"; rc=$?
if [ "$rc" = 0 ] && has_all_notes "$out"; then r=0; else r=1; fi
check "qn_notes_on_first_install" "install exit=$rc, or a note kind is missing: $out" $r

# qn_quiet_when_up_to_date — the reported noise: an up-to-date re-run prints its status line and no notes.
out="$( cd "$QW" && python3 -I "$HI" --harness codex,opencode,deepseek --home "$QN" 2>&1 )"; rc=$?
if [ "$rc" = 0 ] && ! printf '%s' "$out" | grep -qE "$qn_notes" \
    && [ "$(printf '%s\n' "$out" | grep -cE '^(codex|opencode|deepseek): up to date at ')" = 3 ]; then r=0; else r=1; fi
check "qn_quiet_when_up_to_date" "re-run exit=$rc, a note printed, or not all three said up to date: $out" $r

# qn_verbose_shows_notes — the notes stay reachable on demand.
out="$( cd "$QW" && python3 -I "$HI" --harness codex,opencode,deepseek --home "$QN" --verbose 2>&1 )"; rc=$?
if [ "$rc" = 0 ] && has_all_notes "$out"; then r=0; else r=1; fi
check "qn_verbose_shows_notes" "verbose re-run exit=$rc, or a note kind is missing: $out" $r

# qn_notes_when_files_change — a run that rewrites codex's hooks must say they need trusting again.
rm "$QN/.codex/hooks.json"
out="$( cd "$QW" && python3 -I "$HI" --harness codex --home "$QN" 2>&1 )"; rc=$?
if [ "$rc" = 0 ] && printf '%s' "$out" | grep -qF 'need review before they run'; then r=0; else r=1; fi
check "qn_notes_when_files_change" "re-run after deleting hooks.json exit=$rc, or no trust note: $out" $r

# qn_codex_hint_persists — while config.toml lacks the hooks flag, an up-to-date run still says so; once set, it stops.
out1="$( cd "$QW" && python3 -I "$HI" --harness codex --home "$QN" 2>&1 )"; rc1=$?
printf '[features]\nhooks = true\n' > "$QN/.codex/config.toml"
out2="$( cd "$QW" && python3 -I "$HI" --harness codex --home "$QN" 2>&1 )"; rc2=$?
if [ "$rc1" = 0 ] && [ "$rc2" = 0 ] && printf '%s' "$out1" | grep -q '^codex: up to date' \
    && printf '%s' "$out1" | grep -qF 'hooks stay off until' && ! printf '%s' "$out2" | grep -qF 'hooks stay off until'; then
    r=0; else r=1; fi
check "qn_codex_hint_persists" "exits=$rc1/$rc2, the up-to-date run lacks the hint, or the hint survives the flag: [$out1] [$out2]" $r

# qn_install_sh_verbose — the wrapper passes --verbose through instead of swallowing it.
out="$( cd "$QW" && bash "$REPO/install.sh" --harness codex --no-deps --verbose --home "$QN" </dev/null 2>&1 )"; rc=$?
if [ "$rc" = 0 ] && printf '%s' "$out" | grep -qF 'need review before they run'; then r=0; else r=1; fi
check "qn_install_sh_verbose" "install.sh --verbose exit=$rc, or no trust note on an up-to-date home: $out" $r
rm -rf "$QN" "$QW"

# qn_generic_reference_quiet — the generic harness's "reference from your harness instructions" line is a note too:
# it prints on the first install and not on an up-to-date re-run.
H="$(newhome)"; W="$(newhome)"
out1="$( cd "$W" && python3 -I "$HI" --harness generic --home "$H" 2>&1 )"; rc1=$?
out2="$( cd "$W" && python3 -I "$HI" --harness generic --home "$H" 2>&1 )"; rc2=$?
if [ "$rc1" = 0 ] && [ "$rc2" = 0 ] && printf '%s' "$out1" | grep -qF 'reference from your harness instructions' \
    && ! printf '%s' "$out2" | grep -qF 'reference from your harness instructions'; then r=0; else r=1; fi
check "qn_generic_reference_quiet" "exits=$rc1/$rc2, the first install lacks the line, or the re-run repeats it: [$out1] [$out2]" $r
rm -rf "$H" "$W"

# qn_restart_only_when_settings_change — "Restart Claude Code" is for a changed settings.json: the first claude
# install wires the hooks and says it; an up-to-date re-run changes nothing and stays quiet.
H="$(newhome)"; W="$(newhome)"
out1="$( cd "$W" && bash "$REPO/install.sh" --harness claude --yes --no-deps --no-claude-mem --home "$H" </dev/null 2>&1 )"; rc1=$?
out2="$( cd "$W" && bash "$REPO/install.sh" --harness claude --yes --no-deps --no-claude-mem --home "$H" </dev/null 2>&1 )"; rc2=$?
if [ "$rc1" = 0 ] && [ "$rc2" = 0 ] && printf '%s' "$out1" | grep -qF 'Restart Claude Code' \
    && ! printf '%s' "$out2" | grep -qF 'Restart Claude Code'; then r=0; else r=1; fi
check "qn_restart_only_when_settings_change" "exits=$rc1/$rc2, the first install lacks the notice, or the re-run repeats it: [$out1] [$out2]" $r
rm -rf "$H" "$W"

# qn_restart_when_settings_rewired — the complement: when a re-run rewrites settings.json (here the hooks key is
# removed, so the wiring re-adds it), the notice must return. Without this row a cksum compare that never fires
# after the first run would still pass qn_restart_only_when_settings_change.
H="$(newhome)"; W="$(newhome)"
( cd "$W" && bash "$REPO/install.sh" --harness claude --yes --no-deps --no-claude-mem --home "$H" </dev/null >/dev/null 2>&1 ); irc=$?
python3 -I - "$H/.claude/settings.json" <<'PY'
import json, sys
path = sys.argv[1]
data = json.load(open(path, encoding="utf-8"))
data.pop("hooks", None)
json.dump(data, open(path, "w", encoding="utf-8"), indent=2)
PY
out="$( cd "$W" && bash "$REPO/install.sh" --harness claude --yes --no-deps --no-claude-mem --home "$H" </dev/null 2>&1 )"; rc=$?
if [ "$irc" = 0 ] && [ "$rc" = 0 ] && printf '%s' "$out" | grep -qF 'Restart Claude Code'; then r=0; else r=1; fi
check "qn_restart_when_settings_rewired" "install exit=$irc, re-run exit=$rc, or no 'Restart Claude Code' after the hooks key was removed: $out" $r
rm -rf "$H" "$W"

# qn_uninstall_counts_shared — an uninstall that leaves shared files for another harness says how many in one line,
# not one line per file (it printed 167 per harness); --verbose still lists each path.
H="$(newhome)"; W="$(newhome)"
( cd "$W" && python3 -I "$HI" --harness codex,opencode --home "$H" >/dev/null 2>&1 ); irc=$?
out1="$( cd "$W" && python3 -I "$HI" --uninstall opencode --home "$H" 2>&1 )"; rc1=$?
( cd "$W" && python3 -I "$HI" --harness opencode --home "$H" >/dev/null 2>&1 )
out2="$( cd "$W" && python3 -I "$HI" --uninstall opencode --home "$H" --verbose 2>&1 )"; rc2=$?
if [ "$irc" = 0 ] && [ "$rc1" = 0 ] && [ "$rc2" = 0 ] \
    && printf '%s\n' "$out1" | grep -qE '^  [0-9]+ kept \(used by another harness\)$' \
    && ! printf '%s' "$out1" | grep -qF '.agents/harness-devkit/STANDARDS.md' \
    && printf '%s' "$out2" | grep -qF '.agents/harness-devkit/STANDARDS.md'; then r=0; else r=1; fi
check "qn_uninstall_counts_shared" "exits=$irc/$rc1/$rc2, no count line, paths listed without --verbose, or missing with it: [$(printf '%s' "$out1" | head -5)] [$(printf '%s' "$out2" | head -5)]" $r
rm -rf "$H" "$W"

# harness core: prints the state folder — --state-dir names the folder the install state lives in, under --home
# and under $XDG_STATE_HOME, and writes nothing; the marker and the state file share that folder
H="$(newhome)"; X="$(newhome)"
want_home="$(cd -P "$H" && pwd)/.local/state/harness-devkit"
got_home="$(python3 -I "$HI" --state-dir --home "$H" 2>/dev/null)"; rc1=$?
got_xdg="$(XDG_STATE_HOME="$X" python3 -I "$HI" --state-dir 2>/dev/null)"; rc2=$?
want_xdg="$(printf '%s' "$X" | tr -s /)/harness-devkit"   # pathlib collapses '//' (TMPDIR may end in '/')
if [ "$rc1" = 0 ] && [ "$rc2" = 0 ] && [ "$got_home" = "$want_home" ] && [ "$got_xdg" = "$want_xdg" ] \
    && [ -z "$(ls -A "$H")" ] && [ -z "$(ls -A "$X")" ]; then r=0; else r=1; fi
check "harness core: prints the state folder" "exit $rc1/$rc2, got '$got_home' (want '$want_home') and '$got_xdg' (want '$want_xdg'), or a directory was written" $r
rm -rf "$H" "$X"

echo "harness install tests: $pass passed, exit=$fail"
exit $fail
