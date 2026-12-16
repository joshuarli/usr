use xsh_test

const TOKEN = "fixture-osc7577-token-0123456789"
const OTHER_TOKEN = "fixture-other-token-0123456789"
const SEQUENCE = rx"\x1b\]7577;([^\x1b]*):mac=([0-9a-f]{64})\x1b\\"
const CONTROL = rx"[\x00-\x1f\x7f\u{80}-\u{9f}]"
const FAKE_CLAUDE = r"""let wrapper = args[0]
let input = args[1]
let out = args[2]
let err = args[3]
let payload = fp"{input}".read_text()?
let command = process.command_argv("/bin/sh", ["/bin/sh", wrapper], stdin: bytes.from_text(payload), stdout: Path(out), stderr: Path(err))
let status = process.run(command)?
print "hook-done"
exit 0 when status.ok
exit status.exit_code() ?? 1
"""

type Fixture = {root: Path, cwd: Path, claude: Path, fake: Path, wrapper: Path, environment: Map[Str]}
type Observed = {code: Int, text: Str, out: Str, err: Str, pid: Int}
type Report = {kind: Str, pid: Int, seconds: Int, argv: List[Str], cwd: Str}

let source = p".".resolve()?

pure overlay_bytes(overlay: Map[Str]) -> Map[Bytes] {
  {key: bytes.from_text(value) for {key, value} in overlay}
}

proc fixture(scratch: Path) -> Result[Fixture, Error] {
  let root = fp"{scratch}/hook"
  let cwd = fp"{root}/work"
  let bin = fp"{root}/bin"
  cwd.mkdir(parents: true)?
  bin.mkdir(parents: true)?
  let claude = fp"{bin}/claude"
  let exe = applet.current_exe()?
  claude.symlink(to: exe)?
  let fake = fp"{root}/fake-claude.xsh"
  fake.write(FAKE_CLAUDE)?
  let search_path = env.get("PATH") ?? "/usr/bin:/bin"
  let base: Map[Str] = {PATH: search_path, HOME: fp"{root}/home".display(), TMPDIR: root.display()}
  Ok(Fixture(root: root, cwd: cwd, claude: claude, fake: fake, wrapper: fp"{source}/dotfiles/base/.local/bin/claude-osc7577", environment: base))
}

proc pty_hook(f: Fixture, label: Str, payload: Str, token: Str?) -> Result[Observed, Error] {
  let input = fp"{f.root}/{label}.json"
  let out = fp"{f.root}/{label}.out"
  let err = fp"{f.root}/{label}.err"
  input.write(payload)?
  var overlay = f.environment
  if let value = token { overlay["OSC7577_TOKEN"] = value }
  let argv = [f.claude.display(), f.fake.display(), f.wrapper.display(), input.display(), out.display(), err.display()]
  let pty = unix.open_pty()?
  defer { unix.close_fd(pty.master)? }
  let command = process.command_argv(argv[0], argv, cwd: f.cwd, env: overlay_bytes(overlay))
  let child = unix.spawn_with_tty(command, pty.name)?
  unix.close_fd(pty.replica)?
  let seen = xsh_test.pty_read(pty.master, "hook-done", 1200)?
  xsh_test.expect(seen.closed or "hook-done" in seen.text, f"{label}: hook did not finish: {json.encode(seen.text)?}")?
  var ended: List[xsh_test.Reaped] = []
  for _ in range(400) {
    ended = [event for event in unix.reap_child_events()? if event.pid == child.pid]
    break when ended.len() > 0
    time.sleep(25ms)?
  }
  xsh_test.same_int(f"{label}: reaped", ended.len(), 1)?
  Ok(Observed(code: ended[0].status.exit_code()?, text: seen.text, out: out.read_text()?, err: err.read_text()?, pid: child.pid))
}

proc quiet_hook(f: Fixture, label: Str, payload: Str, token: Str?) -> Result[Observed, Error] {
  let input = fp"{f.root}/{label}.json"
  let out = fp"{f.root}/{label}.out"
  let err = fp"{f.root}/{label}.err"
  input.write(payload)?
  var overlay = f.environment
  if let value = token { overlay["OSC7577_TOKEN"] = value }
  let argv = [f.claude.display(), f.fake.display(), f.wrapper.display(), input.display(), out.display(), err.display()]
  let command = process.command_argv(argv[0], argv, cwd: f.cwd, env: overlay_bytes(overlay), stdin: p"/dev/null", stdout: p"/dev/null", stderr: p"/dev/null")
  let done = process.run(command)?
  xsh_test.expect(!done.signaled(), f"{label}: hook was signaled")?
  Ok(Observed(code: done.exit_code()?, text: "", out: out.read_text()?, err: err.read_text()?, pid: 0))
}

proc pairs(body: Str) -> Map[Str] {
  var fields: Map[Str] = {}
  for part in body.split(":") {
    if let at = part.find("=") {
      fields = fields.set(part.byte_slice(0, length: at), part.byte_slice(at + 1))
    }
  }
  fields
}

