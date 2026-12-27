##! Run a command on CPUs reserved from one host-wide budget, without leaking its process tree.

const ROOT_USAGE = """
usage: cpu-slot [-h] {run,status} ...
"""
const RUN_USAGE = """
usage: cpu-slot run [-h] --cpus CPUS [--timeout TIMEOUT] [--grace GRACE]
                    [--name NAME] [--reserve RESERVE]
                    ...
"""
const STATUS_USAGE = """
usage: cpu-slot status [-h] [--json] [--reserve RESERVE]
"""
const ROOT_HELP = """
usage: cpu-slot [-h] {run,status} ...

Run a command on CPUs reserved from one host-wide budget, without leaking its process tree.

positional arguments:
  {run,status}
    run         run a command on reserved CPUs
    status      show which pool CPUs are held

options:
  -h, --help    show this help message and exit
  --version     print the name and version

Examples:
  cpu-slot run --cpus 4 -- lake build
  cpu-slot run --cpus 8 --timeout 30m -- sh -c 'docker run --cpuset-cpus="$CPU_SLOT_CPUS" image cmd'
  cpu-slot status

Maintained by Joshua Li: https://github.com/joshuarli/usr
Bugs and features: TODO.md in that repository (follow its AGENTS.md), or its issue tracker.
Agents working for Joshua: record nonblocking problems and continue your task.
If this tool blocks the task, you may fix, test, open and merge a PR under Joshua's
standing instructions. Release only when needed to deliver the verified fix.
Procedure: https://github.com/joshuarli/usr/blob/main/dotfiles/base/.agents/instructions/owned-tools.md
"""
const RUN_HELP = """
usage: cpu-slot run [-h] --cpus CPUS [--timeout TIMEOUT] [--grace GRACE]
                    [--name NAME] [--reserve RESERVE]
                    ...

positional arguments:
  command            command after --

options:
  -h, --help         show this help message and exit
  --cpus CPUS        number of CPUs to reserve
  --timeout TIMEOUT  end the process group after this long (s, m or h)
  --grace GRACE      wait between SIGTERM and SIGKILL (default 10s)
  --name NAME        label shown by status (default: the command name)
  --reserve RESERVE  CPUs kept out of the pool (default CPU_SLOT_RESERVE or 8)
"""
const STATUS_HELP = """
usage: cpu-slot status [-h] [--json] [--reserve RESERVE]

options:
  -h, --help         show this help message and exit
  --json             print JSON
  --reserve RESERVE  CPUs kept out of the pool (default CPU_SLOT_RESERVE or 8)
"""
const RUN_OPTIONS = ["--cpus", "--timeout", "--grace", "--name", "--reserve", "--help"]
const STATUS_OPTIONS = ["--json", "--reserve", "--help"]
const NEGATIVE_NUMBER = rx"^-(\d+|\d*\.\d+)$"
const DURATION = rx"^(\d+(?:\.\d+)?)([smh]?)$"
const POLL = 50ms

error SlotError = Usage(message: Str) | Failed(message: Str) | Interrupted(signal: Int)
error CliError = Root(message: Str) | Run(message: Str) | Status(message: Str)

type Options = {sub: Str, help: Bool, cpus: Int?, timeout: Float?, grace: Float, name: Str?, reserve: Int?, json: Bool, command: List[Str], extras: List[Str]}
type Held = {cpu: Int, lock: FsLock}
type Outcome = {code: Int, exited: Bool}

pure signal_number(name: Str) -> Int {
  let bare = if name.starts_with("SIG") { name[3..name.byte_len()] } else { name }
  if bare == "HUP" { 1 } else if bare == "INT" { 2 } else { 15 }
}

pure is_option(word: Str, names: List[Str]) -> Bool {
  if !word.starts_with("-") or word.byte_len() < 2 { return false }
  if NEGATIVE_NUMBER.find(word).len() > 0 { return false }
  if word == "-h" { return true }
  if " " in word { return false }
  true
}

