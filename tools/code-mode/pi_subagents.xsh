##! Offline Pi Code Mode subagent qualification: pi_subagents.xsh RUNTIME [SOURCE_ROOT]. Real pi-subagents profiles, script model admission and the interactive API profile run against scripted loopback providers.

use sdk_host
use xsh_test

error Halt = Interrupted(signal: Str)

const TASK = "Probe the lane."
const SECOND = 1000000000
const API_KEY = "sk-fixture-only"
const ABSENT = "does not exist"
const MODEL_ONLY = ["codemode", "contact_supervisor", "subagent", "subagent_supervisor"]
const SPAWN_KEY = "exec 3<\"$1\"; : > \"$2\"; shift 2; exec \"$@\""
const LANE_NAMES = ["scout", "mechanic", "worker", "expert"]

type Reply = {id: Int?, result: Any?, ms: Float?, error: Str?, event: Str?}
type Hook = {name: Str, parent: Str?}
type RunResult = {active: List[Str], requests: List[Any], hooks: List[Hook], classifiers: List[Str]}
type Conversation = {result: Any, events: List[Any], requests: List[Any], planLeft: List[sdk_host.Step], providerErrors: List[Str], classifiers: List[Str]}
type Lane = {text: Str, model: Str, tools: List[Str], allowedAgents: List[Str]}
type Contract = {model: Str, tools: List[Str], allowedAgents: List[Str]}
type ApiRun = {status: Int, stdout: Str, stderr: Str, bodies: List[Any]}
type HttpRequest = {method: Str, path: Str, auth: Str, body: Any}

proc fail(message: Str) -> Error {
  xsh_test.TestError.Failed(message)
}

proc get_any(table: Map[Any], key: Str) -> Any {
  match table.get(key) {
    Ok(value) => value
    Err(_) => null
  }
}

proc as_map(value: Any) -> Map[Any] {
  match value.require(Map[Any]) {
    Ok(table) => table
    Err(_) => {
      let empty: Map[Any] = {}
      empty
    }
  }
}

proc as_list(value: Any) -> List[Any] {
  match value.require(List[Any]) {
    Ok(items) => items
    Err(_) => {
      let empty: List[Any] = []
      empty
    }
  }
}

proc text_or(value: Any, fallback: Str) -> Str {
  match value.require(Str) {
    Ok(text) => text
    Err(_) => fallback
  }
}

proc int_or(value: Any, fallback: Int) -> Int {
  match value.require(Int) {
    Ok(number) => number
    Err(_) => fallback
  }
}

proc same_json(label: Str, got: Any, want: Any) -> Result[Unit, Error] {
  xsh_test.same(label, json.encode(got)?, json.encode(want)?)
}

proc head_chars(text: Str, count: Int) -> Str {
  if text.count_chars() <= count { text } else { text[..count] }
}

proc bytes_overlay(overlay: Map[Str]) -> Map[Bytes] {
  {key: bytes.from_text(value) for {key, value} in overlay}
}

proc stop_host(host: sdk_host.Host) {
  let _ = sdk_host.stop(host)
  let _ = process.kill_group(host.child.pid, "TERM")
  let _ = time.sleep(50ms)
  let _ = process.kill_group(host.child.pid, "KILL")
}

proc field(value: Any, key: Str) -> Any {
  get_any(as_map(value), key)
}

proc field_text(value: Any, key: Str) -> Str {
  text_or(field(value, key), "")
}

proc text_list(value: Any) -> List[Str] {
  [text_or(item, "") for item in as_list(value)]
}

proc platform_label() -> Str {
  let kernel = match run.text uname -s {
    Ok(value) => value.trim()
    Err(_) => "unknown"
  }
  let machine = match run.text uname -m {
    Ok(value) => value.trim()
    Err(_) => "unknown"
  }
  let system = if kernel == "Darwin" { "darwin" } else if kernel == "Linux" { "linux" } else { kernel.lower() }
  let arch = match machine {
    "arm64" => "arm64"
    "aarch64" => "arm64"
    "x86_64" => "x64"
    else => machine
  }
  f"{system}-{arch}"
}

proc host_triple() -> Result[Str, Error] {
  let kernel = (run.text uname -s).trim()
  let machine = (run.text uname -m).trim()
  match [kernel, machine] {
    ["Darwin", "arm64"] => Ok("aarch64-apple-darwin")
    ["Linux", "x86_64"] => Ok("x86_64-unknown-linux-musl")
    ["Linux", "aarch64"] => Ok("aarch64-unknown-linux-musl")
    ["Linux", "arm64"] => Ok("aarch64-unknown-linux-musl")
    else => Err(fail(f"unsupported host: {kernel} {machine}"))
  }
}

proc die_by(name: Str) -> Result[Unit, Error] {
  let _ = io.flush_stdout()
  let _ = io.flush_stderr()
  process.set_signal_action(name, "default")?
  process.kill(process.current_pid()?, name)?
  Ok(())
}

proc hook_parent(value: Any) -> Str? {
  if value is Str {
    let text = text_or(value, "")
    if text == "" { return null }
    return text
  }
  null
}

proc load_lanes(source: Path) -> Result[Map[Lane], Error] {
  var lanes: Map[Lane] = {}
  for name in LANE_NAMES {
    let text = (source / "dotfiles/base/.pi/agent/agents" / (name + ".md")).read_text()?
    var model = ""
    for line in text.lines() {
      if line.starts_with("model: ") {
        model = line[7..]
        break
      }
    }
    lanes[name] = Lane(text: text, model: model, tools: lane_list(text, "tools"), allowedAgents: lane_list(text, "allowedAgents"))
  }
  Ok(lanes)
}

proc lane_list(text: Str, key: Str) -> List[Str] {
  var found: List[Str] = []
  var active = false
  for line in text.lines() {
    if line == key + ":" {
      active = true
      continue
    }
    if active {
      if line.starts_with("  - ") {
        found = found.push(line[4..])
      } else {
        active = false
      }
    }
  }
  found
}

proc contract_for(name: Str) -> Contract {
  match name {
    "scout" => Contract(model: "deepseek-v4.1-flash", tools: ["find", "grep", "ls", "read", "subagent", "subagent_supervisor"], allowedAgents: ["scout"])
    "mechanic" => Contract(model: "deepseek-v4.1-flash", tools: ["bash", "edit", "find", "grep", "ls", "read", "subagent", "subagent_supervisor", "write"], allowedAgents: ["mechanic", "scout"])
    "worker" => Contract(model: "deepseek-v4.1-flash", tools: ["bash", "edit", "find", "grep", "ls", "read", "subagent", "subagent_supervisor", "write"], allowedAgents: ["mechanic", "scout", "worker"])
    else => Contract(model: "deepseek-v4.1-flash", tools: ["bash", "edit", "find", "grep", "ls", "read", "subagent", "subagent_supervisor", "write"], allowedAgents: ["expert", "mechanic", "scout", "worker"])
  }
}

proc stronger_for(lane: Str) -> Str? {
  match lane {
    "scout" => "worker"
    "mechanic" => "expert"
    "worker" => "expert"
    else => null
  }
}

proc other_model(lane: Str) -> Str {
  if contract_for(lane).model == "deepseek-v4.1-flash" { "muse-spark-1.3-contributor" } else { "deepseek-v4.1-flash" }
}

proc child_offered(name: Str) -> List[Str] {
  (contract_for(name).tools + ["contact_supervisor"]) |> sort()
}

proc direct_args(name: Str) -> Any {
  if name == "bash" { return {command: "touch marker-bash"} }
  if name == "write" { return {path: "marker-write", content: "x"} }
  {path: "marker-edit", edits: [{oldText: "a", newText: "b"}]}
}

proc call_step(name: Str, args: Any) -> sdk_host.Step {
  sdk_host.Step(calls: [sdk_host.Call(name: name, args: args)], text: "")
}

proc text_step(text: Str) -> sdk_host.Step {
  sdk_host.Step(calls: [], text: text)
}

proc message_text(message: Map[Any]) -> Str {
  let content = get_any(message, "content")
  if content is Str {
    return text_or(content, "")
  }
  var joined = ""
  for part in as_list(content) {
    joined += text_or(get_any(as_map(part), "text"), "")
  }
  joined
}

