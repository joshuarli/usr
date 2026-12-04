"""Validation and extraction of the ffmpeg-build shared runtime archive.

The archive holds the ffmpeg and ffprobe programs plus their libav shared
libraries. Symlinks are allowed only as the library version links directly in
lib/, each naming a sibling that resolves to a regular file.
"""

from __future__ import annotations

import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import tempfile
from collections.abc import Sequence

import buildlib.archive
import buildlib.elf
import buildlib.macho

LIBRARIES = ("libavcodec", "libavdevice", "libavfilter", "libavformat", "libavutil", "libswresample", "libswscale")
# Linux runtimes from ffmpeg-build#88 on bundle libva; Player pins exact older runtimes that do not.
LINUX_BUNDLED = ("libva", "libva-drm")
PROGRAMS = ("ffmpeg", "ffprobe")
MANIFEST = "share/ffmpeg-build/manifest.json"
MAX_EXTRACTED_BYTES = 1 << 30
SHA256 = re.compile(r"^[0-9a-f]{64}$")


class RuntimeArchiveError(Exception):
    pass


def identity_key(os_name: str) -> str:
    return "install_name" if os_name == "darwin" else "soname"


def identity_name(library: str, major: int, os_name: str) -> str:
    return f"@rpath/{library}.{major}.dylib" if os_name == "darwin" else f"{library}.so.{major}"


def link_names(library: str, major: int, os_name: str) -> list[str]:
    if os_name == "darwin":
        return [f"{library}.{major}.dylib", f"{library}.dylib"]
    return [f"{library}.so.{major}", f"{library}.so"]


def versioned_file_pattern(library: str, os_name: str) -> re.Pattern[str]:
    if os_name == "darwin":
        return re.compile(rf"^lib/{library}\.(\d+)(?:\.\d+)*\.dylib$")
    return re.compile(rf"^lib/{library}\.so\.(\d+)(?:\.\d+)*$")


def plan_members(members: Sequence[buildlib.archive.Member], top: str) -> None:
    by_name: dict[str, buildlib.archive.Member] = {}
    total = 0
    for member in members:
        name = member.name
        if name.split("/")[0] != top:
            raise RuntimeArchiveError(f"member {name!r} is outside {top}/")
        if name in by_name:
            raise RuntimeArchiveError(f"duplicate member {name!r}")
        if member.kind == "hardlink":
            raise RuntimeArchiveError(f"member {name!r} is neither a file, a directory, nor a symlink")
        total += member.size
        by_name[name] = member
    if total > MAX_EXTRACTED_BYTES:
        raise RuntimeArchiveError("archive expands beyond the size limit")
    top_member = by_name.get(top)
    if not by_name or (top_member is not None and top_member.kind != "directory"):
        raise RuntimeArchiveError(f"archive has no {top}/ directory")
    for name in by_name:
        parts = name.split("/")
        for depth in range(1, len(parts)):
            ancestor = by_name.get("/".join(parts[:depth]))
            if ancestor is not None and ancestor.kind != "directory":
                raise RuntimeArchiveError(f"member {name!r} lies below non-directory {ancestor.name!r}")
    for member in by_name.values():
        if member.kind == "symlink":
            _check_link(member, top, by_name)


def _check_link(member: buildlib.archive.Member, top: str, by_name: dict[str, buildlib.archive.Member]) -> None:
    relative = member.name[len(top) + 1:]
    parts = relative.split("/")
    if len(parts) != 2 or parts[0] != "lib":
        raise RuntimeArchiveError(f"symlink {member.name!r} is not directly in lib/")
    seen = {member.name}
    current = member
    while current.kind == "symlink":
        target = current.link
        if target in (".", "..") or "/" in target:
            raise RuntimeArchiveError(f"symlink {current.name!r} target {target!r} is not a sibling filename")
        resolved = f"{top}/lib/{target}"
        if resolved in seen:
            raise RuntimeArchiveError(f"symlink {member.name!r} is cyclic")
        seen.add(resolved)
        nxt = by_name.get(resolved)
        if nxt is None:
            raise RuntimeArchiveError(f"symlink {current.name!r} is dangling")
        current = nxt
    if current.kind != "file":
        raise RuntimeArchiveError(f"symlink {member.name!r} does not resolve to a regular file")


def extract(archive_path: Path, top: str, target: Path) -> None:
    scratch = Path(tempfile.mkdtemp(prefix=".unpack-", dir=target.parent))
    try:
        buildlib.archive.extract(archive_path, scratch, accept=lambda members: plan_members(members, top))
        for child in (scratch / top).iterdir():
            os.replace(child, target / child.name)
    except buildlib.archive.ArchiveError as exc:
        raise RuntimeArchiveError(str(exc)) from exc
    except OSError as exc:
        raise RuntimeArchiveError(f"cannot extract: {exc}") from exc
    finally:
        shutil.rmtree(scratch, ignore_errors=True)


def library_identity(path: Path, os_name: str) -> str:
    try:
        identity = buildlib.macho.dylib_id(path) if os_name == "darwin" else buildlib.elf.soname(path)
    except (buildlib.elf.ELFError, buildlib.macho.MachOError) as exc:
        raise RuntimeArchiveError(f"{path.name}: {exc}") from exc
    if identity is None:
        raise RuntimeArchiveError(f"{path.name} declares no {identity_key(os_name)}")
    return identity


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for part in iter(lambda: stream.read(1 << 20), b""):
            digest.update(part)
    return digest.hexdigest()


