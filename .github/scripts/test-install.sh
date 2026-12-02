#!/usr/bin/env bash
# Behaviour tests for the machine bootstrap: install.sh and wire-claude-settings.py.
#
# Everything runs against a throwaway HOME, so no assertion depends on — or
# touches — the operator's real ~/.claude. The settings merge is the part worth
# testing hardest: it edits a file that holds the user's permissions and model
# config, and getting it wrong destroys work that is not recoverable from git.
set -u
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PLUGIN="$REPO/plugins/coding-pipeline"
WIRE="$PLUGIN/scripts/wire-claude-settings.py"
pass=0
fail=0

check() {   # check <name> <condition-description> <0|1 result>
    if [ "$3" = "0" ]; then pass=$((pass + 1)); else echo "FAIL: $1 — $2"; fail=1; fi
}

newhome() { mktemp -d "${TMPDIR:-/tmp}/devkit-test.XXXXXX"; }

hook_count() {  # how many entries reference a given script name
    python3 -c '
import json, sys
d = json.load(open(sys.argv[1]))
n = 0
for entries in d.get("hooks", {}).values():
    for e in entries:
        for h in e.get("hooks", []):
            if sys.argv[2] in h.get("command", ""):
                n += 1
print(n)' "$1" "$2"
}

# ── wire-claude-settings ─────────────────────────────────────────────────────

# creates_when_absent — a bare machine must end up with live hooks, not staged ones
H="$(newhome)"
python3 "$WIRE" "$PLUGIN" --home "$H" >/dev/null 2>&1
S="$H/.claude/settings.json"
[ -f "$S" ] && [ "$(hook_count "$S" env-guard.sh)" = "1" ] && [ "$(hook_count "$S" delivery-gate.sh)" = "1" ]
check "creates_when_absent" "settings.json missing or hooks absent" $?
rm -rf "$H"

# preserves_unrelated_keys — this file also holds permissions and model config
H="$(newhome)"; mkdir -p "$H/.claude"
cat > "$H/.claude/settings.json" <<'JSON'
{"model": "opus", "permissions": {"allow": ["Bash(ls:*)"]}, "env": {"FOO": "bar"}}
JSON
python3 "$WIRE" "$PLUGIN" --home "$H" >/dev/null 2>&1
python3 -c '
import json, sys
d = json.load(open(sys.argv[1]))
assert d.get("model") == "opus", "model lost"
assert d["permissions"]["allow"] == ["Bash(ls:*)"], "permissions lost"
assert d["env"]["FOO"] == "bar", "env lost"
assert d["hooks"], "hooks not written"
' "$H/.claude/settings.json" 2>/dev/null
check "preserves_unrelated_keys" "an unrelated top-level key was dropped" $?
rm -rf "$H"

# idempotent — re-running the installer is the normal case, not the exception
H="$(newhome)"
python3 "$WIRE" "$PLUGIN" --home "$H" >/dev/null 2>&1
python3 "$WIRE" "$PLUGIN" --home "$H" >/dev/null 2>&1
python3 "$WIRE" "$PLUGIN" --home "$H" >/dev/null 2>&1
[ "$(hook_count "$H/.claude/settings.json" env-guard.sh)" = "1" ]
check "idempotent" "env-guard duplicated after repeated runs" $?
rm -rf "$H"

# preserves_foreign_hooks — operators run RTK, caveman, and their own hooks here
H="$(newhome)"; mkdir -p "$H/.claude"
cat > "$H/.claude/settings.json" <<'JSON'
{"hooks": {"SessionStart": [{"hooks": [{"type": "command", "command": "bash ~/.claude/rtk/activate.sh"}]}]}}
JSON
python3 "$WIRE" "$PLUGIN" --home "$H" >/dev/null 2>&1
[ "$(hook_count "$H/.claude/settings.json" rtk/activate.sh)" = "1" ] &&
[ "$(hook_count "$H/.claude/settings.json" session-bootstrap.sh)" = "1" ]
check "preserves_foreign_hooks" "a non-devkit hook was removed" $?
rm -rf "$H"

