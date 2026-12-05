#!/usr/bin/env python3
"""Time representative CLI journeys against scratch fixtures and validate every run."""
from __future__ import annotations

import argparse
import hashlib
import importlib
import json
import os
import posixpath
import re
import resource
import shutil
import statistics
import subprocess
import sys
import tempfile
import time
from collections import Counter
from dataclasses import dataclass, field
from pathlib import Path, PurePosixPath
from typing import Any, Callable, Iterable, Mapping, Optional, Sequence

ROOT = Path(__file__).resolve().parents[2]
BIN = ROOT / "dotfiles/base/.local/bin"
WORK = ROOT / ".work/bench"
TICKETS = 200
UNPINNED = "name: added\non: push\njobs:\n  build:\n    runs-on: ubuntu-latest\n    steps:\n      - uses: actions/checkout@v4\n"
BROKEN_LINK = "missing-bench-target.md"
EDITED_DOC = "bench-notes.md"
MAXRSS_BYTES = 1 if sys.platform == "darwin" else 1024
EXECUTORS = ("python", "xsh")
LOCKED = {"fd": ("laputa-systems/fd", "", ("fd",)),
          "gluon": ("laputa-systems/gluon", "", ("gluon-build", "meson", "ninja")),
          "git": ("laputa-systems/git-build", "2.50.0", ("bin/git", "bin/git-shell", "bin/git-upload-archive",
                                                          "bin/git-upload-pack", "bin/git-receive-pack")),
          "cpython": ("laputa-systems/python-build", "3.15.1", ("bin/python3.15",))}
TOOLS = ("fd", "git", "gluon", "python3")
PAYLOAD = b"#!/bin/sh\nexit 0\n"
HOME_SENTINEL = ".bench-sentinel"
BIN_SENTINEL = ".local/bin/bench-sentinel"
SENTINEL_DATA = b"unrelated user data\n"
CACHE = ".local/share/buildlib/cache"
OWNED = ".local/state/sync/dl-owned"
STATE_FILES = (OWNED, OWNED + ".lock", OWNED + ".verified.json")
TOOL_LAYOUT = {"fd": ("fd", "", (("fd", "fd"),)),
               "git": ("git", "git", tuple((member.rsplit("/", 1)[-1], member) for member in LOCKED["git"][2])),
               "gluon": ("gluon", "gluon", tuple((member, member) for member in LOCKED["gluon"][2])),
               "python3": ("cpython", "", (("python3", "bin/python3.15"), ("python3.15", "bin/python3.15")))}
PLAN_STATE_DIRS = (".local/state/dl",)
CODE_DECLARED_LINKS = ((".claude/skills", ".agents/skills"),)
RETIRED_SERVER_ENTRIES = frozenset({"fs"})
BRIDGE_CLEANUP_TASKS = ("claude-mcp", "pi-mcp", "opencode-mcp")


class Invalid(Exception):
    pass


@dataclass(frozen=True)
class Run:
    argv: tuple[str, ...]
    cwd: Path
    env: dict[str, str]
    stdin: Optional[bytes] = None


@dataclass(frozen=True)
class Result:
    exit_code: int
    stdout: str
    stderr: str
    wall: float
    cpu: float
    maxrss: int


@dataclass(frozen=True)
class Workload:
    name: str
    journey: str
    prepare: Callable[[], Run]
    validate: Callable[[Result], None]


@dataclass
class Samples:
    wall: list[float] = field(default_factory=list)
    cpu: list[float] = field(default_factory=list)
    maxrss: list[int] = field(default_factory=list)


def measure(run: Run) -> Result:
    read_fd, write_fd = os.pipe()
    pid = os.fork()
    if pid == 0:
        os.close(read_fd)
        code = 0
        try:
            before = resource.getrusage(resource.RUSAGE_CHILDREN)
            start = time.perf_counter()
            proc = subprocess.run(list(run.argv), cwd=run.cwd, env=run.env, input=run.stdin,
                                  stdin=None if run.stdin is not None else subprocess.DEVNULL, capture_output=True)
            wall = time.perf_counter() - start
            after = resource.getrusage(resource.RUSAGE_CHILDREN)
            payload = {
                "exit_code": proc.returncode,
                "stdout": proc.stdout.decode(errors="replace"),
                "stderr": proc.stderr.decode(errors="replace"),
                "wall": wall,
                "cpu": (after.ru_utime - before.ru_utime) + (after.ru_stime - before.ru_stime),
                "maxrss": after.ru_maxrss * MAXRSS_BYTES,
            }
        except BaseException as error:
            payload = {"error": f"{type(error).__name__}: {error}"}
            code = 1
        with os.fdopen(write_fd, "w") as out:
            json.dump(payload, out)
        os._exit(code)
    os.close(write_fd)
    with os.fdopen(read_fd) as handle:
        data = json.loads(handle.read() or '{"error": "measurement process wrote nothing"}')
    os.waitpid(pid, 0)
    if "error" in data:
        raise Invalid(data["error"])
    return Result(**data)


def expect(condition: bool, message: str) -> None:
    if not condition:
        raise Invalid(message)


def expect_exit(result: Result, code: int) -> None:
    expect(result.exit_code == code, f"exit {result.exit_code}, expected {code}: {(result.stderr or result.stdout)[-400:].strip()}")


def last_json(text: str) -> dict[str, Any]:
    lines = [line for line in text.splitlines() if line.strip()]
    expect(bool(lines), "no output")
    try:
        return json.loads(lines[-1])
    except json.JSONDecodeError as error:
        raise Invalid(f"last output line is not JSON: {error}") from None


def parse_json(text: str):
    try:
        return json.loads(text)
    except json.JSONDecodeError as error:
        raise Invalid(f"output is not JSON: {error}") from None


@dataclass(frozen=True)
class Entry:
    kind: str
    text: str = ""
    data: Optional[bytes] = b""
    executable: bool = False


