"""Select the pinned XSH executor with `SYNC_EXECUTOR=xsh` and check how the launcher acquires and verifies its runtime and buildlib library.

Every case runs `sh sync` from a scratch checkout on a disposable home. The runtime is preseeded from `SYNC_LINKS_XSH`;
the library is a wheel built from the modules in `SYNC_LINKS_XSH_BUILDLIB`, served through the `SYNC_XSH_OFFLINE_URLS`
fixture map, preseeded with `SYNC_XSH_LIBRARY_ASSET`, or served over HTTPS by a loopback server whose test CA
`SSL_CERT_FILE` names. A `curl` shim records any runtime download; nothing reaches the network.
"""

from __future__ import annotations

import contextlib
import hashlib
import http.server
import io
import json
import os
import shutil
import signal
import ssl
import stat
import subprocess
import sys
import tempfile
import threading
import time
import unittest
import zipfile
from collections.abc import Callable
from pathlib import Path

SOURCE = Path(__file__).resolve().parent
ROOT = SOURCE.parents[1]
sys.path.insert(0, str(SOURCE))
import xsh_prepared  # noqa: E402

xsh_prepared.pin()
XSH = os.environ.get("SYNC_LINKS_XSH", "")
XSH_BUILDLIB = os.environ.get("SYNC_LINKS_XSH_BUILDLIB", "")
WHEEL_URL = "https://pypi.invalid/wheels/laputa_buildlib-0-py3-none-any.whl"
ARCHIVE_URL = "https://buildlib.invalid/releases/buildlib-xsh.zip"
OPT_IN = ("SYNC_XSH_LOCK", "SYNC_XSH_BUILDLIB", "SYNC_FD_XSH", "SYNC_FD_XSH_ENTRY")
TRIPLES = {("Darwin", "arm64"): "aarch64-apple-darwin", ("Linux", "x86_64"): "x86_64-unknown-linux-musl",
           ("Linux", "aarch64"): "aarch64-unknown-linux-musl"}
BUSYBOX_SH = os.path.realpath(shutil.which("sh") or "sh").endswith("busybox")
SIGNALS = (signal.SIGHUP, signal.SIGINT, signal.SIGQUIT, signal.SIGTERM)


def sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def zip_fixture(members: dict[str, bytes], links: tuple[str, ...] = (), mode: int = 0o644,
                compression: int = zipfile.ZIP_STORED) -> bytes:
    buffer = io.BytesIO()
    with zipfile.ZipFile(buffer, "w") as archive:
        for name, data in members.items():
            info = zipfile.ZipInfo(name)
            info.create_system = 3
            info.external_attr = ((stat.S_IFLNK | 0o777) if name in links else (stat.S_IFREG | mode)) << 16
            info.compress_type = compression
            archive.writestr(info, data)
    return buffer.getvalue()


def library_lock(body: bytes, modules: dict[str, bytes], *, size: int | None = None, digest: str | None = None,
                 url: str = WHEEL_URL, kind: str = "wheel") -> str:
    rows = [f"{kind} {url} {len(body) if size is None else size} {digest or sha256(body)}"]
    rows += [f"module {name} {sha256(data)}" for name, data in sorted(modules.items())]
    return "".join(row + "\n" for row in rows)


def mode(path: Path) -> int:
    return stat.S_IMODE(path.lstat().st_mode)


def died_by(signum: int) -> int:
    """The status a launcher re-raising `signum` reports: busybox sh cannot re-raise SIGQUIT and exits 128+N instead."""
    return 128 + signum if BUSYBOX_SH and signum == signal.SIGQUIT else -signum


