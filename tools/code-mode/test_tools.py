"""The `todo` CLI pilot: a record one call returns feeds the next call without retyping."""

import json
import os
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
TODO = ROOT / "dotfiles/base/.local/bin/todo"
TICKET = {"priority": "P3", "title": "Probe", "area": "x", "where": "a.py", "problem": "p",
          "recommendation": "r", "fix_with": "f", "effort": "S"}


class TodoJourneyTests(unittest.TestCase):
    def setUp(self) -> None:
        self.root = Path(tempfile.mkdtemp(prefix="code-mode-todo-", dir=os.environ.get("TMPDIR")))
        self.addCleanup(shutil.rmtree, self.root)
        (self.root / "TODO.md").write_text("Prefix: TST\nNext: 1\n")
        self.env = {**os.environ, "REPOMOD_ROOT": str(self.root)}

    def todo(self, *args: str, data: object = None) -> subprocess.CompletedProcess[str]:
        return subprocess.run(["python3", "-I", str(TODO), *args], cwd=self.root, env=self.env, capture_output=True,
                              text=True, input=None if data is None else json.dumps(data), timeout=60)

    def test_ids_flow_from_one_call_into_the_next(self) -> None:
        added = self.todo("add", "--json", "-", data=TICKET)
        self.assertEqual(added.returncode, 0, added.stderr)
        ticket = json.loads(added.stdout)["id"]
        edited = json.loads(self.todo("edit", ticket, "--json", "-", data={"effort": "L"}).stdout)
        self.assertEqual((edited["id"], edited["effort"]), (ticket, "L"))
        shown = json.loads(self.todo("show", ticket, "--json").stdout)
        self.assertEqual({key: shown[key] for key in TICKET}, {**TICKET, "effort": "L"})
        listed = json.loads(self.todo("list", "--json").stdout)
        self.assertEqual([record["id"] for record in listed["tickets"]], [ticket])
        self.assertEqual(self.todo("close", ticket).returncode, 0)
        self.assertEqual(json.loads(self.todo("list", "--json").stdout)["tickets"], [])

    def test_failures_exit_nonzero_without_writing(self) -> None:
        before = (self.root / "TODO.md").read_bytes()
        for args, data in ((("add", "--json", "-"), {"priority": "P9"}), (("show", "TST-99", "--json"), None),
                           (("edit", "TST-99", "--json", "-"), {"effort": "L"})):
            with self.subTest(args=args):
                result = self.todo(*args, data=data)
                self.assertEqual(result.returncode, 1)
                self.assertEqual(result.stdout, "")
                self.assertTrue(result.stderr.startswith("todo: "), result.stderr)
                self.assertEqual((self.root / "TODO.md").read_bytes(), before)


if __name__ == "__main__":
    unittest.main()