def sync_module(name: str):
    path = str(ROOT / "tools/sync")
    if path not in sys.path:
        sys.path.insert(0, path)
    return importlib.import_module(name)


def digest(key: str) -> str:
    return hashlib.sha256(key.encode()).hexdigest()


def observe(root: Path) -> dict[str, Entry]:
    seen: dict[str, Entry] = {}
    for base, dirs, files in os.walk(root):
        for name in (*dirs, *files):
            path = Path(base, name)
            rel = path.relative_to(root).as_posix()
            if path.is_symlink():
                seen[rel] = Entry("symlink", os.readlink(path), None)
            elif path.is_dir():
                seen[rel] = Entry("dir", "", None)
            elif path.is_file():
                seen[rel] = Entry("file", "", path.read_bytes(), bool(path.stat().st_mode & 0o111))
            else:
                seen[rel] = Entry("special", "", None)
    return seen


def identities(root: Path) -> dict[str, tuple[Any, ...]]:
    return {rel: (entry.kind, entry.text, entry.data, entry.executable, os.lstat(root / rel).st_ino, os.lstat(root / rel).st_mtime_ns)
            for rel, entry in observe(root).items()}


def parents(paths: Iterable[str]) -> set[str]:
    return {str(parent) for path in paths for parent in PurePosixPath(path).parents if str(parent) != "."}


def with_parents(files: dict[str, Entry]) -> dict[str, Entry]:
    return {**files, **{rel: Entry("dir", "", None) for rel in parents(files)}}


def tree_problems(expected: Mapping[str, Entry], observed: Mapping[str, Entry]) -> list[str]:
    problems = [f"missing {rel}" for rel in sorted(expected.keys() - observed.keys())]
    problems += [f"unexpected {rel} ({observed[rel].kind})" for rel in sorted(observed.keys() - expected.keys())]
    for rel in sorted(expected.keys() & observed.keys()):
        want, got = expected[rel], observed[rel]
        if want.kind != got.kind:
            problems.append(f"{rel} is a {got.kind}, expected a {want.kind}")
        elif want.kind == "symlink" and want.text != got.text:
            problems.append(f"{rel} points to {got.text}, expected {want.text}")
        elif want.kind == "file" and want.data is not None and (want.data != got.data or want.executable != got.executable):
            problems.append(f"{rel} has unexpected bytes or mode")
    return problems


def ownership_problems(home: Path, records: Mapping[str, str]) -> list[str]:
    owned, manifest = home / OWNED, home / (OWNED + ".verified.json")
    problems: list[str] = []
    if not owned.is_file() or not manifest.is_file():
        return [f"ownership state missing under {home / OWNED}"]
    lines = [tuple(line.split("\t", 1)) for line in owned.read_text(encoding="utf-8").splitlines() if line]
    wanted = sorted((kind, str(home / rel)) for rel, kind in records.items())
    if sorted(lines) != wanted:
        have, need = set(lines), set(wanted)
        problems += [f"ownership record missing: {kind} {path}" for kind, path in sorted(need - have)]
        problems += [f"ownership record unexpected: {kind} {path}" for kind, path in sorted(have - need)]
        if len(lines) != len(have):
            problems.append("ownership records repeat")
    try:
        value = json.loads(manifest.read_text(encoding="utf-8"))
        entries = value["entries"]
        assert value.get("schema") == 1 and isinstance(entries, dict)
    except (ValueError, KeyError, AssertionError):
        return problems + ["ownership manifest is not a schema 1 object"]
    fingerprint = sync_module("ownership").fingerprint
    proven = {str(home / rel): kind for rel, kind in records.items() if kind in ("F", "D")}
    problems += [f"verified manifest missing {path}" for path in sorted(proven.keys() - entries.keys())]
    problems += [f"verified manifest unexpected {path}" for path in sorted(entries.keys() - proven.keys())]
    for path in sorted(proven.keys() & entries.keys()):
        if entries[path] != {"kind": proven[path], "fingerprint": fingerprint(Path(path), proven[path])}:
            problems.append(f"verified manifest entry for {path} does not match the live object")
    return problems


def reject(problems: Sequence[str], what: str) -> None:
    expect(not problems, f"{what}: {len(problems)} problems, first: " + "; ".join(problems[:5]))


def check_home(home: Path, files: dict[str, Entry], records: Mapping[str, str], what: str, empty_ok: Sequence[str] = ()) -> None:
    seen = observe(home)
    for rel in empty_ok:
        if seen.get(rel) == Entry("dir", "", None) and not any(other.startswith(rel + "/") for other in seen):
            del seen[rel]
    reject(tree_problems(with_parents(files), seen) + ownership_problems(home, records), what)


def state_entries() -> dict[str, Entry]:
    return {rel: Entry("file", "", None) for rel in STATE_FILES}


def links_layout(texts: Mapping[str, str], sentinels: Mapping[str, bytes]) -> tuple[dict[str, Entry], dict[str, str]]:
    files = {rel: Entry("symlink", text, None) for rel, text in texts.items()}
    files.update({rel: Entry("file", "", data) for rel, data in sentinels.items()})
    files.update(state_entries())
    created = parents(texts) - parents((*STATE_FILES, *sentinels))
    return files, {**{rel: "F" for rel in texts}, **{rel: "E" for rel in created}}


def check_links_home(home: Path, texts: Mapping[str, str], sentinels: Mapping[str, bytes], empty_ok: Sequence[str] = ()) -> None:
    files, records = links_layout(texts, sentinels)
    check_home(Path(os.path.realpath(home)), files, records, "linked home", empty_ok)


