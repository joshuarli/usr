"""Hand a home one executor produced to the other: it must find everything current and change nothing.

A replay never runs Python: XSH adopts the Python home restored from the recorded fixture, and the home XSH produces is
checked against the one the recorded Python run adopted (`XshRecoveryFixture.relay`).
"""

from __future__ import annotations

import functools
import json
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import xsh_prepared  # noqa: E402
from test_xsh_recovery import XshRecoveryFixture  # noqa: E402

TOOLS = ["fd", "git", "fastermod", "bctl", "ffmpeg"]


class XshRollbackTests(XshRecoveryFixture):
    """`links` and a tools selection covering a command, a multi-launcher bundle, a release binary and two archive bundles."""

    def produce(self, executor: str):
        self.complete(executor, "links")
        self.complete(executor, "tools", *TOOLS)

    def adopt(self, executor: str):
        """`plan`, `doctor`, `links` and `tools` report no work and leave the home byte for byte, and uninstall's checks accept every record."""
        produced = self.snapshot()
        self.settled(executor, ["links", *(f"tool:{tool}" for tool in TOOLS)])
        self.assertEqual(self.tasks(executor, "links"), {"links": {"name": "links", "state": "current", "detail": "links match"}})
        tools = self.tasks(executor, "tools", *TOOLS)
        self.assertEqual({name: task["state"] for name, task in tools.items()}, {f"tool:{tool}": "applied" for tool in TOOLS})
        self.assertEqual(self.snapshot(), produced)
        self.assertEqual(self.leftovers(), [])
        self.assertEqual(self.unverified(), [])

    def adopted(self, producer: str, adopter: str):
        self.reset_home()
        self.release("fastermod")
        self.bctl_release()
        self.ffmpeg_release()
        self.relay([(producer, functools.partial(self.produce, producer)), (adopter, functools.partial(self.adopt, adopter))])

    def test_python_adopts_an_xsh_home(self):
        self.adopted("xsh", "python")

    def test_xsh_adopts_a_python_home(self):
        self.adopted("python", "xsh")

    @unittest.skipIf(xsh_prepared.recording(), "replays a recorded fixture")
    def test_a_corrupted_recording_fails_the_replay(self):
        """XSH does not adopt the recorded Python home unchanged once one of its links points elsewhere."""
        recorded = json.loads((xsh_prepared.FIXTURES / self.fixture.module / "XshRollbackTests.test_xsh_adopts_a_python_home.json").read_text())
        entries = recorded[0]["entries"]
        self.assertEqual(entries[".bashrc"], "link ../dotfiles/base/.bashrc")
        entries[".bashrc"] = "link ../dotfiles/base/.profile"
        directory = self.root / "corrupted"
        directory.mkdir()
        (directory / self.fixture.path.name).write_text(json.dumps(recorded))
        self.fixture = xsh_prepared.Fixture(self, self.root, directory)
        with self.assertRaises(self.failureException):
            self.adopted("python", "xsh")


def load_tests(loader, standard_tests, pattern):
    """Run only this module's tests, not the inherited fixture tests."""
    names = [name for name in vars(XshRollbackTests) if name.startswith("test_")]
    return unittest.TestSuite(loader.loadTestsFromName(name, XshRollbackTests) for name in names)


if __name__ == "__main__":
    unittest.main()
