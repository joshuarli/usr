#!/usr/bin/env python3
"""Inventory candidate instruction surfaces and verify text-only commit differences."""
from __future__ import annotations

import argparse
import hashlib
import json
import os
from pathlib import Path, PurePosixPath
import stat
import subprocess
import sys

PROSE_SUFFIXES = {".md", ".markdown", ".mdx", ".rst", ".rest", ".adoc", ".asciidoc", ".txt", ".text", ".mdc", ".prompt", ".instructions", ".rules", ".html", ".htm"}
CONTEXT_DIRS = {"agents", "skills", "rules", "clinerules", "agentrules", "instructions", "prompts", "commands", "standards", "docs"}
CONTEXT_SUFFIXES = {"", ".yaml", ".yml", ".json", ".toml", ".xml"}
CONTEXT_NAMES = {"agents", "claude", "gemini", "readme", "contributing", ".cursorrules", ".windsurfrules", ".clinerules", ".roomodes", "llms.txt", "llms-full.txt"}
GIT_CONTEXT_ENV = {"GIT_DIR", "GIT_COMMON_DIR", "GIT_WORK_TREE", "GIT_IMPLICIT_WORK_TREE", "GIT_INDEX_FILE",
                   "GIT_OBJECT_DIRECTORY", "GIT_ALTERNATE_OBJECT_DIRECTORIES", "GIT_NAMESPACE", "GIT_PREFIX",
                   "GIT_GRAFT_FILE", "GIT_SHALLOW_FILE", "GIT_NO_REPLACE_OBJECTS", "GIT_REPLACE_REF_BASE",
                   "GIT_CEILING_DIRECTORIES", "GIT_DISCOVERY_ACROSS_FILESYSTEM"}
Entry = tuple[str, str, str]


def git(root: Path, *args: str) -> bytes:
    env = {name: value for name, value in os.environ.items()
           if name not in GIT_CONTEXT_ENV and name != "GIT_CONFIG" and not name.startswith("GIT_CONFIG_")}
    result = subprocess.run(["git", "--no-replace-objects", "-C", str(root), *args],
                            env={**env, "LC_ALL": "C"}, capture_output=True, timeout=60)
    if result.returncode or b"ambiguous" in result.stderr:
        raise ValueError(result.stderr.decode("utf-8", "replace").strip() or "Git command failed")
    return result.stdout


def repo_root(path: str) -> Path:
    return Path(os.fsdecode(git(Path(path), "rev-parse", "--show-toplevel").removesuffix(b"\n"))).resolve()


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


def inventory(root: Path, includes: list[str], untracked: bool) -> tuple[dict[str, object], int]:
    tracked: dict[str, str] = {}
    for record in git(root, "ls-files", "--stage", "-z").split(b"\0"):
        if not record: continue
        header, raw_path = record.split(b"\t", 1)
        mode, _, stage = header.decode("ascii").split()
        if stage != "0": raise ValueError("resolve the conflicted index before inventory")
        tracked[os.fsdecode(raw_path)] = mode
    paths = set(tracked)
    if untracked:
        paths.update(os.fsdecode(p) for p in git(root, "ls-files", "--others", "--exclude-standard", "-z").split(b"\0") if p)
    forced = {exact_path(p) for p in includes}
    if missing := forced - paths:
        raise ValueError(f"included paths are not tracked (or admitted by --untracked): {sorted(missing)!r}")
    rows: list[dict[str, object]] = []
    errors = 0
    total_bytes = 0
    for name in sorted(paths):
        category = kind(name) or ("explicit" if name in forced else None)
        if category is None: continue
        row: dict[str, object] = {"path": name, "kind": category, "tracked": name in tracked, "git_mode": tracked.get(name)}
        try:
            file = root / name
            parent = root
            for part in PurePosixPath(name).parts[:-1]:
                parent /= part
                if parent.is_symlink(): raise ValueError("symlink parent; content not read")
            mode = file.lstat().st_mode
            if stat.S_ISLNK(mode):
                target = os.readlink(file)
                data = os.fsencode(target)
                row.update(file_type="symlink", link_target=target, utf8_text=False)
            elif stat.S_ISREG(mode):
                data = file.read_bytes()
                row.update(file_type="regular", utf8_text=text_bytes(data))
            else: raise ValueError("not a regular file or symlink; content not read")
            row.update(bytes=len(data), sha256=hashlib.sha256(data).hexdigest())
            total_bytes += len(data)
        except (OSError, ValueError) as error:
            row.update(bytes=None, sha256=None, error=str(error))
            errors += 1
        rows.append(row)
    result: dict[str, object] = {"schema": 1, "source": "worktree", "candidate_inventory": True,
                               "files": rows, "total_bytes": total_bytes, "errors": errors,
                               "note": "Review audience and claims manually. Symlink sizes and hashes describe link targets, not target contents; external and harness-injected text is outside this inventory."}
    return result, int(bool(errors))


