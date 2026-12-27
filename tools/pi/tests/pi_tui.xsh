##! Drives Pi's real terminal editor, native worker and session lifecycle offline through a pseudo terminal, with a scripted model on loopback.

use codex_cases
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

type Asked = {call: Str, authorized: Bool, model: Str, effort: Str}
type Terminal = {master: Int, replica: Int, name: Str}
type Arriving = {conn: TcpConnection, data: Bytes}
# The terminal, the program behind it and the model that answers it. A model that holds never answers.
type Pty = {master: Int, replica: Int, pid: Int, chunks: List[Bytes], status: Status?, model: TcpListener, asked: List[Asked], holds: Bool, arriving: List[Arriving]}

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
  answered(Pty(master: start.master, replica: start.replica, pid: start.pid, chunks:, status:, model: start.model, asked: start.asked, holds: start.holds, arriving: start.arriving))
}

proc asked_of(request: codex_cases.HttpRequest) -> Result[Asked, Error] {
  let base = json.get(request.body, ["reasoning", "effort"], "").require(Str)?
  let updates = [item for item in json.get(request.body, ["input"], []).require(List[Any])? if json.get(item, ["type"], "") == "configuration_update"]
  xsh_test.expect(updates == [] or base == EFFORT, f"effort changed before the update: {base}")?
  Ok(Asked(call: f"{request.method} {request.target}", authorized: request.auth == f"Bearer {KEY}", model: json.get(request.body, ["model"], "").require(Str)?,
           effort: if updates == [] { base } else { json.get(updates[-1], ["reasoning", "effort"], "").require(Str)? }))
}

proc answer(conn: TcpConnection, count: Int) -> Result[Unit, Error] {
  let task: Map[Any] = {agent: "pi-codex-api-worker", task: "Return the native worker proof"}
  let item = if count == 1 { codex_cases.function_item("fc_tui", "call_tui", "subagent", json.encode(task)?) } else { codex_cases.message_item(f"message_{count}", f"Fixture TUI answer {count}") }
  codex_cases.send_http(conn, "200 OK", ["content-type: text/event-stream"], codex_cases.completion_sse(item, count == 1, count, false)?)
}

# Takes what has arrived without waiting for the rest: Pi stops sending while its terminal output is not read. The first answer delegates to a native worker.
proc answered(term: Pty) -> Result[Pty, Error] {
  var arriving = term.arriving
  match term.model.accept(timeout: 1ms) {
    Ok(conn) => { arriving += [Arriving(conn:, data: b"")] }
    Err(NetError.Timeout {..}) => {}
    Err(failure) => { return Err(failure) }
  }
  var asked = term.asked
  var waiting: List[Arriving] = []
  for one in arriving {
    let more = match one.conn.recv(65536, timeout: 1ms) {
      Ok(chunk) => chunk
      Err(NetError.Timeout {..}) => b""
      Err(failure) => { return Err(failure) }
    }
    let data = bytes.concat([one.data, more])
    let complete = if more.is_empty() { null } else { codex_cases.parsed_http(one.conn, data)? }
    if let request = complete {
      asked += [asked_of(request)?]
      if !term.holds {
        answer(one.conn, asked.len())?
        continue
      }
    }
    waiting += [Arriving(conn: one.conn, data:)]
  }
  Ok(Pty(master: term.master, replica: term.replica, pid: term.pid, chunks: term.chunks, status: term.status, model: term.model, asked:, holds: term.holds, arriving: waiting))
}

proc asked_as_pinned(term: Pty, least: Int) -> Result[Unit, Error] {
  xsh_test.expect(term.asked.len() >= least, f"expected {least} requests, saw {term.asked.len()}")?
  for asked in term.asked { xsh_test.expect(asked == Asked(call: "POST /v1/responses", authorized: true, model: MODEL, effort: EFFORT), f"a request differs from the pin: {json.encode(asked)?}")? }
  Ok()
}

