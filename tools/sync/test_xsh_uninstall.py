"""`sync uninstall` through the XSH executor, replayed against fixtures recorded from the Python executor."""

import json
import subprocess
import sys
import unittest
from collections.abc import Callable, Iterator
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import xsh_prepared
from test_integration import XSH, XshHomeFixture

SKIPPED = (".local/share/buildlib/cache", "Library")


@unittest.skipUnless(XSH, xsh_prepared.unavailable())
class XshUninstallTests(XshHomeFixture):
    """Each case installs fd, prepares the home, uninstalls, and checks what it observed against the recorded fixture
    (`tools/sync/fixtures/test_xsh_uninstall`)."""

    def setUp(self):
        super().setUp()
        self.fixture = xsh_prepared.Fixture(self, self.root)

    def owned(self) -> Path:
        return self.root / "home/.local/state/sync/dl-owned"

    def home(self) -> dict[str, str]:
        return xsh_prepared.tree(self.root / "home", self.root, SKIPPED)

    def installed(self, prepare: Callable[[], None] | None = None) -> dict[str, str]:
        self.reset_home()
        self.sync_with("xsh", "tools", "fd")
        if prepare:
            prepare()
        return self.home()

    def observe(self, status: int = 0, prepare: Callable[[], None] | None = None, target: Path | None = None
                ) -> tuple[dict[str, object], dict[str, str], dict[str, str], subprocess.CompletedProcess[str]]:
        before = self.installed(prepare)
        if target:
            self.env["TARGET"] = self.xsh_env["TARGET"] = str(target)
        result = self.sync_with("xsh", "uninstall", status=status)
        after = self.home()
        observation = {"before": before, "after": after, "stdout": result.stdout, "stderr": result.stderr.splitlines()[-1:],
                       "exit": result.returncode}
        return observation, before, after, result

    def compare_without_fixture(self, status: int = 0, prepare: Callable[[], None] | None = None):
        observation, before, after, result = self.observe(status, prepare)
        return before, after, result

    def compare(self, status: int = 0, prepare: Callable[[], None] | None = None, target: Path | None = None):
        observation, before, after, result = self.observe(status, prepare, target)
        self.fixture.check(observation)
        return before, after, result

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
        before, after, result = self.compare(status=1, prepare=modify)
        self.assertEqual(after, before)
        self.assertIn("unverified or modified managed path", result.stderr)
        self.assertIn("preserving all files", result.stderr)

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
                before, after, result = self.compare(status=1, prepare=unsafe)
                self.assertEqual(after, before)
                self.assertIn(message, result.stderr)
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
        before, after, result = self.compare(status=1, prepare=tree)
        self.assertEqual(after, before)
        self.assertIn("unverified or modified managed path", result.stderr)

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
        before, after, result = self.compare(prepare=kache)
        self.assertIn(".cargo/bin/kache", before)
        self.assertNotIn(".cargo/bin/kache", after)
        self.assertIn("purged", result.stdout)

    def test_runtime_written_pycache_does_not_block_uninstall(self):
        self.reset_home()
        self.sync_with("xsh", "tools", "python3")
        payload = (self.root / "home/.local/bin/python3.15").resolve().parent.parent
        written = payload / "bin/__pycache__"
        written.mkdir()
        (written / "os.cpython-315.pyc").write_bytes(b"compiled by running the interpreter")
        self.sync_with("xsh", "uninstall")
        self.assertFalse(payload.exists())
        self.assertFalse((self.root / "home/.local/bin/python3.15").is_symlink())

    def test_a_proof_recorded_with_its_pycache_counted_still_verifies(self):
        self.reset_home()
        self.sync_with("xsh", "tools", "python3")
        payload = (self.root / "home/.local/bin/python3.15").resolve().parent.parent
        (payload / "bin/__pycache__").mkdir()
        (payload / "bin/__pycache__/os.pyc").write_bytes(b"compiled before the proof")
        manifest = Path(f"{self.owned()}.verified.json")
        document = json.loads(manifest.read_text())
        document["entries"][str(payload)] = {"kind": "D", "fingerprint": xsh_prepared.fingerprint(payload, "D", exact=True)}
        manifest.write_text(json.dumps(document))
        self.sync_with("xsh", "uninstall")
        self.assertFalse(payload.exists())

    def test_a_pycache_pruned_proof_still_refuses_changed_sources(self):
        self.reset_home()
        self.sync_with("xsh", "tools", "python3")
        payload = (self.root / "home/.local/bin/python3.15").resolve().parent.parent
        (payload / "bin/__pycache__").mkdir()
        (payload / "bin/os.py").write_text("tampered\n")
        result = self.sync_with("xsh", "uninstall", status=1)
        self.assertIn("unverified or modified managed path", result.stderr)
        self.assertTrue(payload.is_dir())

    def test_a_shared_cache_other_tools_write_into_does_not_block_uninstall(self):
        cache = self.root / "home/.cache/usr/pi-releases"

        def cached() -> None:
            cache.mkdir(parents=True)
            (cache / "pinned.tar.xz").write_text("archive")
            self.record(f"D\t{cache}")
            self.seal()
            (cache / "companion.tar.xz").write_text("written by another tool")
            (cache / "SHA256SUMS").write_text("sums")
        before, after, _ = self.compare_without_fixture(prepare=cached)
        self.assertIn(".cache/usr/pi-releases/companion.tar.xz", before)
        self.assertNotIn(".cache/usr/pi-releases", after)

    def test_a_changed_tree_outside_a_cache_is_still_refused(self):
        tree = self.root / "home/.local/share/usr/owned"

        def owned() -> None:
            tree.mkdir(parents=True)
            (tree / "file").write_text("x")
            self.record(f"D\t{tree}")
            self.seal()
            (tree / "added").write_text("y")
        before, after, result = self.compare_without_fixture(status=1, prepare=owned)
        self.assertEqual(after, before)
        self.assertIn("unverified or modified managed path", result.stderr)

    def test_prove_records_the_proofs_older_records_lack(self):
        self.installed()
        manifest = Path(f"{self.owned()}.verified.json")
        manifest.unlink()
        before = self.home()
        refused = self.sync_with("xsh", "uninstall", status=1)
        self.assertIn("unverified or modified managed path", refused.stderr)
        self.assertEqual(self.home(), before)
        proved = self.sync_with("xsh", "prove")
        self.assertIn(f"proved: {self.root}/home/.local/bin/fd", proved.stdout)
        self.assertTrue(manifest.is_file())
        self.sync_with("xsh", "uninstall")
        self.assertFalse((self.root / "home/.local/bin/fd").is_symlink())

    def test_prove_accepts_a_drifted_path_only_when_asked(self):
        self.installed()
        manifest = Path(f"{self.owned()}.verified.json")
        target = (self.root / "home/.local/bin/fd").resolve()
        target.chmod(0o755)
        target.write_text("#!/bin/sh\nexit 3\n")
        payload = next(line.split("\t", 1)[1] for line in self.owned().read_text().splitlines()
                       if line.startswith("D\t") and "/buildlib/cache/fd/" in line)
        kept = self.sync_with("xsh", "prove")
        self.assertNotIn("proved:", kept.stdout)
        self.assertIn(f"drifted: {payload}", kept.stdout)
        self.sync_with("xsh", "uninstall", status=1)
        self.assertTrue(manifest.is_file())
        accepted = self.sync_with("xsh", "prove", "--drifted")
        self.assertIn(f"proved: {payload}", accepted.stdout)
        self.sync_with("xsh", "uninstall")

    def interrupted_install(self, user_file: bool) -> Path:
        self.reset_home()
        bin_dir = self.root / "home/.local/bin"
        bin_dir.mkdir(parents=True)
        launcher = bin_dir / "fd"
        if user_file:
            launcher.write_text("the user's own fd\n")
        bin_dir.chmod(0o555)
        self.addCleanup(bin_dir.chmod, 0o755)
        result = subprocess.run(["sh", str(self.root / "sync"), "tools", "fd"], env=self.xsh_env, text=True, capture_output=True, timeout=120)
        self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
        bin_dir.chmod(0o755)
        return launcher

    def test_a_failed_install_never_lets_prove_and_uninstall_delete_a_users_launcher(self):
        launcher = self.interrupted_install(user_file=True)
        self.assertNotIn(f"F\t{launcher}", self.owned().read_text().splitlines())
        proved = self.sync_with("xsh", "prove", "--drifted")
        self.assertNotIn("proved:", proved.stdout)
        self.sync_with("xsh", "uninstall")
        self.assertEqual(launcher.read_text(), "the user's own fd\n")

    def test_prove_leaves_an_install_intent_alone_and_the_next_install_proves_it(self):
        launcher = self.interrupted_install(user_file=False)
        intents = [line.split("\t", 1)[1] for line in self.owned().read_text().splitlines() if line.startswith(("D\t", "F\t"))]
        self.assertTrue(intents)
        proved = self.sync_with("xsh", "prove", "--drifted")
        self.assertNotIn("proved:", proved.stdout)
        present = [path for path in intents if Path(path).is_symlink() or Path(path).exists()]
        self.assertTrue(present)
        for path in present:
            self.assertIn(f"intent: {path}", proved.stdout)
        self.sync_with("xsh", "tools", "fd")
        self.assertTrue(launcher.is_symlink())
        self.sync_with("xsh", "uninstall")
        self.assertFalse(launcher.is_symlink())

    def test_a_cache_directory_through_a_symlinked_parent_keeps_its_tree(self):
        self.reset_home()
        self.sync_with("xsh", "tools", "fd")
        real = self.root / "home/real-cache/usr/pi-releases"
        real.mkdir(parents=True)
        (real / "pinned.tar.xz").write_text("archive")
        (self.root / "home/.cache").symlink_to(self.root / "home/real-cache")
        self.record(f"D\t{self.root}/home/.cache/usr/pi-releases")
        self.sync_with("xsh", "uninstall", status=1)
        self.assertEqual((real / "pinned.tar.xz").read_text(), "archive")

    def test_a_changed_directory_under_the_cache_other_than_pi_releases_is_refused(self):
        tree = self.root / "home/.cache/usr/other"

        def owned() -> None:
            tree.mkdir(parents=True)
            (tree / "file").write_text("x")
            self.record(f"D\t{tree}")
            self.seal()
            (tree / "added").write_text("y")
        before, after, result = self.compare_without_fixture(status=1, prepare=owned)
        self.assertEqual(after, before)
        self.assertIn("unverified or modified managed path", result.stderr)

    def test_refuses_a_target_other_than_home(self):
        other = self.root / "other"
        other.mkdir()
        before, after, result = self.compare(status=1, target=other)
        self.assertEqual(after, before)
        self.assertIn("TARGET different from HOME", result.stderr)

    @unittest.skipIf(xsh_prepared.updating(), "replays a recorded fixture")
    def test_a_corrupted_fixture_fails_the_replay(self):
        source = xsh_prepared.FIXTURES / self.fixture.module / "XshUninstallTests.test_removes_verified_installs_and_both_records.json"
        recorded = json.loads(source.read_text())
        observation, *_ = self.observe()
        directory = self.root / "corrupted"
        directory.mkdir()
        replay = directory / self.fixture.path.name

        def replays(fixture: list[object]) -> None:
            replay.write_text(json.dumps(fixture))
            xsh_prepared.Fixture(self, self.root, directory).check(observation)

        replays(recorded)
        corrupted = list(corruptions(recorded[0]))
        self.assertGreater(len(corrupted), 40)
        for where, value in corrupted:
            with self.subTest(corrupted=where), self.assertRaises(self.failureException):
                replays([value])

    def seal(self) -> None:
        manifest = Path(f"{self.owned()}.verified.json")
        entries = json.loads(manifest.read_text())["entries"]
        for line in self.owned().read_text().splitlines():
            kind, _, raw = line.partition("\t")
            if kind in ("D", "K"):
                entries[raw] = {"kind": kind, "fingerprint": xsh_prepared.fingerprint(Path(raw), kind)}
        manifest.write_text(json.dumps({"schema": 1, "entries": entries}))


def corruptions(value: object, where: str = "") -> Iterator[tuple[str, object]]:
    """Each copy of `value` with one leaf changed or one key dropped, named by where the change is."""
    if isinstance(value, dict):
        for key, item in value.items():
            yield f"{where}/{key} dropped", {name: entry for name, entry in value.items() if name != key}
            for inner, changed in corruptions(item, f"{where}/{key}"):
                yield inner, {**value, key: changed}
    elif isinstance(value, list):
        yield f"{where}[+]", [*value, "extra"]
        for index, item in enumerate(value):
            for inner, changed in corruptions(item, f"{where}[{index}]"):
                yield inner, [*value[:index], changed, *value[index + 1:]]
    elif isinstance(value, str):
        yield where, value + "x"
    elif isinstance(value, int):
        yield where, value + 1


if __name__ == "__main__":
    unittest.main()
