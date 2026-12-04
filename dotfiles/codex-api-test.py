#!/usr/bin/env python3
"""Offline CLI fixtures: vault isolation, streamed outcomes, and interruption."""

import json
import os
from pathlib import Path
import pty
import selectors
import signal
import subprocess
import sys
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]
LAUNCHER = ROOT / "dotfiles/base/.local/bin/codex-api"
SECRET = "dummy-vault-key-not-a-real-secret"
SUCCESS: list[dict[str, object]] = [
    {"type": "thread.started", "thread_id": "fixture-thread"},
    {"type": "item.started", "item": {"type": "command_execution", "command": "printf proof"}},
    {"type": "item.completed", "item": {"type": "agent_message", "text": "Fixture completed."}},
    {"type": "turn.completed", "usage": {"input_tokens": 100, "cached_input_tokens": 80, "output_tokens": 7}},
]

VAULT = '''import json
import os
from pathlib import Path
import sys

with Path(os.environ["FIXTURE_VAULT_CALLS"]).open("a") as stream:
    stream.write(json.dumps(sys.argv[1:]) + "\\n")
if sys.argv[1:] == ["ls"]:
    if os.environ.get("FIXTURE_KEY_MISSING") != "1":
        print("CODEX_API_KEY")
    sys.exit(int(os.environ.get("FIXTURE_VAULT_EXIT", "0")))
if sys.argv[1:] != ["get", "CODEX_API_KEY"]:
    sys.exit(64)
assert "CODEX_API_KEY" not in os.environ, "inherited key reached vault"
if os.environ.get("FIXTURE_REQUIRE_TTY") == "1":
    with open("/dev/tty", "rb") as tty:
        assert os.tcgetpgrp(tty.fileno()) == os.getpgrp(), "vault lost foreground terminal access"
if os.environ.get("FIXTURE_GET_EXIT"):
    sys.exit(int(os.environ["FIXTURE_GET_EXIT"]))
print(os.environ.get("FIXTURE_KEY", "dummy-vault-key-not-a-real-secret"))
'''

CODEX = '''import json
import os
from pathlib import Path
import signal
import subprocess
import sys

if sys.argv[1:] == ["fixture-descendant"]:
    def finish(signum, frame):
        Path(os.environ["FIXTURE_DESCENDANT_STOPPED"]).write_text("stopped")
        sys.exit(0)
    signal.signal(signal.SIGTERM, finish)
    os.write(int(os.environ["FIXTURE_READY_FD"]), b"R")
    os.close(int(os.environ["FIXTURE_READY_FD"]))
    signal.pause()
    sys.exit(0)

capture = {"argv": sys.argv[1:], "env": dict(os.environ), "stdin": sys.stdin.read(), "pid": os.getpid()}
Path(os.environ["FIXTURE_CAPTURE"]).write_text(json.dumps(capture))
if os.environ.get("FIXTURE_BLOCK") == "1":
    def finish(signum, frame):
        Path(os.environ["FIXTURE_CHILD_STOPPED"]).write_text("stopped")
        child.wait(timeout=3)
        sys.exit(0)
    signal.signal(signal.SIGTERM, finish)
    read_fd, write_fd = os.pipe()
    env = dict(os.environ, FIXTURE_READY_FD=str(write_fd))
    child = subprocess.Popen([sys.executable, __file__, "fixture-descendant"], env=env, pass_fds=(write_fd,))
    os.close(write_fd)
    assert os.read(read_fd, 1) == b"R"
    os.close(read_fd)
    print(json.dumps({"type": "item.started", "item": {"type": "command_execution", "command": "fixture-ready"}}), flush=True)
    signal.pause()
else:
    sys.stdout.write(Path(os.environ["FIXTURE_EVENTS"]).read_text())
    sys.stdout.flush()
    sys.exit(int(os.environ.get("FIXTURE_CODEX_EXIT", "0")))
'''

EDITOR = '''import json
import os
from pathlib import Path
import sys

Path(os.environ["FIXTURE_EDITOR_ARGS"]).write_text(json.dumps(sys.argv[1:]))
Path(sys.argv[-1]).write_text(os.environ.get("FIXTURE_EDITOR_PROMPT", ""))
sys.exit(int(os.environ.get("FIXTURE_EDITOR_EXIT", "0")))
'''


