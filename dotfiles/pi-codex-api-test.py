#!/usr/bin/env python3
"""Offline launcher boundaries; the separate SDK fixture exercises real Pi."""

import json
import os
from pathlib import Path
import pty
import selectors
import shutil
import signal
import subprocess
import sys
import tempfile
import unittest
from typing import TypeGuard, TypedDict


sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tools/sync"))
import pi_offline
import pi_release

ROOT = Path(__file__).resolve().parents[1]
LAUNCHER = ROOT / "dotfiles/base/.local/bin/pi-codex-api"
SECRET = "sk-fixture-vault-key-not-real"
NODE = r'''import json
import os
from pathlib import Path
import signal
import subprocess
import sys

if "--check" in sys.argv:
    assert "OPENAI_API_KEY" not in os.environ
    assert "CODEX_API_KEY" not in os.environ
    assert "PI_CODEX_API_KEY_FD" not in os.environ
    if os.environ.get("FIXTURE_PREFLIGHT") == "fail":
        print("fixture guard rejected", file=sys.stderr)
        sys.exit(1)
    if os.environ.get("FIXTURE_PREFLIGHT") == "invalid":
        print('{"type":"pi_api.ready","model":"astra"}')
        sys.exit(0)
    print(json.dumps({"type":"pi_api.ready", "provider":"openai", "model":"gpt-6.2-sol", "effort":"medium"}))
    sys.exit(0)

if sys.argv[1:] == ["descendant"]:
    assert "OPENAI_API_KEY" not in os.environ
    assert "PI_CODEX_API_KEY_FD" not in os.environ
    def stopped(signum, frame):
        Path(os.environ["FIXTURE_DESCENDANT_STOPPED"]).write_text("stopped")
        sys.exit(0)
    signal.signal(signal.SIGTERM, stopped)
    os.write(int(os.environ["FIXTURE_READY_FD"]), b"R")
    os.close(int(os.environ["FIXTURE_READY_FD"]))
    signal.pause()
    sys.exit(0)

assert "OPENAI_API_KEY" not in os.environ
descriptor = int(os.environ.pop("PI_CODEX_API_KEY_FD"))
with os.fdopen(descriptor, "rb") as secret_pipe:
    key = secret_pipe.read().decode("ascii")
assert key == "sk-fixture-vault-key-not-real"
try:
    os.fstat(descriptor)
except OSError:
    pass
else:
    raise AssertionError("credential descriptor still open")
profile = Path(sys.argv[3])
capture = {"argv":sys.argv[1:], "env":dict(os.environ), "prompt":json.load(sys.stdin),
           "profile":str(profile), "profile_mode":profile.stat().st_mode & 0o777}
Path(os.environ["FIXTURE_CAPTURE"]).write_text(json.dumps(capture))
mode = os.environ.get("FIXTURE_MODE", "success")
if mode == "block":
    def stopped(signum, frame):
        Path(os.environ["FIXTURE_CHILD_STOPPED"]).write_text("stopped")
        descendant.wait(timeout=3)
        sys.exit(0)
    signal.signal(signal.SIGTERM, stopped)
    read_fd, write_fd = os.pipe()
    env = dict(os.environ, FIXTURE_READY_FD=str(write_fd))
    descendant = subprocess.Popen([sys.executable, __file__, "descendant"], env=env, pass_fds=(write_fd,))
    os.close(write_fd)
    assert os.read(read_fd, 1) == b"R"
    os.close(read_fd)
    print(json.dumps({"type":"tool_execution_start", "toolName":"bash", "args":{"command":"fixture-ready"}}), flush=True)
    signal.pause()
    sys.exit(1)
if mode == "badjson":
    print("not json")
    sys.exit(0)
if mode == "empty":
    sys.exit(0)
if mode == "error":
    print(json.dumps({"type":"pi_api.error", "message":"fixture provider rejected request"}))
if mode == "secret":
    print(key, file=sys.stderr)
text = key if mode == "secret" else "Fixture completed."
print(json.dumps({"type":"message_end", "message":{"role":"assistant", "content":[{"type":"text", "text":text}]}}))
print(json.dumps({"type":"pi_api.result", "success":mode != "failure", "usage":{"input":100,"output":7,"cacheRead":80,"cacheWrite":0}, "cost":0.00017}))
if mode == "trailing":
    print(json.dumps({"type":"message_end", "message":{"role":"assistant", "content":[]}}))
sys.exit(7 if mode == "nonzero" else 0)
'''
VAULT = r'''import json
import os
from pathlib import Path
import sys

Path(os.environ["FIXTURE_VAULT_CALL"]).write_text(json.dumps(sys.argv[1:]))
assert sys.argv[1:] == ["get", "CODEX_API_KEY"]
assert "OPENAI_API_KEY" not in os.environ
assert "CODEX_API_KEY" not in os.environ
if os.environ.get("FIXTURE_REQUIRE_TTY") == "1":
    with open("/dev/tty", "rb") as tty:
        assert os.tcgetpgrp(tty.fileno()) == os.getpgrp()
if os.environ.get("FIXTURE_VAULT_EXIT"):
    sys.exit(int(os.environ["FIXTURE_VAULT_EXIT"]))
print(os.environ.get("FIXTURE_KEY", "sk-fixture-vault-key-not-real"))
'''


