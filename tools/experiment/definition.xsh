##! The experiment definition: validation, normalization, the typed view and the new-definition template.

use value

## The definition schema this tool reads and writes.
export const SCHEMA = 1

const ID = rx"^[a-z0-9][a-z0-9._-]{0,63}$"
const UNITS = "ns, us, µs, ms, s"

## What an experiment measures and which side of it is better.
export type MetricSpec = {name: Str, unit: Str, direction: Str, kind: Str, source: Str}

## One bound a metric must stay inside: bound is min, max or equals.
export type Constraint = {name: Str, bound: Str, limit: Float}

## A validated, normalized definition. raw is its normalized JSON, the form digests and state record.
export type Definition = {raw: Any, id: Str, objective: Str, metric: MetricSpec, samples: Int, improvement_relative: Float,
                          improvement_absolute: Float, equivalence_relative: Float, equivalence_absolute: Float,
                          command: List[Str], cwd: Str, timeout_seconds: Float, prepare: List[Str]?, env: Map[Str],
                          constraints: List[Constraint], expected: List[Str]?, paths: List[Str]}

## Milliseconds in one of the runner metric's declared units, or null for an unknown unit.
export pure time_unit(unit: Str) -> Float? {
  match unit {
    "ns" => 1000000.0
    "us" => 1000.0
    "µs" => 1000.0
    "ms" => 1.0
    "s" => 0.001
    else => null
  }
}

## The non-empty, non-dot components of a slash-separated path.
export pure parts_of(text: Str) -> List[Str] {
  [part for part in text.split("/") if part != "" and part != "."]
}

## Whether a repository-relative path stays inside the repository, outside .git and .work.
export pure contract_path(text: Str) -> Bool {
  let parts = parts_of(text)
  text != "" and !text.starts_with("/") and !parts.is_empty() and !(".." in parts) and !(".git" in parts) and parts[0] != ".work"
}

## Whether the path's components begin with the other's, as pathlib's is_relative_to.
export pure is_inside(inner: Str, base: Str) -> Bool {
  let left = parts_of(inner)
  let right = parts_of(base)
  if right.len() > left.len() { return false }
  for index in range(0, right.len()) {
    if left[index] != right[index] { return false }
  }
  true
}

proc pick(source: Any, key: Str, fallback: Any) -> Any {
  if value.has(source, key) { value.member(source, key) } else { fallback }
}

proc non_negative(source: Any, key: Str, message: Str) -> Result[Unit, Error] {
  let found = value.number(pick(source, key, 0))
  value.ensure(found != null and (found ?? -1.0) >= 0.0, message)
}