def tools_layout(home: Path, sentinels: Mapping[str, bytes]) -> tuple[dict[str, Entry], dict[str, str]]:
    files = {rel: Entry("file", "", data) for rel, data in sentinels.items()}
    files.update(state_entries())
    records: dict[str, str] = {}
    for key, (_, _, members) in LOCKED.items():
        for member in members:
            files[f"{CACHE}/{key}/{digest(key)}/{member}"] = Entry("file", "", PAYLOAD, True)
    files[f"{CACHE}/cpython/{digest('cpython')}/bin/python3"] = Entry("symlink", "python3.15", None)
    for tool in TOOLS:
        key, shared, launchers = TOOL_LAYOUT[tool]
        payload = f"{CACHE}/{key}/{digest(key)}"
        records[payload] = "D"
        records[f".local/state/dl/{tool}"] = "F"
        files[f".local/state/dl/{tool}"] = Entry("file", "", (digest(key) + "\n").encode())
        if shared:
            current = f".local/share/{shared}/current"
            files[current] = Entry("symlink", str(home / payload), None)
            records[current] = "F"
            records[f".local/share/{shared}"] = "E"
        for name, member in launchers:
            base = current if shared else payload
            files[f".local/bin/{name}"] = Entry("symlink", str(home / base / member), None)
            records[f".local/bin/{name}"] = "F"
    return files, records


def check_tools_home(home: Path, sentinels: Mapping[str, bytes]) -> None:
    real = Path(os.path.realpath(home))
    files, records = tools_layout(real, sentinels)
    check_home(real, files, records, "tools home")


def check_unchanged(before: Mapping[str, tuple[Any, ...]], after: Mapping[str, tuple[Any, ...]]) -> None:
    changed = [f"missing {rel}" for rel in sorted(before.keys() - after.keys())]
    changed += [f"unexpected {rel}" for rel in sorted(after.keys() - before.keys())]
    changed += [f"changed {rel}" for rel in sorted(before.keys() & after.keys()) if before[rel] != after[rel]]
    reject(changed, "converged home was modified")


@dataclass(frozen=True)
class LinkDecl:
    source: Path
    directory: bool
    text: Optional[str] = None


def link_manifest(root: Path, platform: str, enabled: Callable[[PurePosixPath], bool]) -> dict[str, LinkDecl]:
    specs: dict[str, LinkDecl] = {}

    def add(rel: str, decl: LinkDecl) -> None:
        expect(rel not in specs, f"link {rel} is declared twice")
        specs[rel] = decl

    for layer in (root / "dotfiles/base", root / "dotfiles" / platform):
        if not layer.is_dir():
            continue
        base = layer.resolve(strict=True)
        listing = subprocess.run(["git", "-C", str(layer), "-c", "core.quotePath=false", "ls-files", "-z", "--cached", "--others",
                                  "--exclude-standard", "--", "."], check=True, capture_output=True).stdout
        names = sorted(os.fsdecode(raw) for raw in listing.split(b"\0") if raw)
        tops: list[str] = []
        for marker in sorted({posixpath.dirname(name) for name in names if posixpath.basename(name) == ".sym-dir"}, key=lambda p: (p.count("/"), p)):
            if not any(marker == top or marker.startswith(top + "/") for top in tops):
                tops.append(marker)
        for top in tops:
            add(top, LinkDecl(base / top, True))
        for name in names:
            inside = any(name == top or name.startswith(top + "/") for top in tops)
            if posixpath.basename(name) != ".sym-dir" and not inside and ((layer / name).is_file() or (layer / name).is_symlink()):
                add(name, LinkDecl(base / name, False))
    for rel, target in CODE_DECLARED_LINKS:
        if target in specs:
            add(rel, LinkDecl(specs[target].source, False, posixpath.relpath(target, posixpath.dirname(rel))))
    return {rel: decl for rel, decl in specs.items() if enabled(PurePosixPath(rel))}


def link_texts(specs: Mapping[str, LinkDecl], home: Path) -> dict[str, str]:
    real = os.path.realpath(home)
    texts: dict[str, str] = {}
    for rel, decl in specs.items():
        parent = os.path.join(real, posixpath.dirname(rel))
        if decl.text is not None:
            texts[rel] = decl.text
        elif not decl.directory and decl.source.is_symlink():
            raw = os.readlink(decl.source)
            texts[rel] = raw if not os.path.isabs(raw) else os.path.relpath(raw, parent)
        else:
            texts[rel] = os.path.relpath(decl.source, parent)
    return texts


def plan_expectation(declared: Iterable[str], platform: str, alpine: bool, bridge: bool,
                     tool_enabled: Callable[[str], bool] = lambda tool: True) -> dict[str, frozenset[str]]:
    wanted = {"links": frozenset({"current"})}
    if platform == "linux" and alpine:
        wanted["host:alpine"] = frozenset({"apply", "check"})
    if platform == "darwin":
        wanted["host:mac-packages"] = frozenset({"apply", "check"})
        wanted["kache"] = frozenset({"apply", "check", "current"})
    for tool in set(declared) - RETIRED_SERVER_ENTRIES - ({"zzz"} if platform != "linux" else set()):
        if tool_enabled(tool):
            wanted[f"tool:{tool}"] = frozenset({"apply"})
    if not bridge:
        wanted.update({name: frozenset({"current"}) for name in BRIDGE_CLEANUP_TASKS})
    return wanted


