"""`sync uninstall` through the XSH executor, compared with Python on a disposable home."""

import json
import sys
import unittest
from collections.abc import Callable
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from ownership import fingerprint, manifest_path, read_manifest
import xsh_prepared
from test_integration import XSH, XshHomeFixture


@unittest.skipUnless(XSH, xsh_prepared.unavailable())
class XshUninstallTests(XshHomeFixture):
    """Each case installs with Python, then uninstalls with each executor from the same starting home."""

    def owned(self) -> Path:
        return self.root / "home/.local/state/sync/dl-owned"

    def installed(self, prepare: Callable[[], None] | None = None) -> dict[str, str]:
        self.reset_home()
        self.sync_with("python", "tools", "fd")
        if prepare:
            prepare()
        return self.home_files()

    def compare(self, status: int = 0, prepare: Callable[[], None] | None = None):
        results = []
        for executor in ("python", "xsh"):
            before = self.installed(prepare)
            result = self.sync_with(executor, "uninstall", status=status)
            results.append((before, self.home_files(), result))
        (python_before, python_after, python), (xsh_before, xsh_after, xsh) = results
        self.assertEqual(xsh_before, python_before)
        self.assertEqual(xsh_after, python_after)
        self.assertEqual(xsh.stdout, python.stdout)
        self.assertEqual(xsh.stderr.splitlines()[-1:], python.stderr.splitlines()[-1:])
        return python_before, xsh_after, xsh

    def record(self, line: str) -> None:
        with self.owned().open("a") as stream:
            stream.write(line + "\n")

    def test_removes_verified_installs_and_both_records(self):
        before, after, _ = self.compare()
        self.assertIn(".local/state/sync/dl-owned", before)
        self.assertTrue(any(name.startswith(".local/bin/fd") for name in before))
        self.assertEqual([name for name in after if name.startswith((".local/bin/fd", ".local/state/sync/dl-owned"))],
                         [".local/state/sync/dl-owned.lock"])

    def test_modified_install_preserves_every_file(self):
        def modify():
            binary = self.root / "home/.local/bin/fd"
            target = binary.resolve()
            target.chmod(0o755)
            target.write_text("#!/bin/sh\nexit 3\n")
        before, after, xsh = self.compare(status=1, prepare=modify)
        self.assertEqual(after, before)
        self.assertIn("unverified or modified managed path", xsh.stderr)
        self.assertIn("preserving all files", xsh.stderr)

    def test_unrecorded_foreign_file_survives(self):
        def foreign():
            path = self.root / "home/.local/bin/mine"
            path.write_text("keep")
        _, after, _ = self.compare(prepare=foreign)
        self.assertIn(".local/bin/mine", after)

    def test_refuses_recorded_paths_outside_the_home(self):
        outside = self.root / "outside"
        outside.mkdir()
        (outside / "victim").write_text("keep")
        cases = {
            f"F\t{outside}/victim": "unsafe recorded uninstall path",
            f"F\t{self.root}/home/../outside/victim": "unsafe recorded uninstall path",
            "F\trelative/victim": "unsafe recorded uninstall path",
            f"F\t{self.root}/home/escape/victim": "recorded uninstall path escapes its owner",
            f"F\t{self.root}/home/dangling/victim": "recorded uninstall path escapes its owner",
            f"K\t{self.root}/home/.local/bin/kache": "unrecognized kache ownership path",
        }
        for line, message in cases.items():
            with self.subTest(line=line):
                def unsafe(line: str = line) -> None:
                    (self.root / "home/escape").symlink_to(outside)
                    (self.root / "home/dangling").symlink_to(outside / "missing")
                    self.record(line)
                before, after, xsh = self.compare(status=1, prepare=unsafe)
                self.assertEqual(after, before)
                self.assertIn(message, xsh.stderr)
                self.assertEqual((outside / "victim").read_text(), "keep")

    def test_removes_verified_directories_and_empty_owned_directories(self):
        def tree():
            owned = self.root / "home/.local/share/owned-tree"
            (owned / "nested").mkdir(parents=True)
            (owned / "nested/file").write_text("x")
            empty = self.root / "home/.local/share/empty/inner"
            empty.mkdir(parents=True)
            kept = self.root / "home/.local/share/kept"
            kept.mkdir(parents=True)
            (kept / "user").write_text("mine")
            for kind, path in (("D", owned), ("E", empty.parent), ("E", empty), ("E", kept)):
                self.record(f"{kind}\t{path}")
            self.seal()
        before, after, _ = self.compare(prepare=tree)
        self.assertIn(".local/share/owned-tree/nested/file", before)
        self.assertNotIn(".local/share/owned-tree/nested/file", after)
        self.assertIn(".local/share/kept/user", after)
        self.assertFalse((self.root / "home/.local/share/empty").exists())
        self.assertFalse((self.root / "home/.local/share/owned-tree").exists())

    def test_changed_directory_preserves_every_file(self):
        def tree():
            owned = self.root / "home/.local/share/owned-tree"
            owned.mkdir(parents=True)
            (owned / "file").write_text("x")
            self.record(f"D\t{owned}")
            self.seal()
            (owned / "added").write_text("y")
        before, after, xsh = self.compare(status=1, prepare=tree)
        self.assertEqual(after, before)
        self.assertIn("unverified or modified managed path", xsh.stderr)

    def test_removes_a_verified_kache_through_its_uninstaller(self):
        (self.root / "dotfiles/base/.local/bin").mkdir(parents=True)
        self._script("dotfiles/base/.local/bin/setup-kache",
                     '#!/bin/sh\n[ "$*" = "uninstall --purge" ] || exit 9\nrm "$HOME/.cargo/bin/kache"\necho purged\n')
        def kache():
            binary = self.root / "home/.cargo/bin/kache"
            binary.parent.mkdir(parents=True)
            binary.write_text("#!/bin/sh\n")
            binary.chmod(0o755)
            self.record(f"K\t{binary}")
            self.seal()
        before, after, xsh = self.compare(prepare=kache)
        self.assertIn(".cargo/bin/kache", before)
        self.assertNotIn(".cargo/bin/kache", after)
        self.assertIn("purged", xsh.stdout)

    def test_refuses_a_target_other_than_home(self):
        other = self.root / "other"
        other.mkdir()
        before = self.installed()
        self.env["TARGET"] = self.xsh_env["TARGET"] = str(other)
        python = self.sync_with("python", "uninstall", status=1)
        xsh = self.sync_with("xsh", "uninstall", status=1)
        self.assertEqual(self.home_files(), before)
        self.assertEqual(xsh.stderr.splitlines()[-1], python.stderr.splitlines()[-1])
        self.assertIn("TARGET different from HOME", xsh.stderr)

    def seal(self) -> None:
        manifest = manifest_path(self.owned())
        entries: dict[str, dict[str, str | None]] = {path: {key: value for key, value in entry.items()}
                                                     for path, entry in read_manifest(self.owned()).items()}
        for line in self.owned().read_text().splitlines():
            kind, _, raw = line.partition("\t")
            if kind in ("D", "K"):
                entries[raw] = {"kind": kind, "fingerprint": fingerprint(Path(raw), kind)}
        manifest.write_text(json.dumps({"schema": 1, "entries": entries}))


if __name__ == "__main__":
    unittest.main()
