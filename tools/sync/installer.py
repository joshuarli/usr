"""Leaf tool installer: downloads, checksums, and per-tool install quirks.

This module is the Python successor of the former install.sh. Python owns
scheduling and ownership; each function here installs exactly one tool into
its disjoint prefix, launcher, and state file, and reports the paths it owns
as claims for the caller to merge under the ownership lease.

A skip is a failed install for this tool (SkipInstall); an unchecked
discovery failure keeps an already-installed tool and only warns, matching
the shell installer's contract.
"""

from __future__ import annotations

import base64
import binascii
import errno
import filecmp
import hashlib
import json
import os
from pathlib import Path
import platform
import plistlib
import re
import shutil
import stat
import subprocess
import sys
import tarfile
import tempfile
import threading
from collections.abc import Mapping
from dataclasses import dataclass
from typing import Any, Callable, Literal, NoReturn, cast
from urllib.error import URLError
from urllib.parse import urlsplit
from urllib.request import Request, urlopen
import zipfile

import buildlib.archive
import buildlib.locks
import buildlib.tools

sys.path.insert(0, str(Path(__file__).resolve().parent))
import ctrs_release  # noqa: E402
import ffmpeg_runtime  # noqa: E402
import pi_offline  # noqa: E402
import pi_release  # noqa: E402
import usr_hook_release  # noqa: E402
from ctrs_release import CTRS_PIN, CTRS_TARGETS, CtrsAsset, CtrsPin, ctrs_pin_problem  # noqa: E402
from ownership import OwnedKind, discard_temporaries, durable_sync, fingerprint, location, manifest_path, owns, read_manifest  # noqa: E402
from harnesses import install_enabled, read_switches, tool_enabled  # noqa: E402
from host_files import host_path  # noqa: E402

HTTP_TIMEOUT = 30
PROBE_BODY_BYTES = 65536
NODE_MINIMUM = "26.12.0"
PYTHON_SMOKE = 'import sqlite3, ssl, subprocess; subprocess.run(["/bin/sh", "-c", ":"], check=True)'
CARGO_LLVM_COV_VERSION = "0.9.2"
CARGO_LLVM_COV_REPO = "taiki-e/cargo-llvm-cov"
CARGO_LLVM_COV_RELEASES = {
    ("darwin", "aarch64"): ("aarch64-apple-darwin", "5cd0bf7da3ccedd8cfbd7bf4eaad9083d3f1d47e6633e0c5fab2aeae3d1b2d2e"),
    ("linux", "aarch64"): ("aarch64-unknown-linux-musl", "dab1bfd1f25f7fcd3d6fc6abf9d71b40217a7a103e1da88c1a23111960aa4a40"),
    ("linux", "x86_64"): ("x86_64-unknown-linux-musl", "8d863ab2df1fb53d4f41052b3fa4627ac003d00c46a6388ce037d17472c504ef"),
}
CARGO_MUTANTS_REPO = "laputa-systems/cargo-mutants"
CARGO_MUTANTS_PLATFORMS = (
    ("darwin", "aarch64"), ("linux", "x86_64"), ("linux", "aarch64"),
)
_UV_INSTALL_LOCK = threading.Lock()
NODEJS_VERSION = "26.14.0"
NODEJS_VERSION_OVERRIDES = {"linux-arm64-musl": "26.13.1"}


def nodejs_version_for_target(target: str) -> str:
    return NODEJS_VERSION_OVERRIDES.get(target, NODEJS_VERSION)
MIRROR_BASE = "https://mirror.17166969.xyz/current"
# tar.xz SHA-256 pins from the static artifact mirror's SHA256SUMS (bump them
# together with mirror/manifest.toml in the stuff repo).
NODE_MIRROR_SHA256 = {
    "darwin-arm64": "ed2461748e9a1e17ade92ec7b2a55c23ec72f09b6ff7eeb00202bd788484a15c",
    "linux-arm64": "0af6ae087025c25735f571b807d7e9d13b6ad55e5f726e6f904f8afa55257841",
    "linux-arm64-musl": "670be6eca85943fb8960e036126976e0ffff655ccfed705b388ac221710c3d13",
    "linux-x64": "ee507b08ec5891df5214f038531a657c3e7ffadf1eb9fd3fafc4fd2f4e841eff",
    "linux-x64-musl": "ef5f1552b595f6d76856934f92512460cfdd62035384e4677c79f7689ae3c141",
}
DEVIN_BASE = "https://static.devin.ai/cli"
HARNESS_VERSION_CORE = r"[0-9]{1,9}\.[0-9]{1,9}\.[0-9]{1,9}"
INSTALL_SCRIPT_MIRROR_SHA256 = {
    "antigravity-install": "736e0e2f638f21467952c61ae2e327eb5cfd89d86474506cc10153657aed2f8b",
    "claude-install": "82bf06bb220afb73889ebbaf7e6a06ac90fd245a5ece66d962d37205513b827d",
    "muse-install": "882381728554f6b2b875a3d0279d32de17845a2f77bb11b4c95a4bee6d1f24c2",
}
FFMPEG_REPO = "laputa-systems/ffmpeg-build"
NODE_BUILD_REPO = "laputa-systems/node-build"
PLAYER_REPO = "joshuarli/play"
GHOSTTY_CUSTOM_ASSET = "Ghostty-Custom-aarch64-apple-darwin.dmg"
GHOSTTY_CUSTOM_BUNDLE_ID = "com.joshuarli.ghostty-custom"
SSH_COMMANDS = ["ssh", "ssh-keygen", "ssh-agent", "ssh-add", "sftp", "scp"]
OXISH_COMMANDS = ["oxish-server", "oxish-session"]
GLUON_COMMANDS = ["meson", "ninja", "gluon-build"]
BCTL_COMMANDS = ["bctl"]
BCTL_REPO = "joshuarli/bctl"
CTRS_GUEST_FILES = ("Image", "initramfs.cpio", "data.img")
FX_SETTINGS = Path(__file__).with_name("fx-settings.json")
FFMPEG_COMMANDS = ["ffmpeg", "ffprobe"]
OPENCODE_SHIM = '#!/bin/sh\nexec "${HOME}/.opencode/bin/opencode" "$@"'
GIT_COMMANDS = ["git", "git-shell", "git-upload-archive", "git-upload-pack", "git-receive-pack"]
FLAT_GIT_HELPERS = ["git-submodule", "git-submodule--helper", "git-sh-setup", "git-sh-i18n", "git-sh-i18n--envsubst"]
FLAT_GIT_EXCLUDE_TEMPLATE = "# git ls-files --others --exclude-from=.git/info/exclude\n# Lines that start with '#' are comments."
BUILDLIB_LOCK = Path(__file__).with_name("tools.lock.json")


class InstallError(Exception):
    pass


class FfmpegReleaseUnavailable(InstallError):
    pass


class SkipInstall(InstallError):
    def __init__(self, tool: str, reason: str):
        super().__init__(f"{tool}: {reason}")
        self.tool = tool
        self.reason = reason


def _uname() -> tuple[str, str]:
    os_name = platform.system().lower()
    arch = platform.machine()
    if arch == "arm64":
        arch = "aarch64"
    return os_name, arch


def version_at_least(have: str, need: str) -> bool:
    def parts(value: str) -> list[int]:
        result = []
        for part in value.split("."):
            result.append(int(part) if part.isdigit() else 0)
        return result

    have_parts, need_parts = parts(have), parts(need)
    width = max(len(have_parts), len(need_parts))
    have_parts += [0] * (width - len(have_parts))
    need_parts += [0] * (width - len(need_parts))
    return have_parts >= need_parts


