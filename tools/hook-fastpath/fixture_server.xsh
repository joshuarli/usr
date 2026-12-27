error FixtureError = Failed(message: Str)

type HttpMessage = {method: Str, path: Str, raw: Bytes, body: Bytes}
type SseEvent = {name: Str, data: Any}

proc fail(message: Str) -> Error {
  FixtureError.Failed(message)
}

proc find_split(buffer: Bytes) -> Result[Int?, Error] {
  let hits = regex.find_bytes("\\r\\n\\r\\n", buffer)?
  if hits.is_empty() {
    Ok(null)
  } else {
    Ok(hits[0].start)
  }
}

proc content_length(head: Str) -> Int? {
  for line in head.split("\r\n") {
    let lower = line.lower()
    if lower.starts_with("content-length:") {
      let value = lower["content-length:".count_chars()..].trim()
      match value.parse_int() {
        Ok(number) => { return number }
        Err(_) => { return null }
      }
    }
  }
  null
}

proc read_http(conn: TcpConnection, is_request: Bool) -> Result[HttpMessage, Error] {
  var buffer = b""
  var split: Int? = null
  while split == null {
    let chunk = match conn.recv(65536, timeout: 10s) {
      Ok(data) => data
      Err(error) => { return Err(fail(error.message)) }
    }
    if chunk.is_empty() {
      return Err(fail("peer closed"))
    }
    buffer = bytes.concat([buffer, chunk])
    split = find_split(buffer)?
  }
  let at = split ?? 0
  let head_bytes = buffer[..at]
  let head = match head_bytes.utf8() {
    Ok(text) => text
    Err(_) => { return Err(fail("invalid headers")) }
  }
  let lines = head.split("\r\n")
  var method = ""
  var path = ""
  if is_request and lines.len() > 0 {
    let first = lines[0].split(" ")
    method = first[0]
    if first.len() > 1 {
      path = first[1]
    }
  }
  var body = buffer[at + 4..]
  let length = content_length(head)
  if length != null {
    let want = length ?? 0
    while body.len() < want {
      let chunk = match conn.recv(65536, timeout: 30s) {
        Ok(data) => data
        Err(error) => { return Err(fail(error.message)) }
      }
      if chunk.is_empty() {
        return Err(fail("peer closed in body"))
      }
      body = bytes.concat([body, chunk])
    }
    if body.len() > want {
      body = body[..want]
    }
  } else if !is_request {
    while true {
      match conn.recv(65536, timeout: 2s) {
        Ok(chunk) => {
          if chunk.is_empty() {
            break
          }
          body = bytes.concat([body, chunk])
        }
        Err(_) => { break }
      }
    }
  } else {
    body = b""
  }
  let header = buffer[..at + 4]
  let raw = bytes.concat([header, body])
  Ok(HttpMessage(method: method, path: path, raw: raw, body: body))
}

proc respond(conn: TcpConnection, status: Int, reason: Str, content_type: Str, body: Bytes) -> Result[Unit, Error] {
  var head = f"HTTP/1.1 {status} {reason}\r\n"
  if content_type != "" {
    head = head + f"Content-Type: {content_type}\r\n"
  }
  head = head + f"Content-Length: {body.len()}\r\nConnection: close\r\n\r\n"
  conn.send(bytes.from_text(head), timeout: 10s)?
  if body.len() > 0 {
    conn.send(body, timeout: 30s)?
  }
  Ok()
}

proc respond_not_found(conn: TcpConnection) -> Result[Unit, Error] {
  conn.send(bytes.from_text("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"), timeout: 10s)?
  Ok()
}

proc append_request(path: Path, body: Any) -> Result[Unit, Error] {
  let existing = match path.read_text() {
    Ok(text) => text
    Err(_) => ""
  }
  let line = json.encode(body)?
  path.write(existing + line + "\n")?
  Ok()
}

proc body_map(raw: Bytes) -> Result[Map[Any], Error] {
  if raw.len() == 0 {
    return Ok({})
  }
  let text = match raw.utf8() {
    Ok(value) => value
    Err(_) => { return Err(fail("invalid json bytes")) }
  }
  let decoded = match json.decode(text) {
    Ok(value) => value
    Err(_) => { return Err(fail("invalid json")) }
  }
  match decoded.require(Map[Any]) {
    Ok(value) => Ok(value)
    Err(_) => Err(fail("expected object"))
  }
}

proc get_any(table: Map[Any], key: Str) -> Any {
  match table.get(key) {
    Ok(value) => value
    Err(_) => null
  }
}

proc count_assistant(body: Map[Any]) -> Int {
  let raw = get_any(body, "messages")
  match raw.require(List[Any]) {
    Ok(items) => {
      var turns = 0
      for item in items {
        match item.require(Map[Any]) {
          Ok(entry) => {
            let kind = get_any(entry, "role")
            if kind is Str {
              let role = kind.require(Str) ?? ""
              if role == "assistant" {
                turns += 1
              }
            }
          }
          Err(_) => {}
        }
      }
      turns
    }
    Err(_) => 0
  }
}

