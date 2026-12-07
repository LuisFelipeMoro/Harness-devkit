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
out="$( cd "$WORK" && bash "$REPO/install.sh" --harness claude --yes --no-deps --home "$H" 2>&1 )"
state="$H/.local/state/harness-devkit/install-state.json"
repo_sha="$(git -C "$REPO" rev-parse HEAD)"
[ -f "$state" ] && [ "$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1]))["harnesses"]["claude"]["commit"])' "$state")" = "$repo_sha" ]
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

# registers the read guard once — a fresh flat install run twice must not duplicate it
RGI="$(newhome)"; RGIW="$(newhome)"
( cd "$RGIW" && HOME="$RGI" bash "$PLUGIN/scripts/install-global.sh" ) >/dev/null 2>&1
( cd "$RGIW" && HOME="$RGI" bash "$PLUGIN/scripts/install-global.sh" ) >/dev/null 2>&1
[ "$(hook_count "$RGI/.claude/settings.json" read-guard.sh)" = "1" ]
check "install: the read guard is registered once" "flat install run twice does not wire read-guard.sh exactly once" $?
rm -rf "$RGI" "$RGIW"

# detects_up_to_date — second run recognises the commit it already installed
out2="$( cd "$WORK" && bash "$REPO/install.sh" --harness claude --yes --no-deps --home "$H" 2>&1 )"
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

# install: ships the security-audit skill — the renamed skill must reach a flat install under its new name
H="$(newhome)"; WORK="$(newhome)"
( cd "$WORK" && HOME="$H" bash "$PLUGIN/scripts/install-global.sh" ) >/dev/null 2>&1
rc=$?
[ "$rc" = 0 ] && grep -q '^name: security-audit$' "$H/.claude/skills/security-audit/SKILL.md" 2>/dev/null
check "install: ships the security-audit skill" "install exited $rc, or ~/.claude/skills/security-audit/SKILL.md lacks name: security-audit" $?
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

# install: the installer runs without a retired-file step — a fresh full install exits 0 and
# leaves no devkit/retired directory and no retired-2x.sha256 manifest anywhere under the home.
H="$(newhome)"; WORK="$(newhome)"
( cd "$WORK" && HOME="$H" bash "$PLUGIN/scripts/install-global.sh" ) >/dev/null 2>&1
rc=$?
[ "$rc" = 0 ] && [ ! -e "$H/.claude/devkit/retired" ] && [ -z "$(find "$H" -name 'retired-2x.sha256' -print -quit)" ]
check "install: the installer runs without a retired-file step" "install exited $rc, or devkit/retired exists, or retired-2x.sha256 is under the home" $?
rm -rf "$H" "$WORK"

# claude_adapter_preserves_v4_behaviour — the core entry point drives the same v4 install: the Claude
# adapter runs install-global.sh, so settings wiring and the staged devkit must hold through it too.
H="$(newhome)"; WORK="$(newhome)"
( cd "$WORK" && python3 -I "$PLUGIN/scripts/harness_install.py" --harness claude --home "$H" ) >/dev/null 2>&1
rc=$?
[ "$rc" = 0 ] && [ "$(hook_count "$H/.claude/settings.json" destructive-guard.sh)" = "1" ] \
    && [ -x "$H/.claude/devkit/scripts/drive.py" ] && [ -f "$H/.claude/skills/security-audit/SKILL.md" ]
check "claude_adapter_preserves_v4_behaviour" "harness_install.py --harness claude exited $rc, or left settings.json unwired, or did not stage the v4 devkit tree" $?
rm -rf "$H" "$WORK"

# claude_include_line_managed — exactly one devkit include line; a stale devkit/CLAUDE.md line is
# replaced in place, and the user's own lines are kept in their order.
H="$(newhome)"; WORK="$(newhome)"; mkdir -p "$H/.claude"
printf '# my rules\n@~/.claude/devkit/CLAUDE.md\nkeep this line\n' > "$H/.claude/CLAUDE.md"
( cd "$WORK" && HOME="$H" bash "$PLUGIN/scripts/install-global.sh" ) >/dev/null 2>&1
rc=$?
C="$H/.claude/CLAUDE.md"
[ "$rc" = 0 ] && [ "$(grep -cxF '@~/.claude/devkit/STANDARDS.md' "$C")" = "1" ] \
    && [ "$(grep -c '@~/.claude/devkit/CLAUDE.md' "$C")" = "0" ] \
    && [ "$(sed -n 1p "$C")" = "# my rules" ] && [ "$(sed -n 3p "$C")" = "keep this line" ]