def set_directory_mode(directory: Path, mode: int) -> None:
    """Give a directory the permission bits `mode` names, keeping a set-group-ID bit it already has.

    Linux sets that bit on a directory made under a set-group-ID parent (Alpine's adduser makes homes 2755), and
    sync leaves it alone, as `mkdir(mode=...)` does; a chmod to `mode` alone would clear it. Anything but a
    directory, including a symlink, is refused: the mode is read and set through one descriptor opened without
    following a final symlink.
    """
    descriptor = os.open(directory, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        os.fchmod(descriptor, mode | (os.fstat(descriptor).st_mode & stat.S_ISGID))
    finally:
        os.close(descriptor)


def _agent_desktop_directory_problem(directory: Path) -> str | None:
    try:
        directory = directory.resolve(strict=True)
        for path in (directory, *directory.parents):
            info = path.stat()
            if (not stat.S_ISDIR(info.st_mode) or info.st_uid not in (0, os.geteuid())
                    or (info.st_mode & 0o022 and not info.st_mode & stat.S_ISVTX)):
                return f"{path} must be root/user-owned and not group/world-writable (except sticky directories)"
    except OSError as error:
        return f"cannot inspect helper directory: {error}"
    return None


def agent_desktop_bundle_problem(binary: Path) -> str | None:
    """Check file identities and modes; upstream still validates native ACLs and TCC."""
    try:
        binary = binary.resolve(strict=True)
        if not binary.is_file() or not os.access(binary, os.X_OK):
            return f"{binary} is not an executable CLI"
        helper = binary.with_name("agent-desktop-macos-helper")
        info = helper.lstat()
        if (not stat.S_ISREG(info.st_mode) or info.st_uid != os.geteuid() or info.st_nlink != 1
                or info.st_mode & 0o022 or not info.st_mode & 0o111):
            return f"{helper} must be an owner-matched executable regular file with one link and no group/world writes"
        return _agent_desktop_directory_problem(helper.parent)
    except OSError as error:
        return f"cannot inspect agent-desktop bundle: {error}"


_ENTRY = re.compile(r"<entry>(.*?)</entry>", re.S)
_UPDATED = re.compile(r"<updated>([^<]+)</updated>")
_TAG_LINK = re.compile(r"releases/tag/([^\"']+)\"")
BUILD_RELEASE_CANDIDATES = 5
_FFMPEG_LEGACY_TAG = re.compile(r"^\d{8}(?:-r\d+)?$")
_FFMPEG_BUILD_TAG = re.compile(r"^release-[0-9a-f]{40}$")
_FFMPEG_TAG = re.compile(r"^(?:\d{8}(?:-r\d+)?|release-[0-9a-f]{40})$")


@dataclass(frozen=True)
class LockedActivation:
    """How sync selects a tool installed from tools.lock.json through buildlib."""

    lock_tool: str
    state: str
    launchers: tuple[str, ...]
    program: str
    home: Path | None = None

    def targets(self, bindir: Path) -> dict[str, str]:
        if self.home is None:
            return {name: str(bindir / (self.program or name)) for name in self.launchers}
        programs = bindir.relative_to(bindir.parent if bindir.name == "bin" else bindir)
        return {name: str(self.home / "current" / programs / name) for name in self.launchers}


@dataclass(frozen=True)
class LockedObservation:
    """What sync finds for one locked tool, without network access.

    `current`: the locked release is cached and selected. `usable`: the launchers run a
    different installation, kept until the locked one installs. `missing`: no launcher runs.
    """

    tool: str
    state: Literal["current", "usable", "missing"]
    detail: str
    record: str = ""
    bindir: Path | None = None


MACTOP_INFO = (
    '<?xml version="1.0" encoding="UTF-8"?>\n'
    '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">\n'
    '<plist version="1.0">\n<dict>\n'
    '\t<key>CFBundleName</key><string>mactop</string>\n'
    '\t<key>CFBundleDisplayName</key><string>mactop</string>\n'
    '\t<key>CFBundleIdentifier</key><string>com.mactop</string>\n'
    '\t<key>CFBundleExecutable</key><string>mactop</string>\n'
    '\t<key>CFBundlePackageType</key><string>APPL</string>\n'
    '\t<key>CFBundleVersion</key><string>0.1.0</string>\n'
    '\t<key>CFBundleShortVersionString</key><string>0.1.0</string>\n'
    '\t<key>LSUIElement</key><true/>\n'
    '\t<key>NSHighResolutionCapable</key><true/>\n'
    '\t<key>NSSupportsAutomaticGraphicsSwitching</key><true/>\n'
    '</dict>\n</plist>\n'
)

VIEW_INFO = (
    '<?xml version="1.0" encoding="UTF-8"?>\n'
    '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">\n'
    '<plist version="1.0">\n<dict>\n'
    '\t<key>CFBundleName</key><string>View</string>\n'
    '\t<key>CFBundleDisplayName</key><string>View</string>\n'
    '\t<key>CFBundleIdentifier</key><string>com.view</string>\n'
    '\t<key>CFBundleExecutable</key><string>view</string>\n'
    '\t<key>CFBundlePackageType</key><string>APPL</string>\n'
    '\t<key>CFBundleVersion</key><string>0.1.0</string>\n'
    '\t<key>CFBundleShortVersionString</key><string>0.1.0</string>\n'
    '\t<key>LSMinimumSystemVersion</key><string>27.0</string>\n'
    '\t<key>NSPrincipalClass</key><string>NSApplication</string>\n'
    '\t<key>NSHighResolutionCapable</key><true/>\n'
    '\t<key>NSQuitAlwaysKeepsWindows</key><false/>\n'
    '\t<key>NSSupportsAutomaticTermination</key><false/>\n'
    '\t<key>NSSupportsSuddenTermination</key><false/>\n'
    '</dict>\n</plist>\n'
)

MACTOP_AGENT = (
    '<?xml version="1.0" encoding="UTF-8"?>\n'
    '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN"\n'
    '  "http://www.apple.com/DTDs/PropertyList-1.0.dtd">\n'
    '<plist version="1.0">\n<dict>\n'
    '  <key>Label</key><string>com.mactop</string>\n'
    '  <key>ProgramArguments</key><array>\n'
    '    <string>{program}/mactop</string>\n'
    '  </array>\n  <key>RunAtLoad</key><true/>\n</dict>\n</plist>\n'
)


class Installer:
    def __init__(self, home: Path, *, os_name: str | None = None, arch: str | None = None,
                 env: dict[str, str] | None = None):
        self.home = Path(home)
        self.env = dict(os.environ if env is None else env)
        self.env.setdefault("HOME", str(self.home))
        self.os_name, self.arch = _uname() if os_name is None else (os_name, arch or _uname()[1])
        self.data_home = Path(self.env.get("XDG_DATA_HOME") or self.home / ".local/share")
        self.state_home = Path(self.env.get("XDG_STATE_HOME") or self.home / ".local/state")
        self.dest = self.home / ".local/bin"
        self.state = self.state_home / "dl"
        self.claude_versions = self.data_home / "claude/versions"
        self.dsh_root = self.data_home / "dsh"
        self.codex_home = Path(self.env.get("CODEX_HOME") or self.home / ".codex")
        self.devin_root = self.data_home / "devin/cli"
        self.codex_legacy_root = self.data_home / "codex"
        self.git_home = Path(self.env.get("GIT_HOME") or self.data_home / "git")
        self.ssh_home = Path(self.env.get("SSH_HOME") or self.data_home / "ssh")
        self.ffmpeg_home = Path(self.env.get("FFMPEG_HOME") or self.data_home / "ffmpeg")
        self.oxish_home = Path(self.env.get("OXISH_HOME") or self.data_home / "oxish")
        self.gluon_home = Path(self.env.get("GLUON_HOME") or self.data_home / "gluon")
        self.bctl_releases_home = self.data_home / "bctl"
        self.ctrs_guest = Path(self.env.get("CTRS_GUEST_DIR") or self.data_home / "ctrs/guest")
        self.opencode_home = Path(self.env.get("OPENCODE_HOME") or self.home / ".opencode")
        self.cmd_root = self.data_home / "command-code"
        self.pi_root = self.data_home / "pi-runtime"
        self.pi_legacy_root = self.data_home / "pi"
        self.pi_cache = pi_offline.cache_dir(self.home, self.env)
        self.python_build_root = self.data_home / "python-build"
        self.buildlib_home = self.data_home / "buildlib"
        self.buildlib_cache = self.buildlib_home / "cache"
        self.uv_python_root = self.data_home / "uv-python"
        self.node_build_root = self.data_home / "node-build"
        self.zig_home = self.data_home / "zig"
        self.nodejs_root = self.data_home / "nodejs"
        self.pnpm_root = self.data_home / "pnpm-native"
        self.pnpm_npm_root = self.data_home / "pnpm-npm"
        self.cf_root = self.data_home / "cf"
        self.agent_browser_root = self.data_home / "agent-browser"  # legacy npm prefix
        self.agent_browser_native_root = self.data_home / "agent-browser-native"
        self.agent_desktop_root = self.data_home / "agent-desktop-native"
        self.apps = Path(self.env.get("SYNC_APPLICATIONS_DIR") or "/Applications")
        self.ghostty_apps = Path(self.env.get("GHOSTTY_APPLICATIONS_DIR") or "/Applications")
        self.ghostty_app = self.ghostty_apps / "Ghostty Custom.app"
        self.ghostty_exec = self.ghostty_app / "Contents/MacOS/ghostty"
        self.player_apps = Path(self.env.get("PLAYER_APPLICATIONS_DIR") or self.home / "Applications")
        self.player_app = self.player_apps / "Player.app"
        self.player_home = Path(self.env.get("PLAYER_HOME") or self.data_home / "player")
        self.player_exec = self.player_app / "Contents/MacOS/player"
        self.claims: list[tuple[str, Path]] = []
        self.removed: set[Path] = set()
        self.changed = False
        self.verbose = self.env.get("SYNC_VERBOSE", "").lower() in ("1", "true", "yes", "on")
        color_setting = self.env.get("DL_COLOR", "auto")
        self.color = color_setting in ("1", "true", "yes", "always") or (
            color_setting == "auto" and "NO_COLOR" not in self.env and sys.stdout.isatty())
        self._path = self._build_path()
        self.own_missing_dirs(self.dest)
        self.dest.mkdir(parents=True, exist_ok=True)
        self.own_missing_dirs(self.state)
        self.state.mkdir(parents=True, exist_ok=True)

    def _build_path(self) -> str:
        managed = self.nodejs_root / "current/bin"
        if (managed / "node").is_file() and os.access(managed / "node", os.X_OK):
            return str(managed) + os.pathsep + self.env.get("PATH", "")
        return self.env.get("PATH", "")

    def run(self, argv: list[str], *, check: bool = False, capture: bool = False,
            extra_env: dict[str, str] | None = None) -> subprocess.CompletedProcess[str]:
        env = dict(self.env)
        env["PATH"] = self._path
        env.update(extra_env or {})
        result = subprocess.run(argv, env=env, text=True, capture_output=capture)
        if check and result.returncode:
            raise InstallError(f"command failed ({result.returncode}): {' '.join(argv)}")
        return result

    def which(self, name: str) -> str | None:
        return shutil.which(name, path=self._path)

    def ok(self, message: str) -> None:
        if self.verbose:
            print(f"\033[32m✓ {message}\033[0m" if self.color else f"✓ {message}")

    def current(self, message: str) -> None:
        if self.verbose:
            print(f"\033[2m· {message}\033[0m" if self.color else f"· {message}")

    def note(self, message: str) -> None:
        print(f"\033[2m· {message}\033[0m" if self.color else f"· {message}")

    def fetch_msg(self, message: str) -> None:
        print(f"\033[34m↓ {message}\033[0m" if self.color else f"↓ {message}")

    def warn(self, message: str) -> None:
        print(f"\033[33m! {message}\033[0m" if self.color else f"! {message}", file=sys.stderr)

    def fail(self, message: str) -> None:
        print(f"\033[31m✗ {message}\033[0m" if self.color else f"✗ {message}", file=sys.stderr)

    def skip(self, tool: str, reason: str) -> NoReturn:
        self.fail(f"Skipping {tool}: {reason}")
        raise SkipInstall(tool, reason)

    def unchecked(self, tool: str, reason: str) -> None:
        if self.installed(tool):
            self.warn(f"Warning: keeping installed {tool} ({reason}; will retry next run)")
        else:
            self.skip(tool, reason)

    def own_file(self, path: Path) -> None:
        self.claims.append(("F", Path(path)))

    def own_dir(self, path: Path) -> None:
        self.claims.append(("D", Path(path)))

    def own_sparse_file(self, path: Path) -> None:
        self.claims.append(("S", Path(path)))

    def own_empty_dir(self, path: Path) -> None:
        self.claims.append(("E", Path(path)))

    def own_missing_dirs(self, path: Path) -> None:
        path = Path(path)
        if path.is_dir():
            return
        self.own_empty_dir(path)
        parent = path.parent
        if parent != path:
            self.own_missing_dirs(parent)

    def installed(self, name: str) -> bool:
        launcher = self.dest / name
        return launcher.is_file() or (launcher.exists() and not launcher.is_dir())

    def is_current(self, name: str, record: str) -> bool:
        if self.installed(name) and self._state_text(name) == record:
            self.own_file(self.dest / name)
            self.own_file(self.state / name)
            return True
        return False

    def _state_text(self, name: str) -> str:
        try:
            return (self.state / name).read_text().rstrip("\n")
        except OSError:
            return ""

    def write_state(self, name: str, value: str) -> None:
        """Replace a tool's state record through a temporary file synced with a barrier, as the XSH executor does.

        A crash leaves the previous record or the new one. An existing record keeps its mode and a new one gets 0666
        under the umask. A symlink at the record is replaced, not followed, and keeps its target's mode; the target is
        untouched. A directory there fails.
        """
        path = self.state / name
        data = (value + "\n").encode()
        try:
            mode = stat.S_IMODE(os.stat(path).st_mode)
        except FileNotFoundError:
            mode = None
        temporary = path.with_name(f".{path.name}.{os.urandom(4).hex()}")
        fd = os.open(temporary, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o666)
        try:
            try:
                if mode is not None:
                    os.fchmod(fd, mode)
                stream = os.fdopen(fd, "wb")
            except BaseException:
                os.close(fd)
                raise
            with stream:
                stream.write(data)
                stream.flush()
                durable_sync(stream.fileno(), "barrier")
            os.replace(temporary, path)
        except BaseException:
            temporary.unlink(missing_ok=True)
            raise
        directory = os.open(self.state, os.O_RDONLY | os.O_DIRECTORY)
        try:
            durable_sync(directory, "barrier")
        finally:
            os.close(directory)
        self.own_file(path)

    def keep_installed(self, name: str) -> bool:
        if self.installed(name):
            self.current(f"{name} is installed")
            return True
        return False

    def file_type(self, path: Path) -> str:
        if not self.which("file"):
            return ""
        result = self.run(["file", "-b", str(path)], capture=True)
        return result.stdout.strip() if result.returncode == 0 else ""

    def legacy_binary(self, name: str) -> bool:
        launcher = self.dest / name
        if launcher.is_symlink() or not launcher.is_file() or not (self.state / name).is_file():
            return False
        return self.file_type(launcher).startswith(("Mach-O ", "ELF "))

    def fetch(self, url: str, *, ranged: bool = False) -> tuple[bytes, dict[str, str]]:
        headers = {"User-Agent": "usr-sync"}
        token = self.env.get("GITHUB_TOKEN") or self.env.get("GH_TOKEN")
        if token and urlsplit(url).hostname == "api.github.com":
            headers["Authorization"] = f"Bearer {token}"
        if ranged:
            headers["Range"] = "bytes=0-0"
        request = Request(url, headers=headers)
        with urlopen(request, timeout=HTTP_TIMEOUT) as response:
            body = response.read(PROBE_BODY_BYTES) if ranged else response.read()
            return cast(bytes, body), {key: value for key, value in response.headers.items()}

    def effective_url(self, url: str) -> str:
        try:
            with urlopen(Request(url, headers={"User-Agent": "usr-sync"}), timeout=HTTP_TIMEOUT) as response:
                return str(response.geturl())
        except (URLError, OSError, ValueError):
            return ""

    def fetch_text(self, url: str) -> str:
        try:
            body, _ = self.fetch(url)
        except (URLError, OSError, ValueError):
            return ""
        return body.decode("utf-8", "replace")

    def download(self, url: str, target: Path) -> bool:
        try:
            body, _ = self.fetch(url)
        except (URLError, OSError, ValueError):
            return False
        Path(target).write_bytes(body)
        return True

    def fetch_pinned(self, item: buildlib.locks.Input, destination: Path) -> Path:
        return buildlib.locks.fetch_input(item, destination, timeout=HTTP_TIMEOUT)

    def download_text(self, url: str, target: Path) -> bool:
        try:
            body, _ = self.fetch(url)
        except (URLError, OSError, ValueError):
            return False
        Path(target).write_bytes(body)
        return True

    def mirror_script(self, tool: str, artifact_id: str) -> Path:
        with tempfile.NamedTemporaryFile(delete=False) as stream:
            archive_path = Path(stream.name)
        if not self.download(f"{MIRROR_BASE}/{artifact_id}.tar.xz", archive_path):
            archive_path.unlink(missing_ok=True)
            self.skip(tool, "the mirror installer is unavailable")
        if self.sha256_file(archive_path) != INSTALL_SCRIPT_MIRROR_SHA256[artifact_id]:
            archive_path.unlink(missing_ok=True)
            self.skip(tool, "the mirror installer checksum mismatch")
        member = self.tar_member(archive_path, "install.sh")
        archive_path.unlink(missing_ok=True)
        if member is None:
            self.skip(tool, "the mirror installer archive is missing install.sh")
        fd, path = tempfile.mkstemp(prefix=f"{tool}.install.")
        with os.fdopen(fd, "wb") as stream:
            stream.write(member)
        return Path(path)

    def asset_id(self, url: str) -> str:
        try:
            _, headers = self.fetch(url, ranged=True)
        except (URLError, OSError, ValueError):
            return ""
        for key, value in headers.items():
            if key.lower() == "etag":
                return value.strip()
        return ""

    def available_archive(self, base: str, stem: str, legacy: str) -> str:
        """The release's `stem.tar.xz`, else its pre-tar.xz `stem.<legacy>`, else ""."""
        return next((name for name in (f"{stem}.tar.xz", f"{stem}.{legacy}") if self.asset_id(f"{base}/{name}")), "")

    def release_tags(self, feed_url: str, *, prefix: str = "", exclude_prefix: str = "") -> list[str]:
        text = self.fetch_text(feed_url)
        found: list[tuple[str, str]] = []
        for entry in _ENTRY.findall(text):
            updated_match = _UPDATED.search(entry)
            tag_match = _TAG_LINK.search(entry)
            if not updated_match or not tag_match:
                continue
            tag = tag_match.group(1)
            if prefix and not tag.startswith(prefix):
                continue
            if exclude_prefix and tag.startswith(exclude_prefix):
                continue
            found.append((updated_match.group(1), tag))
        found.sort(key=lambda item: item[0], reverse=True)
        return [tag for _, tag in found]

    def latest_tag(self, feed_url: str, *, prefix: str = "", exclude_prefix: str = "") -> str:
        tags = self.release_tags(feed_url, prefix=prefix, exclude_prefix=exclude_prefix)
        return tags[0] if tags else ""

    def _release_listing(self, base: str, product: str, triple: str, version: str = "") -> tuple[str, str, str, str] | None:
        version_re = re.escape(version) if version else r"[0-9][^\s/]*"
        pattern = re.compile(rf"{re.escape(product)}-({version_re})-{re.escape(triple)}\.(?:tar\.xz|zip)")
        sums = self.fetch_text(f"{base}/SHA256SUMS")
        matched: list[tuple[re.Match[str], str]] = []
        for line in sums.splitlines():
            fields = line.split()
            if len(fields) != 2:
                continue
            match = pattern.fullmatch(fields[1])
            if match is not None:
                matched.append((match, fields[1]))
        if len(matched) != 1:
            return None
        match, asset = matched[0]
        return asset, cast(str, match.group(1)), self.sums_for(sums, asset), sums

    def check_release_manifest(self, tool: str, base: str, tag: str, product: str, triple: str,
                               version: str, asset: str, sums: str) -> None:
        manifest_name = f"{product}-{version}-{triple}.manifest.json"
        expected = self.sums_for(sums, manifest_name)
        body = b""
        try:
            body, _ = self.fetch(f"{base}/{manifest_name}")
            manifest = json.loads(body)
        except (URLError, OSError, ValueError):
            manifest = None
        if (len(expected) != 64 or hashlib.sha256(body).hexdigest() != expected
                or not isinstance(manifest, dict)):
            self.skip(tool, f"{tag} {manifest_name} is missing or does not match SHA256SUMS")
        if (manifest.get("schema_version") != 1 or manifest.get("product") != product
                or manifest.get("version") != version or manifest.get("target") != triple
                or manifest.get("source_revision") != tag[len("release-"):]):
            self.skip(tool, f"{tag} {manifest_name} does not describe {asset}")

    def release_asset(self, tool: str, base: str, tag: str, product: str, triple: str,
                      version: str = "") -> tuple[str, str, str] | None:
        listing = self._release_listing(base, product, triple, version)
        if listing is None:
            return None
        asset, found, expected, sums = listing
        self.check_release_manifest(tool, base, tag, product, triple, found, asset, sums)
        return asset, found, expected

    def build_release(self, repo: str, product: str, triple: str) -> tuple[str, str, str, str, str] | None:
        for tag in self.release_tags(f"https://github.com/{repo}/releases.atom", prefix="release-")[:BUILD_RELEASE_CANDIDATES]:
            base = f"https://github.com/{repo}/releases/download/{tag}"
            listing = self._release_listing(base, product, triple)
            if listing is not None:
                asset, found, expected, sums = listing
                return tag, asset, found, base, sums
        return None

    @staticmethod
    def sha256_file(path: Path) -> str:
        return ctrs_release.sha256_file(path)

    def sums_for(self, sums_text: str, asset: str) -> str:
        return ctrs_release.sums_for(sums_text, asset)

    @staticmethod
    def archive_paths_bad(names: list[str]) -> bool:
        for name in names:
            if name.startswith("/") or ".." in name.split("/"):
                return True
        return False

    def zip_names(self, path: Path) -> list[str] | None:
        try:
            with zipfile.ZipFile(path) as archive:
                return archive.namelist()
        except (zipfile.BadZipFile, OSError):
            return None

    def zip_member(self, path: Path, member: str) -> bytes | None:
        return ctrs_release.zip_member(path, member)

    def archive_member(self, path: Path, asset: str, member: str) -> bytes | None:
        return self.tar_member(path, member) if asset.endswith(".tar.xz") else self.zip_member(path, member)

    def tar_names(self, path: Path) -> list[str] | None:
        try:
            with tarfile.open(path, "r:*") as archive:
                return archive.getnames()
        except (tarfile.TarError, OSError):
            return None

    def tar_member(self, path: Path, member: str) -> bytes | None:
        try:
            with tarfile.open(path, "r:*") as archive:
                extracted = archive.extractfile(member)
                return extracted.read() if extracted is not None else None
        except (KeyError, tarfile.TarError, OSError):
            return None

    def tar_members(self, path: Path) -> list[tarfile.TarInfo] | None:
        try:
            with tarfile.open(path, "r:*") as archive:
                return archive.getmembers()
        except (tarfile.TarError, OSError):
            return None

    @staticmethod
    def extract_archive(path: Path, target: Path, *, strip: int = 0) -> bool:
        try:
            buildlib.archive.extract(path, target)
        except (buildlib.archive.ArchiveError, OSError):
            return False
        if strip:
            staged = Path(target)
            children = list(staged.iterdir())
            if len(children) != 1:
                return False
            top = children[0]
            if not top.is_dir():
                return False
            for child in list(top.iterdir()):
                os.replace(child, staged / child.name)
            top.rmdir()
        return True

    def install_binary(self, name: str, staged: Path, record: str) -> None:
        if self.os_name == "darwin":
            self.run(["xattr", "-d", "com.apple.quarantine", str(staged)])
            self.run(["codesign", "-fs", "-", str(staged)], check=True)
        staged.chmod(staged.stat().st_mode | 0o111)
        os.replace(staged, self.dest / name)
        discard_temporaries(self.dest, name)
        self.own_file(self.dest / name)
        self.write_state(name, record)
        self.changed = True
        self.ok(f"Installed {self.dest / name}")

    def link_symlink(self, link: Path, target: str) -> None:
        discard_temporaries(link.parent, link.name)
        fd, tmp = tempfile.mkstemp(prefix=f".{link.name}.", dir=link.parent)
        os.close(fd)
        os.unlink(tmp)
        try:
            os.symlink(target, tmp)
            os.replace(tmp, link)
        finally:
            if os.path.lexists(tmp):
                os.unlink(tmp)
        self.own_file(link)

    def switch_symlink(self, target: Path, link: Path) -> bool:
        discard_temporaries(link.parent, link.name)
        fd, tmp = tempfile.mkstemp(prefix=f".{link.name}.", dir=link.parent)
        os.close(fd)
        os.unlink(tmp)
        try:
            os.symlink(str(target), tmp)
            os.replace(tmp, link)
        except OSError:
            if os.path.lexists(tmp):
                os.unlink(tmp)
            return False
        return True

    def stage_file(self, directory: Path, prefix: str) -> Path:
        fd, path = tempfile.mkstemp(prefix=prefix, dir=directory)
        os.close(fd)
        return Path(path)

    def stage_dir(self, parent: Path, prefix: str) -> Path:
        return Path(tempfile.mkdtemp(prefix=prefix, dir=parent))

    def node_meets_minimum(self) -> bool:
        if not self.which("node"):
            return False
        result = self.run(["node", "-p", "process.versions.node"], capture=True)
        return result.returncode == 0 and version_at_least(result.stdout.strip(), NODE_MINIMUM)

    def npm_view(self, spec: str) -> str:
        if not self.which("npm"):
            return ""
        result = self.run(["npm", "view", spec, "version"], capture=True)
        return result.stdout.strip() if result.returncode == 0 else ""

    def npm_install(self, prefix: Path, spec: str, *flags: str) -> bool:
        result = self.run(["npm", "install", "--global", *flags, "--prefix", str(prefix), spec])
        return result.returncode == 0

    def valid_version(self, version: str) -> bool:
        return re.match(r"^\d+\.\d+\.\d+([.-][A-Za-z0-9.-]+)?$", version) is not None

    def buildlib_triple(self) -> str:
        triples = {("darwin", "aarch64"): "aarch64-apple-darwin",
                   ("linux", "x86_64"): "x86_64-unknown-linux-musl",
                   ("linux", "aarch64"): "aarch64-unknown-linux-musl"}
        return triples.get((self.os_name, self.arch), "")

    def buildlib_lock_path(self) -> Path:
        return Path(self.env.get("USR_BUILDLIB_LOCK") or BUILDLIB_LOCK)

    def buildlib_record(self, tool: str, triple: str) -> str:
        try:
            document = json.loads(self.buildlib_lock_path().read_text())
        except (OSError, ValueError):
            return ""
        assets = document.get("tools", {}).get(tool, {}).get("assets", {})
        pin = assets.get(triple)
        value = pin.get("sha256", "") if isinstance(pin, dict) else ""
        return value if isinstance(value, str) else ""

    def locked_asset(self, tool: str, triple: str) -> tuple[str, str, str, int] | None:
        try:
            entry = json.loads(self.buildlib_lock_path().read_text())["tools"][tool]
            tag, asset = entry["tag"], entry["assets"][triple]
            name, sha256, size = asset["name"], asset["sha256"], asset["size"]
        except (OSError, ValueError, KeyError, TypeError):
            return None
        if isinstance(tag, str) and isinstance(name, str) and isinstance(sha256, str) and tag and name and sha256 \
                and type(size) is int and size > 0:
            return tag, name, sha256, size
        return None

    def locked_activation(self, tool: str) -> LockedActivation | None:
        commands = {name: LockedActivation(name, name, (name,), "") for name in ("fd", "rg", "ast-grep", "bun", "jaq", "mold")}
        return {
            **commands,
            "python3": LockedActivation("cpython", "python3", ("python3", "python3.15"), "python3.15"),
            "git": LockedActivation("git", "git", tuple(GIT_COMMANDS), "", self.git_home),
            "gluon": LockedActivation("gluon", "gluon", tuple(GLUON_COMMANDS), "", self.gluon_home),
        }.get(tool)

    def observe_locked(self, tool: str) -> LockedObservation | None:
        activation = self.locked_activation(tool)
        if activation is None:
            return None
        runnable = all(os.access(self.dest / name, os.X_OK) for name in activation.launchers)
        kept = "usable" if runnable else "missing"
        triple = self.buildlib_triple()
        record = self.buildlib_record(activation.lock_tool, triple) if triple else ""
        if not record:
            where = triple or f"{self.os_name}/{self.arch}"
            return LockedObservation(tool, kept, f"tools.lock.json has no {activation.lock_tool} asset for {where}")
        try:
            lock = buildlib.tools.load_lock(self.buildlib_lock_path())
        except buildlib.locks.LockError as error:
            return LockedObservation(tool, kept, f"invalid tools.lock.json: {error}", record)
        try:
            bindir: Path | None = Path(buildlib.tools.cached(lock, activation.lock_tool, self.buildlib_cache, target=triple))
        except buildlib.tools.ToolError:
            bindir = None
        if bindir is not None and self._state_text(activation.state) == record and all(
                (self.dest / name).is_symlink() and os.readlink(self.dest / name) == want
                for name, want in activation.targets(bindir).items()) and (
                activation.home is None or (activation.home / "current").is_symlink()
                and os.readlink(activation.home / "current") == str(self.buildlib_payload(bindir))):
            return LockedObservation(tool, "current", f"{tool} {record[:12]} is current", record, bindir)
        if runnable:
            detail = f"keeps the installed {tool}; the locked {record[:12]} is not selected yet"
        else:
            detail = "missing " + ", ".join(name for name in activation.launchers if not os.access(self.dest / name, os.X_OK))
        return LockedObservation(tool, kept, detail, record, bindir)

    def buildlib_bins(self, tool: str) -> tuple[Path, str] | None:
        """Install the locked release behind sync tool `tool` through buildlib; return (bin dir, record)."""
        activation = self.locked_activation(tool)
        assert activation is not None, tool
        lock_tool = activation.lock_tool
        triple = self.buildlib_triple()
        if not triple:
            self.skip(tool, f"no buildlib target for {self.os_name}/{self.arch}")
        record = self.buildlib_record(lock_tool, triple)
        if not record:
            self.skip(tool, f"tools.lock.json has no {lock_tool} asset for {triple}")
        try:
            lock = buildlib.tools.load_lock(self.buildlib_lock_path())
            bindir = Path(buildlib.tools.install(lock, lock_tool, self.buildlib_cache, target=triple))
        except Exception as exc:
            reason = str(exc) or type(exc).__name__
            observed = self.observe_locked(tool)
            if observed is not None and observed.state != "missing":
                self.warn(f"Warning: keeping installed {lock_tool} ({reason}; will retry next run)")
                return None
            self.skip(lock_tool, f"buildlib install failed: {reason}")
        return bindir, record

    @staticmethod
    def buildlib_payload(bindir: Path) -> Path:
        return bindir.parent if bindir.name == "bin" else bindir

    def install_buildlib_command(self, tool: str) -> None:
        got = self.buildlib_bins(tool)
        if got is None:
            return
        activation = self.locked_activation(tool)
        assert activation is not None, tool
        command, state = activation.launchers[0], activation.state
        bindir, record = got
        payload = self.buildlib_payload(bindir)
        target = bindir / command
        launcher = self.dest / command
        observed = self.observe_locked(tool)
        if observed is not None and observed.state == "current" and target.is_file():
            self.own_dir(payload)
            self.own_file(launcher)
            self.own_file(self.state / state)
            self.current(f"{command} is current")
            return
        if not target.is_file():
            self.skip(tool, f"the buildlib payload has no {command}")
        self.link_symlink(launcher, str(target))
        self.write_state(state, record)
        self.own_dir(payload)
        self.changed = True
        self.ok(f"Installed {launcher}")

    def install_buildlib_bundle(self, tool: str, *, ok_message: str = "", install_message: str = "",
                                on_current: Callable[[], object] | None = None) -> None:
        got = self.buildlib_bins(tool)
        if got is None:
            return
        activation = self.locked_activation(tool)
        assert activation is not None and activation.home is not None, tool
        home, commands, state = activation.home, activation.launchers, activation.state
        bindir, record = got
        payload = self.buildlib_payload(bindir)
        if not all((bindir / command).exists() or (bindir / command).is_symlink()
                   for command in commands):
            self.skip(tool, f"the buildlib payload is missing the {tool} bundle")
        current = home / "current"
        wants = activation.targets(bindir)
        for command in commands:
            launcher = self.dest / command
            if launcher.exists() or launcher.is_symlink():
                have = os.readlink(launcher) if launcher.is_symlink() else ""
                if not have.startswith(str(current) + os.sep) \
                        and not have.startswith(str(home / "releases") + os.sep):
                    self.skip(tool, f"{launcher} is not a dl-managed symlink")
        observed = self.observe_locked(tool)
        if observed is not None and observed.state == "current":
            self.own_dir(payload)
            self.own_file(current)
            self.own_file(self.state / state)
            for command in commands:
                self.own_file(self.dest / command)
            if on_current is not None:
                on_current()
            self.current(ok_message or f"{tool} is current")
            return
        if home.is_symlink() or (home.exists() and not home.is_dir()):
            self.skip(tool, f"{home} is not a directory")
        self.own_missing_dirs(home)
        home.mkdir(parents=True, exist_ok=True)
        if not self.switch_symlink(payload, current):
            self.skip(tool, f"could not switch {current}")
        self.own_file(current)
        for command in commands:
            self.link_symlink(self.dest / command, wants[command])
        legacy = home / "releases"
        if legacy.is_dir() and not legacy.is_symlink():
            shutil.rmtree(legacy, ignore_errors=True)
            self.removed.add(legacy)
            self.changed = True
        self.own_dir(payload)
        self.write_state(state, record)
        self.changed = True
        self.ok(install_message or f"Installed {self.dest}/{commands[0]}")
        if on_current is not None:
            on_current()

    def install_sha_prerelease(self, tool: str, repo: str, install_name: str,
                               platforms: tuple[tuple[str, str], ...] | None = None) -> None:
        supported = platforms or (("darwin", "aarch64"), ("linux", "x86_64"), ("linux", "aarch64"))
        if (self.os_name, self.arch) not in supported:
            self.skip(tool, f"no release for {self.os_name}/{self.arch}")
            return
        tag = self.latest_tag(f"https://github.com/{repo}/releases.atom", prefix="release-")
        if not re.fullmatch(r"release-[0-9a-f]{40}", tag):
            self.unchecked(tool, "no valid release-<sha> prerelease found")
            return
        asset = (f"{tool}-{self.arch}-apple-darwin" if self.os_name == "darwin"
                 else f"{tool}-{self.arch}-unknown-linux-musl-static")
        base = f"https://github.com/{repo}/releases/download/{tag}"
        archive_asset = self.available_archive(base, asset, "zip")
        record = f"{tag}:{self.asset_id(f'{base}/{archive_asset}')}" if archive_asset else ""
        if not record or not record.split(":", 1)[1]:
            self.unchecked(tool, f"{base}/{asset} archive is unreachable")
            return
        if self.is_current(install_name, record):
            self.current(f"{install_name} is current ({tag})")
            return
        sums_path = Path(tempfile.mkstemp()[1])
        if not self.download(f"{base}/SHA256SUMS", sums_path):
            sums_path.unlink(missing_ok=True)
            self.skip(tool, "SHA256SUMS download failed")
        expected = self.sums_for(sums_path.read_text(), archive_asset)
        sums_path.unlink(missing_ok=True)
        if len(expected) != 64:
            self.skip(tool, f"{archive_asset} is not listed in SHA256SUMS")
        with tempfile.NamedTemporaryFile(delete=False) as stream:
            archive_path = Path(stream.name)
        if not self.download(f"{base}/{archive_asset}", archive_path):
            archive_path.unlink(missing_ok=True)
            self.skip(tool, f"{archive_asset} download failed")
        if self.sha256_file(archive_path) != expected:
            archive_path.unlink(missing_ok=True)
            self.skip(tool, "release checksum mismatch")
        member = self.archive_member(archive_path, archive_asset, asset)
        archive_path.unlink(missing_ok=True)
        if member is None:
            self.skip(tool, f"{archive_asset} does not contain {asset}")
        staged = self.stage_file(self.dest, f".{install_name}.")
        staged.write_bytes(member)
        self.install_binary(install_name, staged, record)

    def install_release(self, prog: str) -> None:
        owners = {
            **{name: "laputa-systems" for name in
               ("e", "fz", "fastermod", "tm", "srv", "diff-pretty", "vault", "rage", "stuff")},
            **{name: "joshuarli" for name in ("ish", "mactop", "view", "gh", "syncthing", "slsk")},
            "bylaws": "joshuarli",
            "shuck": "joshuarli",
        }
        if prog not in owners:
            self.skip(prog, "unknown tool")
        owner = owners[prog]
        repo = {"bylaws": "swift-bylaws", "shuck": "shck"}.get(prog, prog)
        install_name = "shellcheck" if prog == "shuck" else prog
        tag_prefix = "release-" if prog in ("vault", "syncthing", "shuck") else ""
        tag = self.latest_tag(f"https://github.com/{owner}/{repo}/releases.atom", prefix=tag_prefix)
        if not tag:
            self.unchecked(prog, "no release found")
            return
        if self.os_name == "linux" and prog in ("ish", "rage", "slsk", "shuck"):
            artifact_target = f"{self.arch}-unknown-linux-musl-static"
        elif self.os_name == "linux" and prog in (
                "e", "fz", "fastermod", "tm", "srv", "diff-pretty",
                "vault", "syncthing", "stuff", "gh"):
            artifact_target = f"{self.arch}-unknown-linux-musl"
        elif self.os_name == "linux":
            self.skip(prog, "no linux musl release is published")
        else:
            artifact_target = f"{self.arch}-apple-darwin"
        asset_base = f"{prog}-{artifact_target}"
        if prog == "stuff":
            self._install_raw_release(prog, install_name, owner, repo, tag, asset_base)
            return
        candidates = [asset_base]
        if self.os_name == "linux" and artifact_target.endswith("musl") \
                and prog not in ("ish", "slsk", "shuck"):
            candidates.append(asset_base + "-static")
        asset = ""
        url = ""
        record = ""
        for candidate in candidates:
            for extension in ("tar.xz", "zip"):
                candidate_url = f"https://github.com/{owner}/{repo}/releases/download/{tag}/{candidate}.{extension}"
                candidate_id = self.asset_id(candidate_url)
                if candidate_id:
                    asset, url, record = candidate, candidate_url, candidate_id
                    break
            if asset:
                break
        if not asset:
            self.unchecked(prog, f"{asset_base} archive is not available in {tag}")
            return
        asset_inner = prog if prog == "bylaws" else asset
        if self.is_current(install_name, record):
            self.current(f"{install_name} is current ({tag})")
            return
        self.fetch_msg(f"Downloading {url.rsplit(chr(47), 1)[-1]} ...")
        with tempfile.NamedTemporaryFile(delete=False) as stream:
            archive_path = Path(stream.name)
        if not self.download(url, archive_path):
            archive_path.unlink(missing_ok=True)
            self.skip(prog, f"{url.rsplit(chr(47), 1)[-1]} is not available in {tag}")
        staged = self.stage_file(self.dest, f".{install_name}.")
        member = self.archive_member(archive_path, url, asset_inner)
        archive_path.unlink(missing_ok=True)
        if member is None:
            staged.unlink(missing_ok=True)
            self.skip(prog, f"{url.rsplit(chr(47), 1)[-1]} does not contain {asset_inner}")
        staged.write_bytes(member)
        self.install_binary(install_name, staged, record)
        if prog == "rage":
            rage_keygen = self.dest / "rage-keygen"
            if rage_keygen.is_symlink() or rage_keygen.exists():
                rage_keygen.unlink()
            rage_keygen.symlink_to("rage")
            self.own_file(rage_keygen)

    def _install_raw_release(self, prog: str, install_name: str, owner: str, repo: str,
                             tag: str, asset: str) -> None:
        base = f"https://github.com/{owner}/{repo}/releases/download/{tag}"
        url = f"{base}/{asset}"
        record = self.asset_id(url)
        if not record:
            self.unchecked(prog, f"{asset} is not available in {tag}")
            return
        if self.is_current(install_name, record):
            self.current(f"{install_name} is current ({tag})")
            return
        self.fetch_msg(f"Downloading {asset} ...")
        staged = self.stage_file(self.dest, f".{install_name}.")
        if not self.download(url, staged):
            staged.unlink(missing_ok=True)
            self.skip(prog, f"{asset} is not available in {tag}")
        sums_path = Path(tempfile.mkstemp()[1])
        if not self.download(f"{base}/SHA256SUMS", sums_path):
            staged.unlink(missing_ok=True)
            sums_path.unlink(missing_ok=True)
            self.skip(prog, "SHA256SUMS download failed")
        expected = self.sums_for(sums_path.read_text(), asset)
        sums_path.unlink(missing_ok=True)
        if len(expected) != 64:
            staged.unlink(missing_ok=True)
            self.skip(prog, f"{asset} is not listed in SHA256SUMS")
        if self.sha256_file(staged) != expected:
            staged.unlink(missing_ok=True)
            self.skip(prog, f"{asset} checksum mismatch")
        self.install_binary(install_name, staged, record)

    def install_zzz(self) -> None:
        if (self.os_name, self.arch) not in (("linux", "x86_64"), ("linux", "aarch64")):
            self.skip("zzz", "only Linux x86_64 and aarch64 musl static releases are published")
        tag = self.latest_tag("https://github.com/laputa-systems/zzz/releases.atom", prefix="release-")
        if not tag:
            self.unchecked("zzz", "no release found")
            return
        asset = f"zzz-linux-musl-static-{self.arch}"
        base = f"https://github.com/laputa-systems/zzz/releases/download/{tag}"
        archive_asset = self.available_archive(base, asset, "zip")
        if not archive_asset:
            self.unchecked("zzz", f"{asset} archive is unavailable")
            return
        record = self.asset_id(f"{base}/{archive_asset}")
        if self.is_current("zzz", record):
            self.current(f"zzz is current ({tag})")
            return
        sums = self.fetch_text(f"{base}/SHA256SUMS")
        expected = self.sums_for(sums, archive_asset)
        if len(expected) != 64:
            self.skip("zzz", f"{archive_asset} is not listed in SHA256SUMS")
        with tempfile.NamedTemporaryFile(delete=False) as stream:
            archive_path = Path(stream.name)
        if not self.download(f"{base}/{archive_asset}", archive_path):
            archive_path.unlink(missing_ok=True)
            self.skip("zzz", f"{archive_asset} download failed")
        if self.sha256_file(archive_path) != expected:
            archive_path.unlink(missing_ok=True)
            self.skip("zzz", "release checksum mismatch")
        member = self.archive_member(archive_path, archive_asset, asset)
        archive_path.unlink(missing_ok=True)
        if member is None:
            self.skip("zzz", f"{archive_asset} does not contain {asset}")
        staged = self.stage_file(self.dest, ".zzz.")
        staged.write_bytes(member)
        self.install_binary("zzz", staged, record)

    def install_fd_or_rg(self, prog: str) -> None:
        self.install_buildlib_command(prog)

    def install_mold(self) -> None:
        if (self.os_name, self.arch) not in (("linux", "x86_64"), ("linux", "aarch64")):
            self.skip("mold", "only x86_64 and aarch64 Linux are published")
        self.install_buildlib_command("mold")
        if not (self.dest / "mold").is_symlink():
            return
        ld_mold = self.dest / "ld.mold"
        if ld_mold.is_symlink() or ld_mold.exists():
            ld_mold.unlink()
        ld_mold.symlink_to("mold")
        self.own_file(ld_mold)
        self.changed = True

    def install_jaq(self) -> None:
        self.install_buildlib_command("jaq")

    def usr_hook_payload(self, record: str) -> Path:
        return self.buildlib_cache / "usr-hook" / record

    def usr_hook_problem(self, program: Path) -> str:
        try:
            result = subprocess.run([str(program), "--version"], capture_output=True, text=True, timeout=10,
                                    stdin=subprocess.DEVNULL, env={"PATH": self._path, "HOME": str(self.home)})
        except (OSError, subprocess.SubprocessError) as error:
            return f"cannot run {program}: {type(error).__name__}: {error}"
        if result.returncode != 0:
            return f"{program} --version exited {result.returncode}"
        if re.fullmatch(r"usr-hook \S+\n", result.stdout) is None:
            return f"{program} --version printed {result.stdout[:60]!r}"
        return ""

    def owns_usr_hook_launcher(self, launcher: Path) -> bool:
        try:
            target = launcher.readlink()
        except OSError:
            return False
        record = target.parent.name
        return bool(usr_hook_release.SHA256.fullmatch(record)
                    and target == self.usr_hook_payload(record) / "usr-hook")

    def observe_usr_hook(self) -> LockedObservation:
        """What sync finds for usr-hook, without network access; a binary that cannot run is never current."""
        launcher = self.dest / "usr-hook"
        pin, problem = usr_hook_release.read_pin(usr_hook_release.pin_path(self.env))
        if os.path.lexists(launcher):
            if not self.owns_usr_hook_launcher(launcher):
                return LockedObservation("usr-hook", "missing", f"{launcher} is not a sync-managed symlink")
            broken = self.usr_hook_problem(launcher)
            if broken:
                return LockedObservation("usr-hook", "missing", f"installed usr-hook cannot run ({broken}); hooks fail until it is repaired or removed")
        kept = "usable" if os.path.lexists(launcher) else "missing"
        if problem:
            return LockedObservation("usr-hook", kept, f"invalid usr-hook pin: {problem}")
        if pin is None:
            if kept == "usable" or self._state_text("usr-hook"):
                return LockedObservation("usr-hook", kept, "a usr-hook release is installed but none is pinned; sync apply removes it")
            return LockedObservation("usr-hook", "current", "no usr-hook release is pinned; hooks run the Python reference")
        triple = self.buildlib_triple()
        asset = pin["assets"].get(triple)
        if asset is None:
            return LockedObservation("usr-hook", kept, f"the usr-hook pin has no asset for {triple or f'{self.os_name}/{self.arch}'}")
        record = asset["sha256"]
        target = self.usr_hook_payload(record) / "usr-hook"
        if self._state_text("usr-hook") == record and target.is_file() and launcher.is_symlink() \
                and os.readlink(launcher) == str(target):
            return LockedObservation("usr-hook", "current", f"usr-hook {record[:12]} is current", record, target.parent)
        detail = (f"keeps the installed usr-hook; the pinned {record[:12]} is not selected yet" if kept == "usable"
                  else "missing usr-hook")
        return LockedObservation("usr-hook", kept, detail, record)

    def usr_hook_launchers(self) -> tuple[str, ...]:
        pin, _ = usr_hook_release.read_pin(usr_hook_release.pin_path(self.env))
        return ("usr-hook",) if pin is not None else ()

    def retire_usr_hook(self) -> None:
        """Remove an earlier pinned install once the pin is gone, so hooks fall back to the reference."""
        launcher = self.dest / "usr-hook"
        state = self.state / "usr-hook"
        cache = self.buildlib_cache / "usr-hook"
        if os.path.lexists(launcher):
            if not self.owns_usr_hook_launcher(launcher):
                return
            active = launcher.readlink().parent
            launcher.unlink()
            self.removed.add(launcher)
            self.ok(f"Removed {launcher}")
        else:
            record = self._state_text("usr-hook")
            if not record:
                return
            active = self.usr_hook_payload(record)
            self.ok(f"Removed the usr-hook record {state}")
        state.unlink(missing_ok=True)
        self.removed.add(state)
        if cache.is_dir() and not cache.is_symlink():
            self.retire_usr_hook_payloads(cache, active)
        self.changed = True

    def retire_usr_hook_payloads(self, cache: Path, active: Path) -> None:
        ownership = self.ownership_file()
        try:
            proofs = read_manifest(ownership)
        except (OSError, ValueError) as error:
            self.warn(f"Warning: keeping usr-hook cache; cannot read ownership: {error}")
            return
        for payload in cache.iterdir():
            if not usr_hook_release.SHA256.fullmatch(payload.name) or payload.is_symlink() or not payload.is_dir():
                continue
            try:
                program = payload / "usr-hook"
                notices = payload / usr_hook_release.NOTICES
                if set(payload.iterdir()) - {notices} != {program} or program.is_symlink() or not program.is_file() \
                        or notices.is_symlink() or (notices.exists() and not notices.is_file()):
                    continue
                proof = proofs.get(str(payload))
                if proof is not None:
                    if proof != {"kind": "D", "fingerprint": fingerprint(payload, "D")}:
                        continue
                elif payload != active:
                    continue
                program.unlink()
                if notices.exists():
                    notices.unlink()
                payload.rmdir()
            except (OSError, ValueError) as error:
                self.warn(f"Warning: cannot retire {payload}: {error}")
                continue
            self.removed.add(payload)
        if not any(cache.iterdir()):
            cache.rmdir()

    def usr_hook_stage(self, pin: dict[str, Any], triple: str, record: str) -> Path:
        asset = pin["assets"][triple]
        cache = self.buildlib_cache / "usr-hook"
        cache.mkdir(parents=True, exist_ok=True)
        staging = self.stage_dir(cache, ".stage.")
        try:
            archive = staging / asset["name"]
            self.fetch_msg(f"Downloading {asset['name']} ({pin['tag']}) ...")
            try:
                self.fetch_pinned(buildlib.locks.Input(
                    name=asset["name"], version=pin["tag"], sha256=record,
                    urls=(usr_hook_release.release_url(pin["tag"], asset["name"]),), size=asset["size"]), archive)
            except buildlib.locks.FetchError as error:
                raise InstallError(f"download failed: {error}") from error
            member = asset["name"].removesuffix(".tar.xz")
            names = self.tar_names(archive)
            if names is None or sorted(names) != sorted([member, usr_hook_release.NOTICES]):
                raise InstallError(f"{asset['name']} must contain exactly {member} and {usr_hook_release.NOTICES}")
            tree = staging / "tree"
            tree.mkdir()
            if not self.extract_archive(archive, tree):
                raise InstallError(f"{asset['name']} could not be extracted")
            program = tree / member
            if program.is_symlink() or not program.is_file():
                raise InstallError(f"{asset['name']} does not hold a regular file {member}")
            notices = tree / usr_hook_release.NOTICES
            if notices.is_symlink() or not notices.is_file():
                raise InstallError(f"{asset['name']} does not hold a regular file {usr_hook_release.NOTICES}")
            program = program.replace(tree / "usr-hook")
            program.chmod(0o755)
            problem = self.usr_hook_problem(program)
            if problem:
                raise InstallError(f"the release binary does not run: {problem}")
            final = cache / record
            if final.is_dir() and not final.is_symlink():
                shutil.rmtree(final)
            elif os.path.lexists(final):
                final.unlink()
            os.replace(tree, final)
            return final
        finally:
            shutil.rmtree(staging, ignore_errors=True)

    def install_usr_hook(self) -> None:
        pin, problem = usr_hook_release.read_pin(usr_hook_release.pin_path(self.env))
        if problem:
            self.skip("usr-hook", problem)
        launcher = self.dest / "usr-hook"
        if os.path.lexists(launcher) and not self.owns_usr_hook_launcher(launcher):
            self.skip("usr-hook", f"{launcher} is not a sync-managed symlink")
        if pin is None:
            self.retire_usr_hook()
            self.note("Skipping usr-hook: no release is pinned in tools/sync/usr-hook.pin.json; hooks run the Python reference")
            return
        triple = self.buildlib_triple()
        if triple not in pin["assets"]:
            self.skip("usr-hook", f"{pin['tag']} pins no asset for {triple or f'{self.os_name}/{self.arch}'}")
        record = pin["assets"][triple]["sha256"]
        observed = self.observe_usr_hook()
        payload = self.usr_hook_payload(record)
        if observed.state == "current":
            self.own_dir(payload)
            self.own_file(launcher)
            self.own_file(self.state / "usr-hook")
            self.current(f"usr-hook is current ({pin['tag']})")
            return
        try:
            if not (payload / "usr-hook").is_file() or self.usr_hook_problem(payload / "usr-hook"):
                payload = self.usr_hook_stage(pin, triple, record)
        except InstallError as error:
            if observed.state == "usable":
                self.warn(f"Warning: keeping installed usr-hook ({error}; will retry next run)")
                return
            self.skip("usr-hook", str(error))
        self.link_symlink(launcher, str(payload / "usr-hook"))
        self.write_state("usr-hook", record)
        self.own_dir(payload)
        self.changed = True
        self.ok(f"Installed {launcher} ({pin['tag']})")

    def install_cargo_llvm_cov(self) -> None:
        name = "cargo-llvm-cov"
        version = CARGO_LLVM_COV_VERSION
        release = CARGO_LLVM_COV_RELEASES.get((self.os_name, self.arch))
        if not release:
            self.skip(name, f"no release binary for {self.os_name}/{self.arch}")
        target, expected = release
        asset = f"{name}-{target}.tar.gz"
        url = f"https://github.com/{CARGO_LLVM_COV_REPO}/releases/download/v{version}/{asset}"
        if self.is_current(name, version):
            self.current(f"{name} is current ({version})")
            return
        self.fetch_msg(f"Downloading {asset} ...")
        with tempfile.NamedTemporaryFile(delete=False) as stream:
            archive_path = Path(stream.name)
        try:
            if not self.download(url, archive_path):
                self.skip(name, f"{asset} download failed")
            if self.sha256_file(archive_path) != expected:
                self.skip(name, f"{asset} checksum mismatch")
            member = self.tar_member(archive_path, name)
            if member is None:
                self.skip(name, f"{asset} does not contain {name}")
        finally:
            archive_path.unlink(missing_ok=True)
        staged = self.stage_file(self.dest, f".{name}.")
        staged.write_bytes(member)
        self.install_binary(name, staged, version)

    def install_uv(self) -> None:
        with _UV_INSTALL_LOCK:
            self._install_uv()

    def _install_uv(self) -> None:
        if (self.os_name, self.arch) == ("darwin", "aarch64"):
            target = "aarch64-apple-darwin"
        elif (self.os_name, self.arch) in (("linux", "x86_64"), ("linux", "aarch64")):
            target = f"{self.arch}-unknown-linux-musl"
        else:
            self.skip("uv", f"no upstream release for {self.os_name}/{self.arch}")
        tag = self.latest_tag("https://github.com/astral-sh/uv/releases.atom")
        if not tag:
            self.unchecked("uv", "no release found")
            return
        asset = f"uv-{target}"
        url = f"https://github.com/astral-sh/uv/releases/download/{tag}/{asset}.tar.gz"
        record = self.asset_id(url)
        if not record:
            self.unchecked("uv", f"{asset}.tar.gz is not available in {tag}")
            return
        if self.is_current("uv", record) and self.is_current("uvx", record):
            self.current(f"uv is current ({tag})")
            return
        self.fetch_msg(f"Downloading {asset}.tar.gz ...")
        with tempfile.NamedTemporaryFile(delete=False) as stream:
            archive_path = Path(stream.name)
        if not self.download(url, archive_path):
            archive_path.unlink(missing_ok=True)
            self.skip("uv", "download failed")
        sums_path = Path(tempfile.mkstemp()[1])
        if not self.download(url + ".sha256", sums_path):
            archive_path.unlink(missing_ok=True)
            sums_path.unlink(missing_ok=True)
            self.skip("uv", "checksum download failed")
        expected = self.sums_for(sums_path.read_text(), f"{asset}.tar.gz")
        sums_path.unlink(missing_ok=True)
        if len(expected) != 64 or self.sha256_file(archive_path) != expected:
            archive_path.unlink(missing_ok=True)
            self.skip("uv", "checksum mismatch")
        for command in ("uv", "uvx"):
            staged = self.stage_file(self.dest, f".{command}.")
            member = self.tar_member(archive_path, f"{asset}/{command}")
            if member is None:
                archive_path.unlink(missing_ok=True)
                staged.unlink(missing_ok=True)
                self.skip("uv", f"{asset}.tar.gz does not contain {command}")
            staged.write_bytes(member)
            self.install_binary(command, staged, record)
        archive_path.unlink(missing_ok=True)

    def install_fx(self) -> None:
        try:
            self._install_fx_binary()
        finally:
            if (self.dest / "fx").is_file():
                self.apply_fx_settings()

    def apply_fx_settings(self) -> None:
        """Merge the tracked preferences into ~/.fx/settings.json as a regular file.

        fx reads its settings only from a regular file in a folder it owns, never through a symlink, so the file is
        written in place rather than linked. Keys fx saved itself are kept; tracked top-level keys win, and tracked
        objects such as `models` are merged one level deep."""
        desired = json.loads(FX_SETTINGS.read_text())
        folder = self.home / ".fx"
        path = folder / "settings.json"
        folder.mkdir(mode=0o700, exist_ok=True)
        current: dict[str, Any] = {}
        if path.is_symlink():
            path.unlink()
        elif path.is_file():
            try:
                current = json.loads(path.read_text() or "{}")
            except json.JSONDecodeError:
                self.warn(f"Warning: {path} is not valid JSON; fx settings left unchanged")
                return
        merged = dict(current)
        for key, value in desired.items():
            if isinstance(value, dict) and isinstance(current.get(key), dict):
                merged[key] = {**current[key], **value}
            else:
                merged[key] = value
        if path.is_file() and merged == current:
            return
        staged = path.with_name(f".settings.json.{os.getpid()}")
        staged.write_text(json.dumps(merged, indent=2) + "\n")
        staged.chmod(0o600)
        os.replace(staged, path)
        self.changed = True
        self.ok(f"Wrote {path}")

    def _install_fx_binary(self) -> None:
        platforms = {("darwin", "aarch64"): "macos-aarch64",
                     ("linux", "aarch64"): "linux-aarch64", ("linux", "x86_64"): "linux-x86_64"}
        if (self.os_name, self.arch) not in platforms:
            self.skip("fx", f"no upstream binary for {self.os_name}/{self.arch}")
        fx_platform = platforms[(self.os_name, self.arch)]
        fx = self.dest / "fx"
        if fx.exists() or fx.is_symlink():
            if fx.is_symlink() or not fx.is_file() or not (self.state / "fx").is_file():
                self.skip("fx", f"{fx} already exists outside dl management")
        tag = self.latest_tag("https://github.com/vercel-labs/fx/releases.atom")
        if not tag:
            self.unchecked("fx", "no release found")
            return
        asset = f"fx-{fx_platform}.tar.gz"
        base = f"https://github.com/vercel-labs/fx/releases/download/{tag}"
        sums_path = Path(tempfile.mkstemp()[1])
        if not self.download(f"{base}/{asset}.sha256", sums_path):
            sums_path.unlink(missing_ok=True)
            self.unchecked("fx", f"{asset}.sha256 is unavailable")
            return
        expected = sums_path.read_text().split()[0] if sums_path.read_text().split() else ""
        sums_path.unlink(missing_ok=True)
        if len(expected) != 64 or re.search(r"[^0-9a-fA-F]", expected):
            self.unchecked("fx", f"{asset}.sha256 is invalid")
            return
        record = f"{tag}:{expected}"
        if self.is_current("fx", record):
            self.current(f"fx is current ({tag})")
            return
        self.fetch_msg(f"Downloading fx {tag} ({fx_platform}) ...")
        with tempfile.NamedTemporaryFile(delete=False) as stream:
            archive_path = Path(stream.name)
        if not self.download(f"{base}/{asset}", archive_path):
            archive_path.unlink(missing_ok=True)
            self.skip("fx", f"{asset} download failed")
        if self.sha256_file(archive_path) != expected:
            archive_path.unlink(missing_ok=True)
            self.skip("fx", f"{asset} checksum mismatch")
        names = self.tar_names(archive_path)
        if names is None or names.count("fx") != 1:
            archive_path.unlink(missing_ok=True)
            self.skip("fx", f"{asset} does not contain exactly one fx binary")
        staged = self.stage_file(self.dest, ".fx.")
        member = self.tar_member(archive_path, "fx")
        archive_path.unlink(missing_ok=True)
        if not member:
            staged.unlink(missing_ok=True)
            self.skip("fx", f"{asset} could not extract fx")
        staged.write_bytes(member)
        if self.os_name == "darwin" and self.run(["codesign", "--verify", "--strict", str(staged)]).returncode:
            staged.unlink(missing_ok=True)
            self.skip("fx", f"{asset} signature verification failed")
        staged.chmod(staged.stat().st_mode | 0o111)
        os.replace(staged, fx)
        self.own_file(fx)
        self.write_state("fx", record)
        self.changed = True
        self.ok(f"Installed {self.dest}/fx ({tag})")

    def _install_python_build(self, tool: str, root: Path, triples: dict[tuple[str, str], str],
                              inner: str, links: list[tuple[str, str]],
                              *, release: tuple[str, str, dict[str, tuple[str, str, int | None]]],
                              run_staged: bool = False,
                              manifest: Callable[[], None] | None = None,
                              release_suffix: bool = False, strip_top: str = "",
                              validate_bundle: Callable[[Path], Any] | None = None,
                              activate_bundle: Callable[[Path, Any, bool], None] | None = None,
                              cached_bundle: Callable[[Path], bool] | None = None) -> None:
        if (self.os_name, self.arch) not in triples:
            self.skip(tool, f"no {tool} release for {self.os_name}/{self.arch}")
        triple = triples[(self.os_name, self.arch)]
        tag, repo, assets = release
        found = assets.get(triple)
        if not found or len(found[1]) != 64:
            self.unchecked(tool, f"{repo} {tag} has no {triple} artifact")
            return
        asset_name, expected, size = found
        asset_url = f"https://github.com/{repo}/releases/download/{tag}/" + asset_name.replace("+", "%2B")
        record = expected
        if activate_bundle is None and self.is_current(tool, record):
            self.current(f"{tool} is current ({tag})")
            return
        if manifest is not None:
            manifest()
        release_dir = root / (f"{tag}-{triple}" if release_suffix else tag)
        if release_dir.exists() or release_dir.is_symlink():
            if activate_bundle is not None:
                if release_dir.is_symlink() or cached_bundle is None or not cached_bundle(release_dir):
                    self.skip(tool, f"{release_dir} is not a verified cached release")
                assert validate_bundle is not None
                activate_bundle(release_dir, validate_bundle(release_dir), True)
                return
            existing = release_dir / inner
            smoke = ([str(existing), "-c", PYTHON_SMOKE] if tool == "python3"
                     else [str(existing), "--version"])
            if existing.is_file() and os.access(existing, os.X_OK) \
                    and self.run(smoke, capture=True).returncode == 0:
                for link_name, inner_name in links:
                    self.link_symlink(self.dest / link_name, str(release_dir / inner_name))
                self.write_state(tool, record)
                self.changed = True
                self.ok(f"Installed {self.dest}/{tool}")
                return
            self.skip(tool, f"{release_dir} already exists")
        self.fetch_msg(f"Downloading {tool} {tag} ({triple}) ...")
        with tempfile.NamedTemporaryFile(delete=False) as stream:
            archive_path = Path(stream.name)
        try:
            self.fetch_pinned(buildlib.locks.Input(
                name=asset_name, version=tag, sha256=expected, urls=(asset_url,), size=size), archive_path)
        except buildlib.locks.FetchError as error:
            archive_path.unlink(missing_ok=True)
            self.skip(tool, f"download failed: {error}")
        names = self.tar_names(archive_path)
        if names is None or self.archive_paths_bad(names) or (strip_top and any(
                name.rstrip("/") != strip_top and not name.startswith(strip_top + "/") for name in names)):
            archive_path.unlink(missing_ok=True)
            self.skip(tool, "archive contains an invalid path")
        self.own_missing_dirs(root)
        root.mkdir(parents=True, exist_ok=True)
        staged_bundle = self.stage_dir(root, f".{tool}.")
        if not self.extract_archive(archive_path, staged_bundle, strip=int(bool(strip_top))):
            archive_path.unlink(missing_ok=True)
            shutil.rmtree(staged_bundle, ignore_errors=True)
            self.skip(tool, "archive could not be extracted")
        archive_path.unlink(missing_ok=True)
        if activate_bundle is not None:
            try:
                assert validate_bundle is not None
                metadata = validate_bundle(staged_bundle)
                os.replace(staged_bundle, release_dir)
                activate_bundle(release_dir, metadata, False)
            finally:
                shutil.rmtree(staged_bundle, ignore_errors=True)
            return
        inner_path = staged_bundle / inner
        if not inner_path.is_file() or not os.access(inner_path, os.X_OK):
            self.skip(tool, f"archive is missing {inner}")
        if run_staged and self.run([str(inner_path), "--version"], capture=True).returncode:
            self.skip(tool, "staged node binary does not run")
        if tool == "python3" and self.run(
                [str(inner_path), "-c", PYTHON_SMOKE], capture=True).returncode:
            self.skip(tool, "staged python failed its sqlite3/ssl/subprocess smoke test (built for a newer OS?)")
        os.replace(staged_bundle, release_dir)
        self.own_dir(release_dir)
        for link_name, inner_name in links:
            self.link_symlink(self.dest / link_name, str(release_dir / inner_name))
        self.write_state(tool, record)
        self.changed = True
        self.ok(f"Installed {self.dest}/{tool}")

    def install_python3(self) -> None:
        triple = self.buildlib_triple()
        if not triple:
            self.skip("python3", f"no python-build release for {self.os_name}/{self.arch}")
        got = self.buildlib_bins("python3")
        if got is None:
            return
        bindir, record = got
        payload = self.buildlib_payload(bindir)
        interpreter = bindir / "python3.15"
        if not interpreter.is_file():
            self.skip("python3", "the cpython payload has no bin/python3.15")
        if self.run([str(interpreter), "-c", PYTHON_SMOKE], capture=True).returncode:
            self.skip("python3", "the cpython interpreter failed its sqlite3/ssl/subprocess smoke test (built for a newer OS?)")
        links = {name: str(interpreter) for name in ("python3", "python3.15")}
        observed = self.observe_locked("python3")
        if observed is not None and observed.state == "current":
            self.own_dir(payload)
            for name in links:
                self.own_file(self.dest / name)
            self.own_file(self.state / "python3")
            self.current("python3 is current")
            return
        for name in ("python3", "python3.15"):
            self.link_symlink(self.dest / name, str(interpreter))
        self.write_state("python3", record)
        self.own_dir(payload)
        self.changed = True
        self.ok(f"Installed {self.dest}/python3")

    def install_nodebuild(self) -> None:
        triples = {("darwin", "aarch64"): "aarch64-apple-darwin",
                   ("linux", "x86_64"): "x86_64-unknown-linux-musl"}
        if (self.os_name, self.arch) not in triples:
            self.skip("node-build", f"no node-build release for {self.os_name}/{self.arch}")
        triple = triples[(self.os_name, self.arch)]
        found = self.build_release(NODE_BUILD_REPO, "node", triple)
        if found is None:
            self.unchecked("node-build", "no release found")
            return
        tag, asset, version, base, sums = found
        expected = self.sums_for(sums, asset)
        self._install_python_build(
            "node-build", self.node_build_root, triples, "node/bin/node",
            [("node-build", "node/bin/node")],
            release=(tag, NODE_BUILD_REPO, {triple: (asset, expected, None)}), run_staged=True,
            manifest=lambda: self.check_release_manifest("node-build", base, tag, "node", triple, version, asset, sums))

    def install_zig(self) -> None:
        triples = {("darwin", "aarch64"): "aarch64-apple-darwin",
                   ("linux", "x86_64"): "x86_64-unknown-linux-musl",
                   ("linux", "aarch64"): "aarch64-unknown-linux-musl"}
        if (self.os_name, self.arch) not in triples:
            self.skip("zig", f"no zig release for {self.os_name}/{self.arch}")
        triple = triples[(self.os_name, self.arch)]
        home = self.zig_home
        releases = home / "releases"
        current = home / "current"
        launcher = self.dest / "zig"
        state_path = self.state / "zig"
        if state_path.is_symlink():
            self.skip("zig", f"{state_path} is not a managed state file")
        for path in (home, releases):
            if path.is_symlink() or (path.exists() and not path.is_dir()):
                self.skip("zig", f"{path} is not a managed directory")
        if launcher.exists() or launcher.is_symlink():
            if not launcher.is_symlink() or os.readlink(launcher) != str(current / "bin/zig") \
                    or not (self.state / "zig").is_file():
                self.skip("zig", f"{launcher} is not a managed launcher")
        if current.exists() or current.is_symlink():
            if not current.is_symlink() or not Path(os.readlink(current)).is_absolute() \
                    or Path(os.readlink(current)).parent != releases or not (self.state / "zig").is_file():
                self.skip("zig", f"{current} is not a managed release link")
        pin = self.locked_asset("zig", triple)
        if pin is None:
            self.skip("zig", f"tools.lock.json has no zig asset for {triple}")
        tag, asset, pinned, size = pin
        if not re.fullmatch(r"release-[0-9a-f]{40}", tag) or asset != f"zig-0.17.1-{triple}.tar.xz":
            self.skip("zig", "invalid release tag or asset in tools.lock.json")
        base = f"https://github.com/laputa-systems/zig-build/releases/download/{tag}"
        listing = self._release_listing(base, "zig", triple, "0.17.1")
        if listing is None:
            self.unchecked("zig", f"{tag} lists no zig asset for {triple}")
            return
        listed, version, expected, sums = listing
        if listed != asset or expected != pinned:
            self.skip("zig", f"{tag} SHA256SUMS differs from tools.lock.json")
        receipt = releases / f".{tag}-{triple}.json"
        release_dir = releases / f"{tag}-{triple}"
        if (receipt.exists() or receipt.is_symlink()) and not release_dir.exists():
            self.skip("zig", f"{receipt} already exists")

        def validate(bundle: Path) -> dict[str, Any]:
            binary = bundle / "bin/zig"
            identity_path = bundle / "share/zig-build/identity.json"
            try:
                body = identity_path.read_bytes()
                identity = json.loads(body)
                upstream, downstream, llvm = identity["upstream"], identity["downstream"], identity["llvm"]
                valid = (identity["schema_version"] == 1 and upstream["version"] == "0.17.1"
                         and downstream["dirty"] is False
                         and llvm["repository"] == "laputa-systems/llvm-prebuilt-musl"
                         and binary.is_file() and not binary.is_symlink() and os.access(binary, os.X_OK)
                         and identity["compiler_sha256"] == self.sha256_file(binary)
                         and all(isinstance(value, str) and value for value in
                                 (upstream["revision"], downstream["revision"], llvm["source_revision"]))
                         and (llvm["release_tag"] is None or isinstance(llvm["release_tag"], str)))
                metadata = {"release_tag": tag, "asset": asset, "sha256": expected,
                            "identity_sha256": hashlib.sha256(body).hexdigest(),
                            "upstream_revision": upstream["revision"], "downstream_revision": downstream["revision"],
                            "llvm_source_revision": llvm["source_revision"], "llvm_release_tag": llvm["release_tag"]}
            except (OSError, ValueError, TypeError, KeyError):
                self.skip("zig", "invalid identity.json")
            if not valid or not (bundle / "lib").is_dir():
                self.skip("zig", "invalid identity.json or toolchain")
            try:
                version_result = self.run([str(binary), "version"], capture=True)
                help_result = self.run([str(binary), "--help"], capture=True)
                if version_result.returncode or version_result.stdout != "0.17.1\n" \
                        or help_result.returncode or "Maintained by Joshua Li: https://github.com/laputa-systems/zig-build" not in help_result.stdout.splitlines():
                    self.skip("zig", "staged version or help smoke failed")
                with tempfile.TemporaryDirectory(prefix=".zig-smoke-", dir=bundle) as tmp:
                    scratch = Path(tmp)
                    source = scratch / "hello.zig"
                    source.write_text('const std = @import("std"); pub fn main() void { std.debug.print("zig-smoke-ok", .{}); }\n')
                    result = self.run([str(binary), "run", str(source), "--cache-dir", str(scratch / "cache"),
                                       "--global-cache-dir", str(scratch / "global-cache")], capture=True)
                    if result.returncode or "zig-smoke-ok" not in result.stdout + result.stderr:
                        self.skip("zig", "staged compile/run smoke failed")
            except OSError as exc:
                self.skip("zig", f"staged smoke failed: {exc}")
            return metadata

        def cached(bundle: Path) -> bool:
            try:
                data = json.loads(receipt.read_text())
                if receipt.is_symlink() or data["sha256"] != expected \
                        or data["fingerprint"] != fingerprint(bundle, "D"):
                    return False
                owned = self.ownership_file()
                if manifest_path(owned).exists():
                    proofs = read_manifest(owned)
                    for path, kind in ((bundle, "D"), (receipt, "F")):
                        if proofs.get(str(path)) != {"kind": kind, "fingerprint": fingerprint(path, kind)}:
                            return False
                return True
            except (OSError, ValueError, KeyError, TypeError):
                return False

        def activate(bundle: Path, metadata: dict[str, Any], reused: bool) -> None:
            state = json.dumps(metadata, sort_keys=True)
            if reused and self._state_text("zig") == state and current.is_symlink() \
                    and os.readlink(current) == str(bundle) and launcher.is_symlink() \
                    and os.readlink(launcher) == str(current / "bin/zig"):
                self.current(f"zig is current ({tag})")
                return
            if not reused:
                with receipt.open("x") as stream:
                    json.dump({"sha256": expected, "fingerprint": fingerprint(bundle, "D")}, stream)
                    stream.write("\n")
            self.own_dir(bundle)
            self.own_file(receipt)
            if not launcher.is_symlink():
                self.link_symlink(launcher, str(current / "bin/zig"))
            else:
                self.own_file(launcher)
            if not self.switch_symlink(bundle, current):
                self.skip("zig", f"could not switch {current}")
            self.own_file(current)
            self.write_state("zig", state)
            self.changed = True
            self.ok(f"Installed {launcher} ({tag})")

        self._install_python_build(
            "zig", releases, triples, "bin/zig", [], release=(tag, "laputa-systems/zig-build", {triple: (asset, expected, size)}),
            manifest=lambda: self.check_release_manifest("zig", base, tag, "zig", triple, version, asset, sums),
            release_suffix=True, strip_top=f"zig-0.17.1-{triple}", validate_bundle=validate,
            activate_bundle=activate, cached_bundle=cached)

    def _npm_tool(self, tool: str, root: Path, package: str, bin_name: str, *,
                  extra: tuple[str, ...] = (), fetch_msg: str = "", no_release: str = "") -> None:
        if not self.which("npm"):
            self.unchecked(tool, "npm is required")
            return
        if not self.node_meets_minimum():
            self.unchecked(tool, f"Node.js {NODE_MINIMUM} or newer is required")
            return
        version = self.npm_view(f"{package}@latest")
        if not self.valid_version(version):
            self.unchecked(tool, no_release or "no npm release found")
            return
        launcher = self.dest / bin_name
        if launcher.exists() or launcher.is_symlink():
            actual = os.readlink(launcher) if launcher.is_symlink() else ""
            if actual != str(root / "bin" / bin_name) or not (self.state / tool).is_file():
                self.skip(tool, f"{launcher} already exists outside dl management")
        if root.exists() or root.is_symlink():
            if root.is_symlink() or not root.is_dir() or not (self.state / tool).is_file():
                self.skip(tool, f"{root} already exists without dl install records")
        if self._state_text(tool) == version and (root / "bin" / bin_name).is_file() \
                and os.access(root / "bin" / bin_name, os.X_OK) \
                and launcher.is_symlink() and os.readlink(launcher) == str(root / "bin" / bin_name):
            self.own_dir(root)
            self.own_file(launcher)
            self.own_file(self.state / tool)
            self.current(f"{tool} is current ({version})")
            return
        self.own_missing_dirs(root.parent)
        root.parent.mkdir(parents=True, exist_ok=True)
        prefix = root
        staged = None
        if not root.is_dir():
            staged = self.stage_dir(root.parent, f"{root.name}.")
            prefix = staged
        self.fetch_msg(fetch_msg or f"Installing {tool} ({version}) ...")
        if not self.npm_install(prefix, f"{package}@{version}", *extra):
            if staged is not None:
                shutil.rmtree(staged, ignore_errors=True)
            self.unchecked(tool, "npm install failed")
            return
        binary = prefix / "bin" / bin_name
        if not binary.is_file() or not os.access(binary, os.X_OK):
            if staged is not None:
                shutil.rmtree(staged, ignore_errors=True)
            self.skip(tool, f"npm did not install {binary}")
        if staged is not None:
            if root.exists() or root.is_symlink():
                shutil.rmtree(staged, ignore_errors=True)
                self.skip(tool, f"{root} appeared during install")
            os.replace(staged, root)
        self.own_dir(root)
        self.link_symlink(launcher, str(root / "bin" / bin_name))
        self.write_state(tool, version)
        if tool == "cmd":
            self.ok(f"Installed {self.dest}/cmd")
        elif tool == "cf":
            self.ok(f"Installed {self.dest}/cf ({version})")
        elif tool == "pi":
            self.ok(f"Installed {self.dest}/pi")
        else:
            self.ok(f"Installed {self.dest}/{bin_name} ({version})")
        self.changed = True

    def install_cmd(self) -> None:
        self._npm_tool("cmd", self.cmd_root, "command-code", "cmd",
                       fetch_msg="Installing Command Code ...")

    def install_pnpm(self) -> None:
        """Install the standalone pnpm release binary; no npm or Node.js is needed."""
        assets = {("darwin", "aarch64"): "pnpm-darwin-arm64.tar.gz",
                  ("linux", "x86_64"): "pnpm-linux-x64-musl.tar.gz",
                  ("linux", "aarch64"): "pnpm-linux-arm64-musl.tar.gz"}
        if (self.os_name, self.arch) not in assets:
            self.skip("pnpm", f"no standalone pnpm binary for {self.os_name}/{self.arch}")
        asset = assets[(self.os_name, self.arch)]
        metadata: str | bytes | None = self.env.get("USR_PNPM_RELEASE_METADATA")
        if metadata is None:
            try:
                metadata, _ = self.fetch("https://api.github.com/repos/pnpm/pnpm/releases/latest")
            except (OSError, ValueError) as error:
                self.unchecked("pnpm", f"cannot fetch pnpm release metadata: {error}")
                return
        try:
            release = json.loads(metadata)
            tag = release["tag_name"]
            if not isinstance(tag, str) or not re.fullmatch(r"v\d+\.\d+\.\d+", tag):
                raise ValueError("invalid stable release tag")
            entry = next((item for item in release["assets"] if item["name"] == asset), {})
            algorithm, _, expected = (entry.get("digest") or "").partition(":")
        except (ValueError, KeyError, TypeError, AttributeError):
            self.unchecked("pnpm", "invalid pnpm release metadata")
            return
        if not entry:
            self.unchecked("pnpm", f"no {asset} in pnpm {tag}")
            return
        if algorithm != "sha256" or not re.fullmatch(r"[0-9a-f]{64}", expected):
            self.unchecked("pnpm", f"the latest pnpm release has no usable SHA-256 for {asset}")
            return
        version = tag[1:]
        record = f"{tag}:{expected}"
        launcher = self.dest / "pnpm"
        root = self.pnpm_root
        releases = root / "releases"
        release_dir = releases / f"{tag}-{expected[:12]}"
        binary = release_dir / "pnpm"
        link = root / "bin" / "pnpm"
        target = str(link)
        if (self._state_text("pnpm") == record and launcher.is_symlink()
                and os.readlink(launcher) == target and link.is_symlink()
                and os.readlink(link) == str(binary) and binary.is_file()):
            self.own_dir(root)
            self.own_file(launcher)
            self.own_file(self.state / "pnpm")
            self.remove_npm_pnpm()
            self.current(f"pnpm is current ({version})")
            return
        if launcher.exists() or launcher.is_symlink():
            if not launcher.is_symlink() or os.readlink(launcher) not in (
                    target, str(self.pnpm_npm_root / "bin/pnpm")):
                self.skip("pnpm", f"{launcher} already exists outside dl management")
        if root.is_symlink() or (root.exists() and (not root.is_dir() or not (self.state / "pnpm").is_file())):
            self.skip("pnpm", f"{root} already exists without dl install records")
        if releases.is_symlink() or (releases.exists() and not releases.is_dir()):
            self.skip("pnpm", f"{releases} is not a directory")
        if release_dir.exists() or release_dir.is_symlink():
            self.skip("pnpm", f"{release_dir} already exists; refusing to overwrite it")

        self.own_missing_dirs(root.parent)
        root.parent.mkdir(parents=True, exist_ok=True)
        staged = self.stage_dir(root.parent, ".pnpm.")
        try:
            archive = self.stage_file(staged, "archive.")
            self.fetch_msg(f"Downloading pnpm {version} ({asset}) ...")
            url = f"https://github.com/pnpm/pnpm/releases/download/{tag}/{asset}"
            if not self.download(url, archive):
                self.skip("pnpm", f"{asset} download failed")
            if self.sha256_file(archive) != expected:
                self.skip("pnpm", f"{asset} checksum mismatch")
            unpacked = staged / "payload"
            if not self.extract_archive(archive, unpacked):
                self.skip("pnpm", f"{asset} could not be extracted")
            archive.unlink()
            staged_binary = unpacked / "pnpm"
            if not staged_binary.is_file():
                self.skip("pnpm", f"{asset} does not contain a pnpm binary")
            if self.os_name == "darwin":
                self.run(["xattr", "-d", "com.apple.quarantine", str(staged_binary)])
                self.run(["codesign", "-fs", "-", str(staged_binary)], check=True)
            staged_binary.chmod(0o755)
            probe = self.run([str(staged_binary), "--version"], capture=True)
            if probe.returncode or probe.stdout.strip() != version:
                self.skip("pnpm", f"{asset} does not report version {version}")
            root.mkdir(parents=True, exist_ok=True)
            releases.mkdir(parents=True, exist_ok=True)
            os.replace(unpacked, release_dir)
        finally:
            if staged.exists():
                shutil.rmtree(staged, ignore_errors=True)
        self.own_dir(root)
        link.parent.mkdir(parents=True, exist_ok=True)
        self.link_symlink(link, str(binary))
        self.link_symlink(launcher, target)
        self.write_state("pnpm", record)
        self.changed = True
        self.remove_npm_pnpm()
        self.ok(f"Installed pnpm {version} ({tag})")

    def remove_npm_pnpm(self) -> None:
        """Remove the npm prefix earlier syncs installed, once the standalone binary owns the launcher."""
        root = self.pnpm_npm_root
        if root.is_symlink() or not root.is_dir() or not (root / "lib/node_modules/pnpm").is_dir():
            return
        if set(path.name for path in root.iterdir()) - {"bin", "lib", "etc"}:
            self.warn(f"Warning: leaving {root}; it holds files the npm install did not create")
            return
        shutil.rmtree(root)
        self.removed.add(root)
        self.ok(f"Removed the previous npm install at {root}")

    def install_cf(self) -> None:
        self._npm_tool("cf", self.cf_root, "cf", "cf", extra=("--ignore-scripts",),
                       fetch_msg="Installing Cloudflare cf ...", no_release="could not resolve the latest cf version")

    @staticmethod
    def unpack_agent_browser_skills(archive_path: Path, release_root: Path) -> bool:
        """Extract only npm's skill markdown/resources, never scripts or dependencies."""
        required = ("core", "webmcp-gen", "modern-web-guidance")
        count = total = 0
        try:
            with tarfile.open(archive_path, "r:gz") as archive:
                for member in archive:
                    parts = member.name.split("/")
                    if member.name.startswith("/") or ".." in parts:
                        return False
                    if len(parts) < 3 or parts[0] != "package" or parts[1] not in ("skill-data", "skills"):
                        continue
                    if member.isdir():
                        continue
                    if not member.isfile() or len(parts) < 4 or member.size > 2 * 1024 * 1024:
                        return False
                    count += 1
                    total += member.size
                    if count > 500 or total > 16 * 1024 * 1024:
                        return False
                    source = archive.extractfile(member)
                    if source is None:
                        return False
                    target = release_root.joinpath(*parts[1:])
                    target.parent.mkdir(parents=True, exist_ok=True)
                    with source, target.open("wb") as output:
                        shutil.copyfileobj(source, output)
        except (tarfile.TarError, OSError, ValueError):
            return False
        return all((release_root / "skill-data" / name / "SKILL.md").is_file() for name in required)

    def install_agent_browser(self) -> None:
        """Install the newest native binary plus version-matched skills, without Node."""
        assets = {("darwin", "aarch64"): "agent-browser-darwin-arm64",
                  ("linux", "x86_64"): "agent-browser-linux-musl-x64",
                  ("linux", "aarch64"): "agent-browser-linux-musl-arm64"}
        if (self.os_name, self.arch) not in assets:
            self.skip("agent-browser", f"no upstream binary for {self.os_name}/{self.arch}")
        asset = assets[(self.os_name, self.arch)]
        launcher = self.dest / "agent-browser"
        home = self.agent_browser_native_root
        current = home / "current"
        target = str(current / "bin/agent-browser")
        state_file = self.state / "agent-browser"
        if launcher.exists() or launcher.is_symlink():
            if not state_file.is_file():
                self.skip("agent-browser", f"{launcher} already exists outside dl management")
            if launcher.is_symlink():
                permitted = {target, str(self.agent_browser_root / "bin/agent-browser")}
                if os.readlink(launcher) not in permitted:
                    self.skip("agent-browser", f"{launcher} is not a recognized managed link")
            elif not launcher.is_file():
                self.skip("agent-browser", f"{launcher} is not a managed file")
        if home.is_symlink() or (home.exists() and (not home.is_dir() or not state_file.is_file())):
            self.skip("agent-browser", f"{home} already exists outside dl management")
        if current.exists() and not current.is_symlink():
            self.skip("agent-browser", f"{current} is not a managed link")

        try:
            release = json.loads(self.fetch_text("https://api.github.com/repos/vercel-labs/agent-browser/releases/latest"))
            tag = release["tag_name"]
            entry = next(item for item in release["assets"] if item["name"] == asset)
            algorithm, _, expected = (entry.get("digest") or "").partition(":")
        except (ValueError, KeyError, TypeError, StopIteration):
            self.unchecked("agent-browser", f"no {asset} in the latest release")
            return
        if (algorithm != "sha256" or not re.fullmatch(r"[0-9a-f]{64}", expected)
                or not re.fullmatch(r"v\d+\.\d+\.\d+", tag)):
            self.unchecked("agent-browser", f"the latest release has no usable SHA-256 for {asset}")
            return
        if not version_at_least(tag[1:], "0.43.0"):
            self.unchecked("agent-browser", f"latest release {tag} is older than the required v0.43.0")
            return
        record = f"{tag}:{expected}"
        required = ("core", "webmcp-gen", "modern-web-guidance")
        releases = home / "releases"
        release_dir = releases / f"{tag}-{expected[:12]}"
        if (self._state_text("agent-browser") == record and launcher.is_symlink()
                and os.readlink(launcher) == target and current.is_symlink()
                and os.readlink(current) == str(release_dir)
                and (current / "bin/agent-browser").is_file()
                and all((current / "skill-data" / name / "SKILL.md").is_file() for name in required)):
            self.own_file(launcher)
            self.own_file(current)
            self.own_file(state_file)
            self.own_dir(release_dir)
            self.remove_npm_agent_browser()
            self.current(f"agent-browser is current ({tag}, with skills)")
            return

        if releases.is_symlink() or (releases.exists() and not releases.is_dir()):
            self.skip("agent-browser", f"{releases} is not a directory")
        if release_dir.exists() or release_dir.is_symlink():
            self.skip("agent-browser", f"{release_dir} already exists; refusing to overwrite it")
        self.own_missing_dirs(releases)
        releases.mkdir(parents=True, exist_ok=True)
        staged = self.stage_dir(releases, ".agent-browser.")
        try:
            binary = staged / "bin/agent-browser"
            binary.parent.mkdir(parents=True)
            self.fetch_msg(f"Downloading agent-browser {tag} ({asset}) ...")
            url = f"https://github.com/vercel-labs/agent-browser/releases/download/{tag}/{asset}"
            if not self.download(url, binary):
                self.skip("agent-browser", f"{asset} download failed")
            if self.sha256_file(binary) != expected:
                self.skip("agent-browser", f"{asset} checksum mismatch")
            binary.chmod(0o755)
            version = self.run([str(binary), "--version"], capture=True)
            if version.returncode or version.stdout.strip() != f"agent-browser {tag[1:]}":
                self.skip("agent-browser", f"{asset} does not report version {tag[1:]}")

            # npm distributes the version-matched skill-data files, not just the executable.
            # Use the tarball only as an authenticated archive; never invoke npm or postinstall.
            npm_version = tag[1:]
            npm_url = f"https://registry.npmjs.org/agent-browser/-/agent-browser-{npm_version}.tgz"
            try:
                metadata = json.loads(self.fetch_text(f"https://registry.npmjs.org/agent-browser/{npm_version}"))
                integrity = metadata["dist"]["integrity"]
                if metadata["version"] != npm_version or metadata["dist"]["tarball"] != npm_url:
                    raise ValueError("npm package version or URL mismatch")
                if not re.fullmatch(r"sha512-[A-Za-z0-9+/]+={0,2}", integrity):
                    raise ValueError("npm SHA-512 integrity is missing")
                expected_skills = base64.b64decode(integrity[7:], validate=True)
                if len(expected_skills) != 64:
                    raise ValueError("npm SHA-512 digest is invalid")
            except (ValueError, KeyError, TypeError, binascii.Error):
                self.skip("agent-browser", f"no trustworthy skill bundle for {tag}")
            archive = staged / ".skills.tgz"
            if not self.download(npm_url, archive):
                self.skip("agent-browser", f"{tag} skill bundle download failed")
            if hashlib.sha512(archive.read_bytes()).digest() != expected_skills:
                self.skip("agent-browser", f"{tag} skill bundle checksum mismatch")
            if not self.unpack_agent_browser_skills(archive, staged):
                self.skip("agent-browser", f"{tag} skill bundle is invalid")
            archive.unlink()
            for name in required:
                result = self.run([str(binary), "skills", "get", name], capture=True,
                                  extra_env={"AGENT_BROWSER_SKILLS_DIR": str(staged / "skill-data")})
                if result.returncode or f"name: {name}" not in result.stdout:
                    self.skip("agent-browser", f"{tag} does not load {name} from its bundle")
            if self.os_name == "darwin":
                self.run(["xattr", "-d", "com.apple.quarantine", str(binary)])
                self.run(["codesign", "-fs", "-", str(binary)], check=True)
            os.replace(staged, release_dir)
        finally:
            if staged.exists():
                shutil.rmtree(staged, ignore_errors=True)
        self.own_dir(release_dir)
        if not self.switch_symlink(release_dir, current):
            self.skip("agent-browser", f"could not switch {current}")
        self.own_file(current)
        self.link_symlink(launcher, target)
        self.write_state("agent-browser", record)
        self.changed = True
        self.remove_npm_agent_browser()
        self.ok(f"Installed agent-browser {tag} with verified skills")

    def remove_npm_agent_browser(self) -> None:
        """Remove the npm tree that earlier syncs installed, once the release binary replaces its launcher."""
        root = self.agent_browser_root
        if root.is_symlink() or not root.is_dir() or not (root / "lib/node_modules").is_dir():
            return
        if set(path.name for path in root.iterdir()) - {"bin", "lib", "etc"}:
            self.warn(f"Warning: leaving {root}; it holds files the npm install did not create")
            return
        shutil.rmtree(root)
        self.ok(f"Removed the previous npm install at {root}")

    def install_agent_desktop(self) -> None:
        """Install the macOS CLI and its signed helper together, without a runtime."""
        if (self.os_name, self.arch) != ("darwin", "aarch64"):
            self.skip("agent-desktop", f"desktop installation supports macOS 27+ arm64, not {self.os_name}/{self.arch}")
        if not version_at_least(platform.mac_ver()[0], "27.0"):
            self.skip("agent-desktop", "macOS 27 or newer is required")
        root = self.agent_desktop_root
        launcher = self.dest / "agent-desktop"
        current = root / "current"
        target = str(current / "bin/agent-desktop")
        state_file = self.state / "agent-desktop"
        if state_file.is_symlink() or (state_file.exists() and not state_file.is_file()):
            self.skip("agent-desktop", f"{state_file} is not a regular install record")
        if launcher.exists() or launcher.is_symlink():
            if not state_file.is_file() or not launcher.is_symlink() or os.readlink(launcher) != target:
                self.skip("agent-desktop", f"{launcher} already exists outside dl management")
        if root.is_symlink() or (root.exists() and (not root.is_dir() or not state_file.is_file())):
            self.skip("agent-desktop", f"{root} already exists outside dl management")
        if current.exists() and not current.is_symlink():
            self.skip("agent-desktop", f"{current} is not a managed link")
        managed = self.record_agent_desktop_install()
        try:
            release = json.loads(self.fetch_text("https://api.github.com/repos/vercel-labs/agent-desktop/releases/latest"))
            tag = release["tag_name"]
            if not isinstance(tag, str) or not re.fullmatch(r"v\d+\.\d+\.\d+", tag):
                raise ValueError("invalid stable release tag")
            asset = f"agent-desktop-{tag}-{self.arch}-apple-darwin.tar.gz"
            entry = next(item for item in release["assets"] if item["name"] == asset)
            algorithm, _, expected = (entry.get("digest") or "").partition(":")
            if algorithm != "sha256" or not re.fullmatch(r"[0-9a-f]{64}", expected):
                raise ValueError("missing SHA-256 digest")
        except (ValueError, KeyError, TypeError, AttributeError, StopIteration):
            self.unchecked("agent-desktop", "no stable macOS release with a usable SHA-256 digest")
            return
        if not version_at_least(tag[1:], "1.3.1"):
            self.unchecked("agent-desktop", f"latest release {tag} is older than the required v1.3.1")
            return
        record = f"{tag}:{expected}"
        if managed and self._state_text("agent-desktop") == record:
            self.current(f"agent-desktop is current ({tag}, with macOS helper)")
            return
        releases = root / "releases"
        release_dir = releases / f"{tag}-{expected[:12]}"
        if releases.is_symlink() or (releases.exists() and not releases.is_dir()):
            self.skip("agent-desktop", f"{releases} is not a directory")
        if release_dir.exists() or release_dir.is_symlink():
            self.skip("agent-desktop", f"{release_dir} already exists but is not a complete current install; "
                      "move it aside and rerun 'sh sync tools agent-desktop'")
        self.prepare_agent_desktop_directory(root.parent)
        staged = self.stage_dir(root.parent, ".agent-desktop.")
        try:
            archive = staged / "archive.tar.gz"
            self.fetch_msg(f"Downloading agent-desktop {tag} ({asset}) ...")
            url = f"https://github.com/vercel-labs/agent-desktop/releases/download/{tag}/{asset}"
            if not self.download(url, archive):
                self.skip("agent-desktop", f"{asset} download failed")
            if self.sha256_file(archive) != expected:
                self.skip("agent-desktop", f"{asset} checksum mismatch")
            names = {"agent-desktop", "agent-desktop-macos-helper"}
            members = self.tar_members(archive)
            if (members is None or len(members) != len(names)
                    or {member.name for member in members} != names
                    or not all(member.isfile() for member in members)):
                self.skip("agent-desktop", f"{asset} must contain the CLI and a regular macOS helper")
            payload = staged / "payload"
            payload.mkdir(mode=0o700)
            (payload / "bin").mkdir(mode=0o700)
            if not self.extract_archive(archive, payload / "bin"):
                self.skip("agent-desktop", f"{asset} could not be extracted")
            # Keep upstream code signatures intact. The helper rejects writable,
            # symlinked, or hardlinked files; both members stay real siblings.
            for name in names:
                (payload / "bin" / name).chmod(0o755)
            binary = payload / "bin/agent-desktop"
            problem = agent_desktop_bundle_problem(binary)
            if problem:
                self.skip("agent-desktop", problem)
            version = self.run([str(binary), "version"], capture=True)
            try:
                result = json.loads(version.stdout)
                valid = (version.returncode == 0 and result["ok"] is True
                         and result["data"]["version"] == tag[1:]
                         and result["data"]["os"] == "macos" and result["data"]["target"] == self.arch)
            except (ValueError, KeyError, TypeError):
                valid = False
            if not valid:
                self.skip("agent-desktop", f"{asset} does not report version {tag[1:]} for macos/{self.arch}")
            for name, canonical in (("desktop", "agent-desktop"), ("platform", "agent-desktop-macos")):
                skill = self.run([str(binary), "skills", "get", name], capture=True)
                try:
                    result = json.loads(skill.stdout)
                    valid = (skill.returncode == 0 and result["ok"] is True
                             and result["data"]["skill"] == canonical
                             and f"name: {canonical}\n" in result["data"]["content"])
                except (ValueError, KeyError, TypeError):
                    valid = False
                if not valid:
                    self.skip("agent-desktop", f"{tag} does not load its built-in {name} skill")
            self.prepare_agent_desktop_directory(releases)
            os.replace(payload, release_dir)
            problem = agent_desktop_bundle_problem(release_dir / "bin/agent-desktop")
            if problem:
                self.skip("agent-desktop", problem)
            self.activate_agent_desktop(release_dir, record)
        except BaseException:
            # Activation restores the old links/state before returning an error.
            # Retain a still-selected release if an external filesystem error
            # also prevented rollback; its recovery copies are reported below.
            if release_dir.is_dir() and not (current.is_symlink() and os.readlink(current) == str(release_dir)):
                shutil.rmtree(release_dir)
            for path in (releases, root):
                if ("E", path) in self.claims:
                    try:
                        path.rmdir()
                    except OSError:
                        pass
            raise
        finally:
            shutil.rmtree(staged, ignore_errors=True)
        self.record_agent_desktop_install()
        self.changed = True
        self.ok(f"Installed agent-desktop {tag} with macOS helper")
        self.warn("Warning: grant Accessibility and Screen Recording to the launching app in System Settings: "
                  "run agent-desktop permissions --guide")

    def prepare_agent_desktop_directory(self, directory: Path) -> None:
        for path in reversed((directory, *directory.parents)):
            if not path.exists() and not path.is_symlink():
                path.mkdir(mode=0o700)
                self.own_empty_dir(path)
            elif ("E", path) in self.claims and not path.is_symlink():
                # __init__ may have created HOME/.local under a permissive umask.
                # Tighten only directories this installer created, never user data.
                set_directory_mode(path, 0o700)
        problem = _agent_desktop_directory_problem(directory)
        if problem:
            self.skip("agent-desktop", problem)

    def activate_agent_desktop(self, release_dir: Path, record: str) -> None:
        current = self.agent_desktop_root / "current"
        launcher = self.dest / "agent-desktop"
        state_file = self.state / "agent-desktop"
        backups: list[tuple[Path, Path | None]] = []
        stages: list[Path] = []
        preserve_backups = False
        try:
            # Prepare same-filesystem recovery copies before publishing anything.
            for path in (current, launcher, state_file):
                stage = self.stage_dir(path.parent, ".agent-desktop-activate.")
                stages.append(stage)
                backup = stage / "previous"
                if path.is_symlink():
                    backup.symlink_to(os.readlink(path))
                elif path.exists():
                    shutil.copy2(path, backup)
                else:
                    backup = None
                backups.append((path, backup))
            try:
                if not self.switch_symlink(release_dir, current):
                    raise OSError(f"could not switch {current}")
                self.link_symlink(launcher, str(current / "bin/agent-desktop"))
                self.write_state("agent-desktop", record)
            except BaseException:
                errors = []
                for path, backup in reversed(backups):
                    try:
                        if backup is None:
                            path.unlink(missing_ok=True)
                        else:
                            os.replace(backup, path)
                    except OSError as error:
                        errors.append(f"{path}: {error}")
                if errors:
                    preserve_backups = True
                    raise InstallError("agent-desktop rollback failed: " + "; ".join(errors)
                                       + "; recovery copies retained in " + ", ".join(map(str, stages))) from None
                raise
        except OSError as error:
            self.skip("agent-desktop", f"activation failed; previous install restored: {error}")
        finally:
            if not preserve_backups:
                for stage in stages:
                    shutil.rmtree(stage, ignore_errors=True)

    def record_agent_desktop_install(self) -> bool:
        record = self._state_text("agent-desktop")
        if not re.fullmatch(r"v\d+\.\d+\.\d+:[0-9a-f]{64}", record):
            return False
        tag, digest = record.split(":")
        root = self.agent_desktop_root
        release = root / "releases" / f"{tag}-{digest[:12]}"
        current = root / "current"
        launcher = self.dest / "agent-desktop"
        if (any(path.is_symlink() for path in (root, root / "releases", release, release / "bin", release / "bin/agent-desktop"))
                or not current.is_symlink() or os.readlink(current) != str(release)
                or not launcher.is_symlink() or os.readlink(launcher) != str(current / "bin/agent-desktop")
                or agent_desktop_bundle_problem(release / "bin/agent-desktop") is not None):
            return False
        self.own_dir(release)
        for path in (launcher, current, self.state / "agent-desktop"):
            self.own_file(path)
        return True

    def install_pi(self) -> None:
        """Install the Pi CLI, SDK and extensions from the pinned pi-build release (no npm)."""
        if not self.node_meets_minimum():
            self.skip("pi", f"Node.js {NODE_MINIMUM} or newer is required")
        launcher = self.dest / "pi"
        target = str(self.pi_root / "current/bin/pi")
        legacy_target = str(self.pi_legacy_root / "bin/pi")
        if launcher.exists() or launcher.is_symlink():
            if not launcher.is_symlink() or os.readlink(launcher) not in (target, legacy_target) \
                    or not (self.state / "pi").is_file():
                self.skip("pi", f"{launcher} already exists outside dl management")
        cache = self.pi_cache
        pin_path = self.env.get("USR_PI_RUNTIME_PIN")
        if pin_path and not Path(pin_path).is_absolute():
            self.skip("pi", "USR_PI_RUNTIME_PIN must be absolute")
        pin = None
        try:
            pin = pi_release.load_pin(Path(pin_path)) if pin_path else pi_release.load_pin()
            key = pi_offline.platform_key()
            entry = pi_release.pin_entry(pin, key)
            wanted = f"release:{pin['builder_revision']}:{entry['sha256']}"
            unchanged = (self._state_text("pi") == wanted and launcher.is_symlink()
                         and os.readlink(launcher) == target
                         and pi_release.current(self.pi_root, pin, key) is not None)
            if not unchanged:
                self.own_missing_dirs(self.pi_root.parent)
                self.own_missing_dirs(cache.parent)
                self.fetch_msg(f"Installing Pi runtime {entry['archive']} from {pin['release_url']} ...")
                pi_release.install(self.pi_root, pin, key, cache)
        except URLError as exc:
            source = pin["release_url"] if pin is not None else str(pin_path or pi_release.PIN)
            self.skip("pi", f"cannot download the pinned Pi release from {source} "
                            f"({getattr(exc, 'reason', exc)}); the existing Pi installation is unchanged")
        except (pi_offline.OfflinePiError, OSError, ValueError) as exc:
            self.skip("pi", str(exc))
        self.own_dir(self.pi_root)
        if cache.is_dir() and not cache.is_symlink():
            self.own_dir(cache)
        if pi_offline.is_legacy_runtime(self.pi_legacy_root):
            self.own_dir(self.pi_legacy_root)
        if unchanged:
            self.own_file(launcher)
            self.own_file(self.state / "pi")
            self.current("pi is current (pinned release; no npm)")
            return
        self.link_symlink(launcher, target)
        self.write_state("pi", wanted)
        self.changed = True
        self.ok("Installed Pi CLI, SDK and subagents from the pinned release (no npm)")
        if pi_offline.is_legacy_runtime(self.pi_legacy_root):
            self.warn(f"Previous vendored Pi runtime kept at {self.pi_legacy_root}; "
                      "remove it once the release runtime is confirmed (sync uninstall also removes it)")

    def repair_dsh_tui_patch(self) -> bool:
        patch_path = self.dsh_root / "lib/node_modules/@deepseek-harness-tui/dsh-tui/cordis.patch.yml"
        if not patch_path.is_file() or patch_path.is_symlink():
            self.skip("dsh", "dsh-tui patch is missing or is a symlink")
        directory_fd = os.open(patch_path.parent, os.O_RDONLY | os.O_DIRECTORY)
        temporary_name = None
        try:
            patch_fd = os.open(patch_path.name, os.O_RDONLY | os.O_NOFOLLOW, dir_fd=directory_fd)
            patch_info = os.fstat(patch_fd)
            import stat as stat_module
            if not stat_module.S_ISREG(patch_info.st_mode):
                raise ValueError("patch is not a regular file")
            with os.fdopen(patch_fd, "rb") as patch:
                contents = patch.read()
            if b"tool-ralph" not in contents:
                return True
            stale_row = b"- id: tool-ralph\n  disabled: true\n"
            if contents.count(stale_row) != 1:
                raise ValueError("unexpected tool-ralph row")
            temporary_name = f".{patch_path.name}.{os.getpid()}.tmp"
            temporary_fd = os.open(temporary_name, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW,
                                   patch_info.st_mode & 0o777, dir_fd=directory_fd)
            with os.fdopen(temporary_fd, "wb") as replacement:
                replacement.write(contents.replace(stale_row, b"", 1))
                replacement.flush()
                os.fchmod(replacement.fileno(), patch_info.st_mode & 0o777)
                os.fsync(replacement.fileno())
            os.replace(temporary_name, patch_path.name, src_dir_fd=directory_fd, dst_dir_fd=directory_fd)
            temporary_name = None
        except (OSError, ValueError):
            if temporary_name is not None:
                try:
                    os.unlink(temporary_name, dir_fd=directory_fd)
                except FileNotFoundError:
                    pass
            self.skip("dsh", "cannot repair the dsh-tui compatibility patch")
        finally:
            os.close(directory_fd)
        self.changed = True
        self.ok("Removed dsh-tui's stale tool-ralph patch row")
        return True

    def remove_legacy_dsh(self) -> bool:
        legacy_root = self.home / ".local"
        legacy_package = legacy_root / "lib/node_modules/@deepseek-ai/dsh"
        legacy_bin = legacy_root / "bin/dsh"
        if not legacy_package.is_dir():
            return True
        if legacy_bin.is_symlink():
            target = os.readlink(legacy_bin)
            if target not in ("../lib/node_modules/@deepseek-ai/dsh/lib/bin.js",
                              str(legacy_package / "lib/bin.js")):
                self.current(f"Keeping existing dsh launcher at {legacy_bin}; leaving the previous npm package installed")
                return True
        elif legacy_bin.exists():
            self.current(f"Keeping existing dsh launcher at {legacy_bin}; leaving the previous npm package installed")
            return True
        if self.run(["npm", "uninstall", "--global", "--prefix", str(legacy_root),
                     "@deepseek-ai/dsh"]).returncode:
            self.skip("dsh", "could not remove the previous global dsh installation")
        return True

    def install_dsh(self) -> None:
        if not tool_enabled("dsh", read_switches()):
            self.skip("dsh", "deepseek is disabled in harnesses.json")
        if not self.which("npm"):
            self.unchecked("dsh", "npm is required")
            return
        if not self.node_meets_minimum():
            self.unchecked("dsh", f"Node.js {NODE_MINIMUM} or newer is required")
            return
        version = self.npm_view("@deepseek-ai/dsh@next")
        if not self.valid_version(version):
            self.unchecked("dsh", "no npm release found")
            return
        tui_version = self.npm_view("@deepseek-harness-tui/dsh-tui")
        if not self.valid_version(tui_version):
            self.unchecked("dsh", "no dsh-tui release found")
            return
        if not self.which("pnpm"):
            self.skip("dsh", "pnpm is required by dsh-tui")
        if self._state_text("dsh") == version and self._state_text("dsh-tui") == tui_version \
                and (self.dsh_root / "bin/dsh").is_file() and (self.dsh_root / "bin/dsh-tui").is_file():
            self.repair_dsh_tui_patch()
            self.remove_legacy_dsh()
            self.own_dir(self.dsh_root)
            self.own_file(self.state / "dsh")
            self.own_file(self.state / "dsh-tui")
            self.current(f"dsh and dsh-tui are current ({version}, {tui_version})")
            return
        if self.dsh_root.exists() or self.dsh_root.is_symlink():
            if not (self.state / "dsh").is_file() or not (self.state / "dsh-tui").is_file():
                self.skip("dsh", f"{self.dsh_root} already exists without dl install records")
        else:
            self.own_missing_dirs(self.dsh_root.parent)
            self.own_dir(self.dsh_root)
        self.fetch_msg(f"Installing dsh ({version}) and dsh-tui ({tui_version}) ...")
        result = self.run(["npm", "install", "--global", "--prefix", str(self.dsh_root),
                           f"@deepseek-ai/dsh@{version}", f"@deepseek-harness-tui/dsh-tui@{tui_version}"])
        if result.returncode:
            self.skip("dsh", "npm install failed")
        if not (self.dsh_root / "bin/dsh").is_file() or not (self.dsh_root / "bin/dsh-tui").is_file():
            self.skip("dsh", "npm packages did not install the dsh and dsh-tui commands")
        self.repair_dsh_tui_patch()
        self.remove_legacy_dsh()
        self.write_state("dsh", version)
        self.write_state("dsh-tui", tui_version)
        self.changed = True
        self.ok(f"Installed dsh and dsh-tui under {self.dsh_root}")

    def install_nodejs(self) -> None:
        if (self.os_name, self.arch) == ("darwin", "aarch64"):
            target = "darwin-arm64"
        elif self.os_name == "linux" and self.arch in ("x86_64", "aarch64"):
            glibc = self.run(["getconf", "GNU_LIBC_VERSION"], capture=True).returncode == 0
            if glibc:
                target = "linux-x64" if self.arch == "x86_64" else "linux-arm64"
            elif self.arch == "x86_64":
                target = "linux-x64-musl"
            else:
                target = "linux-arm64-musl"
        else:
            self.skip("nodejs", f"no Node.js {NODEJS_VERSION} build for {self.os_name}/{self.arch}")
        node_version = nodejs_version_for_target(target)
        asset = f"node-v{node_version}-{target}.tar.xz"
        url = f"{MIRROR_BASE}/{asset}"
        sha256 = NODE_MIRROR_SHA256[target]
        if self.nodejs_root.is_symlink():
            self.skip("nodejs", f"{self.nodejs_root} is a symlink")
        managed = False
        healed = False
        previous_release = ""
        current_path = self.nodejs_root / "current"
        current_target = os.readlink(current_path) if current_path.is_symlink() else ""
        previous_node = ""
        previous_npm = ""
        if current_target:
            root_str = os.path.normpath(str(self.nodejs_root))
            resolved = os.path.normpath(os.path.join(root_str, current_target)) if not os.path.isabs(current_target) else os.path.normpath(current_target)
            if resolved != root_str and not resolved.startswith(root_str + os.sep):
                self.skip("nodejs", f"{self.nodejs_root}/current points outside its install directory")
            release_candidate = Path(resolved).name
            previous_dir = self.nodejs_root / release_candidate
            release_match = re.fullmatch(rf"(\d+\.\d+\.\d+)-npm(\d+\.\d+\.\d+)-{re.escape(target)}", release_candidate)
            if os.path.dirname(resolved) == root_str and release_match and not previous_dir.is_symlink() and previous_dir.is_dir():
                previous_node, previous_npm = release_match.groups()
                previous_release = release_candidate
                managed = True
                if current_target != str(previous_dir):
                    self.warn(f"Warning: healing Node.js current link to {previous_dir}")
                    if not self.switch_symlink(previous_dir, current_path):
                        self.skip("nodejs", f"could not switch {self.nodejs_root}/current")
                    self.own_file(current_path)
            else:
                self.warn(f"Warning: replacing stale Node.js current link {current_target} after a managed release validates")
                managed = True
                healed = True
        elif self.nodejs_root.exists() or self.nodejs_root.is_symlink():
            if self.nodejs_root.is_symlink() or not self.nodejs_root.is_dir() or any(self.nodejs_root.iterdir()):
                self.skip("nodejs", f"{self.nodejs_root} already exists outside dl management")
        for command in ("node", "npm", "npx"):
            launcher = self.dest / command
            if launcher.exists() or launcher.is_symlink():
                actual = os.readlink(launcher) if launcher.is_symlink() else ""
                if actual != str(self.nodejs_root / "current/bin" / command) or (not managed and not healed):
                    self.skip("nodejs", f"{launcher} already exists outside dl management")
        # Use npm already bundled in the pinned Node.js tarball. The Node
        # prerequisite of offline Pi setup must never query npm's registry.
        # A separately requested npm upgrade is a maintenance task, not sync.
        npm_latest = ""
        installed_node = ""
        if managed and previous_release:
            current_bin = str(self.nodejs_root / "current/bin")
            installed_npm = self.run([str(self.nodejs_root / "current/bin/npm"), "--version"],
                                     capture=True, extra_env={"PATH": current_bin + os.pathsep + self._path}).stdout.strip()
            installed_node = self.run([str(self.nodejs_root / "current/bin/node"), "-p", "process.versions.node"],
                                      capture=True).stdout.strip()
            if self.valid_version(installed_npm) and installed_node == previous_node and installed_npm == previous_npm and installed_node == node_version:
                self.own_file(self.nodejs_root / "current")
                self.own_dir(self.nodejs_root / previous_release)
                for command in ("node", "npm", "npx"):
                    launcher = self.dest / command
                    if not launcher.exists() and not launcher.is_symlink():
                        self.link_symlink(launcher, str(self.nodejs_root / "current/bin" / command))
                    self.own_file(launcher)
                self.current(f"nodejs is current ({node_version}, npm {installed_npm} bundled)")
                return
        self.own_missing_dirs(self.nodejs_root)
        self.nodejs_root.mkdir(parents=True, exist_ok=True)
        staged_bundle = self.stage_dir(self.nodejs_root, ".nodejs.")
        try:
            if managed and installed_node == node_version:
                try:
                    shutil.copytree(self.nodejs_root / "current", staged_bundle, dirs_exist_ok=True, symlinks=True)
                except OSError:
                    self.skip("nodejs", "could not stage the existing Node.js installation")
            else:
                self.fetch_msg(f"Downloading Node.js {node_version} ({target}) ...")
                with tempfile.NamedTemporaryFile(delete=False) as stream:
                    archive_path = Path(stream.name)
                if not self.download(url, archive_path):
                    archive_path.unlink(missing_ok=True)
                    self.skip("nodejs", f"{asset} download failed")
                if self.sha256_file(archive_path) != sha256:
                    archive_path.unlink(missing_ok=True)
                    self.skip("nodejs", f"{asset} checksum mismatch")
                if not self.extract_archive(archive_path, staged_bundle):
                    archive_path.unlink(missing_ok=True)
                    self.skip("nodejs", f"{asset} could not be extracted")
                archive_path.unlink(missing_ok=True)
            if not (staged_bundle / "bin/node").is_file() or not (staged_bundle / "bin/npm").is_file():
                self.skip("nodejs", "Node.js archive is missing node or npm")
            node_probe = self.run([str(staged_bundle / "bin/node"), "--version"], capture=True)
            if node_probe.returncode != 0:
                detail = (node_probe.stderr or "").strip().splitlines()
                self.skip("nodejs", "Node.js does not start" + (f": {detail[-1]}" if detail else "")
                          + ("; install libatomic1" if "libatomic" in (node_probe.stderr or "") else ""))
            npm_latest = self.run(
                [str(staged_bundle / "bin/npm"), "--version"],
                capture=True, extra_env={"PATH": str(staged_bundle / "bin") + os.pathsep + self._path}
            ).stdout.strip()
            if not self.valid_version(npm_latest):
                self.skip("nodejs", "Node.js archive does not contain a working bundled npm")
            staged_node = self.run([str(staged_bundle / "bin/node"), "-p", "process.versions.node"], capture=True).stdout.strip()
            staged_npm = self.run([str(staged_bundle / "bin/npm"), "--version"], capture=True,
                                  extra_env={"PATH": str(staged_bundle / "bin") + os.pathsep + self._path}).stdout.strip()
            if staged_node != node_version or staged_npm != npm_latest:
                self.skip("nodejs", "staged Node.js or npm version does not match the requested version")
            release_name = f"{node_version}-npm{npm_latest}-{target}"
            release_dir = self.nodejs_root / release_name
            if release_dir.exists() or release_dir.is_symlink():
                release_node = self.run([str(release_dir / "bin/node"), "-p", "process.versions.node"], capture=True).stdout.strip() \
                    if (release_dir / "bin/node").is_file() else ""
                release_npm = self.run([str(release_dir / "bin/npm"), "--version"], capture=True).stdout.strip() \
                    if (release_dir / "bin/npm").is_file() else ""
                if release_dir.is_symlink() or not release_dir.is_dir() or release_node != node_version or release_npm != npm_latest:
                    self.skip("nodejs", f"{release_dir} already exists without a matching Node.js install")
                shutil.rmtree(staged_bundle)
            else:
                os.replace(staged_bundle, release_dir)
        except SkipInstall:
            shutil.rmtree(staged_bundle, ignore_errors=True)
            raise
        self.own_dir(release_dir)
        if not self.switch_symlink(release_dir, self.nodejs_root / "current"):
            self.skip("nodejs", f"could not switch {self.nodejs_root}/current")
        self.own_file(self.nodejs_root / "current")
        for command in ("node", "npm", "npx"):
            self.link_symlink(self.dest / command, str(self.nodejs_root / "current/bin" / command))
        if previous_release and previous_release != release_name:
            previous_dir = self.nodejs_root / previous_release
            shutil.rmtree(previous_dir, ignore_errors=True)
            self.removed.add(previous_dir)
        self.changed = True
        self.ok(f"Installed {self.dest}/node ({node_version}, npm {npm_latest})")

    def install_antigravity(self) -> None:
        if self.keep_installed("agy"):
            return
        self.fetch_msg("Installing Antigravity CLI ...")
        script = self.mirror_script("antigravity", "antigravity-install")
        agy_home = Path(tempfile.mkdtemp())
        result = self.run(["bash", str(script), "--dir", str(self.dest)], extra_env={"HOME": str(agy_home)})
        shutil.rmtree(agy_home, ignore_errors=True)
        script.unlink(missing_ok=True)
        if result.returncode:
            self.skip("antigravity", "official installer failed")
        if not self.installed("agy"):
            self.skip("antigravity", f"official installer did not install {self.dest}/agy")
        if self.run([str(self.dest / "agy"), "install", "--dir", str(self.dest),
                     "--skip-aliases", "--skip-path"]).returncode:
            self.skip("antigravity", "official setup failed")
        self.changed = True
        self.ok(f"Installed Antigravity CLI ({self.dest}/agy)")
        self.own_file(self.dest / "agy")

    def install_muse(self) -> None:
        if self.installed("muse") and not self.legacy_binary("muse"):
            if (self.dest / "muse").is_file() and not (self.dest / "muse").is_symlink() \
                    and (self.state / "muse").is_file() and not self.which("file"):
                self.warn("Warning: file is required to identify the existing Muse launcher; keeping it")
            self.current("muse is installed")
            return
        self.fetch_msg("Installing Muse Code launcher ...")
        script = self.mirror_script("muse", "muse-install")
        result = self.run(["bash", str(script)],
                          extra_env={"MUSE_INSTALL_DIR": str(self.dest), "MUSE_NO_MODIFY_PATH": "1"})
        script.unlink(missing_ok=True)
        if result.returncode:
            self.skip("muse", "official installer failed")
        if not self.installed("muse"):
            self.skip("muse", f"official installer did not install {self.dest}/muse")
        (self.state / "muse").unlink(missing_ok=True)
        self.changed = True
        self.ok(f"Installed Muse Code launcher ({self.dest}/muse)")
        self.own_file(self.dest / "muse")

    def claude_legacy(self) -> bool:
        if not (self.state / "claude").is_file():
            return False
        launcher = self.dest / "claude"
        if launcher.is_file() and not launcher.is_symlink():
            return self.legacy_binary("claude")
        if not launcher.is_symlink():
            return False
        target = os.readlink(launcher)
        return target.startswith(str(self.claude_versions) + os.sep) and (launcher.exists() or os.access(launcher, os.X_OK))

    def install_claude(self) -> None:
        if self.installed("claude") and not self.claude_legacy():
            if (self.dest / "claude").is_file() and not (self.dest / "claude").is_symlink() \
                    and (self.state / "claude").is_file() and not self.which("file"):
                self.warn("Warning: file is required to identify the existing Claude launcher; keeping it")
            self.current("claude is installed")
            return
        self.fetch_msg("Installing Claude Code with the native installer ...")
        script = self.mirror_script("claude", "claude-install")
        output_path = Path(tempfile.mkstemp(prefix="dl.claude.", dir=self.env.get("TMPDIR") or "/tmp")[1])
        with output_path.open("wb") as output:
            result = subprocess.run(["bash", str(script), "latest"], env={**self.env, "PATH": str(self.dest) + os.pathsep + self._path},
                                    stdout=output, stderr=subprocess.STDOUT)
        script.unlink(missing_ok=True)
        if result.returncode:
            print(output_path.read_text(), file=sys.stderr, end="")
            output_path.unlink(missing_ok=True)
            self.skip("claude", "official installer failed")
        output_path.unlink(missing_ok=True)
        if not self.installed("claude"):
            self.skip("claude", f"official installer did not install {self.dest}/claude")
        (self.state / "claude").unlink(missing_ok=True)
        self.changed = True
        self.ok(f"Installed Claude Code ({self.dest}/claude)")
        self.own_file(self.dest / "claude")
        launcher = self.dest / "claude"
        target = os.readlink(launcher) if launcher.is_symlink() else ""
        if target and not os.path.isabs(target):
            target = str(self.dest / target)
        if target and "/../" not in f"/{target}/":
            if target.startswith(str(self.home / ".claude") + os.sep) or target.startswith(str(self.claude_versions) + os.sep):
                self.own_file(Path(target))

    def codex_legacy(self) -> bool:
        launcher = self.dest / "codex"
        if not launcher.is_symlink() or not (self.state / "codex").is_file():
            return False
        return os.readlink(launcher) == str(self.codex_legacy_root / "current/bin/codex") and launcher.exists()

    def own_codex_release_target(self, target: str) -> bool:
        prefix = str(self.codex_home / "packages/standalone/releases/")
        if not target.startswith(prefix) or not target.endswith("/bin/codex"):
            return False
        name = target[len(prefix):-len("/bin/codex")]
        if not name or "/" in name or name in (".", ".."):
            return False
        self.own_dir(Path(prefix) / name)
        return True

    def latest_harness_release(self, tool: str, repo: str, prefix: str) -> tuple[str, list[object]]:
        body = self.fetch_text(f"https://api.github.com/repos/{repo}/releases/latest")
        try:
            release: object = json.loads(body)
        except json.JSONDecodeError:
            self.skip(tool, "could not resolve the latest GitHub release")
        if isinstance(release, dict):
            tag = release.get("tag_name")
            assets = release.get("assets")
            if isinstance(tag, str) and re.fullmatch(prefix + HARNESS_VERSION_CORE, tag) and isinstance(assets, list):
                return tag.removeprefix(prefix), list(assets)
        self.skip(tool, "could not resolve the latest GitHub release")

    def harness_release_digest(self, tool: str, assets: list[object], name: str) -> str:
        for asset in assets:
            if not isinstance(asset, dict) or asset.get("name") != name:
                continue
            digest = asset.get("digest")
            if isinstance(digest, str) and re.fullmatch(r"sha256:[0-9a-f]{64}", digest):
                return digest.removeprefix("sha256:")
            self.skip(tool, f"the latest release has no usable SHA-256 for {name}")
        self.skip(tool, f"no {name} in the latest release")

    def installed_harness_version(self, binary: Path, prefix: str) -> str:
        if not binary.is_file() or not os.access(binary, os.X_OK):
            return ""
        try:
            result = subprocess.run([str(binary), "--version"], env={**self.env, "PATH": self._path},
                                    stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                                    text=True, timeout=5)
        except (OSError, UnicodeError, subprocess.TimeoutExpired):
            return ""
        line = result.stdout.strip()
        if result.returncode != 0 or not re.fullmatch(prefix + HARNESS_VERSION_CORE + r"(-[A-Za-z0-9.-]+)?", line):
            return ""
        return line.removeprefix(prefix)

    @staticmethod
    def current_harness_version(installed: str, latest: str) -> bool:
        if not installed:
            return False
        core, prerelease, _ = installed.partition("-")
        have = tuple(map(int, core.split(".")))
        want = tuple(map(int, latest.split(".")))
        return have > want or (have == want and not prerelease)

    def install_codex(self) -> None:
        targets = {("darwin", "aarch64"): "aarch64-apple-darwin",
                   ("linux", "x86_64"): "x86_64-unknown-linux-musl", ("linux", "aarch64"): "aarch64-unknown-linux-musl"}
        launcher = self.dest / "codex"
        codex_root = self.codex_home / "packages/standalone"
        if launcher.is_dir() and not launcher.is_symlink():
            self.skip("codex", f"{launcher} is a directory")
        releases = codex_root / "releases"
        target = targets.get((self.os_name, self.arch), "")
        launcher_target = os.readlink(launcher) if launcher.is_symlink() else ""
        prefix = f"{releases}/"
        slot = ""
        if launcher_target.startswith(prefix) and launcher_target.endswith("/bin/codex"):
            slot = launcher_target.removeprefix(prefix).removesuffix("/bin/codex")
        direct = bool(target and re.fullmatch(rf"{HARNESS_VERSION_CORE}(-[A-Za-z0-9.-]+)?-{target}", slot))
        upstream = launcher_target in (f"{codex_root}/current/bin/codex", f"{codex_root}/current/codex")
        legacy = self.codex_legacy()
        previous = self._state_text("codex")
        have = ""
        if self.installed("codex"):
            if direct or upstream or legacy:
                have = self.installed_harness_version(launcher, "codex-cli ")
            if not have and direct and previous == f"codex-{slot}":
                have = slot.removesuffix(f"-{target}")
            if not have and not legacy:
                self.current("codex is installed")
                return
        if not target:
            self.skip("codex", f"no upstream binary for {self.os_name}/{self.arch}")
        if releases.is_symlink() or (releases.exists() and not releases.is_dir()):
            self.skip("codex", f"{releases} is not a directory")
        version, assets = self.latest_harness_release("codex", "openai/codex", "rust-v")
        if self.current_harness_version(have, version):
            record = f"codex-{have}-{target}"
            if previous != record:
                self.write_state("codex", record)
                self.changed = True
            self.current(f"codex is current ({have})")
            return
        record = f"codex-{version}-{target}"
        release_dir = releases / f"{version}-{target}"
        if release_dir.exists() or release_dir.is_symlink():
            self.skip("codex", f"{release_dir} already exists")
        host = self.dest / "codex-code-mode-host"
        if self.os_name == "darwin" and (host.exists() or host.is_symlink()):
            expected = ""
            if upstream:
                expected = f"{codex_root}/current/bin/codex-code-mode-host"
            elif direct:
                expected = f"{releases}/{slot}/bin/codex-code-mode-host"
            elif legacy:
                expected = f"{self.codex_legacy_root}/current/bin/codex-code-mode-host"
            if not (expected and host.is_symlink() and os.readlink(host) == expected):
                self.skip("codex", f"{host} already exists")
        asset = f"codex-package-{target}.tar.gz"
        digest = self.harness_release_digest("codex", assets, asset)
        url = f"https://github.com/openai/codex/releases/download/rust-v{version}/{asset}"
        with tempfile.NamedTemporaryFile(delete=False) as stream:
            archive_path = Path(stream.name)
        if not self.download(url, archive_path):
            archive_path.unlink(missing_ok=True)
            self.skip("codex", f"{asset} download failed")
        if self.sha256_file(archive_path) != digest:
            archive_path.unlink(missing_ok=True)
            self.skip("codex", f"{asset} checksum mismatch")
        names = self.tar_names(archive_path)
        if names is None or self.archive_paths_bad(names):
            archive_path.unlink(missing_ok=True)
            self.skip("codex", f"{asset} contains an invalid path")
        self.own_missing_dirs(releases)
        releases.mkdir(parents=True, exist_ok=True)
        staged = self.stage_dir(releases, ".codex.")
        if not self.extract_archive(archive_path, staged):
            archive_path.unlink(missing_ok=True)
            self.skip("codex", f"{asset} could not be extracted")
        archive_path.unlink(missing_ok=True)
        if not (staged / "codex-package.json").is_file() or not (staged / "bin/codex").is_file() \
                or not (staged / "bin/codex-code-mode-host").is_file() or not (staged / "codex-path/rg").is_file():
            self.skip("codex", f"{asset} is missing required package files")
        os.replace(staged, release_dir)
        self.own_dir(release_dir)
        self.link_symlink(self.dest / "codex", str(release_dir / "bin/codex"))
        if self.os_name == "darwin":
            self.link_symlink(self.dest / "codex-code-mode-host", str(release_dir / "bin/codex-code-mode-host"))
        self.write_state("codex", record)
        self.changed = True
        self.ok(f"Installed {self.dest}/codex")

    def devin_current(self, launcher: Path, versions: Path, version_dir: Path) -> bool:
        if not launcher.is_symlink() or os.readlink(launcher) != str(versions / "current/bin/devin"):
            return False
        current = versions / "current"
        if not current.is_symlink():
            return False
        pointed = Path(os.readlink(current))
        if not pointed.is_absolute():
            pointed = versions / pointed
        return pointed == version_dir and (version_dir / "bin/devin").is_file()

    def install_devin(self) -> None:
        targets = {("darwin", "aarch64"): "aarch64-apple-darwin",
                   ("linux", "x86_64"): "x86_64-unknown-linux", ("linux", "aarch64"): "aarch64-unknown-linux"}
        if (self.os_name, self.arch) not in targets:
            reason = "macOS is supported on Apple Silicon (arm64) only" if self.os_name == "darwin" \
                else f"no upstream binary for {self.os_name}/{self.arch}"
            self.skip("devin", reason)
        target = targets[(self.os_name, self.arch)]
        try:
            manifest = json.loads(self.fetch_text(f"{DEVIN_BASE}/current/manifest.json"))
        except (URLError, OSError, ValueError):
            self.skip("devin", "release manifest download failed")
        version = manifest.get("version") if isinstance(manifest, dict) else None
        entry = manifest.get("platforms", {}).get(target) if isinstance(manifest, dict) else None
        url = entry.get("url", "") if isinstance(entry, dict) else ""
        expected = entry.get("sha256", "") if isinstance(entry, dict) else ""
        if not isinstance(version, str) or not version or not url or len(expected) != 64:
            self.skip("devin", f"release manifest has no {target} entry")
        versions = self.devin_root / "_versions"
        current = versions / "current"
        version_dir = versions / version
        record = f"devin-{version}-{target}"
        launcher = self.dest / "devin"
        if launcher.exists() and not launcher.is_symlink():
            self.skip("devin", f"{launcher} is not a dl-managed symlink")
        if self.is_current("devin", record) and self.devin_current(launcher, versions, version_dir):
            self.current(f"devin is current ({version})")
            return
        if launcher.is_symlink() and os.readlink(launcher) != str(current / "bin/devin"):
            resolved = Path(os.path.realpath(launcher))
            if versions not in resolved.parents:
                self.skip("devin", f"{launcher} is not a dl-managed symlink")
        if versions.is_symlink() or (versions.exists() and not versions.is_dir()):
            self.skip("devin", f"{versions} is not a directory")
        if current.is_symlink():
            pointed = Path(os.readlink(current))
            if not pointed.is_absolute():
                pointed = versions / pointed
            if pointed.parent != versions:
                self.skip("devin", f"{current} points outside the versions directory")
        if version_dir.exists() or version_dir.is_symlink():
            if version_dir.is_symlink() or not (version_dir / "bin/devin").is_file():
                self.skip("devin", f"{version_dir} already exists")
        else:
            self.fetch_msg(f"Downloading devin {version} ...")
            with tempfile.NamedTemporaryFile(delete=False) as stream:
                archive_path = Path(stream.name)
            if not self.download(url, archive_path):
                archive_path.unlink(missing_ok=True)
                self.skip("devin", "release download failed")
            if self.sha256_file(archive_path) != expected:
                archive_path.unlink(missing_ok=True)
                self.skip("devin", "release checksum mismatch")
            self.own_missing_dirs(versions)
            versions.mkdir(parents=True, exist_ok=True)
            staged = self.stage_dir(versions, f".{version}.")
            if not self.extract_archive(archive_path, staged) or not (staged / "bin/devin").is_file():
                archive_path.unlink(missing_ok=True)
                shutil.rmtree(staged, ignore_errors=True)
                self.skip("devin", "release archive could not be extracted")
            archive_path.unlink(missing_ok=True)
            os.replace(staged, version_dir)
        self.own_dir(version_dir)
        (version_dir / "distribution").write_text("curl-bash\n")
        self.own_file(version_dir / "distribution")
        if not self.switch_symlink(version_dir, current):
            self.skip("devin", f"could not switch {current}")
        self.link_symlink(launcher, str(current / "bin/devin"))
        self.write_state("devin", record)
        self.changed = True
        self.ok(f"Installed {self.dest}/devin")

    def _own_release_target(self, home: Path, commands: list[str], target: str, *, in_bin: bool) -> bool:
        prefix = f"{home}/releases/"
        if not target.startswith(prefix):
            return False
        rest = target[len(prefix):]
        if "/" not in rest:
            return False
        name, remainder = rest.split("/", 1)
        if name in ("", ".", ".."):
            return False
        if in_bin:
            if not remainder.startswith("bin/"):
                return False
            command = remainder[4:]
        else:
            command = remainder
        if command not in commands:
            return False
        self.own_dir(home / "releases" / name)
        return True

    def _own_current_target(self, home: Path, commands: list[str], target: str, *, in_bin: bool) -> bool:
        prefix = f"{home}/current/bin/" if in_bin else f"{home}/current/"
        if not target.startswith(prefix):
            return False
        command = target[len(prefix):]
        if command not in commands:
            return False
        current = home / "current"
        if not current.is_symlink():
            return False
        pointed = os.readlink(current)
        pointed_target = f"{pointed}/bin/{command}" if in_bin else f"{pointed}/{command}"
        if not self._own_release_target(home, commands, pointed_target, in_bin=in_bin):
            return False
        return Path(pointed).is_dir()

    def _ensure_bundle_link(self, tool: str, home: Path, commands: list[str], *, in_bin: bool,
                            command: str) -> None:
        link = self.dest / command
        want = str(home / ("current/bin" if in_bin else "current") / command)
        if link.is_symlink():
            have = os.readlink(link)
            if have != want:
                if not (self._own_release_target(home, commands, have, in_bin=in_bin)
                        or self._own_current_target(home, commands, have, in_bin=in_bin)):
                    self.skip(tool, f"{link} is not a dl-managed symlink")
        elif link.exists():
            self.skip(tool, f"{link} is not a dl-managed symlink")
        self.link_symlink(link, want)

    def _bundle_recorded(self, state_name: str, record: str) -> bool:
        if self._state_text(state_name) != record:
            return False
        self.own_file(self.state / state_name)
        return True

    def _same_bundle(self, expected: Path, actual: Path) -> bool:
        try:
            expected_names = {p.name for p in expected.iterdir()}
            if expected_names != {p.name for p in actual.iterdir()}:
                return False
            for name in expected_names:
                left, right = expected / name, actual / name
                if left.is_symlink():
                    if not right.is_symlink() or os.readlink(left) != os.readlink(right):
                        return False
                elif right.is_symlink() or (left.stat().st_mode & 0o7777) != (right.stat().st_mode & 0o7777):
                    return False
                elif left.is_dir():
                    if not right.is_dir() or not self._same_bundle(left, right):
                        return False
                elif not left.is_file() or not right.is_file() or self.sha256_file(left) != self.sha256_file(right):
                    return False
            return True
        except OSError:
            return False

    def _archive_bundle(self, tool: str, home: Path, commands: list[str], state_name: str, *,
                        in_bin: bool, asset: str, url: str, sums_url: str, release_dir: Path,
                        validate, ok_message: str, install_message: str, on_current=None,
                        manifest: Callable[[], None] | None = None,
                        fetch: tuple[str, Callable[[str, Path], bool]] | None = None) -> None:
        for command in commands:
            existing = self.dest / command
            if existing.exists() or existing.is_symlink():
                target = os.readlink(existing) if existing.is_symlink() else ""
                if not (self._own_release_target(home, commands, target, in_bin=in_bin)
                        or self._own_current_target(home, commands, target, in_bin=in_bin)):
                    self.skip(tool, f"{existing} is not a dl-managed symlink")
        releases = home / "releases"
        if releases.is_symlink() or (releases.exists() and not releases.is_dir()):
            self.skip(tool, f"{releases} is not a directory")
        current = home / "current"
        if current.exists() and not current.is_symlink():
            self.skip(tool, f"{current} is not a dl-managed symlink")
        record, download = fetch if fetch is not None else (self.asset_id(url), self.download)
        if not record:
            self.unchecked(tool, f"{asset} is unavailable")
            return
        if self._bundle_recorded(state_name, record) and current.is_symlink():
            pointed = os.readlink(current)
            current_ok = Path(pointed).is_dir()
            for command in commands:
                have = os.readlink(self.dest / command) if (self.dest / command).is_symlink() else ""
                want = str(home / ("current/bin" if in_bin else "current") / command)
                if have != want:
                    current_ok = False
                else:
                    self.own_file(self.dest / command)
            first = f"{pointed}/bin/{commands[0]}" if in_bin else f"{pointed}/{commands[0]}"
            if current_ok and self._own_release_target(home, commands, first, in_bin=in_bin) and Path(pointed).is_dir():
                if on_current is not None:
                    on_current()
                self.current(ok_message)
                return
        if manifest is not None:
            manifest()
        self.own_missing_dirs(releases)
        releases.mkdir(parents=True, exist_ok=True)
        self.fetch_msg(f"Downloading {asset} ...")
        with tempfile.NamedTemporaryFile(delete=False) as stream:
            archive_path = Path(stream.name)
        if not download(url, archive_path):
            archive_path.unlink(missing_ok=True)
            self.skip(tool, f"{asset} download failed")
        sums_path = Path(tempfile.mkstemp()[1])
        if not download(sums_url, sums_path):
            archive_path.unlink(missing_ok=True)
            sums_path.unlink(missing_ok=True)
            self.skip(tool, "SHA256SUMS download failed")
        expected = self.sums_for(sums_path.read_text(), asset)
        sums_path.unlink(missing_ok=True)
        if len(expected) != 64 or self.sha256_file(archive_path) != expected:
            archive_path.unlink(missing_ok=True)
            self.skip(tool, f"{asset} checksum mismatch")
        tarball = asset.endswith(".tar.xz")
        names = self.tar_names(archive_path) if tarball else self.zip_names(archive_path)
        if names is None or self.archive_paths_bad(names):
            archive_path.unlink(missing_ok=True)
            self.skip(tool, f"{asset} contains an invalid path")
        staged = self.stage_dir(releases, f".{tool}.")
        if not self.extract_archive(archive_path, staged):
            archive_path.unlink(missing_ok=True)
            shutil.rmtree(staged, ignore_errors=True)
            self.skip(tool, f"{asset} could not be extracted")
        archive_path.unlink(missing_ok=True)
        if not validate(staged):
            shutil.rmtree(staged, ignore_errors=True)
            self.skip(tool, f"{asset} is missing the {tool} bundle")
        if release_dir.exists() or release_dir.is_symlink():
            if release_dir.is_symlink() or not release_dir.is_dir() or not self._same_bundle(staged, release_dir):
                shutil.rmtree(staged, ignore_errors=True)
                self.skip(tool, f"{release_dir} already exists")
            shutil.rmtree(staged)
        else:
            os.replace(staged, release_dir)
        self.own_dir(release_dir)
        if not self.switch_symlink(release_dir, current):
            self.skip(tool, f"could not switch {current}")
        self.own_file(current)
        for command in commands:
            self._ensure_bundle_link(tool, home, commands, in_bin=in_bin, command=command)
        if on_current is not None:
            on_current()
        self.write_state(state_name, record)
        self.changed = True
        self.ok(install_message)

    def retire_flat_git(self) -> None:
        current = self.git_home / "current"
        for command in FLAT_GIT_HELPERS:
            launcher = self.dest / command
            if launcher.is_symlink() and os.readlink(launcher) == str(current / command):
                launcher.unlink()
        templates = self.dest.parent / "share/git-core/templates"
        exclude = templates / "info/exclude"
        if exclude.is_file() and not exclude.is_symlink() \
                and exclude.read_text().rstrip("\n") == FLAT_GIT_EXCLUDE_TEMPLATE:
            exclude.unlink()
            for directory in (templates / "info", templates, templates.parent):
                try:
                    directory.rmdir()
                except OSError:
                    break

    def install_git(self) -> None:
        self.install_buildlib_bundle(
            "git", ok_message="git is current", install_message=f"Installed {self.dest}/git")
        self.retire_flat_git()

    def install_ssh(self) -> None:
        triples = {("darwin", "aarch64"): "aarch64-apple-darwin",
                   ("linux", "x86_64"): "x86_64-unknown-linux-musl",
                   ("linux", "aarch64"): "aarch64-unknown-linux-musl"}
        if (self.os_name, self.arch) not in triples:
            self.skip("ssh", f"no ssh-build release for {self.os_name}/{self.arch}")
        triple = triples[(self.os_name, self.arch)]
        release = self.build_release("laputa-systems/ssh-build", "ssh", triple)
        if release is None:
            self.unchecked("ssh", "no release found")
            return
        tag, asset, version, base, sums = release
        def validate(staged: Path) -> bool:
            return all((staged / command).is_file() and os.access(staged / command, os.X_OK)
                       for command in SSH_COMMANDS)
        self._archive_bundle("ssh", self.ssh_home, SSH_COMMANDS, "ssh", in_bin=False,
                             asset=asset, url=f"{base}/{asset}", sums_url=f"{base}/SHA256SUMS",
                             release_dir=self.ssh_home / "releases" / f"{tag}-{triple}",
                             validate=validate, ok_message=f"ssh is current ({tag})",
                             install_message=f"Installed {self.dest}/ssh",
                             manifest=lambda: self.check_release_manifest(
                                 "ssh", base, tag, "ssh", triple, version, asset, sums))

    def prune_bctl_releases(self) -> None:
        releases = self.bctl_releases_home / "releases"
        current = self.bctl_releases_home / "current"
        if not releases.is_dir() or releases.is_symlink():
            return
        keep = Path(os.readlink(current)).name if current.is_symlink() else ""
        running = self.running_command_lines()
        for entry in sorted(releases.iterdir()):
            if entry.is_symlink() or not entry.is_dir():
                continue
            if entry.name == keep:
                self.own_dir(entry)
            elif entry.name.startswith("release-") and self.runs_from(entry, running):
                self.own_dir(entry)
                self.current(f"keeping {entry.name}: a running bctl process uses it")
            elif entry.name.startswith(".bctl.") or entry.name.startswith("release-"):
                shutil.rmtree(entry, ignore_errors=True)
                self.removed.add(entry)
                self.changed = True

    @staticmethod
    def running_command_lines() -> list[list[str]]:
        proc = Path("/proc")
        if proc.is_dir():
            lines = []
            for entry in proc.iterdir():
                if entry.name.isdigit():
                    try:
                        lines.append([os.fsdecode(part) for part in (entry / "cmdline").read_bytes().split(b"\0") if part])
                    except OSError:
                        continue
            return lines
        try:
            output = subprocess.run(["ps", "-axo", "command="], capture_output=True, text=True, check=True).stdout
        except (OSError, subprocess.CalledProcessError):
            return []
        return [line.split() for line in output.splitlines()]

    @staticmethod
    def runs_from(release: Path, command_lines: list[list[str]]) -> bool:
        """A daemon keeps launching from its release's runtime, so its directory must outlive the switch."""
        prefixes = {str(release) + os.sep, str(release.resolve()) + os.sep}
        return any(arg.startswith(tuple(prefixes)) for argv in command_lines for arg in argv)

    def bctl_latest_tag(self) -> str:
        listed = self.run(["gh", "release", "list", "-R", BCTL_REPO, "--exclude-drafts", "--exclude-pre-releases",
                           "--limit", "50", "--json", "tagName", "--jq", ".[].tagName"], capture=True)
        if listed.returncode:
            return ""
        return next((tag for tag in listed.stdout.split() if tag.startswith("release-")), "")

    def bctl_download(self, tag: str, name: str, target: Path) -> bool:
        with tempfile.TemporaryDirectory(dir=target.parent) as directory:
            fetched = self.run(["gh", "release", "download", tag, "-R", BCTL_REPO, "-p", name, "-D", directory], capture=True)
            source = Path(directory) / name
            if fetched.returncode or not source.is_file() or source.is_symlink():
                return False
            os.replace(source, target)
        return True

    def install_bctl(self) -> None:
        triples = {("darwin", "aarch64"): "aarch64-apple-darwin", ("linux", "x86_64"): "x86_64-unknown-linux-musl"}
        if (self.os_name, self.arch) not in triples:
            self.skip("bctl", f"no bctl release for {self.os_name}/{self.arch}")
        triple = triples[(self.os_name, self.arch)]
        if not self.which("gh"):
            self.unchecked("bctl", f"{BCTL_REPO} is private and gh is not installed")
            return
        tag = self.bctl_latest_tag()
        if not tag:
            self.unchecked("bctl", "no release found; is gh authenticated?")
            return
        sums_name = f"SHA256SUMS-{triple}"
        sums_path = Path(tempfile.mkstemp()[1])
        sums = sums_path.read_text() if self.bctl_download(tag, sums_name, sums_path) else ""
        sums_path.unlink(missing_ok=True)
        names = [fields[1] for line in sums.splitlines() if len(fields := line.split()) == 2]
        archives = [name for name in names if re.fullmatch(rf"bctl-[0-9A-Za-z._-]+-{re.escape(triple)}\.tar\.xz", name)]
        images = [name for name in names if re.fullmatch(rf"[0-9a-z-]+-{re.escape(triple)}\.zip", name)]
        if len(archives) != 1 or len(images) != 1:
            self.unchecked("bctl", f"{tag} has no {triple} archive and image")
            return
        asset, image_zip = archives[0], images[0]
        top = asset.removesuffix(".tar.xz")
        image = image_zip.removesuffix(f"-{triple}.zip")

        def validate(staged: Path) -> bool:
            bundle = staged / top
            if sorted(p.name for p in staged.iterdir()) != [top] or not bundle.is_dir() or bundle.is_symlink():
                return False
            for entry in bundle.iterdir():
                entry.rename(staged / entry.name)
            bundle.rmdir()
            bctl = staged / "bin/bctl"
            if not (bctl.is_file() and os.access(bctl, os.X_OK)):
                return False
            zip_path = staged.parent / f".{image_zip}"
            try:
                self.fetch_msg(f"Downloading {image_zip} ...")
                if not self.bctl_download(tag, image_zip, zip_path):
                    self.warn(f"{image_zip} download failed; keeping the installed release")
                    return False
                for argv in ([str(bctl), "image", "pull", image, "--archive", str(zip_path)], [str(bctl), "doctor"]):
                    if self.run(argv).returncode:
                        self.warn(f"bctl {argv[1]} failed for {tag}; keeping the installed release")
                        return False
            finally:
                zip_path.unlink(missing_ok=True)
            return True

        self._archive_bundle("bctl", self.bctl_releases_home, BCTL_COMMANDS, "bctl", in_bin=True,
                             asset=asset, url=asset, sums_url=sums_name,
                             release_dir=self.bctl_releases_home / "releases" / f"{tag}-{triple}",
                             validate=validate, ok_message=f"bctl is current ({tag})",
                             install_message=f"Installed {self.dest}/bctl ({tag})",
                             fetch=(f"{tag}/{asset}", lambda name, target: self.bctl_download(tag, name, target)))
        self.prune_bctl_releases()

    def ctrs_pin(self) -> CtrsPin:
        path = Path(self.env.get("USR_CTRS_RELEASE_PIN") or CTRS_PIN)
        if not path.is_absolute():
            self.skip("ctrs", "USR_CTRS_RELEASE_PIN must be an absolute path")
        try:
            value = json.loads(path.read_text())
        except (OSError, ValueError):
            self.skip("ctrs", f"cannot read the ctrs release pin {path}")
        problem = ctrs_pin_problem(value)
        if problem:
            self.skip("ctrs", f"{path}: {problem}")
        return cast(CtrsPin, value)

    def ctrs_assets(self, pin: CtrsPin, triple: str) -> tuple[list[tuple[str, CtrsAsset]], CtrsAsset | None]:
        entry = pin["targets"][triple]
        needed = [("ctrs", entry["binary"])]
        if self.os_name == "linux":
            init = entry.get("init")
            if not init:
                return [], None
            needed.append(("ctrs-init", init))
        return needed, (pin["guest"] if self.os_name == "darwin" else None)

    def ctrs_record(self, pin: CtrsPin, triple: str,
                    needed: list[tuple[str, CtrsAsset]], guest: CtrsAsset | None) -> str:
        assets = [asset for _, asset in needed]
        if guest is not None:
            assets.append(guest)
        return f"{pin['tag']}:{triple}:" + ",".join(f"{a['archive']}={a['sha256']}" for a in assets)

    def ctrs_current(self, needed: list[tuple[str, CtrsAsset]], record: str) -> bool:
        if self._state_text("ctrs") != record:
            return False
        client = self.dest / "ctrs-client"
        if not client.is_symlink() or os.readlink(client) != "ctrs":
            return False
        for name, _ in needed:
            launcher = self.dest / name
            if not launcher.is_file() or not os.access(launcher, os.X_OK):
                return False
        if self.os_name == "darwin":
            for name in CTRS_GUEST_FILES:
                guest_file = self.ctrs_guest / name
                if guest_file.is_symlink() or not guest_file.is_file():
                    return False
        return True

    def own_ctrs(self, needed: list[tuple[str, CtrsAsset]]) -> None:
        self.own_file(self.dest / "ctrs")
        self.own_file(self.dest / "ctrs-client")
        self.own_file(self.state / "ctrs")
        if any(name == "ctrs-init" for name, _ in needed):
            self.own_file(self.dest / "ctrs-init")
        if self.os_name == "darwin":
            for name in CTRS_GUEST_FILES:
                if name == "data.img":
                    self.own_sparse_file(self.ctrs_guest / name)
                else:
                    self.own_file(self.ctrs_guest / name)

    def ctrs_binary_problem(self, staged: Path) -> str:
        if self.os_name != "darwin":
            return ""
        if not self.which("codesign"):
            return "codesign is required to verify the signed release binary"
        if self.run(["codesign", "--verify", "--strict", str(staged)], capture=True).returncode:
            return "the release binary's signature does not verify"
        entitlements = self.run(["codesign", "-d", "--entitlements", ":-", str(staged)], capture=True)
        if entitlements.returncode or "com.apple.security.virtualization" not in entitlements.stdout:
            return "the release binary lacks the com.apple.security.virtualization entitlement"
        return ""

    def extract_ctrs_guest(self, archive: Path, flag: str, staging: Path) -> bool:
        # The 1 TiB data.img template is a GNU sparse member; tar recreates its
        # holes, while a Python extraction would write every zero byte to disk.
        if not self.which("tar"):
            return False
        if self.run(["tar", flag, str(archive), "-C", str(staging), *CTRS_GUEST_FILES]).returncode:
            return False
        return all(not (staging / name).is_symlink() and (staging / name).is_file()
                   for name in CTRS_GUEST_FILES)

    def install_ctrs(self) -> None:
        pin = self.ctrs_pin()
        triple = CTRS_TARGETS.get((self.os_name, self.arch))
        if triple is None or triple not in pin["targets"]:
            self.skip("ctrs", f"{pin['tag']} publishes no ctrs release for {self.os_name}/{self.arch}")
        needed, guest = self.ctrs_assets(pin, triple)
        if not needed:
            self.skip("ctrs", f"{pin['tag']} pins no {triple} engine or agent asset")
        record = self.ctrs_record(pin, triple, needed, guest)
        if self.ctrs_current(needed, record):
            self.own_ctrs(needed)
            self.current(f"ctrs is current ({pin['tag']})")
            return
        assets = [asset for _, asset in needed] + ([guest] if guest is not None else [])
        base = pin["release_url"].rstrip("/")
        sums = self.fetch_text(f"{base}/SHA256SUMS")
        if not sums:
            self.skip("ctrs", f"cannot download {base}/SHA256SUMS")
        problem = ctrs_release.sums_problem(sums, assets)
        if problem:
            self.skip("ctrs", f"{pin['tag']}/SHA256SUMS {problem}")
        archives: dict[str, Path] = {}
        staging: Path | None = None
        try:
            for asset in assets:
                self.fetch_msg(f"Downloading {asset['archive']} ...")
                handle, name = tempfile.mkstemp(prefix="ctrs.")
                os.close(handle)
                path = Path(name)
                archives[asset["archive"]] = path
                if not self.download(f"{base}/{asset['archive']}", path):
                    self.skip("ctrs", f"{asset['archive']} download failed")
                if self.sha256_file(path) != asset["sha256"]:
                    self.skip("ctrs", f"{asset['archive']} does not match the digest in the ctrs release pin")
            binaries: dict[str, bytes] = {}
            for name, asset in needed:
                payload = ctrs_release.binary_payload(archives[asset["archive"]], asset["archive"])
                if payload is None:
                    self.skip("ctrs", f"{asset['archive']} does not contain {ctrs_release.binary_member(asset['archive'])}")
                binaries[name] = payload
            if guest is not None:
                self.own_missing_dirs(self.ctrs_guest)
                self.ctrs_guest.mkdir(parents=True, exist_ok=True)
                staging = self.stage_dir(self.ctrs_guest.parent, ".ctrs-guest.")
                if not self.extract_ctrs_guest(archives[guest["archive"]], ctrs_release.guest_unpack_flag(guest["archive"]), staging):
                    self.skip("ctrs", f"{guest['archive']} does not hold {', '.join(CTRS_GUEST_FILES)}")
            for name, payload in binaries.items():
                staged = self.stage_file(self.dest, f".{name}.")
                staged.write_bytes(payload)
                staged.chmod(0o755)
                problem = self.ctrs_binary_problem(staged)
                if problem:
                    staged.unlink(missing_ok=True)
                    self.skip("ctrs", problem)
                os.replace(staged, self.dest / name)
                self.own_file(self.dest / name)
            self.link_symlink(self.dest / "ctrs-client", "ctrs")
            if staging is not None:
                for name in CTRS_GUEST_FILES:
                    os.replace(staging / name, self.ctrs_guest / name)
                    if name == "data.img":
                        self.own_sparse_file(self.ctrs_guest / name)
                    else:
                        self.own_file(self.ctrs_guest / name)
            self.write_state("ctrs", record)
            self.changed = True
            self.ok(f"Installed {self.dest}/ctrs ({pin['tag']})")
        finally:
            for path in archives.values():
                path.unlink(missing_ok=True)
            if staging is not None:
                shutil.rmtree(staging, ignore_errors=True)

    def install_gluon(self) -> None:
        self.install_buildlib_bundle(
            "gluon", ok_message="gluon is current",
            install_message="Installed meson, ninja, and gluon-build")

    def install_oxish(self) -> None:
        triples = {("darwin", "aarch64"): "aarch64-apple-darwin",
                   ("linux", "x86_64"): "x86_64-unknown-linux-musl",
                   ("linux", "aarch64"): "aarch64-unknown-linux-musl"}
        if (self.os_name, self.arch) not in triples:
            self.skip("oxish", f"no ssh-build release for {self.os_name}/{self.arch}")
        triple = triples[(self.os_name, self.arch)]
        release = self.build_release("laputa-systems/ssh-build", "oxish", triple)
        if release is None:
            self.unchecked("oxish", "no release found")
            return
        tag, asset, version, base, sums = release
        def validate(staged: Path) -> bool:
            return all((staged / "bin" / command).is_file() and os.access(staged / "bin" / command, os.X_OK)
                       for command in OXISH_COMMANDS)
        self._archive_bundle("oxish", self.oxish_home, OXISH_COMMANDS, "oxish-server", in_bin=True,
                             asset=asset, url=f"{base}/{asset}", sums_url=f"{base}/SHA256SUMS",
                             release_dir=self.oxish_home / "releases" / f"{tag}-{triple}",
                             validate=validate, ok_message=f"oxish is current ({tag})",
                             install_message=f"Installed {self.dest}/oxish-server",
                             manifest=lambda: self.check_release_manifest(
                                 "oxish", base, tag, "oxish", triple, version, asset, sums))

    def ffmpeg_triple(self, tool: str) -> str:
        triples = {("darwin", "aarch64"): "aarch64-apple-darwin",
                   ("linux", "x86_64"): "x86_64-unknown-linux-musl",
                   ("linux", "aarch64"): "aarch64-unknown-linux-musl"}
        if (self.os_name, self.arch) not in triples:
            self.skip(tool, f"no ffmpeg-build release for {self.os_name}/{self.arch}")
        return triples[(self.os_name, self.arch)]

    def ffmpeg_release_dir(self, tag: str, triple: str) -> Path:
        return self.ffmpeg_home / "releases" / f"{tag}-{triple}-runtime"

    def ffmpeg_runtime_problem(self, release: Path) -> str:
        if release.is_symlink() or not release.is_dir():
            return f"{release} is not a release directory"
        try:
            libraries = ffmpeg_runtime.verified_libraries(release, self.os_name)
            programs = ffmpeg_runtime.verified_programs(release)
        except (ffmpeg_runtime.RuntimeArchiveError, OSError) as exc:
            return str(exc)
        if self.os_name == "darwin":
            for path in [*programs, *libraries.values()]:
                if self.run(["codesign", "--verify", "--strict", str(path)], capture=True).returncode:
                    return f"code signature check failed for {path.relative_to(release)}"
        for program in programs:
            result = self.run([str(program), "-version"], capture=True)
            if result.returncode:
                output = (result.stderr or "") + (result.stdout or "")
                lines = output.strip().splitlines()
                detail = lines[0] if lines else f"exit status {result.returncode}"
                hint = ""
                if self.os_name == "linux" and "libva" in output:
                    hint = "; ffmpeg needs the system libva and libva-drm (Alpine: apk add libva)"
                return f"{program.name} does not run: {detail}{hint}"
        return ""

    def ffmpeg_runtime_asset(self, tool: str, tag: str, triple: str, upstream: str = "") -> tuple[str, str, str, str]:
        base = f"https://github.com/{FFMPEG_REPO}/releases/download/{tag}"
        if _FFMPEG_BUILD_TAG.match(tag):
            found = self.release_asset(tool, base, tag, "ffmpeg-runtime", triple, upstream)
            if found is None or len(found[2]) != 64:
                raise FfmpegReleaseUnavailable(f"the {triple} runtime archive is not listed in {tag}")
            asset, _, expected = found
            return asset, f"{base}/{asset}", expected, asset.removesuffix(".tar.xz").removesuffix(".zip")
        sums_path = Path(tempfile.mkstemp()[1])
        try:
            if not self.download(f"{base}/SHA256SUMS", sums_path):
                raise FfmpegReleaseUnavailable(f"SHA256SUMS is unavailable in {tag}")
            suffix = f"-{triple}-runtime.tar.gz"
            listed = []
            for line in sums_path.read_text().splitlines():
                fields = line.split()
                if len(fields) == 2 and len(fields[0]) == 64 and fields[1].startswith("ffmpeg-") \
                        and fields[1].endswith(suffix):
                    listed.append((fields[0], fields[1]))
        finally:
            sums_path.unlink(missing_ok=True)
        if len(listed) != 1:
            raise FfmpegReleaseUnavailable(f"the {triple} runtime archive is not listed in {tag}")
        expected, asset = listed[0]
        name = re.escape(upstream) if upstream else ".*"
        if not re.match(rf"^ffmpeg-{name}\+{re.escape(tag)}-{re.escape(triple)}-runtime\.tar\.gz$", asset) \
                or re.search(r"[^A-Za-z0-9._+\-]", asset):
            raise FfmpegReleaseUnavailable(f"the {triple} runtime archive is not listed in {tag}")
        return asset, f"{base}/{asset.replace('+', '%2B')}", expected, asset.removesuffix(".tar.gz")

    def install_ffmpeg_release(self, tool: str, tag: str, triple: str, upstream: str = "") -> Path:
        releases = self.ffmpeg_home / "releases"
        if releases.is_symlink() or (releases.exists() and not releases.is_dir()):
            self.skip(tool, f"{releases} is not a directory")
        release_dir = self.ffmpeg_release_dir(tag, triple)
        exists = release_dir.exists() or release_dir.is_symlink()
        if exists and not self.ffmpeg_runtime_problem(release_dir):
            return release_dir
        if release_dir.is_symlink() or (exists and not release_dir.is_dir()):
            self.skip(tool, f"{release_dir} is not a release directory")
        asset, url, expected, top = self.ffmpeg_runtime_asset(tool, tag, triple, upstream)
        self.own_missing_dirs(releases)
        releases.mkdir(parents=True, exist_ok=True)
        self.fetch_msg(f"Downloading {asset} ...")
        with tempfile.NamedTemporaryFile(delete=False) as stream:
            archive_path = Path(stream.name)
        staged = self.stage_dir(releases, ".ffmpeg.")
        try:
            if not self.download(url, archive_path):
                self.skip(tool, f"{asset} download failed")
            if self.sha256_file(archive_path) != expected:
                self.skip(tool, f"{asset} checksum mismatch")
            try:
                ffmpeg_runtime.extract(archive_path, top, staged)
                if _FFMPEG_BUILD_TAG.match(tag):
                    ffmpeg_runtime.check_identity(staged, target=triple, archive=asset,
                                                  version=top[len("ffmpeg-runtime-"):-len(f"-{triple}")],
                                                  commit=tag[len("release-"):])
            except ffmpeg_runtime.RuntimeArchiveError as exc:
                self.skip(tool, f"{asset}: {exc}")
            set_directory_mode(staged, 0o755)
            problem = self.ffmpeg_runtime_problem(staged)
            if problem:
                self.skip(tool, f"{asset}: {problem}")
            self.replace_dir(tool, staged, release_dir)
        finally:
            archive_path.unlink(missing_ok=True)
            shutil.rmtree(staged, ignore_errors=True)
        self.own_dir(release_dir)
        self.changed = True
        return release_dir

    def prune_ffmpeg_releases(self, triple: str) -> None:
        home = self.ffmpeg_home
        releases = home / "releases"
        if not releases.is_dir() or releases.is_symlink():
            return
        keep = set()
        current = home / "current"
        if current.is_symlink():
            keep.add(Path(os.readlink(current)).name)
        pins = home / "pins"
        if pins.is_dir():
            for pin in pins.iterdir():
                for tag in self.ffmpeg_pinned_tags(pin):
                    keep.add(f"{tag}-{triple}-runtime")
                self.own_file(pin)
        retired = re.compile(rf"^(?:\d{{8}}(?:-r\d+)?|release-[0-9a-f]{{40}})-{re.escape(triple)}(?:-runtime)?$")
        for entry in sorted(releases.iterdir()):
            if entry.is_symlink() or not entry.is_dir():
                continue
            if entry.name in keep:
                self.own_dir(entry)
            elif entry.name.startswith(".ffmpeg.") or retired.match(entry.name):
                shutil.rmtree(entry, ignore_errors=True)
                self.removed.add(entry)
                self.changed = True

    def activate_ffmpeg_release(self, release_dir: Path, tag: str) -> None:
        home = self.ffmpeg_home
        current = home / "current"
        pointed = os.readlink(current) if current.is_symlink() else ""
        linked = True
        for command in FFMPEG_COMMANDS:
            launcher = self.dest / command
            if not launcher.is_symlink() or os.readlink(launcher) != str(home / "current/bin" / command) \
                    or not launcher.exists():
                linked = False
        if pointed == str(release_dir) and linked and self._state_text("ffmpeg") == tag:
            for command in FFMPEG_COMMANDS:
                self.own_file(self.dest / command)
            self.own_dir(release_dir)
            self.own_file(current)
            self.own_file(self.state / "ffmpeg")
            self.current(f"ffmpeg is current ({tag})")
            return
        if pointed != str(release_dir) and not self.switch_symlink(release_dir, current):
            self.skip("ffmpeg", f"could not switch {current}")
        self.own_dir(release_dir)
        self.own_file(current)
        self.write_state("ffmpeg", tag)
        for command in FFMPEG_COMMANDS:
            self._ensure_bundle_link("ffmpeg", home, FFMPEG_COMMANDS, in_bin=True, command=command)
        self.changed = True
        self.ok(f"Installed {self.dest}/ffmpeg and {self.dest}/ffprobe ({tag})")

    def install_ffmpeg(self) -> None:
        triple = self.ffmpeg_triple("ffmpeg")
        release = self.build_release(FFMPEG_REPO, "ffmpeg-runtime", triple)
        if release is None:
            self.unchecked("ffmpeg", "no release found")
            return
        tag = release[0]
        home = self.ffmpeg_home
        for command in FFMPEG_COMMANDS:
            existing = self.dest / command
            if existing.exists() or existing.is_symlink():
                target = os.readlink(existing) if existing.is_symlink() else ""
                if not (self._own_release_target(home, FFMPEG_COMMANDS, target, in_bin=True)
                        or self._own_current_target(home, FFMPEG_COMMANDS, target, in_bin=True)
                        or target == str(home / "current/bin" / command)):
                    self.skip("ffmpeg", f"{existing} is not a dl-managed symlink")
        current = home / "current"
        if current.exists() and not current.is_symlink():
            self.skip("ffmpeg", f"{current} is not a dl-managed symlink")
        try:
            release_dir = self.install_ffmpeg_release("ffmpeg", tag, triple)
        except FfmpegReleaseUnavailable as exc:
            self.unchecked("ffmpeg", str(exc))
            return
        self.activate_ffmpeg_release(release_dir, tag)
        self.prune_ffmpeg_releases(triple)

    def ffmpeg_pinned_tags(self, pin: Path) -> list[str]:
        tags = pin.read_text().split() if pin.is_file() else []
        for tag in tags:
            if not _FFMPEG_TAG.match(tag):
                self.skip("ffmpeg", f"{pin} does not name a release")
        return tags

    def write_ffmpeg_pin(self, tool: str, tags: list[str]) -> None:
        pins = self.ffmpeg_home / "pins"
        if pins.is_symlink() or (pins.exists() and not pins.is_dir()):
            self.skip(tool, f"{pins} is not a directory")
        pin = pins / tool
        if self.ffmpeg_pinned_tags(pin) != tags:
            self.own_missing_dirs(pins)
            pins.mkdir(parents=True, exist_ok=True)
            staged = self.stage_file(pins, ".pin.")
            staged.write_text("".join(f"{tag}\n" for tag in tags))
            os.replace(staged, pin)
            self.changed = True
        self.own_file(pin)

    def ensure_ffmpeg_runtime(self, tool: str, tag: str, *, upstream: str = "",
                              keep_previous: bool = False) -> Path:
        if not re.fullmatch(r"[a-z0-9][a-z0-9-]*", tool):
            self.skip(tool, "not a valid tool name for a runtime pin")
        if not _FFMPEG_TAG.match(tag):
            self.skip(tool, f"{tag!r} is not an ffmpeg-build release tag")
        triple = self.ffmpeg_triple(tool)
        try:
            release_dir = self.install_ffmpeg_release(tool, tag, triple, upstream)
        except FfmpegReleaseUnavailable as exc:
            self.skip(tool, str(exc))
        previous = self.ffmpeg_pinned_tags(self.ffmpeg_home / "pins" / tool) if keep_previous else []
        self.write_ffmpeg_pin(tool, [*[old for old in previous if old != tag], tag])
        self.own_dir(release_dir)
        if not keep_previous:
            self.prune_ffmpeg_releases(triple)
        return release_dir

    def release_previous_ffmpeg_runtimes(self, tool: str, tag: str) -> None:
        self.write_ffmpeg_pin(tool, [tag])
        self.prune_ffmpeg_releases(self.ffmpeg_triple(tool))

    def write_opencode_shim(self, target: Path) -> None:
        staged = self.stage_file(target.parent, ".opencode-shim.")
        staged.write_text(OPENCODE_SHIM + "\n")
        staged.chmod(0o755)
        os.replace(staged, target)
        self.own_file(target)

    def opencode_managed(self) -> bool:
        launcher = self.dest / "opencode"
        if launcher.is_symlink():
            return os.readlink(launcher) == str(self.opencode_home / "bin/opencode")
        if not launcher.is_file() or not os.access(launcher, os.X_OK):
            return False
        try:
            return launcher.read_text().rstrip("\n") == OPENCODE_SHIM
        except OSError:
            return False

    def opencode_legacy(self) -> bool:
        launcher = self.dest / "opencode"
        return launcher.is_file() and not launcher.is_symlink() \
            and (self.state / "opencode").is_file() and self.legacy_binary("opencode")

    def retire_opencode_alias(self) -> None:
        old_state = self.state / "opencode2"
        if not old_state.is_file():
            return
        record = old_state.read_text().strip()
        if record.startswith("opencode2-"):
            self.write_state("opencode", "opencode-" + record[len("opencode2-"):])
        old_state.unlink()
        self.removed.add(old_state)
        for launcher in (self.dest / "opencode2", self.opencode_home / "bin/opencode2"):
            if launcher.is_file() and not launcher.is_symlink():
                try:
                    if launcher.read_text().rstrip("\n") == OPENCODE_SHIM:
                        launcher.unlink()
                        self.removed.add(launcher)
                except OSError:
                    pass

    def install_opencode(self) -> None:
        self.retire_opencode_alias()
        legacy = self.opencode_legacy()
        managed = not legacy and self.opencode_managed()
        if self.installed("opencode") and not legacy and not managed:
            if (self.dest / "opencode").is_file() and not (self.dest / "opencode").is_symlink() \
                    and (self.state / "opencode").is_file() and not self.which("file"):
                self.warn("Warning: file is required to identify the existing OpenCode launcher; keeping it")
            self.current("opencode is installed")
            return
        targets = {("darwin", "aarch64"): "darwin-arm64",
                   ("linux", "x86_64"): "linux-x64", ("linux", "aarch64"): "linux-arm64"}
        if (self.os_name, self.arch) not in targets:
            self.skip("opencode", f"no upstream binary for {self.os_name}/{self.arch}")
        target = targets[(self.os_name, self.arch)]
        ldd_result = self.run(["ldd", "--version"], capture=True) if self.which("ldd") else None
        if self.os_name == "linux" and (host_path(self.env, "/etc/alpine-release").exists()
                or (ldd_result is not None and "musl" in (ldd_result.stdout + ldd_result.stderr).lower())):
            target += "-musl"
        bin_dir = self.opencode_home / "bin"
        binary = bin_dir / "opencode"
        launcher = self.dest / "opencode"
        previous = self._state_text("opencode")
        have = self.installed_harness_version(launcher, "") if legacy else ""
        if binary.exists() or binary.is_symlink():
            if not legacy and (managed or not (launcher.exists() or launcher.is_symlink())) and not binary.is_symlink() and binary.is_file():
                have = self.installed_harness_version(binary, "")
                if not have and managed and re.fullmatch(rf"opencode-{HARNESS_VERSION_CORE}-{target}", previous):
                    have = previous.removeprefix("opencode-").removesuffix(f"-{target}")
            if binary.is_symlink() or not binary.is_file() or (not have and not (managed and previous)):
                self.skip("opencode", f"{binary} already exists")
        version, assets = self.latest_harness_release("opencode", "anomalyco/opencode", "v")
        if self.current_harness_version(have, version):
            self.current("opencode is current")
            record = f"opencode-{have}-{target}"
            if legacy:
                if previous != record:
                    self.write_state("opencode", record)
                    self.changed = True
                return
            self.write_opencode_shim(launcher)
            if previous != record or not managed:
                self.own_file(launcher)
                self.own_file(binary)
                self.write_state("opencode", record)
                self.changed = True
            return
        record = f"opencode-{version}-{target}"
        zipped = self.os_name == "darwin"
        extension = "zip" if zipped else "tar.gz"
        asset = f"opencode-{target}.{extension}"
        digest = self.harness_release_digest("opencode", assets, asset)
        url = f"https://github.com/anomalyco/opencode/releases/download/v{version}/{asset}"
        self.fetch_msg("Downloading opencode ...")
        with tempfile.NamedTemporaryFile(delete=False) as stream:
            archive_path = Path(stream.name)
        if not self.download(url, archive_path):
            archive_path.unlink(missing_ok=True)
            self.skip("opencode", "download failed")
        if self.sha256_file(archive_path) != digest:
            archive_path.unlink(missing_ok=True)
            self.skip("opencode", "checksum mismatch")
        member = self.opencode_zip_member(archive_path) if zipped else self.tar_member(archive_path, "opencode")
        archive_path.unlink(missing_ok=True)
        if not member:
            self.skip("opencode", f"{asset} is missing the opencode binary")
        self.own_missing_dirs(bin_dir)
        bin_dir.mkdir(parents=True, exist_ok=True)
        staged = self.stage_file(bin_dir, ".opencode.")
        staged.write_bytes(member)
        if self.os_name == "darwin":
            self.run(["xattr", "-d", "com.apple.quarantine", str(staged)])
            self.run(["codesign", "-fs", "-", str(staged)], check=True)
        staged.chmod(staged.stat().st_mode | 0o111)
        os.replace(staged, binary)
        self.own_file(binary)
        self.write_opencode_shim(self.dest / "opencode")
        self.write_state("opencode", record)
        self.changed = True
        self.ok(f"Installed {self.dest}/opencode")

    @staticmethod
    def opencode_zip_member(path: Path) -> bytes | None:
        try:
            with zipfile.ZipFile(path) as archive:
                members = [item for item in archive.infolist() if item.filename == "opencode"]
                if len(members) == 1 and stat.S_IFMT(members[0].external_attr >> 16) in (0, stat.S_IFREG):
                    return archive.read(members[0])
        except (OSError, RuntimeError, zipfile.BadZipFile):
            return None
        return None

    def replace_dir(self, tool: str, staged: Path, target: Path) -> None:
        old = None
        if target.exists() or target.is_symlink():
            old = target.parent / f".{tool}-old.{os.getpid()}"
            shutil.rmtree(old, ignore_errors=True)
            try:
                os.replace(target, old)
            except OSError:
                self.skip(tool, f"could not replace {target}")
        try:
            os.replace(staged, target)
        except OSError:
            if old is not None:
                os.replace(old, target)
            self.skip(tool, f"could not install {target}")
        if old is not None:
            shutil.rmtree(old, ignore_errors=True)

    def player_runtime_pin(self, declared: object) -> tuple[str, str]:
        match = re.fullmatch(r"(\d+(?:\.\d+)*)\+(\d{8}(?:-r\d+)?|release-[0-9a-f]{40})", declared.strip()) \
            if isinstance(declared, str) else None
        if match is None:
            self.skip("player", "the release does not declare its FFmpeg runtime as <ffmpeg>+release-<commit>")
        return cast(str, match.group(1)), cast(str, match.group(2))

    def pinned_player_runtime(self) -> Path | None:
        tags = self.ffmpeg_pinned_tags(self.ffmpeg_home / "pins" / "player")
        if len(tags) != 1:
            return None
        release = self.ffmpeg_release_dir(tags[0], self.ffmpeg_triple("player"))
        return None if self.ffmpeg_runtime_problem(release) else release

    def player_smoke(self, executable: Path) -> None:
        result = self.run([str(executable), "--version"], capture=True)
        if result.returncode:
            lines = ((result.stderr or "") + (result.stdout or "")).strip().splitlines()
            self.skip("player", f"the release does not run: {lines[0] if lines else result.returncode}")

    def install_player(self) -> None:
        assets = {("darwin", "aarch64"): ("Player-aarch64-apple-darwin", "zip"),
                  ("linux", "x86_64"): ("player-x86_64-linux-musl", "tar.gz")}
        if (self.os_name, self.arch) not in assets:
            self.skip("player", f"no Player release for {self.os_name}/{self.arch}")
        if self.os_name == "linux" and not _host_userland_is_musl(self.env):
            self.skip("player", "Player is musl-only and this host's userland is glibc")
        stem, legacy = assets[(self.os_name, self.arch)]
        tag = self.latest_tag(f"https://github.com/{PLAYER_REPO}/releases.atom")
        if not tag:
            self.unchecked("player", "no release found")
            return
        if not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._-]*", tag):
            self.skip("player", f"{tag!r} is not a usable release tag")
        base = f"https://github.com/{PLAYER_REPO}/releases/download/{tag}"
        asset_name = self.available_archive(base, stem, legacy)
        url = f"{base}/{asset_name}"
        record_id = self.asset_id(url) if asset_name else ""
        if not record_id:
            self.unchecked("player", f"{stem} archive is unavailable in {tag}")
            return
        record = f"{tag}:{record_id}"
        launcher = self.dest / "player"
        launcher_target = os.readlink(launcher) if launcher.is_symlink() else ""
        runtime = self.pinned_player_runtime()
        current_link = self.player_home / "current"
        linux_target = str(current_link / "bin/player")
        if self.os_name == "darwin":
            if self._state_text("player") == record and runtime is not None and self.player_app.is_dir() \
                    and not self.player_app.is_symlink() and (self.player_exec).is_file() \
                    and os.access(self.player_exec, os.X_OK):
                if launcher_target != str(self.player_exec):
                    self.link_symlink(launcher, str(self.player_exec))
                    self.changed = True
                self.own_dir(self.player_app)
                self.own_dir(runtime)
                self.own_file(self.ffmpeg_home / "pins/player")
                self.own_file(launcher)
                self.own_file(self.state / "player")
                self.current(f"player is current ({tag})")
                return
            if self.player_app.is_symlink() or (self.player_app.exists() and not (self.state / "player").is_file()):
                self.skip("player", f"existing {self.player_app} is not managed by dl")
            if (launcher.exists() or launcher.is_symlink()) and launcher_target != str(self.player_exec):
                self.skip("player", f"existing {launcher} is not managed by dl")
        else:
            if current_link.exists() and not current_link.is_symlink():
                self.skip("player", f"{current_link} is not a dl-managed symlink")
            lib = current_link / "lib"
            if self._state_text("player") == record and runtime is not None and lib.is_symlink() \
                    and Path(os.readlink(lib)) == runtime / "lib" and launcher_target == linux_target \
                    and os.access(launcher, os.X_OK):
                self.own_dir(runtime)
                self.own_dir(Path(os.path.realpath(current_link)))
                self.own_file(current_link)
                self.own_file(self.ffmpeg_home / "pins/player")
                self.own_file(launcher)
                self.own_file(self.state / "player")
                self.current(f"player is current ({tag})")
                return
            legacy = launcher.is_file() and not launcher.is_symlink() and (self.state / "player").is_file()
            if (launcher.exists() or launcher.is_symlink()) and not legacy and launcher_target != linux_target:
                self.skip("player", f"existing {launcher} is not managed by dl")
        self.fetch_msg(f"Downloading {asset_name} ...")
        with tempfile.NamedTemporaryFile(delete=False) as stream:
            archive_path = Path(stream.name)
        if not self.download(url, archive_path):
            archive_path.unlink(missing_ok=True)
            self.skip("player", f"{asset_name} download failed")
        sums_path = Path(tempfile.mkstemp()[1])
        if not self.download(f"{base}/SHA256SUMS", sums_path):
            archive_path.unlink(missing_ok=True)
            sums_path.unlink(missing_ok=True)
            self.skip("player", "SHA256SUMS download failed")
        expected = self.sums_for(sums_path.read_text(), asset_name)
        sums_path.unlink(missing_ok=True)
        if len(expected) != 64 or self.sha256_file(archive_path) != expected:
            archive_path.unlink(missing_ok=True)
            self.skip("player", f"{asset_name} checksum mismatch")
        pinned_before = self.ffmpeg_pinned_tags(self.ffmpeg_home / "pins/player")
        try:
            if self.os_name == "darwin":
                self.install_player_app(archive_path, tag, record)
            else:
                self.install_player_tarball(archive_path, asset_name, tag, record, expected)
        except SkipInstall:
            self.write_ffmpeg_pin("player", pinned_before)
            raise

    def install_player_app(self, archive_path: Path, tag: str, record: str) -> None:
        launcher = self.dest / "player"
        launcher_target = os.readlink(launcher) if launcher.is_symlink() else ""
        self.own_missing_dirs(self.player_apps)
        self.player_apps.mkdir(parents=True, exist_ok=True)
        staged = self.stage_dir(self.player_apps, ".player.")
        try:
            if not self.extract_archive(archive_path, staged):
                self.skip("player", "release archive is invalid")
            app = staged / "Player.app"
            executable = app / "Contents/MacOS/player"
            if not executable.is_file():
                self.skip("player", "release archive is invalid")
            if self.run(["codesign", "--verify", "--deep", "--strict", str(app)]).returncode:
                self.skip("player", "signature verification failed")
            self.run(["xattr", "-dr", "com.apple.quarantine", str(app)])
            try:
                info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
            except (OSError, ValueError, plistlib.InvalidFileException):
                self.skip("player", "Info.plist is unreadable")
            upstream, runtime_tag = self.player_runtime_pin(info.get("PlayerFFmpegRuntime"))
            runtime = self.ensure_ffmpeg_runtime("player", runtime_tag, upstream=upstream, keep_previous=True)
            if self.run(["install_name_tool", "-add_rpath", str(runtime / "lib"), str(executable)]).returncode:
                self.skip("player", "could not add the FFmpeg runtime to the app's library path")
            if self.run(["codesign", "--force", "--deep", "--sign", "-", str(app)]).returncode \
                    or self.run(["codesign", "--verify", "--deep", "--strict", str(app)]).returncode:
                self.skip("player", "signing the app with the FFmpeg runtime path failed")
            self.player_smoke(executable)
            previous = None
            if self.player_app.is_dir():
                previous = Path(tempfile.mkdtemp(prefix=".player-previous.", dir=self.player_apps))
                previous.rmdir()
                try:
                    os.replace(self.player_app, previous)
                except OSError:
                    self.skip("player", "cannot move previous application")
            try:
                os.replace(app, self.player_app)
            except OSError:
                if previous is not None:
                    os.replace(previous, self.player_app)
                self.skip("player", "cannot install application")
        finally:
            archive_path.unlink(missing_ok=True)
            shutil.rmtree(staged, ignore_errors=True)
        if previous is not None:
            shutil.rmtree(previous, ignore_errors=True)
        if launcher_target != str(self.player_exec):
            self.link_symlink(launcher, str(self.player_exec))
        self.own_dir(self.player_app)
        self.own_file(launcher)
        self.write_state("player", record)
        self.release_previous_ffmpeg_runtimes("player", runtime_tag)
        self.changed = True
        self.ok(f"Installed {self.player_app} ({tag})")

    def install_player_tarball(self, archive_path: Path, asset_name: str, tag: str, record: str,
                               digest: str) -> None:
        launcher = self.dest / "player"
        try:
            names = self.tar_names(archive_path)
            if names is None or names.count("player") != 1 or names.count("README") != 1:
                self.skip("player", f"{asset_name} must contain exactly one player binary and one README")
            binary = self.tar_member(archive_path, "player")
            readme = self.tar_member(archive_path, "README")
        finally:
            archive_path.unlink(missing_ok=True)
        if not binary or readme is None:
            self.skip("player", f"{asset_name} could not extract player")
        declared = re.findall(r"^FFmpeg runtime: (\S+)$", readme.decode("utf-8", "replace"), re.M)
        if len(declared) != 1:
            self.skip("player", f"{asset_name} README must declare exactly one FFmpeg runtime")
        upstream, runtime_tag = self.player_runtime_pin(declared[0])
        runtime = self.ensure_ffmpeg_runtime("player", runtime_tag, upstream=upstream, keep_previous=True)
        releases = self.player_home / "releases"
        if releases.is_symlink() or (releases.exists() and not releases.is_dir()):
            self.skip("player", f"{releases} is not a directory")
        self.own_missing_dirs(releases)
        releases.mkdir(parents=True, exist_ok=True)
        release_dir = releases / f"{tag}-{digest[:12]}"
        staged = self.stage_dir(releases, ".player.")
        try:
            (staged / "bin").mkdir()
            (staged / "bin/player").write_bytes(binary)
            (staged / "bin/player").chmod(0o755)
            os.symlink(runtime / "lib", staged / "lib")
            set_directory_mode(staged, 0o755)
            self.player_smoke(staged / "bin/player")
            self.replace_dir("player", staged, release_dir)
        finally:
            shutil.rmtree(staged, ignore_errors=True)
        self.own_dir(release_dir)
        current_link = self.player_home / "current"
        if not self.switch_symlink(release_dir, current_link):
            self.skip("player", f"could not switch {current_link}")
        self.own_file(current_link)
        self.link_symlink(launcher, str(current_link / "bin/player"))
        self.write_state("player", record)
        for entry in sorted(releases.iterdir()):
            if entry != release_dir and entry.is_dir() and not entry.is_symlink():
                shutil.rmtree(entry, ignore_errors=True)
                self.removed.add(entry)
        self.release_previous_ffmpeg_runtimes("player", runtime_tag)
        self.changed = True
        self.ok(f"Installed {launcher} ({tag})")

    def install_ghostty_custom(self) -> None:
        if self.os_name != "darwin":
            self.skip("ghostty-custom", "macOS only")
        if self.arch != "aarch64":
            self.skip("ghostty-custom", "only aarch64 prereleases are published")
        tag = self.latest_tag("https://github.com/joshuarli/ghostty/releases.atom", prefix="release-")
        if not tag:
            self.unchecked("ghostty-custom", "no prerelease found")
            return
        base = f"https://github.com/joshuarli/ghostty/releases/download/{tag}"
        url = f"{base}/{GHOSTTY_CUSTOM_ASSET}"
        record = self.asset_id(url)
        if not record:
            self.unchecked("ghostty-custom", f"{GHOSTTY_CUSTOM_ASSET} is not available in {tag}")
            return
        installed_id = self._state_text("ghostty-custom")
        launcher = self.dest / "ghostty-custom"
        launcher_target = os.readlink(launcher) if launcher.is_symlink() else ""
        if self.ghostty_app.is_dir() and not self.ghostty_app.is_symlink() and installed_id == record \
                and self.ghostty_exec.is_file() and os.access(self.ghostty_exec, os.X_OK) \
                and launcher_target == str(self.ghostty_exec):
            self.own_dir(self.ghostty_app)
            self.own_file(launcher)
            self.own_file(self.state / "ghostty-custom")
            self.current(f"ghostty-custom is current ({tag})")
            return
        if self.ghostty_app.is_symlink() or (self.ghostty_app.exists() and not installed_id):
            self.skip("ghostty-custom", f"existing {self.ghostty_app} is not managed by dl")
        if (launcher.exists() or launcher.is_symlink()) and launcher_target != str(self.ghostty_exec):
            self.skip("ghostty-custom", f"existing {launcher} is not managed by dl")
        self.fetch_msg(f"Downloading {GHOSTTY_CUSTOM_ASSET} ({tag}) ...")
        tmpdir = Path(self.env.get("TMPDIR") or "/tmp")
        archive_path = Path(tempfile.mkstemp(prefix="ghostty-custom.", suffix=".dmg", dir=tmpdir)[1])
        if not self.download(url, archive_path):
            archive_path.unlink(missing_ok=True)
            self.skip("ghostty-custom", "download failed")
        sums_path = Path(tempfile.mkstemp()[1])
        if not self.download(f"{base}/SHA256SUMS", sums_path):
            archive_path.unlink(missing_ok=True)
            sums_path.unlink(missing_ok=True)
            self.skip("ghostty-custom", "SHA256SUMS download failed")
        expected = self.sums_for(sums_path.read_text(), GHOSTTY_CUSTOM_ASSET)
        sums_path.unlink(missing_ok=True)
        if len(expected) != 64 or self.sha256_file(archive_path) != expected:
            archive_path.unlink(missing_ok=True)
            self.skip("ghostty-custom", "checksum mismatch")
        self.own_missing_dirs(self.ghostty_apps)
        self.ghostty_apps.mkdir(parents=True, exist_ok=True)
        staged = self.stage_dir(self.ghostty_apps, ".ghostty-custom.")
        mountpoint = Path(tempfile.mkdtemp(prefix="ghostty-custom-mnt.", dir=tmpdir))
        try:
            if self.run(["hdiutil", "attach", "-nobrowse", "-mountpoint", str(mountpoint), str(archive_path)], capture=True).returncode:
                self.skip("ghostty-custom", "release image is invalid")
            if self.run(["ditto", str(mountpoint / "Ghostty Custom.app"), str(staged / "Ghostty Custom.app")]).returncode \
                    or not (staged / "Ghostty Custom.app/Contents/MacOS/ghostty").is_file():
                self.skip("ghostty-custom", "release archive is invalid")
        finally:
            self.run(["hdiutil", "detach", str(mountpoint)])
            shutil.rmtree(mountpoint, ignore_errors=True)
        archive_path.unlink(missing_ok=True)
        bundle_id = self.run(["plutil", "-extract", "CFBundleIdentifier", "raw", "-o", "-",
                              str(staged / "Ghostty Custom.app/Contents/Info.plist")], capture=True).stdout.strip()
        if bundle_id != GHOSTTY_CUSTOM_BUNDLE_ID:
            self.skip("ghostty-custom", f"bundle id {bundle_id or 'unknown'} does not match {GHOSTTY_CUSTOM_BUNDLE_ID}")
        previous = None
        if self.ghostty_app.is_dir():
            previous = Path(tempfile.mkdtemp(prefix=".ghostty-custom-previous.", dir=self.ghostty_apps))
            previous.rmdir()
            try:
                os.replace(self.ghostty_app, previous)
            except OSError:
                self.skip("ghostty-custom", "cannot move previous application")
        try:
            os.replace(staged / "Ghostty Custom.app", self.ghostty_app)
        except OSError:
            if previous is not None:
                os.replace(previous, self.ghostty_app)
            self.skip("ghostty-custom", "cannot install application")
        shutil.rmtree(staged, ignore_errors=True)
        if previous is not None:
            shutil.rmtree(previous, ignore_errors=True)
        if launcher_target != str(self.ghostty_exec):
            self.link_symlink(launcher, str(self.ghostty_exec))
        self.own_dir(self.ghostty_app)
        self.own_file(launcher)
        self.write_state("ghostty-custom", record)
        self.changed = True
        self.ok(f"Installed {self.ghostty_app} ({tag})")

    def ownership_file(self) -> Path:
        return location(self.env, self.home)

    def require_managed(self, tool: str, path: Path, kind: OwnedKind) -> None:
        if not (path.is_symlink() or path.exists()):
            return
        shape = path.is_dir() if kind == "D" else path.is_file()
        if path.is_symlink() or not shape or not owns(self.ownership_file(), kind, path):
            self.skip(tool, f"existing {path} is not managed by sync")

    def app_agent(self) -> Path:
        return self.home / "Library/LaunchAgents/com.mactop.plist"

    def require_app_slots(self, tool: str) -> None:
        self.require_managed(tool, self.apps / ("mactop.app" if tool == "mactop" else "View.app"), "D")
        if tool == "mactop":
            self.require_managed(tool, self.app_agent(), "F")

    def app_stale(self, tool: str, app: Path) -> bool:
        try:
            return not filecmp.cmp(self.dest / tool, app / "Contents/MacOS" / tool, shallow=False)
        except OSError:
            return True

    @staticmethod
    def os_reason(error: OSError) -> str:
        return f"{error.strerror or error} (os error {error.errno})"

    def swap_app(self, tool: str, app: Path, prefix: str, info: str) -> Path | None:
        """Sign a staged bundle and swap it in; returns the previous bundle moved aside, or None.

        The slots are checked again right before the old bundle moves, because the signing commands
        run for a while. Any failure removes the stage and puts the previous bundle back; if that
        fails too, the failure names where the bundle is parked.
        """
        staged = self.stage_dir(app.parent, prefix)
        previous = None
        parked = False
        try:
            (staged / "Contents/MacOS").mkdir(parents=True)
            shutil.copy2(self.dest / tool, staged / "Contents/MacOS" / tool)
            (staged / "Contents/Info.plist").write_text(info)
            self.run(["codesign", "--force", "--sign", "-", str(staged)], check=True)
            self.run(["xattr", "-dr", "com.apple.quarantine", str(staged)])
            self.require_app_slots(tool)
            if app.exists():
                previous = Path(tempfile.mkdtemp(prefix=f"{prefix[:-1]}-previous.", dir=app.parent))
                previous.rmdir()
                os.replace(app, previous)
                parked = True
            os.replace(staged, app)
        except BaseException as error:
            failures = self.put_back(app, previous) if parked and previous is not None else []
            shutil.rmtree(staged, ignore_errors=True)
            revised = self.with_rollback_failures(error, failures)
            if revised is error:
                raise
            raise revised from error
        return previous

    def put_back(self, app: Path, previous: Path) -> list[str]:
        """Move the parked previous bundle back to `app`, never over something that is there."""
        try:
            if os.path.lexists(app):
                raise FileExistsError(errno.EEXIST, os.strerror(errno.EEXIST))
            os.replace(previous, app)
        except OSError as error:
            return [f"cannot restore {app} from {previous}: {self.os_reason(error)}"]
        return []

    def write_temporary(self, path: Path, data: bytes) -> Path:
        """Create a same-directory temporary file next to `path` with `data`, fsynced.

        The kernel applies the umask to the 0666 creation mode, so no process-wide umask is read or set.
        """
        temporary = path.with_name(f".{path.name}.{os.urandom(6).hex()}")
        fd = os.open(temporary, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o666)
        try:
            try:
                stream = os.fdopen(fd, "wb")
            except BaseException:
                os.close(fd)
                raise
            with stream:
                stream.write(data)
                stream.flush()
                os.fsync(stream.fileno())
        except BaseException:
            temporary.unlink(missing_ok=True)
            raise
        return temporary

    def sync_directory(self, directory: Path) -> None:
        fd = os.open(directory, os.O_RDONLY | getattr(os, "O_DIRECTORY", 0))
        try:
            os.fsync(fd)
        finally:
            os.close(fd)

    def install_mactop_app(self) -> None:
        app = self.apps / "mactop.app"
        agent = self.app_agent()
        self.require_app_slots("mactop")
        self.fetch_msg(f"Installing {app} ...")
        previous = self.swap_app("mactop", app, ".mactop.", MACTOP_INFO)
        self.ok(f"Installed {app}")
        self.own_dir(app)
        self.changed = True
        backup = agent.with_name(f".{agent.name}.previous.{os.urandom(6).hex()}")
        uid = str(os.getuid())
        published = False
        launching = False
        try:
            self.own_missing_dirs(agent.parent)
            agent.parent.mkdir(parents=True, exist_ok=True)
            had = os.path.lexists(agent)
            if had:
                os.link(agent, backup, follow_symlinks=False)
            temporary = self.write_temporary(agent, MACTOP_AGENT.format(program=self.dest).encode())
            try:
                os.replace(temporary, agent)
                published = True
            finally:
                temporary.unlink(missing_ok=True)
            self.sync_directory(agent.parent)
            self.own_file(agent)
            launching = True
            self.run(["launchctl", "bootout", f"gui/{uid}", str(agent)])
            self.run(["launchctl", "bootstrap", f"gui/{uid}", str(agent)], check=True)
            self.run(["launchctl", "kickstart", "-k", f"gui/{uid}/com.mactop"], check=True)
        except BaseException as error:
            failures = self.restore_app(app, previous)
            if published:
                failures += self.restore_agent(agent, backup, uid, launching)
            else:
                backup.unlink(missing_ok=True)
            revised = self.with_rollback_failures(error, failures)
            if revised is error:
                raise
            raise revised from error
        backup.unlink(missing_ok=True)
        if previous is not None:
            shutil.rmtree(previous, ignore_errors=True)
        self.ok(f"Loaded {agent}")

    def restore_app(self, app: Path, previous: Path | None) -> list[str]:
        """Remove the new bundle and put the previous one back; returns what could not be undone."""
        try:
            shutil.rmtree(app)
        except FileNotFoundError:
            pass
        except OSError as error:
            where = f"; previous bundle is at {previous}" if previous is not None else ""
            return [f"cannot remove {app}: {self.os_reason(error)}{where}"]
        return self.put_back(app, previous) if previous is not None else []

    def restore_agent(self, agent: Path, backup: Path, uid: str, launching: bool) -> list[str]:
        """Put the previous plist back, or remove the new one, and when launchctl ran reload what was there."""
        had = os.path.lexists(backup)
        failures: list[str] = []
        try:
            if had:
                os.replace(backup, agent)
            else:
                agent.unlink(missing_ok=True)
        except OSError as error:
            failures.append(f"cannot {'restore' if had else 'remove'} {agent}: {self.os_reason(error)}")
        if not launching:
            return failures
        try:
            self.run(["launchctl", "bootout", f"gui/{uid}/com.mactop"])
        except OSError as error:
            failures.append(str(error))
        if had and not failures:
            try:
                self.run(["launchctl", "bootstrap", f"gui/{uid}", str(agent)], check=True)
            except (InstallError, OSError) as error:
                failures.append(str(error))
        return failures

    def with_rollback_failures(self, error: BaseException, failures: list[str]) -> BaseException:
        """Keep the original failure and append what the rollback could not undo to a failed command; warn for any other error."""
        if not failures:
            return error
        if type(error) is InstallError:
            return InstallError(f"{error}; rollback failed: {'; '.join(failures)}")
        for failure in failures:
            self.warn(f"Warning: rollback failed: {failure}")
        return error

    def install_view_app(self) -> None:
        app = self.apps / "View.app"
        self.require_app_slots("view")
        self.fetch_msg(f"Installing {app} ...")
        previous = self.swap_app("view", app, ".view.", VIEW_INFO)
        if previous is not None:
            shutil.rmtree(previous, ignore_errors=True)
        self.ok(f"Installed {app}")
        self.own_dir(app)
        self.changed = True

    def install(self, tool: str) -> None:
        if not install_enabled(tool, read_switches()):
            self.skip(tool, "disabled in harnesses.json")
        handlers = {
            "fd": lambda: self.install_fd_or_rg("fd"), "rg": lambda: self.install_fd_or_rg("rg"),
            "ast-grep": lambda: self.install_buildlib_command("ast-grep"),
            "bun": lambda: self.install_buildlib_command("bun"),
            "fx": self.install_fx, "dsh": self.install_dsh,
            "cmd": self.install_cmd, "pnpm": self.install_pnpm, "cf": self.install_cf,
            "agent-browser": self.install_agent_browser, "agent-desktop": self.install_agent_desktop, "pi": self.install_pi,
            "antigravity": self.install_antigravity, "agy": self.install_antigravity,
            "muse": self.install_muse, "claude": self.install_claude, "codex": self.install_codex,
            "devin": self.install_devin,
            "opencode": self.install_opencode,
            "ghostty": self.install_ghostty_custom, "ghostty-custom": self.install_ghostty_custom,
            "play": self.install_player, "player": self.install_player,
            "jaq": self.install_jaq, "usr-hook": self.install_usr_hook, "mold": self.install_mold, "nodejs": self.install_nodejs,
            "python3": self.install_python3, "uv": self.install_uv, "node-build": self.install_nodebuild, "zig": self.install_zig,
            "cargo-mutants": lambda: self.install_sha_prerelease(
                "cargo-mutants", CARGO_MUTANTS_REPO, "cargo-mutants", CARGO_MUTANTS_PLATFORMS),
            "cargo-llvm-cov": self.install_cargo_llvm_cov,
            "git": self.install_git, "ffmpeg": self.install_ffmpeg, "ssh": self.install_ssh,
            "oxish": self.install_oxish, "zzz": self.install_zzz, "gluon": self.install_gluon, "bctl": self.install_bctl,
            "ctrs": self.install_ctrs,
            "img": lambda: self.install_sha_prerelease("img", "joshuarli/img", "img"),
            "lz": lambda: self.install_sha_prerelease("lz", "joshuarli/lz", "less"),
        }
        if tool in handlers:
            handlers[tool]()
        else:
            apps = {"mactop": self.apps / "mactop.app", "view": self.apps / "View.app"}
            if tool in apps and self.os_name == "darwin":
                self.require_app_slots(tool)
            self.install_release(tool)
            if tool in apps and self.os_name == "darwin" and (self.dest / tool).exists() \
                    and (self.changed or not apps[tool].is_dir() or self.app_stale(tool, apps[tool])):
                if tool == "mactop":
                    self.install_mactop_app()
                else:
                    self.install_view_app()

    def record_managed_binary(self, prog: str) -> None:
        if (self.state / prog).is_file():
            self.own_file(self.state / prog)
            if self.installed(prog):
                self.own_file(self.dest / prog)

    def python3_install_dir(self, target: str) -> Path | None:
        inner = "/python/bin/python3.15"
        if target.startswith(str(self.python_build_root) + os.sep) and target.endswith(inner):
            return Path(target.removesuffix(inner))
        if target.startswith(str(self.uv_python_root) + os.sep) and target.endswith("/bin/python3.15"):
            return self.uv_python_root
        prefix = str(self.buildlib_cache / "cpython") + os.sep
        if target.startswith(prefix) and target.endswith("/bin/python3.15"):
            return Path(target.removesuffix("/bin/python3.15"))
        return None

    def record_python3_install(self) -> None:
        state = self.state / "python3"
        if not state.is_file() or state.stat().st_size == 0:
            return
        launcher = self.dest / "python3"
        target = os.readlink(launcher) if launcher.is_symlink() else ""
        installed = self.python3_install_dir(target)
        if installed is None or not installed.is_dir():
            return
        self.own_dir(installed)
        self.own_file(launcher)
        self.own_file(state)
        sibling = self.dest / "python3.15"
        if sibling.is_symlink() and os.readlink(sibling) == target:
            self.own_file(sibling)

    def record_managed_installs(self) -> None:
        self.record_agent_desktop_install()
        for prog in ("fd", "rg", "jaq", "usr-hook", "ast-grep", "bun", "fastermod", "tm", "ish", "img", "stuff", "e", "fz",
                     "srv", "mactop", "view", "vault", "gh", "bylaws", "mold", "cf", "player", "slsk",
                     "zzz", "uv", "uvx", "rage", "shellcheck", "less", "devin", "cargo-mutants", "cargo-llvm-cov"):
            self.record_managed_binary(prog)
        if self.installed("rage") and (self.dest / "rage-keygen").is_symlink():
            self.own_file(self.dest / "rage-keygen")
        if (self.state / "cf").is_file() and (self.state / "cf").stat().st_size > 0 and self.cf_root.is_dir():
            self.own_dir(self.cf_root)
        nodejs_current = self.nodejs_root / "current"
        if nodejs_current.is_symlink():
            target = os.readlink(nodejs_current)
            root_str = os.path.normpath(str(self.nodejs_root))
            resolved = os.path.normpath(os.path.join(root_str, target)) if not os.path.isabs(target) else os.path.normpath(target)
            if (resolved == root_str or resolved.startswith(root_str + os.sep)) and os.path.dirname(resolved) == root_str:
                release = Path(resolved).name
                versions = "|".join(re.escape(version) for version in {NODEJS_VERSION, *NODEJS_VERSION_OVERRIDES.values()})
                if re.match(rf"^(?:{versions})-npm\d+\.\d+\.\d+([.-][A-Za-z0-9.-]+)?-"
                            r"(darwin-arm64|linux-x64|linux-arm64|linux-x64-musl|linux-arm64-musl)$", release):
                    release_dir = self.nodejs_root / release
                    if release_dir.is_dir():
                        self.own_dir(self.nodejs_root)
                        self.own_file(nodejs_current)
                        for command in ("node", "npm", "npx"):
                            if (self.dest / command).is_symlink() and os.readlink(self.dest / command) == str(self.nodejs_root / "current/bin" / command):
                                self.own_file(self.dest / command)
        if (self.state / "mold").is_file() and (self.state / "mold").stat().st_size > 0 \
                and (self.dest / "ld.mold").is_symlink() and os.readlink(self.dest / "ld.mold") == "mold":
            self.own_file(self.dest / "ld.mold")
        self.record_python3_install()
        if (self.state / "node-build").is_file() and (self.state / "node-build").stat().st_size > 0:
            target = os.readlink(self.dest / "node-build") if (self.dest / "node-build").is_symlink() else ""
            if target.startswith(str(self.node_build_root) + os.sep) and target.endswith("/node/bin/node"):
                own_dir = Path(target.removesuffix("/node/bin/node"))
                if own_dir.is_dir():
                    self.own_dir(own_dir)
                    self.own_file(self.dest / "node-build")
                    self.own_file(self.state / "node-build")
        if (self.state / "claude").is_file() and (self.state / "claude").stat().st_size > 0:
            target = os.readlink(self.dest / "claude") if (self.dest / "claude").is_symlink() else ""
            if "/../" not in f"/{target}/":
                if target.startswith(str(self.home / ".claude") + os.sep) or target.startswith(str(self.claude_versions) + os.sep):
                    self.own_file(Path(target))
        self.record_managed_binary("fx")
        self.record_managed_binary("codex")
        if (self.state / "codex").is_file() and (self.state / "codex").stat().st_size > 0:
            target = os.readlink(self.dest / "codex") if (self.dest / "codex").is_symlink() else ""
            if self.own_codex_release_target(target):
                mode_host = self.dest / "codex-code-mode-host"
                mode_target = os.readlink(mode_host) if mode_host.is_symlink() else ""
                if mode_target == f"{target.removesuffix('/bin/codex')}/bin/codex-code-mode-host":
                    self.own_file(mode_host)
        for tool, root, binary in (("cmd", self.cmd_root, "cmd"), ("pnpm", self.pnpm_root, "pnpm")):
            if (self.state / tool).is_file() and (self.state / tool).stat().st_size > 0:
                self.own_file(self.state / tool)
                if root.is_dir() and not root.is_symlink() and (root / "bin" / binary).is_file() \
                        and os.access(root / "bin" / binary, os.X_OK) \
                        and (self.dest / binary).is_symlink() and os.readlink(self.dest / binary) == str(root / "bin" / binary):
                    self.own_dir(root)
                    self.own_file(self.dest / binary)
        if (self.state / "pi").is_file() and (self.state / "pi").stat().st_size > 0:
            self.own_file(self.state / "pi")
            launcher = self.dest / "pi"
            if self.pi_root.is_dir() and not self.pi_root.is_symlink() \
                    and (self.pi_root / ".usr-pi-releases").is_file():
                self.own_dir(self.pi_root)
                if launcher.is_symlink() and os.readlink(launcher) == str(self.pi_root / "current/bin/pi"):
                    self.own_file(launcher)
            if self.pi_cache.is_dir() and not self.pi_cache.is_symlink():
                self.own_dir(self.pi_cache)
            if pi_offline.is_legacy_runtime(self.pi_legacy_root):
                self.own_dir(self.pi_legacy_root)
                if launcher.is_symlink() and os.readlink(launcher) == str(self.pi_legacy_root / "bin/pi"):
                    self.own_file(launcher)
        self.record_managed_binary("opencode")
        if (self.state / "opencode").is_file() and (self.state / "opencode").stat().st_size > 0 and self.opencode_managed():
            self.own_file(self.opencode_home / "bin/opencode")
        old_state = self.state / "opencode2"
        if old_state.is_file() and old_state.stat().st_size > 0:
            self.own_file(old_state)
            old_launcher = self.dest / "opencode2"
            if old_launcher.is_file() and not old_launcher.is_symlink():
                try:
                    if old_launcher.read_text().rstrip("\n") == OPENCODE_SHIM:
                        self.own_file(old_launcher)
                        self.own_file(self.opencode_home / "bin/opencode2")
                except OSError:
                    pass
        for prog in ("dsh", "dsh-tui"):
            if (self.state / prog).is_file():
                self.own_file(self.state / prog)
        if ((self.state / "dsh").is_file() and (self.state / "dsh").stat().st_size > 0) or \
                ((self.state / "dsh-tui").is_file() and (self.state / "dsh-tui").stat().st_size > 0):
            if self.dsh_root.is_dir():
                self.own_dir(self.dsh_root)
        if (self.state / "ghostty-custom").is_file() and (self.state / "ghostty-custom").stat().st_size > 0:
            self.own_file(self.state / "ghostty-custom")
            if self.ghostty_app.is_dir() and not self.ghostty_app.is_symlink():
                self.own_dir(self.ghostty_app)
            if (self.dest / "ghostty-custom").is_symlink() and os.readlink(self.dest / "ghostty-custom") == str(self.ghostty_exec):
                self.own_file(self.dest / "ghostty-custom")
        if (self.state / "mactop").is_file() and (self.state / "mactop").stat().st_size > 0:
            if (self.apps / "mactop.app").is_dir():
                self.own_dir(self.apps / "mactop.app")
            agent = self.home / "Library/LaunchAgents/com.mactop.plist"
            if agent.is_file():
                self.own_file(agent)
        if (self.state / "ffmpeg").is_file() and (self.state / "ffmpeg").stat().st_size > 0:
            target = os.readlink(self.ffmpeg_home / "current") if (self.ffmpeg_home / "current").is_symlink() else ""
            if self._own_release_target(self.ffmpeg_home, FFMPEG_COMMANDS, f"{target}/bin/ffmpeg", in_bin=True) and Path(target).is_dir():
                self.own_file(self.state / "ffmpeg")
                self.own_file(self.ffmpeg_home / "current")
                for command in FFMPEG_COMMANDS:
                    if (self.dest / command).is_symlink() and os.readlink(self.dest / command) == str(self.ffmpeg_home / "current/bin" / command):
                        self.own_file(self.dest / command)
        for state_name, tool, home, commands, programs in (
                ("git", "git", self.git_home, GIT_COMMANDS, "bin"),
                ("gluon", "gluon", self.gluon_home, GLUON_COMMANDS, "")):
            record = self._state_text(state_name)
            payload = self.buildlib_cache / tool / record if record else None
            current = home / "current"
            if payload is None or not payload.is_dir() or payload.is_symlink() \
                    or not current.is_symlink() or os.readlink(current) != str(payload):
                continue
            self.own_dir(payload)
            self.own_file(current)
            self.own_file(self.state / state_name)
            for command in commands:
                launcher = self.dest / command
                if launcher.is_symlink() and os.readlink(launcher) == str(current / programs / command):
                    self.own_file(launcher)
        for state_name, tool in (("fd", "fd"), ("rg", "rg"), ("jaq", "jaq"), ("usr-hook", "usr-hook"),
                                 ("ast-grep", "ast-grep"), ("bun", "bun"), ("mold", "mold"),
                                 ("python3", "cpython")):
            record = self._state_text(state_name)
            if not record:
                continue
            payload = self.buildlib_cache / tool / record
            if payload.is_dir() and not payload.is_symlink():
                self.own_dir(payload)
        bctl_current = self.bctl_releases_home / "current"
        if (self.state / "bctl").is_file() and (self.state / "bctl").stat().st_size > 0 and bctl_current.is_symlink():
            target = os.readlink(bctl_current)
            if self._own_release_target(self.bctl_releases_home, BCTL_COMMANDS, f"{target}/bin/bctl", in_bin=True) and Path(target).is_dir():
                self.own_file(self.state / "bctl")
                self.own_file(bctl_current)
                if (self.dest / "bctl").is_symlink() and os.readlink(self.dest / "bctl") == str(bctl_current / "bin/bctl"):
                    self.own_file(self.dest / "bctl")
        pins = self.ffmpeg_home / "pins"
        if pins.is_dir() and not pins.is_symlink():
            for pin in sorted(pins.iterdir()):
                if pin.is_file() and not pin.is_symlink():
                    self.own_file(pin)
        if (self.state / "player").is_file() and (self.state / "player").stat().st_size > 0 \
                and self.os_name == "darwin" and self.player_app.is_dir() and not self.player_app.is_symlink():
            self.own_dir(self.player_app)
        player_current = self.player_home / "current"
        if (self.state / "player").is_file() and self.os_name == "linux" and player_current.is_symlink():
            self.own_file(player_current)
            self.own_dir(Path(os.path.realpath(player_current)))
            if (self.dest / "player").is_symlink() and os.readlink(self.dest / "player") == str(player_current / "bin/player"):
                self.own_file(self.dest / "player")

    def report_unowned_launcher(self, prog: str) -> None:
        launcher = self.dest / prog
        if self.installed(prog) and ("F", launcher) not in set(self.claims):
            self.warn(f"Leaving untracked launcher: {launcher}")
            if launcher.is_symlink():
                target = os.readlink(launcher)
                if target:
                    self.warn(f"Its target is also untracked: {target}")


