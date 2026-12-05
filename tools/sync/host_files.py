"""Locate the host's system files beneath `SYNC_HOST_ROOT`, so a disposable fixture can stand in for `/`."""

from __future__ import annotations

from collections.abc import Mapping
from pathlib import Path


def host_path(env: Mapping[str, str], path: str) -> Path:
    """The absolute host `path`, such as `/etc/os-release`, prefixed with `SYNC_HOST_ROOT` when it is set; a relative root raises `ValueError`."""
    root = env.get("SYNC_HOST_ROOT", "")
    if root and not root.startswith("/"):
        raise ValueError("SYNC_HOST_ROOT must be an absolute path")
    return Path(root + path)
