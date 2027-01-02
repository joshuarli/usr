##! Offline contract tests for agent mail: CLI, hub, hooks, MCP and harness wakeups.

use xsh_test

let source = p".".resolve()?
let MAIL = fp"{source}/dotfiles/base/.local/bin/agent-mail"
let CHECK = fp"{source}/dotfiles/base/.local/bin/agent-mail-check"
let HELPER = fp"{source}/tools/mail/mail_test_helper.xsh"
let MAIL_MODULES = fp"{source}/tools/mail"

type Rig = {root: Path, home: Path, state: Path, port: Int, url: Str, tmp: Path}
type Hub = {handle: ProcessHandle, out: Path, err: Path, port: Int}
type FakeServer = {handle: ProcessHandle, port: Int, log: Path, out: Path, err: Path}
type HttpResponse = {status: Int, body: Str}
type ClientOp = {op: Str, fields: Str}
type McpProc = {handle: ProcessHandle, writer: Int, reader: Int, err: Path}
type McpLine = {timed_out: Bool, line: Str, rest: Bytes}
type McpReply = {message: Any, notifications: List[Any], rest: Bytes}

proc ascii_only(text: Str) -> Bool {
  let data = bytes.from_text(text)
  var index = 0
  while index < data.len() {
    if (data.byte_at(index) ?? 0) >= 128 {
      return false
    }
    index += 1
  }
  true
}

proc problem(message: Str) -> Error {
  xsh_test.TestError.Failed(message)
}

proc path_exists(path: Path) -> Result[Bool, Error] {
  match path.exists() {
    Ok(found) => Ok(found)
    Err(_) => Ok(false)
  }
}

proc xsh_cache() -> Str {
  let given = env.get("SYNC_XSH_CACHE") ?? ""
  if given != "" { return given }
  let xdg = env.get("XDG_CACHE_HOME") ?? ""
  if xdg != "" { return f"{xdg}/usr-xsh" }
  f"{env.get("HOME") ?? ""}/.cache/usr-xsh"
}

pure overlay_bytes(overlay: Map[Str]) -> Map[Bytes] {
  {key: bytes.from_text(value) for {key, value} in overlay}
}

proc rig_overlay(rig: Rig, session: Str, extra: Map[Str] = {}) -> Map[Str] {
  var overlay: Map[Str] = {}
  overlay["HOME"] = rig.home.display()
  overlay["XDG_CONFIG_HOME"] = (rig.home / ".config").display()
  overlay["XDG_STATE_HOME"] = (rig.home / ".local/state").display()
  overlay["SYNC_XSH_CACHE"] = xsh_cache()
  overlay["TMPDIR"] = rig.tmp.display()
  if session != "" {
    overlay["AGENT_MAIL_SESSION"] = session
  }
  for key in extra.keys() {
    let value = match extra.get(key) {
      Ok(found) => found
      Err(_) => ""
    }
    overlay[key] = value
  }
  overlay
}

proc free_port() -> Result[Int, Error] {
  let listener = net.listen("127.0.0.1", 0)?
  let port = listener.port
  listener.close()?
  Ok(port)
}

proc make_rig(scratch: Path) -> Result[Rig, Error] {
  let home = scratch / "home"
  home.mkdir()?
  let tmp = scratch / "tmp"
  tmp.mkdir()?
  let port = free_port()?
  let state = scratch / "hub"
  Ok(Rig(root: scratch, home: home, state: state, port: port, url: f"http://127.0.0.1:{port}", tmp: tmp))
}

proc spawn_bg(argv: List[Str], dir: Path, overlay: Map[Str], out: Path, err: Path, stdin: Path = p"/dev/null", drop: List[Str] = []) -> Result[ProcessHandle, Error] {
  var drop_words: List[Str] = []
  for name in drop {
    drop_words = drop_words.push("-u")
    drop_words = drop_words.push(name)
  }
  let words = if drop.len() == 0 { argv } else { ["/usr/bin/env"] + drop_words + argv }
  let command = process.command_argv(words[0], words, cwd: dir, env: overlay_bytes(overlay), stdin: stdin, stdout: out, stderr: err)
  let child = spawn command?
  Ok(child)
}