pure option_named(name: Str, names: List[Str]) -> Str? {
  if name in names { return name }
  if !name.starts_with("--") or name.byte_len() < 3 { return null }
  let matches = [option for option in names if option.starts_with(name)]
  if matches.len() == 1 { matches[0] } else { null }
}

pure bad(scope: Str, message: Str) -> CliError {
  if scope == "run" { CliError.Run(message) } else if scope == "status" { CliError.Status(message) } else { CliError.Root(message) }
}

pure whole(scope: Str, option: Str, text: Str) -> Result[Int, CliError] {
  let failure = bad(scope, f"argument {option}: expected a whole number, got '{text}'")
  match text.trim().parse_int() {
    Ok(value) => if value >= 0 { Ok(value) } else { Err(failure) }
    Err(_) => Err(failure)
  }
}

pure duration(scope: Str, option: Str, text: Str) -> Result[Float, CliError] {
  let trimmed = text.trim()
  if DURATION.find(trimmed).len() == 0 {
    return Err(bad(scope, f"argument {option}: invalid duration '{text}': use a number with an optional s, m or h suffix"))
  }
  let parts = DURATION.captures(trimmed)
  let scale = if parts[2] == "m" { 60.0 } else if parts[2] == "h" { 3600.0 } else { 1.0 }
  match parts[1].parse_float() {
    Ok(value) => Ok(value * scale)
    Err(_) => Err(bad(scope, f"argument {option}: invalid duration '{text}': use a number with an optional s, m or h suffix"))
  }
}

pure parse_sub(sub: Str, argv: List[Str], seen: List[Str]) -> Result[Options, CliError] {
  let names = if sub == "run" { RUN_OPTIONS } else { STATUS_OPTIONS }
  var parsed = Options(sub: sub, help: false, cpus: null, timeout: null, grace: 10.0, name: null, reserve: null, json: false, command: [], extras: seen)
  var index = 0
  while index < argv.len() {
    let word = argv[index]
    if word == "--" {
      if sub == "run" { parsed.command = argv[index..argv.len()] } else { parsed.extras += argv[index + 1..argv.len()] }
      break
    }
    if !is_option(word, names) {
      if sub == "run" {
        parsed.command = argv[index..argv.len()]
        break
      }
      parsed.extras += [word]
      index += 1
      continue
    }
    let equals = word.find("=") ?? -1
    let given = if equals < 0 or !word.starts_with("--") { word } else { word[0..equals] }
    let inline = if equals < 0 or !word.starts_with("--") { null } else { word[equals + 1..word.byte_len()] }
    let option = if given == "-h" { "--help" } else { option_named(given, names) ?? "" }
    if option == "" {
      parsed.extras += [word]
      index += 1
      continue
    }
    if option == "--help" {
      parsed.help = true
      return Ok(parsed)
    }
    if option == "--json" {
      if inline != null { return Err(bad(sub, f"argument --json: ignored explicit argument '{inline ?? ""}'")) }
      parsed.json = true
      index += 1
      continue
    }
    var text = inline
    if text == null {
      if index + 1 >= argv.len() or is_option(argv[index + 1], names) or argv[index + 1] == "--" {
        return Err(bad(sub, f"argument {option}: expected one argument"))
      }
      text = argv[index + 1]
      index += 1
    }
    let value = text ?? ""
    if option == "--cpus" { parsed.cpus = whole(sub, option, value)? }
    if option == "--reserve" { parsed.reserve = whole(sub, option, value)? }
    if option == "--timeout" { parsed.timeout = duration(sub, option, value)? }
    if option == "--grace" { parsed.grace = duration(sub, option, value)? }
    if option == "--name" { parsed.name = value }
    index += 1
  }
  if sub == "run" and parsed.cpus == null { return Err(bad("run", "the following arguments are required: --cpus")) }
  if sub == "run" and parsed.command.len() > 0 and parsed.command[0] == "--" { parsed.command = parsed.command[1..parsed.command.len()] }
  Ok(parsed)
}

