"""sync_auth.xsh login probes on a disposable home with fake harness CLIs, replayed against fixtures recorded from Python's auth.login_lines."""

import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

SOURCE = Path(__file__).resolve().parent
sys.path.insert(0, str(SOURCE))
import xsh_prepared  # noqa: E402
XSH, XSH_BUILDLIB = xsh_prepared.runtime()


@unittest.skipUnless(XSH, xsh_prepared.unavailable())
class LoginProbeTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name).resolve()
        self.home = self.root / "home"
        (self.home / ".local/bin").mkdir(parents=True)
        switches = json.loads((SOURCE.parents[1] / "harnesses.json").read_text())
        self.switches = dict.fromkeys(switches, True)
        self.env = xsh_prepared.environment(self.root, home=self.home)
        self.fixture = xsh_prepared.Fixture(self, self.root)

    def cli(self, name: str, body: str) -> None:
        path = self.home / ".local/bin" / name
        path.write_text("#!/bin/sh\n" + body)
        path.chmod(0o755)

    def compare(self):
        (self.root / "harnesses.json").write_text(json.dumps(self.switches))
        if self.fixture.executor == "python":
            import auth
            lines = [[line.name, line.state, line.detail] for line in auth.login_lines(self.home, self.env, switches=self.switches)]
        else:
            result = subprocess.run([XSH, str(SOURCE / "test_auth_driver.xsh"), "--", str(self.home), str(self.root)],
                                    env=xsh_prepared.environment(self.root, home=self.home, XSH_MODULE_PATH=f"{XSH_BUILDLIB}:{SOURCE}"), text=True,
                                    capture_output=True, timeout=60, check=False)
            self.assertEqual(result.returncode, 0, result.stderr)
            lines = [[line["name"], line["state"], line["detail"]] for line in json.loads(result.stdout)]
        self.fixture.check(lines)
        return lines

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

    @unittest.skipIf(xsh_prepared.recording(), "replays a recorded fixture")
    def test_a_corrupted_fixture_fails_the_replay(self):
        source = xsh_prepared.FIXTURES / self.fixture.module / "LoginProbeTests.test_disabled_and_missing_harnesses_are_skipped.json"
        recorded = json.loads(source.read_text())
        self.cli("codex", "exit 0\n")
        self.cli("claude", "exit 0\n")
        self.switches["codex"] = False
        directory = self.root / "corrupted"
        directory.mkdir()

        def replays(observation):
            (directory / self.fixture.path.name).write_text(json.dumps([observation]))
            self.fixture = xsh_prepared.Fixture(self, self.root, directory)
            self.compare()

        replays(recorded[0])
        for corrupted in ([], [["auth:claude", "login", recorded[0][0][2]]], [*recorded[0], ["auth:codex", "current", ""]],
                          [[recorded[0][0][0], recorded[0][0][1], recorded[0][0][2] + "x"]]):
            with self.assertRaises(self.failureException):
                replays(corrupted)


if __name__ == "__main__":
    unittest.main()