proc run_mail(rig: Rig, argv: List[Str], session: Str) -> Result[xsh_test.Run, Error> {
  xsh_test.exec([MAIL.display()] + argv, source, overlay: rig_overlay(rig, session), limit: 60s)
}

proc result_json(rig: Rig, argv: List[Str], session: Str) -> Result[Any, Error] {
  let ran = run_mail(rig, argv + ["--json"], session)?
  if ran.code != 0 {
    return Err(problem(f"agent-mail {argv.join(separator: " ")} exited {ran.code}: {ran.err}"))
  }
  json.decode(ran.out)
}

proc enroll_rig(rig: Rig) -> Result[Unit, Error] {
  let ran = run_mail(rig, ["enroll", "--state", rig.state.display(), "--host", "host", "--url", rig.url], "sender")?
  xsh_test.same_int(f"enroll exit ({ran.err})", ran.code, 0)?
  xsh_test.has("enroll output", ran.out, rig.state.display() + "/enrollments/host.json")?
  let config_dir = rig.home / ".config/agent-mail"
  config_dir.mkdir(parents: true)?
  config_dir.chmod(0o700)?
  let target = config_dir / "host.json"
  let credential = (rig.state / "enrollments/host.json").read_bytes()?
  target.write(credential, mode: 0o600)?
  target.chmod(0o600)?
  Ok(())
}

proc write_enrolled_config(rig: Rig, url: Str) -> Result[Unit, Error> {
  let config_dir = rig.home / ".config/agent-mail"
  if !path_exists(config_dir)? {
    config_dir.mkdir(parents: true)?
  }
  config_dir.chmod(0o700)?
  let target = config_dir / "host.json"
  let content = "{\"host\":\"host\",\"token\":\"token\",\"url\":" + json.encode(url)? + "}"
  target.write(content, mode: 0o600)?
  target.chmod(0o600)?
  Ok(())
}

proc configure_url(rig: Rig, url: Str) -> Result[Unit, Error] {
  let target = rig.home / ".config/agent-mail/host.json"
  let parsed = json.decode(target.read_text()?)?.require(Map[Any])?
  let token = parsed.get("token")?.require(Str)?
  let content = "{\"host\":\"host\",\"token\":" + json.encode(token)? + ",\"url\":" + json.encode(url)? + "}"
  target.write(content, mode: 0o600)?
  target.chmod(0o600)?
  Ok(())
}

proc start_hub(rig: Rig) -> Result[Hub, Error] {
  let out = rig.root / "hub.out"
  let err = rig.root / "hub.err"
  let argv = [MAIL.display(), "hub", "--listen", f"127.0.0.1:{rig.port}", "--state", rig.state.display()]
  let handle = spawn_bg(argv, source, rig_overlay(rig, "sender"), out, err)?
  for _ in range(200) {
    let done = process.wait_timeout([handle], time.millis(0))?
    if done != null {
      return Err(problem("hub exited early: " + (err.read_text() ?? "")))
    }
    match net.connect("127.0.0.1", rig.port, timeout: time.millis(100)) {
      Ok(connection) => {
        let _ = connection.close()
        return Ok(Hub(handle: handle, out: out, err: err, port: rig.port))
      }
      Err(_) => {}
    }
    time.sleep(time.millis(25))?
  }
  let _ = handle.cancel(signal: "TERM", kill_after: 1s)
  Err(problem("hub did not start: " + (err.read_text() ?? "")))
}

proc stop_hub(hub: Hub) {
  let _ = hub.handle.cancel(signal: "TERM", kill_after: 2s)
}

proc command_path(rig: Rig) -> Result[Path, Error] {
  let bin = rig.root / "bin"
  if !path_exists(bin)? {
    bin.mkdir()?
  }
  let mail_link = bin / "agent-mail"
  if !path_exists(mail_link)? {
    mail_link.symlink(to: MAIL)?
  }
  let check_link = bin / "agent-mail-check"
  if !path_exists(check_link)? {
    check_link.symlink(to: CHECK)?
  }
  Ok(bin)
}

proc run_check(rig: Rig, argv: List[Str], session: Str) -> Result[xsh_test.Run, Error] {
  let bin = command_path(rig)?
  var overlay = rig_overlay(rig, session)
  let base_path = env.get_or("PATH", "/usr/bin:/bin")?
  overlay["PATH"] = f"{bin.display()}:{base_path}"
  xsh_test.exec(["/bin/sh", CHECK.display()] + argv, source, overlay: overlay, limit: 60s)
}

proc raw_http(rig: Rig, method: Str, target: Str, auth: Str, body: Str, content_length: Str = "") -> Result[HttpResponse, Error] {
  var request = f"{method} {target} HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n"
  if auth != "" {
    request += f"Authorization: Bearer {auth}\r\n"
  }
  if method == "POST" {
    let body_bytes = bytes.from_text(body)
    let length_text = if content_length != "" { content_length } else { f"{body_bytes.len()}" }
    request += f"Content-Type: application/json\r\nContent-Length: {length_text}\r\n"
  }
  request += "\r\n"
  let payload = bytes.concat([bytes.from_text(request), bytes.from_text(body)])
  let connection = net.connect("127.0.0.1", rig.port, timeout: time.seconds(5))?
  defer { let _ = connection.close() }
  let _ = connection.send(payload, timeout: time.seconds(5))?
  var received = bytes.from_text("")
  loop {
    match connection.recv(65536, timeout: time.millis(500)) {
      Ok(chunk) => {
        if chunk.len() == 0 {
          break
        }
        received = bytes.concat([received, chunk])
      }
      Err(_) => { break }
    }
  }
  let text = received.utf8()?
  var head = text
  var response_body = ""
  if let at = text.find("\r\n\r\n") {
    head = text[0..at]
    response_body = text[at + 4..]
  }
  let lines = head.split("\r\n")
  if lines.len() == 0 {
    return Err(problem(f"invalid HTTP response: {text}"))
  }
  let parts = lines[0].split(" ")
  if parts.len() < 2 {
    return Err(problem(f"invalid HTTP status: {lines[0]}"))
  }
  let status = parts[1].parse_int()?
  Ok(HttpResponse(status: status, body: response_body))
}

proc hook_key(identity: Str) -> Str {
  bytes.from_text(identity).sha256().hex()
}

proc ensure_state(rig: Rig) -> Result[Path, Error] {
  let dotlocal = rig.home / ".local"
  if !path_exists(dotlocal)? {
    dotlocal.mkdir()?
  }
  dotlocal.chmod(0o700)?
  let local_state = rig.home / ".local/state"
  if !path_exists(local_state)? {
    local_state.mkdir()?
  }
  local_state.chmod(0o700)?
  let state = local_state / "agent-mail"
  if !path_exists(state)? {
    state.mkdir()?
  }
  state.chmod(0o700)?
  Ok(state)
}

proc seed_cursor(rig: Rig, session: Str, text: Str) -> Result[Path, Error] {
  let state = ensure_state(rig)?
  let cursor = state / (hook_key(f"host/{session}") + ".json")
  cursor.write(text, mode: 0o600)?
  Ok(cursor)
}

proc mode_of(path: Path) -> Result[Int, Error] {
  let info = fs.stat(path, follow_symlinks: false)?
  Ok(info.mode.bit_and(0o777))
}

proc message_map(response: Any) -> Result[Map[Any], Error] {
  response.require(Map[Any])
}

proc ok_action(body: Str) -> Result[Str, Error] {
  let quoted_body = json.encode(body)?
  Ok("{\"mode\":\"ok\",\"body\":" + quoted_body + "}")
}

proc mode_action(mode: Str, body: Str) -> Result[Str, Error] {
  let quoted_mode = json.encode(mode)?
  let quoted_body = json.encode(body)?
  Ok("{\"mode\":" + quoted_mode + ",\"body\":" + quoted_body + "}")
}

proc start_fake_server(rig: Rig, name: Str, actions: List[Str]) -> Result[FakeServer, Error] {
  let script_file = rig.root / (name + ".script.json")
  script_file.write("[" + actions.join(separator: ",") + "]")?
  let port_file = rig.root / (name + ".port")
  let log_file = rig.root / (name + ".log")
  let out = rig.root / (name + ".out")
  let err = rig.root / (name + ".err")
  var overlay: Map[Str] = {}
  overlay["XSH_MODULE_PATH"] = MAIL_MODULES.display()
  overlay["TMPDIR"] = rig.tmp.display()
  let exe = applet.current_exe()?
  let argv = [exe.display(), HELPER.display(), "fake-server", port_file.display(), log_file.display(), script_file.display()]
  let handle = spawn_bg(argv, source, overlay, out, err)?
  for _ in range(200) {
    if path_exists(port_file)? {
      let content = port_file.read_text() ?? ""
      if content.trim() != "" {
        let port = content.trim().parse_int()?
        return Ok(FakeServer(handle: handle, port: port, log: log_file, out: out, err: err))
      }
    }
    let done = process.wait_timeout([handle], time.millis(0))?
    if done != null {
      return Err(problem("fake server exited: " + (err.read_text() ?? "")))
    }
    time.sleep(time.millis(20))?
  }
  let _ = handle.cancel(signal: "TERM", kill_after: 1s)
  Err(problem("fake server did not start"))
}

proc stop_fake_server(server: FakeServer) {
  let _ = server.handle.cancel(signal: "TERM", kill_after: 2s)
}

## Suspends the server for a second, so its next replies are as late as on a stalled runner.
proc stall_fake_server(server: FakeServer) -> Result[ProcessHandle, Error] {
  process.kill(server.handle.pid, signal: "STOP")
  let argv = ["/bin/sh", "-c", f"sleep 1; kill -CONT {server.handle.pid}"]
  let resume = spawn process.command_argv(argv[0], argv)?
  Ok(resume)
}

## The number of accepted connections once wanted of them are logged, after a pause in which an unexpected extra one would show.
proc settled_accepts(path: Path, wanted: Int) -> Result[Int, Error] {
  for _ in range(500) {
    break when accept_count(path)? >= wanted
    time.sleep(10ms)?
  }
  time.sleep(50ms)?
  accept_count(path)
}

proc accept_count(path: Path) -> Result[Int, Error] {
  if !path_exists(path)? {
    return Ok(0)
  }
  var count = 0
  for line in path.read_text()?.split("\n") {
    if line == "accept" {
      count += 1
    }
  }
  Ok(count)
}

proc client_probe(rig: Rig, url: Str, op: Str, timeout_ms: Int, fields_json: Str) -> Result[Any, Error] {
  let exe = applet.current_exe()?
  var overlay: Map[Str] = {}
  overlay["XSH_MODULE_PATH"] = MAIL_MODULES.display()
  overlay["TMPDIR"] = rig.tmp.display()
  let argv = [exe.display(), HELPER.display(), "client-probe", url, "token", op, f"{timeout_ms}", fields_json]
  let ran = xsh_test.exec(argv, source, overlay: overlay, limit: 30s)?
  if ran.code != 0 {
    return Err(problem(f"client-probe {op} exited {ran.code}: {ran.err}"))
  }
  json.decode(ran.out)
}

proc pending_response(text: Str) -> Result[Str, Error] {
  let quoted = json.encode(text)?
  Ok("{\"result\":[{\"id\":\"0123456789abcdef0123456789abcdef\",\"from\":\"host/sender\",\"to\":\"host/recipient\",\"type\":\"send\",\"text\":" + quoted + ",\"time\":0,\"sequence\":1}]}")
}

proc asks_response(text: Str) -> Result[Str, Error] {
  let quoted = json.encode(text)?
  Ok("{\"result\":[{\"id\":\"ask1\",\"from\":\"host/sender\",\"to\":\"host/recipient\",\"text\":" + quoted + ",\"status\":\"open\"}]}")
}

proc write_all_fd(descriptor: Int, data: Bytes) -> Result[Unit, Error] {
  var rest = data
  while rest.len() > 0 {
    let written = unix.write_fd(descriptor, rest)?
    rest = rest.slice(written)
  }
  Ok(())
}

# A pipe that stays full: its reader is open and never reads.
proc fill_pipe(location: Path) -> Result[Unit, Error] {
  fs.mkfifo(location, 0o600)?
  let _ = unix.open_fd(location, nonblock: true)?
  let writer = unix.open_fd(location, write: true, nonblock: true)?
  for size in [4096, 1] {
    let piece = bytes.from_text(["x" for _ in range(size)].join(""))
    while unix.write_fd(writer, piece) is Ok(_) { }
  }
  unix.close_fd(writer)
}

proc mcp_start(rig: Rig, session: Str, name: Str, unread: Bool = false) -> Result[McpProc, Error] {
  let directory = rig.root / ("mcp-" + name)
  directory.mkdir()?
  let input = directory / "in"
  fs.mkfifo(input, 0o600)?
  let output = directory / "out"
  fs.mkfifo(output, 0o600)?
  let in_reader = unix.open_fd(input, nonblock: true)?
  let writer = unix.open_fd(input, write: true, nonblock: true)?
  let reader = unix.open_fd(output, nonblock: true)?
  let out_holder = unix.open_fd(output, write: true, nonblock: true)?
  let err = directory / "err"
  if unread { fill_pipe(err)? } else { err.write("")? }
  let command = process.command_argv(MAIL.display(), [MAIL.display(), "mcp"], cwd: source, env: overlay_bytes(rig_overlay(rig, session)), stdin: input, stdout: output, stderr: err)
  let handle = spawn command?
  let _ = unix.close_fd(in_reader)
  let _ = unix.close_fd(out_holder)
  Ok(McpProc(handle: handle, writer: writer, reader: reader, err: err))
}

proc mcp_close(mcp: McpProc) {
  let _ = unix.close_fd(mcp.writer)
  let _ = unix.close_fd(mcp.reader)
  let _ = mcp.handle.cancel(signal: "TERM", kill_after: 1s)
}

proc mcp_read_line(reader: Int, buffer: Bytes, timeout_ms: Int) -> Result[McpLine, Error] {
  var pending = buffer
  let deadline = time.monotonic()? + timeout_ms * 1000000
  loop {
    var newline = 0 - 1
    var at = 0
    while at < pending.len() and newline < 0 {
      if pending.byte_at(at) == 10 {
        newline = at
      }
      at += 1
    }
    if newline >= 0 {
      let line = pending.slice(0, newline).utf8()?
      let rest = pending.slice(newline + 1)
      return Ok(McpLine(timed_out: false, line: line, rest: rest))
    }
    let now = time.monotonic()?
    if now >= deadline {
      return Ok(McpLine(timed_out: true, line: "", rest: pending))
    }
    let remaining_ms = (deadline - now) / 1000000
    let wait_ms = if remaining_ms > 200 { 200 } else if remaining_ms < 1 { 1 } else { remaining_ms }
    let events = unix.poll_fd(reader, ["readable"], wait_ms)?
    if events.len() == 0 {
      continue
    }
    let chunk = unix.read_fd(reader, 65536)?
    if chunk.len() == 0 {
      return Err(problem("MCP output closed"))
    }
    pending = bytes.concat([pending, chunk])
  }
  Err(problem("MCP read failed"))
}

proc mcp_request(mcp: McpProc, buffer: Bytes, id_value: Any, method: Str, params: Any) -> Result[McpReply, Error] {
  let text = "{\"jsonrpc\":\"2.0\",\"id\":" + json.encode(id_value)? + ",\"method\":" + json.encode(method)? + ",\"params\":" + json.encode(params)? + "}\n"
  write_all_fd(mcp.writer, bytes.from_text(text))?
  var pending = buffer
  var notifications: List[Any] = []
  loop {
    let got = mcp_read_line(mcp.reader, pending, 10000)?
    if got.timed_out {
      return Err(problem("MCP timed out waiting for response " + json.encode(id_value)?))
    }
    pending = got.rest
    if got.line.trim() == "" {
      continue
    }
    let message = json.decode(got.line)?
    let table = message.require(Map[Any])?
    let returned_id = table.get("id") ?? null
    if returned_id != null and returned_id == id_value {
      return Ok(McpReply(message: message, notifications: notifications, rest: pending))
    }
    notifications = notifications.push(message)
  }
  Err(problem("MCP request failed"))
}

proc mcp_wait_exit(mcp: McpProc) -> Result[Int, Error] {
  let done = process.wait_timeout([mcp.handle], 5s)?
  if done == null {
    let _ = mcp.handle.cancel(signal: "TERM", kill_after: 1s)
    return Err(problem("MCP did not exit after stdin closed"))
  }
  let status = done.status
  if status.signaled() {
    return Ok(0 - status.signal_number()?)
  }
  status.exit_code()
}

proc helper_exec(rig: Rig, argv: List[Str]) -> Result[xsh_test.Run, Error] {
  var overlay: Map[Str] = {}
  overlay["XSH_MODULE_PATH"] = MAIL_MODULES.display()
  overlay["TMPDIR"] = rig.tmp.display()
  let exe = applet.current_exe()?
  xsh_test.exec([exe.display(), HELPER.display()] + argv, source, overlay: overlay, limit: 30s)
}

proc help_footer_and_usage_errors(rig: Rig) -> Result[Unit, Error] {
  let footer = "Maintained by Joshua Li: https://github.com/joshuarli/usr\nBugs and features: TODO.md in that repository (follow its AGENTS.md), or its issue tracker.\nAgents working for Joshua: record nonblocking problems and continue your task.\nIf this tool blocks the task, you may fix, test, open and merge a PR under Joshua's\nstanding instructions. Release only when needed to deliver the verified fix.\nProcedure: https://github.com/joshuarli/usr/blob/main/dotfiles/base/.agents/instructions/owned-tools.md\n"
  var overlay: Map[Str] = {}
  overlay["PATH"] = env.get_or("PATH", "/usr/bin:/bin")?
  overlay["HOME"] = rig.home.display()
  overlay["SYNC_XSH_CACHE"] = xsh_cache()
  overlay["TMPDIR"] = rig.tmp.display()
  var top = ""
  for flag in ["-h", "--help"] {
    let ran = xsh_test.exec([MAIL.display(), flag], source, overlay: overlay, limit: 30s)?
    xsh_test.same_int(f"{flag} exit ({ran.err})", ran.code, 0)?
    xsh_test.expect(ran.out.ends_with(footer), f"{flag} does not end with the owned footer")?
    let parts = ran.out.split("Maintained by Joshua Li: https://github.com/joshuarli/usr")
    xsh_test.same_int(f"{flag} footer count", parts.len() - 1, 1)?
    top = ran.out
  }
  let bare = xsh_test.exec([MAIL.display()], source, overlay: overlay, limit: 30s)?
  xsh_test.same_int(f"no-args exit ({bare.err})", bare.code, 0)?
  xsh_test.same("no-args help", bare.out, top)?
  let sub = xsh_test.exec([MAIL.display(), "send", "--help"], source, overlay: overlay, limit: 30s)?
  xsh_test.same_int(f"send help exit ({sub.err})", sub.code, 0)?
  xsh_test.lacks("subcommand footer", sub.out, "Maintained by")?
  for command in ["hub", "enroll", "send", "ask", "reply", "cancel", "pending", "list", "whoami", "name", "mcp", "hook"] {
    let sub_help = xsh_test.exec([MAIL.display(), command, "--help"], source, overlay: overlay, limit: 30s)?
    xsh_test.same_int(f"{command} help exit ({sub_help.err})", sub_help.code, 0)?
    xsh_test.lacks(f"{command} help footer", sub_help.out, "Maintained by")?
    let first_line = sub_help.out.split("\n")[0]
    xsh_test.expect(first_line.starts_with(f"usage: agent-mail {command} "), f"{command} help usage: {first_line}")?
    xsh_test.has(f"top help {command} usage", top, f"usage: agent-mail {command} ")
  }
  let version = xsh_test.exec([MAIL.display(), "--version"], source, overlay: overlay, limit: 30s)?
  xsh_test.same_int(f"version exit ({version.err})", version.code, 0)?
  xsh_test.same("version output", version.out, "agent-mail 1 (source tree)\n")?
  let missing = xsh_test.exec([MAIL.display(), "send"], source, overlay: overlay, limit: 30s)?
  xsh_test.same_int("missing positional exit", missing.code, 2)?
  xsh_test.has("missing positional error", missing.err, "the following arguments are required: to, text")?
  let bad_hook = xsh_test.exec([MAIL.display(), "hook", "Bad"], source, overlay: overlay, limit: 30s)?
  xsh_test.same_int("bad hook exit", bad_hook.code, 2)?
  xsh_test.has("bad hook error", bad_hook.err, "argument event: invalid choice: 'Bad' (choose from 'PostToolUse', 'UserPromptSubmit', 'Stop')")?
  Ok(())
}

proc unenrolled_hooks_silent_and_mcp_fails(rig: Rig) -> Result[Unit, Error] {
  let overlay = rig_overlay(rig, "probe")
  for event in ["PostToolUse", "UserPromptSubmit", "Stop"] {
    let ran = xsh_test.exec([MAIL.display(), "hook", event], source, overlay: overlay, input: "{}", limit: 30s)?
    xsh_test.same_int(f"{event} exit ({ran.err})", ran.code, 0)?
    xsh_test.same(f"{event} stdout", ran.out, "")?
    xsh_test.same(f"{event} stderr", ran.err, "")?
  }
  let state_dir = rig.home / ".local/state/agent-mail"
  xsh_test.expect(!path_exists(state_dir)?, "unconfigured hooks created private state")?
  let pending = xsh_test.exec([MAIL.display(), "pending"], source, overlay: overlay, limit: 30s)?
  xsh_test.expect(pending.code != 0, "pending succeeded without a credential")?
  xsh_test.has("pending credential error", pending.err, "host.json")?
  let mcp = xsh_test.exec([MAIL.display(), "mcp"], source, overlay: overlay, input: "", limit: 30s)?
  xsh_test.expect(mcp.code != 0, "mcp succeeded without a credential")?
  xsh_test.has("mcp credential error", mcp.err, "host.json")?
  Ok(())
}

proc store_read_conflict_boundary(rig: Rig) -> Result[Unit, Error] {
  let seven = helper_exec(rig, ["store-churn", (rig.root / "churn7").display(), "7"])?
  xsh_test.same_int(f"churn 7 exit ({seven.err})", seven.code, 0)?
  xsh_test.same("churn 7", seven.out.trim(), "ok")?
  let eight = helper_exec(rig, ["store-churn", (rig.root / "churn8").display(), "8"])?
  xsh_test.same_int(f"churn 8 exit ({eight.err})", eight.code, 0)?
  xsh_test.same("churn 8", eight.out.trim(), "error:store is changing; retry the read")?
  Ok(())
}

proc field_of(value: Any, key: Str) -> Result[Any, Error] {
  let table = value.require(Map[Any])?
  table.get(key)
}

proc text_of(value: Any, key: Str) -> Result[Str, Error] {
  let raw = field_of(value, key)?
  raw.require(Str)
}

proc texts(value: Any) -> Result[List[Str], Error] {
  let items = value.require(List[Any])?
  var result: List[Str] = []
  for item in items {
    let table = item.require(Map[Any])?
    let text = table.get("text")?.require(Str)?
    result = result.push(text)
  }
  Ok(result)
}

proc identities(value: Any) -> Result[List[Str], Error] {
  let items = value.require(List[Any])?
  var result: List[Str] = []
  for item in items {
    let table = item.require(Map[Any])?
    let identity = table.get("identity")?.require(Str)?
    result = result.push(identity)
  }
  Ok(result)
}

proc start_delayed_hub(rig: Rig, delay_ms: Int) -> Result[Hub, Error] {
  let out = rig.root / "delayed.out"
  let err = rig.root / "delayed.err"
  var overlay: Map[Str] = {}
  overlay["XSH_MODULE_PATH"] = MAIL_MODULES.display()
  overlay["TMPDIR"] = rig.tmp.display()
  let exe = applet.current_exe()?
  let argv = [exe.display(), HELPER.display(), "serve-delayed-hub", rig.state.display(), "127.0.0.1", f"{rig.port}", f"{delay_ms}"]
  let handle = spawn_bg(argv, source, overlay, out, err)?
  for _ in range(200) {
    let done = process.wait_timeout([handle], time.millis(0))?
    if done != null {
      return Err(problem("delayed hub exited early: " + (err.read_text() ?? "")))
    }
    match net.connect("127.0.0.1", rig.port, timeout: time.millis(100)) {
      Ok(connection) => {
        let _ = connection.close()
        return Ok(Hub(handle: handle, out: out, err: err, port: rig.port))
      }
      Err(_) => {}
    }
    time.sleep(time.millis(25))?
  }
  let _ = handle.cancel(signal: "TERM", kill_after: 1s)
  Err(problem("delayed hub did not start: " + (err.read_text() ?? "")))
}

proc reads_see_one_committed_view_during_slow_write(rig: Rig) -> Result[Unit, Error] {
  enroll_rig(rig)?
  let hub = start_hub(rig)?
  defer { stop_hub(hub) }
  let sent = result_json(rig, ["send", "host/recipient", "old"], "sender")?
  xsh_test.same("old send", text_of(sent, "text")?, "old")?
  let first = result_json(rig, ["pending", "--ack"], "recipient")?
  xsh_test.expect(texts(first)? == ["old"], "initial pending was not the seeded message")?
  stop_hub(hub)
  time.sleep(time.millis(100))?
  let delayed = start_delayed_hub(rig, 4000)?
  defer { stop_hub(delayed) }
  let writer_out = rig.root / "writer.out"
  let writer_err = rig.root / "writer.err"
  let writer = spawn_bg([MAIL.display(), "send", "host/recipient", "new", "--json"], source, rig_overlay(rig, "sender"), writer_out, writer_err)?
  defer { let _ = writer.cancel(signal: "TERM", kill_after: 1s) }
  time.sleep(time.millis(300))?
  let early = process.wait_timeout([writer], time.millis(0))?
  xsh_test.expect(early == null, "slow writer completed before the reads began")?
  let start = time.monotonic()?
  var reads: List[ProcessHandle] = []
  for index in range(3) {
    let out = rig.root / f"pending-{index}.out"
    let err = rig.root / f"pending-{index}.err"
    let child = spawn_bg([MAIL.display(), "pending", "--json"], source, rig_overlay(rig, "recipient"), out, err)?
    reads = reads.push(child)
    let _ = index
  }
  var index = 0
  for child in reads {
    let done = process.wait_timeout([child], 5s)?
    if done == null {
      let _ = child.cancel(signal: "TERM", kill_after: 1s)
      return Err(problem("pending read blocked on the slow write"))
    }
    let status = done.status
    let code = if status.signaled() { 0 - status.signal_number()? } else { status.exit_code()? }
    let out = (rig.root / f"pending-{index}.out").read_text()?
    let err = (rig.root / f"pending-{index}.err").read_text()?
    xsh_test.same_int(f"pending read {index} exit ({err})", code, 0)?
    xsh_test.same(f"pending read {index} output", out.trim(), "[]")?
    index += 1
  }
  let elapsed_ms = (time.monotonic()? - start) / 1000000
  xsh_test.expect(elapsed_ms < 3000, f"pending reads took {elapsed_ms} ms against a slow write")?
  for op in ["whoami", "list"] {
    let ran = run_mail(rig, [op, "--json"], "recipient")?
    xsh_test.same_int(f"{op} during slow write exit ({ran.err})", ran.code, 0)?
  }
  let credential = json.decode((rig.home / ".config/agent-mail/host.json").read_text()?)?.require(Map[Any])?
  let token = credential.get("token")?.require(Str)?
  let open_asks = raw_http(rig, "POST", "/command", token, "{\"op\":\"open_asks\",\"identity\":\"host/recipient\"}")?
  xsh_test.same_int("open_asks during slow write status", open_asks.status, 200)?
  xsh_test.has("open_asks during slow write body", open_asks.body, "\"result\"")?
  let still = process.wait_timeout([writer], time.millis(0))?
  xsh_test.expect(still == null, "slow writer finished before the reads completed")?
  let finished = process.wait_timeout([writer], 10s)?
  if finished == null {
    return Err(problem("slow writer did not finish"))
  }
  let writer_status = finished.status
  let writer_code = if writer_status.signaled() { 0 - writer_status.signal_number()? } else { writer_status.exit_code()? }
  xsh_test.same_int(f"writer exit ({writer_err.read_text() ?? ""})", writer_code, 0)?
  let returned = json.decode(writer_out.read_text()?)?
  xsh_test.same("writer result", text_of(returned, "text")?, "new")?
  let after = result_json(rig, ["pending"], "recipient")?
  xsh_test.expect(texts(after)? == ["new"], "pending after the write did not return the new message")?
  Ok(())
}

proc client_retries_reads_not_writes(rig: Rig) -> Result[Unit, Error] {
  let read_ops = [
    ClientOp(op: "pending", fields: "[]"),
    ClientOp(op: "pending", fields: "[[\"ack\",false]]"),
    ClientOp(op: "list", fields: "[]"),
    ClientOp(op: "whoami", fields: "[]"),
    ClientOp(op: "open_asks", fields: "[]"),
  ]
  let write_ops = [
    ClientOp(op: "pending", fields: "[[\"ack\",true]]"),
    ClientOp(op: "send", fields: "[[\"to\",\"host/other\"],[\"text\",\"hello\"]]"),
    ClientOp(op: "ask", fields: "[[\"to\",\"host/other\"],[\"text\",\"question\"]]"),
    ClientOp(op: "reply", fields: "[[\"id\",\"id\"],[\"text\",\"answer\"]]"),
    ClientOp(op: "cancel", fields: "[[\"id\",\"id\"]]"),
    ClientOp(op: "name", fields: "[[\"alias\",\"alias\"]]"),
  ]
  let ok_empty = ok_action("{\"result\":[]}")?
  # Longer than any stall, so a server that answers is never reported as timed out.
  let answered_ms = 10000
  let busy_body = "{\"error\":\"busy\"}"
  var busy_read_actions: List[Str] = []
  for _ in range(5) {
    busy_read_actions = busy_read_actions.push(mode_action("503", busy_body)?)
    busy_read_actions = busy_read_actions.push(ok_empty)
  }
  let busy_reads = start_fake_server(rig, "busy-reads", busy_read_actions)?
  defer { stop_fake_server(busy_reads) }
  let busy_read_url = f"http://127.0.0.1:{busy_reads.port}"
  for item in read_ops {
    let response = client_probe(rig, busy_read_url, item.op, answered_ms, item.fields)?
    let table = response.require(Map[Any])?
    let ok = table.get("ok")?.require(Bool)?
    xsh_test.expect(ok, f"read {item.op} did not recover from 503: {json.encode(response)?}")?
    let result = table.get("result")?.require(List[Any])?
    xsh_test.same_int(f"read {item.op} result length", result.len(), 0)?
  }
  xsh_test.same_int("busy read accept count", settled_accepts(busy_reads.log, 10)?, 10)?
  var busy_write_actions: List[Str] = []
  for _ in range(6) {
    busy_write_actions = busy_write_actions.push(mode_action("503", busy_body)?)
  }
  let busy_writes = start_fake_server(rig, "busy-writes", busy_write_actions)?
  defer { stop_fake_server(busy_writes) }
  let busy_write_url = f"http://127.0.0.1:{busy_writes.port}"
  let resume = stall_fake_server(busy_writes)?
  defer { let _ = resume.cancel(signal: "TERM", kill_after: 1s) }
  for item in write_ops {
    let response = client_probe(rig, busy_write_url, item.op, answered_ms, item.fields)?
    let table = response.require(Map[Any])?
    let ok = table.get("ok")?.require(Bool)?
    xsh_test.expect(!ok, f"write {item.op} retried a 503")?
    let message = table.get("error")?.require(Str)?
    xsh_test.same(f"write {item.op} error", message, "busy")?
  }
  xsh_test.same_int("busy write accept count", settled_accepts(busy_writes.log, 6)?, 6)?
  var hang_read_actions: List[Str] = []
  for _ in range(5) {
    hang_read_actions = hang_read_actions.push(mode_action("hang", "")?)
    hang_read_actions = hang_read_actions.push(ok_empty)
  }
  let hung_reads = start_fake_server(rig, "hang-reads", hang_read_actions)?
  defer { stop_fake_server(hung_reads) }
  let hang_read_url = f"http://127.0.0.1:{hung_reads.port}"
  for item in read_ops {
    let response = client_probe(rig, hang_read_url, item.op, 3000, item.fields)?
    let table = response.require(Map[Any])?
    let ok = table.get("ok")?.require(Bool)?
    xsh_test.expect(ok, f"read {item.op} did not retry after a timeout: {json.encode(response)?}")?
    let result = table.get("result")?.require(List[Any])?
    xsh_test.same_int(f"timed out read {item.op} result length", result.len(), 0)?
  }
  xsh_test.same_int("timeout read accept count", settled_accepts(hung_reads.log, 10)?, 10)?
  var hang_write_actions: List[Str] = []
  for _ in range(6) {
    hang_write_actions = hang_write_actions.push(mode_action("hang", "")?)
  }
  let hung_writes = start_fake_server(rig, "hang-writes", hang_write_actions)?
  defer { stop_fake_server(hung_writes) }
  let hang_write_url = f"http://127.0.0.1:{hung_writes.port}"
  for item in write_ops {
    let response = client_probe(rig, hang_write_url, item.op, 1000, item.fields)?
    let table = response.require(Map[Any])?
    let ok = table.get("ok")?.require(Bool)?
    xsh_test.expect(!ok, f"write {item.op} retried a timeout")?
    let message = table.get("error")?.require(Str)?
    xsh_test.same(f"timed out write {item.op} error", message, "timed out")?
  }
  xsh_test.same_int("timeout write accept count", settled_accepts(hung_writes.log, 6)?, 6)?
  let close_reads = start_fake_server(rig, "close-reads", [mode_action("close", "")?, ok_empty])?
  defer { stop_fake_server(close_reads) }
  let close_read_url = f"http://127.0.0.1:{close_reads.port}"
  let recovered = client_probe(rig, close_read_url, "pending", answered_ms, "[]")?
  let recovered_table = recovered.require(Map[Any])?
  xsh_test.expect(recovered_table.get("ok")?.require(Bool)?, "read did not retry a hangup")?
  xsh_test.same_int("close read accept count", settled_accepts(close_reads.log, 2)?, 2)?
  let close_writes = start_fake_server(rig, "close-writes", [mode_action("close", "")?])?
  defer { stop_fake_server(close_writes) }
  let close_write_url = f"http://127.0.0.1:{close_writes.port}"
  let failed = client_probe(rig, close_write_url, "send", answered_ms, "[[\"to\",\"host/other\"],[\"text\",\"hello\"]]")?
  let failed_table = failed.require(Map[Any])?
  xsh_test.expect(!failed_table.get("ok")?.require(Bool)?, "write retried a hangup")?
  xsh_test.same("close write error", failed_table.get("error")?.require(Str)?, "Remote end closed connection without response")?
  xsh_test.same_int("close write accept count", settled_accepts(close_writes.log, 1)?, 1)?
  Ok(())
}

proc hook_server_retries_and_empty_state(rig: Rig) -> Result[Unit, Error] {
  let state = rig.home / ".local/state/agent-mail"
  let config_dir = rig.home / ".config/agent-mail"
  let empty_server = start_fake_server(rig, "empty", [ok_action("{\"result\":[]}")?])?
  defer { stop_fake_server(empty_server) }
  write_enrolled_config(rig, f"http://127.0.0.1:{empty_server.port}")?
  let empty = run_mail(rig, ["hook", "PostToolUse"], "m-empty")?
  xsh_test.same_int(f"empty hook exit ({empty.err})", empty.code, 0)?
  xsh_test.same("empty hook stdout", empty.out, "")?
  xsh_test.same("empty hook stderr", empty.err, "")?
  xsh_test.same_int("state mode", mode_of(state)?, 0o700)?
  xsh_test.same_int("state parent mode", mode_of(rig.home / ".local/state")?, 0o700)?
  let empty_lock = state / (hook_key("host/m-empty") + ".lock")
  xsh_test.same_int("lock mode", mode_of(empty_lock)?, 0o600)?
  let empty_cursor = state / (hook_key("host/m-empty") + ".json")
  xsh_test.expect(!path_exists(empty_cursor)?, "empty hook wrote a cursor")?
  time.sleep(time.millis(30))?
  xsh_test.same_int("empty hook accept count", accept_count(empty_server.log)?, 1)?
  let busy_error = "{\"error\":\"store is changing; retry the read\"}"
  let busy_once = start_fake_server(rig, "busy-once", [mode_action("503", busy_error)?, ok_action(pending_response("hello busy")?)?])?
  defer { stop_fake_server(busy_once) }
  configure_url(rig, f"http://127.0.0.1:{busy_once.port}")?
  let busy = run_mail(rig, ["hook", "PostToolUse"], "m-busy")?
  xsh_test.same_int(f"busy-once hook exit ({busy.err})", busy.code, 0)?
  let busy_json = json.decode(busy.out)?
  let busy_context = text_of(field_of(busy_json, "hookSpecificOutput")?, "additionalContext")?
  xsh_test.same("busy-once context", busy_context, "send from host/sender [0123456789abcdef0123456789abcdef]: hello busy")?
  let busy_cursor = state / (hook_key("host/m-busy") + ".json")
  xsh_test.same_int("busy-once cursor", busy_cursor.read_text()?.parse_int()?, 1)?
  xsh_test.same_int("busy-once cursor mode", mode_of(busy_cursor)?, 0o600)?
  time.sleep(time.millis(30))?
  xsh_test.same_int("busy-once accept count", accept_count(busy_once.log)?, 2)?
  let busy_twice = start_fake_server(rig, "busy-twice", [mode_action("503", busy_error)?, mode_action("503", busy_error)?])?
  defer { stop_fake_server(busy_twice) }
  configure_url(rig, f"http://127.0.0.1:{busy_twice.port}")?
  let busy2 = run_mail(rig, ["hook", "PostToolUse"], "m-busy2")?
  xsh_test.same_int("busy-twice exit", busy2.code, 1)?
  xsh_test.same("busy-twice stdout", busy2.out, "")?
  xsh_test.same("busy-twice stderr", busy2.err, "agent-mail: store is changing; retry the read\n")?
  xsh_test.expect(!path_exists(state / (hook_key("host/m-busy2") + ".json"))?, "busy-twice wrote a cursor")?
  time.sleep(time.millis(30))?
  xsh_test.same_int("busy-twice accept count", accept_count(busy_twice.log)?, 2)?
  let close_once = start_fake_server(rig, "close-once", [mode_action("close", "")?, ok_action(pending_response("hello again")?)?])?
  defer { stop_fake_server(close_once) }
  configure_url(rig, f"http://127.0.0.1:{close_once.port}")?
  let hangup = run_mail(rig, ["hook", "PostToolUse"], "m-hangup")?
  xsh_test.same_int(f"hangup-once exit ({hangup.err})", hangup.code, 0)?
  let hangup_json = json.decode(hangup.out)?
  let hangup_context = text_of(field_of(hangup_json, "hookSpecificOutput")?, "additionalContext")?
  xsh_test.same("hangup-once context", hangup_context, "send from host/sender [0123456789abcdef0123456789abcdef]: hello again")?
  xsh_test.same_int("hangup-once cursor", (state / (hook_key("host/m-hangup") + ".json")).read_text()?.parse_int()?, 1)?
  time.sleep(time.millis(30))?
  xsh_test.same_int("hangup-once accept count", accept_count(close_once.log)?, 2)?
  let close_twice = start_fake_server(rig, "close-twice", [mode_action("close", "")?, mode_action("close", "")?])?
  defer { stop_fake_server(close_twice) }
  configure_url(rig, f"http://127.0.0.1:{close_twice.port}")?
  let hangup2 = run_mail(rig, ["hook", "PostToolUse"], "m-hangup2")?
  xsh_test.same_int("hangup-twice exit", hangup2.code, 1)?
  xsh_test.same("hangup-twice stdout", hangup2.out, "")?
  xsh_test.same("hangup-twice stderr", hangup2.err, "agent-mail: Remote end closed connection without response\n")?
  xsh_test.expect(!path_exists(state / (hook_key("host/m-hangup2") + ".json"))?, "hangup-twice wrote a cursor")?
  time.sleep(time.millis(30))?
  xsh_test.same_int("hangup-twice accept count", accept_count(close_twice.log)?, 2)?
  let stop_busy = start_fake_server(rig, "stop-busy", [mode_action("503", busy_error)?, ok_action(asks_response("question")?)?])?
  defer { stop_fake_server(stop_busy) }
  configure_url(rig, f"http://127.0.0.1:{stop_busy.port}")?
  let stop = run_mail(rig, ["hook", "Stop"], "m-stopbusy")?
  xsh_test.same_int(f"stop-busy exit ({stop.err})", stop.code, 0)?
  let stop_json = json.decode(stop.out)?
  xsh_test.same("stop-busy decision", text_of(stop_json, "decision")?, "block")?
  xsh_test.has("stop-busy reason", text_of(stop_json, "reason")?, "question")?
  time.sleep(time.millis(30))?
  xsh_test.same_int("stop-busy accept count", accept_count(stop_busy.log)?, 2)?
  let corrupt_server = start_fake_server(rig, "corrupt", [ok_action("{\"result\":[]}")?])?
  defer { stop_fake_server(corrupt_server) }
  configure_url(rig, f"http://127.0.0.1:{corrupt_server.port}")?
  let corrupt_cursor = seed_cursor(rig, "m-corrupt", "not json{")?
  let corrupt = run_mail(rig, ["hook", "PostToolUse"], "m-corrupt")?
  xsh_test.same_int("corrupt cursor exit", corrupt.code, 1)?
  xsh_test.same("corrupt cursor stderr", corrupt.err, "agent-mail: Expecting value: line 1 column 1 (char 0)\n")?
  xsh_test.same("corrupt cursor unchanged", corrupt_cursor.read_text()?, "not json{")?
  time.sleep(time.millis(30))?
  xsh_test.same_int("corrupt cursor accept count", accept_count(corrupt_server.log)?, 0)?
  let invalid_session = run_mail(rig, ["hook", "PostToolUse"], "bad session")?
  xsh_test.same_int("invalid session exit", invalid_session.code, 1)?
  xsh_test.same("invalid session stdout", invalid_session.out, "")?
  xsh_test.same("invalid session stderr", invalid_session.err, "agent-mail: invalid name\n")?
  let credential = config_dir / "host.json"
  credential.chmod(0o644)?
  let insecure = run_mail(rig, ["hook", "PostToolUse"], "m-insecure")?
  xsh_test.same_int("insecure credential exit", insecure.code, 1)?
  xsh_test.same("insecure credential stderr", insecure.err, f"agent-mail: insecure credential: {credential.display()}\n")?
  credential.chmod(0o600)?
  let real_credential = config_dir / "real.json"
  credential.rename(to: real_credential)?
  credential.symlink(to: real_credential)?
  let linked = run_mail(rig, ["hook", "PostToolUse"], "m-linked")?
  xsh_test.same_int("symlink credential exit", linked.code, 1)?
  xsh_test.same("symlink credential stderr", linked.err, f"agent-mail: insecure credential: {credential.display()}\n")?
  credential.remove(missing_ok: false)?
  real_credential.rename(to: credential)?
  credential.chmod(0o600)?
  let backup = rig.home / ".local/state/agent-mail-real"
  state.rename(to: backup)?
  state.symlink(to: backup)?
  let linked_state = run_mail(rig, ["hook", "PostToolUse"], "m-linked-state")?
  xsh_test.same_int("symlink state exit", linked_state.code, 1)?
  xsh_test.same("symlink state stderr", linked_state.err, f"agent-mail: insecure directory: {state.display()}\n")?
  state.remove(missing_ok: false)?
  backup.rename(to: state)?
  Ok(())
}

proc hook_multiple_unicode_and_concurrency(rig: Rig) -> Result[Unit, Error] {
  enroll_rig(rig)?
  let hub = start_hub(rig)?
  defer { stop_hub(hub) }
  let state = rig.home / ".local/state/agent-mail"
  var order_ids: List[Str] = []
  for text in ["first", "second", "third"] {
    let sent = result_json(rig, ["send", "host/order", text], "sender")?
    order_ids = order_ids.push(text_of(sent, "id")?)
  }
  let ordered = run_mail(rig, ["hook", "PostToolUse"], "order")?
  xsh_test.same_int(f"ordered hook exit ({ordered.err})", ordered.code, 0)?
  xsh_test.expect(ascii_only(ordered.out), "ordered hook output is not ASCII")?
  let ordered_json = json.decode(ordered.out)?
  let ordered_context = text_of(field_of(ordered_json, "hookSpecificOutput")?, "additionalContext")?
  let expected_ordered = f"send from host/sender [{order_ids[0]}]: first\nsend from host/sender [{order_ids[1]}]: second\nsend from host/sender [{order_ids[2]}]: third"
  xsh_test.same("ordered hook context", ordered_context, expected_ordered)?
  xsh_test.same_int("ordered hook cursor", (state / (hook_key("host/order") + ".json")).read_text()?.parse_int()?, 3)?
  let unicode_text = "héllo ✓ 😀 日本語"
  let unicode_sent = result_json(rig, ["send", "host/uni", unicode_text], "sender")?
  let unicode_id = text_of(unicode_sent, "id")?
  let uni = run_mail(rig, ["hook", "PostToolUse"], "uni")?
  xsh_test.same_int(f"unicode hook exit ({uni.err})", uni.code, 0)?
  xsh_test.expect(ascii_only(uni.out), "unicode hook output is not ASCII")?
  let uni_context = text_of(field_of(json.decode(uni.out)?, "hookSpecificOutput")?, "additionalContext")?
  xsh_test.same("unicode hook context", uni_context, f"send from host/sender [{unicode_id}]: {unicode_text}")?
  let escapes = "quote \" backslash \\ tab \t bell \u{7} del \u{127}\nsecond line"
  let escaped_sent = result_json(rig, ["send", "host/esc", escapes], "sender")?
  let escaped_id = text_of(escaped_sent, "id")?
  let escaped = run_mail(rig, ["hook", "PostToolUse"], "esc")?
  xsh_test.same_int(f"escapes hook exit ({escaped.err})", escaped.code, 0)?
  xsh_test.expect(ascii_only(escaped.out), "escapes hook output is not ASCII")?
  xsh_test.same_int("escapes hook one line", escaped.out.trim().split("\n").len(), 1)?
  let escaped_context = text_of(field_of(json.decode(escaped.out)?, "hookSpecificOutput")?, "additionalContext")?
  xsh_test.same("escapes hook context", escaped_context, f"send from host/sender [{escaped_id}]: {escapes}")?
  let unicode_ask = result_json(rig, ["ask", "host/stopu", "héllo ✓"], "sender")?
  let unicode_ask_id = text_of(unicode_ask, "id")?
  let unicode_stop = run_mail(rig, ["hook", "Stop"], "stopu")?
  xsh_test.same_int(f"unicode stop exit ({unicode_stop.err})", unicode_stop.code, 0)?
  xsh_test.expect(ascii_only(unicode_stop.out), "unicode stop output is not ASCII")?
  let unicode_stop_json = json.decode(unicode_stop.out)?
  xsh_test.same("unicode stop reason", text_of(unicode_stop_json, "reason")?, f"Unanswered asks:\n{unicode_ask_id} from host/sender: héllo ✓")?
  for text in ["one", "two", "three"] {
    let _ = result_json(rig, ["send", "host/conc", text], "sender")?
  }
  var handles: List[ProcessHandle] = []
  var outputs: List[Path] = []
  var errors: List[Path] = []
  for index in range(4) {
    let out = rig.root / f"conc-{index}.out"
    let err = rig.root / f"conc-{index}.err"
    let handle = spawn_bg([MAIL.display(), "hook", "PostToolUse"], source, rig_overlay(rig, "conc"), out, err)?
    handles = handles.push(handle)
    outputs = outputs.push(out)
    errors = errors.push(err)
  }
  var index = 0
  for handle in handles {
    let done = process.wait_timeout([handle], 20s)?
    if done == null {
      let _ = handle.cancel(signal: "TERM", kill_after: 1s)
      return Err(problem("concurrent hook did not finish"))
    }
    let status = done.status
    let code = if status.signaled() { 0 - status.signal_number()? } else { status.exit_code()? }
    xsh_test.same_int(f"concurrent hook {index} exit ({errors[index].read_text()?})", code, 0)?
    xsh_test.same("concurrent hook stderr", errors[index].read_text()?, "")?
    index += 1
  }
  var delivered: List[Str] = []
  for path in outputs {
    let content = path.read_text()?
    if content.trim() != "" {
      let context = text_of(field_of(json.decode(content)?, "hookSpecificOutput")?, "additionalContext")?
      for line in context.split("\n") {
        if line.starts_with("send from host/sender [") {
          let at = line.find("]: ")
          if let found = at {
            delivered = delivered.push(line[found + 3..])
          }
        }
      }
    }
  }
  let sorted_delivered = delivered |> sort()
  xsh_test.expect(sorted_delivered == ["one", "three", "two"], f"concurrent hooks delivered {json.encode(sorted_delivered)?}")?
  xsh_test.same_int("concurrent hook cursor", (state / (hook_key("host/conc") + ".json")).read_text()?.parse_int()?, 3)?
  for entry in fs.children(state)? {
    xsh_test.same_int(f"state file mode {entry.name}", mode_of(entry.path)?, 0o600)?
  }
  xsh_test.same_int(".local/state mode", mode_of(rig.home / ".local/state")?, 0o700)?
  xsh_test.same_int("state directory mode", mode_of(state)?, 0o700)?
  Ok(())
}

proc hub_interrupt_keeps_saved_mail(rig: Rig) -> Result[Unit, Error] {
  enroll_rig(rig)?
  let hub = start_hub(rig)?
  defer { stop_hub(hub) }
  let sent = result_json(rig, ["send", "host/recipient", "saved"], "sender")?
  xsh_test.same("saved send", text_of(sent, "text")?, "saved")?
  process.kill(hub.handle.pid, "INT")?
  let done = process.wait_timeout([hub.handle], 5s)?
  if done == null {
    return Err(problem("hub ignored SIGINT"))
  }
  xsh_test.killed_by("hub SIGINT", done.status, 2)?
  let stderr = hub.err.read_text()?
  xsh_test.has("hub interrupted stderr", stderr, "interrupted; saved data is retained")?
  time.sleep(time.millis(100))?
  let restarted = start_hub(rig)?
  defer { stop_hub(restarted) }
  let pending = result_json(rig, ["pending"], "recipient")?
  xsh_test.expect(texts(pending)? == ["saved"], "saved mail did not survive the interrupted hub")?
  Ok(())
}

proc store_forward_restart_and_ack(rig: Rig) -> Result[Unit, Error] {
  enroll_rig(rig)?
  let hub = start_hub(rig)?
  defer { stop_hub(hub) }
  let _ = result_json(rig, ["send", "host/recipient", "offline"], "sender")?
  stop_hub(hub)
  time.sleep(time.millis(100))?
  let restarted = start_hub(rig)?
  defer { stop_hub(restarted) }
  let messages = result_json(rig, ["pending", "--ack"], "recipient")?
  xsh_test.expect(texts(messages)? == ["offline"], "offline message was not delivered after restart")?
  let empty = result_json(rig, ["pending", "--ack"], "recipient")?
  xsh_test.expect(texts(empty)? == [], "acknowledged messages repeated")?
  let sender = result_json(rig, ["pending"], "sender")?
  xsh_test.expect(texts(sender)? == [], "sender mailbox unexpectedly received mail")?
  Ok(())
}

proc ask_reply_cancel_stop_and_hooks(rig: Rig) -> Result[Unit, Error] {
  enroll_rig(rig)?
  let hub = start_hub(rig)?
  defer { stop_hub(hub) }
  let ask = result_json(rig, ["ask", "host/recipient", "question"], "sender")?
  let ask_id = text_of(ask, "id")?
  let stop = run_mail(rig, ["hook", "Stop"], "recipient")?
  xsh_test.same_int(f"stop exit ({stop.err})", stop.code, 0)?
  let stop_json = json.decode(stop.out)?
  xsh_test.same("stop decision", text_of(stop_json, "decision")?, "block")?
  xsh_test.has("stop reason", text_of(stop_json, "reason")?, "question")?
  let hook = run_mail(rig, ["hook", "PostToolUse"], "recipient")?
  xsh_test.same_int(f"hook exit ({hook.err})", hook.code, 0)?
  let hook_context = text_of(field_of(json.decode(hook.out)?, "hookSpecificOutput")?, "additionalContext")?
  xsh_test.has("hook context", hook_context, "question")?
  let state = rig.home / ".local/state/agent-mail"
  xsh_test.same_int("state mode", mode_of(state)?, 0o700)?
  for entry in fs.children(state)? {
    xsh_test.same_int(f"state entry mode {entry.name}", mode_of(entry.path)?, 0o600)?
  }
  let second_hook = run_mail(rig, ["hook", "UserPromptSubmit"], "recipient")?
  xsh_test.same_int(f"repeat hook exit ({second_hook.err})", second_hook.code, 0)?
  xsh_test.same("repeat hook stdout", second_hook.out.trim(), "")?
  let reply = result_json(rig, ["reply", ask_id, "answer"], "recipient")?
  xsh_test.same("reply text", text_of(reply, "text")?, "answer")?
  let stop_after = run_mail(rig, ["hook", "Stop"], "recipient")?
  xsh_test.same_int(f"stop after reply exit ({stop_after.err})", stop_after.code, 0)?
  xsh_test.same("stop after reply stdout", stop_after.out.trim(), "")?
  let answer = result_json(rig, ["pending"], "sender")?
  xsh_test.expect(texts(answer)? == ["answer"], "reply did not reach the asker")?
  let ask2 = result_json(rig, ["ask", "host/recipient", "cancel me"], "sender")?
  let ask2_id = text_of(ask2, "id")?
  let cancelled = result_json(rig, ["cancel", ask2_id], "sender")?
  xsh_test.same("cancel status", text_of(cancelled, "status")?, "cancelled")?
  let stop_cancelled = run_mail(rig, ["hook", "Stop"], "recipient")?
  xsh_test.same_int(f"stop after cancel exit ({stop_cancelled.err})", stop_cancelled.code, 0)?
  xsh_test.same("stop after cancel stdout", stop_cancelled.out.trim(), "")?
  let prompt = run_mail(rig, ["hook", "UserPromptSubmit"], "recipient")?
  xsh_test.same_int(f"prompt hook exit ({prompt.err})", prompt.code, 0)?
  let prompt_context = text_of(field_of(json.decode(prompt.out)?, "hookSpecificOutput")?, "additionalContext")?
  xsh_test.has("prompt hook context", prompt_context, "cancel me")?
  let final_hook = run_mail(rig, ["hook", "PostToolUse"], "recipient")?
  xsh_test.same_int(f"final hook exit ({final_hook.err})", final_hook.code, 0)?
  xsh_test.same("final hook stdout", final_hook.out.trim(), "")?
  Ok(())
}

proc alias_and_recovery(rig: Rig) -> Result[Unit, Error] {
  enroll_rig(rig)?
  let hub = start_hub(rig)?
  defer { stop_hub(hub) }
  let named = result_json(rig, ["name", "editor"], "recipient")?
  xsh_test.same("alias result", text_of(named, "alias")?, "host/editor")?
  let conflict = run_mail(rig, ["name", "editor"], "other")?
  xsh_test.expect(conflict.code != 0, "duplicate alias succeeded")?
  xsh_test.has("alias conflict error", conflict.err, "alias already in use")?
  let _ = result_json(rig, ["send", "host/editor", "alias message"], "sender")?
  let delivered = result_json(rig, ["pending", "--ack"], "recipient")?
  xsh_test.expect(texts(delivered)? == ["alias message"], "alias delivery failed")?
  stop_hub(hub)
  time.sleep(time.millis(100))?
  let message = "{\"id\":\"recovered\",\"from\":\"host/sender\",\"to\":\"host/recipient\",\"type\":\"ask\",\"text\":\"recover me\",\"time\":0}"
  let ask = "{\"from\":\"host/sender\",\"to\":\"host/recipient\",\"text\":\"recover me\",\"status\":\"open\"}"
  let transaction = rig.state / "transaction.json"
  transaction.write("{\"id\":\"recovered\",\"ask\":" + ask + ",\"message\":" + message + "}", mode: 0o600)?
  transaction.chmod(0o600)?
  let restarted = start_hub(rig)?
  defer { stop_hub(restarted) }
  let stop = run_mail(rig, ["hook", "Stop"], "recipient")?
  xsh_test.same_int(f"recovery stop exit ({stop.err})", stop.code, 0)?
  xsh_test.has("recovery stop reason", stop.out, "recover me")?
  let pending = result_json(rig, ["pending", "--ack"], "recipient")?
  xsh_test.expect(texts(pending)? == ["recover me"], "recovered message was not delivered")?
  let _ = result_json(rig, ["reply", "recovered", "recovered reply"], "recipient")?
  let reply = result_json(rig, ["pending", "--ack"], "sender")?
  xsh_test.expect(texts(reply)? == ["recovered reply"], "recovering the ask did not allow a reply")?
  xsh_test.expect(!path_exists(transaction)?, "recovered transaction file remains")?
  Ok(())
}

proc auth_permissions_and_host_boundary(rig: Rig) -> Result[Unit, Error] {
  enroll_rig(rig)?
  let hub = start_hub(rig)?
  defer { stop_hub(hub) }
  let _ = result_json(rig, ["send", "host/recipient", "private"], "sender")?
  let credential_path = rig.home / ".config/agent-mail/host.json"
  let credential = json.decode(credential_path.read_text()?)?.require(Map[Any])?
  let token = credential.get("token")?.require(Str)?
  xsh_test.same_int("state mode", mode_of(rig.state)?, 0o700)?
  for entry in fs.walk(rig.state, gitignore: false, hidden: true, stat: true)? {
    let expected = if entry.kind == "dir" { 0o700 } else { 0o600 }
    xsh_test.same_int(f"state node mode {entry.path.display()}", mode_of(entry.path)?, expected)?
  }
  let empty = raw_http(rig, "GET", "/pending?identity=other%2Fsession", "", "")?
  xsh_test.same_int("missing token status", empty.status, 401)?
  xsh_test.has("missing token body", empty.body, "unauthorized")?
  let wrong = raw_http(rig, "GET", "/pending?identity=other%2Fsession", "wrong", "")?
  xsh_test.same_int("wrong token status", wrong.status, 401)?
  xsh_test.has("wrong token body", wrong.body, "unauthorized")?
  let cross = raw_http(rig, "GET", "/pending?identity=other%2Fsession", token, "")?
  xsh_test.same_int("cross-host status", cross.status, 403)?
  xsh_test.has("cross-host body", cross.body, "identity belongs to another host")?
  let anonymous = raw_http(rig, "GET", "/pending?identity=host%2Fsender", "", "")?
  xsh_test.same_int("anonymous status", anonymous.status, 401)?
  let cross_post = raw_http(rig, "POST", "/command", token, "{\"op\":\"whoami\",\"identity\":\"other/session\"}")?
  xsh_test.same_int("cross-host post status", cross_post.status, 403)?
  xsh_test.has("cross-host post body", cross_post.body, "identity belongs to another host")?
  let invalid_json = raw_http(rig, "POST", "/command", token, "{bad")?
  xsh_test.same_int("invalid JSON status", invalid_json.status, 400)?
  xsh_test.has("invalid JSON body", invalid_json.body, "invalid request")?
  let non_object = raw_http(rig, "POST", "/command", token, "[]")?
  xsh_test.same_int("non-object status", non_object.status, 400)?
  let bad_cursor = raw_http(rig, "GET", "/pending?identity=host%2Fsender&after=bad", token, "")?
  xsh_test.same_int("bad cursor status", bad_cursor.status, 400)?
  xsh_test.has("bad cursor body", bad_cursor.body, "invalid cursor")?
  let oversized = raw_http(rig, "POST", "/command", token, "", "1048577")?
  xsh_test.same_int("oversized status", oversized.status, 400)?
  xsh_test.has("oversized body", oversized.body, "invalid request")?
  let pending = raw_http(rig, "GET", "/pending?identity=host%2Fsender", token, "")?
  xsh_test.same_int("authorized read status", pending.status, 200)?
  xsh_test.has("authorized read body", pending.body, "\"result\"")?
  Ok(())
}

proc ancestor_sessions_route_separately(rig: Rig) -> Result[Unit, Error] {
  enroll_rig(rig)?
  let hub = start_hub(rig)?
  defer { stop_hub(hub) }
  let compiler = process.which("cc")?
  let executable = rig.root / "claude"
  let source_file = rig.root / "claude.c"
  source_file.write(r"""#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
#include <unistd.h>
static int run_mail(char *const arguments[], const char *outfile) {
    int fds[2];
    if (pipe(fds) != 0) return 1;
    pid_t pid = fork();
    if (pid == 0) {
        close(fds[0]);
        dup2(fds[1], 1);
        close(fds[1]);
        int nullfd = open("/dev/null", O_WRONLY);
        if (nullfd >= 0) { dup2(nullfd, 2); close(nullfd); }
        execvp(getenv("MAIL"), arguments);
        _exit(127);
    }
    if (pid < 0) { close(fds[0]); close(fds[1]); return 1; }
    close(fds[1]);
    int out = open(outfile, O_WRONLY | O_CREAT | O_TRUNC, 0600);
    if (out < 0) return 1;
    char buffer[4096];
    ssize_t count;
    while ((count = read(fds[0], buffer, sizeof buffer)) > 0) write(out, buffer, count);
    close(fds[0]);
    close(out);
    int status = 0;
    if (waitpid(pid, &status, 0) < 0) return 1;
    return WIFEXITED(status) ? WEXITSTATUS(status) : 1;
}
int main(void) {
    char *whoami[] = {"agent-mail", "whoami", "--json", (char *)0};
    if (run_mail(whoami, getenv("SESSION_OUT")) != 0) return 1;
    char *go = getenv("SESSION_GO");
    while (access(go, F_OK) != 0) usleep(10000);
    char *pending[] = {"agent-mail", "pending", "--json", (char *)0};
    if (run_mail(pending, getenv("PENDING_OUT")) != 0) return 1;
    return 0;
}
""")?
  let compile = xsh_test.exec([compiler.display(), "-o", executable.display(), source_file.display()], source, limit: 60s)?
  xsh_test.same_int(f"compile ancestor fixture ({compile.err})", compile.code, 0)?
  var handles: List[ProcessHandle] = []
  var session_outs: List[Path] = []
  var go_files: List[Path] = []
  var pending_outs: List[Path] = []
  var error_files: List[Path] = []
  for index in range(2) {
    let out1 = rig.root / f"session-{index}.json"
    let go = rig.root / f"go-{index}"
    let out2 = rig.root / f"pending-{index}.json"
    let err = rig.root / f"ancestor-{index}.err"
    var extra: Map[Str] = {}
    extra["MAIL"] = MAIL.display()
    extra["SESSION_OUT"] = out1.display()
    extra["SESSION_GO"] = go.display()
    extra["PENDING_OUT"] = out2.display()
    let handle = spawn_bg([executable.display()], source, rig_overlay(rig, "", extra), rig.root / f"ancestor-{index}.out", err, p"/dev/null", ["AGENT_MAIL_SESSION"])?
    handles = handles.push(handle)
    session_outs = session_outs.push(out1)
    go_files = go_files.push(go)
    pending_outs = pending_outs.push(out2)
    error_files = error_files.push(err)
  }
  for out in session_outs {
    for _ in range(200) {
      if path_exists(out)? {
        let content = out.read_text() ?? ""
        if content.trim() != "" {
          break
        }
      }
      time.sleep(time.millis(25))?
    }
  }
  var addresses: List[Str] = []
  for out in session_outs {
    let content = out.read_text()?
    if content.trim() == "" {
      return Err(problem("ancestor fixture produced no whoami output"))
    }
    let parsed = json.decode(content)?
    addresses = addresses.push(text_of(parsed, "identity")?)
  }
  xsh_test.expect(addresses[0] != addresses[1], "ancestor sessions received the same identity")?
  let _ = result_json(rig, ["send", addresses[0], "first"], "sender")?
  let _ = result_json(rig, ["send", addresses[1], "second"], "sender")?
  for go in go_files {
    go.write("")?
  }
  for out in pending_outs {
    for _ in range(200) {
      if path_exists(out)? {
        let content = out.read_text() ?? ""
        if content.trim() != "" {
          break
        }
      }
      time.sleep(time.millis(25))?
    }
  }
  let first_result = json.decode(pending_outs[0].read_text()?)?
  let second_result = json.decode(pending_outs[1].read_text()?)?
  xsh_test.expect(texts(first_result)? == ["first"], "first ancestor session got the wrong mailbox")?
  xsh_test.expect(texts(second_result)? == ["second"], "second ancestor session got the wrong mailbox")?
  var index = 0
  for handle in handles {
    let done = process.wait_timeout([handle], 5s)?
    if done == null {
      let _ = handle.cancel(signal: "TERM", kill_after: 1s)
      return Err(problem("ancestor fixture did not exit"))
    }
    xsh_test.same_int(f"ancestor fixture {index} stderr", error_files[index].read_text()?.byte_len(), 0)?
    index += 1
  }
  Ok(())
}

type HarnessHooks = {name: Str, hooks: Map[Any]}
type McpToolReply = {text: Str, notifications: List[Any], rest: Bytes}

proc mcp_tool(mcp: McpProc, buffer: Bytes, id_value: Int, name: Str, arguments: Any) -> Result[McpToolReply, Error] {
  var params: Map[Any] = {}
  params["name"] = name
  params["arguments"] = arguments
  let reply = mcp_request(mcp, buffer, id_value, "tools/call", params)?
  let result = field_of(reply.message, "result")?
  let content = field_of(result, "content")?.require(List[Any])?
  if content.len() < 1 {
    return Err(problem(f"tools/call {name} returned no content"))
  }
  let text = field_of(content[0], "text")?.require(Str)?
  Ok(McpToolReply(text: text, notifications: reply.notifications, rest: reply.rest))
}

proc merge_notifications(current: List[Any], extra: List[Any]) -> List[Any] {
  var result = current
  for item in extra {
    result = result.push(item)
  }
  result
}

# No hub listens on the rig's port, so each look for mail is refused and is an error for stderr.
proc mcp_unread_stderr(rig: Rig) -> Result[Unit, Error] {
  write_enrolled_config(rig, rig.url)?
  let mcp = mcp_start(rig, "recipient", "unread", unread: true)?
  defer { mcp_close(mcp) }
  let empty: Map[Any] = {}
  var buffer = mcp_request(mcp, bytes.from_text(""), 1, "initialize", empty)?.rest
  for id in [2, 3] {
    time.sleep(1s)?
    buffer = mcp_request(mcp, buffer, id, "tools/list", empty)?.rest
  }
  Ok(())
}

# Requests that arrive together are split at their lines, and a read that ends inside a character is put together again.
proc mcp_reads_accented_requests(rig: Rig) -> Result[Unit, Error] {
  enroll_rig(rig)?
  let hub = start_hub(rig)?
  defer { stop_hub(hub) }
  # Reads take 65536 bytes, so at least one of three ends inside a three-byte character.
  let texts = ["José’s café — déjà vu", "second", "€".repeat(70000)?]
  var input = ""
  for index in range(texts.len()) {
    input += json.encode({jsonrpc: "2.0", id: index, method: "ping", params: {text: texts[index]}})? + "\n"
  }
  let ran = xsh_test.exec([MAIL.display(), "mcp"], source, overlay: rig_overlay(rig, "reader"), input: input, limit: 30s)?
  xsh_test.same_int(ran.err, ran.code, 0)?
  let ids = [field_of(json.decode(line)?, "id")?.require(Int)? for line in ran.out.lines()]
  xsh_test.expect(ids == [0, 1, 2], f"answered requests: {json.encode(ids)?}")
}

proc mcp_basic(rig: Rig) -> Result[Unit, Error] {
  enroll_rig(rig)?
  let hub = start_hub(rig)?
  defer { stop_hub(hub) }
  let mcp = mcp_start(rig, "recipient", "main")?
  defer { mcp_close(mcp) }
  var buffer = bytes.from_text("")
  var notifications: List[Any] = []
  var init_params: Map[Any] = {}
  init_params["protocolVersion"] = "2025-06-18"
  var capabilities: Map[Any] = {}
  init_params["capabilities"] = capabilities
  let initialized = mcp_request(mcp, buffer, 1, "initialize", init_params)?
  buffer = initialized.rest
  notifications = merge_notifications(notifications, initialized.notifications)
  let init_result = field_of(initialized.message, "result")?
  let init_capabilities = field_of(init_result, "capabilities")?
  let experimental = field_of(init_capabilities, "experimental")?.require(Map[Any])?
  xsh_test.expect("claude/channel" in experimental, "MCP initialize did not advertise claude/channel")?
  let listed = mcp_request(mcp, buffer, 2, "tools/list", capabilities)?
  buffer = listed.rest
  notifications = merge_notifications(notifications, listed.notifications)
  let tools = field_of(field_of(listed.message, "result")?, "tools")?.require(List[Any])?
  var names: List[Str] = []
  for tool in tools {
    names = names.push(text_of(tool, "name")?)
  }
  xsh_test.expect(names == ["send", "ask", "reply", "pending", "whoami", "list"], f"MCP tools/list names: {json.encode(names)?}")?
  let empty_arguments: Map[Any] = {}
  let whoami = mcp_tool(mcp, buffer, 3, "whoami", empty_arguments)?
  buffer = whoami.rest
  notifications = merge_notifications(notifications, whoami.notifications)
  xsh_test.has("MCP whoami", whoami.text, "host/recipient")?
  let listed_ids = mcp_tool(mcp, buffer, 4, "list", empty_arguments)?
  buffer = listed_ids.rest
  notifications = merge_notifications(notifications, listed_ids.notifications)
  xsh_test.has("MCP list", listed_ids.text, "host/recipient")?
  var send_args: Map[Any] = {}
  send_args["to"] = "host/sender"
  send_args["text"] = "from mcp"
  let sent = mcp_tool(mcp, buffer, 5, "send", send_args)?
  buffer = sent.rest
  notifications = merge_notifications(notifications, sent.notifications)
  let _ = json.decode(sent.text)?
  var ask_args: Map[Any] = {}
  ask_args["to"] = "host/sender"
  ask_args["text"] = "mcp question"
  let asked = mcp_tool(mcp, buffer, 6, "ask", ask_args)?
  buffer = asked.rest
  notifications = merge_notifications(notifications, asked.notifications)
  let question = json.decode(asked.text)?.require(Map[Any])?
  let question_id = question.get("id")?.require(Str)?
  let _ = result_json(rig, ["reply", question_id, "mcp answer"], "sender")?
  let incoming = result_json(rig, ["ask", "host/recipient", "reply by mcp"], "sender")?
  let incoming_id = text_of(incoming, "id")?
  var reply_args: Map[Any] = {}
  reply_args["id"] = incoming_id
  reply_args["text"] = "mcp reply"
  let replied = mcp_tool(mcp, buffer, 7, "reply", reply_args)?
  buffer = replied.rest
  notifications = merge_notifications(notifications, replied.notifications)
  let pending = mcp_tool(mcp, buffer, 8, "pending", empty_arguments)?
  buffer = pending.rest
  notifications = merge_notifications(notifications, pending.notifications)
  let pending_items = json.decode(pending.text)?.require(List[Any])?
  var pending_texts: List[Str] = []
  for item in pending_items {
    pending_texts = pending_texts.push(text_of(item, "text")?)
  }
  xsh_test.expect((pending_texts |> sort()) == ["mcp answer", "reply by mcp"], f"MCP pending result: {json.encode(pending_texts)?}")?
  let deadline = time.monotonic()? + 8000000000
  while notifications.len() < 2 and time.monotonic()? < deadline {
    let remaining_ns = deadline - time.monotonic()?
    let wait_ms = if remaining_ns / 1000000 < 1 { 1 } else { remaining_ns / 1000000 }
    let got = mcp_read_line(mcp.reader, buffer, wait_ms)?
    if got.timed_out {
      break
    }
    buffer = got.rest
    if got.line.trim() != "" {
      notifications = notifications.push(json.decode(got.line)?)
    }
  }
  xsh_test.same_int("MCP notification count", notifications.len(), 2)?
  var notification_methods: List[Str] = []
  var notified_texts: List[Str] = []
  for notification in notifications {
    notification_methods = notification_methods.push(text_of(notification, "method")?)
    let content = text_of(field_of(notification, "params")?, "content")?
    let message = json.decode(content)?
    notified_texts = notified_texts.push(text_of(message, "text")?)
  }
  xsh_test.same_int("MCP notification methods", notification_methods.len(), 2)?
  for method in notification_methods {
    xsh_test.same("MCP notification method", method, "notifications/claude/channel")?
  }
  xsh_test.expect((notified_texts |> sort()) == ["mcp answer", "reply by mcp"], f"MCP notified texts: {json.encode(notified_texts)?}")?
  let quiet = mcp_read_line(mcp.reader, buffer, 3500)?
  xsh_test.expect(quiet.timed_out, "MCP emitted an unexpected extra notification")?
  buffer = quiet.rest
  let _ = unix.close_fd(mcp.writer)
  let exit_code = mcp_wait_exit(mcp)?
  xsh_test.same_int("MCP exit after stdin close", exit_code, 0)?
  xsh_test.same("MCP stderr", mcp.err.read_text()?, "")?
  Ok(())
}

proc schema_reject(mcp: McpProc, buffer: Bytes, id_value: Int, label: Str, name: Str, arguments: Any) -> Result[Bytes, Error] {
  var params: Map[Any] = {}
  params["name"] = name
  params["arguments"] = arguments
  let reply = mcp_request(mcp, buffer, id_value, "tools/call", params)?
  let error_value = field_of(reply.message, "error")?
  let code = field_of(error_value, "code")?.require(Int)?
  xsh_test.same_int(f"{label}: error code", code, -32602)?
  Ok(reply.rest)
}

proc mcp_schema(rig: Rig) -> Result[Unit, Error] {
  enroll_rig(rig)?
  let hub = start_hub(rig)?
  defer { stop_hub(hub) }
  let mcp = mcp_start(rig, "recipient", "schema")?
  defer { mcp_close(mcp) }
  var buffer = bytes.from_text("")
  var empty: Map[Any] = {}
  let initialized = mcp_request(mcp, buffer, 0, "initialize", empty)?
  buffer = initialized.rest
  let incoming = result_json(rig, ["ask", "host/recipient", "still open"], "sender")?
  let incoming_id = text_of(incoming, "id")?
  var args: Map[Any] = {}
  args["op"] = "cancel"
  args["id"] = incoming_id
  buffer = schema_reject(mcp, buffer, 1, "whoami extra", "whoami", args)?
  args = {}
  args["to"] = "host/sender"
  args["text"] = "spoofed"
  args["identity"] = "host/other"
  buffer = schema_reject(mcp, buffer, 2, "send identity", "send", args)?
  args = {}
  args["to"] = 5
  args["text"] = "typed"
  buffer = schema_reject(mcp, buffer, 3, "send number", "send", args)?
  args = {}
  args["to"] = "host/sender"
  buffer = schema_reject(mcp, buffer, 4, "send missing", "send", args)?
  args = {}
  args["ack"] = "yes"
  buffer = schema_reject(mcp, buffer, 5, "pending string", "pending", args)?
  args = {}
  args["ack"] = 1
  buffer = schema_reject(mcp, buffer, 6, "pending number", "pending", args)?
  args = {}
  args["id"] = incoming_id
  args["text"] = null
  buffer = schema_reject(mcp, buffer, 7, "reply null", "reply", args)?
  let sender_pending = result_json(rig, ["pending"], "sender")?
  xsh_test.expect(texts(sender_pending)? == [], "schema rejection let a spoofed message through")?
  let recipient_pending = result_json(rig, ["pending"], "recipient")?
  xsh_test.expect(texts(recipient_pending)? == ["still open"], "schema rejection changed the recipient mailbox")?
  var final_args: Map[Any] = {}
  final_args["ack"] = false
  let final = mcp_tool(mcp, buffer, 99, "pending", final_args)?
  buffer = final.rest
  let final_items = json.decode(final.text)?.require(List[Any])?
  if final_items.len() < 1 {
    return Err(problem("MCP pending ack=false returned no messages"))
  }
  xsh_test.same("MCP pending ack=false text", text_of(final_items[0], "text")?, "still open")?
  let _ = unix.close_fd(mcp.writer)
  let exit_code = mcp_wait_exit(mcp)?
  xsh_test.same_int("schema MCP exit", exit_code, 0)?
  Ok(())
}

proc agent_mail_check_statuses(rig: Rig) -> Result[Unit, Error] {
  enroll_rig(rig)?
  let hub = start_hub(rig)?
  defer { stop_hub(hub) }
  let empty = run_check(rig, [], "recipient")?
  xsh_test.same_int("check empty exit", empty.code, 0)?
  xsh_test.same("check empty stdout", empty.out, "[]\n")?
  xsh_test.same("check empty stderr", empty.err, "")?
  let _ = result_json(rig, ["send", "host/recipient", "wake up"], "sender")?
  for _ in range(2) {
    let checked = run_check(rig, [], "recipient")?
    xsh_test.same_int("check pending exit", checked.code, 3)?
    xsh_test.same("check pending stderr", checked.err, "")?
    xsh_test.expect(texts(json.decode(checked.out)?)? == ["wake up"], "check did not report pending mail")?
  }
  let acked = run_check(rig, ["--ack"], "recipient")?
  xsh_test.same_int("check ack exit", acked.code, 3)?
  xsh_test.expect(texts(json.decode(acked.out)?)? == ["wake up"], "check --ack did not report pending mail")?
  let drained = run_check(rig, [], "recipient")?
  xsh_test.same_int("check drained exit", drained.code, 0)?
  xsh_test.same("check drained stdout", drained.out, "[]\n")?
  let drained_ack = run_check(rig, ["--ack"], "recipient")?
  xsh_test.same_int("check drained ack exit", drained_ack.code, 0)?
  xsh_test.same("check drained ack stdout", drained_ack.out, "[]\n")?
  let pending = result_json(rig, ["pending"], "recipient")?
  xsh_test.expect(texts(pending)? == [], "check --ack did not advance the mailbox cursor")?
  for bad_args in [["--nope"], ["--ack", "--ack"]] {
    let bad = run_check(rig, bad_args, "recipient")?
    xsh_test.same_int(f"check bad option {bad_args.join(separator: " ")} exit", bad.code, 2)?
    xsh_test.same("check bad option stdout", bad.out, "")?
  }
  let bin = command_path(rig)?
  let other_home = rig.root / "nohome"
  other_home.mkdir()?
  var overlay = rig_overlay(rig, "probe")
  overlay["HOME"] = other_home.display()
  overlay["XDG_CONFIG_HOME"] = other_home.display()
  overlay["XDG_STATE_HOME"] = other_home.display()
  overlay["PATH"] = f"{bin.display()}:{env.get_or("PATH", "/usr/bin:/bin")?}"
  let failed = xsh_test.exec(["/bin/sh", CHECK.display()], source, overlay: overlay, limit: 30s)?
  xsh_test.same_int("check unenrolled exit", failed.code, 1)?
  xsh_test.same("check unenrolled stdout", failed.out, "")?
  xsh_test.has("check unenrolled stderr", failed.err, "host.json")?
  Ok(())
}

proc every_enabled_harness_has_declared_wakeup(rig: Rig) -> Result[Unit, Error] {
  let switches = json.decode((source / "harnesses.json").read_text()?)?.require(Map[Any])?
  let not_harnesses = ["subagent-bridge", "fx-worker", "xfx-worker", "xfx", "pi-codex-api", "xfx-subscription", "opencode-go", "devin-free", "deepseek", "openrouter", "vercel-token-pass"]
  let declared = ["claude", "codex", "pi", "opencode", "devin", "antigravity", "copilot", "fx", "grok", "muse"]
  var missing: List[Str] = []
  for key in switches.keys() {
    let name = key.require(Str)?
    continue when name == "bridge-route-order"
    let enabled = switches.get(key)?.require(Bool)?
    if enabled and !(name in not_harnesses) and !(name in declared) {
      missing = missing.push(name)
    }
  }
  let sorted_missing = missing |> sort()
  xsh_test.expect(sorted_missing == [], f"harnesses without a declared wakeup path: {json.encode(sorted_missing)?}")?
  Ok(())
}

proc find_hook_command(hooks: Map[Any], event: Str, harness: Str) -> Result[Str, Error] {
  let groups = hooks.get(event)?.require(List[Any])?
  var found: List[Str] = []
  for group in groups {
    let table = group.require(Map[Any])?
    let entries = table.get("hooks")?.require(List[Any])?
    for entry in entries {
      let item = entry.require(Map[Any])?
      let command = item.get("command")?.require(Str)?
      if f"agent-mail hook {event}" in command {
        found = found.push(command)
        # A hub that does not answer would hold up each tool call for a minute.
        xsh_test.same_int(f"{harness} {event} hook timeout", json.get(item, ["timeout"], 0).require(Int)?, 10)?
      }
    }
  }
  xsh_test.same_int(f"{harness} {event} hook registration count", found.len(), 1)?
  Ok(found[0])
}

proc fire_registered_hook(rig: Rig, bin: Path, harness: Str, hooks: Map[Any], event: Str, session: Str) -> Result[Map[Any], Error] {
  let command = find_hook_command(hooks, event, harness)?
  var overlay = rig_overlay(rig, session)
  overlay["PATH"] = f"{bin.display()}:{env.get_or("PATH", "/usr/bin:/bin")?}"
  let ran = xsh_test.exec(["/bin/sh", "-c", command], source, overlay: overlay, input: "{}", limit: 30s)?
  xsh_test.same_int(f"{harness} {event} hook exit ({ran.err})", ran.code, 0)?
  xsh_test.same(f"{harness} {event} hook stderr", ran.err, "")?
  if ran.out.trim() == "" {
    var empty: Map[Any] = {}
    return Ok(empty)
  }
  json.decode(ran.out)?.require(Map[Any])
}

proc claude_and_codex_hooks_surface_mail(rig: Rig) -> Result[Unit, Error] {
  enroll_rig(rig)?
  let hub = start_hub(rig)?
  defer { stop_hub(hub) }
  let bin = command_path(rig)?
  let claude_config = json.decode((source / "dotfiles/base/.claude/settings.json").read_text()?)?.require(Map[Any])?
  let claude_hooks = claude_config.get("hooks")?.require(Map[Any])?
  let codex_config = toml.decode((source / "dotfiles/base/.codex/config.toml").read_text()?)?.require(Map[Any])?
  let codex_hooks = codex_config.get("hooks")?.require(Map[Any])?
  let harnesses = [HarnessHooks(name: "claude", hooks: claude_hooks), HarnessHooks(name: "codex", hooks: codex_hooks)]
  for harness in harnesses {
    let session = "wake-" + harness.name
    let _ = result_json(rig, ["send", f"host/{session}", "queued before the prompt"], "sender")?
    let prompt = fire_registered_hook(rig, bin, harness.name, harness.hooks, "UserPromptSubmit", session)?
    let prompt_output = prompt.get("hookSpecificOutput")?.require(Map[Any])?
    xsh_test.same(f"{harness.name} prompt event", text_of(prompt_output, "hookEventName")?, "UserPromptSubmit")?
    xsh_test.has(f"{harness.name} prompt context", text_of(prompt_output, "additionalContext")?, "queued before the prompt")?
    let idle = fire_registered_hook(rig, bin, harness.name, harness.hooks, "PostToolUse", session)?
    xsh_test.same_int(f"{harness.name} idle tool hook output", idle.len(), 0)?
    let _ = result_json(rig, ["send", f"host/{session}", "arrived during the turn"], "sender")?
    let tool = fire_registered_hook(rig, bin, harness.name, harness.hooks, "PostToolUse", session)?
    let tool_output = tool.get("hookSpecificOutput")?.require(Map[Any])?
    xsh_test.same(f"{harness.name} tool event", text_of(tool_output, "hookEventName")?, "PostToolUse")?
    let tool_context = text_of(tool_output, "additionalContext")?
    xsh_test.same_int(f"{harness.name} tool context count", tool_context.split("arrived during the turn").len() - 1, 1)?
    xsh_test.lacks(f"{harness.name} tool context repeat", tool_context, "queued before the prompt")?
    let clear_stop = fire_registered_hook(rig, bin, harness.name, harness.hooks, "Stop", session)?
    xsh_test.same_int(f"{harness.name} clear stop output", clear_stop.len(), 0)?
    let _ = result_json(rig, ["ask", f"host/{session}", "still open at stop"], "sender")?
    let stop = fire_registered_hook(rig, bin, harness.name, harness.hooks, "Stop", session)?
    xsh_test.same(f"{harness.name} stop decision", text_of(stop, "decision")?, "block")?
    xsh_test.has(f"{harness.name} stop reason", text_of(stop, "reason")?, "still open at stop")?
  }
  Ok(())
}

type PiMail = {customType: Str, content: Str}
type PiMessage = {message: PiMail}
type PiStep = {value: Any, exec: List[Any]}
type PiReport = {events: List[Str], steps: List[PiStep]}

proc pi_extension_and_opencode_poll_wakeup(rig: Rig) -> Result[Unit, Error] {
  enroll_rig(rig)?
  let hub = start_hub(rig)?
  defer { stop_hub(hub) }
  let bin = command_path(rig)?
  let _ = result_json(rig, ["send", "host/recipient", "queued for pi"], "sender")?
  let node = match process.which("node") {
    Ok(path) => path.display()
    Err(_) => ""
  }
  if node != "" {
    var overlay = rig_overlay(rig, "recipient")
    overlay["PATH"] = f"{bin.display()}:{env.get_or("PATH", "/usr/bin:/bin")?}"
    let turns: List[Any] = [{event: "before_agent_start"}, {event: "before_agent_start"}, {event: "before_agent_start", env: {USR_SCOPED_WORKER: "1"}}]
    let ran = xsh_test.exec(["node", (source / "tools/pi/extension-host.mjs").display(), (source / "dotfiles/base/.pi/agent/extensions/agent-mail.js").display()], source, overlay: overlay, input: json.encode(turns)?, limit: 60s)?
    xsh_test.same_int(f"pi wakeup exit ({ran.err})", ran.code, 0)?
    xsh_test.same(f"pi wakeup stderr ({ran.out})", ran.err, "")?
    let woken = json.decode(ran.out)?.require(PiReport)?
    xsh_test.expect(woken.events == ["before_agent_start"], f"pi mail events: {woken.events.join(",")}")?
    let first = woken.steps[0].value.require(PiMessage)?.message
    xsh_test.same("pi mail type", first.customType, "usr-agent-mail")?
    xsh_test.expect(regex.compile("^send from host/sender \\[[0-9a-f]{32}\\]: queued for pi$")?.matches(first.content), f"pi mail: {first.content}")?
    xsh_test.expect(woken.steps[1].value == null, "pi repeats acknowledged mail")?
    xsh_test.expect(woken.steps[2].value == null and woken.steps[2].exec.is_empty(), "a scoped pi worker checks mail")?
  }
  let opencode = json.decode((source / "dotfiles/base/.config/opencode/opencode.json").read_text()?)?.require(Map[Any])?
  let mcp_entry = opencode.get("mcp")?.require(Map[Any])?.get("servers")?.require(Map[Any])?.get("agent-mail")?.require(Map[Any])?
  let command = mcp_entry.get("command")?.require(List[Any])?
  xsh_test.same_int("opencode command length", command.len(), 2)?
  xsh_test.same("opencode command name", command[0].require(Str)?, "agent-mail")?
  xsh_test.same("opencode command argument", command[1].require(Str)?, "mcp")?
  var row = ""
  for line in (source / "docs/mail.md").read_text()?.split("\n") {
    if line.starts_with("| OpenCode | No hook runs") {
      row = line
    }
  }
  xsh_test.expect(row != "", "docs/mail.md has no OpenCode poll row")?
  for phrase in ["start of each turn", "before reporting completion", "pending", "ack", "agent-mail-check"] {
    xsh_test.has(f"OpenCode poll row phrase {phrase}", row, phrase)?
  }
  let _ = result_json(rig, ["send", "host/recipient", "poll me"], "sender")?
  let polled = result_json(rig, ["pending"], "recipient")?
  xsh_test.expect(texts(polled)? == ["poll me"], "recipient pending did not return the polling message")?
  let checked = run_check(rig, [], "recipient")?
  xsh_test.same_int("polling check exit", checked.code, 3)?
  xsh_test.expect(texts(json.decode(checked.out)?)? == ["poll me"], "agent-mail-check did not report the polling message")?
  let acked = run_check(rig, ["--ack"], "recipient")?
  xsh_test.same_int("polling check ack exit", acked.code, 3)?
  let drained = result_json(rig, ["pending"], "recipient")?
  xsh_test.expect(texts(drained)? == [], "polling check --ack did not advance the cursor")?
  Ok(())
}

proc hook_cursor_validation(rig: Rig) -> Result[Unit, Error] {
  enroll_rig(rig)?
  let hub = start_hub(rig)?
  defer { stop_hub(hub) }
  let state = rig.home / ".local/state/agent-mail"
  let negative_cursor = seed_cursor(rig, "neg", "-1")?
  let negative = run_mail(rig, ["hook", "PostToolUse"], "neg")?
  xsh_test.same_int("negative cursor exit", negative.code, 1)?
  xsh_test.same("negative cursor stdout", negative.out, "")?
  xsh_test.same("negative cursor stderr", negative.err, "agent-mail: invalid cursor\n")?
  xsh_test.same("negative cursor unchanged", negative_cursor.read_text()?, "-1")?
  let negative_lock = state / (hook_key("host/neg") + ".lock")
  xsh_test.same_int("negative cursor lock mode", mode_of(negative_lock)?, 0o600)?
  let nonnumeric_cursor = seed_cursor(rig, "nonnum", "\"abc\"")?
  let nonnumeric = run_mail(rig, ["hook", "PostToolUse"], "nonnum")?
  xsh_test.same_int("nonnumeric cursor exit", nonnumeric.code, 1)?
  xsh_test.same("nonnumeric cursor stdout", nonnumeric.out, "")?
  xsh_test.same("nonnumeric cursor stderr", nonnumeric.err, "agent-mail: invalid cursor\n")?
  xsh_test.same("nonnumeric cursor unchanged", nonnumeric_cursor.read_text()?, "\"abc\"")?
  let nonnumeric_lock = state / (hook_key("host/nonnum") + ".lock")
  xsh_test.same_int("nonnumeric cursor lock mode", mode_of(nonnumeric_lock)?, 0o600)?
  xsh_test.same_int("cursor state mode", mode_of(state)?, 0o700)?
  Ok(())
}

proc run_case(name: Str) -> Result[Unit, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let rig = make_rig(scratch.host_path()?)?
  match name {
    "help-footer-and-usage-errors" => help_footer_and_usage_errors(rig)
    "unenrolled-hooks-silent-and-mcp-fails" => unenrolled_hooks_silent_and_mcp_fails(rig)
    "store-read-conflict-boundary" => store_read_conflict_boundary(rig)
    "reads-see-one-committed-view-during-slow-write" => reads_see_one_committed_view_during_slow_write(rig)
    "client-retries-reads-not-writes" => client_retries_reads_not_writes(rig)
    "hook-server-retries-and-empty-state" => hook_server_retries_and_empty_state(rig)
    "hook-multiple-unicode-and-concurrency" => hook_multiple_unicode_and_concurrency(rig)
    "hook-cursor-validation" => hook_cursor_validation(rig)
    "hub-interrupt-keeps-saved-mail" => hub_interrupt_keeps_saved_mail(rig)
    "store-forward-restart-and-ack" => store_forward_restart_and_ack(rig)
    "ask-reply-cancel-stop-hooks" => ask_reply_cancel_stop_and_hooks(rig)
    "alias-and-recovery" => alias_and_recovery(rig)
    "auth-permissions-and-host-boundary" => auth_permissions_and_host_boundary(rig)
    "ancestor-sessions-route-separately" => ancestor_sessions_route_separately(rig)
    "mcp-server" => mcp_basic(rig)
    "mcp-server-answers-when-nobody-reads-stderr" => mcp_unread_stderr(rig)
    "mcp-reads-accented-requests" => mcp_reads_accented_requests(rig)
    "mcp-rejects-outside-schema" => mcp_schema(rig)
    "agent-mail-check-statuses" => agent_mail_check_statuses(rig)
    "every-enabled-harness-has-declared-wakeup" => every_enabled_harness_has_declared_wakeup(rig)
    "claude-and-codex-hooks-surface-mail" => claude_and_codex_hooks_surface_mail(rig)
    "pi-extension-and-opencode-poll-wakeup" => pi_extension_and_opencode_poll_wakeup(rig)
    else => Err(problem(f"unknown case: {name}"))
  }
}

let cases = if args.len() > 0 { args } else {[
  "help-footer-and-usage-errors",
  "unenrolled-hooks-silent-and-mcp-fails",
  "store-read-conflict-boundary",
  "reads-see-one-committed-view-during-slow-write",
  "client-retries-reads-not-writes",
  "hook-server-retries-and-empty-state",
  "hook-multiple-unicode-and-concurrency",
  "hook-cursor-validation",
  "hub-interrupt-keeps-saved-mail",
  "store-forward-restart-and-ack",
  "ask-reply-cancel-stop-hooks",
  "alias-and-recovery",
  "auth-permissions-and-host-boundary",
  "ancestor-sessions-route-separately",
  "mcp-server",
  "mcp-server-answers-when-nobody-reads-stderr",
  "mcp-reads-accented-requests",
  "mcp-rejects-outside-schema",
  "agent-mail-check-statuses",
  "every-enabled-harness-has-declared-wakeup",
  "claude-and-codex-hooks-surface-mail",
  "pi-extension-and-opencode-poll-wakeup",
]}
var failures = 0
for name in cases {
  if !xsh_test.report(name, run_case(name)) { failures += 1 }
}
exit 1 when failures > 0
print f"{cases.len()} cases passed"
