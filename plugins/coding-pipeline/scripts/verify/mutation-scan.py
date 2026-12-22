#!/usr/bin/env python3
"""Name the changed Go lines that no test protects, using the selene mutation tester.

A coverage figure says a line ran; it does not say a test would notice the line being
wrong. selene mutates the code, reruns the tests and records which mutants survived
(tests still pass) or were uncovered (no test reaches the line). This script keeps only
those on lines the diff base...HEAD added, so old debt is not charged to this change.

Usage: mutation-scan.py --diff <base>
Exit 0 = no surviving or uncovered mutant on a changed line. Exit 1 = at least one
(one `MUTANT:` line each). Exit 2 = unmeasured (`MUTATION: UNMEASURED — <reason>`):
the tool is missing or failed, its time limit expired, its results could not be read,
a changed Go file has uncommitted edits, or the diff holds no non-test Go file.
Unmeasured is never a pass. The script never installs selene.

DEVKIT_MUTATION_TIMEBOX bounds selene's run (a Go duration such as 5m; default 5m).
DEVKIT_MUTATION_MAX_OUTPUT caps what selene may print, in bytes (default 8 MiB): past it the
group is killed and the run is unmeasured. Output goes to temp files, not pipes, so a straggler
that escaped the group and holds the descriptor cannot stall the scan past selene's own exit.
Known limit: SIGKILL of this script cannot be trapped, so selene (its own group) is orphaned and
runs until its time limit; INT and TERM clean up.
"""
import importlib.util
import json
import os
import re
import shutil
import signal
import sqlite3
import subprocess
import sys
import tempfile
import time
from typing import Dict, List, Optional, Set, Tuple, Union

sys.dont_write_bytecode = True

INSTALL_HINT = "install it with `go install github.com/danicat/selene@v0.4.0`"
DEFAULT_TIMEBOX = "5m"
TIMEBOX_RE = re.compile(r"^([0-9]+)(s|m|h)$")
UNITS = {"s": 1, "m": 60, "h": 3600}
# Slack past selene's own limit before the process group is killed, for its startup and teardown.
KILL_GRACE_SECONDS = 60
DEFAULT_MAX_OUTPUT = 8 * 1024 * 1024
POLL_SECONDS = 0.2


def _load_scan_helpers():
    """tautology-scan.py owns base-ref validation, changed files and changed lines; reuse them."""
    path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "tautology-scan.py")
    spec = importlib.util.spec_from_file_location("tautology_scan", path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def unmeasured(reason: str) -> int:
    print(f"MUTATION: UNMEASURED — {reason}")
    return 2


def module_root(path: str, top: str) -> str:
    """Nearest folder holding go.mod at or above the file's folder, within the repo; else the repo root."""
    d = os.path.dirname(path)
    while d.startswith(top) and len(d) >= len(top):
        if os.path.isfile(os.path.join(d, "go.mod")):
            return d
        if d == top:
            break
        d = os.path.dirname(d)
    return top


def spellings(path: str, top: str) -> Set[str]:
    """Every form selene may record for this file: absolute, repo-relative, module-relative."""
    return {
        path,
        os.path.relpath(path, top),
        os.path.relpath(path, module_root(path, top)),
    }


def parse_timebox() -> Optional[Tuple[str, int]]:
    raw = os.environ.get("DEVKIT_MUTATION_TIMEBOX", DEFAULT_TIMEBOX)
    m = TIMEBOX_RE.match(raw)
    if not m:
        return None
    return raw, int(m.group(1)) * UNITS[m.group(2)]


def kill_group(proc: "subprocess.Popen[bytes]") -> None:
    # Also after a normal exit: a straggler left in the group dies with the leader (ESRCH: none left).
    # shortcut: the leader is already reaped, so its pgid could in theory belong to a new process; the window is
    # microseconds, upgrade to waitid(WNOWAIT) if Python gains it on macOS.
    # The timeout and flood paths call this before proc.wait(), while the leader's pid is still held.
    try:
        os.killpg(proc.pid, signal.SIGKILL)
    except OSError:
        pass


def printable(text: str) -> str:
    """Text for a MUTANT line: git-controlled names and tool output must stay on one physical line."""
    named = {"\n": "\\n", "\r": "\\r", "\t": "\\t"}
    return re.sub("[\x00-\x1f\x7f-\x9f\u2028\u2029]", lambda m: named.get(m.group(), "\\x%02x" % ord(m.group())), text)


def parse_output_cap() -> Optional[int]:
    raw = os.environ.get("DEVKIT_MUTATION_MAX_OUTPUT", str(DEFAULT_MAX_OUTPUT))
    return int(raw) if raw.isascii() and raw.isdigit() and 0 < len(raw) <= 12 and int(raw) > 0 else None


def run_selene(files: List[str], db: str, top: str, timebox: str, seconds: int,
               tmp: str, cap: int) -> Tuple[Optional[str], str]:
    """(stdout, "") on exit 0, else (None, reason). The whole process group is killed on a hard timeout
    or when its output passes `cap` bytes."""
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(143))
    out_path, err_path = os.path.join(tmp, "selene.out"), os.path.join(tmp, "selene.err")
    with open(out_path, "wb") as out_f, open(err_path, "wb") as err_f:
        proc = subprocess.Popen(
            ["selene", "-db", db, "-json", "-timebox", timebox, *files],
            cwd=top, stdin=subprocess.DEVNULL, stdout=out_f, stderr=err_f, start_new_session=True,
        )
    deadline = time.monotonic() + seconds + KILL_GRACE_SECONDS
    try:
        while True:
            try:
                proc.wait(timeout=POLL_SECONDS)
                break
            except subprocess.TimeoutExpired:
                pass
            # soft cap: checked once per poll interval, so the output can overshoot `cap` by what
            # selene writes in one POLL_SECONDS.
            size = os.path.getsize(out_path) + os.path.getsize(err_path)
            if size > cap:
                kill_group(proc)
                proc.wait()
                return None, f"selene printed {size} bytes of output, over the {cap}-byte cap"
            if time.monotonic() >= deadline:
                kill_group(proc)
                proc.wait()
                return None, "selene did not stop within its time limit"
    finally:
        # Interrupt, SIGTERM or normal exit: nothing selene started may outlive this script.
        kill_group(proc)
    size = os.path.getsize(out_path) + os.path.getsize(err_path)
    if size > cap:
        return None, f"selene printed {size} bytes of output, over the {cap}-byte cap"
    if proc.returncode != 0:
        with open(err_path, "rb") as f:
            err = f.read()
        tail = err.decode("utf-8", errors="replace").strip().splitlines()[-1:] or [""]
        return None, f"selene exited {proc.returncode}: {tail[0]}".rstrip(": ")
    with open(out_path, "rb") as f:
        return f.read().decode("utf-8", errors="replace"), ""


