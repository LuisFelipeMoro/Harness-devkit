# adapter.py — Codex CLI harness (AC7). Skills go to the shared ~/.agents/skills; each persona becomes
# ~/.codex/agents/<name>.toml (effort per harness.json model_tiers); hooks merge into ~/.codex/hooks.json as
# json-entries; STANDARDS.md and tools.md sit in one managed block of ~/.codex/AGENTS.md (Codex has no @-include).
# Loaded by harness_install.py as harnesses/codex/adapter.py.
from __future__ import annotations

import json
import re
import sys
from pathlib import Path

from harness_install import (FileOp, HarnessSpec, InstallOptions, copy_devkit_home, copy_skills,
                             tools_md_op)

_HARNESSES = Path(__file__).resolve().parents[1]
if str(_HARNESSES) not in sys.path:
    sys.path.insert(0, str(_HARNESSES))
from agent_frontmatter import AgentSpec, read_agent  # noqa: E402

PERSONAS = ("bug-investigator", "plan-reviewer", "qa", "reviewer", "rote-adapter", "rote-analytics",
            "rote-datadog", "rote-github", "stress", "verdict")
BEGIN = "<!-- harness-devkit:begin -->"
END = "<!-- harness-devkit:end -->"
HOOK_SCRIPT = re.compile(r"hooks/([A-Za-z0-9._-]+\.sh)")


def _text(path: Path) -> str:
    if not path.is_file():
        raise ValueError(f"source file missing: {path}")
    return path.read_text(encoding="utf-8")


def _toml_basic(value: str) -> str:
    return '"' + value.replace("\\", "\\\\").replace('"', '\\"') + '"'


def _toml_literal(body: str) -> str:
    """A literal multi-line string: no escaping, so the one thing that breaks it is ''' itself. Fail closed."""
    if "'''" in body:
        raise ValueError("agent body contains ''' and would break the TOML literal string")
    return "'''\n" + body + "\n'''"


def _agent_op(spec: HarnessSpec, home: Path, name: str, persona: AgentSpec, extra: str = "") -> FileOp:
    effort = spec.model_tiers.get(persona.model or "sonnet", "medium")
    body = persona.body if not extra else persona.body + "\n\n" + extra
    text = (f"name = {_toml_basic(name)}\n"
            f"description = {_toml_basic(persona.description)}\n"
            f"model_reasoning_effort = {_toml_basic(effort)}\n"
            "# model left unset: inherits agents.default_subagent_model from config.toml.\n"
            f"developer_instructions = {_toml_literal(body)}\n")
    rel = f".codex/agents/{name}.toml"
    return FileOp(action="write", rel=rel, target=home / rel, data=text.encode("utf-8"), ownership="whole")


def _agent_ops(spec: HarnessSpec, core: Path, home: Path) -> list[FileOp]:
    agents = core / "agents"
    ops = [_agent_op(spec, home, name, read_agent(agents / f"{name}.md")) for name in PERSONAS]
    coder = read_agent(agents / "coder.md")   # core + exactly one tier overlay, as in every Claude dispatch
    for overlay in ("backend", "frontend"):
        extra = read_agent(agents / f"coder-{overlay}.md").body
        ops.append(_agent_op(spec, home, f"coder-{overlay}", coder, extra))
    return ops


def _hook_command(script: str) -> str:
    """Static by construction (SEC-1): the tool payload travels on stdin, never in this string."""
    return f"CLAUDE_PLUGIN_ROOT=$HOME/.agents/harness-devkit bash $HOME/.agents/harness-devkit/hooks/{script}"


def _hooks_doc(spec: HarnessSpec, core: Path, notes: list[str]) -> dict[str, object]:
    """hooks/hooks.json rebuilt for Codex: tool names mapped (unmapped names drop out of a matcher, and a
    matcher left empty drops its group), unsupported events skipped, PreToolUse stderr-wrapped (Codex reads
    the block reason from stderr), and an unsupported capability reported per hook that uses it."""
    graph = json.loads(_text(core / "hooks" / "hooks.json")).get("hooks", {})
    doc: dict[str, object] = {}
    for event, groups in graph.items():
        if event in spec.hooks.unsupported:
            notes.append(f"skipped hooks: {event} (unsupported by {spec.name})")
            continue
        out_groups: list[dict[str, object]] = []
        for group in groups:
            matcher = group.get("matcher")
            mapped: str | None = None
            if matcher is not None:
                tokens = [spec.tool_names[t] for t in matcher.split("|") if t in spec.tool_names]
                mapped = "|".join(dict.fromkeys(tokens))
                if not mapped:
                    continue
            hooks: list[dict[str, object]] = []
            for hook in group.get("hooks", []):
                found = HOOK_SCRIPT.search(hook.get("command", ""))
                if found is None:
                    raise ValueError(f"hooks.json {event}: no hooks/<script>.sh in {hook.get('command')!r}")
                script = found.group(1)
                entry: dict[str, object] = {
                    "type": "command",
                    "command": _hook_command(script) + (" 1>&2" if event == "PreToolUse" else ""),
                }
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


def _hooks_op(spec: HarnessSpec, core: Path, home: Path) -> FileOp:
    notes: list[str] = []
    doc = _hooks_doc(spec, core, notes)
    for note in notes:
        print(f"{spec.key}: {note}")
    print(f"{spec.key}: hooks need review before they run: open /hooks in Codex and trust the devkit hooks "
          "(untrusted hooks never run)")
    rel = ".codex/hooks.json"
    return FileOp(action="write", rel=rel, target=home / rel,
                  data=(json.dumps(doc, indent=2) + "\n").encode("utf-8"), ownership="json-entries")


def _agents_md_op(core: Path, home: Path) -> FileOp:
    standards = _text(core / "STANDARDS.md").rstrip()
    tools = _text(core / "harnesses" / "codex" / "tools.md").rstrip()
    block = f"{BEGIN}\n{standards}\n\n{tools}\n{END}\n"
    rel = ".codex/AGENTS.md"
    return FileOp(action="write", rel=rel, target=home / rel, data=block.encode("utf-8"),
                  ownership="partial", begin=BEGIN, end=END)


def adapter_codex(spec: HarnessSpec, src: Path, home: Path, opts: InstallOptions) -> list[FileOp]:
    core = src / "plugins" / "coding-pipeline"
    return [
        *copy_skills(spec, src, home),
        *copy_devkit_home(src, home),
        tools_md_op(src, home, spec.key),
        *_agent_ops(spec, core, home),
        _hooks_op(spec, core, home),
        _agents_md_op(core, home),
    ]
