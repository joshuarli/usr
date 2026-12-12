"""One ownership record under a non-default `XDG_STATE_HOME`, compared between both executors through the launcher."""

import fcntl
import hashlib
import json
import os
import signal
import shutil
import stat
import subprocess
import sys
import time
import unittest
from pathlib import Path
from typing import Any

sys.path.insert(0, str(Path(__file__).resolve().parent))
import ownership
from ownership import journal_path, manifest_path
import xsh_prepared
from test_integration import SOURCE, XSH, XshHomeFixture
from test_ownership import Crash, crash_at

EXECUTORS = ("python", "xsh")


@unittest.skipUnless(XSH, xsh_prepared.unavailable())
class XshOwnershipTests(XshHomeFixture):
    """`tools`, `links`, `uninstall` and `doctor` agree on `$XDG_STATE_HOME/sync/dl-owned`, and both executors fold the earlier `$HOME/.local/state` record into it."""

    def setUp(self):
        super().setUp()
        self.state = self.root / "home/.xdg-state"
        self.env["XDG_STATE_HOME"] = self.xsh_env["XDG_STATE_HOME"] = str(self.state)
        self.record = self.state / "sync/dl-owned"
        self.previous = self.root / "home/.local/state/sync/dl-owned"
        (self.root / "dotfiles/base/.bashrc").write_text("bash")
        subprocess.run(["git", "init", "-q", str(self.root)], env=self.env, check=True)
        subprocess.run(["git", "-C", str(self.root), "add", "dotfiles"], env=self.env, check=True)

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

    def proofs(self, record: Path) -> Any:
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
                leases = {"previous": Path(str(self.previous) + ".lock"), "record": Path(str(self.record) + ".lock")}
                for lease in leases.values():
                    lease.unlink()
                self.sync_with(executor, "links")
                self.assertEqual({name: lease.stat().st_mode & 0o777 for name, lease in leases.items()}, {"previous": 0o600, "record": 0o600})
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
        """Write records at both locations that disagree on one proof, its kind alone, or one pending link, and return the disputed item."""
        for record, fingerprint, claimed in ((self.previous, "old", "F"), (self.record, "new", "D")):
            record.parent.mkdir(parents=True, exist_ok=True)
            record.write_text(f"F\t{self.root}/outside/{fingerprint}\n")
            if kind == "proof":
                manifest_path(record).write_text(json.dumps({"schema": 1, "entries": {"/outside/x": {"kind": "F", "fingerprint": fingerprint}}}))
            elif kind == "proof-kind":
                manifest_path(record).write_text(json.dumps({"schema": 1, "entries": {"/outside/x": {"kind": claimed, "fingerprint": "same"}}}))
            else:
                journal_path(record).mkdir()
                (journal_path(record) / "a.json").write_text(fingerprint)
        return f"{journal_path(self.previous)}/a.json" if kind == "journal" else "/outside/x"

    def test_a_conflict_is_refused_identically_and_leaves_both_records(self):
        for kind, commands in (("proof", ("links", "tools", "uninstall")), ("journal", ("links", "tools", "uninstall")), ("proof-kind", ("links",))):
            for command in commands:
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
                    (self.previous, ["F\t/outside/link", "E\t/outside/dir", "D\t/outside/shared", "D\t/outside/kind"],
                     {"/outside/link": "l", "/outside/shared": "s"}, {"a.json": "pending-a\n"}),
                    (self.record, ["D\t/outside/tool", "D\t/outside/shared", "F\t/outside/kind"], {"/outside/tool": "t", "/outside/shared": "s"},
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
                                     ["D\t/outside/tool", "D\t/outside/shared", "F\t/outside/kind", "F\t/outside/link", "E\t/outside/dir",
                                      "D\t/outside/kind"])
                    self.assertEqual(sorted(path.name for path in journal_path(self.record).iterdir()), ["a.json", "b.json"])
                    outcomes[executor] = (self.state_files(), result.stderr.splitlines()[-1:])
            self.assertEqual(outcomes["xsh"], outcomes["python"])
            step += 1
        self.assertGreaterEqual(step, 7)


    def test_a_folded_journal_keeps_the_set_group_id_bit_its_state_directory_passes_down(self):
        """Python's mkdir(mode=0o700) keeps the bit Linux gives a journal made under a set-group-ID state directory."""
        modes = {}
        for executor in EXECUTORS:
            self.reset_home()
            self.record.parent.mkdir(parents=True)
            self.record.parent.chmod(0o2755)
            (self.record.parent / "probe").mkdir()
            made = stat.S_IMODE((self.record.parent / "probe").stat().st_mode)
            (self.record.parent / "probe").rmdir()
            if not made & stat.S_ISGID:
                self.skipTest("this filesystem does not pass a set-group-ID bit to new directories (macOS)")
            self.previous.parent.mkdir(parents=True)
            self.previous.write_text("F\t/outside/link\n")
            journal_path(self.previous).mkdir()
            (journal_path(self.previous) / "a.json").write_text("pending-a\n")
            self.sync_with(executor, "uninstall", status=1)
            self.assertFalse(journal_path(self.previous).exists())
            modes[executor] = oct(stat.S_IMODE(journal_path(self.record).stat().st_mode))
        self.assertEqual(modes, {"python": oct(0o2700), "xsh": oct(0o2700)})

    def spellings(self) -> dict[str, Path]:
        """Other names this host gives the home's `.local/state` without a symlink: the macOS firmlink and a case variant."""
        state = self.root / "home/.local/state"
        state.mkdir(parents=True, exist_ok=True)
        identity = (state.stat().st_dev, state.stat().st_ino)
        found = {}
        for name, path in (("firmlink", Path("/System/Volumes/Data" + str(state))), ("case", self.root / "home/.local/State")):
            try:
                if (path.stat().st_dev, path.stat().st_ino) == identity:
                    found[name] = path
            except OSError:
                pass
        return found

    def test_one_state_directory_under_two_spellings_is_one_record(self):
        home = self.root / "home"
        for name in ("firmlink", "case"):
            outcomes = {}
            for executor in EXECUTORS:
                with self.subTest(name, executor=executor):
                    self.reset_home()
                    spelling = self.spellings().get(name)
                    if spelling is None:
                        self.skipTest(f"no {name} spelling of {home / '.local/state'} on this filesystem")
                    self.env["XDG_STATE_HOME"] = self.xsh_env["XDG_STATE_HOME"] = xsh_prepared.Unchecked(str(spelling))
                    self.sync_with("python", "tools", "fd")
                    claims, proofs = self.lines(self.previous), self.proofs(self.previous)
                    self.assertIn(f"F\t{home}/.local/bin/fd", claims)
                    self.assertEqual(self.ownership_tasks(executor, "plan", 0), [])
                    self.sync_with(executor, "links")
                    self.assertEqual(set(self.lines(self.previous)), {*claims, f"F\t{home}/.bashrc"})
                    self.assertEqual(self.proofs(self.previous).keys() - {f"{home}/.bashrc"}, proofs.keys())
                    outcomes[executor] = self.state_files()
            if len(outcomes) == 2:
                self.assertEqual(outcomes["xsh"], outcomes["python"])

    def test_unsafe_or_unreadable_state_is_refused_identically_by_plan_and_a_mutating_run(self):
        legacy = self.state / "make/dl-owned"
        elsewhere = self.root / "home/elsewhere"
        cases = {
            "legacy symlink": (lambda: (legacy.parent.mkdir(parents=True), elsewhere.write_text("F\t/outside/x\n"), legacy.symlink_to(elsewhere)),
                               f"symlinked legacy ownership record: {legacy}"),
            "previous directory": (lambda: self.previous.mkdir(parents=True), f"invalid ownership state: {self.previous}"),
            "record symlink": (lambda: (self.previous.parent.mkdir(parents=True), self.previous.write_text("F\t/outside/x\n"),
                                        self.record.parent.mkdir(parents=True), elsewhere.write_text("F\t/outside/y\n"),
                                        self.record.symlink_to(elsewhere)),
                               f"refusing symlinked ownership state: {self.record}"),
            "manifest schema": (lambda: (self.previous.parent.mkdir(parents=True), self.previous.write_text("F\t/outside/x\n"),
                                         manifest_path(self.previous).write_text('{"schema": 2, "entries": {}}')),
                                f"unrecognized ownership manifest: {manifest_path(self.previous)}"),
            "unreadable": (lambda: (self.previous.parent.mkdir(parents=True), self.previous.write_text("F\t/outside/x\n")),
                           f"{self.previous}: Permission denied (os error 13)"),
        }
        for name, (prepare, message) in cases.items():
            outcomes = {}
            for executor in EXECUTORS:
                with self.subTest(name, executor=executor):
                    if name == "unreadable" and os.geteuid() == 0:
                        self.skipTest("root reads a directory whatever its mode")
                    self.reset_home()
                    prepare()
                    before = (self.ownership_paths(), self.state_files())
                    if name == "unreadable":
                        self.previous.parent.chmod(0)
                    try:
                        plan = self.ownership_tasks(executor, "plan", 1)
                        run = self.sync_with(executor, "links", status=1)
                    finally:
                        if name == "unreadable":
                            self.previous.parent.chmod(0o755)
                    self.assertEqual(plan, [{"name": "ownership", "state": "conflict", "detail": message}])
                    self.assertEqual(run.stderr.splitlines()[-1:], [f"sync: {message}"])
                    self.assertEqual(([path for path in self.ownership_paths() if path.suffix != ".lock"], self.state_files()),
                                     ([path for path in before[0] if path.suffix != ".lock"], before[1]))
                    outcomes[executor] = (plan, run.stdout, run.stderr.splitlines()[-1:])
            if len(outcomes) == 2:
                self.assertEqual(outcomes["xsh"], outcomes["python"])

    def test_state_home_spelled_with_a_trailing_slash_or_dot_names_the_same_record(self):
        for spelling in (f"{self.state}/", f"{self.root}/home/./.xdg-state", f"{self.root}/home//.xdg-state/."):
            outcomes = {}
            for executor in EXECUTORS:
                with self.subTest(spelling, executor=executor):
                    self.env["XDG_STATE_HOME"] = self.xsh_env["XDG_STATE_HOME"] = spelling
                    self.reset_home()
                    disputed = self.disagreeing("proof")
                    outcomes[executor] = self.ownership_tasks(executor, "plan", 1)
                    self.assertEqual(outcomes[executor], [{
                        "name": "ownership", "state": "conflict",
                        "detail": f"ownership records conflict: {self.previous} and {self.record} disagree on {disputed}; "
                                  "reconcile them by hand or set DL_OWNED_FILE to one record"}])
            self.assertEqual(outcomes["xsh"], outcomes["python"])

    def test_record_bytes_that_are_not_utf8_fold_unchanged(self):
        outcomes = {}
        for executor in EXECUTORS:
            with self.subTest(executor=executor):
                self.reset_home()
                self.previous.parent.mkdir(parents=True)
                self.previous.write_bytes(b"F\t/outside/caf\xe9\nF\t/outside/cr\r\nF\t/outside/x\n")
                self.record.parent.mkdir(parents=True)
                self.record.write_bytes(b"F\t/outside/x\n")
                self.assertEqual(self.ownership_tasks(executor, "plan", 0), [{
                    "name": "ownership", "state": "apply", "detail": f"{self.previous} is not folded into {self.record}; run apply to migrate"}])
                self.sync_with(executor, "uninstall", status=1)
                self.assertFalse(self.previous.exists())
                self.assertEqual(self.record.read_bytes(), b"F\t/outside/x\nF\t/outside/caf\xe9\nF\t/outside/cr\r\n")
                outcomes[executor] = self.state_files()
        self.assertEqual(outcomes["xsh"], outcomes["python"])

    def test_a_fold_that_cannot_publish_keeps_everything_it_has_not_moved(self):
        """A write the fold cannot make stops it before it removes what that write would have moved, in each executor's own fold."""
        def manifest() -> Path:
            self.previous.parent.mkdir(parents=True)
            self.previous.write_text("F\t/outside/x\n")
            manifest_path(self.previous).write_text(json.dumps({"schema": 1, "entries": {"/outside/x": {"kind": "F", "fingerprint": "x"}}}))
            self.record.parent.mkdir(parents=True)
            return self.record.parent

        def journal() -> Path:
            self.previous.parent.mkdir(parents=True)
            self.previous.write_text("F\t/outside/x\n")
            journal_path(self.previous).mkdir()
            (journal_path(self.previous) / "a.json").write_text("pending-a\n")
            journal_path(self.record).mkdir(parents=True)
            return journal_path(self.record)

        def record() -> Path:
            self.previous.parent.mkdir(parents=True)
            self.previous.write_text("F\t/outside/old\n")
            self.record.parent.mkdir(parents=True)
            self.record.write_text("F\t/outside/new\n")
            return self.record.parent

        for name, prepare in (("manifest", manifest), ("journal", journal), ("record", record)):
            outcomes = {}
            for executor in EXECUTORS:
                with self.subTest(name, executor=executor):
                    if os.geteuid() == 0:
                        self.skipTest("root writes a directory whatever its mode")
                    self.reset_home()
                    blocked = prepare()
                    for lease in (self.record, self.previous):
                        Path(str(lease) + ".lock").touch()
                    before = self.state_files()
                    blocked.chmod(0o555)
                    try:
                        self.sync_with(executor, "links", status=1)
                    finally:
                        blocked.chmod(0o755)
                    self.assertEqual(self.state_files(), before)
                    self.sync_with(executor, "uninstall", status=1)
                    self.assertFalse(self.previous.exists() or manifest_path(self.previous).exists() or journal_path(self.previous).exists())
                    outcomes[executor] = self.state_files()
            if len(outcomes) == 2:
                self.assertEqual(outcomes["xsh"], outcomes["python"])

    def test_both_executors_wait_for_the_lease_on_the_earlier_record(self):
        for executor in EXECUTORS:
            with self.subTest(executor=executor):
                self.reset_home()
                self.previous.parent.mkdir(parents=True)
                self.previous.write_text("F\t/outside/old\n")
                held = os.open(str(self.previous) + ".lock", os.O_RDWR | os.O_CREAT, 0o600)
                try:
                    fcntl.flock(held, fcntl.LOCK_EX)
                    env = self.xsh_env if executor == "xsh" else self.env
                    xsh_prepared.verify(env, self.root)
                    run: subprocess.Popen[str] = subprocess.Popen(["sh", str(self.root / "sync"), "uninstall"], env=env, text=True,
                                           stdout=subprocess.PIPE, stderr=subprocess.PIPE, start_new_session=True)
                    try:
                        self.assertTrue(self.lease_taken(Path(str(self.record) + ".lock"), run), "the run never took the record's lease")
                        time.sleep(2)
                        self.assertIsNone(run.poll())
                        self.assertEqual(self.lines(self.previous), ["F\t/outside/old"])
                        self.assertFalse(self.record.exists())
                    finally:
                        fcntl.flock(held, fcntl.LOCK_UN)
                        try:
                            out, err = run.communicate(timeout=120)
                        except subprocess.TimeoutExpired:
                            os.killpg(run.pid, signal.SIGKILL)
                            run.communicate()
                            raise
                finally:
                    os.close(held)
                self.assertEqual(run.returncode, 1, out + err)
                self.assertFalse(self.previous.exists())
                self.assertEqual(self.lines(self.record), ["F\t/outside/old"])

    def lease_taken(self, lease: Path, run: subprocess.Popen[str]) -> bool:
        """Whether `run` holds `lease` before it exits or a minute passes."""
        deadline = time.monotonic() + 60
        while time.monotonic() < deadline and run.poll() is None:
            if lease.exists():
                probe = os.open(lease, os.O_RDWR)
                try:
                    fcntl.flock(probe, fcntl.LOCK_EX | fcntl.LOCK_NB)
                    fcntl.flock(probe, fcntl.LOCK_UN)
                except BlockingIOError:
                    return True
                finally:
                    os.close(probe)
            time.sleep(0.1)
        return False


if __name__ == "__main__":
    unittest.main()
