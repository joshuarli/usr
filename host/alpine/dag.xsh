##! Task graph rules shared with buildlib.dag: validation, dependency order, scheduling priority and batch selection.

## One unit of provisioning; its probe, apply and verify are selected by kind and items.
export type Task = {name: Str, needs: List[Str], kind: Str, resources: List[Str], reconcile: Bool, items: List[Str]}

## What a task did in a run: current, applied, blocked or failed.
export type Outcome = {name: Str, state: Str, detail: Str}

## The tasks chosen for the next round and the tasks that cannot run because a prerequisite failed.
export type Pick = {blocked: List[Outcome], batch: List[Str]}

## A graph that cannot be scheduled.
export error GraphError = Invalid

## A task with no resources and no reconcile that probes, applies and verifies through its kind.
export pure task(name: Str, needs: List[Str], kind: Str, items: List[Str]) -> Task {
  Task(name: name, needs: needs, kind: kind, resources: [], reconcile: false, items: items)
}

## The same task holding exclusive resources while it runs.
export pure holding(t: Task, resources: List[Str]) -> Task {
  Task(name: t.name, needs: t.needs, kind: t.kind, resources: resources, reconcile: t.reconcile, items: t.items)
}

## The same task, applied even when its probe is current.
export pure reconciling(t: Task) -> Task {
  Task(name: t.name, needs: t.needs, kind: t.kind, resources: t.resources, reconcile: true, items: t.items)
}

## The same task with other prerequisites.
export pure needing(t: Task, needs: List[Str]) -> Task {
  Task(name: t.name, needs: needs, kind: t.kind, resources: t.resources, reconcile: t.reconcile, items: t.items)
}

pure static_order(tasks: List[Task]) -> List[Str] {
  var nodes: List[Str] = []
  var waiting: Map[Int] = {}
  var followers: Map[List[Str]] = {}
  for t in tasks {
    if t.name not in waiting {
      nodes += [t.name]
      waiting[t.name] = 0
    }
    waiting[t.name] = (waiting.get(t.name) ?? 0) + t.needs.len()
    for need in t.needs {
      if need not in waiting {
        nodes += [need]
        waiting[need] = 0
      }
      followers[need] = (followers.get(need) ?? []) + [t.name]
    }
  }
  var ready = [name for name in nodes if (waiting.get(name) ?? 0) == 0]
  var emitted: List[Str] = []
  while !ready.is_empty() {
    let wave = ready
    ready = []
    emitted += wave
    for node in wave {
      for follower in followers.get(node) ?? [] {
        waiting[follower] = (waiting.get(follower) ?? 0) - 1
        if (waiting.get(follower) ?? 0) == 0 { ready += [follower] }
      }
    }
  }
  emitted
}

## Reject duplicate names, missing prerequisites and cycles.
export pure validate(tasks: List[Task]) -> Result[Unit, GraphError] {
  var seen: List[Str] = []
  for t in tasks {
    if t.name in seen { return Err(GraphError.Invalid("duplicate task name")) }
    seen += [t.name]
  }
  let missing = [need for t in tasks for need in t.needs if need not in seen] |> unique-by . |> sort()
  if !missing.is_empty() { return Err(GraphError.Invalid("missing task prerequisites: " + missing.join(", "))) }
  let ordered = static_order(tasks)
  if ordered.len() != tasks.len() {
    let stuck = [t.name for t in tasks if t.name not in ordered]
    return Err(GraphError.Invalid("task dependency cycle: " + stuck.join(", ")))
  }
  Ok()
}

## The tasks in dependency order, ties in the order graphlib's static_order gives.
export pure order(tasks: List[Task]) -> List[Task] {
  [t for name in static_order(tasks) for t in tasks if t.name == name]
}

## How many dependency levels sit below each task: a task nothing needs has priority 0.
export pure priorities(tasks: List[Task]) -> Map[Int] {
  let ordered = order(tasks)
  var heights: Map[Int] = {}
  for i in range(ordered.len()) {
    let t = ordered[ordered.len() - 1 - i]
    var tallest = -1
    for other in tasks {
      if t.name in other.needs and (heights.get(other.name) ?? 0) > tallest { tallest = heights.get(other.name) ?? 0 }
    }
    heights[t.name] = 1 + tallest
  }
  heights
}

## The tasks whose prerequisites have all finished and that have not finished, tallest first and then by name.
export pure ready(tasks: List[Task], states: Map[Str]) -> List[Str] {
  let height = priorities(tasks)
  let waiting = [t for t in tasks if t.name not in states and [need for need in t.needs if need not in states].is_empty()]
  let ranked = [{key: f"{1000 - (height.get(t.name) ?? 0):04}{t.name}", name: t.name} for t in waiting] |> sort-by .key
  [entry.name for entry in ranked]
}

## Block ready tasks with a failed prerequisite and choose up to jobs of the rest whose resources do not overlap.
export pure pick(tasks: List[Task], ready_names: List[Str], states: Map[Str], jobs: Int) -> Pick {
  var blocked: List[Outcome] = []
  var batch: List[Str] = []
  var busy: List[Str] = []
  for name in ready_names {
    let t = [candidate for candidate in tasks if candidate.name == name][0]
    let bad = [need for need in t.needs if (states.get(need) ?? "") in ["blocked", "failed"]]
    if !bad.is_empty() {
      blocked += [Outcome(name: name, state: "blocked", detail: "failed prerequisites: " + bad.join(", "))]
    } else if batch.len() < jobs and [resource for resource in t.resources if resource in busy].is_empty() {
      batch += [name]
      busy += t.resources
    }
  }
  Pick(blocked: blocked, batch: batch)
}
