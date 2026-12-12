"""The XSH runtime and the hermetic child environment every XSH sync test uses.

`runtime()` selects the XSH executable and buildlib modules the tests run: `SYNC_LINKS_XSH` and `SYNC_LINKS_XSH_BUILDLIB`
when both are set, otherwise the pinned runtime and modules `sh sync` runs, taken from the runtime cache or acquired
into it as the launcher does. `environment()` builds a child environment from no inherited variable, with a fixed
`PATH`, every redirect inside the test root and an empty offline URL map; `verify()` rejects an environment that
reaches outside its test root.
"""

from __future__ import annotations

import atexit
import functools
import importlib.util
import os
import shutil
import subprocess
import tempfile
from collections.abc import Mapping, Sequence
from pathlib import Path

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
