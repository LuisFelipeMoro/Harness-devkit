#!/usr/bin/env python3
"""Harness install core, part 1: registry loading, key parsing, install state, and --check.

load_registry() reads one harness.json per directory under harnesses/ and validates every field
before any caller can use it, because a registry key becomes a path segment. parse_keys() turns the
raw --harness values into registry keys. read_state()/write_state() own the install-state file,
which records a sha256 per owned file. check() compares those hashes against the home and never
writes. Planning, apply and uninstall arrive in part 2. Stdlib only.

CLI:
  harness_install.py --check [--home DIR]   report recorded installs and modified files; never writes
"""
from __future__ import annotations

import argparse
import contextlib
import dataclasses
import hashlib
import json
import os
import re
import sys
import tempfile
from dataclasses import dataclass, field
from pathlib import Path, PurePosixPath
from typing import TypeVar, cast

T = TypeVar("T")

KEY_RE = re.compile(r"[a-z][a-z0-9-]{0,31}")
DETECT_RE = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]*")
SHAPES = frozenset({"settings", "hooks-json", "plugin", "bridge", "none"})
BOOTSTRAP_KINDS = frozenset({"include-line", "managed-block", "plugin", "print"})
TIERS = frozenset({"haiku", "sonnet", "opus"})
OWNERSHIP = frozenset({"whole", "partial", "shared"})
SPEC_FIELDS = frozenset({
    "key", "name", "order", "detect", "skills_dir", "shared_skills", "hooks",
    "tool_names", "model_tiers", "headless", "install", "bootstrap",
})
STATE_SCHEMA = 1
STATE_RELPATH = PurePosixPath(".local/state/harness-devkit/install-state.json")


@dataclass(frozen=True)
class Hooks:
    shape: str
    unsupported: tuple[str, ...]
    unsupported_capabilities: tuple[str, ...]


@dataclass(frozen=True)
class Install:
    npm: str | None
    brew: str | None


@dataclass(frozen=True)
class Bootstrap:
    kind: str
    target: str


@dataclass(frozen=True)
class HarnessSpec:
    key: str
    name: str
    order: int
    detect: str
    skills_dir: str
    shared_skills: bool
    hooks: Hooks
    tool_names: dict[str, str]
    model_tiers: dict[str, str]
    headless: str | None
    install: Install
    bootstrap: Bootstrap


@dataclass(frozen=True)
class FileRecord:
    sha256: str
    ownership: str


@dataclass(frozen=True)
class HarnessRecord:
    commit: str
    installed_at: str
    files: dict[str, FileRecord]


@dataclass(frozen=True)
class InstallState:
    harnesses: dict[str, HarnessRecord] = field(default_factory=dict)
    schema: int = STATE_SCHEMA


@dataclass(frozen=True)
class HarnessStatus:
    key: str
    commit: str
    modified: tuple[str, ...]
    missing: tuple[str, ...]


class StateCorruptError(ValueError):
    """The install-state file exists but cannot be trusted; nothing may act on it."""

    def __init__(self, path: Path) -> None:
        super().__init__(f"state file unreadable: {path}")


# ── validation helpers ───────────────────────────────────────────────────────

def _obj(raw: object, where: str) -> dict[str, object]:
    if not isinstance(raw, dict):
        raise ValueError(f"{where}: expected a JSON object")
    return cast(dict[str, object], raw)


def _get(obj: dict[str, object], name: str, kind: type[T], where: str) -> T:
    if name not in obj:
        raise ValueError(f"{where}: missing field '{name}'")
    value = obj[name]
    if (kind is int and isinstance(value, bool)) or not isinstance(value, kind):
        raise ValueError(f"{where}: field '{name}' must be {kind.__name__}")
    return cast(T, value)


def _opt_str(obj: dict[str, object], name: str, where: str) -> str | None:
    if name not in obj:
        raise ValueError(f"{where}: missing field '{name}'")
    value = obj[name]
    if value is not None and not isinstance(value, str):
        raise ValueError(f"{where}: field '{name}' must be a string or null")
    return cast("str | None", value)


def _str_list(obj: dict[str, object], name: str, where: str) -> tuple[str, ...]:
    items = _get(obj, name, list, where)
    if not all(isinstance(i, str) for i in items):
        raise ValueError(f"{where}: field '{name}' must be a list of strings")
    return tuple(cast(list[str], items))


def _str_map(obj: dict[str, object], name: str, where: str) -> dict[str, str]:
    mapping = _get(obj, name, dict, where)
    if not all(isinstance(v, str) for v in mapping.values()):
        raise ValueError(f"{where}: field '{name}' must map strings to strings")
    return cast(dict[str, str], mapping)


def _known_only(obj: dict[str, object], allowed: frozenset[str], where: str) -> None:
    unknown = sorted(set(obj) - allowed)
    if unknown:
        raise ValueError(f"{where}: unknown field(s): {', '.join(unknown)}")


