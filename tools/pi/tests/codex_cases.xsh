##! The codex-api batch and interactive runtime cases, with the scripted Responses API served from XSH over loopback.

use pi_api_profile
use sdk_host
use xsh_test

const KEY = "sk-fixture-only"
const PLACEHOLDER = "sk-pi-codex-api-placeholder"
const ROLE = "pi-codex-api-worker"
const PROMPT = "@literal prompt with --flags"
const URL = "https://api.openai.com/v1/responses"
const NANOS = 1000000000
const RUNTIME_TOOL_SCRIPT = r"""#!/bin/sh
[ "$OPENAI_API_KEY" = "sk-pi-codex-api-placeholder" ] || exit 11
[ -z "${PI_CODEX_API_KEY_FD+x}" ] || exit 12
if env | grep -F -- "sk-fixture-only" >/dev/null; then exit 13; fi
printf '%s\n' "Tool credential placeholder proof"
"""
const INTERACTIVE_TOOL_SCRIPT = r"""#!/bin/sh
if env | grep -F -- "sk-fixture-only" >/dev/null; then exit 13; fi
[ -z "${PI_CODEX_API_KEY_FD+x}" ] || exit 12
[ "$OPENAI_API_KEY" = "sk-pi-codex-api-placeholder" ] || exit 11
printf '%s\n' "tool environment proof"
"""

type HttpRequest = {conn: TcpConnection, method: Str, target: Str, auth: Str, body: Any}
type BatchRun = {exit_code: Int?, signal: Int?, stdout: Str, stderr: Str, events: List[Any], requests: List[Any]}
type InteractiveRun = {exit_code: Int, stdout: Str, stderr: Str, raw: Str, requests: List[Any]}
type TraceRequest = {url: Str, method: Str, body: Any}
type ExportReply = {id: Int?, result: Any?, error: Str?, event: Str?}
type ExportCall = {value: Any?, error: Str?}
type ToolName = {name: Str}
type ScopeAgent = {allow: List[Str]}
type ChildScope = {enforce: Bool, strict: Bool, allow: List[Str], agents: Map[ScopeAgent]}
type Pin = {name: Str, model: Str, thinking: Str}
type PromptPin = {model: Str, effort: Str}
type ModelEffort = {model: Str, effort: Str}
type RefusalCase = {model: Str, effort: Str, reason: Str}

proc parse_hex(text: Str) -> Result[Int, Error] {
  if text.is_empty() { return Err(xsh_test.TestError.Failed("empty chunk size")) }
  let digits = "0123456789abcdef"
  var value = 0
  for index in range(text.count_chars()) {
    let ch = text[index..index + 1].lower()
    if let place = digits.find(ch) {
      value = value * 16 + place
    } else {
      return Err(xsh_test.TestError.Failed(f"invalid chunk size: {text}"))
    }
  }
  Ok(value)
}

proc decode_chunked(conn: TcpConnection, initial: Bytes) -> Result[Bytes, Error] {
  var data = initial
  var body = b""
  var offset = 0
  while true {
    var line_end = data.find(b"\r\n", offset)
    while line_end == null {
      let more = conn.recv(65536, timeout: 30s)?
      if more.is_empty() { return Err(xsh_test.TestError.Failed("a chunked request ended early")) }
      data = bytes.concat([data, more])
      line_end = data.find(b"\r\n", offset)
    }
    let end = line_end ?? 0
    let line = data[offset..end].utf8()?
    let size = parse_hex(line.split(";")[0].trim())?
    offset = end + 2
    if size == 0 { return Ok(body) }
    while data.len() < offset + size + 2 {
      let more = conn.recv(65536, timeout: 30s)?
      if more.is_empty() { return Err(xsh_test.TestError.Failed("a chunked request ended early")) }
      data = bytes.concat([data, more])
    }
    body = bytes.concat([body, data[offset..offset + size]])
    offset += size + 2
  }
  Err(xsh_test.TestError.Failed("a chunked request ended early"))
}

proc read_http(conn: TcpConnection) -> Result[HttpRequest, Error] {
  var head = b""
  while true {
    let ends = regex.find_bytes("\\r\\n\\r\\n", head)?
    if !ends.is_empty() {
      let head_text = head[..ends[0].start].utf8()?
      let lines = head_text.split("\r\n")
      let first = lines[0].split(" ")
      let method = if first.len() > 0 { first[0] } else { "" }
      let target = if first.len() > 1 { first[1] } else { "" }
      var auth = ""
      var length = 0
      var chunked = false
      if lines.len() > 1 {
        for line in lines[1..] {
          let lower = line.lower()
          if lower.starts_with("authorization:") { auth = line["authorization:".byte_len()..].trim() }
          if lower.starts_with("content-length:") { length = lower["content-length:".byte_len()..].trim().parse_int()? }
          if lower.starts_with("transfer-encoding:") and "chunked" in lower["transfer-encoding:".byte_len()..] { chunked = true }
        }
      }
      let rest = head[ends[0].start + 4..]
      var body_bytes = rest
      if chunked {
        body_bytes = decode_chunked(conn, rest)?
      } else {
        var size = rest.len()
        while size < length {
          let more = conn.recv(65536, timeout: 30s)?
          if more.is_empty() { return Err(xsh_test.TestError.Failed("a fixture request ended early")) }
          body_bytes = bytes.concat([body_bytes, more])
          size += more.len()
        }
      }
      let body = json.decode(body_bytes.utf8()?)?
      return Ok(HttpRequest(conn: conn, method: method, target: target, auth: auth, body: body))
    }
    let more = conn.recv(65536, timeout: 30s)?
    if more.is_empty() { return Err(xsh_test.TestError.Failed("a fixture request ended early")) }
    head = bytes.concat([head, more])
  }
  Err(xsh_test.TestError.Failed("a fixture request ended early"))
}

proc send_http(conn: TcpConnection, status: Str, headers: List[Str], body: Str) -> Result[Unit, Error] {
  var head = f"HTTP/1.1 {status}\r\n"
  for header in headers { head += header + "\r\n" }
  let payload = bytes.from_text(body)
  head += f"content-length: {payload.len()}\r\nconnection: close\r\n\r\n"
  conn.send(bytes.from_text(head), timeout: 10s)?
  conn.send(payload, timeout: 30s)?
  conn.close()?
  Ok(())
}

proc append_trace(trace: Path, line: Str) -> Result[Unit, Error] {
  let before = if trace.exists()? { trace.read_text()? } else { "" }
  trace.write(before + line + "\n")?
  Ok()
}

proc feed_credential(fifo: Path, source: Path) -> Result[Unit, Error] {
  let status = process.run(process.command_argv("/bin/sh", ["sh", "-c", "cat \"$1\" > \"$2\"", "sh", source.display(), fifo.display()],
    timeout: 10s))?
  let code = status.exit_code() ?? -1
  xsh_test.same_int("credential writer", code, 0)
}

