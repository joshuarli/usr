##! Signal your own processes whose command line matches a pattern, never the caller.

const HELP = """usage: spkill [-SIGNAL | -s SIGNAL] [--list] [--wait SECONDS] [--many] PATTERN

PATTERN is an XSH regular expression (the regex-lite dialect: no lookaround or
backreferences, ASCII classes) searched in each full command line, as with
pkill -f. Unlike pkill -f, spkill never matches itself or any of its
ancestors, so `ssh host 'spkill server; ...'` and `sh -c '... spkill x'` do not
signal the shell that is running them, whose own command line contains the
pattern. Only processes with the caller's real user ID are considered.

  -SIGNAL, -s SIGNAL  signal name or number to send (default TERM): -9, -KILL, -s HUP
  --list              print matching PIDs and command lines; send nothing (a self-safe pgrep)
  --wait SECONDS      after signaling, wait up to SECONDS for every match to exit
  --many              allow more than 20 matches
  -h, --help          show this help
  --version           print the name and version

Each match is rechecked (same owner, same command line) just before it is
signaled, so a reused PID is skipped. Processes are read from the host
process table.

Ctrl-C during --wait stops waiting at once; signals already sent stay sent,
and spkill dies by SIGINT (130 in a shell).

Exit status: 0 when at least one process matched (and, with --wait, all exited);
1 when none matched; 2 for a usage error or refused pattern; 3 when --wait
timed out with matches still running.

Examples:
  spkill 'bctl-bench soak'
  spkill -9 --wait 10 'qemu-system.*stats.qcow2'
  while spkill --list 'soak --sessions 8' >/dev/null; do sleep 20; done

Maintained by Joshua Li: https://github.com/joshuarli/usr
Bugs and features: TODO.md in that repository (follow its AGENTS.md), or its issue tracker.
Agents working for Joshua: record nonblocking problems and continue your task.
If this tool blocks the task, you may fix, test, open and merge a PR under Joshua's
standing instructions. Release only when needed to deliver the verified fix.
Procedure: https://github.com/joshuarli/usr/blob/main/dotfiles/base/.agents/instructions/owned-tools.md
"""
const USAGE = "usage: spkill [-SIGNAL | -s SIGNAL] [--list] [--wait SECONDS] [--many] PATTERN"
const MAX_MATCHES = 20
const POLL = 100ms
const DIGITS = rx"^[0-9]+$"

error UsageError = Invalid

type Entry = {pid: Int, ppid: Int, uid: Int, command: Str}
type Sig = {name: Str, number: Int}
type Options = {signal: Sig, list_only: Bool, limit: Float?, many: Bool, pattern: Regex}

pure named_signals(table: List[Sig]) -> List[Sig] {
  [entry for entry in table if entry.number != 0 and entry.name != "EXIT"]
}

pure parse_signal(text: Str, table: List[Sig]) -> Result[Sig, Error] {
  let known = named_signals(table)
  if DIGITS.matches(text) {
    let number = text.parse_int() ?? 0
    for entry in known {
      return Ok(entry) when entry.number == number
    }
    return Err(UsageError.Invalid(f"unknown signal: {text}"))
  }
  let name = text.upper()
  let short = if name.starts_with("SIG") { name[3..] } else { name }
  for entry in known {
    return Ok(entry) when entry.name == short
  }
  Err(UsageError.Invalid(f"unknown signal: {text}"))
}

pure parse_wait(value: Str) -> Result[Float, Error] {
  guard let seconds = value.parse_float() else {
    return Err(UsageError.Invalid(f"--wait needs a number of seconds, not {value}"))
  }
  if seconds != seconds or seconds > 1.0e12 {
    return Err(UsageError.Invalid(f"--wait needs a number of seconds, not {value}"))
  }
  if seconds < 0.0 { return Err(UsageError.Invalid("--wait needs a non-negative number of seconds")) }
  Ok(seconds)
}

pure parse_args(argv: List[Str], table: List[Sig]) -> Result[Options, Error] {
  var signal = parse_signal("TERM", table)?
  var list_only = false
  var limit: Float? = null
  var many = false
  var rest: List[Str] = []
  var index = 0
  while index < argv.len() {
    let arg = argv[index]
    if arg == "--" {
      rest += argv[index + 1..]
      break
    }
    if arg == "--list" {
      list_only = true
    } else if arg == "--many" {
      many = true
    } else if arg == "-s" or arg == "--wait" {
      if index + 1 >= argv.len() { return Err(UsageError.Invalid(f"{arg} needs a value")) }
      let value = argv[index + 1]
      index += 1
      if arg == "-s" { signal = parse_signal(value, table)? } else { limit = parse_wait(value)? }
    } else if arg.starts_with("-") and arg.byte_len() > 1 and rest.len() == 0 {
      signal = parse_signal(arg[1..], table)?
    } else {
      rest += [arg]
    }
    index += 1
  }
  if rest.len() != 1 { return Err(UsageError.Invalid("expected exactly one PATTERN")) }
  if rest[0].trim() == "" { return Err(UsageError.Invalid("refusing an empty pattern, which would match every process")) }
  let pattern = match regex.compile(rest[0]) {
    Ok(compiled) => compiled
    Err(failure) => { return Err(UsageError.Invalid(f"invalid pattern: {failure.message}")) }
  }
  if pattern.matches("") { return Err(UsageError.Invalid("refusing a pattern that matches an empty command line")) }
  Ok(Options(signal: signal, list_only: list_only, limit: limit, many: many, pattern: pattern))
}

