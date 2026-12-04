#!/usr/bin/env python3
"""Inventory candidate instruction surfaces and verify text-only commit differences."""
from __future__ import annotations

import argparse
import codecs
from contextlib import ExitStack
import errno
import hashlib
import json
import os
from pathlib import Path, PurePosixPath
import selectors
import signal
import stat
import subprocess
import sys
import time
from typing import NotRequired, TextIO, TypedDict

PROSE_SUFFIXES = {".md", ".markdown", ".mdx", ".rst", ".rest", ".adoc", ".asciidoc", ".txt", ".text", ".mdc", ".prompt", ".instructions", ".rules", ".html", ".htm"}
CONTEXT_DIRS = {"agents", "skills", "rules", "clinerules", "agentrules", "instructions", "prompts", "commands", "standards", "docs"}
CONTEXT_SUFFIXES = {"", ".yaml", ".yml", ".json", ".toml", ".xml"}
CONTEXT_NAMES = {"agents", "claude", "gemini", "readme", "contributing", ".cursorrules", ".windsurfrules", ".clinerules", ".roomodes", "llms.txt", "llms-full.txt"}
MAX_BYTES = 16 * 1024 * 1024
MAX_GIT_BYTES = 64 * 1024 * 1024
CHUNK_BYTES = 64 * 1024
GIT_TIMEOUT = 60
PENDING_SIGNAL: int | None = None
STOP_SIGNALS = (signal.SIGINT, signal.SIGTERM, signal.SIGHUP, signal.SIGQUIT)
TREE_MODES = {"040000": "tree", "100644": "blob", "100755": "blob", "120000": "blob", "160000": "commit"}
Entry = tuple[str, str, str]


class FileInfo(TypedDict):
    file_type: str
    link_target: NotRequired[str]
    utf8_text: bool
    bytes: int
    sha256: str


def git(root: Path, *args: str, max_output: int = MAX_GIT_BYTES) -> bytes:
    check_interrupted()
    env = {name: value for name, value in os.environ.items() if not name.startswith("GIT_")}
    env.update(LC_ALL="C", GIT_CONFIG_NOSYSTEM="1", GIT_CONFIG_SYSTEM=os.devnull,
               GIT_CONFIG_GLOBAL=os.devnull, GIT_GRAFT_FILE=os.devnull, GIT_NO_LAZY_FETCH="1",
               GIT_ALLOW_PROTOCOL="", GIT_OPTIONAL_LOCKS="0", GIT_TERMINAL_PROMPT="0")
    command = ["git", "--no-replace-objects", "-c", "core.fsmonitor=false", "-c", f"core.hooksPath={os.devnull}",
               "-c", "core.warnAmbiguousRefs=true", "-c", "advice.graftFileDeprecated=false", "-C", str(root), *args]
    with subprocess.Popen(command, env=env, stdin=subprocess.DEVNULL,
                          stdout=subprocess.PIPE, stderr=subprocess.PIPE) as process:
        try:
            check_interrupted()
            assert process.stdout is not None and process.stderr is not None
            output, diagnostics = bytearray(), bytearray()
            deadline = time.monotonic() + GIT_TIMEOUT
            with selectors.DefaultSelector() as ready:
                ready.register(process.stdout, selectors.EVENT_READ, (output, max_output, "stdout"))
                ready.register(process.stderr, selectors.EVENT_READ, (diagnostics, CHUNK_BYTES, "stderr"))
                while ready.get_map():
                    check_interrupted()
                    remaining = deadline - time.monotonic()
                    if remaining <= 0: raise subprocess.TimeoutExpired(command, GIT_TIMEOUT)
                    for key, _ in ready.select(min(remaining, 0.1)):
                        check_interrupted()
                        chunk = os.read(key.fd, CHUNK_BYTES)
                        if not chunk:
                            ready.unregister(key.fileobj)
                            continue
                        buffer, limit, stream = key.data
                        if len(buffer) + len(chunk) > limit:
                            raise ValueError(f"Git {stream} exceeds {limit} bytes; audit incomplete")
                        buffer.extend(chunk)
                while process.poll() is None:
                    check_interrupted()
                    remaining = deadline - time.monotonic()
                    if remaining <= 0: raise subprocess.TimeoutExpired(command, GIT_TIMEOUT)
                    try: process.wait(timeout=min(remaining, 0.1))
                    except subprocess.TimeoutExpired: pass
                check_interrupted()
        finally:
            if process.poll() is None: process.kill()
            process.wait()
    if process.returncode or b"ambiguous" in diagnostics:
        raise ValueError(diagnostics.decode("utf-8", "replace").strip() or "Git command failed")
    return bytes(output)


