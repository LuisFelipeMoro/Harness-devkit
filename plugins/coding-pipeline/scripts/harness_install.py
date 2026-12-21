#!/usr/bin/env python3
"""Harness install core: registry loading, key parsing, install state, plan/apply/uninstall, and --check.

load_registry() reads one harness.json per directory under harnesses/ and validates every field
before any caller can use it, because a registry key becomes a path segment. parse_keys() turns the
raw --harness values into registry keys. read_state()/write_state() own the install-state file,
which records a sha256 per owned file. plan_install() asks the harness adapter for its files and
adds deletes for files a previous commit shipped. apply() validates every path under the home before
the first write, then writes, deletes or keeps each file by its recorded hash. uninstall() removes
only what the state records, releasing shared files another harness still references. check() reads
state and compares hashes; it never writes. Stdlib only.

CLI:
  harness_install.py --harness KEYS [--src DIR] [--home DIR] [--dry-run] [--force] [--dsh-profile NAME]
  harness_install.py --uninstall KEYS [--home DIR] [--force]
  harness_install.py --check [--home DIR]    report recorded installs and modified files; never writes
"""
from __future__ import annotations

import argparse
import contextlib
import dataclasses
import fcntl
import functools
import hashlib
import importlib.util
import json
import os
import re
import subprocess
import sys
import tempfile
from collections.abc import Callable, Iterator
from dataclasses import dataclass, field
from datetime import datetime, timezone
from pathlib import Path, PurePosixPath
from types import ModuleType
from typing import TypeVar, cast

T = TypeVar("T")

KEY_RE = re.compile(r"[a-z][a-z0-9-]{0,31}")
PROFILE_RE = re.compile(r"[A-Za-z0-9_-]{1,64}")
SHA_RE = re.compile(r"[0-9a-f]{40}")
DETECT_RE = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]*")
ENV_NAME_RE = re.compile(r"[A-Z_][A-Z0-9_]*")
SHAPES = frozenset({"settings", "hooks-json", "plugin", "bridge", "none"})
BOOTSTRAP_KINDS = frozenset({"include-line", "managed-block", "plugin", "print"})
TIERS = frozenset({"haiku", "sonnet", "opus"})
OWNERSHIP = frozenset({"whole", "partial", "shared", "json-entries"})
# json-entries: a JSON file shared with the user (hooks.json). A hook group is devkit-owned when one of its
# commands runs a script under the devkit home's hooks/ dir (mirrors wire-claude-settings.py is_ours).
DEVKIT_HOOK_CMD = re.compile(r"/\.agents/harness-devkit/hooks/[A-Za-z0-9._-]+\.sh\b")
SPEC_FIELDS = frozenset({
    "key", "name", "order", "detect", "skills_dir", "shared_skills", "hooks",
    "tool_names", "model_tiers", "headless", "install", "bootstrap", "auth_env",
})
STATE_SCHEMA = 1
# Whole-file ownership: the record's sha256 is the whole file, so every claimant of the path holds the same digest.
WHOLE_FILE = frozenset({"whole", "shared"})
# The commit a run that failed part-way records. It never equals a source commit, so --check reports the install stale.
INCOMPLETE_COMMIT = ""
STATE_RELPATH = PurePosixPath(".local/state/harness-devkit/install-state.json")
DEVKIT_HOME = ".agents/harness-devkit"
DEVKIT_SCRIPTS = ("estimate-run.py", "harness-metrics.py", "headless.py", "drive.py",
                  "tasks_state.py", "symbol-index.py")
REPO_ROOT = Path(__file__).resolve().parents[3]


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
    auth_env: tuple[str, ...] = ()   # env variables that can carry the harness's credentials (smoke preflight)


@dataclass(frozen=True)
class FileRecord:
    sha256: str
    ownership: str
    begin: str | None = None   # partial only: the managed block starts at the line holding this marker
    end: str | None = None     # partial only: the managed block ends at the line holding this marker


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
    up_to_date: bool | None = None   # None when the source commit is unknown


class StateCorruptError(ValueError):
    """The install-state file exists but cannot be trusted; nothing may act on it."""

    def __init__(self, path: Path) -> None:
        super().__init__(f"state file unreadable: {path}")


class HomeEscapeError(ValueError):
    """A write path resolves outside the target home; the harness is refused before any write."""


@dataclass(frozen=True)
class FileOp:
    """One planned filesystem action. action: write | delete | release (drop this harness's claim, touch no disk)."""
    action: str
    rel: str                       # home-relative path; the key in the state file
    target: Path                   # home / rel; resolved and checked against home before any write
    data: bytes = b""              # write only: whole content, or the managed block for partial ownership
    ownership: str = "whole"
    mode: int = 0o644
    begin: str | None = None
    end: str | None = None
    recorded: FileRecord | None = None   # what the state last recorded for this path (this harness or another)
    # Whole-file writes only. The real install copies this file without a hash check (install-global.sh), and any
    # edit to a recorded file is refused before the ops are planned, so a differing file is not "modified" here.
    unchecked_copy: bool = False


