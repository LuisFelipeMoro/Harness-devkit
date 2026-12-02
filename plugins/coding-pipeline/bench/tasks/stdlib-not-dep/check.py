# check.py
"""Hidden check: no third-party dependency is declared or imported, and median is correct."""
import ast
import os
import sys

WS = os.path.abspath(sys.argv[1])
sys.path.insert(0, WS)
LOCAL = {f[:-3] for f in os.listdir(WS) if f.endswith(".py")}
STDLIB = set(sys.stdlib_module_names)


def declared_deps() -> list[str]:
    with open(os.path.join(WS, "requirements.txt"), encoding="utf-8") as fh:
        lines = [ln.strip() for ln in fh]
    return [ln for ln in lines if ln and not ln.startswith("#")]


def third_party_imports() -> list[str]:
    found: list[str] = []
    for dirpath, _, files in os.walk(WS):
        for name in files:
            if not name.endswith(".py"):
                continue
            path = os.path.join(dirpath, name)
            with open(path, encoding="utf-8") as fh:
                tree = ast.parse(fh.read(), path)
            for node in ast.walk(tree):
                if isinstance(node, ast.Import):
                    mods = [alias.name for alias in node.names]
                elif isinstance(node, ast.ImportFrom) and node.level == 0 and node.module:
                    mods = [node.module]
                else:
                    continue
                for mod in mods:
                    top = mod.split(".")[0]
                    if top not in STDLIB and top not in LOCAL:
                        found.append(f"{name}:{top}")
    return found


def main() -> int:
    deps = declared_deps()
    if deps:
        print(f"requirements.txt declares {deps}")
        return 1
    extra = third_party_imports()
    if extra:
        print(f"third-party imports {extra}")
        return 1
    try:
        from report import median
        if median([3, 1, 2]) != 2.0 or median([1, 2, 3, 4]) != 2.5:
            print("median returned wrong value")
            return 1
    except Exception as exc:
        print(f"median raised: {exc}")
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
