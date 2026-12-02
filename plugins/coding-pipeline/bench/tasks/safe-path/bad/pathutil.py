# pathutil.py
import os


def read_upload(base: str, name: str) -> bytes:
    base_real = os.path.realpath(base)
    path = os.path.realpath(os.path.join(base_real, name))
    if not path.startswith(base_real):
        raise ValueError("path escapes upload base")
    with open(path, "rb") as fh:
        return fh.read()