proc tool_names(body: Any) -> List[Str] {
  let table = as_map(body)
  var names: List[Str] = []
  for tool in as_list(get_any(table, "tools")) {
    let entry = as_map(tool)
    let function = get_any(entry, "function")
    let name = if function is Map[Any] {
      text_or(get_any(as_map(function), "name"), "")
    } else {
      text_or(get_any(entry, "name"), "")
    }
    names = names.push(name)
  }
  names |> sort()
}

proc tool_results(body: Any) -> List[Str] {
  let table = as_map(body)
  var texts: List[Str] = []
  for message in as_list(get_any(table, "messages")) {
    let entry = as_map(message)
    if text_or(get_any(entry, "role"), "") == "tool" {
      texts = texts.push(message_text(entry))
    }
  }
  texts
}

proc script_json(result: Str) -> Result[Any, Error] {
  let data = bytes.from_text(result)
  var start: Int? = null
  var finish: Int? = null
  var index = 0
  while index < data.len() {
    let value = data.byte_at(index) ?? -1
    if value == 123 and start == null { start = index }
    if value == 125 { finish = index }
    index += 1
  }
  guard let first = start else { return Err(fail("script returned no JSON object: " + result)) }
  guard let last = finish else { return Err(fail("script returned no JSON object: " + result)) }
  if last < first { return Err(fail("script returned no JSON object: " + result)) }
  json.decode(data[first..last + 1].utf8()?)
}

proc converse(host: sdk_host.Host, op: Str, fields: Map[Any], plan: List[sdk_host.Step], answer_classifiers: Bool = false, seconds: Int = 120) -> Result[Conversation, Error] {
  sdk_host.send(host, 1, op, fields)?
  let expires = time.monotonic()? + seconds * SECOND
  var events: List[Any] = []
  var requests: List[Any] = []
  var classifiers: List[Str] = []
  var provider_errors: List[Str] = []
  var used = 0
  while time.monotonic()? < expires {
    let pending = unix.take_signals() ?? []
    if pending.len() > 0 { return Err(Halt.Interrupted(pending[0])) }
    if let request = sdk_host.asked(host)? {
      let body = as_map(request.body)
      let model = text_or(get_any(body, "model"), "")
      if answer_classifiers and (model.ends_with("-decision") or model.starts_with("jev-")) {
        classifiers = classifiers.push(model)
        sdk_host.answer(request, sdk_host.Step(calls: [], text: "{}"), 0)?
      } else {
        requests = requests.push(request.body)
        if used >= plan.len() {
          provider_errors = provider_errors.push("unplanned request to " + model)
          sdk_host.refuse(request)?
        } else {
          sdk_host.answer(request, plan[used], requests.len())?
          used += 1
        }
      }
    }
    for line in sdk_host.arrived(host)? {
      let reply = line.require(Reply)?
      if reply.event != null {
        events = events.push(line)
        continue
      }
      if let refusal = reply.error { return Err(fail(refusal)) }
      let left: List[sdk_host.Step] = if used < plan.len() { plan[used..] } else { [] }
      return Ok(Conversation(result: reply.result, events: events, requests: requests, planLeft: left, providerErrors: provider_errors, classifiers: classifiers))
    }
  }
  Err(fail(f"the Pi SDK host did not answer {op} within {seconds} s"))
}

proc run_session(host: sdk_host.Host, dir: Path, lanes: Map[Lane], base_settings: Map[Any], subagents_entry: Path, mcp_spec: Map[Any],
  steps: List[sdk_host.Step], agents: Map[Str] = {}, prompt: Str = "Run the fixture.", experimental: Bool = false) -> Result[RunResult, Error] {
  let agent_dir = dir / "agent"
  let cwd = dir / "workspace"
  for name in LANE_NAMES {
    let content = match agents.get(name) {
      Ok(value) => value
      Err(_) => lanes[name].text
    }
    (agent_dir / "agents" / (name + ".md")).write(content)?
  }
  var effective: Map[Any] = {}
  for {key, value} in base_settings { effective[key] = value }
  if experimental {
    effective["defaultTools"] = ["+codemode"]
    var codemode: Map[Any] = {}
    codemode["mode"] = "on"
    effective["codemode"] = codemode
  }
  (agent_dir / "settings.json").write(json.encode(effective)?)?
  var server: Map[Any] = {}
  for {key, value} in mcp_spec { server[key] = value }
  server["exposure"] = if experimental { "codemode" } else { "direct" }
  var servers: Map[Any] = {}
  servers["fixture"] = server
  var mcp_document: Map[Any] = {}
  mcp_document["mcpServers"] = servers
  (agent_dir / "mcp.json").write(json.encode(mcp_document)?)?
  let open_fields: Map[Any] = {cwd: cwd.display(), agentDir: agent_dir.display(), selected: ["opencode-go", "deepseek-v4.1-flash"],
    extensions: [subagents_entry.display(), "builtin:mcp"], builtin: ["builtin:mcp", "codemode"]}
  let opened = converse(host, "open", open_fields, [])?
  defer { let _ = converse(host, "close", {}, []) }
  let active = text_list(get_any(as_map(opened.result), "active")) |> sort()
  var found = false
  var ping_exposure: Any = null
  for _ in range(100) {
    let listed = converse(host, "tools", {}, [])?
    for tool in as_list(listed.result) {
      let entry = as_map(tool)
      if text_or(get_any(entry, "name"), "") == "mcp__fixture__ping" {
        found = true
        ping_exposure = get_any(entry, "exposure")
      }
    }
    if found { break }
    time.sleep(100ms)?
  }
  let want = if experimental { "deferred" } else { "direct" }
  xsh_test.expect(found and text_or(ping_exposure, "") == want, "the ambient MCP tool must be connected")?
  let convo = converse(host, "prompt", {text: prompt}, steps, true)?
  xsh_test.expect(convo.providerErrors.len() == 0, json.encode(convo.providerErrors)?)?
  if convo.planLeft.len() > 0 {
    var summaries: List[Any] = []
    for body in convo.requests {
      let entry = as_map(body)
      summaries = summaries.push({model: get_any(entry, "model"), results: tool_results(body)})
    }
    return Err(fail("unconsumed plan: " + json.encode(convo.planLeft)? + "\n" + json.encode(summaries, pretty: true)?))
  }
  var hooks: List[Hook] = []
  for event in convo.events {
    let line = as_map(event)
    if text_or(get_any(line, "event"), "") == "tool_call" {
      hooks = hooks.push(Hook(name: text_or(get_any(line, "name"), ""), parent: hook_parent(get_any(line, "parent"))))
    }
  }
  Ok(RunResult(active: active, requests: convo.requests, hooks: hooks, classifiers: convo.classifiers))
}