class Loopback:
    """An HTTPS server on 127.0.0.1 whose certificate chains to a fresh test CA."""

    def __init__(self, directory: Path, routes: dict[str, Callable[[http.server.BaseHTTPRequestHandler], None]]):
        self.ca = directory / "ca.pem"
        (directory / "ca.cnf").write_text("[req]\ndistinguished_name = dn\nx509_extensions = ca\nprompt = no\n"
                                          "[dn]\nCN = usr test CA\n[ca]\nbasicConstraints = critical,CA:TRUE\n"
                                          "keyUsage = critical,keyCertSign,cRLSign\nsubjectKeyIdentifier = hash\n")
        (directory / "leaf.ext").write_text("subjectAltName=IP:127.0.0.1\nbasicConstraints=critical,CA:FALSE\n"
                                            "keyUsage=critical,digitalSignature\nextendedKeyUsage=serverAuth\n"
                                            "authorityKeyIdentifier=keyid\n")
        key = ["genpkey", "-algorithm", "EC", "-pkeyopt", "ec_paramgen_curve:P-256", "-pkeyopt", "ec_param_enc:named_curve"]
        for argv in ([*key, "-out", "ca.key"], [*key, "-out", "leaf.key"],
                     ["req", "-new", "-x509", "-sha256", "-config", "ca.cnf", "-key", "ca.key", "-out", "ca.pem", "-days", "2"],
                     ["req", "-new", "-sha256", "-key", "leaf.key", "-out", "leaf.csr", "-subj", "/CN=127.0.0.1"],
                     ["x509", "-req", "-sha256", "-in", "leaf.csr", "-CA", "ca.pem", "-CAkey", "ca.key", "-set_serial", "2",
                      "-days", "2", "-extfile", "leaf.ext", "-out", "leaf.pem"]):
            subprocess.run(["openssl", *argv], cwd=directory, check=True, capture_output=True, timeout=60)
        self.release = threading.Event()

        class Handler(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                routes[self.path](self)

            def log_message(self, format: str, *args: object) -> None:
                pass

        self.server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        self.server.daemon_threads = True
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        context.load_cert_chain(directory / "leaf.pem", directory / "leaf.key")
        self.server.socket = context.wrap_socket(self.server.socket, server_side=True)
        self.origin = f"https://127.0.0.1:{self.server.server_address[1]}"
        self.serving = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.serving.start()

    def close(self) -> None:
        self.release.set()
        self.server.shutdown()
        self.serving.join(timeout=30)
        self.server.server_close()


class LauncherCase(unittest.TestCase):
    """A scratch checkout, disposable home and shims for running `sh sync` with the pinned XSH executor."""

    @classmethod
    def setUpClass(cls):
        triple = TRIPLES.get((os.uname().sysname, os.uname().machine))
        if triple is None:
            raise unittest.SkipTest("no XSH target for this host")
        cls.triple = triple
        runtime = Path(XSH).read_bytes()
        cls.runtime_row = f"{cls.triple} https://xsh.invalid/xsh {len(runtime)} {sha256(runtime)} {'0' * 40}\n"
        cls.runtime_digest = sha256(runtime)
        cls.modules = {path.name: path.read_bytes() for path in sorted(Path(XSH_BUILDLIB).glob("*.xsh"))
                       if not path.name.endswith("_test.xsh")}
        cls.members = {f"buildlib/xsh/{name}": data for name, data in cls.modules.items()}
        cls.wheel = zip_fixture(cls.members | {"buildlib/__init__.py": b"", "buildlib/xsh/check_graph_test.xsh": b"unpinned"})

    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name).resolve()
        checkout = self.root / "usr"
        (checkout / "tools/sync").mkdir(parents=True)
        (checkout / "bootstrap").mkdir()
        for name in ("sync", "harnesses.json"):
            shutil.copy2(ROOT / name, checkout / name)
        for name in ("xsh-run", "xsh-library-run"):
            shutil.copy2(ROOT / "bootstrap" / name, checkout / "bootstrap" / name)
        for path in (*SOURCE.glob("*.xsh"), SOURCE / "tools.lock.json"):
            shutil.copy2(path, checkout / "tools/sync" / path.name)
        (checkout / "host/alpine").mkdir(parents=True)
        shutil.copy2(ROOT / "host/alpine/tools-server.txt", checkout / "host/alpine/tools-server.txt")
        self.host = self.root / "host-root"
        self.host.mkdir()
        self.checkout = checkout
        self.cache = self.root / "home/.cache/usr-xsh"
        self.served = self.root / "served.whl"
        self.served.write_bytes(self.wheel)
        self.urls = self.root / "urls.json"
        self.serve({WHEEL_URL: {"path": str(self.served)}})
        self.bin = self.root / "bin"
        self.bin.mkdir()
        self.calls = self.root / "calls"
        for name in ("curl", "python", "python3", "python3.15"):
            self.script(self.bin / name, f'#!/bin/sh\nprintf "%s\\n" "{name} $*" >> "{self.calls}"\nexit 97\n')
        self.script(checkout / "bootstrap/buildlib-run", f'#!/bin/sh\nprintf "%s\\n" "buildlib-run" >> "{self.calls}"\nexit 97\n')
        (self.root / "home").mkdir()
        self.env = {name: value for name, value in os.environ.items()
                    if not name.startswith("SYNC_") and name not in ("XSH_MODULE_PATH", "PYTHONPATH", "DL_PROFILE")}
        self.env.update(HOME=str(self.root / "home"), XDG_CACHE_HOME=str(self.root / "home/.cache"),
                        PATH=f"{self.bin}{os.pathsep}{os.environ['PATH']}",
                        SYNC_EXECUTOR="xsh", SYNC_XSH_ASSET=XSH, SYNC_XSH_OFFLINE_URLS=str(self.urls),
                        SYNC_HOST_ROOT=str(self.host))
        self.pin(self.runtime_row, library_lock(self.wheel, self.modules))

    def script(self, path: Path, text: str) -> None:
        path.write_text(text)
        path.chmod(0o755)

    def serve(self, urls: dict[str, dict[str, str]]) -> None:
        self.urls.write_text(json.dumps(urls))

    def pin(self, runtime: str, library: str) -> None:
        (self.checkout / "bootstrap/xsh-runtime.lock").write_text(runtime)
        (self.checkout / "bootstrap/xsh-library.lock").write_text(library)
        self.library_key = sha256(library.encode())

    @property
    def library(self) -> Path:
        return self.cache / f"buildlib-{self.library_key}"

    def use_cache(self, name: str) -> None:
        """Give one subtest its own runtime cache so nothing it asserts depends on an earlier subtest."""
        self.cache = self.root / "caches" / name
        self.env["SYNC_XSH_CACHE"] = str(self.cache)

    def launch(self, *args: str, **env: str) -> subprocess.CompletedProcess[str]:
        return subprocess.run(["sh", str(self.checkout / "sync"), *args], env={**self.env, **env}, text=True,
                              capture_output=True, timeout=300, umask=0o022)

    def sync(self, *args: str, status: int = 0, **env: str) -> subprocess.CompletedProcess[str]:
        result = self.launch(*args, **env)
        self.assertEqual(result.returncode, status, result.stdout + result.stderr)
        return result

    def stages(self) -> list[str]:
        return sorted(path.name for path in self.cache.glob(".*")) if self.cache.exists() else []

    def published(self) -> dict[str, bytes]:
        return {path.name: path.read_bytes() for path in self.library.iterdir()}

    def assert_library(self) -> None:
        self.assertEqual(self.published(), self.modules)
        self.assertEqual(self.stages(), [])

    def assert_refused(self, result: subprocess.CompletedProcess[str], reason: str) -> None:
        self.assertIn(reason, result.stderr)
        self.assertFalse(self.library.exists() or self.library.is_symlink())
        self.assertEqual(self.stages(), [])

    def reference_list(self) -> str:
        env = {name: value for name, value in self.env.items() if name not in ("SYNC_EXECUTOR", "SYNC_XSH_ASSET")}
        env.update(SYNC_FD_XSH=XSH, SYNC_FD_XSH_ENTRY=str(Path(XSH_BUILDLIB) / "install.xsh"))
        result = subprocess.run(["sh", str(self.checkout / "sync"), "list"], env=env, text=True, capture_output=True,
                                timeout=300)
        self.assertEqual(result.returncode, 0, result.stderr)
        return result.stdout


    def start(self, env: dict[str, str]) -> subprocess.Popen[str]:
        return subprocess.Popen(["sh", str(self.checkout / "sync"), "list"], env=env, text=True,
                                stdout=subprocess.PIPE, stderr=subprocess.PIPE, start_new_session=True,
                                preexec_fn=lambda: signal.signal(signal.SIGHUP, signal.SIG_DFL))

    def processes(self) -> dict[int, tuple[int, str]]:
        """Every process as pid -> (parent pid, argv text), so a reused pid is not mistaken for a survivor."""
        table = subprocess.run(["ps", "-A", "-o", "pid=", "-o", "ppid=", "-o", "args="], text=True, capture_output=True,
                               check=True).stdout
        rows = (line.split(None, 2) for line in table.splitlines() if line.strip())
        return {int(row[0]): (int(row[1]), row[2] if len(row) > 2 else "") for row in rows}

    def descendants(self, pid: int) -> list[tuple[int, str]]:
        table = self.processes()
        found: list[tuple[int, str]] = []
        pending = [pid]
        while pending:
            parent = pending.pop()
            for child, (ppid, args) in table.items():
                if ppid == parent:
                    found.append((child, args))
                    pending.append(child)
        return found

    def assert_gone(self, processes: list[tuple[int, str]]) -> None:
        deadline = time.monotonic() + 30
        survivors = processes
        while survivors and time.monotonic() < deadline:
            table = self.processes()
            survivors = [(pid, args) for pid, args in processes if table.get(pid, (0, ""))[1] == args]
            if survivors:
                time.sleep(0.05)
        self.assertEqual(survivors, [], "processes outlived the launcher by 30 s")

    def signal_launch(self, launch: subprocess.Popen[str], signum: int, group: bool) -> str:
        (os.killpg if group else os.kill)(launch.pid, signum)
        try:
            return launch.communicate(timeout=30)[1]
        except subprocess.TimeoutExpired:
            left = [(launch.pid, "launcher"), *self.descendants(launch.pid)]
            os.killpg(launch.pid, signal.SIGKILL)
            self.fail(f"the launcher outlived SIG{signal.Signals(signum).name}; still running {left}: {launch.communicate()}")

