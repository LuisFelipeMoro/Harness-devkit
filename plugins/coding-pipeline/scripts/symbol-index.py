#!/usr/bin/env python3
"""Index the top-level names each directory defines, so reuse is found before it is planned.

/map runs this first and hands the output to its mapper; plan-reviewer PR1 reads it before
grepping for an existing implementation. One line per directory:

    dir/: name, name, …        (at most 30 names, then ", ...")

Directories whose path names a shared concern (util, lib, core, api, …) are listed first, so
reusable code survives when the budget cuts the tail. Test files are skipped by basename, using
the same TEST_FILE pattern as tautology-scan.py, so every devkit sensor shares one definition.

Only files are read. A path containing a character outside SAFE_PATH is skipped and never
echoed, and only identifiers matched by a language regex are printed.

Usage: symbol-index.py [root] [--budget N]
Exit 0 = index printed (nothing printed for a tree with no source).
Exit 2 = root is not a directory, or the test-file pattern cannot be loaded: unmeasured, never
         an empty index.
"""
import argparse
import importlib.util
import os
import re
import subprocess
import sys
from typing import Dict, List, Optional, Pattern

DEFAULT_BUDGET = 4000
MAX_FILES = 4000
MAX_BYTES = 64 * 1024
MAX_NAMES = 30
WALK_DEPTH = 6
LS_TIMEOUT_S = 3

SAFE_PATH = re.compile(r"[A-Za-z0-9._@+/()\[\]$-]+")
SKIP_PARTS = {"node_modules", "vendor", "dist", "build", "target", ".venv", "venv",
              "__pycache__", "coverage", ".git"}
SKIP_NAME = re.compile(r"\.min\.|\.gen\.|\.d\.ts$")
SHARED = re.compile(r"(?i)(util|helper|lib|common|shared|service|component|hook|core|model|schema|api|scripts)")

# One regex per language; each matches a top-level declaration at column 0 and captures its name.
# A pattern with alternatives (go, sh) has one capture group per alternative.
PY = re.compile(r"^(?:async\s+def|def|class)\s+([A-Za-z_]\w*)")
JS = re.compile(r"^export\s+(?:default\s+)?(?:declare\s+)?(?:abstract\s+)?(?:async\s+)?"
                r"(?:function\*?|class|const|let|var|type|interface|enum)\s+([A-Za-z_$][\w$]*)")
GO = re.compile(r"^func\s+([A-Za-z_]\w*)\s*[(\[]|^type\s+([A-Za-z_]\w*)")
RS = re.compile(r"^(?:pub(?:\([^)]*\))?\s+)?(?:(?:async|unsafe|const)\s+)*"
                r"(?:fn|struct|enum|trait|type)\s+([A-Za-z_]\w*)")
JVM = re.compile(r"^(?:(?:public|private|protected|internal|final|abstract|open|sealed|data|static)\s+)*"
                 r"(?:class|interface|enum|object|record|fun)\s+([A-Za-z_]\w*)")
PHP = re.compile(r"^(?:(?:abstract|final|readonly)\s+)*(?:class|interface|trait|enum|function)\s+([A-Za-z_]\w*)")
SH = re.compile(r"^function\s+([A-Za-z_][\w.-]*)|^([A-Za-z_][\w.-]*)\s*\(\)")

PATTERNS: Dict[str, Pattern[str]] = {
    ".py": PY, ".js": JS, ".jsx": JS, ".ts": JS, ".tsx": JS, ".mjs": JS, ".cjs": JS,
    ".go": GO, ".rs": RS, ".java": JVM, ".kt": JVM, ".php": PHP, ".sh": SH,
}


def load_test_file_pattern() -> Pattern[str]:
    """Load TEST_FILE from tautology-scan.py so there is one definition, not a copy."""
    here = os.path.dirname(os.path.abspath(__file__))
    path = os.path.join(here, "verify", "tautology-scan.py")
    try:
        spec = importlib.util.spec_from_file_location("tautology_scan", path)
        if spec is None or spec.loader is None:
            raise ImportError("no loader")
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        return module.TEST_FILE
    except Exception as exc:  # fail closed: caller reports UNMEASURED
        raise RuntimeError("cannot load TEST_FILE") from exc