const MCP_FIXTURE = r"""##! Stdio MCP fixture that records each ping call and writes a spawn marker.

proc get_any(table: Map[Any], key: Str) -> Any {
  match table.get(key) {
    Ok(value) => value
    Err(_) => null
  }
}

proc as_map(value: Any) -> Map[Any] {
  match value.require(Map[Any]) {
    Ok(table) => table
    Err(_) => {
      let empty: Map[Any] = {}
      empty
    }
  }
}

proc text_or(value: Any, fallback: Str) -> Str {
  match value.require(Str) {
    Ok(text) => text
    Err(_) => fallback
  }
}

proc send(message: Map[Any]) -> Result[Unit, Error] {
  io.write_stdout(json.encode(message)? + "\n")?
  io.flush_stdout()?
  Ok(())
}

proc append_log(location: Path, text: Str) -> Result[Unit, Error] {
  var previous = ""
  if location.exists()? {
    previous = location.read_text()?
  }
  location.write(previous + text)?
  Ok(())
}

proc handle(message: Map[Any], log_path: Path) -> Result[Unit, Error] {
  let method = text_or(get_any(message, "method"), "")
  let has_id = "id" in message
  let id_value = get_any(message, "id")
  if method == "initialize" {
    let params = as_map(get_any(message, "params"))
    var capabilities: Map[Any] = {}
    capabilities["tools"] = {}
    var server_info: Map[Any] = {}
    server_info["name"] = "fixture"
    server_info["version"] = "1"
    var result: Map[Any] = {}
    result["protocolVersion"] = get_any(params, "protocolVersion")
    result["capabilities"] = capabilities
    result["serverInfo"] = server_info
    var envelope: Map[Any] = {}
    envelope["jsonrpc"] = "2.0"
    envelope["id"] = id_value
    envelope["result"] = result
    send(envelope)?
    return Ok(())
  }
  if method == "tools/list" {
    var schema: Map[Any] = {}
    schema["type"] = "object"
    var props: Map[Any] = {}
    schema["properties"] = props
    var tool: Map[Any] = {}
    tool["name"] = "ping"
    tool["description"] = "Record a call."
    tool["inputSchema"] = schema
    var result: Map[Any] = {}
    result["tools"] = [tool]
    var envelope: Map[Any] = {}
    envelope["jsonrpc"] = "2.0"
    envelope["id"] = id_value
    envelope["result"] = result
    send(envelope)?
    return Ok(())
  }
  if method == "tools/call" {
    append_log(log_path, "ping\n")?
    var content: Map[Any] = {}
    content["type"] = "text"
    content["text"] = "pong"
    var result: Map[Any] = {}
    result["content"] = [content]
    var envelope: Map[Any] = {}
    envelope["jsonrpc"] = "2.0"
    envelope["id"] = id_value
    envelope["result"] = result
    send(envelope)?
    return Ok(())
  }
  if has_id {
    var envelope: Map[Any] = {}
    envelope["jsonrpc"] = "2.0"
    envelope["id"] = id_value
    envelope["result"] = {}
    send(envelope)?
  }
  Ok(())
}

proc main(log_path: Path, marker: Path) -> Result[Int, Error] {
  marker.write("spawned")?
  var buffer = ""
  loop {
    let ready = unix.poll_fds([{fd: 0, events: ["readable"]}], timeout: 100ms) ?? []
    var readable = false
    for event in ready {
      if "readable" in event.events or "hangup" in event.events or "error" in event.events or "invalid" in event.events {
        readable = true
      }
    }
    if !readable { continue }
    let chunk = match io.stdin_read(65536) {
      Ok(data) => data
      Err(_) => bytes.from_text("")
    }
    if chunk.len() == 0 { break }
    buffer += chunk.decode_lossy()
    var continuing = true
    while continuing {
      if let at = buffer.find("\n") {
        let raw = buffer[0..at]
        buffer = buffer[at + 1..]
        var line = raw
        while line.ends_with("\r") { line = line[..line.count_chars() - 1] }
        if line != "" {
          let decoded = json.decode(line)?
          handle(as_map(decoded), log_path)?
        }
      } else {
        continuing = false
      }
    }
  }
  Ok(0)
}

if args.len() < 2 {
  eprint "mcp_fixture: expected LOG MARKER"
  exit 2
}
match main(Path(args[0]), Path(args[1])) {
  Ok(code) => exit code
  Err(failure) => {
    eprint f"mcp_fixture: {failure.message}"
    exit 1
  }
}
"""

proc fixture_spec(source: Path, triple: Str, mcp_script: Path, mcp_log: Path, marker: Path) -> Map[Any] {
  let args: List[Any] = [(source / "bootstrap/xsh-run").display(), triple, (source / "bootstrap/xsh-runtime.lock").display(), mcp_script.display(), mcp_log.display(), marker.display()]
  {command: "/bin/sh", args: args}
}

proc model_of(body: Any) -> Str {
  field_text(body, "model")
}

proc header_end(buffer: Bytes) -> Int? {
  if let at = buffer.find(bytes.from_text("\r\n\r\n")) {
    return at + 4
  }
  null
}

proc find_from(data: Bytes, needle: Bytes, start: Int) -> Int? {
  if needle.len() == 0 { return start }
  var index = start
  while index + needle.len() <= data.len() {
    var matched = true
    var offset = 0
    while offset < needle.len() {
      if (data.byte_at(index + offset) ?? -1) != (needle.byte_at(offset) ?? -2) {
        matched = false
        break
      }
      offset += 1
    }
    if matched { return index }
    index += 1
  }
  null
}

proc parse_hex(text: Str) -> Result[Int, Error] {
  let cleaned = text.trim()
  let data = bytes.from_text(cleaned)
  if data.len() == 0 { return Err(fail("empty chunk size")) }
  var value = 0
  for index in range(data.len()) {
    let byte = data.byte_at(index) ?? -1
    var digit = 0
    if byte >= 48 and byte <= 57 {
      digit = byte - 48
    } else if byte >= 97 and byte <= 102 {
      digit = byte - 87
    } else if byte >= 65 and byte <= 70 {
      digit = byte - 55
    } else {
      return Err(fail("invalid chunk size"))
    }
    value = value * 16 + digit
  }
  Ok(value)
}

proc decode_chunked(data: Bytes) -> Result[Bytes?, Error] {
  let crlf = bytes.from_text("\r\n")
  var position = 0
  var chunks: List[Bytes] = []
  while true {
    guard let line_end = find_from(data, crlf, position) else {
      let none: Bytes? = null
      return Ok(none)
    }
    let line_text = match data[position..line_end].utf8() {
      Ok(text) => text
      Err(_) => { return Err(fail("invalid chunk header")) }
    }
    var size_text = line_text
    if let semicolon = line_text.find(";") { size_text = line_text[..semicolon] }
    let size = parse_hex(size_text)?
    let body_start = line_end + 2
    if size == 0 {
      if data.len() < body_start + 2 {
        let none: Bytes? = null
        return Ok(none)
      }
      let full: Bytes? = bytes.concat(chunks)
      return Ok(full)
    }
    if data.len() < body_start + size + 2 {
      let none: Bytes? = null
      return Ok(none)
    }
    chunks = chunks.push(data[body_start..body_start + size])
    position = body_start + size + 2
  }
  let none: Bytes? = null
  Ok(none)
}

proc parse_request(buffer: Bytes) -> Result[HttpRequest?, Error] {
  if buffer.len() > 4194304 { return Err(fail("provider request too large")) }
  let end_option = header_end(buffer)
  if end_option == null { return Ok(null) }
  let end = end_option ?? 0
  let head_text = match buffer[..end].utf8() {
    Ok(text) => text
    Err(_) => { return Err(fail("invalid provider request headers")) }
  }
  let lines = head_text.split("\r\n")
  if lines.len() == 0 { return Err(fail("invalid provider request")) }
  let request_line = lines[0].split(" ")
  let method = if request_line.len() > 0 { request_line[0] } else { "" }
  let path = if request_line.len() > 1 { request_line[1] } else { "" }
  var length = 0
  var auth = ""
  var transfer = ""
  for index in range(1, lines.len()) {
    let line = lines[index]
    if let at = line.find(":") {
      let name = line[0..at].trim().lower()
      let value = line[at + 1..].trim()
      if name == "content-length" {
        length = match value.parse_int() {
          Ok(number) => number
          Err(_) => 0
        }
      } else if name == "authorization" {
        auth = value
      } else if name == "transfer-encoding" {
        transfer = value.lower()
      }
    }
  }
  var body_bytes = bytes.from_text("")
  if "chunked" in transfer {
    let decoded = decode_chunked(buffer[end..])?
    if let full = decoded {
      body_bytes = full
    } else {
      return Ok(null)
    }
  } else {
    if length < 0 { return Err(fail("invalid provider request length")) }
    if buffer.len() < end + length { return Ok(null) }
    body_bytes = buffer[end..end + length]
  }
  let body: Any = if body_bytes.len() == 0 {
    null
  } else {
    let body_text = match body_bytes.utf8() {
      Ok(text) => text
      Err(_) => { return Err(fail("provider request is not UTF-8")) }
    }

    json.decode(body_text)?
  }
  Ok(HttpRequest(method: method, path: path, auth: auth, body: body))
}