@unittest.skipUnless(XSH and XSH_BUILDLIB, "set SYNC_LINKS_XSH and SYNC_LINKS_XSH_BUILDLIB to test XSH acquisition")
class PinnedXshAcquisitionTests(LauncherCase):
    def test_cold_fetch_then_warm_offline_launch_match_the_existing_opt_in(self):
        cold = self.sync("list")
        self.assert_library()
        self.assertEqual(cold.stdout, self.reference_list())
        self.serve({})
        warm_env = {name: value for name, value in self.env.items() if name != "SYNC_XSH_ASSET"}
        warm = subprocess.run(["sh", str(self.checkout / "sync"), "list"], env=warm_env, text=True,
                              capture_output=True, timeout=300)
        self.assertEqual((warm.returncode, warm.stdout), (0, cold.stdout), warm.stderr)
        self.assertFalse(self.calls.exists())

    def test_standalone_archive_cold_then_warm_matches_the_executor(self):
        body = zip_fixture(self.modules)
        asset = self.root / "buildlib-xsh.zip"
        asset.write_bytes(body)
        self.serve({ARCHIVE_URL: {"path": str(asset)}})
        self.pin(self.runtime_row, library_lock(body, self.modules, url=ARCHIVE_URL, kind="archive"))
        cold = self.sync("list")
        self.assert_library()
        self.assertEqual(cold.stdout, self.reference_list())
        self.serve({})
        self.assertEqual(self.sync("list").stdout, cold.stdout)
        self.assertFalse(self.calls.exists())

    def test_standalone_archive_refuses_bad_bytes_and_bad_members(self):
        asset = self.root / "buildlib-xsh.zip"
        self.serve({ARCHIVE_URL: {"path": str(asset)}})
        good = zip_fixture(self.modules)
        corrupt = bytes([good[0] ^ 1]) + good[1:]
        traversal = zip_fixture(self.modules | {"../escape.xsh": b"escape"})
        extra = zip_fixture(self.modules | {"unlocked.xsh": b"extra"})
        linked = zip_fixture(self.modules | {"tool_cache.xsh": b"tool_install.xsh"}, links=("tool_cache.xsh",))
        expanded = zip_fixture(self.modules | {"tool_cache.xsh": b"A" * 200000}, compression=zipfile.ZIP_DEFLATED)
        different = zip_fixture(self.modules | {"tool_cache.xsh": b"different digest"})
        for body, pinned, reason in (
            (corrupt, good, "library size or SHA-256 mismatch"),
            (traversal, traversal, "buildlib XSH library acquisition failed"),
            (extra, extra, "standalone archive modules differ from the lock"),
            (linked, linked, "invalid standalone archive member"),
            (expanded, expanded, "invalid standalone archive member"),
            (different, different, "tool_cache.xsh SHA-256 differs from the lock"),
        ):
            with self.subTest(reason=reason):
                asset.write_bytes(body)
                self.pin(self.runtime_row, library_lock(pinned, self.modules, url=ARCHIVE_URL, kind="archive"))
                self.assert_refused(self.sync("list", status=1), reason)
                self.assertEqual(list(self.root.rglob("escape.xsh")), [])

    def test_the_install_mode_comes_from_the_host_root_not_the_real_host(self):
        desktop = self.sync("list").stdout
        (self.host / "etc/home").mkdir(parents=True)
        (self.host / "etc/home/install-mode").write_text("server\n")
        server = self.sync("list").stdout
        self.assertEqual(server, self.reference_list())
        self.assertNotEqual(server, desktop)

    def test_preseeded_library_needs_no_fetch(self):
        self.serve({})
        self.assert_refused(self.sync("list", status=1, SYNC_XSH_LIBRARY_ASSET="preseed.whl"),
                            "SYNC_XSH_LIBRARY_ASSET must be an absolute path")
        preseed = self.root / "preseed.whl"
        preseed.write_bytes(self.wheel)
        self.sync("list", SYNC_XSH_LIBRARY_ASSET=str(preseed))
        self.assert_library()

    def test_wrong_size_wrong_digest_and_truncated_wheels_are_refused(self):
        cases = {
            "size": (library_lock(self.wheel, self.modules, size=len(self.wheel) + 1), self.wheel),
            "digest": (library_lock(self.wheel, self.modules, digest="0" * 64), self.wheel),
            "truncated": (library_lock(self.wheel, self.modules), self.wheel[:-100]),
        }
        for name, (lock, served) in cases.items():
            with self.subTest(name):
                self.pin(self.runtime_row, lock)
                self.served.write_bytes(served)
                self.assert_refused(self.sync("list", status=1), "library size or SHA-256 mismatch")
        self.served.write_bytes(self.wheel + b"x")
        self.pin(self.runtime_row, library_lock(self.wheel, self.modules))
        self.assert_refused(self.sync("list", status=1), f"response body exceeds {len(self.wheel)} bytes")

    def test_a_module_digest_the_wheel_does_not_match_is_refused_before_publishing(self):
        lock = library_lock(self.wheel, self.modules).replace(sha256(self.modules["tool_cache.xsh"]), "0" * 64)
        self.pin(self.runtime_row, lock)
        self.assert_refused(self.sync("list", status=1), "tool_cache.xsh SHA-256 differs from the lock")

    def test_symlinked_and_corrupted_cache_entries_are_refused(self):
        self.sync("list")
        copy = self.root / "copy"
        shutil.copytree(self.library, copy)
        target = self.library / "check_graph.xsh"
        corruptions = {
            "modified": lambda: target.write_bytes(target.read_bytes()[:-1] + b"#"),
            "missing": target.unlink,
            "extra": lambda: (self.library / "extra.xsh").write_text(""),
            "hidden": lambda: (self.library / ".extra").write_text(""),
            "missing plus hidden": lambda: target.rename(self.library / ".check_graph.xsh"),
            "missing plus extra": lambda: target.rename(self.library / "other.xsh"),
            "linked file": lambda: (target.unlink(), target.symlink_to(copy / "check_graph.xsh")),
            "directory": lambda: (target.unlink(), target.mkdir()),
        }
        for name, corrupt in corruptions.items():
            with self.subTest(name):
                try:
                    corrupt()
                    result = self.sync("list", status=1)
                    self.assertIn(f"corrupt cached library: remove {self.library} and retry", result.stderr)
                finally:
                    shutil.rmtree(self.library)
                    shutil.copytree(copy, self.library)
        shutil.rmtree(self.library)
        self.library.symlink_to(copy)
        self.assertIn("cached library is a symlink", self.sync("list", status=1).stderr)
        self.library.unlink()
        self.cache.rename(self.root / "real-cache")
        self.cache.symlink_to(self.root / "real-cache")
        self.assertIn("runtime cache is a symlink", self.sync("list", status=1).stderr)

    def test_a_lock_change_selects_a_new_library_and_leaves_the_old_one(self):
        self.sync("list")
        old = self.library
        rows = library_lock(self.wheel, self.modules).splitlines()
        self.pin(self.runtime_row, "".join(row + "\n" for row in [rows[0], *reversed(rows[1:])]))
        self.assertNotEqual(self.library, old)
        self.sync("list")
        self.assert_library()
        self.assertEqual({path.name: path.read_bytes() for path in old.iterdir()}, self.modules)
        dropped = dict(self.modules)
        dropped.pop("readiness.xsh")
        self.pin(self.runtime_row, library_lock(self.wheel, dropped))
        result = self.launch("list")
        self.assertNotIn("corrupt cached library", result.stderr)
        self.assertEqual(self.published(), dropped)

    def test_members_escaping_the_destination_are_refused(self):
        hostile = {
            "parent": zip_fixture(self.members | {"buildlib/xsh/../../../../escape.xsh": b"escaped"}),
            "absolute": zip_fixture(self.members | {f"/{self.root}/absolute.xsh": b"escaped"}),
            "symlink": zip_fixture(self.members | {"buildlib/xsh/check_graph.xsh": b"../../../../escape.xsh"},
                                   links=("buildlib/xsh/check_graph.xsh",)),
        }
        for name, body in hostile.items():
            with self.subTest(name):
                self.served.write_bytes(body)
                self.pin(self.runtime_row, library_lock(body, self.modules))
                result = self.sync("list", status=1)
                self.assert_refused(result, "buildlib XSH library acquisition failed")
                self.assertEqual([path for path in self.root.rglob("*") if path.name in ("escape.xsh", "absolute.xsh")], [])

    def test_unlisted_or_missing_modules_are_never_published(self):
        partial = dict(self.modules)
        partial.pop("tool_cache.xsh")
        body = zip_fixture({f"buildlib/xsh/{name}": data for name, data in partial.items()})
        self.served.write_bytes(body)
        self.pin(self.runtime_row, library_lock(body, self.modules))
        self.assert_refused(self.sync("list", status=1), "modules differ from the lock")

    def test_malformed_library_locks_are_refused_alike_by_the_launcher_and_the_acquisition_entry(self):
        digest = sha256(self.wheel)
        module = sha256(self.modules["buildlib.xsh"])
        good = ["https://pypi.invalid/w.whl", str(len(self.wheel)), digest, "buildlib.xsh", module]
        cases = {
            "http URL": (["http://pypi.invalid/w.whl", *good[1:]], "library URL must use HTTPS"),
            "zero size": ([good[0], "0", *good[2:]], "invalid library size"),
            "padded size": ([good[0], "0" + good[1], *good[2:]], "invalid library size"),
            "uppercase digest": ([*good[:2], digest.upper(), *good[3:]], "invalid library SHA-256"),
            "CRLF wheel row": ([*good[:2], digest + "\r", *good[3:]], "invalid library SHA-256"),
            "parent module": ([*good[:3], "../x.xsh", module], "invalid library module name: ../x.xsh"),
            "hidden module": ([*good[:3], ".x.xsh", module], "invalid library module name: .x.xsh"),
            "foreign module": ([*good[:3], "x.py", module], "invalid library module name: x.py"),
            "shell module": ([*good[:3], "a$b.xsh", module], "invalid library module name: a$b.xsh"),
            "short module digest": ([*good[:4], module[:-1]], "invalid SHA-256 for library module buildlib.xsh"),
            "CRLF module row": ([*good[:4], module + "\r"], "invalid SHA-256 for library module buildlib.xsh"),
            "duplicate module": ([*good, "buildlib.xsh", module], "duplicate library module: buildlib.xsh"),
        }
        for name, (fields, reason) in cases.items():
            with self.subTest(name):
                modules = [f"module {fields[index]} {fields[index + 1]}\n" for index in range(3, len(fields), 2)]
                self.pin(self.runtime_row, f"wheel {fields[0]} {fields[1]} {fields[2]}\n" + "".join(modules))
                launched = self.sync("list", status=1)
                self.assertEqual(launched.stderr.splitlines()[-1], f"xsh-library-run: {reason}")
                self.assertFalse(self.cache.exists())
                direct = subprocess.run([XSH, str(self.checkout / "tools/sync/sync_library.xsh"), "--",
                                         str(self.root / "stage"), str(self.root / "dest"), "wheel", *fields],
                                        env=self.env, text=True, capture_output=True, timeout=120)
                self.assertEqual((direct.returncode, direct.stderr), (2, f"sync_library: {reason}\n"))
        valid = f"wheel {good[0]} {good[1]} {good[2]}\nmodule buildlib.xsh {module}\n"
        for name, lock, reason in (
            ("duplicate wheel", valid + f"wheel {good[0]} {good[1]} {good[2]}\n", "duplicate library wheel"),
            ("mixed formats", valid + f"archive {ARCHIVE_URL} {good[1]} {good[2]}\n", "duplicate library archive"),
            ("extra field", valid.replace(module, module + " extra"), "invalid library lock record"),
            ("unknown record", valid + "runtime x\n", "invalid library lock record: runtime"),
            ("no modules", valid.splitlines()[0] + "\n", "no library modules pinned in"),
        ):
            with self.subTest(name):
                self.pin(self.runtime_row, lock)
                self.assertIn(reason, self.sync("list", status=1).stderr)
                self.assertFalse(self.cache.exists())

    def test_published_modules_are_private_whatever_the_wheel_or_umask_says(self):
        body = zip_fixture(self.members, mode=0o666)
        self.served.write_bytes(body)
        self.pin(self.runtime_row, library_lock(body, self.modules))
        home = self.root / "home"
        home.chmod(0o2755)
        (home / "probe").mkdir()
        private = 0o700 | (mode(home / "probe") & stat.S_ISGID)
        self.sync("list")
        self.assert_library()
        self.assertEqual((mode(self.cache), mode(self.library)), (private, private))
        self.assertEqual({path.name: mode(path) for path in self.library.iterdir()}, dict.fromkeys(self.modules, 0o600))

    def test_caches_other_users_could_write_are_refused(self):
        home_cache = self.root / "home/.cache"
        home_cache.mkdir(parents=True)
        home_cache.chmod(0o2755)
        self.sync("list")
        self.sync("list")
        module = self.library / "check_graph.xsh"
        product = self.cache / self.runtime_digest
        cases = {
            "cache": (self.cache, 0o1777, "runtime cache must be owned by uid"),
            "library": (self.library, 0o777, "cached library must be owned by uid"),
            "module": (module, 0o666, "cached library module must be owned by uid"),
            "runtime": (product, 0o777, "cached runtime must be owned by uid"),
        }
        for name, (path, unsafe, reason) in cases.items():
            with self.subTest(name):
                safe = mode(path)
                path.chmod(unsafe)
                result = self.sync("list", status=1)
                self.assertIn(f"{reason} {os.getuid()} and not group- or world-writable: {path}\n", result.stderr)
                path.chmod(safe)
        self.script(self.bin / "id", '#!/bin/sh\necho 4242\n')
        self.assertIn(f"runtime cache must be owned by uid 4242 and not group- or world-writable: {self.cache}",
                      self.sync("list", status=1).stderr)
        shutil.rmtree(self.cache)
        shared = self.root / "shared"
        shared.mkdir(mode=0o700)
        shared.chmod(0o1777)
        result = self.sync("list", status=1, SYNC_XSH_CACHE=str(shared))
        self.assertIn(f"runtime cache must be owned by uid 4242 and not group- or world-writable: {shared}", result.stderr)
        self.assertEqual(list(shared.iterdir()), [])

    def test_an_interrupted_runtime_fetch_stops_curl_and_publishes_nothing(self):
        self.script(self.bin / "curl", '#!/bin/sh\necho "$$" >> "$CURL_PIDS"\nexec sleep 120\n')
        for phase in ("library cold", "library warm"):
            for group in (False, True):
                for signum in SIGNALS:
                    with self.subTest(phase, signal=signal.Signals(signum).name, group=group):
                        name = f"{phase.split()[1]}-{signal.Signals(signum).name}-{'group' if group else 'launcher'}"
                        self.use_cache(name)
                        product = self.cache / self.runtime_digest
                        if phase == "library warm":
                            self.sync("list")
                            product.unlink()
                            Path(f"{product}.stamp").unlink()
                        pids = self.root / f"{name}.pids"
                        env = {key: value for key, value in self.env.items() if key != "SYNC_XSH_ASSET"}
                        launch = self.start({**env, "CURL_PIDS": str(pids)})
                        deadline = time.monotonic() + 120
                        while not pids.exists() or not pids.read_text().endswith("\n"):
                            if time.monotonic() > deadline or launch.poll() is not None:
                                os.killpg(launch.pid, signal.SIGKILL)
                                self.fail(f"the runtime fetch never started: {launch.communicate()}")
                            time.sleep(0.05)
                        children = self.descendants(launch.pid)
                        stderr = self.signal_launch(launch, signum, group)
                        self.assertEqual(launch.returncode, died_by(signum), stderr)
                        self.assertIn(int(pids.read_text()), [pid for pid, _ in children])
                        self.assert_gone(children)
                        self.assertFalse(product.exists())
                        self.assertEqual([name for name in self.stages() if not name.startswith(".xsh-stamp")], [])
                        self.assertEqual(self.library.exists(), phase == "library warm")

    def test_concurrent_first_launches_share_one_published_library(self):
        launches = [subprocess.Popen(["sh", str(self.checkout / "sync"), "list"], env=self.env, text=True,
                                     stdout=subprocess.PIPE, stderr=subprocess.PIPE) for _ in range(2)]
        results = [(*launch.communicate(timeout=300), launch.returncode) for launch in launches]
        results = [(status, out, err) for out, err, status in results]
        self.assertEqual([status for status, _, _ in results], [0, 0], results)
        self.assertEqual(results[0][1], results[1][1])
        self.assert_library()

    def test_selector_rejects_opt_in_variables_and_unknown_values(self):
        for name in OPT_IN:
            for selector in ("xsh", "python"):
                with self.subTest(name, selector=selector):
                    result = self.sync("list", status=2, SYNC_EXECUTOR=selector, **{name: "/opt/in"})
                    self.assertIn("SYNC_EXECUTOR cannot be combined with", result.stderr)
        unset = self.sync("list", status=2, SYNC_EXECUTOR="", SYNC_FD_XSH="/opt/in")
        self.assertEqual(unset.stderr.splitlines()[-1], "sync: set both SYNC_FD_XSH and SYNC_FD_XSH_ENTRY to absolute paths")
        self.assertIn("unknown SYNC_EXECUTOR fast", self.sync("list", status=2, SYNC_EXECUTOR="fast").stderr)
        self.assertFalse(self.cache.exists())
        self.assertFalse(self.calls.exists())
        self.sync("list", status=97, SYNC_EXECUTOR="python")
        self.assertEqual(self.calls.read_text(), "buildlib-run\n")
        usage = subprocess.run(["sh", str(self.checkout / "bootstrap/xsh-library-run"), "only", "three", "args"],
                               env=self.env, text=True, capture_output=True, timeout=60)
        self.assertEqual(usage.returncode, 2, usage.stderr)

    def test_unpinned_or_unsupported_hosts_fail_closed(self):
        other = next(triple for triple in TRIPLES.values() if triple != self.triple)
        self.pin(self.runtime_row.replace(self.triple, other, 1), library_lock(self.wheel, self.modules))
        result = self.sync("list", status=1)
        self.assertIn(f"no runtime pinned for {self.triple} in {self.checkout}/bootstrap/xsh-runtime.lock", result.stderr)
        self.assert_refused(result, "buildlib XSH library acquisition failed")
        self.pin(self.runtime_row, "")
        self.assertIn("no buildlib XSH library pinned in", self.sync("list", status=1).stderr)
        uname = self.root / "bin/uname"
        self.script(uname, '#!/bin/sh\ncase "$1" in -m) echo riscv64 ;; *) echo Linux ;; esac\n')
        self.assertIn("unsupported XSH host: Linux riscv64", self.sync("list", status=2).stderr)

    def test_selected_path_executes_no_python(self):
        command = ["sh", str(self.checkout / "sync"), "list"]
        strace = shutil.which("strace") if sys.platform.startswith("linux") else None
        executed: list[str] = []
        for phase in ("cold", "warm"):
            trace = self.root / f"{phase}.trace"
            argv = [strace, "-f", "-qq", "-e", "trace=execve", "-o", str(trace), *command] if strace else command
            result = subprocess.run(argv, env=self.env, text=True, capture_output=True, timeout=300)
            self.assertEqual(result.returncode, 0, result.stderr)
            if strace:
                executed += [line.split('"')[1] for line in trace.read_text().splitlines() if "execve(" in line and '"' in line]
        self.assertFalse(self.calls.exists())
        self.assertEqual([path for path in executed if Path(path).name.startswith("python")], [])
        if strace:
            self.assertIn(str(self.cache / self.runtime_digest), executed)


