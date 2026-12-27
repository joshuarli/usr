##! Pi code-mode benchmark CLI: replay trial scheduling and statistics, live gating, usage and report output.

use pi_harness
use pi_live
use pi_stats
use pi_workloads

error BenchError = Usage(message: Str)
type ParsedOptions = {runtime: Path, reps: Int, only: List[Str]?, raw: Bool, live: Bool,
  model: Str?, maxSessions: Str?, agentDir: Str?, arms: Str?, thinking: Str?, sessionTimeoutMs: Str?,
  authorization: Str?, envAllow: Str?}

const VALUE_OPTIONS = ["--reps", "--only", "--model", "--max-sessions", "--agent-dir", "--arms", "--thinking",
  "--session-timeout-ms", "--authorization", "--env-allow"]
const METRICS = ["requests", "toolResultBytes", "replayedToolBytes", "requestBytes", "declBytes", "underlyingOps", "outerCalls", "wallMs", "setupMs"]

proc fail_usage(message: Str) -> Error {
  BenchError.Usage(message)
}

proc usage_text() -> Str {
  let lines: List[Str] = [
    "usage: pi_bench.xsh [-h|--help]",
    "       pi_bench.xsh RUNTIME_DIRECTORY [--reps N] [--only ID,...] [--raw]",
    "       pi_bench.xsh RUNTIME_DIRECTORY --live --model PROVIDER/MODEL --max-sessions N [--agent-dir DIR] [--reps N]",
    "                    [--only ID,...] [--arms NAME,...] [--thinking LEVEL] [--session-timeout-ms MS] [--authorization TEXT] [--env-allow NAME,...]",
    "",
    "Without --live the benchmark replays scripted model calls against a loopback provider and measures local execution only.",
    "--reps (default 6) must be a multiple of the arm count so that every arm takes every position equally often.",
    "SIGINT, SIGTERM and SIGHUP stop child processes, remove scratch and re-raise the signal; --live refuses unless both",
    "--model and a positive --max-sessions are given, and --max-sessions 0 (the default) refuses. Live runs print one JSON line per",
    "session as it ends and a final summary line, also after a signal. A live session's tools see only a scrubbed environment",
    "(PATH, locale, TMPDIR and a scratch HOME); provider keys must be in auth.json unless named by --env-allow, which exposes them to the tools.",
    "Exit status: 0 measured, 1 a trial was rejected or the run failed, 2 usage error or refusal, -h/--help prints this text and exits 0.",
  ]
  lines.join("\n")
}

proc get_any(table: Map[Any], key: Str) -> Any {
  pi_workloads.get_any(table, key)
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

proc optional_text(raw: Map[Any], key: Str) -> Str? {
  if key in raw {
    text_or(get_any(raw, key), "")
  } else {
    null
  }
}

proc parse_options(argv: List[Str]) -> Result[ParsedOptions, Error] {
  var raw: Map[Any] = {}
  var flags: Map[Any] = {}
  var positional: List[Str] = []
  var index = 0
  while index < argv.len() {
    let item = argv[index]
    if item in VALUE_OPTIONS {
      if index + 1 >= argv.len() {
        return Err(fail_usage(item + " needs a value"))
      }
      raw[item[2..]] = argv[index + 1]
      index += 2
    } else if item == "--live" or item == "--raw" {
      flags[item] = true
      index += 1
    } else if item.starts_with("--") {
      return Err(fail_usage("unknown option " + item))
    } else {
      positional = positional.push(item)
      index += 1
    }
  }
  if positional.len() != 1 {
    return Err(fail_usage("exactly one RUNTIME_DIRECTORY is required"))
  }
  let runtime = path.absolute(Path(positional[0]))?
  let reps_text = if "reps" in raw { text_or(get_any(raw, "reps"), "0") } else { "6" }
  let reps = if rx"^[0-9]+$".matches(reps_text) {
    match reps_text.parse_int() {
      Ok(value) => value
      Err(_) => 0
    }
  } else {
    0
  }
  if reps < 1 {
    return Err(fail_usage("--reps must be a positive integer"))
  }
  let missing = pi_harness.runtime_problem(runtime)?
  if missing != null {
    return Err(fail_usage(missing ?? "RUNTIME_DIRECTORY has no Pi SDK"))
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
      return Err(fail_usage("unknown workload " + unknown.join(",")))
    }
    only_list = requested
  }
  Ok(ParsedOptions(runtime: runtime, reps: reps, only: only_list, raw: "--raw" in flags, live: "--live" in flags,
    model: optional_text(raw, "model"), maxSessions: optional_text(raw, "max-sessions"), agentDir: optional_text(raw, "agent-dir"),
    arms: optional_text(raw, "arms"), thinking: optional_text(raw, "thinking"),
    sessionTimeoutMs: optional_text(raw, "session-timeout-ms"), authorization: optional_text(raw, "authorization"),
    envAllow: optional_text(raw, "env-allow")))
}