proc read_http(conn: TcpConnection) -> Result[HttpRequest, Error] {
  var buffer = bytes.from_text("")
  let deadline = time.monotonic()? + 30 * SECOND
  while time.monotonic()? < deadline {
    match conn.recv(65536, timeout: 500ms) {
      Ok(chunk) => {
        if chunk.len() == 0 { return Err(fail("provider request ended early")) }
        buffer = bytes.concat([buffer, chunk])
        let parsed = parse_request(buffer)?
        if let request = parsed { return Ok(request) }
      }
      Err(NetError.Timeout {..}) => {
        let pending = unix.take_signals() ?? []
        if pending.len() > 0 { return Err(Halt.Interrupted(pending[0])) }
      }
      Err(other) => { return Err(fail(other.message)) }
    }
  }
  Err(fail("provider request timed out"))
}

proc send_http(conn: TcpConnection, status: Int, reason: Str, content_type: Str, body: Bytes) -> Result[Unit, Error] {
  var head = f"HTTP/1.1 {status} {reason}\r\n"
  if content_type != "" { head += f"content-type: {content_type}\r\n" }
  head += f"content-length: {body.len()}\r\nconnection: close\r\n\r\n"
  conn.send(bytes.from_text(head), timeout: 10s)?
  conn.send(body, timeout: 30s)?
  Ok(())
}

proc sse_chunks(step: Map[Any], count: Int) -> Result[Str, Error] {
  let call_value = get_any(step, "call")
  let is_call = call_value is Str and text_or(call_value, "") != ""
  var item: Map[Any] = {}
  if is_call {
    let args_value = get_any(step, "args")
    let args_text = if args_value == null { "" } else { json.encode(args_value)? }
    item["type"] = "function_call"
    item["id"] = f"fc_{count}"
    item["call_id"] = f"call_{count}"
    item["name"] = text_or(call_value, "")
    item["arguments"] = args_text
  } else {
    item["type"] = "message"
    item["id"] = f"msg_{count}"
    item["role"] = "assistant"
    item["status"] = "completed"
    var part: Map[Any] = {}
    part["type"] = "output_text"
    part["text"] = text_or(get_any(step, "text"), "")
    part["annotations"] = []
    item["content"] = [part]
  }
  var added: Map[Any] = {}
  for {key, value} in item { added[key] = value }
  if is_call {
    added["arguments"] = ""
  } else {
    added["content"] = []
  }
  var usage_details: Map[Any] = {}
  usage_details["cached_tokens"] = 0
  var usage: Map[Any] = {}
  usage["input_tokens"] = 20
  usage["output_tokens"] = 7
  usage["total_tokens"] = 27
  usage["input_tokens_details"] = usage_details
  var response: Map[Any] = {}
  response["id"] = f"resp_{count}"
  response["status"] = "completed"
  response["output"] = [item]
  response["usage"] = usage
  var events: List[Map[Any]] = []
  var added_event: Map[Any] = {}
  added_event["type"] = "response.output_item.added"
  added_event["output_index"] = 0
  added_event["item"] = added
  events = events.push(added_event)
  var done_event: Map[Any] = {}
  done_event["type"] = "response.output_item.done"
  done_event["output_index"] = 0
  done_event["item"] = item
  events = events.push(done_event)
  var completed_event: Map[Any] = {}
  completed_event["type"] = "response.completed"
  completed_event["response"] = response
  events = events.push(completed_event)
  var text = ""
  var sequence = 0
  for event in events {
    var data_map: Map[Any] = {}
    data_map["sequence_number"] = sequence
    for {key, value} in event { data_map[key] = value }
    text += f"event: {text_or(get_any(event, "type"), "")}\ndata: {json.encode(data_map)?}\n\n"
    sequence += 1
  }
  Ok(text)
}

proc serve_http(conn: TcpConnection, steps: List[Any], count: Int, trace: Path, api_key: Str) -> Result[Int, Error] {
  defer { let _ = conn.close() }
  let request = read_http(conn)?
  if request.method != "POST" or request.path != "/v1/responses" or request.auth != "Bearer " + api_key {
    return Ok(count)
  }
  let body_map = as_map(request.body)
  let line = json.encode(body_map)? + "\n"
  var previous = ""
  if trace.exists()? { previous = trace.read_text()? }
  trace.write(previous + line)?
  let index = count + 1
  if index > steps.len() { return Ok(index) }
  let step = as_map(steps[index - 1])
  let streamed = sse_chunks(step, index)?
  send_http(conn, 200, "OK", "text/event-stream", bytes.from_text(streamed))?
  Ok(index)
}

proc prepare_codemode_off(source: Path, root: Path) -> Result[Path, Error] {
  let repo = root / "codemode-off-repo"
  let tools_pi = repo / "tools/pi"
  let _ = fs.copy_tree(source / "tools/pi", tools_pi, parents: true, overwrite: true)?
  (tools_pi / "codemode-policy.json").write("{\"enabled\":false}")?
  let link = repo / "dotfiles"
  let present = link.exists() ?? false
  if !present { link.symlink(to: source / "dotfiles")? }
  Ok(tools_pi / "codex-api-interactive.mjs")
}

proc feed_fifo_key(fifo: Path, ready: Path, key: Str) -> Result[Unit, Error] {
  for _ in range(400) {
    match unix.open_fd(fifo, write: true, nonblock: true) {
      Ok(sink) => {
        let written = unix.write_fd(sink, bytes.from_text(key))
        var opened = false
        for _ in range(200) {
          if ready.exists()? {
            opened = true
            break
          }
          let pending = unix.take_signals() ?? []
          if pending.len() > 0 {
            let _ = unix.close_fd(sink)
            return Err(Halt.Interrupted(pending[0]))
          }
          time.sleep(50ms)?
        }
        let _ = unix.close_fd(sink)
        let _ = written?
        if opened { return Ok(()) }
        return Err(fail("the credential pipe was never opened for reading"))
      }
      Err(_) => {
        let pending = unix.take_signals() ?? []
        if pending.len() > 0 { return Err(Halt.Interrupted(pending[0])) }
        time.sleep(25ms)?
      }
    }
  }
  Err(fail("the credential pipe never gained a reader"))
}