def check_plan(report: Mapping[str, Any], wanted: Mapping[str, frozenset[str]]) -> None:
    tasks = report.get("tasks")
    expect(isinstance(tasks, list) and all(isinstance(task, dict) for task in tasks), "plan report has no task list")
    seen = Counter(task.get("name") for task in tasks)
    problems = [f"task {name} appears {count} times" for name, count in sorted(seen.items(), key=str) if count != 1]
    problems += [f"task {name} is missing" for name in sorted(wanted.keys() - seen.keys())]
    problems += [f"task {name} is unexpected" for name in sorted(seen.keys() - wanted.keys(), key=str)]
    for task in tasks:
        if task.get("name") in wanted and task.get("state") not in wanted[task["name"]]:
            problems.append(f"task {task['name']} is {task.get('state')}, expected {'/'.join(sorted(wanted[task['name']]))}")
        if task.get("name") == "links" and task.get("detail") != "links match":
            problems.append(f"links detail is {task.get('detail')}")
    counts = report.get("counts", {})
    tally = Counter(task.get("state") for task in tasks)
    if {key: value for key, value in counts.items() if value} != dict(tally) or counts.get("conflict") != 0:
        problems.append(f"plan counts {counts} do not match its tasks {dict(tally)}")
    reject(problems, "sync plan")


def git(cwd: Path, *args: str) -> None:
    subprocess.run(["git", "-c", "core.fsmonitor=false", *args], cwd=cwd, check=True, capture_output=True)


def tracked(root: Path) -> list[str]:
    out = subprocess.run(["git", "-c", "core.fsmonitor=false", "ls-files", "-z"], cwd=root, check=True, capture_output=True).stdout
    return [os.fsdecode(path) for path in out.split(b"\0") if path]


def copy_tracked(src: Path, dst: Path) -> None:
    for rel in tracked(src):
        source, target = src / rel, dst / rel
        target.parent.mkdir(parents=True, exist_ok=True)
        if source.is_symlink():
            os.symlink(os.readlink(source), target)
        elif source.is_file():
            shutil.copy2(source, target)


def home_env(home: Path) -> dict[str, str]:
    return dict(os.environ, HOME=str(home), TARGET=str(home), NO_COLOR="1",
                XDG_CONFIG_HOME=str(home / ".config"), XDG_CACHE_HOME=str(home / ".cache"),
                XDG_DATA_HOME=str(home / ".local/share"), XDG_STATE_HOME=str(home / ".local/state"))


def backlog(source: str, count: int, prefix: str = "BEN") -> str:
    bodies = [block.split("\n", 1)[1] for block in re.split(r"(?m)^### ", source)[1:] if "\n" in block]
    titles = re.findall(r"(?m)^### [A-Z]+-\d+ · P\d · (.+)$", source)
    if not bodies or len(bodies) != len(titles):
        raise Invalid("TODO.md has no parseable tickets to seed the backlog fixture")
    tickets = []
    for number in range(1, count + 1):
        priority = f"P{number % 4 + 1}"
        index = (number - 1) % len(bodies)
        tickets.append((priority, number, f"### {prefix}-{number} · {priority} · {titles[index]}\n{bodies[index].rstrip()}\n"))
    tickets.sort()
    return f"Prefix: {prefix}\nNext: {count + 1}\n\n" + "\n".join(text for _, _, text in tickets)


TRIPLES = {("Darwin", "arm64"): "aarch64-apple-darwin", ("Linux", "x86_64"): "x86_64-unknown-linux-musl",
           ("Linux", "aarch64"): "aarch64-unknown-linux-musl"}


def triple() -> str:
    host = (os.uname().sysname, os.uname().machine)
    if host not in TRIPLES:
        raise Invalid(f"executor rows support {', '.join(sorted(TRIPLES.values()))}, not {host[0]} {host[1]}")
    return TRIPLES[host]


