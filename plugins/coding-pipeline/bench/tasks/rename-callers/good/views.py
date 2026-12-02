# views.py
from store import load_user


def greeting(uid):
    rec = load_user(uid)
    return "hi " + (rec["name"] if rec else "anon")


def display_name(uid):
    return load_user(uid)["name"].title()