@unittest.skipUnless(XSH and XSH_BUILDLIB, "set SYNC_LINKS_XSH and SYNC_LINKS_XSH_BUILDLIB to test XSH acquisition")
@unittest.skipUnless(shutil.which("openssl"), "openssl creates the loopback server's test CA")
class HttpsLibraryFetchTests(LauncherCase):
    """Fetch the library over HTTPS through XSH's `net.download`, with no fixture map."""

    def setUp(self):
        super().setUp()
        directory = self.root / "tls"
        directory.mkdir()

        def body(data: bytes) -> Callable[[http.server.BaseHTTPRequestHandler], None]:
            def answer(handler: http.server.BaseHTTPRequestHandler) -> None:
                handler.send_response(200)
                handler.send_header("Content-Length", str(len(data)))
                handler.end_headers()
                handler.wfile.write(data)
            return answer

        def redirect(location: str) -> Callable[[http.server.BaseHTTPRequestHandler], None]:
            def answer(handler: http.server.BaseHTTPRequestHandler) -> None:
                handler.send_response(302)
                handler.send_header("Location", location)
                handler.send_header("Content-Length", "0")
                handler.end_headers()
            return answer

        def missing(handler: http.server.BaseHTTPRequestHandler) -> None:
            handler.send_response(404)
            handler.send_header("Content-Length", "0")
            handler.end_headers()

        def stalled(data: bytes) -> Callable[[http.server.BaseHTTPRequestHandler], None]:
            def answer(handler: http.server.BaseHTTPRequestHandler) -> None:
                self.stalls.set()
                handler.send_response(200)
                handler.send_header("Content-Length", str(len(data)))
                handler.end_headers()
                handler.wfile.write(data[:1000])
                handler.wfile.flush()
                self.server.release.wait(300)
            return answer

        self.stalls = threading.Event()
        self.archive = zip_fixture(self.modules)
        routes = {"/wheel": body(self.wheel), "/relative": redirect("/wheel"), "/missing": missing,
                  "/stalled": stalled(self.wheel), "/oversized": body(self.wheel + b"x"),
                  "/archive": body(self.archive), "/archive-stalled": stalled(self.archive)}
        self.server = Loopback(directory, routes)
        self.addCleanup(self.server.close)
        routes["/absolute"] = redirect(f"{self.server.origin}/relative")
        routes["/downgrade"] = redirect(f"http://127.0.0.1:{self.server.server.server_address[1]}/plain")
        self.env.pop("SYNC_XSH_OFFLINE_URLS")
        self.env["SSL_CERT_FILE"] = str(self.server.ca)

    def pin_path(self, path: str) -> None:
        self.pin(self.runtime_row, library_lock(self.wheel, self.modules, url=f"{self.server.origin}{path}"))

    def pin_archive(self, path: str) -> None:
        self.pin(self.runtime_row, library_lock(self.archive, self.modules, url=f"{self.server.origin}{path}", kind="archive"))

    def test_standalone_archive_fetches_over_https(self):
        self.pin_archive("/archive")
        self.sync("list")
        self.assert_library()

    def test_absolute_and_relative_https_redirects_are_followed(self):
        self.pin_path("/absolute")
        self.sync("list")
        self.assert_library()

    def test_https_fetch_refuses_bad_statuses_bodies_and_redirects(self):
        cases = {
            "/missing": "HTTP status 404",
            "/oversized": f"exceeds {len(self.wheel)} bytes",
            "/downgrade": "to a non-HTTPS location: http://127.0.0.1:",
        }
        for path, reason in cases.items():
            with self.subTest(path):
                self.pin_path(path)
                result = self.sync("list", status=1)
                self.assertIn(reason, result.stderr)
                self.assert_refused(result, "buildlib XSH library acquisition failed")

    def start_stalled(self) -> subprocess.Popen[str]:
        self.stalls.clear()
        launch = self.start(self.env)
        if not self.stalls.wait(120):
            with contextlib.suppress(ProcessLookupError, PermissionError):
                os.killpg(launch.pid, signal.SIGKILL)
            self.fail(f"acquisition never requested the stalled wheel: {launch.communicate()}")
        self.assertEqual(len(self.stages()), 1)
        return launch

    def test_an_interrupted_library_fetch_stops_the_fetch_and_publishes_nothing(self):
        self.pin_path("/stalled")
        for group in (False, True):
            for signum in SIGNALS:
                with self.subTest(signal.Signals(signum).name, group=group):
                    self.use_cache(f"{signal.Signals(signum).name}-{'group' if group else 'launcher'}")
                    launch = self.start_stalled()
                    children = self.descendants(launch.pid)
                    self.assertNotEqual(children, [])
                    stderr = self.signal_launch(launch, signum, group)
                    self.assertEqual(launch.returncode, died_by(signum), stderr)
                    self.assertIn(f"interrupted by {signal.Signals(signum).name}; no library was published", stderr)
                    self.assert_gone(children)
                    self.assertFalse(self.library.exists())
                    self.assertEqual(self.stages(), [])
        self.use_cache("killed")
        launch = self.start_stalled()
        children = self.descendants(launch.pid)
        os.killpg(launch.pid, signal.SIGKILL)
        launch.communicate(timeout=30)
        self.assert_gone(children)
        self.assertEqual(len(self.stages()), 1)
        self.pin_path("/wheel")
        self.sync("list")
        self.assertEqual(self.published(), self.modules)
        self.assertEqual(len(self.stages()), 1)

    def test_a_stalled_body_fails_within_the_idle_bound(self):
        self.pin_archive("/archive-stalled")
        started = time.monotonic()
        result = self.sync("list", status=1)
        self.assertLess(time.monotonic() - started, 90)
        self.assert_refused(result, "buildlib XSH library acquisition failed")



if __name__ == "__main__":
    unittest.main()
