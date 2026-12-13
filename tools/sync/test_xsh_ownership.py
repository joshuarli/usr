"""One ownership record under a non-default `XDG_STATE_HOME` through the launcher on the XSH executor, replayed against fixtures
recorded from the Python executor."""

import fcntl
import json
import os
import shutil
import signal
import stat
import subprocess
import sys
import tempfile
import time
import unittest
from collections.abc import Callable
from pathlib import Path
from typing import Any, cast

sys.path.insert(0, str(Path(__file__).resolve().parent))
import xsh_prepared
from test_integration import SOURCE, XSH, XSH_BUILDLIB, XshHomeFixture

MODULE = Path(__file__).stem
SKIPPED = (".local/share/buildlib/cache", "Library")


def manifest_path(record: Path) -> Path:
    return Path(str(record) + ".verified.json")


def journal_path(record: Path) -> Path:
    return Path(str(record) + ".pending-links")


@unittest.skipUnless(XSH, xsh_prepared.unavailable())
class XshOwnershipTests(XshHomeFixture):
    """`tools`, `links`, `uninstall` and `doctor` agree on `$XDG_STATE_HOME/sync/dl-owned`, and the executor folds the earlier `$HOME/.local/state` record into it."""

    def setUp(self):
        super().setUp()
        self.fixture = xsh_prepared.Fixture(self, self.root)
        self.state = self.root / "home/.xdg-state"
        self.env["XDG_STATE_HOME"] = self.xsh_env["XDG_STATE_HOME"] = str(self.state)
        self.record = self.state / "sync/dl-owned"
        self.previous = self.root / "home/.local/state/sync/dl-owned"
        (self.root / "dotfiles/base/.bashrc").write_text("bash")
        subprocess.run(["git", "init", "-q", str(self.root)], env=self.env, check=True)
        subprocess.run(["git", "-C", str(self.root), "add", "dotfiles"], env=self.env, check=True)

    def sync(self, *args: str, status: int = 0) -> subprocess.CompletedProcess[str]:
        return self.sync_with("xsh", *args, status=status)

    def home(self) -> dict[str, str]:
        """The home's entries except the never-unlinked writer leases."""
        return {name: entry for name, entry in xsh_prepared.tree(self.root / "home", self.root, SKIPPED).items() if not name.endswith(".lock")}

    def files(self) -> dict[str, str]:
        """The files in both state directories except the leases."""
        return {name: entry for name, entry in self.home().items()
                if entry.startswith("file") and name.startswith((".xdg-state/", ".local/state/"))}

    def proofs(self, record: Path) -> Any:
        return json.loads(manifest_path(record).read_text())["entries"] if manifest_path(record).exists() else {}

    def lines(self, record: Path) -> list[str]:
        return record.read_text().splitlines() if record.exists() else []

    def test_every_serial_order_records_the_directories_the_runs_create(self):
        (self.root / "dotfiles/base/.local/bin").mkdir(parents=True)
        (self.root / "dotfiles/base/.local/bin/mine").write_text("#!/bin/sh\n")
        subprocess.run(["git", "-C", str(self.root), "add", "dotfiles"], env=self.env, check=True)
        records = {}
        for order in (("links", "tools"), ("tools", "links")):
            self.reset_home()
            for command in order:
                self.sync(*((command, "fd") if command == "tools" else (command,)))
            records[order] = sorted(line for line in self.lines(self.record) if line.startswith("E\t"))
        home = f"{self.root}/home"
        self.assertEqual(records[("links", "tools")], [f"E\t{home}/.local/bin", f"E\t{home}/.xdg-state/dl"])
        self.assertEqual(records[("tools", "links")], records[("links", "tools")])

    def old_layout(self, *args: str) -> None:
        """Run one command as earlier syncs did, with the record under `$HOME/.local/state`."""
        env = self.xsh_env
        saved = env.pop("XDG_STATE_HOME")
        try:
            self.sync(*args)
        finally:
            env["XDG_STATE_HOME"] = saved

    def removal(self) -> dict[str, Any]:
        home = self.root / "home"
        self.reset_home()
        self.sync("tools", "fd")
        self.assertIn(f"F\t{home}/.local/bin/fd", self.lines(self.record))
        self.assertIn(f"{home}/.local/bin/fd", self.proofs(self.record))
        self.assertFalse(self.previous.exists())
        installed = self.home()
        self.assertIn(".local/bin/fd", installed)
        removal = self.sync("uninstall")
        after = self.home()
        self.assertNotIn(".local/bin/fd", after)
        self.assertFalse(self.record.exists() or manifest_path(self.record).exists())
        return {"installed": installed, "after": after, "stdout": removal.stdout}

    def test_tools_then_uninstall_removes_the_tool(self):
        self.fixture.check(self.removal())

    def doctor_owned(self) -> list[str]:
        result = self.sync("doctor", status=1)
        lines = result.stdout.splitlines()
        return lines[lines.index("owned paths:"):lines.index("default tools:")]

    def test_links_then_doctor_check_the_record_links_wrote(self):
        other = self.root / "other"
        for target in (self.root / "home", other):
            with self.subTest(target=target.name):
                self.reset_home()
                shutil.rmtree(other, ignore_errors=True)
                target.mkdir(exist_ok=True)
                self.env["TARGET"] = self.xsh_env["TARGET"] = str(target)
                self.sync("links")
                record = self.record if target.name == "home" else target / ".local/state/sync/dl-owned"
                self.assertIn(f"F\t{target}/.bashrc", self.lines(record))
                self.assertEqual(self.state.exists(), target.name == "home")
                self.assertFalse(self.previous.exists())
                (target / ".bashrc").unlink()
                owned = self.doctor_owned()
                self.fixture.check(owned)
                self.assertIn(f"missing: {target}/.bashrc", owned)

    def test_the_executor_folds_the_earlier_record_and_uninstall_sees_every_claim(self):
        home = self.root / "home"
        self.reset_home()
        self.sync("tools", "fd")
        self.old_layout("links")
        self.assertIn(f"F\t{home}/.bashrc", self.lines(self.previous))
        self.assertIn(f"F\t{home}/.local/bin/fd", self.lines(self.record))
        claims = set(self.lines(self.previous)) | set(self.lines(self.record))
        proofs = self.proofs(self.previous) | self.proofs(self.record)
        leases = {"previous": Path(str(self.previous) + ".lock"), "record": Path(str(self.record) + ".lock")}
        for lease in leases.values():
            lease.unlink()
        self.sync("links")
        self.assertEqual({name: lease.stat().st_mode & 0o777 for name, lease in leases.items()}, {"previous": 0o600, "record": 0o600})
        self.assertFalse(self.previous.exists() or manifest_path(self.previous).exists())
        self.assertEqual(set(self.lines(self.record)), claims)
        self.assertEqual(self.proofs(self.record), proofs)
        folded = self.files()
        self.sync("uninstall")
        after = self.home()
        self.fixture.check({"folded": folded, "after": after})
        self.assertFalse((home / ".bashrc").is_symlink())
        self.assertNotIn(".local/bin/fd", after)

    def test_a_state_directory_named_through_a_symlink_is_not_folded_into_itself(self):
        home = self.root / "home"
        alias = self.root / "alias"
        alias.symlink_to(home / ".local/state")
        self.env["XDG_STATE_HOME"] = self.xsh_env["XDG_STATE_HOME"] = str(alias)
        self.reset_home()
        (home / ".local/state").mkdir(parents=True)
        self.sync("tools", "fd")
        claims, proofs = self.lines(self.previous), self.proofs(self.previous)
        self.assertIn(f"F\t{home}/.local/bin/fd", claims)
        self.sync("links")
        self.assertEqual(set(self.lines(self.previous)), {*claims, f"F\t{home}/.bashrc"})
        self.assertEqual(self.proofs(self.previous).keys() - {f"{home}/.bashrc"}, proofs.keys())
        self.fixture.check({"claims": sorted(self.lines(self.previous)), "proofs": sorted(self.proofs(self.previous))})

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

    def test_a_conflict_is_refused_and_leaves_both_records(self):
        for kind, commands in (("proof", ("links", "tools", "uninstall")), ("journal", ("links", "tools", "uninstall")), ("proof-kind", ("links",))):
            for command in commands:
                with self.subTest(kind=kind, command=command):
                    self.reset_home()
                    disputed = self.disagreeing(kind)
                    before = self.home()
                    result = self.sync(*([command, "fd"] if command == "tools" else [command]), status=1)
                    self.assertEqual(self.home(), before)
                    self.fixture.check({"stdout": result.stdout, "stderr": result.stderr.splitlines()[-1:]})
                    self.assertEqual(result.stderr.splitlines()[-1:],
                                     [f"sync: ownership records conflict: {self.previous} and {self.record} disagree on {disputed}; "
                                      "reconcile them by hand or set DL_OWNED_FILE to one record"])

    def ownership_paths(self) -> list[Path]:
        """Every path of both ownership record families and the pre-sync record, leases included."""
        return sorted(path for base in (self.record.parent, self.previous.parent, self.state / "make") if base.exists() for path in base.rglob("*"))

    def ownership_tasks(self, command: str, status: int) -> list[dict[str, str]]:
        tasks = json.loads(self.sync(command, "--json", status=status).stdout.splitlines()[-1])["tasks"]
        return [task for task in tasks if task["name"] == "ownership"]

    def test_plan_and_doctor_report_an_unfolded_record_and_never_migrate_it(self):
        legacy = self.state / "make/dl-owned"
        for case in ("fold", "adopt", "conflict"):
            with self.subTest(case=case):
                self.reset_home()
                if case == "fold":
                    self.sync("tools", "fd")
                    self.old_layout("links")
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
                before = self.files()
                reports = (self.ownership_tasks("plan", int(case == "conflict")), self.ownership_tasks("doctor", 1))
                self.fixture.check(reports)
                self.assertEqual(reports, ([expected], [expected]))
                self.assertEqual(self.ownership_paths(), state)
                self.assertEqual(self.files(), before)

    def prepare_fold(self) -> None:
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

    def restore(self, left: dict[str, list[Any]]) -> None:
        home = self.root / "home"
        for base in (self.state, home / ".local/state"):
            shutil.rmtree(base, ignore_errors=True)
        for name, (kind, mode, *text) in left.items():
            path = home / name
            if kind == "dir":
                path.mkdir(parents=True, exist_ok=True)
            else:
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_text(text[0].replace(xsh_prepared.ROOT_TOKEN, str(self.root)))
            path.chmod(mode)

    def interrupt(self, step: int) -> bool:
        """Leave the state a fold killed before its write number `step` leaves, and report whether the fold finished before that write.

        Only Python's fold can be killed between writes, so its states are recorded and a replay writes them back.
        """
        recorded = self.fixture.recorded
        index = len(self.fixture.observed)
        if recorded is None or index >= len(recorded):
            self.fail(f"{self.fixture.path} holds no state for step {step}; re-record it")
        left = cast(dict[str, Any], recorded[index])
        self.restore(left["left"])
        self.fixture.check(left)
        return bool(left["finished"])

    def test_every_interrupted_fold_completes_the_same_way(self):
        """Each state a fold killed between two writes leaves, made by Python's fold, is finished the same way by the executor."""
        step = 0
        finished = False
        while not finished:
            with self.subTest(step=step):
                self.reset_home()
                self.prepare_fold()
                finished = self.interrupt(step)
                result = self.sync("uninstall", status=1)
                self.assertFalse(self.previous.exists() or manifest_path(self.previous).exists() or journal_path(self.previous).exists())
                self.assertEqual(self.lines(self.record),
                                 ["D\t/outside/tool", "D\t/outside/shared", "F\t/outside/kind", "F\t/outside/link", "E\t/outside/dir",
                                  "D\t/outside/kind"])
                self.assertEqual(sorted(path.name for path in journal_path(self.record).iterdir()), ["a.json", "b.json"])
                self.fixture.check({"state": self.files(), "stderr": result.stderr.splitlines()[-1:]})
            step += 1
        self.assertGreaterEqual(step, 7)

    @unittest.skipUnless(sys.platform == "linux", "requires Linux set-group-ID inheritance")
    def test_a_folded_journal_keeps_the_set_group_id_bit_its_state_directory_passes_down(self):
        """Python's mkdir(mode=0o700) keeps the bit Linux gives a journal made under a set-group-ID state directory."""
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
        self.sync("uninstall", status=1)
        self.assertFalse(journal_path(self.previous).exists())
        mode = oct(stat.S_IMODE(journal_path(self.record).stat().st_mode))
        self.fixture.check(mode)
        self.assertEqual(mode, oct(0o2700))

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

    @unittest.skipUnless(sys.platform == "darwin", "the firmlink and case spellings are recorded on macOS; no Linux filesystem gives the state directory a second name")
    def test_one_state_directory_under_two_spellings_is_one_record(self):
        home = self.root / "home"
        for name in ("firmlink", "case"):
            with self.subTest(name):
                self.reset_home()
                spelling = self.spellings().get(name)
                if spelling is None:
                    self.skipTest(f"no {name} spelling of {home / '.local/state'} on this filesystem")
                self.env["XDG_STATE_HOME"] = self.xsh_env["XDG_STATE_HOME"] = xsh_prepared.Unchecked(str(spelling))
                self.sync("tools", "fd")
                claims, proofs = self.lines(self.previous), self.proofs(self.previous)
                self.assertIn(f"F\t{home}/.local/bin/fd", claims)
                self.assertEqual(self.ownership_tasks("plan", 0), [])
                self.sync("links")
                self.assertEqual(set(self.lines(self.previous)), {*claims, f"F\t{home}/.bashrc"})
                self.assertEqual(self.proofs(self.previous).keys() - {f"{home}/.bashrc"}, proofs.keys())
                self.fixture.check(self.files())

    def refused(self, prepare: Callable[[], object], message: str, unreadable: bool = False) -> None:
        self.reset_home()
        prepare()
        before = (self.ownership_paths(), self.files())
        if unreadable:
            self.previous.parent.chmod(0)
        try:
            plan = self.ownership_tasks("plan", 1)
            run = self.sync("links", status=1)
        finally:
            if unreadable:
                self.previous.parent.chmod(0o755)
        self.assertEqual(plan, [{"name": "ownership", "state": "conflict", "detail": message}])
        self.assertEqual(run.stderr.splitlines()[-1:], [f"sync: {message}"])
        self.assertEqual(([path for path in self.ownership_paths() if path.suffix != ".lock"], self.files()),
                         ([path for path in before[0] if path.suffix != ".lock"], before[1]))
        self.fixture.check({"plan": plan, "stdout": run.stdout, "stderr": run.stderr.splitlines()[-1:]})

    def test_unsafe_state_is_refused_by_plan_and_a_mutating_run(self):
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
        }
        for name, (prepare, message) in cases.items():
            with self.subTest(name):
                self.refused(prepare, message)

    @unittest.skipIf(os.geteuid() == 0, "root reads a directory whatever its mode")
    def test_unreadable_state_is_refused_by_plan_and_a_mutating_run(self):
        def prepare() -> None:
            self.previous.parent.mkdir(parents=True)
            self.previous.write_text("F\t/outside/x\n")

        self.refused(prepare, f"{self.previous}: Permission denied (os error 13)", unreadable=True)

    def test_state_home_spelled_with_a_trailing_slash_or_dot_names_the_same_record(self):
        for spelling in (f"{self.state}/", f"{self.root}/home/./.xdg-state", f"{self.root}/home//.xdg-state/."):
            with self.subTest(spelling):
                self.env["XDG_STATE_HOME"] = self.xsh_env["XDG_STATE_HOME"] = spelling
                self.reset_home()
                disputed = self.disagreeing("proof")
                tasks = self.ownership_tasks("plan", 1)
                self.fixture.check(tasks)
                self.assertEqual(tasks, [{
                    "name": "ownership", "state": "conflict",
                    "detail": f"ownership records conflict: {self.previous} and {self.record} disagree on {disputed}; "
                              "reconcile them by hand or set DL_OWNED_FILE to one record"}])

    def test_record_bytes_that_are_not_utf8_fold_unchanged(self):
        self.reset_home()
        self.previous.parent.mkdir(parents=True)
        self.previous.write_bytes(b"F\t/outside/caf\xe9\nF\t/outside/cr\r\nF\t/outside/x\n")
        self.record.parent.mkdir(parents=True)
        self.record.write_bytes(b"F\t/outside/x\n")
        self.assertEqual(self.ownership_tasks("plan", 0), [{
            "name": "ownership", "state": "apply", "detail": f"{self.previous} is not folded into {self.record}; run apply to migrate"}])
        self.sync("uninstall", status=1)
        self.assertFalse(self.previous.exists())
        self.assertEqual(self.record.read_bytes(), b"F\t/outside/x\nF\t/outside/caf\xe9\nF\t/outside/cr\r\n")
        self.fixture.check(self.files())

    @unittest.skipIf(os.geteuid() == 0, "root writes a directory whatever its mode")
    def test_a_fold_that_cannot_publish_keeps_everything_it_has_not_moved(self):
        """A write the fold cannot make stops it before it removes what that write would have moved."""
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
            with self.subTest(name):
                self.reset_home()
                blocked = prepare()
                for lease in (self.record, self.previous):
                    Path(str(lease) + ".lock").touch()
                before = self.files()
                blocked.chmod(0o555)
                try:
                    self.sync("links", status=1)
                finally:
                    blocked.chmod(0o755)
                self.assertEqual(self.files(), before)
                self.sync("uninstall", status=1)
                self.assertFalse(self.previous.exists() or manifest_path(self.previous).exists() or journal_path(self.previous).exists())
                self.fixture.check(self.files())

    def test_the_executor_waits_for_the_lease_on_the_earlier_record(self):
        self.reset_home()
        self.previous.parent.mkdir(parents=True)
        self.previous.write_text("F\t/outside/old\n")
        held = os.open(str(self.previous) + ".lock", os.O_RDWR | os.O_CREAT, 0o600)
        try:
            fcntl.flock(held, fcntl.LOCK_EX)
            env = self.xsh_env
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
        self.fixture.check({"exit": run.returncode, "record": self.lines(self.record)})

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

    @unittest.skipIf(xsh_prepared.updating(), "replays a recorded fixture")
    def test_a_corrupted_fixture_fails_the_replay(self):
        recorded = json.loads((xsh_prepared.FIXTURES / MODULE / "XshOwnershipTests.test_tools_then_uninstall_removes_the_tool.json").read_text())[0]
        observation = self.removal()
        directory = self.root / "corrupted"
        directory.mkdir()

        def replays(fixture: object) -> None:
            (directory / self.fixture.path.name).write_text(json.dumps([fixture]))
            xsh_prepared.Fixture(self, self.root, directory).check(observation)

        replays(recorded)
        entry = next(name for name, value in recorded["installed"].items() if value.startswith("file"))
        dropped = next(iter(recorded["after"]))
        for corrupted in ({**recorded, "stdout": recorded["stdout"] + "x"},
                          {**recorded, "after": {**recorded["after"], "extra": "dir 755"}},
                          {**recorded, "after": {name: value for name, value in recorded["after"].items() if name != dropped}},
                          {**recorded, "installed": {**recorded["installed"], entry: recorded["installed"][entry] + "0"}},
                          {**recorded, "installed": {name: value for name, value in recorded["installed"].items() if name != entry}}):
            with self.assertRaises(self.failureException):
                replays(corrupted)


