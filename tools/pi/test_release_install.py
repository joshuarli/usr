#!/usr/bin/env python3
"""Exercise staged release acquisition against a local HTTP server."""
import functools
import hashlib
import http.server
import io
import json
import shutil
import subprocess
from pathlib import Path
import sys
import tarfile
import tempfile
import threading
import unittest
from concurrent.futures import ThreadPoolExecutor
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "sync"))
import pi_offline
import pi_release


class ReleaseTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.assets = self.root / "assets"
        self.assets.mkdir()
        self.requests = []
        requests = self.requests

        class Handler(http.server.SimpleHTTPRequestHandler):
            def log_message(self, format, *args):
                pass

            def do_GET(self):
                requests.append(self.path)
                super().do_GET()

        self.server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), functools.partial(Handler, directory=str(self.assets)))
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.thread.start()
        self.addCleanup(self.stop_server)
        self.prefix = self.root / "home/runtime"
        self.cache = self.root / "cache"
        self.pin = self.publish()

    def stop_server(self):
        self.server.shutdown()
        self.server.server_close()
        self.thread.join()

    def publish(self, extra=None, version="one", profile="full") -> pi_release.Pin:
        name = f"pi-{profile}-1.5.0-aarch64-apple-darwin.tar.xz"
        with tarfile.open(self.assets / name, "w:xz") as archive:
            files = {f"node_modules/{name}/package.json": json.dumps({"version": value}).encode()
                     for name, value in pi_offline.PACKAGES.items()}
            files["node_modules/@earendil-works/pi-coding-agent/dist/bundle/cli.js"] = version.encode()
            if extra:
                files.update(extra)
            for path, content in files.items():
                member = tarfile.TarInfo(path)
                if isinstance(content, tuple):
                    member.type = tarfile.SYMTYPE
                    member.linkname = content[0]
                    archive.addfile(member)
                else:
                    member.size = len(content)
                    archive.addfile(member, io.BytesIO(content))
        data = (self.assets / name).read_bytes()
        entry: pi_release.Artifact = {"archive": name, "sha256": hashlib.sha256(data).hexdigest(), "bytes": len(data)}
        provenance = {"schema": 1, "builder_revision": "a" * 40,
                      "version": "1.5.0",
                      "targets": {"aarch64-apple-darwin": {"target": "aarch64-apple-darwin", "profile": profile, **entry}}}
        raw = json.dumps(provenance).encode()
        (self.assets / "provenance.json").write_bytes(raw)
        (self.assets / "SHA256SUMS").write_text(f"{entry['sha256']}  {name}\n")
        return {"schema": 1, "release_url": f"http://127.0.0.1:{self.server.server_port}",
                "builder_revision": "a" * 40, "profile": profile, "version": "1.5.0",
                "provenance_sha256": hashlib.sha256(raw).hexdigest(), "targets": {"darwin-arm64": entry}}

    def install(self, pin=None):
        return pi_release.install(self.prefix, pin or self.pin, "darwin-arm64", self.cache)

    def test_headless_install_requires_compiled_entries_and_selects_js_launcher(self):
        pin = self.publish(profile="headless-usr")
        with self.assertRaisesRegex(pi_offline.OfflinePiError, "missing required"):
            self.install(pin)
        entries = {"node_modules/pi-subagents/index.js": b"export default () => {}",
                   "node_modules/pi-muse-subscription/src/index.js": b"export default () => {}",
                   "node_modules/pi-devin-local/extensions/index.js": b"export default () => {}"}
        pin = self.publish(entries, profile="headless-usr")
        generation = self.install(pin)
        launcher = (generation / "bin/pi").read_text()
        self.assertIn("pi-subagents/index.js", launcher)
        self.assertNotIn("agent-intercom-pi", launcher)
        self.assertNotIn("index.ts", launcher)
        self.assertEqual(pi_release.current(self.prefix, pin, "darwin-arm64"), generation)
        self.assertEqual(self.install(pin), generation)
        project = self.root / "bridge"
        # This fixture installs a darwin-arm64 archive on every CI host; make
        # the platform selector follow the fixture rather than the Linux runner.
        with patch.object(pi_offline, "platform_key", return_value="darwin-arm64"), \
             patch.object(pi_release, "load_pin", side_effect=AssertionError("default pin must not select the bridge")):
            self.assertTrue(pi_release.link_bridge(project, self.prefix, self.root / "legacy"))
            self.assertTrue(pi_release.bridge_current(project, self.prefix))
            self.assertFalse(pi_release.bridge_current(project, self.prefix, self.pin))
        receipt = generation / pi_release.RECEIPT
        data = json.loads(receipt.read_text())
        for invalid in ({**pin, "profile": "unknown"}, {"profile": "headless-usr"},
                        {**pin, "targets": {"darwin-arm64": {"archive": "x", "sha256": "x", "bytes": "1"}}}):
            data["pin"] = invalid
            receipt.write_text(json.dumps(data))
            self.assertFalse(pi_release.bridge_current(project, self.prefix))
            with self.assertRaisesRegex(pi_offline.OfflinePiError, "not installed"):
                pi_release.link_bridge(project, self.prefix, self.root / "legacy")

    def test_install_refuses_archives_outside_the_release_layout(self):
        cases = {
            "unsafe Pi release archive member: etc/evil": {"etc/evil": b"x"},
            "unsafe or chained Pi archive link: node_modules/l2": {
                "node_modules/a": b"x", "node_modules/l1": ("a",), "node_modules/l2": ("l1",)},
            "unsafe or chained Pi archive link: node_modules/gone": {"node_modules/gone": ("missing",)},
            "Pi archive traverses a link: node_modules/d/f": {
                "node_modules/t": b"x", "node_modules/d": ("t",), "node_modules/d/f": b"y"},
            "unsafe Pi release archive: archive link escapes the root": {"node_modules/up": ("../../outside",)},
        }
        for message, extra in cases.items():
            with self.subTest(message):
                with self.assertRaisesRegex(pi_offline.OfflinePiError, message):
                    self.install(self.publish(extra))
                self.assertFalse(any((self.prefix / "releases").iterdir()))

    def test_install_noop_without_fetch_and_verified_cache_reuse(self):
        runtime = self.install()
        self.assertTrue((runtime / "bin/pi").is_file())
        count = len(self.requests)
        self.assertEqual(self.install(), runtime)
        self.assertEqual(len(self.requests), count)
        other = pi_release.install(self.root / "other", self.pin, "darwin-arm64", self.cache)
        self.assertTrue((other / "bin/pi").is_file())
        self.assertEqual(len(self.requests), count)

    def test_metadata_changes_reuse_cached_generation_and_reject_modification(self):
        entry = self.pin["targets"]["darwin-arm64"]
        self.cache.mkdir()
        shutil.copyfile(self.assets / entry["archive"], self.cache / (entry["sha256"] + ".tar.xz"))
        with patch.object(pi_release, "fetch", side_effect=AssertionError("network access")):
            runtime = self.install()
            other: pi_release.Pin = {**self.pin, "targets": {**self.pin["targets"], "linux-x64": {
                "archive": "pi-full-1.5.0-x86_64-unknown-linux-musl.tar.xz",
                "sha256": "b" * 64, "bytes": 1}}}
            metadata: pi_release.Pin = {**other, "release_url": "https://example.org/releases",
                        "builder_revision": "c" * 40, "provenance_sha256": "d" * 64}
            for pin in (other, metadata):
                self.assertEqual(self.install(pin), runtime)
                self.assertEqual(json.loads((runtime / pi_release.RECEIPT).read_text())["pin"], pin)
                self.assertTrue(pi_release.selected(self.prefix, pin, "darwin-arm64"))
            (runtime / "bin/pi").write_text("modified")
            with self.assertRaisesRegex(pi_offline.OfflinePiError, "existing Pi release is modified"):
                self.install(self.pin)

    def test_missing_asset_retry(self):
        archive = self.assets / "pi-full-1.5.0-aarch64-apple-darwin.tar.xz"
        raw = archive.read_bytes()
        archive.unlink()
        with self.assertRaises(OSError):
            self.install()
        self.assertFalse((self.prefix / "current").exists())
        archive.write_bytes(raw)
        self.install()

    def test_truncated_wrong_hash_and_size_preserve_prior_and_retry(self):
        previous = self.install()
        old = self.pin
        new = self.publish(version="two")
        archive = self.assets / "pi-full-1.5.0-aarch64-apple-darwin.tar.xz"
        raw = archive.read_bytes()
        for broken in [raw[:30], bytes([raw[0] ^ 1]) + raw[1:], raw + b"extra"]:
            archive.write_bytes(broken)
            with self.assertRaises(ValueError):
                self.install(new)
            self.assertEqual(pi_release.current(self.prefix, old, "darwin-arm64"), previous)
        archive.write_bytes(raw)
        replacement = self.install(new)
        self.assertNotEqual(previous, replacement)
        self.assertEqual(self.install(old), previous)
        self.assertEqual(pi_release.current(self.prefix, old, "darwin-arm64"), previous)

    def test_foreign_prefix_and_credentials_preserved(self):
        self.prefix.mkdir(parents=True)
        sentinel = self.prefix / "credentials.json"
        sentinel.write_text("private")
        with self.assertRaisesRegex(ValueError, "foreign"):
            self.install()
        self.assertEqual(sentinel.read_text(), "private")
        self.assertEqual(self.requests, [])

    def test_foreign_symlink_in_release_prefix_is_preserved(self):
        self.prefix.mkdir(parents=True)
        sentinel = self.root / "valuable"
        sentinel.mkdir()
        (sentinel / "keep").write_text("keep")
        (self.prefix / ".usr-pi-releases").touch()
        (self.prefix / "releases").symlink_to(sentinel)
        with self.assertRaisesRegex(ValueError, "foreign symlink"):
            self.install()
        self.assertEqual((sentinel / "keep").read_text(), "keep")
        self.assertEqual(self.requests, [])

    def test_legacy_runtime_is_preserved_until_explicit_migration(self):
        self.prefix.mkdir(parents=True)
        (self.prefix / pi_offline.LEGACY_STAMP).write_text('{"schema":1}')
        with self.assertRaisesRegex(ValueError, "foreign"):
            self.install()
        self.assertTrue((self.prefix / pi_offline.LEGACY_STAMP).exists())

    def test_unsafe_paths_and_chained_links(self):
        for extra in [{"../escape": b"bad"}, {"/absolute": b"bad"},
                      {"node_modules/a": ("../../escape",)},
                      {"node_modules/a": ("b",), "node_modules/b": ("c",), "node_modules/c": b"bad"},
                      {"node_modules/a": ("b",), "node_modules/a/child": b"bad", "node_modules/b": b"bad"}]:
            pin = self.publish(extra)
            with self.assertRaisesRegex(ValueError, "unsafe|link"):
                self.install(pin)
            self.assertFalse((self.prefix / "current").exists())
        self.assertFalse((self.root / "escape").exists())

    def test_bad_provenance_and_sums(self):
        for name in ["provenance.json", "SHA256SUMS"]:
            pin = self.publish()
            (self.assets / name).write_text("invalid")
            with self.assertRaises(ValueError):
                self.install(pin)
            self.assertFalse((self.prefix / "current").exists())

    def test_concurrent_installers_admit_one_download(self):
        with ThreadPoolExecutor(max_workers=2) as pool:
            results = list(pool.map(lambda _: self.install(), range(2)))
        self.assertEqual(results[0], results[1])
        self.assertEqual(self.requests.count("/pi-full-1.5.0-aarch64-apple-darwin.tar.xz"), 1)

    def test_interrupted_acquisition_retry(self):
        original = pi_release.fetch
        def interrupted(url, path, limit):
            if url.endswith(".tar.xz"):
                path.write_bytes(b"partial")
                raise OSError("interrupted")
            original(url, path, limit)
        with patch.object(pi_release, "fetch", interrupted):
            with self.assertRaisesRegex(OSError, "interrupted"):
                self.install()
        self.assertEqual(list(self.cache.glob(".download-*")), [])
        self.install()

    def test_switch_failure_preserves_previous_and_retry_reuses_generation(self):
        previous = self.install()
        new = self.publish(version="two")
        replace = pi_release.os.replace
        def fail_selection(source, destination):
            if destination == self.prefix / "current":
                raise OSError("selection failed")
            return replace(source, destination)
        with patch.object(pi_release.os, "replace", fail_selection):
            with self.assertRaisesRegex(OSError, "selection failed"):
                self.install(new)
        self.assertEqual(pi_release.current(self.prefix, self.pin, "darwin-arm64"), previous)
        count = len(self.requests)
        self.install(new)
        self.assertEqual(len(self.requests), count)

    def test_process_crash_after_generation_publication_is_retryable(self):
        previous = self.install()
        new = self.publish(version="two")
        pin_file = self.root / "pin.json"
        pin_file.write_text(json.dumps(new))
        code = """
import json, os, sys
from pathlib import Path
sys.path.insert(0, sys.argv[1])
import pi_release
replace = os.replace
def crash(source, destination):
    replace(source, destination)
    if Path(destination).parent.name == 'releases':
        os._exit(87)
os.replace = crash
pi_release.install(Path(sys.argv[2]), json.loads(Path(sys.argv[3]).read_text()), 'darwin-arm64', Path(sys.argv[4]))
"""
        result = subprocess.run([sys.executable, "-P", "-s", "-c", code,
                                 str(Path(pi_release.__file__).parent), str(self.prefix),
                                 str(pin_file), str(self.cache)], timeout=15, check=False)
        self.assertEqual(result.returncode, 87)
        self.assertEqual(pi_release.current(self.prefix, self.pin, "darwin-arm64"), previous)
        self.install(new)

    def test_pin_validation_never_resolves_latest(self):
        pins: list[pi_release.Pin] = [
            {**self.pin, "builder_revision": ""},
            {**self.pin, "profile": "unknown"},
            {**self.pin, "version": "latest"},
            {**self.pin, "provenance_sha256": ""},
            {**self.pin, "release_url": "http://example.com/latest"},
        ]
        for pin in pins:
            with self.assertRaisesRegex(ValueError, "pin"):
                self.install(pin)
        self.assertEqual(self.requests, [])


class PinLoadTests(unittest.TestCase):
    def test_pin_no_longer_carries_companion_archives(self):
        pin = json.loads(pi_release.PIN.read_text())
        self.assertNotIn("companions", pin)
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "pin.json"
            path.write_text(json.dumps({**pin, "companions": None}))
            self.assertEqual(pi_release.load_pin(path)["version"], pin["version"])


if __name__ == "__main__":
    unittest.main()
