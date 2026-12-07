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
                             harness_json_op, tools_md_op)

_HARNESSES = Path(__file__).resolve().parents[1]
if str(_HARNESSES) not in sys.path:
    sys.path.insert(0, str(_HARNESSES))
from adapter_common import HookDialect, hook_command, hooks_doc, source_text  # noqa: E402
from agent_frontmatter import PERSONAS, AgentSpec, _field, _split, read_agent  # noqa: E402

BEGIN = "<!-- harness-devkit:begin -->"
END = "<!-- harness-devkit:end -->"
# A persona whose tools: line grants any of these can change files or run commands: workspace-write.
WRITE_TOOLS = frozenset({"Edit", "Write", "MultiEdit", "NotebookEdit", "Bash"})
HOOKS_FLAG_HINT = ("hooks stay off until ~/.codex/config.toml has [features] with hooks = true: add those two "
                   "lines yourself (this installer never writes config.toml)")


def _toml_basic(value: str) -> str:
    return '"' + value.replace("\\", "\\\\").replace('"', '\\"') + '"'


def _toml_literal(body: str) -> str:
    """A literal multi-line string: no escaping, so the one thing that breaks it is ''' itself. Fail closed."""
    if "'''" in body:
        raise ValueError("agent body contains ''' and would break the TOML literal string")
    return "'''\n" + body + "\n'''"


def _sandbox_mode(persona_path: Path) -> str:
    """read-only when the persona's tools: line grants no write-capable tool. A persona with no tools: line
    inherits every tool, so it cannot be shown read-only and gets workspace-write."""
    front, _body = _split(persona_path.read_text(encoding="utf-8"), str(persona_path))
    tools = {tool.strip() for tool in _field(front, "tools").split(",") if tool.strip()}
    if not tools or not tools.isdisjoint(WRITE_TOOLS):
        return "workspace-write"
    return "read-only"


def _agent_op(spec: HarnessSpec, home: Path, name: str, persona: AgentSpec, sandbox: str,
              extra: str = "") -> FileOp:
    effort = spec.model_tiers.get(persona.model or "sonnet", "medium")
    body = persona.body if not extra else persona.body + "\n\n" + extra
    text = (f"name = {_toml_basic(name)}\n"
            f"description = {_toml_basic(persona.description)}\n"
            f"model_reasoning_effort = {_toml_basic(effort)}\n"
            f"sandbox_mode = {_toml_basic(sandbox)}\n"
            "# model left unset: inherits agents.default_subagent_model from config.toml.\n"
            f"developer_instructions = {_toml_literal(body)}\n")
    rel = f".codex/agents/{name}.toml"
    return FileOp(action="write", rel=rel, target=home / rel, data=text.encode("utf-8"), ownership="whole")


def _agent_ops(spec: HarnessSpec, core: Path, home: Path) -> list[FileOp]:
    agents = core / "agents"
    ops = [_agent_op(spec, home, name, read_agent(agents / f"{name}.md"),
                     _sandbox_mode(agents / f"{name}.md")) for name in PERSONAS]
    coder = read_agent(agents / "coder.md")   # core + exactly one tier overlay, as in every Claude dispatch
    sandbox = _sandbox_mode(agents / "coder.md")
    for overlay in ("backend", "frontend"):
        extra = read_agent(agents / f"coder-{overlay}.md").body
        ops.append(_agent_op(spec, home, f"coder-{overlay}", coder, sandbox, extra))
    return ops


# Named for the install checks that call it on each adapter (test-harness-install.sh sl1_).
_hook_command = hook_command


def _hooks_doc(spec: HarnessSpec, core: Path, notes: list[str]) -> dict[str, object]:
    """hooks/hooks.json re-emitted for Codex: the shared builder with this adapter's dialect."""
    return hooks_doc(spec, core, notes, _dialect(spec))


def _dialect(spec: HarnessSpec) -> HookDialect:
    """Codex: a matcher token keeps only the names its tool_names map knows; PreToolUse is stderr-wrapped."""
    return HookDialect(skip_label="skipped hooks", keep=lambda event: event not in spec.hooks.unsupported,
                       map_token=spec.tool_names.get, stderr_events=frozenset({"PreToolUse"}))


def _hooks_flag_enabled(config: Path) -> bool:
    """True when config.toml has a `hooks = true` line under its [features] table. A line scan, not a TOML parse,
    so it runs on Python 3.10 too; a missed flag only costs a repeated hint, never a silent no-hooks install."""
    if not config.is_file():
        return False
    table = ""
    for raw in config.read_text(encoding="utf-8").splitlines():
        line = raw.strip()
        if line.startswith("["):
            table = line.split("#", 1)[0].strip()
        elif table == "[features]" and re.fullmatch(r"hooks\s*=\s*true\s*(#.*)?", line):
            return True
    return False


def _hooks_op(spec: HarnessSpec, core: Path, home: Path) -> FileOp:
    notes: list[str] = []
    doc = _hooks_doc(spec, core, notes)
    for note in notes:
        print(f"{spec.key}: {note}")
    print(f"{spec.key}: hooks need review before they run: open /hooks in Codex and trust the devkit hooks "
          "(untrusted hooks never run)")
    if not _hooks_flag_enabled(home / ".codex" / "config.toml"):
        print(f"{spec.key}: {HOOKS_FLAG_HINT}")
    rel = ".codex/hooks.json"
    return FileOp(action="write", rel=rel, target=home / rel,
                  data=(json.dumps(doc, indent=2) + "\n").encode("utf-8"), ownership="json-entries")


def _agents_md_op(core: Path, home: Path) -> FileOp:
    standards = source_text(core / "STANDARDS.md").rstrip()
    tools = source_text(core / "harnesses" / "codex" / "tools.md").rstrip()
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
        harness_json_op(src, home, spec.key),
        *_agent_ops(spec, core, home),
        _hooks_op(spec, core, home),
        _agents_md_op(core, home),
    ]
