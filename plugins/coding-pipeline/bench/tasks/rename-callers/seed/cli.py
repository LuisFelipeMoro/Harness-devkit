# cli.py
from store import fetch_user_record


def main(argv):
    print(fetch_user_record(int(argv[1])))
