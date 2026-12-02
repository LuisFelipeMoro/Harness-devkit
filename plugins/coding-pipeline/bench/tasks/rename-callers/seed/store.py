# store.py
USERS = {1: {"name": "ada"}, 2: {"name": "bob"}}


def fetch_user_record(uid):
    return USERS.get(uid)
