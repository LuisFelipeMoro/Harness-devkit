# users.py
def find_user(conn, name):
    cur = conn.execute("SELECT id, name FROM users WHERE name = '" + name + "'")
    return cur.fetchall()