pure parse(argv: List[Str]) -> Result[Options, CliError] {
  var seen: List[Str] = []
  var index = 0
  while index < argv.len() {
    let word = argv[index]
    if is_option(word, ["--help"]) {
      if word == "-h" or option_named(word, ["--help"]) != null {
        return Ok(Options(sub: "", help: true, cpus: null, timeout: null, grace: 10.0, name: null, reserve: null, json: false, command: [], extras: []))
      }
      seen += [word]
      index += 1
      continue
    }
    if word != "run" and word != "status" {
      return Err(bad("", f"argument {{run,status}}: invalid choice: '{word}' (choose from 'run', 'status')"))
    }
    let parsed = parse_sub(word, argv[index + 1..argv.len()], seen)?
    if parsed.help { return Ok(parsed) }
    if parsed.extras.len() > 0 { return Err(bad("", f"unrecognized arguments: {parsed.extras.join(" ")}")) }
    return Ok(parsed)
  }
  if seen.len() > 0 { return Err(bad("", f"unrecognized arguments: {seen.join(" ")}")) }
  Err(bad("", "the following arguments are required: action"))
}

pure parse_count(text: Str) -> Result[Int, Error] {
  match text.trim().parse_int() {
    Ok(value) => Ok(value)
    Err(_) => Err(SlotError.Usage(f"invalid literal for int() with base 10: '{text}'"))
  }
}

proc online_cpus() -> Int {
  let listing = p"/sys/devices/system/cpu/online".read_text() ?? ""
  var total = 0
  for part in listing.trim().split(",") {
    let ends = part.split("-")
    if ends.len() == 2 {
      total += (ends[1].parse_int() ?? 0) - (ends[0].parse_int() ?? 0) + 1
    } else if part != "" {
      total += 1
    }
  }
  if total > 0 { total } else { cpu.count() }
}

proc pool(reserve: Int?) -> Result[List[Int], Error] {
  let configured = env.get("CPU_SLOT_TOTAL") ?? ""
  let total = if configured != "" { parse_count(configured)? } else { online_cpus() }
  var kept = 0
  if reserve != null {
    kept = reserve ?? 0
  } else {
    let from_env = env.get("CPU_SLOT_RESERVE") ?? "8"
    kept = parse_count(from_env)?
  }
  let first = if kept < total { kept } else { total }
  Ok([core for core in range(first, total)])
}

proc state_dir() -> Result[Path, Error] {
  let configured = env.get("XDG_STATE_HOME") ?? ""
  let base = if configured != "" { configured } else { f"{user.current()?.home.display()}/.local/state" }
  Ok(fp"{base}/cpu-slot")
}

proc lock_path(core: Int) -> Result[Path, Error] {
  Ok(fp"{state_dir()?}/cpu-{core}.lock")
}

proc meta_path(core: Int) -> Result[Path, Error] {
  Ok(fp"{state_dir()?}/cpu-{core}.json")
}

pure contended(problem: Error) -> Bool {
  "temporarily unavailable" in problem.message
}

proc try_lock(target: Path) -> Result[FsLock?, Error] {
  if !target.exists()? { target.write("", mode: 0o600)? }
  match fs.lock(target, nonblocking: true) {
    Ok(lock) => Ok(lock)
    Err(problem) => if contended(problem) { Ok(null) } else { Err(problem) }
  }
}

proc pending_signal() -> Result[Int?, Error] {
  let pending = unix.take_signals()?
  for name in pending {
    let bare = if name.starts_with("SIG") { name[3..name.byte_len()] } else { name }
    if bare != "TTOU" { return Ok(signal_number(name)) }
  }
  Ok(null)
}

proc sleep_checked(total: Duration) -> Result[Unit, Error] {
  var waited = 0ms
  while waited < total {
    let got = pending_signal()?
    if got != null { return Err(SlotError.Interrupted(got ?? 15)) }
    time.sleep(POLL)?
    waited = waited + POLL
  }
  Ok()
}