def _host_userland_is_musl(env: Mapping[str, str]) -> bool:
    if host_path(env, "/etc/alpine-release").exists():
        return True
    try:
        result = subprocess.run(["ldd", "--version"], env=dict(env), text=True, capture_output=True, check=False)
    except OSError:
        return False
    return "musl" in ((result.stdout or "") + (result.stderr or "")).lower()


def default_tools(os_name: str, arch: str, profile: str, server_tools: Path | None = None,
                  *, rustup: bool = False, musl: bool | None = None,
                  harness_switches: dict[str, bool] | None = None) -> list[str]:
    tools = ["fd", "rg"]
    if (os_name, arch) in (("darwin", "aarch64"), ("linux", "x86_64"), ("linux", "aarch64")):
        tools += ["jaq", "usr-hook", "ast-grep", "bun"]
    tools += "codex claude devin opencode pi agy muse fastermod tm ish stuff e fz srv git python3 uv cf agent-browser rage vault".split()
    if (os_name, arch) in (("darwin", "aarch64"), ("linux", "x86_64"), ("linux", "aarch64")):
        tools += ["ffmpeg", "nodejs", "pnpm", "cmd", "syncthing", "shuck", "img", "gluon", "lz", "ctrs", "zig"]
    if (os_name, arch) in (("linux", "x86_64"), ("linux", "aarch64")):
        tools.append("zzz")
    if os_name == "darwin":
        tools += ["mactop", "view", "ghostty-custom"]
        if arch == "aarch64":
            tools.append("agent-desktop")
    if os_name == "darwin" or rustup:
        tools += ["cargo-mutants", "cargo-llvm-cov"]
    tools.append("gh")
    if (os_name, arch) == ("linux", "x86_64"):
        tools.append("mold")
        if musl or (musl is None and _host_userland_is_musl(os.environ)):
            tools.append("player")
    elif (os_name, arch) == ("linux", "aarch64"):
        tools.append("mold")
    if profile == "server":
        if server_tools is None or not server_tools.is_file():
            raise InstallError(f"server tool profile is missing: {server_tools}")
        allowed = set(server_tools.read_text().split())
        tools = [tool for tool in tools if tool in allowed]
    switches = read_switches() if harness_switches is None else harness_switches
    return [tool for tool in tools if install_enabled(tool, switches)]