proc decode_text(encoded: Str, label: Str) -> Result[Str, Error] {
  let raw = match encoded.base64_decode() {
    Ok(value) => value
    Err(_) => { return Err(xsh_test.TestError.Failed(f"{label}: invalid base64")) }
  }
  match raw.utf8() {
    Ok(text) => {
      xsh_test.expect(!CONTROL.matches(text), f"{label}: decoded text contains a control character")?
      Ok(text)
    }
    Err(_) => Err(xsh_test.TestError.Failed(f"{label}: invalid UTF-8"))
  }
}

proc reports(text: Str, token: Str, label: Str) -> Result[List[Report], Error] {
  var found: List[Report] = []
  let now = time.now() / 1000
  for hit in SEQUENCE.find(text) {
    xsh_test.expect(hit.text.byte_len() <= 2048, f"{label}: report exceeds 2048 bytes")?
    let parts = SEQUENCE.captures(hit.text)
    xsh_test.same_int(f"{label}: captures", parts.len(), 3)?
    let body = parts[1]
    xsh_test.same(f"{label}: mac", bytes.from_text(body + ":" + token).sha256().hex(), parts[2])?
    let fields = pairs(body)
    let pid = (fields.get("pid") ?? "").parse_int() ?? 0
    let seconds = (fields.get("time") ?? "").parse_int() ?? 0
    xsh_test.expect(pid > 0, f"{label}: invalid pid")?
    xsh_test.expect(seconds <= now + 1 and now - seconds <= 60, f"{label}: timestamp is stale or in the future")?
    if (fields.get("clear") ?? "") == "1" {
      xsh_test.expect("argv" not in fields and "cwd" not in fields, f"{label}: clear carries a resume payload")?
      found = found + [Report(kind: "clear", pid: pid, seconds: seconds, argv: [], cwd: "")]
    } else {
      xsh_test.expect("argv" in fields and "cwd" in fields, f"{label}: report fields")?
      let encoded = (fields.get("argv") ?? "").split(",")
      let argv = [decode_text(part, f"{label}: argv")? for part in encoded]
      let cwd = decode_text(fields.get("cwd") ?? "", f"{label}: cwd")?
      found = found + [Report(kind: "report", pid: pid, seconds: seconds, argv: argv, cwd: cwd)]
    }
  }
  Ok(found)
}

proc session_start_and_clear(f: Fixture) -> Result[Unit, Error] {
  let start = """{"hook_event_name":"SessionStart","session_id":"session-123","cwd":"/tmp/work space","source":"startup"}"""
  let observed = pty_hook(f, "start", start, TOKEN)?
  xsh_test.same_int("start status", observed.code, 0)?
  xsh_test.same("start stdout", observed.out, "")?
  xsh_test.same("start stderr", observed.err, "")?
  xsh_test.lacks("start tty token", observed.text, TOKEN)?
  let opened = reports(observed.text, TOKEN, "start")?
  xsh_test.same_int("start reports", opened.len(), 1)?
  xsh_test.same("start kind", opened[0].kind, "report")?
  xsh_test.same_int("start pid", opened[0].pid, observed.pid)?
  xsh_test.expect(opened[0].argv == ["claude", "--resume", "session-123"], f"start argv: {json.encode(opened[0].argv)?}")?
  xsh_test.same("start cwd", opened[0].cwd, "/tmp/work space")?
  for reason in ["clear", "resume", "logout", "prompt_input_exit"] {
    let end = f"""{{"hook_event_name":"SessionEnd","session_id":"session-123","cwd":"/tmp/work space","reason":{json.encode(reason)?}}}"""
    let closed = pty_hook(f, f"end-{reason}", end, TOKEN)?
    xsh_test.same_int(f"{reason} status", closed.code, 0)?
    xsh_test.same(f"{reason} stdout", closed.out, "")?
    xsh_test.same(f"{reason} stderr", closed.err, "")?
    let cleared = reports(closed.text, TOKEN, reason)?
    xsh_test.same_int(f"{reason} clears", cleared.len(), 1)?
    xsh_test.same(f"{reason} kind", cleared[0].kind, "clear")?
    xsh_test.same_int(f"{reason} pid", cleared[0].pid, closed.pid)?
  }
  Ok()
}

