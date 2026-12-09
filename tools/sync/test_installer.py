"""Installer tests with fake HTTP and fake executables; no network or home effects."""
import hashlib
import io
import shutil
import time
import json
import os
from pathlib import Path
import stat
import sys
import subprocess
import tarfile
import tempfile
import unittest
from unittest.mock import patch

import buildlib.tools
from urllib.error import URLError
import urllib.request
import zipfile

sys.path.insert(0, str(Path(__file__).parent))
import installer
import pi_offline
import pi_release
import usr_hook_release
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "pi"))
import release_cache
from installer import Installer, SkipInstall, default_tools


def subprocess_run(args):
    return subprocess.run(args, capture_output=True, text=True, check=True).stdout.strip()


def atom(entries):
    body = ['<?xml version="1.0" encoding="utf-8"?><feed>']
    for updated, tag in entries:
        body.append(f'<entry><updated>{updated}</updated>'
                    f'<link href="https://github.com/x/y/releases/tag/{tag}"/></entry>')
    body.append("</feed>")
    return "".join(body).encode()


def make_zip(members, executable=()):
    buffer = io.BytesIO()
    with zipfile.ZipFile(buffer, "w") as archive:
        for name, data in members.items():
            info = zipfile.ZipInfo(name)
            info.create_system = 3
            info.external_attr = (0o100755 if name in executable else 0o100644) << 16
            archive.writestr(info, data)
    return buffer.getvalue()


def make_tar(members, mode="w:gz"):
    buffer = io.BytesIO()
    with tarfile.open(fileobj=buffer, mode=mode) as archive:
        for name, data in members.items():
            info = tarfile.TarInfo(name)
            info.size = len(data)
            info.mode = 0o755
            archive.addfile(info, io.BytesIO(data))
    return buffer.getvalue()


def sums(assets):
    return "".join(f"{'a' * 64}  {name}\n" for name in assets).encode()


class LockedRoutes(dict[str, object]):
    lock: Path


class FakeInstaller(Installer):
    def __init__(self, *args, routes=None, **kwargs):
        super().__init__(*args, **kwargs)
        self.routes = routes or {}
        self.fetched = []

    def fetch(self, url, *, ranged=False):
        self.fetched.append(url)
        if url not in self.routes:
            raise URLError(f"no route for {url}")
        route = self.routes[url]
        if isinstance(route, tuple):
            return route
        return route, {}

    def effective_url(self, url):
        return self.routes.get(url + " ->", "")

    def fetch_pinned(self, item, destination):
        def urlopen(request, timeout=None):
            return io.BytesIO(self.fetch(request.full_url)[0])

        with patch.object(urllib.request, "urlopen", urlopen):
            return super().fetch_pinned(item, destination)


class FakeBuildlib:
    """buildlib.tools double: serves lock entries and pinned archives from the routes table."""

    LAYOUTS = {
        "fd": ("", False), "rg": ("", False), "jaq": ("", False),
        "ast-grep": ("", False), "bun": ("bin", True), "gluon": ("", False),
        "git": ("bin", False), "cpython": ("bin", True), "mold": ("bin", True),
    }

    def __init__(self, routes):
        self.routes = routes
        self.calls = []

    def _fetch(self, url):
        if url not in self.routes:
            raise URLError(f"no route for {url}")
        route = self.routes[url]
        return route[0] if isinstance(route, tuple) else route

    def load_lock(self, path):
        return json.loads(Path(path).read_text())

    def cached(self, lock, tool, cache_dir, target=None):
        final = Path(cache_dir) / tool / lock["tools"][tool]["assets"][target]["sha256"]
        program_dir = final / self.LAYOUTS[tool][0]
        if final.is_symlink() or not program_dir.is_dir():
            raise buildlib.tools.ToolError(f"{tool}: locked tool is not installed")
        return program_dir

    def install(self, lock, tool, cache_dir, target=None):
        self.calls.append((tool, target))
        entry = lock["tools"][tool]
        pin = entry["assets"][target]
        url = f"https://github.com/{entry['repository']}/releases/download/{entry['tag']}/{pin['name']}"
        archive = self._fetch(url)
        if len(archive) != pin["size"] or hashlib.sha256(archive).hexdigest() != pin["sha256"]:
            raise RuntimeError("buildlib checksum mismatch")
        bin_subdir, wrapped = self.LAYOUTS[tool]
        cache = Path(cache_dir) / tool
        final = cache / pin["sha256"]
        if final.is_dir() and (final / bin_subdir).is_dir():
            return final / bin_subdir
        cache.mkdir(parents=True, exist_ok=True)
        staging = Path(tempfile.mkdtemp(dir=cache))
        try:
            tree = staging / "tree"
            tree.mkdir()
            with tarfile.open(fileobj=io.BytesIO(archive), mode="r:*") as tar:
                tar.extractall(tree)
            if wrapped:
                payload = next(tree.iterdir())
            else:
                payload = tree
                renamed = payload / f"{entry['product']}-{target}"
                if renamed.is_file():
                    renamed.replace(payload / entry["product"])
                    (payload / entry["product"]).chmod(0o755)
            bin_dir = payload / bin_subdir
            if not bin_dir.is_dir():
                raise RuntimeError("buildlib payload has no bin dir")
            os.rename(payload, final)
        finally:
            shutil.rmtree(staging, ignore_errors=True)
        return final / bin_subdir