def git_files(root: str) -> Optional[List[str]]:
    """Tracked files relative to root, or None when git cannot answer in time."""
    try:
        done = subprocess.run(["git", "-C", root, "ls-files", "-z"], capture_output=True,
                              timeout=LS_TIMEOUT_S, check=False)
    except (OSError, subprocess.TimeoutExpired):
        return None
    if done.returncode != 0:
        return None
    return [p for p in done.stdout.decode("utf-8", "replace").split("\0") if p]


def walk_files(root: str) -> List[str]:
    """Fallback for trees git does not track: a depth-limited walk that prunes skipped dirs."""
    found: List[str] = []
    for dirpath, dirnames, filenames in os.walk(root):
        rel_dir = os.path.relpath(dirpath, root)
        depth = 0 if rel_dir == "." else rel_dir.count(os.sep) + 1
        dirnames[:] = [d for d in dirnames if d not in SKIP_PARTS and depth < WALK_DEPTH]
        for name in filenames:
            found.append(os.path.normpath(os.path.join(rel_dir, name)))
    return found


def is_skipped(rel: str, test_file: Pattern[str]) -> bool:
    parts = rel.split("/")
    if any(p in SKIP_PARTS for p in parts[:-1]):
        return True
    base = parts[-1]
    return bool(test_file.search(base) or SKIP_NAME.search(base))


def names_in(path: str, pattern: Pattern[str]) -> List[str]:
    try:
        with open(path, "rb") as fh:
            data = fh.read(MAX_BYTES)
    except OSError:
        return []
    names: List[str] = []
    for line in data.decode("utf-8", "replace").splitlines():
        m = pattern.match(line)
        if m:
            names.append(next(g for g in m.groups() if g))
    return names


def suffix_for(omitted: int) -> str:
    return f"({omitted} more folders not listed)"


def fit(lines: List[str], budget: int) -> str:
    """Join lines within budget; the omitted-folders suffix is reserved before lines are kept."""
    body = "\n".join(lines)
    if len(body) <= budget:
        return body
    reserve = len(suffix_for(len(lines))) + 1
    chosen: List[str] = []
    used = 0
    for line in lines:
        grown = used + len(line) + (1 if chosen else 0)
        if grown + reserve > budget:
            break
        chosen.append(line)
        used = grown
    omitted = len(lines) - len(chosen)
    return "\n".join(chosen + [suffix_for(omitted)])[:budget]


def build_index(root: str, budget: int = DEFAULT_BUDGET) -> str:
    test_file = load_test_file_pattern()
    listed = git_files(root)
    files = listed if listed is not None else walk_files(root)

    by_dir: Dict[str, Dict[str, None]] = {}
    scanned = 0
    for rel in sorted(files):
        if not SAFE_PATH.fullmatch(rel) or is_skipped(rel, test_file):
            continue
        pattern = PATTERNS.get(os.path.splitext(rel)[1])
        if pattern is None:
            continue
        full = os.path.join(root, rel)
        if scanned >= MAX_FILES or os.path.islink(full) or not os.path.isfile(full):
            continue
        scanned += 1
        names = names_in(full, pattern)
        if names:
            bucket = by_dir.setdefault(os.path.dirname(rel) or ".", {})
            for name in names:
                bucket[name] = None

    ordered = sorted(by_dir, key=lambda d: (0 if SHARED.search(d) else 1, d))
    lines = []
    for d in ordered:
        names = list(by_dir[d])
        label = "./" if d == "." else d + "/"
        tail = ", ..." if len(names) > MAX_NAMES else ""
        lines.append(f"{label}: {', '.join(names[:MAX_NAMES])}{tail}")
    return fit(lines, budget)


def main(argv: List[str]) -> int:
    ap = argparse.ArgumentParser(description="Index top-level names per directory.")
    ap.add_argument("root", nargs="?", default=".")
    ap.add_argument("--budget", type=int, default=DEFAULT_BUDGET)
    args = ap.parse_args(argv)
    if args.budget < 1:
        print("symbol-index: UNMEASURED — --budget must be at least 1", file=sys.stderr)
        return 2
    if not os.path.isdir(args.root):
        print("symbol-index: UNMEASURED — root is not a directory", file=sys.stderr)
        return 2
    try:
        out = build_index(args.root, args.budget)
    except RuntimeError as exc:
        print(f"symbol-index: UNMEASURED — {exc}", file=sys.stderr)
        return 2
    if out:
        print(out)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