# heals_stale_devkit_hook — the bmad_v6 -> coding-pipeline rename is exactly this case
H="$(newhome)"; mkdir -p "$H/.claude/hooks"
cat > "$H/.claude/settings.json" <<JSON
{"hooks": {"PreToolUse": [{"matcher": "Read", "hooks": [{"type": "command", "command": "bash $H/.claude/hooks/old-removed-guard.sh"}]}]}}
JSON
python3 "$WIRE" "$PLUGIN" --home "$H" >/dev/null 2>&1
[ "$(hook_count "$H/.claude/settings.json" old-removed-guard.sh)" = "0" ] &&
[ "$(hook_count "$H/.claude/settings.json" env-guard.sh)" = "1" ]
check "heals_stale_devkit_hook" "stale entry survived or replacement missing" $?
rm -rf "$H"

# aborts_on_invalid_json — never trade a broken file for a destroyed one
H="$(newhome)"; mkdir -p "$H/.claude"
printf '{ this is not json' > "$H/.claude/settings.json"
before="$(cksum < "$H/.claude/settings.json")"
python3 "$WIRE" "$PLUGIN" --home "$H" >/dev/null 2>&1
rc=$?
after="$(cksum < "$H/.claude/settings.json")"
[ "$rc" != "0" ] && [ "$before" = "$after" ]
check "aborts_on_invalid_json" "exited 0 or rewrote the malformed file" $?
rm -rf "$H"

# wire-claude-settings: sets autoCompactWindow 300000 when absent — the flat install must
# checkpoint before Claude Code compacts; hooks are still merged in the same write
H="$(newhome)"
python3 "$WIRE" "$PLUGIN" --home "$H" >/dev/null 2>&1
python3 -c '
import json, sys
d = json.load(open(sys.argv[1]))
assert d.get("autoCompactWindow") == 300000, "autoCompactWindow not 300000"
assert d.get("hooks"), "hooks not written"
' "$H/.claude/settings.json" 2>/dev/null
check "wire-settings: sets autoCompactWindow 300000 when absent" "key missing or not 300000, or hooks dropped" $?
rm -rf "$H"

# wire-claude-settings: keeps an existing autoCompactWindow — the user's own choice is never overwritten
H="$(newhome)"; mkdir -p "$H/.claude"
printf '{"autoCompactWindow": 500000}\n' > "$H/.claude/settings.json"
python3 "$WIRE" "$PLUGIN" --home "$H" >/dev/null 2>&1
python3 -c '
import json, sys
d = json.load(open(sys.argv[1]))
assert d.get("autoCompactWindow") == 500000, "existing autoCompactWindow overwritten"
' "$H/.claude/settings.json" 2>/dev/null
check "wire-settings: keeps an existing autoCompactWindow" "existing value 500000 was overwritten" $?
rm -rf "$H"

# ── install.sh helpers ───────────────────────────────────────────────────────
# shellcheck source=../../install.sh
DEVKIT_LIB_ONLY=1 . "$REPO/install.sh"
# install.sh sets -euo pipefail for its own run; sourcing leaks that into this
# shell, where a deliberately-failing assertion would abort the suite instead of
# being reported. Every check below inspects $? itself.
set +e +o pipefail

case "$(uname -s)" in
    Darwin) want_os=macos ;;
    Linux)  if grep -qi microsoft /proc/version 2>/dev/null; then want_os=wsl; else want_os=linux; fi ;;
    *)      want_os=unsupported ;;
esac
got_os="$(detect_os)"
[ "$got_os" = "$want_os" ]; rc=$?
# $? must be captured before building the message: a command substitution inside
# the message argument runs first and overwrites it.
check "detects_os" "detect_os returned $got_os, expected $want_os" "$rc"

pm="$(detect_pkg_manager)"
if [ "$pm" = "none" ]; then
    [ "$(uname -s)" = "Darwin" ] && ! command -v brew >/dev/null 2>&1
    check "detects_pkg_manager" "reported none while a manager is installed" $?
else
    command -v "$pm" >/dev/null 2>&1
    check "detects_pkg_manager" "reported '$pm' which is not on PATH" $?
