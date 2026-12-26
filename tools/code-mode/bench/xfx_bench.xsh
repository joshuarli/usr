##! Four-arm replay benchmark CLI across Pi conventional, Pi hybrid, XFX conventional and XFX shell-composed on the shared workloads.

use fx_harness
use fx_workloads
use pi_harness
use pi_stats
use pi_workloads
use xfx_harness

error FxBenchError = Failed(message: Str)

type ParsedFxOptions = {binary: Str, piRuntime: Path, reps: Int, only: List[Str]?, raw: Bool}

const ARM_NAMES = ["pi-conventional", "pi-hybrid", "xfx-conventional", "xfx-shell-composed"]
const METRICS = ["requests", "toolResultBytes", "replayedToolBytes", "requestBytes", "declBytes", "underlyingOps", "outerCalls",
  "wallMs", "setupMs", "localOverheadMs"]
const VALUE_OPTIONS = ["--pi-runtime", "--reps", "--only"]

var current_bench: fx_workloads.FxBench? = null
var current_workload_id = ""
var current_arm = ""
var current_index = 0
var current_memory: Map[Any] = {}

proc fail(message: Str) -> Error {
  FxBenchError.Failed(message)
}

proc usage_text() -> Str {
  let lines: List[Str] = [
    "usage: xfx_bench.xsh [-h|--help]",
    "       xfx_bench.xsh XFX_BINARY [--pi-runtime RUNTIME] [--reps N] [--only ID,...] [--raw]",
    "",
    "Runs the four-arm replay benchmark on the same pi_workloads.xsh workloads and oracles:",
    "pi-conventional, pi-hybrid, xfx-conventional and xfx-shell-composed.",
    "Providers are scripted loopback fixtures; the report measures local execution, requests and tool-result bytes only.",
    "It does not measure model quality, token cost or inference speed. --reps (default 8) must be a multiple of 4.",
    "XFX_BINARY is the extracted pinned 0.0.21 launcher. --pi-runtime defaults to USR_PI_RUNTIME_DIR or",
    "~/.local/share/pi-runtime/current. Exit status: 0 measured, 1 rejected trial or run failure, 2 usage or refusal.",
  ]
  lines.join("\n")
}

proc get_any(table: Map[Any], key: Str) -> Any {
  pi_workloads.get_any(table, key)
}

proc as_map(value: Any) -> Map[Any] {
  pi_workloads.as_map(value)
}

proc text_or(value: Any, fallback: Str) -> Str {
  pi_workloads.text_or(value, fallback)
}

proc int_value(value: Any, fallback: Int) -> Int {
  match value.require(Int) {
    Ok(number) => number
    Err(_) => {
      match value.require(Float) {
        Ok(number) => number.floor() ?? fallback
        Err(_) => fallback
      }
    }
  }
}

proc number_float(value: Any) -> Float {
  match value.require(Float) {
    Ok(number) => number
    Err(_) => {
      match value.require(Int) {
        Ok(integer) => integer.float()
        Err(_) => 0.0
      }
    }
  }
}

proc any_text(value: Any) -> Str {
  match value.require(Str) {
    Ok(text) => text
    Err(_) => {
      match value.require(Int) {
        Ok(integer) => f"{integer}"
        Err(_) => {
          match value.require(Float) {
            Ok(number) => f"{number}"
            Err(_) => {
              match value.require(Bool) {
                Ok(flag) => if flag { "true" } else { "false" }
                Err(_) => ""
              }
            }
          }
        }
      }
    }
  }
}

