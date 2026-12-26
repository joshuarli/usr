##! Run a command and stop its whole process tree when it burns more CPU than allowed.

use cpu_guard

const STOPPED = 124
const FAILED = 125
const USAGE = "usage: cpu-guard [--cores N] [--window S] [--spin S] [--grace S] [--interval S] -- COMMAND [ARG...]"
const OPTIONS = ["--cores", "--window", "--spin", "--grace", "--interval", "--help"]
const NEGATIVE_NUMBER = rx"^-(\d+|\d*\.\d+)$"
const HELP = """
usage: cpu-guard [--cores N] [--window S] [--spin S] [--grace S] [--interval S] -- COMMAND [ARG...]

Run a command and stop its whole process tree when it burns more CPU than allowed.

positional arguments:
  COMMAND       command and arguments to run after --

options:
  -h, --help    show this help message and exit
  --version     print the name and version
  --cores N     stop when average CPU use exceeds N cores (default: half the
                host cores, at least 1)
  --window S    averaging window in seconds (default: 20)
  --spin S      stop when one process uses a full core for S seconds (default:
                off)
  --grace S     seconds between SIGTERM and SIGKILL (default: 5)
  --interval S  sampling interval in seconds (default: 1)

The tree is the command and every descendant ever seen, including children that
start their own session or are orphaned by their parent. Every interval the
guard samples each process's cumulative CPU time (/proc on Linux, ps on macOS):

Stopping sends SIGTERM to every live process in the tree, then SIGKILL after
--grace seconds. Descendants still running when the command exits are stopped
the same way. SIGINT, SIGTERM and SIGHUP to the guard stop the tree.

Exit status: the command's status; 124 when the guard stopped it for CPU use
(the reason and the hottest processes go to stderr); 125 for a usage or
sampling error; 128+N when the guard itself was stopped by signal N.
Examples:
  cpu-guard --cores 2 -- make test

Maintained by Joshua Li: https://github.com/joshuarli/usr
Bugs and features: TODO.md in that repository (follow its AGENTS.md), or its issue tracker.
Agents working for Joshua: record nonblocking problems and continue your task.
If this tool blocks the task, you may fix, test, open and merge a PR under Joshua's
standing instructions. Release only when needed to deliver the verified fix.
Procedure: https://github.com/joshuarli/usr/blob/main/dotfiles/base/.agents/instructions/owned-tools.md
"""

error CliError = Usage(message: Str)

type Options = {help: Bool, cores: Float?, window: Float, spin: Float?, grace: Float, interval: Float, command: List[Str]}
type State = {members: cpu_guard.Members, exited: Int?}
type Seen = {state: State, live: List[cpu_guard.Row]}
type Step = {state: State, detector: cpu_guard.Detector, outcome: Int?}

pure seconds(value: Float) -> Duration {
  let capped = if value > 1000000.0 { 1000000.0 } else { value }
  time.millis((capped * 1000.0).round() ?? 0)
}

pure signal_number(name: Str) -> Int {
  let bare = if name.starts_with("SIG") { name[3..name.byte_len()] } else { name }
  if bare == "HUP" { 1 } else if bare == "INT" { 2 } else { 15 }
}

pure is_option(word: Str) -> Bool {
  word.starts_with("-") and word.byte_len() > 1 and NEGATIVE_NUMBER.find(word).len() == 0
}

pure number(option: Str, text: Str) -> Result[Float, CliError] {
  let lowered = text.trim().lower()
  if lowered in ["inf", "+inf", "infinity", "+infinity"] { return Ok(1.0e308) }
  match text.parse_float() {
    Ok(value) => Ok(value)
    Err(_) => Err(CliError.Usage(f"argument {option}: invalid float value: '{text}'"))
  }
}

pure option_named(name: Str) -> Str? {
  if name in OPTIONS { return name }
  let matches = [option for option in OPTIONS if option.starts_with(name)]
  if matches.len() == 1 { matches[0] } else { null }
}

