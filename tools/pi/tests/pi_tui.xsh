##! Drives Pi's real terminal editor, native worker and session lifecycle offline through a pseudo terminal, with a fixture transport that never reaches the network.

use pi_api_profile
use xsh_test

const KEY = "sk-fixture-tui-only"
const MODEL = "gpt-6.2-sol"
const EFFORT = "medium"
const WAIT_MILLIS = 90000
const MILLIS = 1000000
const SPAWN_KEY = "exec 3<\"$1\"; : > \"$2\"; shift 2; exec \"$@\""
const PROMPT = "Delegate a fixture task\r"
const EOT = "\x04"

## Which TUI journey to drive: the whole session lifecycle, an interrupt during a request, or a cold start that only checks request authorization.
export enum Mode: Str {
  Session = "session",
  Interrupt = "interrupt",
  ColdStart = "cold-start",
}

type Pty = {master: Int, replica: Int, pid: Int, chunks: List[Bytes], status: Status?}

type Trace = {path: Path, events: List[Map[Any]]}

enum Awaiting: Str {
  Event = "event",
  Output = "output",
  Exited = "exited",
  Requests = "requests",
}

proc now_millis() -> Result[Int, Error] {
  Ok(time.monotonic()? / MILLIS)
}

proc output_of(term: Pty) -> Bytes {
  bytes.concat(term.chunks)
}

proc tail_of(term: Pty) -> Str {
  let all = output_of(term)
  let from = if all.len() > 5000 { all.len() - 5000 } else { 0 }
  all.slice(from, all.len()).utf8() ?? "(output is not UTF-8)"
}

proc exited(term: Pty) -> Bool {
  term.status != null
}

proc pump(start: Pty) -> Result[Pty, Error] {
  var chunks = start.chunks
  var status = start.status
  let events = unix.poll_fd(start.master, ["readable"], 50)?
  if "readable" in events {
    match unix.read_fd(start.master, 65536) {
      Ok(chunk) => { chunks = chunks + [chunk] }
      Err(_) => {}
    }
  }
  for event in unix.reap_child_events()? {
    if event.pid == start.pid { status = event.status }
  }
  Ok(Pty(master: start.master, replica: start.replica, pid: start.pid, chunks: chunks, status: status))
}

proc read_trace(location: Path) -> Result[List[Map[Any]], Error] {
  var events: List[Map[Any]] = []
  if !location.exists()? { return Ok(events) }
  for line in location.read_text()?.lines() {
    if line.is_empty() { continue }
    events = events + [json.decode(line)?.require(Map[Any])?]
  }
  Ok(events)
}

proc field_text(event: Map[Any], key: Str) -> Str {
  let value: Any = event.get(key) ?? null
  value.require(Str) ?? ""
}

proc field_int(event: Map[Any], key: Str) -> Int {
  let value: Any = event.get(key) ?? null
  value.require(Int) ?? 0
}

proc field_flag(event: Map[Any], key: Str) -> Bool {
  let value: Any = event.get(key) ?? false
  value.require(Bool) ?? false
}

proc has_event(events: List[Map[Any]], kind: Str, requests: Int) -> Bool {
  for event in events {
    if field_text(event, "type") == kind and field_int(event, "requests") >= requests { return true }
  }
  false
}

proc satisfied(term: Pty, events: List[Map[Any]], kind: Awaiting, subject: Str, requests: Int) -> Bool {
  match kind {
    Event => has_event(events, subject, requests)
    Output => bytes.from_text(subject) in output_of(term)
    Exited => exited(term)
    Requests => {
      var unauthorized = false
      for event in events {
        if !field_flag(event, "auth") { unauthorized = true }
      }
      events.len() >= requests or unauthorized
    }
  }
}

proc wants_exit(kind: Awaiting) -> Bool {
  match kind {
    Exited => true
    else => false
  }
}

proc wait_for(start: Pty, trace: Path, kind: Awaiting, subject: Str, requests: Int, label: Str) -> Result[Pty, Error] {
  var term = start
  let deadline = now_millis()? + WAIT_MILLIS
  while now_millis()? < deadline {
    term = pump(term)?
    if satisfied(term, read_trace(trace)?, kind, subject, requests) { return Ok(term) }
    if exited(term) and !wants_exit(kind) { break }
  }
  Err(xsh_test.TestError.Failed(f"Timed out waiting for {label}; exited={exited(term)}\n{tail_of(term)}"))
}

proc settled(term: Pty, trace: Path, count: Int) -> Result[Pty, Error] {
  wait_for(term, trace, .Event, "settled", count, f"settled request {count}")
}

proc type_text(term: Pty, text: Str) -> Result[Unit, Error] {
  let _ = unix.write_fd(term.master, bytes.from_text(text))?
  Ok()
}