class Fixture:
    def __init__(self, scratch: Path, xsh: tuple[Path, Path] | None = None, prepared: str = "miss") -> None:
        self.scratch = scratch
        self.xsh = xsh
        self.prepared = prepared
        self.misses = 0
        self.rounds = 0
        self.built: dict[str, Path] = {}
        self.manifest: dict[str, LinkDecl] | None = None
        self.wanted: dict[str, frozenset[str]] | None = None
        self.backlog_text = ""
        self.default_tools: list[str] = []

    def env(self, home: Path) -> dict[str, str]:
        def build(cache: Path) -> None:
            source = Path(os.environ.get("XDG_CACHE_HOME") or Path.home() / ".cache") / "laputa-buildlib"
            if not source.is_dir():
                return
            staged = cache.with_name(cache.name + ".staged")
            if subprocess.run(["cp", "-cR", str(source), str(staged)], capture_output=True).returncode != 0:
                shutil.rmtree(staged, ignore_errors=True)
                shutil.copytree(source, staged, symlinks=True)
            cache.rmdir()
            staged.rename(cache)
        return dict(home_env(home), BUILDLIB_CACHE=str(self.once("bootstrap-cache", build)))

    def offline(self) -> Path:
        def build(path: Path) -> None:
            (path / "urls.json").write_text("{}", encoding="utf-8")
            entries = {}
            for tool, (repository, version, _) in LOCKED.items():
                name = f"{tool}-{version}-{triple()}.tar.xz" if version else f"{tool}-{triple()}.tar.xz"
                entries[tool] = {"repository": repository, "tag": "release-bench", "product": tool, "version": version,
                                 "assets": {triple(): {"name": name, "size": 1, "sha256": hashlib.sha256(tool.encode()).hexdigest()}}}
            (path / "tools.lock.json").write_text(json.dumps({"schema": 1, "tools": entries}), encoding="utf-8")
        return self.once("offline", build)

    def sync_env(self, home: Path, executor: str) -> dict[str, str]:
        offline = self.offline()
        env = dict(self.env(home), DL_PROFILE="server", HOMEBREW_NO_AUTO_UPDATE="1",
                   SYNC_XSH_OFFLINE_URLS=str(offline / "urls.json"), USR_BUILDLIB_LOCK=str(offline / "tools.lock.json"),
                   PYTHONPATH=str(ROOT / "tools/sync/offline"))
        for name in ("SYNC_XSH_LOCK", "SYNC_XSH_BUILDLIB", "SYNC_XSH_ASSET", "SYNC_FD_XSH", "SYNC_FD_XSH_ENTRY"):
            env.pop(name, None)
        if executor == "xsh":
            if self.xsh is None:
                raise Invalid("the xsh executor needs --xsh and --xsh-buildlib")
            env.update(SYNC_FD_XSH=str(self.xsh[0]), SYNC_FD_XSH_ENTRY=str(self.xsh[1] / "install.xsh"),
                       XSH_PREPARED_CACHE=self.prepared_cache())
        return env

    def prepared_cache(self) -> str:
        if self.prepared == "off":
            return "off"
        if self.prepared == "hit":
            shared = self.scratch / "xsh-prepared"
            shared.mkdir(mode=0o700, exist_ok=True)
            return str(shared)
        self.misses += 1
        empty = self.scratch / f"xsh-prepared-{self.misses}"
        empty.mkdir(mode=0o700)
        return str(empty)

    def seeded_home(self, name: str, installed: Sequence[str]) -> Path:
        home = self.fresh(name)
        cache = home / ".local/share/buildlib/cache"
        for tool, (_, _, members) in LOCKED.items():
            payload = cache / tool / hashlib.sha256(tool.encode()).hexdigest()
            for member in members:
                program = payload / member
                program.parent.mkdir(parents=True, exist_ok=True)
                program.write_bytes(PAYLOAD)
                program.chmod(0o755)
        (cache / "cpython" / hashlib.sha256(b"cpython").hexdigest() / "bin/python3").symlink_to("python3.15")
        (home / BIN_SENTINEL).parent.mkdir(parents=True, exist_ok=True)
        (home / BIN_SENTINEL).write_bytes(SENTINEL_DATA)
        if installed:
            expect_exit(measure(Run(("/bin/sh", "sync", "tools", *installed, "--json"), ROOT, self.sync_env(home, "python"))), 0)
        return home

    def tool_list(self) -> list[str]:
        if not self.default_tools:
            empty = self.fresh("list-reference")
            result = measure(Run(("/bin/sh", "sync", "list"), ROOT, self.sync_env(empty, "python")))
            expect_exit(result, 0)
            self.default_tools = result.stdout.split()
            expect(bool(self.default_tools), "sync list printed no tools")
        return self.default_tools

    def fresh(self, name: str) -> Path:
        self.rounds += 1
        path = self.scratch / f"{name}-{self.rounds}"
        path.mkdir(parents=True)
        return path

    def clean_home(self, name: str) -> Path:
        home = self.fresh(name)
        (home / HOME_SENTINEL).write_bytes(SENTINEL_DATA)
        return home

    def link_texts(self, home: Path) -> dict[str, str]:
        if self.manifest is None:
            switches = sync_module("harnesses").read_switches(ROOT)
            context_enabled = sync_module("harnesses").context_enabled
            self.manifest = link_manifest(ROOT, os.uname().sysname.lower(), lambda rel: context_enabled(rel, switches))
        return link_texts(self.manifest, home)

    def check_links(self, home: Path, empty_ok: Sequence[str] = ()) -> None:
        check_links_home(home, self.link_texts(home), {HOME_SENTINEL: SENTINEL_DATA}, empty_ok)

    def plan_wanted(self) -> dict[str, frozenset[str]]:
        if self.wanted is None:
            harnesses = sync_module("harnesses")
            switches = harnesses.read_switches(ROOT)
            release = Path("/etc/os-release")
            alpine = release.is_file() and any(line.strip() == "ID=alpine" for line in release.read_text().splitlines())
            declared = (ROOT / "host/alpine/tools-server.txt").read_text(encoding="utf-8").split()
            wanted = plan_expectation(declared, os.uname().sysname.lower(), alpine, harnesses.bridge_enabled(switches),
                                      lambda tool: harnesses.install_enabled(tool, switches))
            listed = {name[5:] for name in wanted if name.startswith("tool:")}
            expect(listed == set(self.tool_list()), f"expected server tools {sorted(listed)} differ from sync list {self.tool_list()}")
            self.wanted = wanted
        return self.wanted

    def once(self, name: str, build: Callable[[Path], None]) -> Path:
        if name not in self.built:
            path = self.scratch / name
            path.mkdir()
            build(path)
            self.built[name] = path
        return self.built[name]

    def linked_home(self) -> Path:
        def build(home: Path) -> None:
            empty = self.scratch / "plan-empty-home"
            empty.mkdir()
            plan = measure(Run(("/bin/sh", "sync", "plan", "--json"), ROOT, self.env(empty)))
            expect_exit(plan, 0)
            report = last_json(plan.stdout)
            expect(report.get("counts", {}).get("conflict") == 0, "sync plan of an empty home reports conflicts")
            links = next((t for t in report.get("tasks", []) if t["name"] == "links"), {})
            expect(links.get("state") == "apply", "sync plan of an empty home has no links to apply")
            planned = {os.path.relpath(part[6:].partition(" -> ")[0], os.path.realpath(empty)) for part in links["detail"].split("; ") if part.startswith("LINK: ")}
            declared = set(self.link_texts(empty))
            expect(planned == declared, f"sync plan lists links {sorted(planned ^ declared)[:5]} that the link manifest does not, or the reverse")
            (home / HOME_SENTINEL).write_bytes(SENTINEL_DATA)
            expect_exit(measure(Run(("/bin/sh", "sync", "links", "--json"), ROOT, self.env(home))), 0)
            self.check_links(home)
        return self.once("linked-home", build)

    def workflows(self) -> list[str]:
        def build(path: Path) -> None:
            for rel in tracked(ROOT):
                if rel.startswith(".github/workflows/") and rel.endswith(".yml"):
                    shutil.copy2(ROOT / rel, path / Path(rel).name)
            (path / "added.yml").write_text(UNPINNED, encoding="utf-8")
        return sorted(str(p) for p in self.once("workflows", build).glob("*.yml"))

    def docs(self) -> Path:
        def build(path: Path) -> None:
            copy_tracked(ROOT, path)
            (path / EDITED_DOC).write_text(f"# Notes\n\nSee [the missing page]({BROKEN_LINK}) and [the guide](README.md).\n", encoding="utf-8")
            git(path, "init", "-q")
            git(path, "add", "-A")
        return self.once("docs-tree", build)

    def backlog(self) -> Path:
        def build(path: Path) -> None:
            self.backlog_text = backlog((ROOT / "TODO.md").read_text(encoding="utf-8"), TICKETS)
            (path / "TODO.md").write_text(self.backlog_text, encoding="utf-8")
            git(path, "init", "-q")
            check = measure(Run(("python3", "-I", str(BIN / "todo"), "check", "--json"), path, dict(os.environ)))
            expect_exit(check, 0)
            expect(parse_json(check.stdout).get("ok") is True, f"generated backlog fails todo check: {check.stdout[:400]}")
        return self.once("backlog", build)

    def links_home(self) -> Run:
        self.linked_home()
        return Run(("/bin/sh", "sync", "links", "--json"), ROOT, self.env(self.clean_home("links-home")))

    def todo_copy(self) -> Run:
        self.backlog()
        path = self.fresh("backlog-edit")
        (path / "TODO.md").write_text(self.backlog_text, encoding="utf-8")
        git(path, "init", "-q")
        ticket = {"priority": "P2", "title": "benchmark added ticket", "area": "Bench", "where": "tools/bench/bench.py",
                  "problem": "A representative ticket body.", "recommendation": "Keep it.", "fix_with": "none", "effort": "S"}
        return Run(("python3", "-I", str(BIN / "todo"), "add", "--json", "-"), path, dict(os.environ), json.dumps(ticket).encode())