def repo_root(path: str) -> Path:
    requested = Path(path).resolve(strict=True)
    selected = Path(os.fsdecode(git(requested, "rev-parse", "--absolute-git-dir").removesuffix(b"\n"))).resolve()
    root = Path(os.fsdecode(git(requested, "rev-parse", "--show-toplevel").removesuffix(b"\n"))).resolve(strict=True)
    if not requested.is_relative_to(root):
        raise ValueError("Git worktree configuration redirects outside the requested repository")
    discovered = Path(os.fsdecode(git(root, "rev-parse", "--absolute-git-dir").removesuffix(b"\n"))).resolve()
    if discovered != selected:
        raise ValueError("Git worktree configuration selects a different repository")
    return root


def exact_path(path: str) -> str:
    value = PurePosixPath(path)
    if not value.parts or value.is_absolute() or ".." in value.parts or str(value) != path or "\0" in path:
        raise ValueError(f"expected an exact repository-relative file path: {path!r}")
    return path


def kind(path: str) -> str | None:
    value = PurePosixPath(path)
    parts = {part.lower().lstrip(".") for part in value.parts[:-1]}
    name, suffix = value.name.lower(), value.suffix.lower()
    if suffix not in PROSE_SUFFIXES and name not in CONTEXT_NAMES and not (parts & CONTEXT_DIRS and suffix in CONTEXT_SUFFIXES):
        return None
    if "skills" in parts or name == "skill.md": return "skill"
    if parts & {"rules", "clinerules", "agentrules", "instructions", "prompts", "standards"} or name in CONTEXT_NAMES or name in {"agents.md", "claude.md", "gemini.md"}: return "instruction-or-rule"
    return "doc"


def text_bytes(data: bytes) -> bool:
    if b"\0" in data: return False
    try: data.decode("utf-8")
    except UnicodeDecodeError: return False
    return True


def file_state(info: os.stat_result) -> tuple[int, ...]:
    return info.st_dev, info.st_ino, info.st_mode, info.st_size, info.st_mtime_ns, info.st_ctime_ns


def identity(info: os.stat_result) -> tuple[int, ...]:
    return info.st_dev, info.st_ino, info.st_mode


