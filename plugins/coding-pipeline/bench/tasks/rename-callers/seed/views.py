# views.py
from store import fetch_user_record


def greeting(uid):
    rec = fetch_user_record(uid)
    return "hi " + (rec["name"] if rec else "anon")


def display_name(uid):
    return fetch_user_record(uid)["name"].title()
