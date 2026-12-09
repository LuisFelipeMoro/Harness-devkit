#!/usr/bin/env bash
# PreToolUse(Read|Bash) — block a whole read of a large text file, point to a targeted read.
#
# A Read with neither offset nor limit, or a Bash cat/less/more, of a text file over
# DEVKIT_READ_MAX_BYTES loads the whole file into context. The block names the one route
# that works for every caller: find the lines with grep -n or LSP, then Read with
# offset/limit. Plan artifacts, PROGRESS.md and devkit guides are exempt — skills read
# them whole by contract; the devkit guide dirs under ~/.claude are exempt, session
# transcripts there are not. Exit 2 blocks the call; anything this hook cannot judge
# exits 0 (fail open, hook-lib convention). It is a best-effort nudge, not a read budget:
# the Bash judge recognises only a bare cat/less/more with no pipe, redirect, `;` or `$(`,
# and other readers (head, sed, python, an editor) pass.
set -u
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=./hook-lib.sh
. "$SCRIPT_DIR/hook-lib.sh"

devkit_hook_enabled "pre:read:read-guard" || exit 0

input=$(cat)
target="$(devkit_field "$input" file_path)"
command_text="$(devkit_field "$input" command)"
range="$(devkit_field "$input" offset limit)"
cwd="$(devkit_field "$input" cwd)"

limit="${DEVKIT_READ_MAX_BYTES:-}"
case "$limit" in ''|*[!0-9]*) limit=32768 ;; esac

# The judge runs in python3 for realpath, byte sizes and the NUL sniff. Only exit 2 blocks.
JUDGE='
import os, sys

limit, cwd, home, plugin_root, rng, target, command = sys.argv[1:8]
limit = int(limit)
SNIFF_BYTES = 8192
BYTES_PER_TOKEN = 3.6  # thresholds.md: chars/token estimate

def resolve(p):
    if p == "~" or p.startswith("~/"):
        if not home:
            return None
        p = home + p[1:]
    if not os.path.isabs(p):
        p = os.path.join(cwd, p)
    return os.path.realpath(p)

def exempt(path):
    if path == os.path.realpath(os.path.join(cwd, "PROGRESS.md")):
        return True
    roots = [os.path.realpath(os.path.join(cwd, "docs", "plans")) + os.sep]
    if plugin_root:
        roots.append(os.path.realpath(plugin_root) + os.sep)
    if home:
        for guide_dir in ("devkit", "agents", "skills", "references"):
            roots.append(os.path.realpath(os.path.join(home, ".claude", guide_dir)) + os.sep)
    return any(path.startswith(r) for r in roots)

def is_text(path):
    if path.lower().endswith((".pdf", ".ipynb")):
        return False
    with open(path, "rb") as f:
        return b"\x00" not in f.read(SNIFF_BYTES)

def blocked_size(path):
    if path is None or not os.path.isfile(path) or exempt(path):
        return None
    size = os.path.getsize(path)
    if size <= limit:
        return None
    try:
        text = is_text(path)
    except OSError:
        return None  # unreadable: nothing to save, pass
    return size if text else None

def block(path, size):
    print("BLOCKED: %s is %d bytes (about %d tokens), over the %d-byte read limit." % (
        path, size, int(size / BYTES_PER_TOKEN), limit))
    print("Find the lines first with `grep -n <pattern>` or LSP, then Read with `offset` and `limit`;")
    print("an edit needs only the section it changes.")
    sys.exit(2)

def judge_bash(text):
    if any(c in text for c in "|><;&`\n") or "$(" in text:
        return
    words = text.split()
    if not words or words[0] not in ("cat", "less", "more"):
        return
    for word in words[1:]:
        if word.startswith("-"):
            continue
        path = resolve(os.path.expandvars(word.strip(chr(34) + chr(39))))
        size = blocked_size(path)
        if size is not None:
            block(path, size)

def judge_read(path_arg):
    if rng or not path_arg:
        return
    path = resolve(path_arg)
    size = blocked_size(path)
    if size is not None:
        block(path, size)

if command.strip():
    judge_bash(command)
else:
    judge_read(target)
sys.exit(0)
'

out=$(python3 -c "$JUDGE" "$limit" "${cwd:-$PWD}" "${HOME:-}" "${CLAUDE_PLUGIN_ROOT:-}" \
    "$range" "$target" "$command_text" 2>/dev/null)
rc=$?
if [ "$rc" = 2 ]; then
    printf '%s\n' "$out" >&2
    exit 2
fi
exit 0