proc parse_options(argv: List[Str]) -> Result[ParsedFxOptions, Error] {
  var raw: Map[Any] = {}
  var flags: Map[Any] = {}
  var positional: List[Str] = []
  var index = 0
  while index < argv.len() {
    let item = argv[index]
    if item in VALUE_OPTIONS {
      if index + 1 >= argv.len() {
        return Err(fail(item + " needs a value"))
      }
      raw[item[2..]] = argv[index + 1]
      index += 2
    } else if item == "--raw" {
      flags[item] = true
      index += 1
    } else if item.starts_with("--") {
      return Err(fail("unknown option " + item))
    } else {
      positional = positional.push(item)
      index += 1
    }
  }
  if positional.len() != 1 {
    return Err(fail("exactly one XFX_BINARY is required"))
  }
  let binary = positional[0]
  let home = env.get("HOME") ?? ""
  let runtime_text = if "pi-runtime" in raw {
    text_or(get_any(raw, "pi-runtime"), "")
  } else {
    match env.get("USR_PI_RUNTIME_DIR") {
      Ok(value) => value
      Err(_) => f"{home}/.local/share/pi-runtime/current"
    }
  }
  let pi_runtime = path.absolute(Path(runtime_text))?
  let reps_text = if "reps" in raw { text_or(get_any(raw, "reps"), "0") } else { "8" }
  let reps = if rx"^[0-9]+$".matches(reps_text) {
    match reps_text.parse_int() {
      Ok(value) => value
      Err(_) => 0
    }
  } else {
    0
  }
  if reps < 1 or reps % ARM_NAMES.len() != 0 {
    return Err(fail("--reps must be a positive multiple of the arm count " + f"{ARM_NAMES.len()}"))
  }
  let missing = pi_harness.runtime_problem(pi_runtime)?
  if missing != null {
    return Err(fail(missing ?? "RUNTIME_DIRECTORY has no Pi SDK"))
  }
  var only_list: List[Str]? = null
  if "only" in raw {
    let requested = text_or(get_any(raw, "only"), "").split(",")
    var unknown: List[Str] = []
    for id in requested {
      let found = pi_workloads.workload_by_id(id)
      if found is Err(_) {
        unknown = unknown.push(id)
      }
    }
    if unknown.len() > 0 {
      return Err(fail("unknown workload " + unknown.join(",")))
    }
    only_list = requested
  }
  Ok(ParsedFxOptions(binary: binary, piRuntime: pi_runtime, reps: reps, only: only_list, raw: "--raw" in flags))
}

proc setup_snapshot(ctx: xfx_harness.SetupContext) -> Result[Unit, Error] {
  pi_harness.write_snapshot(ctx.workspace)
}

proc plan_arm(arm: Str) -> Str {
  if arm == "xfx-conventional" {
    "fx-conventional"
  } else {
    "fx-shell-composed"
  }
}

proc next_fx(ctx: xfx_harness.NextContext) -> Result[fx_harness.Step?, Error] {
  guard let bench = current_bench else { return Err(fail("no XFX plan is active")) }
  let length = fx_workloads.plan_length(current_workload_id, plan_arm(current_arm))?
  if current_index >= length {
    return Err(fail("provider fixture received an unplanned request"))
  }
  let previous = fx_harness.tool_content_results(ctx.body, ctx.lastCallIds)
  let at = current_index
  current_index += 1
  let next = fx_workloads.next_step(bench, current_workload_id, plan_arm(current_arm), at, previous, current_memory)?
  current_memory = next.memory
  Ok(next.step)
}

proc arm_name(label: Str) -> Str {
  if label == "pi-conventional" {
    "conventional"
  } else {
    "hybrid"
  }
}

proc ops_total(ops: Map[Any]) -> Int {
  var total = 0
  for {key: name, value: count} in ops {
    match count.require(Int) {
      Ok(number) => { total += number }
      Err(_) => {}
    }
  }
  total
}

