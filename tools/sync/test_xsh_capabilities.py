"""sync_capabilities.xsh on synthetic inventories, replayed against fixtures recorded from `capabilities.py --doctor`."""

import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

SOURCE = Path(__file__).resolve().parent
sys.path.insert(0, str(SOURCE))
import xsh_prepared  # noqa: E402
XSH, XSH_BUILDLIB = xsh_prepared.runtime()
HARNESSES = ("zeta", "codex", "alpha", "pi-subagent-bridge", "devin-free")


@unittest.skipUnless(XSH, xsh_prepared.unavailable())
class CapabilityTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name).resolve()
        self.env = xsh_prepared.environment(self.root, XSH_MODULE_PATH=f"{XSH_BUILDLIB}:{SOURCE}")
        self.fixture = xsh_prepared.Fixture(self, self.root)

    def run_doctor(self, arguments):
        if self.fixture.executor == "python":
            argv = [sys.executable, "-I", str(SOURCE / "capabilities.py"), "--doctor", "--policy", *arguments[:1], "--switches", *arguments[1:]]
        else:
            argv = [XSH, str(SOURCE / "test_capabilities_driver.xsh"), "--", *arguments]
        return subprocess.run(argv, env=self.env, text=True, capture_output=True, timeout=60, check=False)

    def both(self, policy, switches):
        (self.root / "policy.json").write_text(json.dumps(policy) if not isinstance(policy, str) else policy)
        (self.root / "harnesses.json").write_text(json.dumps(switches))
        arguments = [str(self.root / "policy.json"), str(self.root / "harnesses.json")]
        result = self.run_doctor(arguments)
        if result.returncode:
            reason = result.stderr.strip().splitlines()[0]
            for prefix in ("capabilities: ", "err: CapabilityError.Invalid: "):
                reason = reason.removeprefix(prefix)
            if reason.startswith("invalid JSON in "):
                reason = reason.split(": ", 1)[0] + ": "
            self.fixture.check({"failed": True, "reason": reason})
            return None
        self.fixture.check({"failed": False, "stdout": result.stdout})
        return result.stdout.splitlines()

    def capability(self, ident, label, **status):
        full = dict.fromkeys(("zeta", "codex", "alpha"), "manual") | status
        evidence = {name: f"check-{name}" for name, value in full.items() if value == "verified"}
        return {"id": ident, "label": label, "status": full, "evidence": evidence}

    def capabilities(self):
        return {"capabilities": [self.capability("a", "resume", zeta="unverified", alpha="unverified"),
                                 self.capability("b", "fork", zeta="unverified", codex="verified"),
                                 self.capability("c", "hooks", alpha="unsupported")]}

    def test_lines_follow_switchboard_and_inventory_order(self):
        policy = self.capabilities()
        switches = dict.fromkeys(HARNESSES, True)
        self.assertEqual(self.both(policy, switches), ["zeta: unverified resume, fork", "alpha: unverified resume"])
        self.assertEqual(self.both(policy, dict(switches, zeta=False)), ["alpha: unverified resume"])

    def test_invalid_inventories_fail(self):
        switches = dict.fromkeys(HARNESSES, True)
        good = self.capability("a", "resume")
        for policy in ({}, {"capabilities": {}}, {"capabilities": [1]}, {"capabilities": [{"id": "a"}]},
                       {"capabilities": [dict(good, status={"zeta": "manual"})]},
                       {"capabilities": [dict(good, status=dict(good["status"], zeta="maybe"))]},
                       {"capabilities": [dict(good, status=dict(good["status"], zeta="verified"))]},
                       {"capabilities": [dict(good, evidence=[])]},
                       {"capabilities": [dict(good, evidence={"other": "x"})]}, "{not json"):
            self.assertIsNone(self.both(policy, switches), policy)
        self.assertEqual(self.both({"capabilities": [dict(good, evidence=None)]}, switches), [])
        self.assertIsNone(self.both({"capabilities": []}, dict(switches, zeta="yes")))

    @unittest.skipIf(xsh_prepared.recording(), "replays a recorded fixture")
    def test_a_corrupted_fixture_fails_the_replay(self):
        source = xsh_prepared.FIXTURES / self.fixture.module / "CapabilityTests.test_lines_follow_switchboard_and_inventory_order.json"
        recorded = json.loads(source.read_text())[0]
        directory = self.root / "corrupted"
        directory.mkdir()

        def replays(observation):
            (directory / self.fixture.path.name).write_text(json.dumps([observation]))
            self.fixture = xsh_prepared.Fixture(self, self.root, directory)
            self.both(self.capabilities(), dict.fromkeys(HARNESSES, True))

        replays(recorded)
        with self.assertRaises(self.failureException):
            replays({**recorded, "stdout": recorded["stdout"] + "x"})
        with self.assertRaises(self.failureException):
            replays({**recorded, "failed": True})

if __name__ == "__main__":
    unittest.main()
