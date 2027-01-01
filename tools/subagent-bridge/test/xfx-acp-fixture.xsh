##! Scripted `xfx acp` fixture for the bridge tests: speaks the ACP stdio methods the supervisor uses and calls the loopback provider proxy like the pinned XFX worker.
##!
##! Usage: xfx-acp-fixture.xsh MODE FX_HOME -- acp --provider P --model M --effort E [--log-file L]

const SESSION_ID = "0123456789abcdef0123456789abcdef"
const CHECKPOINT = "deepseek/deepseek-v4.1-flash-1214"
const GATEWAY_URL = "https://ai-gateway.vercel.sh/v1"
const OPENROUTER_URL = "https://openrouter.ai/api/v1"
const KEY_TOKEN = rx"^[A-Za-z0-9._~+/=-]{8,4096}$"

type Args = {mode: Str, home: Str, provider: Str, model: Str, effort: Str, log: Str}
type Answer = {text: Str, refusal: Str, byte_len: Int}

proc parse_args(words: List[Str]) -> Result[Args, Error] {
  var mode = ""
  var home = ""
  var provider = ""
  var model = ""
  var effort = ""
  var log = ""
  var index = 0
  while index < words.len() {
    let word = words[index]
    if word == "--" {
      index += 1
      continue
    }
    if word == "--provider" { provider = words[index + 1] ?? ""; index += 2; continue }
    if word == "--model" { model = words[index + 1] ?? ""; index += 2; continue }
    if word == "--effort" { effort = words[index + 1] ?? ""; index += 2; continue }
    if word == "--log-file" { log = words[index + 1] ?? ""; index += 2; continue }
    if word == "acp" { index += 1; continue }
    if mode == "" and !word.starts_with("--") { mode = word; index += 1; continue }
    if home == "" and !word.starts_with("--") { home = word; index += 1; continue }
    index += 1
  }
  if mode == "" or home == "" { return Err(failed("xfx-acp-fixture: missing mode or FX_HOME")) }
  Ok(Args(mode:, home:, provider:, model:, effort:, log:))
}

error FixtureError = Failed(message: Str)

proc failed(message: Str) -> Error {
  FixtureError.Failed(message)
}

proc send(value: Any) {
  io.write_stdout(json.encode(value)? + "\n")?
  io.flush_stdout()?
}

proc ensure_log(home: Str, cwd: Str) -> Result[Unit, Error] {
  let directory = fp"{home}/sessions/v2/{SESSION_ID}"
  directory.mkdir(parents: true)?
  let location = directory / "log.jsonl"
  if !(location.exists() ?? false) {
    location.write(json.encode({v: 1, seq: 1, ts: 1, kind: "session_created", id: SESSION_ID, workspace: cwd, role: "root", provider: "opencode-go"})? + "\n", mode: 0o600)?
  }
  Ok()
}

proc config_options(args: Args) -> List[Any] {
  let provider = if args.mode == "wrong-provider" { "other-provider" } else { args.provider }
  let model = if args.mode == "wrong-model" { "other-model" } else { args.model }
  let effort = if args.mode == "wrong-effort" { "low" } else { args.effort }
  [{id: "provider", currentValue: provider}, {id: "model", currentValue: model}, {id: "effort", currentValue: effort},
   {id: "mode", currentValue: "ask"}]
}

proc append_model_call(args: Args, cause: Str, seconds: Int = 477266) -> Result[Unit, Error] {
  let location = fp"{args.home}/sessions/v2/{SESSION_ID}/log.jsonl"
  let row = json.encode({v: 1, seq: 2, ts: time.now(), kind: "item", turn: 1, type: "model_call",
                         data: {purpose: "turn", outcome: "failed", failure: cause, provider: args.provider, model: args.model, retry_after_s: seconds}})?
  location.write((location.read_text() ?? "") + row + "\n", mode: 0o600)?
  Ok()
}

var held_child: ProcessHandle? = null
var activity_child: ProcessHandle? = null
var activity_pid = 0

proc args_fx_home() -> Str {
  env.get_or("FX_HOME", "") ?? ""
}