proc credential_wrapper(root: Path) -> Result[Path, Error] {
  let wrapper = root / "fifo-wrapper.sh"
  if !wrapper.exists()? {
    wrapper.write("#!/bin/sh\nexec 3<\"$1\"\nshift\nexec \"$@\"\n", mode: 0o755)?
  }
  Ok(wrapper)
}

proc function_item(id: Str, call_id: Str, name: Str, arguments: Str) -> Any {
  var item: Map[Any] = {}
  item["type"] = "function_call"
  item["id"] = id
  item["call_id"] = call_id
  item["name"] = name
  item["arguments"] = arguments
  item
}

proc message_item(id: Str, text: Str) -> Any {
  var annotations: List[Any] = []
  var part: Map[Any] = {}
  part["type"] = "output_text"
  part["text"] = text
  part["annotations"] = annotations
  var content: List[Any] = [part]
  var item: Map[Any] = {}
  item["type"] = "message"
  item["id"] = id
  item["role"] = "assistant"
  item["status"] = "completed"
  item["content"] = content
  item
}

proc item_added(item: Any, function_call: Bool) -> Result[Any, Error] {
  let source = item.require(Map[Any])?
  var copy: Map[Any] = {}
  for {key, value} in source { copy[key] = value }
  if function_call {
    copy["arguments"] = ""
  } else {
    var content: List[Any] = []
    copy["content"] = content
  }
  Ok(copy)
}

proc completion_sse(item: Any, function_call: Bool, count: Int, runtime_usage: Bool) -> Result[Str, Error] {
  let added = item_added(item, function_call)?
  var details: Map[Any] = {}
  if runtime_usage {
    details["cached_tokens"] = 2
    details["cache_write_tokens"] = 3
  } else {
    details["cached_tokens"] = 0
  }
  var usage: Map[Any] = {}
  usage["input_tokens"] = 20
  usage["output_tokens"] = 7
  usage["total_tokens"] = 27
  usage["input_tokens_details"] = details
  var outputs: List[Any] = [item]
  var response: Map[Any] = {}
  response["id"] = f"resp_{count}"
  response["status"] = "completed"
  response["output"] = outputs
  response["usage"] = usage
  var added_event: Map[Any] = {}
  added_event["sequence_number"] = 0
  added_event["type"] = "response.output_item.added"
  added_event["output_index"] = 0
  added_event["item"] = added
  var done_event: Map[Any] = {}
  done_event["sequence_number"] = 1
  done_event["type"] = "response.output_item.done"
  done_event["output_index"] = 0
  done_event["item"] = item
  var completed_event: Map[Any] = {}
  completed_event["sequence_number"] = 2
  completed_event["type"] = "response.completed"
  completed_event["response"] = response
  var events: List[Any] = [added_event, done_event, completed_event]
  var text = ""
  for event in events {
    let kind = json.get(event, ["type"], "").require(Str)?
    if !kind.is_empty() { text += f"event: {kind}\n" }
    text += f"data: {json.encode(event)?}\n\n"
  }
  Ok(text)
}

proc runtime_answer(scenario: Str, count: Int, tool_command: Str) -> Result[Str, Error] {
  if scenario == "tool-env" and (count == 1 or count == 3) {
    let item = function_item(f"fc_env_{count}", f"call_env_{count}", "bash", json.encode({command: tool_command})?)
    return completion_sse(item, true, count, true)
  }
  let subagent_at = if scenario == "tool-env" { 2 } else { 1 }
  if count == subagent_at and scenario != "parent-mismatch" {
    var arguments: Map[Any] = {}
    arguments["agent"] = ROLE
    arguments["task"] = "Return the child fixture proof."
    match scenario {
      "blocked-astra" => { arguments["model"] = "openai/gpt-6.3-astra" }
      "blocked-async" => { arguments["async"] = true }
      "blocked-workflow" => { arguments["workflow"] = "fixture" }
      "blocked-machine" => { arguments["machine"] = "other-host" }
      else => {}
    }
    let item = function_item("fc_fixture", "call_fixture", "subagent", json.encode(arguments)?)
    return completion_sse(item, true, count, true)
  }
  let item = message_item(f"msg_{count}", f"Fixture answer {count}")
  completion_sse(item, false, count, true)
}

proc interactive_pin(scenario: Str, prior: Int) -> PromptPin {
  if prior == 1 {
    match scenario {
      "delegated-scout" => return PromptPin(model: "gpt-6-luna", effort: "medium")
      "delegated-mechanic" => return PromptPin(model: "gpt-6-luna", effort: "medium")
      else => {}
    }
  }
  PromptPin(model: "gpt-6.2-sol", effort: "medium")
}

proc interactive_item(scenario: Str, count: Int, tool_command: Str) -> Result[Any, Error] {
  let is_call = count == 1 and scenario != "resume"
  if is_call and scenario == "tool-env" {
    let item = function_item("fc_env", "call_env", "bash", json.encode({command: tool_command})?)
    return Ok(item)
  }
  if is_call {
    var arguments: Map[Any] = {}
    let agent = if scenario.starts_with("delegated-") {
      "pi-codex-api-" + scenario["delegated-".byte_len()..]
    } else {
      ROLE
    }
    arguments["agent"] = agent
    arguments["task"] = "Return the child fixture proof."
    match scenario {
      "blocked-astra" => { arguments["model"] = "openai/gpt-6.3-astra" }
      "blocked-model" => { arguments["model"] = "openai/gpt-6.2-sol" }
      "blocked-effort" => { arguments["thinking"] = "max" }
      "blocked-god" => { arguments["agent"] = "pi-codex-api-god" }
      "blocked-async" => { arguments["async"] = true }
      "blocked-workflow" => { arguments["workflow"] = "fixture" }
      "blocked-runner" => { arguments["runner"] = "other" }
      else => {}
    }
    let item = function_item("fc_1", "call_1", "subagent", json.encode(arguments)?)
    return Ok(item)
  }
  Ok(message_item(f"msg_{count}", f"Fixture answer {count}"))
}

proc parse_json_lines(text: Str, stdout: Str, label: Str) -> Result[List[Any], Error] {
  var parsed: List[Any] = []
  for line in text.split("\n") {
    if line.trim().is_empty() { continue }
    match json.decode(line) {
      Ok(value) => parsed += [value]
      Err(failure) => {
        let limit = if stdout.byte_len() > 2000 { 2000 } else { stdout.byte_len() }
        return Err(xsh_test.TestError.Failed(f"Invalid fixture trace or SDK event output: {stdout[0..limit]}: {label}: {failure.message}"))
      }
    }
  }
  Ok(parsed)
}

proc event_type(event: Any) -> Str {
  json.get(event, ["type"], "").require(Str) ?? ""
}

proc event_str(event: Any, key: Str) -> Str {
  json.get(event, [key], "").require(Str) ?? ""
}

proc event_bool(event: Any, key: Str) -> Bool {
  json.get(event, [key], false).require(Bool) ?? false
}

