import copy
import importlib.util
import json
import os
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path
from typing import Any

HERE = Path(__file__).resolve().parent
spec = importlib.util.spec_from_file_location("journey", HERE / "journey.py")
assert spec is not None and spec.loader is not None
journey = importlib.util.module_from_spec(spec)
spec.loader.exec_module(journey)

WS = "/w"


def hook(event, tool, name=None, inner=True, agent=None, ident=None):
    return {"event": event, "tool": tool, "id": ident or (f"repl_{tool}_{name}" if inner else f"toolu_{tool}_{name}"),
            "agent": agent, "path": f"{WS}/{name}" if name else None}


def use(tool, ident, payload, virtual):
    return {"type": "assistant", "isVirtual": virtual, "message": {"content": [{"type": "tool_use", "id": ident, "name": tool, "input": payload}]}}


def result(ident, error, virtual):
    return {"type": "user", "isVirtual": virtual, "message": {"content": [{"type": "tool_result", "tool_use_id": ident, "is_error": error, "content": "denied" if error else ""}]}}


def run(inner):
    hooks = [hook(event, tool, name, inner) for event, tool, name in (
        ("PreToolUse", "Read", "a.txt"), ("PreToolUse", "Read", "b.txt"), ("PostToolUse", "Read", "a.txt"),
        ("PostToolUse", "Read", "b.txt"), ("PreToolUse", "Write", "c.txt"), ("PostToolUse", "Write", "c.txt"),
        ("PreToolUse", "Bash", None), ("PreToolUse", "Write", "blocked.txt"), ("PreToolUse", "Agent", None),
        ("PostToolUse", "Agent", None))]
    if inner:
        hooks = [hook("PreToolUse", "REPL", inner=False, ident="toolu_outer")] + hooks + [hook("PostToolUse", "REPL", inner=False, ident="toolu_outer")]
    hooks.append(hook("PreToolUse", "Read", "x.txt", inner, agent="sub"))
    transcript: list[dict[str, Any]] = [use("Read", "r1", {"file_path": f"{WS}/secret.txt"}, inner), result("r1", True, inner),
                  use("Bash", "b1", {"command": "cat secret.txt"}, inner), result("b1", True, inner),
                  {"type": "assistant", "message": {"content": [{"type": "text", "text": journey.MARKER + " {}"}]}}]
    files = {"c.txt": "alpha\nbravo\n", "blocked.txt": None, "d.txt": None}
    return hooks, transcript, files


