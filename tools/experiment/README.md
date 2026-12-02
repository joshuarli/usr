# Experiment runner

`experiment` turns a candidate change into reproducible evidence and a
decision. It owns the mechanics; the project owns the workload, correctness
oracle and definition of improvement. It makes no model calls and runs from a
plain shell.

```
experiment init [experiment.json]
experiment run --hypothesis "avoid parsing the same input twice" [--json]
experiment baseline --definition experiments/workload.json --revision HEAD
experiment status [--json]
experiment context
experiment report [--json]
```

`init` accepts an existing definition or writes a template. A new template is
only written; it is not pinned until the evaluator named by `contract.paths` is
committed. Running `init` again establishes the experiment-owned accepted ref at
`HEAD`, or joins an accepted ref that already exists in the shared repository.

## Definition

The definition is a committed project file:

```json
{
  "schema": 1,
  "id": "todo-cli",
  "objective": "Reduce todo CLI wall time on the frozen fixture within a 512 MiB memory budget",
  "metric": {"name": "wall_ms", "unit": "ms", "direction": "min", "kind": "wall_time", "source": "reported"},
  "improvement": {"relative": 0.05},
  "equivalence": {"relative": 0.01},
  "samples": 5,
  "evaluate": {
    "command": ["python3", "tools/todo/bench.py", "--json"],
    "cwd": ".",
    "timeout_seconds": 600
  },
  "constraints": [{"name": "output_bytes", "max": 1048576}],
  "cases": {"expected": ["add", "list", "done"]},
  "contract": {"paths": ["experiments/workload.json", "tools/todo/bench.py", "fixtures/todo.json"]}
}
```

`metric.kind` is `wall_time` (at least three samples and a bootstrap interval)
or `exact` (for reproducible counts, sizes and hashes). `direction` is `min` or
`max`. At least one of `improvement.relative` and `improvement.absolute` must be
positive. `equivalence` is optional; a wall-time result is equivalent only when
the whole 90% improvement interval fits inside the declared bound. Otherwise it
is `inconclusive`. `samples` is the per-side budget.

`metric.source` is explicit:

- `reported` requires the evaluator to report `metric.name` in every sample. A
  missing primary metric is `invalid`; it never falls back to elapsed time.
- `runner` measures the evaluator process and converts its wall time to
  `metric.unit`, which must be `ns`, `us`, `µs`, `ms` or `s`. The evaluator still
  prints a `metrics` object; the runner replaces the primary metric.

The definition is trusted project code: its commands run with the caller's
permissions in temporary worktrees. Review a definition from another checkout
before running it, and keep secrets out of `evaluate.env`.

The evaluation command prints one JSON object on one line:

```json
{"metrics": {"wall_ms": 12.4, "output_bytes": 8100}, "cases": ["add", "list", "done"], "outputs": {}}
```

Every other reported metric must be a finite number. A declared case set must
match exactly. A missing metric, missing case, non-finite number or non-zero exit
is a failed evaluation, not a fast one.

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

## Frozen evaluation identity

`contract.paths` names the immutable evaluator, fixtures, corpus and correctness
checks. They are read from the accepted revision, hashed with the definition, and
written into both measurement worktrees before `prepare` or any sample runs. Both
sides therefore execute the same evaluation bytes against their own
implementation. Protected paths must not include the implementation under test.

A candidate that changes a protected path is `invalid` and does not advance the
accepted ref. The definition file is also frozen: the working definition must
match the accepted revision, and a candidate that changes it is rejected.
Commit a changed definition and run `experiment baseline` to establish the new
comparison segment; the next candidate is compared under that contract. Hashing
only the definition JSON is not enough, and hashing the whole tree would defeat
the distinction.

External tools, the interpreter, environment variables and anything outside the
repository are not hashed. Put every project-owned evaluation input in
`contract.paths`; a benchmark that reads an undeclared file is not frozen.

## What a run does

1. Snapshots the working tree, including untracked files, on top of the
   checkout's `HEAD` as one commit under `refs/experiments/<id>/<attempt>` with
   a binary patch beside it. The working tree and `HEAD` are not modified. The
   attempt identity and pending operation are saved before the candidate ref or
   patch is published; refs are create-only.
2. Verifies that `HEAD` is the accepted revision or descends from it, that the
   working definition matches the accepted revision, and that the candidate
   does not change a frozen input.
3. Materializes the accepted revision and the candidate in separate temporary
   worktrees, then writes the accepted contract into both.
4. Runs `prepare` once per side, then alternates accepted and candidate samples.
5. Validates every sample and checks the declared constraints on every sample.
   A missing constraint metric is invalid, not a satisfied constraint.
6. Compares medians against the fixed threshold. For wall time it also requires
   a 90% bootstrap interval of the improvement that excludes zero, and it
   requires an equivalence interval to fit inside the equivalence bound.
7. Records the evidence, then advances the experiment-owned accepted ref with an
   expected-old-revision check only for `better`.

The result is one of:

| Result | Meaning |
| --- | --- |
| `better` | Meets constraints and the declared improvement; accepted ref advances |
| `worse` | Demonstrates a regression or violates a constraint |
| `equivalent` | The whole uncertainty interval is inside the declared equivalence bound |
| `inconclusive` | Valid measurements, insufficient evidence to decide |
| `invalid` | Broken output, missing metrics, changed contract, or failed acceptance |
| `interrupted` | The evaluation did not finish |