proc count_codex_calls(body: Map[Any]) -> Int {
  let raw = get_any(body, "input")
  match raw.require(List[Any]) {
    Ok(items) => {
      var calls = 0
      for item in items {
        match item.require(Map[Any]) {
          Ok(entry) => {
            let kind = get_any(entry, "type")
            if kind is Str {
              let text = kind.require(Str) ?? ""
              if text == "function_call_output" or text == "custom_tool_call_output" {
                calls += 1
              }
            }
          }
          Err(_) => {}
        }
      }
      calls
    }
    Err(_) => 0
  }
}

proc send_late_mail(env_path: Path, session: Str, mail_path: Str) -> Unit {
  let raw = match env_path.read_text() {
    Ok(text) => text
    Err(_) => { return }
  }
  let decoded = match json.decode(raw) {
    Ok(value) => value
    Err(_) => { return }
  }
  let table = match decoded.require(Map[Any]) {
    Ok(value) => value
    Err(_) => { return }
  }
  var env_bytes: Map[Bytes] = {}
  for key in table.keys() {
    let value = match table[key].require(Str) {
      Ok(text) => text
      Err(_) => ""
    }
    env_bytes = env_bytes.set(key, bytes.from_text(value))
  }
  env_bytes = env_bytes.set("AGENT_MAIL_SESSION", bytes.from_text("sender"))
  let argv = [mail_path, "send", f"fixture/{session}", "late harness mail", "--json"]
  let cmd = process.command_argv(mail_path, argv, env: env_bytes, env_clear: true, stdin: p"/dev/null", stdout: p"/dev/null", stderr: p"/dev/null", timeout: 30s)
  let _ = process.run(cmd)
}

proc sse(events: List[SseEvent]) -> Result[Bytes, Error] {
  var text = ""
  for event in events {
    let payload = json.encode(event.data)?
    text = text + f"event: {event.name}\ndata: {payload}\n\n"
  }
  Ok(bytes.from_text(text))
}

proc messages_handler(conn: TcpConnection, body: Map[Any], requests_path: Path, target: Str, env_path: Path, session: Str, mail_path: Str, count: Int) -> Result[Unit, Error] {
  append_request(requests_path, body)?
  if count == 1 {
    send_late_mail(env_path, session, mail_path)
  }
  let turns = count_assistant(body)
  var blocks: List[Any] = []
  var stop = "end_turn"
  if turns == 0 {
    blocks = blocks.push({type: "tool_use", id: "toolu_bash", name: "Bash", input: {command: "printf journey", description: "print"}})
    stop = "tool_use"
  } else if turns == 1 {
    blocks = blocks.push({type: "tool_use", id: "toolu_write", name: "Write", input: {file_path: target, content: "x = 1\n"}})
    stop = "tool_use"
  } else {
    blocks = blocks.push({type: "text", text: "done"})
  }
  let model_value = get_any(body, "model")
  let message: Map[Any] = {id: f"msg_{count}", type: "message", role: "assistant", model: model_value, content: [], stop_reason: null, stop_sequence: null, usage: {input_tokens: 10, output_tokens: 1}}
  let streaming = match get_any(body, "stream").require(Bool) {
    Ok(value) => value
    Err(_) => false
  }
  if !streaming {
    let response = message.set("content", blocks).set("stop_reason", stop)
    let data = bytes.from_text(json.encode(response)?)
    respond(conn, 200, "OK", "application/json", data)?
    return Ok()
  }
  var events: List[SseEvent] = []
  events = events.push({name: "message_start", data: {type: "message_start", message: message}})
  var index = 0
  for block_any in blocks {
    let block = block_any.require(Map[Any])?
    let kind = get_any(block, "type").require(Str) ?? ""
    if kind == "text" {
      let text_value = get_any(block, "text").require(Str) ?? ""
      events = events.push({name: "content_block_start", data: {type: "content_block_start", index: index, content_block: {type: "text", text: ""}}})
      events = events.push({name: "content_block_delta", data: {type: "content_block_delta", index: index, delta: {type: "text_delta", text: text_value}}})
    } else {
      let start_block = block.set("input", {})
      events = events.push({name: "content_block_start", data: {type: "content_block_start", index: index, content_block: start_block}})
      let input_text = json.encode(get_any(block, "input"))?
      events = events.push({name: "content_block_delta", data: {type: "content_block_delta", index: index, delta: {type: "input_json_delta", partial_json: input_text}}})
    }
    events = events.push({name: "content_block_stop", data: {type: "content_block_stop", index: index}})
    index += 1
  }
  events = events.push({name: "message_delta", data: {type: "message_delta", delta: {stop_reason: stop, stop_sequence: null}, usage: {output_tokens: 5}}})
  events = events.push({name: "message_stop", data: {type: "message_stop"}})
  let data = sse(events)?
  respond(conn, 200, "OK", "text/event-stream", data)?
  Ok()
}

