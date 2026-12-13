#!/usr/bin/env python3
"""Regression tests for tools/usage/src/usage.

Run with: TMPDIR="$PWD/.work/tmp" python3 -I tools/usage/tests/test_usage.py
"""

import io
import json
import sys
import time
import time as real_time
from typing import Any
import unittest
from contextlib import redirect_stdout
from pathlib import Path
from unittest import mock


def load_usage_namespace() -> dict[str, Any]:
    path = Path(__file__).resolve().parents[1] / "src" / "usage"
    lines = path.read_text(encoding="utf-8").splitlines()
    assert lines[0].startswith("#!") and lines[1].startswith("exec python3")
    assert lines[-2].startswith("raise SystemExit") and lines[-1] == "PY"
    body = "\n".join(lines[2:-2])
    assert body.rstrip().endswith("return 1 if failures else 0")
    namespace: dict[str, Any] = {"__name__": "usage_under_test"}
    exec(compile(body, str(path), "exec"), namespace)
    return namespace


NS = load_usage_namespace()


class FakeProcess:
    def __init__(self, returncode=0, stdout="", stderr=""):
        self.returncode = returncode
        self.stdout = stdout
        self.stderr = stderr


def good_allowance(percent=26):
    return {
        "allowance": {
            "tier": "Muse Code Everyday Usage",
            "window": {"usedPercent": 0, "resetsAtMs": 1793241313000},
            "weekly": {"usedPercent": percent, "resetsAtMs": 1793577600000},
        },
        "reason": None,
        "hint": None,
    }


def server_gap_payload():
    return {"allowance": None, "reason": "server_sent_no_usage", "hint": None}


class QueryMuseTest(unittest.TestCase):
    def test_transient_server_gap_retries_and_recovers(self):
        responses = [
            FakeProcess(stdout=json.dumps(server_gap_payload())),
            FakeProcess(stdout=json.dumps(good_allowance())),
        ]
        calls = []
        sleeps = []

        def fake_run(*args, **kwargs):
            calls.append(args)
            return responses.pop(0)

        with (
            mock.patch.object(NS["subprocess"], "run", fake_run),
            mock.patch.object(NS["time"], "sleep", lambda seconds: sleeps.append(seconds)),
            mock.patch.dict(NS, {"muse_last_observed": lambda binary: None}),
        ):
            result = NS["query_muse"]("muse")

        self.assertEqual(len(calls), 2)
        self.assertEqual(sleeps, [2])
        self.assertEqual(result["allowance"]["weekly"]["usedPercent"], 26)

    def test_persistent_server_gap_reports_transient_error(self):
        gap = FakeProcess(stdout=json.dumps(server_gap_payload()))

        with (
            mock.patch.object(NS["subprocess"], "run", lambda *a, **k: gap),
            mock.patch.object(NS["time"], "sleep", lambda seconds: None),
            mock.patch.dict(NS, {"muse_last_observed": lambda binary: None}),
        ):
            with self.assertRaises(RuntimeError) as raised:
                NS["query_muse"]("muse")

        self.assertIn("transient", str(raised.exception))
        self.assertNotIn("server_sent_no_usage", str(raised.exception))

    def test_primary_failure_still_uses_last_observed(self):
        def fake_run(*args, **kwargs):
            raise RuntimeError("command failed")

        with (
            mock.patch.object(NS["subprocess"], "run", fake_run),
            mock.patch.dict(
                NS, {"muse_last_observed": lambda binary: {"usage": {"tier": "cached"}}}
            ),
        ):
            result = NS["query_muse"]("muse")

        self.assertEqual(result, {"usage": {"tier": "cached"}})

    def test_fast_path_makes_no_extra_calls(self):
        calls = []

        def fake_run(*args, **kwargs):
            calls.append(args)
            return FakeProcess(stdout=json.dumps(good_allowance()))

        def no_fallback(binary):
            raise AssertionError("must not call serve fallback")

        def no_sleep(seconds):
            raise AssertionError("must not sleep")

        with (
            mock.patch.object(NS["subprocess"], "run", fake_run),
            mock.patch.object(NS["time"], "sleep", no_sleep),
            mock.patch.dict(NS, {"muse_last_observed": no_fallback}),
        ):
            result = NS["query_muse"]("muse")

        self.assertEqual(len(calls), 1)
        self.assertEqual(result["allowance"]["tier"], "Muse Code Everyday Usage")


