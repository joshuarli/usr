##! Parse CLI arguments and durations for agent-run.

## Errors raised while parsing CLI arguments or displaying help.
export error ArgError = Usage | Help

## Options for `agent-run run`.
export type RunOptions = {
  harness: Str,
  tier: Str?,
  model: Str?,
  effort: Str?,
  cwd: Str,
  brief: Str,
  out: Str?,
  host: Str?,
  profile: Str?,
  timeout_seconds: Int?,
}

## Options for `agent-run resume`.
export type ResumeOptions = {
  run_dir: Str,
  brief: Str,
  timeout_seconds: Int?,
}

## Options for `agent-run status`.
export type StatusOptions = {
  run_dir: Str,
  as_json: Bool,
}

## Options for `agent-run wait`.
export type WaitOptions = {
  run_dir: Str,
  timeout_seconds: Int?,
  as_json: Bool,
}

## Parsed subcommand and its typed options.
export type CliCommand = {
  kind: Str,
  run: RunOptions?,
  resume: ResumeOptions?,
  status: StatusOptions?,
  wait: WaitOptions?,
}

## Top-level help text.
export const MAIN_HELP = """
  usage: agent-run <command> [options]

  Unified launcher for Codex and Antigravity (agy) lanes.

  Commands:
    run <codex|agy>   Launch a new lane run
    resume <run-dir>  Resume an existing lane run with a new brief
    status <run-dir>  Inspect run state, IDs, model evidence, and completion
    wait <run-dir>    Wait for a run to reach a terminal state

  Options:
    -h, --help        Show this help text

  Examples:
    agent-run run codex --tier worker --cwd /path/to/repo --brief brief.md
    agent-run run agy --tier expert --cwd /path/to/repo --brief brief.md --out .work/tmp/lane-1
    agent-run resume .work/tmp/lane-1 --brief followup.md
    agent-run status .work/tmp/lane-1 --json
    agent-run wait .work/tmp/lane-1 --timeout 600

  Maintained by Joshua Li: https://github.com/joshuarli/usr
  """

const RUN_HELP = """
  usage: agent-run run <codex|agy> (--tier scout|mechanic|worker|expert | --model ID [--effort E]) --cwd DIR --brief FILE [options]

  Options:
    --tier TIER         Resolve model and effort from usr typed model policy (scout|mechanic|worker|expert)
    --model ID          Explicit model ID (mutually exclusive with --tier)
    --effort EFFORT     Reasoning effort for Codex with --model (refused for agy; effort is part of agy model ID)
    --cwd DIR           Working directory for the lane (required)
    --brief FILE        Path to the brief file (required)
    --out DIR           Directory for run.json, events.jsonl, stderr.log, and last.md
    --host SSH_HOST     Run remotely over ssh in a detached tmux session
    --profile AGENT     Pass agy --agent AGENT (agy only; no default profile)
    --timeout DUR       Optional execution timeout (seconds, or suffix s/m/h)
    -h, --help          Show this help text

  Examples:
    agent-run run codex --tier worker --cwd .work/wt/lane --brief brief.md
    agent-run run agy --model gemini-4-neon-medium --cwd .work/wt/lane --brief brief.md --profile usr-expert
  """

const RESUME_HELP = """
  usage: agent-run resume <run-dir> --brief FILE [--timeout DUR]

  Options:
    --brief FILE        Path to the follow-up brief file (required)
    --timeout DUR       Optional execution timeout (seconds, or suffix s/m/h)
    -h, --help          Show this help text

  Examples:
    agent-run resume .work/tmp/lane-1 --brief followup.md
  """

const STATUS_HELP = """
  usage: agent-run status <run-dir> [--json]

  Options:
    --json              Print the full run.json record
    -h, --help          Show this help text

  Examples:
    agent-run status .work/tmp/lane-1 --json
  """

const WAIT_HELP = """
  usage: agent-run wait <run-dir> [--timeout S] [--json]

  Options:
    --timeout DUR       Maximum wait duration (seconds, or suffix s/m/h)
    --json              Print the final run.json record
    -h, --help          Show this help text

  Examples:
    agent-run wait .work/tmp/lane-1 --timeout 300
  """

