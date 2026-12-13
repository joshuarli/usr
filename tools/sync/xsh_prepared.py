"""The XSH runtime, the hermetic child environment and the recorded fixtures every XSH sync test uses.

`runtime()` selects the XSH executable and buildlib modules the tests run: `SYNC_LINKS_XSH` and `SYNC_LINKS_XSH_BUILDLIB`
when both are set, otherwise the pinned runtime and modules `sh sync` runs, taken from the runtime cache or acquired
into it as the launcher does. `environment()` builds a child environment from no inherited variable, with a fixed
`PATH`, every redirect inside the test root and an empty offline URL map; `verify()` rejects an environment that
reaches outside its test root. `Fixture` checks XSH observations against references under `fixtures/`; `tree()` lists a home in the portable form fixtures hold.
"""

from __future__ import annotations

import atexit
import base64
import functools
import hashlib
import importlib.util
import inspect
import json
import os
import re
import shutil
import stat
import subprocess
import sys
import tempfile
import unittest
from collections.abc import Callable, Mapping, Sequence
from pathlib import Path
from typing import Any, TypeGuard, TypedDict

SOURCE = Path(__file__).resolve().parent
REPOSITORY = SOURCE.parents[1]
OVERRIDE = ("SYNC_LINKS_XSH", "SYNC_LINKS_XSH_BUILDLIB")
TRIPLES = {("Darwin", "arm64"): "aarch64-apple-darwin", ("Linux", "x86_64"): "x86_64-unknown-linux-musl",
           ("Linux", "aarch64"): "aarch64-unknown-linux-musl", ("Linux", "arm64"): "aarch64-unknown-linux-musl"}
SYSTEM_PATH = ("/usr/bin", "/bin", "/usr/sbin", "/sbin")
FIXED = {"LC_ALL": "C.UTF-8"}
REDIRECTS = ("HOME", "TMPDIR", "XSH_PREPARED_CACHE", "SYNC_HOST_ROOT", "SYNC_APPLICATIONS_DIR", "GHOSTTY_APPLICATIONS_DIR")
SEARCH_PATHS = ("PATH", "PYTHONPATH", "XSH_MODULE_PATH")
OFFLINE = SOURCE / "offline"
FIXTURES = SOURCE / "fixtures"
UPDATE = "SYNC_UPDATE_FIXTURES"
ROOT_TOKEN = "$ROOT"
TEXT_LIMIT = 4096
UMASK = 0o022


class LeakedEnvironment(AssertionError):
    """A test environment names a place outside its test root."""


class Unchecked(str):
    """A value a test sets on purpose to something `verify()` would refuse, such as a relative `HOME`, to check that
    sync refuses it; `verify()` skips it."""


@functools.cache
def _resolve() -> tuple[str, str, str]:
    xsh, buildlib = (os.environ.get(name, "") for name in OVERRIDE)
    if xsh or buildlib:
        if os.path.isabs(xsh) and os.access(xsh, os.X_OK) and os.path.isabs(buildlib) and os.path.isfile(os.path.join(buildlib, "install.xsh")):
            return xsh, buildlib, ""
        return "", "", "set SYNC_LINKS_XSH to an absolute xsh executable and SYNC_LINKS_XSH_BUILDLIB to a buildlib XSH module directory, or neither"
    host = os.uname()
    triple = TRIPLES.get((host.sysname, host.machine))
    if triple is None:
        return "", "", f"no pinned XSH runtime for {host.sysname} {host.machine}"
    bootstrap = REPOSITORY / "bootstrap"
    argv = ["sh", str(bootstrap / "xsh-library-run"), triple, str(bootstrap / "xsh-runtime.lock"),
            str(bootstrap / "xsh-library.lock"), str(SOURCE / "test_runtime_driver.xsh")]
    try:
        result = subprocess.run(argv, env={**os.environ, "XSH_PREPARED_CACHE": "off"}, stdin=subprocess.DEVNULL,
                                capture_output=True, text=True, timeout=600, check=False)
    except (OSError, subprocess.TimeoutExpired) as error:
        return "", "", f"cannot obtain the pinned XSH runtime: {error}"
    lines = result.stdout.splitlines()
    if result.returncode or len(lines) != 2:
        last = (result.stderr.strip().splitlines() or [f"exit {result.returncode}"])[-1]
        return "", "", f"cannot obtain the pinned XSH runtime: {last}"
    return lines[0], lines[1], ""