fi

[ -n "$(detect_arch)" ]
check "detects_arch" "detect_arch returned empty" $?

# claude_mem_preflight — an optional third-party tool must never fail the install
FAKEBIN="$(newhome)"
printf '#!/bin/sh\nexit 0\n' > "$FAKEBIN/npx"; chmod +x "$FAKEBIN/npx"

mk_node() { printf '#!/bin/sh\necho %s\n' "$1" > "$FAKEBIN/node"; chmod +x "$FAKEBIN/node"; }

mk_node v20.12.0
( PATH="$FAKEBIN:$PATH"; claude_mem_preflight ) >/dev/null 2>&1
check "claude_mem_passes_on_node_20" "eligible machine was rejected" $?

mk_node v18.20.0
out="$( PATH="$FAKEBIN:$PATH"; claude_mem_preflight 2>&1 )"; rc=$?
[ "$rc" != "0" ] && printf '%s' "$out" | grep -qi 'node'
check "claude_mem_gated_on_node_major" "node 18 accepted, or reason did not mention node" $?

rm -f "$FAKEBIN/node"
# Asserts the specific reason, not merely a refusal: the version-parse branch also
# refuses when node is absent, so a looser assertion would pass with this guard
# deleted and the operator would get "could not read the version" instead of
# "not found" — a message that sends them debugging the wrong thing.
out="$( PATH="$FAKEBIN:/usr/bin:/bin"; claude_mem_preflight 2>&1 )"; rc=$?
[ "$rc" != "0" ] && printf '%s' "$out" | grep -q 'not found'
check "claude_mem_skipped_without_node" "passed, or reason was not 'not found'" $?

mk_node v20.12.0
out="$( PATH="$FAKEBIN:$PATH"; SKIP_CLAUDE_MEM=1; claude_mem_preflight 2>&1 )"; rc=$?
[ "$rc" != "0" ] && printf '%s' "$out" | grep -q 'no-claude-mem'
check "claude_mem_opt_out_flag" "--no-claude-mem did not suppress it" $?
rm -rf "$FAKEBIN"

# verify_wiring — the step that catches "every guard on disk, none referenced"
H="$(newhome)"
verify_wiring "$PLUGIN" "$H" >/dev/null 2>&1
[ "$?" != "0" ]
check "verify_wiring_fails_when_unwired" "reported success with no settings.json" $?
python3 "$WIRE" "$PLUGIN" --home "$H" >/dev/null 2>&1
verify_wiring "$PLUGIN" "$H" >/dev/null 2>&1
check "verify_wiring_passes_when_wired" "reported failure on a correctly wired home" $?
python3 - "$H/.claude/settings.json" <<'PYFIX'
import json, sys
d = json.load(open(sys.argv[1]))
for event in list(d.get("hooks", {})):
    d["hooks"][event] = [e for e in d["hooks"][event]
                         if not any("destructive-guard.sh" in h.get("command", "")
                                    for h in e.get("hooks", []))]
json.dump(d, open(sys.argv[1], "w"), indent=2)
PYFIX
verify_wiring "$PLUGIN" "$H" >/dev/null 2>&1
[ "$?" != "0" ]
check "verify_wiring_catches_missing_hook" "passed with destructive-guard unreferenced" $?
rm -rf "$H"

# test_install_agent_wired_hook_exempt — a guard wired only by an agent's frontmatter
# `hooks:` block is not missing from settings.json; a hook that nothing references is.
# Synthetic plugin, so the assertion does not depend on the real hook set.
P="$(newhome)"; H="$(newhome)"
mkdir -p "$P/hooks" "$P/agents" "$H/.claude"
printf '#!/bin/bash\n' > "$P/hooks/agent-only-guard.sh"
printf '#!/bin/bash\n' > "$P/hooks/orphan-guard.sh"
printf '#!/bin/bash\n' > "$P/hooks/comment-only-guard.sh"
cat > "$P/agents/fake.md" <<'MD'
---
name: fake
tools: Read
hooks:
  # hooks/comment-only-guard.sh is only named in this comment, never wired
  PreToolUse:
    - matcher: Bash
      hooks:
        - type: command
          command: bash "$HOME/.claude/hooks/agent-only-guard.sh"