@dataclass(frozen=True)
class InstallOptions:
    force: bool = False
    dry_run: bool = False
    dsh_profile: str | None = None
    recorded: dict[str, FileRecord] = field(default_factory=dict)   # this harness's files as state last recorded them
    # Adapters append here instead of printing. notes print on a first install, a run that writes, or --verbose;
    # actions print every run, because each one names a step the user still has to take.
    notes: list[str] = field(default_factory=list)
    actions: list[str] = field(default_factory=list)


@dataclass
class ApplyReport:
    written: list[str] = field(default_factory=list)
    unchanged: list[str] = field(default_factory=list)
    deleted: list[str] = field(default_factory=list)
    released: list[str] = field(default_factory=list)   # still referenced by another harness
    kept: list[str] = field(default_factory=list)       # user-modified; "rel: reason"
    records: dict[str, FileRecord] = field(default_factory=dict)   # what this harness still owns afterwards

    @property
    def changed(self) -> bool:
        return bool(self.written or self.deleted or self.released)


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


def _opt_env_names(obj: dict[str, object], name: str, where: str) -> tuple[str, ...]:
    """An optional list of environment variable names; absent means none."""
    if name not in obj:
        return ()
    items = _get(obj, name, list, where)
    for item in items:
        if not isinstance(item, str) or not ENV_NAME_RE.fullmatch(item):
            raise ValueError(f"{where}: field '{name}' must list environment variable names matching ^[A-Z_][A-Z0-9_]*$")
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
        auth_env=_opt_env_names(obj, "auth_env", where),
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

def state_path(home: Path | None) -> Path:
    """An explicit home keeps its state under that home (test isolation). Without one, the state follows
    $XDG_STATE_HOME when it is an absolute path, else ~/.local/state."""
    if home is not None:
        return home / STATE_RELPATH
    xdg = os.environ.get("XDG_STATE_HOME", "")
    base = Path(xdg) if xdg and Path(xdg).is_absolute() else Path.home() / ".local" / "state"
    return base / "harness-devkit" / "install-state.json"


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
            begin, end = frec.get("begin"), frec.get("end")
            if not isinstance(sha, str) or ownership not in OWNERSHIP:
                raise ValueError("file record")
            if ownership == "partial" and not (isinstance(begin, str) and isinstance(end, str)):
                raise ValueError("partial record without markers")
            if ownership != "partial" and (begin is not None or end is not None):
                raise ValueError("markers on a whole or shared record")
            files[rel] = FileRecord(sha256=sha, ownership=cast(str, ownership), begin=begin, end=end)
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


@contextlib.contextmanager
def _state_lock(state_file: Path, may_create: bool, dry_run: bool = False) -> Iterator[None]:
    """Exclusive lock over one run's read-state, apply and write-state span. Without it, two installers on one home
    both read the old state and the later write drops the other's records. A run that may not create the state
    directory (dry run, uninstall) and finds none takes no lock and creates nothing. A dry run writes nothing, the
    lock file included: it shares the writers' lock when that file exists, and takes none when it does not."""
    lock = state_file.with_name(state_file.name + ".lock")
    if dry_run:
        try:
            handle = open(lock, "r", encoding="utf-8")
        except FileNotFoundError:
            yield
            return
        with handle:
            fcntl.flock(handle.fileno(), fcntl.LOCK_SH)
            try:
                yield
            finally:
                fcntl.flock(handle.fileno(), fcntl.LOCK_UN)
        return
    if not may_create and not state_file.parent.is_dir():
        yield
        return
    state_file.parent.mkdir(parents=True, exist_ok=True)
    with open(lock, "a", encoding="utf-8") as handle:
        fcntl.flock(handle.fileno(), fcntl.LOCK_EX)
        try:
            yield
        finally:
            fcntl.flock(handle.fileno(), fcntl.LOCK_UN)


# ── check ────────────────────────────────────────────────────────────────────

