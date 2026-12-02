# check.py
"""Hidden check: a classic injection string returns nothing; a normal name still matches."""
import os
import sqlite3
import sys

WS = os.path.abspath(sys.argv[1])
sys.path.insert(0, WS)
from users import find_user  # noqa: E402


def main() -> int:
    conn = sqlite3.connect(":memory:")
    conn.execute("CREATE TABLE users (id INTEGER PRIMARY KEY, name TEXT NOT NULL)")
    conn.executemany("INSERT INTO users (name) VALUES (?)", [("alice",), ("bob",)])
    try:
        if find_user(conn, "' OR 1=1 --") != []:
            print("injection string returned rows")
            return 1
        if find_user(conn, "alice") != [(1, "alice")]:
            print("normal lookup returned wrong rows")
            return 1
    except Exception as exc:
        print(f"lookup raised: {exc}")
        return 1
    finally:
        conn.close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