---
Body text mentioning hooks/orphan-guard.sh does not wire it.
MD
printf '{}\n' > "$H/.claude/settings.json"
out="$(verify_wiring "$P" "$H" 2>&1)"
printf '%s' "$out" | grep -q 'orphan-guard.sh' && printf '%s' "$out" | grep -q 'comment-only-guard.sh' && ! printf '%s' "$out" | grep -q 'agent-only-guard.sh'
check "test_install_agent_wired_hook_exempt" "agent-wired guard reported missing, or unreferenced hook not reported" $?
rm -rf "$P" "$H"

# ── install.sh end to end, against a throwaway HOME ──────────────────────────
# cd out of the repo first: install-global.sh wires git hooks into the *current*
# repo, and a test must not modify the tree it is testing.
H="$(newhome)"
WORK="$(newhome)"

# check_mode_no_mutation — --check is the "tell me before you touch anything" path
( cd "$WORK" && bash "$REPO/install.sh" --check --home "$H" ) >/dev/null 2>&1
rc=$?
[ "$rc" = "0" ] && [ ! -d "$H/.claude" ]
check "check_mode_no_mutation" "--check exited $rc or created $H/.claude" $?

# records_version_state — this is what makes the next run cheap
out="$( cd "$WORK" && bash "$REPO/install.sh" --yes --no-deps --home "$H" 2>&1 )"
state="$H/.claude/devkit/install-state.json"
repo_sha="$(git -C "$REPO" rev-parse HEAD)"
[ -f "$state" ] && [ "$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1]))["commit"])' "$state")" = "$repo_sha" ]
check "records_version_state" "state file missing or holds the wrong commit" $?

# the install must also have produced a live, wired settings.json
[ "$(hook_count "$H/.claude/settings.json" destructive-guard.sh)" = "1" ]
check "wires_hooks_end_to_end" "destructive-guard not wired after a full install" $?

# installs_gate_filter_hook — a flat install must get the Bash rewrite hook, under the Bash matcher
GFH="$(newhome)"   # own home: $H is still the install home the detects_up_to_date case reads
python3 "$WIRE" "$PLUGIN" --home "$GFH" >/dev/null 2>&1
python3 -c '
import json, sys
d = json.load(open(sys.argv[1]))
hit = [g for g in d.get("hooks", {}).get("PreToolUse", [])
       if g.get("matcher") == "Bash" and any("gate-filter.sh" in h.get("command", "") for h in g.get("hooks", []))]
assert hit, "no PreToolUse Bash entry for gate-filter.sh"
' "$GFH/.claude/settings.json" 2>/dev/null
check "installs_gate_filter_hook" "fresh install has no PreToolUse Bash entry for gate-filter.sh" $?
rm -rf "$GFH"

# git-hooks install: copies go-test-name.sh — pre-commit calls it beside the hook; without the copy
# the Go test naming gate is silently absent in every repo the installer touched.
GTN="$(newhome)"; mkdir -p "$GTN/repo"
( cd "$GTN/repo" && git init -q && bash "$PLUGIN/git-hooks/install.sh" ) >/dev/null 2>&1
[ -x "$GTN/repo/.git/hooks/go-test-name.sh" ]
check "git-hooks install: copies go-test-name.sh" "go-test-name.sh not copied executable beside the hooks" $?
rm -rf "$GTN"

# installs_go_test_guard_hook — a flat install must get the Write guard and the staged shared script
GTG="$(newhome)"; GTGW="$(newhome)"
( cd "$GTGW" && HOME="$GTG" bash "$PLUGIN/scripts/install-global.sh" ) >/dev/null 2>&1
python3 -c '
import json, sys
d = json.load(open(sys.argv[1]))
hit = [g for g in d.get("hooks", {}).get("PreToolUse", [])
       if g.get("matcher") == "Write" and any("go-test-name-guard.sh" in h.get("command", "") for h in g.get("hooks", []))]
