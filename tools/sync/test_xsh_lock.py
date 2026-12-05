"""Fill the XSH executor's runtime and library locks from offline release fixtures and refuse assets that cannot be pinned."""

from __future__ import annotations

import base64
import hashlib
import io
import json
import os
import subprocess
import sys
import tempfile
import unittest
import urllib.request
import zipfile
from collections.abc import Callable
from pathlib import Path

SOURCE = Path(__file__).resolve().parent
sys.path.insert(0, str(SOURCE))
import xsh_lock  # noqa: E402

TAG = "release-" + "a" * 40
SUFFIXES = {"aarch64-apple-darwin": "aarch64-apple-darwin", "aarch64-unknown-linux-musl": "aarch64-linux-musl",
            "x86_64-unknown-linux-musl": "x86_64-linux-musl"}
WHEEL = "https://pypi.17166969.xyz/current/wheels/laputa_buildlib-9.0.0-py3-none-any.whl"


def record_digest(data: bytes) -> str:
    return "sha256=" + base64.urlsafe_b64encode(hashlib.sha256(data).digest()).rstrip(b"=").decode()


class XshLockTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.urls: dict[str, dict[str, str]] = {}

    def serve(self, url: str, data: bytes) -> None:
        path = self.root / f"asset{len(self.urls)}"
        path.write_bytes(data)
        self.urls[url] = {"path": str(path)}

    def run_lock(self, kind: str, release: str) -> tuple[subprocess.CompletedProcess[str], Path]:
        mapping = self.root / "urls.json"
        mapping.write_text(json.dumps(self.urls))
        lock = self.root / f"{kind}.lock"
        env = dict(os.environ, PYTHONPATH=str(SOURCE / "offline"), SYNC_XSH_OFFLINE_URLS=str(mapping))
        result = subprocess.run([sys.executable, str(SOURCE / "xsh_lock.py"), kind, release, "--lock", str(lock)],
                                env=env, text=True, capture_output=True, timeout=60)
        return result, lock

    def release(self, sidecar: Callable[[str, str], str] = lambda name, digest: f"{digest}  {name}\n") -> dict[str, bytes]:
        assets = {}
        for target, suffix in SUFFIXES.items():
            name = f"xsh-{TAG}-{suffix}"
            url = f"https://github.com/laputa-systems/xsh/releases/download/{TAG}/{name}"
            assets[target] = f"#!xsh {target}".encode()
            self.serve(url, assets[target])
            self.serve(url + ".sha256", sidecar(name, hashlib.sha256(assets[target]).hexdigest()).encode())
        return assets

    def wheel(self, modules: dict[str, bytes], record: dict[str, str] | None = None) -> bytes:
        members = {f"buildlib/xsh/{name}": data for name, data in modules.items()}
        members["buildlib/__init__.py"] = b""
        rows = record or {name: record_digest(data) for name, data in members.items()}
        buffer = io.BytesIO()
        with zipfile.ZipFile(buffer, "w") as archive:
            for name, data in members.items():
                archive.writestr(name, data)
            archive.writestr("laputa_buildlib-9.0.0.dist-info/RECORD",
                             "".join(f"{name},{digest},\n" for name, digest in rows.items()))
        return buffer.getvalue()

    def test_runtime_rows_pin_every_target_from_the_release_sidecars(self):
        assets = self.release()
        result, lock = self.run_lock("runtime", TAG)
        self.assertEqual(result.returncode, 0, result.stderr)
        expected = [f"{target} https://github.com/laputa-systems/xsh/releases/download/{TAG}/xsh-{TAG}-{SUFFIXES[target]} "
                    f"{len(data)} {hashlib.sha256(data).hexdigest()} {'a' * 40}" for target, data in sorted(assets.items())]
        self.assertEqual(lock.read_text().splitlines(), expected)

    def test_runtime_refuses_a_sidecar_that_names_another_asset_or_digest(self):
        for sidecar in (lambda name, digest: f"{digest}  dist/{name}\n", lambda name, digest: f"{'0' * 64}  {name}\n"):
            with self.subTest(sidecar=sidecar(f"xsh-{TAG}", "d")):
                self.urls.clear()
                self.release(sidecar)
                result, lock = self.run_lock("runtime", TAG)
                self.assertEqual(result.returncode, 1)
                self.assertIn("does not match its .sha256 sidecar", result.stderr)
                self.assertFalse(lock.exists())
        result, lock = self.run_lock("runtime", "release-latest")
        self.assertEqual((result.returncode, lock.exists()), (1, False))

    def test_library_rows_pin_the_wheel_and_its_untested_modules(self):
        modules = {"check_graph.xsh": b"graph", "tool_cache.xsh": b"cache", "tool_install.xsh": b"install",
                   "readiness_test.xsh": b"test"}
        body = self.wheel(modules)
        self.serve(WHEEL, body)
        result, lock = self.run_lock("library", "9.0.0")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(lock.read_text().splitlines(), [
            f"wheel {WHEEL} {len(body)} {hashlib.sha256(body).hexdigest()}",
            *(f"module {name} {hashlib.sha256(modules[name]).hexdigest()}"
              for name in ("check_graph.xsh", "tool_cache.xsh", "tool_install.xsh")),
        ])

    def test_library_refuses_a_wheel_without_sync_modules_or_with_a_wrong_record(self):
        self.serve(WHEEL, self.wheel({"check_graph.xsh": b"graph"}))
        result, lock = self.run_lock("library", "9.0.0")
        self.assertEqual(result.returncode, 1)
        self.assertIn("the wheel lacks modules sync imports: tool_cache.xsh tool_install.xsh", result.stderr)
        modules = {"check_graph.xsh": b"graph", "tool_cache.xsh": b"cache", "tool_install.xsh": b"install"}
        self.serve(WHEEL, self.wheel(modules, {"buildlib/xsh/check_graph.xsh": record_digest(b"other")}))
        result, lock = self.run_lock("library", "9.0.0")
        self.assertEqual(result.returncode, 1)
        self.assertIn("buildlib/xsh/check_graph.xsh does not match the wheel's RECORD", result.stderr)
        self.assertFalse(lock.exists())

    def test_a_redirect_to_plain_http_is_refused_and_the_old_lock_kept(self):
        modules = {"check_graph.xsh": b"graph", "tool_cache.xsh": b"cache", "tool_install.xsh": b"install"}
        self.serve("http://mirror.invalid/wheel.whl", self.wheel(modules))
        self.urls[WHEEL] = {"location": "http://mirror.invalid/wheel.whl"}
        lock = self.root / "library.lock"
        lock.write_text("previous\n")
        result, lock = self.run_lock("library", "9.0.0")
        self.assertEqual(result.returncode, 1)
        self.assertIn(f"{WHEEL} was answered from a non-HTTPS location: http://mirror.invalid/wheel.whl", result.stderr)
        self.assertEqual(lock.read_text(), "previous\n")
        self.assertEqual(sorted(path.name for path in self.root.iterdir() if path.name.startswith(".")), [])
        request = urllib.request.Request(WHEEL)
        with self.assertRaisesRegex(xsh_lock.LockError, "to a non-HTTPS location: http://mirror.invalid/w"):
            xsh_lock.HttpsRedirects().redirect_request(request, None, 302, "Found", {}, "http://mirror.invalid/w")
        followed = xsh_lock.HttpsRedirects().redirect_request(request, None, 302, "Found", {}, "https://mirror.invalid/w")
        assert followed is not None
        self.assertEqual(followed.full_url, "https://mirror.invalid/w")


if __name__ == "__main__":
    unittest.main()
