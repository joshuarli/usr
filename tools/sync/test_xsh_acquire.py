"""Select the pinned XSH executor with `SYNC_EXECUTOR=xsh` and check how the launcher acquires and verifies its runtime and buildlib library.

Every case runs `sh sync` from a scratch checkout on a disposable home. The runtime is preseeded from `SYNC_LINKS_XSH`;
the library is a wheel built from the modules in `SYNC_LINKS_XSH_BUILDLIB`, served through the `SYNC_XSH_OFFLINE_URLS`
fixture map or preseeded with `SYNC_XSH_LIBRARY_ASSET`. A `curl` shim records any runtime download; nothing reaches
the network.
"""

from __future__ import annotations

import errno
import hashlib
import io
import json
import os
import shutil
import signal
import stat
import subprocess
import sys
import tempfile
import time
import unittest
import zipfile
from pathlib import Path

SOURCE = Path(__file__).resolve().parent
ROOT = SOURCE.parents[1]
sys.path.insert(0, str(SOURCE))
import xsh_prepared  # noqa: E402

xsh_prepared.pin()
XSH = os.environ.get("SYNC_LINKS_XSH", "")
XSH_BUILDLIB = os.environ.get("SYNC_LINKS_XSH_BUILDLIB", "")
WHEEL_URL = "https://pypi.invalid/wheels/laputa_buildlib-0-py3-none-any.whl"
OPT_IN = ("SYNC_XSH_LOCK", "SYNC_XSH_BUILDLIB", "SYNC_FD_XSH", "SYNC_FD_XSH_ENTRY")
TRIPLES = {("Darwin", "arm64"): "aarch64-apple-darwin", ("Linux", "x86_64"): "x86_64-unknown-linux-musl",
           ("Linux", "aarch64"): "aarch64-unknown-linux-musl"}


def sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def wheel(members: dict[str, bytes], links: tuple[str, ...] = ()) -> bytes:
    buffer = io.BytesIO()
    with zipfile.ZipFile(buffer, "w") as archive:
        for name, data in members.items():
            info = zipfile.ZipInfo(name)
            if name in links:
                info.create_system = 3
                info.external_attr = (stat.S_IFLNK | 0o777) << 16
            archive.writestr(info, data)
    return buffer.getvalue()


def library_lock(body: bytes, modules: dict[str, bytes], *, size: int | None = None, digest: str | None = None) -> str:
    rows = [f"wheel {WHEEL_URL} {len(body) if size is None else size} {digest or sha256(body)}"]
    rows += [f"module {name} {sha256(data)}" for name, data in sorted(modules.items())]
    return "".join(row + "\n" for row in rows)


