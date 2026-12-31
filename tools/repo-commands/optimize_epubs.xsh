##! Select visible EPUBs for the existing single-book optimizer.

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
  for child in running { child.cancel(signal:, kill_after: 2s) }
  process.set_signal_action(signal, "default")
  process.kill(process.current_pid()?, signal:)
}

proc reap() -> Result[Int, Error] {
  loop {
    checkpoint()
    guard let done = process.wait_timeout(running, 100ms)? else { continue }
    running = running[0..done.index] + running[done.index + 1..]
    let code = done.status.shell_code()?
    exit 124 when code == 255
    return Ok(if code == 0 { 0 } else { 123 })
  }
}

proc main(...argv: List[Bytes]) [fs, process, env, error, io] {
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
  var status = 0
  let base = path.absolute(root)?
  unix.signal_setup(["INT", "TERM", "HUP"])
  defer { checkpoint() }
  for entry in fs.walk(base, gitignore: true, hidden: false, stat: false, ignore_names: [".rgignore"])? {
    checkpoint()
    continue unless entry.kind == "file" and book(entry.path)
    if running.len() == jobs and reap()? != 0 { status = 123 }
    checkpoint()
    let file = root / entry.path.relative_to(base)
    let plan = process.command_argv("optimize-epub", [p"optimize-epub", file], env: {IMG_MEMORY_BUDGET: budget})
    running += [spawn plan?]
  }
  while !running.is_empty() {
    if reap()? != 0 { status = 123 }
  }
  exit status
}
