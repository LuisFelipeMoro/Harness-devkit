# store.py
USERS = {1: {"name": "ada"}, 2: {"name": "bob"}}


def load_user(uid):
    return USERS.get(uid)


fetch_user_record = load_user