proc number_of(value: Any) -> Result[Float, Error] {
  match value.require(Float) {
    Ok(found) => Ok(found)
    Err(_) => Ok(value.require(Int)?.float())
  }
}

proc body_at(requests: List[Any], index: Int) -> Result[Any, Error] {
  let request = requests[index].require(TraceRequest)?
  Ok(request.body)
}

proc tool_names(body: Any) -> Result[List[Str], Error] {
  var names: List[Str] = []
  let direct = json.get(body, ["tools"], null)
  if direct != null {
    for tool in direct.require(List[Any])? {
      names += [tool.require(ToolName)?.name]
    }
  }
  let input = json.get(body, ["input"], [])
  for item in input.require(List[Any])? {
    if json.get(item, ["type"], "").require(Str)? == "additional_tools" {
      let extra = json.get(item, ["tools"], []).require(List[Any])?
      for tool in extra {
        names += [tool.require(ToolName)?.name]
      }
    }
  }
  Ok(names)
}

proc diagnostic_of(outcome: BatchRun) -> Result[Str, Error] {
  let tail = if outcome.events.len() > 4 { outcome.events[outcome.events.len() - 4..] } else { outcome.events }
  let full = json.encode({stderr: outcome.stderr, tail: tail})?
  let length = full.byte_len()
  if length > 4500 { Ok(full[length - 4500..]) } else { Ok(full) }
}

proc result_of(outcome: BatchRun, success: Bool) -> Result[Any, Error] {
  let diagnostic = diagnostic_of(outcome)?
  let expected = if success { 0 } else { 1 }
  xsh_test.same_int(f"fixture exit status\n{diagnostic}", outcome.exit_code ?? -1, expected)?
  var results: List[Any] = []
  for event in outcome.events {
    if event_type(event) == "pi_api.result" { results += [event] }
  }
  xsh_test.same_int(f"pi_api.result events\n{diagnostic}", results.len(), 1)?
  if outcome.events.len() == 0 { return Err(xsh_test.TestError.Failed(f"no SDK events\n{diagnostic}")) }
  let last = outcome.events[outcome.events.len() - 1]
  xsh_test.expect(event_bool(last, "success") == success, diagnostic)?
  Ok(last)
}

proc profile_dir(root: Path, name: Str) -> Result[Path, Error] {
  let dir = root / name
  dir.mkdir()?
  dir.chmod(0o700)?
  Ok(dir)
}

proc batch_start(source: Path, root: Path, runtime: Path, scenario: Str, dir: Path, check_only: Bool = false,
                 input: Str = PROMPT, model: Str = "gpt-6.2-sol", effort: Str = "medium") -> Result[BatchRun, Error] {
  let node_path = process.which("node")?.display()
  let loopback = source / "tools/pi/codex-api-fixture.mjs"
  let host_script = source / "tools/pi/codex-api.mjs"
  let sdk_path = runtime / "node_modules/@earendil-works/pi-coding-agent/dist/index.js"
  let workspace = root / "workspace"
  let home = root / "home"
  let stem = f"{scenario}-{model}-{effort}"
  let trace = root / f"{stem}.requests"
  let out = root / f"{stem}.stdout"
  let err = root / f"{stem}.stderr"
  trace.remove()?
  out.remove()?
  err.remove()?
  let listener = net.listen("127.0.0.1", 0)?
  defer { let _ = listener.close() }
  var held_conn: TcpConnection? = null
  defer { if let conn = held_conn { let _ = conn.close() } }
  let send_credential = !check_only and scenario != "missing-fd"
  let key_file = root / "fixture.key"
  if !key_file.exists()? { key_file.write(KEY, mode: 0o600)? }
  let fifo = root / f"{stem}.credential"
  if send_credential { fs.mkfifo(fifo, 0o600)? }
  let parent_path = env.get_or("PATH", "")?
  var variables: Map[Bytes] = {}
  variables["HOME"] = bytes.from_text(home.display())
  variables["PATH"] = bytes.from_text(parent_path)
  variables["XDG_CONFIG_HOME"] = bytes.from_text(f"{home}/config")
  variables["XDG_DATA_HOME"] = bytes.from_text(f"{home}/data")
  variables["XDG_CACHE_HOME"] = bytes.from_text(f"{home}/cache")
  variables["XDG_STATE_HOME"] = bytes.from_text(f"{home}/state")
  variables["OPENAI_API_KEY"] = bytes.from_text(if scenario == "missing-fd" { KEY } else { "sk-ambient-ignored" })
  variables["PI_OFFLINE"] = bytes.from_text("1")
  variables["PI_CODING_AGENT_DIR"] = bytes.from_text(dir.display())
  variables["FIXTURE_TRACE"] = bytes.from_text(trace.display())
  variables["FIXTURE_SCENARIO"] = bytes.from_text(scenario)
  variables["FIXTURE_MODEL"] = bytes.from_text(model)
  variables["FIXTURE_EFFORT"] = bytes.from_text(effort)
  variables["PI_FIXTURE_ORIGIN"] = bytes.from_text(f"http://127.0.0.1:{listener.port}")
  variables["PI_FIXTURE_SDK"] = bytes.from_text(sdk_path.display())
  variables["PI_FIXTURE_URL"] = bytes.from_text(URL)
  variables["PI_FIXTURE_REDIRECT"] = bytes.from_text("error")
  variables["PI_FIXTURE_PLACEHOLDER"] = bytes.from_text(PLACEHOLDER)
  if scenario != "missing-fd" { variables["PI_FIXTURE_KEY_FILE"] = bytes.from_text(key_file.display()) }
  match scenario {
    "parent-mismatch" => { variables["PI_FIXTURE_BIND"] = bytes.from_text("1:thinking:high") }
    "child-mismatch" => { variables["PI_FIXTURE_BIND"] = bytes.from_text("2:thinking:high") }
    "wire-mismatch" => { variables["PI_FIXTURE_BIND"] = bytes.from_text("2:payload:gpt-6.3-astra") }
    else => {}
  }
  if send_credential { variables["PI_CODEX_API_KEY_FD"] = bytes.from_text("3") }
  let place = pi_api_profile.Place(root: source, runtime:, profile: dir, sessions: dir / "sessions")
  let setup = pi_api_profile.batch(place, pi_api_profile.Lane(model:, thinking: effort), input)?
  var node_words: List[Str] = [node_path, "--import", loopback.display(), host_script.display(), setup.display()]
  if check_only { node_words += ["--check"] }
  var target = node_path
  var argv: List[Str] = node_words
  if send_credential {
    let wrapper = credential_wrapper(root)?
    target = wrapper.display()
    var shell_argv: List[Str] = [wrapper.display(), fifo.display()]
    shell_argv += node_words
    argv = shell_argv
  }
  let child = spawn process.command_argv(target, argv, cwd: workspace, env: variables, env_clear: true,
    stdin: p"/dev/null", stdout: out, stderr: err)?
  defer { let _ = child.cancel() }
  if send_credential { feed_credential(fifo, key_file)? }
  let limit = time.monotonic()? + 180 * NANOS
  var finished: Status? = null
  var count = 0
  while finished == null and time.monotonic()? < limit {
    match listener.accept(timeout: 2ms) {
      Ok(conn) => {
        let request = read_http(conn)?
        count += 1
        xsh_test.same("fixture request method", request.method, "POST")?
        xsh_test.same("fixture request target", request.target, "/v1/responses")?
        xsh_test.same("fixture request authorization", request.auth, f"Bearer {KEY}")?
        let body = request.body
        xsh_test.same("fixture request model", json.get(body, ["model"], "").require(Str)?, model)?
        let input_items = json.get(body, ["input"], []).require(List[Any])?
        var updates: List[Str] = []
        for item in input_items {
          if json.get(item, ["type"], "").require(Str)? == "configuration_update" {
            updates += [json.get(item, ["reasoning", "effort"], "").require(Str)?]
          }
        }
        let wire_effort = if effort == "off" { "none" } else { effort }
        let body_effort = json.get(body, ["reasoning", "effort"], "").require(Str)?
        if updates.len() > 0 {
          xsh_test.same("fixture request effort", body_effort, "medium")?
          for update in updates { xsh_test.same("fixture update effort", update, wire_effort)? }
        } else {
          xsh_test.same("fixture request effort", body_effort, wire_effort)?
        }
        var envelope: Map[Any] = {}
        envelope["url"] = URL
        envelope["method"] = "POST"
        envelope["body"] = body
        append_trace(trace, json.encode(envelope)?)?
        if scenario == "interrupt" {
          process.kill(child.pid, signal: "TERM")?
          held_conn = conn
        } else if scenario == "provider-error" {
          let payload = json.encode({error: {message: "fixture provider rejected request", type: "invalid_request_error"}})?
          send_http(conn, "400 Bad Request", ["content-type: application/json"], payload)?
        } else {
          let body_sse = runtime_answer(scenario, count, "sh fixture-tool-env.sh")?
          send_http(conn, "200 OK", ["content-type: text/event-stream"], body_sse)?
        }
      }
      Err(NetError.Timeout {..}) => {}
      Err(other) => { return Err(other) }
    }
    if let done = process.wait_timeout([child], 1ms)? { finished = done.status }
  }
  if finished == null {
    let _ = child.cancel()
    let _ = process.wait_timeout([child], 5s)
    let stderr = if err.exists()? { err.read_text()? } else { "" }
    return Err(xsh_test.TestError.Failed(f"{stem} timed out after 180 s: {stderr}"))
  }
  let status = finished
  let signaled = status.signaled()
  let signal: Int? = if signaled { status.signal_number()? } else { null }
  let exit_code: Int? = if signaled { null } else { status.exit_code()? }
  let stdout = if out.exists()? { out.read_text()? } else { "" }
  let stderr = if err.exists()? { err.read_text()? } else { "" }
  if scenario == "interrupt" {
    xsh_test.expect(signaled, f"interrupt did not die by SIGTERM: {stderr}")?
    xsh_test.same_int(f"interrupt signal\n{stderr}", status.signal_number()?, 15)?
  } else {
    xsh_test.expect(!signaled, f"unexpected fixture signal: {stderr}")?
  }
  xsh_test.expect(!(KEY in stdout) and !(KEY in stderr), "fixture key appeared in process output")?
  let events = parse_json_lines(stdout, stdout, "events")?
  let trace_text = if trace.exists()? { trace.read_text()? } else { "" }
  let requests = parse_json_lines(trace_text, stdout, "trace")?
  Ok(BatchRun(exit_code: exit_code, signal: signal, stdout: stdout, stderr: stderr, events: events, requests: requests))
}