proc trial_map(trial: pi_harness.Trial, rep: Int?) -> Map[Any] {
  var entry: Map[Any] = {}
  if let number = rep {
    entry["rep"] = number
  }
  entry["workload"] = trial.workload
  entry["arm"] = trial.arm
  entry["valid"] = trial.valid
  entry["reasons"] = trial.reasons
  entry["wallMs"] = pi_workloads.number_any(trial.wallMs)
  entry["setupMs"] = pi_workloads.number_any(trial.setupMs)
  entry["requests"] = trial.requests
  entry["toolResultBytes"] = trial.toolResultBytes
  entry["replayedToolBytes"] = trial.replayedToolBytes
  entry["requestBytes"] = trial.requestBytes
  entry["declBytes"] = trial.declBytes
  entry["offered"] = trial.offered
  entry["underlyingOps"] = trial.underlyingOps
  entry["outerCalls"] = trial.outerCalls
  entry["opsByTool"] = trial.opsByTool
  entry["errors"] = trial.errors
  entry["answerText"] = trial.answerText
  entry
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

proc summarize(trials: List[Map[Any]], workloads: List[pi_workloads.Workload]) -> Result[Map[Any], Error] {
  var cells: Map[Any] = {}
  var medians: Map[Any] = {}
  var paired: Map[Any] = {}
  for workload in workloads {
    var arm_cells: Map[Any] = {}
    var arm_medians: Map[Any] = {}
    for arm in pi_workloads.ARMS {
      let own = [trial for trial in trials
        if text_or(get_any(trial, "workload"), "") == workload.id and text_or(get_any(trial, "arm"), "") == arm]
      var cell: Map[Any] = {}
      cell["n"] = own.len()
      var requests_spread = pi_stats.spread(metric_values(trials, workload.id, arm, "requests"))?
      var tool_bytes_spread = pi_stats.spread(metric_values(trials, workload.id, arm, "toolResultBytes"))?
      var ops_spread = pi_stats.spread(metric_values(trials, workload.id, arm, "underlyingOps"))?
      var wall_spread = pi_stats.spread(metric_values(trials, workload.id, arm, "wallMs"))?
      for metric in METRICS {
        cell[metric] = pi_stats.spread(metric_values(trials, workload.id, arm, metric))?
      }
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
      var median_entry: Map[Any] = {}
      median_entry["requests"] = requests_spread.median
      median_entry["toolResultBytes"] = tool_bytes_spread.median
      median_entry["underlyingOps"] = ops_spread.median
      median_entry["wallMs"] = wall_spread.median
      arm_medians[arm] = median_entry
    }
    cells[workload.id] = arm_cells
    medians[workload.id] = arm_medians
    paired[workload.id] = paired_map_for(trials, workload.id)?
  }
  var result: Map[Any] = {}
  result["cells"] = cells
  result["medians"] = medians
  result["paired"] = paired
  Ok(result)
}

proc ratio_list(trials: List[Map[Any]], workload_id: Str, arm: Str, metric: Str) -> List[Float] {
  var ratios: List[Float] = []
  for trial in trials {
    if text_or(get_any(trial, "workload"), "") == workload_id and text_or(get_any(trial, "arm"), "") == arm {
      let rep = int_value(get_any(trial, "rep"), -1)
      var base_value = 0.0
      var found = false
      for other in trials {
        if text_or(get_any(other, "workload"), "") == workload_id and text_or(get_any(other, "arm"), "") == "conventional"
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

proc paired_map_for(trials: List[Map[Any]], workload_id: Str) -> Result[Map[Any], Error] {
  var paired_arms: Map[Any] = {}
  for arm_index in range(1, pi_workloads.ARMS.len()) {
    let arm = pi_workloads.ARMS[arm_index]
    var entry: Map[Any] = {}
    for metric in ["requests", "toolResultBytes", "wallMs"] {
      entry[metric] = pi_stats.spread(ratio_list(trials, workload_id, arm, metric))?
    }
    paired_arms[arm] = entry
  }
  Ok(paired_arms)
}

proc rounded_loadavg(values: List[Float]) -> Result[List[Any], Error] {
  var rounded: List[Any] = []
  for value in values {
    rounded = rounded.push(pi_stats.round_value(value)?)
  }
  Ok(rounded)
}

proc run_bench(runtime: Path, reps: Int, only: List[Str]?, raw: Bool) -> Result[Map[Any], Error] {
  var workloads: List[pi_workloads.Workload] = []
  for item in pi_workloads.workloads() {
    if only == null or item.id in (only ?? []) {
      workloads = workloads.push(item)
    }
  }
  let temp_text = env.get("TMPDIR") ?? "/tmp"
  let scratch_base = if temp_text == "" { p"/tmp" } else { path.absolute(Path(temp_text))? }
  let harness = pi_harness.create_harness(runtime, scratch_base)?
  defer { let _ = pi_harness.close_harness(harness) }
  let host_before = pi_harness.loadavg()?
  var trials: List[Map[Any]] = []
  let control = pi_workloads.workload_by_id("control")?
  for arm in pi_workloads.ARMS {
    pi_harness.check_signals(harness.label, harness.signalRoots)?
    let warm = pi_harness.run_trial(harness, control, arm, null)?
    if !warm.valid {
      var rejected: Map[Any] = {}
      rejected["phase"] = "warm-up"
      rejected["workload"] = warm.workload
      rejected["arm"] = arm
      rejected["reasons"] = warm.reasons
      var outcome: Map[Any] = {}
      outcome["ok"] = false
      outcome["rejected"] = rejected
      return Ok(outcome)
    }
  }
  for entry in pi_stats.schedule_for(reps, workloads)? {
    for arm in entry.arms {
      pi_harness.check_signals(harness.label, harness.signalRoots)?
      let trial = pi_harness.run_trial(harness, entry.workload, arm, null)?
      if !trial.valid {
        var rejected: Map[Any] = {}
        rejected["rep"] = entry.rep
        rejected["workload"] = entry.workload.id
        rejected["arm"] = arm
        rejected["reasons"] = trial.reasons
        var outcome: Map[Any] = {}
        outcome["ok"] = false
        outcome["rejected"] = rejected
        return Ok(outcome)
      }
      trials = trials.push(trial_map(trial, entry.rep))
    }
  }
  pi_harness.check_signals(harness.label, harness.signalRoots)?
  let summary = summarize(trials, workloads)?
  var arms: Map[Any] = {}
  arms["conventional"] = "direct tools only, no codemode"
  arms["hybrid"] = "codemode.mode on, direct tools kept"
  arms["only"] = "codemode.mode only"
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
  report["benchmark"] = "pi-code-mode-transport-replay"
  report["measures"] = "local execution, request counts and tool-result bytes under scripted model calls on a loopback provider; it does not measure model quality, token cost or inference speed"
  report["arms"] = arms
  report["pi"] = pi_harness.pi_version(harness.runtime)?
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

proc live_options_from(options: ParsedOptions) -> pi_live.LiveOptions {
  pi_live.LiveOptions(runtime: options.runtime, model: options.model, maxSessions: options.maxSessions,
    agentDir: options.agentDir, arms: options.arms, thinking: options.thinking, sessionTimeoutMs: options.sessionTimeoutMs,
    authorization: options.authorization, envAllow: options.envAllow, reps: options.reps, only: options.only)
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
      eprint f"pi_bench: {failure.message}\n{usage}"
      return Ok(2)
    }
  }
  let live_only = ["model", "max-sessions", "agent-dir", "arms", "thinking", "session-timeout-ms", "authorization", "env-allow"]
  var stray: Str? = null
  let option_values = [options.model, options.maxSessions, options.agentDir, options.arms, options.thinking,
    options.sessionTimeoutMs, options.authorization, options.envAllow]
  for position in range(live_only.len()) {
    if option_values[position] != null and stray == null {
      stray = live_only[position]
    }
  }
  if !options.live {
    if stray != null {
      eprint f"pi_bench: --{stray ?? ""} applies only with --live\n{usage}"
      return Ok(2)
    }
    if options.reps % pi_workloads.ARMS.len() != 0 {
      eprint f"pi_bench: --reps must be a multiple of the arm count {pi_workloads.ARMS.len()}\n{usage}"
      return Ok(2)
    }
    let outcome = run_bench(options.runtime, options.reps, options.only, options.raw)?
    print (json.encode(outcome)?)
    let ok = match get_any(outcome, "ok").require(Bool) {
      Ok(value) => value
      Err(_) => false
    }
    return Ok(if ok { 0 } else { 1 })
  }
  let live_options = live_options_from(options)
  let reason = pi_live.refusal(live_options)?
  if reason != null {
    let refusal_text = reason ?? ""
    eprint f"pi_bench: refusing --live: {refusal_text}"
    var refused: Map[Any] = {}
    refused["ok"] = false
    refused["refused"] = refusal_text
    refused["sessionsStarted"] = 0
    print (json.encode(refused)?)
    return Ok(2)
  }
  let outcome = pi_live.run_live(live_options)?
  let ok = match get_any(outcome, "ok").require(Bool) {
    Ok(value) => value
    Err(_) => false
  }
  Ok(if ok { 0 } else { 1 })
}

match run_main(args) {
  Ok(code) => exit code
  Err(failure) => {
    eprint f"pi_bench: {failure.message}"
    exit 1
  }
}
