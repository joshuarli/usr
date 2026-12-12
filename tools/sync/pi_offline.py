"""Shared rules for usr's prebuilt Pi closure: no npm, npx, or pi package reconciliation.

pi_release installs the closure from the pinned pi-build release; this module
owns its locations, launcher and package identity.
"""
from __future__ import annotations

import hashlib
import json
import os
from collections.abc import Mapping
from pathlib import Path
import platform
import shlex

LEGACY_STAMP = ".usr-pi-runtime.json"
PACKAGES = {
    "@earendil-works/pi-coding-agent": "1.10.0",
    "pi-subagents": "0.90.0",
    "pi-muse-subscription": "0.1.0",
    "pi-devin-local": "0.4.2",
}


class OfflinePiError(ValueError):
    pass


def platform_key() -> str:
    system = platform.system().lower()
    machine = platform.machine().lower()
    arch = {"x86_64": "x64", "amd64": "x64", "aarch64": "arm64",
            "arm64": "arm64"}.get(machine)
    if system not in ("linux", "darwin") or arch is None:
        raise OfflinePiError(f"no prebuilt Pi runtime for {system}/{machine}")
    return f"{system}-{arch}"


def digest(file: Path) -> str:
    h = hashlib.sha256()
    with file.open("rb") as stream:
        for block in iter(lambda: stream.read(1 << 20), b""):
            h.update(block)
    return h.hexdigest()


def _base(env: Mapping[str, str], variable: str, default: Path) -> Path:
    base = Path(env.get(variable) or default)
    if not base.is_absolute():
        raise OfflinePiError(f"{variable} must be absolute")
    return base


def runtime_dir(home: Path, environ: dict[str, str] | None = None) -> Path:
    env = os.environ if environ is None else environ
    return _base(env, "XDG_DATA_HOME", home / ".local/share") / "pi-runtime"


def legacy_dir(home: Path, environ: dict[str, str] | None = None) -> Path:
    env = os.environ if environ is None else environ
    return _base(env, "XDG_DATA_HOME", home / ".local/share") / "pi"


def is_legacy_runtime(root: Path) -> bool:
    return (not root.is_symlink() and root.is_dir() and (root / LEGACY_STAMP).is_file()
            and (root / "bin/pi").is_file() and not (root / "bin/pi").is_symlink())


def cache_dir(home: Path, environ: dict[str, str] | None = None) -> Path:
    env = os.environ if environ is None else environ
    return _base(env, "XDG_CACHE_HOME", home / ".cache") / "usr/pi-releases"


def version_matches(root: Path, profile: str = "full") -> bool:
    if profile not in {"full", "headless-usr"}:
        return False
    try:
        for name, version in PACKAGES.items():
            actual = json.loads((root / "node_modules" / name / "package.json").read_text())["version"]
            if actual != version:
                return False
        if profile == "headless-usr":
            for name, entry in (("pi-subagents", "index.js"),
                                ("pi-muse-subscription", "src/index.js"),
                                ("pi-devin-local", "extensions/index.js")):
                if not (root / "node_modules" / name / entry).is_file():
                    return False
        return (root / "node_modules/@earendil-works/pi-coding-agent/dist/bundle/cli.js").is_file()
    except (OSError, KeyError, ValueError, TypeError):
        return False


def wrapper(root: Path, profile: str = "full") -> str:
    suffix = {"full": "ts", "headless-usr": "js"}[profile]
    sdk = root / "node_modules/@earendil-works/pi-coding-agent/dist/bundle/cli.js"
    subagent = root / f"node_modules/pi-subagents/index.{suffix}"
    devin = root / "node_modules/pi-devin-local/extensions/index.js"
    return ("#!/bin/sh\n"
            "# Bundled in usr; never install or update npm dependencies at runtime.\n"
            "set -eu\n"
            # PI_OFFLINE blocks any project-configured npm/git package auto-installs,
            # and prevents Pi's automatic model catalog/version update requests.
            "export PI_OFFLINE=1 PI_SKIP_VERSION_CHECK=1\n"
            'case "${1:-}" in\n'
            '  install|update) echo "usr-managed Pi: use /pi-update to change packages" >&2; exit 64;;\n'
            'esac\n'
            # Runtime selection may still point at an older pinned archive; the
            # Devin extension is only included after its verified release ships.
            f"if [ -f {shlex.quote(str(devin))} ]; then\n"
            f"  set -- --extension {shlex.quote(str(devin))} \"$@\"\n"
            "fi\n"
            f"exec node {shlex.quote(str(sdk))} "
            f"--extension {shlex.quote(str(subagent))} \"$@\"\n")