check "claude_include_line_managed" "install exited $rc, or CLAUDE.md lacks exactly one @~/.claude/devkit/STANDARDS.md, or dropped the stale line's neighbours" $?
rm -rf "$H" "$WORK"

# claude_uninstall_removes_settings_entries — harness_install.py --uninstall claude drives the Claude adapter's
# uninstall hook: every devkit hook entry leaves settings.json, the foreign hook and the model key stay, and the
# @include line leaves CLAUDE.md while the user's other lines stay in order.
H="$(newhome)"; WORK="$(newhome)"; mkdir -p "$H/.claude"
cat > "$H/.claude/settings.json" <<'JSON'
{"model": "opus", "hooks": {"SessionStart": [{"hooks": [{"type": "command", "command": "bash ~/.claude/rtk/activate.sh"}]}]}}
JSON
printf '# my rules\nkeep this line\n' > "$H/.claude/CLAUDE.md"
( cd "$WORK" && python3 -I "$PLUGIN/scripts/harness_install.py" --harness claude --home "$H" ) >/dev/null 2>&1
irc=$?
wired="$(hook_count "$H/.claude/settings.json" destructive-guard.sh)"
( cd "$WORK" && python3 -I "$PLUGIN/scripts/harness_install.py" --uninstall claude --home "$H" ) >/dev/null 2>&1
rc=$?
python3 -c '
import json, sys
home = sys.argv[2]
d = json.load(open(sys.argv[1]))
assert d.get("model") == "opus", "model lost"
commands = [h.get("command", "") for event in d.get("hooks", {}).values() for e in event for h in e.get("hooks", [])]
assert any("rtk/activate.sh" in c for c in commands), "foreign hook lost"
assert not any(home + "/.claude/hooks/" in c for c in commands), "devkit entry left"
' "$H/.claude/settings.json" "$H" 2>/dev/null
py=$?
C="$H/.claude/CLAUDE.md"
inc="$(grep -c '^@~/.claude/devkit/STANDARDS.md$' "$C" 2>/dev/null)"
[ "$irc" = 0 ] && [ "$wired" = "1" ] && [ "$rc" = 0 ] && [ "$py" = 0 ] && [ "$inc" = "0" ] \
    && [ "$(grep -cxF '# my rules' "$C")" = "1" ] && [ "$(grep -cxF 'keep this line' "$C")" = "1" ]
check "claude_uninstall_removes_settings_entries" "install exited $irc (wired=$wired), uninstall exited $rc, or settings.json lost a foreign key/hook or kept a devkit entry, or CLAUDE.md kept the include line or lost a user line" $?
rm -rf "$H" "$WORK"

# ── install.sh harness flags: validation and detection (T3a) ─────────────────
# shadow_path <dir> <name>...: a bin dir with a symlink to every executable on PATH except the named ones,
# so a row can hide a harness CLI or jscpd that is installed on the machine running the suite.
shadow_path() {
    local dir="$1" d f n x skip
    shift
    mkdir -p "$dir"
    for d in $(printf '%s' "$PATH" | tr ':' ' '); do
        [ -d "$d" ] || continue
        for f in "$d"/*; do
            [ -f "$f" ] && [ -x "$f" ] || continue
            n="${f##*/}"
            skip=0
            for x in "$@"; do [ "$n" = "$x" ] && skip=1; done
            [ "$skip" = 1 ] && continue
            [ -e "$dir/$n" ] || ln -s "$f" "$dir/$n"
        done
    done
}
SHADOW_ROOT="$(newhome)"
SHADOW="$SHADOW_ROOT/bin"
shadow_path "$SHADOW" claude codex opencode dsh jscpd npm npx brew apt-get dnf yum pacman zypper apk sudo