def runtime() -> tuple[str, str]:
    """The XSH executable and buildlib module directory, or two empty strings when `unavailable()` says why not."""
    xsh, buildlib, _ = _resolve()
    return xsh, buildlib


def unavailable() -> str:
    """Why no XSH runtime can be obtained, or an empty string when `runtime()` names one."""
    return _resolve()[2]


@functools.cache
def prepared_cache() -> str:
    """This process's XSH prepared-program cache, shared by its tests and removed when it exits."""
    path = tempfile.mkdtemp(prefix="xsh-prepared-")
    atexit.register(shutil.rmtree, path, True)
    return path


@functools.cache
def _buildlib_wheel() -> str:
    spec = importlib.util.find_spec("buildlib")
    return str(Path(spec.origin).parents[1]) if spec and spec.origin else ""


def python_path(*entries: Path) -> str:
    """A PYTHONPATH of `entries` and the buildlib this process imports, for a Python oracle run in a test environment."""
    return os.pathsep.join([*map(str, entries), *filter(None, [_buildlib_wheel()])])


def environment(root: Path, overrides: Mapping[str, str | None] | None = None, /, *, home: Path | None = None,
                path: Sequence[Path] = (), **variables: str | None) -> dict[str, str]:
    """A child environment for the test rooted at `root`, with `overrides` and then `variables` applied last (None
    removes one).

    Nothing is inherited. `PATH` holds `path` then the system directories. `HOME` (default `root/home`), the XDG
    directories, `TMPDIR`, the host root, the application directories and the XSH prepared cache point inside the
    test root, and `SYNC_XSH_OFFLINE_URLS` names an empty map, so no download reaches the network.
    """
    home = home or root / "home"
    temporary = root / "tmp"
    temporary.mkdir(parents=True, exist_ok=True)
    urls = root / "offline-urls.json"
    if not urls.exists():
        urls.write_text("{}")
    env = {**FIXED, "HOME": str(home), "XDG_CONFIG_HOME": f"{home}/.config", "XDG_CACHE_HOME": f"{home}/.cache",
           "XDG_DATA_HOME": f"{home}/.local/share", "XDG_STATE_HOME": f"{home}/.local/state", "TMPDIR": str(temporary),
           "XSH_PREPARED_CACHE": prepared_cache(), "SYNC_HOST_ROOT": str(root / "host-root"),
           "SYNC_APPLICATIONS_DIR": f"{home}/Applications", "GHOSTTY_APPLICATIONS_DIR": f"{home}/Applications",
           "SYNC_XSH_OFFLINE_URLS": str(urls), "PATH": os.pathsep.join([*map(str, path), *SYSTEM_PATH])}
    if overrides is not None:
        variables = {**overrides, **variables}
    for name, value in variables.items():
        if value is None:
            env.pop(name, None)
        else:
            env[name] = value
    verify(env, root)
    return env


def _within(value: str, root: Path) -> bool:
    if not os.path.isabs(value):
        return False
    base = os.path.realpath(root)
    return os.path.commonpath([os.path.realpath(value), base]) == base


def _inputs(name: str) -> frozenset[str]:
    xsh, buildlib = runtime()
    if name == "PATH":
        return frozenset(SYSTEM_PATH)
    if name == "PYTHONPATH":
        return frozenset(filter(None, [str(OFFLINE), _buildlib_wheel()]))
    if name == "XSH_MODULE_PATH":
        return frozenset(filter(None, [buildlib, str(SOURCE)]))
    return frozenset(filter(None, [xsh, buildlib, buildlib and os.path.join(buildlib, "install.xsh")]))


def verify(env: Mapping[str, str], root: Path) -> None:
    """Raise LeakedEnvironment unless every variable in REDIRECTS, whose absence would send sync to a host location, is
    set inside `root`, and every other absolute path in `env` lies inside `root` or is a read-only input: a system
    directory on `PATH`, the XSH runtime and its modules, the repository's sync sources on `XSH_MODULE_PATH`, and the
    Python oracle's offline shim and buildlib on `PYTHONPATH`."""
    problems = []
    for name in REDIRECTS:
        value = env.get(name)
        if isinstance(value, Unchecked):
            continue
        if value is None:
            problems.append(f"{name} is unset")
        elif not (_within(value, root) or (name == "XSH_PREPARED_CACHE" and value == prepared_cache())):
            problems.append(f"{name}={value}")
    for name, value in env.items():
        if name in REDIRECTS or isinstance(value, Unchecked):
            continue
        parts = value.split(os.pathsep) if name in SEARCH_PATHS else [value]
        problems += [f"{name}={part}" for part in parts if part.startswith("/") and not _within(part, root) and part not in _inputs(name)]
    if problems:
        raise LeakedEnvironment(f"test environment reaches outside {root}: " + ", ".join(problems))


