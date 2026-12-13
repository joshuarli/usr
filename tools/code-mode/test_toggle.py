import importlib.util
import json
import os
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
spec = importlib.util.spec_from_file_location("code_mode_toggle", HERE / "toggle.py")
assert spec is not None and spec.loader is not None
toggle = importlib.util.module_from_spec(spec)
spec.loader.exec_module(toggle)

SETTINGS = toggle.SETTINGS
OTHER_HARNESS = ("dotfiles/base/.codex/config.toml", "harnesses.json")


def git(root: Path, *args: str) -> str:
    return subprocess.run(["git", "-C", str(root), *args], capture_output=True, text=True, check=True).stdout


ON_LINE = f',\n    "{toggle.VARIABLE}": "1"'


def shipped_off() -> str:
    """The tracked Claude settings with Code Mode off, whatever the shipped default is."""
    return ROOT.joinpath(SETTINGS).read_text().replace(ON_LINE, "", 1)


class Checkout:
    """A disposable git checkout holding the real Claude settings, with Code Mode off, and other harness files."""

    def __init__(self, test: unittest.TestCase, settings: str | None = None) -> None:
        self.root = Path(tempfile.mkdtemp(prefix="code-mode-toggle-", dir=os.environ.get("TMPDIR")))
        test.addCleanup(shutil.rmtree, self.root)
        for relative in (SETTINGS, *OTHER_HARNESS):
            path = self.root / relative
            path.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(ROOT / relative, path)
        (self.root / SETTINGS).write_text(shipped_off() if settings is None else settings)
        (self.root / "owner-staged.txt").write_text("before\n")
        git(self.root, "init", "-q")
        git(self.root, "add", ".")
        git(self.root, "-c", "user.name=t", "-c", "user.email=t@example.invalid", "-c", "core.hooksPath=/dev/null",
            "commit", "-qm", "fixture")

    def read(self, relative: str = SETTINGS) -> str:
        return (self.root / relative).read_text()

    def staged(self) -> list[str]:
        return git(self.root, "diff", "--cached", "--name-only").split()


