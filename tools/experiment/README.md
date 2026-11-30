# Experiment runner

`experiment` turns a candidate change into reproducible evidence and a
decision. It owns the mechanics; the project owns the workload, correctness
oracle and definition of improvement. It makes no model calls and runs from a
plain shell.

```
experiment init [experiment.json]
experiment run --hypothesis "avoid parsing the same input twice" [--json]
experiment status [--json]
experiment context
experiment report [--json]
```

`init` accepts an existing definition or writes a template. It initializes an
experiment-owned accepted reference at `HEAD`, creates the state directory and
adds that directory to the repository's local `.git/info/exclude`. The state
directory is durable, never `.work/`.

## Definition

The definition is a committed project file:

```json
{
  "schema": 1,
  "id": "todo-cli",
  "objective": "Reduce todo CLI wall time on the frozen fixture",
  "metric": {"name": "wall_ms", "unit": "ms", "direction": "min", "kind": "wall_time"},
  "improvement": {"relative": 0.05},
  "equivalence": {"relative": 0.01},
  "samples": 5,
  "evaluate": {
    "command": ["python3", "tools/todo/bench.py", "--json"],
    "cwd": ".",
    "timeout_seconds": 600
  },
  "constraints": [{"name": "output_bytes", "max": 1048576}],
  "cases": {"expected": ["add", "list", "done"]}
}
```

`metric.kind` is `wall_time` (at least three samples and a bootstrap interval)
or `exact` (for reproducible counts, sizes and hashes). `direction` is `min` or
`max`. At least one of `improvement.relative` and `improvement.absolute` must be
positive. `equivalence` is optional and distinguishes a declared equivalent
result from an inconclusive one. `samples` is the per-side budget.

The definition is trusted project code: its commands run with the caller's
permissions in temporary worktrees. Review a definition from another checkout
before running it, and keep secrets out of `evaluate.env`.

The evaluation command prints one JSON object on one line:

```json
{"metrics": {"wall_ms": 12.4, "output_bytes": 8100}, "cases": ["add", "list", "done"], "outputs": {}}
```

The primary metric may be omitted; the runner then uses its own wall time and
records `metric_source: "runner-wall"`. Every other reported metric must be a
finite number. A declared case set must match exactly. A missing metric, missing
case, non-finite number or non-zero exit is a failed evaluation, not a fast one.

A report may also include `usage`, using the bridge's normalized usage record:

```json
{"wall_ms": 12.5, "tokens": {"input_tokens": 3, "output_tokens": 4, "reasoning_tokens": null,
 "cache_read_tokens": null, "cache_write_tokens": null, "total_tokens": null},
 "cost": {"usd": 0.01, "kind": "reported"}, "provenance": "reported", "native": {}}
```

Missing token categories, cost and wall time stay `null`; `provenance` is
`reported`, `estimated`, `mixed` or `unknown`, and `native` preserves the
backend value. Attempt records keep the usage of every accepted and candidate
sample. A malformed usage object makes the attempt `invalid`; it never becomes
a zero cost.

## What a run does

1. Snapshots the working tree, including untracked files, as one commit under
   `refs/experiments/<id>/<attempt>` with a binary patch beside it. The working
   tree and `HEAD` are not modified.
2. Materializes the accepted revision and the candidate in separate temporary
   worktrees under the state directory.
3. Runs `prepare` once per side, then alternates accepted and candidate samples.
4. Validates every sample and checks the declared constraints on every sample.
5. Compares medians against the fixed threshold. For wall time it also requires
   a 90% bootstrap interval of the improvement that excludes zero.
6. Records the evidence, then advances the experiment-owned accepted ref with an
   expected-old-revision check only for `better`.

The result is one of:

| Result | Meaning |
| --- | --- |
| `better` | Meets constraints and the declared improvement; accepted ref advances |
| `worse` | Demonstrates a regression or violates a constraint |
| `equivalent` | Within the declared equivalence bound |
| `inconclusive` | Valid measurements, insufficient evidence to decide |
| `invalid` | Broken output, missing cases, or a changed evaluation contract |
| `interrupted` | The evaluation did not finish |

Only `better` advances the experiment ref. Normal review, integration and
landing remain separate steps.

## State and recovery

```
<state_dir>/<id>/state.json          accepted ref, attempts, pending operation
<state_dir>/<id>/runs/<run>/         result.json, sample stdout/stderr
<state_dir>/<id>/candidates/         retained binary patches
<state_dir>/<id>/wt/                 temporary measurement worktrees
```

A run writes its pending operation before spending time and its result before
advancing the accepted ref. If a process dies in that window, the next `run`
reconciles the pending operation exactly once: it finishes a recorded `better`
decision or records an `interrupted` attempt. Rejected candidates remain
reachable through their refs and patches, so a discarded implementation can be
reproduced or reconsidered after another bottleneck moves.

One measurement lock (`$USR_EXPERIMENT_MEASURE_LOCK`, default under
`$XDG_STATE_HOME/usr-experiment/`) prevents two experiments from timing
themselves against each other. It does not replace a quiet host; check
`perf-gate-ready` where the project's gates require it.

Changing the workload, evaluator, corpus, metric, constraints or acceptance
policy changes the contract digest. Attempts record the contract they ran under;
existing evidence is never presented as comparable across a contract change.

## Working with the skills

`make-it-fast` owns hypotheses and engineering judgment. Use `experiment run`
for each bounded candidate instead of hand-assembling a benchmark, a correctness
check and a note. `benchmark-checklist` still governs interpretation and
review. `hillclimb-preflight` should check that the definition freezes the
oracle, the corpus and the acceptance rule before a campaign starts.

`experiment context` is the continuation brief: objective, accepted revision,
recent attempts, rejected candidates, pending work and the next command. It is
the same in every harness.
