##! Scripted `xfx acp` fixture for the bridge tests: speaks the ACP stdio methods the supervisor uses and calls the loopback provider proxy like the pinned XFX worker.
##!
##! Usage: xfx-acp-fixture.xsh MODE FX_HOME -- acp --provider P --model M --effort E [--log-file L]

const SESSION_ID = "0123456789abcdef0123456789abcdef"

type Args = {mode: Str, home: Str, provider: Str, model: Str, effort: Str, log: Str}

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
  [{id: "provider", currentValue: args.provider}, {id: "model", currentValue: args.model}, {id: "effort", currentValue: args.effort},
   {id: "mode", currentValue: "ask"}]
}

proc provider_reply(args: Args, home: Str) -> Result[Str, Error] {
  let settings = json.decode(fp"{home}/settings.json".read_text()?)?.require(Map[Any])?
  let provider = settings.get("provider")?.require(Str)?
  let providers = settings.get("providers")?.require(Map[Any])?
  let connection = providers.get(provider)?.require(Map[Any])?
  let base = connection.get("base_url")?.require(Str)?
  let answer = net.request({method: "POST", url: f"{base}/chat/completions", headers: [{name: "Content-Type", value: "application/json"}],
                            body: bytes.from_text(json.encode({model: args.model, stream: true, stream_options: {include_usage: true}, messages: [{role: "user", content: "say hello"}]})?),
                            timeout: 10s, redirects: 0, max_body_bytes: 1048576})?
  if answer.status != 200 { return Err(failed(f"provider proxy answered {answer.status}")) }
  var kind = ""
  for header in answer.headers {
    if header.name.lower() == "content-type" { kind = header.value }
  }
  let body = answer.body as Str
  if !kind.starts_with("text/event-stream") or !("data: [DONE]" in body) { return Err(failed("provider proxy did not stream an event stream")) }
  Ok(body)
}

proc reply(id_value: Any, result: Any) {
  send({jsonrpc: "2.0", id: id_value, result: result})
}

proc main_loop(args: Args) -> Result[Unit, Error] {
  var pending_prompt: Any = null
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
    if method == "initialize" {
      reply(id_value, {protocolVersion: 1, agentCapabilities: {loadSession: true, sessionCapabilities: {resume: {}}},
                 agentInfo: {name: "xfx", version: "0.0.21"}, authMethods: []})
      continue
    }
    if method == "session/new" or method == "session/resume" {
      let cwd = match params.get("cwd") {
        Ok(value) => if value is Str { value.require(Str) ?? "" } else { "" }
        Err(_) => ""
      }
      if args.mode == "session-error" {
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
      if args.mode == "crash" { exit 0 }
      let body = provider_reply(args, args.home)?
      if args.mode == "hold" { pending_prompt = id_value; continue }
      send({jsonrpc: "2.0", method: "session/update", params: {sessionId: SESSION_ID, update: {sessionUpdate: "agent_message_chunk",
                                                                                           content: {type: "text", text: "PROOF fixture\nACCEPTANCE: met"}}}})
      send({jsonrpc: "2.0", method: "session/update", params: {sessionId: SESSION_ID, update: {sessionUpdate: "tool_call", toolCallId: "t0", name: "read_file", status: "pending"}}})
      if args.log != "" {
        let _ = fp"{args.log}.fixture".write(f"ok {body.byte_len()}\n")
      }
      reply(id_value, {stopReason: "end_turn", usage: {totalTokens: 2, inputTokens: 1, outputTokens: 1}})
      continue
    }
    if method == "session/cancel" {
      if pending_prompt != null {
        reply(pending_prompt, {stopReason: "cancelled"})
        pending_prompt = null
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
