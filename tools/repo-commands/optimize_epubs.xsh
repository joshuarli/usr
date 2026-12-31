##! Select visible EPUBs for the existing single-book optimizer.

use footer

const USAGE = """
usage: optimize-epubs DIRECTORY
Optimize visible EPUBs with optimize-epub. Existing outputs are skipped.
OPTIMIZE_EPUB_JOBS sets parallelism (default 4). IMG_MEMORY_BUDGET defaults
to 536870912 bytes per worker. Ctrl-C stops active workers at the next
checkpoint and exits by SIGINT (130 in a shell). A second Ctrl-C during
cleanup forces exit.

  -h, --help  show this help
  --version   show the source-tree version

Example:
  optimize-epubs books
"""

enum Outcome { Success, Failed, Stop, Killed, Missing, Denied, LaunchError }

pure book(path: Path) -> Bool {
  let raw = path.bytes()
  return false when raw.len() < 5 or raw.ends_with(b"-optimized.epub")
  (raw.slice(raw.len() - 5, raw.len()).utf8() ?? "").lower() == ".epub"
}

var running: List[ProcessHandle] = []

proc checkpoint() [process, error, io] {
  let signals = unix.take_signals()?
  return when signals.is_empty()
  let signal = signals[0]
  eprint "optimize-epubs: interrupted"
  process.set_signal_action(signal, "default")
  for child in running { child.cancel(signal:, kill_after: 2s) }
  process.kill(process.current_pid()?, signal:)
}

proc reap() -> Result[Outcome, Error] {
  loop {
    checkpoint()
    guard let done = process.wait_timeout(running, 100ms)? else { continue }
    running = running[0..done.index] + running[done.index + 1..]
    checkpoint()
    if done.status.signaled() {
      eprint f"optimize-epubs: optimizer killed by signal {done.status.signal_number()?}"
      return Ok(.Killed)
    }
    let code = done.status.shell_code()?
    return Ok(.Stop) when code == 255
    return Ok(if code == 0 { .Success } else { .Failed })
  }
}

proc main(...argv: List[Bytes]) [fs, process, env, error, io] {
  if argv.is_empty() or argv == [b"-h"] or argv == [b"--help"] { footer.help(USAGE); return }
  guard argv.len() == 1 else {
    eprint "usage: optimize-epubs DIRECTORY"
    exit 2
  }
  let root = argv[0] as Path
  if !(root.is_dir() ?? false) {
    eprint f"optimize-epubs: not a directory: {root}"
    exit 2
  }
  let option = env.get_or("OPTIMIZE_EPUB_JOBS", "")?
  let jobs = if option == "" { 4 } else { option.parse_int() ?? -1 }
  if option != "" and (!rx"^[0-9]+$".matches(option) or jobs < 0) {
    eprint f"optimize-epubs: invalid OPTIMIZE_EPUB_JOBS: {option}"
    exit 2
  }
  if jobs < 1 {
    eprint "optimize-epubs: OPTIMIZE_EPUB_JOBS must be positive"
    exit 2
  }
  let value = env.get_or("IMG_MEMORY_BUDGET", "")?
  let budget = if value == "" { "536870912" } else { value }
  unix.signal_setup(["INT", "TERM", "HUP", "QUIT"])
  defer { checkpoint() }
  let outcome = batch(root, jobs, budget)?
  exit match outcome {
    Success => 0
    Failed => 123
    Stop => 124
    Killed => 125
    Denied => 126
    Missing => 127
    LaunchError => 1
  }
}

proc batch(root: Path, jobs: Int, budget: Str) -> Result[Outcome, Error] {
  var status: Outcome = .Success
  let base = path.absolute(root)?
  defer { for child in running { child.cancel(signal: "TERM", kill_after: 2s) } }
  for entry in fs.walk(base, gitignore: true, hidden: false, stat: false, ignore_names: [".rgignore"])? {
    checkpoint()
    continue unless entry.kind == "file" and book(entry.path)
    if running.len() == jobs {
      let result = reap()?
      return Ok(result) when result != .Success and result != .Failed
      if result == .Failed { status = result }
    }
    checkpoint()
    let file = root / entry.path.relative_to(base)
    let plan = process.command_argv("optimize-epub", [p"optimize-epub", file], env: {IMG_MEMORY_BUDGET: budget})
    match spawn plan {
      Ok(child) => running += [child]
      Err(ProcessError.NotFound {message: detail}) => { eprint $detail; return Ok(.Missing) }
      Err(ProcessError.PermissionDenied {message: detail}) => { eprint $detail; return Ok(.Denied) }
      Err(failure) => { eprint f"optimize-epubs: {failure.message}"; return Ok(.LaunchError) }
    }
  }
  while !running.is_empty() {
    let result = reap()?
    return Ok(result) when result != .Success and result != .Failed
    if result == .Failed { status = result }
  }
  Ok(status)
}