proc hold_activity() -> Result[Unit, Error] {
  let spawned = match spawn process.command_argv("/bin/sleep", ["/bin/sleep", "300"], stdin: p"/dev/null", stdout: p"/dev/null", stderr: p"/dev/null") {
    Ok(found) => found
    Err(failure) => {
      let _ = fp"{args_fx_home()}/xfx-activity-error".write(failure.message)
      return Ok(())
    }
  }
  activity_child = spawned
  activity_pid = spawned.pid
  Ok(())
}

proc stop_activity() {
  if activity_pid > 0 {
    let _ = process.kill(activity_pid, "KILL")
    activity_pid = 0
  }
  activity_child = null
}

proc parent_of(pid: Int) -> Int {
  match process.capture(process.command_argv("ps", ["ps", "-o", "ppid=", "-p", f"{pid}"])) {
    Ok(ran) => (ran.stdout.utf8() ?? "").trim().parse_int() ?? 0
    Err(_) => 0
  }
}

proc detach(args: Args) -> Result[Int, Error] {
  let pidfile = fp"{args.home}/child"
  let _ = pidfile.remove()
  let script = "trap '' TERM; echo $$ > \"$1\"; while :; do sleep 1; done"
  held_child = spawn process.command_argv("sh", ["sh", "-c", script, "sh", pidfile.display()], stdin: p"/dev/null", stdout: p"/dev/null", stderr: p"/dev/null")?
  for _ in range(500) {
    let text = pidfile.read_text() ?? ""
    if text.trim() != "" { return Ok(text.trim().parse_int() ?? 0) }
    time.sleep(20ms)?
  }
  Err(failed("the detached child did not start"))
}

proc escape(args: Args) -> Result[Int, Error] {
  let pidfile = fp"{args.home}/child"
  let _ = pidfile.remove()
  let launcher = fp"{args.home}/orphan.sh"
  launcher.write("trap '' TERM\necho $$ > \"$1\"\nwhile :; do sleep 1; done\n", mode: 0o700)?
  let helper = spawn process.command_argv("sh", ["sh", "-c", "sh \"$0\" \"$1\" </dev/null >/dev/null 2>&1 &", launcher.display(), pidfile.display()],
                                          same_group: true, stdin: p"/dev/null", stdout: p"/dev/null", stderr: p"/dev/null")?
  let _ = process.wait_timeout([helper], 5s)?
  let self = process.current_pid()?
  for _ in range(500) {
    let text = pidfile.read_text() ?? ""
    if text.trim() != "" {
      let pid = text.trim().parse_int() ?? 0
      if pid > 0 and parent_of(pid) != self { return Ok(pid) }
    }
    time.sleep(20ms)?
  }
  Err(failed("the escaped child did not reparent"))
}

proc get_or_null(map: Map[Any], key: Str) -> Any {
  match map.get(key) {
    Ok(value) => value
    Err(_) => null
  }
}

proc as_object(value: Any) -> Map[Any] {
  match value.require(Map[Any]) {
    Ok(found) => found
    Err(_) => {
      let empty: Map[Any] = {}
      empty
    }
  }
}

proc text_of(value: Any) -> Str {
  if value is Str { return value.require(Str) ?? "" }
  ""
}

proc error_code_of(fields: Map[Any]) -> Str {
  let error_map = as_object(get_or_null(fields, "error"))
  let code = text_of(get_or_null(error_map, "code"))
  if code != "" { return code }
  let kind = text_of(get_or_null(error_map, "type"))
  if kind != "" { return kind }
  let top = text_of(get_or_null(fields, "code"))
  if top != "" { return top }
  let raw = get_or_null(fields, "error")
  if raw is Str { return raw.require(Str) ?? "" }
  ""
}

