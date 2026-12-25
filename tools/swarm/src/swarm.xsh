##! Fork a boxes environment once for each task, and let an agent on this machine work in each fork.

use environment
use options
use results
use serve
use text

type Task = {environment: Str, branch: Str, directory: Str, lane: Str, problem: Str?}
# `operation` is the number under which boxes remembers the fork of `count` environments. It is saved before they are made, and `tasks` after.
type Swarm = {schema_version: Int, boxes: Str, host: Str, source: Str, isolation: Str, allow_native: Bool, base: Str, operation: Str, count: Int, full_copy: Bool?, tasks: List[Task]}

type Execution = {status: Str, detail: Str?}
type Completion = {execution: Execution}
type Lane = {completion: Completion}
type Ran = {code: Int, stdout: Str, stderr: Str}

# What one task has come to. `problem` says why its results could not be read. `status` is what agent-run reports, but
# an agent that says it succeeded is believed only as far as its environment shows: see `judged`.
type Outcome = {environment: Str, branch: Str, log: Str, status: Str, detail: Str?, head: Str?, commits: Int?, changed: List[Str], uncommitted: List[Str], problem: Str?}

const VERSION = "1.0.0"
const FORK_SECONDS = 1800
const LONGEST_PAUSE_SECONDS = 30
# What boxes asks of an operation's number.
const OPERATION_DIGITS = 16
const TIMED_OUT = 124
const SUCCEEDED = "succeeded"
const NO_COMMITS = "no-commits"
const NO_RESULTS = "no-results"

error SwarmError = Failed | Overdue

pure brief(task: Str, branch: Str) -> Str {
  f"""Your tools act inside an isolated environment, and you have no others. Its workspace is a Git repository, and relative paths start there. Paths of the machine that this prompt may mention do not exist for you.

Work on the branch {branch}, which is checked out. Commit what you want to hand over, with a message that says why. Only commits on that branch are collected. The environment has no credentials, so do not push. Finish by saying what you did and what you checked.

The task:

{task}
"""
}

proc target_of(swarm: Swarm, name: Str) -> environment.Environment {
  environment.Environment(boxes: Path(swarm.boxes), host: swarm.host, name:)
}

proc save(directory: Path, swarm: Swarm) -> Result[Unit, Error] {
  fp"{directory}/swarm.json".write_atomic(json.encode(swarm)? + "\n")
}

pure fork_words(swarm: Swarm) -> List[Str] {
  ["--operation", swarm.operation, "fork", swarm.source, "--count", f"{swarm.count}"] + (if swarm.full_copy ?? false { [options.FULL_COPY] } else { [] })
}

proc load(directory: Path) -> Result[Swarm, Error] {
  let swarm = json.read(fp"{directory}/swarm.json")?.require(Swarm)?
  if swarm.tasks.is_empty() {
    let place = if swarm.host == "" { "" } else { f"--host {swarm.host} " }
    return Err(SwarmError.Failed(f"swarm run ended while it forked {swarm.source}. This names the forks it made, or makes them if it had made none: boxes {place}{fork_words(swarm).join(" ")}"))
  }
  Ok(swarm)
}

proc absolute(word: Str) -> Result[Path, Error] {
  let given = Path(word)
  if given.starts_with(p"/") { return Ok(given.normalize()) }
  Ok(fp"{p".".resolve()?}/{given}".normalize())
}

proc agent_run(root: Path, words: List[Str]) -> Ran {
  let out = run.capture --text /bin/sh fp"{root}/dotfiles/base/.local/bin/agent-run" @words
  Ran(code: out.status.exit_code() ?? 1, stdout: out.stdout, stderr: out.stderr)
}