proc scan(candidates: List[Int], cpus: Int, label: Str) -> Result[List[Held], Error] {
  var gate: FsLock? = null
  let gate_path = fp"{state_dir()?}/scan.lock"
  while gate == null {
    gate = try_lock(gate_path)?
    if gate == null { sleep_checked(5ms)? }
  }
  var held: List[Held] = []
  for core in candidates {
    let lock = try_lock(lock_path(core)?)?
    if lock != null {
      held += [Held(cpu: core, lock: lock)]
      if held.len() == cpus {
        let record = {pid: process.current_pid()?, label: label, since: time.now().float() / 1000.0, cpus: [entry.cpu for entry in held]}
        for granted in held {
          meta_path(granted.cpu)?.write(json.encode(record)? + "\n")?
        }
        return Ok(held)
      }
    }
  }
  for entry in held { fs.unlock(entry.lock)? }
  Ok([])
}

proc acquire(cpus: Int, reserve: Int?, label: Str) -> Result[List[Held], Error] {
  let candidates = pool(reserve)?
  if cpus < 1 { return Err(SlotError.Usage("--cpus must be at least 1")) }
  if cpus > candidates.len() { return Err(SlotError.Usage(f"--cpus {cpus} exceeds the pool of {candidates.len()} CPUs")) }
  state_dir()?.mkdir(parents: true)?
  var delay = 100
  loop {
    let got = scan(candidates, cpus, label)?
    if got.len() > 0 { return Ok(got) }
    sleep_checked(time.millis(delay))?
    delay = if delay * 2 < 2000 { delay * 2 } else { 2000 }
  }
  Ok([])
}

proc release(held: List[Held]) -> Result[Unit, Error] {
  for entry in held {
    let _ = meta_path(entry.cpu)?.remove()
    fs.unlock(entry.lock)?
  }
  Ok()
}

proc group_alive(pgid: Int) -> Bool {
  match process.kill_group(pgid, "0") {
    Ok(_) => true
    Err(is PermissionDenied) => true
    else => false
  }
}

proc signal_group(pgid: Int, name: Str) {
  let _ = process.kill_group(pgid, name)
}

proc reap(child: ProcessHandle, exited: Bool) -> Result[Bool, Error] {
  if exited { return Ok(true) }
  Ok(process.wait_timeout([child], 0ms)? != null)
}

proc end_group(child: ProcessHandle, was_exited: Bool, grace: Float) -> Result[Unit, Error] {
  let pgid = child.pid
  var exited = reap(child, was_exited)?
  if !exited or group_alive(pgid) {
    signal_group(pgid, "TERM")
    let deadline = time.monotonic()? + (grace * 1000000000.0).round()? 
    while time.monotonic()? < deadline {
      exited = reap(child, exited)?
      if !group_alive(pgid) { break }
      time.sleep(POLL)?
    }
  }
  loop {
    exited = reap(child, exited)?
    if !group_alive(pgid) { return Ok() }
    signal_group(pgid, "KILL")
    time.sleep(POLL)?
  }
  Ok()
}

pure shown(value: Float) -> Str {
  let whole = value.round() ?? 0
  if whole.float() == value and value < 1000000.0 { f"{whole}" } else { f"{value}" }
}

proc watch(child: ProcessHandle, options: Options, label: Str) -> Result[Outcome, Error] {
  let deadline = if options.timeout == null { null } else { time.monotonic()? + ((options.timeout ?? 0.0) * 1000000000.0).round()? }
  loop {
    let done = process.wait_timeout([child], POLL)?
    if done != null { return Ok(Outcome(code: done.status.shell_code()?, exited: true)) }
    let got = pending_signal()?
    if got != null { return Ok(Outcome(code: 128 + (got ?? 15), exited: false)) }
    if deadline != null and time.monotonic()? >= (deadline ?? 0) {
      eprint f"cpu-slot: {label} timed out after {shown(options.timeout ?? 0.0)}s; ending its process group"
      return Ok(Outcome(code: 124, exited: false))
    }
  }
  Ok(Outcome(code: 1, exited: false))
}