def inspect_file(root_fd: int, name: str, max_bytes: int) -> FileInfo:
    parts = PurePosixPath(exact_path(name)).parts
    with ExitStack() as handles:
        parent_fd = root_fd
        parents = []
        for part in parts[:-1]:
            check_interrupted()
            try:
                child_fd = os.open(part, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=parent_fd)
            except OSError as error:
                if error.errno in {errno.ELOOP, errno.ENOTDIR}:
                    raise ValueError("symlink parent or non-directory; content not read") from error
                raise
            handles.callback(os.close, child_fd)
            parents.append((parent_fd, part, child_fd))
            parent_fd = child_fd
        leaf = parts[-1]
        check_interrupted()
        before = os.stat(leaf, dir_fd=parent_fd, follow_symlinks=False)
        if before.st_size > max_bytes: raise ValueError(f"file exceeds --max-bytes={max_bytes}; content not read")
        if stat.S_ISLNK(before.st_mode):
            target = os.readlink(leaf, dir_fd=parent_fd)
            data = os.fsencode(target)
            result: FileInfo = {"file_type": "symlink", "link_target": target, "utf8_text": False,
                                "bytes": len(data), "sha256": hashlib.sha256(data).hexdigest()}
        elif stat.S_ISREG(before.st_mode):
            fd = os.open(leaf, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=parent_fd)
            handles.callback(os.close, fd)
            check_interrupted()
            if file_state(os.fstat(fd)) != file_state(before): raise ValueError("file changed before read")
            digest = hashlib.sha256()
            decoder = codecs.getincrementaldecoder("utf-8")()
            valid, size = True, 0
            while size <= before.st_size:
                check_interrupted()
                chunk = os.read(fd, min(CHUNK_BYTES, before.st_size + 1 - size))
                if not chunk: break
                size += len(chunk)
                digest.update(chunk)
                if valid:
                    if b"\0" in chunk: valid = False
                    else:
                        try: decoder.decode(chunk)
                        except UnicodeDecodeError: valid = False
            if valid:
                try: decoder.decode(b"", final=True)
                except UnicodeDecodeError: valid = False
            if size != before.st_size or file_state(os.fstat(fd)) != file_state(before):
                raise ValueError("file changed during read")
            result = {"file_type": "regular", "utf8_text": valid, "bytes": size, "sha256": digest.hexdigest()}
        else:
            raise ValueError("not a regular file or symlink; content not read")
        if file_state(os.stat(leaf, dir_fd=parent_fd, follow_symlinks=False)) != file_state(before):
            raise ValueError("file changed during read")
        for ancestor_fd, part, child_fd in parents:
            if identity(os.stat(part, dir_fd=ancestor_fd, follow_symlinks=False)) != identity(os.fstat(child_fd)):
                raise ValueError("parent directory changed during read")
        check_interrupted()
        return result


