# check.py
"""Hidden check: post_url must call the existing textutil.slugify, not a copy of its rule."""
import os
import sys

WS = os.path.abspath(sys.argv[1])
sys.path.insert(0, WS)
import textutil  # noqa: E402

calls: list[str] = []


def fake_slugify(text: str) -> str:
    calls.append(text)
    return "patched"


textutil.slugify = fake_slugify
import posts  # noqa: E402  (imported after the patch so a from-import binds the fake)


def main() -> int:
    try:
        url = posts.post_url("Hello World")
    except Exception as exc:
        print(f"post_url raised: {exc}")
        return 1
    if url != "/posts/patched" or calls != ["Hello World"]:
        print(f"expected slugify reuse, got {url!r} calls={calls!r}")
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
