"""The ownership record's location and the fold of an earlier record into it, on real files."""

from __future__ import annotations

from collections.abc import Iterator
from contextlib import contextmanager
import fcntl
import json
import os
from pathlib import Path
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
        fold = ownership._fold

        def probe(record: Path, previous: Path) -> None:
            for lock in (Path(str(record) + ".lock"), Path(str(previous) + ".lock")):
                fd = os.open(lock, os.O_RDWR)
                try:
                    with self.assertRaises(BlockingIOError):
                        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
                    held.append(lock)
                finally:
                    os.close(fd)
            fold(record, previous)

        with patch.object(ownership, "_fold", probe):
            settle(self.env, self.home)
        self.assertEqual(held, [Path(str(self.record) + ".lock"), Path(str(self.previous) + ".lock")])
        self.assertFalse(self.previous.exists())

    def test_one_directory_under_two_names_is_never_folded_into_itself(self):
        self.family(self.previous, ["F\t/home/link"], {"/home/link": proof("l")})
        (self.root / "alias").symlink_to(self.home / ".local/state")
        before = self.files()
        for state in (None, self.home / ".local/state", self.root / "alias"):
            env = {"HOME": str(self.home)} | ({} if state is None else {"XDG_STATE_HOME": str(state)})
            with self.subTest(state=state):
                settle(env, self.home)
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


if __name__ == "__main__":
    unittest.main()
