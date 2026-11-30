# Experiments

Each JSON file is an owned evaluation contract for
[`experiment`](../tools/experiment/README.md). The project owns the workload,
oracle and acceptance rule; the runner owns snapshots, alternating measurement,
evidence and the accepted reference.

`usr-todo-list.json` wraps the existing `todo-list` benchmark workload. Its
`contract.paths` freezes the evaluator (`tools/bench/bench.py`), the fixture
source (`TODO.md`) and the definition itself; the todo implementation remains the
candidate. The objective is the absolute 512 MiB peak-memory budget enforced by
the constraint.

`img-codec.json` is the noisy external-codec consumer. It pins `img` 0.14.0, a
frozen four-photo corpus, WebP `--score 95 --effort fast`, per-image fidelity
and size gates, and a bounded worker count. See
[`img-codec/README.md`](img-codec/README.md).

```sh
experiment init experiments/usr-todo-list.json
experiment run --definition experiments/usr-todo-list.json --hypothesis "avoid a second parse"
experiment context --definition experiments/usr-todo-list.json

experiment init experiments/img-codec.json
experiment run --definition experiments/img-codec.json --hypothesis "batch the corpus with bounded workers"
experiment context --definition experiments/img-codec.json
```

State, evidence and retained patches live under the repository's shared Git
common directory (`<git-common-dir>/usr-experiment/<id>/`), not in a checkout, so
every worktree joins the same experiment. A new definition is not pinned until
its evaluator is committed. A deliberate evaluator or corpus change uses:

```sh
experiment baseline --definition experiments/usr-todo-list.json --revision HEAD
```

The candidate patch and ref survive a rejected result.
