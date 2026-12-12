"""Behavior of the POSIX `sync` launcher."""

from __future__ import annotations

import os
import re
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools/sync"))
import xsh_prepared  # noqa: E402

XSH, XSH_BUILDLIB = xsh_prepared.runtime()


class LauncherTests(unittest.TestCase):
    def setUp(self):
        base = ROOT / ".work/tmp"
        base.mkdir(parents=True, exist_ok=True)
        self.tmp = Path(tempfile.mkdtemp(dir=base))
        self.addCleanup(shutil.rmtree, self.tmp)

    def test_help_reference_and_command_pages_are_side_effect_free(self):
        home = self.tmp / "home"
        home.mkdir()
        env = {"HOME": str(home), "TMPDIR": str(self.tmp), "PATH": "/usr/bin:/bin"}
        commands = ["apply", "plan", "doctor", "links", "tools", "bridge", "list",
                    "launchers", "uninstall", "check", "check docs", "check-parallel",
                    "layers", "hosts", "hosts pull", "hosts plan", "hosts doctor", "hosts apply"]
        reference = None
        for args in (["-h"], ["--help"], ["help"],
                     *([*command.split(), flag] for command in commands for flag in ("-h", "--help"))):
            with self.subTest(args=args):
                result = subprocess.run(["sh", str(ROOT / "sync"), *args], cwd=ROOT, env=env,
                                        capture_output=True, text=True)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(result.stderr, "")
                if reference is None:
                    reference = result.stdout
                self.assertEqual(result.stdout, reference)
        for command in commands:
            self.assertIn("sh sync " + command, reference)
        for option in ("--all", "--show-all", "--json", "--plan", "--changed", "--base REV", "--check"):
            self.assertIn(option, reference)
        examples = reference.split("Examples:\n", 1)[1].splitlines()
        self.assertTrue(examples)
        self.assertTrue(all(line.startswith("  sh sync ") for line in examples))
        documented = reference.split("Examples:\n", 1)[0]
        for example in examples:
            for option in re.findall(r"(?<!\S)--[\w-]+", example):
                self.assertIn(option, documented)
        self.assertEqual(list(home.iterdir()), [])

    @unittest.skipUnless(XSH, xsh_prepared.unavailable())
    @unittest.skipIf(any(map(os.environ.get, xsh_prepared.OVERRIDE)), "the launcher runs the pinned runtime, not SYNC_LINKS_XSH")
    def test_default_runs_xsh_and_spawns_no_python(self):
        home = self.tmp / "home"
        log = self.tmp / "host-python.log"
        decoy = f"#!/bin/sh\necho \"$0\" >> {log}\nexit 1\n"
        path_dir = self.tmp / "path"
        for directory in (home / ".local/bin", path_dir):
            directory.mkdir(parents=True)
            for name in ("python3", "python"):
                (directory / name).write_text(decoy)
                (directory / name).chmod(0o755)
        cache = self.tmp / "xsh-cache"
        cache.mkdir()
        shutil.copy2(XSH, cache / Path(XSH).name)
        shutil.copytree(XSH_BUILDLIB, cache / Path(XSH_BUILDLIB).name)
        env = xsh_prepared.environment(self.tmp, home=home, path=[path_dir], SYNC_XSH_CACHE=str(cache),
                                       BUILDLIB_CACHE=str(self.tmp / "forbidden-python-cache"))

        result = subprocess.run(["sh", str(ROOT / "sync"), "list"], cwd=ROOT, env=env,
                                capture_output=True, text=True)

        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("fd", result.stdout.split())
        self.assertFalse(log.exists(), "sync ran a host python3")
        self.assertFalse((self.tmp / "forbidden-python-cache").exists(), "sync bootstrapped the buildlib Python")

    def test_a_nonempty_executor_selector_exits_2(self):
        home = self.tmp / "home"
        home.mkdir()
        for selector in ("python", "xsh", "fast"):
            with self.subTest(selector):
                result = subprocess.run(["sh", str(ROOT / "sync"), "list"], cwd=ROOT, capture_output=True, text=True,
                                        env={"HOME": str(home), "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "SYNC_EXECUTOR": selector})
                self.assertEqual(result.returncode, 2, result.stderr)
                self.assertEqual(result.stdout, "")
                self.assertEqual(result.stderr, "sync: SYNC_EXECUTOR is retired: XSH is the only sync executor\n")
        self.assertEqual(list(home.iterdir()), [])

    def test_a_relative_host_root_exits_2_before_any_executor_starts(self):
        home = self.tmp / "home"
        home.mkdir()
        result = subprocess.run(["sh", str(ROOT / "sync"), "plan"], cwd=ROOT, capture_output=True, text=True,
                                env={"HOME": str(home), "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "SYNC_HOST_ROOT": "host-root"})
        self.assertEqual((result.returncode, result.stdout, result.stderr),
                         (2, "", "sync: set SYNC_HOST_ROOT to an absolute path\n"))
        self.assertEqual(list(home.iterdir()), [])

    def test_developer_runners_stay_on_the_buildlib_python(self):
        checkout = self.tmp / "checkout"
        (checkout / "bootstrap").mkdir(parents=True)
        (self.tmp / "bin").mkdir()
        shutil.copy2(ROOT / "sync", checkout / "sync")
        log = self.tmp / "calls.log"
        for path in (checkout / "bootstrap/buildlib-run", self.tmp / "bin/uvx"):
            path.write_text(f'#!/bin/sh\nprintf "%s\\n" "{path.name} $*" >> {log}\nexit 0\n')
            path.chmod(0o755)
        env = {"HOME": str(self.tmp), "PATH": f"{self.tmp / 'bin'}:/usr/bin:/bin:/usr/sbin:/sbin"}
        for args in (["check"], ["check", "docs", "--check"], ["check", "--plan", "--base", "HEAD"], ["check-parallel"]):
            with self.subTest(args=args):
                result = subprocess.run(["sh", str(checkout / "sync"), *args], cwd=ROOT, env=env, capture_output=True, text=True)
                self.assertEqual((result.returncode, result.stderr), (0, ""))
        self.assertEqual(log.read_text().splitlines(), [
            f"buildlib-run -- -P -s {checkout}/tools/sync/checks.py",
            f"buildlib-run -- -P -s {checkout}/tools/sync/checks.py docs --check",
            f"buildlib-run -- -P -s {checkout}/tools/sync/checks.py --plan --base HEAD",
            "uvx --python 3.15 --with joshuarli-pytest-parallel==0.4.0 pytest tools dotfiles host/macos",
        ])


if __name__ == "__main__":
    unittest.main()