proc run_xfx_trial(fx: xfx_harness.Harness, bench: fx_workloads.FxBench, workload: pi_workloads.Workload, arm: Str,
  signal_roots: List[Path]) -> Result[Map[Any], Error] {
  current_bench = bench
  current_workload_id = workload.id
  current_arm = arm
  current_index = 0
  current_memory = {}
  let length = fx_workloads.plan_length(workload.id, plan_arm(arm))?
  var settings: Map[Any] = {}
  settings["permission"] = bench.permission
  let outcome = xfx_harness.run_session(fx, workload.prompt, next_fx, settings: settings, setup: setup_snapshot,
    timeout_ms: 30000, signal_label: "xfx-bench", extra_roots: signal_roots)?
  var problems: List[Str] = []
  if outcome.timedOut {
    problems = problems.push("session: timed out")
  }
  let exit_ok = if let exit = outcome.exit { exit.code == 0 } else { false }
  if !exit_ok {
    let shown = if let exit = outcome.exit { json.encode(exit)? } else { "null" }
    problems = problems.push("session: xfx exited " + shown)
  }
  for message in outcome.providerErrors {
    problems = problems.push("provider: " + message)
  }
  let remaining = if current_index < length { length - current_index } else { 0 }
  if remaining > 0 {
    problems = problems.push("provider: the agent did not consume every planned response")
  }
  if outcome.result == null {
    problems = problems.push("session: xfx produced no JSON result")
  }
  let operations = fx_harness.tool_call_summary(outcome.result)?
  let result_map = as_map(outcome.result)
  let final_value = get_any(result_map, "final_output")
  let output_value = get_any(result_map, "output")
  let answer_text = if final_value != null { any_text(final_value) } else if output_value != null { any_text(output_value) } else { "" }
  let tree = pi_harness.read_tree(outcome.workspace)?
  let observed = pi_workloads.Observed(tree: tree, answerText: answer_text, ops: operations.ops, errors: operations.errors)
  var reasons = problems
  for reason in pi_workloads.evaluate(workload, observed)? {
    reasons = reasons.push(reason)
  }
  outcome.dir.remove()?
  let measure = pi_harness.measure_requests(outcome.requests)?
  let setup_ms = outcome.setupMs ?? outcome.wallMs
  var trial: Map[Any] = {}
  trial["workload"] = workload.id
  trial["arm"] = arm
  trial["valid"] = reasons.len() == 0
  trial["reasons"] = reasons
  trial["wallMs"] = outcome.wallMs
  trial["setupMs"] = setup_ms
  trial["localOverheadMs"] = outcome.wallMs
  trial["requests"] = measure.requests
  trial["toolResultBytes"] = measure.toolResultBytes
  trial["replayedToolBytes"] = measure.replayedToolBytes
  trial["requestBytes"] = measure.requestBytes
  trial["declBytes"] = measure.declBytes
  trial["offered"] = measure.offered
  trial["tokens"] = null
  trial["underlyingOps"] = ops_total(operations.ops)
  trial["outerCalls"] = 0
  trial["opsByTool"] = operations.ops
  trial["errors"] = operations.errors
  trial["answerText"] = answer_text
  Ok(trial)
}

proc run_pi_trial(pi: pi_harness.Harness, workload: pi_workloads.Workload, label: Str) -> Result[Map[Any], Error] {
  let trial = pi_harness.run_trial(pi, workload, arm_name(label), null)?
  let local_overhead = trial.setupMs + trial.wallMs
  var entry: Map[Any] = {}
  entry["workload"] = trial.workload
  entry["arm"] = label
  entry["valid"] = trial.valid
  entry["reasons"] = trial.reasons
  entry["wallMs"] = pi_workloads.number_any(trial.wallMs)
  entry["setupMs"] = pi_workloads.number_any(trial.setupMs)
  entry["localOverheadMs"] = pi_workloads.number_any(local_overhead)
  entry["requests"] = trial.requests
  entry["toolResultBytes"] = trial.toolResultBytes
  entry["replayedToolBytes"] = trial.replayedToolBytes
  entry["requestBytes"] = trial.requestBytes
  entry["declBytes"] = trial.declBytes
  entry["offered"] = trial.offered
  entry["tokens"] = null
  entry["underlyingOps"] = trial.underlyingOps
  entry["outerCalls"] = trial.outerCalls
  entry["opsByTool"] = trial.opsByTool
  entry["errors"] = trial.errors
  entry["answerText"] = trial.answerText
  Ok(entry)
}