class InstallerTests(unittest.TestCase):
    def test_pi_explicit_pin_does_not_fall_back_to_default(self):
        inst = self.make()
        selected = self.root / "headless.pin.json"
        inst.env["USR_PI_RUNTIME_PIN"] = str(selected)
        with patch.object(pi_release, "load_pin", side_effect=pi_offline.OfflinePiError("missing selected pin")) as load:
            with self.assertRaises(SkipInstall):
                inst.install_pi()
        load.assert_called_once_with(selected)
        self.assertFalse(self.dest_path("pi").exists())
        inst.env["USR_PI_RUNTIME_PIN"] = "relative.pin.json"
        with patch.object(pi_release, "load_pin") as load:
            with self.assertRaises(SkipInstall) as error:
                inst.install_pi()
        self.assertIn("must be absolute", str(error.exception))
        load.assert_not_called()

    def test_write_state_replaces_the_record_whole_or_leaves_it(self):
        inst = self.make()
        inst.state.mkdir(parents=True, exist_ok=True)
        inst.write_state("tool", "tool-1.0")
        with self.assertRaises(UnicodeEncodeError):
            inst.write_state("tool", "tool-\ud800")
        self.assertEqual(self.state("tool"), "tool-1.0")
        with patch.object(installer, "durable_sync", side_effect=OSError(5, "Input/output error")):
            with self.assertRaises(OSError):
                inst.write_state("tool", "tool-2.0")
        self.assertEqual(self.state("tool"), "tool-1.0")
        self.assertEqual(sorted(entry.name for entry in inst.state.iterdir()), ["tool"])
        inst.write_state("tool", "tool-2.0")
        self.assertEqual(self.state("tool"), "tool-2.0")

    def test_write_state_keeps_the_record_mode_and_replaces_a_symlink(self):
        inst = self.make()
        inst.state.mkdir(parents=True, exist_ok=True)
        inst.write_state("tool", "tool-1.0")
        os.chmod(inst.state / "tool", 0o600)
        inst.write_state("tool", "tool-2.0")
        self.assertEqual(stat.S_IMODE((inst.state / "tool").stat().st_mode), 0o600)
        outside = self.home / "outside"
        outside.write_text("keep\n")
        os.chmod(outside, 0o640)
        (inst.state / "link").symlink_to(outside)
        inst.write_state("link", "link-1.0")
        self.assertFalse((inst.state / "link").is_symlink())
        self.assertEqual(self.state("link"), "link-1.0")
        self.assertEqual(stat.S_IMODE((inst.state / "link").stat().st_mode), 0o640)
        self.assertEqual(outside.read_text(), "keep\n")
        (inst.state / "folder").mkdir()
        with self.assertRaises(IsADirectoryError):
            inst.write_state("folder", "folder-1.0")
        self.assertEqual(sorted(entry.name for entry in inst.state.iterdir()), ["folder", "link", "tool"])

    def test_github_token_authenticates_only_api_requests(self):
        inst = Installer(self.home, os_name="linux", arch="x86_64", env={"HOME": str(self.home), "GITHUB_TOKEN": "tok"})
        seen = {}

        class Response(io.BytesIO):
            headers: dict[str, str] = {}

        def urlopen(request, timeout=None):
            seen[request.full_url] = request.get_header("Authorization")
            return Response(b"{}")

        with patch.object(installer, "urlopen", urlopen):
            inst.fetch("https://api.github.com/repos/o/r/releases/latest")
            inst.fetch("https://github.com/o/r/releases/download/t/a")
            inst.env.pop("GITHUB_TOKEN")
            inst.fetch("https://api.github.com/repos/o/r/releases")
        self.assertEqual(seen, {
            "https://api.github.com/repos/o/r/releases/latest": "Bearer tok",
            "https://github.com/o/r/releases/download/t/a": None,
            "https://api.github.com/repos/o/r/releases": None,
        })

    def setUp(self):
        desktop = self._testMethodName.startswith("test_agent_desktop")
        # These fixtures exercise helper trust through every ancestor. /workspace
        # can be world-writable in CI; /tmp's sticky directory is explicitly safe.
        self.temp = tempfile.TemporaryDirectory(dir=str(Path("/tmp").resolve()) if desktop else None)
        self.addCleanup(self.temp.cleanup)
        if desktop:
            mac_version = patch.object(installer.platform, "mac_ver", return_value=("27.0", ("", "", ""), "arm64"))
            mac_version.start()
            self.addCleanup(mac_version.stop)
        self.root = Path(self.temp.name)
        self.home = self.root / "home"
        self.bin = self.root / "bin"
        self.bin.mkdir(parents=True)
        self.script("codesign", "#!/bin/sh\nexit ${MOCK_CODESIGN_STATUS:-0}\n")
        self.script("xattr", "#!/bin/sh\nexit 0\n")
        self.script("file", "#!/bin/sh\nfor last; do :; done\nif [ \"$(head -c 2 \"$last\")\" = '#!' ]; then printf 'POSIX shell script\\n'; else printf 'Mach-O 64-bit executable arm64\\n'; fi\n")
        self.script("pnpm", "#!/bin/sh\nexit 0\n")
        self.script("zipinfo", "#!/bin/sh\nexit 0\n")
        self.script("getconf", "#!/bin/sh\nif [ \"$1\" = GNU_LIBC_VERSION ]; then exit ${MOCK_GETCONF_STATUS:-1}; fi\nexit 1\n")
        self.script("ldd", "#!/bin/sh\nprintf 'ldd (GNU libc) 2.39\\n'\n")
        self.script("node", "#!/bin/sh\nprintf '%s\\n' \"${MOCK_NODE_VERSION:-26.14.0}\"\n")
        self.script("npm", f"#!{sys.executable}\n" + '''import json, os, pathlib, sys
args = sys.argv[1:]
log = os.environ.get("NPM_LOG")
if log:
    with open(log, "a") as stream:
        stream.write(json.dumps(args) + chr(10))
if args and args[0] == "view":
    spec = str(args[1])
    versions = json.loads(os.environ.get("MOCK_NPM_VERSIONS", "{}"))
    for package, version in versions.items():
        if spec.startswith(package):
            print(version)
            sys.exit(0)
    sys.exit(1)
if args and args[0] == "--version":
    print(os.environ.get("MOCK_NPM_VERSION", "12.2.2"))
    sys.exit(0)
if args and os.environ.get("MOCK_NPM_FAIL") == "1":
    sys.exit(1)
if args[:2] == ["install", "--global"]:
    prefix = pathlib.Path(args[args.index("--prefix") + 1])
    bin_map = {"command-code": "cmd", "pi-coding-agent": "pi", "dsh-tui": "dsh-tui"}
    prefix_index = args.index("--prefix")
    specs = [arg for arg in args[prefix_index + 1:] if not arg.startswith("--")]
    for spec in specs:
        package = spec.rsplit("@", 1)[0] or spec
        binary = bin_map.get(package.split("/")[-1], os.environ.get("MOCK_NPM_BIN", package.split("/")[-1]))
        if os.environ.get("MOCK_NPM_NO_BIN") != "1":
            target = prefix / "bin" / binary
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_text("#!/bin/sh" + chr(10) + "exit 0" + chr(10))
            target.chmod(0o755)
    if any(spec.startswith("@deepseek-harness-tui/dsh-tui@") for spec in specs):
        patch = prefix / "lib/node_modules/@deepseek-harness-tui/dsh-tui/cordis.patch.yml"
        patch.parent.mkdir(parents=True, exist_ok=True)
        patch.write_text("current" + chr(10))
    sys.exit(0)
if args[:2] == ["uninstall", "--global"]:
    sys.exit(0)
sys.exit(1)
''')

    def script(self, name, text):
        path = self.bin / name
        path.write_text(text)
        path.chmod(0o755)

    def make(self, routes=None, os_name="linux", arch="x86_64", extra_bin=None):
        env = {"HOME": str(self.home), "PATH": f"{self.bin}:/usr/bin:/bin", "SYNC_HOST_ROOT": str(self.root / "host"),
               "TMPDIR": str(self.root), "NPM_LOG": str(self.root / "npm.log"),
               "MOCK_NPM_VERSIONS": json.dumps({
                   "command-code@latest": "1.87.3", "pnpm@latest": "12.16.1",
                   "cf@latest": "3.0.0",
                   "@earendil-works/pi-coding-agent@latest": "1.4.0",
                   "@deepseek-ai/dsh@next": "0.2.1", "@deepseek-harness-tui/dsh-tui": "0.16.0",
                   "npm@latest": "11.9.0"})}
        if extra_bin:
            env["PATH"] = f"{extra_bin}:{env['PATH']}"
        if isinstance(routes, LockedRoutes):
            env["USR_BUILDLIB_LOCK"] = str(routes.lock)
        inst = FakeInstaller(self.home, os_name=os_name, arch=arch, env=env, routes=routes or {})
        return inst

    def dest_path(self, name):
        return self.home / ".local/bin" / name

    def state(self, name):
        return (self.home / ".local/state/dl" / name).read_text().strip()

    def npm_installs(self):
        log = self.root / "npm.log"
        return [json.loads(line) for line in log.read_text().splitlines()] if log.is_file() else []

    BUILDLIB_TRIPLES = {("darwin", "aarch64"): "aarch64-apple-darwin",
                        ("linux", "x86_64"): "x86_64-unknown-linux-musl",
                        ("linux", "aarch64"): "aarch64-unknown-linux-musl"}

    def buildlib_make(self, entries, os_name="linux", arch="x86_64"):
        """Install-ready Installer whose buildlib module serves `entries` from routes.

        Each entry is (tool, repository, tag, product, version, archive, asset_name);
        the target triple comes from os_name/arch like the real installer.
        """
        triple = self.BUILDLIB_TRIPLES[(os_name, arch)]
        tools = {}
        routes = {}
        for tool, repo, tag, product, version, archive, name in entries:
            tools[tool] = {"repository": repo, "tag": tag, "product": product, "version": version,
                           "assets": {triple: {"name": name, "size": len(archive),
                                               "sha256": hashlib.sha256(archive).hexdigest()}}}
            routes[f"https://github.com/{repo}/releases/download/{tag}/{name}"] = archive
        lock = self.root / "tools.lock.json"
        lock.write_text(json.dumps({"schema": 1, "tools": tools}))
        inst = self.make(routes, os_name=os_name, arch=arch)
        self.buildlib = FakeBuildlib(inst.routes)
        self.enterContext(patch.object(buildlib.tools, "load_lock", self.buildlib.load_lock))
        self.enterContext(patch.object(buildlib.tools, "install", self.buildlib.install))
        self.enterContext(patch.object(buildlib.tools, "cached", self.buildlib.cached))
        inst.env["USR_BUILDLIB_LOCK"] = str(lock)
        return inst

    def test_cargo_mutants_installs_fork_prerelease(self):
        import hashlib
        for os_name, arch, target in (
            ("linux", "x86_64", "x86_64-unknown-linux-musl-static"),
            ("darwin", "aarch64", "aarch64-apple-darwin"),
        ):
            with self.subTest(os_name=os_name, arch=arch), tempfile.TemporaryDirectory(dir=self.root) as home:
                self.home = Path(home)
                payload = make_tar({f"cargo-mutants-{target}": b"binary"}, mode="w:xz")
                tag = "release-" + "a" * 40
                base = f"https://github.com/{installer.CARGO_MUTANTS_REPO}/releases/download/{tag}"
                asset = f"cargo-mutants-{target}.tar.xz"
                routes = {
                    f"https://github.com/{installer.CARGO_MUTANTS_REPO}/releases.atom": atom([("2026-01-01", tag)]),
                    f"{base}/{asset}": (payload, {"ETag": "etag"}),
                    f"{base}/SHA256SUMS": f"{hashlib.sha256(payload).hexdigest()}  {asset}\n".encode(),
                }
                inst = self.make(routes, os_name=os_name, arch=arch)
                inst.install("cargo-mutants")
                self.assertEqual(self.dest_path("cargo-mutants").read_bytes(), b"binary")
                self.assertEqual(self.state("cargo-mutants"), f"{tag}:etag")

    def test_cargo_llvm_cov_installs_release_binary(self):
        import hashlib
        for os_name, arch in (("linux", "x86_64"), ("darwin", "aarch64")):
            with self.subTest(os_name=os_name, arch=arch), tempfile.TemporaryDirectory(dir=self.root) as home:
                self.home = Path(home)
                payload = make_tar({"cargo-llvm-cov": b"binary"})
                target, _ = installer.CARGO_LLVM_COV_RELEASES[(os_name, arch)]
                asset = f"cargo-llvm-cov-{target}.tar.gz"
                url = (f"https://github.com/{installer.CARGO_LLVM_COV_REPO}/releases/download/"
                       f"v{installer.CARGO_LLVM_COV_VERSION}/{asset}")
                inst = self.make({url: (payload, {"ETag": "etag"})}, os_name=os_name, arch=arch)
                with patch.dict(installer.CARGO_LLVM_COV_RELEASES,
                                {(os_name, arch): (target, hashlib.sha256(payload).hexdigest())}):
                    inst.install("cargo-llvm-cov")
                self.assertEqual(self.dest_path("cargo-llvm-cov").read_bytes(), b"binary")
                self.assertEqual(self.state("cargo-llvm-cov"), installer.CARGO_LLVM_COV_VERSION)
                fetched = list(inst.fetched)
                inst.install("cargo-llvm-cov")
                self.assertEqual(inst.fetched, fetched)

    def test_cargo_llvm_cov_checksum_mismatch_keeps_previous(self):
        payload = make_tar({"cargo-llvm-cov": b"replacement"})
        target, _ = installer.CARGO_LLVM_COV_RELEASES[("linux", "x86_64")]
        asset = f"cargo-llvm-cov-{target}.tar.gz"
        url = (f"https://github.com/{installer.CARGO_LLVM_COV_REPO}/releases/download/"
               f"v{installer.CARGO_LLVM_COV_VERSION}/{asset}")
        inst = self.make({url: (payload, {"ETag": "etag"})})
        self.dest_path("cargo-llvm-cov").write_bytes(b"previous")
        (inst.state / "cargo-llvm-cov").write_text("old\n")
        with self.assertRaises(SkipInstall) as error:
            inst.install("cargo-llvm-cov")
        self.assertIn("checksum mismatch", error.exception.reason)
        self.assertEqual(self.dest_path("cargo-llvm-cov").read_bytes(), b"previous")
        self.assertEqual(self.state("cargo-llvm-cov"), "old")

    def test_cargo_llvm_cov_skips_unsupported_platform(self):
        inst = self.make(arch="riscv64")
        with self.assertRaises(SkipInstall) as error:
            inst.install("cargo-llvm-cov")
        self.assertIn("no release binary", error.exception.reason)
        self.assertFalse(self.dest_path("cargo-llvm-cov").exists())

    def test_cargo_test_tools_default_gating(self):
        tools = {"cargo-mutants", "cargo-llvm-cov"}
        self.assertTrue(tools <= set(default_tools("darwin", "aarch64", "")))
        self.assertFalse(tools & set(default_tools("linux", "x86_64", "")))
        self.assertTrue(tools <= set(default_tools("linux", "x86_64", "", rustup=True)))
        server_file = self.root / "server.txt"
        server_file.write_text("fd\n")
        self.assertFalse(tools & set(default_tools("linux", "x86_64", "server", server_file, rustup=True)))
        server_file.write_text("fd\ncargo-mutants\ncargo-llvm-cov\n")
        self.assertTrue(tools <= set(default_tools("linux", "x86_64", "server", server_file, rustup=True)))

    def test_tar_xz_single_binary_consumers(self):
        import hashlib
        for tool in ("gh", "img", "lz", "zzz"):
            with self.subTest(tool=tool), tempfile.TemporaryDirectory(dir=self.root) as home:
                self.home = Path(home)
                target = "x86_64-unknown-linux-musl" if tool == "gh" else "x86_64-unknown-linux-musl-static"
                member = f"{tool}-{target}" if tool != "zzz" else "zzz-linux-musl-static-x86_64"
                repo = {"gh": "joshuarli/gh", "img": "joshuarli/img", "lz": "joshuarli/lz", "zzz": "laputa-systems/zzz"}[tool]
                tag = "release-" + "a" * 40
                base = f"https://github.com/{repo}/releases/download/{tag}"
                payload = make_tar({member: b"binary"}, mode="w:xz")
                asset = member + ".tar.xz"
                routes = {f"https://github.com/{repo}/releases.atom": atom([("2026-01-01", tag)]),
                          f"{base}/{asset}": (payload, {"ETag": "etag"}),
                          f"{base}/SHA256SUMS": f"{hashlib.sha256(payload).hexdigest()}  {asset}\n".encode()}
                self.make(routes).install(tool)
                dest = self.dest_path("less" if tool == "lz" else tool)
                self.assertEqual(dest.read_bytes(), b"binary")
                self.assertTrue(os.access(dest, os.X_OK))

    def test_archive_extraction_symlink_confinement(self):
        inst = self.make()
        for fmt in ("zip", "tar"):
            for case in ("escape", "absolute_link", "through_link", "parent", "absolute", "valid"):
                with self.subTest(fmt=fmt, case=case), tempfile.TemporaryDirectory(dir=self.root) as tmp:
                    root = Path(tmp)
                    archive_path = root / "archive"
                    entries = {"escape": [("link", "symlink", "../outside")],
                               "absolute_link": [("link", "symlink", "/outside")],
                               "through_link": [("inside", "dir", ""), ("link", "symlink", "inside"), ("link/file", "file", "data")],
                               "parent": [("../outside", "file", "data")],
                               "absolute": [("/outside", "file", "data")],
                               "valid": [("inside", "file", "data"), ("link", "symlink", "inside")]}[case]
                    if fmt == "zip":
                        with zipfile.ZipFile(archive_path, "w") as archive:
                            for name, kind, data in entries:
                                info = zipfile.ZipInfo(name)
                                info.create_system = 3
                                info.external_attr = (0o120777 if kind == "symlink" else 0o40755 if kind == "dir" else 0o100755) << 16
                                if kind == "dir":
                                    info.filename += "/"
                                archive.writestr(info, data)
                    else:
                        with tarfile.open(archive_path, "w:xz") as archive:
                            for name, kind, data in entries:
                                info = tarfile.TarInfo(name)
                                if kind == "dir":
                                    info.type = tarfile.DIRTYPE
                                    archive.addfile(info)
                                elif kind == "symlink":
                                    info.type, info.linkname = tarfile.SYMTYPE, data
                                    archive.addfile(info)
                                else:
                                    info.size, info.mode = len(data), 0o755
                                    archive.addfile(info, io.BytesIO(data.encode()))
                    target = root / "extract"
                    target.mkdir()
                    result = inst.extract_archive(archive_path, target)
                    self.assertEqual(result, case == "valid")
                    if case == "valid":
                        self.assertEqual((target / "link").read_text(), "data")

    def test_release_install_current_and_unknown(self):
        asset = "gh-x86_64-unknown-linux-musl"
        url = f"https://github.com/joshuarli/gh/releases/download/v1/{asset}.zip"
        routes = {"https://github.com/joshuarli/gh/releases.atom": atom([("2024-01-01", "v1")]),
                  url: (b"zip", {"ETag": "etag-1"})}
        inst = self.make(routes)
        with patch.object(inst, "zip_member", return_value=b"binary"):
            inst.install_release("gh")
        self.assertEqual(self.dest_path("gh").read_bytes(), b"binary")
        self.assertEqual(self.state("gh"), "etag-1")
        self.assertIn(("F", self.dest_path("gh")), inst.claims)
        inst = self.make(routes)
        with patch.object(inst, "zip_member", return_value=b"binary"):
            inst.install_release("gh")
        self.assertFalse(inst.changed)
        with self.assertRaises(SkipInstall):
            inst.install_release("nope")

    def test_macos_only_tools_are_skipped_on_linux_without_a_glibc_fallback(self):
        for tool, repo in (("mactop", "mactop"), ("view", "view"), ("bylaws", "swift-bylaws")):
            with self.subTest(tool=tool):
                url = f"https://github.com/joshuarli/{repo}/releases/download/v1/{tool}-x86_64-unknown-linux-gnu.tar.xz"
                routes = {f"https://github.com/joshuarli/{repo}/releases.atom": atom([("2024-01-01", "v1")]),
                          url: (b"archive", {"ETag": "etag-1"})}
                inst = self.make(routes)
                with self.assertRaisesRegex(SkipInstall, "no linux musl release is published"):
                    inst.install_release(tool)
                self.assertFalse(self.dest_path(tool).exists())

    def test_release_missing_asset_keeps_installed_and_skips_uninstalled(self):
        routes = {"https://github.com/laputa-systems/srv/releases.atom": atom([("2024-01-01", "release-1")])}
        inst = self.make(routes, os_name="darwin", arch="aarch64")
        with self.assertRaises(SkipInstall):
            inst.install_release("srv")
        dest = self.dest_path("srv")
        dest.write_bytes(b"old")
        (self.home / ".local/state/dl/srv").write_text("old-etag\n")
        inst = self.make(routes, os_name="darwin", arch="aarch64")
        inst.install_release("srv")
        self.assertEqual(dest.read_bytes(), b"old")
        self.assertEqual(self.state("srv"), "old-etag")

    def test_asset_id_reads_a_bounded_body_when_the_server_ignores_range(self):
        class Unranged:
            """A 200 response to a ranged request whose body is far larger than any buffer, counting what is read."""

            headers = {"ETag": '  "unranged"  '}

            def __init__(self):
                self.read_bytes = 0

            def __enter__(self):
                return self

            def __exit__(self, *_):
                return False

            def read(self, amount: int | None = -1) -> bytes:
                if amount is None or amount < 0:
                    raise AssertionError("read the whole body of a ranged probe")
                self.read_bytes += amount
                return b"\0" * amount

        response = Unranged()
        inst = Installer(self.home, os_name="darwin", arch="aarch64",
                         env={"HOME": str(self.home), "PATH": f"{self.bin}:/usr/bin:/bin"})
        with patch.object(installer, "urlopen", lambda *_args, **_kwargs: response):
            self.assertEqual(inst.asset_id("https://example.test/asset"), '"unranged"')
        self.assertEqual(response.read_bytes, 65536)

    def test_empty_url_is_a_failed_fetch_not_a_value_error(self):
        inst = Installer(self.home, os_name="darwin", arch="aarch64",
                         env={"HOME": str(self.home), "PATH": f"{self.bin}:/usr/bin:/bin"})
        self.assertEqual(inst.asset_id(""), "")
        self.assertEqual(inst.fetch_text(""), "")
        self.assertEqual(inst.effective_url(""), "")
        self.assertFalse(inst.download("", self.root / "out"))

    def test_release_shuck_installs_as_shellcheck(self):
        asset = "shuck-aarch64-apple-darwin"
        url = f"https://github.com/joshuarli/shck/releases/download/release-1/{asset}.zip"
        routes = {"https://github.com/joshuarli/shck/releases.atom": atom([("2024-01-01", "release-1")]),
                  url: (b"zip", {"ETag": "e"})}
        inst = self.make(routes, os_name="darwin", arch="aarch64")
        with patch.object(inst, "zip_member", return_value=b"binary"):
            inst.install_release("shuck")
        self.assertTrue(self.dest_path("shellcheck").is_file())

    def sha_prerelease_routes(self, tool, payload, *, target="aarch64-apple-darwin", digest=None, sums_asset=None):
        import hashlib
        asset = f"{tool}-{target}"
        zip_bytes = make_zip({asset: payload}, executable=[asset])
        digest = digest or hashlib.sha256(zip_bytes).hexdigest()
        tag = "release-" + "a" * 40
        base = f"https://github.com/joshuarli/{tool}/releases/download/{tag}"
        routes = {f"https://github.com/joshuarli/{tool}/releases.atom": atom([("2024-01-01", tag)]),
                  f"{base}/{asset}.zip": (zip_bytes, {"ETag": f"{tool}-etag"}),
                  f"{base}/SHA256SUMS": f"{digest}  {sums_asset or asset + '.zip'}\n".encode()}
        return routes, base, asset, tag

    def lz_routes(self, payload, digest=None, sums_asset=None):
        return self.sha_prerelease_routes("lz", payload, digest=digest, sums_asset=sums_asset)

    def test_img_public_prerelease_targets_and_current(self):
        for os_name, arch, target in [("darwin", "aarch64", "aarch64-apple-darwin"),
                                      ("linux", "x86_64", "x86_64-unknown-linux-musl-static"),
                                      ("linux", "aarch64", "aarch64-unknown-linux-musl-static")]:
            with self.subTest(os_name=os_name, arch=arch):
                payload = f"binary-{os_name}-{arch}".encode()
                routes, base, asset, tag = self.sha_prerelease_routes("img", payload, target=target)
                inst = self.make(routes, os_name=os_name, arch=arch)
                (self.home / ".local/state/dl/img").unlink(missing_ok=True)
                inst.install("img")
                self.assertEqual(self.dest_path("img").read_bytes(), payload)
                self.assertEqual(self.state("img"), f"{tag}:img-etag")
                self.assertIn(("F", self.dest_path("img")), inst.claims)
                inst.changed = False
                inst.install("img")
                self.assertFalse(inst.changed)

    def test_img_bad_checksum_preserves_existing_binary(self):
        routes, base, asset, tag = self.sha_prerelease_routes("img", b"new", digest="0" * 64)
        inst = self.make(routes, os_name="darwin", arch="aarch64")
        dest = self.dest_path("img")
        dest.write_bytes(b"previous")
        (self.home / ".local/state/dl/img").write_text("old-etag\n")
        with self.assertRaises(SkipInstall) as ctx:
            inst.install("img")
        self.assertIn("checksum mismatch", str(ctx.exception))
        self.assertEqual(dest.read_bytes(), b"previous")
        self.assertEqual(self.state("img"), "old-etag")
        self.assertFalse(list(dest.parent.glob(".img.*")))

    def test_lz_installs_as_less(self):
        payload = b"binary"
        routes, base, asset, tag = self.lz_routes(payload)
        inst = self.make(routes, os_name="darwin", arch="aarch64")
        inst.install("lz")
        self.assertEqual(self.dest_path("less").read_bytes(), payload)
        self.assertTrue(os.access(self.dest_path("less"), os.X_OK))
        self.assertEqual(self.state("less"), f"{tag}:lz-etag")
        self.assertIn(("F", self.dest_path("less")), inst.claims)

    def test_lz_bad_checksum_preserves_existing_binary(self):
        payload = b"binary"
        routes, base, asset, tag = self.lz_routes(payload, digest="0" * 64)
        inst = self.make(routes, os_name="darwin", arch="aarch64")
        dest = self.dest_path("less")
        dest.write_bytes(b"old")
        (self.home / ".local/state/dl/less").write_text("old-etag\n")
        with self.assertRaises(SkipInstall) as ctx:
            inst.install("lz")
        self.assertIn("checksum mismatch", str(ctx.exception))
        self.assertEqual(dest.read_bytes(), b"old")
        self.assertEqual(self.state("less"), "old-etag")

    def test_lz_skips_unsupported_platforms(self):
        inst = self.make({}, os_name="darwin", arch="x86_64")
        with self.assertRaises(SkipInstall):
            inst.install("lz")
        inst = self.make({}, os_name="linux", arch="arm64")
        with self.assertRaises(SkipInstall):
            inst.install("lz")

    def _stuff_routes(self, payload, target="x86_64-unknown-linux-musl", digest=None, sums_asset=None):
        import hashlib
        digest = digest or hashlib.sha256(payload).hexdigest()
        asset = f"stuff-{target}"
        base = "https://github.com/laputa-systems/stuff/releases/download/v1"
        routes = {"https://github.com/laputa-systems/stuff/releases.atom": atom([("2024-01-01", "v1")]),
                  f"{base}/{asset}": (payload, {"ETag": "e"}),
                  f"{base}/SHA256SUMS": f"{digest}  {sums_asset or asset}\n".encode()}
        return routes, base, asset

    def test_stuff_installs_raw_asset_with_sha256sums(self):
        payload = b"#!/bin/sh\nexit 0\n"
        routes, base, asset = self._stuff_routes(payload)
        inst = self.make(routes)
        inst.install_release("stuff")
        self.assertEqual(self.dest_path("stuff").read_bytes(), payload)
        self.assertTrue(os.access(self.dest_path("stuff"), os.X_OK))
        self.assertEqual(self.state("stuff"), "e")
        self.assertIn(("F", self.dest_path("stuff")), inst.claims)
        self.assertEqual({url for url in inst.fetched if "/releases/download/" in url},
                         {f"{base}/{asset}", f"{base}/SHA256SUMS"})
        self.assertFalse(any(url.endswith(".zip") for url in inst.fetched))

    def test_stuff_rejects_checksum_mismatch_and_keeps_existing_binary(self):
        payload = b"#!/bin/sh\nexit 0\n"
        routes, base, asset = self._stuff_routes(payload, digest="0" * 64)
        inst = self.make(routes)
        dest = self.dest_path("stuff")
        dest.write_bytes(b"old")
        (self.home / ".local/state/dl/stuff").write_text("old-etag\n")
        with self.assertRaises(SkipInstall) as ctx:
            inst.install_release("stuff")
        self.assertIn("checksum mismatch", str(ctx.exception))
        self.assertEqual(dest.read_bytes(), b"old")
        self.assertEqual(self.state("stuff"), "old-etag")

    def test_stuff_rejects_missing_sha256sums_entry_and_keeps_existing_binary(self):
        payload = b"#!/bin/sh\nexit 0\n"
        routes, base, asset = self._stuff_routes(payload, sums_asset="stuff-aarch64-apple-darwin")
        inst = self.make(routes)
        dest = self.dest_path("stuff")
        dest.write_bytes(b"old")
        (self.home / ".local/state/dl/stuff").write_text("old-etag\n")
        with self.assertRaises(SkipInstall) as ctx:
            inst.install_release("stuff")
        self.assertIn("SHA256SUMS", str(ctx.exception))
        self.assertEqual(dest.read_bytes(), b"old")
        self.assertEqual(self.state("stuff"), "old-etag")

    def agent_browser_payload(self, version="0.43.0"):
        return (f'#!/bin/sh\n'
                f'if [ "$1" = "--version" ]; then echo "agent-browser {version}"; '
                f'elif [ "$1" = "skills" ] && [ "$2" = "get" ]; then '
                f'binary="$0"; if [ -L "$binary" ]; then binary="$(readlink "$binary")"; fi; '
                f'cat "$(dirname "$binary")/../skill-data/$3/SKILL.md"; '
                f'else exit 2; fi\n').encode()

    def agent_browser_routes(self, payload, digest=None, *, version="0.43.0", corrupt_skills=False, skills_archive=None):
        import base64
        import hashlib
        digest = digest or hashlib.sha256(payload).hexdigest()
        asset = "agent-browser-linux-musl-x64"
        tag = f"v{version}"
        skill_files = {
            f"package/skill-data/{name}/SKILL.md": f"---\nname: {name}\n---\n# {name}\n".encode()
            for name in ("core", "webmcp-gen", "modern-web-guidance")
        }
        skill_files["package/skill-data/core/references/commands.md"] = b"# Commands\n"
        archive = skills_archive if skills_archive is not None else make_tar(skill_files)
        integrity = base64.b64encode(hashlib.sha512(archive).digest()).decode()
        if corrupt_skills:
            integrity = base64.b64encode(b"\0" * 64).decode()
        npm_url = f"https://registry.npmjs.org/agent-browser/-/agent-browser-{version}.tgz"
        release = {"tag_name": tag, "assets": [{"name": asset, "digest": f"sha256:{digest}"},
                                                  {"name": "agent-browser-darwin-arm64", "digest": "sha256:" + "b" * 64}]}
        metadata = {"version": version, "dist": {"integrity": f"sha512-{integrity}", "tarball": npm_url}}
        return {"https://api.github.com/repos/vercel-labs/agent-browser/releases/latest": json.dumps(release).encode(),
                f"https://github.com/vercel-labs/agent-browser/releases/download/{tag}/{asset}": payload,
                f"https://registry.npmjs.org/agent-browser/{version}": json.dumps(metadata).encode(),
                npm_url: archive}

    def test_agent_browser_release_binary_replaces_npm_install(self):
        payload = self.agent_browser_payload()
        npm_root = self.home / ".local/share/agent-browser"
        (npm_root / "lib/node_modules/agent-browser/bin").mkdir(parents=True)
        (npm_root / "bin").mkdir()
        (npm_root / "bin/agent-browser").symlink_to(npm_root / "lib/node_modules/agent-browser/bin/agent-browser")
        self.dest_path("agent-browser").parent.mkdir(parents=True, exist_ok=True)
        self.dest_path("agent-browser").symlink_to(npm_root / "bin/agent-browser")
        state = self.home / ".local/state/dl/agent-browser"
        state.parent.mkdir(parents=True, exist_ok=True)
        state.write_text("0.42.0\n")
        routes = self.agent_browser_routes(payload)
        inst = self.make(routes)
        inst.install_agent_browser()
        launcher = self.dest_path("agent-browser")
        self.assertTrue(launcher.is_symlink())
        self.assertEqual(launcher.resolve().read_bytes(), payload)
        self.assertEqual(subprocess_run([str(launcher), "--version"]), "agent-browser 0.43.0")
        release_root = launcher.resolve().parent.parent
        self.assertTrue((release_root / "skill-data/core/references/commands.md").is_file())
        for name in ("core", "webmcp-gen", "modern-web-guidance"):
            self.assertIn(f"name: {name}", subprocess_run([str(launcher), "skills", "get", name]))
        self.assertTrue(self.state("agent-browser").startswith("v0.43.0:"))
        self.assertFalse(npm_root.exists())
        inst = self.make(routes)
        inst.install_agent_browser()
        self.assertFalse(inst.changed)
        self.assertEqual(inst.fetched, ["https://api.github.com/repos/vercel-labs/agent-browser/releases/latest"])

    def test_agent_browser_release_migrates_existing_native_binary(self):
        payload = self.agent_browser_payload()
        dest = self.dest_path("agent-browser")
        dest.parent.mkdir(parents=True, exist_ok=True)
        dest.write_bytes(payload)
        state = self.home / ".local/state/dl/agent-browser"
        state.parent.mkdir(parents=True, exist_ok=True)
        state.write_text("v0.43.0:" + "f" * 64 + "\n")
        inst = self.make(self.agent_browser_routes(payload))
        inst.install_agent_browser()
        self.assertTrue(dest.is_symlink())
        self.assertIn("name: core", subprocess_run([str(dest), "skills", "get", "core"]))

    def test_agent_browser_bad_skill_bundle_keeps_existing_binary(self):
        payload = self.agent_browser_payload()
        dest = self.dest_path("agent-browser")
        dest.parent.mkdir(parents=True, exist_ok=True)
        dest.write_bytes(payload)
        state = self.home / ".local/state/dl/agent-browser"
        state.parent.mkdir(parents=True, exist_ok=True)
        state.write_text("v0.42.0:" + "f" * 64 + "\n")
        for mode in ("checksum", "missing", "traversal"):
            if mode == "traversal":
                archive = make_tar({"package/skill-data/../../escape": b"bad"})
            elif mode == "missing":
                archive = make_tar({"package/skill-data/core/SKILL.md": b"core"})
            else:
                archive = None
            routes = self.agent_browser_routes(payload, corrupt_skills=mode == "checksum", skills_archive=archive)
            inst = self.make(routes)
            with self.subTest(mode=mode), self.assertRaises(SkipInstall):
                inst.install_agent_browser()
            self.assertEqual(dest.read_bytes(), payload)
            self.assertFalse(dest.is_symlink())
            self.assertEqual(self.state("agent-browser"), "v0.42.0:" + "f" * 64)
            self.assertFalse((self.home / "escape").exists())
            releases = self.home / ".local/share/agent-browser-native/releases"
            if releases.exists():
                self.assertFalse(list(releases.iterdir()))

    def test_agent_browser_refuses_mismatch_unmanaged_and_unsupported(self):
        payload = self.agent_browser_payload()
        inst = self.make(self.agent_browser_routes(payload, digest="0" * 64))
        with self.assertRaises(SkipInstall):
            inst.install_agent_browser()
        self.assertFalse(self.dest_path("agent-browser").exists())
        self.assertEqual(list(self.dest_path("agent-browser").parent.glob(".agent-browser.*")), [])
        self.dest_path("agent-browser").write_text("mine")
        inst = self.make(self.agent_browser_routes(payload))
        with self.assertRaises(SkipInstall):
            inst.install_agent_browser()
        self.assertEqual(self.dest_path("agent-browser").read_text(), "mine")
        inst = self.make({}, os_name="linux", arch="riscv64")
        with self.assertRaises(SkipInstall):
            inst.install_agent_browser()

    def test_agent_browser_rejects_downgrade_below_v043(self):
        payload = self.agent_browser_payload("0.42.0")
        inst = self.make(self.agent_browser_routes(payload, version="0.42.0"))
        with self.assertRaises(SkipInstall):
            inst.install_agent_browser()
        self.assertFalse(self.dest_path("agent-browser").exists())

    def agent_desktop_payload(self, version="1.3.1", *, bad_skill=False, arch="aarch64", os_name="macos"):
        responses = {"version": {"ok": True, "data": {"version": version, "target": arch, "os": os_name}}}
        for name, canonical in (("desktop", "agent-desktop"), ("platform", "agent-desktop-macos")):
            responses[f"skills get {name}"] = {
                "ok": not bad_skill, "data": {"skill": canonical, "content": f"---\nname: {canonical}\n---\n"}}
        cases = "\n".join(f"'{command}') printf '%s\\n' '{json.dumps(response)}';;"
                          for command, response in responses.items())
        return f'#!/bin/sh\ncase "$*" in\n{cases}\n*) exit 2;;\nesac\n'.encode()

    def agent_desktop_routes(self, *, version="1.3.1", arch="aarch64", archive=None, digest=None,
                             binary_version=None, binary_arch=None, os_name="macos", bad_skill=False):
        archive = archive if archive is not None else make_tar({
            "agent-desktop": self.agent_desktop_payload(binary_version or version, bad_skill=bad_skill,
                                                        arch=binary_arch or arch, os_name=os_name),
            "agent-desktop-macos-helper": b"#!/bin/sh\n# packaged helper\nexit 0\n"})
        asset = f"agent-desktop-v{version}-{arch}-apple-darwin.tar.gz"
        digest = digest or hashlib.sha256(archive).hexdigest()
        metadata = {"tag_name": f"v{version}", "assets": [{"name": asset, "digest": f"sha256:{digest}"}]}
        return {"https://api.github.com/repos/vercel-labs/agent-desktop/releases/latest": json.dumps(metadata).encode(),
                f"https://github.com/vercel-labs/agent-desktop/releases/download/v{version}/{asset}": archive}

    def test_agent_desktop_installs_macos_arm64_and_recovers_ownership(self):
        routes = self.agent_desktop_routes()
        inst = self.make(routes, os_name="darwin", arch="aarch64")
        with patch.object(inst, "run", wraps=inst.run) as run:
            inst.install("agent-desktop")
        calls = [call.args[0] for call in run.call_args_list]
        self.assertEqual([call[1:] for call in calls],
                         [["version"], ["skills", "get", "desktop"], ["skills", "get", "platform"]])
        launcher = self.dest_path("agent-desktop")
        self.assertTrue(launcher.is_symlink())
        binary = launcher.resolve()
        helper = binary.with_name("agent-desktop-macos-helper")
        self.assertEqual(binary.read_bytes(), self.agent_desktop_payload())
        self.assertEqual(helper.read_bytes(), b"#!/bin/sh\n# packaged helper\nexit 0\n")
        self.assertFalse(helper.is_symlink())
        self.assertEqual(helper.stat().st_nlink, 1)
        self.assertEqual(helper.stat().st_mode & 0o777, 0o755)
        self.assertFalse(self.dest_path("agent-desktop-macos-helper").exists())
        self.assertEqual(json.loads(subprocess_run([str(launcher), "version"]))["data"]["version"], "1.3.1")
        self.assertFalse(self.npm_installs())
        rerun = self.make(routes, os_name="darwin", arch="aarch64")
        rerun.install_agent_desktop()
        self.assertFalse(rerun.changed)
        self.assertEqual(rerun.fetched, ["https://api.github.com/repos/vercel-labs/agent-desktop/releases/latest"])
        recovered = self.make({}, os_name="darwin", arch="aarch64")
        recovered.record_managed_installs()
        for claim in (("D", binary.parent.parent), ("F", launcher),
                      ("F", inst.agent_desktop_root / "current"), ("F", inst.state / "agent-desktop")):
            self.assertIn(claim, recovered.claims)
        helper.unlink()
        recovered = self.make({}, os_name="darwin", arch="aarch64")
        self.assertFalse(recovered.record_agent_desktop_install())
        self.assertNotIn(("F", launcher), recovered.claims)
        with self.assertRaisesRegex(SkipInstall, "move it aside and rerun"):
            rerun.install_agent_desktop()

    def test_agent_desktop_bad_upgrade_preserves_complete_previous_bundle(self):
        inst = self.make(self.agent_desktop_routes(), os_name="darwin", arch="aarch64")
        inst.install_agent_desktop()
        launcher = self.dest_path("agent-desktop")
        old_binary = launcher.resolve()
        old_state = self.state("agent-desktop")
        missing_helper = make_tar({"agent-desktop": self.agent_desktop_payload("1.3.2")})
        traversal = make_tar({"../escaped": b"bad", "agent-desktop-macos-helper": b"bad"})
        invalid = {
            "checksum": {"digest": "0" * 64}, "missing helper": {"archive": missing_helper},
            "archive traversal": {"archive": traversal}, "invalid archive": {"archive": b"invalid"},
            "wrong version": {"binary_version": "1.3.0"}, "bad skills": {"bad_skill": True},
            "wrong architecture": {"binary_arch": "x86_64"}, "wrong OS": {"os_name": "linux"},
        }
        for name, options in invalid.items():
            with self.subTest(name=name):
                failed = self.make(self.agent_desktop_routes(version="1.3.2", **options),
                                   os_name="darwin", arch="aarch64")
                with self.assertRaises(SkipInstall):
                    failed.install_agent_desktop()
                self.assertEqual(launcher.resolve(), old_binary)
                self.assertEqual(old_binary.read_bytes(), self.agent_desktop_payload())
                self.assertTrue(old_binary.with_name("agent-desktop-macos-helper").is_file())
                self.assertEqual(self.state("agent-desktop"), old_state)
                self.assertFalse(failed.changed)
                self.assertEqual(list(inst.agent_desktop_root.parent.glob(".agent-desktop.*")), [])
                self.assertEqual(list((inst.agent_desktop_root / "releases").iterdir()), [old_binary.parent.parent])
        upgraded = self.make(self.agent_desktop_routes(version="1.3.2"), os_name="darwin", arch="aarch64")
        upgraded.install_agent_desktop()
        self.assertNotEqual(launcher.resolve(), old_binary)
        self.assertTrue(old_binary.is_file())
        self.assertTrue(launcher.resolve().with_name("agent-desktop-macos-helper").is_file())
        self.assertEqual(json.loads(subprocess_run([str(launcher), "version"]))["data"]["version"], "1.3.2")

    def test_agent_desktop_rejects_linked_helper_and_can_retry_fresh_failed_install(self):
        for link_type in (tarfile.SYMTYPE, tarfile.LNKTYPE):
            buffer = io.BytesIO()
            with tarfile.open(fileobj=buffer, mode="w:gz") as archive:
                binary = tarfile.TarInfo("agent-desktop")
                payload = self.agent_desktop_payload()
                binary.size = len(payload)
                archive.addfile(binary, io.BytesIO(payload))
                helper = tarfile.TarInfo("agent-desktop-macos-helper")
                helper.type, helper.linkname = link_type, "agent-desktop"
                archive.addfile(helper)
            inst = self.make(self.agent_desktop_routes(archive=buffer.getvalue()), os_name="darwin", arch="aarch64")
            with self.subTest(link_type=link_type), self.assertRaises(SkipInstall):
                inst.install_agent_desktop()
            self.assertFalse(inst.agent_desktop_root.exists())
            self.assertFalse(self.dest_path("agent-desktop").exists())
        inst = self.make(self.agent_desktop_routes(), os_name="darwin", arch="aarch64")
        inst.install_agent_desktop()
        self.assertTrue(inst.changed)

    def test_agent_desktop_refuses_unmanaged_launcher_and_unsupported_platform(self):
        inst = self.make(self.agent_desktop_routes(), os_name="darwin", arch="aarch64")
        launcher = self.dest_path("agent-desktop")
        launcher.write_text("user's executable")
        with self.assertRaises(SkipInstall):
            inst.install_agent_desktop()
        self.assertEqual(launcher.read_text(), "user's executable")
        self.assertFalse(inst.fetched)
        for os_name, arch in (("linux", "aarch64"), ("linux", "x86_64"), ("darwin", "x86_64")):
            inst = self.make({}, os_name=os_name, arch=arch)
            with self.subTest(os_name=os_name, arch=arch), self.assertRaises(SkipInstall):
                inst.install_agent_desktop()
            self.assertFalse(inst.fetched)
            self.assertNotIn("agent-desktop", default_tools(os_name, arch, ""))
        self.assertIn("agent-desktop", default_tools("darwin", "aarch64", ""))
        for version in ("26.9", "", "14.0"):
            inst = self.make({}, os_name="darwin", arch="aarch64")
            with patch.object(installer.platform, "mac_ver", return_value=(version, ("", "", ""), "arm64")), \
                    self.subTest(version=version), self.assertRaisesRegex(SkipInstall, "macOS 27"):
                inst.install_agent_desktop()
            self.assertFalse(inst.fetched)

    def test_agent_desktop_discovery_failure_keeps_installed_bundle(self):
        inst = self.make(self.agent_desktop_routes(), os_name="darwin", arch="aarch64")
        inst.install_agent_desktop()
        launcher = self.dest_path("agent-desktop")
        old_binary, old_state = launcher.resolve(), self.state("agent-desktop")
        for routes in ({}, self.agent_desktop_routes(version="1.3.0")):
            retry = self.make(routes, os_name="darwin", arch="aarch64")
            retry.install_agent_desktop()
            self.assertEqual(launcher.resolve(), old_binary)
            self.assertEqual(self.state("agent-desktop"), old_state)
            self.assertIn(("F", launcher), retry.claims)
            self.assertFalse(retry.changed)

    def test_agent_desktop_switch_failure_preserves_old_bundle_and_allows_retry(self):
        for version in ("1.3.1", "1.3.2"):
            with self.subTest(version=version):
                routes = self.agent_desktop_routes(version=version)
                inst = self.make(routes, os_name="darwin", arch="aarch64")
                launcher = self.dest_path("agent-desktop")
                old_binary = launcher.resolve() if launcher.exists() else None
                old_state = inst._state_text("agent-desktop")
                with patch.object(inst, "switch_symlink", return_value=False), self.assertRaises(SkipInstall):
                    inst.install_agent_desktop()
                self.assertEqual(inst._state_text("agent-desktop"), old_state)
                if old_binary is None:
                    self.assertFalse(inst.agent_desktop_root.exists())
                    self.assertFalse(launcher.exists())
                else:
                    self.assertEqual(launcher.resolve(), old_binary)
                    self.assertTrue(old_binary.with_name("agent-desktop-macos-helper").is_file())
                retry = self.make(routes, os_name="darwin", arch="aarch64")
                retry.install_agent_desktop()
                self.assertEqual(json.loads(subprocess_run([str(launcher), "version"]))["data"]["version"], version)

    def test_agent_desktop_private_directories_ignore_umask_without_chmodding_existing_paths(self):
        previous_umask = os.umask(0o002)
        try:
            inst = self.make(self.agent_desktop_routes(), os_name="darwin", arch="aarch64")
            inst.install_agent_desktop()
        finally:
            os.umask(previous_umask)
        binary = self.dest_path("agent-desktop").resolve()
        self.assertIsNone(installer.agent_desktop_bundle_problem(binary))
        for path in (self.home, self.home / ".local", inst.data_home, inst.agent_desktop_root,
                     inst.agent_desktop_root / "releases", binary.parent.parent, binary.parent):
            self.assertEqual(path.stat().st_mode & 0o777, 0o700)
        shared = self.root / "existing-shared-data"
        shared.mkdir()
        shared.chmod(0o775)
        other_home = self.root / "other-home"
        unsafe = FakeInstaller(other_home, os_name="darwin", arch="aarch64", routes=self.agent_desktop_routes(),
                               env={"HOME": str(other_home), "PATH": inst.env["PATH"], "XDG_DATA_HOME": str(shared)})
        with self.assertRaisesRegex(SkipInstall, "not group/world-writable"):
            unsafe.install_agent_desktop()
        self.assertEqual(shared.stat().st_mode & 0o777, 0o775)
        self.assertFalse(unsafe.agent_desktop_root.exists())

    def test_agent_desktop_activation_errors_restore_links_state_and_allow_retry(self):
        for upgrading in (False, True):
            for method in ("switch_symlink", "link_symlink", "write_state"):
                for timing in ("before", "after"):
                    with self.subTest(upgrading=upgrading, method=method, timing=timing):
                        self.home = self.root / f"{upgrading}-{method}-{timing}"
                        if upgrading:
                            installed = self.make(self.agent_desktop_routes(), os_name="darwin", arch="aarch64")
                            installed.install_agent_desktop()
                        version = "1.3.2" if upgrading else "1.3.1"
                        routes = self.agent_desktop_routes(version=version)
                        inst = self.make(routes, os_name="darwin", arch="aarch64")
                        launcher = self.dest_path("agent-desktop")
                        old_binary = launcher.resolve() if upgrading else None
                        old_state = inst._state_text("agent-desktop")
                        original = getattr(inst, method)

                        def fail(*args, timing=timing, method=method, original=original, **kwargs):
                            if timing == "after":
                                original(*args, **kwargs)
                            raise OSError(f"injected {timing} {method}")

                        with patch.object(inst, method, side_effect=fail), self.assertRaisesRegex(SkipInstall, "restored"):
                            inst.install_agent_desktop()
                        self.assertEqual(inst._state_text("agent-desktop"), old_state)
                        self.assertFalse(inst.changed)
                        self.assertFalse(list(self.home.rglob(".agent-desktop-activate.*")))
                        self.assertFalse(list(inst.agent_desktop_root.parent.glob(".agent-desktop.*")))
                        if old_binary is None:
                            self.assertFalse(inst.agent_desktop_root.exists())
                            self.assertFalse(launcher.is_symlink())
                            self.assertFalse((inst.state / "agent-desktop").exists())
                        else:
                            self.assertEqual(launcher.resolve(), old_binary)
                            self.assertIsNone(installer.agent_desktop_bundle_problem(launcher))
                            self.assertEqual(json.loads(subprocess_run([str(launcher), "version"]))["data"]["version"], "1.3.1")
                            self.assertEqual(list((inst.agent_desktop_root / "releases").iterdir()), [old_binary.parent.parent])
                        retry = self.make(routes, os_name="darwin", arch="aarch64")
                        retry.install_agent_desktop()
                        self.assertEqual(json.loads(subprocess_run([str(launcher), "version"]))["data"]["version"], version)

    def test_fd_and_zzz_platforms(self):
        inst = self.make({}, os_name="darwin", arch="aarch64")
        with self.assertRaises(SkipInstall):
            inst.install_zzz()
        triple = "aarch64-apple-darwin"
        payload = make_tar({"fd": b"binary"})
        inst = self.buildlib_make([("fd", "laputa-systems/fd", "release-fd", "fd", "",
                                    payload, f"fd-{triple}.tar.xz")],
                                  os_name="darwin", arch="aarch64")
        inst.install_fd_or_rg("fd")
        sha = hashlib.sha256(payload).hexdigest()
        self.assertEqual(os.readlink(self.dest_path("fd")),
                         str(inst.buildlib_cache / "fd" / sha / "fd"))
        self.assertEqual((inst.buildlib_cache / "fd" / sha / "fd").read_bytes(), b"binary")
        self.assertEqual(self.state("fd"), sha)

    def test_jaq_direct_and_uv_checksum(self):
        triple = "x86_64-unknown-linux-musl"
        payload = make_tar({"jaq": b"binary"})
        inst = self.buildlib_make([("jaq", "laputa-systems/jaq", "release-jaq", "jaq", "",
                                    payload, f"jaq-{triple}.tar.xz")])
        inst.install_jaq()
        sha = hashlib.sha256(payload).hexdigest()
        self.assertEqual(os.readlink(self.dest_path("jaq")),
                         str(inst.buildlib_cache / "jaq" / sha / "jaq"))
        self.assertEqual(self.state("jaq"), sha)
        asset = "uv-x86_64-unknown-linux-musl"
        url = f"https://github.com/astral-sh/uv/releases/download/0.1/{asset}.tar.gz"
        payload = make_tar({f"{asset}/uv": b"u", f"{asset}/uvx": b"x"})
        digest = hashlib.sha256(payload).hexdigest()
        routes = {"https://github.com/astral-sh/uv/releases.atom": atom([("2024-01-01", "0.1")]),
                  url: (payload, {"ETag": "e"}),
                  url + ".sha256": f"{digest}  {asset}.tar.gz\n".encode()}
        inst = self.make(routes)
        inst.install_uv()
        self.assertEqual(self.dest_path("uv").read_bytes(), b"u")
        self.assertEqual(self.dest_path("uvx").read_bytes(), b"x")
        bad = dict(routes)
        bad[url + ".sha256"] = b"0" * 64 + b"  " + asset.encode() + b".tar.gz\n"
        inst = self.make(bad)
        for name in ("uv", "uvx"):
            self.dest_path(name).unlink(missing_ok=True)
            (self.home / f".local/state/dl/{name}").unlink(missing_ok=True)
        with self.assertRaises(SkipInstall):
            inst.install_uv()

    def test_ast_grep_installs_from_owned_fork_release(self):
        triple = "x86_64-unknown-linux-musl"
        tag = "release-ece6c9546dd52b2644d217c66bf107c08b83b87f"
        payload = make_tar({"ast-grep": b"binary"})
        inst = self.buildlib_make([("ast-grep", "laputa-systems/ast-grep", tag, "ast-grep", "",
                                    payload, f"ast-grep-{triple}.tar.xz")])
        inst.install("ast-grep")
        sha = hashlib.sha256(payload).hexdigest()
        target = inst.buildlib_cache / "ast-grep" / sha / "ast-grep"
        self.assertEqual(os.readlink(self.dest_path("ast-grep")), str(target))
        self.assertEqual(target.read_bytes(), b"binary")
        self.assertEqual(self.state("ast-grep"), sha)
        module = self.buildlib
        self.assertEqual(module.calls, [("ast-grep", triple)])

    def test_bun_installs_from_bun_build_release(self):
        triple = "aarch64-apple-darwin"
        tag = "release-a7a40e19efcfec692ea6f23f14633d55c84e92a2"
        version = "1.4.6-dev.eb788fcf"
        payload = make_tar({"bun/bin/bun": b"binary", "bun/LICENSE.md": b"license"})
        inst = self.buildlib_make([("bun", "laputa-systems/bun-build", tag, "bun", version,
                                    payload, f"bun-{version}-{triple}.tar.xz")],
                                  os_name="darwin", arch="aarch64")
        inst.install("bun")
        sha = hashlib.sha256(payload).hexdigest()
        target = inst.buildlib_cache / "bun" / sha / "bin" / "bun"
        self.assertEqual(os.readlink(self.dest_path("bun")), str(target))
        self.assertEqual(target.read_bytes(), b"binary")
        self.assertEqual(self.state("bun"), sha)
        module = self.buildlib
        self.assertEqual(module.calls, [("bun", triple)])

    def _cpython_entries(self, payload, version="3.15.1", name=None, triple="x86_64-unknown-linux-musl"):
        name = name or f"cpython-{version}-{triple}.tar.xz"
        return [("cpython", "laputa-systems/python-build", "release-cpython", "cpython", version,
                 payload, name)]

    def test_python3_replaces_a_legacy_uv_install_and_keeps_it_claimed(self):
        legacy = self.home / ".local/share/uv-python/cpython-3.15.1-linux-x86_64-gnu/bin/python3.15"
        legacy.parent.mkdir(parents=True)
        legacy.write_text("#!/bin/sh\nexit 0\n")
        legacy.chmod(0o755)
        self.dest_path("python3").parent.mkdir(parents=True, exist_ok=True)
        (self.home / ".local/state/dl").mkdir(parents=True, exist_ok=True)
        for name in ("python3", "python3.15"):
            self.dest_path(name).symlink_to(legacy)
        (self.home / ".local/state/dl/python3").write_text(f"uv:3.15:{legacy}\n")
        claimed = self.make()
        claimed.record_python3_install()
        claims = {f"{kind}\t{path}" for kind, path in claimed.claims}
        self.assertIn(f"D\t{self.home}/.local/share/uv-python", claims)
        self.assertIn(f"F\t{self.dest_path('python3')}", claims)
        self.assertIn(f"F\t{self.dest_path('python3.15')}", claims)
        payload = make_tar({"python/bin/python3.15": b"#!/bin/sh\nexit 0\n"}, "w:xz")
        inst = self.buildlib_make(self._cpython_entries(payload))
        inst.install_python3()
        interpreter = inst.buildlib_cache / "cpython" / hashlib.sha256(payload).hexdigest() / "bin/python3.15"
        for name in ("python3", "python3.15"):
            self.assertEqual(os.readlink(self.dest_path(name)), str(interpreter))

    def test_python3_install_current_and_checksum_mismatch(self):
        payload = make_tar({"python/bin/python3.15": b"#!/bin/sh\nexit 0\n"}, "w:xz")
        inst = self.buildlib_make(self._cpython_entries(payload))
        inst.install_python3()
        sha = hashlib.sha256(payload).hexdigest()
        interpreter = inst.buildlib_cache / "cpython" / sha / "bin/python3.15"
        self.assertTrue(interpreter.is_file())
        self.assertTrue(self.dest_path("python3").is_symlink())
        self.assertTrue(self.dest_path("python3.15").is_symlink())
        self.assertEqual(os.readlink(self.dest_path("python3")), str(interpreter))
        self.assertEqual(self.state("python3"), sha)
        inst = self.buildlib_make(self._cpython_entries(payload))
        inst.install_python3()
        self.assertFalse(inst.changed)
        with tempfile.TemporaryDirectory(dir=self.root) as home:
            old_home = self.home
            self.home = Path(home)
            try:
                bad = self.buildlib_make(self._cpython_entries(payload))
                bad_module = self.buildlib
                bad_module.routes[
                    "https://github.com/laputa-systems/python-build/releases/download/release-cpython/"
                    "cpython-3.15.1-x86_64-unknown-linux-musl.tar.xz"] = b"tampered"
                with self.assertRaises(SkipInstall):
                    bad.install_python3()
                self.assertFalse(self.dest_path("python3").exists())
            finally:
                self.home = old_home

    def test_python3_skips_a_release_without_a_build_archive(self):
        lock = self.root / "empty.lock.json"
        lock.write_text(json.dumps({"schema": 1, "tools": {}}))
        inst = self.make({})
        inst.env["USR_BUILDLIB_LOCK"] = str(lock)
        with self.assertRaises(SkipInstall) as ctx:
            inst.install_python3()
        self.assertIn("no cpython asset", str(ctx.exception))
        self.assertFalse(self.dest_path("python3").exists())

    def test_python3_refuses_a_payload_without_the_interpreter(self):
        payload = make_tar({"python/bin/other": b"#!/bin/sh\nexit 0\n"}, "w:xz")
        inst = self.buildlib_make(self._cpython_entries(payload))
        with self.assertRaises(SkipInstall):
            inst.install_python3()
        self.assertFalse(self.dest_path("python3").exists())

    def _zig_payload(self, sha, *, fail="", identity_changes=None, triple="x86_64-unknown-linux-musl"):
        top = f"zig-0.17.1-{triple}"
        script = ("#!/bin/sh\n"
                  "case \"$1\" in\n"
                  "version) printf '0.17.1\\n';;\n"
                  "--help) printf 'Maintained by Joshua Li: https://github.com/laputa-systems/zig-build\\n';;\n"
                  f"run) {'exit 1' if fail else 'printf zig-smoke-ok'};;\n"
                  "*) exit 1;;\n"
                  "esac\n").encode()
        identity = {"schema_version": 1, "upstream": {"version": "0.17.1", "revision": "b" * 40},
                    "downstream": {"dirty": False, "revision": sha},
                    "llvm": {"repository": "laputa-systems/llvm-prebuilt-musl",
                             "source_revision": "c" * 40, "release_tag": None},
                    "compiler_sha256": hashlib.sha256(script).hexdigest()}
        if identity_changes:
            for key, value in identity_changes.items():
                identity[key] = value
        body = json.dumps(identity).encode()
        payload = make_tar({f"{top}/bin/zig": script, f"{top}/lib/std/std.zig": b"lib",
                            f"{top}/share/zig-build/identity.json": body,
                            f"{top}/LICENSE": b"license", f"{top}/share/licenses/LICENSE": b"license"}, "w:xz")
        return payload, body

    def _zig_routes(self, sha, *, fail="", listed=None, pinned=None, identity_changes=None,
                    triple="x86_64-unknown-linux-musl"):
        payload, identity = self._zig_payload(sha, fail=fail, identity_changes=identity_changes, triple=triple)
        routes = LockedRoutes(self._build_routes("laputa-systems/zig-build", "zig", sha, payload,
                                                 version="0.17.1", listed=listed, triple=triple))
        digest = pinned or listed or hashlib.sha256(payload).hexdigest()
        routes.lock = self.root / f"zig-lock-{sha}-{triple}-{digest}.json"
        routes.lock.write_text(json.dumps({"schema": 1, "tools": {"zig": {
            "repository": "laputa-systems/zig-build", "tag": f"release-{sha}", "product": "zig",
            "version": "0.17.1", "assets": {triple: {"name": f"zig-0.17.1-{triple}.tar.xz",
                                                     "size": len(payload), "sha256": digest}}}}}))
        return routes, payload, identity

    def test_zig_requires_the_locked_release_and_digest(self):
        sha = "8" * 40
        routes, _, _ = self._zig_routes(sha, pinned="f" * 64)
        with self.assertRaisesRegex(SkipInstall, "differs from tools.lock.json"):
            self.make(routes).install("zig")
        self.assertFalse(self.dest_path("zig").exists())
        routes.lock.write_text(json.dumps({"schema": 1, "tools": {}}))
        inst = self.make(routes)
        with self.assertRaisesRegex(SkipInstall, "no zig asset"):
            inst.install("zig")
        self.assertEqual(inst.fetched, [])

    def test_zig_install_cache_upgrade_rollback_and_failures(self):
        sha1, sha2, sha3 = "1" * 40, "2" * 40, "3" * 40
        routes1, payload1, identity1 = self._zig_routes(sha1)
        first = self.make(routes1)
        first.install("zig")
        root = self.home / ".local/share/zig"
        current = root / "current"
        launcher = self.dest_path("zig")
        triple = "x86_64-unknown-linux-musl"
        release1 = root / "releases" / f"release-{sha1}-{triple}"
        self.assertEqual(os.readlink(current), str(release1))
        self.assertEqual(os.readlink(launcher), str(current / "bin/zig"))
        self.assertTrue((release1 / "lib/std/std.zig").is_file())
        state = json.loads(self.state("zig"))
        self.assertEqual(state, {"release_tag": f"release-{sha1}",
            "asset": f"zig-0.17.1-{triple}.tar.xz", "sha256": hashlib.sha256(payload1).hexdigest(),
            "identity_sha256": hashlib.sha256(identity1).hexdigest(), "upstream_revision": "b" * 40,
            "downstream_revision": sha1, "llvm_source_revision": "c" * 40, "llvm_release_tag": None})
        again = self.make(routes1)
        again.install("zig")
        self.assertFalse(again.changed)
        self.assertNotIn(f"https://github.com/laputa-systems/zig-build/releases/download/release-{sha1}/zig-0.17.1-{triple}.tar.xz", again.fetched)
        routes2, _, _ = self._zig_routes(sha2)
        self.make(routes2).install("zig")
        release2 = root / "releases" / f"release-{sha2}-{triple}"
        self.assertEqual(os.readlink(current), str(release2))
        rollback = self.make(routes1)
        rollback.install("zig")
        self.assertEqual(os.readlink(current), str(release1))
        self.assertFalse(any(url.endswith(".tar.xz") for url in rollback.fetched))
        bad, _, _ = self._zig_routes(sha3, listed="0" * 64)
        with self.assertRaisesRegex(SkipInstall, "served sha256 [0-9a-f]{64}, pinned 0{64}"):
            self.make(bad).install("zig")
        self.assertEqual(os.readlink(current), str(release1))
        smoke, _, _ = self._zig_routes(sha3, fail="run")
        with self.assertRaisesRegex(SkipInstall, "smoke"):
            self.make(smoke).install("zig")
        self.assertEqual(os.readlink(current), str(release1))
        self.assertEqual(json.loads(self.state("zig"))["release_tag"], f"release-{sha1}")

    def test_zig_download_must_match_the_locked_size(self):
        routes, payload, _ = self._zig_routes("5" * 40)
        lock = json.loads(routes.lock.read_text())
        lock["tools"]["zig"]["assets"]["x86_64-unknown-linux-musl"]["size"] = len(payload) - 1
        routes.lock.write_text(json.dumps(lock))
        with self.assertRaisesRegex(SkipInstall, f"served more than the pinned {len(payload) - 1} bytes"):
            self.make(routes).install("zig")
        self.assertFalse(self.dest_path("zig").exists())
        self.assertEqual(list((self.home / ".local/share/zig").rglob("release-*")), [])

    def test_zig_refuses_foreign_launcher_and_invalid_identity(self):
        sha = "4" * 40
        routes, _, _ = self._zig_routes(sha)
        inst = self.make(routes)
        launcher = self.dest_path("zig")
        launcher.write_text("foreign")
        with self.assertRaisesRegex(SkipInstall, "managed"):
            inst.install("zig")
        self.assertEqual(launcher.read_text(), "foreign")
        launcher.unlink()
        bads = [{"schema_version": 2}, {"upstream": {"version": "0.17.0"}},
                {"downstream": {"dirty": True, "revision": sha}},
                {"compiler_sha256": "0" * 64},
                {"llvm": {"repository": "other", "source_revision": "c" * 40, "release_tag": None}}]
        for change in bads:
            with self.subTest(change=change):
                bad, _, _ = self._zig_routes(sha, identity_changes=change)
                with self.assertRaises(SkipInstall):
                    self.make(bad).install("zig")
                self.assertFalse(launcher.exists())

    def test_zig_uninstall_checks_installed_tree_fingerprint(self):
        import main
        from uninstall import uninstall
        sha = "5" * 40
        routes, _, _ = self._zig_routes(sha)
        ctx = main.Context(self.root, self.home, "linux", "desktop", {"HOME": str(self.home)})
        with patch.object(main, "Installer", side_effect=lambda *a, **kw: self.make(routes)):
            main.apply_tool(ctx, "zig")
        release = self.home / ".local/share/zig/releases" / f"release-{sha}-x86_64-unknown-linux-musl"
        library = release / "lib/std/std.zig"
        library.write_text("tampered")
        with patch.object(main, "command") as command:
            command.return_value.returncode = 0
            with self.assertRaisesRegex(RuntimeError, "unverified or modified"):
                uninstall(ctx)
            command.assert_not_called()
            self.assertTrue(self.dest_path("zig").is_symlink())
            library.write_bytes(b"lib")
            uninstall(ctx)
        self.assertFalse(release.exists())
        self.assertFalse(self.dest_path("zig").is_symlink())

    def test_zig_supported_arm_platforms_and_custom_data_home(self):
        for os_name, triple in (("darwin", "aarch64-apple-darwin"),
                                ("linux", "aarch64-unknown-linux-musl")):
            with self.subTest(os_name=os_name), tempfile.TemporaryDirectory(dir=self.root) as home:
                old_home = self.home
                self.home = Path(home)
                try:
                    routes, _, _ = self._zig_routes("6" * 40, triple=triple)
                    inst = self.make(routes, os_name=os_name, arch="aarch64")
                    inst.data_home = self.home / "custom-data"
                    inst.zig_home = inst.data_home / "zig"
                    inst.install("zig")
                    self.assertEqual(os.readlink(inst.zig_home / "current"),
                                     str(inst.zig_home / "releases" / f"release-{'6' * 40}-{triple}"))
                    self.assertTrue(self.dest_path("zig").is_file())
                finally:
                    self.home = old_home

    def test_zig_cache_tampering_is_refused(self):
        sha = "7" * 40
        routes, _, _ = self._zig_routes(sha)
        self.make(routes).install("zig")
        current = self.home / ".local/share/zig/current"
        (current / "lib/std/std.zig").write_text("altered")
        with self.assertRaisesRegex(SkipInstall, "verified cached release"):
            self.make(routes).install("zig")
        self.assertEqual((current / "lib/std/std.zig").read_text(), "altered")

    def test_zig_unsupported_platform_skips_without_network(self):
        inst = self.make({}, os_name="darwin", arch="x86_64")
        with self.assertRaisesRegex(SkipInstall, "darwin/x86_64"):
            inst.install("zig")
        self.assertEqual(inst.fetched, [])

    def test_nodebuild_install_current_and_checksum_mismatch(self):
        sha = "9" * 40
        payload = make_tar({"node/bin/node": b"#!/bin/sh\nexit 0\n"}, "w:xz")
        routes = self._build_routes("laputa-systems/node-build", "node", sha, payload, version="24.19.2")
        inst = self.make(routes)
        inst.install_nodebuild()
        link = self.dest_path("node-build")
        self.assertEqual(os.readlink(link),
                         str(self.home / f".local/share/node-build/release-{sha}/node/bin/node"))
        inst = self.make(routes)
        inst.install_nodebuild()
        self.assertFalse(inst.changed)
        sha = "a" * 40
        routes = self._build_routes("laputa-systems/node-build", "node", sha, payload, version="24.19.2",
                                    listed="0" * 64)
        inst = self.make(routes)
        with self.assertRaisesRegex(SkipInstall, "served sha256 [0-9a-f]{64}, pinned 0{64}"):
            inst.install_nodebuild()

    def test_nodejs_arm64_musl_uses_latest_available_upstream_build(self):
        self.assertEqual(installer.nodejs_version_for_target("linux-arm64-musl"), "26.13.1")
        self.assertEqual(installer.nodejs_version_for_target("linux-x64"), "26.14.0")

    def test_nodejs_checksum_mismatch_is_a_skip(self):
        inst = self.make({"https://mirror.17166969.xyz/current/node-v26.14.0-darwin-arm64.tar.xz": b"not-the-pinned-build"},
                         os_name="darwin", arch="aarch64")
        with self.assertRaises(SkipInstall) as ctx:
            inst.install_nodejs()
        self.assertIn("checksum mismatch", str(ctx.exception))

    def test_nodejs_failed_upgrade_keeps_old_launchers_and_retry_switches(self):
        release = self.home / ".local/share/nodejs/26.12.0-npm11.9.0-darwin-arm64"
        (release / "bin").mkdir(parents=True)
        (release / "bin/node").write_text("#!/bin/sh\nprintf '26.12.0\\n'\n")
        (release / "bin/npm").write_text("#!/bin/sh\nprintf '11.9.0\\n'\n")
        for tool in ("node", "npm", "npx"):
            path = release / "bin" / tool
            if tool == "npx": path.write_text("#!/bin/sh\nexit 0\n")
            path.chmod(0o755)
        current = self.home / ".local/share/nodejs/current"
        current.symlink_to(release, target_is_directory=True)
        self.dest_path("node").parent.mkdir(parents=True)
        for tool in ("node", "npm", "npx"):
            self.dest_path(tool).symlink_to(str(current / "bin" / tool))
        url = "https://mirror.17166969.xyz/current/node-v26.14.0-darwin-arm64.tar.xz"
        inst = self.make({}, os_name="darwin", arch="aarch64")
        with self.assertRaises(SkipInstall):
            inst.install_nodejs()
        self.assertEqual(os.readlink(current), str(release))
        self.assertEqual(subprocess_run([str(self.dest_path("node")), "-p", "process.versions.node"]), "26.12.0")
        self.assertEqual(subprocess_run([str(self.dest_path("npm")), "--version"]), "11.9.0")
        subprocess.run([str(self.dest_path("npx")), "--version"], check=True)
        retry = self.make({url: b"candidate"}, os_name="darwin", arch="aarch64")
        def extract(_archive, staged, *, strip=0):
            (staged / "bin").mkdir()
            for tool, body in (("node", "#!/bin/sh\nprintf '26.14.0\\n'\n"),
                               ("npm", "#!/bin/sh\nprintf '12.2.2\\n'\n"),
                               ("npx", "#!/bin/sh\nexit 0\n")):
                target = staged / "bin" / tool
                target.write_text(body)
                target.chmod(0o755)
            return True
        with patch.object(retry, "sha256_file", return_value=installer.NODE_MIRROR_SHA256["darwin-arm64"]), \
             patch.object(retry, "extract_archive", side_effect=extract):
            retry.install_nodejs()
        selected = Path(os.readlink(current))
        self.assertEqual(selected.name, "26.14.0-npm12.2.2-darwin-arm64")
        self.assertTrue((selected / "bin/node").is_file())
        self.assertFalse(release.exists())
        for tool in ("node", "npm", "npx"):
            self.assertEqual(os.readlink(self.dest_path(tool)), str(current / "bin" / tool))

    def test_nodejs_that_cannot_load_reports_the_loader_error(self):
        url = "https://mirror.17166969.xyz/current/node-v26.14.0-darwin-arm64.tar.xz"
        inst = self.make({url: b"candidate"}, os_name="darwin", arch="aarch64")
        def extract(_archive, staged, *, strip=0):
            (staged / "bin").mkdir()
            for tool, body in (("node", "#!/bin/sh\necho 'node: error while loading shared libraries: libatomic.so.1: "
                                        "cannot open shared object file' >&2\nexit 127\n"),
                               ("npm", "#!/bin/sh\nexit 127\n"), ("npx", "#!/bin/sh\nexit 127\n")):
                target = staged / "bin" / tool
                target.write_text(body)
                target.chmod(0o755)
            return True
        with patch.object(inst, "sha256_file", return_value=installer.NODE_MIRROR_SHA256["darwin-arm64"]), \
             patch.object(inst, "extract_archive", side_effect=extract), self.assertRaises(SkipInstall) as ctx:
            inst.install_nodejs()
        self.assertIn("libatomic.so.1", str(ctx.exception))
        self.assertIn("install libatomic1", str(ctx.exception))
        self.assertFalse(self.dest_path("node").exists())

    def test_nodejs_managed_uses_bundled_npm_without_registry(self):
        release = self.home / ".local/share/nodejs/26.14.0-npm12.2.2-darwin-arm64"
        cli_js = release / "lib/node_modules/npm/bin/npm-cli.js"
        cli_js.parent.mkdir(parents=True)
        cli_js.write_text(f"#!/bin/sh\nexec {self.bin / 'npm'} \"$@\"\n")
        cli_js.chmod(0o755)
        (release / "lib/node_modules/npm/lib").mkdir(parents=True)
        (release / "lib/node_modules/npm/lib/cli.js").write_text("")
        bin_dir = release / "bin"
        bin_dir.mkdir()
        (bin_dir / "node").write_text("#!/bin/sh\nprintf '26.14.0\\n'\n")
        (bin_dir / "node").chmod(0o755)
        (bin_dir / "npm").symlink_to("../lib/node_modules/npm/bin/npm-cli.js")
        (bin_dir / "npx").symlink_to("../lib/node_modules/npm/bin/npx-cli.js")
        (release / "lib/node_modules/npm/bin/npx-cli.js").write_text("")
        current = self.home / ".local/share/nodejs/current"
        current.symlink_to(release, target_is_directory=True)
        inst = self.make(os_name="darwin", arch="aarch64")
        for command in ("node", "npm", "npx"):
            self.dest_path(command).symlink_to(str(current / "bin" / command))
        inst.env["MOCK_NPM_FAIL"] = "1"
        inst.install_nodejs()
        self.assertEqual(inst.fetched, [])
        self.assertEqual(os.readlink(current), str(release))
        self.assertEqual([p.name for p in (self.home / ".local/share/nodejs").iterdir()
                          if p.name.startswith(".nodejs.")], [])
        log = self.root / "npm.log"
        if log.exists():
            calls = [json.loads(line) for line in log.read_text().splitlines()]
            self.assertFalse(any(a and a[0] in ("view", "install") for a in calls),
                             "Node prerequisite may not fetch from npm")
        for command in ("node", "npm", "npx"):
            self.assertEqual(os.readlink(self.dest_path(command)),
                             str(current / "bin" / command))

    def test_nodejs_relative_current_is_healed_to_absolute(self):
        release = self.home / ".local/share/nodejs/26.14.0-npm11.9.0-darwin-arm64"
        cli_js = release / "lib/node_modules/npm/bin/npm-cli.js"
        cli_js.parent.mkdir(parents=True)
        cli_js.write_text(f"#!/bin/sh\nexec {self.bin / 'npm'} \"$@\"\n")
        cli_js.chmod(0o755)
        (release / "lib/node_modules/npm/lib").mkdir(parents=True)
        (release / "lib/node_modules/npm/lib/cli.js").write_text("")
        bin_dir = release / "bin"
        bin_dir.mkdir()
        (bin_dir / "node").write_text("#!/bin/sh\nprintf '26.14.0\\n'\n")
        (bin_dir / "node").chmod(0o755)
        (bin_dir / "npm").symlink_to("../lib/node_modules/npm/bin/npm-cli.js")
        (bin_dir / "npx").symlink_to("../lib/node_modules/npm/bin/npx-cli.js")
        (release / "lib/node_modules/npm/bin/npx-cli.js").write_text("")
        current = self.home / ".local/share/nodejs/current"
        current.symlink_to(release.name, target_is_directory=True)
        inst = self.make(os_name="darwin", arch="aarch64")
        inst.env["MOCK_NPM_VERSION"] = "11.9.0"
        for command in ("node", "npm", "npx"):
            self.dest_path(command).symlink_to(str(current / "bin" / command))
        inst.install_nodejs()
        self.assertEqual(os.readlink(current), str(release))
        self.assertTrue((current / "bin/node").is_file())

    def test_nodejs_relative_foreign_current_is_preserved(self):
        foreign = self.home / ".local/share/nodejs/26.14.0-darwin-arm64"
        foreign.mkdir(parents=True)
        (foreign / "marker").write_text("keep\n")
        current = self.home / ".local/share/nodejs/current"
        current.symlink_to(foreign.name, target_is_directory=True)
        routes = {"https://mirror.17166969.xyz/current/node-v26.14.0-darwin-arm64.tar.xz": b"not-the-pinned-build"}
        inst = self.make(routes, os_name="darwin", arch="aarch64")
        for command in ("node", "npm", "npx"):
            self.dest_path(command).symlink_to(str(current / "bin" / command))
        with self.assertRaises(SkipInstall) as ctx:
            inst.install_nodejs()
        self.assertIn("checksum mismatch", str(ctx.exception))
        self.assertEqual(os.readlink(current), foreign.name)
        self.assertTrue((foreign / "marker").is_file())

    def test_nodejs_absolute_outside_current_still_skips(self):
        outside = self.root / "outside-node"
        outside.mkdir(parents=True)
        (outside / "marker").write_text("keep\n")
        current = self.home / ".local/share/nodejs/current"
        current.parent.mkdir(parents=True)
        current.symlink_to(outside, target_is_directory=True)
        inst = self.make(os_name="darwin", arch="aarch64")
        with self.assertRaises(SkipInstall) as ctx:
            inst.install_nodejs()
        self.assertIn("points outside", str(ctx.exception))
        self.assertEqual(os.readlink(current), str(outside))
        self.assertTrue((outside / "marker").is_file())


        inst = self.make()
        inst.install_cmd()
        self.assertTrue(self.dest_path("cmd").is_symlink())
        self.assertEqual(self.state("cmd"), "1.87.3")
        inst.install_cmd()
        installs = [json.loads(line) for line in (self.root / "npm.log").read_text().splitlines()
                    if json.loads(line)[0] == "install"]
        self.assertEqual(len(installs), 1)
        launcher = self.dest_path("cf")
        launcher.parent.mkdir(parents=True, exist_ok=True)
        launcher.write_text("keep")
        inst = self.make()
        with self.assertRaises(SkipInstall):
            inst.install_cf()
        self.assertEqual(launcher.read_text(), "keep")
        release_cache.seed(self.home / ".cache/usr/pi-releases")
        inst = self.make()
        inst.env["MOCK_NPM_FAIL"] = "1"
        with patch.object(pi_release.urllib.request, "urlopen", side_effect=AssertionError("network")):
            inst.install_pi()
            runtime = self.home / ".local/share/pi-runtime/current"
            self.assertTrue((runtime / "node_modules/@earendil-works/pi-coding-agent").is_dir())
            self.assertEqual(os.readlink(self.dest_path("pi")), str(runtime / "bin/pi"))
            self.assertTrue(self.state("pi").startswith("release:"))
            again = self.make()
            again.install_pi()
            self.assertFalse(again.changed)

    def test_failed_npm_upgrade_keeps_an_installed_tool_but_a_first_install_fails(self):
        self.make().install_cf()
        self.assertEqual(self.state("cf"), "3.0.0")
        launcher = os.readlink(self.dest_path("cf"))
        upgrade = self.make()
        upgrade.env["MOCK_NPM_VERSIONS"] = json.dumps({"cf@latest": "3.1.0"})
        upgrade.env["MOCK_NPM_FAIL"] = "1"
        with patch.object(upgrade, "warn") as warn:
            upgrade.install_cf()
        self.assertIn("keeping installed cf", warn.call_args.args[0])
        self.assertEqual(self.state("cf"), "3.0.0")
        self.assertEqual(os.readlink(self.dest_path("cf")), launcher)

        shutil.rmtree(self.home / ".local/share/cf")
        self.dest_path("cf").unlink()
        (self.home / ".local/state/dl/cf").unlink()
        fresh = self.make()
        fresh.env["MOCK_NPM_FAIL"] = "1"
        with self.assertRaises(SkipInstall):
            fresh.install_cf()

    def pnpm_routes(self, version="12.16.1", digest=None, *, os_name="linux", arch="x86_64"):
        import hashlib
        asset = {("linux", "x86_64"): "pnpm-linux-x64-musl.tar.gz",
                 ("linux", "aarch64"): "pnpm-linux-arm64-musl.tar.gz",
                 ("darwin", "aarch64"): "pnpm-darwin-arm64.tar.gz"}[(os_name, arch)]
        payload = make_tar({"pnpm": f'#!/bin/sh\n[ "$1" = "--version" ] && echo {version}\n'.encode()})
        digest = digest or hashlib.sha256(payload).hexdigest()
        tag = f"v{version}"
        release = {"tag_name": tag, "assets": [{"name": asset, "digest": f"sha256:{digest}"}]}
        routes = {"https://api.github.com/repos/pnpm/pnpm/releases/latest": json.dumps(release).encode(),
                  f"https://github.com/pnpm/pnpm/releases/download/{tag}/{asset}": payload}
        return routes, asset, tag, digest

    def test_pnpm_native_release_replaces_npm_install(self):
        routes, asset, tag, digest = self.pnpm_routes()
        legacy = self.home / ".local/share/pnpm-npm"
        (legacy / "lib/node_modules/pnpm/bin").mkdir(parents=True)
        (legacy / "bin").mkdir()
        (legacy / "bin/pnpm").symlink_to(legacy / "lib/node_modules/pnpm/bin/pnpm.cjs")
        self.dest_path("pnpm").parent.mkdir(parents=True, exist_ok=True)
        self.dest_path("pnpm").symlink_to(legacy / "bin/pnpm")
        state = self.home / ".local/state/dl/pnpm"
        state.parent.mkdir(parents=True, exist_ok=True)
        state.write_text("12.16.0\n")

        inst = self.make(routes)
        inst.install_pnpm()
        launcher = self.dest_path("pnpm")
        self.assertTrue(launcher.is_symlink())
        self.assertEqual(subprocess_run([str(launcher), "--version"]), "12.16.1")
        self.assertEqual(self.state("pnpm"), f"{tag}:{digest}")
        self.assertFalse(legacy.exists())
        self.assertEqual(inst.fetched, ["https://api.github.com/repos/pnpm/pnpm/releases/latest",
                                        f"https://github.com/pnpm/pnpm/releases/download/{tag}/{asset}"])
        self.assertFalse(any(entry[0] == "install" for entry in self.npm_installs()))

        again = self.make(routes)
        again.install_pnpm()
        self.assertFalse(again.changed)
        self.assertEqual(again.fetched, ["https://api.github.com/repos/pnpm/pnpm/releases/latest"])

    def test_pnpm_distinguishes_unavailable_release_metadata_from_missing_assets(self):
        api = "https://api.github.com/repos/pnpm/pnpm/releases/latest"
        with self.assertRaisesRegex(SkipInstall, "cannot fetch pnpm release metadata.*no route"):
            self.make().install_pnpm()
        routes = {api: b'{"tag_name":"v12.16.1","assets":[]}'}
        with self.assertRaisesRegex(SkipInstall, "no pnpm-linux-x64-musl.tar.gz in pnpm v12.16.1"):
            self.make(routes).install_pnpm()
        self.assertFalse(self.dest_path("pnpm").exists())

    def test_pnpm_verified_install_uses_supplied_release_metadata(self):
        routes, asset, tag, digest = self.pnpm_routes()
        metadata = routes.pop("https://api.github.com/repos/pnpm/pnpm/releases/latest")
        inst = self.make(routes)
        inst.env["USR_PNPM_RELEASE_METADATA"] = metadata.decode()
        inst.install_pnpm()
        self.assertEqual(inst.fetched, [f"https://github.com/pnpm/pnpm/releases/download/{tag}/{asset}"])
        self.assertEqual(self.state("pnpm"), f"{tag}:{digest}")

    def test_pnpm_native_refuses_bad_digest_foreign_paths_and_unsupported_platform(self):
        routes, _, _, _ = self.pnpm_routes()
        api = "https://api.github.com/repos/pnpm/pnpm/releases/latest"
        malformed = dict(routes)
        release = json.loads(malformed[api].decode())
        release["tag_name"] = 123
        malformed[api] = json.dumps(release).encode()
        with self.assertRaises(SkipInstall):
            self.make(malformed).install_pnpm()
        self.assertFalse(self.dest_path("pnpm").exists())

        bad, _, _, _ = self.pnpm_routes(digest="0" * 64)
        inst = self.make(bad)
        with self.assertRaises(SkipInstall):
            inst.install_pnpm()
        self.assertFalse(self.dest_path("pnpm").exists())
        self.assertEqual(list((self.home / ".local/share/pnpm-native").glob("releases/*")), [])

        self.dest_path("pnpm").parent.mkdir(parents=True, exist_ok=True)
        self.dest_path("pnpm").write_text("mine")
        with self.assertRaises(SkipInstall):
            self.make(routes).install_pnpm()
        self.assertEqual(self.dest_path("pnpm").read_text(), "mine")
        self.dest_path("pnpm").unlink()

        root = self.home / ".local/share/pnpm-native"
        root.parent.mkdir(parents=True, exist_ok=True)
        root.symlink_to("foreign-target")
        with self.assertRaises(SkipInstall):
            self.make(routes).install_pnpm()
        self.assertEqual(os.readlink(root), "foreign-target")
        root.unlink()

        with self.assertRaises(SkipInstall):
            self.make(routes, os_name="linux", arch="riscv64").install_pnpm()

    def test_pnpm_beside_polluted_home(self):
        home_bin = self.home / ".local/share/pnpm/bin"
        home_bin.mkdir(parents=True)
        (home_bin / "pn").write_text("#!/bin/sh\nexec pnpm \"$@\"\n")
        (home_bin / "pn").chmod(0o755)
        routes, _, _, _ = self.pnpm_routes()
        inst = self.make(routes)
        inst.install_pnpm()
        self.assertEqual(os.readlink(self.dest_path("pnpm")), str(self.home / ".local/share/pnpm-native/bin/pnpm"))
        self.assertEqual((home_bin / "pn").read_text(), "#!/bin/sh\nexec pnpm \"$@\"\n")

    def test_pnpm_rejects_foreign_paths_before_install(self):
        routes, _, _, _ = self.pnpm_routes()
        for kind in ("launcher_file", "launcher_dir", "launcher_link", "prefix_file", "prefix_dir", "prefix_link"):
            with self.subTest(kind=kind), tempfile.TemporaryDirectory(dir=self.root) as scratch:
                old_home = self.home
                self.home = Path(scratch) / "home"
                try:
                    inst = self.make(routes)
                    path = self.dest_path("pnpm") if kind.startswith("launcher") else inst.pnpm_root
                    path.parent.mkdir(parents=True, exist_ok=True)
                    if kind.endswith("file"):
                        path.write_text("foreign")
                        path.chmod(0o755)
                    elif kind.endswith("dir"):
                        path.mkdir()
                        (path / "sentinel").write_text("foreign")
                    else:
                        path.symlink_to("foreign-target")
                    with self.assertRaises(SkipInstall):
                        inst.install_pnpm()
                    if kind.endswith("file"):
                        self.assertEqual(path.read_text(), "foreign")
                    elif kind.endswith("dir"):
                        self.assertEqual((path / "sentinel").read_text(), "foreign")
                    else:
                        self.assertEqual(os.readlink(path), "foreign-target")
                    self.assertFalse(any(entry[0] == "install" for entry in self.npm_installs()))
                finally:
                    self.home = old_home

    def test_dsh_is_disabled_and_patch_repair_is_kept(self):
        inst = self.make()
        with self.assertRaises(SkipInstall):
            inst.install_dsh()
        self.assertFalse((self.home / ".local/share/dsh/bin/dsh").exists())
        self.assertFalse(any(entry[0] == "install" for entry in self.npm_installs()))
        patch_file = self.home / ".local/share/dsh/lib/node_modules/@deepseek-harness-tui/dsh-tui/cordis.patch.yml"
        patch_file.parent.mkdir(parents=True, exist_ok=True)
        patch_file.write_text("- id: tool-ralph\n  disabled: true\nkeep\n")
        inst.repair_dsh_tui_patch()
        self.assertEqual(patch_file.read_text(), "keep\n")

    def test_dsh_switch_restores_its_existing_optional_installer(self):
        inst = self.make()
        switches = {**installer.read_switches(), "deepseek": True}
        with patch.object(installer, "read_switches", return_value=switches), \
                patch.object(inst, "npm_view", return_value=""), \
                patch.object(inst, "unchecked") as unavailable:
            inst.install_dsh()
        self.assertEqual(unavailable.call_args.args, ("dsh", "no npm release found"))

    def test_codex_install_and_checksum(self):
        import hashlib
        target = "x86_64-unknown-linux-musl"
        asset = f"codex-{installer.CODEX_VERSION}-{target}.tar.xz"
        url = f"{installer.MIRROR_BASE}/{asset}"
        payload = make_tar({"codex-package.json": b"{}", "bin/codex": b"c", "bin/codex-code-mode-host": b"m", "codex-path/rg": b"r"},
                           mode="w:xz")
        digest = hashlib.sha256(payload).hexdigest()
        routes = {url: payload}
        with patch.dict(installer.CODEX_MIRROR_SHA256, {target: digest}):
            inst = self.make(routes)
            inst.install_codex()
        self.assertTrue(self.dest_path("codex").is_symlink())
        bad = dict(routes)
        bad[url] = b"tampered"
        inst = self.make(bad)
        self.dest_path("codex").unlink(missing_ok=True)
        (self.home / ".local/state/dl/codex").unlink(missing_ok=True)
        import shutil as _shutil
        _shutil.rmtree(self.home / ".codex/packages/standalone/releases", ignore_errors=True)
        with patch.dict(installer.CODEX_MIRROR_SHA256, {target: digest}):
            with self.assertRaises(SkipInstall):
                inst.install_codex()

    def test_devin_install_current_and_checksum(self):
        import hashlib
        target = "x86_64-unknown-linux"
        version = "1.2.3"
        payload = make_tar({"bin/devin": b"devin", "share/man/man1/devin.1": b"man"})
        digest = hashlib.sha256(payload).hexdigest()
        url = f"{installer.DEVIN_BASE}/{version}/devin-{version}-{target}.tar.gz"
        manifest_url = f"{installer.DEVIN_BASE}/current/manifest.json"

        def manifest(ver, asset_url, sha):
            return json.dumps({"version": ver, "platforms": {target: {"url": asset_url, "sha256": sha}}}).encode()

        routes = {manifest_url: manifest(version, url, digest), url: payload}
        inst = self.make(routes)
        inst.install_devin()
        launcher = self.dest_path("devin")
        self.assertTrue(launcher.is_symlink())
        versions = self.home / ".local/share/devin/cli/_versions"
        self.assertEqual(os.readlink(launcher), str(versions / "current/bin/devin"))
        self.assertTrue((versions / version / "bin/devin").is_file())
        self.assertEqual(self.state("devin"), f"devin-{version}-{target}")
        again = self.make(routes)
        again.install_devin()
        self.assertFalse(again.changed)

        bad_url = f"{installer.DEVIN_BASE}/9.9.9/devin-9.9.9-{target}.tar.gz"
        bad_routes = {manifest_url: manifest("9.9.9", bad_url, digest), bad_url: b"tampered"}
        bad = self.make(bad_routes)
        with self.assertRaises(SkipInstall):
            bad.install_devin()
        self.assertEqual(os.readlink(launcher), str(versions / "current/bin/devin"))
        self.assertTrue((versions / version / "bin/devin").is_file())

        intel = self.make(routes, os_name="darwin", arch="x86_64")
        with self.assertRaisesRegex(SkipInstall, "arm64"):
            intel.install_devin()

    def _git_tar(self):
        buffer = io.BytesIO()
        with tarfile.open(fileobj=buffer, mode="w:xz") as archive:
            for name, mode in (("bin/git", 0o755), ("bin/git-shell", 0o755),
                               ("libexec/git-core/git-submodule", 0o755),
                               ("libexec/git-core/git-sh-setup", 0o644),
                               ("share/git-core/templates/info/exclude", 0o644)):
                info = tarfile.TarInfo(name)
                info.size = 1
                info.mode = mode
                archive.addfile(info, io.BytesIO(b"g"))
            for helper in ("git-upload-archive", "git-upload-pack", "git-receive-pack"):
                info = tarfile.TarInfo(f"bin/{helper}")
                info.type = tarfile.SYMTYPE
                info.linkname = "git"
                info.mode = 0o777
                archive.addfile(info)
        return buffer.getvalue()

    def _build_routes(self, repo, product, sha, payload, *, version, etag="e", manifest=None, listed=None, archive_fmt="tar.xz", triple="x86_64-unknown-linux-musl"):
        import hashlib
        base = f"https://github.com/{repo}/releases/download/release-{sha}"
        archive = f"{product}-{version}-{triple}.{archive_fmt}"
        manifest_name = f"{product}-{version}-{triple}.manifest.json"
        body = json.dumps(manifest or {"schema_version": 1, "product": product, "version": version,
                                       "target": triple, "source_revision": sha}).encode()
        digest = listed or hashlib.sha256(payload).hexdigest()
        sums = f"{hashlib.sha256(body).hexdigest()}  {manifest_name}\n{digest}  {archive}\n".encode()
        return {f"{base}/{archive}": (payload, {"ETag": etag}), f"{base}/{manifest_name}": body,
                f"{base}/SHA256SUMS": sums,
                f"https://github.com/{repo}/releases.atom": atom([("2026-11-12T00:00:00Z", f"release-{sha}")])}

    def _git_entries(self, payload, version="2.56.0", name=None, triple="x86_64-unknown-linux-musl"):
        name = name or f"git-{version}-{triple}.tar.xz"
        return [("git", "laputa-systems/git-build", "release-git", "git", version, payload, name)]

    def test_git_bundle_install_current_and_unmanaged(self):
        payload = self._git_tar()
        inst = self.buildlib_make(self._git_entries(payload))
        inst.install_git()
        sha = hashlib.sha256(payload).hexdigest()
        current = self.home / ".local/share/git/current"
        self.assertEqual(os.readlink(current), str(inst.buildlib_cache / "git" / sha))
        self.assertTrue((current / "bin/git").is_file())
        self.assertEqual(os.readlink(self.dest_path("git")), str(current / "bin/git"))
        self.assertEqual(os.readlink(self.dest_path("git-upload-pack")), str(current / "bin/git-upload-pack"))
        self.assertFalse(self.dest_path("git-submodule").exists())
        self.assertEqual(self.state("git"), sha)
        again = self.buildlib_make(self._git_entries(payload))
        again.install_git()
        self.assertFalse(again.changed)
        self.dest_path("git").unlink()
        self.dest_path("git").write_text("foreign")
        with self.assertRaises(SkipInstall):
            self.buildlib_make(self._git_entries(payload)).install_git()
        self.assertEqual(self.dest_path("git").read_text(), "foreign")

    def test_git_interrupted_activation_resumes(self):
        payload = self._git_tar()
        entries = self._git_entries(payload)
        for interruption in ("publication", "selection", "state"):
            with self.subTest(interruption=interruption), tempfile.TemporaryDirectory(dir=self.root) as scratch:
                old_home = self.home
                self.home = Path(scratch) / "home"
                try:
                    inst = self.buildlib_make(entries)
                    if interruption == "publication":
                        patcher = patch.object(inst, "switch_symlink", return_value=False)
                    elif interruption == "selection":
                        patcher = patch.object(inst, "link_symlink", side_effect=SkipInstall("git", "interrupted"))
                    else:
                        patcher = patch.object(inst, "write_state", side_effect=SkipInstall("git", "state"))
                    with patcher, self.assertRaises(SkipInstall):
                        inst.install_git()
                    fresh = self.buildlib_make(entries)
                    fresh.install_git()
                    sha = hashlib.sha256(payload).hexdigest()
                    self.assertEqual(os.readlink(inst.git_home / "current"),
                                     str(inst.buildlib_cache / "git" / sha))
                    self.assertTrue(self.dest_path("git").is_symlink())
                    self.assertTrue(self.state("git"))
                    self.assertIn(("D", inst.buildlib_cache / "git" / sha), fresh.claims)
                finally:
                    self.home = old_home

    def test_git_skips_when_the_lock_lacks_the_asset(self):
        lock = self.root / "empty.lock.json"
        lock.write_text(json.dumps({"schema": 1, "tools": {}}))
        inst = self.make({})
        inst.env["USR_BUILDLIB_LOCK"] = str(lock)
        with self.assertRaises(SkipInstall) as ctx:
            inst.install_git()
        self.assertIn("no git asset", str(ctx.exception))
        self.assertFalse((self.home / ".local/share/git/current").exists())

    def test_git_retires_flat_bundle_helper_launchers_and_templates(self):
        payload = self._git_tar()
        inst = self.buildlib_make(self._git_entries(payload))
        current = inst.git_home / "current"
        self.dest_path("git").parent.mkdir(parents=True, exist_ok=True)
        os.symlink(str(current / "git-submodule"), self.dest_path("git-submodule"))
        os.symlink("/elsewhere/git-sh-setup", self.dest_path("git-sh-setup"))
        exclude = self.dest_path("git").parent.parent / "share/git-core/templates/info/exclude"
        exclude.parent.mkdir(parents=True)
        exclude.write_text(installer.FLAT_GIT_EXCLUDE_TEMPLATE + "\n")
        inst.install_git()
        self.assertFalse(self.dest_path("git-submodule").is_symlink())
        self.assertEqual(os.readlink(self.dest_path("git-sh-setup")), "/elsewhere/git-sh-setup")
        self.assertFalse(exclude.exists())

    def test_git_rejects_a_payload_missing_commands(self):
        payload = make_tar({"bin/git": b"g"}, "w:xz")
        inst = self.buildlib_make(self._git_entries(payload))
        with self.assertRaises(SkipInstall):
            inst.install_git()
        self.assertFalse((self.home / ".local/share/git/current").exists())

    def test_git_rejects_archive_digest_mismatch(self):
        payload = self._git_tar()
        inst = self.buildlib_make(self._git_entries(payload))
        module = self.buildlib
        url = ("https://github.com/laputa-systems/git-build/releases/download/release-git/"
               "git-2.56.0-x86_64-unknown-linux-musl.tar.xz")
        module.routes[url] = payload + b"tampered"
        with self.assertRaises(SkipInstall):
            inst.install_git()
        self.assertFalse((self.home / ".local/share/git/current").exists())

    def test_release_tags_order_by_date_not_name(self):
        feed = atom([("2026-11-01T00:00:00Z", "release-ffff"), ("2026-11-12T00:00:00Z", "release-0000"),
                     ("2026-11-05T00:00:00Z", "v9"), ("2026-11-10T00:00:00Z", "release-8888")])
        inst = self.make({"https://x/feed": feed})
        self.assertEqual(inst.release_tags("https://x/feed", prefix="release-"),
                         ["release-0000", "release-8888", "release-ffff"])
        self.assertEqual(inst.latest_tag("https://x/feed"), "release-0000")
        self.assertEqual(inst.latest_tag("https://x/feed", exclude_prefix="release-"), "v9")

    def test_ssh_bundle_and_traversal_rejected(self):
        members = {name: b"x" for name in ("ssh", "ssh-keygen", "ssh-agent", "ssh-add", "sftp", "scp")}
        sha = "6" * 40
        routes = self._build_routes("laputa-systems/ssh-build", "ssh", sha, make_zip(members, executable=set(members)), version="10.6p1", archive_fmt="zip")
        inst = self.make(routes)
        inst.install_ssh()
        self.assertTrue(self.dest_path("ssh").is_symlink())
        self.assertTrue((self.home / ".local/share/ssh/current/ssh").is_file())
        sha = "7" * 40
        bad_payload = make_zip({"../evil": b"x", **members}, executable=set(members))
        routes = self._build_routes("laputa-systems/ssh-build", "ssh", sha, bad_payload, version="10.6p1", etag="e2", archive_fmt="zip")
        inst = self.make(routes)
        with self.assertRaises(SkipInstall):
            inst.install_ssh()

    def test_oxish_bundle(self):
        payload = make_zip({"bin/oxish-server": b"s", "bin/oxish-session": b"x", "LICENSE-MIT": b"l"},
                           executable={"bin/oxish-server", "bin/oxish-session"})
        sha = "8" * 40
        routes = self._build_routes("laputa-systems/ssh-build", "oxish", sha, payload, version="0.2.0", archive_fmt="zip")
        inst = self.make(routes)
        inst.install_oxish()
        self.assertTrue(self.dest_path("oxish-server").is_symlink())
        self.assertEqual(self.state("oxish-server"), "e")

    def _gluon_entries(self, payload, triple="x86_64-unknown-linux-musl"):
        return [("gluon", "laputa-systems/gluon", "release-gluon", "gluon", "",
                 payload, f"gluon-{triple}.tar.xz")]

    def test_gluon_bundle(self):
        members = {"meson": b"m", "ninja": b"n", "gluon-build": b"b"}
        payload = make_tar(members, mode="w:xz")
        inst = self.buildlib_make(self._gluon_entries(payload))
        inst.install_gluon()
        sha = hashlib.sha256(payload).hexdigest()
        for command in ("meson", "ninja", "gluon-build"):
            self.assertEqual(os.readlink(self.dest_path(command)),
                             str(inst.gluon_home / "current" / command))
        self.assertEqual(os.readlink(inst.gluon_home / "current"),
                         str(inst.buildlib_cache / "gluon" / sha))
        self.assertEqual(self.state("gluon"), sha)
        again = self.buildlib_make(self._gluon_entries(payload))
        again.install_gluon()
        self.assertFalse(again.changed)

    def test_gluon_refuses_a_foreign_launcher(self):
        members = {"meson": b"m", "ninja": b"n", "gluon-build": b"b"}
        payload = make_tar(members, mode="w:xz")
        self.dest_path("meson").parent.mkdir(parents=True, exist_ok=True)
        self.dest_path("meson").write_text("foreign")
        inst = self.buildlib_make(self._gluon_entries(payload))
        with self.assertRaises(SkipInstall):
            inst.install_gluon()
        self.assertEqual(self.dest_path("meson").read_text(), "foreign")
        self.assertFalse((inst.gluon_home / "current").exists())

    def test_locked_observation_tracks_the_lock_cache_and_launchers(self):
        def observe(inst):
            observed = inst.observe_locked("gluon")
            assert observed is not None
            return observed

        first = make_tar({"meson": b"m", "ninja": b"n", "gluon-build": b"b"}, mode="w:xz")
        inst = self.buildlib_make(self._gluon_entries(first))
        inst.install_gluon()
        observed = observe(inst)
        self.assertEqual((observed.state, observed.bindir), ("current", inst.buildlib_cache / "gluon" / hashlib.sha256(first).hexdigest()))
        second = make_tar({"meson": b"m2", "ninja": b"n2", "gluon-build": b"b2"}, mode="w:xz")
        bumped = self.buildlib_make(self._gluon_entries(second))
        observed = observe(bumped)
        self.assertEqual((observed.state, observed.bindir, observed.record), ("usable", None, hashlib.sha256(second).hexdigest()))
        self.assertIn("keeps the installed gluon", observed.detail)
        self.dest_path("gluon-build").unlink()
        observed = observe(bumped)
        self.assertEqual((observed.state, observed.detail), ("missing", "missing gluon-build"))
        self.assertIsNone(bumped.observe_locked("claude"))

    def test_a_failed_locked_install_keeps_the_usable_installation(self):
        first = make_tar({"meson": b"m", "ninja": b"n", "gluon-build": b"b"}, mode="w:xz")
        self.buildlib_make(self._gluon_entries(first)).install_gluon()
        selected = os.readlink(self.dest_path("gluon-build"))
        second = make_tar({"meson": b"m2", "ninja": b"n2", "gluon-build": b"b2"}, mode="w:xz")
        bumped = self.buildlib_make(self._gluon_entries(second))
        bumped.routes.clear()
        with patch.object(bumped, "warn") as warn:
            bumped.install_gluon()
        self.assertIn("keeping installed gluon", warn.call_args.args[0])
        self.assertEqual(os.readlink(self.dest_path("gluon-build")), selected)
        self.dest_path("gluon-build").unlink()
        with self.assertRaisesRegex(SkipInstall, "buildlib install failed"):
            bumped.install_gluon()

    def test_available_archive_prefers_tar_xz_then_legacy(self):
        base = "https://x/releases/download/t"
        both = self.make({f"{base}/a.tar.xz": (b"", {"ETag": "1"}), f"{base}/a.tar.gz": (b"", {"ETag": "2"})})
        self.assertEqual(both.available_archive(base, "a", "tar.gz"), "a.tar.xz")
        legacy = self.make({f"{base}/a.tar.gz": (b"", {"ETag": "2"})})
        self.assertEqual(legacy.available_archive(base, "a", "tar.gz"), "a.tar.gz")
        self.assertEqual(self.make({}).available_archive(base, "a", "zip"), "")

    def _bctl_release(self, tag, script):
        """Publishes a fake release to a fake `gh` and returns the directory to put on PATH."""
        import hashlib
        triple = "x86_64-unknown-linux-musl"
        top = f"bctl-0.1.0-abc-{triple}"
        buffer = io.BytesIO()
        with tarfile.open(fileobj=buffer, mode="w:xz") as archive:
            for name in (top, f"{top}/bin"):
                info = tarfile.TarInfo(name)
                info.type = tarfile.DIRTYPE
                info.mode = 0o755
                archive.addfile(info)
            info = tarfile.TarInfo(f"{top}/bin/bctl")
            info.size = len(script)
            info.mode = 0o755
            archive.addfile(info, io.BytesIO(script))
        payload = buffer.getvalue()
        image = b"image zip " + tag.encode()
        published = self.root / "gh-releases" / tag
        published.mkdir(parents=True)
        (published / f"{top}.tar.xz").write_bytes(payload)
        (published / f"nanos-hydrogen-{triple}.zip").write_bytes(image)
        (published / f"SHA256SUMS-{triple}").write_text(
            f"{hashlib.sha256(payload).hexdigest()}  {top}.tar.xz\n{hashlib.sha256(image).hexdigest()}  nanos-hydrogen-{triple}.zip\n")
        (self.root / "gh-releases/list").write_text(f"{tag}\nrelease-older\n")
        fake = self.root / "gh-bin"
        fake.mkdir(exist_ok=True)
        gh = fake / "gh"
        gh.write_text(f"""#!/bin/sh
root={self.root}/gh-releases
case "$1 $2" in
    "release list") [ "$3 $4" = "-R joshuarli/bctl" ] && cat "$root/list" ;;
    "release download") [ "$4 $5 $6" = "-R joshuarli/bctl -p" ] && [ "$8" = -D ] && cp "$root/$3/$7" "$9/" ;;
    *) exit 1 ;;
esac
""")
        gh.chmod(0o755)
        return fake

    def test_bctl_installs_after_image_pull_and_doctor_pass(self):
        log = self.root / "bctl.log"
        script = f"#!/bin/sh\necho \"$*\" >> {log}\n[ \"$1\" = image ] && cat \"$5\" >> {log}\necho >> {log}\n".encode()
        inst = self.make(extra_bin=self._bctl_release("release-aaa", script))
        inst.install_bctl()
        zip_path = self.home / ".local/share/bctl/releases/.nanos-hydrogen-x86_64-unknown-linux-musl.zip"
        self.assertEqual(log.read_text(), f"image pull nanos-hydrogen --archive {zip_path}\nimage zip release-aaa\ndoctor\n\n")
        self.assertFalse(zip_path.exists())
        link = self.dest_path("bctl")
        self.assertEqual(os.readlink(link), str(self.home / ".local/share/bctl/current/bin/bctl"))
        self.assertTrue((self.home / ".local/share/bctl/current/bin/bctl").is_file())

    def test_bctl_keeps_the_installed_release_when_image_pull_fails(self):
        self.make(extra_bin=self._bctl_release("release-aaa", b"#!/bin/sh\nexit 0\n")).install_bctl()
        current = self.home / ".local/share/bctl/current"
        before = os.readlink(current)
        with self.assertRaises(SkipInstall):
            self.make(extra_bin=self._bctl_release("release-bbb", b"#!/bin/sh\n[ \"$1\" = image ] && exit 1\nexit 0\n")).install_bctl()
        self.assertEqual(os.readlink(current), before)
        self.assertEqual([p.name for p in (self.home / ".local/share/bctl/releases").iterdir() if not p.name.startswith(".")], ["release-aaa-x86_64-unknown-linux-musl"])

    def test_bctl_prune_keeps_a_release_whose_daemon_still_runs(self):
        self.make(extra_bin=self._bctl_release("release-aaa", b"#!/bin/sh\n[ \"$1\" = daemon ] && sleep 60\nexit 0\n")).install_bctl()
        releases = self.home / ".local/share/bctl/releases"
        old = releases / "release-aaa-x86_64-unknown-linux-musl"
        daemon = subprocess.Popen([str(old / "bin/bctl"), "daemon"])
        try:
            time.sleep(0.2)
            shutil.rmtree(self.root / "gh-releases")
            self.make(extra_bin=self._bctl_release("release-bbb", b"#!/bin/sh\nexit 0\n")).install_bctl()
            self.assertEqual(Path(os.readlink(self.home / ".local/share/bctl/current")).name, "release-bbb-x86_64-unknown-linux-musl")
            self.assertTrue((old / "bin/bctl").is_file())
        finally:
            daemon.kill()
            daemon.wait()
        self.make(extra_bin=self.root / "gh-bin").prune_bctl_releases()
        self.assertFalse(old.exists())

    def ctrs_codesign(self, entitlements=True):
        """A codesign that verifies and reports (or hides) the virtualization entitlement."""
        fake = self.root / "ctrs-bin"
        fake.mkdir(exist_ok=True)
        entitlements_xml = "<plist><dict><key>com.apple.security.virtualization</key><true/></dict></plist>"
        text = "#!/bin/sh\n"
        if entitlements:
            text += f'for arg in "$@"; do [ "$arg" = --entitlements ] && printf \'%s\\n\' {json.dumps(entitlements_xml)}; done\n'
        (fake / "codesign").write_text(text + "exit 0\n")
        (fake / "codesign").chmod(0o755)
        return fake

    def ctrs_release(self, triple, *, tag="release-" + "1" * 40, binary=None, init=None, guest=True, form="zip"):
        """A pinned fake ctrs release whose binaries are zip or tar.xz archives: (pin path, routes, archive names)."""
        base = f"https://ctrs.test/releases/download/{tag}"
        routes, digests, names = {}, {}, []

        def asset(name, payload):
            routes[f"{base}/{name}"] = payload
            digests[name] = hashlib.sha256(payload).hexdigest()
            names.append(name)
            return {"archive": name, "sha256": digests[name]}

        def packed(name, payload):
            if form == "zip":
                return make_zip({name: payload}, executable=(name,))
            return make_tar({name: payload}, mode="w:xz")

        entry = {"binary": asset(f"ctrs-{triple}.{form}", packed(f"ctrs-{triple}", binary or f"binary {triple}".encode()))}
        if init is not None:
            entry["init"] = asset(f"ctrs-init-{triple}.{form}", packed(f"ctrs-init-{triple}", init))
        pin = {"schema": 1, "repo": "joshuarli/ctrs", "tag": tag,
               "release_url": base + "/", "targets": {triple: entry}}
        if guest:
            guest_name = "ctrs-guest-aarch64.tar.gz" if form == "zip" else "ctrs-guest-aarch64.tar.xz"
            pin["guest"] = asset(guest_name, self.ctrs_guest_archive(guest_name))
        routes[f"{base}/SHA256SUMS"] = "".join(f"{digest}  {name}\n" for name, digest in digests.items()).encode()
        path = self.root / f"ctrs-{triple}.pin.json"
        path.write_text(json.dumps(pin))
        return path, routes, names

    def ctrs_guest_archive(self, name="ctrs-guest-aarch64.tar.gz") -> bytes:
        """A gzip or xz tar holding a sparse data.img, made by tar so the holes survive extraction."""
        source = self.root / "guest-source"
        source.mkdir(exist_ok=True)
        (source / "Image").write_bytes(b"kernel image\n")
        (source / "initramfs.cpio").write_bytes(b"initramfs\n")
        with (source / "data.img").open("wb") as stream:
            stream.write(b"template head")
            stream.seek(48 * 1024 * 1024)
            stream.write(b"template tail")
        archive = self.root / name
        create = "-cJf" if name.endswith(".tar.xz") else "-czf"
        for flags in (["--sparse"], []):
            result = subprocess.run(["tar", *flags, create, str(archive), "Image", "initramfs.cpio", "data.img"],
                                    cwd=source, capture_output=True)
            if result.returncode == 0:
                return archive.read_bytes()
        self.fail(f"cannot build a guest fixture with tar: {result.stderr!r}")

    def test_ctrs_darwin_install_verifies_digests_and_keeps_the_guest_template_sparse(self):
        self.check_ctrs_darwin_install("zip")

    def test_ctrs_darwin_install_takes_a_tar_xz_pin_and_keeps_the_guest_template_sparse(self):
        self.check_ctrs_darwin_install("tar.xz")

    def check_ctrs_darwin_install(self, form):
        triple = "aarch64-apple-darwin"
        pin, routes, names = self.ctrs_release(triple, form=form)
        inst = self.make(routes=routes, os_name="darwin", arch="aarch64", extra_bin=self.ctrs_codesign())
        inst.env["USR_CTRS_RELEASE_PIN"] = str(pin)
        inst.install_ctrs()
        self.assertEqual(inst.fetched[:1], [f"https://ctrs.test/releases/download/{'release-' + '1' * 40}/SHA256SUMS"])
        self.assertEqual(sorted(inst.fetched), sorted(routes))
        binary = self.dest_path("ctrs")
        self.assertTrue(os.access(binary, os.X_OK))
        self.assertTrue(binary.read_text().startswith(f"binary {triple}"))
        self.assertEqual(os.readlink(self.dest_path("ctrs-client")), "ctrs")
        guest = self.home / ".local/share/ctrs/guest"
        self.assertEqual((guest / "Image").read_bytes(), b"kernel image\n")
        self.assertEqual((guest / "initramfs.cpio").read_bytes(), b"initramfs\n")
        data = guest / "data.img"
        size = data.stat().st_size
        self.assertEqual(size, 48 * 1024 * 1024 + len(b"template tail"))
        with data.open("rb") as stream:
            self.assertEqual((stream.read(len(b"template head")), stream.seek(size - len(b"template tail")), stream.read()),
                             (b"template head", size - len(b"template tail"), b"template tail"))
        reference = self.root / "guest-reference"
        reference.mkdir()
        with tarfile.open(self.root / names[-1]) as archive:
            archive.extractall(reference)
        self.assertLess(os.stat(reference / "data.img").st_blocks, size // 512)
        self.assertEqual(data.stat().st_blocks, os.stat(reference / "data.img").st_blocks)
        self.assertIn("ctrs", self.state("ctrs"))
        self.assertIn(("S", data), inst.claims)
        self.assertIn(("F", guest / "Image"), inst.claims)
        again = self.make(routes={}, os_name="darwin", arch="aarch64", extra_bin=self.ctrs_codesign())
        again.env["USR_CTRS_RELEASE_PIN"] = str(pin)
        again.install_ctrs()
        self.assertEqual(again.fetched, [])
        self.assertFalse(again.changed)
        self.assertEqual(sorted(c for c in again.claims if c[0] != "E"), sorted(c for c in inst.claims if c[0] != "E"))

    def test_ctrs_linux_install_adds_the_agent_binary_and_no_guest_assets(self):
        triple = "x86_64-unknown-linux-musl"
        for form in ("zip", "tar.xz"):
            with self.subTest(form=form):
                pin, routes, _ = self.ctrs_release(triple, init=f"{form} agent\n".encode(), form=form)
                inst = self.make(routes=routes, os_name="linux", arch="x86_64")
                inst.env["USR_CTRS_RELEASE_PIN"] = str(pin)
                inst.install_ctrs()
                self.assertTrue(inst.changed)
                self.assertTrue(os.access(self.dest_path("ctrs"), os.X_OK))
                self.assertTrue(os.access(self.dest_path("ctrs-init"), os.X_OK))
                self.assertEqual(self.dest_path("ctrs-init").read_text(), f"{form} agent\n")
                self.assertEqual(os.readlink(self.dest_path("ctrs-client")), "ctrs")
                self.assertFalse((self.home / ".local/share/ctrs/guest").exists())
                record = self.state("ctrs")
                self.assertIn(f"ctrs-{triple}.{form}", record)
                self.assertIn(f"ctrs-init-{triple}.{form}", record)

    def test_ctrs_refuses_a_tar_xz_without_the_executable_as_a_regular_file(self):
        triple = "x86_64-unknown-linux-musl"
        pin, routes, names = self.ctrs_release(triple, init=b"agent\n", form="tar.xz")
        buffer = io.BytesIO()
        with tarfile.open(fileobj=buffer, mode="w:xz") as archive:
            link = tarfile.TarInfo(f"ctrs-init-{triple}")
            link.type, link.linkname = tarfile.SYMTYPE, "/bin/sh"
            archive.addfile(link)
        value = json.loads(pin.read_text())
        base = value["release_url"].rstrip("/")
        routes[f"{base}/{names[1]}"] = buffer.getvalue()
        value["targets"][triple]["init"]["sha256"] = hashlib.sha256(buffer.getvalue()).hexdigest()
        pin.write_text(json.dumps(value))
        routes[f"{base}/SHA256SUMS"] = "".join(
            f"{hashlib.sha256(routes[f'{base}/{name}']).hexdigest()}  {name}\n" for name in names).encode()
        inst = self.make(routes=routes, os_name="linux", arch="x86_64")
        inst.env["USR_CTRS_RELEASE_PIN"] = str(pin)
        with self.assertRaises(SkipInstall) as error:
            inst.install_ctrs()
        self.assertIn(f"ctrs-init-{triple}.tar.xz does not contain ctrs-init-{triple}", str(error.exception))
        self.assertFalse(self.dest_path("ctrs").exists())

    def test_ctrs_keeps_the_installed_release_on_a_digest_mismatch(self):
        triple = "aarch64-apple-darwin"
        pin, routes, _ = self.ctrs_release(triple)
        first = self.make(routes=routes, os_name="darwin", arch="aarch64", extra_bin=self.ctrs_codesign())
        first.env["USR_CTRS_RELEASE_PIN"] = str(pin)
        first.install_ctrs()
        before = self.dest_path("ctrs").read_bytes()
        tampered = json.loads(pin.read_text())
        tampered["targets"][triple]["binary"]["sha256"] = "b" * 64
        pin.write_text(json.dumps(tampered))
        reinstall = self.make(routes=routes, os_name="darwin", arch="aarch64", extra_bin=self.ctrs_codesign())
        reinstall.env["USR_CTRS_RELEASE_PIN"] = str(pin)
        with self.assertRaises(SkipInstall) as error:
            reinstall.install_ctrs()
        self.assertIn("SHA256SUMS", str(error.exception))
        self.assertEqual(self.dest_path("ctrs").read_bytes(), before)
        self.assertFalse(reinstall.changed)

    def test_ctrs_release_checksum_mismatch_preserves_the_installed_binary(self):
        triple = "aarch64-apple-darwin"
        pin, routes, names = self.ctrs_release(triple)
        first = self.make(routes=routes, os_name="darwin", arch="aarch64", extra_bin=self.ctrs_codesign())
        first.env["USR_CTRS_RELEASE_PIN"] = str(pin)
        first.install_ctrs()
        before = self.dest_path("ctrs").read_bytes()
        routes[f"https://ctrs.test/releases/download/{'release-' + '1' * 40}/{names[0]}"] = b"corrupt zip"
        (self.home / ".local/state/dl/ctrs").unlink()
        reinstall = self.make(routes=routes, os_name="darwin", arch="aarch64", extra_bin=self.ctrs_codesign())
        reinstall.env["USR_CTRS_RELEASE_PIN"] = str(pin)
        with self.assertRaises(SkipInstall) as error:
            reinstall.install_ctrs()
        self.assertIn("does not match the digest", str(error.exception))
        self.assertEqual(self.dest_path("ctrs").read_bytes(), before)

    def test_ctrs_requires_the_signed_entitlement_and_a_supported_platform(self):
        triple = "aarch64-apple-darwin"
        pin, routes, _ = self.ctrs_release(triple)
        unsigned = self.make(routes=routes, os_name="darwin", arch="aarch64", extra_bin=self.ctrs_codesign(entitlements=False))
        unsigned.env["USR_CTRS_RELEASE_PIN"] = str(pin)
        with self.assertRaises(SkipInstall) as error:
            unsigned.install_ctrs()
        self.assertIn("com.apple.security.virtualization", str(error.exception))
        self.assertFalse(self.dest_path("ctrs").exists())
        intel = self.make(routes=routes, os_name="darwin", arch="x86_64")
        intel.env["USR_CTRS_RELEASE_PIN"] = str(pin)
        with self.assertRaises(SkipInstall) as error:
            intel.install_ctrs()
        self.assertIn("no ctrs release for darwin/x86_64", str(error.exception))

    def test_ctrs_pin_rejects_untrusted_shapes(self):
        triple = "aarch64-unknown-linux-musl"
        pin, _, _ = self.ctrs_release(triple, init=b"agent\n")
        value = json.loads(pin.read_text())
        self.assertEqual(installer.ctrs_pin_problem(value), "")
        for mutate, expected in (
            (lambda v: v.update(tag="release-xyz"), "release-<commit>"),
            (lambda v: v.update(repo="someone/else"), "repo must be joshuarli/ctrs"),
            (lambda v: v["targets"][triple]["binary"].update(archive="../../etc/passwd"), "plain release file name"),
            (lambda v: v["targets"][triple]["binary"].update(sha256="0" * 63), "SHA256SUMS sha256"),
            (lambda v: v["targets"][triple]["binary"].update(archive=f"ctrs-{triple}.tar.gz"), "not a .tar.xz or .zip archive"),
            (lambda v: v["guest"].update(archive="ctrs-guest-aarch64.zip"), "not a .tar.xz or .tar.gz archive"),
            (lambda v: v.update(release_url="https://x/y"), "release_url"),
            (lambda v: v.update(extra=1), "exactly schema, repo, tag, release_url, targets and guest"),
        ):
            with self.subTest(expected=expected):
                broken = json.loads(json.dumps(value))
                mutate(broken)
                self.assertIn(expected, installer.ctrs_pin_problem(broken))

    def test_opencode_archive_shim_and_current(self):
        import hashlib
        target = "linux-x64"
        asset = f"opencode-{installer.OPENCODE_VERSION}-{target}.tar.xz"
        url = f"{installer.MIRROR_BASE}/{asset}"
        payload = make_tar({"opencode": b"binary"}, mode="w:xz")
        digest = hashlib.sha256(payload).hexdigest()
        with patch.dict(installer.OPENCODE_MIRROR_SHA256, {target: digest}):
            inst = self.make({url: payload})
            inst.install_opencode()
            self.assertEqual((self.home / ".opencode/bin/opencode").read_bytes(), b"binary")
            self.assertFalse(self.dest_path("opencode2").exists())
            self.assertFalse((self.home / ".opencode/bin/opencode2").exists())
            self.assertEqual(self.dest_path("opencode").read_text(), '#!/bin/sh\nexec "${HOME}/.opencode/bin/opencode" "$@"\n')
            inst = self.make({url: payload})
            inst.install_opencode()
            self.assertFalse(inst.changed)

    def test_opencode_keeps_foreign_file(self):
        import hashlib
        target = "linux-x64"
        asset = f"opencode-{installer.OPENCODE_VERSION}-{target}.tar.xz"
        url = f"{installer.MIRROR_BASE}/{asset}"
        payload = make_tar({"opencode": b"binary"}, mode="w:xz")
        digest = hashlib.sha256(payload).hexdigest()
        inst = self.make({url: payload})
        foreign = self.dest_path("opencode")
        foreign.write_text("#!/bin/sh\necho foreign\n")
        foreign.chmod(0o755)
        with patch.dict(installer.OPENCODE_MIRROR_SHA256, {target: digest}):
            inst.install_opencode()
        self.assertEqual(foreign.read_text(), "#!/bin/sh\necho foreign\n")

    def test_opencode_retires_legacy_launchers(self):
        state = self.home / ".local/state/dl"
        state.mkdir(parents=True, exist_ok=True)
        old_record = f"opencode2-{installer.OPENCODE_VERSION}-linux-x64\n"
        (state / "opencode2").write_text(old_record)
        shim = '#!/bin/sh\nexec "${HOME}/.opencode/bin/opencode" "$@"\n'
        for old in (self.dest_path("opencode2"), self.home / ".opencode/bin/opencode2"):
            old.parent.mkdir(parents=True, exist_ok=True)
            old.write_text(shim)
        inst = self.make({})
        inst.retire_opencode_alias()
        self.assertFalse((state / "opencode2").exists())
        self.assertEqual(self.state("opencode"), old_record.strip().replace("opencode2-", "opencode-", 1))
        self.assertFalse(self.dest_path("opencode2").exists())
        self.assertFalse((self.home / ".opencode/bin/opencode2").exists())
        self.assertEqual(inst.removed, {state / "opencode2", self.dest_path("opencode2"),
                                        self.home / ".opencode/bin/opencode2"})

    def test_opencode_upgrades_legacy_install_without_redownload(self):
        state = self.home / ".local/state/dl"
        state.mkdir(parents=True, exist_ok=True)
        (state / "opencode2").write_text(f"opencode2-{installer.OPENCODE_VERSION}-linux-x64\n")
        binary = self.home / ".opencode/bin/opencode"
        binary.parent.mkdir(parents=True, exist_ok=True)
        binary.write_bytes(b"binary")
        shim = '#!/bin/sh\nexec "${HOME}/.opencode/bin/opencode" "$@"\n'
        for launcher in (self.dest_path("opencode"), self.dest_path("opencode2"),
                         self.home / ".opencode/bin/opencode2"):
            launcher.parent.mkdir(parents=True, exist_ok=True)
            launcher.write_text(shim)
            launcher.chmod(0o755)
        inst = self.make({})
        inst.install_opencode()
        self.assertFalse(inst.changed)
        self.assertEqual(binary.read_bytes(), b"binary")
        self.assertEqual(self.state("opencode"), f"opencode-{installer.OPENCODE_VERSION}-linux-x64")
        self.assertFalse(self.dest_path("opencode2").exists())
        self.assertFalse((self.home / ".opencode/bin/opencode2").exists())

    def test_player_linux_and_ghostty_rejections(self):
        inst = self.make({}, os_name="darwin", arch="x86_64")
        with self.assertRaises(SkipInstall):
            inst.install_ghostty_custom()
        inst = self.make({}, os_name="linux", arch="aarch64")
        with self.assertRaises(SkipInstall):
            inst.install_player()

    def test_player_glibc_linux_is_rejected_before_download(self):
        with patch("installer._host_userland_is_musl", return_value=False):
            inst = self.make({}, os_name="linux", arch="x86_64")
            with self.assertRaises(SkipInstall) as ctx:
                inst.install_player()
        self.assertIn("musl-only", str(ctx.exception))

    def test_official_installers(self):
        import hashlib
        for tool, artifact, binary in (
                ("claude", "claude-install", "claude"),
                ("muse", "muse-install", "muse"),
                ("antigravity", "antigravity-install", "agy")):
            script = f"#!/bin/sh\nprintf '#!/bin/sh\\nexit 0\\n' > \"$HOME/.local/bin/{binary}\"\nchmod +x \"$HOME/.local/bin/{binary}\"\n"
            if tool == "antigravity":
                script += f"printf '#!/bin/sh\\nexit 0\\n' > \"$2/{binary}\"\nchmod +x \"$2/{binary}\"\n"
            payload = make_tar({"install.sh": script.encode()}, mode="w:xz")
            digest = hashlib.sha256(payload).hexdigest()
            routes = {f"{installer.MIRROR_BASE}/{artifact}.tar.xz": payload}
            with patch.dict(installer.INSTALL_SCRIPT_MIRROR_SHA256, {artifact: digest}):
                inst = self.make(routes)
                getattr(inst, f"install_{tool}")()
            self.assertTrue(self.dest_path(binary).is_file(), tool)

    def test_official_installer_checksum_mismatch_is_a_skip(self):
        payload = make_tar({"install.sh": b"#!/bin/sh\nexit 1\n"}, mode="w:xz")
        inst = self.make({f"{installer.MIRROR_BASE}/claude-install.tar.xz": payload})
        with self.assertRaises(SkipInstall) as ctx:
            inst.install_claude()
        self.assertIn("checksum mismatch", str(ctx.exception))
        self.assertFalse(self.dest_path("claude").exists())

    def test_default_tools_platforms_and_server(self):
        darwin = default_tools("darwin", "aarch64", "")
        self.assertIn("ffmpeg", darwin)
        self.assertIn("img", darwin)
        self.assertNotIn("fs", darwin)
        self.assertIn("lz", darwin)
        self.assertIn("ctrs", darwin)
        self.assertNotIn("img", default_tools("darwin", "x86_64", ""))
        self.assertNotIn("lz", default_tools("darwin", "x86_64", ""))
        self.assertNotIn("ctrs", default_tools("darwin", "x86_64", ""))
        self.assertNotIn("ast-grep", default_tools("darwin", "x86_64", ""))
        self.assertNotIn("bun", default_tools("darwin", "x86_64", ""))
        self.assertIn("ghostty-custom", darwin)
        self.assertIn("jaq", darwin)
        for os_name, arch in (("darwin", "aarch64"), ("linux", "x86_64"), ("linux", "aarch64")):
            self.assertIn("zig", default_tools(os_name, arch, ""))
        self.assertNotIn("zig", default_tools("darwin", "x86_64", ""))
        self.assertIn("ast-grep", darwin)
        self.assertIn("bun", darwin)
        self.assertIn("vault", darwin)
        self.assertEqual(darwin.count("vault"), 1)
        linux_arm = default_tools("linux", "aarch64", "")
        self.assertIn("jaq", linux_arm)
        self.assertIn("ast-grep", linux_arm)
        self.assertIn("bun", linux_arm)
        self.assertIn("vault", linux_arm)
        self.assertIn("vault", default_tools("linux", "x86_64", ""))
        self.assertIn("ctrs", default_tools("linux", "x86_64", ""))
        self.assertIn("lz", linux_arm)
        self.assertIn("mold", linux_arm)
        self.assertNotIn("player", linux_arm)
        self.assertIn("gluon", linux_arm)
        self.assertIn("lz", default_tools("linux", "x86_64", ""))
        for tool in ("python3", "ffmpeg", "zig"):
            self.assertIn(tool, default_tools("linux", "x86_64", ""))
        self.assertIn("player", default_tools("linux", "x86_64", "", musl=True))
        self.assertNotIn("player", default_tools("linux", "x86_64", "", musl=False))
        for tool in ("python3", "ffmpeg"):
            self.assertIn(tool, default_tools("darwin", "aarch64", ""))
        server_file = self.root / "server.txt"
        server_file.write_text("fd\nrg\n")
        self.assertEqual(default_tools("linux", "x86_64", "server", server_file), ["fd", "rg"])
        server_file.write_text("fd\nrg\nzig\n")
        self.assertEqual(default_tools("linux", "x86_64", "server", server_file), ["fd", "rg", "zig"])
        alpine_profile = Path(__file__).resolve().parents[2] / "host/alpine/tools-server.txt"
        self.assertIn("vault", default_tools("linux", "x86_64", "server", alpine_profile))

    def test_default_harness_installs_follow_one_switchboard(self):
        import harnesses
        self.assertNotIn("cmd", default_tools("darwin", "aarch64", ""))
        defaults = default_tools("darwin", "aarch64", "", harness_switches={
            **dict.fromkeys(harnesses.HARNESS_IDS, True), harnesses.BRIDGE_ID: False,
        })
        self.assertTrue({"agy", "muse"} <= set(defaults))
        enabled = dict.fromkeys(harnesses.HARNESS_IDS, True)
        self.assertIn("cmd", default_tools("darwin", "aarch64", "", harness_switches=enabled))
        disabled = dict.fromkeys(harnesses.HARNESS_IDS, False)
        tools = default_tools("darwin", "aarch64", "", harness_switches=disabled)
        self.assertFalse(set(harnesses.CLI_HARNESSES) & set(tools))
        self.assertTrue({"fd", "rg", "nodejs", "python3"} <= set(tools))

    def test_pi_go_keeps_only_the_opencode_credential_helper_dependency(self):
        import harnesses
        switches = {**dict.fromkeys(harnesses.HARNESS_IDS, True), "opencode": False}
        self.assertIn("opencode", default_tools("linux", "x86_64", "", harness_switches=switches))
        for disabled in ("pi", "opencode-go"):
            self.assertNotIn("opencode", default_tools("linux", "x86_64", "",
                harness_switches={**switches, disabled: False}))

    def test_record_managed_installs(self):
        inst = self.make()
        inst.install_cmd()
        launcher = self.dest_path("cmd")
        owned = self.root / "owned"
        owned.write_text("")
        fresh = self.make()
        fresh.record_managed_installs()
        lines = {f"{kind}\t{path}" for kind, path in fresh.claims}
        self.assertIn(f"F\t{launcher}", lines)
        self.assertIn(f"F\t{self.home}/.local/state/dl/cmd", lines)
        self.assertIn(f"D\t{self.home}/.local/share/command-code", lines)

    USR_HOOK_TRIPLE = "x86_64-unknown-linux-musl"

    def usr_hook_archive(self, version="0.1.0", status=0, member=None, notices=True):
        triple = self.USR_HOOK_TRIPLE
        script = f'#!/bin/sh\n[ "$1" = --version ] || exit 2\nprintf "usr-hook {version}\\n"\nexit {status}\n'.encode()
        members = {member or f"usr-hook-{triple}": script}
        if notices:
            members[usr_hook_release.NOTICES] = f"notices for {version}\n".encode()
        return make_tar(members, mode="w:xz")

    def usr_hook_install(self, archives, current=None, os_name="linux", arch="x86_64"):
        """Installer serving every archive (tag -> bytes), pinned to `current`; returns (installer, assets by tag)."""
        triple = self.BUILDLIB_TRIPLES[(os_name, arch)]
        routes, assets = {}, {}
        for tag, archive in archives.items():
            name = f"usr-hook-{triple}.tar.xz"
            routes[usr_hook_release.release_url(tag, name)] = archive
            assets[tag] = {triple: {"name": name, "size": len(archive), "sha256": hashlib.sha256(archive).hexdigest()}}
        inst = self.make(routes, os_name=os_name, arch=arch)
        inst.env["USR_HOOK_PIN"] = str(self.root / "usr-hook.pin.json")
        if current is not None:
            self.usr_hook_pin(inst, current, assets[current])
        return inst, assets

    def usr_hook_pin(self, inst, tag, assets):
        pin = {"schema": 1, "repository": usr_hook_release.REPOSITORY, "tag": tag, "assets": assets}
        Path(inst.env["USR_HOOK_PIN"]).write_text(json.dumps(pin))

    def usr_hook_tag(self, digit):
        return "usr-hook-release-" + digit * 40

    def fresh_installer(self, inst):
        return FakeInstaller(self.home, os_name=inst.os_name, arch=inst.arch, env=inst.env, routes=inst.routes)

    def test_usr_hook_without_a_pin_is_skipped_cleanly(self):
        inst, _ = self.usr_hook_install({})
        with patch("sys.stdout", new_callable=io.StringIO) as out:
            inst.install("usr-hook")
        self.assertIn("Skipping usr-hook: no release is pinned", out.getvalue())
        self.assertEqual(inst.fetched, [])
        self.assertFalse(self.dest_path("usr-hook").exists())
        self.assertEqual([claim for claim in inst.claims if claim[0] != "E"], [])
        observed = inst.observe_usr_hook()
        self.assertEqual((observed.state, observed.detail),
                         ("current", "no usr-hook release is pinned; hooks run the Python reference"))
        self.assertEqual(inst.usr_hook_launchers(), ())

    def test_usr_hook_malformed_pin_is_an_error(self):
        inst, _ = self.usr_hook_install({})
        Path(inst.env["USR_HOOK_PIN"]).write_text(json.dumps({"schema": 1}))
        with self.assertRaisesRegex(SkipInstall, "the pin needs exactly"):
            inst.install("usr-hook")

    def test_usr_hook_fresh_install_then_unchanged_resync(self):
        archive = self.usr_hook_archive()
        tag = self.usr_hook_tag("a")
        inst, assets = self.usr_hook_install({tag: archive}, tag)
        inst.install("usr-hook")
        sha = hashlib.sha256(archive).hexdigest()
        program = inst.buildlib_cache / "usr-hook" / sha / "usr-hook"
        self.assertEqual(os.readlink(self.dest_path("usr-hook")), str(program))
        self.assertEqual(self.state("usr-hook"), sha)
        self.assertTrue(inst.changed)
        self.assertEqual(inst.usr_hook_launchers(), ("usr-hook",))
        self.assertEqual(subprocess_run([str(self.dest_path("usr-hook")), "--version"]), "usr-hook 0.1.0")
        self.assertEqual((program.parent / usr_hook_release.NOTICES).read_text(), "notices for 0.1.0\n")
        self.assertEqual({claim for claim in inst.claims if claim[0] != "E"},
                         {("D", program.parent), ("F", self.dest_path("usr-hook")),
                          ("F", self.home / ".local/state/dl/usr-hook")})
        self.assertEqual(inst.observe_usr_hook().state, "current")
        again = self.fresh_installer(inst)
        again.install("usr-hook")
        self.assertEqual(again.fetched, [])
        self.assertFalse(again.changed)
        self.assertEqual({claim for claim in again.claims if claim[0] != "E"},
                         {claim for claim in inst.claims if claim[0] != "E"})

    def test_usr_hook_upgrade_and_rollback_switch_the_launcher(self):
        old, new = self.usr_hook_archive("0.1.0"), self.usr_hook_archive("0.2.0")
        tags = (self.usr_hook_tag("a"), self.usr_hook_tag("b"))
        inst, assets = self.usr_hook_install({tags[0]: old, tags[1]: new}, tags[0])
        inst.install("usr-hook")
        self.usr_hook_pin(inst, tags[1], assets[tags[1]])
        self.assertEqual(self.fresh_installer(inst).observe_usr_hook().state, "usable")
        upgraded = self.fresh_installer(inst)
        upgraded.install("usr-hook")
        self.assertEqual(subprocess_run([str(self.dest_path("usr-hook")), "--version"]), "usr-hook 0.2.0")
        self.assertEqual(self.state("usr-hook"), hashlib.sha256(new).hexdigest())
        self.usr_hook_pin(inst, tags[0], assets[tags[0]])
        rolled = self.fresh_installer(inst)
        rolled.install("usr-hook")
        self.assertEqual(rolled.fetched, [])
        self.assertEqual(subprocess_run([str(self.dest_path("usr-hook")), "--version"]), "usr-hook 0.1.0")
        self.assertEqual(self.state("usr-hook"), hashlib.sha256(old).hexdigest())

    def test_usr_hook_failed_upgrade_keeps_the_installed_binary_and_retries(self):
        old, new = self.usr_hook_archive("0.1.0"), self.usr_hook_archive("0.2.0")
        tags = (self.usr_hook_tag("a"), self.usr_hook_tag("b"))
        inst, assets = self.usr_hook_install({tags[0]: old, tags[1]: new}, tags[0])
        inst.install("usr-hook")
        self.usr_hook_pin(inst, tags[1], assets[tags[1]])
        url = usr_hook_release.release_url(tags[1], f"usr-hook-{self.USR_HOOK_TRIPLE}.tar.xz")
        bad = self.fresh_installer(inst)
        bad.routes = {**inst.routes, url: new[:-1] + b"?"}
        with patch("sys.stderr", new_callable=io.StringIO) as err:
            bad.install("usr-hook")
        self.assertIn("keeping installed usr-hook", err.getvalue())
        self.assertFalse(bad.changed)
        self.assertEqual(self.state("usr-hook"), hashlib.sha256(old).hexdigest())
        self.assertFalse((bad.buildlib_cache / "usr-hook" / hashlib.sha256(new).hexdigest()).exists())
        self.assertEqual(list((bad.buildlib_cache / "usr-hook").glob(".stage.*")), [])
        retry = self.fresh_installer(inst)
        retry.install("usr-hook")
        self.assertEqual(self.state("usr-hook"), hashlib.sha256(new).hexdigest())
        self.assertTrue(retry.changed)

    def test_usr_hook_first_install_failures_leave_nothing_behind(self):
        triple = self.USR_HOOK_TRIPLE
        tag = self.usr_hook_tag("c")
        cases = {
            "checksum": (self.usr_hook_archive(), "download failed"),
            "wrong member": (self.usr_hook_archive(member="usr-hook"), "must contain exactly"),
            "no notices": (self.usr_hook_archive(notices=False), "must contain exactly"),
            "cannot run": (self.usr_hook_archive(status=3), "does not run"),
        }
        for label, (archive, reason) in cases.items():
            with self.subTest(label), tempfile.TemporaryDirectory(dir=self.root) as home:
                self.home = Path(home)
                inst, _ = self.usr_hook_install({tag: archive}, tag)
                if label == "checksum":
                    inst.routes[usr_hook_release.release_url(tag, f"usr-hook-{triple}.tar.xz")] = archive[:-1] + b"?"
                with self.assertRaisesRegex(SkipInstall, reason):
                    inst.install("usr-hook")
                self.assertFalse(os.path.lexists(self.dest_path("usr-hook")))
                self.assertFalse((self.home / ".local/state/dl/usr-hook").exists())
                self.assertEqual(list((inst.buildlib_cache / "usr-hook").iterdir()), [])

    def test_usr_hook_that_cannot_run_is_reported_not_current(self):
        archive = self.usr_hook_archive()
        tag = self.usr_hook_tag("a")
        inst, _ = self.usr_hook_install({tag: archive}, tag)
        inst.install("usr-hook")
        program = inst.buildlib_cache / "usr-hook" / hashlib.sha256(archive).hexdigest() / "usr-hook"
        program.write_text("#!/nonexistent/interpreter\n")
        observed = self.fresh_installer(inst).observe_usr_hook()
        self.assertEqual(observed.state, "missing")
        self.assertIn("installed usr-hook cannot run", observed.detail)
        program.write_text("#!/bin/sh\nprintf 'something else\\n'\n")
        self.assertIn("printed", self.fresh_installer(inst).observe_usr_hook().detail)
        repaired = self.fresh_installer(inst)
        repaired.install("usr-hook")
        self.assertEqual(repaired.observe_usr_hook().state, "current")
        self.assertEqual(subprocess_run([str(self.dest_path("usr-hook")), "--version"]), "usr-hook 0.1.0")

    def test_usr_hook_removed_pin_retires_the_install(self):
        archive = self.usr_hook_archive()
        tag = self.usr_hook_tag("a")
        inst, _ = self.usr_hook_install({tag: archive}, tag)
        inst.install("usr-hook")
        Path(inst.env["USR_HOOK_PIN"]).unlink()
        self.assertEqual(self.fresh_installer(inst).observe_usr_hook().state, "usable")
        retired = self.fresh_installer(inst)
        retired.install("usr-hook")
        self.assertFalse(os.path.lexists(self.dest_path("usr-hook")))
        self.assertFalse((self.home / ".local/state/dl/usr-hook").exists())
        self.assertFalse((retired.buildlib_cache / "usr-hook").exists())
        self.assertTrue(retired.changed)
        self.assertIn(self.dest_path("usr-hook"), retired.removed)
        self.assertEqual(retired.observe_usr_hook().state, "current")

    def test_usr_hook_removed_pin_retires_a_payload_installed_without_notices(self):
        archive = self.usr_hook_archive()
        tag = self.usr_hook_tag("a")
        inst, _ = self.usr_hook_install({tag: archive}, tag)
        inst.install("usr-hook")
        payload = inst.buildlib_cache / "usr-hook" / hashlib.sha256(archive).hexdigest()
        (payload / usr_hook_release.NOTICES).unlink()
        Path(inst.env["USR_HOOK_PIN"]).unlink()
        retired = self.fresh_installer(inst)
        retired.install("usr-hook")
        self.assertFalse(os.path.lexists(self.dest_path("usr-hook")))
        self.assertFalse(payload.exists())

    def test_usr_hook_removed_pin_retires_a_record_whose_launcher_was_deleted(self):
        archive = self.usr_hook_archive()
        tag = self.usr_hook_tag("a")
        inst, _ = self.usr_hook_install({tag: archive}, tag)
        inst.install("usr-hook")
        self.dest_path("usr-hook").unlink()
        Path(inst.env["USR_HOOK_PIN"]).unlink()
        retired = self.fresh_installer(inst)
        retired.install("usr-hook")
        self.assertTrue(retired.changed)
        self.assertFalse((self.home / ".local/state/dl/usr-hook").exists())
        self.assertFalse((retired.buildlib_cache / "usr-hook").exists())
        self.assertEqual(self.fresh_installer(inst).observe_usr_hook().state, "current")

    def test_usr_hook_rollback_keeps_other_cache_entries(self):
        tag = self.usr_hook_tag("a")
        inst, _ = self.usr_hook_install({tag: self.usr_hook_archive()}, tag)
        inst.install("usr-hook")
        notes = inst.buildlib_cache / "usr-hook" / "keep.txt"
        notes.write_text("unrelated")
        Path(inst.env["USR_HOOK_PIN"]).unlink()

        retired = self.fresh_installer(inst)
        retired.install("usr-hook")
        self.assertFalse(os.path.lexists(self.dest_path("usr-hook")))
        self.assertEqual(notes.read_text(), "unrelated")

    def test_usr_hook_never_replaces_an_unmanaged_launcher(self):
        archive = self.usr_hook_archive()
        tag = self.usr_hook_tag("a")
        inst, _ = self.usr_hook_install({tag: archive}, tag)
        self.dest_path("usr-hook").write_text("#!/bin/sh\nprintf 'usr-hook mine\\n'\n")
        self.dest_path("usr-hook").chmod(0o755)
        with self.assertRaisesRegex(SkipInstall, "not a sync-managed symlink"):
            inst.install("usr-hook")
        self.assertIn("mine", self.dest_path("usr-hook").read_text())

    def test_usr_hook_preserves_an_unmanaged_symlink(self):
        tag = self.usr_hook_tag("a")
        inst, _ = self.usr_hook_install({tag: self.usr_hook_archive()}, tag)
        launcher = self.dest_path("usr-hook")
        target = self.home / "my-usr-hook"
        target.write_text("#!/bin/sh\nprintf 'usr-hook mine\\n'\n")
        target.chmod(0o755)
        launcher.symlink_to(target)

        with self.assertRaisesRegex(SkipInstall, "not a sync-managed symlink"):
            inst.install("usr-hook")
        self.assertEqual(launcher.readlink(), target)
        with patch.object(inst, "usr_hook_problem") as probe:
            self.assertIn("not a sync-managed symlink", inst.observe_usr_hook().detail)
        probe.assert_not_called()

    def test_usr_hook_recovers_if_activation_was_interrupted_before_state_write(self):
        archive = self.usr_hook_archive()
        tag = self.usr_hook_tag("a")
        inst, _ = self.usr_hook_install({tag: archive}, tag)
        inst.install("usr-hook")
        (inst.state / "usr-hook").unlink()
        retry = self.fresh_installer(inst)
        retry.install("usr-hook")
        self.assertEqual(retry.observe_usr_hook().state, "current")

    def test_usr_hook_default_tools_follow_the_buildlib_targets(self):
        for os_name, arch in (("darwin", "aarch64"), ("linux", "x86_64"), ("linux", "aarch64")):
            self.assertIn("usr-hook", default_tools(os_name, arch, ""))
        self.assertNotIn("usr-hook", default_tools("darwin", "x86_64", ""))
        server = self.root / "server.txt"
        server.write_text((Path(installer.__file__).parents[2] / "host/alpine/tools-server.txt").read_text())
        self.assertIn("usr-hook", default_tools("linux", "x86_64", "server", server))

    def test_cli_list_and_single_tool_claims(self):
        import subprocess
        env = dict(os.environ, HOME=str(self.home), PATH=f"{self.bin}:/usr/bin:/bin", SYNC_HOST_ROOT=str(self.root / "host"))
        result = subprocess.run([sys.executable, "-P", "-s", str(Path(__file__).parent / "installer.py"), "--list"],
                                env=env, text=True, capture_output=True)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("fd", result.stdout.splitlines())
        self.assertIn("pnpm", result.stdout.splitlines())


if __name__ == "__main__":
    unittest.main()



if __name__ == "__main__":
    unittest.main()


class AppRollbackTests(unittest.TestCase):
    """The macOS app and LaunchAgent rollback paths that stubbed commands cannot reach."""

    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.home = self.root / "home"
        self.apps = self.root / "apps"
        self.agent = self.home / "Library/LaunchAgents/com.mactop.plist"
        bin_dir = self.root / "bin"
        bin_dir.mkdir()
        self.log = self.root / "commands"
        for name, body in (("codesign", ""), ("xattr", ""), ("launchctl", "[ \"$1\" != bootstrap ] || exit \"${BOOTSTRAP_STATUS:-0}\"\n")):
            script = bin_dir / name
            script.write_text(f"#!/bin/sh\nprintf '{name} %s\\n' \"$*\" >> '{self.log}'\n{body}")
            script.chmod(0o755)
        (self.home / ".local/bin").mkdir(parents=True)
        (self.home / ".local/bin/mactop").write_text("#!/bin/sh\n")
        self.apps.mkdir()
        self.env = {"HOME": str(self.home), "PATH": f"{bin_dir}:/usr/bin:/bin", "TMPDIR": str(self.root),
                    "SYNC_APPLICATIONS_DIR": str(self.apps), "DL_OWNED_FILE": str(self.root / "dl-owned")}
        self.inst = Installer(self.home, os_name="darwin", arch="aarch64", env=self.env)
        self.app = self.apps / "mactop.app"

    def installed_before(self, plist: bool):
        """A sync-recorded app, and optionally plist, from an earlier install."""
        (self.app / "Contents").mkdir(parents=True)
        (self.app / "Contents/old").write_text("old app")
        records = f"D\t{self.app}\n"
        if plist:
            self.agent.parent.mkdir(parents=True)
            self.agent.write_text("old plist")
            records += f"F\t{self.agent}\n"
        (self.root / "dl-owned").write_text(records)

    def hidden(self):
        return sorted(entry.name for folder in (self.apps, self.agent.parent) if folder.is_dir()
                      for entry in folder.iterdir() if entry.name.startswith("."))

    def commands(self):
        return self.log.read_text().splitlines() if self.log.exists() else []

    def failing_replace(self, fail, after=None):
        real = os.replace

        def replace(source, destination, *args, **kwargs):
            if fail(Path(source), Path(destination)):
                if after is not None:
                    after()
                raise PermissionError(1, "Operation not permitted")
            return real(source, destination, *args, **kwargs)
        return patch.object(os, "replace", replace)

    def test_a_failed_directory_fsync_after_the_rename_restores_the_previous_plist(self):
        self.installed_before(plist=True)
        real = os.fsync

        def fsync(fd):
            if stat.S_ISDIR(os.fstat(fd).st_mode):
                raise OSError(5, "Input/output error")
            return real(fd)

        with patch.object(os, "fsync", fsync), self.assertRaises(OSError):
            self.inst.install_mactop_app()
        self.assertEqual(self.agent.read_text(), "old plist")
        self.assertEqual((self.app / "Contents/old").read_text(), "old app")
        self.assertEqual(self.hidden(), [])
        self.assertEqual([line for line in self.commands() if line.startswith("launchctl")], [])

    def test_a_new_bundle_that_cannot_be_removed_is_reported_with_the_parked_one(self):
        self.installed_before(plist=False)
        self.inst.env["BOOTSTRAP_STATUS"] = "5"
        real = shutil.rmtree

        def rmtree(path, *args, **kwargs):
            if Path(path) == self.app:
                raise PermissionError(1, "Operation not permitted")
            return real(path, *args, **kwargs)

        with patch.object(shutil, "rmtree", rmtree), self.assertRaises(installer.InstallError) as caught:
            self.inst.install_mactop_app()
        parked = [entry for entry in self.apps.iterdir() if entry.name.startswith(".mactop-previous.")]
        self.assertEqual(len(parked), 1)
        self.assertEqual(str(caught.exception).split("; rollback failed: ")[1],
                         f"cannot remove {self.app}: Operation not permitted (os error 1); previous bundle is at {parked[0]}")
        self.assertTrue(str(caught.exception).startswith("command failed (5): launchctl bootstrap "))
        self.assertEqual((parked[0] / "Contents/old").read_text(), "old app")

    def test_a_failed_swap_restores_the_previous_bundle(self):
        self.installed_before(plist=True)
        with self.failing_replace(lambda source, _: source.name.startswith(".mactop.") and "previous" not in source.name), \
                self.assertRaises(PermissionError):
            self.inst.install_mactop_app()
        self.assertEqual((self.app / "Contents/old").read_text(), "old app")
        self.assertEqual(self.hidden(), [])
        self.assertEqual(self.agent.read_text(), "old plist")

    def test_a_swap_and_restore_that_both_fail_name_the_parked_bundle(self):
        self.installed_before(plist=False)
        stderr = io.StringIO()
        with self.failing_replace(lambda source, _: source.parent == self.apps and source != self.app), \
                patch.object(sys, "stderr", stderr), self.assertRaises(PermissionError):
            self.inst.install_mactop_app()
        parked = [entry for entry in self.apps.iterdir() if entry.name.startswith(".mactop-previous.")]
        self.assertEqual(len(parked), 1)
        self.assertIn(f"cannot restore {self.app} from {parked[0]}: Operation not permitted (os error 1)", stderr.getvalue())
        self.assertEqual((parked[0] / "Contents/old").read_text(), "old app")

    def test_a_restore_never_replaces_what_appeared_at_the_destination(self):
        self.installed_before(plist=False)
        stderr = io.StringIO()

        def occupy():
            (self.app / "Contents").mkdir(parents=True)
            (self.app / "Contents/mine").write_text("mine")

        with self.failing_replace(lambda source, destination: destination == self.app and source.name.startswith(".mactop.")
                                  and "previous" not in source.name, after=occupy), \
                patch.object(sys, "stderr", stderr), self.assertRaises(PermissionError):
            self.inst.install_mactop_app()
        parked = [entry for entry in self.apps.iterdir() if entry.name.startswith(".mactop-previous.")]
        self.assertIn(f"cannot restore {self.app} from {parked[0]}: File exists (os error 17)", stderr.getvalue())
        self.assertEqual((self.app / "Contents/mine").read_text(), "mine")
        self.assertEqual((parked[0] / "Contents/old").read_text(), "old app")

    def test_a_failed_move_aside_reports_the_move_not_a_missing_bundle(self):
        self.installed_before(plist=False)
        stderr = io.StringIO()
        with self.failing_replace(lambda source, _: source == self.app), patch.object(sys, "stderr", stderr), \
                self.assertRaises(PermissionError):
            self.inst.install_mactop_app()
        self.assertEqual((self.app / "Contents/old").read_text(), "old app")
        self.assertEqual(self.hidden(), [])
        self.assertNotIn("rollback failed", stderr.getvalue())


class FxSettingsTests(unittest.TestCase):
    """fx refuses settings reached through a symlink, so sync writes ~/.fx/settings.json as a regular file."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.home = Path(self.tmp.name)
        self.inst = Installer(self.home, os_name="darwin", arch="aarch64", env={"HOME": str(self.home)})
        self.path = self.home / ".fx/settings.json"
        self.desired = json.loads(installer.FX_SETTINGS.read_text())

    def test_a_linked_settings_file_becomes_a_private_regular_file(self):
        (self.home / ".fx").mkdir()
        target = self.home / "dotfiles-settings.json"
        target.write_text('{"provider": "stale"}')
        self.path.symlink_to(target)
        self.inst.apply_fx_settings()
        self.assertFalse(self.path.is_symlink())
        self.assertEqual(json.loads(self.path.read_text()), self.desired)
        self.assertEqual(self.path.stat().st_mode & 0o777, 0o600)
        self.assertEqual(target.read_text(), '{"provider": "stale"}')

    def test_keys_fx_saved_itself_are_kept_and_tracked_keys_win(self):
        (self.home / ".fx").mkdir()
        self.path.write_text(json.dumps({"theme": "dark", "provider": "codex",
                                         "models": {"codex": "gpt-x"}}))
        self.inst.apply_fx_settings()
        merged = json.loads(self.path.read_text())
        self.assertEqual(merged["theme"], "dark")
        self.assertEqual(merged["provider"], self.desired["provider"])
        self.assertEqual(merged["models"], {"codex": "gpt-x", **self.desired["models"]})

    def test_a_converged_file_is_not_rewritten(self):
        self.inst.apply_fx_settings()
        before = self.path.stat().st_mtime_ns
        self.inst.changed = False
        self.inst.apply_fx_settings()
        self.assertFalse(self.inst.changed)
        self.assertEqual(self.path.stat().st_mtime_ns, before)

    def test_invalid_json_is_left_alone(self):
        (self.home / ".fx").mkdir()
        self.path.write_text("{not json")
        self.inst.apply_fx_settings()
        self.assertEqual(self.path.read_text(), "{not json")


class DirectoryModeTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)

    def test_sets_the_permission_bits_and_keeps_a_set_group_id_bit(self):
        directory = self.root / "release"
        directory.mkdir()
        directory.chmod(0o2700)
        if not directory.stat().st_mode & stat.S_ISGID:
            self.skipTest("this filesystem does not let the owner set a set-group-ID bit here")
        installer.set_directory_mode(directory, 0o755)
        self.assertEqual(oct(stat.S_IMODE(directory.stat().st_mode)), oct(0o2755))

    def test_refuses_a_symlink_or_a_file_without_changing_either(self):
        target = self.root / "target"
        target.mkdir()
        target.chmod(0o755)
        link = self.root / "link"
        link.symlink_to(target)
        regular = self.root / "regular"
        regular.write_text("")
        regular.chmod(0o644)
        for path in (link, regular):
            with self.subTest(path=path.name), self.assertRaises(OSError):
                installer.set_directory_mode(path, 0o700)
        self.assertEqual(oct(stat.S_IMODE(target.stat().st_mode)), oct(0o755))
        self.assertEqual(oct(stat.S_IMODE(regular.stat().st_mode)), oct(0o644))