@unittest.skipUnless(XSH and XSH_BUILDLIB, "set SYNC_LINKS_XSH and SYNC_LINKS_XSH_BUILDLIB to test XSH acquisition")
class PinnedXshAcquisitionTests(unittest.TestCase):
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
        cls.wheel = wheel({f"buildlib/xsh/{name}": data for name, data in cls.modules.items()}
                          | {"buildlib/__init__.py": b"", "buildlib/xsh/check_graph_test.xsh": b"unpinned"})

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
        self.checkout = checkout
        self.cache = self.root / "home/.cache/usr-xsh"
        self.library = self.cache / f"buildlib-{sha256(self.wheel)}"
        self.served = self.root / "served.whl"
        self.served.write_bytes(self.wheel)
        self.urls = self.root / "urls.json"
        self.serve({WHEEL_URL: {"path": str(self.served)}})
        bin_dir = self.root / "bin"
        bin_dir.mkdir()
        self.calls = self.root / "calls"
        for name in ("curl", "python", "python3", "python3.15"):
            self.script(bin_dir / name, f'#!/bin/sh\nprintf "%s\\n" "{name} $*" >> "{self.calls}"\nexit 97\n')
        self.script(checkout / "bootstrap/buildlib-run", f'#!/bin/sh\nprintf "%s\\n" "buildlib-run" >> "{self.calls}"\nexit 97\n')
        (self.root / "home").mkdir()
        self.env = {name: value for name, value in os.environ.items()
                    if not name.startswith("SYNC_") and name not in ("XSH_MODULE_PATH", "PYTHONPATH", "DL_PROFILE")}
        self.env.update(HOME=str(self.root / "home"), XDG_CACHE_HOME=str(self.root / "home/.cache"),
                        PATH=f"{bin_dir}{os.pathsep}{os.environ['PATH']}",
                        SYNC_EXECUTOR="xsh", SYNC_XSH_ASSET=XSH, SYNC_XSH_OFFLINE_URLS=str(self.urls))
        self.pin(self.runtime_row, library_lock(self.wheel, self.modules))

    def script(self, path: Path, text: str) -> None:
        path.write_text(text)
        path.chmod(0o755)

    def serve(self, urls: dict[str, dict[str, str]]) -> None:
        self.urls.write_text(json.dumps(urls))

    def pin(self, runtime: str, library: str) -> None:
        (self.checkout / "bootstrap/xsh-runtime.lock").write_text(runtime)
        (self.checkout / "bootstrap/xsh-library.lock").write_text(library)

    def sync(self, *args: str, status: int = 0, **env: str) -> subprocess.CompletedProcess[str]:
        result = subprocess.run(["sh", str(self.checkout / "sync"), *args], env={**self.env, **env},
                                text=True, capture_output=True, timeout=300)
        self.assertEqual(result.returncode, status, result.stdout + result.stderr)
        return result

    def stages(self) -> list[str]:
        return sorted(path.name for path in self.cache.glob(".*")) if self.cache.exists() else []

    def assert_library(self) -> None:
        self.assertEqual({path.name: path.read_bytes() for path in self.library.iterdir()}, self.modules)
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
            "linked file": lambda: (target.unlink(), target.symlink_to(copy / "check_graph.xsh")),
        }
        for name, corrupt in corruptions.items():
            with self.subTest(name):
                corrupt()
                result = self.sync("list", status=1)
                self.assertIn(f"corrupt cached library: remove {self.library} and retry", result.stderr)
                shutil.rmtree(self.library)
                shutil.copytree(copy, self.library)
        shutil.rmtree(self.library)
        self.library.symlink_to(copy)
        self.assertIn("cached library is a symlink", self.sync("list", status=1).stderr)
        self.library.unlink()
        self.cache.rename(self.root / "real-cache")
        self.cache.symlink_to(self.root / "real-cache")
        self.assertIn("runtime cache is a symlink", self.sync("list", status=1).stderr)

    def test_members_escaping_the_destination_are_refused(self):
        members = {f"buildlib/xsh/{name}": data for name, data in self.modules.items()}
        hostile = {
            "parent": wheel(members | {"buildlib/xsh/../../../../escape.xsh": b"escaped"}),
            "absolute": wheel(members | {f"/{self.root}/absolute.xsh": b"escaped"}),
            "symlink": wheel(members | {"buildlib/xsh/check_graph.xsh": b"../../../../escape.xsh"},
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
        body = wheel({f"buildlib/xsh/{name}": data for name, data in partial.items()})
        self.served.write_bytes(body)
        self.pin(self.runtime_row, library_lock(body, self.modules))
        self.assert_refused(self.sync("list", status=1), "modules differ from the lock")

    def interrupted(self, signum: int) -> subprocess.Popen[str]:
        fifo = self.root / "stalled.whl"
        os.mkfifo(fifo)
        self.serve({WHEEL_URL: {"path": str(fifo)}})
        launch = subprocess.Popen(["sh", str(self.checkout / "sync"), "list"], env=self.env, text=True,
                                  stdout=subprocess.PIPE, stderr=subprocess.PIPE, start_new_session=True)
        deadline = time.monotonic() + 120
        while True:
            try:
                writer = os.open(fifo, os.O_WRONLY | os.O_NONBLOCK)
                break
            except OSError as error:
                if error.errno != errno.ENXIO or time.monotonic() > deadline or launch.poll() is not None:
                    launch.kill()
                    self.fail(f"acquisition never opened the stalled wheel: {launch.communicate()}")
                time.sleep(0.05)
        os.write(writer, self.wheel[:1000])
        stages = self.stages()
        self.assertEqual(len(stages), 1)
        os.killpg(launch.pid, signum)
        os.close(writer)
        fifo.unlink()
        self.interruption = launch.communicate(timeout=120)[1]
        self.assertFalse(self.library.exists())
        self.serve({WHEEL_URL: {"path": str(self.served)}})
        return launch

    def test_interrupted_acquisition_publishes_nothing_and_retries_cleanly(self):
        for signum in (signal.SIGINT, signal.SIGQUIT, signal.SIGTERM):
            with self.subTest(signal.Signals(signum).name):
                launch = self.interrupted(signum)
                self.assertIn(launch.returncode, (-signum, 128 + signum))
                self.assertIn(f"interrupted by {signal.Signals(signum).name}; no library was published", self.interruption)
                self.assertEqual(self.stages(), [])
        self.interrupted(signal.SIGKILL)
        self.assertEqual(len(self.stages()), 1)
        self.sync("list")
        self.assertEqual({path.name: path.read_bytes() for path in self.library.iterdir()}, self.modules)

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
            with self.subTest(name):
                result = self.sync("list", status=2, **{name: "/opt/in"})
                self.assertIn("SYNC_EXECUTOR cannot be combined with", result.stderr)
        result = self.sync("list", status=2, SYNC_EXECUTOR="python", SYNC_FD_XSH="/opt/in")
        self.assertIn("SYNC_EXECUTOR cannot be combined with", result.stderr)
        self.assertIn("unknown SYNC_EXECUTOR fast", self.sync("list", status=2, SYNC_EXECUTOR="fast").stderr)
        self.assertFalse(self.cache.exists())
        self.assertFalse(self.calls.exists())
        self.sync("list", status=97, SYNC_EXECUTOR="python")
        self.assertEqual(self.calls.read_text(), "buildlib-run\n")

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


if __name__ == "__main__":
    unittest.main()
