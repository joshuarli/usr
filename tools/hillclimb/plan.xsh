##! Units, exclusive path ownership and deterministic selection over a validated report.

## Each unit owns its paths and its applicable case IDs for the whole epoch.
export type UnitSpec = {paths: List[Str], cases: List[Str], needs: List[Str], interfaces: List[Str], stop: List[Str]}
## Names are module IDs and dependency keys.
export type Plan = {version: Int, units: Map[UnitSpec]}
## A claim remains occupied across coordinator restarts until landed or explicitly recovered.
export type Lease = {base: Str, nonce: Str}
## A unit selected from the frozen report.
export type Brief = {unit: Str, base: Str, scope: UnitSpec, remaining: List[Str], fanout: Int, incorrect: Int}

pure overlaps(a: Str, b: Str) -> Bool {
  a == b or a.starts_with(b + "/") or b.starts_with(a + "/")
}

## Check the entire plan, including dormant units, before allowing a claim.
export proc validate(plan: Plan, ids: List[Str]) {
  fail "unknown plan version" unless plan.version == 1
  var paths = []
  var owners: Map[Str] = {}
  var resolved = []
  for {key, value} in plan.units {
    fail f"invalid unit {key}" unless rx"^[a-z][a-z0-9_-]*$".matches(key)
    fail f"incomplete unit {key}" if value.cases.is_empty() or value.paths.is_empty() or value.stop.is_empty()
    for item in value.paths {
      for part in item.split("/") {
        fail f"unsafe path {item}" unless rx"^[a-zA-Z0-9_][a-zA-Z0-9_.-]*$".matches(part)
      }
      for prior in paths {
        fail f"overlapping paths {item} and {prior}" if overlaps(prior, item)
      }
      paths += [item]
    }
    for id in value.cases {
      fail f"ambiguous case {id}" if id in owners
      owners[id] = key
    }
  }
  fail "plan does not cover the applicable cases" unless owners.len() == ids.len() and (ids |> all { |item| item in owners })
  for _ in range(plan.units.len()) {
    for {key, value} in plan.units {
      if key not in resolved and (value.needs |> all { |item| item in resolved }) { resolved += [key] }
    }
    break when resolved.len() == plan.units.len()
  }
  fail "missing or cyclic unit dependency" unless resolved.len() == plan.units.len()
}

## Return ready units in priority order with a lexical tie break.
export proc ready(plan: Plan, base: Str, remaining: List[Str], incorrect: List[Str], claims: Map[Lease]) -> List[Brief] {
  let complete = [entry.key for entry in plan.units if entry.value.cases |> all { |item| item not in remaining }]
  let choices = collect {
    for {key, value} in plan.units {
      continue if key in complete or key in claims
      continue unless value.needs |> all { |item| item in complete }
      var fanout = 0
      for other in plan.units {
        if other.key not in complete and key in other.value.needs { fanout += 1 }
      }
      let missing = [id for id in value.cases if id in remaining]
      let wrong = [id for id in missing if id in incorrect]
      yield Brief(unit: key, base:, scope: value, remaining: missing, fanout:, incorrect: wrong.len())
    }
  }
  choices |> sort-by .unit |> sort-by(desc: true) .remaining.len() |> sort-by(desc: true) .fanout |> sort-by(desc: true) .incorrect
}