proc subscription_reply(args: Args, home: Str) -> Result[Answer, Error] {
  let settings = json.decode(fp"{home}/settings.json".read_text()?)?.require(Map[Any])?
  let provider = text_of(get_or_null(settings, "provider"))
  let providers = as_object(get_or_null(settings, "providers"))
  let connection = as_object(get_or_null(providers, provider))
  let base = text_of(get_or_null(connection, "base_url"))
  let protocol = text_of(get_or_null(connection, "protocol"))
  let auth = as_object(get_or_null(connection, "auth"))
  if provider != "subscription" or protocol != "openai-responses" or text_of(get_or_null(auth, "type")) != "broker" {
    return Err(failed("subscription profile contract mismatch"))
  }
  let key = env.get_or("XFX_BROKER_KEY", "") ?? ""
  if key == "" { return Err(failed("missing XFX_BROKER_KEY")) }
  let home_env = env.get_or("HOME", "") ?? ""
  if home_env != "" { let _ = fp"{home_env}/xfx-acp-saw-key".write(key + "\n", mode: 0o600) }
  let body = json.encode({model: args.model, input: [{role: "user", content: "say hello"}], store: false, stream: true,
                          reasoning: {effort: args.effort}})?
  let answer = net.request({method: "POST", url: f"{base}/responses",
                            headers: [{name: "Content-Type", value: "application/json"}, {name: "Authorization", value: f"Bearer {key}"}],
                            body: bytes.from_text(body), timeout: 10s, redirects: 0, max_body_bytes: 1048576})?
  let text_body = answer.body.utf8() ?? ""
  if answer.status != 200 {
    var code = ""
    match json.decode(text_body) {
      Ok(value) => { code = error_code_of(as_object(value)) }
      Err(_) => ()
    }
    let message = if code == "" { f"subscription route rejected ({answer.status})" } else { f"subscription route rejected ({answer.status}): {code}" }
    let _ = io.write_stderr(f"xfx acp: provider stop: {message}\n")
    return Ok(Answer(text: "", refusal: message, byte_len: text_body.byte_len()))
  }
  var text = ""
  var refusal = ""
  var completed = false
  for line in text_body.split("\n") {
    let trimmed = line.trim()
    if !trimmed.starts_with("data:") { continue }
    let payload = trimmed.byte_slice(5).trim()
    if payload == "" or payload == "[DONE]" { continue }
    let decoded = match json.decode(payload) {
      Ok(value) => value
      Err(_) => { continue }
    }
    let fields = as_object(decoded)
    let kind = text_of(get_or_null(fields, "type"))
    if kind == "response.output_text.delta" {
      text += text_of(get_or_null(fields, "delta"))
    } else if kind == "response.failed" or kind == "error" {
      let response_map = as_object(get_or_null(fields, "response"))
      var code = error_code_of(fields)
      if kind == "response.failed" { code = error_code_of(response_map) }
      if code == "" { code = "unknown" }
      refusal = f"provider response failed: {code}"
    } else if kind == "response.completed" {
      completed = true
    }
  }
  if refusal != "" {
    let _ = io.write_stderr(f"xfx acp: provider stop: {refusal}\n")
    return Ok(Answer(text: "", refusal:, byte_len: text_body.byte_len()))
  }
  if !completed or text == "" { return Err(failed("subscription broker returned no completed response")) }
  Ok(Answer(text:, refusal: "", byte_len: text_body.byte_len()))
}

proc direct_stop(code: Str) -> Answer {
  let message = f"provider response failed: {code}"
  let _ = io.write_stderr(f"xfx acp: provider stop: {message}\n")
  Answer(text: "", refusal: message, byte_len: 0)
}