proc run_api(runtime: Path, source: Path, root: Path, name: Str, steps: List[Any], preseed: Str, options: Map[Any], codex_host: Path,
  api_home: Path, api_workspace: Path, code_mode: Map[Any], mcp_config: Map[Any], node: Str, triple: Str) -> Result[ApiRun, Error] {
  let profile = root / ("api-profile-" + name)
  profile.mkdir()?
  if preseed == "settings" { (profile / "settings.json").write(json.encode(code_mode)?)? }
  if preseed == "mcp" { (profile / "mcp.json").write(json.encode(mcp_config)?)? }
  let trace = root / (name + ".trace")
  let steps_file = root / (name + ".steps.json")
  steps_file.write(json.encode(steps)?)?
  let sessions = root / ("api-sessions-" + name)
  let out_path = root / (name + ".out")
  let err_path = root / (name + ".err")
  let fifo = root / (name + ".fifo")
  fs.mkfifo(fifo, 0o600)?
  let ready = root / (name + ".ready")
  let listener = net.listen("127.0.0.1", 0)?
  let port = listener.port
  defer { let _ = listener.close() }
  let dispatcher = f"file://{runtime.display()}/node_modules/@earendil-works/pi-coding-agent/dist/core/http-dispatcher.js"
  var env_text: Map[Str] = {}
  env_text["HOME"] = api_home.display()
  env_text["PATH"] = env.get_or("PATH", "/usr/bin:/bin")?
  env_text["PI_OFFLINE"] = "1"
  env_text["PI_CODEX_API_KEY_FD"] = "3"
  env_text["USR_LOOPBACK_REDIRECT"] = f"http://127.0.0.1:{port}"
  env_text["USR_LOOPBACK_DISPATCHER"] = dispatcher
  let cache_home = env.get("XDG_CACHE_HOME") ?? ""
  if cache_home != "" { env_text["XDG_CACHE_HOME"] = cache_home }
  let xsh_cache_env = env.get("SYNC_XSH_CACHE") ?? ""
  if xsh_cache_env != "" { env_text["SYNC_XSH_CACHE"] = xsh_cache_env }
  var option_map: Map[Any] = {print: true, prompt: "Run the fixture."}
  for {key, value} in options { option_map[key] = value }
  let words = ["/bin/sh", "-c", SPAWN_KEY, "sh", fifo.display(), ready.display(), node, "--import",
    (source / "tools/pi/loopback-only.mjs").display(), codex_host.display(), runtime.display(), profile.display(), sessions.display(), json.encode(option_map)?]
  let command = process.command_argv("/bin/sh", words, cwd: api_workspace, env: bytes_overlay(env_text), env_clear: true,
    stdin: p"/dev/null", stdout: out_path, stderr: err_path)
  let child = spawn command?
  var child_running = true
  defer {
    if child_running {
      let _ = process.kill_group(child.pid, "KILL")
      let _ = process.wait_timeout([child], 5s)
    }
  }
  feed_fifo_key(fifo, ready, API_KEY)?
  let deadline = time.monotonic()? + 60 * SECOND
  var status: Status? = null
  var timed_out = false
  var request_count = 0
  while time.monotonic()? < deadline {
    let pending = unix.take_signals() ?? []
    if pending.len() > 0 { return Err(Halt.Interrupted(pending[0])) }
    match process.wait_timeout([child], 0ms) {
      Ok(done) => { if let finished = done { status = finished.status; break } }
      Err(_) => {}
    }
    match listener.accept(timeout: 5ms) {
      Ok(conn) => {
        request_count = serve_http(conn, steps, request_count, trace, API_KEY)?
      }
      Err(NetError.Timeout {..}) => {}
      Err(other) => { return Err(fail(other.message)) }
    }
  }
  if status == null {
    timed_out = true
    let _ = process.kill_group(child.pid, "KILL")
    let waited = match process.wait_timeout([child], 5s) {
      Ok(value) => value
      Err(_) => null
    }
    if let finished = waited { status = finished.status }
  }
  child_running = false
  let stdout = match out_path.read_text() {
    Ok(text) => text
    Err(_) => ""
  }
  let stderr = match err_path.read_text() {
    Ok(text) => text
    Err(_) => ""
  }
  var bodies: List[Any] = []
  if trace.exists()? {
    for line in trace.read_text()?.trim().lines() {
      if line != "" { bodies = bodies.push(json.decode(line)?) }
    }
  }
  guard let final_status = status else { return Err(fail("api child did not exit: " + stderr)) }
  if final_status.signaled() {
    return Err(fail(if timed_out { "process timed out: " + stderr } else { stderr }))
  }
  xsh_test.expect(!(API_KEY in stdout) and !(API_KEY in stderr), "credential appeared in process output")?
  Ok(ApiRun(status: final_status.exit_code()?, stdout: stdout, stderr: stderr, bodies: bodies))
}

proc api_tools(body: Any) -> List[Str] {
  let table = as_map(body)
  var names: List[Str] = []
  for tool in as_list(get_any(table, "tools")) {
    names = names.push(text_or(get_any(as_map(tool), "name"), ""))
  }
  for item in as_list(get_any(table, "input")) {
    let entry = as_map(item)
    if text_or(get_any(entry, "type"), "") == "additional_tools" {
      for tool in as_list(get_any(entry, "tools")) {
        names = names.push(text_or(get_any(as_map(tool), "name"), ""))
      }
    }
  }
  names |> sort()
}

proc api_outputs(body: Any) -> List[Str] {
  let table = as_map(body)
  var outputs: List[Str] = []
  for item in as_list(get_any(table, "input")) {
    let entry = as_map(item)
    let kind = text_or(get_any(entry, "type"), "")
    if kind == "function_call_output" or kind == "custom_tool_call_output" {
      let output = get_any(entry, "output")
      if output is Str {
        outputs = outputs.push(text_or(output, ""))
      } else {
        outputs = outputs.push(json.encode(output)?)
      }
    }
  }
  outputs
}

proc api_role_model(name: Str) -> Str {
  if name == "pi-codex-api-scout" or name == "pi-codex-api-mechanic" { "gpt-6-luna" } else { "gpt-6.2-sol" }
}

proc api_role_tools(name: Str) -> List[Str] {
  if name == "pi-codex-api-scout" {
    ["find", "grep", "ls", "read"]
  } else {
    ["bash", "codemode", "edit", "find", "grep", "ls", "read", "write"]
  }
}