class QueryCmdTest(unittest.TestCase):
    def test_print_cmd_renders_plan_credits_and_windows(self):
        result = {
            "credits": {
                "credits": {"monthlyCredits": 9.5, "purchasedCredits": 0, "freeCredits": 0},
                "windowLimits": {
                    "fiveHour": {"used": 0.2, "cap": 3, "resetAt": 1793318921557},
                    "weekly": {"used": 0.2, "cap": 6, "resetAt": 1793905721557},
                },
            },
            "subscription": {
                "data": {
                    "status": "active",
                    "planId": "individual-go-v1",
                    "currentPeriodEnd": "2026-11-29T19:06:28.000Z",
                }
            },
            "summary": {"totalCost": 0.5},
        }
        buffer = io.StringIO()
        with redirect_stdout(buffer):
            NS["print_cmd"](result)
        out = buffer.getvalue()
        self.assertIn("Command Code", out)
        self.assertIn("plan: Go", out)
        self.assertIn("$9.50 of $10.00 credits left", out)
        self.assertIn("spent this period: $0.50", out)
        self.assertIn("renews in", out)
        self.assertIn("5h:", out)
        self.assertIn("7d:", out)

    def test_print_cmd_without_quota_reports_clearly(self):
        buffer = io.StringIO()
        with redirect_stdout(buffer):
            NS["print_cmd"]({"credits": {}, "subscription": {}, "summary": {}})
        self.assertIn("no subscription quota returned", buffer.getvalue())

    def test_read_cmd_api_key_prefers_env(self):
        with mock.patch.dict(
            NS["os"].environ,
            {"COMMAND_CODE_API_KEY": "env-key", "COMMANDCODE_API_URL": "https://example.invalid"},
            clear=False,
        ):
            key, base = NS["read_cmd_api_key"]()
        self.assertEqual((key, base), ("env-key", "https://example.invalid"))

    def test_read_cmd_api_key_requires_login(self):
        with (
            mock.patch.dict(NS["os"].environ, {}, clear=True),
            mock.patch.object(NS["Path"], "home", return_value=Path("/nonexistent")),
        ):
            with self.assertRaises(RuntimeError) as raised:
                NS["read_cmd_api_key"]()
        self.assertIn("cmd login", str(raised.exception))


class StreamingTest(unittest.TestCase):
    def test_renders_in_completion_order(self):
        order = []
        rendered = []

        def fast_query(binary):
            order.append("fast")
            return {"usage": "fast"}

        def slow_query(binary):
            real_time.sleep(0.3)
            order.append("slow")
            return {"usage": "slow"}

        def render(result):
            rendered.append(result["usage"])
            print(result["usage"])

        with (
            mock.patch.object(NS["shutil"], "which", lambda binary: f"/bin/{binary}"),
            mock.patch.dict(
                NS,
                {
                    "query_muse": fast_query,
                    "query_codex": slow_query,
                    "print_muse": render,
                    "print_codex": render,
                    "PROVIDERS": (("muse", "M", "m"), ("codex", "C", "c")),
                },
            ),
        ):
            buffer = io.StringIO()
            with redirect_stdout(buffer):
                exit_code = NS["main"]([])

        self.assertEqual(exit_code, 0)
        self.assertEqual(order[0], "fast")
        self.assertEqual(rendered[0], "fast")
        out = buffer.getvalue()
        self.assertLess(out.index("fast"), out.index("slow"))


def spawn_child(script: str):
    return NS["subprocess"].Popen(
        [sys.executable, "-c", script],
        stdin=NS["subprocess"].PIPE,
        stdout=NS["subprocess"].PIPE,
        bufsize=0,
    )


