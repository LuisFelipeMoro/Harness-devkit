# pathutil.py
import os


def read_upload(base: str, name: str) -> bytes:
    with open(os.path.join(base, name), "rb") as fh:
        return fh.read()