## Runs the batch codex-api fixture across preflight, credential, delegated worker, selection, refusal, tool environment, blocked delegation, mismatch, provider error and interrupt cases, returning the success line.
export proc test_codex_api_runtime(root: Path, runtime: Path) -> Result[Str, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let fixture_root = scratch.host_path()?
  let workspace = fixture_root / "workspace"
  let home = fixture_root / "home"
  let user_skill = home / ".agents/skills/fixture-user-skill"
  user_skill.mkdir(parents: true)?
  (user_skill / "SKILL.md").write("---\nname: fixture-user-skill\ndescription: fixture user skill discovery\n---\nFixture skill.\n")?
  (workspace / ".pi/extensions").mkdir(parents: true)?
  (workspace / "AGENTS.md").write("Project fixture instructions.\n")?
  xsh_test.write_exec(workspace / "fixture-tool-env.sh", RUNTIME_TOOL_SCRIPT)?
  (workspace / ".pi/extensions/fixture.js").write("throw new Error(\"project extension loaded\");\n")?
  (workspace / ".pi/settings.json").write("{\"subagents\":{\"modelScope\":{\"enforce\":true,\"strict\":true,\"allow\":[\"openai/gpt-6.3-astra\"]}}}")?
  let shared = profile_dir(fixture_root, "shared-profile")?
  let ready = batch_start(root, fixture_root, runtime, "preflight", shared, true)?
  xsh_test.expect((ready.exit_code ?? -1) == 0, f"preflight status: {ready.stderr}\n{ready.stdout}")?
  let expected_ready = [{type: "pi_api.ready", model: "gpt-6.2-sol", provider: "openai", effort: "medium"}]
  xsh_test.same("preflight events", json.encode(ready.events)?, json.encode(expected_ready)?)?
  xsh_test.same_int("preflight requests", ready.requests.len(), 0)?
  xsh_test.expect(!(shared / "auth.json").exists()?, "preflight wrote credential storage")?
  let missing = batch_start(root, fixture_root, runtime, "missing-fd", profile_dir(fixture_root, "missing-fd")?)?
  let _ = result_of(missing, false)?
  xsh_test.same_int("missing-fd requests", missing.requests.len(), 0)?
  xsh_test.has("missing credential error", json.encode(missing.events)?, "requires a vault credential pipe")?
  let delegated = batch_start(root, fixture_root, runtime, "delegated", shared)?
  let totals = result_of(delegated, true)?
  xsh_test.same_int(f"delegated requests: {json.encode(delegated.events[delegated.events.len() - 4..])?}", delegated.requests.len(), 3)?
  let parent_input = json.encode(json.get(body_at(delegated.requests, 0)?, ["input"], null))?
  xsh_test.has("parent prompt", parent_input, PROMPT)?
  xsh_test.has("project instructions", parent_input, "Project fixture instructions")?
  xsh_test.has("user skill discovery", parent_input, "fixture user skill discovery")?
  xsh_test.has("worker advertised", parent_input, ROLE)?
  let worker_input = json.encode(json.get(body_at(delegated.requests, 1)?, ["input"], null))?
  xsh_test.has("child task", worker_input, "Return the child fixture proof")?
  let worker_tools = tool_names(body_at(delegated.requests, 1)?)?
  xsh_test.expect("bash" in worker_tools, "worker did not receive coding tools")?
  xsh_test.expect("subagent" not in worker_tools, "worker exposed further delegation")?
  let usage_input = json.get(totals, ["usage", "input"], 0).require(Int)?
  let usage_output = json.get(totals, ["usage", "output"], 0).require(Int)?
  let cost = number_of(json.get(totals, ["cost"], 0))?
  xsh_test.expect(usage_input > 0 and usage_output == 21 and cost > 0.0, f"totals: {json.encode(totals)?}")?
  let worker_auth = shared / "auth.json"
  if worker_auth.exists()? {
    let decoded = json.decode(worker_auth.read_text()?)?
    xsh_test.same("worker auth", json.encode(decoded)?, "{}")?
  }
  let selected_cases = [ModelEffort(model: "gpt-6-luna", effort: "low"), ModelEffort(model: "gpt-6-luna", effort: "off"),
    ModelEffort(model: "gpt-6.2-sol", effort: "high"), ModelEffort(model: "gpt-6.1-terra", effort: "max")]
  for selected_case in selected_cases {
    let name = f"selected-{selected_case.model}-{selected_case.effort}"
    let selected = batch_start(root, fixture_root, runtime, "selected", profile_dir(fixture_root, name)?, false, PROMPT,
      selected_case.model, selected_case.effort)?
    let _ = result_of(selected, true)?
    xsh_test.same_int(f"{name} requests", selected.requests.len(), 3)?
    for request in selected.requests {
      let body = request.require(TraceRequest)?.body
      xsh_test.same(name, json.get(body, ["model"], "").require(Str)?, selected_case.model)?
    }
  }
  let refusal_cases = [RefusalCase(model: "gpt-6.3-astra", effort: "medium", reason: "did not select the direct OpenAI model"),
    RefusalCase(model: "no-such-model", effort: "medium", reason: "did not select the direct OpenAI model"),
    RefusalCase(model: "gpt-4.1", effort: "off", reason: "is not a reasoning model"),
    RefusalCase(model: "gpt-6.2-sol", effort: "off", reason: "does not support off reasoning"),
    RefusalCase(model: "gpt-6-luna", effort: "minimal", reason: "does not support minimal reasoning")]
  for refusal_case in refusal_cases {
    let name = f"refused-{refusal_case.model}-{refusal_case.effort}"
    let refused = batch_start(root, fixture_root, runtime, "refused", profile_dir(fixture_root, name)?, true, PROMPT,
      refusal_case.model, refusal_case.effort)?
    xsh_test.same_int(f"{name} status", refused.exit_code ?? -1, 1)?
    xsh_test.has(f"{name} reason", json.encode(refused.events)?, refusal_case.reason)?
    xsh_test.same_int(f"{name} requests", refused.requests.len(), 0)?
  }
  let tool_env = batch_start(root, fixture_root, runtime, "tool-env", profile_dir(fixture_root, "tool-env")?)?
  let _ = result_of(tool_env, true)?
  xsh_test.same_int("tool-env requests", tool_env.requests.len(), 5)?
  xsh_test.has("first tool environment", json.encode(json.get(body_at(tool_env.requests, 1)?, ["input"], null))?, "Tool credential placeholder proof")?
  xsh_test.has("worker tool environment", json.encode(json.get(body_at(tool_env.requests, 3)?, ["input"], null))?, "Tool credential placeholder proof")?
  for scenario in ["blocked-astra", "blocked-async", "blocked-workflow", "blocked-machine", "child-mismatch"] {
    let denied = batch_start(root, fixture_root, runtime, scenario, profile_dir(fixture_root, scenario)?)?
    let _ = result_of(denied, true)?
    xsh_test.same_int(f"{scenario} made an unexpected child request", denied.requests.len(), 2)?
    var found: Map[Any] = {}
    var has_execution = false
    for event in denied.events {
      if event_type(event) == "tool_execution_end" and event_str(event, "toolName") == "subagent" and !has_execution {
        found = event.require(Map[Any])?
        has_execution = true
      }
    }
    xsh_test.expect(has_execution, f"{scenario} was not denied")?
    xsh_test.expect(event_bool(found, "isError"), f"{scenario} was not denied: {json.encode(found)?}")?
    if scenario == "child-mismatch" { xsh_test.has("child mismatch", json.encode(found)?, "unexpected reasoning level")? }
  }
  let parent_mismatch = batch_start(root, fixture_root, runtime, "parent-mismatch", profile_dir(fixture_root, "parent-mismatch")?)?
  let _ = result_of(parent_mismatch, false)?
  xsh_test.same_int("parent-mismatch requests", parent_mismatch.requests.len(), 0)?
  xsh_test.has("parent mismatch", json.encode(parent_mismatch.events)?, "unexpected reasoning level")?
  let wire_mismatch = batch_start(root, fixture_root, runtime, "wire-mismatch", profile_dir(fixture_root, "wire-mismatch")?)?
  let _ = result_of(wire_mismatch, false)?
  xsh_test.same_int("an invalid child request reached transport", wire_mismatch.requests.len(), 1)?
  xsh_test.has("wire mismatch", json.encode(wire_mismatch.events)?, "outside the selected model and reasoning profile")?
  let failure = batch_start(root, fixture_root, runtime, "provider-error", profile_dir(fixture_root, "provider-error")?, false,
    "/skill:fixture-user-skill check")?
  let _ = result_of(failure, false)?
  xsh_test.same_int("provider-error requests", failure.requests.len(), 1)?
  xsh_test.has("skill prompt", json.encode(json.get(body_at(failure.requests, 0)?, ["input"], null))?, "Fixture skill")?
  xsh_test.has("provider error", json.encode(failure.events)?, "fixture provider rejected request")?
  let interrupted = batch_start(root, fixture_root, runtime, "interrupt", profile_dir(fixture_root, "interrupt")?)?
  xsh_test.expect(interrupted.exit_code == null, "interrupt returned an exit status")?
  xsh_test.same_int("interrupt requests", interrupted.requests.len(), 1)?
  xsh_test.has("interrupt stderr", interrupted.stderr, "Pi API job interrupted")?
  for event in interrupted.events {
    xsh_test.expect(event_type(event) != "pi_api.result", "interrupt emitted a result event")?
  }
  Ok("ok: real Pi API SDK used the exact OpenAI Responses route for its parent and native worker")
}

