# cli.py
from store import load_user


def main(argv):
    print(load_user(int(argv[1])))