Only `better` advances the experiment ref. Normal review, integration and
landing remain separate steps.

## Proposal basis

A candidate is the checkout's working tree read on top of its `HEAD`, so `HEAD`
is the revision the proposal was built on. It must be the accepted revision or a
descendant of it; Git ancestry then shows that every accepted change was in the
tree the edit started from. A checkout whose `HEAD` does not contain the accepted
revision is `invalid`, whatever its files contain: a stale proposal can revert
accepted work by editing the same file, restoring a deleted file or resetting a
mode, and no comparison of file contents can tell that from an intended change.
The rejected candidate keeps its ref and patch. Its parent is the stale basis,
so the patch holds only that checkout's own change.

Accepting a candidate advances `refs/experiments/<id>/accepted`, not the
checkout's `HEAD`. Move the checkout onto the accepted revision before the next
edit:

```sh
git add -A && git checkout --detach refs/experiments/<id>/accepted
```

Right after a `better` result the working tree already holds the accepted
content, and the checkout leaves it clean. Git refuses rather than overwrite an
uncommitted edit that conflicts with the accepted revision. `experiment context`
prints the command for the experiment.

To rebuild a stale proposal, carry its change onto the accepted revision: stash
it with `git stash -u`, check out the accepted ref and `git stash pop`, or
`git cherry-pick --no-commit` the retained candidate onto a clean checkout of
the accepted ref. Commits and merges on top of the accepted revision keep it an
ancestor. To measure the stale line on its own instead, re-point the experiment
with `baseline --revision`, which abandons the accepted revision for every
checkout.

The check trusts `HEAD` as Git records it. `git reset` onto the accepted ref
relabels a stale working tree without merging it, which turns old content into
an edit that reverts accepted work; move with `git checkout`, which refuses
instead.

## State and recovery

State and evidence live in the repository's shared Git common directory, so every
worktree sees one experiment:

```
<git-common-dir>/usr-experiment/<id>/state.json          accepted ref, attempts, pending operation
<git-common-dir>/usr-experiment/<id>/runs/<run>/         result.json, sample stdout/stderr
<git-common-dir>/usr-experiment/<id>/candidates/         retained binary patches
<git-common-dir>/usr-experiment/<id>/wt/                 recorded temporary measurement worktrees
```

The operation lock is shared by every checkout. Initialization never rewinds an
accepted ref: it joins the existing state or ref, and creates a ref only when it
is absent. A checkout whose `HEAD` does not contain the accepted revision is
refused rather than allowed to propose a silent revert; see
[Proposal basis](#proposal-basis).

A run writes its pending operation before spending time and its result before
advancing the accepted ref. If a process dies in that window, the next `run`
reconciles the pending operation exactly once: it finishes a recorded `better`
decision, or records an `interrupted` attempt with the candidate recovered from
its create-only ref. Acceptance conflicts use the same finalization path and are
recorded as `invalid`; they are never left as `better` with an error.

Rejected candidates remain reachable through their refs and patches, so a
discarded implementation can be reproduced or reconsidered after another
bottleneck moves. Patches preserve the raw `git diff --binary` bytes, including
trailing blank lines, and are checked with `git apply --check` in the suite.

One measurement lock (`$USR_EXPERIMENT_MEASURE_LOCK`, default under
`$XDG_STATE_HOME/usr-experiment/`) prevents two experiments from timing
themselves against each other. It does not replace a quiet host; check
`perf-gate-ready` where the project's gates require it.

## Process ownership and cleanup

`prepare` and evaluation each run in their own session and process group. A
timeout or interrupt sends `SIGTERM`, waits a bounded grace period, sends
`SIGKILL`, and confirms the group is gone before the worktree is removed or the
measurement lock is released. A command that leaves background children makes
the attempt `interrupted`; if the group cannot be confirmed stopped, the attempt
records the pgid, keeps its worktrees, and the next run refuses to measure until
that process group is gone.

Cleanup removes only worktrees recorded in `state.json`. It refuses a symlinked
worktree root, a recorded path that is itself a symlink, and any path outside the
root. Arbitrary children of the worktree directory are never cleanup targets, so
symlinking temporary storage cannot turn cleanup into a delete of another tree.
A command that daemonizes into a new session escapes process-group ownership;
evaluators must not detach work.

Changing the workload, evaluator, corpus, metric, constraints or acceptance
policy changes the contract digest. Attempts record the contract they ran under;
existing evidence is never presented as comparable across a contract change.

## Working with the skills

`make-it-fast` owns hypotheses and engineering judgment. Use `experiment run`
for each bounded candidate instead of hand-assembling a benchmark, a correctness
check and a note. `benchmark-checklist` still governs interpretation and
review. `hillclimb-preflight` should check that the definition freezes the
oracle, the corpus and the acceptance rule before a campaign starts.

`experiment context` is the continuation brief: objective, definition path,
accepted revision, recent attempts, rejected candidates, pending work and the
next command. The command is generated from the persisted definition path and is
tested verbatim. It is the same in every harness.
