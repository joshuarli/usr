#!/usr/bin/env python3
"""worktree-prepare seeds allowlisted ignored state without replacing anything."""
from __future__ import annotations

import hashlib
import importlib.machinery
import importlib.util
import io
import json
import os
from pathlib import Path
import subprocess
import tempfile
from typing import Any, cast
import unittest

ROOT = Path(__file__).resolve().parents[1]
PREPARE = ROOT / "dotfiles/base/.local/bin/worktree-prepare"
CREATE = ROOT / "dotfiles/base/.local/bin/worktree-create"
GIT_ENV = {
    "GIT_AUTHOR_NAME": "t",
    "GIT_AUTHOR_EMAIL": "t@t",
    "GIT_COMMITTER_NAME": "t",
    "GIT_COMMITTER_EMAIL": "t@t",
}


def load_prepare() -> Any:
    loader = importlib.machinery.SourceFileLoader("worktree_prepare", str(PREPARE))
    spec = importlib.util.spec_from_loader(loader.name, cast(Any, loader))
    assert spec is not None
    module: Any = importlib.util.module_from_spec(spec)
    loader.exec_module(module)
    return module


class WorktreePrepareTests(unittest.TestCase):
    def setUp(self):
        scratch = ROOT / ".work/tmp"
        scratch.mkdir(parents=True, exist_ok=True)
        self.tmp = tempfile.TemporaryDirectory(dir=scratch, prefix="worktree-prepare-")
        self.addCleanup(self.tmp.cleanup)
        self.repo = Path(self.tmp.name).resolve() / "repo"
        self.env = {
            **os.environ,
            **GIT_ENV,
            "HOME": self.tmp.name,
            "XDG_CONFIG_HOME": self.tmp.name,
            "GIT_CONFIG_NOSYSTEM": "1",
        }
        self.git(None, "init", "-q", "-b", "main", str(self.repo))
        self.write(".gitignore", ".work/\ncache/\n")
        self.write("tracked", "base\n")
        self.git(self.repo, "add", ".gitignore", "tracked")
        self.git(self.repo, "commit", "-qm", "base")

    def git(self, cwd, *args):
        return subprocess.run(
            ["git", *(["-C", str(cwd)] if cwd else []), *args],
            check=True,
            capture_output=True,
            text=True,
            env=self.env,
        ).stdout.strip()

    def write(self, name, text):
        path = self.repo / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text)
        return path

    def policy(self, text):
        self.write(".worktreeinclude", text)
        self.git(self.repo, "add", ".gitignore", ".worktreeinclude")
        self.git(self.repo, "commit", "-qm", "policy")

    def worktree(self, name):
        path = self.repo / ".work/wt" / name
        self.git(self.repo, "worktree", "add", "-q", "-b", f"worktree-{name}", str(path), "HEAD")
        return path

    def prepare(self, destination, *args, cwd=None):
        return subprocess.run(
            [str(PREPARE), str(destination), *(str(arg) for arg in args)],
            cwd=str(cwd or self.repo),
            capture_output=True,
            text=True,
            env=self.env,
        )

    def create(self, name, cwd=None):
        return subprocess.run(
            [str(CREATE)],
            input=json.dumps({"name": name, "cwd": str(cwd or self.repo)}),
            capture_output=True,
            text=True,
            env=self.env,
        )

    def test_seeds_only_paths_that_are_both_ignored_and_listed(self):
        self.write(".gitignore", ".work/\nboth/\nignored-only/\nignored-file\n")
        self.policy("both/\nlisted-only/\nignored-file\n")
        self.write("both/f", "both\n")
        self.write("ignored-only/f", "ignored-only\n")
        self.write("listed-only/f", "listed-only\n")
        self.write("ignored-file", "ignored\n")
        destination = self.worktree("selected")
        result = self.prepare(destination, "--copy-fallback", "always")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((destination / "both/f").read_text(), "both\n")
        self.assertEqual((destination / "ignored-file").read_text(), "ignored\n")
        self.assertFalse((destination / "ignored-only").exists())
        self.assertFalse((destination / "listed-only").exists())

    def test_tracked_files_and_existing_destinations_are_never_replaced(self):
        self.write(".gitignore", ".work/\ncache/*\n!cache/keep.txt\n")
        self.policy("cache/\n")
        self.write("cache/keep.txt", "base\n")
        self.git(self.repo, "add", "-f", "cache/keep.txt")
        self.git(self.repo, "commit", "-qm", "tracked cache file")
        self.write("cache/keep.txt", "source\n")
        self.write("cache/new.bin", "new\n")
        self.write("cache/existing.bin", "source\n")
        destination = self.worktree("tracked")
        (destination / "cache/existing.bin").write_text("keep\n")
        result = self.prepare(destination, "--copy-fallback", "always")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((destination / "cache/keep.txt").read_text(), "base\n")
        self.assertEqual((destination / "cache/new.bin").read_text(), "new\n")
        self.assertEqual((destination / "cache/existing.bin").read_text(), "keep\n")
        self.assertIn("destination exists", result.stderr)
        self.assertIn("skipped", result.stderr)

    def test_other_registered_worktrees_are_not_seeded(self):
        self.write(".gitignore", ".work/\ncache/\n")
        self.policy(".work/\ncache/\n")
        self.write("cache/source.bin", "source\n")
        sibling = self.worktree("sibling")
        (sibling / "cache").mkdir()
        (sibling / "cache/secret.bin").write_text("secret\n")
        destination = self.worktree("isolated")
        result = self.prepare(destination, "--copy-fallback", "always")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((destination / "cache/source.bin").read_text(), "source\n")
        self.assertFalse((destination / ".work").exists())
        self.assertIn("registered worktree", result.stderr)

    def test_interrupted_leftover_is_removed_even_when_the_destination_exists(self):
        self.policy("cache/file\n")
        self.write("cache/file", "source\n")
        destination = self.worktree("retry")
        (destination / "cache").mkdir()
        (destination / "cache/file").write_text("keep\n")
        leftover = destination / "cache" / (
            ".worktree-prepare-" + hashlib.sha256(b"cache/file").hexdigest()[:16]
        )
        leftover.write_text("partial\n")
        result = self.prepare(destination, "--copy-fallback", "always")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((destination / "cache/file").read_text(), "keep\n")
        self.assertFalse(leftover.exists())
        self.assertIn("destination exists", result.stderr)

    def test_retry_fills_the_rest_of_a_directory(self):
        self.policy("cache/build/\n")
        self.write("cache/build/a", "a\n")
        self.write("cache/build/b", "b\n")
        destination = self.worktree("directory-retry")
        (destination / "cache/build").mkdir(parents=True)
        (destination / "cache/build/a").write_text("keep\n")
        leftover = destination / "cache/build" / (
            ".worktree-prepare-" + hashlib.sha256(b"cache/build/b").hexdigest()[:16]
        )
        leftover.write_text("partial\n")
        result = self.prepare(destination, "--copy-fallback", "always")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse(leftover.exists())
        self.assertEqual((destination / "cache/build/a").read_text(), "keep\n")
        self.assertEqual((destination / "cache/build/b").read_text(), "b\n")

    def test_post_checkout_runs_before_preparation(self):
        self.write(".gitignore", ".work/\ncache/\n")
        self.policy("# worktree-copy-fallback: always\ncache/\n")
        self.write("cache/post-checkout", "source\n")
        hook = self.repo / ".git/hooks/post-checkout"
        hook.write_text(
            "#!/bin/sh\n"
            "top=$(git rev-parse --show-toplevel) || exit 0\n"
            "mkdir -p \"$top/cache\"\n"
            "printf 'hook\\n' > \"$top/cache/post-checkout\"\n"
        )
        hook.chmod(0o755)
        result = self.create("ordered")
        self.assertEqual(result.returncode, 0, result.stderr)
        destination = Path(result.stdout.splitlines()[-1])
        self.assertEqual(result.stdout.splitlines(), [str(destination)])
        self.assertEqual((destination / "cache/post-checkout").read_text(), "hook\n")
        self.assertIn("destination exists", result.stderr)

    def test_create_resumes_an_interrupted_clean_worktree(self):
        self.policy("# worktree-copy-fallback: always\ncache/\n")
        self.write("cache/file", "source\n")
        destination = self.worktree("resume")
        result = self.create("resume")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.strip(), str(destination))
        self.assertIn("resuming interrupted worktree", result.stderr)
        self.assertEqual((destination / "cache/file").read_text(), "source\n")

    def test_create_refuses_an_existing_worktree_with_changes(self):
        destination = self.worktree("dirty")
        (destination / "untracked").write_text("x\n")
        result = self.create("dirty")
        self.assertEqual(result.returncode, 1)
        self.assertIn("refusing existing", result.stderr)
        self.assertTrue(destination.exists())

    def test_create_refuses_an_existing_worktree_at_a_different_base(self):
        destination = self.worktree("old")
        self.write("new", "x\n")
        self.git(self.repo, "add", "new")
        self.git(self.repo, "commit", "-qm", "new base")
        result = self.create("old")
        self.assertEqual(result.returncode, 1)
        self.assertIn("refusing existing", result.stderr)
        self.assertFalse((destination / "new").exists())

    def test_source_is_the_invoking_worktree_or_an_explicit_one(self):
        self.policy("cache/\n")
        self.write("cache/primary", "primary\n")
        lane = self.worktree("source-lane")
        (lane / "cache").mkdir()
        (lane / "cache/lane").write_text("lane\n")
        first = self.worktree("default-source")
        result = self.prepare(first, "--copy-fallback", "always")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((first / "cache/primary").read_text(), "primary\n")
        self.assertFalse((first / "cache/lane").exists())
        second = self.worktree("explicit-source")
        result = self.prepare(second, "--source", lane, "--copy-fallback", "always")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((second / "cache/lane").read_text(), "lane\n")
        self.assertFalse((second / "cache/primary").exists())
        third = self.worktree("lane-default")
        result = self.prepare(third, "--copy-fallback", "always", cwd=lane)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((third / "cache/lane").read_text(), "lane\n")
        self.assertFalse((third / "cache/primary").exists())
        same = self.prepare(first, cwd=first)
        self.assertEqual(same.returncode, 1)
        self.assertIn("same worktree", same.stderr)
        nested = self.prepare(first, "--source", self.repo / "cache")
        self.assertEqual(nested.returncode, 1)
        self.assertIn("not a worktree root", nested.stderr)
        other = Path(self.tmp.name) / "other"
        self.git(None, "init", "-q", "-b", "main", str(other))
        (other / ".worktreeinclude").write_text("cache/\n")
        (other / "tracked").write_text("base\n")
        self.git(other, "add", ".worktreeinclude", "tracked")
        self.git(other, "commit", "-qm", "base")
        foreign = self.prepare(first, "--source", other)
        self.assertEqual(foreign.returncode, 1)
        self.assertIn("different repositories", foreign.stderr)

    def test_copy_fallback_is_a_policy_choice(self):
        module = load_prepare()
        self.policy("# worktree-copy-fallback: always\ncache/file\n")
        self.write("cache/file", "source\n")
        original = module.clone_fd

        def unsupported(handle, source, destination):
            with open(destination, "wb") as partial:
                partial.write(b"partial\n")
            raise module.UnsupportedClone("unsupported")

        module.clone_fd = unsupported
        try:
            copied = self.worktree("copy-policy")
            stream = io.StringIO()
            status = module.prepare(copied, source=self.repo, copy_fallback=None, stderr=stream)
            self.assertEqual(status, 0)
            self.assertEqual((copied / "cache/file").read_text(), "source\n")
            self.assertIn("copied 1 files", stream.getvalue())
            never = self.worktree("copy-never")
            stream = io.StringIO()
            status = module.prepare(never, source=self.repo, copy_fallback="never", stderr=stream)
            self.assertEqual(status, 0)
            self.assertFalse((never / "cache/file").exists())
            self.assertIn("copy-on-write is unavailable", stream.getvalue())
            self.assertIn("skipped 1", stream.getvalue())
        finally:
            module.clone_fd = original

    def test_default_policy_does_not_duplicate_without_copy_on_write(self):
        self.policy("cache/\n")
        self.write("cache/file", "data\n")
        destination = self.worktree("cow")
        result = self.prepare(destination)
        self.assertEqual(result.returncode, 0, result.stderr)
        if "cloned 1 files" in result.stderr:
            self.assertEqual((destination / "cache/file").read_text(), "data\n")
        else:
            self.assertIn("copy-on-write is unavailable", result.stderr)
            self.assertFalse((destination / "cache/file").exists())

    def test_symlinked_destination_directory_is_not_followed(self):
        self.policy("cache/file\n")
        self.write("cache/file", "data\n")
        destination = self.worktree("symlink-destination")
        outside = Path(self.tmp.name) / "outside"
        outside.mkdir()
        (destination / "cache").symlink_to(outside, target_is_directory=True)
        result = self.prepare(destination, "--copy-fallback", "always")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(list(outside.iterdir()), [])
        self.assertIn("not a directory", result.stderr)

    def test_changed_source_is_not_published(self):
        module = load_prepare()
        self.policy("cache/file\n")
        self.write("cache/file", "data\n")
        destination = self.worktree("changed")
        original = module.clone_fd

        def changing(handle, source, target):
            with open(source, "a") as appended:
                appended.write("more\n")
            raise module.UnsupportedClone("simulated")

        module.clone_fd = changing
        try:
            stream = io.StringIO()
            status = module.prepare(destination, source=self.repo, copy_fallback="always", stderr=stream)
        finally:
            module.clone_fd = original
        self.assertEqual(status, 1)
        self.assertIn("source changed during preparation", stream.getvalue())
        self.assertFalse((destination / "cache/file").exists())

    def test_symlinks_are_recreated_and_special_files_are_skipped(self):
        self.policy("cache/\n")
        self.write("cache/regular", "data\n")
        (self.repo / "cache/link").symlink_to("regular")
        try:
            os.mkfifo(self.repo / "cache/fifo")
        except (AttributeError, OSError):
            self.skipTest("mkfifo is unavailable")
        destination = self.worktree("special")
        result = self.prepare(destination, "--copy-fallback", "always")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((destination / "cache/regular").read_text(), "data\n")
        self.assertTrue((destination / "cache/link").is_symlink())
        self.assertEqual(os.readlink(destination / "cache/link"), "regular")
        self.assertFalse((destination / "cache/fifo").exists())
        self.assertIn("failed 0", result.stderr)

    def test_repeated_skip_reasons_are_aggregated(self):
        self.policy("cache/\n")
        for index in range(5):
            self.write(f"cache/file-{index}", "source\n")
        destination = self.worktree("aggregate")
        (destination / "cache").mkdir()
        for index in range(5):
            (destination / f"cache/file-{index}").write_text("destination\n")
        result = self.prepare(destination)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stderr.count("skipped cache/file-"), 3)
        self.assertIn("skipped 5 entries: destination exists", result.stderr)
        self.assertIn("skipped 5, failed 0", result.stderr)

    def test_nested_repository_directory_is_copied_without_git_metadata(self):
        self.write(".gitignore", ".work/\ncache/\nvendor/\n")
        self.policy("vendor/\n")
        nested = self.repo / "vendor/nested"
        nested.mkdir(parents=True)
        self.git(None, "init", "-q", "-b", "main", str(nested))
        (nested / "file").write_text("data\n")
        destination = self.worktree("nested")
        result = self.prepare(destination, "--copy-fallback", "always")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((destination / "vendor/nested/file").read_text(), "data\n")
        self.assertFalse((destination / "vendor/nested/.git").exists())
        self.assertIn("repository metadata", result.stderr)
        self.assertIn("failed 0", result.stderr)

    def test_old_ignored_state_is_copied_exactly(self):
        self.policy("cache/\n")
        source = self.write("cache/old", "old\n")
        os.utime(source, (946684800, 946684800))
        destination = self.worktree("old-mtime")
        result = self.prepare(destination, "--copy-fallback", "always")
        self.assertEqual(result.returncode, 0, result.stderr)
        copied = destination / "cache/old"
        self.assertEqual(copied.read_text(), "old\n")
        self.assertEqual(int(copied.stat().st_mtime), 946684800)

    def test_policy_must_be_a_regular_file(self):
        (self.repo / ".worktreeinclude").mkdir()
        destination = self.worktree("policy-directory")
        result = self.prepare(destination)
        self.assertEqual(result.returncode, 1)
        self.assertIn("is not a regular file", result.stderr)

    def test_conflicting_copy_directives_are_refused(self):
        self.policy(
            "# worktree-copy-fallback: always\n"
            "# worktree-copy-fallback: never\n"
            "cache/\n"
        )
        destination = self.worktree("conflicting")
        result = self.prepare(destination)
        self.assertEqual(result.returncode, 1)
        self.assertIn("conflicting", result.stderr)

    def test_primary_checkout_is_not_a_preparation_destination(self):
        result = self.prepare(self.repo, "--source", self.repo)
        self.assertEqual(result.returncode, 1)
        self.assertIn("primary checkout", result.stderr)

    def test_no_policy_is_silent(self):
        destination = self.worktree("plain")
        result = self.prepare(destination)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stderr, "")

    def test_help_names_the_policy_and_examples(self):
        result = subprocess.run(
            [str(PREPARE), "--help"], capture_output=True, text=True, env=self.env
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("Examples:", result.stdout)
        self.assertIn("worktree-prepare .work/wt/lane", result.stdout)
        self.assertIn("Ctrl-C", result.stdout)
        self.assertIn("Maintained by Joshua Li", result.stdout)


if __name__ == "__main__":
    unittest.main()