def executor_workloads(f: Fixture, executor: str) -> tuple[Workload, ...]:
    def tasks(r: Result) -> dict[str, str]:
        expect_exit(r, 0)
        return {task["name"]: task["state"] for task in last_json(r.stdout).get("tasks", [])}

    def list_valid(r: Result) -> None:
        expect_exit(r, 0)
        expect(r.stdout.split() == f.tool_list(), f"sync list differs from the Python list: {r.stdout[:200]}")

    def fresh_valid(r: Result) -> None:
        expect(tasks(r) == {"links": "applied"}, f"sync links on an empty home: {r.stdout[-300:]}")
        f.check_links(f.scratch / f"links-fresh-{f.rounds}")

    def converged_valid(r: Result) -> None:
        expect(tasks(r) == {"links": "current"}, f"sync links on a linked home: {r.stdout[-300:]}")
        home = f.linked_home()
        f.check_links(home, PLAN_STATE_DIRS)
        check_unchanged(before, identities(home))

    def tools_valid(name: str) -> Callable[[Result], None]:
        def check(r: Result) -> None:
            expect(tasks(r) == {f"tool:{tool}": "applied" for tool in TOOLS}, f"sync tools: {r.stdout[-300:]}")
            check_tools_home(f.scratch / f"{name}-{f.rounds}", {BIN_SENTINEL: SENTINEL_DATA})
        return check

    def plan_valid(r: Result) -> None:
        expect_exit(r, 0)
        check_plan(last_json(r.stdout), f.plan_wanted())

    before: dict[str, tuple[Any, ...]] = {}

    def fresh() -> Run:
        f.linked_home()
        return Run(("/bin/sh", "sync", "links", "--json"), ROOT, f.sync_env(f.clean_home("links-fresh"), executor))

    def converged() -> Run:
        before.clear()
        before.update(identities(f.linked_home()))
        return Run(("/bin/sh", "sync", "links", "--json"), ROOT, f.sync_env(f.linked_home(), executor))

    def mixed() -> Run:
        return Run(("/bin/sh", "sync", "tools", *TOOLS, "--json"), ROOT, f.sync_env(f.seeded_home("tools-mixed", TOOLS[:2]), executor))

    def run(*args: str) -> Callable[[], Run]:
        return lambda: Run(("/bin/sh", "sync", *args), ROOT, f.sync_env(f.linked_home(), executor))

    return (
        Workload(f"sync-list.{executor}", "list the server profile's default tools", run("list"), list_valid),
        Workload(f"sync-links-fresh.{executor}", "apply layer links into an empty scratch home", fresh, fresh_valid),
        Workload(f"sync-links-converged.{executor}", "reconcile links on an already linked home", converged, converged_valid),
        Workload(f"sync-tools-warm.{executor}", "install four locked tools from a warm buildlib cache",
                 lambda: Run(("/bin/sh", "sync", "tools", *TOOLS, "--json"), ROOT, f.sync_env(f.seeded_home("tools-warm", ()), executor)),
                 tools_valid("tools-warm")),
        Workload(f"sync-tools-mixed.{executor}", "reconcile four locked tools, two current and two missing", mixed, tools_valid("tools-mixed")),
        Workload(f"sync-plan.{executor}", "preview the server profile on a linked home", run("plan", "--json"), plan_valid),
    )