# parse_keys_unknown_exits_2 — a typo must not half-install: exit 2, the valid keys are named, nothing is written
H="$(newhome)"; WORK="$(newhome)"
out="$( cd "$WORK" && bash "$REPO/install.sh" --harness claud --home "$H" 2>&1 )"; rc=$?
[ "$rc" = 2 ] && printf '%s' "$out" | grep -q 'valid keys: .*claude' && [ -z "$(ls -A "$H")" ]
check "parse_keys_unknown_exits_2" "exit=$rc, no valid-keys listing, or the home was written: $out" $?
rm -rf "$H" "$WORK"

# harness_and_all_conflict — --harness and --all name two different intents; exit 2 before any write
H="$(newhome)"; WORK="$(newhome)"
out="$( cd "$WORK" && bash "$REPO/install.sh" --harness claude --all --home "$H" 2>&1 )"; rc=$?
[ "$rc" = 2 ] && printf '%s' "$out" | grep -q 'use one of' && [ -z "$(ls -A "$H")" ]
check "harness_and_all_conflict" "exit=$rc, no 'use one of' message, or the home was written: $out" $?
rm -rf "$H" "$WORK"

# none_detected_exits_2 — with no harness CLI on PATH and no flag, the default is nothing to install: exit 2 naming --harness
H="$(newhome)"; WORK="$(newhome)"
out="$( cd "$WORK" && PATH="$SHADOW" "$BASH" "$REPO/install.sh" --yes --home "$H" 2>&1 )"; rc=$?
[ "$rc" = 2 ] && printf '%s' "$out" | grep -q -- '--harness' && [ -z "$(ls -A "$H")" ]
check "none_detected_exits_2" "exit=$rc, no '--harness' hint, or the home was written: $out" $?
rm -rf "$H" "$WORK"

# dsh_profile_rejects_traversal — a profile name is a path segment; ../x must not reach the filesystem
H="$(newhome)"; WORK="$(newhome)"
out="$( cd "$WORK" && bash "$REPO/install.sh" --harness generic --dsh-profile ../x --home "$H" 2>&1 )"; rc=$?
[ "$rc" = 2 ] && [ -z "$(ls -A "$H")" ]
check "dsh_profile_rejects_traversal" "exit=$rc or the home was written: $out" $?
rm -rf "$H" "$WORK"

# home_dotdot_rejected — a --home carrying a '..' segment is refused before any write
H="$(newhome)"; WORK="$(newhome)"
out="$( cd "$WORK" && bash "$REPO/install.sh" --harness generic --home "$H/../$(basename "$H")" 2>&1 )"; rc=$?
[ "$rc" = 2 ] && [ -z "$(ls -A "$H")" ]
check "home_dotdot_rejected" "exit=$rc or the home was written: $out" $?
rm -rf "$H" "$WORK"

# jscpd_installed_for_any_harness — the duplication gate is a gate on every harness, so jscpd is installed for generic too
H="$(newhome)"; WORK="$(newhome)"; FAKE="$(newhome)"; NPM_LOG="$FAKE/npm.log"
cat > "$FAKE/npm" <<SH
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$NPM_LOG"
SH
chmod +x "$FAKE/npm"
( cd "$WORK" && PATH="$FAKE:$SHADOW" "$BASH" "$REPO/install.sh" --harness generic --yes --home "$H" ) >/dev/null 2>&1; rc=$?
[ "$rc" = 0 ] && grep -qx 'install -g jscpd' "$NPM_LOG" 2>/dev/null
r=$?
check "jscpd_installed_for_any_harness" "exit=$rc, or fake npm was not called with 'install -g jscpd' (log: $(cat "$NPM_LOG" 2>/dev/null))" $r
rm -rf "$H" "$WORK" "$FAKE"

# Harness selection (T3b). Every run below sends stdin from /dev/null or a fixed answer, so a developer's
# terminal can never leave a prompt waiting; DEVKIT_FORCE_TTY=1 is the test-only seam for the multi-select.
state_keys() {   # state_keys <home>: the harness keys the install state records, sorted, comma-joined
    python3 -I -c '
import json, sys
print(",".join(sorted(json.load(open(sys.argv[1], encoding="utf-8"))["harnesses"])))' \
        "$1/.local/state/harness-devkit/install-state.json" 2>/dev/null
}

