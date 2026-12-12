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
    (`tools/sync/fixtures/test_xsh_uninstall`, recorded with `sh tools/sync/fixtures/record test_xsh_uninstall`)."""

    def setUp(self):
        super().setUp()
        self.fixture = xsh_prepared.Fixture(self, self.root)

    def owned(self) -> Path:
        return self.root / "home/.local/state/sync/dl-owned"

    def home(self) -> dict[str, str]:
        return xsh_prepared.tree(self.root / "home", self.root, SKIPPED)

    def installed(self, prepare: Callable[[], None] | None = None) -> dict[str, str]:
        self.reset_home()
        self.sync_with(self.fixture.executor, "tools", "fd")
        if prepare:
            prepare()
        return self.home()

    def observe(self, status: int = 0, prepare: Callable[[], None] | None = None, target: Path | None = None
                ) -> tuple[dict[str, object], dict[str, str], dict[str, str], subprocess.CompletedProcess[str]]:
        before = self.installed(prepare)
        if target:
            self.env["TARGET"] = self.xsh_env["TARGET"] = str(target)
        result = self.sync_with(self.fixture.executor, "uninstall", status=status)
        after = self.home()
        observation = {"before": before, "after": after, "stdout": result.stdout, "stderr": result.stderr.splitlines()[-1:],
                       "exit": result.returncode}
        return observation, before, after, result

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

    def test_refuses_a_target_other_than_home(self):
        other = self.root / "other"
        other.mkdir()
        before, after, result = self.compare(status=1, target=other)
        self.assertEqual(after, before)
        self.assertIn("TARGET different from HOME", result.stderr)

    @unittest.skipIf(xsh_prepared.recording(), "replays a recorded fixture")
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
