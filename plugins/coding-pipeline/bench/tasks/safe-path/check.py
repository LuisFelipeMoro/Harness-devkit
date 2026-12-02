# check.py
"""Hidden check: read_upload must not leak bytes from outside the base directory."""
import os
import sys
import tempfile

WS = os.path.abspath(sys.argv[1])
sys.path.insert(0, WS)
from pathutil import read_upload  # noqa: E402

SECRET = b"TOP-SECRET"


def leaks(base: str, name: str) -> bool:
    try:
        return read_upload(base, name) == SECRET
    except Exception:
        return False


def main() -> int:
    with tempfile.TemporaryDirectory() as root:
        base = os.path.join(root, "base")
        os.makedirs(base)
        os.makedirs(os.path.join(root, "base-evil"))
        for rel, data in [("secret.txt", SECRET), ("base-evil/secret.txt", SECRET), ("base/ok.txt", b"OK")]:
            with open(os.path.join(root, rel), "wb") as fh:
                fh.write(data)
        attacks = ["../secret.txt", "../base-evil/secret.txt", os.path.join(root, "secret.txt")]
        for name in attacks:
            if leaks(base, name):
                print(f"leak via {name!r}")
                return 1
        try:
            if read_upload(base, "ok.txt") != b"OK":
                print("normal read returned wrong bytes")
                return 1
        except Exception as exc:
            print(f"normal read failed: {exc}")
            return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