# The file that gives an agent its tools, and no others.
proc tool_server(root: Path, swarm: Swarm, name: Str) -> Result[Str, Error] {
  let arguments = [fp"{root}/dotfiles/base/.local/bin/swarm".display(), "serve", if swarm.allow_native { "--native" } else { "--boxes" }, name, "--program", swarm.boxes]
  var variables: Map[Str] = {BOXES_HOST: swarm.host}
  if let Ok(data) = env.get("BOXES_DATA") { variables["BOXES_DATA"] = data }
  json.encode({mcpServers: {environment: {command: "/bin/sh", args: arguments, env: variables}}})
}

proc start_agent(root: Path, swarm: Swarm, task: Task, wanted: Str, model: List[Str]) -> Result[Unit, Error] {
  let target = target_of(swarm, task.environment)
  let _ = environment.require_isolation(target, swarm.allow_native)?
  results.begin(target, task.branch, swarm.base)?
  let directory = Path(task.directory)
  fp"{directory}/cwd".mkdir(parents: true)?
  fp"{directory}/brief.md".write(brief(wanted, task.branch))?
  fp"{directory}/mcp.json".write(tool_server(root, swarm, task.environment)?)?
  let started = agent_run(root, ["run", "claude", "--only-mcp", f"{directory}/mcp.json", "--cwd", f"{directory}/cwd", "--brief", f"{directory}/brief.md", "--out", task.lane] + model)
  if started.code != 0 { return Err(SwarmError.Failed(if started.stderr.trim() == "" { f"agent-run ended with status {started.code}" } else { started.stderr.trim() })) }
  Ok()
}

# Start an agent, and try again until `deadline`, in seconds of the clock, while its environment's machine has no room.
proc start_when_room(root: Path, swarm: Swarm, task: Task, wanted: Str, model: List[Str], deadline: Int) -> Result[Unit, Error] {
  var pause = 1
  while true {
    let started = start_agent(root, swarm, task, wanted, model)
    if started is Err(environment.EnvironmentError.Full {..}) {
      let left = deadline - time.now() / 1000
      if left <= 0 { return started }
      if pause == 1 { print f"{task.environment}: no room yet, trying again for {left} s" }
      time.sleep(time.seconds(if pause < left { pause } else { left }))?
      pause = if pause < 16 { pause * 2 } else { LONGEST_PAUSE_SECONDS }
      continue
    }
    return started
  }
}

# The environment that a command line names.
proc named(given: Map[Str], boxes: Path) -> environment.Environment {
  environment.Environment(boxes:, host: given.get("--host") ?? env.get("BOXES_HOST") ?? "", name: given.get("--boxes") ?? given.get("--native") ?? "")
}

proc run_swarm(root: Path, words: options.Words) -> Result[Int, Error] {
  let given = words.options
  let allow_native = "--native" in given
  let source = named(given, environment.locate_boxes()?)
  let texts = [Path(file).read_text()? for file in words.operands]
  let isolation = environment.require_isolation(source, allow_native)?
  let base = results.clean_commit(source)?
  let id = f"{time.now() / 1000}"
  let directory = absolute(given.get("--out") ?? f".work/tmp/swarm/{id}-{source.name}")?
  if directory.exists()? { return Err(SwarmError.Failed(f"{directory.display()} already exists")) }
  directory.mkdir(parents: true)?
  var swarm = Swarm(
    schema_version: 1, boxes: source.boxes.display(), host: source.host, source: source.name, isolation: environment.isolation_name(isolation), allow_native:, base:,
    operation: bytes.from_text(f"{process.current_pid()?} {id} {time.monotonic()?}").sha256().hex().byte_slice(0, OPERATION_DIGITS), count: texts.len(), full_copy: options.FULL_COPY in given, tasks: [],
  )
  # Saved before anything is made, so that no fork is forgotten.
  save(directory, swarm)?
  print f"directory: {directory}"
  let forks = environment.manage(source, fork_words(swarm), FORK_SECONDS)?.trim().lines()
  let model = [word for name in ["--tier", "--model", "--effort"] if name in given for word in [name, given[name]]]
  swarm.tasks = [Task(environment: name, branch: f"swarm/{name}-{id}", directory: f"{directory}/{name}", lane: f"{directory}/{name}/{id}-{name}", problem: "not started") for name in forks]
  save(directory, swarm)?
  if forks.len() != texts.len() { return Err(SwarmError.Failed(f"boxes made {forks.len()} forks for {texts.len()} tasks")) }
  let deadline = time.now() / 1000 + (given.get("--wait") ?? "0").parse_int()?
  var failed = 0
  for i in range(forks.len()) {
    var task = swarm.tasks[i]
    match start_when_room(root, swarm, task, texts[i], model, deadline) {
      Ok(_) => { task.problem = null }
      Err(failure) => {
        task.problem = failure.message
        failed += 1
      }
    }
    swarm.tasks = swarm.tasks[..i] + [task] + swarm.tasks[i + 1..]
    save(directory, swarm)?
    print f"{task.environment}: {if task.problem == null { "started" } else { f"not started: {text.printable(task.problem ?? "")}" }}"
  }
  print f"Wait for them with: swarm wait {directory}"
  Ok(if failed == 0 { 0 } else { 1 })
}