## Parse a positive duration string (seconds, or s/m/h suffix) into seconds.
export proc parse_duration_seconds(raw: Str) -> Result[Int, Error] {
  let trimmed = raw.trim()
  if trimmed == "" { return Err(ArgError.Usage("timeout must be a positive duration")) }
  let len = trimmed.count_chars()
  let last = trimmed[len - 1..len]
  var factor = 1
  var digits = trimmed
  if last == "s" {
    factor = 1
    digits = trimmed[0..len - 1]
  } else if last == "m" {
    factor = 60
    digits = trimmed[0..len - 1]
  } else if last == "h" {
    factor = 3600
    digits = trimmed[0..len - 1]
  }
  let parsed = match digits.parse_int() {
    Ok(value) => value
    Err(_) => { return Err(ArgError.Usage(f"invalid duration: {raw}")) }
  }
  if parsed <= 0 { return Err(ArgError.Usage(f"duration must be positive: {raw}")) }
  Ok(parsed * factor)
}

proc need_value(argv: List[Str], index: Int, flag: Str) -> Result[Str, Error] {
  if index + 1 >= argv.len() {
    return Err(ArgError.Usage(f"{flag} requires a value"))
  }
  Ok(argv[index + 1])
}

proc parse_run(argv: List[Str]) -> Result[CliCommand, Error] {
  if argv.len() == 0 { return Err(ArgError.Help(RUN_HELP)) }
  var harness: Str? = null
  var tier: Str? = null
  var model: Str? = null
  var effort: Str? = null
  var cwd: Str? = null
  var brief: Str? = null
  var out: Str? = null
  var host: Str? = null
  var profile: Str? = null
  var timeout_seconds: Int? = null
  var i = 0
  while i < argv.len() {
    let token = argv[i]
    if token == "-h" or token == "--help" {
      return Err(ArgError.Help(RUN_HELP))
    } else if token == "--tier" {
      tier = need_value(argv, i, token)?
      i += 2
    } else if token == "--model" {
      model = need_value(argv, i, token)?
      i += 2
    } else if token == "--effort" {
      effort = need_value(argv, i, token)?
      i += 2
    } else if token == "--cwd" {
      cwd = need_value(argv, i, token)?
      i += 2
    } else if token == "--brief" {
      brief = need_value(argv, i, token)?
      i += 2
    } else if token == "--out" {
      out = need_value(argv, i, token)?
      i += 2
    } else if token == "--host" {
      host = need_value(argv, i, token)?
      i += 2
    } else if token == "--profile" {
      profile = need_value(argv, i, token)?
      i += 2
    } else if token == "--timeout" {
      let raw = need_value(argv, i, token)?
      timeout_seconds = parse_duration_seconds(raw)?
      i += 2
    } else if token.starts_with("-") {
      return Err(ArgError.Usage(f"unknown option for run: {token}"))
    } else if harness == null {
      harness = token
      i += 1
    } else {
      return Err(ArgError.Usage(f"unexpected positional argument: {token}"))
    }
  }
  let chosen_harness = if let value = harness { value } else {
    return Err(ArgError.Usage("run requires a harness: codex or agy"))
  }
  if chosen_harness != "codex" and chosen_harness != "agy" {
    return Err(ArgError.Usage(f"unsupported harness: {chosen_harness} (expected codex or agy)"))
  }
  if tier == null and model == null {
    return Err(ArgError.Usage("specify either --tier or --model"))
  }
  if tier != null and model != null {
    return Err(ArgError.Usage("--tier and --model are mutually exclusive"))
  }
  if effort != null and tier != null {
    return Err(ArgError.Usage("--effort cannot be combined with --tier"))
  }
  if effort != null and chosen_harness == "agy" {
    return Err(ArgError.Usage("--effort is not supported for agy; effort is part of the model ID (e.g. gemini-4-neon-medium)"))
  }
  if profile != null and chosen_harness != "agy" {
    return Err(ArgError.Usage("--profile is only supported for agy"))
  }
  let chosen_cwd = if let value = cwd {
    if value.trim() == "" { return Err(ArgError.Usage("--cwd must not be empty")) }
    value
  } else {
    return Err(ArgError.Usage("run requires --cwd DIR"))
  }
  let chosen_brief = if let value = brief {
    if value.trim() == "" { return Err(ArgError.Usage("--brief must not be empty")) }
    value
  } else {
    return Err(ArgError.Usage("run requires --brief FILE"))
  }
  Ok(CliCommand(
    kind: "run",
    run: RunOptions(
      harness: chosen_harness,
      tier: tier,
      model: model,
      effort: effort,
      cwd: chosen_cwd,
      brief: chosen_brief,
      out: out,
      host: host,
      profile: profile,
      timeout_seconds: timeout_seconds,
    ),
    resume: null,
    status: null,
    wait: null,
  ))
}