class Capture(TypedDict):
    argv: list[str]
    env: dict[str, str]
    prompt: dict[str, str]
    profile: str
    profile_mode: int


def is_capture(value: object) -> TypeGuard[Capture]:
    if not isinstance(value, dict):
        return False
    args = value.get("argv")
    if not isinstance(args, list) or not all(isinstance(arg, str) for arg in args):
        return False
    for field in ("env", "prompt"):
        mapping = value.get(field)
        if not isinstance(mapping, dict) or not all(
                isinstance(key, str) and isinstance(item, str) for key, item in mapping.items()):
            return False
    return isinstance(value.get("profile"), str) and type(value.get("profile_mode")) is int


class Launcher(unittest.TestCase):
    def setUp(self) -> None:
        scratch = ROOT / ".work/tmp"
        scratch.mkdir(parents=True, exist_ok=True)
        self.directory = Path(tempfile.mkdtemp(prefix="pi-codex-api-test-", dir=scratch))
        self.addCleanup(shutil.rmtree, self.directory)
        self.repo = self.directory / "repo"
        self.repo.mkdir()
        subprocess.run(["git", "init", "-q", str(self.repo)], check=True)
        subprocess.run(["git", "-C", str(self.repo), "-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid",
                        "commit", "--allow-empty", "-qm", "fixture"], check=True)
        self.home = self.directory / "home"
        self.home.mkdir()
        self.bin = self.directory / "bin"
        self.bin.mkdir()
        self.stub("node", NODE)
        self.stub("vault", VAULT)
        self.env = {**os.environ, "HOME": str(self.home), "PATH": f"{self.bin}:{os.environ.get('PATH', '/usr/bin:/bin')}",
                    "XDG_DATA_HOME": str(self.home / "data"), "TMPDIR": str(self.directory),
                    "OPENAI_API_KEY": "inherited-not-the-vault-key", "CODEX_API_KEY": "inherited-code-key",
                    "OPENAI_BASE_URL": "https://wrong.invalid", "OPENAI_PROJECT_ID": "wrong-project",
                    "OPENAI_ORG_ID": "wrong-organization", "OPENAI_IDENTITY_TOKEN_FILE": "/bad-token",
                    "PI_CODING_AGENT_DIR": str(self.home / "wrong-agent"), "PI_SUBAGENT_DEPTH": "9",
                    "PI_SUBAGENTS_EXTRA_AGENT_DIRS": "/wrong-agents", "NODE_OPTIONS": "--import /bad.mjs",
                    "NODE_PATH": "/wrong-modules", "FIXTURE_CAPTURE": str(self.directory / "capture.json"),
                    "FIXTURE_VAULT_CALL": str(self.directory / "vault-call.json"),
                    "FIXTURE_CHILD_STOPPED": str(self.directory / "child-stopped"),
                    "FIXTURE_DESCENDANT_STOPPED": str(self.directory / "descendant-stopped")}
        target = pi_offline.platform_key()
        self.pin = {"schema": 1, "release_url": "https://example.invalid/release", "builder_revision": "b" * 40,
                    "profile": "headless-usr", "version": "1.10.0", "provenance_sha256": "c" * 64,
                    "targets": {target: {"archive": f"pi-headless-usr-1.10.0-{pi_release.TRIPLES[target]}.tar.xz",
                                         "sha256": "a" * 64, "bytes": 1}}}
        self.pin_path = self.directory / "pin.json"
        self.pin_path.write_text(json.dumps(self.pin))
        self.env["USR_PI_RUNTIME_PIN"] = str(self.pin_path)
        prefix = self.home / "data/pi-runtime"
        self.runtime = prefix / "releases" / ("a" * 64)
        self.runtime.mkdir(parents=True)
        (self.runtime / "fixture").write_text("verified content")
        (self.runtime / pi_release.RECEIPT).write_text(json.dumps({
            "pin": self.pin, "target": target, "files": pi_release.inventory(self.runtime)}))
        (prefix / "current").symlink_to("releases/" + "a" * 64)

    def stub(self, name: str, body: str) -> None:
        path = self.bin / name
        path.write_text(f"#!{sys.executable}\n" + body)
        path.chmod(0o755)

    def run_cli(self, *args: str) -> subprocess.CompletedProcess[str]:
        return subprocess.run([sys.executable, "-I", str(LAUNCHER), *args], cwd=self.repo,
                              env=self.env, capture_output=True, text=True, timeout=45)

    def capture(self) -> Capture:
        value: object = json.loads(Path(self.env["FIXTURE_CAPTURE"]).read_text())
        if not is_capture(value):
            raise AssertionError("malformed fixture capture")
        return value

    def logs(self) -> list[Path]:
        return list((self.repo / ".work/logs").glob("*.jsonl"))

    def test_direct_key_isolation_prompt_and_private_cleanup(self) -> None:
        result = self.run_cli("--", "@literal", "prompt", "--model", "is just text")
        self.assertEqual(result.returncode, 0, result.stderr)
        captured = self.capture()
        self.assertEqual(captured["prompt"], {"prompt": "@literal prompt --model is just text"})
        self.assertNotIn(SECRET, json.dumps(captured["env"]))
        for name in ("OPENAI_API_KEY", "PI_CODEX_API_KEY_FD", "CODEX_API_KEY", "OPENAI_BASE_URL", "OPENAI_PROJECT_ID", "OPENAI_ORG_ID",
                     "OPENAI_IDENTITY_TOKEN_FILE", "NODE_OPTIONS", "NODE_PATH", "PI_SUBAGENT_DEPTH",
                     "PI_SUBAGENTS_EXTRA_AGENT_DIRS"):
            self.assertNotIn(name, captured["env"])
        self.assertEqual(captured["env"]["PI_OFFLINE"], "1")
        self.assertEqual(captured["profile_mode"], 0o700)
        self.assertFalse(Path(captured["profile"]).exists())
        self.assertNotIn(SECRET, json.dumps(captured["argv"]))
        self.assertNotIn("@literal", json.dumps(captured["argv"]))
        self.assertIn("completed |", result.stdout)
        self.assertIn("input=100 output=7 cacheRead=80 cacheWrite=0", result.stdout)
        self.assertIn("$0.000170", result.stdout)
        self.assertEqual(len(self.logs()), 1)
        self.assertEqual(self.logs()[0].stat().st_mode & 0o777, 0o600)
        self.assertEqual(self.logs()[0].parent.stat().st_mode & 0o777, 0o700)
        self.assertFalse((self.home / ".pi").exists())
        self.assertEqual(subprocess.check_output(["git", "status", "--porcelain"], cwd=self.repo), b"")

    def test_help_and_invalid_options_have_no_side_effects(self) -> None:
        for option in ("--help", "-h"):
            result = self.run_cli(option)
            self.assertEqual(result.returncode, 0)
            self.assertIn("pi-codex-api 'Review and fix the failing tests'", result.stdout)
            self.assertIn("Maintained by Joshua Li: https://github.com/joshuarli/usr", result.stdout)
        for args in (("--model", "astra"), ("--effort", "high"), ("--budget", "1"), ("--unknown",),
                     ("task", "--model", "astra"), ("task", "--effort=high"), ("task", "--unknown")):
            result = self.run_cli(*args)
            self.assertEqual(result.returncode, 2, result.stderr)
        self.assertFalse(Path(self.env["FIXTURE_VAULT_CALL"]).exists())
        self.assertFalse((self.repo / ".work").exists())

    def test_option_separator_preserves_literal_prompt_words(self) -> None:
        result = self.run_cli("--", "--", "--model", "astra")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.capture()["prompt"], {"prompt": "-- --model astra"})

    def test_editor_arguments_and_empty_prompt(self) -> None:
        self.stub("editor", "import sys\nfrom pathlib import Path\nassert sys.argv[1] == '--fixture'\nPath(sys.argv[2]).write_text('Editor prompt')\n")
        self.env["EDITOR"] = f"{self.bin / 'editor'} --fixture"
        result = self.run_cli()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.capture()["prompt"], {"prompt": "Editor prompt"})
        for text in ("", "  "):
            result = self.run_cli(text)
            self.assertEqual(result.returncode, 2)

    def test_preflight_and_integrity_failure_happen_before_vault(self) -> None:
        for mode in ("fail", "invalid"):
            self.env["FIXTURE_PREFLIGHT"] = mode
            result = self.run_cli("test")
            self.assertEqual(result.returncode, 1)
            self.assertFalse(Path(self.env["FIXTURE_VAULT_CALL"]).exists())
        self.env.pop("FIXTURE_PREFLIGHT")
        (self.runtime / "fixture").write_text("modified")
        result = self.run_cli("test")
        self.assertEqual(result.returncode, 1)
        self.assertIn("missing or modified", result.stderr)
        self.assertFalse(Path(self.env["FIXTURE_VAULT_CALL"]).exists())

    def test_dirty_tree_stops_before_unlock(self) -> None:
        (self.repo / "untracked").write_text("keep")
        result = self.run_cli("test")
        self.assertEqual(result.returncode, 1)
        self.assertIn("not clean", result.stderr)
        self.assertFalse(Path(self.env["FIXTURE_VAULT_CALL"]).exists())

    def test_saved_oauth_tokens_and_invalid_keys_are_rejected(self) -> None:
        for key in ("", "sk-", "oauth-token", "sk-invalid key", "sk-invalid\nkey", "sk-" + "a" * 4096):
            self.env["FIXTURE_KEY"] = key
            result = self.run_cli("test")
            self.assertEqual(result.returncode, 1, result.stderr)
            self.assertFalse(Path(self.env["FIXTURE_CAPTURE"]).exists())
        self.env["FIXTURE_VAULT_EXIT"] = "7"
        result = self.run_cli("test")
        self.assertEqual(result.returncode, 1)
        self.assertIn("exit 7", result.stderr)

    def test_success_record_never_hides_runtime_or_protocol_failures(self) -> None:
        for mode in ("empty", "badjson", "error", "failure", "nonzero", "trailing"):
            with self.subTest(mode=mode):
                self.env["FIXTURE_MODE"] = mode
                result = self.run_cli("test")
                self.assertEqual(result.returncode, 7 if mode == "nonzero" else 1, result.stderr)
                self.assertNotIn("completed |", result.stdout)

    def test_key_is_redacted_from_both_streams_and_log(self) -> None:
        self.env["FIXTURE_MODE"] = "secret"
        result = self.run_cli("test")
        self.assertEqual(result.returncode, 0, result.stderr)
        for text in (result.stdout, result.stderr, self.logs()[0].read_text()):
            self.assertNotIn(SECRET, text)
            self.assertIn("[REDACTED]", text)

    def test_git_summary_failure_does_not_report_completed(self) -> None:
        git = shutil.which("git")
        self.stub("git", f"import os,sys\nif '--short' in sys.argv: sys.exit(8)\nos.execv({git!r}, [{git!r}, *sys.argv[1:]])\n")
        result = self.run_cli("test")
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertIn("final Git summary failed", result.stderr)
        self.assertNotIn("completed |", result.stdout)

    def test_interrupt_keeps_vault_foreground_and_stops_owned_descendants(self) -> None:
        self.env.update(FIXTURE_MODE="block", FIXTURE_REQUIRE_TTY="1")
        pid, descriptor = pty.fork()
        if pid == 0:
            os.chdir(self.repo)
            os.execve(sys.executable, [sys.executable, "-I", str(LAUNCHER), "test"], self.env)
        output = b""
        reaped = False
        try:
            with selectors.DefaultSelector() as selector:
                selector.register(descriptor, selectors.EVENT_READ)
                while b"fixture-ready" not in output:
                    self.assertTrue(selector.select(timeout=15), output.decode(errors="replace"))
                    output += os.read(descriptor, 65536)
                os.kill(pid, signal.SIGINT)
                while selector.select(timeout=15):
                    try:
                        chunk = os.read(descriptor, 65536)
                    except OSError:
                        break
                    if not chunk:
                        break
                    output += chunk
                _, status = os.waitpid(pid, 0)
                reaped = True
            self.assertTrue(os.WIFSIGNALED(status), output.decode(errors="replace"))
            self.assertEqual(os.WTERMSIG(status), signal.SIGINT)
            self.assertIn(b"interrupted", output)
            self.assertTrue(Path(self.env["FIXTURE_CHILD_STOPPED"]).exists())
            self.assertTrue(Path(self.env["FIXTURE_DESCENDANT_STOPPED"]).exists())
            self.assertFalse(Path(self.capture()["profile"]).exists())
            self.assertEqual(len(self.logs()), 1)
        finally:
            os.close(descriptor)
            if not reaped:
                os.kill(pid, signal.SIGKILL)
                os.waitpid(pid, 0)


if __name__ == "__main__":
    unittest.main()
