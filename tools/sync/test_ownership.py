"""The ownership record's location and the fold of an earlier record into it, on real files."""

from __future__ import annotations

from collections.abc import Iterator
from contextlib import contextmanager
import errno
import fcntl
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import ownership
from ownership import journal_path, link_location, location, manifest_path, migration, settle


class Crash(Exception):
    """A simulated kill between two writes."""


@contextmanager
def crash_at(step: int) -> Iterator[None]:
    """Kill the fold before its write number `step`, counting each publish, unlink and rmdir."""
    writes = 0

    def counted(original):
        def write(*args, **kwargs):
            nonlocal writes
            if writes == step:
                raise Crash()
            writes += 1
            return original(*args, **kwargs)
        return write

    with patch.object(ownership, "_publish", counted(ownership._publish)), \
            patch.object(Path, "unlink", counted(Path.unlink)), patch.object(Path, "rmdir", counted(Path.rmdir)):
        yield


def proof(fingerprint: str) -> dict[str, str]:
    return {"kind": "F", "fingerprint": fingerprint}


class DurableSyncTests(unittest.TestCase):
    def test_macos_gets_the_flush_its_durability_names_and_linux_gets_fsync(self):
        """The host kernel accepts both requests on a real file; each platform issues the call its durability names."""
        calls: list[tuple[str, int]] = []

        def record_fcntl(fd: int, command: int) -> None:
            calls.append(("fcntl", command))

        def record_fsync(fd: int) -> None:
            calls.append(("fsync", fd))

        with tempfile.TemporaryFile() as handle:
            fd = handle.fileno()
            for durability in ("barrier", "full"):
                ownership.durable_sync(fd, durability)
            with patch.object(ownership.fcntl, "fcntl", record_fcntl), \
                    patch.object(ownership.fcntl, "F_FULLFSYNC", 51, create=True), \
                    patch.object(ownership.os, "fsync", record_fsync):
                for platform in ("darwin", "linux"):
                    with patch.object(ownership.sys, "platform", platform):
                        for durability in ("barrier", "full"):
                            ownership.durable_sync(fd, durability)
        self.assertEqual(calls, [("fcntl", 85), ("fcntl", 51), ("fsync", fd), ("fsync", fd)])


class LocationTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name).resolve()
        self.home = self.root / "home"
        self.home.mkdir()

    def test_the_home_record_follows_xdg_state_home_unless_dl_owned_file_names_one(self):
        home = self.home
        self.assertEqual(location({}, home), home / ".local/state/sync/dl-owned")
        self.assertEqual(location({"XDG_STATE_HOME": ""}, home), home / ".local/state/sync/dl-owned")
        self.assertEqual(location({"XDG_STATE_HOME": "/state"}, home), Path("/state/sync/dl-owned"))
        self.assertEqual(location({"XDG_STATE_HOME": "/state", "DL_OWNED_FILE": "/custom"}, home), Path("/custom"))
        self.assertEqual(location({"DL_OWNED_FILE": ""}, home), home / ".local/state/sync/dl-owned")

    def test_links_into_the_home_share_its_record_and_an_alternate_target_keeps_its_own(self):
        env = {"XDG_STATE_HOME": str(self.root / "state")}
        alias = self.root / "alias"
        alias.symlink_to(self.home)
        other = self.root / "other"
        other.mkdir()
        self.assertEqual(link_location(env, self.home, self.home), self.root / "state/sync/dl-owned")
        self.assertEqual(link_location(env, self.home, alias), self.root / "state/sync/dl-owned")
        self.assertEqual(link_location(env, self.home, other), other / ".local/state/sync/dl-owned")
        self.assertEqual(link_location({**env, "DL_OWNED_FILE": "/custom"}, self.home, other), Path("/custom"))


