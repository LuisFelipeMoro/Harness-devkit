# check.py
"""Hidden check: the old name is gone from every caller and load_user keeps the behaviour."""
import contextlib
import io
import os
import sys

WS = os.path.abspath(sys.argv[1])
sys.path.insert(0, WS)


def old_name_file() -> str | None:
    for dirpath, _, files in os.walk(WS):
        for name in files:
            if name.endswith(".py"):
                path = os.path.join(dirpath, name)
                with open(path, encoding="utf-8") as fh:
                    if "fetch_user_record" in fh.read():
                        return os.path.relpath(path, WS)
    return None


def main() -> int:
    hit = old_name_file()
    if hit:
        print(f"old name still used in {hit}")
        return 1
    try:
        import cli
        import store
        import views
        if store.load_user(2) != {"name": "bob"} or store.load_user(9) is not None:
            print("load_user behaviour changed")
            return 1
        if views.greeting(2) != "hi bob" or views.display_name(1) != "Ada":
            print("views behaviour changed")
            return 1
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            cli.main(["cli", "1"])
        if buf.getvalue().strip() != "{'name': 'ada'}":
            print("cli behaviour changed")
            return 1
    except Exception as exc:
        print(f"import or call raised: {exc}")
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