proc direct_reply(args: Args, home: Str, settings: Map[Any], provider: Str) -> Result[Answer, Error] {
  let tag = if provider == "gateway" { "gateway" } else { "openrouter" }
  let expected_url = if provider == "gateway" { GATEWAY_URL } else { OPENROUTER_URL }
  let expected_protocol = if provider == "gateway" { "vercel-ai-gateway" } else { "openai-chat-completions" }
  if text_of(get_or_null(settings, "provider")) != provider or args.provider != provider { return Ok(direct_stop(f"{tag}_settings_invalid")) }
  let models = as_object(get_or_null(settings, "models"))
  if text_of(get_or_null(models, provider)) != CHECKPOINT or args.model != CHECKPOINT { return Ok(direct_stop(f"{tag}_settings_invalid")) }
  let effort = text_of(get_or_null(settings, "effort"))
  if effort != args.effort or effort not in ["low", "high", "max"] { return Ok(direct_stop(f"{tag}_settings_invalid")) }
  let providers = as_object(get_or_null(settings, "providers"))
  let connection = as_object(get_or_null(providers, provider))
  if text_of(get_or_null(connection, "protocol")) != expected_protocol or text_of(get_or_null(connection, "base_url")) != expected_url {
    return Ok(direct_stop(f"{tag}_settings_invalid"))
  }
  let auth = as_object(get_or_null(connection, "auth"))
  if text_of(get_or_null(auth, "type")) != "file" { return Ok(direct_stop(f"{tag}_settings_invalid")) }
  let key_path = text_of(get_or_null(auth, "path"))
  if !key_path.starts_with("/") or ".." in key_path.split("/") { return Ok(direct_stop(f"{tag}_key_invalid")) }
  let info = match fs.stat(fp"{key_path}", follow_symlinks: false) {
    Ok(found) => found
    Err(_) => { return Ok(direct_stop(f"{tag}_key_invalid")) }
  }
  if info.kind != "file" or info.mode.bit_and(0o777) != 0o600 or info.size <= 0 or info.size > 4096 {
    return Ok(direct_stop(f"{tag}_key_invalid"))
  }
  let key = (fp"{key_path}".read_text() ?? "").trim()
  if !KEY_TOKEN.matches(key) { return Ok(direct_stop(f"{tag}_key_invalid")) }
  let home_env = env.get_or("HOME", "") ?? ""
  if home_env == "" { return Ok(direct_stop(f"{tag}_upstream_invalid")) }
  let port = ((fp"{home_env}/xfx-upstream.port".read_text() ?? "").trim()).parse_int() ?? 0
  if port <= 0 { return Ok(direct_stop(f"{tag}_upstream_invalid")) }
  let body = json.encode({model: args.model, stream: true, stream_options: {include_usage: true}, messages: [{role: "user", content: "say hello"}]})?
  let answer = net.request({method: "POST", url: f"http://127.0.0.1:{port}/chat/completions",
                            headers: [{name: "Content-Type", value: "application/json"}, {name: "Authorization", value: f"Bearer {key}"}],
                            body: bytes.from_text(body), timeout: 10s, redirects: 0, max_body_bytes: 1048576})?
  if answer.status != 200 { return Ok(direct_stop(f"{tag}_http_{answer.status}")) }
  let text_body = answer.body.utf8() ?? ""
  if !("data: [DONE]" in text_body) { return Ok(direct_stop(f"{tag}_stream_invalid")) }
  Ok(Answer(text: "", refusal: "", byte_len: answer.body.len()))
}

proc provider_reply(args: Args, home: Str) -> Result[Answer, Error] {
  let settings = json.decode(fp"{home}/settings.json".read_text()?)?.require(Map[Any])?
  let provider = settings.get("provider")?.require(Str)?
  if provider == "subscription" { return subscription_reply(args, home) }
  if provider == "gateway" or provider == "openrouter" { return direct_reply(args, home, settings, provider) }
  let providers = settings.get("providers")?.require(Map[Any])?
  let connection = providers.get(provider)?.require(Map[Any])?
  let base = connection.get("base_url")?.require(Str)?
  var headers = [{name: "Content-Type", value: "application/json"}]
  if provider == "stencil" {
    let key = e"XFX_BROKER_KEY"?
    headers += [{name: "Authorization", value: f"Bearer {key}"}]
  }
  let answer = net.request({method: "POST", url: f"{base}/chat/completions", headers: headers,
                            body: bytes.from_text(json.encode({model: args.model, stream: true, stream_options: {include_usage: true}, messages: [{role: "user", content: "say hello"}]})?),
                            timeout: 10s, redirects: 0, max_body_bytes: 1048576})?
  if answer.status != 200 { return Err(failed(f"provider proxy answered {answer.status}")) }
  var kind = ""
  for header in answer.headers {
    if header.name.lower() == "content-type" { kind = header.value }
  }
  let body = answer.body as Str
  if !kind.starts_with("text/event-stream") or !("data: [DONE]" in body) { return Err(failed("provider proxy did not stream an event stream")) }
  Ok(Answer(text: "", refusal: "", byte_len: body.byte_len()))
}