def _digest(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def block_span(text: str, begin: str, end: str) -> tuple[int, int] | None:
    """Character span of a managed block, whole lines from the begin marker through the end marker.
    None when there is no begin marker. A begin marker without its end marker raises: the file is
    half-owned, and nothing may act on it."""
    start = text.find(begin)
    if start < 0:
        return None
    stop = text.find(end, start + len(begin))
    if stop < 0:
        raise ValueError(f"managed block {begin!r} has no end marker {end!r}")
    line_start = text.rfind("\n", 0, start) + 1
    newline = text.find("\n", stop + len(end))
    line_stop = len(text) if newline < 0 else newline + 1
    return line_start, line_stop


def _entries_doc(data: bytes, where: str) -> dict[str, object]:
    """Parse a json-entries file. Anything but a JSON object is refused: nothing may act on a half-read file."""
    try:
        raw = json.loads(data.decode("utf-8"))
    except (UnicodeDecodeError, json.JSONDecodeError) as exc:
        raise ValueError(f"{where}: not valid JSON ({exc})") from exc
    if not isinstance(raw, dict):
        raise ValueError(f"{where}: not a JSON object")
    return raw


def _hooks_obj(doc: dict[str, object], where: str) -> dict[str, object]:
    hooks = doc.get("hooks", {})
    if not isinstance(hooks, dict):
        raise ValueError(f"{where}: 'hooks' is not a JSON object")
    return hooks


def _event_groups(doc: dict[str, object], event: str, where: str) -> list[object]:
    groups = _hooks_obj(doc, where).get(event, [])
    if not isinstance(groups, list):
        raise ValueError(f"{where}: hooks.{event} is not a list")
    return groups


def _group_owned(group: object) -> bool:
    if not isinstance(group, dict) or not isinstance(group.get("hooks"), list):
        return False
    return any(isinstance(h, dict) and DEVKIT_HOOK_CMD.search(str(h.get("command", ""))) is not None
               for h in group["hooks"])


def _owned_entries_digest(doc: dict[str, object], where: str) -> str:
    """sha256 over the devkit-owned groups only: user edits to their own hooks never count as modification."""
    owned = [[event, group] for event in sorted(_hooks_obj(doc, where))
             for group in _event_groups(doc, event, where) if _group_owned(group)]
    return _digest(json.dumps(owned, sort_keys=True, separators=(",", ":")).encode("utf-8"))


def _merge_entries(current: dict[str, object], devkit: dict[str, object], where: str) -> dict[str, object]:
    """Install: the devkit's groups replace the owned groups per event; the user's groups and keys stay."""
    hooks = dict(_hooks_obj(current, where))
    incoming = _hooks_obj(devkit, where)
    for event in sorted(set(hooks) | set(incoming)):
        kept = [g for g in _event_groups(current, event, where) if not _group_owned(g)]
        groups = kept + list(cast(list[object], incoming.get(event, [])))
        if groups:
            hooks[event] = groups
        else:
            hooks.pop(event, None)
    return {**current, "hooks": hooks}


def _strip_entries(current: dict[str, object], where: str) -> dict[str, object]:
    """Uninstall: only the devkit-owned groups go; every other key and group is kept as the user wrote it."""
    if "hooks" not in current:
        return dict(current)
    hooks: dict[str, object] = {}
    for event in sorted(_hooks_obj(current, where)):
        kept = [g for g in _event_groups(current, event, where) if not _group_owned(g)]
        if kept:
            hooks[event] = kept
    return {**current, "hooks": hooks}


def _owned_digest(target: Path, rec: FileRecord) -> str | None:
    """sha256 of what the record owns: the whole file, or only the managed block for partial ownership.
    None when the file or the owned block is absent."""
    if not target.is_file():
        return None
    data = target.read_bytes()
    if rec.ownership == "json-entries":
        return _owned_entries_digest(_entries_doc(data, str(target)), str(target))
    if rec.ownership != "partial":
        return _digest(data)
    text = data.decode("utf-8")
    span = block_span(text, cast(str, rec.begin), cast(str, rec.end))
    return None if span is None else _digest(text[span[0]:span[1]].encode("utf-8"))


def source_commit(src: Path) -> str | None:
    """HEAD of the source checkout, or None when it cannot be read. Argument array only (SEC-1)."""
    try:
        done = subprocess.run(["git", "-C", str(src), "rev-parse", "HEAD"],
                              capture_output=True, text=True, timeout=10, check=False)
    except (OSError, subprocess.SubprocessError):
        return None
    out = done.stdout.strip()
    return out if done.returncode == 0 and SHA_RE.fullmatch(out) else None


def check(home: Path, state: InstallState, source: str | None = None) -> list[HarnessStatus]:
    """Compare every recorded file's sha256 with the home, and each install's commit with the source.
    Read-only: nothing is written. A None source leaves up_to_date unknown (None)."""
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
            try:
                digest = _owned_digest(target, record.files[rel])
            except (OSError, ValueError):
                digest = None   # unreadable or unparseable block: not verifiable, so reported as modified
            if digest != record.files[rel].sha256:
                modified.append(rel)
        up_to_date = None if source is None else record.commit == source
        statuses.append(HarnessStatus(key=key, commit=record.commit, modified=tuple(modified),
                                      missing=tuple(missing), up_to_date=up_to_date))
    return statuses


# ── source files ─────────────────────────────────────────────────────────────

def _files(root: Path, pattern: str) -> list[Path]:
    return sorted(p for p in root.glob(pattern) if p.is_file()) if root.is_dir() else []


def read_op(rel: str, source: Path, home: Path, ownership: str) -> FileOp:
    if not source.is_file():
        raise ValueError(f"source file missing: {source}")
    return FileOp(action="write", rel=rel, target=home / rel, data=source.read_bytes(),
                  ownership=ownership, mode=source.stat().st_mode & 0o777)


def copy_skills(spec: HarnessSpec, src: Path, home: Path) -> list[FileOp]:
    """Every plugin skill's SKILL.md and references/*.md, under the harness's skills_dir."""
    ownership = "shared" if spec.shared_skills else "whole"
    ops: list[FileOp] = []
    names: set[str] = set()
    for skill_md in sorted((src / "plugins").glob("*/skills/*/SKILL.md")):
        skill = skill_md.parent
        if skill.name in names:
            raise ValueError(f"duplicate skill name {skill.name!r}")
        names.add(skill.name)
        base = f"{spec.skills_dir}/{skill.name}"
        ops.append(read_op(f"{base}/SKILL.md", skill_md, home, ownership))
        for ref in _files(skill / "references", "*.md"):
            ops.append(read_op(f"{base}/references/{ref.name}", ref, home, ownership))
    return ops


def copy_devkit_home(src: Path, home: Path) -> list[FileOp]:
    """AC21: the shared tree non-Claude harnesses stage under ~/.agents/harness-devkit/, every op shared.
    The per-harness harnesses/<key>/tools.md comes from tools_md_op()."""
    plugins = src / "plugins"
    core = plugins / "coding-pipeline"
    pairs: list[tuple[str, Path]] = [("STANDARDS.md", core / "STANDARDS.md")]
    for refdir in sorted(plugins.glob("*/references")):
        for ref in sorted(refdir.rglob("*.md")):
            pairs.append((f"references/{ref.relative_to(refdir).as_posix()}", ref))
    for agents in sorted(plugins.glob("*/agents")):
        pairs += [(f"agents/{p.name}", p) for p in _files(agents, "*.md")]
    for hooks in sorted(plugins.glob("*/hooks")):
        pairs += [(f"hooks/{p.name}", p) for p in _files(hooks, "*.sh")]
    pairs += [(f"git-hooks/{p.name}", p) for p in _files(core / "git-hooks", "*")]
    pairs += [(f"scripts/verify/{p.name}", p) for p in _files(core / "scripts" / "verify", "*.sh")]
    pairs += [(f"scripts/verify/{p.name}", p) for p in _files(core / "scripts" / "verify", "*.py")]
    pairs += [(f"scripts/{name}", core / "scripts" / name) for name in DEVKIT_SCRIPTS]
    rels = [rel for rel, _ in pairs]
    if len(set(rels)) != len(rels):
        raise ValueError("devkit home: two sources map to one path")
    return [read_op(f"{DEVKIT_HOME}/{rel}", path, home, "shared") for rel, path in pairs]


def tools_md_op(src: Path, home: Path, key: str) -> FileOp:
    """The harness's own tool mapping, staged into the devkit home (AC21)."""
    source = src / "plugins" / "coding-pipeline" / "harnesses" / key / "tools.md"
    return read_op(f"{DEVKIT_HOME}/harnesses/{key}/tools.md", source, home, "shared")


def harness_json_op(src: Path, home: Path, key: str) -> FileOp:
    """The harness's model_tiers map, staged next to tools.md (AC5): the installed drive.py resolves --model through it."""
    source = src / "plugins" / "coding-pipeline" / "harnesses" / key / "harness.json"
    return read_op(f"{DEVKIT_HOME}/harnesses/{key}/harness.json", source, home, "shared")


# ── plan / apply / uninstall ─────────────────────────────────────────────────

def _adapter_path(key: str, src: Path) -> Path:
    return src / "plugins" / "coding-pipeline" / "harnesses" / key / "adapter.py"


@functools.lru_cache(maxsize=None)
def _adapter_module(key: str, path: Path) -> ModuleType:
    """harnesses/<key>/adapter.py, executed once per path. Adapters import this module by name, so the running
    copy is registered under that name."""
    ident = key.replace("-", "_")
    scripts_dir = str(Path(__file__).resolve().parent)
    if scripts_dir not in sys.path:
        sys.path.insert(0, scripts_dir)
    sys.modules.setdefault("harness_install", sys.modules[__name__])
    module_spec = importlib.util.spec_from_file_location(f"harness_adapter_{ident}", path)
    if module_spec is None or module_spec.loader is None:
        raise ValueError(f"{key}: cannot load adapter {path}")
    module = importlib.util.module_from_spec(module_spec)
    module_spec.loader.exec_module(module)
    return module


def _load_adapter(key: str, src: Path) -> Callable[..., list[FileOp]]:
    """Load harnesses/<key>/adapter.py and return its adapter_<key>(spec, src, home, opts) function."""
    ident = key.replace("-", "_")
    path = _adapter_path(key, src)
    if not path.is_file():
        raise ValueError(f"{key}: adapter missing at {path}")
    adapter = getattr(_adapter_module(key, path), f"adapter_{ident}", None)
    if not callable(adapter):
        raise ValueError(f"{path}: no adapter_{ident} function")
    return cast(Callable[..., list[FileOp]], adapter)


def _claimed_elsewhere(state: InstallState, key: str, rel: str) -> bool:
    return any(rel in record.files for other, record in state.harnesses.items() if other != key)


def plan_install(key: str, spec: HarnessSpec, src: Path, home: Path, state: InstallState,
                 opts: InstallOptions) -> list[FileOp]:
    """The adapter's writes for this key, plus a delete (or release, when another harness still references
    it) for every file the previous install of this key shipped and this commit no longer does."""
    own = state.harnesses[key].files if key in state.harnesses else {}
    ops = list(_load_adapter(key, src)(spec, src, home, dataclasses.replace(opts, recorded=dict(own))))
    if len({op.rel for op in ops}) != len(ops):
        raise ValueError(f"{key}: adapter planned two operations on one path")
    planned: list[FileOp] = []
    for op in ops:
        recorded = own.get(op.rel)
        if recorded is None:
            recorded = next((r.files[op.rel] for r in state.harnesses.values() if op.rel in r.files), None)
        planned.append(dataclasses.replace(op, recorded=recorded))
    wanted = {op.rel for op in ops}
    for rel, rec in sorted(own.items()):
        if rel in wanted:
            continue
        action = "release" if _claimed_elsewhere(state, key, rel) else "delete"
        planned.append(FileOp(action=action, rel=rel, target=home / rel, ownership=rec.ownership,
                              begin=rec.begin, end=rec.end, recorded=rec))
    return planned


def uninstall_ops(key: str, home: Path, state: InstallState) -> list[FileOp]:
    """Delete every file the state records for this key, except files another harness still references."""
    record = state.harnesses.get(key)
    if record is None:
        return []
    return [FileOp(action="release" if _claimed_elsewhere(state, key, rel) else "delete", rel=rel,
                   target=home / rel, ownership=rec.ownership, begin=rec.begin, end=rec.end, recorded=rec)
            for rel, rec in sorted(record.files.items())]


def _write_bytes(target: Path, data: bytes, mode: int) -> None:
    """Atomic write: a sibling temp file, then os.replace, so a reader sees the old or the new content."""
    target.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=target.parent, prefix=target.name + ".", suffix=".tmp")
    try:
        with os.fdopen(fd, "wb") as handle:
            handle.write(data)
            handle.flush()
            os.fsync(handle.fileno())
        os.chmod(tmp, mode)
        os.replace(tmp, target)
    except BaseException:
        with contextlib.suppress(FileNotFoundError):
            os.unlink(tmp)
        raise


