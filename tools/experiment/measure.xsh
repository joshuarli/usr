##! Evaluation reports, usage records, and one run's alternating accepted and candidate measurements.

use contract
use decision
use definition
use owned
use state
use stdlib.git
use value

const USAGE_FIELDS = ["wall_ms", "tokens", "cost", "provenance", "native"]
const TOKEN_FIELDS = ["input_tokens", "output_tokens", "reasoning_tokens", "cache_read_tokens", "cache_write_tokens", "total_tokens"]
const PROVENANCE = ["reported", "estimated", "mixed", "unknown"]

## The samples of both sides of one run.
export type Samples = {accepted: List[decision.Sample], candidate: List[decision.Sample]}

## A run that stopped: kind is invalid or interrupted, with the output captured so far.
export type Fault = {kind: Str, message: Str, stdout: Str, stderr: Str, leaked: Bool, pgid: Int}

## One evaluation: its sample, or the fault that ended it.
export type Attempted = {sample: decision.Sample?, fault: Fault?}

## A run's verdict, the samples it gathered, and the state after its worktrees were dealt with.
export type Executed = {decision: decision.Decision, samples: Samples, state: state.State}

proc invalid(message: Str) -> Error {
  value.failure(message)
}

## The last stdout line that is a JSON object with a metrics object.
export proc parse_report(stdout: Str) -> Result[Any, Error] {
  let lines = stdout.lines()
  for index in range(0, lines.len()) {
    let stripped = lines[lines.len() - 1 - index].trim()
    if !stripped.starts_with("{") { continue }
    match json.decode(stripped) {
      Ok(found) => { if value.fields(value.member(found, "metrics")) != null { return Ok(found) } }
      Err(_) => {}
    }
  }
  Err(invalid("evaluation output has no JSON object with metrics"))
}

proc non_negative(found: Any) -> Bool {
  let number = value.number(found)
  number != null and (number ?? -1.0) >= 0.0
}

## A reported usage record in its normalized form, or the reason it is invalid.
export proc normalized_usage(source: Any) -> Result[Any, Error] {
  if source == null { return Ok(null) }
  let members = value.fields(source)
  var known = members != null
  for {key: name, value: item} in members ?? {} {
    if !(name in USAGE_FIELDS) { known = false }
  }
  if !known { return Err(invalid("usage must be a normalized usage object or null")) }
  let wall = value.member(source, "wall_ms")
  if wall != null and !non_negative(wall) { return Err(invalid("usage.wall_ms must be a non-negative number or null")) }
  var tokens: Any = null
  let reported = value.member(source, "tokens")
  if reported != null {
    let counts = value.fields(reported)
    var valid = counts != null
    for {key: name, value: item} in counts ?? {} {
      if !(name in TOKEN_FIELDS) { valid = false }
    }
    if !valid { return Err(invalid("usage.tokens must be a token object or null")) }
    var normalized: Map[Any] = {}
    for {key: name, value: item} in counts ?? {} {
      if item != null and !non_negative(item) { return Err(invalid(f"usage.tokens.{name} must be a non-negative number or null")) }
    }
    for name in TOKEN_FIELDS { normalized = normalized.set(name, value.member(reported, name)) }
    tokens = normalized
  }
  let cost = value.member(source, "cost")
  if cost != null {
    let parts = value.fields(cost)
    var exact = parts != null
    for {key: name, value: item} in parts ?? {} {
      if name != "usd" and name != "kind" { exact = false }
    }
    if !exact or !value.has(cost, "usd") or !value.has(cost, "kind") {
      return Err(invalid("usage.cost must contain usd and kind"))
    }
    let kind = value.text_member(cost, "kind")
    if !non_negative(value.member(cost, "usd")) or (kind != "reported" and kind != "estimated") {
      return Err(invalid("usage.cost is invalid"))
    }
  }
  let provenance = value.text_member(source, "provenance")
  if provenance == null or !((provenance ?? "") in PROVENANCE) { return Err(invalid("usage.provenance is invalid")) }
  var found: Map[Any] = {}
  found = found.set("wall_ms", wall).set("tokens", tokens).set("cost", cost).set("provenance", provenance).set("native", value.member(source, "native"))
  Ok(found)
}

## The sample a report describes; a runner metric takes its value from the measured wall time.
export proc measurement(report: Any, spec: definition.Definition, wall_ms: Float) -> Result[decision.Sample, Error] {
  let values = value.fields(value.member(report, "metrics"))
  if values == null { return Err(invalid("metrics must be an object")) }
  var clean: Map[Float] = {}
  for {key: name, value: item} in values ?? {} {
    let number = value.number(item)
    if number == null { return Err(invalid(f"metric {name} is not a finite number")) }
    clean = clean.set(name, number ?? 0.0)
  }
  let primary = spec.metric.name
  var origin = "reported"
  if spec.metric.source == "runner" {
    clean = clean.set(primary, wall_ms * (definition.time_unit(spec.metric.unit) ?? 1.0))
    origin = "runner"
  } else if !(primary in clean) {
    return Err(invalid("evaluation output is missing the required primary metric " + primary))
  }
  let cases = value.member(report, "cases")
  if let expected = spec.expected {
    if !value.strings(cases) or !(cases is List[Any]) { return Err(invalid("evaluation must report cases")) }
    let reported = [value.string(item) ?? "" for item in value.elements(cases)] |> sort() |> collect()
    let wanted = expected |> sort() |> collect()
    if reported != wanted { return Err(invalid("evaluation cases differ from the fixed contract")) }
  }
  Ok(decision.Sample(metrics: clean, cases: cases, outputs: value.member(report, "outputs"), wall_ms: wall_ms, metric_source: origin,
                     usage: normalized_usage(value.member(report, "usage"))?, stdout: "", stderr: ""))
}