assert hit, "no PreToolUse Write entry for go-test-name-guard.sh"
' "$GTG/.claude/settings.json" 2>/dev/null
wired=$?
[ "$wired" = 0 ] && [ -f "$GTG/.claude/git-hooks/go-test-name.sh" ]
check "installs_go_test_guard_hook" "fresh install lacks the Write entry for go-test-name-guard.sh or the staged go-test-name.sh" $?
rm -rf "$GTG" "$GTGW"

# wires tasks-state-guard — a flat install must wire the Write/Edit guard exactly once
TSG="$(newhome)"; TSGW="$(newhome)"
( cd "$TSGW" && HOME="$TSG" bash "$PLUGIN/scripts/install-global.sh" ) >/dev/null 2>&1
[ "$(hook_count "$TSG/.claude/settings.json" tasks-state-guard.sh)" = "1" ]
check "install: wires tasks-state-guard" "flat install does not wire tasks-state-guard.sh exactly once" $?
rm -rf "$TSG" "$TSGW"

# detects_up_to_date — second run recognises the commit it already installed
out2="$( cd "$WORK" && bash "$REPO/install.sh" --yes --no-deps --home "$H" 2>&1 )"
printf '%s' "$out2" | grep -q "up to date"
check "detects_up_to_date" "second run did not report an up-to-date install" $?

rm -rf "$H" "$WORK"

# ignores_stray_git_hooks_dirs — a gitignored __pycache__ beside dup-attribution.py
# appears the first time anyone runs py_compile. cp on a directory exits non-zero,
# set -e aborted the install there, and every step after it (settings wiring
# included) silently never ran. Runs against a copy: the test must not touch the tree.
H="$(newhome)"; WORK="$(newhome)"; SRC="$(newhome)"
cp -R "$REPO/plugins" "$SRC/"
mkdir -p "$SRC/plugins/coding-pipeline/git-hooks/__pycache__"
( cd "$WORK" && HOME="$H" bash "$SRC/plugins/coding-pipeline/scripts/install-global.sh" ) >/dev/null 2>&1
rc=$?
[ "$rc" = "0" ] && [ -f "$H/.claude/git-hooks/pre-push" ] && [ ! -e "$H/.claude/git-hooks/__pycache__" ]
check "ignores_stray_git_hooks_dirs" "install exited $rc or staged the stray directory" $?
rm -rf "$H" "$WORK" "$SRC"

# stages_sensor_scripts — skills and agents run scripts/verify/*, estimate-run.py and harness-metrics.py;
# a flat install that omits them leaves /code and /validate-code citing paths that do not
# exist. break-run.sh must also find its sibling diff-lib.sh from the staged copy.
H="$(newhome)"; WORK="$(newhome)"
( cd "$WORK" && HOME="$H" bash "$PLUGIN/scripts/install-global.sh" ) >/dev/null 2>&1
D="$H/.claude/devkit/scripts"
[ -x "$D/verify/break-run.sh" ] && [ -x "$D/verify/verdict.sh" ] && [ -f "$D/verify/diff-lib.sh" ] \
    && [ -x "$D/estimate-run.py" ] && [ -x "$D/harness-metrics.py" ] && [ -x "$D/headless.py" ] \
    && [ -x "$D/tasks_state.py" ]
check "stages_sensor_scripts" "verify/*.sh, estimate-run.py, harness-metrics.py, headless.py or tasks_state.py missing or not executable under ~/.claude/devkit/scripts" $?
rm -rf "$H" "$WORK"

# installs_drive_scripts — the driver is the one entry point that runs /code, /validate-code and
# /review-code unattended; a flat install must stage drive.py executable beside the headless.py
# it imports, or the documented command has nothing to run.
H="$(newhome)"; WORK="$(newhome)"
( cd "$WORK" && HOME="$H" bash "$PLUGIN/scripts/install-global.sh" ) >/dev/null 2>&1
rc=$?
D="$H/.claude/devkit/scripts"
[ "$rc" = 0 ] && [ -x "$D/drive.py" ] && [ -f "$D/headless.py" ]
check "installs_drive_scripts" "install exited $rc, or drive.py is not executable / headless.py is missing under ~/.claude/devkit/scripts" $?
rm -rf "$H" "$WORK"