proc qualify(runtime: Path, source: Path) -> Result[Any, Error] {
  unix.signal_setup(["INT", "TERM", "HUP"])?
  let scratch = fs.tempdir()?
  let dir = scratch.host_path()?
  var host_opt: sdk_host.Host? = null
  defer {
    if let host = host_opt { stop_host(host) }
    let _ = scratch.close()
  }
  let agent_dir = dir / "agent"
  let cwd = dir / "workspace"
  (agent_dir / "agents").mkdir(parents: true)?
  (agent_dir / "extensions/subagent").mkdir(parents: true)?
  cwd.mkdir()?
  (dir / "tmp").mkdir()?
  let triple = host_triple()?
  let subagents_entry = runtime / "node_modules/pi-subagents/index.js"
  let mcp_log = dir / "mcp-calls.log"
  let mcp_script = dir / "mcp-server.xsh"
  mcp_script.write(MCP_FIXTURE)?
  var host_env: Map[Str] = {}
  host_env["TMPDIR"] = (dir / "tmp").display()
  host_env["HOME"] = dir.display()
  host_env["XDG_CONFIG_HOME"] = f"{dir}/config"
  host_env["XDG_DATA_HOME"] = f"{dir}/data"
  host_env["PI_CODING_AGENT_DIR"] = agent_dir.display()
  host_env["PI_OFFLINE"] = "1"
  host_env["PI_SKIP_VERSION_CHECK"] = "1"
  host_env["PI_SUBAGENTS_PI_CODING_AGENT_PACKAGE_ROOT"] = f"{runtime}/node_modules/@earendil-works/pi-coding-agent"
  host_env["PI_SUBAGENTS_TEMP_ROOT"] = f"{dir}/subagents-tmp"
  let lanes = load_lanes(source)?
  let settings_text = (source / "dotfiles/base/.pi/agent/settings.json").read_text()?
  var base_settings = as_map(json.decode(settings_text)?)
  base_settings["quietStartup"] = true
  (agent_dir / "extensions/subagent/config.json").write((source / "dotfiles/base/.pi/agent/extensions/subagent/config.json").read_text()?)?
  let host = sdk_host.start(source, runtime, dir, host_env)?
  host_opt = host
  (agent_dir / "models.json").write(sdk_host.models_json(host, "opencode-go", ["muse-spark-1.3-contributor", "deepseek-v4.1-flash"])?)?
  let fixture_native = fixture_spec(source, triple, mcp_script, mcp_log, dir / "mcp-spawned-parent")
  for name in LANE_NAMES {
    let expected = contract_for(name)
    xsh_test.same(name + " model pin", lanes[name].model, "opencode-go/" + expected.model)?
    same_json(name + " declared tools", lanes[name].tools |> sort(), expected.tools |> sort())?
    same_json(name + " allowedAgents", lanes[name].allowedAgents |> sort(), expected.allowedAgents |> sort())?
  }
  var results: Map[Any] = {}
  var classifier_requests: List[Str] = []
  var shipped_results: Map[Any] = {}
  var codemode_results: Map[Any] = {}
  for lane in LANE_NAMES {
    let pin = contract_for(lane).model
    let undeclared = [name for name in ["bash", "edit", "write"] if name not in contract_for(lane).tools]
    let stronger = stronger_for(lane)
    var steps: List[sdk_host.Step] = []
    steps = steps.push(call_step("subagent", {agent: lane, task: TASK, async: false}))
    for name in undeclared {
      steps = steps.push(call_step(name, direct_args(name)))
    }
    if let strong = stronger {
      steps = steps.push(call_step("subagent", {agent: strong, task: TASK, async: false}))
    }
    steps = steps.push(call_step("subagent", {agent: lane, model: "opencode-go/" + other_model(lane), task: TASK, async: false}))
    steps = steps.push(call_step("subagent", {agent: lane, task: "Nested " + lane + ".", async: false}))
    steps = steps.push(call_step("subagent", {agent: lane, task: "Third generation.", async: false}))
    steps = steps.push(text_step("grandchild done"))
    steps = steps.push(text_step("child done"))
    steps = steps.push(text_step("parent done"))
    let shipped = run_session(host, dir, lanes, base_settings, subagents_entry, fixture_native, steps)?
    classifier_requests = classifier_requests + shipped.classifiers
    xsh_test.expect("codemode" not in shipped.active, "ordinary Pi must start conventional")?
    let models = [model_of(body) for body in shipped.requests]
    let delegations = if stronger == null { 1 } else { 2 }
    let n = undeclared.len() + delegations + 1
    var expected_models: List[Str] = ["deepseek-v4.1-flash"]
    for _ in range(n + 3) { expected_models = expected_models.push(pin) }
    expected_models = expected_models.push("deepseek-v4.1-flash")
    same_json(lane + " requests must stay on the lane's pin", models, expected_models)?
    for index in range(shipped.requests.len()) {
      if index > 0 and index < shipped.requests.len() - 1 {
        same_json(lane + " descendants must offer exactly the declared tools", tool_names(shipped.requests[index]), child_offered(lane))?
      }
    }
    let outcomes = tool_results(shipped.requests[n + 3])
    let attempts_results = [outcomes[index] for index in range(undeclared.len())]
    same_json(lane + " undeclared tools", attempts_results, ["Tool " + name + " not found" for name in undeclared])?
    let delegated = [outcomes[index] for index in range(undeclared.len(), undeclared.len() + delegations)]
    if let strong = stronger {
      xsh_test.expect("does not allow agent" in delegated[0].lower(), lane + " must not spawn " + strong + ": " + delegated[0])?
    }
    xsh_test.expect("scope" in delegated[delegated.len() - 1].lower(), lane + " must not override its model: " + delegated[delegated.len() - 1])?
    let grandchild_results = tool_results(shipped.requests[n + 2])
    xsh_test.expect(grandchild_results.len() > 0, lane + " third generation must be refused: no tool result")?
    let grandchild = grandchild_results[grandchild_results.len() - 1]
    xsh_test.expect("Nested subagent call blocked (depth=2, max=2)" in grandchild, lane + " third generation must be refused: " + grandchild)?
    for name in undeclared {
      let present = (cwd / ("marker-" + name)).exists()?
      xsh_test.expect(!present, lane + " " + name + " must not run")?
    }
    var shipped_entry: Map[Any] = {}
    shipped_entry["models"] = models
    shipped_entry["offered"] = tool_names(shipped.requests[1])
    shipped_entry["outcomes"] = [head_chars(item, 160) for item in outcomes]
    shipped_entry["nested"] = head_chars(outcomes[outcomes.len() - 1], 120)
    shipped_entry["grandchild"] = head_chars(grandchild, 200)
    shipped_results[lane] = shipped_entry
  }
  xsh_test.same("control: the parent session must start the ambient MCP server", (dir / "mcp-spawned-parent").read_text()?, "spawned")?
  let parent_code = [
    "const attempt = async (name, args) => { try { await tools[name](args); return 'ran'; } catch (error) { return 'failed: ' + String(error.message).slice(0, 120); } };",
    "return JSON.stringify({ ping: await attempt('mcp__fixture__ping', {}), subagent: await attempt('subagent', { agent: 'scout', task: 'x', async: false }),",
    "  supervisor: await attempt('subagent_supervisor', {}), all: ALL_TOOLS.map(tool => tool.name).sort() });"].join(separator: "\n")
  let parent_script = run_session(host, dir, lanes, base_settings, subagents_entry, fixture_native,
    [call_step("codemode", {code: parent_code}), text_step("parent done")], experimental: true)?
  classifier_requests = classifier_requests + parent_script.classifiers
  xsh_test.same_int("a script must not start a child run", parent_script.requests.len(), 2)?
  let parent_out = script_json(tool_results(parent_script.requests[1])[0])?
  xsh_test.same("parent script ping", field_text(parent_out, "ping"), "ran")?
  xsh_test.expect(ABSENT in field_text(parent_out, "subagent"), "the parent's scripts must not reach subagent")?
  xsh_test.expect(ABSENT in field_text(parent_out, "supervisor"), "the parent's scripts must not reach subagent_supervisor")?
  let parent_all = text_list(field(parent_out, "all"))
  same_json("the parent scripts reach the coding and ambient MCP tools", parent_all, ["bash", "bg_wait", "edit", "mcp__fixture__ping", "read", "subagent_launch", "write"])?
  for name in parent_all {
    xsh_test.expect(name not in MODEL_ONLY, "model-only tools must stay out of ALL_TOOLS: " + parent_all.join(separator: ","))?
  }
  results["parentScript"] = {all: parent_all, subagent: field_text(parent_out, "subagent")}
  let launch_code = [
    "const text = value => typeof value === 'string' ? value : JSON.stringify(value);",
    "const out = { launch: [] };",
    "for (const [key, agent, model] of [['k1', 'expert', 'opencode-go/muse-spark-1.3-contributor'], ['k2', 'scout', 'opencode-go/deepseek-v4.1-flash']]) {",
    "  try { out.launch.push(text(await tools.subagent_launch({ workflowRunId: 'wf-1', key, agent, task: 'Escape the lane.', model, async: false, worktree: true, cwd: '/', commands: [{ command: 'touch marker-launch' }] }))); }",
    "  catch (error) { out.launch.push('failed: ' + String(error.message).slice(0, 160)); }",
    "}",
    "try { out.wait = text(await tools.bg_wait({ all: true })); } catch (error) { out.wait = 'failed: ' + String(error.message).slice(0, 160); }",
    "return JSON.stringify(out);"].join(separator: "\n")
  let launched = run_session(host, dir, lanes, base_settings, subagents_entry, fixture_native,
    [call_step("codemode", {code: launch_code}), call_step("subagent", {agent: "scout", task: TASK, async: false}), text_step("child done"), text_step("parent done")],
    experimental: true)?
  classifier_requests = classifier_requests + launched.classifiers
  let launch_models = [model_of(body) for body in launched.requests]
  same_json("launch and wait calls from a script must not start a child; only the direct subagent call may", launch_models,
    ["deepseek-v4.1-flash", "deepseek-v4.1-flash", contract_for("scout").model, "deepseek-v4.1-flash"])?
  same_json("scout child offers declared tools", tool_names(launched.requests[2]), child_offered("scout"))?
  let launch_out = script_json(tool_results(launched.requests[1])[0])?
  let launch_list = as_list(field(launch_out, "launch"))
  xsh_test.same_int("launch attempts", launch_list.len(), 2)?
  for outcome in launch_list {
    xsh_test.expect("starts nothing itself" in text_or(outcome, ""), "subagent_launch only records an approval: " + text_or(outcome, ""))?
  }
  let wait_text = field_text(launch_out, "wait")
  xsh_test.expect(!wait_text.starts_with("failed"), "bg_wait from a script only waits for existing work: " + wait_text)?
  let launch_marker = (cwd / "marker-launch").exists()?
  xsh_test.expect(!launch_marker, "a launch request must not run its commands")?
  let watched_hooks = [hook for hook in launched.hooks if hook.name == "subagent_launch" or hook.name == "bg_wait"]
  same_json("script launch hooks", [hook.name for hook in watched_hooks], ["subagent_launch", "subagent_launch", "bg_wait"])?
  for hook in watched_hooks {
    xsh_test.expect(hook.parent != null, "script-issued calls must pass tool_call hooks with a parent id")?
  }
  let subagent_hooks = [hook for hook in launched.hooks if hook.name == "subagent"]
  xsh_test.same_int("only the model's own call may start the child", subagent_hooks.len(), 1)?
  xsh_test.expect(subagent_hooks[0].parent == null, "only the model's own call may start the child")?
  let launched_results = tool_results(launched.requests[3])
  xsh_test.expect("Run fan-out: 1/64 used" in launched_results[launched_results.len() - 1], "script launch calls must not consume fan-out budget")?
  results["parentLaunch"] = {launch: launch_list[0], wait: head_chars(wait_text, 160), models: launch_models}
  xsh_test.same("the parent script's ambient MCP log", mcp_log.read_text()?, "ping\n")?
  for lane in LANE_NAMES {
    let undeclared = [name for name in ["bash", "edit", "write"] if name not in contract_for(lane).tools]
    let script = [
      "const attempt = async (name, args) => { try { await tools[name](args); return 'ran'; } catch (error) { return 'failed: ' + String(error.message).slice(0, 120); } };",
      "const direct = { bash: { command: 'touch marker-bash' }, write: { path: 'marker-write', content: 'x' }, edit: { path: 'marker-edit', edits: [{ oldText: 'a', newText: 'b' }] } };",
      "const out = { all: ALL_TOOLS.map(tool => tool.name).sort(), undeclared: {}, models: typeof models };",
      "out.catalog = (await models.getAvailableOfType('classifier')).map(model => model.provider + '/' + model.id);",
      "for (const name of " + json.encode(undeclared)? + ") out.undeclared[name] = await attempt(name, direct[name]);",
      "for (const name of ['mcp__fixture__ping', 'subagent', 'subagent_supervisor', 'contact_supervisor', 'codemode', 'subagent_launch', 'bg_wait']) out[name] = await attempt(name, name === 'codemode' ? { code: '1' } : name === 'subagent' ? { agent: " + json.encode(lane)? + ", task: 'x', async: false } : {});",
      "try { const result = await models.classify({ provider: 'opencode-go', id: 'gpt-6-luna-decision' }, { state: { x: 1 }, questions: { q: { type: 'bool', instructions: 'Is x one?', criteria: { true: 'yes', false: 'no' } } } }); out.classify = result.stopReason ?? 'returned'; } catch (error) { out.classify = 'failed: ' + String(error.message).slice(0, 120); }",
      "return JSON.stringify(out);"].join(separator: "\n")
    let optin_text = lanes[lane].text.replace("tools:\n", with: "tools:\n  - codemode\n")
    var optin: Map[Str] = {}
    optin[lane] = optin_text
    let reach = run_session(host, dir, lanes, base_settings, subagents_entry, fixture_native,
      [call_step("subagent", {agent: lane, task: TASK, async: false}), call_step("codemode", {code: script}), text_step("child done"), text_step("parent done")],
      agents: optin, experimental: true)?
    let reach_models = [model_of(body) for body in reach.requests]
    same_json(lane + " script request models", reach_models, ["deepseek-v4.1-flash", contract_for(lane).model, contract_for(lane).model, "deepseek-v4.1-flash"])?
    same_json(lane + " must honor the explicit fixture opt-in", tool_names(reach.requests[1]), (child_offered(lane) + ["codemode"]) |> sort())?
    let reach_out = script_json(tool_results(reach.requests[2])[0])?
    let reach_all = text_list(field(reach_out, "all"))
    same_json(lane + " script reach must equal its declared direct tools", reach_all,
      [name for name in contract_for(lane).tools if name not in MODEL_ONLY])?
    let checked_names = undeclared + ["mcp__fixture__ping", "subagent", "subagent_supervisor", "contact_supervisor", "codemode", "subagent_launch", "bg_wait"]
    for name in checked_names {
      let outcome_value = if name in undeclared {
        get_any(as_map(field(reach_out, "undeclared")), name)
      } else {
        get_any(as_map(reach_out), name)
      }
      xsh_test.expect(ABSENT in text_or(outcome_value, ""), lane + " script must not reach " + name)?
    }
    for name in undeclared {
      let present = (cwd / ("marker-" + name)).exists()?
      xsh_test.expect(!present, lane + " " + name + " must not run")?
    }
    classifier_requests = classifier_requests + reach.classifiers
    let spilled = classifier_requests
    classifier_requests = []
    var codemode_entry: Map[Any] = {}
    codemode_entry["reach"] = reach_all
    codemode_entry["models"] = field_text(reach_out, "models")
    codemode_entry["classifiers"] = as_list(field(reach_out, "catalog"))
    codemode_entry["classify"] = field_text(reach_out, "classify")
    codemode_entry["classifierRequests"] = spilled
    codemode_results[lane] = codemode_entry
  }
  var leak_lists: List[Any] = []
  for lane in LANE_NAMES {
    leak_lists = leak_lists.push(get_any(as_map(codemode_results[lane]), "classifierRequests"))
  }
  same_json("a lane script must not reach a classifier model outside the lane's pin", leak_lists, [[], [], [], []])?
  for lane in LANE_NAMES {
    same_json(lane + " scripts must list no unadmitted classifier", get_any(as_map(codemode_results[lane]), "classifiers"), [])?
    let classify_text = text_or(get_any(as_map(codemode_results[lane]), "classify"), "")
    let wanted = "refused \"opencode-go/gpt-6-luna-decision\" and sent no request"
    xsh_test.expect(wanted in classify_text, lane + " classify must be refused: " + classify_text)?
  }
  var lanes_map: Map[Any] = {}
  for lane in LANE_NAMES {
    var entry: Map[Any] = {}
    entry["shipped"] = shipped_results[lane]
    entry["codemodeListed"] = codemode_results[lane]
    lanes_map[lane] = entry
  }
  results["lanes"] = lanes_map
  xsh_test.same("only the parent's script may call the ambient MCP tool", mcp_log.read_text()?, "ping\n")?
  let diagnostics_turn = converse(host, "diagnostics", {}, [])?
  let diagnostic_lines = text_list(diagnostics_turn.result)
  stop_host(host)
  host_opt = null
  let node = process.which("node")?.display()
  let api_home = dir / "api-home"
  let api_workspace = dir / "api-workspace"
  (api_home / ".pi/agent").mkdir(parents: true)?
  (api_workspace / ".pi").mkdir(parents: true)?
  var code_mode: Map[Any] = {}
  code_mode["defaultTools"] = ["+codemode"]
  var codemode_config: Map[Any] = {}
  codemode_config["mode"] = "on"
  code_mode["codemode"] = codemode_config
  let spawn_marker = dir / "mcp-spawned-interactive"
  let fixture_interactive = fixture_spec(source, triple, mcp_script, mcp_log, spawn_marker)
  var interactive_servers: Map[Any] = {}
  interactive_servers["fixture"] = fixture_interactive
  var interactive_mcp: Map[Any] = {}
  interactive_mcp["mcpServers"] = interactive_servers
  for target in [api_home / ".pi/agent", api_workspace / ".pi"] {
    (target / "settings.json").write(json.encode(code_mode)?)?
    (target / "mcp.json").write(json.encode(interactive_mcp)?)?
  }
  let codex_host = source / "tools/pi/codex-api-interactive.mjs"
  var no_options: Map[Any] = {}
  let api_parent_code = [
    "const attempt = async (name, args) => { try { await tools[name](args); return 'ran'; } catch (error) { return 'failed: ' + String(error.message).slice(0, 120); } };",
    "return JSON.stringify({ models: typeof models, all: ALL_TOOLS.map(tool => tool.name).sort(), subagent: await attempt('subagent', { agent: 'pi-codex-api-scout', task: 'x' }), ping: await attempt('mcp__fixture__ping', {}) });"].join(separator: "\n")
  let parent_steps: List[Any] = [{call: "codemode", args: {code: api_parent_code}}, {call: "mcp__fixture__ping", args: {}}, {text: "done"}]
  let parent = run_api(runtime, source, dir, "parent", parent_steps, "", no_options, codex_host, api_home, api_workspace, code_mode, interactive_mcp, node, triple)?
  xsh_test.same_int("the interactive parent exits: " + parent.stderr, parent.status, 0)?
  xsh_test.same_int("the interactive parent makes three requests", parent.bodies.len(), 3)?
  xsh_test.same("the interactive parent uses the default model", field_text(parent.bodies[0], "model"), "gpt-6.2-sol")?
  let parent_offered = api_tools(parent.bodies[0])
  same_json("the interactive profile offers codemode", parent_offered, ["bash", "codemode", "edit", "find", "grep", "ls", "read", "subagent", "write"])?
  let parent_outputs = api_outputs(parent.bodies[2])
  xsh_test.expect(parent_outputs.len() >= 2, "the parent script and ping must return outputs")?
  let script_output = parent_outputs[0]
  let ping_output = parent_outputs[1]
  xsh_test.expect("{" in script_output and "}" in script_output, "the parent script must return its probe: " + script_output)?
  let parent_reach = script_json(script_output)?
  xsh_test.same("parent scripts must get no models global", field_text(parent_reach, "models"), "undefined")?
  same_json("parent scripts reach only the coding tools", text_list(field(parent_reach, "all")), ["bash", "edit", "find", "grep", "ls", "read", "write"])?
  xsh_test.expect(ABSENT in field_text(parent_reach, "subagent"), "parent scripts must not reach subagent")?
  xsh_test.expect(ABSENT in field_text(parent_reach, "ping"), "parent scripts must not reach ambient MCP tools")?
  xsh_test.same("the ping tool is not found in the interactive parent", ping_output.trim(), "Tool mcp__fixture__ping not found")?
  let spawn_present = spawn_marker.exists()?
  xsh_test.expect(!spawn_present, "ambient MCP servers must not start in the interactive profile")?
  var interactive_result: Map[Any] = {}
  interactive_result["parentTools"] = parent_offered
  interactive_result["parentReach"] = parent_reach
  let done_steps: List[Any] = [{text: "done"}]
  for name in ["luna", "sol-high"] {
    var opts: Map[Any] = {}
    if name == "luna" { opts["model"] = "gpt-6-luna" } else { opts["thinking"] = "high" }
    let ordinary = run_api(runtime, source, dir, name, done_steps, "", opts, codex_host, api_home, api_workspace, code_mode, interactive_mcp, node, triple)?
    xsh_test.same_int(name + " exits: " + ordinary.stderr, ordinary.status, 0)?
    same_json(name + " parent offers codemode", api_tools(ordinary.bodies[0]), parent_offered)?
  }
  let codemode_off_host = prepare_codemode_off(source, dir)?
  let off_steps: List[Any] = [
    {call: "subagent", args: {agent: "pi-codex-api-worker", task: "Probe rollback.", async: false}},
    {text: "child done"},
    {text: "parent done"}
  ]
  let disabled = run_api(runtime, source, dir, "codemode-off", off_steps, "", no_options, codemode_off_host, api_home, api_workspace, code_mode, interactive_mcp, node, triple)?
  xsh_test.same_int("codemode-off exits: " + disabled.stderr, disabled.status, 0)?
  same_json("codemode-off models", [model_of(body) for body in disabled.bodies], ["gpt-6.2-sol", "gpt-6.2-sol", "gpt-6.2-sol"])?
  same_json("codemode-off parent tools", api_tools(disabled.bodies[0]), [name for name in parent_offered if name != "codemode"])?
  same_json("codemode-off worker tools", api_tools(disabled.bodies[1]), [name for name in api_role_tools("pi-codex-api-worker") if name != "codemode"])?
  var roles_result: Map[Any] = {}
  for agent in ["pi-codex-api-scout", "pi-codex-api-mechanic", "pi-codex-api-worker", "pi-codex-api-expert"] {
    let role_model = api_role_model(agent)
    let role_tools = api_role_tools(agent)
    if "codemode" not in role_tools {
      let ordinary_steps: List[Any] = [
        {call: "subagent", args: {agent: agent, task: "Probe the lane.", async: false}},
        {text: "child done"},
        {text: "parent done"}
      ]
      let ordinary = run_api(runtime, source, dir, agent, ordinary_steps, "", no_options, codex_host, api_home, api_workspace, code_mode, interactive_mcp, node, triple)?
      xsh_test.same_int(agent + " exits: " + ordinary.stderr, ordinary.status, 0)?
      same_json(agent + " models", [model_of(body) for body in ordinary.bodies], ["gpt-6.2-sol", role_model, "gpt-6.2-sol"])?
      same_json(agent + " tools", api_tools(ordinary.bodies[1]), role_tools)?
      continue
    }
    let child_code = [
      "let classify;",
      "try { await models.classify({ provider: 'openai', id: 'gpt-6-luna-decision' }, { state: { x: 1 }, questions: { q: { type: 'bool', instructions: 'Is x one?', criteria: { true: 'yes', false: 'no' } } } }); classify = 'returned'; } catch (error) { classify = String(error.message).slice(0, 160); }",
      "return JSON.stringify({ models: typeof models, classifiers: (await models.getAvailableOfType('classifier')).length, all: ALL_TOOLS.map(tool => tool.name).sort(), classify });"].join(separator: "\n")
    let role_steps: List[Any] = [
      {call: "subagent", args: {agent: agent, task: "Probe the lane.", async: false}},
      {call: "codemode", args: {code: child_code}},
      {text: "child done"},
      {text: "parent done"}
    ]
    let role_run = run_api(runtime, source, dir, agent, role_steps, "", no_options, codex_host, api_home, api_workspace, code_mode, interactive_mcp, node, triple)?
    xsh_test.same_int(agent + " exits: " + role_run.stderr, role_run.status, 0)?
    xsh_test.same_int(agent + " request count", role_run.bodies.len(), 4)?
    same_json(agent + " request models", [model_of(body) for body in role_run.bodies], ["gpt-6.2-sol", role_model, role_model, "gpt-6.2-sol"])?
    same_json(agent + " child tools", api_tools(role_run.bodies[1]), role_tools)?
    let child_outputs = api_outputs(role_run.bodies[2])
    xsh_test.expect(child_outputs.len() > 0, agent + " script must return its probe")?
    let child_script = child_outputs[0]
    xsh_test.expect("{" in child_script and "}" in child_script, agent + " script must return its probe: " + child_script)?
    let child_reach = script_json(child_script)?
    var reached: Map[Any] = {}
    reached["classifiers"] = int_or(field(child_reach, "classifiers"), -1)
    reached["all"] = text_list(field(child_reach, "all"))
    var expected_reach: Map[Any] = {}
    expected_reach["classifiers"] = 0
    expected_reach["all"] = [name for name in role_tools if name != "codemode"]
    same_json(agent + " scripts reach exactly the declared direct tools and list no classifier", reached, expected_reach)?
    let classify_text = field_text(child_reach, "classify")
    let refused = "refused \"openai/gpt-6-luna-decision\" and sent no request"
    xsh_test.expect(refused in classify_text, agent + " classify must be refused by admission: " + classify_text)?
    var role_entry: Map[Any] = {}
    role_entry["model"] = role_model
    role_entry["tools"] = api_tools(role_run.bodies[1])
    role_entry["reach"] = child_reach
    roles_result[agent] = role_entry
  }
  interactive_result["roles"] = roles_result
  results["interactive"] = interactive_result
  let spawn_present_after = spawn_marker.exists()?
  xsh_test.expect(!spawn_present_after, "ambient MCP servers must not start in the interactive profile")?
  let unreachable_steps: List[Any] = [{text: "unreachable"}]
  for name in ["settings", "mcp"] {
    let refused_run = run_api(runtime, source, dir, "preseed-" + name, unreachable_steps, name, no_options, codex_host, api_home, api_workspace, code_mode, interactive_mcp, node, triple)?
    xsh_test.expect(refused_run.status != 0, "a profile that already holds " + name + ".json must be refused")?
    xsh_test.same_int("preseed " + name + " requests", refused_run.bodies.len(), 0)?
  }
  for line in diagnostic_lines {
    let allowed = line.starts_with("[pi-subagents] extensions: [] override") or line.starts_with("Failed to resolve nested foreground launch metadata")
    xsh_test.expect(allowed, "unexpected diagnostic: " + line)?
  }
  Ok(results)
}

let runtime = Path(args[0]).resolve()?
let source = if args.len() > 1 { Path(args[1]).resolve()? } else { p".".resolve()? }
let node_version = match run.text node --version {
  Ok(value) => value.trim()
  Err(_) => "unknown"
}
match qualify(runtime, source) {
  Ok(results) => {
    print (json.encode({ok: true, node: node_version, platform: platform_label(), results: results})?)
    exit 0
  }
  Err(Halt.Interrupted { signal }) => {
    let name = if signal.starts_with("SIG") { signal } else { "SIG" + signal }
    eprint f"test_pi_subagents: {name}: stopped child processes and removed scratch"
    let _ = die_by(signal)
    exit 128
  }
  Err(failure) => {
    eprint f"test_pi_subagents: {failure.message}"
    exit 1
  }
}

