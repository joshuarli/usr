"""sync_capabilities.xsh against `capabilities.py --doctor` on synthetic inventories."""

import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

SOURCE = Path(__file__).resolve().parent
XSH = os.environ.get("SYNC_LINKS_XSH", "")
XSH_BUILDLIB = os.environ.get("SYNC_LINKS_XSH_BUILDLIB", "")
sys.path.insert(0, str(SOURCE))
import xsh_prepared  # noqa: E402
xsh_prepared.pin()
HARNESSES = ("zeta", "codex", "alpha", "pi-subagent-bridge", "devin-free")


@unittest.skipUnless(XSH and XSH_BUILDLIB, "set SYNC_LINKS_XSH and SYNC_LINKS_XSH_BUILDLIB to test the XSH executor")
class CapabilityTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)

    def both(self, policy, switches):
        (self.root / "policy.json").write_text(json.dumps(policy) if not isinstance(policy, str) else policy)
        (self.root / "harnesses.json").write_text(json.dumps(switches))
        arguments = [str(self.root / "policy.json"), str(self.root / "harnesses.json")]
        python = subprocess.run([sys.executable, "-I", str(SOURCE / "capabilities.py"), "--doctor",
                                 "--policy", arguments[0], "--switches", arguments[1]],
                                text=True, capture_output=True, timeout=60, check=False)
        xsh = subprocess.run([XSH, str(SOURCE / "test_capabilities_driver.xsh"), "--", *arguments],
                             env=dict(os.environ, XSH_MODULE_PATH=f"{XSH_BUILDLIB}:{SOURCE}"),
                             text=True, capture_output=True, timeout=60, check=False)
        self.assertEqual(xsh.returncode != 0, python.returncode != 0, (python.stderr, xsh.stderr))
        if python.returncode:
            reason = python.stderr.strip().removeprefix("capabilities: ")
            if reason.startswith("invalid JSON in "):
                reason = reason.split(": ", 1)[0] + ": "
            self.assertIn(reason, xsh.stderr)
            return None
        self.assertEqual(xsh.stdout, python.stdout)
        return python.stdout.splitlines()

    def capability(self, ident, label, **status):
        full = dict.fromkeys(("zeta", "codex", "alpha"), "manual") | status
        evidence = {name: f"check-{name}" for name, value in full.items() if value == "verified"}
        return {"id": ident, "label": label, "status": full, "evidence": evidence}

    def test_lines_follow_switchboard_and_inventory_order(self):
        policy = {"capabilities": [self.capability("a", "resume", zeta="unverified", alpha="unverified"),
                                   self.capability("b", "fork", zeta="unverified", codex="verified"),
                                   self.capability("c", "hooks", alpha="unsupported")]}
        switches = dict.fromkeys(HARNESSES, True)
        self.assertEqual(self.both(policy, switches), ["zeta: unverified resume, fork", "alpha: unverified resume"])
        self.assertEqual(self.both(policy, dict(switches, zeta=False)), ["alpha: unverified resume"])

    def test_invalid_inventories_fail_like_python(self):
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


if __name__ == "__main__":
    unittest.main()
