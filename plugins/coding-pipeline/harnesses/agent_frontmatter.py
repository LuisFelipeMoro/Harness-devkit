# agent_frontmatter.py — reads a pipeline agent persona (agents/<name>.md) for the harness adapters.
# Ported from the frontmatter_field/body_of awk in the retired generate-codex-agents.sh: the frontmatter is
# the lines between the first '---' line and the next '---' line; the body is everything after the second.
# Imported by harnesses/<key>/adapter.py (T7b imports it for the OpenCode generator too).
from __future__ import annotations

from dataclasses import dataclass
from pathlib import Path

# The pipeline personas every adapter generates an agent file for (the coder overlays are generated separately).
PERSONAS = ("bug-investigator", "plan-reviewer", "qa", "reviewer", "rote-adapter", "rote-analytics",
            "rote-datadog", "rote-github", "stress", "verdict")


@dataclass(frozen=True)
class AgentSpec:
    name: str
    description: str
    model: str       # "" when the persona carries no model: field (the rote-* personas)
    body: str        # markdown after the frontmatter, trailing newlines stripped


def _split(text: str, where: str) -> tuple[list[str], list[str]]:
    lines = text.split("\n")
    if not lines or lines[0].rstrip("\r") != "---":
        raise ValueError(f"{where}: no frontmatter (first line must be '---')")
    for index in range(1, len(lines)):
        if lines[index].rstrip("\r") == "---":
            return lines[1:index], lines[index + 1:]
    raise ValueError(f"{where}: frontmatter is not closed by '---'")


def _field(front: list[str], name: str) -> str:
    """First match only, like the awk it replaces: 'name:' then the rest of the line, leading blanks dropped."""
    prefix = name + ":"
    for line in front:
        if line.startswith(prefix):
            return line[len(prefix):].lstrip(" \t").rstrip()
    return ""


def read_agent(path: Path) -> AgentSpec:
    """Parse one agent persona. Missing frontmatter or a missing name/description is an error, never a default."""
    where = str(path)
    front, body = _split(path.read_text(encoding="utf-8"), where)
    name = _field(front, "name")
    description = _field(front, "description")
    if not name or not description:
        raise ValueError(f"{where}: frontmatter needs both name: and description:")
    return AgentSpec(name=name, description=description, model=_field(front, "model"),
                     body="\n".join(body).rstrip("\n"))