@unittest.skipUnless(XSH, xsh_prepared.unavailable())
class FingerprintTests(unittest.TestCase):
    """`sync_ownership.fingerprint` hashes headers and file bodies as one stream, matching the independent Python reference, with no scratch file."""

    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name).resolve()
        self.scratch = self.root / "scratch"
        self.scratch.mkdir()
        self.env = xsh_prepared.environment(self.root, XSH_MODULE_PATH=f"{XSH_BUILDLIB}:{SOURCE}", TMPDIR=str(self.scratch))
        self.tree = self.root / "tree"
        (self.tree / "bin").mkdir(parents=True)
        (self.tree / "bin/tool").write_bytes(os.urandom(200000) + b"tail")
        (self.tree / "bin/tool").chmod(0o4755)
        (self.tree / "bin/empty").write_bytes(b"")
        (self.tree / "caf\u00e9").write_text("naive")
        (self.tree / "lib/__pycache__").mkdir(parents=True)
        (self.tree / "lib/__pycache__/a.pyc").write_bytes(b"cache")
        (self.tree / "lib/sub/__pycache__").mkdir(parents=True)
        (self.tree / "lib/sub/__pycache__/b.pyc").write_bytes(b"cache")
        (self.tree / "lib/sub/real").write_text("real")
        (self.tree / "__pycache__").symlink_to("lib")
        (self.tree / "dangling").symlink_to("missing/target")
        (self.tree / "etc/conf.d").mkdir(parents=True)
        (self.tree / "etc/conf.d").chmod(0o2750)

    def fingerprint(self, kind: str, path: Path) -> subprocess.CompletedProcess[str]:
        return subprocess.run([XSH, str(SOURCE / "test_ownership_driver.xsh"), "--", kind, str(path)],
                              env=self.env, text=True, capture_output=True, timeout=60, check=False)

    def agree(self, kind: str, path: Path, exact: bool = False) -> None:
        result = self.fingerprint("DX" if exact else kind, path)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.strip(), xsh_prepared.fingerprint(path, kind, exact=exact) or "null")
        self.assertEqual(list(self.scratch.iterdir()), [], "the fingerprint wrote scratch")

    def test_every_kind_matches_the_reference(self):
        self.agree("D", self.tree)
        self.agree("D", self.tree, exact=True)
        self.assertNotEqual(xsh_prepared.fingerprint(self.tree, "D"), xsh_prepared.fingerprint(self.tree, "D", exact=True))
        self.agree("F", self.tree / "bin/tool")
        self.agree("F", self.tree / "bin/empty")
        self.agree("S", self.tree / "bin/tool")
        self.agree("F", self.tree / "dangling")
        self.agree("K", self.tree / "caf\u00e9")

    def test_a_missing_or_mismatched_path_has_no_fingerprint(self):
        self.agree("F", self.tree / "absent")
        self.agree("D", self.tree / "bin/tool")
        self.agree("F", self.tree)
        self.agree("D", self.tree / "__pycache__")

    def test_a_file_body_that_cannot_be_read_returns_an_error_and_no_digest(self):
        if os.geteuid() == 0:
            self.skipTest("root reads any file")
        (self.tree / "lib/sub/zzz").write_text("unreadable")
        (self.tree / "lib/sub/zzz").chmod(0)
        result = self.fingerprint("D", self.tree)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(result.stdout, "")
        self.assertIn("Permission denied", result.stderr)
        sparse = self.fingerprint("S", self.tree / "lib/sub/zzz")
        self.assertEqual(sparse.stdout.strip(), xsh_prepared.fingerprint(self.tree / "lib/sub/zzz", "S"))

    def test_a_special_file_returns_an_error_and_no_digest(self):
        os.mkfifo(self.tree / "pipe")
        result = self.fingerprint("D", self.tree)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(result.stdout, "")
        self.assertIn("unverifiable special file", result.stderr)
        with self.assertRaises(ValueError):
            xsh_prepared.fingerprint(self.tree, "D")


if __name__ == "__main__":
    unittest.main()
