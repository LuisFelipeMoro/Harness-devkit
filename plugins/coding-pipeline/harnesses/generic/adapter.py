# adapter.py — generic harness: skills only, plus the shared devkit home (AC10, AC21).
# Loaded by harness_install.py as harnesses/generic/adapter.py; it writes no hook wiring,
# no agent registration and no bootstrap file. The user references the printed STANDARDS.md path.
from __future__ import annotations

from pathlib import Path

from harness_install import FileOp, HarnessSpec, InstallOptions, copy_devkit_home, copy_skills, harness_json_op, tools_md_op


def adapter_generic(spec: HarnessSpec, src: Path, home: Path, opts: InstallOptions) -> list[FileOp]:
    return [
        *copy_skills(spec, src, home),
        *copy_devkit_home(src, home),
        tools_md_op(src, home, spec.key),
        harness_json_op(src, home, spec.key),
    ]