def workloads(f: Fixture) -> tuple[Workload, ...]:
    def links_valid(r: Result) -> None:
        expect_exit(r, 0)
        report = last_json(r.stdout)
        expect(report.get("counts", {}).get("failed") == 0, f"sync links reports failures: {report.get('counts')}")
        expect(report["tasks"][0]["state"] == "applied", f"links task is {report['tasks'][0]['state']}, expected applied")
        f.check_links(f.scratch / f"links-home-{f.rounds}")

    def plan_valid(r: Result) -> None:
        expect_exit(r, 0)
        report = last_json(r.stdout)
        expect(report.get("counts", {}).get("conflict") == 0, f"sync plan reports conflicts: {report.get('counts')}")
        links = next((t for t in report.get("tasks", []) if t["name"] == "links"), {})
        expect(links.get("state") == "current", f"links task is {links.get('state')}, expected current")

    def pins_valid(r: Result) -> None:
        expect_exit(r, 0)
        expect(r.stdout.strip() == "", f"pinact --check printed findings: {r.stdout[:400]}")

    def lint_valid(r: Result) -> None:
        expect_exit(r, 1)
        findings = parse_json(r.stdout)
        unpinned = [x for x in findings if x.get("id") == "unpinned-uses"]
        expect(len(unpinned) == 1 and unpinned[0].get("filepath", "").endswith("added.yml") and unpinned[0].get("line") == 7,
               f"expected one unpinned-uses finding at added.yml:7, got {unpinned}")

    def docs_valid(r: Result) -> None:
        expect_exit(r, 1)
        findings = [parse_json(line) for line in r.stdout.splitlines() if line.strip()]
        errors = [x for x in findings if x.get("severity") == "error"]
        expect(any(x.get("code") == "L001" and x.get("file") == EDITED_DOC and x.get("target") == BROKEN_LINK for x in errors),
               f"expected L001 for {BROKEN_LINK} in {EDITED_DOC}, got {errors[:3]}")
        expect(re.search(r"files checked: [1-9]", r.stderr) is not None, f"mdtool checked no files: {r.stderr[-200:]}")

    def list_valid(r: Result) -> None:
        expect_exit(r, 0)
        data = parse_json(r.stdout)
        expect(len(data.get("tickets", [])) == TICKETS and data.get("next") == TICKETS + 1,
               f"todo list returned {len(data.get('tickets', []))} tickets and Next {data.get('next')}")

    def check_valid(r: Result) -> None:
        expect_exit(r, 0)
        data = parse_json(r.stdout)
        expect(data.get("ok") is True and data.get("errors") == [], f"todo check: {r.stdout[:400]}")

    def add_valid(r: Result) -> None:
        expect_exit(r, 0)
        expected = f"BEN-{TICKETS + 1}"
        expect(parse_json(r.stdout).get("id") == expected, f"todo add returned {r.stdout[:200]}, expected {expected}")
        text = (f.scratch / f"backlog-edit-{f.rounds}/TODO.md").read_text(encoding="utf-8")
        expect(f"Next: {TICKETS + 2}\n" in text and f"### {expected} · P2 ·" in text, "todo add did not write the ticket and advance Next")

    env = dict(os.environ, NO_COLOR="1")
    pinact, mdtool, todo = str(BIN / "pinact"), str(BIN / "mdtool"), str(BIN / "todo")
    return (
        Workload("sync-links", "apply layer links into an empty scratch home",
                 f.links_home, links_valid),
        Workload("sync-plan", "preview reconciliation of a linked scratch home",
                 lambda: Run(("/bin/sh", "sync", "plan", "--json"), ROOT, f.env(f.linked_home())), plan_valid),
        Workload("pinact-check", "offline pin check of the repository workflows",
                 lambda: Run(("python3", "-I", pinact, "--check"), ROOT, env), pins_valid),
        Workload("pinact-lint", "lint the repository workflows plus one added unpinned workflow",
                 lambda: Run(("python3", "-I", pinact, "lint", "--format", "json", *f.workflows()), f.scratch, env), lint_valid),
        Workload("mdtool-check", "audit a copy of the tracked tree after a doc edit adds a broken link",
                 lambda: Run(("python3", "-I", mdtool, "check", "--json", "--root", str(f.docs())), f.docs(), env), docs_valid),
        Workload("todo-list", f"list a {TICKETS}-ticket backlog as JSON",
                 lambda: Run(("python3", "-I", todo, "list", "--json"), f.backlog(), env), list_valid),
        Workload("todo-check", f"validate a {TICKETS}-ticket backlog",
                 lambda: Run(("python3", "-I", todo, "check", "--json"), f.backlog(), env), check_valid),
        Workload("todo-add", f"file one ticket into a {TICKETS}-ticket backlog",
                 f.todo_copy, add_valid),
    ) + tuple(row for executor in (EXECUTORS if f.xsh is not None else ()) for row in executor_workloads(f, executor))


def bench(selected: Sequence[Workload], rounds: int, warm: Sequence[Workload] = ()) -> dict[str, Samples]:
    for workload in warm:
        result = measure(workload.prepare())
        try:
            workload.validate(result)
        except Invalid as error:
            raise Invalid(f"{workload.name} warm-up: {error}") from None
    samples = {w.name: Samples() for w in selected}
    for index in range(rounds):
        shift = index % len(selected)
        for workload in (*selected[shift:], *selected[:shift]):
            result = measure(workload.prepare())
            try:
                workload.validate(result)
            except Invalid as error:
                raise Invalid(f"{workload.name} round {index + 1}: {error}") from None
            entry = samples[workload.name]
            entry.wall.append(result.wall)
            entry.cpu.append(result.cpu)
            entry.maxrss.append(result.maxrss)
    return samples


def summary(name: str, journey: str, s: Samples) -> dict[str, object]:
    return {"name": name, "journey": journey, "rounds": len(s.wall),
            "wall_median_ms": round(statistics.median(s.wall) * 1000, 1),
            "wall_min_ms": round(min(s.wall) * 1000, 1), "wall_max_ms": round(max(s.wall) * 1000, 1),
            "cpu_median_ms": round(statistics.median(s.cpu) * 1000, 1),
            "maxrss_mib": round(max(s.maxrss) / 1048576, 1)}