## Check a decoded definition against the contract; the first violation is the error.
export proc validate(source: Any) -> Result[Unit, Error] {
  value.ensure(value.fields(source) != null, "experiment definition must be an object")?
  value.ensure(value.integer(value.member(source, "schema")) == SCHEMA, f"experiment schema must be {SCHEMA}")?
  let id = value.string(value.member(source, "id"))
  value.ensure(id != null and ID.matches(id ?? ""), "invalid experiment id")?
  value.ensure((value.string(value.member(source, "objective")) ?? "").trim() != "", "objective is required")?
  value.ensure(!value.has(source, "state_dir"), "state_dir is no longer used; state lives in the Git common directory")?
  let metric = value.member(source, "metric")
  value.ensure(value.fields(metric) != null, "metric is required")?
  value.ensure((value.string(value.member(metric, "name")) ?? "").trim() != "", "metric.name is required")?
  let direction = value.string(value.member(metric, "direction"))
  value.ensure(direction == "min" or direction == "max", "metric.direction must be min or max")?
  value.ensure((value.string(value.member(metric, "unit")) ?? "").trim() != "", "metric.unit is required")?
  let kind = value.string(pick(metric, "kind", "exact"))
  value.ensure(kind == "wall_time" or kind == "exact", "metric.kind must be wall_time or exact")?
  let origin = value.string(value.member(metric, "source"))
  value.ensure(origin == "reported" or origin == "runner", "metric.source must be reported or runner")?
  if origin == "runner" {
    value.ensure(kind == "wall_time", "a runner metric must have kind wall_time")?
    value.ensure(time_unit(value.string(value.member(metric, "unit")) ?? "") != null, f"a runner metric unit must be one of {UNITS}")?
  }
  let samples = value.integer(pick(source, "samples", 5))
  value.ensure(samples != null and (samples ?? 0) >= 1 and (samples ?? 0) <= 100, "samples must be 1..100")?
  if kind == "wall_time" {
    value.ensure((samples ?? 0) >= 3, "wall_time experiments need at least 3 samples")?
  }
  let improvement = pick(source, "improvement", {})
  value.ensure(value.fields(improvement) != null, "improvement must be an object")?
  non_negative(improvement, "relative", "improvement.relative must be non-negative")?
  non_negative(improvement, "absolute", "improvement.absolute must be non-negative")?
  let relative = value.number(pick(improvement, "relative", 0)) ?? 0.0
  let absolute = value.number(pick(improvement, "absolute", 0)) ?? 0.0
  value.ensure(relative > 0.0 or absolute > 0.0, "improvement.relative or improvement.absolute must be positive")?
  let equivalence = pick(source, "equivalence", {})
  value.ensure(value.fields(equivalence) != null, "equivalence must be an object")?
  non_negative(equivalence, "relative", "equivalence.relative must be non-negative")?
  non_negative(equivalence, "absolute", "equivalence.absolute must be non-negative")?
  let evaluate = value.member(source, "evaluate")
  value.ensure(value.fields(evaluate) != null, "evaluate is required")?
  let command = value.member(evaluate, "command")
  value.ensure(value.words(command) and !value.elements(command).is_empty(), "evaluate.command must be a non-empty string array")?
  let cwd = value.string(pick(evaluate, "cwd", "."))
  value.ensure(cwd != null and (cwd ?? "") != "" and !(cwd ?? "").starts_with("/") and !(".." in parts_of(cwd ?? "")),
               "evaluate.cwd must be a relative path inside the worktree")?
  let timeout = value.number(pick(evaluate, "timeout_seconds", 600))
  value.ensure(timeout != null and (timeout ?? 0.0) >= 1.0 and (timeout ?? 0.0) <= 86400.0, "evaluate.timeout_seconds must be 1..86400")?
  let prepare = pick(evaluate, "prepare", null)
  value.ensure(prepare == null or (value.words(prepare) and !value.elements(prepare).is_empty()),
               "evaluate.prepare must be null or a non-empty string array")?
  let environment = pick(evaluate, "env", {})
  var environment_valid = value.fields(environment) != null
  if let members = value.fields(environment) {
    for {key: name, value: item} in members {
      if value.string(item) == null { environment_valid = false }
    }
  }
  value.ensure(environment_valid, "evaluate.env must be an object of strings")?
  let constraints = pick(source, "constraints", [])
  value.ensure(constraints is List[Any], "constraints must be an array")?
  var names: List[Str] = []
  for constraint in value.elements(constraints) {
    let name = value.string(value.member(constraint, "name"))
    value.ensure(value.fields(constraint) != null and (name ?? "").trim() != "", "each constraint needs a name")?
    value.ensure(!((name ?? "") in names), f"duplicate constraint: {name ?? ""}")?
    names = names + [name ?? ""]
    let bounds = [key for key in ["min", "max", "equals"] if value.has(constraint, key)]
    value.ensure(bounds.len() == 1, f"constraint {name ?? ""} needs exactly one of min, max, equals")?
    value.ensure(value.number(value.member(constraint, bounds[0])) != null, f"constraint {name ?? ""} must be numeric")?
  }
  let cases = pick(source, "cases", {})
  value.ensure(value.fields(cases) != null, "cases must be an object")?
  let expected = value.member(cases, "expected")
  value.ensure(expected == null or value.strings(expected), "cases.expected must be a string array")?
  let contract = value.member(source, "contract")
  value.ensure(value.fields(contract) != null, "contract is required")?
  let paths = value.member(contract, "paths")
  var paths_valid = value.strings(paths) and !value.elements(paths).is_empty()
  if paths_valid {
    for item in value.elements(paths) {
      if !contract_path(value.string(item) ?? "") { paths_valid = false }
    }
  }
  value.ensure(paths_valid, "contract.paths must be a non-empty array of relative paths inside the repository, outside .git and .work")?
  let listed = [value.string(item) ?? "" for item in value.elements(paths)]
  value.ensure(set.from(listed).len() == listed.len(), "contract.paths must not repeat a path")?
  let ordered = listed |> sort() |> collect()
  for index in range(0, ordered.len()) {
    for other in ordered[index + 1..ordered.len()] {
      if is_inside(other, ordered[index]) {
        return Err(value.failure(f"contract.paths must not nest: {ordered[index]} contains {other}"))
      }
    }
  }
  Ok()
}

proc defaulted(source: Any, key: Str, fallback: Any) -> Map[Any] {
  let members = value.fields(source) ?? {}
  if key in members { members } else { members.set(key, fallback) }
}

