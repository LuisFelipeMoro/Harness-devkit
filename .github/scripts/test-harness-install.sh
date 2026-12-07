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

echo "harness install tests: $pass passed, exit=$fail"
exit $fail