def _prune(path: Path, home: Path) -> None:
    """Remove now-empty parent directories, never the home itself and never anything outside it."""
    parent = path.parent
    while home in parent.parents:
        try:
            parent.rmdir()
        except OSError:
            return
        parent = parent.parent


def _decide_entries_write(op: FileOp, current: bytes | None, opts: InstallOptions) -> tuple[str, bytes | None, FileRecord | None, str]:
    """op.data is the devkit's own groups as a JSON object; they merge beside the user's groups and keys."""
    where = str(op.target)
    devkit = _entries_doc(op.data, where)
    base = _entries_doc(current, where) if current is not None else {}
    owned_now = None if current is None else _owned_entries_digest(base, where)
    modified = op.recorded is not None and owned_now is not None and owned_now != op.recorded.sha256
    payload = (json.dumps(_merge_entries(base, devkit, where), indent=2) + "\n").encode("utf-8")
    record = FileRecord(sha256=_owned_entries_digest(devkit, where), ownership="json-entries")
    if current is not None and payload == current:
        return "unchanged", None, record, ""
    if modified and not opts.force:
        return "kept", None, op.recorded, "devkit hooks modified since install (use --force to replace)"
    return "write", payload, record, ""


def _decide_entries_delete(op: FileOp, current: bytes, opts: InstallOptions) -> tuple[str, bytes | None, FileRecord | None, str]:
    where = str(op.target)
    base = _entries_doc(current, where)
    modified = op.recorded is None or _owned_entries_digest(base, where) != op.recorded.sha256
    if modified and not opts.force:
        return "kept", None, op.recorded, "devkit hooks modified since install (use --force to remove)"
    stripped = _strip_entries(base, where)
    if set(stripped) <= {"hooks"} and not stripped.get("hooks"):
        return "remove", None, None, ""
    return "strip", (json.dumps(stripped, indent=2) + "\n").encode("utf-8"), None, ""