proc reply(id_value: Any, result: Any) {
  send({jsonrpc: "2.0", id: id_value, result: result})
}

proc update(value: Map[Any]) {
  send({jsonrpc: "2.0", method: "session/update", params: {sessionId: SESSION_ID, update: value}})
}

proc load_commands(args: Args) -> Result[List[Str], Error] {
  let home_env = env.get_or("HOME", "") ?? ""
  let base = if home_env != "" { home_env } else { args.home }
  let location = fp"{base}/xfx-commands.json"
  let text = match location.read_text() {
    Ok(found) => found
    Err(_) => { return Ok([]) }
  }
  let decoded = match json.decode(text) {
    Ok(value) => value
    Err(_) => { return Ok([]) }
  }
  guard let items = decoded.require(List[Any]) else { return Ok([]) }
  var commands: List[Str] = []
  for item in items {
    let command = text_of(item)
    if command != "" { commands += [command] }
  }
  Ok(commands)
}

proc prompt_of(params: Map[Any]) -> Str {
  let raw = get_or_null(params, "prompt")
  if !(raw is List[Any]) { return "" }
  let blocks = raw.require(List[Any]) ?? []
  var texts: List[Str] = []
  for item in blocks {
    let block = as_object(item)
    if text_of(get_or_null(block, "type")) == "text" { texts += [text_of(get_or_null(block, "text"))] }
  }
  texts.join("\n")
}

proc record_prompt(args: Args, params: Map[Any]) {
  let location = fp"{args.home}/xfx-prompts"
  let existing = location.read_text() ?? ""
  let encoded = json.encode(prompt_of(params)) ?? "\"\""
  let _ = location.write(existing + encoded + "\n", mode: 0o600)
}

proc ask_permission(index: Int, command: Str) -> Result[Str, Error] {
  let id = f"perm-{index + 1}"
  let raw_input: Map[Any] = {action: "run", command: command}
  let tool_call: Map[Any] = {toolCallId: f"t{index}", name: "shell", kind: "execute", status: "pending", rawInput: raw_input}
  let options: List[Any] = [
    {optionId: "allow_once", name: "Allow once", kind: "allow_once"},
    {optionId: "reject_once", name: "Reject once", kind: "reject_once"},
  ]
  send({jsonrpc: "2.0", id: id, method: "session/request_permission", params: {sessionId: SESSION_ID, toolCall: tool_call, options: options}})
  Ok(id)
}

proc run_command(command: Str) -> Bool {
  let ran = match process.capture(process.command_argv("/bin/sh", ["/bin/sh", "-c", command], stdin: b"", timeout: 30s)) {
    Ok(found) => found
    Err(_) => { return false }
  }
  ran.status.ok
}

proc append_usage(args: Args) -> Result[Unit, Error] {
  let location = fp"{args.home}/sessions/v2/{SESSION_ID}/log.jsonl"
  let digest = "0000000000000000000000000000000000000000000000000000000000000000"
  let rows: List[Any] = [
    {request_id: "req-1", model: args.model, model_observed: args.model, effort: args.effort, effort_observed: args.effort, purpose: "primary", turn_id: 1,
     timestamp: 1798200000000, input_tokens: 6, prompt_tokens: 10, output_tokens: 3, reasoning_tokens: 0, cache_read_tokens: 4, cache_write_tokens: 0,
     cache_epoch: "e1-000000000000", prefix_hash: digest, status: "completed", unknown: []},
    {request_id: "req-2", model: args.model, model_observed: args.model, effort: args.effort, effort_observed: args.effort, purpose: "primary", turn_id: 1,
     timestamp: 1798200001000, input_tokens: 10, prompt_tokens: 20, output_tokens: 4, reasoning_tokens: 1, cache_read_tokens: 10, cache_write_tokens: 0,
     cache_epoch: "e1-000000000000", prefix_hash: digest, status: "completed", unknown: []},
  ]
  let row = json.encode({v: 1, seq: 2, ts: 1798200000000, kind: "turn_committed", turn: 1, messages: [], usage: rows})?
  location.write((location.read_text() ?? "") + row + "\n", mode: 0o600)?
  # An FX-style auxiliary model_call row; XFX never writes these, and the supervisor must not add it to the receipt usage.
  let extra = json.encode({v: 1, seq: 3, ts: 1798200001000, kind: "item", turn: 1, type: "model_call",
                           data: {purpose: "compaction", outcome: "completed", inputTokens: 999, outputTokens: 111, cacheReadTokens: 0, cacheWriteTokens: 0}})?
  location.write((location.read_text() ?? "") + extra + "\n", mode: 0o600)?
  Ok(())
}