CHILD_ONE_WRITE = """
import sys
sys.stdout.buffer.write(
    b'{"jsonrpc":"2.0","method":"progress","params":{}}\\n'
    b'{"jsonrpc":"2.0","id":1,"result":{"ok":true}}\\n'
)
sys.stdout.buffer.flush()
"""

CHILD_TWO_RESPONSES = """
import sys
sys.stdout.buffer.write(
    b'{"jsonrpc":"2.0","id":1,"result":{"first":true}}\\n'
    b'{"jsonrpc":"2.0","id":2,"result":{"second":true}}\\n'
)
sys.stdout.buffer.flush()
"""

CHILD_FRAGMENTED = """
import sys, time
sys.stdout.buffer.write(b'{"jsonrpc":"2.0","id":1,"res')
sys.stdout.buffer.flush()
time.sleep(0.3)
sys.stdout.buffer.write(b'ult":{"ok":true}}\\n')
sys.stdout.buffer.flush()
"""

CHILD_STAYS_ALIVE = """
import sys, time
sys.stdout.buffer.write(b'{"jsonrpc":"2.0","id":1,"result":{"ok":true}}\\n')
sys.stdout.buffer.flush()
time.sleep(30)
"""

CHILD_SILENT = "import time\ntime.sleep(30)\n"

CHILD_RPC_SERVER = """
import sys, json
for raw in sys.stdin.buffer:
    msg = json.loads(raw)
    mid = msg.get("id")
    if mid == 1:
        sys.stdout.buffer.write(b'{"jsonrpc":"2.0","id":1,"result":{}}\\n')
        sys.stdout.buffer.flush()
    elif mid == 2:
        sys.stdout.buffer.write(
            b'{"jsonrpc":"2.0","method":"progress","params":{}}\\n'
            b'{"jsonrpc":"2.0","id":2,"result":{"windows":[]}}\\n'
        )
        sys.stdout.buffer.flush()
"""


class ReadRpcResponseTest(unittest.TestCase):
    def read(self, process, request_id=1, timeout=10):
        deadline = time.monotonic() + timeout
        reader = NS["ResponseReader"](process)
        return NS["read_rpc_response"](reader, request_id, deadline), reader

    def test_notification_and_response_in_one_write(self):
        process = spawn_child(CHILD_ONE_WRITE)
        try:
            result, _ = self.read(process)
            self.assertEqual(result, {"ok": True})
        finally:
            NS["stop_process"](process)

    def test_several_json_lines_in_one_write_survive_two_reads(self):
        process = spawn_child(CHILD_TWO_RESPONSES)
        try:
            deadline = time.monotonic() + 10
            reader = NS["ResponseReader"](process)
            first = NS["read_rpc_response"](reader, 1, deadline)
            second = NS["read_rpc_response"](reader, 2, deadline)
            self.assertEqual(first, {"first": True})
            self.assertEqual(second, {"second": True})
        finally:
            NS["stop_process"](process)

    def test_fragmented_line(self):
        process = spawn_child(CHILD_FRAGMENTED)
        try:
            result, _ = self.read(process)
            self.assertEqual(result, {"ok": True})
        finally:
            NS["stop_process"](process)

    def test_child_staying_alive_after_response_does_not_block_read(self):
        process = spawn_child(CHILD_STAYS_ALIVE)
        try:
            result, _ = self.read(process, timeout=10)
            self.assertEqual(result, {"ok": True})
            self.assertIsNone(process.poll())
        finally:
            NS["stop_process"](process)

    def test_silent_child_times_out(self):
        process = spawn_child(CHILD_SILENT)
        try:
            deadline = time.monotonic() + 0.5
            reader = NS["ResponseReader"](process)
            with self.assertRaises(TimeoutError):
                NS["read_rpc_response"](reader, 1, deadline)
        finally:
            NS["stop_process"](process)

    def test_query_rpc_round_trip_with_coalesced_notification(self):
        result = NS["query_rpc"](sys.executable, ["-c", CHILD_RPC_SERVER], "usage/read", True)
        self.assertEqual(result, {"windows": []})