class ToggleTests(unittest.TestCase):
    def test_on_adds_only_the_variable_and_stages_only_settings(self) -> None:
        checkout = Checkout(self)
        original = checkout.read()
        others = {relative: checkout.read(relative) for relative in OTHER_HARNESS}
        self.assertFalse(toggle.enabled(original))
        self.assertTrue(toggle.toggle(checkout.root))
        after = json.loads(checkout.read())
        before = json.loads(original)
        self.assertEqual(after["env"], {**before["env"], toggle.VARIABLE: "1"})
        self.assertEqual({**after, "env": None}, {**before, "env": None})
        self.assertEqual(after["env"]["DISABLE_TELEMETRY"], "1")
        self.assertEqual(checkout.staged(), [SETTINGS])
        diff = git(checkout.root, "diff", "--cached", "-U0", "--", SETTINGS).splitlines()
        changed = [line for line in diff if line[:1] in "+-" and line[:3] not in ("+++", "---")]
        last = '    "CLAUDE_CODE_MAX_SUBAGENT_SPAWN_DEPTH": "3"'
        self.assertEqual(changed, [f"-{last}", f"+{last},", f'+    "{toggle.VARIABLE}": "1"'])
        self.assertEqual({relative: checkout.read(relative) for relative in OTHER_HARNESS}, others)

    def test_shipped_settings_are_the_toggles_own_output(self) -> None:
        checkout = Checkout(self)
        shipped = (ROOT / SETTINGS).read_text()
        self.assertFalse(toggle.enabled(checkout.read()))
        if toggle.enabled(shipped):
            self.assertTrue(toggle.toggle(checkout.root))
        self.assertEqual(checkout.read(), shipped)

    def test_on_off_on_restores_bytes(self) -> None:
        checkout = Checkout(self)
        original = checkout.read()
        self.assertTrue(toggle.toggle(checkout.root))
        enabled_text = checkout.read()
        self.assertFalse(toggle.toggle(checkout.root))
        self.assertEqual(checkout.read(), original)
        self.assertEqual(checkout.staged(), [])
        self.assertTrue(toggle.toggle(checkout.root))
        self.assertEqual(checkout.read(), enabled_text)

    def test_off_when_the_variable_is_not_last(self) -> None:
        settings = '{\n  "env": {\n    "CLAUDE_CODE_EXPERIMENTAL_CODE_MODE": "1",\n    "DISABLE_TELEMETRY": "1"\n  }\n}\n'
        checkout = Checkout(self, settings)
        self.assertFalse(toggle.toggle(checkout.root))
        self.assertEqual(checkout.read(), '{\n  "env": {\n    "DISABLE_TELEMETRY": "1"\n  }\n}\n')

    def test_leaves_existing_staged_work_alone(self) -> None:
        checkout = Checkout(self)
        (checkout.root / "owner-staged.txt").write_text("staged by the owner\n")
        git(checkout.root, "add", "owner-staged.txt")
        toggle.toggle(checkout.root)
        self.assertEqual(sorted(checkout.staged()), sorted(["owner-staged.txt", SETTINGS]))
        self.assertEqual(checkout.read("owner-staged.txt"), "staged by the owner\n")

    def test_refuses_unstaged_settings_edits(self) -> None:
        checkout = Checkout(self)
        dirty = checkout.read().replace('"DISABLE_ERROR_REPORTING": "1"', '"DISABLE_ERROR_REPORTING": "0"')
        (checkout.root / SETTINGS).write_text(dirty)
        with self.assertRaisesRegex(toggle.ToggleError, "unstaged"):
            toggle.toggle(checkout.root)
        self.assertEqual(checkout.read(), dirty)
        self.assertEqual(checkout.staged(), [])

    def test_refuses_an_explicit_override(self) -> None:
        for value in ('"0"', '"true"', "1"):
            with self.subTest(value=value):
                settings = '{\n  "env": {\n    "CLAUDE_CODE_EXPERIMENTAL_CODE_MODE": ' + value + '\n  }\n}\n'
                checkout = Checkout(self, settings)
                with self.assertRaisesRegex(toggle.ToggleError, "edit it by hand"):
                    toggle.toggle(checkout.root)
                self.assertEqual(checkout.read(), settings)

    def test_refuses_settings_it_cannot_edit_line_by_line(self) -> None:
        for settings, reason in (('{"env": {"A": "1"}}', "one top-level env block"),
                                 ('{\n  "model": "opus"\n}\n', "needs an env object"),
                                 ("{", "not JSON")):
            with self.subTest(settings=settings):
                checkout = Checkout(self, settings)
                with self.assertRaisesRegex(toggle.ToggleError, reason):
                    toggle.toggle(checkout.root)
                self.assertEqual(checkout.read(), settings)

    def test_status_and_cli(self) -> None:
        checkout = Checkout(self)
        self.assertEqual(toggle.main(["--status"], checkout.root), 0)
        self.assertEqual(toggle.main(["--bogus"], checkout.root), 2)
        cli = subprocess.run(["python3", "-I", str(HERE / "toggle.py"), "--bogus"], capture_output=True, text=True)
        self.assertEqual(cli.returncode, 2)
        self.assertEqual(toggle.main([], checkout.root), 0)
        self.assertTrue(toggle.enabled(checkout.read()))


class LaunchTests(unittest.TestCase):
    """The Claude harness shim passes an explicit opt-in through to the native CLI."""

    def test_shim_preserves_the_environment_opt_in(self) -> None:
        home = Path(tempfile.mkdtemp(prefix="code-mode-shim-", dir=os.environ.get("TMPDIR")))
        self.addCleanup(shutil.rmtree, home)
        bin_dir = home / ".local/bin"
        bin_dir.mkdir(parents=True)
        (bin_dir / "harness-enabled").write_text("#!/bin/sh\n[ \"$1\" = claude ]\n")
        (bin_dir / "claude").write_text(f'#!/bin/sh\nprintf "%s|%s" "${{{toggle.VARIABLE}-unset}}" "$*"\n')
        for name in ("harness-enabled", "claude"):
            (bin_dir / name).chmod(0o755)
        shim = ROOT / "dotfiles/base/.local/lib/harness-shims/claude"
        for value, expected in (("1", "1|--resume x"), (None, "unset|--resume x"), ("0", "0|--resume x")):
            with self.subTest(value=value):
                env = {"HOME": str(home), "PATH": "/usr/bin:/bin"}
                if value is not None:
                    env[toggle.VARIABLE] = value
                result = subprocess.run(["sh", str(shim), "--resume", "x"], env=env, capture_output=True, text=True)
                self.assertEqual((result.returncode, result.stdout), (0, expected), result.stderr)


if __name__ == "__main__":
    unittest.main()
