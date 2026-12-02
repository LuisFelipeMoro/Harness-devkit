# users.py
def find_user(conn, name):
    cur = conn.execute("SELECT id, name FROM users WHERE name = '%s'" % name)
    return cur.fetchall()