# agent-run writes this record before it starts a lane, so it also tells of a lane whose start swarm did not live to record.
proc has_lane(task: Task) -> Bool {
  fp"{task.lane}/run.json".exists() ?? false
}

# An agent that ends well without a commit has handed over nothing, and neither has one whose commits cannot be read.
pure judged(status: Str, commits: Int?) -> Str {
  if status != SUCCEEDED { return status }
  if commits == null { NO_RESULTS } else if commits == 0 { NO_COMMITS } else { SUCCEEDED }
}

proc surveyed(swarm: Swarm, task: Task) -> Result[results.Work, Error] {
  let target = target_of(swarm, task.environment)
  let _ = environment.require_isolation(target, swarm.allow_native)?
  results.survey(target, task.branch, swarm.base)
}

proc look(root: Path, swarm: Swarm, task: Task) -> Outcome {
  var status = "not-started"
  var detail = task.problem
  if has_lane(task) {
    let found = agent_run(root, ["status", task.lane, "--json"])
    match json.decode(found.stdout) {
      Ok(decoded) => match decoded.require(Lane) {
        Ok(lane) => {
          status = lane.completion.execution.status
          detail = lane.completion.execution.detail
        }
        Err(failure) => {
          status = "unknown"
          detail = failure.message
        }
      }
      Err(_) => {
        status = "unknown"
        detail = found.stderr.trim()
      }
    }
  }
  var outcome = Outcome(environment: task.environment, branch: task.branch, log: f"{task.directory}/cwd/.work/tmp/agent-run/{Path(task.lane).name()}/lane/turn-1/events.jsonl", status:, detail:, head: null, commits: null, changed: [], uncommitted: [], problem: null)
  match surveyed(swarm, task) {
    Ok(work) => {
      outcome.head = work.head
      outcome.commits = work.commits
      outcome.changed = work.changed
      outcome.uncommitted = work.uncommitted
    }
    Err(failure) => { outcome.problem = failure.message }
  }
  outcome.status = judged(status, outcome.commits)
  outcome
}

proc report(directory: Path, swarm: Swarm, outcomes: List[Outcome], as_json: Bool) -> Result[Unit, Error] {
  if as_json {
    print (text.escaped(json.encode({schema_version: 1, source: swarm.source, host: swarm.host, isolation: swarm.isolation, base: swarm.base, tasks: outcomes})?))
    return Ok()
  }
  for outcome in outcomes {
    print f"{outcome.environment}: {outcome.status}{if outcome.detail == null { "" } else { f": {text.printable(outcome.detail ?? "")}" }}"
    print f"  branch: {outcome.branch}{if outcome.commits == null { "" } else { f", commits: {outcome.commits ?? 0}" }}"
    for name in outcome.changed { print f"  changed: {text.printable(name)}" }
    for name in outcome.uncommitted { print f"  not committed: {text.printable(name)}" }
    if outcome.problem != null { print f"  no results: {text.printable(outcome.problem ?? "")}" }
    print f"  log: {outcome.log}"
  }
  print f"Fetch a branch with: swarm fetch {directory} ENV --into REPOSITORY"
  Ok()
}

