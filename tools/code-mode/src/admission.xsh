##! Start the real interactive Claude CLI in a PTY with Code Mode requested and classify its startup. No keystroke is ever sent, so no prompt reaches the model and a first-use confirmation, an account-level choice, is reported and never answered. The session ends with SIGTERM to its process group.

const ANSI = rx"""\x1b\[[0-9;?<>=]*[ -/]*[@-~]|\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)|\x1b[@-Z\\-_]"""
const WHITESPACE = rx"\s+"
const ON = "Code Mode (experimental) is on"
const RESTART = "Code Mode (experimental) will be on after you quit"
const DECLINED = "Code Mode (experimental) is off for this session"
const CONFIRM = "Yes, turn on Code Mode"
const UNAVAILABLE_PATTERN = "CodeMode\\(experimental\\)isn['’]tavailable[^⚠❯─]*"
const CURSOR_REQUEST = "\x1b[6n"
const CURSOR_REPLY = "\x1b[1;1R"
const RETAINED = 4194304
const FIRST = 1048576
const MILLIS = 1000000

## How the session's startup screen classified.
export enum State: Str {
  On = "on",
  Restart = "restart",
  Unavailable = "unavailable",
  NeedsConfirmation = "needs-confirmation",
  Declined = "declined",
  NoBanner = "no-banner",
}

## The word that names a state in reports.
export pure label(state: State) -> Str {
  match state {
    On => "on"
    Restart => "restart"
    Unavailable => "unavailable"
    NeedsConfirmation => "needs-confirmation"
    Declined => "declined"
    NoBanner => "no-banner"
  }
}

## A classified startup and the seconds it took.
export type Admission = {state: State, detail: Str, seconds: Float}

## The classification and the terminal text it came from.
export type Probed = {admission: Admission, screen: Str}

## Why a probe could not complete.
export error ProbeError = Undecodable | Stuck

proc fail(message: Str) -> Error {
  ProbeError.Stuck(message)
}

pure whole_seconds(millis: Int) -> Float {
  (millis / 10).float() / 100.0
}

## Terminal output with control sequences removed and carriage returns dropped; a character split at either end is dropped and other invalid UTF-8 is refused.
export proc text_of(raw: Bytes) -> Result[Str, Error] {
  var kept = raw
  while kept.len() > 0 and continuation(kept.byte_at(0) ?? 0) { kept = kept.slice(1, kept.len()) }
  for _ in range(4) {
    match kept.utf8() {
      Ok(decoded) => { return Ok(ANSI.replace(decoded, with: "").replace("\r", with: "")) }
      Err(_) => {
        if kept.len() == 0 { break }
        kept = kept.slice(0, kept.len() - 1)
      }
    }
  }
  Err(ProbeError.Undecodable("terminal output is not UTF-8"))
}

pure continuation(byte: Int) -> Bool {
  byte >= 128 and byte < 192
}

## The text with all whitespace removed; the TUI draws spaces with cursor moves.
export pure squeeze(text: Str) -> Str {
  WHITESPACE.replace(text, with: "")
}

## The admission the screen shows, or null while no banner has appeared.
export proc classify(screen: Str) -> Result[Admission?, Error] {
  let flat = squeeze(screen)
  if squeeze(ON) in flat { return Ok(Admission(state: .On, detail: ON, seconds: 0.0)) }
  if squeeze(RESTART) in flat { return Ok(Admission(state: .Restart, detail: RESTART, seconds: 0.0)) }
  let unavailable = regex.compile(UNAVAILABLE_PATTERN)?.find(flat)
  if unavailable.len() > 0 {
    return Ok(Admission(state: .Unavailable, detail: unavailable[0].text, seconds: 0.0))
  }
  if squeeze(CONFIRM) in flat {
    return Ok(Admission(state: .NeedsConfirmation, detail: "first-use confirmation shown; the owner must answer it", seconds: 0.0))
  }
  if squeeze(DECLINED) in flat { return Ok(Admission(state: .Declined, detail: DECLINED, seconds: 0.0)) }
  Ok(null)
}

## A process on a pseudo terminal: the master descriptor (negative once closed), the child's pid, the retained output and whether the child exited. The output kept is its first FIRST bytes, where a startup banner appears, and the most recent RETAINED bytes after them; `first_held` counts the first part and `held` the recent part, and `gap` says output between them was dropped.
export type Terminal = {master: Int, pid: Int, first: List[Bytes], first_held: Int, chunks: List[Bytes], held: Int, gap: Bool, exited: Bool}

## Milliseconds on the monotonic clock.
export proc now_millis() -> Result[Int, Error] {
  Ok(time.monotonic()? / MILLIS)
}

proc drain_events(terminal: Terminal) -> Result[Terminal, Error] {
  var exited = terminal.exited
  for event in unix.reap_child_events()? {
    if event.pid == terminal.pid { exited = true }
  }
  Ok(Terminal(master: terminal.master, pid: terminal.pid, first: terminal.first, first_held: terminal.first_held, chunks: terminal.chunks, held: terminal.held, gap: terminal.gap, exited: exited))
}

## Adds one read to the retained output of a terminal.
export proc append(terminal: Terminal, chunk: Bytes) -> Terminal {
  if terminal.first_held < FIRST and terminal.chunks.len() == 0 {
    return Terminal(master: terminal.master, pid: terminal.pid, first: terminal.first + [chunk], first_held: terminal.first_held + chunk.len(),
                    chunks: terminal.chunks, held: terminal.held, gap: terminal.gap, exited: terminal.exited)
  }
  var chunks = terminal.chunks + [chunk]
  var held = terminal.held + chunk.len()
  var gap = terminal.gap
  while held > RETAINED and chunks.len() > 1 {
    held -= chunks[0].len()
    chunks = chunks[1..]
    gap = true
  }
  Terminal(master: terminal.master, pid: terminal.pid, first: terminal.first, first_held: terminal.first_held, chunks: chunks, held: held, gap: gap, exited: terminal.exited)
}

