import importlib.util
import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

PROBE = Path(__file__).resolve().parent / "probe.py"


class PiCheckTests(unittest.TestCase):
    def run_probe(self, *args: str, runtime: Path | None = None) -> subprocess.CompletedProcess[str]:
        env = dict(os.environ)
        if runtime is not None:
            env["USR_PI_RUNTIME_DIR"] = str(runtime)
        return subprocess.run([sys.executable, "-I", str(PROBE), *args], capture_output=True, text=True, env=env, timeout=120)

    def runtime(self) -> Path:
        root = Path(tempfile.mkdtemp(prefix="code-mode-probe-", dir=os.environ.get("TMPDIR")))
        self.addCleanup(shutil.rmtree, root)
        return root

    def test_pi_must_be_the_only_flag(self) -> None:
        for flags in (["--pi", "--toggle"], ["--pi", "--all"], ["--pi", "--claude"]):
            with self.subTest(flags=flags):
                self.assertEqual(self.run_probe("check", *flags).returncode, 2)

    def test_missing_runtime_is_gated_not_passed(self) -> None:
        result = self.run_probe("check", "--pi", runtime=self.runtime())
        self.assertEqual(result.returncode, 3, result.stderr)
        self.assertIn("pi-codemode", json.loads(result.stdout)["gate"])

    @unittest.skipIf(shutil.which("node") is None, "node is required")
    def test_runtime_without_the_sdk_fails(self) -> None:
        runtime = self.runtime()
        (runtime / "node_modules/@earendil-works/pi-codemode").mkdir(parents=True)
        result = self.run_probe("check", "--pi", runtime=runtime)
        self.assertEqual(result.returncode, 1, result.stdout)
        report = json.loads(result.stdout)
        self.assertEqual(report["runtime"], str(runtime))
        self.assertIn("pi-coding-agent", report["detail"])


class BoundedRunTests(unittest.TestCase):
    def test_timeout_lets_the_test_clean_up_before_it_is_killed(self) -> None:
        spec = importlib.util.spec_from_file_location("probe", PROBE)
        assert spec is not None and spec.loader is not None
        probe = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(probe)
        root = Path(tempfile.mkdtemp(prefix="code-mode-bounded-", dir=os.environ.get("TMPDIR")))
        self.addCleanup(shutil.rmtree, root)
        marker = root / "cleaned"
        script = f'trap "touch {marker}; exit 0" TERM; sleep 30 & wait'
        self.assertIsNone(probe.run_bounded(["sh", "-c", script], dict(os.environ), 1))
        self.assertTrue(marker.exists())
        finished = probe.run_bounded(["sh", "-c", "echo ok"], dict(os.environ), 10)
        assert finished is not None
        self.assertEqual((finished.returncode, finished.stdout), (0, "ok\n"))


if __name__ == "__main__":
    unittest.main()