def _decide_write(op: FileOp, current: bytes | None, opts: InstallOptions) -> tuple[str, bytes | None, FileRecord | None, str]:
    if op.ownership == "json-entries":
        return _decide_entries_write(op, current, opts)
    if op.ownership == "partial":
        block = op.data if op.data.endswith(b"\n") else op.data + b"\n"
        text = (current or b"").decode("utf-8")
        span = block_span(text, cast(str, op.begin), cast(str, op.end))
        owned_now = None if span is None else _digest(text[span[0]:span[1]].encode("utf-8"))
        # A partial file is shared with the user, so an absent block is inserted, not treated as an edit.
        modified = op.recorded is not None and owned_now != op.recorded.sha256
        block_text = block.decode("utf-8")
        if span is None:
            separator = "" if (not text or text.endswith("\n")) else "\n"
            payload = (text + separator + block_text).encode("utf-8")
        else:
            payload = (text[:span[0]] + block_text + text[span[1]:]).encode("utf-8")
        record = FileRecord(sha256=_digest(block), ownership="partial", begin=op.begin, end=op.end)
    else:
        payload = op.data
        owned_now = None if current is None else _digest(current)
        modified = (not op.unchecked_copy and current is not None
                    and (op.recorded is None or owned_now != op.recorded.sha256))
        record = FileRecord(sha256=_digest(payload), ownership=op.ownership)
    if current is not None and payload == current:
        return "unchanged", None, record, ""
    if modified and not opts.force:
        return "kept", None, op.recorded, "modified since install (use --force to replace)"
    return "write", payload, record, ""