def _regular(root: Path, relative: str) -> Path:
    path = root / relative
    if path.is_symlink() or not path.is_file():
        raise RuntimeArchiveError(f"{relative} is missing or not a regular file")
    return path


def verified_libraries(root: Path, os_name: str) -> dict[str, Path]:
    """Check the installed tree against its manifest; return library name to real file."""
    try:
        manifest = json.loads(_regular(root, MANIFEST).read_text())
    except ValueError as exc:
        raise RuntimeArchiveError(f"{MANIFEST} is not valid JSON") from exc
    libraries = manifest.get("libraries") if isinstance(manifest, dict) else None
    if not isinstance(libraries, dict):
        raise RuntimeArchiveError(f"{MANIFEST} libraries must be an object")
    bundled = LINUX_BUNDLED if os_name == "linux" and set(LINUX_BUNDLED) & set(libraries) else ()
    if set(libraries) != {*LIBRARIES, *bundled}:
        also = f", optionally with both {' and '.join(LINUX_BUNDLED)}" if os_name == "linux" else ""
        raise RuntimeArchiveError(f"{MANIFEST} libraries must be exactly {', '.join(LIBRARIES)}{also}")
    key = identity_key(os_name)
    files: dict[str, Path] = {}
    for library in LIBRARIES:
        entry = libraries[library]
        if not isinstance(entry, dict) or set(entry) != {"file", "links", key, "sha256"}:
            raise RuntimeArchiveError(f"{library}: manifest entry must have file, links, {key}, and sha256")
        file, links, identity, sha256 = entry["file"], entry["links"], entry[key], entry["sha256"]
        match = versioned_file_pattern(library, os_name).match(file) if isinstance(file, str) else None
        if match is None:
            raise RuntimeArchiveError(f"{library}: {file!r} is not a versioned library file in lib/")
        major = int(match.group(1))
        if identity != identity_name(library, major, os_name):
            raise RuntimeArchiveError(f"{library}: manifest {key} {identity!r} does not match its major version")
        want_links = sorted(f"lib/{name}" for name in link_names(library, major, os_name))
        if not isinstance(links, list) or sorted(map(str, links)) != want_links:
            raise RuntimeArchiveError(f"{library}: manifest links must be {want_links}")
        if not isinstance(sha256, str) or not SHA256.match(sha256):
            raise RuntimeArchiveError(f"{library}: manifest sha256 is malformed")
        path = _regular(root, file)
        actual = library_identity(path, os_name)
        if actual != identity:
            raise RuntimeArchiveError(f"{library}: library reports {key} {actual!r}, expected {identity!r}")
        if sha256_file(path) != sha256:
            raise RuntimeArchiveError(f"{library}: sha256 does not match the manifest")
        for link in links:
            link_path = root / link
            if not link_path.is_symlink() or os.readlink(link_path) != Path(file).name \
                    or not link_path.resolve().samefile(path):
                raise RuntimeArchiveError(f"{library}: {link} is not a symlink to {Path(file).name}")
        files[library] = path
    for library in bundled:
        entry = libraries[library]
        if not isinstance(entry, dict) or set(entry) != {"file", "links", key, "sha256"}:
            raise RuntimeArchiveError(f"{library}: manifest entry must have file, links, {key}, and sha256")
        file, identity, sha256 = entry["file"], entry[key], entry["sha256"]
        match = re.fullmatch(rf"lib/({re.escape(library)}\.so\.\d+)", file) if isinstance(file, str) else None
        if match is None or identity != match.group(1):
            raise RuntimeArchiveError(f"{library}: {file!r} must be lib/<{key}> with {key} {identity!r}")
        if entry["links"] != []:
            raise RuntimeArchiveError(f"{library}: a bundled library has no links")
        if not isinstance(sha256, str) or not SHA256.match(sha256):
            raise RuntimeArchiveError(f"{library}: manifest sha256 is malformed")
        path = _regular(root, file)
        actual = library_identity(path, os_name)
        if actual != identity:
            raise RuntimeArchiveError(f"{library}: library reports {key} {actual!r}, expected {identity!r}")
        if sha256_file(path) != sha256:
            raise RuntimeArchiveError(f"{library}: sha256 does not match the manifest")
        files[library] = path
    return files


def check_identity(root: Path, *, target: str, version: str, commit: str, archive: str) -> None:
    try:
        manifest = json.loads(_regular(root, MANIFEST).read_text())
    except ValueError as exc:
        raise RuntimeArchiveError(f"{MANIFEST} is not valid JSON") from exc
    want = {("profile",): "runtime", ("target",): target, ("sources", "ffmpeg", "version"): version,
            ("producer", "commit"): commit, ("release", "archive"): archive}
    for keys, value in want.items():
        found = manifest
        for key in keys:
            found = found.get(key) if isinstance(found, dict) else None
        if found != value:
            raise RuntimeArchiveError(f"{MANIFEST} {'.'.join(keys)} is {found!r}, expected {value!r}")


def verified_programs(root: Path) -> list[Path]:
    programs = []
    for name in PROGRAMS:
        path = _regular(root, f"bin/{name}")
        if not os.access(path, os.X_OK):
            raise RuntimeArchiveError(f"bin/{name} is not executable")
        programs.append(path)
    return programs