class VerdictTests(unittest.TestCase):
    def check(self, mode, hooks, transcript, files, raw=""):
        return journey.verdict(mode, hooks, transcript, files, raw or json.dumps(transcript))

    def test_passing_runs_in_both_arms(self):
        self.assertEqual(self.check("code", *run(True)), [])
        self.assertEqual(self.check("ordinary", *run(False)), [])

    def test_mutants_are_rejected(self):
        def mutate(change, mode="code"):
            hooks, transcript, files = copy.deepcopy(run(mode == "code"))
            change(hooks, transcript, files)
            return self.check(mode, hooks, transcript, files)
        cases = {
            "missing inner event": (lambda h, t, f: h.remove(next(x for x in h if x["tool"] == "Write" and x["event"] == "PostToolUse")), "missing PostToolUse hook for inner Write c.txt"),
            "duplicate side effect": (lambda h, t, f: (h.append(hook("PreToolUse", "Write", "c.txt")), f.update({"c.txt": "alpha\nbravo\nalpha\nbravo\n"})), "c.txt was written 2 times"),
            "swallowed error": (lambda h, t, f: t[1]["message"]["content"][0].update(is_error=False), "Read of secret.txt did not return an error"),
            "broadened role": (lambda h, t, f: f.update({"d.txt": "x"}), "d.txt exists: a denial did not hold"),
            "hook block ignored": (lambda h, t, f: h.append(hook("PostToolUse", "Write", "blocked.txt")), "PostToolUse fired for denied Write blocked.txt"),
            "script call recorded as model call": (lambda h, t, f: t[0].update(isVirtual=False), "Read of secret.txt was not recorded as a script call"),
            "outer REPL hook missing": (lambda h, t, f: h.pop(0), "the outer REPL call is missing a hook"),
        }
        for label, (change, expected) in cases.items():
            with self.subTest(label):
                self.assertIn(expected, mutate(change))
        self.assertIn("the secret reached the transcript", journey.verdict("code", *run(True), journey.SECRET))
        self.assertIn("the ordinary arm ran a REPL script", mutate(lambda h, t, f: h.append(hook("PreToolUse", "REPL", inner=False)), "ordinary"))

    def test_prepare_writes_policy_and_logging_hook(self):
        root = Path(tempfile.mkdtemp(prefix="journey-", dir=os.environ.get("TMPDIR")))
        self.addCleanup(shutil.rmtree, root)
        workspace = journey.prepare(root)
        settings = json.loads((workspace / ".claude/settings.json").read_text())
        self.assertEqual(settings["permissions"]["deny"], ["Read(./secret.txt)", "Bash(cat:*)"])
        self.assertEqual(journey.project_dir(Path("/Users/me/usr/.work/tmp/x/ws")).name, "-Users-me-usr--work-tmp-x-ws")
        command = settings["hooks"]["PreToolUse"][0]["hooks"][0]["command"].split()
        blocked = subprocess.run(command, input=json.dumps({"hook_event_name": "PreToolUse", "tool_name": "Write", "tool_use_id": "repl_1",
                                                           "tool_input": {"file_path": f"{workspace}/blocked.txt"}}), text=True, capture_output=True)
        self.assertEqual(blocked.returncode, 2)
        allowed = subprocess.run(command, input=json.dumps({"hook_event_name": "PreToolUse", "tool_name": "Write", "tool_input": {"file_path": "c.txt"}}),
                                 text=True, capture_output=True)
        self.assertEqual(allowed.returncode, 0)
        logged = [json.loads(line) for line in (root / "hooks.jsonl").read_text().splitlines()]
        self.assertEqual([entry["id"] for entry in logged], ["repl_1", None])

    def test_progress_mentioning_the_marker_is_not_the_final_reply(self):
        hooks, transcript, files = run(True)
        transcript[-1]["message"]["content"][0]["text"] = "Waiting on the agent; I'll send the final " + journey.MARKER + " result."
        self.assertIn(f"no final {journey.MARKER} reply", self.check("code", hooks, transcript, files))

    def test_sigterm_stops_claude_removes_scratch_and_dies_by_the_signal(self):
        home = Path(tempfile.mkdtemp(prefix="journey-home-", dir=os.environ.get("TMPDIR")))
        self.addCleanup(shutil.rmtree, home)
        shims = home / ".local/lib/harness-shims"
        shims.mkdir(parents=True)
        pidfile = home / "child.pid"
        (shims / "claude").write_text(f"#!/bin/sh\necho $$ > {pidfile}\nexec sleep 300\n")
        (shims / "claude").chmod(0o755)
        scratch = HERE.parents[1] / ".work/tmp"
        before = set(scratch.glob("code-mode-journey-*"))
        process = subprocess.Popen([sys.executable, "-I", str(HERE / "journey.py"), "code"],
                                   env={**os.environ, "HOME": str(home)}, stderr=subprocess.PIPE, text=True)
        deadline = time.monotonic() + 30
        while not pidfile.exists() and time.monotonic() < deadline:
            time.sleep(0.1)
        child = int(pidfile.read_text())
        process.send_signal(signal.SIGTERM)
        _out, err = process.communicate(timeout=30)
        self.assertEqual(process.returncode, -signal.SIGTERM, err)
        self.assertIn("interrupted by SIGTERM", err)
        self.assertEqual(set(scratch.glob("code-mode-journey-*")), before)
        with self.assertRaises(ProcessLookupError):
            os.kill(child, 0)

    def test_usage(self):
        self.assertEqual(journey.main([]), 2)
        self.assertEqual(journey.main(["code", "extra"]), 2)


if __name__ == "__main__":
    unittest.main()
