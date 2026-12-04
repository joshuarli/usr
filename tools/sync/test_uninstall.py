"""Regression tests: uninstaller must not delete unverified or user-replaced objects."""
import hashlib
import json
import os
import tempfile
from pathlib import Path
import sys
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import main
import usr_hook_release
from ownership import capture_new, records
from test_installer import FakeInstaller, make_tar
from uninstall import uninstall


class UninstallTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name).resolve()
        self.home = self.root / "home"
        self.home.mkdir()
        self.ctx = main.Context(self.root, self.home, "linux", "desktop", {"HOME": str(self.home)})
        self.ctx.state.parent.mkdir(parents=True)
        self.called = []
        self.patcher = patch.object(main, "command", side_effect=self.command)
        self.patcher.start()
        self.addCleanup(self.patcher.stop)

    def command(self, *args, **kwargs):
        self.called.append(args)
        return type("Completed", (), {"returncode": 0})()

    def record(self, kind, path):
        with self.ctx.state.open("a") as file:
            file.write(f"{kind}\t{path}\n")

    def test_verified_directory_and_file_removed(self):
        directory = self.home / "app"
        directory.mkdir()
        entry = directory / "entry"
        entry.write_text("installed binary")
        self.record("D", directory)
        self.record("F", entry)
        capture_new(self.ctx.state, set())
        uninstall(self.ctx)
        self.assertFalse(directory.exists())
        self.assertFalse(self.ctx.state.exists())

    def test_modified_file_preserves_everything_including_mcp(self):
        file = self.home / "binary"
        file.write_text("original")
        self.record("F", file)
        capture_new(self.ctx.state, set())
        file.write_text("user replacement")
        with self.assertRaisesRegex(RuntimeError, "unverified or modified"):
            uninstall(self.ctx)
        self.assertEqual(file.read_text(), "user replacement")
        self.assertEqual(self.called, [])

    def test_sparse_claim_removes_the_file_without_hashing_it(self):
        sparse = self.home / "data.img"
        with sparse.open("wb") as stream:
            stream.write(b"head")
            stream.seek(64 * 1024 * 1024)
            stream.write(b"tail")
        self.record("S", sparse)
        capture_new(self.ctx.state, set())
        uninstall(self.ctx)
        self.assertFalse(sparse.exists())

    def test_sparse_claim_refuses_a_changed_size(self):
        sparse = self.home / "data.img"
        sparse.write_bytes(b"template")
        self.record("S", sparse)
        capture_new(self.ctx.state, set())
        sparse.write_bytes(b"replaced template")
        with self.assertRaisesRegex(RuntimeError, "unverified or modified"):
            uninstall(self.ctx)
        self.assertTrue(sparse.exists())

    def test_modified_directory_preserves_all_contents(self):
        directory = self.home / "app"
        directory.mkdir()
        (directory / "file").write_text("original")
        self.record("D", directory)
        capture_new(self.ctx.state, set())
        (directory / "file").write_text("custom")
        with self.assertRaisesRegex(RuntimeError, "unverified or modified"):
            uninstall(self.ctx)
        self.assertEqual((directory / "file").read_text(), "custom")

    def test_unverified_legacy_entry_is_preserved(self):
        file = self.home / "binary"
        file.write_text("owned?")
        self.record("F", file)
        with self.assertRaisesRegex(RuntimeError, "unverified or modified"):
            uninstall(self.ctx)
        self.assertEqual(file.read_text(), "owned?")

    def test_changed_symlink_destination_is_preserved(self):
        first = self.home / "one"
        second = self.home / "two"
        first.write_text("one")
        second.write_text("two")
        link = self.home / "link"
        link.symlink_to(first)
        self.record("F", link)
        capture_new(self.ctx.state, set())
        link.unlink()
        link.symlink_to(second)
        with self.assertRaisesRegex(RuntimeError, "unverified or modified"):
            uninstall(self.ctx)
        self.assertEqual(link.resolve(), second)

    def test_unrecognized_intercom_tree_is_preserved(self):
        self.patcher.stop()
        try:
            root = self.home / ".local/share/agent-intercom/agent-intercom-codex"
            root.mkdir(parents=True)
            (root / "foreign.txt").write_text("keep\n")
            with patch("sys.stderr"):
                uninstall(self.ctx)
            self.assertEqual((root / "foreign.txt").read_text(), "keep\n")
            self.assertTrue(main.MAIL.is_file())
        finally:
            self.patcher.start()

    def test_old_path_only_records_never_become_verified(self):
        file = self.home / "binary"
        file.write_text("old")
        self.record("F", file)
        capture_new(self.ctx.state, records(self.ctx.state))
        self.assertFalse(Path(str(self.ctx.state) + ".verified.json").exists())

    def usr_hook_context(self, version):
        triple = "x86_64-unknown-linux-musl"
        script = f'#!/bin/sh\nprintf "usr-hook {version}\\n"\n'.encode()
        archive = make_tar({f"usr-hook-{triple}": script, usr_hook_release.NOTICES: b"notices\n"}, mode="w:xz")
        tag = "usr-hook-release-" + version[-1] * 40
        name = usr_hook_release.asset_name(triple)
        pin = self.root / "usr-hook.pin.json"
        pin.write_text(json.dumps({"schema": 1, "repository": usr_hook_release.REPOSITORY, "tag": tag, "assets": {
            triple: {"name": name, "size": len(archive), "sha256": hashlib.sha256(archive).hexdigest()}}}))
        routes = {usr_hook_release.release_url(tag, name): archive}
        env = {"HOME": str(self.home), "USR_HOOK_PIN": str(pin)}

        def factory(home, env=None):
            return FakeInstaller(home, os_name="linux", arch="x86_64", env=env, routes=routes)

        return main.Context(self.root, self.home, "linux", "desktop", env), factory

    def test_usr_hook_install_upgrade_and_removed_pin_keep_ownership_exact(self):
        launcher = self.home / ".local/bin/usr-hook"
        ctx, factory = self.usr_hook_context("0.1.1")
        with patch.object(main, "Installer", factory):
            main.apply_tool(ctx, "usr-hook")
            first = Path(os.readlink(launcher)).parent
            self.assertIn(("D", first), records(ctx.state))
            ctx, factory = self.usr_hook_context("0.2.2")
            with patch.object(main, "Installer", factory):
                main.apply_tool(ctx, "usr-hook")
            second = Path(os.readlink(launcher)).parent
            self.assertNotEqual(first, second)
            Path(ctx.env["USR_HOOK_PIN"]).unlink()
            main.apply_tool(ctx, "usr-hook")
        self.assertFalse(os.path.lexists(launcher))
        self.assertEqual({path for kind, path in records(ctx.state) if kind in ("F", "D")} & {first, second, launcher}, set())

    def test_usr_hook_uninstall_removes_launcher_state_and_payload_and_refuses_a_swapped_binary(self):
        launcher = self.home / ".local/bin/usr-hook"
        ctx, factory = self.usr_hook_context("0.1.1")
        with patch.object(main, "Installer", factory):
            main.apply_tool(ctx, "usr-hook")
        payload = Path(os.readlink(launcher)).parent
        state = self.home / ".local/state/dl/usr-hook"
        self.assertTrue(payload.is_dir() and state.is_file())
        (payload / "usr-hook").write_text("#!/bin/sh\necho swapped\n")
        with self.assertRaisesRegex(RuntimeError, "unverified or modified"):
            uninstall(ctx)
        self.assertTrue(payload.is_dir() and launcher.is_symlink())
        (payload / "usr-hook").write_text('#!/bin/sh\nprintf "usr-hook 0.1.1\\n"\n')
        os.chmod(payload / "usr-hook", 0o755)
        uninstall(ctx)
        self.assertFalse(os.path.lexists(launcher))
        self.assertFalse(payload.exists())
        self.assertFalse(state.exists())


if __name__ == "__main__":
    unittest.main()
