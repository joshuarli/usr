"""Differential tests of sync's pi-auth and pi-extensions tasks between Python sync and sync_pi_tasks.xsh."""

import hashlib
import os
import subprocess
import sys
import tempfile
import unittest
from collections.abc import Callable
from pathlib import Path

SOURCE = Path(__file__).resolve().parent
XSH = os.environ.get("SYNC_LINKS_XSH", "")
XSH_BUILDLIB = os.environ.get("SYNC_LINKS_XSH_BUILDLIB", "")
sys.path.insert(0, str(SOURCE))
import xsh_prepared  # noqa: E402
xsh_prepared.pin()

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


def snapshot(root: Path) -> dict[str, tuple[str, int, str]]:
    found: dict[str, tuple[str, int, str]] = {}
    for path in sorted(root.rglob("*")):
        relative = str(path.relative_to(root))
        mode = path.lstat().st_mode & 0o777
        if path.is_symlink():
            found[relative] = ("symlink", 0, os.readlink(path))
        elif path.is_dir():
            found[relative] = ("dir", mode, "")
        else:
            found[relative] = ("file", mode, hashlib.sha256(path.read_bytes()).hexdigest())
    return found


@unittest.skipUnless(XSH and XSH_BUILDLIB, "SYNC_LINKS_XSH and SYNC_LINKS_XSH_BUILDLIB select the XSH runtime")
class PiTaskTests(unittest.TestCase):
    maxDiff = None

    def setUp(self) -> None:
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.base = Path(temp.name).resolve()
        self.lanes = {lane: self.base / lane for lane in ("python", "xsh")}
        for lane in self.lanes.values():
            (lane / "home").mkdir(parents=True)
            (lane / "usr/dotfiles/base/.pi/agent").mkdir(parents=True)
        self.extra: dict[str, str] = {}

    def each(self, change: Callable[[Path], object]) -> None:
        for lane in self.lanes.values():
            change(lane)

    def write(self, relative: str, data: bytes | str) -> None:
        def change(lane: Path) -> None:
            path = lane / relative
            path.parent.mkdir(parents=True, exist_ok=True)
            if isinstance(data, bytes):
                path.write_bytes(data)
            else:
                path.write_text(data, encoding="utf-8")

        self.each(change)

    def step(self, task: str, action: str) -> str:
        outputs = []
        for name, lane in self.lanes.items():
            env = {key: value for key, value in os.environ.items()
                   if not key.startswith(("XDG_", "PI_CODING_AGENT_DIR"))}
            env.update(HOME=str(lane / "home"), TMPDIR=str(self.base))
            env.update({key: value.replace("<LANE>", str(lane)) for key, value in self.extra.items()})
            root = str(lane / "usr")
            if name == "python":
                argv = [sys.executable, "-s", "-c", PYTHON_RUNNER, str(SOURCE), root, task, action]
            else:
                env["XSH_MODULE_PATH"] = f"{XSH_BUILDLIB}:{SOURCE}"
                argv = [XSH, str(SOURCE / "test_pi_tasks_driver.xsh"), "--", root, task, action]
            result = subprocess.run(argv, env=env, capture_output=True, encoding="utf-8", timeout=60, check=False)
            self.assertEqual(result.returncode, 0, result.stderr)
            outputs.append(result.stdout.replace(str(lane), "<LANE>"))
        self.assertEqual(outputs[0], outputs[1])
        self.assertEqual(snapshot(self.lanes["python"]), snapshot(self.lanes["xsh"]))
        return outputs[0].strip()

    def test_auth_seeds_a_missing_file_and_reports_current(self) -> None:
        self.assertEqual(self.step("auth", "status"), "false false Pi credential file missing the opencode-go provider")
        self.assertEqual(self.step("auth", "apply"), "ok")
        self.assertEqual(self.step("auth", "status"), "true false opencode-go provider configured")
        self.assertEqual((self.lanes["xsh"] / "home/.pi/agent/auth.json").stat().st_mode & 0o777, 0o600)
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
        self.assertTrue((self.lanes["xsh"] / "agent/auth.json").is_file())
        self.extra["PI_CODING_AGENT_DIR"] = "relative/agent"
        self.assertEqual(self.step("auth", "apply"), "ok")
        self.assertTrue((self.lanes["xsh"] / "home/.pi/agent/auth.json").is_file())

    def test_auth_refuses_symlinked_and_unreadable_files(self) -> None:
        self.each(lambda lane: (lane / "home/.pi/agent").mkdir(parents=True))
        self.each(lambda lane: (lane / "home/.pi/agent/auth.json").symlink_to("elsewhere.json"))
        self.assertEqual(self.step("auth", "status"), "false true refusing to manage a symlinked Pi credential file")
        self.assertIn("refusing to manage a symlinked Pi credential file", self.step("auth", "apply"))
        self.each(lambda lane: (lane / "home/.pi/agent/auth.json").unlink())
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
        self.each(lambda lane: (lane / "home/.pi/agent/auth.json").unlink())
        self.each(lambda lane: (lane / "home/.pi/agent/auth.json").mkdir())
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


if __name__ == "__main__":
    unittest.main()