class SettleTests(unittest.TestCase):
    """`settle` folds `$HOME/.local/state/sync/dl-owned` into `$XDG_STATE_HOME/sync/dl-owned`."""

    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name).resolve()
        self.home = self.root / "home"
        self.env = {"HOME": str(self.home), "XDG_STATE_HOME": str(self.root / "state")}
        self.record = self.root / "state/sync/dl-owned"
        self.previous = self.home / ".local/state/sync/dl-owned"

    def family(self, record: Path, lines: list[str], proofs: dict[str, dict[str, str]] | None = None,
               pending: dict[str, bytes] | None = None, mode: int = 0o644) -> None:
        record.parent.mkdir(parents=True, exist_ok=True)
        record.write_text("".join(line + "\n" for line in lines))
        record.chmod(mode)
        if proofs is not None:
            manifest_path(record).write_text(json.dumps({"schema": 1, "entries": proofs}))
        for name, payload in (pending or {}).items():
            journal_path(record).mkdir(exist_ok=True)
            (journal_path(record) / name).write_bytes(payload)

    def files(self) -> dict[str, bytes]:
        found = {}
        for directory in (self.root / "state", self.home):
            for path in sorted(directory.rglob("*")) if directory.exists() else ():
                if path.is_file() and not path.name.endswith(".lock"):
                    found[str(path.relative_to(self.root))] = path.read_bytes()
        return found

    def union(self) -> tuple[set[str], dict[str, dict[str, str]], dict[str, bytes]]:
        lines: set[str] = set()
        proofs: dict[str, dict[str, str]] = {}
        pending: dict[str, bytes] = {}
        for record in (self.previous, self.record):
            if record.exists():
                lines |= {line for line in record.read_text().split("\n") if line}
            if manifest_path(record).exists():
                for key, value in json.loads(manifest_path(record).read_text())["entries"].items():
                    self.assertEqual(proofs.setdefault(key, value), value)
            if journal_path(record).exists():
                for entry in journal_path(record).iterdir():
                    self.assertEqual(pending.setdefault(entry.name, entry.read_bytes()), entry.read_bytes())
        return lines, proofs, pending

    def both(self) -> None:
        self.family(self.previous, ["F\t/home/link", "E\t/home/dir", "D\t/home/shared"],
                    {"/home/link": proof("l"), "/home/shared": proof("s")}, {"a.json": b"pending-a\n"}, mode=0o600)
        self.family(self.record, ["D\t/home/tool", "D\t/home/shared"],
                    {"/home/tool": proof("t"), "/home/shared": proof("s")}, {"b.json": b"pending-b\n"})

    def test_adopts_an_earlier_record_with_its_proofs_journal_and_mode(self):
        self.family(self.previous, ["F\t/home/link", "garbage line"], {"/home/link": proof("l")}, {"a.json": b"pending\n"}, mode=0o600)
        before = self.files()
        settle(self.env, self.home)
        self.assertEqual(self.record.read_bytes(), before["home/.local/state/sync/dl-owned"])
        self.assertEqual(self.record.stat().st_mode & 0o777, 0o600)
        self.assertEqual(json.loads(manifest_path(self.record).read_text())["entries"], {"/home/link": proof("l")})
        self.assertEqual((journal_path(self.record) / "a.json").read_bytes(), b"pending\n")
        self.assertFalse(any(os.path.lexists(path) for path in (self.previous, manifest_path(self.previous), journal_path(self.previous))))

    def test_merges_disjoint_records_proofs_and_journals(self):
        self.both()
        settle(self.env, self.home)
        self.assertEqual(self.record.read_text().splitlines(), ["D\t/home/tool", "D\t/home/shared", "F\t/home/link", "E\t/home/dir"])
        self.assertEqual(self.record.stat().st_mode & 0o777, 0o644)
        self.assertEqual(json.loads(manifest_path(self.record).read_text())["entries"],
                         {"/home/link": proof("l"), "/home/shared": proof("s"), "/home/tool": proof("t")})
        self.assertEqual(sorted(entry.name for entry in journal_path(self.record).iterdir()), ["a.json", "b.json"])
        self.assertFalse(self.previous.exists() or manifest_path(self.previous).exists() or journal_path(self.previous).exists())
        settled = self.files()
        settle(self.env, self.home)
        self.assertEqual(self.files(), settled)

    def test_disagreeing_proofs_or_pending_links_are_refused_untouched(self):
        cases = {
            "proof": ({"/home/x": proof("old")}, {}, {"/home/x": proof("new")}, {}, "/home/x"),
            "journal": ({}, {"a.json": b"old"}, {}, {"a.json": b"new"}, f"{journal_path(self.previous)}/a.json"),
        }
        for name, (old_proofs, old_pending, proofs, pending, disputed) in cases.items():
            with self.subTest(name):
                self.family(self.previous, ["F\t/home/x"], old_proofs, old_pending)
                self.family(self.record, ["F\t/home/y"], proofs, pending)
                before = self.files()
                with self.assertRaises(RuntimeError) as refused:
                    settle(self.env, self.home)
                self.assertEqual(str(refused.exception),
                                 f"ownership records conflict: {self.previous} and {self.record} disagree on {disputed}; "
                                 "reconcile them by hand or set DL_OWNED_FILE to one record")
                self.assertEqual(self.files(), before)
                self.assertEqual([path for path in self.root.rglob(".sync-settle-*")], [])
                for record in (self.previous, self.record):
                    for path in (record, manifest_path(record)):
                        path.unlink(missing_ok=True)
                    if journal_path(record).exists():
                        for entry in journal_path(record).iterdir():
                            entry.unlink()
                        journal_path(record).rmdir()

    def test_a_kill_between_any_two_writes_loses_nothing_and_the_next_run_finishes(self):
        for name, prepare in (("adopt", lambda: self.family(self.previous, ["F\t/home/link"], {"/home/link": proof("l")},
                                                            {"a.json": b"pending\n"}, mode=0o600)),
                              ("merge", self.both)):
            prepare()
            expected_union = self.union()
            settle(self.env, self.home)
            expected = self.files()
            step = 0
            while True:
                for path in sorted(self.root.rglob("*"), reverse=True):
                    if path.is_dir() and not path.is_symlink():
                        path.rmdir()
                    else:
                        path.unlink()
                prepare()
                with self.subTest(name, step=step):
                    with crash_at(step):
                        try:
                            settle(self.env, self.home)
                            finished = True
                        except Crash:
                            finished = False
                    self.assertEqual(self.union(), expected_union)
                    settle(self.env, self.home)
                    self.assertEqual(self.files(), expected)
                if finished:
                    break
                step += 1
            self.assertGreaterEqual(step, 5)
            for path in sorted(self.root.rglob("*"), reverse=True):
                if path.is_dir() and not path.is_symlink():
                    path.rmdir()
                else:
                    path.unlink()

    def test_the_fold_holds_both_writer_leases(self):
        self.both()
        held = []
        compare = ownership._compare

        def probe(record: Path, previous: Path):
            for lock in (Path(str(record) + ".lock"), Path(str(previous) + ".lock")):
                fd = os.open(lock, os.O_RDWR)
                try:
                    with self.assertRaises(BlockingIOError):
                        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
                    held.append(lock)
                finally:
                    os.close(fd)
            return compare(record, previous)

        with patch.object(ownership, "_compare", probe):
            settle(self.env, self.home)
        self.assertEqual(held, [Path(str(self.record) + ".lock"), Path(str(self.previous) + ".lock")])
        self.assertFalse(self.previous.exists())

    def spellings(self) -> dict[str, Path]:
        """Other names this host gives `$HOME/.local/state` without a symlink: the macOS firmlink and a case variant."""
        state = self.home / ".local/state"
        state.mkdir(parents=True, exist_ok=True)
        identity = (state.stat().st_dev, state.stat().st_ino)
        found = {}
        for name, path in (("firmlink", Path("/System/Volumes/Data" + str(state))), ("case", self.home / ".local/State")):
            try:
                if (path.stat().st_dev, path.stat().st_ino) == identity:
                    found[name] = path
            except OSError:
                pass
        return found

    def settle_in_child(self, env: dict[str, str]) -> subprocess.CompletedProcess[str]:
        """Settle in a child process, so a fold that waits on its own lease fails this test instead of hanging the suite."""
        code = "import json, sys; from pathlib import Path; import ownership; ownership.settle(json.loads(sys.argv[1]), Path(sys.argv[2]))"
        return subprocess.run([sys.executable, "-c", code, json.dumps(env), str(self.home)], text=True, capture_output=True, timeout=60,
                              env={**os.environ, "PYTHONPATH": str(Path(__file__).resolve().parent)})

    def test_one_directory_under_two_names_is_never_folded_into_itself(self):
        self.family(self.previous, ["F\t/home/link"], {"/home/link": proof("l")}, {"a.json": b"pending\n"})
        (self.root / "alias").symlink_to(self.home / ".local/state")
        before = self.files()
        names = {"unset": None, "explicit": self.home / ".local/state", "symlink": self.root / "alias", **self.spellings()}
        for name, state in names.items():
            env = {"HOME": str(self.home)} | ({} if state is None else {"XDG_STATE_HOME": str(state)})
            with self.subTest(name):
                self.assertIsNone(migration(env, self.home))
                settled = self.settle_in_child(env)
                self.assertEqual(settled.returncode, 0, settled.stderr)
                self.assertEqual(self.files(), before)
        for name in ("firmlink", "case"):
            with self.subTest(name):
                if name not in names:
                    self.skipTest(f"no {name} spelling of {self.home / '.local/state'} on this filesystem")

    def test_the_fold_refuses_one_record_under_two_names_before_any_write(self):
        self.family(self.previous, ["F\t/home/link"], {"/home/link": proof("l")}, {"a.json": b"pending\n"})
        before = self.files()
        spellings = self.spellings()
        for name in ("same", "firmlink", "case"):
            with self.subTest(name):
                if name != "same" and name not in spellings:
                    self.skipTest(f"no {name} spelling of {self.home / '.local/state'} on this filesystem")
                record = self.previous if name == "same" else spellings[name] / "sync/dl-owned"
                with self.assertRaisesRegex(ValueError, f"^refusing to fold {self.previous} into itself as {record}$"):
                    ownership._fold(record, self.previous)
                self.assertEqual(self.files(), before)

    def test_dl_owned_file_is_never_settled(self):
        self.family(self.previous, ["F\t/home/link"])
        legacy = self.root / "state/make/dl-owned"
        legacy.parent.mkdir(parents=True)
        legacy.write_text("F\t/home/legacy\n")
        before = self.files()
        settle({**self.env, "DL_OWNED_FILE": str(self.root / "custom")}, self.home)
        self.assertEqual(self.files(), before)
        self.assertFalse((self.root / "custom").exists())

    def test_symlinked_state_is_refused(self):
        outside = self.root / "outside"
        outside.write_text("F\t/home/x\n")
        self.previous.parent.mkdir(parents=True)
        self.previous.symlink_to(outside)
        with self.assertRaisesRegex(ValueError, "refusing symlinked ownership state"):
            settle(self.env, self.home)
        self.assertTrue(self.previous.is_symlink())
        self.assertFalse(self.record.exists())

    def test_a_pre_sync_record_is_adopted_only_when_no_record_remains(self):
        legacy = self.root / "state/make/dl-owned"
        legacy.parent.mkdir(parents=True)
        legacy.write_text("F\t/home/legacy\n")
        self.family(self.previous, ["F\t/home/link"])
        settle(self.env, self.home)
        self.assertEqual(self.record.read_text(), "F\t/home/link\n")
        self.assertEqual(legacy.read_text(), "F\t/home/legacy\n")
        self.record.unlink()
        settle(self.env, self.home)
        self.assertEqual(self.record.read_text(), "F\t/home/legacy\n")
        self.assertFalse(legacy.exists())

    def test_migration_reports_what_settle_would_do_without_changing_anything(self):
        legacy = self.root / "state/make/dl-owned"
        self.assertIsNone(migration(self.env, self.home))
        legacy.parent.mkdir(parents=True)
        legacy.write_text("F\t/home/legacy\n")
        self.assertEqual(migration(self.env, self.home), f"{legacy} is not adopted as {self.record}; run apply to migrate")
        self.both()
        (journal_path(self.record) / "a.json").write_bytes(b"other\n")
        state = sorted(self.root.rglob("*"))
        before = self.files()
        with self.assertRaisesRegex(RuntimeError, f"^ownership records conflict: {self.previous} and {self.record} disagree on "):
            migration(self.env, self.home)
        (journal_path(self.record) / "a.json").unlink()
        state.remove(journal_path(self.record) / "a.json")
        del before[str((journal_path(self.record) / "a.json").relative_to(self.root))]
        self.assertEqual(migration(self.env, self.home), f"{self.previous} is not folded into {self.record}; run apply to migrate")
        self.assertIsNone(migration({**self.env, "DL_OWNED_FILE": str(self.root / "custom")}, self.home))
        self.assertIsNone(migration({"HOME": str(self.home)}, self.home))
        self.assertEqual((sorted(self.root.rglob("*")), self.files()), (state, before))
        settle(self.env, self.home)
        self.assertIsNone(migration(self.env, self.home))


    @unittest.skipIf(os.geteuid() == 0, "root reads a directory whatever its mode")
    def test_an_unreadable_earlier_state_directory_fails_closed(self):
        self.family(self.previous, ["F\t/home/link"], {"/home/link": proof("l")})
        self.previous.parent.chmod(0)
        self.addCleanup(self.previous.parent.chmod, 0o755)
        for operation in (migration, settle):
            with self.assertRaises(OSError) as refused:
                operation(self.env, self.home)
            self.assertEqual((refused.exception.errno, refused.exception.filename), (errno.EACCES, str(self.previous)))
            self.assertEqual(str(refused.exception), f"{self.previous}: Permission denied (os error 13)")
        self.previous.parent.chmod(0o755)
        self.assertEqual(self.previous.read_text(), "F\t/home/link\n")
        self.assertFalse(self.record.exists())

    def test_record_lines_fold_byte_for_byte(self):
        self.previous.parent.mkdir(parents=True)
        self.previous.write_bytes(b"F\t/home/caf\xe9\nF\t/home/cr\r\nF\t/home/x\n")
        self.record.parent.mkdir(parents=True)
        self.record.write_bytes(b"F\t/home/x\n")
        settle(self.env, self.home)
        self.assertEqual(self.record.read_bytes(), b"F\t/home/x\nF\t/home/caf\xe9\nF\t/home/cr\r\n")

    def test_a_path_claimed_as_two_kinds_keeps_both_as_one_shared_record_would(self):
        self.family(self.previous, ["D\t/home/x"], {"/home/x": {"kind": "D", "fingerprint": "d"}})
        self.family(self.record, ["F\t/home/x"])
        settle(self.env, self.home)
        self.assertEqual(self.record.read_text(), "F\t/home/x\nD\t/home/x\n")
        self.assertEqual(ownership.records(self.record), {("F", Path("/home/x")), ("D", Path("/home/x"))})
        self.assertEqual(ownership.read_manifest(self.record), {"/home/x": {"kind": "D", "fingerprint": "d"}})

    def test_a_pre_sync_record_is_never_adopted_over_one_that_appeared(self):
        legacy = self.root / "state/make/dl-owned"
        legacy.parent.mkdir(parents=True)
        legacy.write_text("F\t/home/legacy\n")
        self.record.parent.mkdir(parents=True)
        self.record.write_text("F\t/home/new\n")
        with patch.object(ownership, "_adoptable", lambda record, legacy: True), self.assertRaises(FileExistsError):
            settle(self.env, self.home)
        self.assertEqual((self.record.read_text(), legacy.read_text()), ("F\t/home/new\n", "F\t/home/legacy\n"))

    def test_a_pre_sync_record_swapped_for_a_symlink_after_its_check_is_never_followed(self):
        legacy = self.root / "state/make/dl-owned"
        legacy.parent.mkdir(parents=True)
        legacy.write_text("F\t/home/legacy\n")
        outside = self.root / "outside"
        outside.write_text("F\t/home/outside\n")
        checks = []
        adoptable = ownership._adoptable

        def swapped(record: Path, found: Path) -> bool:
            checks.append(adoptable(record, found))
            if len(checks) == 2:
                found.unlink()
                found.symlink_to(outside)
            return checks[-1]

        with patch.object(ownership, "_adoptable", swapped):
            settle(self.env, self.home)
        self.assertEqual(checks, [True, True])
        self.assertTrue(self.record.is_symlink())
        self.assertEqual(outside.stat().st_nlink, 1)

    def test_state_of_the_wrong_kind_found_while_folding_is_refused(self):
        (self.root / "directory").mkdir()
        (self.root / "file").write_text("F\t/home/x\n")
        for read, path in ((ownership._lines, self.root / "directory"), (ownership._pending, self.root / "file")):
            with self.subTest(read.__name__), self.assertRaisesRegex(ValueError, f"^invalid ownership state: {path}$"):
                read(path)
        self.assertEqual((ownership._lines(self.root / "missing"), ownership._pending(self.root / "missing")), ([], {}))

    def test_a_failed_publish_closes_its_descriptor_removes_its_temporary_and_keeps_the_first_error(self):
        target = self.root / "published"
        for name, failing in (("fchmod", "fchmod"), ("replace", "replace")):
            with self.subTest(name):
                before = len(os.listdir("/dev/fd"))
                with patch.object(os, failing, side_effect=OSError(f"{name} failed")), \
                        patch.object(os, "unlink", side_effect=OSError("unlink failed")), \
                        self.assertRaisesRegex(OSError, f"^{name} failed$") as caught:
                    ownership._publish(target, b"payload", 0o600)
                self.assertEqual(len(os.listdir("/dev/fd")), before)
                [note] = caught.exception.__notes__
                self.assertRegex(note, rf"^leaving {self.root}/\.sync-settle-\w+: unlink failed$")
                for leftover in self.root.glob(".sync-settle-*"):
                    leftover.unlink()
        ownership._publish(target, b"payload", 0o600)
        self.assertEqual((target.read_bytes(), target.stat().st_mode & 0o777), (b"payload", 0o600))
        self.assertEqual(list(self.root.glob(".sync-settle-*")), [])

    def test_unsafe_or_unknown_state_is_refused_untouched(self):
        legacy = self.root / "state/make/dl-owned"
        cases = {
            "legacy symlink": (lambda: (legacy.parent.mkdir(parents=True), (self.root / "elsewhere").write_text("F\t/home/x\n"),
                                        legacy.symlink_to(self.root / "elsewhere")),
                               ValueError, f"symlinked legacy ownership record: {legacy}"),
            "previous directory": (lambda: self.previous.mkdir(parents=True), ValueError, f"invalid ownership state: {self.previous}"),
            "record symlink": (lambda: (self.family(self.previous, ["F\t/home/x"]), self.record.parent.mkdir(parents=True),
                                        (self.root / "elsewhere").write_text("F\t/home/y\n"), self.record.symlink_to(self.root / "elsewhere")),
                               ValueError, f"refusing symlinked ownership state: {self.record}"),
            "manifest schema": (lambda: (self.family(self.previous, ["F\t/home/x"]),
                                         manifest_path(self.previous).write_text('{"schema": 2, "entries": {}}')),
                                ValueError, f"unrecognized ownership manifest: {manifest_path(self.previous)}"),
            "proof kind": (lambda: (self.family(self.previous, ["F\t/home/x"], {"/home/x": {"kind": "F", "fingerprint": "same"}}),
                                    self.family(self.record, ["D\t/home/x"], {"/home/x": {"kind": "D", "fingerprint": "same"}})),
                           RuntimeError, f"ownership records conflict: {self.previous} and {self.record} disagree on /home/x; "
                                         "reconcile them by hand or set DL_OWNED_FILE to one record"),
        }
        for name, (prepare, error, message) in cases.items():
            with self.subTest(name):
                for path in sorted(self.root.rglob("*"), reverse=True):
                    path.rmdir() if path.is_dir() and not path.is_symlink() else path.unlink()
                prepare()
                state = sorted(self.root.rglob("*"))
                before = self.files()
                for operation in (migration, settle):
                    with self.assertRaises(error) as refused:
                        operation(self.env, self.home)
                    self.assertEqual(str(refused.exception), message)
                    if operation is migration:
                        self.assertEqual(sorted(self.root.rglob("*")), state)
                    self.assertEqual(self.files(), before)

    def test_extra_manifest_keys_are_read_and_not_carried_into_the_fold(self):
        self.family(self.previous, ["F\t/home/x"])
        manifest_path(self.previous).write_text(json.dumps({"schema": 1, "entries": {"/home/x": proof("x")}, "note": "kept by hand"}))
        settle(self.env, self.home)
        self.assertEqual(json.loads(manifest_path(self.record).read_text()), {"schema": 1, "entries": {"/home/x": proof("x")}})


if __name__ == "__main__":
    unittest.main()