def updating() -> bool:
    """Whether the fixture updater supplied a staging directory."""
    return bool(os.environ.get(UPDATE))


def fingerprint(path: Path, kind: str, exact: bool = False) -> str | None:
    """The fingerprint the ownership manifest records for `path` claimed as `kind`: the test's reference for that format.

    It covers content, modes, relative paths and symlink destinations without following links; an "S" claim covers a
    file's mode and size, never its content, and a "D" claim leaves out `__pycache__` directories unless `exact` counts
    them, as proofs recorded before that did. None when the path is absent or of the wrong kind.
    """
    if not path.is_symlink() and not path.exists():
        return None
    if kind == "D" and (not path.is_dir() or path.is_symlink()):
        return None
    if kind in ("F", "K", "S") and path.is_dir() and not path.is_symlink():
        return None
    digest = hashlib.sha256()

    def visit(item: Path, label: str) -> None:
        st = item.lstat()
        mode = stat.S_IMODE(st.st_mode)
        if stat.S_ISLNK(st.st_mode):
            digest.update(f"L {label} {mode:o} {os.readlink(item)}\n".encode())
        elif stat.S_ISREG(st.st_mode):
            digest.update(f"F {label} {mode:o} {st.st_size}\n".encode())
            if kind != "S":
                digest.update(item.read_bytes())
        elif stat.S_ISDIR(st.st_mode):
            digest.update(f"D {label} {mode:o}\n".encode())
            for child in sorted(item.iterdir(), key=lambda entry: entry.name):
                if kind == "D" and not exact and child.name == "__pycache__" and child.is_dir() and not child.is_symlink():
                    continue
                visit(child, f"{label}/{child.name}")
        else:
            raise ValueError(f"unverifiable special file: {item}")

    visit(path, ".")
    return digest.hexdigest()


def _verdicts(text: str) -> str:
    try:
        manifest = json.loads(text)
    except ValueError:
        return text
    for name, entry in manifest.get("entries", {}).items():
        entry["fingerprint"] = "current" if entry.get("fingerprint") == fingerprint(Path(name), entry.get("kind", "")) else "stale"
    return json.dumps(manifest, sort_keys=True)


def _content(content: bytes) -> str:
    if len(content) <= TEXT_LIMIT:
        try:
            return "text:" + content.decode()
        except UnicodeDecodeError:
            pass
    return "sha256:" + hashlib.sha256(content).hexdigest()


def sorted_ownership(path: Path) -> bytes:
    data = path.read_bytes()
    if path.name == "dl-owned":
        return b"".join(sorted(data.splitlines(keepends=True)))
    return data


def host_text(text: str) -> str:
    host = os.uname().nodename.split(".", 1)[0]
    text = re.sub(r"^(sync \S+  )" + re.escape(host) + "$", r"\1<host>", text, flags=re.MULTILINE)
    return re.sub(r'("host"\s*:\s*)' + re.escape(json.dumps(host)), r'\1"<host>"', text)


