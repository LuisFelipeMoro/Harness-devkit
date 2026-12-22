# adapter_common.py — helpers the harness adapters share for hooks/hooks.json: the source reader, the hook command
# pinned to one script, and the hooks document re-emitted in a harness's own shape. Codex and DeepSeek re-emit
# the graph with one builder; each passes a HookDialect for its matcher names, skipped events and stderr wrapping.
# Kept out of agent_frontmatter.py (persona parsing) and harness_install.py (installer core), which it must not
# import at module load: harness_install is the caller, not a dependency.
from __future__ import annotations

import json
import re
from collections.abc import Callable
from dataclasses import dataclass
from pathlib import Path
from typing import TYPE_CHECKING, Any

if TYPE_CHECKING:
    from harness_install import HarnessSpec

HOOK_SCRIPT = re.compile(r"hooks/([A-Za-z0-9._-]+\.sh)")


def source_text(path: Path) -> str:
    if not path.is_file():
        raise ValueError(f"source file missing: {path}")
    return path.read_text(encoding="utf-8")


def hook_command(script: str) -> str:
    """Static by construction (SEC-1): the tool payload travels on stdin, never in this string."""
    return f"CLAUDE_PLUGIN_ROOT=\"$HOME\"/.agents/harness-devkit bash \"$HOME\"/.agents/harness-devkit/hooks/{script}"


def script_of(event: str, hook: dict[str, Any]) -> str:
    """The hooks/<script>.sh a hooks.json entry runs. An entry that names no script is an error, never skipped."""
    found = HOOK_SCRIPT.search(hook.get("command", ""))
    if found is None:
        raise ValueError(f"hooks.json {event}: no hooks/<script>.sh in {hook.get('command')!r}")
    return found.group(1)


@dataclass(frozen=True)
class HookDialect:
    """How one harness re-emits hooks.json. skip_label prefixes the note for each event keep() rejects;
    map_token turns one Claude matcher token into the harness's name (None drops it); stderr_events are the
    events whose command is wrapped to stderr (Codex reads a PreToolUse block reason from there), except for
    a script that emits a JSON advisory on stdout."""
    skip_label: str
    keep: Callable[[str], bool]
    map_token: Callable[[str], str | None]
    stderr_events: frozenset[str] = frozenset()


def hooks_doc(spec: HarnessSpec, core: Path, notes: list[str], dialect: HookDialect) -> dict[str, object]:
    """hooks/hooks.json rebuilt for one harness. Matchers are mapped (a token the map drops is gone, and a matcher
    left empty drops its group), events the dialect rejects are skipped and listed, and an unsupported capability
    is reported per hook whose script uses it."""
    graph = json.loads(source_text(core / "hooks" / "hooks.json")).get("hooks", {})
    doc: dict[str, object] = {}
    for event, groups in graph.items():
        if not dialect.keep(event):
            notes.append(f"{dialect.skip_label}: {event} (unsupported by {spec.name})")
            continue
        out_groups: list[dict[str, object]] = []
        for group in groups:
            matcher = group.get("matcher")
            mapped: str | None = None
            if matcher is not None:
                tokens = [dialect.map_token(token) for token in matcher.split("|")]
                mapped = "|".join(dict.fromkeys(token for token in tokens if token))
                if not mapped:
                    continue
            hooks: list[dict[str, object]] = []
            for hook in group.get("hooks", []):
                script = script_of(event, hook)
                source = source_text(core / "hooks" / script)
                # A script that calls devkit_context (a JSON advisory on stdout, not a mention in a comment) must keep stdout: Codex reads
                # additionalContext there and ignores plain stdout, so a stderr wrapper would drop the advisory.
                wrapped = event in dialect.stderr_events and not re.search(r"^\s*devkit_context\b", source, re.M)
                entry: dict[str, object] = {"type": "command", "command": hook_command(script) + (" 1>&2" if wrapped else "")}
                if "timeout" in hook:
                    entry["timeout"] = hook["timeout"]
                hooks.append(entry)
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