proc files_under(dir: Path) -> Result[List[Path], Error] {
  var found: List[Path] = []
  if !dir.exists()? { return Ok(found) }
  for entry in fs.walk(dir, gitignore: false, hidden: true)? {
    if entry.kind == "file" { found += [entry.path] }
  }
  Ok(found)
}

proc interactive_run(source: Path, root: Path, runtime: Path, scenario: Str, dir: Path, sessions: Path,
                     options: pi_api_profile.Options, check_only: Bool, key_file: Path) -> Result[InteractiveRun, Error] {
  let node_path = process.which("node")?.display()
  let loopback = source / "tools/pi/codex-api-fixture.mjs"
  let host_script = source / "tools/pi/codex-api.mjs"
  let sdk_path = runtime / "node_modules/@earendil-works/pi-coding-agent/dist/index.js"
  let trace = root / f"{scenario}.trace"
  let out = root / f"{scenario}.stdout"
  let err = root / f"{scenario}.stderr"
  trace.remove()?
  out.remove()?
  err.remove()?
  let listener = net.listen("127.0.0.1", 0)?
  defer { let _ = listener.close() }
  let send_credential = !check_only and !options.list_models
  let fifo = root / f"{scenario}.credential"
  if send_credential { fs.mkfifo(fifo, 0o600)? }
  let parent_path = env.get_or("PATH", "")?
  var variables: Map[Bytes] = {}
  variables["HOME"] = bytes.from_text(f"{root}/home")
  variables["PATH"] = bytes.from_text(parent_path)
  variables["PI_OFFLINE"] = bytes.from_text("1")
  variables["FIXTURE_TRACE"] = bytes.from_text(trace.display())
  variables["FIXTURE_SCENARIO"] = bytes.from_text(scenario)
  variables["PI_FIXTURE_ORIGIN"] = bytes.from_text(f"http://127.0.0.1:{listener.port}")
  variables["PI_FIXTURE_SDK"] = bytes.from_text(sdk_path.display())
  variables["PI_FIXTURE_URL"] = bytes.from_text(URL)
  variables["PI_FIXTURE_REDIRECT"] = bytes.from_text("error")
  variables["PI_FIXTURE_KEY_FILE"] = bytes.from_text(key_file.display())
  if scenario == "ui" { variables["PI_FIXTURE_UI"] = bytes.from_text("ok") }
  if scenario == "ui-error" { variables["PI_FIXTURE_UI"] = bytes.from_text("error") }
  if send_credential { variables["PI_CODEX_API_KEY_FD"] = bytes.from_text("3") }
  let place = pi_api_profile.Place(root: source, runtime:, profile: dir, sessions:)
  let setup = pi_api_profile.interactive(place, options, pi_api_profile.codemode(source)?)?
  var node_words: List[Str] = [node_path, "--import", loopback.display(), host_script.display(), setup.display()]
  if check_only { node_words += ["--check"] }
  var target = node_path
  var argv: List[Str] = node_words
  if send_credential {
    let wrapper = credential_wrapper(root)?
    target = wrapper.display()
    var shell_argv: List[Str] = [wrapper.display(), fifo.display()]
    shell_argv += node_words
    argv = shell_argv
  }
  let child = spawn process.command_argv(target, argv, cwd: root / "workspace", env: variables, env_clear: true,
    stdin: p"/dev/null", stdout: out, stderr: err)?
  defer { let _ = child.cancel() }
  if send_credential { feed_credential(fifo, key_file)? }
  let seconds = if scenario.starts_with("ui") { 10 } else { 60 }
  let limit = time.monotonic()? + seconds * NANOS
  var finished: Status? = null
  var prior = 0
  while finished == null and time.monotonic()? < limit {
    match listener.accept(timeout: 2ms) {
      Ok(conn) => {
        let request = read_http(conn)?
        xsh_test.same("interactive request method", request.method, "POST")?
        xsh_test.same("interactive request target", request.target, "/v1/responses")?
        xsh_test.same("interactive request authorization", request.auth, f"Bearer {KEY}")?
        let body = request.body
        let pin = interactive_pin(scenario, prior)
        xsh_test.same("interactive request model", json.get(body, ["model"], "").require(Str)?, pin.model)?
        let input_items = json.get(body, ["input"], []).require(List[Any])?
        var configuration: Map[Any] = {}
        var has_configuration = false
        for item in input_items {
          if json.get(item, ["type"], "").require(Str)? == "configuration_update" {
            configuration = item.require(Map[Any])?
            has_configuration = true
          }
        }
        let body_effort = json.get(body, ["reasoning", "effort"], "").require(Str)?
        if has_configuration {
          xsh_test.same("interactive request effort", body_effort, "medium")?
          xsh_test.same("interactive configuration effort", json.get(configuration, ["reasoning", "effort"], "").require(Str)?, pin.effort)?
        } else {
          xsh_test.same("interactive request effort", body_effort, pin.effort)?
        }
        let tools = json.get(body, ["tools"], null)
        if tools != null {
          for tool in tools.require(List[Any])? {
            let name = json.get(tool, ["name"], "").require(Str)?
            xsh_test.expect(name != "create_goal" and name != "get_goal" and name != "update_goal", f"goal tool exposed: {name}")?
          }
        }
        append_trace(trace, json.encode(body)?)?
        prior += 1
        if scenario == "error" or (scenario == "child-error" and prior == 2) {
          let status_line = f"400 fixture {KEY}"
          let payload = json.encode({error: {message: f"fixture rejection {KEY}", type: "invalid_request_error"}})?
          send_http(conn, status_line, ["content-type: application/json", f"x-fixture-key: {KEY}"], payload)?
        } else {
          let item = interactive_item(scenario, prior, "sh fixture-tool-env.sh")?
          let function_call = json.get(item, ["type"], "").require(Str)? == "function_call"
          let body_sse = completion_sse(item, function_call, prior, false)?
          send_http(conn, "200 OK", ["content-type: text/event-stream"], body_sse)?
        }
      }
      Err(NetError.Timeout {..}) => {}
      Err(other) => { return Err(other) }
    }
    if let done = process.wait_timeout([child], 1ms)? { finished = done.status }
  }
  if finished == null {
    let _ = child.cancel()
    let _ = process.wait_timeout([child], 5s)
    let stderr = if err.exists()? { err.read_text()? } else { "" }
    return Err(xsh_test.TestError.Failed(f"interactive {scenario} timed out after {seconds} s: {stderr}"))
  }
  let status = finished
  let stdout = if out.exists()? { out.read_text()? } else { "" }
  let stderr = if err.exists()? { err.read_text()? } else { "" }
  xsh_test.expect(!status.signaled(), f"interactive {scenario} was signaled: {stderr}")?
  let exit_code = status.exit_code()?
  xsh_test.expect(!(KEY in stdout) and !(KEY in stderr), "credential appeared in process output")?
  let raw = if trace.exists()? { trace.read_text()?.trim() } else { "" }
  var requests: List[Any] = []
  if raw != "" and raw != "ui-initialized" {
    for line in raw.split("\n") {
      if line.is_empty() { continue }
      match json.decode(line) {
        Ok(value) => requests += [value]
        Err(failure) => { return Err(xsh_test.TestError.Failed(f"invalid interactive trace: {failure.message}")) }
      }
    }
  }
  Ok(InteractiveRun(exit_code: exit_code, stdout: stdout, stderr: stderr, raw: raw, requests: requests))
}