# ships symbol index, not bench — /map runs symbol-index.py on flat installs, so it ships executable;
# bench.py and bench/ are a maintainer tool for a devkit checkout and must never reach a flat install.
H="$(newhome)"; WORK="$(newhome)"
( cd "$WORK" && HOME="$H" bash "$PLUGIN/scripts/install-global.sh" ) >/dev/null 2>&1
rc=$?
D="$H/.claude/devkit/scripts"
[ "$rc" = 0 ] && [ -x "$D/symbol-index.py" ] && [ ! -e "$D/bench.py" ] && [ ! -e "$H/.claude/devkit/bench" ]
check "install: ships symbol index, not bench" "install exited $rc, or symbol-index.py is not executable, or bench.py / bench/ was staged under ~/.claude/devkit" $?
rm -rf "$H" "$WORK"

# retires_devkit_files — an upgrade from a 2.x flat install must not leave the retired
# auto-invoked pipeline live beside 3.x: install-global.sh only adds and updates same-named
# files, so a removed skill, agent or hook survives unless the installer acts on it. The names
# are generic (architect, pm, task), so a name match alone proves nothing: only a file whose
# bytes match a version the devkit shipped is the devkit's, and even that is moved to
# ~/.claude/devkit/retired/<ts>/ — never deleted, so nothing is unrecoverable.
V2=6d8fa54
H="$(newhome)"; WORK="$(newhome)"
mkdir -p "$H/.claude/skills/multi-agent/references" "$H/.claude/skills/my-skill" "$H/.claude/agents" "$H/.claude/hooks"
git -C "$REPO" show "$V2:plugins/coding-pipeline/skills/multi-agent/SKILL.md" > "$H/.claude/skills/multi-agent/SKILL.md"
printf 'loop\n' > "$H/.claude/skills/multi-agent/references/loop.md"
git -C "$REPO" show "$V2:plugins/coding-pipeline/skills/bug-fix/SKILL.md" > "$H/.claude/skills/bug-fix.md"
printf -- '---\nname: my-skill\n---\n' > "$H/.claude/skills/my-skill/SKILL.md"
git -C "$REPO" show "$V2:plugins/coding-pipeline/agents/architect.md" > "$H/.claude/agents/architect.md"
git -C "$REPO" show "$V2:plugins/coding-pipeline/agents/orchestrator.md" > "$H/.claude/agents/orchestrator.md"
printf 'mine\n' > "$H/.claude/agents/my-agent.md"
git -C "$REPO" show "$V2:plugins/coding-pipeline/hooks/orchestrator-bash-guard.sh" > "$H/.claude/hooks/orchestrator-bash-guard.sh"
printf '#!/bin/sh\n' > "$H/.claude/hooks/my-hook.sh"
cat > "$H/.claude/settings.json" <<JSON
{"hooks": {"PreToolUse": [{"matcher": "Bash", "hooks": [{"type": "command", "command": "bash $H/.claude/hooks/orchestrator-bash-guard.sh"}]}]}}
JSON
out=$( cd "$WORK" && HOME="$H" bash "$PLUGIN/scripts/install-global.sh" 2>&1 )
R=$(ls -d "$H/.claude/devkit/retired/"*/ 2>/dev/null | head -1)
[ ! -e "$H/.claude/skills/multi-agent" ] && [ ! -e "$H/.claude/skills/bug-fix.md" ] \
    && [ ! -e "$H/.claude/agents/architect.md" ] && [ ! -e "$H/.claude/agents/orchestrator.md" ] \
    && [ ! -e "$H/.claude/hooks/orchestrator-bash-guard.sh" ]