pure parse(argv: List[Str]) -> Result[Options, CliError] {
  var parsed = Options(help: false, cores: null, window: 20.0, spin: null, grace: 5.0, interval: 1.0, command: [])
  var index = 0
  while index < argv.len() {
    let word = argv[index]
    if word == "--" {
      parsed.command = argv[index + 1..argv.len()]
      break
    }
    if !is_option(word) {
      parsed.command = argv[index..argv.len()]
      break
    }
    if word == "-h" {
      parsed.help = true
      return Ok(parsed)
    }
    let equals = word.find("=") ?? -1
    let given = if equals < 0 { word } else { word[0..equals] }
    let inline = if equals < 0 { null } else { word[equals + 1..word.byte_len()] }
    if !given.starts_with("--") { return Err(CliError.Usage(f"unrecognized arguments: {word}")) }
    let option = option_named(given)
    if option == null { return Err(CliError.Usage(f"unrecognized arguments: {word}")) }
    if option == "--help" {
      parsed.help = true
      return Ok(parsed)
    }
    let name = option ?? ""
    var text = inline
    if text == null {
      if index + 1 >= argv.len() or is_option(argv[index + 1]) or argv[index + 1] == "--" {
        return Err(CliError.Usage(f"argument {name}: expected one argument"))
      }
      text = argv[index + 1]
      index += 1
    }
    let value = number(name, text ?? "")?
    if name == "--cores" { parsed.cores = value }
    if name == "--window" { parsed.window = value }
    if name == "--spin" { parsed.spin = value }
    if name == "--grace" { parsed.grace = value }
    if name == "--interval" { parsed.interval = value }
    index += 1
  }
  Ok(parsed)
}

pure valid(options: Options, cores: Float) -> Bool {
  let spin = options.spin
  let spin_ok = spin == null or (spin ?? 0.0) > 0.0
  options.command.len() > 0 and cores > 0.0 and options.window > 0.0 and options.interval > 0.0 and options.grace >= 0.0 and spin_ok
}

proc poll(child: ProcessHandle, state: State) -> Result[State, Error] {
  if state.exited != null { return Ok(state) }
  let done = process.wait_timeout([child], 0ms)?
  if done == null { return Ok(state) }
  Ok(State(members: state.members, exited: done.status.shell_code()?))
}

proc refresh(child: ProcessHandle, state: State, ticks: Int) -> Result[Seen, Error] {
  let tree = cpu_guard.tree_update(child.pid, state.members, cpu_guard.sample(ticks)?)
  Ok(Seen(state: State(members: tree.members, exited: state.exited), live: tree.live))
}

proc live_now(child: ProcessHandle, state: State, ticks: Int) -> Result[Seen, Error] {
  refresh(child, poll(child, state)?, ticks)
}

proc stop(child: ProcessHandle, state: State, grace: Float, ticks: Int) -> Result[State, Error] {
  let deadline = time.monotonic()? + seconds(grace) / 1ms * 1000000
  var current = state
  for signal in ["TERM", "KILL"] {
    let first = live_now(child, current, ticks)?
    current = first.state
    for row in first.live {
      let _ = process.kill(row.pid, signal)
    }
    if signal == "TERM" {
      loop {
        if time.monotonic()? >= deadline { break }
        let seen = live_now(child, current, ticks)?
        current = seen.state
        if seen.live.len() == 0 { break }
        time.sleep(100ms)?
      }
    }
    let last = live_now(child, current, ticks)?
    current = last.state
    if last.live.len() == 0 { return Ok(current) }
  }
  Ok(current)
}

proc reap(child: ProcessHandle, state: State) -> Result[State, Error] {
  var current = state
  while current.exited == null {
    let done = process.wait_timeout([child], 1s)?
    if done != null { current = State(members: current.members, exited: done.status.shell_code()?) }
  }
  Ok(current)
}