proc exit_code_of(term: Pty) -> Int {
  if let status = term.status {
    if status.signaled() { return 0 - (status.signal_number() ?? 0) }
    return status.exit_code() ?? -1
  }
  -1
}

proc terminal_restored(term: Pty, before: Any, message: Str) -> Result[Unit, Error] {
  let after: Any = unix.tty_attrs(term.master)?
  xsh_test.expect(json.encode(after)? == json.encode(before)?, message)
}

proc terminal_changed(term: Pty, before: Any) -> Result[Unit, Error] {
  let during: Any = unix.tty_attrs(term.master)?
  xsh_test.expect(json.encode(during)? != json.encode(before)?, "the terminal modes never changed, so the restoration check proves nothing")
}

proc no_credential_echoed(term: Pty) -> Result[Unit, Error] {
  xsh_test.expect(!(bytes.from_text(KEY) in output_of(term)), "credential appeared in terminal output")
}

proc write_key(fifo: Path, ready: Path) -> Result[Unit, Error] {
  for _ in range(200) {
    match unix.open_fd(fifo, write: true, nonblock: true) {
      Ok(sink) => {
        let written = unix.write_fd(sink, bytes.from_text(KEY))
        var opened = false
        for _ in range(200) {
          if ready.exists()? {
            opened = true
            break
          }
          time.sleep(50ms)?
        }
        let _ = unix.close_fd(sink)
        let _ = written?
        return Ok() when opened
        return Err(xsh_test.TestError.Failed("the credential pipe was never opened for reading"))
      }
      Err(_) => { time.sleep(50ms)? }
    }
  }
  Err(xsh_test.TestError.Failed("the credential pipe never gained a reader"))
}

proc stop(start: Pty) -> Pty {
  var term = start
  for name in ["TERM", "KILL"] {
    if exited(term) { break }
    let _ = process.kill(term.pid, name)
    for _ in range(100) {
      match pump(term) {
        Ok(next) => { term = next }
        Err(_) => {}
      }
      if exited(term) { break }
    }
  }
  term
}

proc launch(runtime: Path, source: Path, mode: Mode, base: Path, fixture: Path, node: Str) -> Result[Pty, Error] {
  let key_file = fp"{base}/key"
  key_file.write(KEY, mode: 0o600)?
  let fifo = fp"{base}/credential"
  let made = process.run(process.command_argv("mkfifo", ["mkfifo", fifo.display()]))?
  xsh_test.same_int("mkfifo", made.exit_code()?, 0)?
  let ready = fp"{base}/credential-opened"
  let interrupt = match mode {
    Interrupt => "1"
    else => "0"
  }
  let place = pi_api_profile.Place(root: source, runtime:, profile: base / "profile", sessions: base / "sessions")
  let setup = pi_api_profile.interactive(place, pi_api_profile.Options(), pi_api_profile.codemode(source)?)?
  let words = ["/usr/bin/env", "-i", f"HOME={base}/home", f"PATH={env.get_or("PATH", "")?}", "TERM=xterm-256color",
               "PI_CODEX_API_KEY_FD=3", f"FIXTURE_TRACE={base}/trace.jsonl", f"TMPDIR={base}", f"FIXTURE_INTERRUPT={interrupt}",
               f"FIXTURE_RUNTIME={runtime}", f"FIXTURE_KEY_FILE={key_file}",
               "/bin/sh", "-c", SPAWN_KEY, "sh", fifo.display(), ready.display(),
               node, "--expose-gc", "--import", fixture.display(), f"{source}/tools/pi/codex-api.mjs", setup.display()]
  let term = unix.open_pty()?
  unix.set_window_size(32, 110, fd: term.replica)?
  let command = process.command_argv(words[0], words, cwd: fp"{base}/workspace")
  let child = unix.spawn_with_tty(command, term.name)?
  let started = Pty(master: term.master, replica: term.replica, pid: child.pid, chunks: [], status: null)
  match write_key(fifo, ready) {
    Ok(_) => {}
    Err(failure) => {
      let _ = stop(started)
      let _ = unix.close_fd(term.master)
      let _ = unix.close_fd(term.replica)
      return Err(failure)
    }
  }
  Ok(started)
}

proc cold_start(start: Pty, trace: Path, before: Any) -> Result[Pty, Error] {
  var term = wait_for(start, trace, .Output, "OpenAI API", 0, "cold native TUI")?
  type_text(term, PROMPT)?
  term = wait_for(term, trace, .Requests, "", 3, "parent and native worker requests")?
  let events = read_trace(trace)?
  for event in events {
    xsh_test.expect(!field_flag(event, "hasUpdate") or field_text(event, "baseEffort") == EFFORT, f"effort changed before the update: {json.encode(event)?}")?
    xsh_test.expect(field_flag(event, "auth"), f"fixture authorization missing: {json.encode(events)?}")?
  }
  xsh_test.expect(events.len() >= 3, f"expected 3 requests, saw {events.len()}")?
  for event in events[0..3] {
    xsh_test.same("model", field_text(event, "model"), MODEL)?
    xsh_test.same("effort", field_text(event, "effort"), EFFORT)?
  }
  type_text(term, EOT)?
  term = wait_for(term, trace, .Exited, "", 0, "Ctrl-D exit")?
  xsh_test.same_int("exit code\n" + tail_of(term), exit_code_of(term), 0)?
  terminal_restored(term, before, "Pi left the terminal in raw mode")?
  no_credential_echoed(term)?
  print "ok: cold TUI parent and native worker requests carry fixture authorization"
  Ok(term)
}

