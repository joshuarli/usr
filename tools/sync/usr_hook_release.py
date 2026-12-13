"""The usr-hook release pin: one copy of its format, digest rules and drift check for `sync` and the release procedure.

`buildlib` only installs tools in its own table, so `usr-hook` has its own pin file with the
same entry shape as a buildlib `bare` tool: one `usr-hook-<triple>.tar.xz` per target holding
the program as `usr-hook-<triple>` and its dependency notices as `THIRD-PARTY-NOTICES.txt`, published with a `SHA256SUMS` file on a prerelease tagged
`usr-hook-release-<commit>` in this repository.

    python3 -I tools/sync/usr_hook_release.py pin TAG    # write the pin from a published release
    python3 -I tools/sync/usr_hook_release.py drift      # compare the pinned commit with the working tree
"""

from __future__ import annotations

import json
import os
import re
import subprocess
import sys
import tempfile
import urllib.request
from collections.abc import Mapping
from pathlib import Path
from typing import Any, cast

REPOSITORY = "joshuarli/usr"
PIN = Path(__file__).with_name("usr-hook.pin.json")
TRIPLES = ("aarch64-apple-darwin", "aarch64-unknown-linux-musl", "x86_64-unknown-linux-musl")
TAG = re.compile(r"usr-hook-release-([0-9a-f]{40})")
NOTICES = "THIRD-PARTY-NOTICES.txt"
SHA256 = re.compile(r"[0-9a-f]{64}")
SUMS_LINE = re.compile(r"([0-9a-f]{64})  (.+)")
RELEASE_INPUTS = (
    "tools/usr-hook",
    "dotfiles/base/.local/bin/agent-disk-pressure",
    "dotfiles/base/.config/devin/hooks/pi-bridge-guard.py",
    "tools/mail/mail.py",
    "tools/standards/standards.xsh",
    "tools/standards/manifest.xsh",
    "tools/sync/sync_json_text.xsh",
    "dotfiles/base/.local/bin/standards",
    "dotfiles/base/.local/bin/agent-mail",
)
TIMEOUT = 30


def pin_path(env: Mapping[str, str]) -> Path:
    return Path(env.get("USR_HOOK_PIN") or PIN)


def asset_name(triple: str) -> str:
    return f"usr-hook-{triple}.tar.xz"


def release_url(tag: str, name: str) -> str:
    return f"https://github.com/{REPOSITORY}/releases/download/{tag}/{name}"


def pin_problem(value: object) -> str:
    """Report why a release pin cannot be trusted, or "" when it is well formed."""
    if not isinstance(value, dict) or set(value) != {"schema", "repository", "tag", "assets"}:
        return "the pin needs exactly schema, repository, tag and assets"
    pin = cast(dict[str, Any], value)
    if pin["schema"] != 1:
        return "unsupported schema"
    if pin["repository"] != REPOSITORY:
        return f"repository must be {REPOSITORY}"
    tag = pin["tag"]
    if not isinstance(tag, str) or TAG.fullmatch(tag) is None:
        return "tag must be a usr-hook-release-<40 hex commit> prerelease"
    assets = pin["assets"]
    if not isinstance(assets, dict) or not assets:
        return "assets must be a non-empty object"
    for triple, asset in assets.items():
        if triple not in TRIPLES:
            return f"unsupported target {triple}"
        if not isinstance(asset, dict) or set(asset) != {"name", "size", "sha256"}:
            return f"{triple}: each asset needs exactly a name, size and sha256"
        if asset["name"] != asset_name(triple):
            return f"{triple}: name must be {asset_name(triple)}"
        if type(asset["size"]) is not int or asset["size"] <= 0:
            return f"{triple}: size must be a positive integer"
        if not isinstance(asset["sha256"], str) or SHA256.fullmatch(asset["sha256"]) is None:
            return f"{triple}: sha256 must be 64 lowercase hex digits"
    return ""


def read_pin(path: Path) -> tuple[dict[str, Any] | None, str]:
    """Return (pin, ""), (None, "") when no release is pinned, or (None, problem)."""
    try:
        text = path.read_text()
    except FileNotFoundError:
        return None, ""
    except OSError as error:
        return None, f"cannot read {path}: {error}"
    try:
        value = json.loads(text)
    except ValueError as error:
        return None, f"{path} is not JSON: {error}"
    problem = pin_problem(value)
    return (None, f"{path}: {problem}") if problem else (value, "")