proc fault_of(ran: owned.Ran, problem: owned.Problem, start: Str) -> Fault {
  Fault(kind: "interrupted", message: if problem.kind == "start" { start } else { problem.message }, stdout: ran.stdout, stderr: ran.stderr,
        leaked: problem.leaked, pgid: problem.pgid)
}

proc scratch_for(state_dir: Path) -> Path {
  fp"{state_dir}/tmp/io-{value.token(16)}"
}

## Run the evaluation once in a worktree.
export proc execute_once(worktree: Path, spec: definition.Definition, state_dir: Path) -> Result[Attempted, Error] {
  let cwd = fp"{worktree}/{spec.cwd}"
  let started = time.monotonic()?
  let ran = owned.run_owned(spec.command, cwd, spec.env, spec.timeout_seconds, "evaluation", scratch_for(state_dir))?
  let wall_ms = (time.monotonic()? - started).float() / 1000000.0
  if let problem = ran.problem {
    return Ok(Attempted(sample: null, fault: fault_of(ran, problem, f"evaluation could not start in {cwd.display()}: {problem.message}")))
  }
  if ran.exit != 0 {
    return Ok(Attempted(sample: null, fault: Fault(kind: "interrupted", message: f"evaluation exited {ran.exit}", stdout: ran.stdout,
                                                    stderr: ran.stderr, leaked: false, pgid: 0)))
  }
  let sample = match parse_report(ran.stdout) {
    Ok(report) => match measurement(report, spec, wall_ms) {
      Ok(found) => found
      Err(error) => { return Ok(Attempted(sample: null, fault: Fault(kind: "invalid", message: error.message, stdout: "", stderr: "", leaked: false, pgid: 0))) }
    }
    Err(error) => { return Ok(Attempted(sample: null, fault: Fault(kind: "invalid", message: error.message, stdout: "", stderr: "", leaked: false, pgid: 0))) }
  }
  Ok(Attempted(sample: {...sample, stdout: ran.stdout, stderr: ran.stderr}, fault: null))
}

## Run the preparation command of one side, keeping its output as evidence; the fault that stopped it, if any.
export proc prepare(worktree: Path, spec: definition.Definition, state_dir: Path, run_dir: Path, side: Str) -> Result[Fault?, Error] {
  let command = match spec.prepare {
    null => { return Ok(null) }
    else => spec.prepare ?? []
  }
  let cwd = fp"{worktree}/{spec.cwd}"
  let ran = owned.run_owned(command, cwd, spec.env, spec.timeout_seconds, side + " preparation", scratch_for(state_dir))?
  if let problem = ran.problem {
    if problem.kind != "start" {
      value.write_private(fp"{run_dir}/{side}-prepare.stdout", bytes.from_text(ran.stdout))?
      value.write_private(fp"{run_dir}/{side}-prepare.stderr", bytes.from_text(ran.stderr))?
    }
    return Ok(fault_of(ran, problem, f"{side} preparation could not start: {problem.message}"))
  }
  value.write_private(fp"{run_dir}/{side}-prepare.stdout", bytes.from_text(ran.stdout))?
  value.write_private(fp"{run_dir}/{side}-prepare.stderr", bytes.from_text(ran.stderr))?
  if ran.exit != 0 {
    return Ok(Fault(kind: "interrupted", message: f"{side} preparation exited {ran.exit}", stdout: ran.stdout, stderr: ran.stderr, leaked: false, pgid: 0))
  }
  Ok(null)
}

proc stopped(kind: Str, message: Str, samples: Samples, current: state.State, leaked: List[Int]) -> Executed {
  Executed(decision: decision.Decision(result: kind, detail: null, violations: [], error: message), samples: samples, state: current)
}

proc shown(fault: Fault) -> Str {
  if fault.leaked { fault.message + "; the owned process group could not be confirmed stopped" } else { fault.message }
}

type Sides = {executed: Executed, leaked: List[Int]}

type Side = {name: Str, tree: Path, revision: Str}