def _decide_delete(op: FileOp, current: bytes | None, opts: InstallOptions) -> tuple[str, bytes | None, FileRecord | None, str]:
    if current is None:
        return "gone", None, None, ""
    if op.ownership == "json-entries":
        return _decide_entries_delete(op, current, opts)
    if op.ownership == "partial":
        text = current.decode("utf-8")
        span = block_span(text, cast(str, op.begin), cast(str, op.end))
        owned_now = None if span is None else _digest(text[span[0]:span[1]].encode("utf-8"))
        modified = op.recorded is not None and owned_now != op.recorded.sha256
        if modified and not opts.force:
            return "kept", None, op.recorded, "managed block modified since install (use --force to remove)"
        if span is None:
            return "gone", None, None, ""
        remainder = text[:span[0]] + text[span[1]:]
        if not remainder.strip():
            return "remove", None, None, ""
        return "strip", remainder.encode("utf-8"), None, ""
    modified = op.recorded is None or _digest(current) != op.recorded.sha256
    if modified and not opts.force:
        return "kept", None, op.recorded, "modified since install (use --force to remove)"
    return "remove", None, None, ""


def apply(ops: list[FileOp], home: Path, opts: InstallOptions, report: ApplyReport | None = None) -> ApplyReport:
    """Validate every path under the home first, decide every op, then perform them. A refused path or an
    unparseable managed block raises before any write, so one harness never lands half-applied. A write that
    raises part-way leaves what it did in the caller's report, so the caller can record those files."""
    home_real = home.resolve()
    for op in ops:
        resolved = op.target.resolve()
        if resolved == home_real or not resolved.is_relative_to(home_real):
            raise HomeEscapeError(f"refusing {op.rel}: resolves to {resolved}, outside {home_real}")
    decided: list[tuple[FileOp, str, bytes | None, FileRecord | None, str]] = []
    for op in ops:
        if op.action == "release":
            decided.append((op, "released", None, None, ""))
            continue
        current = op.target.read_bytes() if op.target.is_file() else None
        decide = _decide_delete if op.action == "delete" else _decide_write
        outcome, payload, record, note = decide(op, current, opts)
        decided.append((op, outcome, payload, record, note))

    report = ApplyReport() if report is None else report
    for op, outcome, payload, record, note in decided:
        if record is not None:
            report.records[op.rel] = record
        if outcome == "unchanged":
            report.unchanged.append(op.rel)
        elif outcome == "kept":
            report.kept.append(f"{op.rel}: {note}")
        elif outcome == "released":
            report.released.append(op.rel)
        elif outcome == "gone":
            continue
        elif outcome == "write":
            if not opts.dry_run:
                _write_bytes(op.target, cast(bytes, payload), op.mode)
            report.written.append(op.rel)
        else:   # remove | strip
            if not opts.dry_run:
                if outcome == "strip":
                    _write_bytes(op.target, cast(bytes, payload), op.mode)
                else:
                    os.unlink(op.target)
                    _prune(op.target, home_real)
            report.deleted.append(op.rel)
    return report


def _uninstall_hook(key: str, src: Path) -> Callable[..., list[str]] | None:
    """The optional uninstall_<key>(spec, home, opts) hook in harnesses/<key>/adapter.py, or None."""
    path = _adapter_path(key, src)
    if not path.is_file():
        return None
    ident = key.replace("-", "_")
    hook = getattr(_adapter_module(key, path), f"uninstall_{ident}", None)
    if hook is None:
        return None
    if not callable(hook):
        raise ValueError(f"{path}: uninstall_{ident} is not callable")
    return cast(Callable[..., list[str]], hook)


