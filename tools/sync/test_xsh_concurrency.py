"""Run two real sync processes on one home through the public launcher, offline: they serialize on the writer lease."""

from __future__ import annotations

import sys
import unittest
from collections.abc import Callable, Iterator
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from test_xsh_recovery import EXECUTORS, XshRecoveryFixture  # noqa: E402

PAIRS = tuple((first, second) for first in EXECUTORS for second in EXECUTORS)


class XshConcurrencyTests(XshRecoveryFixture):
    """A first run holds the writer lease at a gate while a second run of either executor waits for it."""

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

    def serialized(self, first: list[str], second: list[str], prepare: Callable[[], None],
                   arm: Callable[[], str]) -> Iterator[tuple[dict[str, dict[str, str]], dict[str, dict[str, str]]]]:
        """The waiter starts only after the holder finished; the home equals the two runs made one after the other."""
        for pair in PAIRS:
            with self.subTest(first=pair[0], second=pair[1]):
                self.reset_home()
                prepare()
                for executor, command in zip(pair, (first, second)):
                    self.complete(executor, *command)
                reference = self.snapshot()
                name, holder, waiter = self.contend((pair[0], first), (pair[1], second), prepare, arm)
                self.release_gate(name)
                held = self.task_lines(self.finish(holder))
                waited = self.task_lines(self.finish(waiter))
                self.disarm(name)
                self.assertEqual(self.snapshot(), reference)
                self.assertEqual(self.leftovers(), [])
                self.assertEqual(self.unverified(), [])
                yield held, waited

    def killed_holder(self, command: list[str], task: str, prepare: Callable[[], None], arm: Callable[[], str]):
        """SIGKILL the holder at its gate; the waiter takes the lease, recovers and leaves an uninterrupted run's home."""
        for pair in PAIRS:
            with self.subTest(killed=pair[0], waiting=pair[1]):
                self.reset_home()
                prepare()
                self.complete(pair[1], *command)
                reference = self.snapshot()
                name, holder, waiter = self.contend((pair[0], command), (pair[1], command), prepare, arm)
                self.kill(holder)
                self.assertEqual(self.task_lines(self.finish(waiter))[task]["state"], "applied")
                self.disarm(name)
                self.restore_sources()
                self.assertEqual(self.snapshot(), reference)
                self.assertEqual(self.leftovers(), [])
                self.assertEqual(self.unverified(), [])
                self.settled(pair[1], [task])

    def pinact(self) -> str:
        """Block the links task in its pre-link migration, which both executors run under the writer lease."""
        self._script("dotfiles/migrate-pinact.sh", f"#!/bin/sh\n{self.gate('pinact')}\nexit 0\n")
        return "pinact"

    def test_links_runs_serialize(self):
        for held, waited in self.serialized(["links"], ["links"], lambda: None, self.pinact):
            self.assertEqual((held["links"]["state"], waited["links"]["state"]), ("applied", "current"))

    def test_tools_runs_with_overlapping_selections_serialize(self):
        """The holder stalls downloading bctl after installing fd; the waiter then finds fd current and installs git."""
        gh = self.root / "bin/gh"

        def prepare():
            self.bctl_release()

        def arm():
            gate = self.gate("download")
            gh.write_text(gh.read_text().replace('case "$1 $2" in', f'case "$1 $2 $7" in "release download "*.tar.xz) {gate} ;; esac\ncase "$1 $2" in', 1))
            return "download"

        for held, waited in self.serialized(["tools", "fd", "bctl"], ["tools", "git", "fd"], prepare, arm):
            self.assertEqual({name: task["state"] for name, task in held.items()}, {"tool:fd": "applied", "tool:bctl": "applied"})
            self.assertEqual({name: task["state"] for name, task in waited.items()}, {"tool:fd": "applied", "tool:git": "applied"})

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
            self.complete("python", "plan")

        def arm():
            self.gate("staged")
            self.inject("installer.py", "staged.chmod(staged.stat().st_mode | 0o111)", "staged", within="def install_binary(")
            self.inject("sync_release_tools.xsh", "staged.chmod(457)?", "staged")
            return "staged"

        self.killed_holder(["tools", "fastermod"], "tool:fastermod", prepare, arm)


def load_tests(loader, standard_tests, pattern):
    """Run only this module's tests, not the inherited fixture tests."""
    names = [name for name in vars(XshConcurrencyTests) if name.startswith("test_")]
    return unittest.TestSuite(loader.loadTestsFromName(name, XshConcurrencyTests) for name in names)


if __name__ == "__main__":
    unittest.main()