def _home_relative(value: str, where: str) -> str:
    """A path that stays under the target home: relative, no '..', no '~' expansion."""
    parts = PurePosixPath(value).parts
    if not value or value.startswith(("/", "~")) or ".." in parts:
        raise ValueError(f"{where}: path {value!r} must be relative to home, without '..'")
    return value


# ── registry ─────────────────────────────────────────────────────────────────

def _load_spec(path: Path) -> HarnessSpec:
    where = str(path)
    try:
        raw = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, UnicodeDecodeError, json.JSONDecodeError) as exc:
        raise ValueError(f"{where}: unreadable harness spec: {exc}") from exc
    obj = _obj(raw, where)
    _known_only(obj, SPEC_FIELDS, where)

    key = _get(obj, "key", str, where)
    if not KEY_RE.fullmatch(key):
        raise ValueError(f"{where}: invalid harness key {key!r}")
    if key != path.parent.name:
        raise ValueError(f"{where}: key {key!r} does not match its directory {path.parent.name!r}")

    detect = _get(obj, "detect", str, where)
    if detect and not DETECT_RE.fullmatch(detect):
        raise ValueError(f"{where}: detect {detect!r} must be a bare binary name")

    skills_dir = _home_relative(_get(obj, "skills_dir", str, where), where)
    shared = _get(obj, "shared_skills", bool, where)
    if shared != (skills_dir == ".agents/skills"):
        raise ValueError(f"{where}: shared_skills must be true exactly when skills_dir is .agents/skills")

    hooks_obj = _obj(_get(obj, "hooks", dict, where), f"{where}#hooks")
    _known_only(hooks_obj, frozenset({"shape", "unsupported", "unsupported_capabilities"}), f"{where}#hooks")
    shape = _get(hooks_obj, "shape", str, where)
    if shape not in SHAPES:
        raise ValueError(f"{where}: hooks.shape {shape!r} is not one of {sorted(SHAPES)}")

    tiers = _str_map(obj, "model_tiers", where)
    if not set(tiers) <= TIERS:
        raise ValueError(f"{where}: model_tiers keys must be among {sorted(TIERS)}")

    install_obj = _obj(_get(obj, "install", dict, where), f"{where}#install")
    _known_only(install_obj, frozenset({"npm", "brew"}), f"{where}#install")

    boot_obj = _obj(_get(obj, "bootstrap", dict, where), f"{where}#bootstrap")
    _known_only(boot_obj, frozenset({"kind", "target"}), f"{where}#bootstrap")
    kind = _get(boot_obj, "kind", str, where)
    if kind not in BOOTSTRAP_KINDS:
        raise ValueError(f"{where}: bootstrap.kind {kind!r} is not one of {sorted(BOOTSTRAP_KINDS)}")

    order = _get(obj, "order", int, where)
    if order < 1:
        raise ValueError(f"{where}: order must be >= 1")

    return HarnessSpec(
        key=key,
        name=_get(obj, "name", str, where),
        order=order,
        detect=detect,
        skills_dir=skills_dir,
        shared_skills=shared,
        hooks=Hooks(
            shape=shape,
            unsupported=_str_list(hooks_obj, "unsupported", where),
            unsupported_capabilities=_str_list(hooks_obj, "unsupported_capabilities", where),
        ),
        tool_names=_str_map(obj, "tool_names", where),
        model_tiers=tiers,
        headless=_opt_str(obj, "headless", where),
        install=Install(
            npm=_opt_str(install_obj, "npm", where),
            brew=_opt_str(install_obj, "brew", where),
        ),
        bootstrap=Bootstrap(kind=kind, target=_get(boot_obj, "target", str, where)),
    )


def load_registry(harness_root: Path) -> dict[str, HarnessSpec]:
    """Load and validate harnesses/<key>/harness.json for every key. Any invalid spec raises ValueError."""
    registry: dict[str, HarnessSpec] = {}
    for path in sorted(harness_root.glob("*/harness.json")):
        spec = _load_spec(path)
        if spec.key in registry:
            raise ValueError(f"{path}: duplicate harness key {spec.key!r}")
        registry[spec.key] = spec
    if not registry:
        raise ValueError(f"{harness_root}: no harness.json files found")
    return registry


def parse_keys(raw: list[str], registry: dict[str, HarnessSpec]) -> list[str]:
    """Split comma lists and repeated flags into registry keys, in first-seen order, duplicates dropped."""
    keys: list[str] = []
    for item in raw:
        for token in item.split(","):
            if token not in registry:
                valid = ", ".join(s.key for s in sorted(registry.values(), key=lambda s: s.order))
                raise ValueError(f"unknown harness {token!r}; valid keys: {valid}")
            if token not in keys:
                keys.append(token)
    if not keys:
        raise ValueError("no harness key given")
    return keys