# Every interactive session, including those /new and /fork open, offers only the pinned provider and no OAuth login.
proc bound_as_pinned(trace: Path, least: Int) -> Result[Unit, Error] {
  let bound = [event for event in read_trace(trace)? if field_text(event, "type") == "bound"]
  xsh_test.expect(bound.len() >= least, f"expected {least} interactive sessions, saw {bound.len()}")?
  for event in bound {
    xsh_test.same("session model", field_text(event, "model"), MODEL)?
    xsh_test.same("session thinking", field_text(event, "thinking"), EFFORT)?
    xsh_test.expect(json.get(event, ["oauth"], null) == false, "an OAuth login is offered")?
    let offered = json.get(event, ["offered"], []).require(List[Str])?
    xsh_test.expect(!offered.is_empty(), "no model is offered")?
    for name in offered { xsh_test.expect(name.starts_with("openai/") and !("astra" in name.lower()), f"{name} is offered")? }
  }
  Ok()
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
    Requests => term.asked.len() >= requests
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

proc launch(runtime: Path, source: Path, mode: Mode, base: Path, fixture: Path, node: Str, model: TcpListener, term: Terminal) -> Result[Pty, Error] {
  let key_file = fp"{base}/key"
  key_file.write(KEY, mode: 0o600)?
  let fifo = fp"{base}/credential"
  let made = process.run(process.command_argv("mkfifo", ["mkfifo", fifo.display()]))?
  xsh_test.same_int("mkfifo", made.exit_code()?, 0)?
  let ready = fp"{base}/credential-opened"
  let holds = match mode {
    Interrupt => true
    else => false
  }
  let place = pi_api_profile.Place(root: source, runtime:, profile: base / "profile", sessions: base / "sessions")
  let setup = pi_api_profile.interactive(place, pi_api_profile.Options(), pi_api_profile.codemode(source)?)?
  let words = ["/usr/bin/env", "-i", f"HOME={base}/home", f"PATH={env.get_or("PATH", "")?}", "TERM=xterm-256color",
               "PI_CODEX_API_KEY_FD=3", f"FIXTURE_TRACE={base}/trace.jsonl", f"TMPDIR={base}",
               f"PI_FIXTURE_ORIGIN=http://127.0.0.1:{model.port}", f"PI_FIXTURE_KEY_FILE={key_file}", "PI_FIXTURE_UI=drive",
               f"PI_FIXTURE_SDK={runtime}/node_modules/@earendil-works/pi-coding-agent/dist/index.js", f"PI_FIXTURE_UNDICI={runtime}/node_modules/undici/index.js",
               "/bin/sh", "-c", SPAWN_KEY, "sh", fifo.display(), ready.display(),
               node, "--expose-gc", "--import", fixture.display(), f"{source}/tools/pi/codex-api.mjs", setup.display()]
  unix.set_window_size(32, 110, fd: term.replica)?
  let command = process.command_argv(words[0], words, cwd: fp"{base}/workspace")
  let child = unix.spawn_with_tty(command, term.name)?
  let started = Pty(master: term.master, replica: term.replica, pid: child.pid, chunks: [], status: null, model:, asked: [], holds:, arriving: [])
  match write_key(fifo, ready) {
    Ok(_) => {}
    Err(failure) => {
      let _ = stop(started)
      return Err(failure)
    }
  }
  Ok(started)
}

proc cold_start(start: Pty, trace: Path, before: Any) -> Result[Pty, Error] {
  var term = wait_for(start, trace, .Output, "OpenAI API", 0, "cold native TUI")?
  type_text(term, PROMPT)?
  term = wait_for(term, trace, .Requests, "", 3, "parent and native worker requests")?
  asked_as_pinned(term, 3)?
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
  term = wait_for(term, trace, .Requests, "", 1, "active request")?
  process.kill(term.pid, "INT")?
  term = wait_for(term, trace, .Exited, "", 0, "SIGINT cleanup")?
  let status = if let found = term.status { found } else { return Err(xsh_test.TestError.Failed("no exit status")) }
  xsh_test.killed_by("SIGINT cleanup\n" + tail_of(term), status, 2)?
  terminal_restored(term, before, "interrupt left the terminal in raw mode")?
  xsh_test.same_int("requests before the interrupt", term.asked.len(), 1)?
  asked_as_pinned(term, 1)?
  bound_as_pinned(trace, 1)?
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
  asked_as_pinned(term, 6)?
  bound_as_pinned(trace, 3)?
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
    else => fp"{root}/tools/pi/codex-api-fixture.mjs"
  }
  let model = net.listen("127.0.0.1", 0)?
  defer { let _ = model.close() }
  let pty = unix.open_pty()?
  defer {
    let _ = unix.close_fd(pty.master)
    let _ = unix.close_fd(pty.replica)
  }
  let terminal = Terminal(master: pty.master, replica: pty.replica, name: pty.name)
  let started = launch(runtime, source, mode, scratch, fixture, node, model, terminal)?
  let before: Any = unix.tty_attrs(started.master)?
  var term = started
  defer {
    term = stop(term)
    for waiting in term.arriving { let _ = waiting.conn.close() }
  }
  match mode {
    Session => { term = session_lifecycle(started, trace, before, fp"{scratch}/sessions")? }
    Interrupt => { term = interrupted(started, trace, before, fp"{scratch}/sessions")? }
    ColdStart => { term = cold_start(started, trace, before)? }
  }
  Ok()
}