## Reads the terminal until the monotonic clock reaches limit milliseconds, the child exits or the terminal closes; a cursor position request is answered.
export proc pump(start: Terminal, limit: Int) -> Result[Terminal, Error] {
  var terminal = drain_events(start)?
  while now_millis()? < limit and !terminal.exited and terminal.master >= 0 {
    let events = unix.poll_fd(terminal.master, ["readable"], 100)?
    if "readable" in events {
      match unix.read_fd(terminal.master, 65536) {
        Ok(chunk) => {
          if chunk.is_empty() { return Ok(terminal) }
          terminal = append(terminal, chunk)
          if bytes.from_text(CURSOR_REQUEST) in chunk {
            let _ = unix.write_fd(terminal.master, bytes.from_text(CURSOR_REPLY))?
          }
        }
        Err(_) => { return Ok(terminal) }
      }
    } else if "hangup" in events {
      return Ok(terminal)
    }
    terminal = drain_events(terminal)?
  }
  Ok(terminal)
}

## The terminal text seen so far, as text_of reads it.
export proc screen_of(terminal: Terminal) -> Result[Str, Error] {
  if terminal.gap { return Ok(text_of(bytes.concat(terminal.first))? + text_of(bytes.concat(terminal.chunks))?) }
  text_of(bytes.concat(terminal.first + terminal.chunks))
}

## Types text at the terminal.
export proc write_text(terminal: Terminal, text: Str) -> Result[Unit, Error] {
  let _ = unix.write_fd(terminal.master, bytes.from_text(text))?
  Ok()
}

proc await_exit(start: Terminal) -> Result[Terminal, Error] {
  var terminal = start
  for _ in range(600) {
    terminal = drain_events(terminal)?
    if terminal.exited { return Ok(terminal) }
    time.sleep(50ms)?
  }
  Err(fail("the process did not exit after SIGKILL"))
}

proc stop(start: Terminal) -> Result[Terminal, Error] {
  var terminal = start
  for signal in ["TERM", "KILL"] {
    terminal = drain_events(terminal)?
    if terminal.exited { break }
    let _ = process.kill_group(terminal.pid, signal)
    terminal = pump(terminal, now_millis()? + 5000)?
  }
  Ok(terminal)
}

## Ends the process with SIGTERM to its group, then SIGKILL after 5 s, keeps draining the terminal until it exits and closes the master; closing twice is harmless.
export proc finish(start: Terminal) -> Result[Terminal, Error] {
  if start.master < 0 { return Ok(start) }
  let stopped = stop(start)?
  let waited = await_exit(stopped)
  let _ = unix.close_fd(stopped.master)
  let last = waited?
  Ok(Terminal(master: -1, pid: last.pid, first: last.first, first_held: last.first_held, chunks: last.chunks, held: last.held, gap: last.gap, exited: last.exited))
}

## Starts argv on a 50 by 160 pseudo terminal in its own session with overlay added to the environment.
export proc start(argv: List[Str], cwd: Path, overlay: Map[Str]) -> Result[Terminal, Error] {
  let pty = unix.open_pty()?
  unix.set_window_size(50, 160, fd: pty.replica)?
  let command = process.command_argv(argv[0], argv, cwd: cwd, env: {key: bytes.from_text(value) for {key, value} in overlay})
  let child = unix.spawn_with_tty(command, pty.name)?
  unix.close_fd(pty.replica)?
  Ok(Terminal(master: pty.master, pid: child.pid, first: [], first_held: 0, chunks: [], held: 0, gap: false, exited: false))
}

## argv run without the CLAUDE_CODE_ and CLAUDECODE variables this process inherited.
export proc scrubbed(command: List[Str]) -> Result[List[Str], Error] {
  var argv = ["/usr/bin/env"]
  for entry in env.list()? {
    if entry.name.starts_with("CLAUDE_CODE_") or entry.name == "CLAUDECODE" { argv = argv + ["-u", entry.name] }
  }
  Ok(argv + command)
}

## Runs argv on a 50 by 160 PTY, classifies its startup within timeout_ms, then stops it; the screen is the terminal text seen.
export proc probe(argv: List[Str], cwd: Path, overlay: Map[Str], timeout_ms: Int = 45000) -> Result[Probed, Error] {
  let started = now_millis()?
  var terminal = start(argv, cwd, overlay)?
  defer { let _ = finish(terminal) }
  var found: Admission? = null
  let deadline = started + timeout_ms
  while found == null and now_millis()? < deadline and !terminal.exited {
    terminal = pump(terminal, min_of(deadline, now_millis()? + 500))?
    found = classify(screen_of(terminal)?)?
  }
  terminal = pump(terminal, now_millis()? + 1500)?
  terminal = finish(terminal)?
  let seconds = whole_seconds(now_millis()? - started)
  let screen = screen_of(terminal)?
  let result = found ?? Admission(state: .NoBanner, detail: "no Code Mode line within the timeout", seconds: 0.0)
  Ok(Probed(admission: Admission(state: result.state, detail: result.detail, seconds: seconds), screen: screen))
}

pure min_of(a: Int, b: Int) -> Int {
  if a < b { a } else { b }
}