def tree(home: Path, root: Path, skip: Sequence[str] = (), *,
         read_file: Callable[[Path], bytes | None] = Path.read_bytes) -> dict[str, str]:
    """Every entry below `home` except those at or below a `skip` path relative to it, in a form that does not depend on
    the test root or the host: "dir MODE", "link TARGET", and "file MODE text:TEXT" for UTF-8 text up to TEXT_LIMIT
    bytes or "file MODE sha256:HEX" otherwise, with `root` replaced by ROOT_TOKEN in targets and contents.

    A directory's set-group-ID bit is left out when `home` has it, since every directory below inherits it there (an
    Alpine `adduser` home). A verified manifest (`*.verified.json`) is compared as JSON, as the executors read it: its
    text is the manifest with sorted keys and each fingerprint replaced by "current" or "stale" against the tree as
    `fingerprint()` sees it, because a fingerprint covers absolute symlink targets and host-dependent modes. A
    manifest that is not JSON is listed as its text. A custom reader can normalize file content or return None to
    record an unreadable file.
    """
    inherited = home.stat().st_mode & stat.S_ISGID
    prefix = str(root).encode()
    found = {}
    for path in sorted(home.rglob("*")):
        relative = str(path.relative_to(home))
        if any(relative == entry or relative.startswith(entry + "/") for entry in skip):
            continue
        st = path.lstat()
        mode = stat.S_IMODE(st.st_mode)
        if stat.S_ISLNK(st.st_mode):
            found[relative] = "link " + os.readlink(path).replace(str(root), ROOT_TOKEN)
        elif stat.S_ISDIR(st.st_mode):
            found[relative] = f"dir {mode & ~inherited:o}"
        elif stat.S_ISREG(st.st_mode):
            content = read_file(path)
            if content is not None and path.name.endswith(".verified.json"):
                content = _verdicts(content.decode()).encode()
            found[relative] = f"file {mode:o} " + ("unreadable" if content is None else _content(content.replace(prefix, ROOT_TOKEN.encode())))
        else:
            found[relative] = f"other {mode:o}"
    return found


def _portable(value: object, root: str) -> object:
    if isinstance(value, str):
        return value.replace(root, ROOT_TOKEN)
    if isinstance(value, (list, tuple)):
        return [_portable(item, root) for item in value]
    if isinstance(value, dict):
        return {_portable(key, root): _portable(item, root) for key, item in value.items()}
    return value


class Fixture:
    """Check each portable observation of an XSH run against its fixture, or stage updated observations."""

    def __init__(self, test: unittest.TestCase, root: Path, directory: Path | None = None):
        self.test = test
        self.root = str(root)
        self.module = Path(inspect.getfile(type(test))).stem
        case = ".".join(test.id().rsplit(".", 2)[-2:])
        self.observed: list[object] = []
        test.addCleanup(os.umask, os.umask(UMASK))
        self.directory = directory or FIXTURES / self.module
        self.overlay = os.environ.get("SYNC_FIXTURE_OVERLAY") if directory is None else None
        self.path = self.reference(case + ".json")
        self.recorded = json.loads(self.path.read_text()) if self.path.is_file() else None
        if updating():
            test.addCleanup(self._write, Path(os.environ[UPDATE]) / self.module / self.path.name)
        else:
            test.addCleanup(self._replayed)

    def reference(self, name: str) -> Path:
        def resolve(filename: str) -> Path:
            if self.overlay:
                staged = Path(self.overlay) / self.module / filename
                if staged.is_file():
                    return staged
            return self.directory / filename

        case = name.removesuffix(".json")
        shared = resolve(name)
        branches = {host: resolve(f"{case}.{host}.json") for host in ("darwin", "linux")}
        if not any(path.is_file() for path in branches.values()):
            return shared
        if shared.exists():
            self.test.fail(f"{shared} conflicts with platform recordings")
        for host, path in branches.items():
            if not path.is_file() and not (updating() and host == sys.platform):
                self.test.fail(f"missing {path}; run sh tools/sync/fixtures/update {self.module} {case} on {host}")
        return branches[sys.platform]

    def check(self, observation: object) -> None:
        portable = json.loads(json.dumps(_portable(observation, self.root)))
        self.observed.append(portable)
        if updating():
            return
        index = len(self.observed) - 1
        if self.recorded is None:
            self.test.fail(f"no recorded fixture {self.path}; update it with sh tools/sync/fixtures/update {self.module}")
        if index >= len(self.recorded):
            self.test.fail(f"{self.path} holds {len(self.recorded)} observations and the test made more; update it")
        self.test.assertEqual(portable, self.recorded[index], f"observation {index + 1} of {self.path}")

    def _write(self, path: Path) -> None:
        if not self.observed:
            return
        text = json.dumps(self.observed, indent=1, sort_keys=True, ensure_ascii=False) + "\n"
        leaks = [place for place in {os.path.realpath(tempfile.gettempdir()), str(Path.home())}
                 if len(Path(place).parts) > 1 and re.search(f"(?<!{re.escape(ROOT_TOKEN)}){re.escape(place)}", text)]
        if leaks:
            raise AssertionError(f"{self.path.name} would write absolute paths outside the test root: {', '.join(sorted(leaks))}")
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text)

    def _replayed(self) -> None:
        if self.recorded is not None and len(self.observed) < len(self.recorded):
            raise AssertionError(f"{self.path} holds {len(self.recorded)} observations and the test made {len(self.observed)}; update it")


