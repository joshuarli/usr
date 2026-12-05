#!/usr/bin/env python3
from __future__ import annotations

import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
BENCH = ROOT / "tools/bench/bench.py"
WORK = ROOT / ".work/tmp"


def run(script: Path, *args: str) -> subprocess.CompletedProcess[str]:
    return subprocess.run([sys.executable, "-I", str(script), *args], capture_output=True, text=True, timeout=120)


class BenchTests(unittest.TestCase):
    def test_a_run_whose_output_fails_validation_exits_nonzero_without_timings(self):
        WORK.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(dir=WORK) as tmp:
            copy = Path(tmp)
            (copy / "tools/bench").mkdir(parents=True)
            shutil.copy2(BENCH, copy / "tools/bench/bench.py")
            shim = copy / "dotfiles/base/.local/bin/pinact"
            shim.parent.mkdir(parents=True)
            shim.write_text("print('.github/workflows/ci.yml:7: actions/checkout@v4')\n", encoding="utf-8")
            result = run(copy / "tools/bench/bench.py", "--only", "pinact-check", "--rounds", "1")
            self.assertEqual(1, result.returncode, result.stderr)
            self.assertIn("pinact-check round 1: pinact --check printed findings", result.stderr)
            self.assertNotIn("pinact-check", result.stdout)
            self.assertEqual([], os.listdir(copy / ".work/bench"))

    def test_valid_runs_report_interleaved_wall_cpu_and_rss(self):
        result = run(BENCH, "--only", "pinact-check,todo-list", "--rounds", "2", "--json")
        self.assertEqual(0, result.returncode, result.stderr)
        rows = {row["name"]: row for row in json.loads(result.stdout)["workloads"]}
        self.assertEqual({"pinact-check", "todo-list"}, set(rows))
        for row in rows.values():
            self.assertEqual(2, row["rounds"])
            self.assertLessEqual(row["wall_min_ms"], row["wall_median_ms"])
            self.assertLessEqual(row["wall_median_ms"], row["wall_max_ms"])
            self.assertGreater(row["cpu_median_ms"], 0)
            self.assertGreater(row["maxrss_mib"], 1)

    def test_work_directory_holds_the_scratch_fixture_and_is_left_empty(self):
        WORK.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(dir=WORK) as tmp:
            work = Path(tmp) / "bench"
            kept = run(BENCH, "--list", "--keep", "--work", str(work))
            self.assertEqual(0, kept.returncode, kept.stderr)
            [scratch] = os.listdir(work)
            self.assertIn(f"fixture kept: {work / scratch}", kept.stderr)
            shutil.rmtree(work / scratch)
            removed = run(BENCH, "--list", "--work", str(work))
            self.assertEqual(0, removed.returncode, removed.stderr)
            self.assertEqual([], os.listdir(work))

    def test_executor_rows_need_a_complete_xsh_runtime(self):
        WORK.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(dir=WORK) as tmp:
            runtime = Path(tmp)
            xsh = runtime / "xsh"
            xsh.write_text("#!/bin/sh\n", encoding="utf-8")
            xsh.chmod(0o755)
            self.assertEqual(2, run(BENCH, "--list", "--xsh", str(xsh)).returncode)
            self.assertEqual(2, run(BENCH, "--list", "--xsh", str(xsh), "--xsh-buildlib", str(runtime)).returncode)
            (runtime / "install.xsh").write_text("", encoding="utf-8")
            listed = run(BENCH, "--list", "--xsh", str(xsh), "--xsh-buildlib", str(runtime))
            self.assertEqual(0, listed.returncode, listed.stderr)
            names = [line.split()[0] for line in listed.stdout.splitlines()]
            self.assertIn("sync-links-fresh.python", names)
            self.assertIn("sync-links-fresh.xsh", names)
            self.assertEqual(2, run(BENCH, "--list", "--xsh", str(xsh), "--xsh-buildlib", str(runtime), "--xsh-prepared", "warm").returncode)
            for state in ("off", "miss", "hit"):
                self.assertEqual(0, run(BENCH, "--list", "--xsh", str(xsh), "--xsh-buildlib", str(runtime), "--xsh-prepared", state).returncode)
            plain = [line.split()[0] for line in run(BENCH, "--list").stdout.splitlines()]
            self.assertFalse([name for name in plain if name.endswith((".python", ".xsh"))])


if __name__ == "__main__":
    unittest.main()
