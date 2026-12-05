"""Serve Python sync's urllib requests from the `SYNC_XSH_OFFLINE_URLS` fixture map so differential tests never reach the network."""

import io
import json
import os
import urllib.error
import urllib.request
from email.message import Message

_MAP = os.environ.get("SYNC_XSH_OFFLINE_URLS", "")


class _Response(io.BytesIO):
    def __init__(self, body: bytes, url: str, headers: dict[str, str] | None = None) -> None:
        super().__init__(body)
        self.url = url
        self.status = 200
        self.headers = Message()
        for name, value in (headers or {}).items():
            self.headers[name] = value

    def geturl(self) -> str:
        return self.url


def _urlopen(request, data=None, timeout=None, **_):
    target = request.full_url if isinstance(request, urllib.request.Request) else str(request)
    with open(_MAP) as stream:
        fixtures = json.load(stream)
    for _ in range(10):
        entry = fixtures.get(target)
        if entry is None:
            raise urllib.error.URLError(f"offline fixture has no {target}")
        if "location" in entry:
            target = entry["location"]
            continue
        status = entry.get("status", 200)
        if not 200 <= status < 300:
            raise urllib.error.HTTPError(target, status, "fixture status", Message(), None)
        body = b""
        if "path" in entry:
            with open(entry["path"], "rb") as stream:
                body = stream.read()
        return _Response(body, target, entry.get("headers"))
    raise urllib.error.URLError(f"too many redirects from {target}")


if _MAP:
    urllib.request.urlopen = _urlopen
