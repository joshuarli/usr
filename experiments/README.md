# Experiments

Each JSON file is an owned evaluation contract for
[`experiment`](../tools/experiment/README.md). The project owns the workload,
oracle and acceptance rule; the runner owns snapshots, alternating measurement,
evidence and the accepted reference.

`usr-todo-list.json` is the first consumer. It wraps the existing `todo-list`
benchmark workload in single-sample mode:

```sh
experiment init experiments/usr-todo-list.json
experiment run --definition experiments/usr-todo-list.json --hypothesis "avoid a second parse"
experiment context --definition experiments/usr-todo-list.json
```

Candidate state lives under `.experiment/`, which is added to the local Git
exclude by `init` and never under `.work/`. The candidate patch and ref survive a
rejected result.
