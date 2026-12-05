import copy
import importlib.util
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
spec = importlib.util.spec_from_file_location("matrix", HERE / "matrix.py")
assert spec is not None and spec.loader is not None
matrix = importlib.util.module_from_spec(spec)
spec.loader.exec_module(matrix)

WS = "/w"


def hook(event, tool, path=None, command=None, ident="repl_x"):
    return {"event": event, "tool": tool, "id": ident, "path": f"{WS}/{path}" if path else None, "command": command}


def both(tool, path=None, command=None):
    return [hook("PreToolUse", tool, path, command), hook("PostToolUse", tool, path, command)]


def run():
    hooks = [hook("PreToolUse", "REPL", ident="toolu_outer"), *both("Read", "index.txt")]
    hooks += [hook("PreToolUse", "Read", path) for path in matrix.NUMBERS]
    hooks += [hook("PostToolUse", "Read", path) for path in matrix.NUMBERS]
    hooks += [*both("Write", "result.txt"), *both("Bash", command="sh check.sh")]
    hooks += [hook("PreToolUse", "Edit", "slots.txt") for _ in range(matrix.SLOTS)]
    hooks += [hook("PostToolUse", "Edit", "slots.txt") for _ in range(matrix.SLOTS)]
    hooks += [hook("PreToolUse", "Read", "missing.txt"), hook("PostToolUse", "REPL", ident="toolu_outer")]
    reply = matrix.MARKER + ' {"check_exit": 0, "check_output": "sum-ok", "missing_error": "File does not exist"}'
    transcript = [
        {"type": "assistant", "isVirtual": True, "message": {"content": [
            {"type": "tool_use", "id": "repl_missing", "name": "Read", "input": {"file_path": f"{WS}/missing.txt"}}]}},
        {"type": "user", "isVirtual": True, "message": {"content": [
            {"type": "tool_result", "tool_use_id": "repl_missing", "is_error": True, "content": "File does not exist"}]}},
        {"type": "assistant", "message": {"content": [{"type": "text", "text": reply}]}},
    ]
    files = {"result.txt": str(sum(matrix.NUMBERS.values())), "slots.txt": "".join(f"slot{i}=done\n" for i in range(matrix.SLOTS))}
    return hooks, transcript, files