proc run_arm(fx: xfx_harness.Harness, pi: pi_harness.Harness, bench: fx_workloads.FxBench, workload: pi_workloads.Workload,
  label: Str, signal_roots: List[Path]) -> Result[Map[Any], Error] {
  if label.starts_with("pi-") {
    run_pi_trial(pi, workload, label)
  } else {
    run_xfx_trial(fx, bench, workload, label, signal_roots)
  }
}

proc metric_values(trials: List[Map[Any]], workload_id: Str, arm: Str, metric: Str) -> List[Float] {
  var values: List[Float] = []
  for trial in trials {
    if text_or(get_any(trial, "workload"), "") == workload_id and text_or(get_any(trial, "arm"), "") == arm {
      values = values.push(number_float(get_any(trial, metric)))
    }
  }
  values
}

proc ratio_list(trials: List[Map[Any]], workload_id: Str, arm: Str, metric: Str) -> List[Float] {
  var ratios: List[Float] = []
  for trial in trials {
    if text_or(get_any(trial, "workload"), "") == workload_id and text_or(get_any(trial, "arm"), "") == arm {
      let rep = int_value(get_any(trial, "rep"), -1)
      var base_value = 0.0
      var found = false
      for other in trials {
        if text_or(get_any(other, "workload"), "") == workload_id and text_or(get_any(other, "arm"), "") == "pi-conventional"
          and int_value(get_any(other, "rep"), -2) == rep {
          base_value = number_float(get_any(other, metric))
          found = true
          break
        }
      }
      if found and base_value != 0.0 {
        ratios = ratios.push(number_float(get_any(trial, metric)) / base_value)
      } else {
        ratios = ratios.push(0.0)
      }
    }
  }
  ratios
}

proc summarize(trials: List[Map[Any]], workloads: List[pi_workloads.Workload]) -> Result[Map[Any], Error] {
  var cells: Map[Any] = {}
  var medians: Map[Any] = {}
  var paired: Map[Any] = {}
  for workload in workloads {
    var arm_cells: Map[Any] = {}
    var arm_medians: Map[Any] = {}
    for arm in ARM_NAMES {
      let own = [trial for trial in trials
        if text_or(get_any(trial, "workload"), "") == workload.id and text_or(get_any(trial, "arm"), "") == arm]
      var cell: Map[Any] = {}
      cell["n"] = own.len()
      for metric in METRICS {
        cell[metric] = pi_stats.spread(metric_values(trials, workload.id, arm, metric))?
      }
      cell["tokens"] = null
      if own.len() > 0 {
        cell["opsByTool"] = get_any(own[0], "opsByTool")
        cell["offered"] = get_any(own[0], "offered")
      } else {
        let empty_ops: Map[Any] = {}
        let empty_offered: List[Str] = []
        cell["opsByTool"] = empty_ops
        cell["offered"] = empty_offered
      }
      arm_cells[arm] = cell
      let requests_spread = pi_stats.spread(metric_values(trials, workload.id, arm, "requests"))?
      let tool_bytes_spread = pi_stats.spread(metric_values(trials, workload.id, arm, "toolResultBytes"))?
      let wall_spread = pi_stats.spread(metric_values(trials, workload.id, arm, "wallMs"))?
      let setup_spread = pi_stats.spread(metric_values(trials, workload.id, arm, "setupMs"))?
      let overhead_spread = pi_stats.spread(metric_values(trials, workload.id, arm, "localOverheadMs"))?
      var median_entry: Map[Any] = {}
      median_entry["requests"] = requests_spread.median
      median_entry["toolResultBytes"] = tool_bytes_spread.median
      median_entry["tokens"] = null
      median_entry["wallMs"] = wall_spread.median
      median_entry["setupMs"] = setup_spread.median
      median_entry["localOverheadMs"] = overhead_spread.median
      arm_medians[arm] = median_entry
    }
    cells[workload.id] = arm_cells
    medians[workload.id] = arm_medians
    var paired_arms: Map[Any] = {}
    for arm_index in range(1, ARM_NAMES.len()) {
      let arm = ARM_NAMES[arm_index]
      var pair_entry: Map[Any] = {}
      for metric in ["requests", "toolResultBytes", "wallMs"] {
        pair_entry[metric] = pi_stats.spread(ratio_list(trials, workload.id, arm, metric))?
      }
      paired_arms[arm] = pair_entry
    }
    paired[workload.id] = paired_arms
  }
  var result: Map[Any] = {}
  result["cells"] = cells
  result["medians"] = medians
  result["paired"] = paired
  Ok(result)
}

