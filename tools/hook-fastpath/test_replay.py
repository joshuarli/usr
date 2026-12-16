#!/usr/bin/env python3
"""The reference hooks pass the replay check, and the check rejects broken hooks."""
from __future__ import annotations

import importlib.util
import os
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("replay", os.path.join(HERE, "replay.py"))
assert spec and spec.loader
replay = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = replay
spec.loader.exec_module(replay)

BLOCK = '{"decision": "block", "reason": "Devin sessions delegate only through native run_subagent subagents; pi-subagent-bridge is banned by policy."}'


def failed(report) -> set[str]:
    return {failure.case for failure in report.failures}


def only(component: str, change):
    return lambda case, command: change(command) if case.component == component else command


class ReplayTests(unittest.TestCase):
    def test_reference_hooks_conform(self):
        result = subprocess.run([sys.executable, "-I", os.path.join(HERE, "replay.py"), "check", "--reference"],
                                capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_wrong_decision_fails_allow_cases(self):
        report = replay.run_check(only("guard", lambda command: f"printf '%s' '{BLOCK}'"))
        allowed = {case.name for case in replay.guard_cases() if case.output is replay.silent}
        self.assertGreater(len(allowed), 10)
        self.assertEqual(failed(report), allowed)

    def test_missing_notice_claim_fails(self):
        drop = 'rm -f "$XDG_STATE_HOME"/usr-disk-pressure/*/notice.json'
        report = replay.run_check(only("disk", lambda command: f"{command}; status=$?; {drop}; exit $status"))
        self.assertTrue({"disk/low-first", "disk/low-claimed", "disk/low-claim-expired"} <= failed(report))
        self.assertNotIn("disk/healthy", failed(report))

    def test_noop_in_place_of_work_fails_check_and_bench(self):
        report = replay.run_check(only("standards", lambda command: "true"))
        self.assertTrue({"standards/first-match", "standards/apply-patch", "standards/other-agent"} <= failed(report))
        with self.assertRaises(replay.Invalid):
            replay.run_bench(1, 1, 1, only("standards", lambda command: "true"), only=("standards/first-match",))

    def test_intentional_delay_is_a_regression(self):
        arms = ("guard/ordinary",)
        baseline = replay.run_bench(1, 5, 1, only=arms).arms[0]
        delayed = replay.run_bench(1, 5, 1, only("guard", lambda command: f"sleep 0.25; {command}"), only=arms).arms[0]
        self.assertTrue(replay.regressions(baseline, delayed))
        self.assertFalse(replay.regressions(baseline, baseline))

    @unittest.skipUnless(replay.cargo_usable(), "cargo has no usable toolchain")
    def test_shell_rule_fires_and_stays_silent_natively(self):
        self.assertEqual(failed(replay.run_check(components=("shellrule",))), set())

    @unittest.skipUnless(replay.cargo_usable(), "cargo has no usable toolchain")
    def test_noop_in_place_of_shell_rule_fails_only_denials(self):
        report = replay.run_check(only("shellrule", lambda command: "true"), components=("shellrule",))
        denied = {f"{case.name} [native]" for case in replay.shellrule_cases() if case.output is not replay.silent}
        self.assertGreater(len(denied), 10)
        self.assertEqual(failed(report), denied | {"shellrule/grep [corrupt-binary]"})

    def test_prepared_program_cache_stays_out_of_the_scratch_home(self):
        home = os.path.join(tempfile.gettempdir(), "scratch-home")
        env = replay.minimal_env(home)
        self.assertFalse(os.path.commonpath([env["XSH_PREPARED_CACHE"], home]) == home)

    def test_cargo_without_a_toolchain_is_unusable(self):
        with tempfile.TemporaryDirectory() as directory:
            cargo = os.path.join(directory, "cargo")
            with open(cargo, "w", encoding="utf-8") as stream:
                stream.write("#!/bin/sh\nexit 1\n")
            os.chmod(cargo, 0o755)
            with mock.patch.dict(os.environ, {"PATH": directory}):
                self.assertFalse(replay.cargo_usable())
            os.remove(cargo)
            with mock.patch.dict(os.environ, {"PATH": directory}):
                self.assertFalse(replay.cargo_usable())

    def test_codex_trust_matches_hook_definitions(self):
        self.assertEqual(replay.codex_trust_drift(), [])
        # Codex 0.173 hooks/list reported this hash for the unchanged campaign-closeout Stop hook.
        self.assertEqual(replay.codex_trust_hashes()["stop:0:0"], "0613278df4aa81125aaf81f2052ee9451e8df1b824ab5478c8012ce2ea744c9f")

    def test_unaccounted_hook_command_fails_inventory(self):
        with self.assertRaises(replay.Invalid):
            replay.classify("python3 new-hook.py", "PostToolUse")
        with self.assertRaises(replay.Invalid):
            replay.classify("worktree-create", "PostToolUse")

    def test_claude_resume_hook_is_in_the_session_inventory(self):
        command = '"$HOME/.local/bin/claude-osc7577"'
        self.assertEqual(replay.classify(command, "SessionStart"), "session")
        self.assertEqual(replay.classify(command, "SessionEnd"), "session")
        with self.assertRaises(replay.Invalid):
            replay.classify(command, "PostToolUse")
        found = [(r.harness, r.event) for r in replay.subprocess_hooks("claude") if r.command == command]
        self.assertEqual(found, [("claude", "SessionStart"), ("claude", "SessionEnd")])


if __name__ == "__main__":
    unittest.main()
