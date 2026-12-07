# adapter.py — OpenCode harness (AC8). Skills go to the shared ~/.agents/skills; each persona becomes
# ~/.config/opencode/agents/<name>.md (mode subagent, model from model_tiers, permissions from the tools: line);
# the plugin harness-devkit.js and devkit.json (devkit home + PreToolUse/PostToolUse graph) go to
# ~/.config/opencode/plugins/. Loaded by harness_install.py as harnesses/opencode/adapter.py.
from __future__ import annotations

import json
import re
import sys
from pathlib import Path

from harness_install import (DEVKIT_HOME, FileOp, HarnessSpec, InstallOptions, copy_devkit_home, copy_skills,
                             read_op, tools_md_op)

_HARNESSES = Path(__file__).resolve().parents[1]
if str(_HARNESSES) not in sys.path:
    sys.path.insert(0, str(_HARNESSES))
from agent_frontmatter import AgentSpec, _field, _split, read_agent  # noqa: E402

PERSONAS = ("bug-investigator", "plan-reviewer", "qa", "reviewer", "rote-adapter", "rote-analytics",
            "rote-datadog", "rote-github", "stress", "verdict")
AGENTS_DIR = ".config/opencode/agents"
PLUGIN_DIR = ".config/opencode/plugins"
PLUGIN_FILE = "harness-devkit.js"
CONFIG_FILE = "devkit.json"
BRIDGED_EVENTS = ("PreToolUse", "PostToolUse")
EDIT_TOOLS = frozenset({"Edit", "Write", "MultiEdit"})
SHELL_TOOL = "Bash"
HOOK_SCRIPT = re.compile(r"hooks/([A-Za-z0-9._-]+\.sh)")


def _text(path: Path) -> str:
    if not path.is_file():
        raise ValueError(f"source file missing: {path}")
    return path.read_text(encoding="utf-8")


def _tools(path: Path) -> frozenset[str]:
    """The persona's tools: line as a set. Missing or empty means no tools, so edit and shell are denied (fail closed)."""
    front, _ = _split(path.read_text(encoding="utf-8"), str(path))
    return frozenset(t.strip() for t in _field(front, "tools").split(",") if t.strip())


def _permission_lines(tools: frozenset[str]) -> list[str]:
    # Shape from OpenCode docs agents.mdx L13-19: a list of {action, resource, effect}.
    denied = [a for a, keep in (("edit", tools & EDIT_TOOLS), ("shell", SHELL_TOOL in tools)) if not keep]
    lines = [f'  - action: {a}\n    resource: "*"\n    effect: deny' for a in denied]
    return ["permissions:", *lines] if lines else []


def render_agent(persona: AgentSpec, tools: frozenset[str], tiers: dict[str, str], extra: str = "") -> str:
    """One OpenCode agent file. An unmapped model tier is an error, never a silent default model."""
    model = tiers.get(persona.model or "sonnet")
    if model is None:
        raise ValueError(f"agent {persona.name}: model tier {persona.model!r} has no mapping in harness.json")
    front = ["---", f"description: {json.dumps(persona.description)}", "mode: subagent", f"model: {model}",
             *_permission_lines(tools), "---"]
    body = persona.body if not extra else persona.body + "\n\n" + extra
    return "\n".join(front) + "\n" + body + "\n"


def render_agent_file(path: Path, tiers: dict[str, str]) -> str:
    """render_agent for one agents/<name>.md persona file, with its own tools: line."""
    return render_agent(read_agent(path), _tools(path), tiers)


def _agent_ops(spec: HarnessSpec, core: Path, home: Path) -> list[FileOp]:
    agents = core / "agents"
    ops: list[FileOp] = []
    for name in PERSONAS:
        text = render_agent_file(agents / f"{name}.md", spec.model_tiers)
        ops.append(_agent_op(home, name, text))
    coder = agents / "coder.md"   # core + exactly one tier overlay, as in every Claude dispatch
    for overlay in ("backend", "frontend"):
        extra = read_agent(agents / f"coder-{overlay}.md").body
        text = render_agent(read_agent(coder), _tools(coder), spec.model_tiers, extra)
        ops.append(_agent_op(home, f"coder-{overlay}", text))
    return ops


def _agent_op(home: Path, name: str, text: str) -> FileOp:
    rel = f"{AGENTS_DIR}/{name}.md"
    return FileOp(action="write", rel=rel, target=home / rel, data=text.encode("utf-8"), ownership="whole")


def _bridge_graph(core: Path, notes: list[str]) -> dict[str, list[dict[str, str]]]:
    """hooks/hooks.json reduced to the events the plugin bridges, in Claude matcher syntax (the plugin maps
    OpenCode tool names to Claude names before matching). Every other event is reported, never dropped silently."""
    graph = json.loads(_text(core / "hooks" / "hooks.json")).get("hooks", {})
    notes.append("not bridged (plugin bridges tool events only; the bootstrap is the plugin's context hook): "
                 + ", ".join(sorted(e for e in graph if e not in BRIDGED_EVENTS)))
    out: dict[str, list[dict[str, str]]] = {event: [] for event in BRIDGED_EVENTS}
    for event in BRIDGED_EVENTS:
        for group in graph.get(event, []):
            for hook in group.get("hooks", []):
                found = HOOK_SCRIPT.search(hook.get("command", ""))
                if found is None:
                    raise ValueError(f"hooks.json {event}: no hooks/<script>.sh in {hook.get('command')!r}")
                entry = {"script": found.group(1)}
                if "matcher" in group:
                    entry = {"matcher": group["matcher"], **entry}
                out[event].append(entry)
    return out


def _config_op(spec: HarnessSpec, core: Path, home: Path, notes: list[str]) -> FileOp:
    devkit_home = home / DEVKIT_HOME
    if not devkit_home.is_absolute():
        raise ValueError(f"{spec.key}: devkit_home must be absolute, got {devkit_home}")
    doc = {"devkit_home": devkit_home.as_posix(), "hooks": _bridge_graph(core, notes)}
    rel = f"{PLUGIN_DIR}/{CONFIG_FILE}"
    return FileOp(action="write", rel=rel, target=home / rel,
                  data=(json.dumps(doc, indent=2) + "\n").encode("utf-8"), ownership="whole")


def adapter_opencode(spec: HarnessSpec, src: Path, home: Path, opts: InstallOptions) -> list[FileOp]:
    core = src / "plugins" / "coding-pipeline"
    notes: list[str] = []
    ops = [
        *copy_skills(spec, src, home),
        *copy_devkit_home(src, home),
        tools_md_op(src, home, spec.key),
        *_agent_ops(spec, core, home),
        read_op(f"{PLUGIN_DIR}/{PLUGIN_FILE}", core / "harnesses" / spec.key / PLUGIN_FILE, home, "whole"),
        _config_op(spec, core, home, notes),
    ]
    for note in notes:
        print(f"{spec.key}: {note}")
    return ops