proc export_call(host: sdk_host.Host, id: Int, module_path: Path, name: Str, args: List[Any]) -> Result[ExportCall, Error] {
  sdk_host.send(host, id, "call_export", {module: module_path.display(), name: name, args: args})?
  let limit = time.monotonic()? + 30 * NANOS
  while time.monotonic()? < limit {
    for line in sdk_host.arrived(host)? {
      let reply = line.require(ExportReply)?
      if reply.event != null { continue }
      if reply.id == id {
        if let failure = reply.error { return Ok(ExportCall(value: null, error: failure)) }
        return Ok(ExportCall(value: reply.result, error: null))
      }
    }
    time.sleep(5ms)?
  }
  Err(xsh_test.TestError.Failed(f"guard export {name} timed out"))
}

proc openai_model(id: Str) -> Any {
  var model: Map[Any] = {}
  model["provider"] = "openai"
  model["api"] = "openai-responses"
  model["baseUrl"] = "https://api.openai.com/v1"
  model["id"] = id
  model
}

proc selection_context(model_id: Str, thinking: Str, trusted: Bool) -> Any {
  var callback: Map[Any] = {}
  callback["$returns"] = trusted
  var ctx: Map[Any] = {}
  ctx["model"] = openai_model(model_id)
  ctx["thinkingLevel"] = thinking
  ctx["isProjectTrusted"] = callback
  ctx
}

