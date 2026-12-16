##! Claude Code SessionStart/SessionEnd hook: publish OSC 7577 resume state on Claude's terminal.

use osc7577

const INPUT_LIMIT = 1048576
const CLEAR_REASONS = ["clear", "resume", "logout", "prompt_input_exit"]

type Row = {pid: Int, parent_pid: Int, command: Str}

pure text_field(payload: Map[Any], name: Str) -> Str? {
  let value = payload.get(name) ?? null
  if value == null { return null }
  match value.require(Str) {
    Ok(text) => text
    Err(_) => null
  }
}

proc read_input() -> Result[Bytes, Error] {
  let raw = io.stdin_read(INPUT_LIMIT + 1)?
  if raw.len() > INPUT_LIMIT { fail "oversized hook input" }
  Ok(raw)
}

proc snapshot() -> Result[Map[Row], Error] {
  var table: Map[Row] = {}
  for row in process.list()? {
    table[f"{row.pid}"] = Row(pid: row.pid, parent_pid: row.parent_pid, command: row.command)
  }
  Ok(table)
}

pure is_claude(row: Row) -> Bool {
  row.command == "claude"
}

proc claude_ancestor(table: Map[Row], start: Int) -> Int? {
  guard let current = table.get(f"{start}") else { return null }
  var seen: List[Int] = [start]
  var pid = current.parent_pid
  while pid > 0 and pid not in seen {
    seen += [pid]
    guard let row = table.get(f"{pid}") else { return null }
    if is_claude(row) { return row.pid }
    pid = row.parent_pid
  }
  null
}

proc tty_device(pid: Int) -> Result[Str, Error] {
  let ps = match process.which("ps") {
    Ok(found) => found.display()
    Err(_) => { return Ok("") }
  }
  let result = run.capture --text --timeout=2s env LC_ALL=C $ps -o "tty=" -p $pid
  if !result.status.ok { return Ok("") }
  let name = result.stdout.trim()
  if name == "" or name.starts_with("?") { return Ok("") }
  if name.starts_with("/") { return Ok(name) }
  Ok("/dev/" + name)
}

proc write_tty(device: Str, data: Str) -> Result[Unit, Error] {
  let descriptor = unix.open_fd(Path(device), write: true)?
  defer { let _ = unix.close_fd(descriptor) }
  var rest = bytes.from_text(data)
  while !rest.is_empty() {
    let count = unix.write_fd(descriptor, rest)?
    rest = rest.slice(count)
  }
  Ok()
}

proc hook() -> Result[Unit, Error] {
  let raw = read_input()?
  let token = env.get("OSC7577_TOKEN") ?? ""
  if !osc7577.valid_token(token) { return Ok() }
  let payload = json.decode(raw.utf8()?)?.require(Map[Any])?
  let event = text_field(payload, "hook_event_name") ?? ""
  if event != "SessionStart" and event != "SessionEnd" { return Ok() }
  let table = snapshot()?
  guard let owner = claude_ancestor(table, process.current_pid()?) else { return Ok() }
  let device = tty_device(owner)?
  if device == "" { return Ok() }
  let seconds = time.now() / 1000
  var outgoing: Str? = null
  if event == "SessionStart" {
    let session = text_field(payload, "session_id") ?? ""
    let cwd = text_field(payload, "cwd") ?? ""
    if session != "" and cwd.starts_with("/") {
      outgoing = osc7577.report(token, owner, seconds, ["claude", "--resume", session], cwd)
    }
    if outgoing == null {
      outgoing = osc7577.clear(token, owner, seconds)
    }
  } else {
    let reason = text_field(payload, "reason") ?? ""
    if reason in CLEAR_REASONS {
      outgoing = osc7577.clear(token, owner, seconds)
    }
  }
  if let sequence = outgoing {
    write_tty(device, sequence)?
  }
  Ok()
}

match hook() {
  Ok(_) => exit 0
  Err(failure) => {
    eprint f"claude-osc7577: {failure.message}"
    exit 1
  }
}
