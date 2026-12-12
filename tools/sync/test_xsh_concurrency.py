"""Run two real sync processes on one home through the public launcher, offline: they serialize on the writer lease.

A replay never runs Python: only XSH runs contend, and a pair with Python hands the home between its two runs through
`XshRecoveryFixture.relay`, restored from or checked against the recorded fixture.
"""

from __future__ import annotations

import functools
import json
import sys
import unittest
from collections.abc import Callable, Mapping
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import xsh_prepared  # noqa: E402
from test_xsh_recovery import EXECUTORS, XshRecoveryFixture  # noqa: E402

PAIRS = tuple((first, second) for first in EXECUTORS for second in EXECUTORS)


class XshConcurrencyTests(XshRecoveryFixture):
    """A first run holds the writer lease at a gate while a second run of either executor waits for it."""

    def pairs(self) -> tuple[tuple[str, str], ...]:
        """The pairings with a run this test starts: a replay leaves out Python's own pairing."""
        return tuple(pair for pair in PAIRS if set(pair) & set(self.runnable()))

    def contend(self, first: tuple[str, list[str]], second: tuple[str, list[str]], prepare: Callable[[], None], arm: Callable[[], str]):
        """Start the first run, wait until it holds the lease at its gate, then start the second and wait until it waits on the lease."""
        self.reset_home()
        prepare()
        name = arm()
        holder = self.start(first[0], *first[1], "--json")
        self.reached(name, holder)
        waiter = self.start(second[0], *second[1], "--json")
        self.until(lambda: self.waiting_on_lease(waiter), waiter, "the writer lease")
        self.assertIsNone(holder.process.poll())
        return name, holder, waiter

    def serialized(self, first: list[str], second: list[str], prepare: Callable[[], None], arm: Callable[[], str],
                   states: tuple[Mapping[str, str], Mapping[str, str]]):
        """The waiter starts only after the holder finished; the home equals the two runs made one after the other.

        The two runs one after the other hand the home on through `relay()`, and `states` are the task states each reports.
        Runs contend only when this test starts both, so on replay a pairing with Python is the XSH run on the home the
        recorded Python run left, or the XSH run whose home the recorded Python run took over.
        """
        for pair in self.pairs():
            with self.subTest(first=pair[0], second=pair[1]):
                self.reset_home()
                prepare()
                reports = self.relay([(pair[0], functools.partial(self.tasks, pair[0], *first)),
                                      (pair[1], functools.partial(self.tasks, pair[1], *second))])
                reference = self.snapshot()
                if set(pair) <= set(self.runnable()):
                    name, holder, waiter = self.contend((pair[0], first), (pair[1], second), prepare, arm)
                    self.release_gate(name)
                    reports = [self.task_lines(self.finish(holder)), self.task_lines(self.finish(waiter))]
                    self.disarm(name)
                    self.assertEqual(self.snapshot(), reference)
                for report, expected in zip(reports, states):
                    if report is not None:
                        self.assertEqual({task: line["state"] for task, line in report.items()}, expected)
                self.assertEqual(self.leftovers(), [])
                self.assertEqual(self.unverified(), [])

    def killed_holder(self, command: list[str], task: str, prepare: Callable[[], None], arm: Callable[[], str]):
        """SIGKILL the holder at its gate; the waiter takes the lease, recovers and leaves an uninterrupted run's home.

        A pairing with Python also hands the home of a holder killed with no waiter to the waiter's executor through
        `relay()`; it contends only while recording.
        """
        for pair in self.pairs():
            with self.subTest(killed=pair[0], waiting=pair[1]):
                reference = self.reference(pair[1], prepare, command) if pair[1] in self.runnable() else {}
                if set(pair) <= set(self.runnable()):
                    name, holder, waiter = self.contend((pair[0], command), (pair[1], command), prepare, arm)
                    self.kill(holder)
                    self.assertEqual(self.task_lines(self.finish(waiter))[task]["state"], "applied")
                    self.disarm(name)
                    self.restore_sources()
                    self.took_over(pair[1], task, reference)
                if "python" in pair:
                    self.reset_home()
                    prepare()
                    self.relay([(pair[0], functools.partial(self.interrupt, pair[0], command, arm)),
                                (pair[1], functools.partial(self.take_over, pair[1], command, task, reference))])

    def take_over(self, executor: str, command: list[str], task: str, reference: dict[str, tuple[object, ...]]):
        self.assertEqual(self.tasks(executor, *command)[task]["state"], "applied")
        self.took_over(executor, task, reference)

    def took_over(self, executor: str, task: str, reference: dict[str, tuple[object, ...]]):
        self.assertEqual(self.snapshot(), reference)
        self.assertEqual(self.leftovers(), [])
        self.assertEqual(self.unverified(), [])
        self.settled(executor, [task])

    def pinact(self) -> str:
        """Block the links task in its pre-link migration, which both executors run under the writer lease."""
        self._script("dotfiles/migrate-pinact.sh", f"#!/bin/sh\n{self.gate('pinact')}\nexit 0\n")
        return "pinact"

    def test_links_runs_serialize(self):
        self.serialized(["links"], ["links"], lambda: None, self.pinact, ({"links": "applied"}, {"links": "current"}))

    def test_tools_runs_with_overlapping_selections_serialize(self):
        """The holder stalls downloading bctl after installing fd; the waiter then finds fd current and installs git."""
        gh = self.root / "bin/gh"

        def prepare():
            self.bctl_release()

        def arm():
            gate = self.gate("download")
            gh.write_text(gh.read_text().replace('case "$1 $2" in', f'case "$1 $2 $7" in "release download "*.tar.xz) {gate} ;; esac\ncase "$1 $2" in', 1))
            return "download"

        self.serialized(["tools", "fd", "bctl"], ["tools", "git", "fd"], prepare, arm,
                        ({"tool:fd": "applied", "tool:bctl": "applied"}, {"tool:fd": "applied", "tool:git": "applied"}))

    def test_a_killed_links_holder_is_recovered_by_the_waiter(self):
        """The holder dies with its first link journaled but unrecorded; the waiter recovers it."""
        def arm():
            self.gate("link")
            self.inject("link_apply.py", 'owner.add("F", action.path)', "link", before=True)
            self.inject("sync_links.xsh", 'owner = own(owner, "F", action.path)?', "link", before=True)
            return "link"

        self.killed_holder(["links"], "links", lambda: None, arm)

    def test_a_killed_tools_holder_is_recovered_by_the_waiter(self):
        """The holder dies with fastermod staged in `~/.local/bin`; the waiter installs it and removes the stage."""
        def prepare():
            self.release("fastermod")
            self.complete(self.fixture.executor, "plan")

        def arm():
            self.gate("staged")
            self.inject("installer.py", "staged.chmod(staged.stat().st_mode | 0o111)", "staged", within="def install_binary(")
            self.inject("sync_release_tools.xsh", "staged.chmod(457)?", "staged")
            return "staged"

        self.killed_holder(["tools", "fastermod"], "tool:fastermod", prepare, arm)

    @unittest.skipIf(xsh_prepared.recording(), "replays a recorded fixture")
    def test_a_corrupted_recording_fails_the_replay(self):
        """XSH `links` waiting on a Python holder does not find the recorded home current once one of its links points elsewhere."""
        recorded = json.loads((xsh_prepared.FIXTURES / self.fixture.module / "XshConcurrencyTests.test_links_runs_serialize.json").read_text())
        held = recorded[0]["entries"]
        self.assertEqual(held[".bashrc"], "link ../dotfiles/base/.bashrc")
        held[".bashrc"] = "link ../dotfiles/base/.profile"
        directory = self.root / "corrupted"
        directory.mkdir()
        (directory / self.fixture.path.name).write_text(json.dumps(recorded[:1]))
        self.fixture = xsh_prepared.Fixture(self, self.root, directory)
        self.reset_home()
        with self.assertRaises(self.failureException):
            self.relay([("python", lambda: None), ("xsh", lambda: self.assertEqual(self.tasks("xsh", "links")["links"]["state"], "current"))])


def load_tests(loader, standard_tests, pattern):
    """Run only this module's tests, not the inherited fixture tests."""
    names = [name for name in vars(XshConcurrencyTests) if name.startswith("test_")]
    return unittest.TestSuite(loader.loadTestsFromName(name, XshConcurrencyTests) for name in names)


if __name__ == "__main__":
    unittest.main()
