# adapter.py — DeepSeek Harness (DSH) (AC9). Skills go to the shared ~/.agents/skills; hooks become
# ~/.dsh/harness-devkit/hooks-dsh.json for the first-party @deepseek-ai/dsh-hooks-claude-code bridge (lower-case
# tool names, CLAUDE_PLUGIN_ROOT prefix, unsupported events skipped and listed); a managed block in
# ~/.dsh/profiles/<profile>/cordis.patch.yml mounts that bridge; STANDARDS.md and tools.md sit in one managed
# block of ~/.dsh/AGENTS.md. Agents need no registration: the devkit home already carries agents/*.md (AC21).
# Loaded by harness_install.py as harnesses/deepseek/adapter.py.
from __future__ import annotations

import json
import re
import sys
from pathlib import Path

from harness_install import (PROFILE_RE, FileOp, HarnessSpec, InstallOptions, copy_devkit_home, copy_skills,
                             tools_md_op)

BRIDGE_PACKAGE = "@deepseek-ai/dsh-hooks-claude-code"
BRIDGE_CONFIG = ".dsh/harness-devkit/hooks-dsh.json"
PROFILE_DIR = ".dsh/profiles"
PROFILE_FILE = "cordis.patch.yml"
DEFAULT_PROFILE = "default"
AGENTS_FILE = ".dsh/AGENTS.md"
BEGIN = "<!-- harness-devkit:begin -->"
END = "<!-- harness-devkit:end -->"
YAML_BEGIN = "# harness-devkit:begin"
YAML_END = "# harness-devkit:end"
HOOK_SCRIPT = re.compile(r"hooks/([A-Za-z0-9._-]+\.sh)")
# The events the DSH bridge mounts. Anything else is skipped and reported, never emitted.
DSH_EVENTS = frozenset({"SessionStart", "UserPromptSubmit", "PreToolUse", "PostToolUse", "Stop", "SubagentStart",
                        "SubagentStop"})


def _text(path: Path) -> str:
    if not path.is_file():
        raise ValueError(f"source file missing: {path}")
    return path.read_text(encoding="utf-8")


def _hook_command(script: str) -> str:
    """Static by construction (SEC-1): the tool payload travels on stdin, never in this string."""
    return f"CLAUDE_PLUGIN_ROOT=\"$HOME\"/.agents/harness-devkit bash \"$HOME\"/.agents/harness-devkit/hooks/{script}"


def _hooks_doc(spec: HarnessSpec, core: Path, notes: list[str]) -> dict[str, object]:
    """hooks/hooks.json rebuilt for the DSH bridge: tool names lower-cased. A token with a tool_names entry maps
    through it; any other token (mcp__…, Skill, a regex) passes through lower-cased, so no matcher loses its
    tools silently. Events outside DSH_EVENTS are skipped and listed, and an unsupported capability is reported
    per hook that uses it."""
    graph = json.loads(_text(core / "hooks" / "hooks.json")).get("hooks", {})
    doc: dict[str, object] = {}
    for event, groups in graph.items():
        if event not in DSH_EVENTS:
            notes.append(f"skipped: {event} (unsupported by {spec.name})")
            continue
        out_groups: list[dict[str, object]] = []
        for group in groups:
            matcher = group.get("matcher")
            mapped: str | None = None
            if matcher is not None:
                tokens = [spec.tool_names.get(t, t.lower()) for t in matcher.split("|")]
                mapped = "|".join(dict.fromkeys(t for t in tokens if t))
                if not mapped:
                    continue
            hooks: list[dict[str, object]] = []
            for hook in group.get("hooks", []):
                found = HOOK_SCRIPT.search(hook.get("command", ""))
                if found is None:
                    raise ValueError(f"hooks.json {event}: no hooks/<script>.sh in {hook.get('command')!r}")
                script = found.group(1)
                entry: dict[str, object] = {"type": "command", "command": _hook_command(script)}
                if "timeout" in hook:
                    entry["timeout"] = hook["timeout"]
                hooks.append(entry)
                source = _text(core / "hooks" / script)
                for capability in spec.hooks.unsupported_capabilities:
                    if capability in source:
                        notes.append(f"{script[:-3]}: {capability} unsupported (no-op)")
            out: dict[str, object] = {"hooks": hooks}
            if mapped is not None:
                out = {"matcher": mapped, **out}
            out_groups.append(out)
        if out_groups:
            doc[event] = out_groups
    return {"hooks": doc}


def _bridge_op(spec: HarnessSpec, core: Path, home: Path, notes: list[str]) -> FileOp:
    doc = _hooks_doc(spec, core, notes)
    return FileOp(action="write", rel=BRIDGE_CONFIG, target=home / BRIDGE_CONFIG,
                  data=(json.dumps(doc, indent=2) + "\n").encode("utf-8"), ownership="whole")


def _profile_op(home: Path, profile: str) -> FileOp:
    """A managed block inside the user's profile file (partial ownership): the user's own entries stay intact.
    The block's key names are fixed by this adapter, and the paths are JSON-quoted so YAML reads them literally."""
    if not PROFILE_RE.fullmatch(profile):
        raise ValueError(f"DSH profile {profile!r} must match [A-Za-z0-9_-]{{1,64}}")
    rel = f"{PROFILE_DIR}/{profile}/{PROFILE_FILE}"
    block = (f"{YAML_BEGIN}\n"
             "# Managed by harness-devkit: mounts the DSH Claude-hooks bridge. Edit outside these markers.\n"
             # Shape from ECC docs/DEEPSEEK-HARNESS-GUIDE.md L81-92: only `insert` entries are mounted.
             "- insert:\n"
             "    - id: harness-devkit-hooks\n"
             f"      name: {json.dumps(BRIDGE_PACKAGE)}\n"
             "      config:\n"
             f"        configPath: {json.dumps((home / BRIDGE_CONFIG).as_posix())}\n"
             f"{YAML_END}\n")
    return FileOp(action="write", rel=rel, target=home / rel, data=block.encode("utf-8"),
                  ownership="partial", begin=YAML_BEGIN, end=YAML_END)


def _agents_md_op(core: Path, home: Path, key: str) -> FileOp:
    standards = _text(core / "STANDARDS.md").rstrip()
    tools = _text(core / "harnesses" / key / "tools.md").rstrip()
    block = f"{BEGIN}\n{standards}\n\n{tools}\n{END}\n"
    return FileOp(action="write", rel=AGENTS_FILE, target=home / AGENTS_FILE, data=block.encode("utf-8"),
                  ownership="partial", begin=BEGIN, end=END)


def adapter_deepseek(spec: HarnessSpec, src: Path, home: Path, opts: InstallOptions) -> list[FileOp]:
    core = src / "plugins" / "coding-pipeline"
    profile = opts.dsh_profile or DEFAULT_PROFILE
    notes: list[str] = []
    ops = [
        *copy_skills(spec, src, home),
        *copy_devkit_home(src, home),
        tools_md_op(src, home, spec.key),
        _bridge_op(spec, core, home, notes),
        _profile_op(home, profile),
        _agents_md_op(core, home, spec.key),
    ]
    for note in notes:
        print(f"{spec.key}: {note}")
    return ops