class VerdictTests(unittest.TestCase):
    def test_passing_run(self):
        self.assertEqual(matrix.verdict(*run(), WS), [])
        self.assertTrue(matrix.overlapped(run()[0]))

    def test_mutants_are_rejected(self):
        def mutate(change):
            hooks, transcript, files = copy.deepcopy(run())
            change(hooks, transcript, files)
            return matrix.verdict(hooks, transcript, files, WS)

        def reply(t, text):
            t[-1]["message"]["content"][0]["text"] = matrix.MARKER + " " + text

        def drop(h, event, tool, key):
            h.remove(next(x for x in h if x["event"] == event and x["tool"] == tool and key in str(x.get("path") or x.get("command"))))

        def after(h, item, event, tool, key):
            h.insert(next(i for i, x in enumerate(h) if x["event"] == event and x["tool"] == tool
                          and key in str(x.get("path") or x.get("command"))) + 1, item)

        def move(h, tool, key, to):
            item = next(x for x in h if x["tool"] == tool and key in str(x.get("path") or x.get("command")))
            h.remove(item)
            h.insert(to, item)

        cases = {
            "dynamic path skipped": (lambda h, t, f: h.remove(next(x for x in h if str(x["path"]).endswith("n2.txt"))),
                                     "src/deep/n2.txt was not read, though index.txt names it"),
            "check alongside write": (lambda h, t, f: (drop(h, "PostToolUse", "Write", "result.txt"),
                                                        after(h, hook("PostToolUse", "Write", "result.txt"), "PreToolUse", "Bash", "check.sh")),
                                      "check.sh started before the write of result.txt finished"),
            "write before reads finished": (lambda h, t, f: (drop(h, "PostToolUse", "Read", "n3.txt"),
                                                              after(h, hook("PostToolUse", "Read", "src/n3.txt"), "PreToolUse", "Write", "result.txt")),
                                            "result.txt was written before every input was read"),
            "listed file read before the index": (lambda h, t, f: move(h, "Read", "n1.txt", 1), "a listed file was read before index.txt was"),
            "index never read": (lambda h, t, f: [h.remove(x) for x in [x for x in h if str(x["path"]).endswith("index.txt")]],
                                 "index.txt was not read"),
            "two outer scripts": (lambda h, t, f: h.append(hook("PreToolUse", "REPL", ident="toolu_2")),
                                  "the turn did not run as exactly one outer REPL call"),
            "no outer script": (lambda h, t, f: [h.remove(x) for x in [x for x in h if x["tool"] == "REPL"]],
                                "the turn did not run as exactly one outer REPL call"),
            "dependent steps missing": (lambda h, t, f: drop(h, "PreToolUse", "Bash", "check.sh"), "the dependent write and check did not both run"),
            "result missing": (lambda h, t, f: f.update({"result.txt": None}), "result.txt holds None, not the sum"),
            "edits one at a time": (lambda h, t, f: h.__setitem__(slice(None), [x for x in h if x["tool"] != "Edit"] + both("Edit", "slots.txt") * matrix.SLOTS),
                                    "the slots.txt edits ran one at a time, so the concurrent case was not exercised"),
            "failing read never ran": (lambda h, t, f: drop(h, "PreToolUse", "Read", "missing.txt"), "the failing read never ran"),
            "failure only claimed": (lambda h, t, f: t[1]["message"]["content"][0].update(is_error=False),
                                     "the failing read did not reach the script as an error"),
            "check exit not an integer": (lambda h, t, f: reply(t, '{"check_exit": false, "check_output": "sum-ok", "missing_error": "x"}'),
                                          "the script did not see check.sh pass"),
            "no reply": (lambda h, t, f: t.pop(), f"no {matrix.MARKER} reply with a JSON object"),
            "wrong sum": (lambda h, t, f: f.update({"result.txt": "41"}), "result.txt holds '41', not the sum"),
            "lost concurrent edit": (lambda h, t, f: f.update({"slots.txt": f["slots.txt"].replace("slot3=done", "slot3=todo")}),
                                     "a concurrent edit to slots.txt was lost or duplicated"),
            "edits merged into one": (lambda h, t, f: [h.remove(x) for x in [x for x in h if x["tool"] == "Edit" and x["event"] == "PreToolUse"][1:]],
                                      f"expected {matrix.SLOTS} edit calls on slots.txt, saw 1"),
            "swallowed failure": (lambda h, t, f: reply(t, '{"check_exit": 0, "check_output": "sum-ok", "missing_error": null}'),
                                  "the failing read did not reach the script as an error"),
            "check failed": (lambda h, t, f: reply(t, '{"check_exit": 1, "check_output": "sum-wrong", "missing_error": "x"}'),
                             "the script did not see check.sh pass"),
            "call outside a script": (lambda h, t, f: h.append(hook("PreToolUse", "Read", "a.txt", ident="toolu_r")),
                                      "the turn did not run as exactly one outer REPL call"),
        }
        for label, (change, expected) in cases.items():
            with self.subTest(label):
                self.assertIn(expected, mutate(change))

    def test_sigterm_stops_claude_removes_scratch_and_dies_by_the_signal(self):
        import os
        import signal
        import shutil
        import subprocess
        import sys
        import tempfile
        import time
        home = Path(tempfile.mkdtemp(prefix="matrix-home-", dir=os.environ.get("TMPDIR")))
        self.addCleanup(shutil.rmtree, home)
        shims = home / ".local/lib/harness-shims"
        shims.mkdir(parents=True)
        pidfile = home / "child.pid"
        (shims / "claude").write_text(f"#!/bin/sh\necho $$ > {pidfile}\nexec sleep 300\n")
        (shims / "claude").chmod(0o755)
        scratch = HERE.parents[1] / ".work/tmp"
        before = set(scratch.glob("code-mode-matrix-*"))
        process = subprocess.Popen([sys.executable, "-I", str(HERE / "matrix.py")],
                                   env={**os.environ, "HOME": str(home)}, stderr=subprocess.PIPE, text=True)
        deadline = time.monotonic() + 30
        while not pidfile.exists() and time.monotonic() < deadline:
            time.sleep(0.1)
        child = int(pidfile.read_text())
        process.send_signal(signal.SIGTERM)
        _out, err = process.communicate(timeout=30)
        self.assertEqual(process.returncode, -signal.SIGTERM, err)
        self.assertIn("interrupted by SIGTERM", err)
        self.assertEqual(set(scratch.glob("code-mode-matrix-*")), before)
        with self.assertRaises(ProcessLookupError):
            os.kill(child, 0)

    def test_usage(self):
        self.assertEqual(matrix.main(["extra"]), 2)

    def test_serialized_edits_are_not_overlapped(self):
        hooks = [hook(event, "Edit", "slots.txt") for _ in range(matrix.SLOTS) for event in ("PreToolUse", "PostToolUse")]
        self.assertFalse(matrix.overlapped(hooks))

    def test_seed_and_check_agree(self):
        import subprocess
        import tempfile
        with tempfile.TemporaryDirectory(dir=Path(__file__).resolve().parents[2] / ".work/tmp") as root:
            matrix.seed(Path(root))
            (Path(root) / "result.txt").write_text(str(sum(matrix.NUMBERS.values())))
            self.assertEqual(subprocess.run(["sh", "check.sh"], cwd=root, capture_output=True, text=True).stdout, "sum-ok\n")
            (Path(root) / "result.txt").write_text("0")
            self.assertEqual(subprocess.run(["sh", "check.sh"], cwd=root, capture_output=True).returncode, 1)


if __name__ == "__main__":
    unittest.main()