## The definition with every default filled in, as the digest and the recorded state see it.
export proc normalize(source: Any) -> Result[Any, Error] {
  var root = defaulted(source, "samples", 5)
  var metric = defaulted(root.get("metric") ?? null, "kind", "exact")
  root = root.set("metric", metric)
  var improvement = defaulted(defaulted(root, "improvement", {}).get("improvement") ?? null, "relative", 0)
  improvement = defaulted(improvement, "absolute", 0)
  root = defaulted(root, "improvement", {}).set("improvement", improvement)
  var equivalence = defaulted(defaulted(root, "equivalence", {}).get("equivalence") ?? null, "relative", 0)
  equivalence = defaulted(equivalence, "absolute", 0)
  root = defaulted(root, "equivalence", {}).set("equivalence", equivalence)
  var evaluate = defaulted(root.get("evaluate") ?? null, "cwd", ".")
  evaluate = defaulted(evaluate, "timeout_seconds", 600)
  evaluate = defaulted(evaluate, "env", {})
  evaluate = defaulted(evaluate, "prepare", null)
  root = root.set("evaluate", evaluate)
  root = defaulted(root, "constraints", [])
  root = defaulted(root, "cases", {})
  let contract = value.fields(root.get("contract") ?? null) ?? {}
  let paths = [value.string(item) ?? "" for item in value.elements(contract.get("paths") ?? null)] |> sort() |> collect()
  root = root.set("contract", contract.set("paths", paths))
  Ok(root)
}

proc number_at(source: Any, key: Str) -> Float {
  value.number(value.member(source, key)) ?? 0.0
}

proc text_list(source: Any) -> List[Str] {
  [value.string(item) ?? "" for item in value.elements(source)]
}

## The typed view of a validated, normalized definition.
export proc typed(raw: Any) -> Definition {
  let metric = value.member(raw, "metric")
  let improvement = value.member(raw, "improvement")
  let equivalence = value.member(raw, "equivalence")
  let evaluate = value.member(raw, "evaluate")
  var constraints: List[Constraint] = []
  for item in value.elements(value.member(raw, "constraints")) {
    for bound in ["min", "max", "equals"] {
      if value.has(item, bound) {
        constraints = constraints + [Constraint(name: value.text_member(item, "name") ?? "", bound: bound, limit: number_at(item, bound))]
      }
    }
  }
  var variables: Map[Str] = {}
  for {key: name, value: item} in value.fields(value.member(evaluate, "env")) ?? {} {
    variables = variables.set(name, value.string(item) ?? "")
  }
  let cases = value.member(raw, "cases")
  let expected = if value.member(cases, "expected") == null { null } else { text_list(value.member(cases, "expected")) }
  let prepare = if value.member(evaluate, "prepare") == null { null } else { text_list(value.member(evaluate, "prepare")) }
  Definition(raw: raw, id: value.text_member(raw, "id") ?? "", objective: value.text_member(raw, "objective") ?? "",
             metric: MetricSpec(name: value.text_member(metric, "name") ?? "", unit: value.text_member(metric, "unit") ?? "",
                                direction: value.text_member(metric, "direction") ?? "", kind: value.text_member(metric, "kind") ?? "",
                                source: value.text_member(metric, "source") ?? ""),
             samples: value.integer(value.member(raw, "samples")) ?? 5, improvement_relative: number_at(improvement, "relative"),
             improvement_absolute: number_at(improvement, "absolute"), equivalence_relative: number_at(equivalence, "relative"),
             equivalence_absolute: number_at(equivalence, "absolute"), command: text_list(value.member(evaluate, "command")),
             cwd: value.text_member(evaluate, "cwd") ?? ".", timeout_seconds: number_at(evaluate, "timeout_seconds"),
             prepare: prepare, env: variables, constraints: constraints, expected: expected, paths: text_list(value.member(value.member(raw, "contract"), "paths")))
}

## Decode, validate and normalize a definition from its JSON value.
export proc from_json(source: Any) -> Result[Definition, Error] {
  validate(source)?
  Ok(typed(normalize(source)?))
}

## Read, validate and normalize a definition file.
export proc load(file: Path) -> Result[Definition, Error] {
  let decoded = match file.read_text() {
    Ok(text) => match json.decode(text) {
      Ok(found) => found
      Err(error) => { return Err(value.failure(f"cannot read experiment definition {file.display()}: {error.message}")) }
    }
    Err(error) => { return Err(value.failure(f"cannot read experiment definition {file.display()}: {error.message}")) }
  }
  from_json(decoded)
}

## A new definition for the file's stem; its evaluator is yet to be written and committed.
export proc blank(file: Path) -> Any {
  let stem = file.basename().split(".")[0]
  let found: Any = {schema: SCHEMA, id: stem.lower().replace("_", with: "-"), objective: "Describe the outcome this experiment must improve",
                    metric: {name: "wall_ms", unit: "ms", direction: "min", kind: "wall_time", source: "runner"},
                    improvement: {relative: 0.05}, equivalence: {relative: 0.01}, samples: 5,
                    evaluate: {command: ["sh", "experiment_eval.sh"], cwd: ".", timeout_seconds: 600},
                    constraints: [], cases: {expected: []}, contract: {paths: ["experiment_eval.sh"]}}
  found
}