def parse_sums(text: str) -> dict[str, str]:
    sums: dict[str, str] = {}
    for number, line in enumerate(text.splitlines(), 1):
        match = SUMS_LINE.fullmatch(line)
        if match is None:
            raise ValueError(f"SHA256SUMS line {number} is malformed")
        digest, name = match.groups()
        if name in sums:
            raise ValueError(f"SHA256SUMS lists {name} twice")
        sums[name] = digest
    return sums


def build_pin(tag: str, sums_text: str, sizes: dict[str, int]) -> dict[str, Any]:
    """Pin every target the release publishes, from its SHA256SUMS and the asset sizes."""
    sums = parse_sums(sums_text)
    assets: dict[str, Any] = {}
    for triple in TRIPLES:
        name = asset_name(triple)
        if name in sums:
            if name not in sizes:
                raise ValueError(f"the release lists no size for {name}")
            assets[triple] = {"name": name, "size": sizes[name], "sha256": sums[name]}
    pin = {"schema": 1, "repository": REPOSITORY, "tag": tag, "assets": assets}
    problem = pin_problem(pin)
    if problem:
        raise ValueError(problem)
    missing = [triple for triple in TRIPLES if triple not in assets]
    if missing:
        raise ValueError("the release publishes no asset for " + ", ".join(missing))
    return pin


def render(pin: dict[str, Any]) -> str:
    return json.dumps(pin, indent=2, sort_keys=True) + "\n"


def drifted_paths(root: Path, tag: str) -> list[str] | None:
    """Paths whose contents differ between the release commit and the working tree.

    None when the release commit is not in local history.
    """
    match = TAG.fullmatch(tag)
    if match is None:
        raise ValueError(f"not a usr-hook release tag: {tag}")
    commit = match.group(1)
    base = ["git", "-C", str(root)]
    if subprocess.run([*base, "cat-file", "-e", f"{commit}^{{commit}}"], capture_output=True).returncode:
        return None
    changed = subprocess.run([*base, "diff", "--name-only", commit, "--", *RELEASE_INPUTS],
                             capture_output=True, text=True, check=True).stdout.split()
    untracked = subprocess.run([*base, "ls-files", "--others", "--exclude-standard", "--", *RELEASE_INPUTS],
                               capture_output=True, text=True, check=True).stdout.split()
    return sorted({*changed, *untracked})


def fetch(url: str) -> bytes:
    request = urllib.request.Request(url, headers={"User-Agent": "usr-hook-release"})
    with urllib.request.urlopen(request, timeout=TIMEOUT) as response:
        return bytes(response.read())


def release_sizes(tag: str) -> dict[str, int]:
    api = json.loads(fetch(f"https://api.github.com/repos/{REPOSITORY}/releases/tags/{tag}"))
    return {asset["name"]: asset["size"] for asset in api["assets"]}


def write_atomic(path: Path, text: str) -> None:
    fd, tmp = tempfile.mkstemp(prefix=".usr-hook-pin.", dir=path.parent)
    try:
        with os.fdopen(fd, "w") as stream:
            stream.write(text)
        os.replace(tmp, path)
    finally:
        if os.path.exists(tmp):
            os.unlink(tmp)


def main(argv: list[str]) -> int:
    root = Path(__file__).resolve().parents[2]
    if len(argv) == 2 and argv[0] == "pin":
        try:
            sums = fetch(release_url(argv[1], "SHA256SUMS")).decode()
            pin = build_pin(argv[1], sums, release_sizes(argv[1]))
        except (OSError, ValueError, KeyError, TypeError) as error:
            print(f"usr_hook_release: {error}", file=sys.stderr)
            return 1
        write_atomic(PIN, render(pin))
        print(f"pinned {argv[1]} in {PIN.relative_to(root)}")
        return 0
    if argv == ["drift"]:
        pin, problem = read_pin(PIN)
        if problem:
            print(f"usr_hook_release: {problem}", file=sys.stderr)
            return 1
        if pin is None:
            print("no usr-hook release is pinned")
            return 0
        drift = drifted_paths(root, pin["tag"])
        if drift is None:
            print(f"{pin['tag']} is not in local history; fetch it to compare", file=sys.stderr)
            return 1
        for path in drift:
            print(path)
        return 1 if drift else 0
    print("usage: usr_hook_release.py pin TAG | drift", file=sys.stderr)
    return 2


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
