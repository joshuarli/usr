#!/usr/bin/env python3
"""The shell shims pass the shell check, and the check rejects shims that change what a tool call sees."""
from __future__ import annotations

import importlib.util
import os
import shutil
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("shell", os.path.join(HERE, "shell.py"))
assert spec and spec.loader
shell = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = shell
spec.loader.exec_module(shell)

EXEC = 'exec "$real" "$@"'
MUTANTS = {
    "drops-first-argv": "shift; " + EXEC,
    "drops-trailing-argv": 'exec "$real" "$1" "$2"',
    "status-always-zero": '"$real" "$@"; exit 0',
    "status-failure-flattened": '"$real" "$@"; s=$?; [ "$s" -eq 42 ] && s=1; exit "$s"',
    "wrong-cwd": "cd /; " + EXEC,
    "drops-env": 'exec /usr/bin/env -i HOME="$HOME" PATH="$PATH" "$real" "$@"',
    "ignores-term": "trap '' TERM; " + EXEC,
}


class ShellCheckTests(unittest.TestCase):
    def mutated(self, name: str, replacement: str) -> dict[str, str]:
        scratch = os.path.join(shell.WORK, "mutants")
        os.makedirs(scratch, exist_ok=True)
        directory = tempfile.mkdtemp(prefix=f"{name}-", dir=scratch)
        self.addCleanup(shutil.rmtree, directory, True)
        shims: dict[str, str] = {}
        for chain, source in shell.SHIM_SOURCES.items():
            with open(source, encoding="utf-8") as handle:
                text = handle.read()
            self.assertEqual(text.count(EXEC), 1, f"{chain} shim ends in one {EXEC}")
            target = os.path.join(directory, chain)
            with open(target, "w", encoding="utf-8") as handle:
                handle.write(text.replace(EXEC, replacement))
            os.chmod(target, 0o755)
            shims[chain] = target
        return shims

    def test_shims_conform(self):
        report = shell.run_check()
        self.assertEqual([], [f"{f.case}: {f.reason}" for f in report.failures])
        self.assertIn("sh", report.chains)
        self.assertIn("bash-no-bash", report.chains)

    def test_broken_shims_are_rejected(self):
        for name, replacement in MUTANTS.items():
            with self.subTest(mutant=name):
                shims = self.mutated(name, replacement)
                report = shell.run_check(shims, only=("sh",))
                self.assertTrue(report.failures, f"mutant {name} passed the check")


if __name__ == "__main__":
    unittest.main()
