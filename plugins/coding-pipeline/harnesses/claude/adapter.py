# adapter.py — claude harness: the v4 flat install, run under HOME=<home> (AC6), then recorded.
# Loaded by harness_install.py as harnesses/claude/adapter.py. install-global.sh does the writes
# (agents, skills, references, hooks, git-hooks, devkit/, settings.json wiring, CLAUDE.md include);
# the ops returned here record what it wrote, so apply() finds every file unchanged and the
# install state can later drive a per-file uninstall. settings.json and CLAUDE.md are not recorded.
from __future__ import annotations

import dataclasses
import hashlib
import os
import subprocess
import sys
from pathlib import Path

from harness_install import DEVKIT_SCRIPTS, FileOp, HarnessSpec, InstallOptions, read_op, copy_skills, _write_bytes

INSTALL_SCRIPT = Path("plugins") / "coding-pipeline" / "scripts" / "install-global.sh"
WIRE_SCRIPT = Path("scripts") / "wire-claude-settings.py"   # relative to plugins/coding-pipeline
INSTALL_TIMEOUT_S = 300
WIRE_REFUSAL = "settings.json was not wired"   # install-global.sh prints this and still exits 0
INCLUDE_LINE = "@~/.claude/devkit/STANDARDS.md"


def _run_install_global(src: Path, home: Path) -> None:
    """Run the v4 installer with HOME=home. Its exit code is 0 even when settings wiring fails, so
    its output is checked too: a half-wired install must not be recorded as complete."""
    env = {**os.environ, "HOME": str(home)}
    try:
        done = subprocess.run(["bash", str(src / INSTALL_SCRIPT)], env=env, capture_output=True,
                              text=True, timeout=INSTALL_TIMEOUT_S, check=False)
    except (OSError, subprocess.SubprocessError) as exc:
        raise ValueError(f"claude: install-global.sh could not run: {exc}") from exc
    if done.returncode != 0:
        raise ValueError(f"claude: install-global.sh exited {done.returncode}: {done.stderr.strip()[-400:]}")
    if WIRE_REFUSAL in done.stdout:
        raise ValueError(f"claude: {WIRE_REFUSAL}; fix it, then re-run the install")


def _refuse_user_edits(src: Path, home: Path, opts: InstallOptions) -> None:
    """install-global.sh copies over ~/.claude with no hash check. Refuse before it runs when a file this harness
    recorded has changed since, unless --force; a file with no record (a pre-state install) is not judged here."""
    if opts.force:
        return
    edited: list[str] = []
    for rel, _source in _recorded_pairs(src):
        key = f".claude/{rel}"
        recorded = opts.recorded.get(key)
        target = home / key
        if recorded is None or not target.is_file():
            continue
        if hashlib.sha256(target.read_bytes()).hexdigest() != recorded.sha256:
            edited.append(key)
    if edited:
        raise ValueError(f"claude: modified since install (use --force to replace): {', '.join(edited)}")


def _recorded_pairs(src: Path) -> list[tuple[str, Path]]:
    """(home-relative path under .claude, source file) for every file install-global.sh copies. Must mirror its cp
    lines: a dry run reports only these files (and the skills), so a copied file missing here goes unreported."""
    plugins = src / "plugins"
    core = plugins / "coding-pipeline"
    pairs: list[tuple[str, Path]] = []
    for agents in sorted(plugins.glob("*/agents")):
        pairs += [(f"agents/{p.name}", p) for p in sorted(agents.glob("*.md")) if p.is_file()]
    for refdir in sorted(plugins.glob("*/references")):
        for ref in sorted(refdir.glob("*.md")):
            pairs.append((f"references/{ref.name}", ref))
        for sub in sorted(refdir.glob("*")):
            if sub.is_dir():
                pairs += [(f"references/{sub.name}/{p.name}", p) for p in sorted(sub.glob("*.md"))]
    for hooks in sorted(plugins.glob("*/hooks")):
        pairs += [(f"hooks/{p.name}", p) for p in sorted(hooks.glob("*.sh")) if p.is_file()]
    git_hooks = core / "git-hooks"
    pairs += [(f"git-hooks/{p.name}", p) for p in sorted(git_hooks.glob("*")) if p.is_file()]
    pairs.append(("devkit/STANDARDS.md", core / "STANDARDS.md"))
    verify = core / "scripts" / "verify"
    pairs += [(f"devkit/scripts/verify/{p.name}", p) for p in sorted(verify.glob("*.sh"))]
    pairs += [(f"devkit/scripts/verify/{p.name}", p) for p in sorted(verify.glob("*.py"))]
    pairs += [(f"devkit/scripts/{name}", core / "scripts" / name) for name in DEVKIT_SCRIPTS]
    return pairs


def adapter_claude(spec: HarnessSpec, src: Path, home: Path, opts: InstallOptions) -> list[FileOp]:
    _refuse_user_edits(src, home, opts)
    # A dry run skips the copy: the ops below then compare each source with what is on disk, so apply() reports
    # exactly the files install-global.sh would write. settings.json and CLAUDE.md are not ops, so not counted.
    if not opts.dry_run:
        _run_install_global(src, home)
    # install-global.sh overwrites every one of these files, so the dry run must count them as written, not kept.
    ops = [dataclasses.replace(op, unchecked_copy=True) for op in copy_skills(spec, src, home)]
    for rel, source in _recorded_pairs(src):
        ops.append(dataclasses.replace(read_op(f".claude/{rel}", source, home, "whole"), unchecked_copy=True))
    return ops


def _remove_include_line(path: Path, opts: InstallOptions) -> list[str]:
    """Drop the devkit's @include line from CLAUDE.md; every other line is kept in order."""
    if not path.is_file():
        return [f"CLAUDE.md: none at {path}, nothing to remove"]
    lines = path.read_text(encoding="utf-8").splitlines(keepends=True)
    kept = [line for line in lines if line.rstrip("\r\n") != INCLUDE_LINE]
    if len(kept) == len(lines):
        return [f"CLAUDE.md: no {INCLUDE_LINE} line to remove"]
    if not opts.dry_run:
        _write_bytes(path, "".join(kept).encode("utf-8"), path.stat().st_mode & 0o777)
    return [f"CLAUDE.md: removed {INCLUDE_LINE}; other lines kept"]


def uninstall_claude(spec: HarnessSpec, home: Path, opts: InstallOptions) -> list[str]:
    """Undo the two writes install-global.sh makes outside the state file: the devkit's hook entries in
    settings.json and the @include line in CLAUDE.md. Neither is recorded, so this hook owns their removal."""
    plugin = Path(__file__).resolve().parents[2]
    cmd = [sys.executable, str(plugin / WIRE_SCRIPT), str(plugin), "--remove", "--home", str(home)]
    if opts.dry_run:
        cmd.append("--dry-run")
    try:
        done = subprocess.run(cmd, capture_output=True, text=True, timeout=INSTALL_TIMEOUT_S, check=False)
    except (OSError, subprocess.SubprocessError) as exc:
        raise ValueError(f"claude: wire-claude-settings.py could not run: {exc}") from exc
    if done.returncode != 0:
        raise ValueError(f"claude: wire-claude-settings.py --remove exited {done.returncode}: "
                         f"{done.stderr.strip()[-400:]}")
    messages = [line for line in done.stdout.splitlines() if line.strip()]
    return messages + _remove_include_line(home / ".claude" / "CLAUDE.md", opts)