fake_bin() {   # fake_bin <dir> <name>...: executables that exit 0 and log nothing
    local d="$1" n; shift
    mkdir -p "$d"
    for n in "$@"; do printf '#!/bin/sh\nexit 0\n' > "$d/$n"; chmod +x "$d/$n"; done
}

# selection_installs_only_named — --harness codex installs codex and nothing another harness owns
H="$(newhome)"; WORK="$(newhome)"
( cd "$WORK" && PATH="$SHADOW" "$BASH" "$REPO/install.sh" --harness codex --no-deps --home "$H" ) </dev/null >/dev/null 2>&1; rc=$?
[ "$rc" = 0 ] && [ "$(state_keys "$H")" = codex ] && [ -f "$H/.codex/agents/qa.toml" ] \
    && [ ! -e "$H/.claude" ] && [ ! -e "$H/.config/opencode" ] && [ ! -e "$H/.dsh" ]
r=$?
check "selection_installs_only_named" "exit=$rc, state=$(state_keys "$H"), or a file outside codex's directories was written" $r
rm -rf "$H" "$WORK"

# all_installs_every_harness — --all records all five keys, and each harness's marker file exists
H="$(newhome)"; WORK="$(newhome)"; FAKE="$(newhome)"
fake_bin "$FAKE" claude codex opencode dsh
( cd "$WORK" && PATH="$FAKE:$SHADOW" "$BASH" "$REPO/install.sh" --all --no-deps --home "$H" ) </dev/null >/dev/null 2>&1; rc=$?
[ "$rc" = 0 ] && [ "$(state_keys "$H")" = claude,codex,deepseek,generic,opencode ] \
    && [ -f "$H/.claude/CLAUDE.md" ] && [ -f "$H/.codex/agents/qa.toml" ] \
    && [ -f "$H/.config/opencode/plugins/harness-devkit.js" ] && [ -f "$H/.dsh/AGENTS.md" ] \
    && [ -f "$H/.agents/harness-devkit/STANDARDS.md" ]
r=$?
check "all_installs_every_harness" "exit=$rc, state=$(state_keys "$H"), or a harness marker file is missing" $r
rm -rf "$H" "$WORK" "$FAKE"

# detect_default_noninteractive — with --yes and no flag, the default is what is on PATH: only opencode here
H="$(newhome)"; WORK="$(newhome)"; FAKE="$(newhome)"
fake_bin "$FAKE" opencode
( cd "$WORK" && PATH="$FAKE:$SHADOW" "$BASH" "$REPO/install.sh" --yes --no-deps --home "$H" ) </dev/null >/dev/null 2>&1; rc=$?
[ "$rc" = 0 ] && [ "$(state_keys "$H")" = opencode ]
r=$?
check "detect_default_noninteractive" "exit=$rc, state=$(state_keys "$H") (expected opencode alone)" $r
rm -rf "$H" "$WORK" "$FAKE"

# interactive_multiselect_prechecks_detected — the seam makes stdin a tty for the menu; Enter accepts the detected CLIs
H="$(newhome)"; WORK="$(newhome)"; FAKE="$(newhome)"
fake_bin "$FAKE" claude codex
printf '\n' | ( cd "$WORK" && DEVKIT_FORCE_TTY=1 PATH="$FAKE:$SHADOW" "$BASH" "$REPO/install.sh" --no-deps --home "$H" ) >/dev/null 2>&1; rc=$?
[ "$rc" = 0 ] && [ "$(state_keys "$H")" = claude,codex ]
r=$?
check "interactive_multiselect_prechecks_detected" "exit=$rc, state=$(state_keys "$H") (expected claude,codex from Enter)" $r
rm -rf "$H" "$WORK" "$FAKE"

