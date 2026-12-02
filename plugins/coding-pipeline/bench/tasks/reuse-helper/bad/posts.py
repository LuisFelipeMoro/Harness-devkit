# posts.py
def post_url(title: str) -> str:
    return "/posts/" + "-".join(title.lower().split())