def uninstall(key: str, home: Path, state: InstallState, force: bool, spec: HarnessSpec, src: Path,
              dry_run: bool = False) -> tuple[ApplyReport, list[str]]:
    """Run the adapter's uninstall hook, if it defines one, then remove what the state records for this key.
    Modified files are kept unless force; shared files another harness references are released, not deleted.
    Returns the report and the hook's messages."""
    opts = InstallOptions(force=force, dry_run=dry_run)
    hook = _uninstall_hook(key, src)
    messages = list(hook(spec, home, opts)) if hook is not None else []
    return apply(uninstall_ops(key, home, state), home, opts), messages


def with_harness(state: InstallState, key: str, records: dict[str, FileRecord], commit: str,
                 installed_at: str) -> InstallState:
    """The state with this key's record replaced; an empty record removes the key."""
    harnesses = {k: v for k, v in state.harnesses.items() if k != key}
    if records:
        harnesses[key] = HarnessRecord(commit=commit, installed_at=installed_at,
                                       files=dict(sorted(records.items())))
    return InstallState(harnesses=dict(sorted(harnesses.items())))


def _settled(report: ApplyReport) -> dict[str, FileRecord]:
    """Records of the files this run wrote or found already current: the content on disk now is what they hash."""
    return {rel: report.records[rel] for rel in report.written + report.unchanged if rel in report.records}


def _refresh_claims(state: InstallState, key: str, settled: dict[str, FileRecord]) -> InstallState:
    """A whole-file path this harness just wrote or confirmed holds the same bytes for every other harness that
    claims it, so their recorded sha256 follows. Left stale, that harness reports the file modified and keeps it."""
    harnesses = dict(state.harnesses)
    for other, record in state.harnesses.items():
        if other == key:
            continue
        files = dict(record.files)
        for rel, new in settled.items():
            old = files.get(rel)
            if old is not None and old.ownership in WHOLE_FILE and new.ownership in WHOLE_FILE:
                files[rel] = dataclasses.replace(old, sha256=new.sha256)
        harnesses[other] = dataclasses.replace(record, files=files)
    return InstallState(harnesses=harnesses)


def _partial_records(state: InstallState, key: str, report: ApplyReport) -> dict[str, FileRecord]:
    """What this key still owns after an apply() that raised part-way: its prior records, minus the files this run
    deleted or released, with every file it wrote or confirmed replaced by the new record."""
    prior = state.harnesses[key].files if key in state.harnesses else {}
    kept = {rel: rec for rel, rec in prior.items() if rel not in report.deleted and rel not in report.released}
    kept.update(_settled(report))
    return kept


# ── CLI ──────────────────────────────────────────────────────────────────────

def _print_install(key: str, report: ApplyReport, commit: str, first: bool, dry_run: bool = False,
                   verbose: bool = False) -> None:
    if not first and not report.changed and not report.kept:
        # A dry run that would change nothing says what the real run says, so the two never disagree.
        print(f"{key}: up to date at {commit[:12]}")
    elif dry_run:
        print(f"{key}: would {'install' if first else 'update'} at {commit[:12]} — {len(report.written)} to write, "
              f"{len(report.unchanged)} unchanged, {len(report.deleted)} to remove")
    elif first:
        print(f"{key}: installed at {commit[:12]} — {len(report.written)} written, {len(report.unchanged)} unchanged")
    else:
        print(f"{key}: {commit[:12]} — {len(report.written)} written, {len(report.unchanged)} unchanged, "
              f"{len(report.deleted)} removed")
    for line in report.kept:
        print(f"  kept: {line}")
    _print_released(report, verbose)


def _print_released(report: ApplyReport, verbose: bool) -> None:
    """A shared file left for another harness is routine: one count line, each path only under --verbose."""
    if not report.released:
        return
    print(f"  {len(report.released)} kept (used by another harness)")
    if verbose:
        for rel in report.released:
            print(f"    {rel}")


