##! Parse CLI arguments and durations for agent-run.

use slots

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
  slot_pool: Str?,
  auto_continue: Int?,
  only_mcp: Str?,
}

## Options for `agent-run resume`: the follow-up brief, or the standard continue prompt.
export type ResumeOptions = {
  run_dir: Str,
  brief: Str?,
  continue_run: Bool,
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
  auto_continue: Int?,
  as_json: Bool,
}

## Options for `agent-run list`.
export type ListOptions = {
  dirs: List[Str],
  active_only: Bool,
  as_json: Bool,
}

## Options for `agent-run accept`.
export type AcceptOptions = {
  run_dir: Str,
  pr: Str,
  ignore_checks: List[Str],
  allow_no_checks: Bool,
  as_json: Bool,
  dry_run: Bool,
}

## A parsed GitHub pull request reference.
export type PrSpec = {repo: Str, number: Int}

## Parsed subcommand and its typed options.
export type CliCommand = {
  kind: Str,
  run: RunOptions?,
  resume: ResumeOptions?,
  status: StatusOptions?,
  wait: WaitOptions?,
  list: ListOptions?,
  accept: AcceptOptions?,
}

## Top-level help text.
export const MAIN_HELP = """
  usage: agent-run <command> [options]

  Unified launcher for Codex, Antigravity (agy), and Claude Code lanes.

  Commands:
    run <codex|agy|claude>  Launch a new lane run
    resume <run-dir>        Resume an existing lane run with a new brief or the continue prompt
    status <run-dir>        Inspect run state, IDs, model evidence, and completion
    wait <run-dir>          Wait for a run to reach a terminal state
    list [dir...]           List run records with their live process or remote state
    accept <run-dir>        Verify a succeeded run, merge its PR, and retire its worktree

  Options:
    -h, --help        Show this help text
    --version         Print the name and version

  Examples:
    agent-run run codex --tier worker --cwd /path/to/repo --brief brief.md
    agent-run run agy --tier expert --cwd /path/to/repo --brief brief.md --out .work/tmp/lane-1
    agent-run resume .work/tmp/lane-1 --brief followup.md
    agent-run status .work/tmp/lane-1 --json
    agent-run wait .work/tmp/lane-1 --timeout 600
    agent-run run claude --tier scout --host threadripper --slot-pool build --cwd /home/josh/repos/x --brief brief.md
    agent-run resume .work/tmp/lane-1 --continue
    agent-run list --active
    agent-run accept .work/tmp/lane-1 --pr joshuarli/usr#140 --dry-run

  Maintained by Joshua Li: https://github.com/joshuarli/usr
  """

const RUN_HELP = """
  usage: agent-run run <codex|agy|claude> (--tier scout|mechanic|worker|expert | --model ID [--effort E]) --cwd DIR --brief FILE [options]

  Options:
    --tier TIER         Resolve model and effort from usr typed model policy (scout|mechanic|worker|expert)
    --model ID          Explicit model ID (mutually exclusive with --tier)
    --effort EFFORT     Reasoning effort for Codex or Claude with --model (refused for agy; effort is part of agy model ID)
    --cwd DIR           Working directory for the lane (required)
    --brief FILE        Path to the brief file (required)
    --out DIR           Directory for run.json, events.jsonl, stderr.log, and last.md
    --host HOST         Run on HOST over ssh in a detached tmux session; localhost, 127.0.0.1 and ::1 skip ssh.
                        A claude lane always runs in tmux (no --host means localhost) and returns at once.
    --profile AGENT     Pass agy --agent AGENT (agy only; no default profile)
    --timeout DUR       Optional execution timeout (seconds, or suffix s/m/h; not supported for claude)
    --slot-pool SPEC    claude only: reserve one free slot for the lane. SPEC is build
                        (/tmp/stuff-build-slot-{N}.lock, N = 1 to 8) or TEMPLATE:LO-HI. The slot number is
                        exported as AGENT_RUN_SLOT and AGENT_RUN_SLOT_LOCK and named in the brief preamble.
    --auto-continue N   claude only: when a turn ends with background work outstanding, let `wait` continue the
                        lane up to N times (1 to 10)
    --only-mcp FILE     claude only, on this machine: the agent gets the MCP servers that FILE declares and no
                        other tool. Claude Code's own tools, settings, hooks, skills and instruction files are
                        off, and a lane that had any other tool is reported as failed.
    -h, --help          Show this help text

  Examples:
    agent-run run codex --tier worker --cwd .work/wt/lane --brief brief.md
    agent-run run agy --model gemini-helium-xhigh --cwd .work/wt/lane --brief brief.md --profile usr-expert
    agent-run run claude --tier scout --host threadripper --slot-pool build --cwd /home/josh/repos/x --brief brief.md
  """

