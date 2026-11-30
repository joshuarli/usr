import fcntl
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


def definition() -> dict[str, Any]:
    return {
        "schema": 1,
        "id": "fixture",
        "objective": "Reduce fixture work without growing output",
        "metric": {"name": "work", "unit": "points", "direction": "min", "kind": "exact"},
        "improvement": {"relative": 0.1},
        "equivalence": {"relative": 0.02},
        "samples": 2,
        "evaluate": {"command": ["python3", "eval.py"], "cwd": ".", "timeout_seconds": 30},
        "constraints": [{"name": "size", "max": 100}],
        "cases": {"expected": ["a", "b"]},
    }


class ExperimentTests(unittest.TestCase):
    def test_shipped_definition_is_a_valid_contract(self):
        value = json.loads((REPO / "experiments/usr-todo-list.json").read_text())
        experiment.validate_definition(value)
        self.assertEqual(value["metric"]["kind"], "wall_time")
        self.assertEqual(value["cases"]["expected"], ["todo-list"])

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
                              env={**os.environ, "USR_EXPERIMENT_MEASURE_LOCK": str(root / ".measure.lock"),
                                   **(env or {})})

    def init(self, root, value=None):
        path = root / "experiment.json"
        path.write_text(json.dumps(value or definition(), indent=2) + "\n")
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
        self.assertEqual(sorted((root / ".experiment/fixture/wt").iterdir()), [])
        self.assertIn("/.experiment/", (root / ".git/info/exclude").read_text())

    def test_locked_missing_worktree_from_an_interrupted_add_is_recovered(self):
        root = self.repository()
        self.init(root)
        stale = root / ".experiment/fixture/wt/candidate"
        self.git(root, "worktree", "add", "--detach", str(stale), "HEAD")
        self.git(root, "worktree", "lock", str(stale))
        shutil.rmtree(stale)
        (root / "impl.txt").write_text("50")
        result, report = self.run_experiment(root, "recover a locked worktree")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(report["result"], "better")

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

    def test_missing_metrics_are_invalid_and_not_accepted(self):
        root = self.repository()
        definition_value = definition()
        definition_value["evaluate"]["command"] = ["python3", "-c", "print('{\"other\": 1}')"]
        self.init(root, definition_value)
        accepted = self.git(root, "rev-parse", "HEAD")
        (root / "impl.txt").write_text("50")
        result, report = self.run_experiment(root, "broken evaluator")
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertEqual(report["result"], "invalid")
        self.assertEqual(self.git(root, "rev-parse", "refs/experiments/fixture/accepted"), accepted)

    def test_contract_change_is_recorded(self):
        root = self.repository()
        self.init(root)
        (root / "impl.txt").write_text("80")
        changed = definition()
        changed["improvement"] = {"relative": 0.9}
        (root / "experiment.json").write_text(json.dumps(changed, indent=2) + "\n")
        result, report = self.run_experiment(root, "modest improvement")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(report["result"], "inconclusive")
        status = self.status(root)
        self.assertEqual(len(status["contract_changes"]), 1)

    def test_measurement_lock_refuses_a_second_timer(self):
        root = self.repository()
        self.init(root)
        (root / "impl.txt").write_text("50")
        lock_path = root / ".measure.lock"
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
        slow = definition()
        slow["samples"] = 1
        slow["evaluate"]["command"] = ["python3", "-c", "import time; time.sleep(30)"]
        slow["evaluate"]["timeout_seconds"] = 60
        self.init(root, slow)
        (root / "impl.txt").write_text("50")
        environment = {**os.environ, "USR_EXPERIMENT_MEASURE_LOCK": str(root / ".measure.lock")}
        process = subprocess.Popen([sys.executable, str(SCRIPT), "run", "--hypothesis", "slow attempt"],
                                   cwd=root, env=environment, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        state_path = root / ".experiment/fixture/state.json"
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
        fixed = definition()
        (root / "experiment.json").write_text(json.dumps(fixed, indent=2) + "\n")
        result, report = self.run_experiment(root, "retry after interruption")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(report["result"], "better")
        status = self.status(root)
        self.assertEqual([attempt["result"] for attempt in status["attempts"]], ["interrupted", "better"])
        self.assertIsNone(status["pending"])

    def test_pending_acceptance_is_finished_exactly_once(self):
        root = self.repository()
        self.init(root)
        value = definition()
        state_dir = experiment.experiment_state_dir(root, value)
        state = experiment.load_state(state_dir)
        accepted = state["accepted"]["revision"]
        (root / "impl.txt").write_text("50")
        attempt = state["next_attempt"]
        snapshot = experiment.candidate_snapshot(root, state_dir, value["id"], accepted, attempt, "pending acceptance")
        run_id = "run_pending"
        run_dir = state_dir / "runs" / run_id
        run_dir.mkdir(parents=True)
        metric = {"name": "work", "unit": "points", "direction": "min", "kind": "exact",
                  "accepted_median": 1000.0, "candidate_median": 500.0, "change": -500.0,
                  "relative_change": -0.5, "improvement": 500.0, "threshold": 100.0,
                  "improvement_interval": [500.0, 500.0], "equivalent_within": 20.0}
        result = experiment.result_record(value, state, run_id, attempt, "pending acceptance", accepted, snapshot,
                                          "better", metric, [], None, {}, run_dir)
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

    def test_interrupted_attempt_is_reconciled_before_the_next_run(self):
        root = self.repository()
        self.init(root)
        broken = definition()
        broken["evaluate"]["command"] = ["python3", "-c", "import sys; sys.exit(7)"]
        (root / "experiment.json").write_text(json.dumps(broken, indent=2) + "\n")
        (root / "impl.txt").write_text("50")
        result, report = self.run_experiment(root, "first attempt fails")
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertEqual(report["result"], "interrupted")
        self.assertEqual(len(self.status(root)["attempts"]), 1)
        fixed = definition()
        (root / "experiment.json").write_text(json.dumps(fixed, indent=2) + "\n")
        result, report = self.run_experiment(root, "second attempt succeeds")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(report["result"], "better")
        status = self.status(root)
        self.assertEqual([attempt["result"] for attempt in status["attempts"]], ["interrupted", "better"])
        self.assertIsNone(status["pending"])


if __name__ == "__main__":
    unittest.main()
