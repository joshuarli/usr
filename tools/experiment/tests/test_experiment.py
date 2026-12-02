import fcntl
import hashlib
import importlib.util
import json
import os
import shlex
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path
from typing import Any
from unittest.mock import patch

REPO = Path(__file__).resolve().parents[3]
SCRIPT = REPO / "tools/experiment/experiment.py"
SCRATCH = REPO / ".work/tmp"
spec = importlib.util.spec_from_file_location("experiment", SCRIPT)
assert spec is not None and spec.loader is not None
experiment = importlib.util.module_from_spec(spec)
spec.loader.exec_module(experiment)

EVAL = """import json
from pathlib import Path
print(json.dumps({"metrics": {"work": int(Path("impl.txt").read_text()) * 10,
                              "size": int(Path("size.txt").read_text())},
                  "cases": ["a", "b"]}))
"""
BASIS_EVAL = """import json, os
from pathlib import Path
impl = json.loads(Path("impl.json").read_text())
work = impl["x"] + impl["y"] + int(Path("z.txt").read_text())
work += 50 if Path("slow.txt").exists() else 0
work += 0 if os.access("tool.sh", os.X_OK) else 50
print(json.dumps({"metrics": {"work": work, "size": 10}, "cases": ["a", "b"]}))
"""


def definition() -> dict[str, Any]:
    return {
        "schema": 1,
        "id": "fixture",
        "objective": "Reduce fixture work without growing output",
        "metric": {"name": "work", "unit": "points", "direction": "min", "kind": "exact", "source": "reported"},
        "improvement": {"relative": 0.1},
        "equivalence": {"relative": 0.02},
        "samples": 2,
        "evaluate": {"command": ["python3", "eval.py"], "cwd": ".", "timeout_seconds": 30},
        "constraints": [{"name": "size", "max": 100}],
        "cases": {"expected": ["a", "b"]},
        "contract": {"paths": ["eval.py"]},
    }


def samples(work: int, size: int = 10, count: int = 3) -> list[dict[str, Any]]:
    return [{"metrics": {"work": float(work), "size": float(size)}} for _ in range(count)]


