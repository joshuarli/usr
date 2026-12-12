"""sync_pi_tasks.xsh pi-auth and pi-extensions tasks, replayed against fixtures recorded from Python sync."""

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

PYTHON_RUNNER = """
import os
import sys
from pathlib import Path
sys.path.insert(0, sys.argv[1])
import main
import pi_auth
root, task, action = Path(sys.argv[2]), sys.argv[3], sys.argv[4]
home = Path(os.environ["HOME"])
ctx = main.Context(root, home, "darwin", "desktop", dict(os.environ))
try:
    if task == "auth":
        result = pi_auth.status(home, ctx.env) if action == "status" else pi_auth.apply(home, ctx.env)
    else:
        result = main.pi_extensions_status(ctx) if action == "status" else main.pi_extensions_apply(ctx)
    if action == "status":
        print(f"{str(result.current).lower()} {str(result.conflict).lower()} {result.detail}")
    else:
        print("ok")
except Exception as exc:
    print(f"error: {type(exc).__name__}: {exc}")
"""

PRIOR = '{\n  "zeta": {"type": "oauth", "note": "caf\\u00e9 \\u2603"},\n  "alpha": [1, 2.50, 1e400],\n  "zeta": 3\n}\n'


@unittest.skipUnless(XSH, xsh_prepared.unavailable())
class PiTaskTests(unittest.TestCase):
    maxDiff = None

    def setUp(self) -> None:
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.base = Path(temp.name).resolve()
        self.lane = self.base / "lane"
        (self.lane / "home").mkdir(parents=True)
        (self.lane / "usr/dotfiles/base/.pi/agent").mkdir(parents=True)
        self.extra: dict[str, str] = {}
        self.fixture = xsh_prepared.Fixture(self, self.base)

    def write(self, relative: str, data: bytes | str) -> None:
        path = self.lane / relative
        path.parent.mkdir(parents=True, exist_ok=True)
        if isinstance(data, bytes):
            path.write_bytes(data)
        else:
            path.write_text(data, encoding="utf-8")

    def step(self, task: str, action: str) -> str:
        env = xsh_prepared.environment(self.base, {key: value.replace("<LANE>", str(self.lane)) for key, value in self.extra.items()},
                                       home=self.lane / "home", PYTHONPATH=xsh_prepared.python_path())
        root = str(self.lane / "usr")
        if self.fixture.executor == "python":
            argv = [sys.executable, "-s", "-c", PYTHON_RUNNER, str(SOURCE), root, task, action]
        else:
            env["XSH_MODULE_PATH"] = f"{XSH_BUILDLIB}:{SOURCE}"
            argv = [XSH, str(SOURCE / "test_pi_tasks_driver.xsh"), "--", root, task, action]
        xsh_prepared.verify(env, self.base)
        result = subprocess.run(argv, env=env, capture_output=True, encoding="utf-8", timeout=60, check=False)
        self.assertEqual(result.returncode, 0, result.stderr)
        output = result.stdout.replace(str(self.lane), "<LANE>")
        self.fixture.check({"stdout": output, "tree": xsh_prepared.tree(self.lane, self.base)})
        return output.strip()

    def test_auth_seeds_a_missing_file_and_reports_current(self) -> None:
        self.assertEqual(self.step("auth", "status"), "false false Pi credential file missing the opencode-go provider")
        self.assertEqual(self.step("auth", "apply"), "ok")
        self.assertEqual(self.step("auth", "status"), "true false opencode-go provider configured")
        self.assertEqual((self.lane / "home/.pi/agent/auth.json").stat().st_mode & 0o777, 0o600)
        self.assertEqual(self.step("auth", "apply"), "ok")

    def test_auth_preserves_existing_entries_order_and_values(self) -> None:
        self.write("home/.pi/agent/auth.json", PRIOR)
        self.assertEqual(self.step("auth", "apply"), "ok")
        self.assertEqual(self.step("auth", "status"), "true false opencode-go provider configured")
        self.write("home/.pi/agent/auth.json", '{"opencode-go": {"type": "custom"}}')
        self.assertEqual(self.step("auth", "apply"), "ok")

    def test_auth_honours_an_absolute_agent_directory_only(self) -> None:
        self.extra["PI_CODING_AGENT_DIR"] = "<LANE>/agent"
        self.assertEqual(self.step("auth", "apply"), "ok")
        self.assertTrue((self.lane / "agent/auth.json").is_file())
        self.extra["PI_CODING_AGENT_DIR"] = "relative/agent"
        self.assertEqual(self.step("auth", "apply"), "ok")
        self.assertTrue((self.lane / "home/.pi/agent/auth.json").is_file())

    def test_auth_refuses_symlinked_and_unreadable_files(self) -> None:
        (self.lane / "home/.pi/agent").mkdir(parents=True)
        (self.lane / "home/.pi/agent/auth.json").symlink_to("elsewhere.json")
        self.assertEqual(self.step("auth", "status"), "false true refusing to manage a symlinked Pi credential file")
        self.assertIn("refusing to manage a symlinked Pi credential file", self.step("auth", "apply"))
        (self.lane / "home/.pi/agent/auth.json").unlink()
        cases: tuple[bytes | str, ...] = (
            "[]", "", "{", '{"a": 1,}', '{"a" 1}', '{"a": tru}', "{} x", "\ufeff{}", b"\xff{}", b'{"a": "\xc3"}',
            b'{"a": "\xe0\x80"}', b'{"a": "\xc0\x80"}', b'\x80{}', b'{"a": "\xed\xa0\x80"}', b'{"a": "\xf0\x9f\x98', '{"a": "\x01"}',
            "{\n  \"a\": [1,\n 2,]\n}",
        )
        for data in cases:
            self.write("home/.pi/agent/auth.json", data)
            status = self.step("auth", "status")
            self.assertTrue(status.startswith("false true unreadable Pi credential file: "), status)
            self.assertIn("refusing to rewrite unreadable Pi credential file", self.step("auth", "apply"))
        self.write("home/.pi/agent/auth.json", "{}" + " " * 1_000_001)
        self.assertEqual(self.step("auth", "status"),
                         "false true unreadable Pi credential file: file too large to be a Pi credential file")
        (self.lane / "home/.pi/agent/auth.json").unlink()
        (self.lane / "home/.pi/agent/auth.json").mkdir()
        self.assertIn("Is a directory", self.step("auth", "status"))

    def test_extensions_require_an_empty_package_list(self) -> None:
        settings = "usr/dotfiles/base/.pi/agent/settings.json"
        self.assertIn("No such file or directory", self.step("extensions", "status"))
        self.assertIn("FileNotFoundError", self.step("extensions", "apply"))
        cases = (
            ('{"packages": []}', "true false Pi extensions are bundled locally (no npm)", "ok"),
            ('{"other": 1}', "false true Invalid Pi package profile: Pi packages must be an array",
             "error: ValueError: Pi packages must be an array"),
            ('{"packages": {}}', "false true Invalid Pi package profile: Pi packages must be an array",
             "error: ValueError: Pi packages must be an array"),
            ('{"packages": ["npm:x"]}',
             "false true Invalid Pi package profile: Pi npm/git/package installs are forbidden by offline usr runtime",
             "error: ValueError: Pi npm/git/package installs are forbidden by offline usr runtime"),
            ('{"packages": [], "packages": [1]}',
             "false true Invalid Pi package profile: Pi npm/git/package installs are forbidden by offline usr runtime",
             "error: ValueError: Pi npm/git/package installs are forbidden by offline usr runtime"),
            ("{", "false true Invalid Pi package profile: Expecting property name enclosed in double quotes: "
             "line 1 column 2 (char 1)",
             "error: JSONDecodeError: Expecting property name enclosed in double quotes: line 1 column 2 (char 1)"),
        )
        for text, status, applied in cases:
            self.write(settings, text)
            self.assertEqual(self.step("extensions", "status"), status)
            self.assertEqual(self.step("extensions", "apply"), applied)

    @unittest.skipIf(xsh_prepared.recording(), "replays a recorded fixture")
    def test_a_corrupted_fixture_fails_the_replay(self) -> None:
        source = xsh_prepared.FIXTURES / self.fixture.module / "PiTaskTests.test_auth_seeds_a_missing_file_and_reports_current.json"
        recorded = json.loads(source.read_text())[0]
        directory = self.base / "corrupted"
        directory.mkdir()

        def replays(observation: object) -> None:
            (directory / self.fixture.path.name).write_text(json.dumps([observation]))
            self.fixture = xsh_prepared.Fixture(self, self.base, directory)
            self.step("auth", "status")

        replays(recorded)
        first = next(iter(recorded["tree"]))
        for corrupted in ({**recorded, "stdout": recorded["stdout"] + "x"},
                          {**recorded, "tree": {**recorded["tree"], "extra": "dir 755"}},
                          {**recorded, "tree": {name: entry for name, entry in recorded["tree"].items() if name != first}},
                          {**recorded, "tree": {**recorded["tree"], first: recorded["tree"][first] + "0"}}):
            with self.assertRaises(self.failureException):
                replays(corrupted)


if __name__ == "__main__":
    unittest.main()