proc parse_resume(argv: List[Str]) -> Result[CliCommand, Error] {
  if argv.len() == 0 { return Err(ArgError.Help(RESUME_HELP)) }
  var run_dir: Str? = null
  var brief: Str? = null
  var timeout_seconds: Int? = null
  var i = 0
  while i < argv.len() {
    let token = argv[i]
    if token == "-h" or token == "--help" {
      return Err(ArgError.Help(RESUME_HELP))
    } else if token == "--brief" {
      brief = need_value(argv, i, token)?
      i += 2
    } else if token == "--timeout" {
      timeout_seconds = parse_duration_seconds(need_value(argv, i, token)?)?
      i += 2
    } else if token.starts_with("-") {
      return Err(ArgError.Usage(f"unknown option for resume: {token}"))
    } else if run_dir == null {
      run_dir = token
      i += 1
    } else {
      return Err(ArgError.Usage(f"unexpected positional argument: {token}"))
    }
  }
  let chosen_dir = if let value = run_dir { value } else {
    return Err(ArgError.Usage("resume requires <run-dir>"))
  }
  let chosen_brief = if let value = brief { value } else {
    return Err(ArgError.Usage("resume requires --brief FILE"))
  }
  Ok(CliCommand(
    kind: "resume",
    run: null,
    resume: ResumeOptions(run_dir: chosen_dir, brief: chosen_brief, timeout_seconds: timeout_seconds),
    status: null,
    wait: null,
  ))
}

proc parse_status(argv: List[Str]) -> Result[CliCommand, Error] {
  if argv.len() == 0 { return Err(ArgError.Help(STATUS_HELP)) }
  var run_dir: Str? = null
  var as_json = false
  var i = 0
  while i < argv.len() {
    let token = argv[i]
    if token == "-h" or token == "--help" {
      return Err(ArgError.Help(STATUS_HELP))
    } else if token == "--json" {
      as_json = true
      i += 1
    } else if token.starts_with("-") {
      return Err(ArgError.Usage(f"unknown option for status: {token}"))
    } else if run_dir == null {
      run_dir = token
      i += 1
    } else {
      return Err(ArgError.Usage(f"unexpected positional argument: {token}"))
    }
  }
  let chosen_dir = if let value = run_dir { value } else {
    return Err(ArgError.Usage("status requires <run-dir>"))
  }
  Ok(CliCommand(
    kind: "status",
    run: null,
    resume: null,
    status: StatusOptions(run_dir: chosen_dir, as_json: as_json),
    wait: null,
  ))
}

proc parse_wait(argv: List[Str]) -> Result[CliCommand, Error] {
  if argv.len() == 0 { return Err(ArgError.Help(WAIT_HELP)) }
  var run_dir: Str? = null
  var timeout_seconds: Int? = null
  var as_json = false
  var i = 0
  while i < argv.len() {
    let token = argv[i]
    if token == "-h" or token == "--help" {
      return Err(ArgError.Help(WAIT_HELP))
    } else if token == "--timeout" {
      timeout_seconds = parse_duration_seconds(need_value(argv, i, token)?)?
      i += 2
    } else if token == "--json" {
      as_json = true
      i += 1
    } else if token.starts_with("-") {
      return Err(ArgError.Usage(f"unknown option for wait: {token}"))
    } else if run_dir == null {
      run_dir = token
      i += 1
    } else {
      return Err(ArgError.Usage(f"unexpected positional argument: {token}"))
    }
  }
  let chosen_dir = if let value = run_dir { value } else {
    return Err(ArgError.Usage("wait requires <run-dir>"))
  }
  Ok(CliCommand(
    kind: "wait",
    run: null,
    resume: null,
    status: null,
    wait: WaitOptions(run_dir: chosen_dir, timeout_seconds: timeout_seconds, as_json: as_json),
  ))
}

## Parse command-line arguments into a typed CliCommand.
export proc parse(argv: List[Str]) -> Result[CliCommand, Error] {
  if argv.len() == 0 { return Err(ArgError.Help(MAIN_HELP)) }
  let first = argv[0]
  if first == "-h" or first == "--help" or first == "help" {
    return Err(ArgError.Help(MAIN_HELP))
  }
  let rest = argv[1..]
  if first == "run" { return parse_run(rest) }
  if first == "resume" { return parse_resume(rest) }
  if first == "status" { return parse_status(rest) }
  if first == "wait" { return parse_wait(rest) }
  Err(ArgError.Usage(f"unknown command: {first} (expected run, resume, status, or wait)"))
}
