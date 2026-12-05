"""Hand a home one executor produced to the other: it must find everything current and change nothing."""

from __future__ import annotations

import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from test_xsh_recovery import XshRecoveryFixture  # noqa: E402

TOOLS = ["fd", "git", "fastermod", "bctl", "ffmpeg"]


class XshRollbackTests(XshRecoveryFixture):
    """`links` and a tools selection covering a command, a multi-launcher bundle, a release binary and two archive bundles."""

    def produce(self, executor: str):
        self.reset_home()
        self.release("fastermod")
        self.bctl_release()
        self.ffmpeg_release()
        self.complete(executor, "links")
        self.complete(executor, "tools", *TOOLS)

    def adopted(self, producer: str, adopter: str):
        """`plan`, `doctor`, `links` and `tools` by the adopter report no work and leave the home byte for byte, and Python's uninstall checks accept every record."""
        self.produce(producer)
        produced = self.snapshot()
        self.settled(adopter, ["links", *(f"tool:{tool}" for tool in TOOLS)])
        self.assertEqual(self.tasks(adopter, "links"), {"links": {"name": "links", "state": "current", "detail": "links match"}})
        tools = self.tasks(adopter, "tools", *TOOLS)
        self.assertEqual({name: task["state"] for name, task in tools.items()}, {f"tool:{tool}": "applied" for tool in TOOLS})
        self.assertEqual(self.snapshot(), produced)
        self.assertEqual(self.leftovers(), [])
        self.assertEqual(self.unverified(), [])

    def test_python_adopts_an_xsh_home(self):
        self.adopted("xsh", "python")

    def test_xsh_adopts_a_python_home(self):
        self.adopted("python", "xsh")


def load_tests(loader, standard_tests, pattern):
    """Run only this module's tests, not the inherited fixture tests."""
    names = [name for name in vars(XshRollbackTests) if name.startswith("test_")]
    return unittest.TestSuite(loader.loadTestsFromName(name, XshRollbackTests) for name in names)


if __name__ == "__main__":
    unittest.main()
