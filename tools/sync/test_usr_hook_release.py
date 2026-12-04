"""The usr-hook release pin, its drift check against the release commit, and the release workflow."""
import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import usr_hook_release as release

ROOT = Path(__file__).resolve().parents[2]
SHA = "a" * 64
TAG = "usr-hook-release-" + "b" * 40


def good_pin():
    return {"schema": 1, "repository": release.REPOSITORY, "tag": TAG, "assets": {
        triple: {"name": release.asset_name(triple), "size": 10, "sha256": SHA} for triple in release.TRIPLES}}


def git(root, *args):
    env = {**os.environ, "GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "t@example.invalid",
           "GIT_COMMITTER_NAME": "t", "GIT_COMMITTER_EMAIL": "t@example.invalid", "GIT_CONFIG_GLOBAL": os.devnull}
    return subprocess.run(["git", "-C", str(root), *args], env=env, capture_output=True, text=True, check=True).stdout.strip()


class PinTests(unittest.TestCase):
    def test_well_formed_pin_has_no_problem(self):
        self.assertEqual(release.pin_problem(good_pin()), "")

    def test_each_malformed_pin_is_named(self):
        def mutate(change):
            pin = good_pin()
            change(pin)
            return pin

        cases = {
            "extra key": mutate(lambda pin: pin.update(version="1")),
            "schema": mutate(lambda pin: pin.update(schema=2)),
            "repository": mutate(lambda pin: pin.update(repository="laputa-systems/usr-hook")),
            "tag": mutate(lambda pin: pin.update(tag="release-" + "b" * 40)),
            "short tag": mutate(lambda pin: pin.update(tag="usr-hook-release-" + "b" * 39)),
            "empty assets": mutate(lambda pin: pin.update(assets={})),
            "triple": mutate(lambda pin: pin["assets"].update({"x86_64-apple-darwin": pin["assets"].popitem()[1]})),
            "name": mutate(lambda pin: pin["assets"]["aarch64-apple-darwin"].update(name="usr-hook.tar.xz")),
            "bool size": mutate(lambda pin: pin["assets"]["aarch64-apple-darwin"].update(size=True)),
            "zero size": mutate(lambda pin: pin["assets"]["aarch64-apple-darwin"].update(size=0)),
            "upper sha": mutate(lambda pin: pin["assets"]["aarch64-apple-darwin"].update(sha256="A" * 64)),
            "asset key": mutate(lambda pin: pin["assets"]["aarch64-apple-darwin"].update(url="x")),
        }
        for label, pin in cases.items():
            with self.subTest(label):
                self.assertNotEqual(release.pin_problem(pin), "")
        self.assertNotEqual(release.pin_problem([]), "")

    def test_read_pin_distinguishes_absent_from_unreadable(self):
        with tempfile.TemporaryDirectory(dir=os.environ.get("TMPDIR")) as directory:
            path = Path(directory) / "pin.json"
            self.assertEqual(release.read_pin(path), (None, ""))
            path.write_text("{")
            self.assertIn("is not JSON", release.read_pin(path)[1])
            path.write_text(json.dumps({"schema": 1}))
            self.assertIn("the pin needs exactly", release.read_pin(path)[1])
            path.write_text(json.dumps(good_pin()))
            self.assertEqual(release.read_pin(path), (good_pin(), ""))

    def test_build_pin_pins_every_target_from_the_release_sums(self):
        names = [release.asset_name(triple) for triple in release.TRIPLES]
        sums = "".join(f"{SHA}  {name}\n" for name in names) + f"{SHA}  other.txt\n"
        sizes = {name: 10 for name in names}
        self.assertEqual(release.build_pin(TAG, sums, sizes), good_pin())
        self.assertEqual(release.render(good_pin()), json.dumps(good_pin(), indent=2, sort_keys=True) + "\n")

    def test_build_pin_rejects_incomplete_or_malformed_releases(self):
        names = [release.asset_name(triple) for triple in release.TRIPLES]
        sizes = {name: 10 for name in names}
        full = "".join(f"{SHA}  {name}\n" for name in names)
        with self.assertRaisesRegex(ValueError, "publishes no asset for"):
            release.build_pin(TAG, "".join(full.splitlines(True)[:2]), sizes)
        with self.assertRaisesRegex(ValueError, "lists no size"):
            release.build_pin(TAG, full, {})
        with self.assertRaisesRegex(ValueError, "malformed"):
            release.build_pin(TAG, "not a sums line\n", sizes)
        with self.assertRaisesRegex(ValueError, "twice"):
            release.build_pin(TAG, full + full.splitlines(True)[0], sizes)
        with self.assertRaisesRegex(ValueError, "tag must be"):
            release.build_pin("release-" + "b" * 40, full, sizes)


class DriftTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(dir=os.environ.get("TMPDIR"))
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        git(self.root, "init", "-q")
        for relative in release.RELEASE_INPUTS:
            path = self.root / relative
            if relative == "tools/usr-hook":
                path = path / "src/main.rs"
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(relative + "\n")
        (self.root / "README").write_text("unrelated\n")
        git(self.root, "add", "-A")
        git(self.root, "commit", "-qm", "release")
        self.tag = "usr-hook-release-" + git(self.root, "rev-parse", "HEAD")

    def test_an_unchanged_tree_has_no_drift(self):
        self.assertEqual(release.drifted_paths(self.root, self.tag), [])

    def test_unrelated_changes_do_not_drift(self):
        (self.root / "README").write_text("changed\n")
        git(self.root, "commit", "-qam", "docs")
        self.assertEqual(release.drifted_paths(self.root, self.tag), [])

    def test_each_release_input_drifts_when_it_changes(self):
        for relative in release.RELEASE_INPUTS:
            with self.subTest(relative):
                path = self.root / relative
                if relative == "tools/usr-hook":
                    path = path / "src/main.rs"
                original = path.read_text()
                path.write_text(original + "changed\n")
                git(self.root, "commit", "-qam", f"change {relative}")
                self.assertEqual(release.drifted_paths(self.root, self.tag), [str(path.relative_to(self.root))])
                path.write_text(original)
                git(self.root, "commit", "-qam", f"revert {relative}")
                self.assertEqual(release.drifted_paths(self.root, self.tag), [])

    def test_uncommitted_and_new_files_drift(self):
        (self.root / "tools/usr-hook/src/main.rs").write_text("edited\n")
        (self.root / "tools/usr-hook/src/new.rs").write_text("new\n")
        self.assertEqual(release.drifted_paths(self.root, self.tag), ["tools/usr-hook/src/main.rs", "tools/usr-hook/src/new.rs"])

    def test_a_commit_outside_local_history_is_unknown(self):
        self.assertIsNone(release.drifted_paths(self.root, "usr-hook-release-" + "c" * 40))
        with self.assertRaisesRegex(ValueError, "not a usr-hook release tag"):
            release.drifted_paths(self.root, "release-" + "c" * 40)


class RepositoryTests(unittest.TestCase):
    def test_the_pinned_release_commit_has_the_same_hook_sources_as_the_working_tree(self):
        pin, problem = release.read_pin(release.PIN)
        self.assertEqual(problem, "")
        if pin is None:
            self.skipTest("no usr-hook release is pinned in tools/sync/usr-hook.pin.json")
        drift = release.drifted_paths(ROOT, pin["tag"])
        if drift is None:
            self.skipTest(f"{pin['tag']} is not in local history; fetch it to compare")
        self.assertEqual(drift, [], "native or reference hook sources changed since the pinned usr-hook release; "
                                    "cut a new release and bump tools/sync/usr-hook.pin.json")

    def test_release_inputs_exist(self):
        for relative in release.RELEASE_INPUTS:
            self.assertTrue((ROOT / relative).exists(), relative)

    def test_the_workflow_builds_and_publishes_every_pinned_target(self):
        workflow = (ROOT / ".github/workflows/usr-hook-release.yml").read_text()
        for triple in release.TRIPLES:
            self.assertIn(triple, workflow)
        for needle in ("workflow_dispatch", "usr-hook-release-${{ github.sha }}", "SHA256SUMS", "--prerelease",
                       "usr-hook-${{ matrix.target }}", "--bin usr-hook", "--locked"):
            self.assertIn(needle, workflow)


if __name__ == "__main__":
    unittest.main()