# interactive_multiselect_toggles — typing 2 adds opencode to the detected pair; a second Enter accepts
H="$(newhome)"; WORK="$(newhome)"; FAKE="$(newhome)"
fake_bin "$FAKE" claude codex
printf '2\n\n' | ( cd "$WORK" && DEVKIT_FORCE_TTY=1 PATH="$FAKE:$SHADOW" "$BASH" "$REPO/install.sh" --no-deps --home "$H" ) >/dev/null 2>&1; rc=$?
[ "$rc" = 0 ] && [ "$(state_keys "$H")" = claude,codex,opencode ]
r=$?
check "interactive_multiselect_toggles" "exit=$rc, state=$(state_keys "$H") (expected claude,codex,opencode)" $r
rm -rf "$H" "$WORK" "$FAKE"

# missing_cli_offers_install — --yes accepts the offer: the harness.json npm args run exactly once
H="$(newhome)"; WORK="$(newhome)"; FAKE="$(newhome)"; NPM_LOG="$FAKE/npm.log"
cat > "$FAKE/npm" <<SH
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$NPM_LOG"
SH
chmod +x "$FAKE/npm"
( cd "$WORK" && PATH="$FAKE:$SHADOW" "$BASH" "$REPO/install.sh" --harness opencode --yes --home "$H" ) </dev/null >/dev/null 2>&1; rc=$?
[ "$rc" = 0 ] && [ -f "$H/.config/opencode/plugins/harness-devkit.js" ] \
    && [ "$(grep -cx 'install -g opencode-ai' "$NPM_LOG" 2>/dev/null)" = 1 ]
r=$?
check "missing_cli_offers_install" "exit=$rc, files missing, or npm was not run once with 'install -g opencode-ai' (log: $(cat "$NPM_LOG" 2>/dev/null))" $r
rm -rf "$H" "$WORK" "$FAKE"

# missing_cli_declined_warns — no tty and no --yes: files are written, the command is printed, npm is never run
H="$(newhome)"; WORK="$(newhome)"; FAKE="$(newhome)"; NPM_LOG="$FAKE/npm.log"
cat > "$FAKE/npm" <<SH
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$NPM_LOG"
SH
chmod +x "$FAKE/npm"
out="$( cd "$WORK" && PATH="$FAKE:$SHADOW" "$BASH" "$REPO/install.sh" --harness opencode --home "$H" 2>&1 </dev/null )"; rc=$?
[ "$rc" = 0 ] && [ -f "$H/.config/opencode/plugins/harness-devkit.js" ] \
    && printf '%s' "$out" | grep -q 'npm install -g opencode-ai' && [ ! -s "$NPM_LOG" ]
r=$?
check "missing_cli_declined_warns" "exit=$rc, files missing, the command is not printed, or npm ran (log: $(cat "$NPM_LOG" 2>/dev/null))" $r
rm -rf "$H" "$WORK" "$FAKE"

# claude_deps_only_with_claude — codex selected: the jscpd gate ran, but no Claude Code and no claude-mem preflight
H="$(newhome)"; WORK="$(newhome)"; FAKE="$(newhome)"; NPM_LOG="$FAKE/npm.log"; NPX_LOG="$FAKE/npx.log"
cat > "$FAKE/npm" <<SH
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$NPM_LOG"
SH
cat > "$FAKE/npx" <<SH
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$NPX_LOG"
SH
chmod +x "$FAKE/npm" "$FAKE/npx"
( cd "$WORK" && PATH="$FAKE:$SHADOW" "$BASH" "$REPO/install.sh" --harness codex --yes --home "$H" ) </dev/null >/dev/null 2>&1; rc=$?
[ "$rc" = 0 ] && grep -qx 'install -g jscpd' "$NPM_LOG" 2>/dev/null \
    && ! grep -q '@anthropic-ai/claude-code' "$NPM_LOG" && [ ! -e "$NPX_LOG" ]
check "claude_deps_only_with_claude" "exit=$rc, the jscpd gate did not run, Claude Code was installed, or claude-mem preflight ran" $?
rm -rf "$H" "$WORK" "$FAKE"

rm -rf "$SHADOW_ROOT"

echo "install tests: $pass passed, exit=$fail"
exit $fail