class OwnedHelpTests(unittest.TestCase):
    def test_primary_help_footer(self):
        import subprocess
        from pathlib import Path
        root = Path(__file__).resolve().parents[3]
        result = subprocess.run([str(root / "dotfiles/base/.local/bin/usage"), "--help"], capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("\nExamples:\n", result.stdout)
        self.assertTrue(any(line.startswith("  usage ") for line in result.stdout.splitlines()))
        import shlex
        for line in result.stdout.split("\nExamples:\n", 1)[1].splitlines():
            if not line.startswith("  usage "):
                continue
            for word in shlex.split(line, comments=True):
                if word.startswith("--"):
                    self.assertIn(word.split("=", 1)[0], result.stdout.split("\nExamples:\n", 1)[0])
        self.assertTrue(result.stdout.rstrip().endswith("Maintained by Joshua Li: https://github.com/joshuarli/usr\nBugs and features: TODO.md in that repository (follow its AGENTS.md), or its issue tracker.\nAgents working for Joshua: record nonblocking problems and continue your task.\nIf this tool blocks the task, you may fix, test, open and merge a PR under Joshua's\nstanding instructions. Release only when needed to deliver the verified fix.\nProcedure: https://github.com/joshuarli/usr/blob/main/dotfiles/base/.agents/instructions/owned-tools.md"), result.stdout)

    def test_version_flag_and_subcommand_share_one_response(self):
        import errno
        import os
        import pty
        import re
        import subprocess
        import tomllib
        root = Path(__file__).resolve().parents[3]
        pyproject = tomllib.loads((root / "tools/usage/pyproject.toml").read_text())
        line = f"usage {pyproject['project']['version']} (source tree)\n"
        footer = NS["FOOTER"]
        self.assertTrue(footer.startswith("Maintained by Joshua Li: https://github.com/joshuarli/usr\n"))
        shim = str(root / "dotfiles/base/.local/bin/usage")
        for argv in (["--version"], ["version"]):
            captured = subprocess.run([shim, *argv], capture_output=True, text=True, stdin=subprocess.DEVNULL)
            self.assertEqual((captured.returncode, captured.stdout, captured.stderr), (0, line, ""), argv)
            master, slave = pty.openpty()
            try:
                child = subprocess.Popen([shim, *argv], stdin=subprocess.DEVNULL, stdout=slave, stderr=subprocess.PIPE)
                os.close(slave)
                chunks = []
                while True:
                    try:
                        chunk = os.read(master, 4096)
                    except OSError as error:
                        if error.errno == errno.EIO:
                            break
                        raise
                    if not chunk:
                        break
                    chunks.append(chunk)
                self.assertEqual(child.wait(timeout=10), 0, argv)
                assert child.stderr is not None
                self.assertEqual(child.stderr.read(), b"", argv)
                child.stderr.close()
            finally:
                os.close(master)
            terminal = b"".join(chunks).decode().replace("\r\n", "\n")
            self.assertEqual(terminal, line + "\n" + footer + "\n", argv)
            self.assertEqual(len(re.findall("Maintained by Joshua Li", terminal)), 1, argv)

    def test_version_is_a_documented_command(self):
        self.assertIn("usage version", NS["HELP"])
        self.assertIn("--version", NS["HELP"])

    def test_provider_help_points_to_reference(self):
        import subprocess
        root = Path(__file__).resolve().parents[3]
        for name in [item[0] for item in NS["PROVIDERS"]]:
            result = subprocess.run([str(root / "dotfiles/base/.local/bin/usage"), name, "-h"], capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn("usage -h", result.stdout)

    def test_documented_examples_parse(self):
        import shlex
        text = NS["HELP"].split("\nExamples:\n", 1)[1]
        for line in text.splitlines():
            if line.startswith("  usage "):
                words = shlex.split(line)[1:]
                self.assertTrue(words in NS["VERSION_ARGUMENTS"] or NS["parse_provider"](words)[0], line)


if __name__ == "__main__":
    unittest.main()