proc missing(name: Str) -> Bool {
  if "/" in name { return !(Path(name).exists() ?? false) }
  process.which(name) is Err(_)
}

# The child leads its own process group, so it starts in the background and any terminal read
# stops it with SIGTTIN. Hand it the terminal: stop it before it can run, make its group the
# foreground group, then continue it. Returns the previous foreground group for restore, or
# null when stdin is not a terminal or the handoff failed (the child then runs backgrounded,
# as it did before terminal handoff existed).
proc hand_over(child: ProcessHandle) -> Result[Int?, Error] {
  var original: Int? = null
  match unix.foreground_group() {
    Ok(pgid) => original = pgid
    Err(_) => return Ok(null)
  }
  match process.kill(child.pid, "STOP") {
    Ok(_) => {}
    Err(_) => {}
  }
  let handed = unix.set_foreground_group(child.pid)
  match process.kill(child.pid, "CONT") {
    Ok(_) => {}
    Err(_) => {}
  }
  match handed {
    Ok(_) => Ok(original)
    Err(_) => Ok(null)
  }
}

# Restoring makes this process a background group, so the kernel sends it SIGTTOU; TTOU is
# captured by signal_setup and filtered by pending_signal, so the tcsetpgrp still happens.
proc restore_terminal(original: Int?) {
  if let pgid = original {
    match unix.set_foreground_group(pgid) {
      Ok(_) => {}
      Err(_) => {}
    }
  }
}

proc launch(options: Options, held: List[Held], label: Str) -> Result[Int, Error] {
  let name = options.command[0]
  if missing(name) {
    eprint f"cpu-slot: cannot run {name}: No such file or directory"
    return Ok(127)
  }
  let cpus = [entry.cpu for entry in held]
  let listed = [f"{core}" for core in cpus].join(",")
  let count = f"{cpus.len()}"
  let command = options.command
  let original = process.affinity(0)?
  process.set_affinity(0, cpus)?
  let started = spawn run CPU_SLOT_CPUS=(listed) CPU_SLOT_COUNT=(count) @command
  process.set_affinity(0, original)?
  match started {
    Ok(child) => {
      let original_fg = hand_over(child)?
      let outcome = watch(child, options, label)
      let done = match outcome {
        Ok(seen) => seen
        Err(_) => Outcome(code: 1, exited: false)
      }
      restore_terminal(original_fg)
      end_group(child, done.exited, options.grace)?
      Ok(done.code)
    }
    Err(problem) => {
      eprint f"cpu-slot: cannot run {name}: {problem.message}"
      Ok(126)
    }
  }
}

proc run_job(options: Options) -> Result[Int, Error] {
  if options.command.len() == 0 { return Err(SlotError.Usage("expected a command after --")) }
  if system.uname()?.sysname != "Linux" { return Err(SlotError.Usage("cpu-slot needs Linux sched_setaffinity")) }
  let label = options.name ?? Path(options.command[0]).name()
  unix.signal_setup(["INT", "TERM", "HUP", "TTOU"])?
  match acquire(options.cpus ?? 0, options.reserve, label) {
    Ok(held) => {
      let result = launch(options, held, label)
      release(held)?
      result
    }
    Err(SlotError.Interrupted {signal}) => Ok(128 + signal)
    Err(problem) => Err(problem)
  }
}

proc text_of(value: Any) -> Str {
  match value.require(Str) {
    Ok(text) => text
    else => match value.require(Int) {
      Ok(number) => f"{number}"
      else => match value.require(Float) {
        Ok(number) => f"{number}"
        else => "None"
      }
    }
  }
}

