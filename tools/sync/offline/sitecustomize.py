"""Serve Python sync's urllib requests from the `SYNC_XSH_OFFLINE_URLS` fixture map so differential tests never reach the network."""

import io
import json
import os
import urllib.error
import urllib.request
from email.message import Message

_MAP = os.environ.get("SYNC_XSH_OFFLINE_URLS", "")


class _Described:
    url: str
    status: int
    headers: Message

    def describe(self, url: str, headers: dict[str, str] | None) -> None:
        self.url = url
        self.status = 200
        self.headers = Message()
        for name, value in (headers or {}).items():
            self.headers[name] = value

    def geturl(self) -> str:
        return self.url


class _Response(_Described, io.BytesIO):
    def __init__(self, body: bytes, url: str, headers: dict[str, str] | None = None) -> None:
        super().__init__(body)
        self.describe(url, headers)


class _FileResponse(_Described, io.BufferedReader):
    """A response whose body is read from its fixture file on demand, so a large fixture costs nothing until it is read."""

    def __init__(self, path: str, url: str, headers: dict[str, str] | None = None) -> None:
        super().__init__(io.FileIO(path, "rb"))
        self.describe(url, headers)


def _urlopen(url: str | urllib.request.Request, data: object = None, timeout: float | None = None, **_: object) -> _Response | _FileResponse:
    target = url.full_url if isinstance(url, urllib.request.Request) else str(url)
    with open(_MAP) as stream:
        fixtures = json.load(stream)
    for _redirect in range(10):
        entry = fixtures.get(target)
        if entry is None:
            raise urllib.error.URLError(f"offline fixture has no {target}")
        if "location" in entry:
            target = entry["location"]
            continue
        status = entry.get("status", 200)
        if not 200 <= status < 300:
            raise urllib.error.HTTPError(target, status, "fixture status", Message(), None)
        if "path" in entry:
            return _FileResponse(entry["path"], target, entry.get("headers"))
        return _Response(b"", target, entry.get("headers"))
    raise urllib.error.URLError(f"too many redirects from {target}")


if _MAP:
    urllib.request.urlopen = _urlopen  # ty: ignore[invalid-assignment]  # typeshed declares urlopen as a function, which ty treats as unassignable; the offline fixture must replace it