proc measure_sides(spec: definition.Definition, root: Path, state_dir: Path, first: state.State, accepted: Str, candidate_commit: Str,
                   frozen: contract.Contract, run_dir: Path, count: Int, runtime: Path) -> Result[Sides, Error] {
  let nothing = Samples(accepted: [], candidate: [])
  let accepted_tree = fp"{runtime}/{run_dir.basename()}-accepted"
  let candidate_tree = fp"{runtime}/{run_dir.basename()}-candidate"
  var current = first
  let both = [Side(name: "accepted", tree: accepted_tree, revision: accepted), Side(name: "candidate", tree: candidate_tree, revision: candidate_commit)]
  for side in both {
    current = state.register_worktree(current, state_dir, side.tree)?
    let _ = git.text(root, ["worktree", "add", "--detach", side.tree.display(), side.revision])?
  }
  match contract.materialize(accepted_tree, spec, frozen) {
    Ok(_) => {}
    Err(error) => { return Ok(Sides(executed: stopped("invalid", "cannot materialize the frozen contract: " + error.message, nothing, current, []), leaked: [])) }
  }
  match contract.materialize(candidate_tree, spec, frozen) {
    Ok(_) => {}
    Err(error) => { return Ok(Sides(executed: stopped("invalid", "cannot materialize the frozen contract: " + error.message, nothing, current, []), leaked: [])) }
  }
  var leaked: List[Int] = []
  for side in both {
    if let fault = prepare(side.tree, spec, state_dir, run_dir, side.name)? {
      if fault.leaked and fault.pgid > 0 { leaked = leaked + [fault.pgid] }
      return Ok(Sides(executed: stopped("interrupted", shown(fault), nothing, current, leaked), leaked: leaked))
    }
  }
  var accepted_samples: List[decision.Sample] = []
  var candidate_samples: List[decision.Sample] = []
  for index in range(0, count) {
    let ordered = if index % 2 == 1 { [both[1], both[0]] } else { both }
    for entry in ordered {
      let side = entry.name
      let attempt = execute_once(entry.tree, spec, state_dir)?
      if let fault = attempt.fault {
        let so_far = Samples(accepted: accepted_samples, candidate: candidate_samples)
        if fault.kind == "invalid" { return Ok(Sides(executed: stopped("invalid", fault.message, so_far, current, []), leaked: [])) }
        if fault.leaked and fault.pgid > 0 { leaked = leaked + [fault.pgid] }
        value.write_private(fp"{run_dir}/{side}-{index}.stdout", bytes.from_text(fault.stdout))?
        value.write_private(fp"{run_dir}/{side}-{index}.stderr", bytes.from_text(fault.stderr))?
        return Ok(Sides(executed: stopped("interrupted", shown(fault), so_far, current, leaked), leaked: leaked))
      }
      if let sample = attempt.sample {
        value.write_private(fp"{run_dir}/{side}-{index}.stdout", bytes.from_text(sample.stdout))?
        value.write_private(fp"{run_dir}/{side}-{index}.stderr", bytes.from_text(sample.stderr))?
        if side == "accepted" { accepted_samples = accepted_samples + [sample] } else { candidate_samples = candidate_samples + [sample] }
      }
    }
  }
  let collected = Samples(accepted: accepted_samples, candidate: candidate_samples)
  match decision.decide(spec, accepted_samples, candidate_samples, run_dir.basename()) {
    Ok(verdict) => Ok(Sides(executed: Executed(decision: verdict, samples: collected, state: current), leaked: [])),
    Err(error) => Ok(Sides(executed: stopped("invalid", error.message, collected, current, []), leaked: []))
  }
}

## Measure the candidate commit against the accepted revision in two worktrees, then remove them (or note leaked process groups).
export proc execute(spec: definition.Definition, root: Path, state_dir: Path, current: state.State, accepted: Str, candidate_commit: Str,
                    frozen: contract.Contract, run_dir: Path, count: Int) -> Result[Executed, Error] {
  let nothing = Samples(accepted: [], candidate: [])
  let candidate_contract = match contract.at_revision(root, candidate_commit, spec) {
    Ok(found) => found
    Err(error) => { return Ok(stopped("invalid", "candidate changes frozen evaluation inputs: " + error.message, nothing, current, [])) }
  }
  let changed = contract.changed(frozen.manifest, candidate_contract.manifest)
  if !changed.is_empty() {
    return Ok(stopped("invalid", "candidate changes frozen evaluation inputs: " + changed.join(separator: ", "), nothing, current, []))
  }
  let runtime = state.ensure_runtime_dir(state_dir)?
  let measured = measure_sides(spec, root, state_dir, current, accepted, candidate_commit, frozen, run_dir, count, runtime)
  let reloaded = state.load_state(state_dir)?
  var after = reloaded
  match measured {
    Ok(sides) => {
      if sides.leaked.is_empty() {
        after = state.cleanup_worktrees(root, reloaded, state_dir)?
      } else {
        after = state.save_state(state_dir, {...reloaded, leaked_pgids: sides.leaked |> sort() |> collect()})?
      }
      Ok(Executed(decision: sides.executed.decision, samples: sides.executed.samples, state: after))
    }
    Err(error) => {
      let _ = state.cleanup_worktrees(root, reloaded, state_dir)
      Err(error)
    }
  }
}