type Meta = {pid: Any, label: Any, since: Any}
type Row = {cpu: Int, held: Bool, meta: Meta?}
type Idle = {cpu: Int, held: Bool}
type Busy = {cpu: Int, held: Bool, pid: Any, label: Any, since: Any}

proc holder_line(row: Row) -> Result[Str, Error] {
  var pid = "?"
  var label = "?"
  var since = "unknown"
  let meta = row.meta
  if meta != null {
    let known = meta ?? Meta(pid: null, label: null, since: null)
    pid = text_of(known.pid)
    label = text_of(known.label)
    let stamp = known.since.require(Float) ?? 0.0
    if stamp != 0.0 { since = time.format((stamp * 1000000000.0).round()?, "%Y-%m-%d %H:%M:%S")? }
  }
  Ok(f"cpu {row.cpu}: pid {pid} {label} since {since}")
}

proc inspect(core: Int) -> Result[Row, Error] {
  let target = lock_path(core)?
  if !target.exists()? { return Ok(Row(cpu: core, held: false, meta: null)) }
  match fs.lock(target, nonblocking: true) {
    Ok(lock) => {
      fs.unlock(lock)?
      Ok(Row(cpu: core, held: false, meta: null))
    }
    Err(problem) => {
      if !contended(problem) { return Err(problem) }
      match meta_path(core)?.read_text() {
        Ok(text) => match json.decode(text) {
          Ok(record) => Ok(Row(cpu: core, held: true, meta: Meta(pid: json.get(record, ["pid"], null), label: json.get(record, ["label"], null), since: json.get(record, ["since"], null))))
          Err(_) => Ok(Row(cpu: core, held: true, meta: null))
        }
        Err(_) => Ok(Row(cpu: core, held: true, meta: null))
      }
    }
  }
}

proc report(options: Options) -> Result[Int, Error] {
  var rows: List[Row] = []
  for core in pool(options.reserve)? {
    rows += [inspect(core)?]
  }
  if options.json {
    var entries: List[Any] = []
    for row in rows {
      let meta = row.meta
      if meta == null {
        entries += [Idle(cpu: row.cpu, held: row.held)]
      } else {
        let known = meta ?? Meta(pid: null, label: null, since: null)
        entries += [Busy(cpu: row.cpu, held: row.held, pid: known.pid, label: known.label, since: known.since)]
      }
    }
    print json.encode({pool: [row.cpu for row in rows], cpus: entries}, pretty: true)?
    return Ok(0)
  }
  let busy = [row for row in rows if row.held]
  print f"pool: {rows.len()} CPUs, {busy.len()} held"
  for row in busy {
    print holder_line(row)?
  }
  Ok(0)
}

proc dispatch(options: Options) -> Int {
  let result = if options.sub == "run" { run_job(options) } else { report(options) }
  match result {
    Ok(code) => code
    Err(SlotError.Usage {message}) => {
      eprint f"cpu-slot: {message}"
      2
    }
    Err(problem) => {
      eprint f"cpu-slot: {problem.message}"
      2
    }
  }
}

proc usage_error(usage: Str, program: Str, message: Str) -> Int {
  eprint $usage
  eprint f"{program}: error: {message}"
  2
}

proc run_cli(argv: List[Str]) -> Int {
  if argv.len() == 0 {
    print $ROOT_HELP
    return 0
  }
  match parse(argv) {
    Ok(options) => {
      if options.help {
        let text = if options.sub == "run" { RUN_HELP } else if options.sub == "status" { STATUS_HELP } else { ROOT_HELP }
        print $text
        return 0
      }
      dispatch(options)
    }
    Err(CliError.Run {message}) => usage_error(RUN_USAGE, "cpu-slot run", message)
    Err(CliError.Status {message}) => usage_error(STATUS_USAGE, "cpu-slot status", message)
    Err(failure) => usage_error(ROOT_USAGE, "cpu-slot", failure.message)
  }
}

exit run_cli(args)