proc rounded_loadavg(values: List[Float]) -> Result[List[Any], Error] {
  var rounded: List[Any] = []
  for value in values {
    rounded = rounded.push(pi_stats.round_value(value)?)
  }
  Ok(rounded)
}

proc run_four_arm_bench(binary: Str, pi_runtime: Path, reps: Int, only: List[Str]?, raw: Bool, scratch_base_in: Path) -> Result[Map[Any], Error] {
  var workloads: List[pi_workloads.Workload] = []
  for item in pi_workloads.workloads() {
    if only == null or item.id in (only ?? []) {
      workloads = workloads.push(item)
    }
  }
  let runtime = path.absolute(pi_runtime)?
  let missing = pi_harness.runtime_problem(runtime)?
  if missing != null {
    return Err(fail(missing ?? "RUNTIME_DIRECTORY has no Pi SDK"))
  }
  let scratch_base = path.absolute(scratch_base_in)?
  scratch_base.mkdir(parents: true)?
  let repo = fx_harness.repo_root()?
  let fx = xfx_harness.create_harness(binary, scratch_base)?
  let bench = fx_workloads.create_fx_bench(fx.binary, repo)?
  var fx_option: xfx_harness.Harness? = null
  var pi_option: pi_harness.Harness? = null
  defer {
    if let harness = pi_option {
      let _ = pi_harness.close_harness(harness)
    }
    if let harness = fx_option {
      let _ = xfx_harness.close_harness(harness)
    }
  }
  fx_option = fx
  let pi_base = pi_harness.create_harness(runtime, scratch_base, false)?
  let signal_roots: List[Path] = [fx.root, pi_base.root]
  let pi = pi_harness.set_signal_cleanup(pi_base, "xfx-bench", signal_roots)
  pi_option = pi
  pi_harness.install_signals()?
  let host_before = pi_harness.loadavg()?
  var trials: List[Map[Any]] = []
  let control = pi_workloads.workload_by_id("control")?
  for arm in ARM_NAMES {
    pi_harness.check_signals("xfx-bench", signal_roots)?
    let warm = run_arm(fx, pi, bench, control, arm, signal_roots)?
    if get_any(warm, "valid") != true {
      var rejected: Map[Any] = {}
      rejected["phase"] = "warm-up"
      rejected["workload"] = get_any(warm, "workload")
      rejected["arm"] = arm
      rejected["reasons"] = get_any(warm, "reasons")
      var outcome: Map[Any] = {}
      outcome["ok"] = false
      outcome["rejected"] = rejected
      return Ok(outcome)
    }
  }
  for entry in pi_stats.schedule_for(reps, workloads, ARM_NAMES)? {
    for arm in entry.arms {
      pi_harness.check_signals("xfx-bench", signal_roots)?
      var trial = run_arm(fx, pi, bench, entry.workload, arm, signal_roots)?
      if get_any(trial, "valid") != true {
        var rejected: Map[Any] = {}
        rejected["rep"] = entry.rep
        rejected["workload"] = entry.workload.id
        rejected["arm"] = arm
        rejected["reasons"] = get_any(trial, "reasons")
        var outcome: Map[Any] = {}
        outcome["ok"] = false
        outcome["rejected"] = rejected
        return Ok(outcome)
      }
      trial["rep"] = entry.rep
      trials = trials.push(trial)
    }
  }
  pi_harness.check_signals("xfx-bench", signal_roots)?
  let summary = summarize(trials, workloads)?
  var arms: Map[Any] = {}
  arms["pi-conventional"] = "Pi direct tools only, no codemode"
  arms["pi-hybrid"] = "Pi codemode.mode on, direct tools kept"
  arms["xfx-conventional"] = "XFX direct read/edit/shell tools, one call per step or parallel batch"
  arms["xfx-shell-composed"] = "XFX shell composition with MCP fixtures and jaq/XSH filtering in one round trip"
  var live: Map[Any] = {}
  live["ran"] = false
  live["jobs"] = 0
  live["note"] = "no live model inference was run; all rows are deterministic loopback replay"
  var fx_report: Map[Any] = {}
  fx_report["binary"] = fx.binary
  fx_report["version"] = xfx_harness.VERSION
  fx_report["artifactRoot"] = fx.artifactRoot.display()
  var host: Map[Any] = {}
  host["cpus"] = cpu.count()
  host["loadavgBefore"] = rounded_loadavg(host_before)?
  host["loadavgAfter"] = rounded_loadavg(pi_harness.loadavg()?)?
  var listed: List[Any] = []
  for workload in workloads {
    var item: Map[Any] = {}
    item["id"] = workload.id
    item["title"] = workload.title
    listed = listed.push(item)
  }
  var report: Map[Any] = {}
  report["ok"] = true
  report["benchmark"] = "xfx-code-mode-four-arm-replay"
  report["measures"] = "local execution, request counts and tool-result bytes under scripted model calls on loopback providers; it does not measure model quality, token cost or inference speed"
  report["tokensNote"] = "unmeasured in scripted replay: loopback providers report no model token usage and no live inference is in this run"
  report["localOverheadNote"] = "pi arms sum session setupMs and prompt wallMs; xfx arms use process wallMs including startup"
  report["arms"] = arms
  report["live"] = live
  report["xfx"] = fx_report
  report["pi"] = pi_harness.pi_version(runtime)?
  report["node"] = pi_harness.node_version()?
  report["platform"] = pi_harness.platform_name()?
  report["reps"] = reps
  report["meetsMinimumReps"] = reps >= 5
  report["trials"] = trials.len()
  report["host"] = host
  report["workloads"] = listed
  report["cells"] = get_any(summary, "cells")
  report["medians"] = get_any(summary, "medians")
  report["paired"] = get_any(summary, "paired")
  if raw {
    report["raw"] = trials
  }
  Ok(report)
}