proc responses_handler(conn: TcpConnection, body: Map[Any], requests_path: Path, count: Int) -> Result[Unit, Error] {
  append_request(requests_path, body)?
  let calls = count_codex_calls(body)
  var item: Map[Any] = {}
  if calls == 0 {
    let args = json.encode({cmd: "printf journey"})?
    item = {type: "function_call", id: "fc_1", call_id: "call_1", name: "exec_command", arguments: args}
  } else if calls == 1 {
    item = {type: "custom_tool_call", id: "ctc_2", call_id: "call_2", name: "apply_patch", input: "*** Begin Patch\n*** Add File: journey.py\n+x = 1\n*** End Patch\n"}
  } else {
    item = {type: "message", id: "msg_3", role: "assistant", content: [{type: "output_text", text: "done", annotations: []}]}
  }
  let identity = f"resp_{count}"
  let usage: Map[Any] = {input_tokens: 10, input_tokens_details: {cached_tokens: 0}, output_tokens: 5, output_tokens_details: {reasoning_tokens: 0}, total_tokens: 15}
  var events: List[SseEvent] = []
  events = events.push({name: "response.created", data: {type: "response.created", response: {id: identity}}})
  events = events.push({name: "response.output_item.done", data: {type: "response.output_item.done", output_index: 0, item: item}})
  events = events.push({name: "response.completed", data: {type: "response.completed", response: {id: identity, usage: usage}}})
  let data = sse(events)?
  respond(conn, 200, "OK", "text/event-stream", data)?
  Ok()
}

proc handle_proxy(conn: TcpConnection, upstream_port: Int, step: Str) -> Result[Unit, Error] {
  let request = read_http(conn, true)?
  if step == "close" {
    return Ok()
  }
  if step == "503" {
    let busy = b"{\"error\": \"store is changing; retry the read\"}"
    respond(conn, 503, "Service Unavailable", "application/json", busy)?
    return Ok()
  }
  with upstream = net.connect("127.0.0.1", upstream_port, timeout: 5s)? {
    upstream.send(request.raw, timeout: 30s)?
    let response = read_http(upstream, false)?
    conn.send(response.raw, timeout: 30s)?
  }
  Ok()
}

proc arg_at(index: Int, fallback: Str) -> Str {
  match args.get(index) {
    Ok(value) => value
    Err(_) => fallback
  }
}

proc serve_proxy() -> Result[Unit, Error] {
  let upstream = arg_at(1, "0").parse_int()?
  let port_file = Path(arg_at(2, ""))
  let count_file = Path(arg_at(3, ""))
  var script: List[Str] = []
  for index in range(4, args.len()) {
    script = script.push(arg_at(index, ""))
  }
  let listener = net.listen("127.0.0.1", 0)?
  port_file.write_atomic(f"{listener.port}\n")?
  var connections = 0
  var script_index = 0
  while true {
    let conn = listener.accept()?
    connections += 1
    count_file.write(f"{connections}\n")?
    var step = "relay"
    if script_index < script.len() {
      step = script[script_index]
      script_index += 1
    }
    match handle_proxy(conn, upstream, step) {
      Ok(_) => {}
      Err(_) => {}
    }
    let _ = conn.close()
  }
  Ok()
}

proc serve_http(mode: Str) -> Result[Unit, Error] {
  let port_file = Path(arg_at(1, ""))
  let requests_path = Path(arg_at(2, ""))
  let target = arg_at(3, "")
  let env_path = Path(arg_at(4, ""))
  let session = arg_at(5, "")
  let mail_path = arg_at(6, "")
  let listener = net.listen("127.0.0.1", 0)?
  port_file.write_atomic(f"{listener.port}\n")?
  var count = 0
  while true {
    let conn = listener.accept()?
    match read_http(conn, true) {
      Ok(request) => {
        if request.method == "GET" {
          let _ = respond_not_found(conn)
          let _ = conn.close()
          continue
        }
        if mode == "messages" and (!request.path.starts_with("/v1/messages") or "count_tokens" in request.path) {
          let _ = respond(conn, 200, "OK", "application/json", bytes.from_text("{\"input_tokens\": 10}"))
          let _ = conn.close()
          continue
        }
        if mode == "responses" and !request.path.ends_with("/responses") {
          let _ = respond_not_found(conn)
          let _ = conn.close()
          continue
        }
        count += 1
        match body_map(request.body) {
          Ok(body) => {
            let result = if mode == "messages" {
              messages_handler(conn, body, requests_path, target, env_path, session, mail_path, count)
            } else {
              responses_handler(conn, body, requests_path, count)
            }
            let _ = result
          }
          Err(_) => {
            let _ = respond(conn, 400, "Bad Request", "application/json", bytes.from_text("{\"error\": \"invalid request\"}"))
          }
        }
        let _ = conn.close()
      }
      Err(_) => {
        let _ = conn.close()
      }
    }
  }
  Ok()
}

proc serve() -> Result[Unit, Error] {
  let mode = arg_at(0, "")
  if mode == "proxy" {
    serve_proxy()
  } else if mode == "messages" or mode == "responses" {
    serve_http(mode)
  } else {
    Err(fail("unknown fixture server mode: " + mode))
  }
}

match serve() {
  Ok(_) => {}
  Err(error) => {
    eprint f"fixture-server: {error.message}"
    exit 1
  }
}