class CodexApiTests(unittest.TestCase):
    def setUp(self):
        scratch = ROOT / ".work/tmp"
        scratch.mkdir(parents=True, exist_ok=True)
        temporary = tempfile.TemporaryDirectory(prefix="codex-api-test-", dir=scratch)
        self.addCleanup(temporary.cleanup)
        self.work = Path(temporary.name)
        self.repo = self.work / "repo"
        self.bin = self.work / "bin"
        self.home = self.work / "home"
        for directory in (self.repo, self.bin, self.home / ".codex"):
            directory.mkdir(parents=True)
        self.auth = self.home / ".codex/auth.json"
        self.auth.write_text('{"fixture": "existing-chatgpt-login"}\n')
        self.auth_before = self.auth.read_bytes()
        self.auth_mtime = self.auth.stat().st_mtime_ns
        self.capture = self.work / "capture.json"
        self.events = self.work / "events.jsonl"
        self.vault_calls = self.work / "vault.jsonl"
        self.editor_args = self.work / "editor-args.json"
        self.child_stopped = self.work / "child-stopped"
        self.descendant_stopped = self.work / "descendant-stopped"
        for name, source in (("vault", VAULT), ("codex", CODEX), ("editor", EDITOR)):
            path = self.bin / name
            path.write_text(f"#!{sys.executable}\n" + source)
            path.chmod(0o755)
        self.env = {
            "PATH": f"{self.bin}:/usr/bin:/bin",
            "HOME": str(self.home), "CODEX_HOME": str(self.home / ".codex"),
            "TMPDIR": str(self.work), "GIT_CONFIG_GLOBAL": os.devnull, "GIT_CONFIG_NOSYSTEM": "1",
            "FIXTURE_CAPTURE": str(self.capture), "FIXTURE_EVENTS": str(self.events),
            "FIXTURE_VAULT_CALLS": str(self.vault_calls), "FIXTURE_EDITOR_ARGS": str(self.editor_args),
            "FIXTURE_CHILD_STOPPED": str(self.child_stopped),
            "FIXTURE_DESCENDANT_STOPPED": str(self.descendant_stopped),
        }
        subprocess.run(["git", "init", "-q", str(self.repo)], env=self.env, check=True)
        self.set_events(SUCCESS)

    def set_events(self, events: list[dict[str, object]]) -> None:
        self.events.write_text("".join(json.dumps(event) + "\n" for event in events))

    def invoke(self, *args: str, **env: str) -> subprocess.CompletedProcess[str]:
        return subprocess.run([sys.executable, "-I", str(LAUNCHER), *args],
                              cwd=self.repo, env=self.env | env, stdin=subprocess.DEVNULL,
                              capture_output=True, text=True, timeout=15, check=False)

    def assert_no_provider(self) -> None:
        self.assertFalse(self.capture.exists())
        self.assertFalse((self.repo / ".work").exists())

    def test_help_and_invalid_options_do_not_touch_vault(self):
        for flag in ("-h", "--help"):
            with self.subTest(flag=flag):
                result = self.invoke(flag)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertIn("vault set CODEX_API_KEY", result.stdout)
                self.assertIn("gpt-6.2-astra", result.stdout)
                self.assertEqual(result.stderr, "")
        for args in (("--budget", "1", "test"), ("--effort", "bogus", "test"),
                     ("--model",), ("--model", "", "test"), ("--unknown", "test"),
                     ("--model", "gpt-6.2-sol", "--model=gpt-6.2-astra", "test"),
                     ("--effort", "low", "--effort=high", "test"),
                     ("--model", "gpt-6-astra", "test"),
                     ("--model", "openai/gpt-6.1-astra-high", "test")):
            with self.subTest(args=args):
                result = self.invoke(*args)
                self.assertEqual(result.returncode, 2, result.stderr)
        self.assertFalse(self.vault_calls.exists())
        self.assert_no_provider()

    def test_api_credentials_endpoint_and_private_log(self):
        inherited = {name: "inherited-do-not-use" for name in (
            "CODEX_API_KEY", "OPENAI_API_KEY", "OPENAI_BASE_URL", "OPENAI_IDENTITY_TOKEN_FILE",
            "OPENAI_IDENTITY_TOKEN_SOURCE", "OPENAI_FEDERATION_RULE_ID", "OPENAI_SPIFFE_AUDIENCE",
            "OPENAI_SPIFFE_ID", "OPENAI_WORKLOAD_IDENTITY_CONTEXT")}
        result = self.invoke("Review", "the", "parser", **inherited)
        self.assertEqual(result.returncode, 0, result.stderr)
        captured = json.loads(self.capture.read_text())
        argv = captured["argv"]
        self.assertEqual(argv[:3], ["--no-daemon", "exec", "--json"])
        self.assertEqual(argv[-2:], ["--", "Review the parser"])
        self.assertEqual(argv[argv.index("--model") + 1], "gpt-6.2-astra")
        for value in ('model_reasoning_effort="medium"', 'model_provider="openai"',
                      'openai_base_url="https://api.openai.com/v1"', 'service_tier="default"',
                      'cli_auth_credentials_store="ephemeral"'):
            self.assertIn(value, argv)
        self.assertIn("--dangerously-bypass-approvals-and-sandbox", argv)
        self.assertEqual(captured["env"]["CODEX_API_KEY"], SECRET)
        self.assertEqual(captured["env"]["CODEX_HOME"], str(self.home / ".codex"))
        self.assertEqual(captured["stdin"], "")
        for name in inherited.keys() - {"CODEX_API_KEY"}:
            self.assertNotIn(name, captured["env"])
        self.assertEqual(self.auth.read_bytes(), self.auth_before)
        self.assertEqual(self.auth.stat().st_mtime_ns, self.auth_mtime)
        logs = list((self.repo / ".work/logs").glob("codex-api-*.jsonl"))
        self.assertEqual(len(logs), 1)
        self.assertEqual(logs[0].read_bytes(), self.events.read_bytes())
        self.assertEqual(logs[0].stat().st_mode & 0o777, 0o600)
        self.assertEqual(logs[0].parent.stat().st_mode & 0o777, 0o700)
        self.assertIn(str(logs[0]), result.stderr)
        self.assertIn("Fixture completed.", result.stdout)
        self.assertIn("command_execution", result.stdout)
        self.assertIn("input_tokens=100", result.stdout)
        self.assertIn("cached_input_tokens=80", result.stdout)
        self.assertNotIn(SECRET, result.stdout + result.stderr + " ".join(argv))
        status = subprocess.run(["git", "status", "--porcelain"], cwd=self.repo,
                                env=self.env, capture_output=True, text=True, check=True)
        self.assertEqual(status.stdout, "")

    def test_explicit_model_effort_and_literal_prompt(self):
        result = self.invoke("--model=gpt-6.2-sol", "--effort=high", "--", "--help", "$skill", "literal ; $()")
        self.assertEqual(result.returncode, 0, result.stderr)
        argv = json.loads(self.capture.read_text())["argv"]
        self.assertEqual(argv[argv.index("--model") + 1], "gpt-6.2-sol")
        self.assertIn('model_reasoning_effort="high"', argv)
        self.assertEqual(argv[-1], "--help $skill literal ; $()")

    def test_editor_composition_and_cleanup(self):
        result = self.invoke(EDITOR=f"{self.bin / 'editor'} --wait", FIXTURE_EDITOR_PROMPT="First line\nSecond line")
        self.assertEqual(result.returncode, 0, result.stderr)
        argv = json.loads(self.capture.read_text())["argv"]
        self.assertEqual(argv[-1], "First line\nSecond line")
        editor = json.loads(self.editor_args.read_text())
        self.assertEqual(editor[0], "--wait")
        self.assertFalse(Path(editor[-1]).exists())

    def test_missing_empty_and_failed_editor_never_start_provider(self):
        cases = (((), {}), (("",), {}), ((), {"EDITOR": str(self.bin / "editor")}),
                 ((), {"EDITOR": str(self.bin / "editor"), "FIXTURE_EDITOR_EXIT": "3"}))
        for args, env in cases:
            with self.subTest(args=args, env=env):
                result = self.invoke(*args, **env)
                self.assertEqual(result.returncode, 2, result.stderr)
                self.assert_no_provider()
                if self.editor_args.exists():
                    self.assertFalse(Path(json.loads(self.editor_args.read_text())[-1]).exists())

    def test_missing_key_vault_failure_and_dirty_tree_prevent_launch(self):
        for env in ({"FIXTURE_KEY_MISSING": "1"}, {"FIXTURE_VAULT_EXIT": "9"},
                    {"FIXTURE_GET_EXIT": "7"}, {"FIXTURE_KEY": ""}):
            with self.subTest(env=env):
                result = self.invoke("test", **env)
                self.assertNotEqual(result.returncode, 0)
                self.assert_no_provider()
        (self.repo / "untracked.txt").write_text("protect existing work")
        result = self.invoke("test")
        self.assertEqual(result.returncode, 1)
        self.assertIn("not clean", result.stderr)
        self.assert_no_provider()

    def test_vault_unlock_retains_controlling_terminal(self):
        pid, terminal = pty.fork()
        if pid == 0:
            os.chdir(self.repo)
            os.execve(sys.executable, [sys.executable, "-I", str(LAUNCHER), "test"],
                      self.env | {"FIXTURE_REQUIRE_TTY": "1"})
        output = bytearray()
        reaped = False
        try:
            with selectors.DefaultSelector() as selector:
                selector.register(terminal, selectors.EVENT_READ)
                while True:
                    self.assertTrue(selector.select(timeout=10), "terminal fixture stalled")
                    try:
                        chunk = os.read(terminal, 65536)
                    except OSError as error:
                        if error.errno != 5:  # Linux PTYs return EIO at EOF.
                            raise
                        break
                    if not chunk:
                        break
                    output.extend(chunk)
            _, status = os.waitpid(pid, 0)
            reaped = True
            self.assertEqual(os.waitstatus_to_exitcode(status), 0, output.decode())
            self.assertIn(b"Fixture completed.", output)
            self.assertNotIn(SECRET.encode(), output)
        finally:
            os.close(terminal)
            if not reaped:
                try:
                    os.kill(pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass
                os.waitpid(pid, 0)

    def test_failure_events_truncation_and_process_exit_cannot_look_successful(self):
        cases = (("".join(json.dumps(event) + "\n" for event in SUCCESS), "23", 23),
                 ('{"type":"turn.failed","error":{"message":"fixture failure"}}\n', "0", 1),
                 ('{"type":"thread.started","thread_id":"partial"}\n', "0", 1),
                 ('{"type":"turn.completed","usage":{}}\n{"type":"error","message":"late failure"}\n', "0", 1),
                 ('not json\n', "0", 1), ('[]\n', "0", 1))
        for events, exit_code, expected in cases:
            with self.subTest(events=events, exit_code=exit_code):
                self.events.write_text(events)
                result = self.invoke("test", FIXTURE_CODEX_EXIT=exit_code)
                self.assertEqual(result.returncode, expected, result.stderr)
                self.assertNotIn("Traceback", result.stderr)

    def test_usage_is_last_snapshot_and_unknown_events_are_retained(self):
        self.set_events([SUCCESS[-1], {"type": "future.event", "value": "kept"},
                         {"type": "turn.completed", "usage": {"input_tokens": 150, "output_tokens": 9}}])
        result = self.invoke("test")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("input_tokens=150", result.stdout)
        self.assertNotIn("input_tokens=250", result.stdout)
        self.assertNotIn("cached_input_tokens=0", result.stdout)
        log = next((self.repo / ".work/logs").glob("*.jsonl"))
        self.assertEqual(log.read_bytes(), self.events.read_bytes())

    def test_interrupt_stops_child_and_descendant_and_keeps_partial_log(self):
        for sig in (signal.SIGINT, signal.SIGTERM):
            with self.subTest(signal=sig):
                self.child_stopped.unlink(missing_ok=True)
                self.descendant_stopped.unlink(missing_ok=True)
                self.capture.unlink(missing_ok=True)
                child = subprocess.Popen([sys.executable, "-I", str(LAUNCHER), "test"], cwd=self.repo,
                                         env=self.env | {"FIXTURE_BLOCK": "1"}, stdin=subprocess.DEVNULL,
                                         stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
                try:
                    assert child.stdout is not None
                    with selectors.DefaultSelector() as selector:
                        selector.register(child.stdout, selectors.EVENT_READ)
                        self.assertTrue(selector.select(timeout=10), "fixture did not become ready")
                    line = child.stdout.readline()
                    self.assertIn("fixture-ready", line)
                    child.send_signal(sig)
                    _, stderr = child.communicate(timeout=10)
                    self.assertEqual(child.returncode, -sig, stderr)
                    self.assertIn("interrupted", stderr)
                    self.assertTrue(self.child_stopped.exists())
                    self.assertTrue(self.descendant_stopped.exists())
                    self.assertNotIn("Traceback", stderr)
                    logs = list((self.repo / ".work/logs").glob("*.jsonl"))
                    self.assertTrue(any("fixture-ready" in log.read_text() for log in logs))
                finally:
                    if child.poll() is None:
                        child.kill()
                        if self.capture.exists():
                            try:
                                os.killpg(json.loads(self.capture.read_text())["pid"], signal.SIGKILL)
                            except ProcessLookupError:
                                pass
                    child.communicate(timeout=5)


if __name__ == "__main__":
    unittest.main()
