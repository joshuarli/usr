"""The ctrs release pin and its digest rules: one copy for `sync` and for Alpine provisioning."""

from __future__ import annotations

import hashlib
import re
import tarfile
import zipfile
from pathlib import Path
from typing import TypedDict

CTRS_REPO = "joshuarli/ctrs"
CTRS_PIN = Path(__file__).with_name("ctrs.pin.json")
CTRS_TARGETS = {
    ("darwin", "aarch64"): "aarch64-apple-darwin",
    ("linux", "x86_64"): "x86_64-unknown-linux-musl",
    ("linux", "aarch64"): "aarch64-unknown-linux-musl",
}
BINARY_ARCHIVES = (".tar.xz", ".zip")
GUEST_ARCHIVES = (".tar.xz", ".tar.gz")


class CtrsAsset(TypedDict):
    archive: str
    sha256: str


class CtrsTarget(TypedDict, total=False):
    binary: CtrsAsset
    init: CtrsAsset


class CtrsPin(TypedDict):
    schema: int
    repo: str
    tag: str
    release_url: str
    targets: dict[str, CtrsTarget]
    guest: CtrsAsset


def asset_problem(value: object, forms: tuple[str, ...]) -> str:
    if not isinstance(value, dict) or set(value) != {"archive", "sha256"}:
        return "each asset needs exactly an archive and a sha256"
    archive = value.get("archive")
    if not isinstance(archive, str) or not archive or "/" in archive or archive.startswith("."):
        return f"asset name {archive!r} is not a plain release file name"
    if not archive.endswith(forms):
        return f"asset {archive} is not a {' or '.join(forms)} archive"
    digest = value.get("sha256")
    if not isinstance(digest, str) or re.fullmatch(r"[0-9a-f]{64}", digest) is None:
        return f"asset {archive} has no SHA256SUMS sha256"
    return ""


def ctrs_pin_problem(pin: object) -> str:
    """Report why a ctrs release pin cannot be trusted, or "" when it is well formed."""
    if not isinstance(pin, dict) or set(pin) != {"schema", "repo", "tag", "release_url", "targets", "guest"}:
        return "the pin needs exactly schema, repo, tag, release_url, targets and guest"
    if pin.get("schema") != 1:
        return "unsupported schema"
    if pin.get("repo") != CTRS_REPO:
        return f"repo must be {CTRS_REPO}"
    tag = pin.get("tag")
    if not isinstance(tag, str) or re.fullmatch(r"release-[0-9a-f]{40}", tag) is None:
        return "tag must be a release-<commit> prerelease"
    url = pin.get("release_url")
    if not isinstance(url, str) or re.match(r"https?://", url) is None or not url.endswith("/"):
        return "release_url must be an http(s) URL ending in /"
    targets = pin.get("targets")
    if not isinstance(targets, dict) or not targets:
        return "targets must be a non-empty object"
    for triple, entry in targets.items():
        if not isinstance(entry, dict) or "binary" not in entry or set(entry) - {"binary", "init"}:
            return f"target {triple} needs a binary and at most an init asset"
        for key, asset in entry.items():
            problem = asset_problem(asset, BINARY_ARCHIVES)
            if problem:
                return f"target {triple} {key}: {problem}"
    problem = asset_problem(pin.get("guest"), GUEST_ARCHIVES)
    return "guest: " + problem if problem else ""


def target_triple(os_name: str, arch: str) -> str | None:
    return CTRS_TARGETS.get((os_name, arch))


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with Path(path).open("rb") as stream:
        for part in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(part)
    return digest.hexdigest()


def sums_for(sums_text: str, asset: str) -> str:
    for line in sums_text.splitlines():
        fields = line.split()
        if len(fields) == 2 and fields[1] == asset:
            return fields[0]
    return ""


def sums_problem(sums_text: str, assets: list[CtrsAsset]) -> str:
    """Report the first asset the release SHA256SUMS does not list with its pinned digest."""
    for asset in assets:
        if sums_for(sums_text, asset["archive"]) != asset["sha256"]:
            return f"does not list {asset['archive']} with the pinned digest"
    return ""


def zip_member(path: Path, member: str) -> bytes | None:
    try:
        with zipfile.ZipFile(path) as archive:
            return archive.read(member)
    except (KeyError, zipfile.BadZipFile, OSError):
        return None


def binary_member(archive: str) -> str:
    """The executable a binary archive holds: its name without the archive suffix."""
    for suffix in BINARY_ARCHIVES:
        if archive.endswith(suffix):
            return archive.removesuffix(suffix)
    raise ValueError(f"{archive} is not a {' or '.join(BINARY_ARCHIVES)} archive")


def binary_payload(path: Path, archive: str) -> bytes | None:
    """The executable in a downloaded binary archive, or None when it holds no such regular file."""
    member = binary_member(archive)
    if not archive.endswith(".tar.xz"):
        return zip_member(path, member)
    try:
        with tarfile.open(path, "r:xz") as tar:
            entry = tar.getmember(member)
            stream = tar.extractfile(entry) if entry.isfile() else None
            return stream.read() if stream is not None else None
    except (KeyError, tarfile.TarError, OSError, EOFError):
        return None


def guest_unpack_flag(archive: str) -> str:
    """The tar flags that unpack a guest archive of either form."""
    return "-xJf" if archive.endswith(".tar.xz") else "-xzf"