const RESUME_HELP = """
  usage: agent-run resume <run-dir> (--brief FILE | --continue) [--timeout DUR]

  Options:
    --brief FILE        Path to the follow-up brief file
    --continue          Use the standard continue prompt instead of a brief: finish outstanding background
                        work inline, then report (for a lane that ended with background work)
    --timeout DUR       Optional execution timeout (seconds, or suffix s/m/h)
    -h, --help          Show this help text

  Examples:
    agent-run resume .work/tmp/lane-1 --brief followup.md
    agent-run resume .work/tmp/lane-1 --continue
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
  usage: agent-run wait <run-dir> [--timeout S] [--auto-continue N] [--json]

  Options:
    --timeout DUR       Maximum wait duration (seconds, or suffix s/m/h)
    --auto-continue N   claude only: resume a lane that ended with background work, up to N times (1 to 10);
                        the run's own --auto-continue applies when this is omitted
    --json              Print the final run.json record
    -h, --help          Show this help text

  A codex or agy lane on this machine also ends the wait with exit 5 when the Stats collector reports memory
  growth in the lane or critical memory pressure. The lane keeps running: act on the message, then wait again.

  Examples:
    agent-run wait .work/tmp/lane-1 --timeout 300
    agent-run wait .work/tmp/lane-1 --auto-continue 2 --json
  """

const LIST_HELP = """
  usage: agent-run list [dir...] [--active] [--json]

  Lists the run records under each dir (a directory of run directories, or one run directory), with live
  process or remote state for runs still marked running. With no dir it reads .work/tmp/agent-run under the
  current directory and agent-run under $TMPDIR. It reads existing run records only and keeps no database.

  Options:
    --active            Only runs that are still running
    --json              Print one JSON array of rows
    -h, --help          Show this help text

  Examples:
    agent-run list
    agent-run list .work/tmp/agent-run --active --json
  """

