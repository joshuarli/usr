"""One ownership record under a non-default `XDG_STATE_HOME`, compared between both executors through the launcher."""

import hashlib
import json
import shutil
import subprocess
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import ownership
from ownership import journal_path, manifest_path
from test_integration import SOURCE, XSH, XSH_BUILDLIB, XshHomeFixture
from test_ownership import Crash, crash_at

EXECUTORS = ("python", "xsh")


@unittest.skipUnless(XSH and XSH_BUILDLIB, "set SYNC_LINKS_XSH and SYNC_LINKS_XSH_BUILDLIB to test the XSH executor")
class XshOwnershipTests(XshHomeFixture):
    """`tools`, `links`, `uninstall` and `doctor` agree on `$XDG_STATE_HOME/sync/dl-owned`, and both executors fold the earlier `$HOME/.local/state` record into it."""

    def setUp(self):
        super().setUp()
        self.state = self.root / "home/.xdg-state"
        self.env["XDG_STATE_HOME"] = self.xsh_env["XDG_STATE_HOME"] = str(self.state)
        self.record = self.state / "sync/dl-owned"
        self.previous = self.root / "home/.local/state/sync/dl-owned"
        (self.root / "dotfiles/base/.bashrc").write_text("bash")
        subprocess.run(["git", "init", "-q", str(self.root)], check=True)
        subprocess.run(["git", "-C", str(self.root), "add", "dotfiles"], check=True)

    def home_files(self) -> dict[str, str]:
        """The home's files except the never-unlinked writer leases; manifests by content, since each executor serializes its own."""
        home = self.root / "home"
        return {name: json.dumps(json.loads((home / name).read_text()), sort_keys=True) if name.endswith(".verified.json") else digest
                for name, digest in super().home_files().items() if not name.endswith(".lock")}

    def state_files(self) -> dict[str, str]:
        """Every file in both state directories except the leases; manifests by content, since each executor serializes its own."""
        found = {}
        for base in (self.state, self.root / "home/.local/state"):
            for path in sorted(base.rglob("*")) if base.exists() else ():
                if path.is_file() and not path.is_symlink() and not path.name.endswith(".lock"):
                    found[str(path.relative_to(self.root))] = (json.dumps(json.loads(path.read_text()), sort_keys=True)
                                                              if path.name.endswith(".verified.json")
                                                              else hashlib.sha256(path.read_bytes()).hexdigest())
        return found

    def proofs(self, record: Path) -> dict[str, dict[str, str]]:
        return json.loads(manifest_path(record).read_text())["entries"] if manifest_path(record).exists() else {}

    def lines(self, record: Path) -> list[str]:
        return record.read_text().splitlines() if record.exists() else []

    def old_layout(self, executor: str, *args: str) -> None:
        """Run one command as earlier syncs did, with the record under `$HOME/.local/state`."""
        env = self.xsh_env if executor == "xsh" else self.env
        saved = env.pop("XDG_STATE_HOME")
        try:
            self.sync_with(executor, *args)
        finally:
            env["XDG_STATE_HOME"] = saved

    def test_tools_then_uninstall_removes_the_tool_from_either_executor(self):
        home = self.root / "home"
        results = {}
        for installer in EXECUTORS:
            for remover in EXECUTORS:
                with self.subTest(installer=installer, remover=remover):
                    self.reset_home()
                    self.sync_with(installer, "tools", "fd")
                    self.assertIn(f"F\t{home}/.local/bin/fd", self.lines(self.record))
                    self.assertIn(f"{home}/.local/bin/fd", self.proofs(self.record))
                    self.assertFalse(self.previous.exists())
                    installed = self.home_files()
                    self.assertIn(".local/bin/fd", installed)
                    removal = self.sync_with(remover, "uninstall")
                    results[installer, remover] = (installed, self.home_files(), self.state_files(), removal.stdout)
                    self.assertNotIn(".local/bin/fd", results[installer, remover][1])
                    self.assertFalse(self.record.exists() or manifest_path(self.record).exists())
        for key, result in results.items():
            self.assertEqual(result, results["python", "python"], key)

    def doctor_owned(self, executor: str) -> list[str]:
        result = self.sync_with(executor, "doctor", status=1)
        lines = result.stdout.splitlines()
        return lines[lines.index("owned paths:"):lines.index("default tools:")]

    def test_links_then_doctor_check_the_record_links_wrote(self):
        self._script("dotfiles/doctor", (SOURCE.parents[1] / "dotfiles/doctor").read_text())
        other = self.root / "other"
        for target in (self.root / "home", other):
            sections = {}
            for executor in EXECUTORS:
                with self.subTest(target=target.name, executor=executor):
                    self.reset_home()
                    shutil.rmtree(other, ignore_errors=True)
                    target.mkdir(exist_ok=True)
                    self.env["TARGET"] = self.xsh_env["TARGET"] = str(target)
                    self.sync_with(executor, "links")
                    record = self.record if target.name == "home" else target / ".local/state/sync/dl-owned"
                    self.assertIn(f"F\t{target}/.bashrc", self.lines(record))
                    self.assertEqual(self.state.exists(), target.name == "home")
                    self.assertFalse(self.previous.exists())
                    (target / ".bashrc").unlink()
                    sections[executor] = self.doctor_owned(executor)
                    self.assertIn(f"missing: {target}/.bashrc", sections[executor])
            self.assertEqual(sections["xsh"], sections["python"])

    def test_both_executors_fold_the_earlier_record_and_uninstall_sees_every_claim(self):
        home = self.root / "home"
        results = {}
        for executor in EXECUTORS:
            with self.subTest(executor=executor):
                self.reset_home()
                self.sync_with("python", "tools", "fd")
                self.old_layout("python", "links")
                self.assertIn(f"F\t{home}/.bashrc", self.lines(self.previous))
                self.assertIn(f"F\t{home}/.local/bin/fd", self.lines(self.record))
                claims = set(self.lines(self.previous)) | set(self.lines(self.record))
                proofs = self.proofs(self.previous) | self.proofs(self.record)
                self.sync_with(executor, "links")
                self.assertFalse(self.previous.exists() or manifest_path(self.previous).exists())
                self.assertEqual(set(self.lines(self.record)), claims)
                self.assertEqual(self.proofs(self.record), proofs)
                folded = self.state_files()
                self.sync_with(executor, "uninstall")
                results[executor] = (folded, self.home_files(), self.state_files())
                self.assertFalse((home / ".bashrc").is_symlink())
                self.assertNotIn(".local/bin/fd", results[executor][1])
        self.assertEqual(results["xsh"], results["python"])

    def test_a_state_directory_named_through_a_symlink_is_not_folded_into_itself(self):
        home = self.root / "home"
        alias = self.root / "alias"
        alias.symlink_to(home / ".local/state")
        self.env["XDG_STATE_HOME"] = self.xsh_env["XDG_STATE_HOME"] = str(alias)
        for executor in EXECUTORS:
            with self.subTest(executor=executor):
                self.reset_home()
                (home / ".local/state").mkdir(parents=True)
                self.sync_with("python", "tools", "fd")
                claims, proofs = self.lines(self.previous), self.proofs(self.previous)
                self.assertIn(f"F\t{home}/.local/bin/fd", claims)
                self.sync_with(executor, "links")
                self.assertEqual(set(self.lines(self.previous)), {*claims, f"F\t{home}/.bashrc"})
                self.assertEqual(self.proofs(self.previous).keys() - {f"{home}/.bashrc"}, proofs.keys())

    def disagreeing(self, kind: str) -> str:
        """Write records at both locations that disagree on one proof or one pending link, and return the disputed item."""
        for record, fingerprint in ((self.previous, "old"), (self.record, "new")):
            record.parent.mkdir(parents=True, exist_ok=True)
            record.write_text(f"F\t{self.root}/outside/{fingerprint}\n")
            if kind == "proof":
                manifest_path(record).write_text(json.dumps({"schema": 1, "entries": {"/outside/x": {"kind": "F", "fingerprint": fingerprint}}}))
            else:
                journal_path(record).mkdir()
                (journal_path(record) / "a.json").write_text(fingerprint)
        return "/outside/x" if kind == "proof" else f"{journal_path(self.previous)}/a.json"

    def test_a_conflict_is_refused_identically_and_leaves_both_records(self):
        for kind in ("proof", "journal"):
            for command in ("links", "tools", "uninstall"):
                outcomes = {}
                for executor in EXECUTORS:
                    with self.subTest(kind=kind, command=command, executor=executor):
                        self.reset_home()
                        disputed = self.disagreeing(kind)
                        before = (self.home_files(), self.state_files())
                        result = self.sync_with(executor, *([command, "fd"] if command == "tools" else [command]), status=1)
                        self.assertEqual((self.home_files(), self.state_files()), before)
                        outcomes[executor] = (result.stdout, result.stderr.splitlines()[-1:])
                        self.assertEqual(outcomes[executor][1],
                                         [f"sync: ownership records conflict: {self.previous} and {self.record} disagree on {disputed}; "
                                          "reconcile them by hand or set DL_OWNED_FILE to one record"])
                self.assertEqual(outcomes["xsh"], outcomes["python"])

    def ownership_paths(self) -> list[Path]:
        """Every path of both ownership record families and the pre-sync record, leases included."""
        return sorted(path for base in (self.record.parent, self.previous.parent, self.state / "make") if base.exists() for path in base.rglob("*"))

    def ownership_tasks(self, executor: str, command: str, status: int) -> list[dict[str, str]]:
        tasks = json.loads(self.sync_with(executor, command, "--json", status=status).stdout.splitlines()[-1])["tasks"]
        return [task for task in tasks if task["name"] == "ownership"]

    def test_plan_and_doctor_report_an_unfolded_record_and_never_migrate_it(self):
        self._script("dotfiles/doctor", (SOURCE.parents[1] / "dotfiles/doctor").read_text())
        legacy = self.state / "make/dl-owned"
        for case in ("fold", "adopt", "conflict"):
            reports = {}
            for executor in EXECUTORS:
                with self.subTest(case=case, executor=executor):
                    self.reset_home()
                    if case == "fold":
                        self.sync_with("python", "tools", "fd")
                        self.old_layout("python", "links")
                        expected = {"name": "ownership", "state": "apply",
                                    "detail": f"{self.previous} is not folded into {self.record}; run apply to migrate"}
                    elif case == "adopt":
                        legacy.parent.mkdir(parents=True)
                        legacy.write_text(f"F\t{self.root}/home/.bashrc\n")
                        expected = {"name": "ownership", "state": "apply",
                                    "detail": f"{legacy} is not adopted as {self.record}; run apply to migrate"}
                    else:
                        disputed = self.disagreeing("proof")
                        expected = {"name": "ownership", "state": "conflict",
                                    "detail": f"ownership records conflict: {self.previous} and {self.record} disagree on {disputed}; "
                                              "reconcile them by hand or set DL_OWNED_FILE to one record"}
                    state = self.ownership_paths()
                    before = self.state_files()
                    reports[executor] = (self.ownership_tasks(executor, "plan", int(case == "conflict")),
                                         self.ownership_tasks(executor, "doctor", 1))
                    self.assertEqual(reports[executor], ([expected], [expected]))
                    self.assertEqual(self.ownership_paths(), state)
                    self.assertEqual(self.state_files(), before)
            self.assertEqual(reports["xsh"], reports["python"])

    def test_every_interrupted_fold_completes_identically(self):
        """Each state a fold killed between two writes leaves, made by Python's fold, is finished the same way by both executors."""
        def prepare() -> None:
            for record, lines, proofs, pending in (
                    (self.previous, ["F\t/outside/link", "E\t/outside/dir", "D\t/outside/shared"],
                     {"/outside/link": "l", "/outside/shared": "s"}, {"a.json": "pending-a\n"}),
                    (self.record, ["D\t/outside/tool", "D\t/outside/shared"], {"/outside/tool": "t", "/outside/shared": "s"},
                     {"b.json": "pending-b\n"})):
                record.parent.mkdir(parents=True, exist_ok=True)
                record.write_text("".join(line + "\n" for line in lines))
                entries = {path: {"kind": "F", "fingerprint": value} for path, value in proofs.items()}
                manifest_path(record).write_text(json.dumps({"schema": 1, "entries": entries}))
                journal_path(record).mkdir()
                for name, text in pending.items():
                    (journal_path(record) / name).write_text(text)

        step = 0
        finished = False
        while not finished:
            outcomes = {}
            for executor in EXECUTORS:
                with self.subTest(step=step, executor=executor):
                    self.reset_home()
                    prepare()
                    with crash_at(step):
                        try:
                            ownership.settle(self.env, self.root / "home")
                            finished = True
                        except Crash:
                            pass
                    result = self.sync_with(executor, "uninstall", status=1)
                    self.assertFalse(self.previous.exists() or manifest_path(self.previous).exists() or journal_path(self.previous).exists())
                    self.assertEqual(self.lines(self.record),
                                     ["D\t/outside/tool", "D\t/outside/shared", "F\t/outside/link", "E\t/outside/dir"])
                    self.assertEqual(sorted(path.name for path in journal_path(self.record).iterdir()), ["a.json", "b.json"])
                    outcomes[executor] = (self.state_files(), result.stderr.splitlines()[-1:])
            self.assertEqual(outcomes["xsh"], outcomes["python"])
            step += 1
        self.assertGreaterEqual(step, 7)


if __name__ == "__main__":
    unittest.main()