proc run_main(argv: List[Str]) -> Result[Int, Error] {
  let usage = usage_text()
  if "-h" in argv or "--help" in argv {
    print (usage)
    return Ok(0)
  }
  if argv.len() == 0 {
    eprint (usage)
    return Ok(2)
  }
  let options = match parse_options(argv) {
    Ok(value) => value
    Err(failure) => {
      eprint f"xfx_bench: {failure.message}\n{usage}"
      return Ok(2)
    }
  }
  let temp_text = env.get("TMPDIR") ?? "/tmp"
  let scratch_base = if temp_text == "" { p"/tmp" } else { Path(temp_text) }
  let verified = xfx_harness.create_harness(options.binary, scratch_base)
  match verified {
    Ok(harness) => { let _ = xfx_harness.close_harness(harness) }
    Err(failure) => {
      eprint f"xfx_bench: {failure.message}"
      return Ok(2)
    }
  }
  let outcome = run_four_arm_bench(options.binary, options.piRuntime, options.reps, options.only, options.raw, scratch_base)?
  print (json.encode(outcome)?)
  Ok(if get_any(outcome, "ok") == true { 0 } else { 1 })
}

match run_main(args) {
  Ok(code) => exit code
  Err(failure) => {
    eprint f"xfx_bench: {failure.message}"
    exit 1
  }
}