proc snapshot() -> Result[Map[Entry], Error] {
  var table: Map[Entry] = {}
  for row in process.list()? {
    table[f"{row.pid}"] = Entry(pid: row.pid, ppid: row.parent_pid, uid: row.uid, command: row.argv.trim())
  }
  Ok(table)
}

pure ancestors(table: Map[Entry], start: Int) -> List[Int] {
  var seen = [start]
  var pid = start
  while f"{pid}" in table {
    let parent = (table.get(f"{pid}") ?? Entry(pid: 0, ppid: 0, uid: 0, command: "")).ppid
    if parent in seen or parent <= 0 { break }
    pid = parent
    seen += [pid]
  }
  seen
}

proc matches(table: Map[Entry], options: Options) -> Result[List[Entry], Error] {
  let excluded = ancestors(table, process.current_pid()?)
  let uid = user.current()?.uid
  let rows = [row for {key: _, value: row} in table if row.pid not in excluded and row.uid == uid and row.command != "" and options.pattern.matches(row.command)]
  Ok(rows |> sort-by .pid)
}

proc still_same(target: Entry) -> Result[Bool, Error] {
  let table = snapshot()?
  guard let current = table.get(f"{target.pid}") else { return Ok(false) }
  Ok(current.uid == target.uid and current.command == target.command)
}

proc wait_for(signaled: List[Entry], seconds: Float) -> Result[Int, Error] {
  let deadline = time.monotonic()? + (seconds * 1.0e9).round()?
  loop {
    var alive: List[Entry] = []
    for target in signaled {
      if still_same(target)? { alive += [target] }
    }
    return Ok(0) when alive.len() == 0
    if time.monotonic()? >= deadline {
      let shown = seconds.format_number("g")?
      for target in alive { eprint f"spkill: still running after {shown} s: {target.pid} {target.command}" }
      return Ok(3)
    }
    time.sleep(POLL)?
  }
}

proc interrupted_wait(signaled: List[Entry], seconds: Float) -> Result[Int, Error] {
  errdefer {
    eprint "spkill: interrupted; signals already sent stay sent"
    io.flush_stderr()?
    process.set_signal_action("INT", "default")?
    process.kill(process.current_pid()?, "INT")?
  }
  wait_for(signaled, seconds)
}

proc deliver(found: List[Entry], options: Options) -> Result[List[Entry], Error] {
  var signaled: List[Entry] = []
  for target in found {
    if !still_same(target)? { continue }
    match process.kill(target.pid, options.signal.name) {
      Ok(_) => {}
      Err(is PermissionDenied) => {
        eprint f"spkill: {target.pid}: permission denied"
        continue
      }
      Err(_) => { continue }
    }
    signaled += [target]
    eprint f"spkill: sent SIG{options.signal.name} to {target.pid} {target.command}"
    io.flush_stderr()?
  }
  Ok(signaled)
}

proc usage_error(message: Str) -> Int {
  eprint f"spkill: {message}"
  eprint $USAGE
  2
}

proc run_cli(argv: List[Str]) -> Result[Int, Error] {
  if argv.len() == 0 or argv[0] == "-h" or argv[0] == "--help" {
    io.write_stdout(HELP)?
    return Ok(0)
  }
  let options = match parse_args(argv, process.signals()) {
    Ok(parsed) => parsed
    Err(UsageError.Invalid {message: message}) => { return Ok(usage_error(message)) }
    Err(failure) => { return Err(failure) }
  }
  let found = matches(snapshot()?, options)?
  return Ok(1) when found.len() == 0
  if found.len() > MAX_MATCHES and !options.many {
    eprint f"spkill: {found.len()} processes match; refusing more than {MAX_MATCHES} without --many"
    for target in found { eprint f"{target.pid} {target.command}" }
    return Ok(2)
  }
  if options.list_only {
    for target in found { print f"{target.pid} {target.command}" }
    return Ok(0)
  }
  let signaled = deliver(found, options)?
  return Ok(1) when signaled.len() == 0
  guard let seconds = options.limit else { return Ok(0) }
  interrupted_wait(signaled, seconds)
}

match run_cli(args) {
  Ok(code) => { exit code }
  Err(failure) => {
    eprint f"spkill: {failure.message}"
    exit 1
  }
}