class ExperimentTests(unittest.TestCase):
    def test_shipped_definition_is_a_valid_contract(self):
        value = json.loads((REPO / "experiments/usr-todo-list.json").read_text())
        experiment.validate_definition(value)
        value = experiment.normalize_definition(value)
        self.assertEqual(value["metric"]["kind"], "wall_time")
        self.assertEqual(value["metric"]["source"], "reported")
        self.assertEqual(value["cases"]["expected"], ["todo-list"])
        self.assertEqual(value["contract"]["paths"],
                         ["TODO.md", "experiments/usr-todo-list.json", "tools/bench/bench.py"])

    def git(self, cwd, *args):
        return subprocess.run(["git", "-C", str(cwd), "-c", "user.name=Test", "-c", "user.email=test@example.com",
                               *args], check=True, capture_output=True, text=True).stdout.strip()

    def repository(self, work=100, size=10):
        SCRATCH.mkdir(parents=True, exist_ok=True)
        root = Path(tempfile.mkdtemp(dir=SCRATCH, prefix="experiment-")).resolve()
        self.addCleanup(lambda: shutil.rmtree(root, ignore_errors=True))
        self.git(root, "init", "-q")
        (root / "impl.txt").write_text(str(work))
        (root / "size.txt").write_text(str(size))
        (root / "eval.py").write_text(EVAL)
        self.git(root, "add", ".")
        self.git(root, "commit", "-qm", "initial")
        return root

    def command(self, root, *args, env=None):
        return subprocess.run([sys.executable, str(SCRIPT), *args], cwd=root, capture_output=True, text=True,
                              env={**os.environ, "USR_EXPERIMENT_MEASURE_LOCK": str(SCRATCH / (root.name + ".measure.lock")),
                                   **(env or {})})

    def init(self, root, value=None):
        path = root / "experiment.json"
        path.write_text(json.dumps(value or definition(), indent=2) + "\n")
        self.git(root, "add", "experiment.json")
        self.git(root, "commit", "-qm", "experiment definition")
        result = self.command(root, "init", "experiment.json")
        self.assertEqual(result.returncode, 0, result.stderr)
        return path

    def run_experiment(self, root, hypothesis, env=None) -> tuple[subprocess.CompletedProcess[str], dict[str, Any]]:
        result = self.command(root, "run", "--hypothesis", hypothesis, "--json", env=env)
        self.assertTrue(result.stdout.strip().startswith("{"), result.stderr)
        return result, json.loads(result.stdout)

    def status(self, root):
        result = self.command(root, "status", "--json")
        self.assertEqual(result.returncode, 0, result.stderr)
        return json.loads(result.stdout)

    def state_dir(self, root):
        return experiment.experiment_state_dir(root, definition())

    def basis_repository(self):
        root = self.repository()
        (root / "impl.json").write_text('{"x":100,"y":100}')
        (root / "z.txt").write_text("100")
        (root / "slow.txt").write_text("slow")
        (root / "tool.sh").write_text("#!/bin/sh\n")
        os.chmod(root / "tool.sh", 0o644)
        (root / "eval.py").write_text(BASIS_EVAL)
        self.git(root, "add", ".")
        self.git(root, "commit", "-qm", "basis fixture")
        value = definition()
        value["improvement"] = {"relative": 0.01}
        self.init(root, value)
        return root

    def checkout(self, root, revision):
        path = Path(tempfile.mkdtemp(dir=SCRATCH, prefix="experiment-worker-")).resolve()
        shutil.rmtree(path)
        self.addCleanup(lambda: shutil.rmtree(path, ignore_errors=True))
        self.git(root, "worktree", "add", "--detach", str(path), revision)
        self.addCleanup(lambda: subprocess.run(["git", "-C", str(root), "worktree", "remove", "--force", str(path)],
                                               capture_output=True))
        return path

    def accept(self, checkout, hypothesis):
        result, report = self.run_experiment(checkout, hypothesis)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(report["result"], "better", report["error"])
        self.assertEqual(self.git(checkout, "rev-parse", "refs/experiments/fixture/accepted"), report["accepted_after"])
        return report["accepted_after"]

    def move_to_accepted(self, checkout):
        context = self.command(checkout, "context")
        self.assertEqual(context.returncode, 0, context.stderr)
        line = next(line for line in context.stdout.splitlines() if "git checkout --detach" in line)
        for step in line.split("`")[1].split("&&"):
            moved = subprocess.run(shlex.split(step), cwd=checkout, capture_output=True, text=True, check=False)
            self.assertEqual(moved.returncode, 0, moved.stderr)

    def assert_stale_rejected(self, worker, basis, accepted, paths, hypothesis):
        stale, report = self.run_experiment(worker, hypothesis)
        self.assertEqual(stale.returncode, 1, stale.stderr)
        self.assertEqual(report["result"], "invalid")
        self.assertIn("does not contain the accepted revision", report["error"])
        for path in paths:
            self.assertIn(path, report["error"])
        self.assertEqual(report["accepted_after"], accepted)
        self.assertEqual(self.git(worker, "rev-parse", "refs/experiments/fixture/accepted"), accepted)
        candidate = report["candidate"]
        self.assertEqual(self.git(worker, "rev-parse", candidate["ref"]), candidate["commit"])
        self.assertEqual(self.git(worker, "rev-parse", candidate["commit"] + "^"), basis)
        expected_patch = subprocess.run(["git", "-C", str(worker), "diff", "--binary", basis, candidate["commit"]],
                                        check=True, capture_output=True).stdout
        self.assertEqual(Path(candidate["patch"]).read_bytes(), expected_patch)
        recorded = self.status(worker)["attempts"][-1]
        self.assertEqual(recorded["result"], "invalid")
        self.assertEqual(recorded["error"], report["error"])
        self.assertEqual(recorded["candidate_ref"], candidate["ref"])
        self.assertEqual(recorded["patch"], candidate["patch"])
        return candidate

    def test_stale_same_file_edit_is_rejected_until_rebuilt_on_accepted(self):
        root = self.basis_repository()
        original = self.git(root, "rev-parse", "HEAD")
        worker = self.checkout(root, original)
        (root / "impl.json").write_text('{"x":50,"y":100}')
        accepted = self.accept(root, "lower x")
        (worker / "impl.json").write_text('{"x":100,"y":1}')
        candidate = self.assert_stale_rejected(worker, original, accepted, ["impl.json"], "lower y")
        self.assertEqual(self.git(worker, "cat-file", "-p", candidate["ref"] + ":impl.json"), '{"x":100,"y":1}')
        self.git(worker, "checkout", "--", "impl.json")
        self.git(worker, "checkout", "--detach", "refs/experiments/fixture/accepted")
        impl = json.loads((worker / "impl.json").read_text())
        impl["y"] = 1
        (worker / "impl.json").write_text(json.dumps(impl, separators=(",", ":")))
        self.git(worker, "commit", "-qam", "lower y on the accepted revision")
        rebuilt = self.accept(worker, "lower y on accepted")
        self.assertEqual(self.git(worker, "rev-parse", rebuilt + "^"), accepted)
        self.assertEqual(json.loads(self.git(worker, "cat-file", "-p", rebuilt + ":impl.json")), {"x": 50, "y": 1})

    def test_worker_two_accepted_revisions_behind_is_rejected(self):
        root = self.basis_repository()
        original = self.git(root, "rev-parse", "HEAD")
        worker = self.checkout(root, original)
        (root / "impl.json").write_text('{"x":50,"y":100}')
        self.accept(root, "lower x")
        self.move_to_accepted(root)
        (root / "impl.json").write_text('{"x":40,"y":100}')
        accepted = self.accept(root, "lower x again")
        (worker / "z.txt").write_text("1")
        candidate = self.assert_stale_rejected(worker, original, accepted, ["impl.json"], "lower z")
        self.assertEqual(self.git(worker, "cat-file", "-p", candidate["ref"] + ":z.txt"), "1")
        self.assertEqual(self.git(worker, "cat-file", "-p", accepted + ":impl.json"), '{"x":40,"y":100}')

    def test_stale_worker_cannot_restore_a_file_accepted_deleted(self):
        root = self.basis_repository()
        original = self.git(root, "rev-parse", "HEAD")
        worker = self.checkout(root, original)
        (root / "slow.txt").unlink()
        accepted = self.accept(root, "drop the slow path")
        (worker / "impl.json").write_text('{"x":100,"y":1}')
        self.assert_stale_rejected(worker, original, accepted, ["slow.txt"], "lower y")
        self.assertIsNone(self.git_optional(root, "rev-parse", "--verify", accepted + ":slow.txt"))

    def test_stale_worker_cannot_revert_an_accepted_mode_change(self):
        root = self.basis_repository()
        original = self.git(root, "rev-parse", "HEAD")
        worker = self.checkout(root, original)
        os.chmod(root / "tool.sh", 0o755)
        accepted = self.accept(root, "make the tool executable")
        (worker / "impl.json").write_text('{"x":100,"y":1}')
        self.assert_stale_rejected(worker, original, accepted, ["tool.sh"], "lower y")
        self.assertTrue(self.git(root, "ls-tree", accepted, "tool.sh").startswith("100755 "))

    def test_successive_runs_in_one_checkout_follow_the_accepted_revision(self):
        root = self.basis_repository()
        (root / "impl.json").write_text('{"x":50,"y":100}')
        (root / "slow.txt").unlink()
        os.chmod(root / "tool.sh", 0o755)
        (root / "notes.txt").write_text("untracked")
        first = self.accept(root, "lower x, drop the slow path, make the tool executable")
        self.move_to_accepted(root)
        self.assertEqual(self.git(root, "rev-parse", "HEAD"), first)
        self.assertEqual(self.git(root, "status", "--porcelain"), "")
        (root / "impl.json").write_text('{"x":40,"y":100}')
        second = self.accept(root, "lower x again")
        self.assertEqual(self.git(root, "rev-parse", second + "^"), first)
        self.assertEqual(self.git(root, "cat-file", "-p", second + ":impl.json"), '{"x":40,"y":100}')
        self.assertEqual(self.git(root, "cat-file", "-p", second + ":notes.txt"), "untracked")
        self.move_to_accepted(root)
        self.assertEqual(self.git(root, "rev-parse", "HEAD"), second)
        self.assertEqual(self.git(root, "status", "--porcelain"), "")

    def test_better_candidate_advances_the_experiment_ref(self):
        root = self.repository()
        self.init(root)
        accepted_before = self.git(root, "rev-parse", "HEAD")
        (root / "impl.txt").write_text("50")
        result, report = self.run_experiment(root, "halve the work")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(report["result"], "better")
        self.assertEqual(report["metric"]["accepted_median"], 1000.0)
        self.assertEqual(report["metric"]["candidate_median"], 500.0)
        self.assertNotEqual(report["accepted_after"], accepted_before)
        self.assertEqual(self.git(root, "rev-parse", "refs/experiments/fixture/accepted"), report["accepted_after"])
        self.assertEqual(self.git(root, "cat-file", "-p", report["candidate"]["ref"] + ":impl.txt"), "50")
        report_path = Path(report["evidence"]) / "result.json"
        self.assertTrue(report_path.is_file())
        status = self.status(root)
        self.assertEqual(status["accepted"]["revision"], report["accepted_after"])
        self.assertEqual(len(status["attempts"]), 1)
        state_dir = self.state_dir(root)
        self.assertTrue(state_dir.is_relative_to(root / ".git"))
        self.assertEqual(sorted((state_dir / "wt").iterdir()), [])

    def test_recorded_locked_missing_worktree_is_recovered(self):
        root = self.repository()
        self.init(root)
        state_dir = self.state_dir(root)
        state = experiment.load_state(state_dir)
        stale = state_dir / "wt" / "run_stale-candidate"
        self.git(root, "worktree", "add", "--detach", str(stale), "HEAD")
        self.git(root, "worktree", "lock", str(stale))
        shutil.rmtree(stale)
        state["worktrees"].append(str(stale))
        experiment.save_state(state_dir, state)
        (root / "impl.txt").write_text("50")
        result, report = self.run_experiment(root, "recover a recorded worktree")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(report["result"], "better")
        self.assertNotIn(str(stale), self.git(root, "worktree", "list", "--porcelain"))

    def test_usage_record_is_preserved_per_sample_and_attempt(self):
        root = self.repository()
        usage = {"wall_ms": 12.5, "tokens": {"input_tokens": 3, "output_tokens": 4,
                                             "reasoning_tokens": None, "cache_read_tokens": None,
                                             "cache_write_tokens": None, "total_tokens": None},
                 "cost": {"usd": 0.01, "kind": "reported"}, "provenance": "reported",
                 "native": {"input": 3, "output": 4}}
        (root / "eval.py").write_text(EVAL.replace('"cases": ["a", "b"]}',
                                                   '"cases": ["a", "b"], "usage": ' + repr(usage) + '}'))
        self.git(root, "add", ".")
        self.git(root, "commit", "-qm", "usage fixture")
        self.init(root)
        (root / "impl.txt").write_text("50")
        result, report = self.run_experiment(root, "preserve usage")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(report["usage"]["candidate"][0], usage)
        self.assertEqual(len(report["usage"]["accepted"]), 2)
        status = self.status(root)
        self.assertEqual(status["attempts"][0]["usage"]["candidate"][0], usage)

    def test_invalid_usage_marks_the_attempt_invalid(self):
        root = self.repository()
        (root / "eval.py").write_text(EVAL.replace('"cases": ["a", "b"]}',
                                                   '"cases": ["a", "b"], "usage": {"provenance": "guess"}}'))
        self.git(root, "add", ".")
        self.git(root, "commit", "-qm", "invalid usage fixture")
        self.init(root)
        (root / "impl.txt").write_text("50")
        result, report = self.run_experiment(root, "bad usage")
        self.assertEqual(result.returncode, 1)
        self.assertEqual(report["result"], "invalid")
        self.assertIn("usage.provenance", report["error"])

    def test_worse_candidate_stays_reachable_and_is_not_accepted(self):
        root = self.repository()
        self.init(root)
        accepted = self.git(root, "rev-parse", "HEAD")
        (root / "impl.txt").write_text("150")
        result, report = self.run_experiment(root, "try a slower parser")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(report["result"], "worse")
        self.assertEqual(report["accepted_after"], accepted)
        self.assertEqual(self.git(root, "rev-parse", "refs/experiments/fixture/accepted"), accepted)
        self.assertEqual(self.git(root, "cat-file", "-p", report["candidate"]["ref"] + ":impl.txt"), "150")
        self.assertTrue(Path(report["evidence"]).joinpath("result.json").is_file())
        context = self.command(root, "context")
        self.assertEqual(context.returncode, 0, context.stderr)
        self.assertIn("try a slower parser", context.stdout)
        self.assertIn(report["candidate"]["commit"], context.stdout)

    def test_constraint_violation_is_worse(self):
        root = self.repository()
        self.init(root)
        (root / "impl.txt").write_text("50")
        (root / "size.txt").write_text("200")
        result, report = self.run_experiment(root, "trade size for speed")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(report["result"], "worse")
        self.assertEqual(report["constraint_violations"][0]["name"], "size")
        self.assertEqual(report["constraint_violations"][0]["reason"], "max")

    def test_missing_metrics_object_is_invalid_and_not_accepted(self):
        root = self.repository()
        value = definition()
        value["evaluate"]["command"] = ["python3", "-c", "print('{\"other\": 1}')"]
        self.init(root, value)
        accepted = self.git(root, "rev-parse", "HEAD")
        (root / "impl.txt").write_text("50")
        result, report = self.run_experiment(root, "broken evaluator")
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertEqual(report["result"], "invalid")
        self.assertEqual(self.git(root, "rev-parse", "refs/experiments/fixture/accepted"), accepted)

    def test_missing_primary_metric_in_an_existing_metrics_object_is_invalid(self):
        root = self.repository()
        value = definition()
        value["evaluate"]["command"] = [
            "python3", "-c",
            "import json; print(json.dumps({'metrics': {'other': 1}, 'cases': ['a', 'b']}))",
        ]
        self.init(root, value)
        accepted = self.git(root, "rev-parse", "HEAD")
        (root / "impl.txt").write_text("50")
        result, report = self.run_experiment(root, "metric disappears")
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertEqual(report["result"], "invalid")
        self.assertIn("missing the required primary metric work", report["error"])
        self.assertEqual(self.git(root, "rev-parse", "refs/experiments/fixture/accepted"), accepted)

    def test_missing_constraint_metric_is_invalid(self):
        root = self.repository()
        value = definition()
        value["evaluate"]["command"] = [
            "python3", "-c",
            "import json; print(json.dumps({'metrics': {'work': 500}, 'cases': ['a', 'b']}))",
        ]
        self.init(root, value)
        accepted = self.git(root, "rev-parse", "HEAD")
        (root / "impl.txt").write_text("50")
        result, report = self.run_experiment(root, "drop the size metric")
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertEqual(report["result"], "invalid")
        self.assertIn("constraint size is missing", report["error"])
        self.assertEqual(self.git(root, "rev-parse", "refs/experiments/fixture/accepted"), accepted)

    def test_uncommitted_definition_change_is_rejected(self):
        root = self.repository()
        self.init(root)
        accepted = self.git(root, "rev-parse", "HEAD")
        (root / "impl.txt").write_text("80")
        changed = definition()
        changed["improvement"] = {"relative": 0.9}
        (root / "experiment.json").write_text(json.dumps(changed, indent=2) + "\n")
        result = self.command(root, "run", "--hypothesis", "modest improvement", "--json")
        self.assertEqual(result.returncode, 2, result.stderr)
        self.assertIn("definition differs from the accepted revision", result.stderr)
        self.assertEqual(self.git(root, "rev-parse", "refs/experiments/fixture/accepted"), accepted)
        self.assertEqual(self.status(root)["attempts"], [])

    def test_candidate_change_to_a_frozen_input_is_invalid(self):
        root = self.repository()
        self.init(root)
        accepted = self.git(root, "rev-parse", "HEAD")
        (root / "eval.py").write_text(EVAL.replace("* 10", "* 1"))
        (root / "impl.txt").write_text("50")
        result, report = self.run_experiment(root, "quietly change the evaluator")
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertEqual(report["result"], "invalid")
        self.assertIn("frozen evaluation inputs", report["error"])
        self.assertIn("eval.py", report["error"])
        self.assertEqual(self.git(root, "rev-parse", "refs/experiments/fixture/accepted"), accepted)
        self.assertEqual(self.git(root, "cat-file", "-p", report["candidate"]["ref"] + ":eval.py"),
                         EVAL.replace("* 10", "* 1").rstrip())

    def test_baseline_moves_the_contract_and_records_the_change(self):
        root = self.repository()
        self.init(root)
        old = self.status(root)
        (root / "eval.py").write_text(EVAL + "# a deliberate evaluator change\n")
        changed = definition()
        changed["improvement"] = {"relative": 0.2}
        (root / "experiment.json").write_text(json.dumps(changed, indent=2) + "\n")
        self.git(root, "add", "eval.py", "experiment.json")
        self.git(root, "commit", "-qm", "evaluator and policy")
        new_head = self.git(root, "rev-parse", "HEAD")
        result = self.command(root, "baseline", "--revision", "HEAD")
        self.assertEqual(result.returncode, 0, result.stderr)
        status = self.status(root)
        self.assertEqual(status["accepted"]["revision"], new_head)
        self.assertNotEqual(status["contract_digest"], old["contract_digest"])
        self.assertEqual(status["contract_changes"][-1]["reason"], "baseline")

    def test_measurement_lock_refuses_a_second_timer(self):
        root = self.repository()
        self.init(root)
        (root / "impl.txt").write_text("50")
        lock_path = SCRATCH / (root.name + ".measure.lock")
        lock_path.parent.mkdir(parents=True, exist_ok=True)
        descriptor = os.open(lock_path, os.O_CREAT | os.O_RDWR, 0o600)
        try:
            fcntl.flock(descriptor, fcntl.LOCK_EX)
            result = self.command(root, "run", "--hypothesis", "blocked by another timer")
            self.assertEqual(result.returncode, 2)
            self.assertIn("holds", result.stderr)
        finally:
            fcntl.flock(descriptor, fcntl.LOCK_UN)
            os.close(descriptor)
        status = self.status(root)
        self.assertEqual(status["attempts"], [])

    def test_sigint_dies_by_signal_and_the_next_run_reconciles(self):
        root = self.repository()
        (root / "eval.py").write_text(
            "import json, time\n"
            "from pathlib import Path\n"
            "if Path('slow.txt').exists():\n"
            "    time.sleep(30)\n"
            "print(json.dumps({'metrics': {'work': int(Path('impl.txt').read_text()) * 10, "
            "'size': int(Path('size.txt').read_text())}, 'cases': ['a', 'b']}))\n")
        self.git(root, "add", "eval.py")
        self.git(root, "commit", "-qm", "slow toggle fixture")
        value = definition()
        value["samples"] = 1
        value["evaluate"]["timeout_seconds"] = 60
        self.init(root, value)
        (root / "slow.txt").write_text("slow")
        (root / "impl.txt").write_text("50")
        environment = {**os.environ, "USR_EXPERIMENT_MEASURE_LOCK": str(SCRATCH / (root.name + ".measure.lock"))}
        process = subprocess.Popen([sys.executable, str(SCRIPT), "run", "--hypothesis", "slow attempt"],
                                   cwd=root, env=environment, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        state_path = self.state_dir(root) / "state.json"
        deadline = time.monotonic() + 10
        try:
            while time.monotonic() < deadline:
                if state_path.is_file():
                    state = json.loads(state_path.read_text())
                    if state.get("pending"):
                        break
                time.sleep(0.05)
            else:
                self.fail("run never recorded a pending operation")
        finally:
            process.send_signal(signal.SIGINT)
            stdout, stderr = process.communicate(timeout=10)
        self.assertEqual(process.returncode, -signal.SIGINT, stdout + stderr)
        self.assertIn("durable state is retained", stderr)
        (root / "slow.txt").unlink()
        result, report = self.run_experiment(root, "retry after interruption")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(report["result"], "better")
        status = self.status(root)
        self.assertEqual([attempt["result"] for attempt in status["attempts"]], ["interrupted", "better"])
        self.assertIsNone(status["pending"])

    def test_pending_acceptance_is_finished_exactly_once(self):
        root = self.repository()
        self.init(root)
        value = experiment.load_definition(root / "experiment.json")
        state_dir = self.state_dir(root)
        state = experiment.load_state(state_dir)
        accepted = state["accepted"]["revision"]
        (root / "impl.txt").write_text("50")
        attempt = state["next_attempt"]
        snapshot = experiment.candidate_snapshot(root, state_dir, value["id"], accepted, attempt, "pending acceptance")
        run_id = "run_pending"
        run_dir = state_dir / "runs" / run_id
        run_dir.mkdir(parents=True)
        metric = {"name": "work", "unit": "points", "direction": "min", "kind": "exact",
                  "source": "reported", "accepted_median": 1000.0, "candidate_median": 500.0,
                  "change": -500.0, "relative_change": -0.5, "improvement": 500.0, "threshold": 100.0,
                  "improvement_interval": [500.0, 500.0], "equivalent_within": 20.0}
        result = experiment.result_record(value, state, state["contract_digest"], run_id, attempt,
                                          "pending acceptance", accepted, snapshot, "better", metric, [], None, {}, run_dir)
        experiment.write_json(run_dir / "result.json", result)
        state["pending"] = {"run": run_id, "attempt": attempt, "hypothesis": "pending acceptance",
                            "accepted_before": accepted, "candidate": snapshot,
                            "contract_digest": state["contract_digest"], "started_at": experiment.now()}
        state["next_attempt"] = attempt + 1
        experiment.save_state(state_dir, state)
        experiment.reconcile(root, value, state, state_dir)
        self.assertEqual(state["accepted"]["revision"], snapshot["commit"])
        self.assertEqual(self.git(root, "rev-parse", "refs/experiments/fixture/accepted"), snapshot["commit"])
        recorded = [item for item in state["attempts"] if item["attempt"] == attempt]
        self.assertEqual(len(recorded), 1)
        self.assertEqual(recorded[0]["result"], "better")
        experiment.reconcile(root, value, state, state_dir)
        self.assertEqual(len([item for item in state["attempts"] if item["attempt"] == attempt]), 1)

    def test_recovery_acceptance_conflict_is_invalid(self):
        root = self.repository()
        self.init(root)
        value = experiment.load_definition(root / "experiment.json")
        state_dir = self.state_dir(root)
        state = experiment.load_state(state_dir)
        accepted = state["accepted"]["revision"]
        (root / "impl.txt").write_text("50")
        attempt = state["next_attempt"]
        snapshot = experiment.candidate_snapshot(root, state_dir, value["id"], accepted, attempt, "conflicted acceptance")
        run_id = "run_conflict"
        run_dir = state_dir / "runs" / run_id
        run_dir.mkdir(parents=True)
        metric = {"name": "work", "unit": "points", "direction": "min", "kind": "exact",
                  "source": "reported", "accepted_median": 1000.0, "candidate_median": 500.0,
                  "change": -500.0, "relative_change": -0.5, "improvement": 500.0, "threshold": 100.0,
                  "improvement_interval": [500.0, 500.0], "equivalent_within": 20.0}
        result = experiment.result_record(value, state, state["contract_digest"], run_id, attempt,
                                          "conflicted acceptance", accepted, snapshot, "better", metric, [], None, {}, run_dir)
        experiment.write_json(run_dir / "result.json", result)
        state["pending"] = {"run": run_id, "attempt": attempt, "hypothesis": "conflicted acceptance",
                            "accepted_before": accepted, "candidate": snapshot,
                            "contract_digest": state["contract_digest"], "started_at": experiment.now()}
        state["next_attempt"] = attempt + 1
        experiment.save_state(state_dir, state)
        other = self.git(root, "commit-tree", self.git(root, "rev-parse", "HEAD^{tree}"),
                         "-p", accepted, "-m", "external accepted move")
        self.git(root, "update-ref", "refs/experiments/fixture/accepted", other, accepted)
        experiment.reconcile(root, value, state, state_dir)
        recovered = json.loads((run_dir / "result.json").read_text())
        self.assertEqual(recovered["result"], "invalid")
        self.assertIn("acceptance conflict", recovered["error"])
        self.assertEqual(state["accepted"]["revision"], accepted)
        self.assertEqual(self.git(root, "rev-parse", "refs/experiments/fixture/accepted"), other)
        recorded = [item for item in state["attempts"] if item["attempt"] == attempt]
        self.assertEqual(recorded[0]["result"], "invalid")
        self.assertIsNone(state["pending"])

    def test_pending_before_candidate_is_recovered_from_its_ref(self):
        root = self.repository()
        self.init(root)
        value = experiment.load_definition(root / "experiment.json")
        state_dir = self.state_dir(root)
        state = experiment.load_state(state_dir)
        accepted = state["accepted"]["revision"]
        (root / "impl.txt").write_text("50")
        attempt = state["next_attempt"]
        snapshot = experiment.candidate_snapshot(root, state_dir, value["id"], accepted, attempt, "early crash")
        run_id = "run_early"
        run_dir = state_dir / "runs" / run_id
        run_dir.mkdir(parents=True)
        state["pending"] = {"run": run_id, "attempt": attempt, "hypothesis": "early crash",
                            "accepted_before": accepted, "candidate": None,
                            "contract_digest": state["contract_digest"], "started_at": experiment.now(),
                            "stage": "snapshot"}
        state["next_attempt"] = attempt + 1
        experiment.save_state(state_dir, state)
        experiment.reconcile(root, value, state, state_dir)
        recovered = json.loads((run_dir / "result.json").read_text())
        self.assertEqual(recovered["result"], "interrupted")
        self.assertEqual(recovered["candidate"]["commit"], snapshot["commit"])
        recorded = [item for item in state["attempts"] if item["attempt"] == attempt]
        self.assertEqual(recorded[0]["candidate_commit"], snapshot["commit"])
        self.assertEqual(recorded[0]["candidate_ref"], snapshot["ref"])
        self.assertIsNone(state["pending"])

    def test_recovered_stale_candidate_patch_is_its_own_change(self):
        root = self.repository()
        self.init(root)
        original = self.git(root, "rev-parse", "HEAD")
        worker = self.checkout(root, original)
        (root / "impl.txt").write_text("50")
        accepted = self.accept(root, "halve the work")
        value = experiment.load_definition(root / "experiment.json")
        state_dir = self.state_dir(root)
        state = experiment.load_state(state_dir)
        attempt = state["next_attempt"]
        (worker / "size.txt").write_text("1")
        with self.assertRaises(experiment.ExperimentError):
            experiment.candidate_snapshot(worker, state_dir, value["id"], accepted, attempt, "crash after the ref")
        patch = state_dir / "candidates" / f"{attempt:04d}.patch"
        patch.unlink()
        state["pending"] = {"run": "run_stale", "attempt": attempt, "hypothesis": "crash after the ref",
                            "accepted_before": accepted, "candidate": None,
                            "contract_digest": state["contract_digest"], "started_at": experiment.now(),
                            "stage": "snapshot"}
        state["next_attempt"] = attempt + 1
        (state_dir / "runs" / "run_stale").mkdir(parents=True)
        experiment.save_state(state_dir, state)
        experiment.reconcile(worker, value, state, state_dir)
        commit = self.git(root, "rev-parse", f"refs/experiments/fixture/{attempt}")
        expected = subprocess.run(["git", "-C", str(root), "diff", "--binary", original, commit],
                                  check=True, capture_output=True).stdout
        self.assertEqual(patch.read_bytes(), expected)
        self.assertNotIn(b"impl.txt", expected)
        self.assertEqual(self.git(root, "rev-parse", "refs/experiments/fixture/accepted"), accepted)

    def test_second_worktree_joins_without_rewinding_and_refuses_a_stale_tree(self):
        root = self.repository()
        self.init(root)
        accepted_before = self.git(root, "rev-parse", "HEAD")
        (root / "impl.txt").write_text("50")
        result, report = self.run_experiment(root, "halve the work")
        self.assertEqual(result.returncode, 0, result.stderr)
        accepted = report["accepted_after"]
        self.assertNotEqual(accepted, accepted_before)
        second = Path(tempfile.mkdtemp(dir=SCRATCH, prefix="experiment-second-")).resolve()
        shutil.rmtree(second)
        self.addCleanup(lambda: shutil.rmtree(second, ignore_errors=True))
        self.git(root, "worktree", "add", "--detach", str(second), accepted_before)
        self.addCleanup(lambda: subprocess.run(["git", "-C", str(root), "worktree", "remove", "--force", str(second)],
                                               capture_output=True))
        joined = self.command(second, "init", "experiment.json")
        self.assertEqual(joined.returncode, 0, joined.stderr)
        self.assertEqual(self.git(root, "rev-parse", "refs/experiments/fixture/accepted"), accepted)
        status = self.command(second, "status", "--json")
        self.assertEqual(status.returncode, 0, status.stderr)
        self.assertEqual(json.loads(status.stdout)["accepted"]["revision"], accepted)
        stale = self.command(second, "run", "--hypothesis", "stale checkout", "--json")
        self.assertEqual(stale.returncode, 1, stale.stderr)
        stale_report = json.loads(stale.stdout)
        self.assertEqual(stale_report["result"], "invalid")
        self.assertIn("does not contain the accepted revision", stale_report["error"])
        self.assertEqual(self.git(root, "rev-parse", "refs/experiments/fixture/accepted"), accepted)

    def test_stale_edited_worktree_is_rejected_and_retains_its_candidate(self):
        root = self.repository()
        self.init(root)
        accepted_before = self.git(root, "rev-parse", "HEAD")
        (root / "impl.txt").write_text("50")
        result, report = self.run_experiment(root, "improve x")
        self.assertEqual(result.returncode, 0, result.stderr)
        accepted = report["accepted_after"]
        self.assertNotEqual(accepted, accepted_before)
        second = Path(tempfile.mkdtemp(dir=SCRATCH, prefix="experiment-second-")).resolve()
        shutil.rmtree(second)
        self.addCleanup(lambda: shutil.rmtree(second, ignore_errors=True))
        self.git(root, "worktree", "add", "--detach", str(second), accepted_before)
        self.addCleanup(lambda: subprocess.run(["git", "-C", str(root), "worktree", "remove", "--force", str(second)],
                                               capture_output=True))
        (second / "size.txt").write_text("1")
        stale = self.command(second, "run", "--hypothesis", "improve y", "--json")
        self.assertEqual(stale.returncode, 1, stale.stderr)
        stale_report = json.loads(stale.stdout)
        self.assertEqual(stale_report["result"], "invalid")
        self.assertIn("impl.txt", stale_report["error"])
        self.assertIn("does not contain the accepted revision", stale_report["error"])
        self.assertEqual(self.git(root, "rev-parse", "refs/experiments/fixture/accepted"), accepted)
        self.assertEqual(self.git(root, "cat-file", "-p", accepted + ":impl.txt"), "50")
        candidate = stale_report["candidate"]
        self.assertEqual(self.git(root, "cat-file", "-p", candidate["ref"] + ":size.txt"), "1")
        self.assertTrue(Path(candidate["patch"]).is_file())
        self.move_to_accepted(root)
        (root / "impl.txt").write_text("40")
        continued, continued_report = self.run_experiment(root, "improve x further")
        self.assertEqual(continued.returncode, 0, continued.stderr)
        self.assertEqual(continued_report["result"], "better")
        self.assertEqual(self.git(root, "rev-parse", "refs/experiments/fixture/accepted"),
                         continued_report["accepted_after"])

    def test_cleanup_refuses_a_symlinked_root(self):
        root = self.repository()
        self.init(root)
        state_dir = self.state_dir(root)
        state = experiment.load_state(state_dir)
        outside = Path(tempfile.mkdtemp(dir=SCRATCH, prefix="experiment-outside-")).resolve()
        self.addCleanup(lambda: shutil.rmtree(outside, ignore_errors=True))
        valuable = outside / "valuable"
        valuable.mkdir()
        sentinel = valuable / "sentinel"
        sentinel.write_text("keep")
        runtime = state_dir / "wt"
        if runtime.exists():
            shutil.rmtree(runtime)
        os.symlink(outside, runtime)
        with self.assertRaises(experiment.ExperimentError):
            experiment.cleanup_worktrees(root, state, state_dir)
        self.assertTrue(sentinel.is_file())
        runtime.unlink()

    def test_cleanup_removes_only_recorded_worktrees(self):
        root = self.repository()
        self.init(root)
        state_dir = self.state_dir(root)
        state = experiment.load_state(state_dir)
        runtime = experiment.ensure_runtime_dir(state_dir)
        valuable = runtime / "valuable"
        valuable.mkdir()
        sentinel = valuable / "sentinel"
        sentinel.write_text("keep")
        experiment.cleanup_worktrees(root, state, state_dir)
        self.assertTrue(sentinel.is_file())

    def test_timeout_terminates_the_whole_process_group(self):
        root = self.repository()
        pidfile = root / "child.pid"
        (root / "eval.py").write_text(
            "import os, subprocess, sys, time\n"
            "child = subprocess.Popen([sys.executable, '-c', 'import time; time.sleep(60)'])\n"
            "open(os.environ['CHILD_PID_FILE'], 'w').write(str(child.pid))\n"
            "time.sleep(60)\n"
        )
        self.git(root, "add", ".")
        self.git(root, "commit", "-qm", "timeout fixture")
        value = definition()
        value["samples"] = 1
        value["evaluate"]["timeout_seconds"] = 1
        value["evaluate"]["env"] = {"CHILD_PID_FILE": str(pidfile)}
        self.init(root, value)
        (root / "impl.txt").write_text("50")
        result, report = self.run_experiment(root, "timeout with a child")
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertEqual(report["result"], "interrupted")
        self.assertIn("timed out", report["error"])
        pid = int(pidfile.read_text())
        deadline = time.monotonic() + 10
        try:
            while time.monotonic() < deadline:
                try:
                    os.kill(pid, 0)
                except ProcessLookupError:
                    break
                time.sleep(0.05)
            else:
                self.fail("the evaluation child survived the timeout")
        finally:
            try:
                os.kill(pid, signal.SIGKILL)
            except ProcessLookupError:
                pass

    def test_retained_patch_preserves_trailing_blank_line(self):
        root = self.repository()
        (root / "impl.txt").write_text("100\n\n")
        self.git(root, "add", "impl.txt")
        self.git(root, "commit", "-qm", "blank trailing line")
        self.init(root)
        accepted = self.git(root, "rev-parse", "HEAD")
        (root / "impl.txt").write_text("50\n\n")
        result, report = self.run_experiment(root, "patch a trailing blank line")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(report["result"], "better")
        checkout = Path(tempfile.mkdtemp(dir=SCRATCH, prefix="experiment-apply-")).resolve()
        shutil.rmtree(checkout)
        self.addCleanup(lambda: shutil.rmtree(checkout, ignore_errors=True))
        self.git(root, "worktree", "add", "--detach", str(checkout), accepted)
        self.addCleanup(lambda: subprocess.run(["git", "-C", str(root), "worktree", "remove", "--force", str(checkout)],
                                               capture_output=True))
        applied = subprocess.run(["git", "apply", "--check", report["candidate"]["patch"]], cwd=checkout,
                                 capture_output=True, text=True)
        self.assertEqual(applied.returncode, 0, applied.stderr)

    def test_equivalence_requires_the_interval_inside_the_bounds(self):
        value = experiment.normalize_definition(definition())
        value["metric"]["kind"] = "wall_time"
        value["equivalence"] = {"absolute": 1}
        with patch.object(experiment, "difference_interval", return_value=(-199.0, 199.0)):
            result, detail, violations, error = experiment.decide(
                value, samples(100), samples(100), "run_equivalence")
        self.assertEqual(result, "inconclusive")
        self.assertEqual(violations, [])
        self.assertIsNone(error)
        self.assertEqual(detail["equivalent_within"], 1.0)

    def test_runner_metric_converts_the_declared_unit(self):
        value = experiment.normalize_definition(definition())
        value["metric"] = {"name": "elapsed", "unit": "s", "direction": "min", "kind": "wall_time", "source": "runner"}
        value["constraints"] = []
        measured = experiment.measurement({"metrics": {}, "cases": ["a", "b"]}, value, 1500.0)
        self.assertEqual(measured["metrics"]["elapsed"], 1.5)
        self.assertEqual(measured["metric_source"], "runner")
        value["metric"]["unit"] = "ms"
        self.assertEqual(experiment.measurement({"metrics": {}, "cases": ["a", "b"]}, value, 1500.0)["metrics"]["elapsed"], 1500.0)

    def test_definition_defaults_are_normalized_once(self):
        value = definition()
        del value["metric"]["kind"]
        del value["samples"]
        del value["evaluate"]["cwd"]
        del value["evaluate"]["timeout_seconds"]
        path = root = Path(tempfile.mkdtemp(dir=SCRATCH, prefix="experiment-definition-")).resolve()
        self.addCleanup(lambda: shutil.rmtree(root, ignore_errors=True))
        (path / "experiment.json").write_text(json.dumps(value))
        loaded = experiment.load_definition(path / "experiment.json")
        self.assertEqual(loaded["metric"]["kind"], "exact")
        self.assertEqual(loaded["samples"], 5)
        self.assertEqual(loaded["evaluate"]["cwd"], ".")
        self.assertEqual(loaded["evaluate"]["timeout_seconds"], 600)
        result, _, _, _ = experiment.decide(loaded, samples(100), samples(100), "run_defaults")
        self.assertEqual(result, "equivalent")

    def test_context_command_includes_the_persisted_definition_and_runs(self):
        root = self.repository()
        self.init(root)
        (root / "impl.txt").write_text("150")
        result, _ = self.run_experiment(root, "first attempt")
        self.assertEqual(result.returncode, 0, result.stderr)
        context = self.command(root, "context")
        self.assertEqual(context.returncode, 0, context.stderr)
        line = next(line for line in context.stdout.splitlines() if "experiment run --definition" in line)
        command = line.split("`")[1]
        self.assertIn("experiment.json", command)
        bindir = Path(tempfile.mkdtemp(dir=SCRATCH, prefix="experiment-bin-")).resolve()
        self.addCleanup(lambda: shutil.rmtree(bindir, ignore_errors=True))
        shim = bindir / "experiment"
        shim.write_text("#!/bin/sh\nexec " + shlex.quote(sys.executable) + " " + shlex.quote(str(SCRIPT)) + " \"$@\"\n")
        shim.chmod(0o755)
        (root / "impl.txt").write_text("50")
        environment = {**os.environ, "PATH": str(bindir) + ":" + os.environ["PATH"],
                       "USR_EXPERIMENT_MEASURE_LOCK": str(SCRATCH / (root.name + ".measure.lock"))}
        resumed = subprocess.run(command.replace('"..."', '"resume from context"'), shell=True, cwd=root,
                                 env=environment, capture_output=True, text=True)
        self.assertEqual(resumed.returncode, 0, resumed.stderr)
        self.assertEqual(json.loads(resumed.stdout)["result"], "better")

    def test_new_template_waits_for_a_committed_evaluator(self):
        root = self.repository()
        path = root / "experiment.json"
        created = self.command(root, "init", "experiment.json")
        self.assertEqual(created.returncode, 0, created.stderr)
        self.assertTrue(path.is_file())
        self.assertIsNone(self.git_optional(root, "rev-parse", "--verify", "refs/experiments/experiment/accepted"))
        self.assertFalse(experiment.experiment_state_dir(root, {"id": "experiment"}).exists())
        (root / "experiment_eval.py").write_text(
            "import json\nprint(json.dumps({'metrics': {}, 'cases': []}))\n")
        self.git(root, "add", "experiment.json", "experiment_eval.py")
        self.git(root, "commit", "-qm", "experiment evaluator")
        initialized = self.command(root, "init", "experiment.json")
        self.assertEqual(initialized.returncode, 0, initialized.stderr)
        self.assertEqual(self.git(root, "rev-parse", "refs/experiments/experiment/accepted"),
                         self.git(root, "rev-parse", "HEAD"))

    def git_optional(self, cwd, *args):
        result = subprocess.run(["git", "-C", str(cwd), *args], capture_output=True, text=True)
        return result.stdout.strip() if result.returncode == 0 else None

    def test_interrupted_attempt_is_reconciled_before_the_next_run(self):
        root = self.repository()
        (root / "eval.py").write_text(
            "import json, sys\n"
            "from pathlib import Path\n"
            "if Path('fail.txt').exists():\n"
            "    sys.exit(7)\n"
            "print(json.dumps({'metrics': {'work': int(Path('impl.txt').read_text()) * 10, "
            "'size': int(Path('size.txt').read_text())}, 'cases': ['a', 'b']}))\n")
        self.git(root, "add", "eval.py")
        self.git(root, "commit", "-qm", "failure toggle fixture")
        self.init(root)
        (root / "fail.txt").write_text("fail")
        (root / "impl.txt").write_text("50")
        result, report = self.run_experiment(root, "first attempt fails")
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertEqual(report["result"], "interrupted")
        self.assertEqual(len(self.status(root)["attempts"]), 1)
        (root / "fail.txt").unlink()
        result, report = self.run_experiment(root, "second attempt succeeds")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(report["result"], "better")
        status = self.status(root)
        self.assertEqual([attempt["result"] for attempt in status["attempts"]], ["interrupted", "better"])
        self.assertIsNone(status["pending"])


class ImgCodecTests(unittest.TestCase):
    def test_definition_and_corpus_are_valid(self):
        value = json.loads((REPO / "experiments/img-codec.json").read_text())
        experiment.validate_definition(value)
        value = experiment.normalize_definition(value)
        self.assertEqual(value["metric"]["source"], "reported")
        self.assertEqual(value["cases"]["expected"], ["astronaut", "coffee", "grass", "gravel"])
        self.assertEqual(value["contract"]["paths"], [
            "experiments/img-codec.json",
            "experiments/img-codec/config.json",
            "experiments/img-codec/corpus",
            "experiments/img-codec/evaluate.py",
            "experiments/img-codec/host.py",
        ])
        manifest = json.loads((REPO / "experiments/img-codec/corpus/manifest.json").read_text())
        for entry in manifest["sources"]:
            path = REPO / "experiments/img-codec/corpus" / entry["file"]
            self.assertEqual(hashlib.sha256(path.read_bytes()).hexdigest(), entry["sha256"])

    def fake_img(self, skip=None, no_score=None):
        bindir = Path(tempfile.mkdtemp(dir=SCRATCH, prefix="img-codec-bin-")).resolve()
        self.addCleanup(lambda: shutil.rmtree(bindir, ignore_errors=True))
        script = bindir / "img"
        body = """#!/usr/bin/env python3
import json, sys
from pathlib import Path
args = sys.argv[1:]
if args == ["--version"]:
    print("img 0.14.0")
    raise SystemExit(0)
if args and args[0] == "compare":
    name = Path(args[1]).stem
    score = None if name == NO_SCORE else 95.0
    print(json.dumps({"results": [{"score": score, "format": "webp"}]}))
    raise SystemExit(0)
if args and args[0] == "convert":
    out = Path(args[args.index("--out-dir") + 1])
    out.mkdir(parents=True, exist_ok=True)
    for value in args[1:]:
        if not value.endswith(".png"):
            continue
        source = Path(value)
        if source.stem == SKIP:
            raise SystemExit(1)
        (out / (source.stem + ".converted.webp")).write_bytes(b"fake")
    raise SystemExit(0)
raise SystemExit(2)
"""
        script.write_text(body.replace("NO_SCORE", repr(no_score)).replace("SKIP", repr(skip)))
        script.chmod(0o755)
        return bindir

    def evaluate(self, skip=None, no_score=None):
        bindir = self.fake_img(skip, no_score)
        environment = {**os.environ, "PATH": str(bindir) + ":" + os.environ["PATH"], "TMPDIR": str(SCRATCH)}
        result = subprocess.run([sys.executable, "-I", str(REPO / "experiments/img-codec/evaluate.py")],
                                cwd=REPO, capture_output=True, text=True, env=environment)
        self.assertEqual(result.returncode, 0, result.stderr)
        return json.loads(result.stdout)

    def test_evaluator_reports_every_image(self):
        report = self.evaluate()
        self.assertEqual(report["cases"], ["astronaut", "coffee", "grass", "gravel"])
        self.assertEqual(sorted(report["outputs"]["images"]), report["cases"])
        self.assertEqual(report["outputs"]["missing"], [])
        self.assertEqual(report["outputs"]["failures"], [])
        self.assertEqual(report["metrics"]["total_bytes"], 16)
        self.assertEqual(report["metrics"]["min_score"], 95.0)

    def test_evaluator_reports_a_skipped_image(self):
        report = self.evaluate(skip="grass")
        self.assertNotIn("grass", report["cases"])
        self.assertIn("grass", report["outputs"]["missing"])
        self.assertNotEqual(report["outputs"]["pipeline_returncode"], 0)

    def test_evaluator_omits_score_when_compare_fails(self):
        report = self.evaluate(no_score="grass")
        self.assertEqual(report["cases"], ["astronaut", "coffee", "gravel"])
        self.assertEqual(report["outputs"]["failures"][0]["name"], "grass")
        self.assertNotIn("min_score", report["metrics"])


if __name__ == "__main__":
    unittest.main()