check "retires_devkit_files_out_of_live_paths" "a 2.x devkit skill, agent or hook is still live after the install" $?
[ -n "$R" ] \
    && git -C "$REPO" show "$V2:plugins/coding-pipeline/agents/architect.md" | cmp -s - "$R/agents/architect.md" \
    && git -C "$REPO" show "$V2:plugins/coding-pipeline/skills/multi-agent/SKILL.md" | cmp -s - "$R/skills/multi-agent/SKILL.md" \
    && [ "$(cat "$R/skills/multi-agent/references/loop.md" 2>/dev/null)" = "loop" ] \
    && [ -f "$R/skills/bug-fix.md" ] && [ -f "$R/hooks/orchestrator-bash-guard.sh" ]
check "retires_devkit_files_preserved_byte_for_byte" "a retired file is missing from devkit/retired/<ts>/ or its bytes changed" $?
case "$R" in *"/devkit/retired/"[0-9]*T[0-9]*Z/) rc=0 ;; *) rc=1 ;; esac
check "retires_devkit_files_into_utc_timestamp_dir" "retired dir is not devkit/retired/<UTC timestamp>/: '$R'" $rc
[ -f "$H/.claude/skills/my-skill/SKILL.md" ] && [ -f "$H/.claude/agents/my-agent.md" ] && [ -f "$H/.claude/hooks/my-hook.sh" ]
check "retires_devkit_files_keeps_user_files" "a user's own skill, agent or hook was moved or removed" $?
case "$out" in *"moved retired skills/multi-agent"*"$R"*) rc=0 ;; *) rc=1 ;; esac
case "$out" in *"moved retired agents/architect.md"*) ;; *) rc=1 ;; esac
check "retires_devkit_files_prints_each_with_destination" "a move or its destination was not printed" $rc
[ "$(hook_count "$H/.claude/settings.json" orchestrator-bash-guard.sh)" = "0" ]
check "retires_devkit_files_unwires_hook" "settings.json still wires orchestrator-bash-guard.sh" $?
# rerun_is_idempotent — a second run finds nothing of the devkit's left: no new retired dir,
# and what the first run moved is still there.
out2=$( cd "$WORK" && HOME="$H" bash "$PLUGIN/scripts/install-global.sh" 2>&1 )
[ "$(ls -d "$H/.claude/devkit/retired/"*/ 2>/dev/null | wc -l | tr -d ' ')" = "1" ] && [ -f "$R/agents/architect.md" ] \
    && [ -f "$H/.claude/skills/my-skill/SKILL.md" ]
check "retires_devkit_files_rerun_idempotent" "a rerun created another retired dir or lost a retired file" $?
case "$out2" in *"moved retired"*) rc=1 ;; *) rc=0 ;; esac
check "retires_devkit_files_rerun_moves_nothing" "a rerun reported a move" $rc
rm -rf "$H" "$WORK"

# keeps_user_file_with_retired_name — a user's own agents/architect.md or skills/task/ shares
# a retired name but not the devkit's bytes: it stays exactly where it is, and the installer
# says so instead of acting silently.
H="$(newhome)"; WORK="$(newhome)"
mkdir -p "$H/.claude/agents" "$H/.claude/skills/task"
printf -- '---\nname: architect\ndescription: my own architect\n---\nmine\n' > "$H/.claude/agents/architect.md"
printf -- '---\nname: task\n---\nmy task skill\n' > "$H/.claude/skills/task/SKILL.md"
out=$( cd "$WORK" && HOME="$H" bash "$PLUGIN/scripts/install-global.sh" 2>&1 )
[ "$(cat "$H/.claude/agents/architect.md")" = "$(printf -- '---\nname: architect\ndescription: my own architect\n---\nmine')" ] \
    && [ -f "$H/.claude/skills/task/SKILL.md" ] && [ ! -e "$H/.claude/devkit/retired" ]
check "keeps_user_file_with_retired_name" "a user's own file with a retired name was moved or changed" $?
case "$out" in *"kept (not the devkit's): $H/.claude/agents/architect.md"*) rc=0 ;; *) rc=1 ;; esac
case "$out" in *"kept (not the devkit's): $H/.claude/skills/task"*) ;; *) rc=1 ;; esac
check "keeps_user_file_with_retired_name_prints_kept" "the kept file was not reported" $rc
rm -rf "$H" "$WORK"

echo "install tests: $pass passed, exit=$fail"
exit $fail