proc ignores_other_end_reasons_and_invalid_input(f: Fixture) -> Result[Unit, Error] {
  for reason in ["other", "error", "max_turns"] {
    let end = f"""{{"hook_event_name":"SessionEnd","session_id":"session-123","cwd":"/tmp/work","reason":{json.encode(reason)?}}}"""
    let observed = pty_hook(f, f"ignore-{reason}", end, TOKEN)?
    xsh_test.same_int(f"{reason} status", observed.code, 0)?
    xsh_test.same_int(f"{reason} sequences", reports(observed.text, TOKEN, reason)?.len(), 0)?
  }
  let event = """{"hook_event_name":"PreToolUse","session_id":"session-123","cwd":"/tmp/work"}"""
  let ignored = pty_hook(f, "ignored-event", event, TOKEN)?
  xsh_test.same_int("ignored event status", ignored.code, 0)?
  xsh_test.same_int("ignored event sequences", reports(ignored.text, TOKEN, "ignored-event")?.len(), 0)?
  let start = """{"hook_event_name":"SessionStart","session_id":"session-123","cwd":"/tmp/work"}"""
  let missing = pty_hook(f, "missing-token", start, null)?
  xsh_test.same_int("missing token status", missing.code, 0)?
  xsh_test.same("missing token stdout", missing.out, "")?
  xsh_test.same("missing token stderr", missing.err, "")?
  xsh_test.same_int("missing token sequences", reports(missing.text, TOKEN, "missing-token")?.len(), 0)?
  let invalid = pty_hook(f, "invalid-token", start, "short")?
  xsh_test.same_int("invalid token status", invalid.code, 0)?
  xsh_test.same("invalid token stdout", invalid.out, "")?
  xsh_test.same("invalid token stderr", invalid.err, "")?
  xsh_test.same_int("invalid token sequences", reports(invalid.text, TOKEN, "invalid-token")?.len(), 0)?
  let malformed = pty_hook(f, "malformed", "{not json", TOKEN)?
  xsh_test.expect(malformed.code != 0, "malformed input succeeded")?
  xsh_test.same("malformed stdout", malformed.out, "")?
  xsh_test.same_int("malformed sequences", reports(malformed.text, TOKEN, "malformed")?.len(), 0)?
  let other_token = pty_hook(f, "other-token", start, OTHER_TOKEN)?
  xsh_test.same_int("other token status", other_token.code, 0)?
  xsh_test.lacks("other token", other_token.text, TOKEN)?
  xsh_test.same_int("other token reports", reports(other_token.text, OTHER_TOKEN, "other-token")?.len(), 1)?
}

proc unencodable_report_clears(f: Fixture) -> Result[Unit, Error] {
  let bad = r"""{"hook_event_name":"SessionStart","session_id":"line\nbreak","cwd":"/tmp/work"}"""
  let observed = pty_hook(f, "bad-session", bad, TOKEN)?
  xsh_test.same_int(f"bad session status: {observed.err}", observed.code, 0)?
  let opened = reports(observed.text, TOKEN, "bad-session")?
  xsh_test.same_int("bad session sequences", opened.len(), 1)?
  xsh_test.same("bad session kind", opened[0].kind, "clear")?
  let relative = """{"hook_event_name":"SessionStart","session_id":"session-123","cwd":"relative"}"""
  let second = pty_hook(f, "bad-cwd", relative, TOKEN)?
  let cleared = reports(second.text, TOKEN, "bad-cwd")?
  xsh_test.same_int(f"bad cwd sequences: {second.err}", cleared.len(), 1)?
  xsh_test.same("bad cwd kind", cleared[0].kind, "clear")?
  Ok()
}

proc missing_owner_or_tty_is_silent(f: Fixture) -> Result[Unit, Error] {
  let payload = """{"hook_event_name":"SessionStart","session_id":"session-123","cwd":"/tmp/work"}"""
  var overlay = f.environment
  overlay["OSC7577_TOKEN"] = TOKEN
  let direct = xsh_test.exec(["/bin/sh", f.wrapper.display()], f.cwd, overlay: overlay, input: payload)?
  xsh_test.same_int(f"direct status: {direct.err}", direct.code, 0)?
  xsh_test.same("direct stdout", direct.out, "")?
  xsh_test.same("direct stderr", direct.err, "")?
  let quiet = quiet_hook(f, "no-tty", payload, TOKEN)?
  xsh_test.same_int(f"no tty status: {quiet.err}", quiet.code, 0)?
  xsh_test.same("no tty stdout", quiet.out, "")?
  xsh_test.same("no tty stderr", quiet.err, "")?
  xsh_test.lacks("no tty output", quiet.text, "\x1b]7577;")
}

proc run_case(name: Str) -> Result[Unit, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let f = fixture(scratch.host_path()?)?
  match name {
    "session-start-and-clear" => session_start_and_clear(f)
    "ignores-other-end-reasons-and-invalid-input" => ignores_other_end_reasons_and_invalid_input(f)
    "unencodable-report-clears" => unencodable_report_clears(f)
    "missing-owner-or-tty-is-silent" => missing_owner_or_tty_is_silent(f)
    else => Err(xsh_test.TestError.Failed(f"unknown case: {name}"))
  }
}

let cases = if args.len() > 0 { args } else {[
  "session-start-and-clear", "ignores-other-end-reasons-and-invalid-input", "unencodable-report-clears", "missing-owner-or-tty-is-silent",
]}
var failures = 0
for name in cases {
  if !xsh_test.report(name, run_case(name)) { failures += 1 }
}
exit 1 when failures > 0
print f"{cases.len()} cases passed"
