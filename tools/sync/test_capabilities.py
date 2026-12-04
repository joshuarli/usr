#!/usr/bin/env python3
"""Capability inventory doctor projection tests."""

from __future__ import annotations

import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
SCRIPT = ROOT / "tools/sync/capabilities.py"


class CapabilityTests(unittest.TestCase):
    def run_inventory(self, policy: object, switches: object, *args: str) -> subprocess.CompletedProcess[str]:
        (ROOT / ".work/tmp").mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(dir=ROOT / ".work/tmp") as scratch:
            root = Path(scratch)
            (root / "policy.json").write_text(json.dumps(policy))
            (root / "harnesses.json").write_text(json.dumps(switches))
            return subprocess.run([sys.executable, "-I", str(SCRIPT), "--policy", str(root / "policy.json"),
                                   "--switches", str(root / "harnesses.json"), *args],
                                  text=True, capture_output=True)

    def inventory(self, statuses: dict[str, str], evidence: dict[str, str] | None = None) -> dict[str, object]:
        return {"capabilities": [{"id": "bridge", "label": "Bridge", "status": statuses, "evidence": evidence or {}}]}

    def test_doctor_reports_only_enabled_unverified_capabilities(self) -> None:
        statuses = {"claude": "verified", "opencode": "unverified", "codex": "unverified", "devin": "manual"}
        switches = {"claude": True, "opencode": True, "codex": False, "devin": True}
        result = self.run_inventory(self.inventory(statuses, {"claude": "check.ts"}), switches, "--doctor")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout, "opencode: unverified Bridge\n")

    def test_json_keeps_the_full_inventory(self) -> None:
        statuses = {"claude": "verified", "opencode": "unverified"}
        result = self.run_inventory(self.inventory(statuses, {"claude": "check.ts"}),
                                    {"claude": True, "opencode": False}, "--json")
        self.assertEqual(result.returncode, 0, result.stderr)
        report = json.loads(result.stdout)
        self.assertEqual(report["unverified"], [])
        self.assertEqual(report["capabilities"][0]["status"]["opencode"], "unverified")

    def test_bridge_feature_switch_is_not_a_harness_capability(self) -> None:
        for enabled in (False, True):
            result = self.run_inventory(self.inventory({"claude": "manual"}),
                                        {"claude": True, "pi-subagent-bridge": enabled, "devin-free": enabled}, "--doctor")
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(result.stdout, "")

    def test_verified_without_evidence_and_missing_harnesses_fail_loudly(self) -> None:
        switches = {"claude": True, "opencode": False}
        malformed_evidence = {"capabilities": [{"id": "bridge", "label": "Bridge",
                                                "status": {"claude": "verified", "opencode": "manual"},
                                                "evidence": []}]}
        for policy in (self.inventory({"claude": "verified", "opencode": "manual"}),
                       self.inventory({"claude": "verified"}, {"claude": "check.ts"}), malformed_evidence):
            result = self.run_inventory(policy, switches, "--doctor")
            self.assertEqual(result.returncode, 1)
            self.assertIn("capabilities:", result.stderr)
            self.assertEqual(result.stdout, "")

    def test_non_utf8_inventory_fails_loudly(self) -> None:
        (ROOT / ".work/tmp").mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(dir=ROOT / ".work/tmp") as scratch:
            root = Path(scratch)
            (root / "policy.json").write_bytes(b"\xff\xfe")
            (root / "harnesses.json").write_text('{"claude": true}')
            result = subprocess.run([sys.executable, "-I", str(SCRIPT), "--policy", str(root / "policy.json"),
                                     "--switches", str(root / "harnesses.json"), "--doctor"],
                                    text=True, capture_output=True)
        self.assertEqual(result.returncode, 1)
        self.assertIn("not UTF-8", result.stderr)


if __name__ == "__main__":
    unittest.main()
