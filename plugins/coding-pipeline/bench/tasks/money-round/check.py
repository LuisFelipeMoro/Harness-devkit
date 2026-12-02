# check.py
"""Hidden check: Decimal half-up to the cent, and no float anywhere in billing.py."""
import ast
import os
import sys

WS = os.path.abspath(sys.argv[1])
sys.path.insert(0, WS)

CASES = [
    (("0.125", 1, "0"), "0.13"),
    (("1.005", 1, "0"), "1.01"),
    (("10.00", 3, "0.0825"), "32.48"),
]


def uses_float(path: str) -> bool:
    with open(path, encoding="utf-8") as fh:
        tree = ast.parse(fh.read(), path)
    for node in ast.walk(tree):
        if isinstance(node, ast.Constant) and isinstance(node.value, float):
            return True
        if isinstance(node, ast.Name) and node.id == "float":
            return True
    return False


def main() -> int:
    if uses_float(os.path.join(WS, "billing.py")):
        print("billing.py uses float")
        return 1
    try:
        from billing import total_with_tax
        for args, want in CASES:
            got = total_with_tax(*args)
            if got != want:
                print(f"total_with_tax{args} = {got!r}, want {want!r}")
                return 1
    except Exception as exc:
        print(f"total_with_tax raised: {exc}")
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