proc interrupted(start: Pty, trace: Path, before: Any, sessions: Path) -> Result[Pty, Error] {
  var term = wait_for(start, trace, .Event, "ui-ready", 0, "native TUI")?
  type_text(term, PROMPT)?
  term = wait_for(term, trace, .Event, "request", 0, "active request")?
  process.kill(term.pid, "INT")?
  term = wait_for(term, trace, .Exited, "", 0, "SIGINT cleanup")?
  let status = if let found = term.status { found } else { return Err(xsh_test.TestError.Failed("no exit status")) }
  xsh_test.killed_by("SIGINT cleanup\n" + tail_of(term), status, 2)?
  terminal_restored(term, before, "interrupt left the terminal in raw mode")?
  var requests = 0
  for event in read_trace(trace)? {
    if field_text(event, "type") == "request" { requests += 1 }
  }
  xsh_test.same_int("requests before the interrupt", requests, 1)?
  for history in sessions.glob("*.jsonl")? {
    for line in history.read_text()?.lines() {
      if !line.is_empty() { let _ = json.decode(line)? }
    }
  }
  print "ok: real TUI mid-request SIGINT cancels transport, preserves history and restores terminal"
  Ok(term)
}

proc session_lifecycle(start: Pty, trace: Path, before: Any, sessions: Path) -> Result[Pty, Error] {
  var term = wait_for(start, trace, .Event, "ui-ready", 0, "native TUI")?
  terminal_changed(term, before)?
  type_text(term, PROMPT)?
  term = settled(term, trace, 3)?
  type_text(term, "/new\r")?
  term = wait_for(term, trace, .Event, "newSession", 0, "new session")?
  type_text(term, "New session proof\r")?
  term = settled(term, trace, 4)?
  type_text(term, "/reload\r")?
  term = wait_for(term, trace, .Event, "reload", 0, "reload")?
  type_text(term, "Reload proof\r")?
  term = settled(term, trace, 5)?
  type_text(term, "/fork\r")?
  term = wait_for(term, trace, .Output, "Fork from Message", 0, "fork picker")?
  type_text(term, "\r")?
  term = wait_for(term, trace, .Event, "fork", 0, "forked session")?
  type_text(term, "\r")?
  term = settled(term, trace, 6)?
  type_text(term, EOT)?
  term = wait_for(term, trace, .Exited, "", 0, "Ctrl-D exit")?
  xsh_test.same_int("exit code\n" + tail_of(term), exit_code_of(term), 0)?
  terminal_restored(term, before, "Pi left the terminal in raw mode")?
  no_credential_echoed(term)?
  xsh_test.expect(sessions.glob("*.jsonl")?.len() >= 3, "new/fork sessions were not retained")?
  print "ok: real Pi TUI, native worker, /new, /reload, /fork, Ctrl-D and terminal restoration"
  Ok(term)
}

## Runs the Pi runtime under a pseudo terminal in the given mode and fails on the first violated expectation; scratch is an existing empty directory and root the checkout holding the fixtures.
export proc drive(runtime: Path, root: Path, mode: Mode, scratch: Path) -> Result[Unit, Error] {
  let node = process.which("node")?.display()
  let source = Path(env.get_or("PI_CODEX_API_SOURCE_ROOT", root.display())?)
  for name in ["home", "workspace", "profile", "sessions"] { fp"{scratch}/{name}".mkdir()? }
  let trace = fp"{scratch}/trace.jsonl"
  let fixture = match mode {
    ColdStart => fp"{root}/tools/pi/tests/fixtures/tui-cold-start.mjs"
    else => fp"{root}/tools/pi/tests/fixtures/tui-transport.mjs"
  }
  let started = launch(runtime, source, mode, scratch, fixture, node)?
  let before: Any = unix.tty_attrs(started.master)?
  var term = started
  defer {
    term = stop(term)
    let _ = unix.close_fd(term.master)
    let _ = unix.close_fd(term.replica)
  }
  match mode {
    Session => { term = session_lifecycle(started, trace, before, fp"{scratch}/sessions")? }
    Interrupt => { term = interrupted(started, trace, before, fp"{scratch}/sessions")? }
    ColdStart => { term = cold_start(started, trace, before)? }
  }
  Ok()
}