# ── install state ────────────────────────────────────────────────────────────

def state_path(home: Path) -> Path:
    return home / STATE_RELPATH


def _state_from_json(raw: object) -> InstallState:
    """Build a state from parsed JSON; any shape or value violation is corruption, never a partial read."""
    obj = _obj(raw, "state")
    if obj.get("schema") != STATE_SCHEMA:
        raise ValueError("schema")
    harnesses_raw = _obj(obj.get("harnesses"), "harnesses")
    harnesses: dict[str, HarnessRecord] = {}
    for key, rec_raw in harnesses_raw.items():
        if not KEY_RE.fullmatch(key):
            raise ValueError("harness key")
        rec = _obj(rec_raw, key)
        files_raw = _obj(rec.get("files"), key)
        files: dict[str, FileRecord] = {}
        for rel, frec_raw in files_raw.items():
            _home_relative(rel, key)
            frec = _obj(frec_raw, rel)
            sha = frec.get("sha256")
            ownership = frec.get("ownership")
            if not isinstance(sha, str) or ownership not in OWNERSHIP:
                raise ValueError("file record")
            files[rel] = FileRecord(sha256=sha, ownership=cast(str, ownership))
        commit = rec.get("commit")
        installed_at = rec.get("installed_at")
        if not isinstance(commit, str) or not isinstance(installed_at, str):
            raise ValueError("harness record")
        harnesses[key] = HarnessRecord(commit=commit, installed_at=installed_at, files=files)
    return InstallState(harnesses=harnesses)


def read_state(path: Path) -> InstallState:
    """Missing file → empty state. Unreadable or malformed file → StateCorruptError, never a guess."""
    try:
        text = path.read_text(encoding="utf-8")
    except FileNotFoundError:
        return InstallState()
    except (OSError, UnicodeDecodeError) as exc:
        raise StateCorruptError(path) from exc
    try:
        return _state_from_json(json.loads(text))
    except (ValueError, TypeError) as exc:
        raise StateCorruptError(path) from exc


def write_state(path: Path, state: InstallState) -> None:
    """Write via a sibling temp file and os.replace, so a reader sees the old or the new state, never half."""
    path.parent.mkdir(parents=True, exist_ok=True)
    payload = json.dumps(dataclasses.asdict(state), indent=2, sort_keys=True) + "\n"
    fd, tmp = tempfile.mkstemp(dir=path.parent, prefix=path.name + ".", suffix=".tmp")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            handle.write(payload)
            handle.flush()
            os.fsync(handle.fileno())
        os.replace(tmp, path)
    except BaseException:
        with contextlib.suppress(FileNotFoundError):
            os.unlink(tmp)
        raise


# ── check ────────────────────────────────────────────────────────────────────

def _sha256(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def check(home: Path, state: InstallState) -> list[HarnessStatus]:
    """Compare every recorded file's sha256 with the home. Read-only: nothing is written."""
    home_real = home.resolve()
    statuses: list[HarnessStatus] = []
    for key in sorted(state.harnesses):
        record = state.harnesses[key]
        modified: list[str] = []
        missing: list[str] = []
        for rel in sorted(record.files):
            target = home / rel
            if not target.exists():
                missing.append(rel)
                continue
            # A recorded path that resolves outside the home cannot be verified as ours: report it as modified.
            if not target.resolve().is_relative_to(home_real):
                modified.append(rel)
                continue
            if _sha256(target) != record.files[rel].sha256:
                modified.append(rel)
        statuses.append(HarnessStatus(key=key, commit=record.commit,
                                      modified=tuple(modified), missing=tuple(missing)))
    return statuses


# ── CLI ──────────────────────────────────────────────────────────────────────

def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(prog="harness_install.py", description=__doc__.splitlines()[0])
    parser.add_argument("--check", action="store_true", required=True,
                        help="report recorded installs and modified files; never writes")
    parser.add_argument("--home", type=Path, default=Path.home(), help="target home (default: $HOME)")
    args = parser.parse_args(argv)
    if ".." in args.home.parts:
        parser.error("--home must not contain a '..' segment")
    home = args.home.resolve()

    try:
        state = read_state(state_path(home))
        statuses = check(home, state)
    except (OSError, ValueError) as exc:
        print(f"check failed: {exc}", file=sys.stderr)
        return 1

    if not statuses:
        print("no harness installs recorded")
        return 0
    for status in statuses:
        print(f"{status.key}  commit {status.commit}")
        for rel in status.modified:
            print(f"  modified: {rel}")
        for rel in status.missing:
            print(f"  missing: {rel}")
        if not status.modified and not status.missing:
            print("  all recorded files match their sha256")
    return 0


if __name__ == "__main__":
    sys.exit(main())
