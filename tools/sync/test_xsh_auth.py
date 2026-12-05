"""sync_auth.xsh login probes against Python's auth.login_lines on a disposable home with fake harness CLIs."""

import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

SOURCE = Path(__file__).resolve().parent
sys.path.insert(0, str(SOURCE))
XSH = os.environ.get("SYNC_LINKS_XSH", "")
XSH_BUILDLIB = os.environ.get("SYNC_LINKS_XSH_BUILDLIB", "")
import xsh_prepared  # noqa: E402
xsh_prepared.pin()


@unittest.skipUnless(XSH and XSH_BUILDLIB, "set SYNC_LINKS_XSH and SYNC_LINKS_XSH_BUILDLIB to test the XSH executor")
class LoginProbeTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name).resolve()
        self.home = self.root / "home"
        (self.home / ".local/bin").mkdir(parents=True)
        switches = json.loads((SOURCE.parents[1] / "harnesses.json").read_text())
        self.switches = dict.fromkeys(switches, True)
        self.env = {key: value for key, value in os.environ.items()
                    if key not in {"META_API_KEY", "PI_CODING_AGENT_DIR", "XDG_CONFIG_HOME", "XDG_DATA_HOME"}}

    def cli(self, name: str, body: str) -> None:
        path = self.home / ".local/bin" / name
        path.write_text("#!/bin/sh\n" + body)
        path.chmod(0o755)

    def compare(self):
        import auth
        python = [[line.name, line.state, line.detail] for line in auth.login_lines(self.home, self.env, switches=self.switches)]
        (self.root / "harnesses.json").write_text(json.dumps(self.switches))
        result = subprocess.run([XSH, str(SOURCE / "test_auth_driver.xsh"), "--", str(self.home), str(self.root)],
                                env=dict(self.env, XSH_MODULE_PATH=f"{XSH_BUILDLIB}:{SOURCE}"), text=True,
                                capture_output=True, timeout=60, check=False)
        self.assertEqual(result.returncode, 0, result.stderr)
        xsh = [[line["name"], line["state"], line["detail"]] for line in json.loads(result.stdout)]
        self.assertEqual(xsh, python)
        return python

    def test_signed_in_harnesses(self):
        self.cli("codex", "exit 0\n")
        self.cli("claude", 'printf \'{"loggedIn": true}\'\n')
        self.cli("opencode", "echo '2 credentials stored'\n")
        self.cli("agy", "exit 0\n")
        self.cli("fx", 'printf \'{"auth": " oauth "}\'\n')
        for name in ("devin", "cmd", "pi", "muse"):
            self.cli(name, "exit 0\n")
        (self.home / ".local/share/devin").mkdir(parents=True)
        (self.home / ".local/share/devin/credentials.toml").write_text("x")
        (self.home / ".commandcode").mkdir()
        (self.home / ".commandcode/auth.json").write_text('{"apiKey": " k "}')
        (self.home / ".pi/agent").mkdir(parents=True)
        (self.home / ".pi/agent/auth.json").write_text('{"p": 1}')
        (self.home / ".config/muse").mkdir(parents=True)
        (self.home / ".config/muse/auth.json").write_text('{"providers": ["meta"]}')
        lines = self.compare()
        self.assertEqual([line[1] for line in lines], ["current"] * 9)
        self.assertIn(["auth:fx", "current", "signed in (oauth)"], lines)

    def test_signed_out_and_unknown_answers(self):
        self.cli("codex", "echo 'Not logged in' >&2; exit 1\n")
        self.cli("claude", 'printf \'{"loggedIn": false}\'; exit 1\n')
        self.cli("opencode", "echo 'No authenticated integrations'\n")
        self.cli("agy", "echo 'Please sign in'; exit 2\n")
        self.cli("fx", 'printf \'{"auth": "missing"}\'\n')
        for name in ("devin", "cmd", "pi", "muse"):
            self.cli(name, "exit 0\n")
        (self.home / ".commandcode").mkdir()
        (self.home / ".commandcode/auth.json").write_text('{"apiKey": "  "}')
        (self.home / ".pi/agent").mkdir(parents=True)
        (self.home / ".pi/agent/auth.json").write_text("[1]")
        self.assertEqual([line[1] for line in self.compare()], ["login"] * 9)
        for name in ("codex", "claude", "opencode", "agy", "fx"):
            self.cli(name, "echo garbage; exit 3\n")
        self.assertEqual([line[1] for line in self.compare()], ["login"] * 9)

    def test_disabled_and_missing_harnesses_are_skipped(self):
        self.cli("codex", "exit 0\n")
        self.cli("claude", "exit 0\n")
        self.switches["codex"] = False
        self.assertEqual([line[0] for line in self.compare()], ["auth:claude"])
        self.switches["claude"] = False
        self.assertEqual(self.compare(), [])


if __name__ == "__main__":
    unittest.main()
