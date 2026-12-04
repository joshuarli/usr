"""Behavior of the POSIX `sync` launcher."""

from __future__ import annotations

import os
import re
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
RUNNER_CACHE = os.environ.get("BUILDLIB_CACHE") or str(
    Path(os.environ.get("XDG_CACHE_HOME") or Path.home() / ".cache") / "laputa-buildlib")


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

    def test_executor_runs_on_the_pinned_buildlib_python(self):
        home = self.tmp / "home"
        log = self.tmp / "host-python.log"
        decoy = f"#!/bin/sh\necho \"$0\" >> {log}\nexit 1\n"
        path_dir = self.tmp / "path"
        for directory in (home / ".local/bin", path_dir):
            directory.mkdir(parents=True)
            for name in ("python3", "python"):
                (directory / name).write_text(decoy)
                (directory / name).chmod(0o755)
        env = {"HOME": str(home), "PATH": f"{path_dir}:/usr/bin:/bin", "TMPDIR": str(self.tmp),
               "BUILDLIB_CACHE": RUNNER_CACHE}

        result = subprocess.run(["sh", str(ROOT / "sync"), "list"], cwd=ROOT, env=env,
                                capture_output=True, text=True)

        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("fd", result.stdout.split())
        self.assertFalse(log.exists(), "sync ran a host python3 instead of the pinned runner")


if __name__ == "__main__":
    unittest.main()