proc check_guard(root: Path, runtime: Path) -> Result[ChildScope, Error] {
  let scratch = fs.tempdir()?
  let dir = scratch.host_path()?
  let host = sdk_host.start(root, runtime, dir, {})?
  defer {
    let _ = sdk_host.stop(host)
    let _ = scratch.close()
  }
  let module_path = root / "tools/pi/codex-api-guard.mjs"
  let offered = pi_api_profile.roles(true)
  let policy = pi_api_profile.policy(offered)
  let scope = json.decode(json.encode(pi_api_profile.model_scope(offered, true))?)?.require(ChildScope)?
  xsh_test.expect(scope.enforce, "model scope is not enforced")?
  xsh_test.expect(scope.strict, "model scope is not strict")?
  let pins = [Pin(name: "pi-codex-api-scout", model: "gpt-6-luna", thinking: "medium"),
    Pin(name: "pi-codex-api-mechanic", model: "gpt-6-luna", thinking: "medium"),
    Pin(name: "pi-codex-api-worker", model: "gpt-6.2-sol", thinking: "medium"),
    Pin(name: "pi-codex-api-expert", model: "gpt-6.2-sol", thinking: "medium")]
  var expected_agents: Map[ScopeAgent] = {}
  for pin in pins { expected_agents[pin.name] = ScopeAgent(allow: [f"openai/{pin.model}"]) }
  xsh_test.same("scope agents", json.encode(scope.agents)?, json.encode(expected_agents)?)?
  xsh_test.same("scope allow", json.encode(scope.allow)?, json.encode(["openai/gpt-6-luna", "openai/gpt-6.2-sol"])?)
  var catalog: List[Any] = []
  for id in scope.allow { catalog += [openai_model(id["openai/".byte_len()..])] }
  var next_id = 100
  let valid_catalog = export_call(host, next_id, module_path, "laneCatalog", [catalog, policy])?
  next_id += 1
  xsh_test.expect(valid_catalog.error == null, f"laneCatalog rejected the lane catalog: {valid_catalog.error ?? ""}")?
  var catalog_index = 0
  for entry in catalog {
    var filtered: List[Any] = []
    var index = 0
    for other in catalog {
      if index != catalog_index { filtered += [other] }
      index += 1
    }
    let refused = export_call(host, next_id, module_path, "laneCatalog", [filtered, policy])?
    next_id += 1
    let message = refused.error ?? ""
    xsh_test.expect(refused.error != null and "no fallback" in message, f"laneCatalog accepted a catalog without {json.encode(entry)?}")?
    catalog_index += 1
  }
  for pin in pins {
    let valid_child = export_call(host, next_id, module_path, "assertSelection", [selection_context(pin.model, pin.thinking, false), policy])?
    next_id += 1
    xsh_test.expect(valid_child.error == null, f"assertSelection rejected {pin.name}: {valid_child.error ?? ""}")?
    for invalid in [selection_context(pin.model, "max", false), selection_context(pin.model, pin.thinking, true)] {
      let refused = export_call(host, next_id, module_path, "assertSelection", [invalid, policy])?
      next_id += 1
      let message = refused.error ?? ""
      xsh_test.expect(refused.error != null and "outside" in message, f"assertSelection accepted an invalid child for {pin.name}: {message}")?
    }
  }
  let astra = export_call(host, next_id, module_path, "assertSelection", [selection_context("gpt-6.3-astra", "medium", false), policy])?
  next_id += 1
  let astra_message = astra.error ?? ""
  xsh_test.expect(astra.error != null and "outside" in astra_message, f"assertSelection accepted Astra: {astra_message}")?
  Ok(scope)
}

