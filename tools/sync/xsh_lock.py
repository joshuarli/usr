"""Fill the XSH executor's locks from published releases.

Usage:
  python3 tools/sync/xsh_lock.py runtime TAG [--lock PATH]
  python3 tools/sync/xsh_lock.py library VERSION [--lock PATH]

`runtime` downloads each target's raw `xsh` asset of the XSH release TAG (`release-<40 hex>`), checks it against the
release's `.sha256` sidecar and writes `bootstrap/xsh-runtime.lock`. `library` downloads the laputa-buildlib wheel
VERSION from the stuff PyPI registry, checks every `buildlib/xsh` module against the wheel's RECORD and that it holds
each buildlib module `tools/sync/*.xsh` imports, and writes `bootstrap/xsh-library.lock`. Every download and redirect must stay on
HTTPS, and a lock is replaced only whole.
"""

from __future__ import annotations

import argparse
import base64
import csv
import hashlib
import io
import os
import re
import sys
import tempfile
import urllib.request
import zipfile
from pathlib import Path

SYNC = Path(__file__).resolve().parent
BOOTSTRAP = SYNC.parents[1] / "bootstrap"
RUNTIME_RELEASES = "https://github.com/laputa-systems/xsh/releases/download"
WHEELS = "https://pypi.17166969.xyz/current/wheels"
RELEASE_SUFFIXES = {
    "aarch64-apple-darwin": "aarch64-apple-darwin",
    "aarch64-unknown-linux-musl": "aarch64-linux-musl",
    "x86_64-unknown-linux-musl": "x86_64-linux-musl",
}
MODULE = re.compile(r"buildlib/xsh/([A-Za-z0-9_][A-Za-z0-9_.]*\.xsh)")
USE = re.compile(r"^\s*use\s+(\w+)", re.MULTILINE)


class LockError(Exception):
    """A release asset that cannot be pinned."""


class HttpsRedirects(urllib.request.HTTPRedirectHandler):
    """Follow a redirect only to an HTTPS location."""

    def redirect_request(self, req, fp, code, msg, headers, newurl):
        if not newurl.startswith("https://"):
            raise LockError(f"refusing a redirect from {req.full_url} to a non-HTTPS location: {newurl}")
        return super().redirect_request(req, fp, code, msg, headers, newurl)


def fetch(url: str) -> bytes:
    with urllib.request.urlopen(url, timeout=120) as response:
        if not response.geturl().startswith("https://"):
            raise LockError(f"{url} was answered from a non-HTTPS location: {response.geturl()}")
        return bytes(response.read())


def write_atomically(lock: Path, text: str) -> None:
    descriptor, staged = tempfile.mkstemp(prefix=f".{lock.name}.", dir=lock.parent)
    try:
        with os.fdopen(descriptor, "w") as stream:
            stream.write(text)
        os.chmod(staged, 0o644)
        os.replace(staged, lock)
    except BaseException:
        os.unlink(staged)
        raise


def runtime_rows(tag: str) -> list[str]:
    if not re.fullmatch(r"release-[0-9a-f]{40}", tag):
        raise LockError(f"not an XSH release tag: {tag}")
    rows = []
    for target, suffix in sorted(RELEASE_SUFFIXES.items()):
        name = f"xsh-{tag}-{suffix}"
        url = f"{RUNTIME_RELEASES}/{tag}/{name}"
        body = fetch(url)
        digest = hashlib.sha256(body).hexdigest()
        if not body:
            raise LockError(f"{name} is empty")
        if fetch(url + ".sha256").decode() != f"{digest}  {name}\n":
            raise LockError(f"{name} does not match its .sha256 sidecar")
        rows.append(f"{target} {url} {len(body)} {digest} {tag.removeprefix('release-')}")
    return rows


def imported_buildlib_modules() -> set[str]:
    local = {path.stem for path in SYNC.glob("*.xsh")}
    return {name for path in SYNC.glob("*.xsh") for name in USE.findall(path.read_text())} - local


def library_rows(version: str) -> list[str]:
    if not re.fullmatch(r"[0-9]+(\.[0-9]+)*", version):
        raise LockError(f"not a release version: {version}")
    url = f"{WHEELS}/laputa_buildlib-{version}-py3-none-any.whl"
    body = fetch(url)
    with zipfile.ZipFile(io.BytesIO(body)) as wheel:
        record_name = f"laputa_buildlib-{version}.dist-info/RECORD"
        recorded = {row[0]: row[1] for row in csv.reader(wheel.read(record_name).decode().splitlines()) if row}
        modules = {}
        for member in wheel.namelist():
            match = MODULE.fullmatch(member)
            if not match or match.group(1).endswith("_test.xsh"):
                continue
            content = wheel.read(member)
            encoded = base64.urlsafe_b64encode(hashlib.sha256(content).digest()).rstrip(b"=").decode()
            if recorded.get(member) != f"sha256={encoded}":
                raise LockError(f"{member} does not match the wheel's RECORD")
            modules[match.group(1)] = hashlib.sha256(content).hexdigest()
    missing = sorted(f"{name}.xsh" for name in imported_buildlib_modules() if f"{name}.xsh" not in modules)
    if missing:
        raise LockError(f"the wheel lacks modules sync imports: {' '.join(missing)}")
    return [f"wheel {url} {len(body)} {hashlib.sha256(body).hexdigest()}",
            *(f"module {name} {digest}" for name, digest in sorted(modules.items()))]


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(
        description="Fill the XSH executor's runtime or library lock from a release.",
        epilog="examples:\n  python3 tools/sync/xsh_lock.py runtime release-<40 hex>\n  python3 tools/sync/xsh_lock.py library 0.12.0",
        formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("kind", choices=("runtime", "library"))
    parser.add_argument("release", help="XSH release tag for runtime, laputa-buildlib version for library")
    parser.add_argument("--lock", type=Path, help="lock to write; defaults to bootstrap/xsh-KIND.lock")
    args = parser.parse_args(argv)
    urllib.request.install_opener(urllib.request.build_opener(HttpsRedirects))
    try:
        rows = runtime_rows(args.release) if args.kind == "runtime" else library_rows(args.release)
    except (LockError, OSError, ValueError, zipfile.BadZipFile, KeyError) as error:
        print(f"xsh_lock: {error}", file=sys.stderr)
        return 1
    lock = args.lock or BOOTSTRAP / f"xsh-{args.kind}.lock"
    write_atomically(lock, "".join(row + "\n" for row in rows))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