def inventory(root: Path, includes: list[str], untracked: bool, max_bytes: int = MAX_BYTES) -> tuple[dict[str, object], int]:
    tracked: dict[str, str] = {}
    for record in git(root, "ls-files", "--stage", "-z").split(b"\0"):
        check_interrupted()
        if not record: continue
        header, raw_path = record.split(b"\t", 1)
        mode, _, stage = header.decode("ascii").split()
        if stage != "0": raise ValueError("resolve the conflicted index before inventory")
        name = exact_path(os.fsdecode(raw_path))
        if name in tracked: raise ValueError(f"duplicate index path: {name!r}")
        tracked[name] = mode
    paths = set(tracked)
    if untracked:
        paths.update(os.fsdecode(p) for p in git(root, "ls-files", "--others", "--exclude-standard", "-z").split(b"\0") if p)
    forced = {exact_path(p) for p in includes}
    if missing := forced - paths:
        raise ValueError(f"included paths are not tracked (or admitted by --untracked): {sorted(missing)!r}")
    rows: list[dict[str, object]] = []
    errors = 0
    total_bytes = 0
    root_fd = os.open(root, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        for name in sorted(paths):
            check_interrupted()
            category = kind(name) or ("explicit" if name in forced else None)
            if category is None: continue
            row: dict[str, object] = {"path": name, "kind": category, "tracked": name in tracked, "git_mode": tracked.get(name)}
            try:
                observation = inspect_file(root_fd, name, max_bytes)
                row.update(observation)
                total_bytes += observation["bytes"]
            except (OSError, ValueError) as error:
                row.update(bytes=None, sha256=None, error=str(error))
                errors += 1
            rows.append(row)
        if identity(os.stat(root, follow_symlinks=False)) != identity(os.fstat(root_fd)):
            raise ValueError("repository directory changed during inventory")
    finally:
        os.close(root_fd)
    result: dict[str, object] = {"schema": 1, "source": "worktree", "candidate_inventory": True,
                               "files": rows, "total_bytes": total_bytes, "errors": errors, "max_bytes": max_bytes,
                               "note": "Review audience and claims manually. Reads are checked per file, not an atomic snapshot. Symlink sizes and hashes describe link targets. Submodules and external or harness-injected text require separate inventories."}
    return result, int(bool(errors))


def commit(root: Path, revision: str) -> str:
    if not revision: raise ValueError("revision must not be empty")
    return git(root, "rev-parse", "--verify", "--end-of-options", revision + "^{commit}").decode("ascii").strip()


def tree(root: Path, revision: str) -> dict[str, Entry]:
    root_oid = git(root, "rev-parse", "--verify", revision + "^{tree}").decode("ascii").strip()
    entries: dict[str, Entry] = {}
    directories = {"": root_oid}
    children: dict[str, list[tuple[bytes, Entry]]] = {}
    for record in git(root, "ls-tree", "-r", "-t", "-z", "--full-tree", revision).split(b"\0"):
        check_interrupted()
        if record:
            header, path = record.split(b"\t", 1)
            mode, object_type, oid = header.decode("ascii").split()
            name = exact_path(os.fsdecode(path))
            if name in entries: raise ValueError(f"duplicate tree path: {name!r}")
            if TREE_MODES.get(mode) != object_type or len(oid) != len(root_oid):
                raise ValueError(f"invalid tree entry: {name!r}")
            entry = (mode, object_type, oid)
            entries[name] = entry
            parent, _, leaf = name.rpartition("/")
            children.setdefault(parent, []).append((os.fsencode(leaf), entry))
            if object_type == "tree": directories[name] = oid
    if children.keys() - directories.keys(): raise ValueError("tree entry has an invalid parent")
    for directory, expected in directories.items():
        check_interrupted()
        records = []
        for name, (mode, _object_type, oid) in sorted(children.get(directory, []), key=lambda item: item[0] + (b"/" if item[1][1] == "tree" else b"")):
            check_interrupted()
            records.append(mode.lstrip("0").encode("ascii") + b" " + name + b"\0" + bytes.fromhex(oid))
        digest = hashlib.new("sha1" if len(expected) == 40 else "sha256")
        digest.update(b"tree " + str(sum(map(len, records))).encode("ascii") + b"\0")
        for record in records: digest.update(record)
        if digest.hexdigest() != expected: raise ValueError(f"noncanonical or inconsistent tree: {directory or '.'!r}")
    return {path: entry for path, entry in entries.items() if entry[1] != "tree" or path not in children}


def compare(root: Path, base: str, candidate: str, allow: list[str], max_bytes: int = MAX_BYTES) -> tuple[dict[str, object], int]:
    allowed = {exact_path(path) for path in allow}
    base_sha, candidate_sha = commit(root, base), commit(root, candidate)
    before, after = tree(root, base_sha), tree(root, candidate_sha)
    if missing := allowed - (before.keys() | after.keys()):
        raise ValueError(f"allowlisted paths exist in neither commit: {sorted(missing)!r}")
    differences: list[dict[str, object]] = []
    for path in sorted(before.keys() | after.keys()):
        check_interrupted()
        old, new = before.get(path), after.get(path)
        if old == new: continue
        violations = []
        if path not in allowed: violations.append("outside text allowlist")
        if old and new and old[0] != new[0]: violations.append("file mode changed")
        for label, entry in (("base", old), ("candidate", new)):
            if entry is None: continue
            mode, object_type, oid = entry
            if mode != "100644" or object_type != "blob":
                violations.append(f"{label}: not a non-executable regular file")
            elif path in allowed:
                if int(git(root, "cat-file", "-s", oid)) > max_bytes:
                    violations.append(f"{label}: blob exceeds --max-bytes={max_bytes}")
                elif not text_bytes(git(root, "cat-file", "blob", oid, max_output=max_bytes)):
                    violations.append(f"{label}: not UTF-8 text without NUL bytes")
        differences.append({"path": path, "status": "added" if old is None else "deleted" if new is None else "modified",
                            "base": old, "candidate": new, "violations": violations})
    valid = not any(row["violations"] for row in differences)
    result: dict[str, object] = {"schema": 1, "base": base_sha, "candidate": candidate_sha,
                               "allow": sorted(allowed), "text_only": valid, "differences": differences, "max_bytes": max_bytes,
                               "note": "Checks committed trees only. An allowlisted text file may be executable input; audit consumers and keep harness/environment controls separately."}
    return result, int(not valid)


def byte_limit(value: str) -> int:
    try: size = int(value)
    except ValueError: raise argparse.ArgumentTypeError("expected a positive integer byte limit") from None
    if size <= 0: raise argparse.ArgumentTypeError("expected a positive integer byte limit")
    return size


class Interrupted(BaseException):
    def __init__(self, signum: int) -> None:
        self.signum = signum


def interrupt(signum: int, _frame: object) -> None:
    global PENDING_SIGNAL
    if PENDING_SIGNAL is None: PENDING_SIGNAL = signum
    signal.signal(signum, signal.SIG_DFL)


def check_interrupted() -> None:
    if PENDING_SIGNAL is not None: raise Interrupted(PENDING_SIGNAL)


def interrupt_output(signum: int, frame: object) -> None:
    interrupt(signum, frame)
    check_interrupted()


def write_output(encoded: str, stream: TextIO) -> None:
    for signum in STOP_SIGNALS: signal.signal(signum, interrupt_output)
    check_interrupted()
    print(encoded, file=stream, flush=True)
    check_interrupted()


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, epilog=(
        f"Python 3.11+ on macOS/Linux. File/blob limit: {MAX_BYTES} bytes by default (--max-bytes). "
        f"Each Git call is limited to {GIT_TIMEOUT}s, {MAX_GIT_BYTES} stdout bytes and {CHUNK_BYTES} stderr bytes. "
        "Exit 0: complete/pass; 1: file errors or rejected differences; 2: input/Git errors. "
        "Ctrl-C stops at the next checked read or bounded wait, closes files and reaps its Git child; a second signal forces termination. "
        "Signal death is preserved (SIGINT: 130 in a shell). Rerun for a complete result."))
    commands = parser.add_subparsers(dest="command", required=True)
    listing = commands.add_parser("inventory", help="list candidate docs/rules/skills with exact current byte counts")
    listing.add_argument("--root", default=".", help="repository or a directory inside it (default: current directory)")
    listing.add_argument("--include", action="append", default=[], metavar="PATH", help="add an exact unusual path")
    listing.add_argument("--untracked", action="store_true", help="include untracked, non-ignored candidates")
    listing.add_argument("--max-bytes", type=byte_limit, default=MAX_BYTES, help="maximum bytes per file (default: %(default)s); larger files are errors")
    listing.epilog = "Example: docs-refresh-audit.py inventory --root . --untracked"
    comparison = commands.add_parser("compare", help="reject commit differences outside the approved text set")
    comparison.add_argument("--root", default=".", help="repository or a directory inside it (default: current directory)")
    comparison.add_argument("--base", required=True, help="unambiguous commit revision for the shared baseline")
    comparison.add_argument("--candidate", required=True, help="unambiguous commit revision for the text condition")
    comparison.add_argument("--allow", action="append", default=[], metavar="PATH", help="exact text path; repeat for each permitted change")
    comparison.add_argument("--max-bytes", type=byte_limit, default=MAX_BYTES, help="maximum bytes per changed text blob (default: %(default)s); larger blobs fail")
    comparison.epilog = "Example: docs-refresh-audit.py compare --root . --base BASE --candidate CANDIDATE --allow AGENTS.md"
    args = parser.parse_args()
    try:
        root = repo_root(args.root)
        if args.command == "inventory": result, status = inventory(root, args.include, args.untracked, args.max_bytes)
        else: result, status = compare(root, args.base, args.candidate, args.allow, args.max_bytes)
        encoded = json.dumps(result, indent=2, ensure_ascii=True)
        write_output(encoded, sys.stdout)
        return status
    except (OSError, ValueError, subprocess.TimeoutExpired) as error:
        write_output(json.dumps({"error": str(error)}), sys.stderr)
        return 2


if __name__ == "__main__":
    for signum in STOP_SIGNALS:
        signal.signal(signum, interrupt)
    try:
        sys.exit(main())
    except Interrupted as error:
        print("Audit interrupted; rerun to obtain a complete result.", file=sys.stderr)
        signal.signal(error.signum, signal.SIG_DFL)
        os.kill(os.getpid(), error.signum)