STAGED_NAMES = (re.compile(r"\.sync-link-(?P<random>[0-9a-f]{32})"), re.compile(r"\.(?:pending|dl-owned)-(?P<random>[a-z0-9_]{8})"),
                re.compile(r"\.[\w-]+\.(?P<random>[a-z0-9_]{8})"), re.compile(r"\.[\w-]+\.(?P<random>[A-Za-z0-9]{6})\.tmp"))
CLAIMS = re.compile(r"dl-owned\.(?P<random>[0-9]+)\.claims")
DEAD_PID = "999999"
IDENTITIES = ("$STAGE", "$PATH")
GONE = "$GONE"


def _steady(name: str) -> str:
    for pattern in STAGED_NAMES:
        match = pattern.fullmatch(name)
        if match:
            return name[:match.start("random")] + "0" * len(match["random"]) + name[match.end("random"):]
    match = CLAIMS.fullmatch(name)
    return name[:match.start("random")] + DEAD_PID + name[match.end("random"):] if match else name


def _journal_name(destination: str) -> str:
    return hashlib.sha256(os.fsencode(destination)).hexdigest() + ".json"


def _identity(path: Path) -> tuple[int, int] | None:
    try:
        st = path.lstat()
    except FileNotFoundError:
        return None
    return st.st_dev, st.st_ino


def _identified(journal: Mapping[str, Any]) -> dict[str, Path]:
    destination = Path(journal["path"])
    return dict(zip(IDENTITIES, (destination.parent / journal["stage"], destination)))


class HomeSnapshot(TypedDict):
    entries: dict[str, str]
    hardlinks: list[list[str]]


def _snapshot(value: object) -> TypeGuard[HomeSnapshot]:
    match value:
        case {"entries": dict() as entries, "hardlinks": list() as groups}:
            return (all(isinstance(name, str) and isinstance(entry, str) for name, entry in entries.items())
                    and all(isinstance(group, list) and group and all(isinstance(name, str) for name in group) for group in groups))
        case _:
            return False


def capture(home: Path, root: Path) -> HomeSnapshot:
    """A listing of `home` that `restore()` rebuilds under another test root: "entries", each in `tree()`'s form but with a
    file's whole content as "text:TEXT" or "base64:DATA", and "hardlinks", the groups of names that share an inode.

    What varies between runs is made steady, so the same run records the same listing: the random part of a staged name
    (link stages, temporary records and journals, staged installs) becomes zeros and a claims file's pid 999999, in names,
    link targets and contents alike. A link journal's device and inode become the entry they identify, "$STAGE" or
    "$PATH", or "$GONE" when neither has them, its stage name is made steady even when the stage is gone, and a journal
    named for its destination is named for the recorded one.
    """
    prefix = str(root)
    steady: dict[str, str] = {}
    names: dict[str, Path] = {}
    for path in sorted(home.rglob("*")):
        parts = path.relative_to(home).parts
        steady.update((part, _steady(part)) for part in parts if _steady(part) != part)
        name = "/".join(map(_steady, parts))
        if name in names:
            raise ValueError(f"{path} and {names[name]} would both be recorded as {name}")
        names[name] = path

    def portable(text: str) -> str:
        text = text.replace(prefix, ROOT_TOKEN)
        for old in sorted(steady, key=len, reverse=True):
            text = text.replace(old, steady[old])
        return text

    inherited = home.stat().st_mode & stat.S_ISGID
    entries: dict[str, str] = {}
    shared: dict[tuple[int, int], list[str]] = {}
    for name, path in names.items():
        st = path.lstat()
        mode = stat.S_IMODE(st.st_mode)
        if stat.S_ISLNK(st.st_mode):
            entries[name] = "link " + portable(os.readlink(path))
        elif stat.S_ISDIR(st.st_mode):
            entries[name] = f"dir {mode & ~inherited:o}"
        elif stat.S_ISREG(st.st_mode):
            content = path.read_bytes()
            if path.name.endswith(".verified.json"):
                content = _verdicts(content.decode()).encode()
            elif path.parent.name.endswith(".pending-links"):
                journal = json.loads(content)
                identity = (journal["device"], journal["inode"])
                found = [token for token, entry in _identified(journal).items() if _identity(entry) == identity]
                journal["device"] = journal["inode"] = (found or [GONE])[0]
                journal["stage"] = _steady(journal["stage"])
                if path.name == _journal_name(journal["path"]):
                    name = f"{name.rpartition('/')[0]}/{_journal_name(portable(journal['path']))}"
                content = json.dumps(journal, sort_keys=True).encode()
            try:
                entries[name] = f"file {mode:o} text:" + portable(content.decode())
            except UnicodeDecodeError:
                entries[name] = f"file {mode:o} base64:" + base64.b64encode(content.replace(prefix.encode(), ROOT_TOKEN.encode())).decode()
        else:
            raise ValueError(f"cannot record the special file {path}")
        if not stat.S_ISDIR(st.st_mode) and st.st_nlink > 1:
            shared.setdefault((st.st_dev, st.st_ino), []).append(name)
    return {"entries": entries, "hardlinks": sorted(sorted(group) for group in shared.values() if len(group) > 1)}


