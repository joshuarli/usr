#!/usr/bin/env python3
"""Offline interactive launcher boundaries, with fake vault and Node processes."""
import json
import os
from pathlib import Path
import runpy
import select
import signal
import subprocess
import sys
import unittest

ROOT = Path(os.environ.get("PI_CODEX_API_SOURCE_ROOT", Path(__file__).resolve().parents[1])).resolve()
BASE = runpy.run_path(str(Path(__file__).with_name("pi-codex-api-test.py")))
LAUNCHER = ROOT / "dotfiles/base/.local/bin/pi-codex-api-interactive"
NODE = r'''import json, os, signal, sys
from pathlib import Path
assert "OPENAI_API_KEY" not in os.environ
assert "CODEX_API_KEY" not in os.environ
assert "NODE_OPTIONS" not in os.environ
if "--check" in sys.argv:
    assert "PI_CODEX_API_KEY_FD" not in os.environ
    if os.environ.get("FIXTURE_PREFLIGHT") == "fail":
        print("fixture guard rejected", file=sys.stderr); sys.exit(1)
    print(json.dumps({"type":"pi_api.ready"})); sys.exit(0)
options = json.loads(sys.argv[5])
if options.get("listModels"):
    assert "PI_CODEX_API_KEY_FD" not in os.environ
    print("openai/gpt-6.2-sol"); sys.exit(0)
fd = int(os.environ.pop("PI_CODEX_API_KEY_FD"))
with os.fdopen(fd, "rb") as pipe: key = pipe.read().decode()
assert key == "sk-fixture-vault-key-not-real"
assert key not in json.dumps(dict(os.environ))
Path(os.environ["FIXTURE_CAPTURE"]).write_text(json.dumps({"argv":sys.argv[1:], "env":dict(os.environ), "options":options}))
if os.environ.get("FIXTURE_WAIT"):
    print("ready", flush=True)
    signal.pause()
sys.exit(int(os.environ.get("FIXTURE_EXIT", "0")))
'''

class InteractiveLauncher(unittest.TestCase):
    repo: Path
    env: dict[str, str]
    stub = BASE["Launcher"].stub

    def run_cli(self, *args: str) -> subprocess.CompletedProcess[str]:
        return subprocess.run([sys.executable, "-I", str(LAUNCHER), *args], cwd=self.repo,
                              env=self.env, capture_output=True, text=True, timeout=45)

    def setUp(self) -> None:
        BASE["Launcher"].setUp(self)
        self.stub("node", NODE)

    def test_print_credential_pipe_and_failure_status(self) -> None:
        self.env["FIXTURE_EXIT"] = "7"
        result = self.run_cli("--print", "fixture prompt")
        self.assertEqual(result.returncode, 7, result.stderr)
        capture = json.loads(Path(self.env["FIXTURE_CAPTURE"]).read_text())
        self.assertEqual(capture["options"]["prompt"], "fixture prompt")
        self.assertTrue(capture["options"]["print"])
        self.assertNotIn(BASE["SECRET"], json.dumps(capture))
        self.assertEqual(json.loads(Path(self.env["FIXTURE_VAULT_CALL"]).read_text()), ["get", "CODEX_API_KEY"])
        self.assertFalse(Path(capture["argv"][2]).exists())
        self.assertTrue(Path(capture["argv"][3]).is_dir())

    def test_preflight_failure_and_list_models_never_unlock(self) -> None:
        self.env["FIXTURE_PREFLIGHT"] = "fail"
        result = self.run_cli("--print", "fixture")
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertFalse(Path(self.env["FIXTURE_VAULT_CALL"]).exists())
        self.env.pop("FIXTURE_PREFLIGHT")
        result = self.run_cli("--list-models")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("openai/gpt-6.2-sol", result.stdout)
        self.assertFalse(Path(self.env["FIXTURE_VAULT_CALL"]).exists())

    def test_pipes_rejected_and_invalid_options_do_not_unlock(self) -> None:
        for args in ((), ("--print",), ("--print", "--resume", "fixture"), ("--model", "x", "--bad"),
                     ("--list-models", "--list-models"), ("--model=a", "--model", "b")):
            result = self.run_cli(*args)
            self.assertEqual(result.returncode, 2, result.stderr)
        self.assertFalse(Path(self.env["FIXTURE_VAULT_CALL"]).exists())

    def test_sigint_cleans_profile_and_retains_signal_death(self) -> None:
        self.env["FIXTURE_WAIT"] = "1"
        with subprocess.Popen([sys.executable, "-I", str(LAUNCHER), "--print", "fixture"],
                              cwd=self.repo, env=self.env, stdin=subprocess.DEVNULL,
                              stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True) as child:
            try:
                assert child.stdout is not None
                self.assertTrue(select.select([child.stdout], [], [], 10)[0], "child did not start")
                self.assertEqual(child.stdout.readline().strip(), "ready")
                child.send_signal(signal.SIGINT)
                output, errors = child.communicate(timeout=10)
                self.assertEqual(child.returncode, -signal.SIGINT, errors)
                self.assertIn("interrupted", errors)
                self.assertNotIn(BASE["SECRET"], output + errors)
                capture = json.loads(Path(self.env["FIXTURE_CAPTURE"]).read_text())
                self.assertFalse(Path(capture["argv"][2]).exists())
            finally:
                if child.poll() is None:
                    child.kill()
                    child.wait()

    def test_help_and_version_are_offline_and_do_not_unlock(self) -> None:
        result = self.run_cli("--help")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("Maintained by Joshua Li: https://github.com/joshuarli/usr", result.stdout)
        self.assertIn("OS INT/TERM/HUP/QUIT", result.stdout)
        result = self.run_cli("--version")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertRegex(result.stdout, r"Pi 1\.8\.0; pi-build [0-9a-f]{40}")
        self.assertNotIn("Maintained by", result.stdout)
        self.assertFalse(Path(self.env["FIXTURE_VAULT_CALL"]).exists())

if __name__ == "__main__":
    unittest.main()
