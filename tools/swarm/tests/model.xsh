##! Stands in for the API that Claude Code gets its model from: it asks for one tool call after another, then ends the turn.
##! Usage: model.xsh CALLS PORT_FILE REQUEST_LOG

type Call = {name: Str, input: Any}
type Turn = {model: Str, messages: List[Any]}
type Request = {path: Str, body: Bytes}
type Content = {content: List[Any]}
type Kind = {type: Str}

proc read_request(conn: TcpConnection) -> Result[Request?, Error] {
  var buffer = b""
  while true {
    let ends = regex.find_bytes("\\r\\n\\r\\n", buffer)?
    if !ends.is_empty() {
      let head = buffer[..ends[0].start].utf8()?
      var length = 0
      for line in head.split("\r\n") {
        let lower = line.lower()
        if lower.starts_with("content-length:") { length = lower["content-length:".count_chars()..].trim().parse_int()? }
      }
      var body = buffer[ends[0].start + 4..]
      while body.len() < length {
        let more = conn.recv(65536, timeout: 30s)?
        if more.is_empty() { return Ok(null) }
        body = bytes.concat([body, more])
      }
      return Ok(Request(path: head.split(" ")[1], body: body[..length]))
    }
    # A client may open a connection ahead of need and send nothing for as long as it lives.
    let more = conn.recv(65536)?
    if more.is_empty() { return Ok(null) }
    buffer = bytes.concat([buffer, more])
  }
  Ok(null)
}

pure results_in(message: Any) -> Int {
  match message.require(Content) {
    Ok(found) => found.content |> where { |part| (part.require(Kind) ?? Kind(type: "")).type == "tool_result" } |> count()
    Err(_) => 0
  }
}

proc events(turn: Turn, calls: List[Call]) -> Result[Str, Error] {
  let answered = turn.messages |> map { |message| results_in(message) } |> sum()
  let call: Call? = if answered < calls.len() { calls[answered] } else { null }
  var block: Any = {type: "text", text: ""}
  var delta: Any = {type: "text_delta", text: "made every call"}
  var reason = "end_turn"
  if let asked = call {
    block = {type: "tool_use", id: f"toolu_{answered}", name: asked.name, input: {}}
    delta = {type: "input_json_delta", partial_json: json.encode(asked.input)?}
    reason = "tool_use"
  }
  let sent: List[Any] = [
    {type: "message_start", message: {id: f"msg_{answered}", type: "message", role: "assistant", model: turn.model, content: [], stop_reason: null, stop_sequence: null, usage: {input_tokens: 1, output_tokens: 1}}},
    {type: "content_block_start", index: 0, content_block: block},
    {type: "content_block_delta", index: 0, delta: delta},
    {type: "content_block_stop", index: 0},
    {type: "message_delta", delta: {stop_reason: reason, stop_sequence: null}, usage: {output_tokens: 1}},
    {type: "message_stop"},
  ]
  var text = ""
  for event in sent { text += f"event: {event.require(Kind)?.type}\ndata: {json.encode(event)?}\n\n" }
  Ok(text)
}

proc record(log: Int, body: Bytes) -> Result[Unit, Error] {
  var rest = bytes.concat([body, b"\n"])
  while !rest.is_empty() {
    let written = unix.write_fd(log, rest)?
    rest = rest[written..]
  }
  Ok()
}

proc answer(conn: TcpConnection, calls: List[Call], log: Int) -> Result[Unit, Error] {
  if let request = read_request(conn)? {
    record(log, request.body)?
    if !request.path.starts_with("/v1/messages") or "count_tokens" in request.path {
      conn.send(b"HTTP/1.1 404 Not Found\r\ncontent-type: application/json\r\ncontent-length: 2\r\nconnection: close\r\n\r\n{}", timeout: 10s)?
      return Ok()
    }
    let body = bytes.from_text(events(json.decode(request.body.utf8()?)?.require(Turn)?, calls)?)
    conn.send(bytes.from_text(f"HTTP/1.1 200 OK\r\ncontent-type: text/event-stream\r\ncontent-length: {body.len()}\r\nconnection: close\r\n\r\n"), timeout: 10s)?
    conn.send(body, timeout: 30s)?
  }
  Ok()
}

proc serve(listener: TcpListener, calls: List[Call], log: Int) -> Result[Int, Error] {
  while true {
    let conn = listener.accept()?
    if let Err(failure) = answer(conn, calls, log) { eprint f"model: {failure.message}" }
    let _ = conn.close()
  }
  Ok(0)
}

let calls = json.read(Path(args[0]))?.require(List[Call])?
Path(args[2]).write("")?
let log = unix.open_fd(Path(args[2]), write: true, flags: ["append"])?
let listener = net.listen("127.0.0.1", 0)?
Path(args[1]).write_atomic(f"{listener.port}")?
let _ = range(16) |> par-map(jobs: 16) { |_| serve(listener, calls, log)? }