def commit(root: Path, revision: str) -> str:
    return git(root, "rev-parse", "--verify", "--end-of-options", revision + "^{commit}").decode("ascii").strip()


def tree(root: Path, revision: str) -> dict[str, Entry]:
    entries: dict[str, Entry] = {}
    for record in git(root, "ls-tree", "-r", "-t", "-z", "--full-tree", revision).split(b"\0"):
        if record:
            header, path = record.split(b"\t", 1)
            mode, object_type, oid = header.decode("ascii").split()
            entries[os.fsdecode(path)] = (mode, object_type, oid)
    nonempty_trees = {str(PurePosixPath(path).parent) for path in entries}
    return {path: entry for path, entry in entries.items() if entry[1] != "tree" or path not in nonempty_trees}


def compare(root: Path, base: str, candidate: str, allow: list[str]) -> tuple[dict[str, object], int]:
    allowed = {exact_path(path) for path in allow}
    base_sha, candidate_sha = commit(root, base), commit(root, candidate)
    before, after = tree(root, base_sha), tree(root, candidate_sha)
    if missing := allowed - (before.keys() | after.keys()):
        raise ValueError(f"allowlisted paths exist in neither commit: {sorted(missing)!r}")
    differences: list[dict[str, object]] = []
    for path in sorted(before.keys() | after.keys()):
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
            elif path in allowed and not text_bytes(git(root, "cat-file", "blob", oid)):
                violations.append(f"{label}: not UTF-8 text without NUL bytes")
        differences.append({"path": path, "status": "added" if old is None else "deleted" if new is None else "modified",
                            "base": old, "candidate": new, "violations": violations})
    valid = not any(row["violations"] for row in differences)
    result: dict[str, object] = {"schema": 1, "base": base_sha, "candidate": candidate_sha,
                               "allow": sorted(allowed), "text_only": valid, "differences": differences,
                               "note": "Checks committed trees only. An allowlisted text file may be executable input; audit consumers and keep harness/environment controls separately."}
    return result, int(not valid)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    listing = commands.add_parser("inventory", help="list candidate docs/rules/skills with exact current byte counts")
    listing.add_argument("--root", default=".")
    listing.add_argument("--include", action="append", default=[], metavar="PATH", help="add an exact unusual path")
    listing.add_argument("--untracked", action="store_true", help="include untracked, non-ignored candidates")
    comparison = commands.add_parser("compare", help="reject commit differences outside the approved text set")
    comparison.add_argument("--root", default=".")
    comparison.add_argument("--base", required=True)
    comparison.add_argument("--candidate", required=True)
    comparison.add_argument("--allow", action="append", default=[], metavar="PATH", help="exact text path; repeat for each permitted change")
    args = parser.parse_args()
    try:
        root = repo_root(args.root)
        if args.command == "inventory": result, status = inventory(root, args.include, args.untracked)
        else: result, status = compare(root, args.base, args.candidate, args.allow)
        print(json.dumps(result, indent=2, ensure_ascii=True))
        return status
    except (OSError, ValueError, subprocess.TimeoutExpired) as error:
        print(json.dumps({"error": str(error)}), file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