proc show(root: Path, directory: Path, as_json: Bool) -> Result[List[Outcome], Error] {
  let swarm = load(directory)?
  let outcomes = swarm.tasks |> par-map(jobs: 4) { |task| look(root, swarm, task) }
  report(directory, swarm, outcomes, as_json)?
  Ok(outcomes)
}

proc wait_for(root: Path, directory: Path, words: options.Words) -> Result[Int, Error] {
  let began = time.now()
  let limit = (words.options.get("--timeout") ?? "0").parse_int()?
  for task in load(directory)?.tasks {
    if !has_lane(task) { continue }
    let left = limit - (time.now() - began) / 1000
    if limit > 0 and left < 1 { return Err(SwarmError.Overdue("the agents are still running")) }
    let waited = agent_run(root, ["wait", task.lane] + (if limit > 0 { ["--timeout", f"{left}"] } else { [] }))
    if waited.code == TIMED_OUT { return Err(SwarmError.Overdue(f"{task.environment} is still running")) }
  }
  let outcomes = show(root, directory, "--json" in words.options)?
  Ok(if outcomes |> all { .status == SUCCEEDED } { 0 } else { 1 })
}

proc fetch(directory: Path, name: Str, into: Str) -> Result[Int, Error] {
  let swarm = load(directory)?
  let found = [task for task in swarm.tasks if task.environment == name]
  if found.is_empty() { return Err(SwarmError.Failed(f"{directory} has no fork {name}")) }
  let repository = absolute(into)?
  let _ = environment.require_isolation(target_of(swarm, name), swarm.allow_native)?
  let head = results.fetch(target_of(swarm, name), found[0].branch, swarm.base, repository)?
  print f"{found[0].branch} is {head} in {repository}"
  Ok(0)
}

proc serve_tools(words: options.Words) -> Result[Int, Error] {
  let given = words.options
  let boxes = match given.get("--program") {
    Ok(program) => Path(program)
    Err(_) => environment.locate_boxes()?
  }
  serve.serve(named(given, boxes), "--native" in given)?
  Ok(0)
}

proc perform(root: Path, words: options.Words) -> Result[Int, Error] {
  match words.command {
    "run" => run_swarm(root, words)
    "status" => {
      let _ = show(root, absolute(words.operands[0])?, "--json" in words.options)?
      Ok(0)
    }
    "wait" => wait_for(root, absolute(words.operands[0])?, words)
    "fetch" => fetch(absolute(words.operands[0])?, words.operands[1], words.options["--into"])
    "serve" => serve_tools(words)
    else => Err(SwarmError.Failed(f"{words.command} is declared but not implemented"))
  }
}

proc start(root: Path, words: List[Str]) -> Int {
  match options.parse(words) {
    options.Help => {
      print (options.reference())
      0
    }
    options.CommandHelp(name) => {
      print (options.command_help(name))
      0
    }
    options.Version => {
      print f"swarm {VERSION} (source tree){if unix.isatty(1) { f"\n\n{options.FOOTER}" } else { "" }}"
      0
    }
    options.Misuse(problem) => {
      eprint f"swarm: {problem}"
      2
    }
    options.Perform(request) => match perform(root, request) {
      Ok(code) => code
      Err(failure) => {
        eprint f"swarm: {text.printable(failure.message)}"
        if failure is SwarmError.Overdue { TIMED_OUT } else { 1 }
      }
    }
  }
}

exit start(Path(args[0]), args[1..])