proc effective_mode(args: Args) -> Str {
  let home_env = env.get_or("HOME", "") ?? ""
  if home_env != "" {
    let specific = (fp"{home_env}/mode-{args.provider}".read_text() ?? "").trim()
    if specific != "" { return specific }
  }
  args.mode
}

proc main_loop(args: Args) -> Result[Unit, Error] {
  let mode = effective_mode(args)
  var pending_prompt: Any = null
  var pending_permission = ""
  var permission_commands: List[Str] = []
  var permission_index = 0
  var permission_prompt: Any = null
  loop {
    let line = io.stdin_line()?
    if line == "" { break }
    let decoded = match json.decode(line) {
      Ok(value) => value
      Err(_) => { continue }
    }
    let message = match decoded.require(Map[Any]) {
      Ok(found) => found
      Err(_) => { continue }
    }
    let method = match message.get("method") {
      Ok(value) => if value is Str { value.require(Str) ?? "" } else { "" }
      Err(_) => ""
    }
    let id_value: Any = match message.get("id") {
      Ok(value) => value
      Err(_) => null
    }
    let params = match message.get("params") {
      Ok(value) => if value is Map[Any] { value.require(Map[Any]) ?? {} } else { {} }
      Err(_) => {}
    }
    if method == "" {
      if pending_permission != "" and text_of(id_value) == pending_permission {
        let response_result = as_object(get_or_null(message, "result"))
        let outcome = as_object(get_or_null(response_result, "outcome"))
        let kind = text_of(get_or_null(outcome, "outcome"))
        let option = text_of(get_or_null(outcome, "optionId"))
        let allowed = kind == "selected" and option == "allow_once"
        let cancelled = kind == "cancelled"
        let tool_id = f"t{permission_index}"
        update({sessionUpdate: "tool_call", toolCallId: tool_id, name: "shell", status: "pending"})
        var status = "failed"
        if allowed and permission_index < permission_commands.len() and run_command(permission_commands[permission_index]) {
          status = "completed"
        }
        update({sessionUpdate: "tool_call_update", toolCallId: tool_id, status: status})
        pending_permission = ""
        permission_index += 1
        if cancelled {
          let answered = permission_prompt
          permission_prompt = null
          pending_prompt = null
          reply(answered, {stopReason: "cancelled"})
        } else if permission_index < permission_commands.len() {
          pending_permission = ask_permission(permission_index, permission_commands[permission_index])?
        } else {
          let answered = permission_prompt
          permission_prompt = null
          pending_prompt = null
          update({sessionUpdate: "agent_message_chunk", content: {type: "text", text: "PROOF fixture\nACCEPTANCE: met"}})
          reply(answered, {stopReason: "end_turn", usage: {totalTokens: 2, inputTokens: 1, outputTokens: 1}})
        }
      }
      continue
    }
    if method == "initialize" {
      let agent_version = if mode == "wrong-agent" { "0.0.20" } else { "0.0.21" }
      reply(id_value, {protocolVersion: 1, agentCapabilities: {loadSession: true, sessionCapabilities: {resume: {}}},
                 agentInfo: {name: "xfx", version: agent_version}, authMethods: []})
      continue
    }
    if method == "session/new" or method == "session/resume" {
      let cwd = match params.get("cwd") {
        Ok(value) => if value is Str { value.require(Str) ?? "" } else { "" }
        Err(_) => ""
      }
      if mode == "session-error" {
        send({jsonrpc: "2.0", id: id_value, error: {code: -32602, message: "Session refused"}})
        continue
      }
      ensure_log(args.home, cwd)?
      var opened: Map[Any] = {configOptions: config_options(args)}
      if method == "session/new" { opened["sessionId"] = SESSION_ID }
      reply(id_value, opened)
      continue
    }
    if method == "session/prompt" {
      record_prompt(args, params)
      if mode == "crash" { exit 0 }
      if mode == "deadline" { pending_prompt = id_value; continue }
      if mode == "go-expired" {
        reply(id_value, {stopReason: "refusal", errorCode: "403 An active OpenCode Go subscription is required to use this model."})
        continue
      }
      if mode == "go-forbidden" {
        reply(id_value, {stopReason: "refusal", errorCode: "403 Forbidden"})
        continue
      }
      if mode == "quota" { append_model_call(args, "quota_exhausted")?; pending_prompt = id_value; continue }
      if mode == "rate-limit" {
        append_model_call(args, "rate_limited", seconds: 1482781)?
        time.sleep(2500ms)?
        update({sessionUpdate: "agent_message_chunk", content: {type: "text", text: "PROOF fixture\nACCEPTANCE: met"}})
        reply(id_value, {stopReason: "end_turn", usage: {totalTokens: 2, inputTokens: 1, outputTokens: 1}})
        continue
      }
      if mode == "gate" {
        let home_env = env.get_or("HOME", "") ?? ""
        # The test opens the gate only after it has seen the key.
        let key = env.get_or("XFX_BROKER_KEY", "") ?? ""
        if home_env != "" and key != "" { let _ = fp"{home_env}/xfx-acp-saw-key".write(key + "\n", mode: 0o600) }
        for _ in range(1500) {
          if home_env == "" or ((fp"{home_env}/xfx-release").exists() ?? false) { break }
          time.sleep(10ms)?
        }
      }
      let body = provider_reply(args, args.home)?
      if body.refusal != "" {
        reply(id_value, {stopReason: "refusal", errorCode: body.refusal})
        continue
      }
      if mode == "usage" { append_usage(args)? }
      if mode == "permissions" {
        permission_commands = load_commands(args)?
        permission_index = 0
        permission_prompt = id_value
        if permission_commands.len() > 0 {
          pending_prompt = id_value
          pending_permission = ask_permission(0, permission_commands[0])?
          continue
        }
      }
      if mode == "steer" {
        let counter = fp"{args.home}/xfx-turns"
        let count = (counter.read_text() ?? "0").trim().parse_int() ?? 0
        let _ = counter.write(f"{count + 1}\n", mode: 0o600)
        if count == 0 { hold_activity()?; pending_prompt = id_value; continue }
      }
      if mode == "hold" { pending_prompt = id_value; continue }
      if mode == "detached" { let _ = detach(args)? }
      if mode == "escaped" { let _ = escape(args)? }
      update({sessionUpdate: "tool_call", toolCallId: "t0", name: "read_file", status: "pending"})
      let final_text = if body.text != "" { body.text } else { "PROOF fixture\nACCEPTANCE: met" }
      update({sessionUpdate: "agent_message_chunk", content: {type: "text", text: final_text}})
      if args.log != "" {
        let _ = fp"{args.log}.fixture".write(f"ok {body.byte_len}\n")
      }
      let reply_usage: Any = if mode == "usage" { {totalTokens: 37, inputTokens: 30, outputTokens: 7} } else { {totalTokens: 2, inputTokens: 1, outputTokens: 1} }
      reply(id_value, {stopReason: "end_turn", usage: reply_usage})
      continue
    }
    if method == "session/cancel" {
      stop_activity()
      if pending_prompt != null {
        let target = pending_prompt
        pending_prompt = null
        pending_permission = ""
        permission_prompt = null
        reply(target, {stopReason: "cancelled"})
      }
      continue
    }
  }
  Ok(())
}

match parse_args(args) {
  Ok(parsed) => {
    match main_loop(parsed) {
      Ok(_) => ()
      Err(failure) => { eprint f"xfx-acp-fixture: {failure.message}"; exit 1 }
    }
  }
  Err(failure) => { eprint f"xfx-acp-fixture: {failure.message}"; exit 1 }
}