def restore(listing: object, home: Path, root: Path) -> None:
    """Replace `home` with the one `listing`, a decoded `capture()` taken under any test root, describes, rebuilt under `root`.

    Hard-linked names share an inode again; a link journal holds the device and inode of the entry it identifies, or zeros,
    and one named for its destination is named for the destination under `root`; a verified manifest holds the
    fingerprint of each entry recorded current and "stale" for the others. A directory keeps the set-group-ID bit `home`
    passes down. Modification times are not kept.
    """
    prefix = str(root)
    if not _snapshot(listing):
        raise ValueError("expected a home snapshot with entries and hardlinks")
    linked = {name: group[0] for group in listing["hardlinks"] for name in group[1:]}
    shutil.rmtree(home)
    home.mkdir()
    inherited = home.stat().st_mode & stat.S_ISGID
    modes: dict[Path, int] = {}
    journals: list[tuple[Path, int, str]] = []
    manifests: list[tuple[Path, int, str]] = []
    for name, value in listing["entries"].items():
        path = home / name
        kind, _, rest = value.partition(" ")
        if name in linked:
            continue
        if kind == "dir":
            path.mkdir()
            modes[path] = int(rest, 8) | inherited
            continue
        if kind == "link":
            path.symlink_to(rest.replace(ROOT_TOKEN, prefix))
            continue
        mode, _, content = rest.partition(" ")
        if path.name.endswith(".verified.json") or path.parent.name.endswith(".pending-links"):
            later = manifests if path.name.endswith(".verified.json") else journals
            later.append((path, int(mode, 8), content.removeprefix("text:").replace(ROOT_TOKEN, prefix)))
            continue
        if content.startswith("text:"):
            path.write_text(content.removeprefix("text:").replace(ROOT_TOKEN, prefix))
        else:
            path.write_bytes(base64.b64decode(content.removeprefix("base64:")).replace(ROOT_TOKEN.encode(), prefix.encode()))
        path.chmod(int(mode, 8))
    for name, first in linked.items():
        os.link(home / first, home / name, follow_symlinks=False)
    for path, mode, text in journals:
        journal = json.loads(text)
        entry = _identified(journal).get(journal["device"])
        journal["device"], journal["inode"] = (_identity(entry) if entry else None) or (0, 0)
        if path.name == _journal_name(journal["path"].replace(prefix, ROOT_TOKEN)):
            path = path.with_name(_journal_name(journal["path"]))
        path.write_text(json.dumps(journal, sort_keys=True) + "\n")
        path.chmod(mode)
    for path, mode in sorted(modes.items(), reverse=True):
        path.chmod(mode)
    for path, mode, text in manifests:
        manifest = json.loads(text)
        for claimed, entry in manifest["entries"].items():
            entry["fingerprint"] = fingerprint(Path(claimed), entry["kind"]) if entry["fingerprint"] == "current" else "stale"
        path.write_text(json.dumps(manifest))
        path.chmod(mode)


def given(fixture: Fixture) -> object:
    """Use and retain the next fixture observation as a test input."""
    index = len(fixture.observed)
    if fixture.recorded is None or index >= len(fixture.recorded):
        fixture.test.fail(f"{fixture.path} holds no input observation {index + 1}")
    fixture.observed.append(fixture.recorded[index])
    return fixture.recorded[index]