const ACCEPT_HELP = """
  usage: agent-run accept <run-dir> --pr OWNER/REPO#N [--ignore-check NAME]... [--allow-no-checks] [--json] [--dry-run]

  Verifies a succeeded run before merging its pull request, then retires the lane worktree and records
  the outcome in run.json. All checks run before any mutation:
    1. the run is terminal and succeeded, with no live tmux session or process and exit code 0;
    2. the lane worktree is clean (ignored files are reported, not blocking);
    3. the lane branch HEAD equals the PR head SHA and origin's branch ref, the worktree's origin
       matches the PR's repository, and the PR is not cross-repository;
    4. the PR base is fetched and git diff --check over base...head is clean;
    5. the PR is open, not draft, mergeable (UNKNOWN is retryable), and its checks concluded
       success, skipped or neutral; no checks is pending unless --allow-no-checks is given.

  When every hard check passes but checks are still pending, accept arms GitHub auto-merge at the
  checked head (squash, else merge, else rebase from the repository's allowed methods) and exits 5
  without retiring anything, so the merge needs no second invocation; the report carries `armed`.

  Options:
    --pr OWNER/REPO#N     Pull request to merge (required)
    --ignore-check NAME   Ignore one check by exact, case-sensitive name (repeatable)
    --allow-no-checks     Allow a PR that reports no checks at all
    --json                Print one result object
    --dry-run             Run every check and print the plan without mutating anything
    -h, --help            Show this help text

  Exit status: 0 accepted (or dry run passed), 2 usage, 3 refused by a check, 5 retryable (pending
  checks, mergeable UNKNOWN or no checks), 1 a command or post-merge step failed.

  Examples:
    agent-run accept .work/tmp/lane-1 --pr joshuarli/usr#140
    agent-run accept .work/tmp/lane-1 --pr joshuarli/usr#140 --dry-run --json
    agent-run accept .work/tmp/lane-1 --pr joshuarli/usr#140 --ignore-check macos-arm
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

## Hosts that name this machine run their scripts directly instead of through ssh.
export pure is_local_host(host: Str) -> Bool {
  host == "localhost" or host == "127.0.0.1" or host == "::1"
}

## Parse an --auto-continue count: an integer from 1 to 10.
export proc parse_auto_continue(raw: Str) -> Result[Int, Error] {
  let count = match raw.trim().parse_int() {
    Ok(value) => value
    Err(_) => { return Err(ArgError.Usage(f"invalid --auto-continue count: {raw}")) }
  }
  if count < 1 or count > 10 {
    return Err(ArgError.Usage(f"--auto-continue must be between 1 and 10: {raw}"))
  }
  Ok(count)
}

## Parse OWNER/REPO#N into a repository and positive pull request number.
export proc parse_pr_spec(raw: Str) -> Result[PrSpec, Error] {
  let trimmed = raw.trim()
  let parts = trimmed.split("#")
  if parts.len() != 2 {
    return Err(ArgError.Usage(f"invalid --pr {raw}: expected OWNER/REPO#N"))
  }
  let repo = parts[0].trim()
  let number_text = parts[1].trim()
  let repo_parts = repo.split("/")
  if repo_parts.len() != 2 or repo_parts[0].trim() == "" or repo_parts[1].trim() == "" or " " in repo {
    return Err(ArgError.Usage(f"invalid --pr {raw}: expected OWNER/REPO#N"))
  }
  let number = match number_text.parse_int() {
    Ok(value) => value
    Err(_) => { return Err(ArgError.Usage(f"invalid --pr {raw}: number must be a positive integer")) }
  }
  if number <= 0 {
    return Err(ArgError.Usage(f"invalid --pr {raw}: number must be a positive integer"))
  }
  Ok(PrSpec(repo: repo, number: number))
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
  var slot_pool: Str? = null
  var auto_continue: Int? = null
  var only_mcp: Str? = null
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
    } else if token == "--slot-pool" {
      slot_pool = need_value(argv, i, token)?
      i += 2
    } else if token == "--auto-continue" {
      auto_continue = parse_auto_continue(need_value(argv, i, token)?)?
      i += 2
    } else if token == "--only-mcp" {
      only_mcp = need_value(argv, i, token)?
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
    return Err(ArgError.Usage("run requires a harness: codex, agy, or claude"))
  }
  if chosen_harness != "codex" and chosen_harness != "agy" and chosen_harness != "claude" {
    return Err(ArgError.Usage(f"unsupported harness: {chosen_harness} (expected codex, agy, or claude)"))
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
    return Err(ArgError.Usage("--effort is not supported for agy; effort is part of the model ID (e.g. gemini-helium-xhigh)"))
  }
  if profile != null and chosen_harness != "agy" {
    return Err(ArgError.Usage("--profile is only supported for agy"))
  }
  if chosen_harness == "claude" and timeout_seconds != null {
    return Err(ArgError.Usage("--timeout is not supported for claude lanes (they run in tmux); bound the wait with: agent-run wait --timeout"))
  }
  if chosen_harness != "claude" and (slot_pool != null or auto_continue != null) {
    return Err(ArgError.Usage("--slot-pool and --auto-continue are only supported for claude"))
  }
  if only_mcp != null and (chosen_harness != "claude" or !is_local_host(host ?? "localhost")) {
    return Err(ArgError.Usage("--only-mcp is only supported for claude, on this machine"))
  }
  if let spec = slot_pool {
    match slots.parse_pool(spec) {
      Ok(_) => {}
      Err(failure) => { return Err(ArgError.Usage(failure.message), cause: failure) }
    }
  }
  let chosen_cwd = if let value = cwd {
    if value.trim() == "" { return Err(ArgError.Usage("--cwd must not be empty")) }
    value
  } else {
    return Err(ArgError.Usage("run requires --cwd DIR"))
  }
  if let named = host {
    if named.trim() == "" or named.starts_with("-") {
      return Err(ArgError.Usage(f"invalid --host {named}: a host name must not be empty or start with -"))
    }
    if !is_local_host(named) and !chosen_cwd.starts_with("/") {
      return Err(ArgError.Usage(f"--cwd must be an absolute path with --host (a relative path would not mean the same directory on {named}): {chosen_cwd}"))
    }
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
      slot_pool: slot_pool,
      auto_continue: auto_continue,
      only_mcp: only_mcp,
    ),
    resume: null,
    status: null,
    wait: null,
    list: null,
    accept: null,
  ))
}

proc parse_resume(argv: List[Str]) -> Result[CliCommand, Error] {
  if argv.len() == 0 { return Err(ArgError.Help(RESUME_HELP)) }
  var run_dir: Str? = null
  var brief: Str? = null
  var continue_run = false
  var timeout_seconds: Int? = null
  var i = 0
  while i < argv.len() {
    let token = argv[i]
    if token == "-h" or token == "--help" {
      return Err(ArgError.Help(RESUME_HELP))
    } else if token == "--brief" {
      brief = need_value(argv, i, token)?
      i += 2
    } else if token == "--continue" {
      continue_run = true
      i += 1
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
  if brief == null and !continue_run {
    return Err(ArgError.Usage("resume requires --brief FILE or --continue"))
  }
  if brief != null and continue_run {
    return Err(ArgError.Usage("--brief and --continue are mutually exclusive"))
  }
  Ok(CliCommand(
    kind: "resume",
    run: null,
    resume: ResumeOptions(run_dir: chosen_dir, brief: brief, continue_run: continue_run, timeout_seconds: timeout_seconds),
    status: null,
    wait: null,
    list: null,
    accept: null,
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
    list: null,
    accept: null,
  ))
}

proc parse_wait(argv: List[Str]) -> Result[CliCommand, Error] {
  if argv.len() == 0 { return Err(ArgError.Help(WAIT_HELP)) }
  var run_dir: Str? = null
  var timeout_seconds: Int? = null
  var auto_continue: Int? = null
  var as_json = false
  var i = 0
  while i < argv.len() {
    let token = argv[i]
    if token == "-h" or token == "--help" {
      return Err(ArgError.Help(WAIT_HELP))
    } else if token == "--timeout" {
      timeout_seconds = parse_duration_seconds(need_value(argv, i, token)?)?
      i += 2
    } else if token == "--auto-continue" {
      auto_continue = parse_auto_continue(need_value(argv, i, token)?)?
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
    wait: WaitOptions(run_dir: chosen_dir, timeout_seconds: timeout_seconds, auto_continue: auto_continue, as_json: as_json),
    list: null,
    accept: null,
  ))
}

proc parse_list(argv: List[Str]) -> Result[CliCommand, Error] {
  var dirs: List[Str] = []
  var active_only = false
  var as_json = false
  for token in argv {
    if token == "-h" or token == "--help" {
      return Err(ArgError.Help(LIST_HELP))
    } else if token == "--active" {
      active_only = true
    } else if token == "--json" {
      as_json = true
    } else if token.starts_with("-") {
      return Err(ArgError.Usage(f"unknown option for list: {token}"))
    } else {
      dirs = dirs.push(token)
    }
  }
  Ok(CliCommand(
    kind: "list",
    run: null,
    resume: null,
    status: null,
    wait: null,
    list: ListOptions(dirs: dirs, active_only: active_only, as_json: as_json),
    accept: null,
  ))
}

proc parse_accept(argv: List[Str]) -> Result[CliCommand, Error] {
  if argv.len() == 0 { return Err(ArgError.Help(ACCEPT_HELP)) }
  var run_dir: Str? = null
  var pr: Str? = null
  var ignore_checks: List[Str] = []
  var allow_no_checks = false
  var as_json = false
  var dry_run = false
  var i = 0
  while i < argv.len() {
    let token = argv[i]
    if token == "-h" or token == "--help" {
      return Err(ArgError.Help(ACCEPT_HELP))
    } else if token == "--pr" {
      pr = need_value(argv, i, token)?
      i += 2
    } else if token == "--ignore-check" {
      let name = need_value(argv, i, token)?
      if name.trim() == "" {
        return Err(ArgError.Usage("--ignore-check requires a nonempty check name"))
      }
      ignore_checks = ignore_checks.push(name)
      i += 2
    } else if token == "--allow-no-checks" {
      allow_no_checks = true
      i += 1
    } else if token == "--json" {
      as_json = true
      i += 1
    } else if token == "--dry-run" {
      dry_run = true
      i += 1
    } else if token.starts_with("-") {
      return Err(ArgError.Usage(f"unknown option for accept: {token}"))
    } else if run_dir == null {
      run_dir = token
      i += 1
    } else {
      return Err(ArgError.Usage(f"unexpected positional argument: {token}"))
    }
  }
  let chosen_dir = if let value = run_dir { value } else {
    return Err(ArgError.Usage("accept requires <run-dir>"))
  }
  let chosen_pr = if let value = pr { value } else {
    return Err(ArgError.Usage("accept requires --pr OWNER/REPO#N"))
  }
  let _ = parse_pr_spec(chosen_pr)?
  Ok(CliCommand(
    kind: "accept",
    run: null,
    resume: null,
    status: null,
    wait: null,
    list: null,
    accept: AcceptOptions(run_dir: chosen_dir, pr: chosen_pr, ignore_checks: ignore_checks, allow_no_checks: allow_no_checks, as_json: as_json, dry_run: dry_run),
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
  if first == "list" { return parse_list(rest) }
  if first == "accept" { return parse_accept(rest) }
  Err(ArgError.Usage(f"unknown command: {first} (expected run, resume, status, wait, list, or accept)"))
}