def _profile(env: dict[str, str]) -> str:
    profile = env.get("DL_PROFILE", "")
    if not profile:
        mode = host_path(env, "/etc/home/install-mode")
        if mode.is_file():
            profile = mode.read_text().strip()
    return profile if profile in ("server", "desktop") else ""


def main(argv: list[str]) -> int:
    import os as os_module
    home = Path(os_module.environ.get("HOME", str(Path.home())))
    installer = Installer(home, env=dict(os_module.environ))
    if argv == ["--list"]:
        repo_root = Path(__file__).resolve().parents[2]
        for tool in default_tools(installer.os_name, installer.arch, _profile(installer.env),
                                  repo_root / "host/alpine/tools-server.txt",
                                  rustup=os.access(home / ".cargo/bin/rustup", os.X_OK)):
            print(tool)
        return 0
    if installer.env.get("DL_RECORD_OWNED") == "true":
        if not installer.env.get("DL_OWNED_FILE"):
            print("✗ DL_OWNED_FILE is required to record installed paths", file=sys.stderr)
            return 1
        installer.record_managed_installs()
        for prog in ("agy", "muse", "claude"):
            installer.report_unowned_launcher(prog)
        claims_path = installer.env.get("SYNC_OWNED_CLAIMS")
        owned_path = installer.env["DL_OWNED_FILE"]
        seen = set()
        try:
            seen = {line for line in Path(owned_path).read_text().splitlines() if line}
        except OSError:
            pass
        with Path(owned_path).open("a") as stream:
            for kind, path in installer.claims:
                line = f"{kind}\t{path}"
                if line not in seen:
                    stream.write(line + "\n")
                    seen.add(line)
        return 0
    if not argv:
        argv = default_tools(installer.os_name, installer.arch, _profile(installer.env),
                             Path(__file__).resolve().parents[2] / "host/alpine/tools-server.txt",
                             rustup=os.access(home / ".cargo/bin/rustup", os.X_OK))
    if len(argv) > 1:
        failed = False
        for tool in argv:
            single = Installer(home, os_name=installer.os_name, arch=installer.arch, env=dict(os_module.environ))
            try:
                single.install(tool)
            except InstallError as exc:
                print(f"✗ {exc}", file=sys.stderr)
                failed = True
        return 1 if failed else 0
    tool = argv[0]
    try:
        installer.install(tool)
    except InstallError as exc:
        print(f"✗ {exc}", file=sys.stderr)
        return 1
    claims_path = installer.env.get("SYNC_OWNED_CLAIMS")
    if claims_path:
        Path(claims_path).write_text("".join(f"{kind}\t{path}\n" for kind, path in installer.claims)
                                     + "".join(f"!\t{path}\n" for path in sorted(installer.removed)))
    owned_path = installer.env.get("DL_OWNED_FILE")
    if owned_path:
        seen = set()
        try:
            seen = {line for line in Path(owned_path).read_text().splitlines() if line}
        except OSError:
            pass
        with Path(owned_path).open("a") as stream:
            for kind, path in installer.claims:
                line = f"{kind}\t{path}"
                if line not in seen:
                    stream.write(line + "\n")
                    seen.add(line)
    changed_path = installer.env.get("SYNC_INSTALL_CHANGED_FILE")
    if changed_path and installer.changed:
        Path(changed_path).write_text("changed\n")
    print("✓ Done.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))