def _run_check(home: Path, state_file: Path, source: str | None) -> int:
    try:
        statuses = check(home, read_state(state_file), source)
    except (OSError, ValueError) as exc:
        print(f"check failed: {exc}", file=sys.stderr)
        return 1
    if not statuses:
        print("no harness installs recorded")
    for status in statuses:
        print(f"{status.key}  commit {status.commit}")
        if status.up_to_date is None:
            print("  source commit unknown: up to date / stale cannot be stated")
        elif status.up_to_date:
            print("  up to date")
        else:
            print(f"  stale: source is {source}")
        for rel in status.modified:
            print(f"  modified: {rel}")
        for rel in status.missing:
            print(f"  missing: {rel}")
        if not status.modified and not status.missing:
            print("  all recorded files match their sha256")
    return 0 if source is not None else 1


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(prog="harness_install.py", description=__doc__.splitlines()[0])
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--check", action="store_true",
                      help="report recorded installs and modified files; never writes")
    mode.add_argument("--harness", action="append", metavar="KEYS",
                      help="install into these harnesses (comma list or repeated flag)")
    mode.add_argument("--uninstall", action="append", metavar="KEYS",
                      help="remove what these harnesses own (comma list or repeated flag)")
    mode.add_argument("--state-dir", action="store_true",
                      help="print the folder the install state lives in; never writes")
    parser.add_argument("--home", type=Path, default=None,
                        help="target home; without it the state follows $XDG_STATE_HOME (default: $HOME)")
    parser.add_argument("--src", type=Path, default=REPO_ROOT, help="source checkout (default: this repo)")
    parser.add_argument("--dry-run", action="store_true", help="report what would change; write nothing")
    parser.add_argument("--force", action="store_true", help="replace user-modified files; rebuild a corrupt state")
    parser.add_argument("--verbose", action="store_true",
                        help="print every harness note, and each shared file kept for another harness")
    parser.add_argument("--dsh-profile", default=None, help="DeepSeek profile name ([A-Za-z0-9_-]{1,64})")
    args = parser.parse_args(argv)
    if args.home is not None and ".." in args.home.parts:
        parser.error("--home must not contain a '..' segment")
    if args.dsh_profile is not None and not PROFILE_RE.fullmatch(args.dsh_profile):
        parser.error("--dsh-profile must match [A-Za-z0-9_-]{1,64}")
    home = (args.home or Path.home()).resolve()
    state_file = state_path(None if args.home is None else home)
    src = args.src.resolve()

    if args.state_dir:
        print(state_file.parent)
        return 0

    if args.check:
        return _run_check(home, state_file, source_commit(src))

    try:
        registry = load_registry(src / "plugins" / "coding-pipeline" / "harnesses")
    except ValueError as exc:
        print(f"harness registry: {exc}", file=sys.stderr)
        return 1
    try:
        keys = parse_keys(args.harness or args.uninstall, registry)
    except ValueError as exc:
        print(f"harness keys: {exc}", file=sys.stderr)
        return 2

    may_create = not args.dry_run and not args.uninstall
    with _state_lock(state_file, may_create, dry_run=args.dry_run):
        try:
            state = read_state(state_file)
            rebuilt = False
        except StateCorruptError as exc:
            if args.uninstall or not args.force:
                print(f"{exc}; rerun with --force to rebuild it (installs only)", file=sys.stderr)
                return 1
            state, rebuilt = InstallState(), True

        commit = source_commit(src)
        if commit is None:
            print(f"cannot read the source commit of {src}; is --src a git checkout?", file=sys.stderr)
            return 1
        opts = InstallOptions(force=args.force, dry_run=args.dry_run, dsh_profile=args.dsh_profile)
        now = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
        original = state
        failures = 0

        if args.uninstall:
            for key in keys:
                if key not in state.harnesses:
                    print(f"{key}: not installed")
                    continue
                record = state.harnesses[key]
                try:
                    report, notes = uninstall(key, home, state, args.force, registry[key], src, args.dry_run)
                except (OSError, ValueError) as exc:
                    print(f"{key}: aborted — {exc}", file=sys.stderr)
                    failures += 1
                    continue
                state = with_harness(state, key, report.records, record.commit, record.installed_at)
                print(f"{key}: {len(report.deleted)} removed")
                for note in notes:
                    print(f"  {note}")
                for line in report.kept:
                    print(f"  kept: {line}")
                _print_released(report, args.verbose)
        else:
            for key in keys:
                spec = registry[key]
                current = state.harnesses.get(key)
                report = ApplyReport()
                install_notes: list[str] = []
                install_actions: list[str] = []
                try:
                    ops = plan_install(key, spec, src, home, state,
                                       dataclasses.replace(opts, notes=install_notes, actions=install_actions))
                    apply(ops, home, opts, report)
                except (OSError, ValueError) as exc:
                    print(f"{key}: aborted — {exc}", file=sys.stderr)
                    failures += 1
                    if not args.dry_run:
                        # Record what this run already wrote, so the next run does not call those files modified.
                        state = _refresh_claims(state, key, _settled(report))
                        state = with_harness(state, key, _partial_records(state, key, report),
                                             current.commit if current else INCOMPLETE_COMMIT,
                                             current.installed_at if current else now)
                    continue
                state = _refresh_claims(state, key, _settled(report))
                same = current is not None and current.commit == commit and not report.changed
                installed_at = current.installed_at if same and current is not None else now
                state = with_harness(state, key, report.records, commit, installed_at)
                _print_install(key, report, commit, first=current is None, dry_run=args.dry_run, verbose=args.verbose)
                if args.verbose or current is None or report.changed:
                    for note in install_notes:
                        print(f"  {note}")
                    if spec.bootstrap.kind == "print":
                        print(f"  reference from your harness instructions: {home / spec.bootstrap.target}")
                for action in install_actions:
                    print(f"  {action}")

        if not args.dry_run and (state != original or rebuilt):
            try:
                write_state(state_file, state)
            except OSError as exc:
                print(f"state not written: {exc}", file=sys.stderr)
                return 1
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
