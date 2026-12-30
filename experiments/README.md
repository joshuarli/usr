# Experiments

Each JSON file is an owned evaluation contract for
[`experiment`](../tools/experiment/README.md). The project owns the workload,
oracle and acceptance rule; the runner owns snapshots, alternating measurement,
evidence and the accepted reference.

`usr-todo-list.json` wraps the existing `todo-list` benchmark workload. Its
`contract.paths` freezes the evaluator (`tools/bench/bench.sh` and the XSH modules it runs), the fixture
source (`tools/bench/fixtures/backlog.txt`) and the definition itself; the todo implementation remains the
candidate. The objective is the absolute 512 MiB peak-memory budget enforced by
the constraint.

```sh
experiment init experiments/usr-todo-list.json
experiment run --definition experiments/usr-todo-list.json --hypothesis "avoid a second parse"
experiment context --definition experiments/usr-todo-list.json
```

State, evidence and retained patches live under the repository's shared Git
common directory (`<git-common-dir>/usr-experiment/<id>/`), not in a checkout, so
every worktree joins the same experiment. A new definition is not pinned until
its evaluator is committed. A deliberate evaluator or corpus change uses:

```sh
experiment baseline --definition experiments/usr-todo-list.json --revision HEAD
```

The candidate patch and ref survive a rejected result.