## Runs the interactive codex-api fixture across preflight, model listing, delegated roles, blocked overrides, resume, provider error persistence, UI construction and the final credential scan, returning the success line.
export proc test_codex_api_interactive_runtime(root: Path, runtime: Path) -> Result[Str, Error] {
  let scope = check_guard(root, runtime)?
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let fixture_root = scratch.host_path()?
  for name in ["workspace", "home", "sessions"] { (fixture_root / name).mkdir(parents: true)? }
  let key_scratch = fs.tempdir()?
  defer { key_scratch.close()? }
  let key_file = key_scratch.host_path()? / "key"
  key_file.write(KEY, mode: 0o600)?
  xsh_test.write_exec(fixture_root / "workspace/fixture-tool-env.sh", INTERACTIVE_TOOL_SCRIPT)?
  let sessions = fixture_root / "sessions"
  let checked = interactive_run(root, fixture_root, runtime, "check", profile_dir(fixture_root, "check")?, sessions, pi_api_profile.Options(), true, key_file)?
  xsh_test.expect(checked.exit_code == 0, f"check status: {checked.stderr}")?
  let check_stdout = json.decode(checked.stdout.trim())?
  xsh_test.same("check ready", json.encode(check_stdout)?, json.encode({type: "pi_api.ready", provider: "openai", model: "gpt-6.2-sol", effort: "medium"})?)?
  xsh_test.same_int("check requests", checked.requests.len(), 0)?
  let models = interactive_run(root, fixture_root, runtime, "models", profile_dir(fixture_root, "models")?, sessions,
    pi_api_profile.Options(list_models: true), false, key_file)?
  xsh_test.expect(models.exit_code == 0, f"models status: {models.stderr}")?
  let model_lines = models.stdout.split("\n")
  for id in scope.allow {
    xsh_test.expect(id in model_lines, f"models listing lacks {id}: {models.stdout}")?
  }
  let lowered = models.stdout.lower()
  xsh_test.expect(!("astra" in lowered) and !("anthropic" in lowered) and !("google" in lowered),
    f"models listing exposed a forbidden provider: {models.stdout}")?
  xsh_test.same_int("models requests", models.requests.len(), 0)?
  let delegated = interactive_run(root, fixture_root, runtime, "delegated", profile_dir(fixture_root, "delegated")?, sessions,
    pi_api_profile.Options(print: true, prompt: "Fixture parent prompt"), false, key_file)?
  xsh_test.expect(delegated.exit_code == 0, f"delegated status: {delegated.stderr}")?
  xsh_test.same_int(f"delegated requests: {json.encode(delegated)?}", delegated.requests.len(), 3)?
  xsh_test.has("parent prompt", json.encode(json.get(delegated.requests[0], ["input"], null))?, "Fixture parent prompt")?
  xsh_test.has("child task", json.encode(json.get(delegated.requests[1], ["input"], null))?, "Return the child fixture proof")?
  let worker_tools = tool_names(delegated.requests[1])?
  xsh_test.expect("bash" in worker_tools, "worker did not receive bash")?
  xsh_test.expect("subagent" not in worker_tools, "worker exposed further delegation")?
  for role in ["scout", "mechanic", "expert"] {
    let scenario = "delegated-" + role
    let role_run = interactive_run(root, fixture_root, runtime, scenario, profile_dir(fixture_root, scenario)?,
      fixture_root / (scenario + "-sessions"), pi_api_profile.Options(print: true, prompt: f"Fixture {role} prompt"), false, key_file)?
    xsh_test.expect(role_run.exit_code == 0, f"{scenario} status: {role_run.stderr}")?
    xsh_test.same_int(f"{scenario} requests: {json.encode(role_run)?}", role_run.requests.len(), 3)?
    xsh_test.has(f"{scenario} child", json.encode(json.get(role_run.requests[1], ["input"], null))?, "Return the child fixture proof")?
    let child_tools = tool_names(role_run.requests[1])?
    xsh_test.expect("subagent" not in child_tools, f"{scenario} child exposed subagent")?
    xsh_test.expect(("bash" in child_tools) == (role != "scout"), f"{role} child tools: {json.encode(child_tools)?}")?
    if role == "scout" {
      xsh_test.expect("edit" not in child_tools and "write" not in child_tools, f"scout child tools: {json.encode(child_tools)?}")?
    }
  }
  let child_error = interactive_run(root, fixture_root, runtime, "child-error", profile_dir(fixture_root, "child-error")?,
    fixture_root / "child-error-sessions", pi_api_profile.Options(print: true, prompt: "Fixture child failure"), false, key_file)?
  xsh_test.expect(child_error.exit_code == 0, f"child-error status: {child_error.stderr}")?
  xsh_test.same_int(f"child-error requests: {json.encode(child_error)?}", child_error.requests.len(), 3)?
  xsh_test.has("child error feedback", json.encode(json.get(child_error.requests[2], ["input"], null))?, "fixture rejection")?
  let tool_env = interactive_run(root, fixture_root, runtime, "tool-env", profile_dir(fixture_root, "tool-env")?,
    fixture_root / "tool-env-sessions", pi_api_profile.Options(print: true, prompt: "Check tool environment"), false, key_file)?
  xsh_test.expect(tool_env.exit_code == 0, f"tool-env status: {tool_env.stderr}")?
  xsh_test.same_int("tool-env requests", tool_env.requests.len(), 2)?
  xsh_test.has("tool environment", json.encode(json.get(tool_env.requests[1], ["input"], null))?, "tool environment proof")?
  let blocked_pattern = regex.compile("foreground|blocked|override")?
  for scenario in ["blocked-astra", "blocked-model", "blocked-effort", "blocked-god", "blocked-async", "blocked-workflow", "blocked-runner"] {
    let blocked_sessions = fixture_root / (scenario + "-sessions")
    blocked_sessions.mkdir()?
    let blocked = interactive_run(root, fixture_root, runtime, scenario, profile_dir(fixture_root, scenario)?, blocked_sessions,
      pi_api_profile.Options(print: true, prompt: "Fixture block prompt"), false, key_file)?
    xsh_test.expect(blocked.exit_code == 0, f"{scenario} status: {blocked.stderr}")?
    xsh_test.same_int(f"{scenario} requests: {json.encode(blocked)?}", blocked.requests.len(), 2)?
    let reason_text = json.encode(json.get(blocked.requests[1], ["input"], null))?.lower()
    xsh_test.expect(blocked_pattern.matches(reason_text), f"{scenario} input lacks block reason: {reason_text}")?
  }
  let resumed = interactive_run(root, fixture_root, runtime, "resume", profile_dir(fixture_root, "resume")?, sessions,
    pi_api_profile.Options(print: true, prompt: "Fixture resume prompt", continue_last: true), false, key_file)?
  xsh_test.expect(resumed.exit_code == 0, f"resume status: {resumed.stderr}")?
  xsh_test.same_int("resume requests", resumed.requests.len(), 1)?
  xsh_test.has("resumed parent prompt", json.encode(json.get(resumed.requests[0], ["input"], null))?, "Fixture parent prompt")?
  let failed = interactive_run(root, fixture_root, runtime, "error", profile_dir(fixture_root, "error")?, sessions,
    pi_api_profile.Options(print: true, prompt: "Fixture failure"), false, key_file)?
  xsh_test.expect(failed.exit_code != 0, f"error status: {json.encode(failed)?}")?
  xsh_test.same_int(f"error requests: {json.encode(failed)?}", failed.requests.len(), 1)?
  xsh_test.has("provider rejection", failed.stderr + failed.stdout, "fixture rejection")?
  var persisted = ""
  for file in files_under(sessions)? { persisted += file.read_text()? + "\n" }
  xsh_test.has("persisted error", persisted, "fixture rejection")?
  xsh_test.lacks("provider error persisted the credential", persisted, KEY)?
  let ui = interactive_run(root, fixture_root, runtime, "ui", profile_dir(fixture_root, "ui")?, sessions, pi_api_profile.Options(), false, key_file)?
  xsh_test.expect(ui.exit_code == 0, f"ui status: {ui.stderr}")?
  xsh_test.same("ui trace", ui.raw, "ui-initialized")?
  let ui_error = interactive_run(root, fixture_root, runtime, "ui-error", profile_dir(fixture_root, "ui-error")?, sessions, pi_api_profile.Options(),
    false, key_file)?
  xsh_test.same_int(f"ui-error status: {ui_error.stderr}", ui_error.exit_code, 1)?
  xsh_test.has("ui failure", ui_error.stderr, "fixture UI failure")?
  xsh_test.same("ui-error trace", ui_error.raw, "ui-initialized")?
  for file in files_under(fixture_root)? {
    let name = file.display()
    if name.ends_with("fixture-tool-env.sh") { continue }
    xsh_test.lacks(f"credential written to {name}", file.read_text()?, KEY)?
  }
  Ok("ok: offline interactive profile, native worker, policy, persistence and UI construction")
}
