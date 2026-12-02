# posts.py
from textutil import slugify


def post_url(title: str) -> str:
    return "/posts/" + slugify(title)
