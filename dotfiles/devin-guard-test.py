#!/usr/bin/env python3
"""Exercise Devin's native-only bridge guard without an installed bridge."""

import json
import os
from pathlib import Path
import subprocess
import sys
import unittest

ROOT = Path(__file__).resolve().parents[1]
GUARD = ROOT / "dotfiles/base/.config/devin/hooks/pi-bridge-guard.py"


class DevinGuardTests(unittest.TestCase):
    def invoke(self, tool: str, values: dict[str, str]) -> dict[str, str]:
        result = subprocess.run(
            [sys.executable, "-I", str(GUARD)],
            input=json.dumps({"tool_name": tool, "tool_input": values}),
            env={**os.environ, "PATH": ""}, capture_output=True, text=True, timeout=5,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stderr, "")
        parsed: object = json.loads(result.stdout) if result.stdout else {}
        if not isinstance(parsed, dict):
            self.fail("hook response must be an object")
        fields: dict[str, str] = {}
        for key, value in parsed.items():
            if not isinstance(key, str) or not isinstance(value, str):
                self.fail("hook response fields must be strings")
            fields[key] = value
        return fields

    def test_bridge_attempts_are_blocked_without_resolving_an_executable(self):
        for command in (
            "pi-subagent-bridge run --tier worker",
            "~/.local/bin/pi-subagent-bridge run",
            "'/a path/not installed/pi-subagent-bridge' run",
            "PATH=/somewhere pi-subagent-bridge run",
            "command -- pi-subagent-bridge run",
            "env -i PATH=/somewhere pi-subagent-bridge run",
            "env -i sh -lc 'pi-subagent-bridge run'",
            "sudo -u user -- pi-subagent-bridge run",
            "sh -lc 'pi-subagent-bridge run'",
            "bash -c 'echo ready; pi-subagent-bridge run'",
            "echo `pi-subagent-bridge --help`",
            "env -S 'pi-subagent-bridge --help'",
            "env --split-string='pi-subagent-bridge --help'",
            "env -S'pi-subagent-bridge --help'",
            "true && pi-subagent-bridge run",
            "echo ready\npi-subagent-bridge run",
        ):
            with self.subTest(command=command):
                self.assertEqual(self.invoke("exec", {"command": command}).get("decision"), "block")

    def test_process_input_is_guarded(self):
        for field in ("text_input", "bytes_input"):
            with self.subTest(field=field):
                self.assertEqual(self.invoke("write_to_process", {field: "pi-subagent-bridge run\n"}).get("decision"), "block")

    def test_direct_and_generic_mcp_bridge_calls_are_blocked(self):
        for tool, values in (
            ("mcp__pi-subagent-bridge__worker_run", {}),
            ("mcp__pi_subagent_bridge__worker_model_check", {}),
            ("mcp_call_tool", {"server_name": "pi-subagent-bridge", "tool_name": "worker_run"}),
            ("mcp_call_tool", {"name": "mcp__pi-subagent-bridge__worker_run"}),
        ):
            with self.subTest(tool=tool, values=values):
                self.assertEqual(self.invoke(tool, values).get("decision"), "block")

    def test_native_delegation_and_repository_inspection_stay_available(self):
        for tool, values in (
            ("run_subagent", {"prompt": "Inspect pi-subagent-bridge without running it"}),
            ("exec", {"command": "rg pi-subagent-bridge tools"}),
            ("exec", {"command": "grep -c 'pi-subagent-bridge' README.md"}),
            ("exec", {"command": "cd tools/pi-subagent-bridge && git diff"}),
            ("exec", {"command": "echo 'pi-subagent-bridge; pi-subagent-bridge'"}),
            ("exec", {"command": "echo '`pi-subagent-bridge --help`'"}),
            ("exec", {"command": "env -S 'rg pi-subagent-bridge tools'"}),
            ("exec", {"command": "sh -lc 'rg pi-subagent-bridge tools'"}),
            ("mcp__agent_mail__send_message", {"body": "pi-subagent-bridge is banned"}),
            ("mcp_call_tool", {"server_name": "agent_mail", "tool_name": "send_message"}),
        ):
            with self.subTest(tool=tool, values=values):
                self.assertEqual(self.invoke(tool, values), {})


if __name__ == "__main__":
    unittest.main()