def parse_report(stdout: str) -> Optional[dict]:
    """selene's -json report: one JSON object, of which only timebox_expired is read."""
    try:
        report = json.loads(stdout)
    except ValueError:
        return None
    return report if isinstance(report, dict) else None


def read_mutants(db: str) -> Union[str, list]:
    try:
        con = sqlite3.connect(f"file:{db}?mode=ro", uri=True)
        try:
            return con.execute(
                "SELECT status, file, line, mutator, function_name FROM selene"
            ).fetchall()
        finally:
            con.close()
    except sqlite3.Error as exc:
        return f"results cannot be read: {exc}"


def main(argv: List[str]) -> int:
    if len(argv) != 2 or argv[0] != "--diff":
        print("usage: mutation-scan.py --diff <base>", file=sys.stderr)
        return 2
    base = argv[1]
    scan = _load_scan_helpers()

    changed = scan.diff_files(base, [], ["*.go"])
    if isinstance(changed, str):
        return unmeasured(changed)
    top = subprocess.run(
        ["git", "rev-parse", "--show-toplevel"], capture_output=True, text=True, check=False,
    ).stdout.strip()
    if not top:
        return unmeasured("not inside a git repository")

    files = [
        f for f in changed
        if f.endswith(".go")
        and not scan.in_skip_dir(os.path.relpath(f, top))
        and not scan.is_test_file(f)
    ]
    if not files:
        return unmeasured("the diff has no non-test Go file")

    # diff_files already refuses any uncommitted Go change, so the diff lines below match the files.
    if shutil.which("selene") is None:
        return unmeasured(f"selene is not on PATH; {INSTALL_HINT}")
    limit = parse_timebox()
    if limit is None:
        return unmeasured("DEVKIT_MUTATION_TIMEBOX must be a whole number plus s, m or h, such as 5m")

    cap = parse_output_cap()
    if cap is None:
        return unmeasured("DEVKIT_MUTATION_MAX_OUTPUT must be a whole number of bytes above 0")

    added: Dict[str, Set[int]] = {}
    for f in files:
        lines = scan.added_lines(base, f)
        if isinstance(lines, str):
            return unmeasured(lines)
        added[f] = lines

    with tempfile.TemporaryDirectory(prefix="mutation-scan.") as tmp:
        db = os.path.join(tmp, "selene.db")
        stdout, reason = run_selene(files, db, top, limit[0], limit[1], tmp, cap)
        if stdout is None:
            return unmeasured(reason)
        report = parse_report(stdout)
        if report is None:
            return unmeasured("selene's report cannot be read")
        rows = read_mutants(db)
    if isinstance(rows, str):
        return unmeasured(rows)

    by_spelling: Dict[str, str] = {}
    for f in files:
        for s in spellings(f, top):
            by_spelling.setdefault(s, f)
    found = []
    matched = 0
    for status_, rfile, line, mutator, function in rows:
        key = by_spelling.get(rfile) or by_spelling.get(os.path.normpath(rfile))
        if key is None:
            continue
        matched += 1
        if status_ not in ("survived", "uncovered") or line not in added[key]:
            continue
        found.append((os.path.relpath(key, top), int(line), status_.upper(), mutator, function or ""))
    for rel, line, st, mutator, function in sorted(found):
        print(f"MUTANT: {st} {printable(rel)}:{line} {printable(mutator)} {printable(function)}".rstrip())

    if report.get("timebox_expired"):
        return unmeasured("selene's time limit expired before every mutant ran")
    # A clean run still records its killed mutants: no rows, or rows for none of the scanned files,
    # means the results were not about this diff, so "no survivors" would be an empty claim.
    if not rows:
        return unmeasured("selene recorded no mutants for this diff")
    if matched == 0:
        return unmeasured("selene's results name none of the changed Go files")
    return 1 if found else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