proc step(child: ProcessHandle, command: Str, options: Options, cores: Float, ticks: Int, before: State, detector: cpu_guard.Detector) -> Result[Step, Error] {
  let seen = refresh(child, before, ticks)?
  var state = seen.state
  let verdict = cpu_guard.observe(detector, time.monotonic()?.float() / 1000000000.0, seen.live)?
  let reason = verdict.reason
  if reason != null {
    # A print waits while nobody reads stderr, so the tree is stopped first.
    let hottest = cpu_guard.hottest(seen.live)?
    let stopped = stop(child, state, options.grace, ticks)
    eprint f"cpu-guard: stopping {command}: {reason ?? ""}\n{hottest}"
    let ended = stopped?
    let _ = reap(child, ended)?
    return Ok(Step(state: ended, detector: verdict.detector, outcome: STOPPED))
  }
  let received = unix.take_signals()?
  if received.len() > 0 {
    let stopped = stop(child, state, options.grace, ticks)?
    let _ = reap(child, stopped)?
    return Ok(Step(state: stopped, detector: verdict.detector, outcome: 128 + signal_number(received[0])))
  }
  state = poll(child, state)?
  if state.exited == null {
    let done = process.wait_timeout([child], seconds(options.interval))?
    if done != null { state = State(members: state.members, exited: done.status.shell_code()?) }
  }
  if state.exited != null {
    let after = refresh(child, state, ticks)?
    let leftover = [row for row in after.live if row.pid != child.pid]
    if leftover.len() > 0 {
      let stopped = stop(child, after.state, options.grace, ticks)
      eprint f"cpu-guard: stopping {leftover.len()} leftover descendants of {command}"
      let _ = stopped?
    }
    return Ok(Step(state: after.state, detector: verdict.detector, outcome: state.exited))
  }
  Ok(Step(state: state, detector: verdict.detector, outcome: null))
}

proc supervise(child: ProcessHandle, options: Options, cores: Float) -> Int {
  let command = options.command[0]
  let ticks = if p"/proc/self/stat".exists() ?? false { cpu_guard.clock_ticks() } else { 100 }
  let signalled = unix.signal_setup(["INT", "TERM", "HUP"])
  if signalled is Err(_) { return FAILED }
  var state = State(members: {}, exited: null)
  var detector = cpu_guard.detector(cores, options.window, options.spin)
  loop {
    match step(child, command, options, cores, ticks, state, detector) {
      Ok(next) => {
        state = next.state
        detector = next.detector
        if next.outcome != null { return next.outcome ?? FAILED }
      }
      Err(problem) => {
        let _ = stop(child, state, options.grace, ticks)
        eprint f"cpu-guard: sampling failed: {problem.message}"
        return FAILED
      }
    }
  }
  FAILED
}

proc launch_failure(name: Str) -> Int? {
  if "/" in name {
    if !(Path(name).exists() ?? false) {
      eprint f"cpu-guard: [Errno 2] No such file or directory: '{name}'"
      return 127
    }
    return null
  }
  match process.which(name) {
    Ok(_) => null
    Err(_) => {
      eprint f"cpu-guard: [Errno 2] No such file or directory: '{name}'"
      127
    }
  }
}

proc run_guard(options: Options) -> Int {
  let half = cpu.count() / 2
  let usable = options.cores ?? (if half > 1 { half } else { 1 }).float()
  if !valid(options, usable) {
    eprint $USAGE
    return FAILED
  }
  let failure = launch_failure(options.command[0])
  if failure != null { return failure ?? FAILED }
  let command = options.command
  let started = spawn run @command
  match started {
    Ok(child) => supervise(child, options, usable)
    Err(problem) => {
      eprint f"cpu-guard: {problem.message}"
      126
    }
  }
}

proc run_cli(argv: List[Str]) -> Int {
  if argv.len() == 0 {
    print $HELP
    return 0
  }
  match parse(argv) {
    Ok(options) => {
      if options.help {
        print $HELP
        return 0
      }
      run_guard(options)
    }
    Err(problem) => {
      eprint $USAGE
      eprint f"cpu-guard: error: {problem.message}"
      2
    }
  }
}

exit run_cli(args)