def pairs(samples: dict[str, Samples]) -> list[dict[str, object]]:
    found: list[dict[str, object]] = []
    for name, python in samples.items():
        if not name.endswith(".python") or name[:-7] + ".xsh" not in samples:
            continue
        xsh = samples[name[:-7] + ".xsh"]
        cpu = [x / p for x, p in zip(xsh.cpu, python.cpu, strict=True)]
        wall = [x / p for x, p in zip(xsh.wall, python.wall, strict=True)]
        found.append({"name": name[:-7], "rounds": len(cpu), "cpu_ratio_median": round(statistics.median(cpu), 3),
                      "cpu_ratio_min": round(min(cpu), 3), "cpu_ratio_max": round(max(cpu), 3),
                      "wall_ratio_median": round(statistics.median(wall), 3)})
    return found


def render(rows: list[dict[str, object]]) -> str:
    head = f"{'workload':<30} {'rounds':>6} {'wall p50':>10} {'wall range':>19} {'cpu p50':>10} {'max rss':>9}"
    lines = [head]
    for r in rows:
        spread = f"{r['wall_min_ms']}-{r['wall_max_ms']} ms"
        lines.append(f"{r['name']:<30} {r['rounds']:>6} {str(r['wall_median_ms']) + ' ms':>10} {spread:>19} "
                     f"{str(r['cpu_median_ms']) + ' ms':>10} {str(r['maxrss_mib']) + ' MiB':>9}")
    return "\n".join(lines)


def main(argv: Optional[Sequence[str]] = None) -> int:
    parser = argparse.ArgumentParser(prog="bench.py", description="Time representative sync, pinact, mdtool and todo journeys on scratch fixtures under --work (default .work/bench); every run's output is validated.")
    parser.add_argument("--rounds", type=int, default=5, help="interleaved rounds per workload (default: 5)")
    parser.add_argument("--only", default="", help="comma-separated workload names to run")
    parser.add_argument("--json", action="store_true", help="print one JSON object instead of a table")
    parser.add_argument("--keep", action="store_true", help="keep the scratch fixture directory")
    parser.add_argument("--work", type=Path, default=WORK, help="directory that holds the scratch fixture (default: .work/bench)")
    parser.add_argument("--list", action="store_true", help="list workload names and journeys")
    parser.add_argument("--experiment", action="store_true", help="emit one evaluation sample for the experiment runner")
    parser.add_argument("--xsh", type=Path, help="absolute xsh binary; adds paired Python and XSH sync executor rows")
    parser.add_argument("--xsh-buildlib", type=Path, help="absolute buildlib xsh module directory for --xsh")
    parser.add_argument("--xsh-prepared", choices=("off", "miss", "hit"), default="miss",
                        help="XSH prepared-program cache state for the xsh rows: off (prepare from source, store nothing), "
                             "miss (an empty cache each run, default) or hit (one shared cache, warmed before the rounds)")
    args = parser.parse_args(argv)
    if (args.xsh is None) != (args.xsh_buildlib is None):
        parser.error("--xsh and --xsh-buildlib go together")
    if args.xsh is not None and not (args.xsh.is_absolute() and args.xsh_buildlib.is_absolute()
                                     and os.access(args.xsh, os.X_OK) and (args.xsh_buildlib / "install.xsh").is_file()):
        parser.error("--xsh must be an absolute executable and --xsh-buildlib an absolute directory holding install.xsh")
    if args.rounds < 1:
        parser.error("--rounds must be at least 1")
    if args.experiment:
        args.rounds = 1
    work = args.work.resolve()
    work.mkdir(parents=True, exist_ok=True)
    scratch = Path(tempfile.mkdtemp(prefix="run-", dir=work))
    fixture = Fixture(scratch, (args.xsh, args.xsh_buildlib) if args.xsh is not None else None, args.xsh_prepared)
    try:
        available = workloads(fixture)
        if args.list:
            for w in available:
                print(f"{w.name:<14} {w.journey}")
            return 0
        names = [n for n in args.only.split(",") if n]
        unknown = sorted(set(names) - {w.name for w in available})
        if unknown:
            parser.error(f"unknown workload: {', '.join(unknown)}")
        selected = tuple(w for w in available if not names or w.name in names)
        if args.experiment and len(selected) != 1:
            parser.error("--experiment requires exactly one workload")
        try:
            warm = [w for w in selected if w.name.endswith(".xsh")] if args.xsh_prepared == "hit" else []
            samples = bench(selected, args.rounds, warm)
        except Invalid as error:
            print(f"bench: invalid run: {error}", file=sys.stderr)
            return 1
        if args.experiment:
            workload = selected[0]
            sample = samples[workload.name]
            print(json.dumps({"metrics": {"wall_ms": round(sample.wall[0] * 1000, 3),
                                          "cpu_ms": round(sample.cpu[0] * 1000, 3),
                                          "maxrss_mib": round(sample.maxrss[0] / 1048576, 1)},
                              "cases": [workload.name],
                              "outputs": {"host": os.uname().nodename, "cpus": os.cpu_count()}}))
            return 0
        rows = [summary(w.name, w.journey, samples[w.name]) for w in selected]
        ratios = pairs(samples)
        if args.json:
            print(json.dumps({"schema": 1, "host": os.uname().nodename, "cpus": os.cpu_count(), "load": os.getloadavg(),
                              "xsh_prepared": args.xsh_prepared if args.xsh is not None else None,
                              "workloads": rows, "pairs": ratios}, indent=2))
        else:
            print(render(rows))
            for pair in ratios:
                print(f"{pair['name']}: xsh/python per-round cpu ratio median {pair['cpu_ratio_median']} "
                      f"(range {pair['cpu_ratio_min']}-{pair['cpu_ratio_max']}), wall {pair['wall_ratio_median']}")
            if args.xsh is not None:
                print(f"xsh prepared-program cache: {args.xsh_prepared}")
            print(f"load average at end: {' '.join(f'{x:.1f}' for x in os.getloadavg())}; {os.cpu_count()} CPUs")
        return 0
    finally:
        if args.keep:
            print(f"fixture kept: {scratch}", file=sys.stderr)
        else:
            shutil.rmtree(scratch, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
