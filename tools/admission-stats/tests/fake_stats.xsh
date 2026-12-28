##! A pretended Stats receiver on this machine, for dotfiles/agent-admit-stats-test.xsh and dotfiles/xfx-stats-test.xsh. Usage: fake_stats.xsh DIR
##!
##! It writes its port to DIR/port, the request line and headers as a line of DIR/wire, each body as a line of DIR/requests
##! and each stored event as a file in DIR/stored, and runs until it is killed. Wrong method, path, content type or
##! authorization answers 400, a body over 64 KiB or more than 128 events is refused; each line of DIR/plan spoils one
##! request: a number answers with that status, and `lose` stores the events but closes the connection without an answer; DIR/refuse answers DIR/code.

type Received = {eventId: Str}
type Sent = {events: List[Any]}
type Reply = {status: Int, body: Str}
type Incoming = {head: Str, body: Str}

proc optional(file: Path) -> Result[Str, Error] {
  if file.exists() { file.read_text() } else { Ok("") }
}

proc request_body(connection: TcpConnection) -> Result[Incoming, Error] {
  var got = b""
  while true {
    let parts = (got.utf8() ?? "").split("\r\n\r\n", maxsplit: 1)
    if parts.len() > 1 {
      let length = [line.split(":")[1].trim() as Int for line in parts[0].lines() if line.lower().starts_with("content-length:")][0]
      return Ok(Incoming(head: parts[0], body: parts[1])) when parts[1].byte_len() >= length
    }
    let piece = connection.recv(65536, timeout: 5s)?
    return Ok(Incoming(head: "", body: "")) when piece.is_empty()
    got = bytes.concat([got, piece])
  }
  Ok(Incoming(head: "", body: ""))
}

proc head_fields(head: Str) -> Map[Str] {
  var fields: Map[Str] = {}
  let lines = head.split("\r\n")
  if lines.is_empty() { return fields }
  let request = lines[0].split(" ")
  if request.len() >= 2 {
    fields["method"] = request[0]
    fields["target"] = request[1]
  }
  for line in lines[1..] {
    let pieces = line.split(":", maxsplit: 1)
    if pieces.len() == 2 {
      fields[pieces[0].trim().lower()] = pieces[1].trim()
    }
  }
  fields
}

pure problem(status: Int, code: Str) -> Reply {
  Reply(status:, body: "{\"error\":{\"code\":\"" + code + "\"}}")
}

proc store(dir: Path, body: Str) -> Result[Reply, Error] {
  let refused = optional(dir / "refuse")?
  return Ok(problem(400, (dir / "code").read_text()?)) when refused != "" and refused in body
  let sent = json.decode(body)?.require(Sent)?
  return Ok(problem(400, "too_many_events")) when sent.events.len() > 128
  var fresh: Map[Str] = {}
  var duplicate = 0
  for event in sent.events {
    let id = event.require(Received)?.eventId
    let text = json.encode(event)?
    let kept = optional(dir / "stored" / id)?
    return Ok(problem(409, "event_conflict")) when kept not in ["", text]
    if kept == "" { fresh[id] = text } else { duplicate += 1 }
  }
  for {key, value} in fresh { (dir / "stored" / key).write(value) }
  Ok(Reply(status: 200, body: json.encode({accepted: fresh.len(), duplicate: duplicate})?))
}

proc planned(dir: Path) -> Result[Str, Error] {
  let lines = optional(dir / "plan")?.lines()
  return Ok("") when lines.is_empty()
  (dir / "plan").write([f"{line}\n" for line in lines[1..]].join(""))
  Ok(lines[0])
}

proc serve(dir: Path, connection: TcpConnection) {
  let incoming = request_body(connection)?
  if incoming.body == "" { return }
  let fields = head_fields(incoming.head)
  let method = fields.get("method") ?? ""
  let target = fields.get("target") ?? ""
  let content_type = fields.get("content-type") ?? ""
  let authorization = fields.get("authorization") ?? ""
  (dir / "wire").write(optional(dir / "wire")? + f"{method} {target} content-type={content_type} authorization={authorization}\n")
  let body = incoming.body
  (dir / "requests").write(optional(dir / "requests")? + body + "\n")
  let plan = planned(dir)?
  var reply = problem(400, "invalid_wire")
  if method == "POST" and target.starts_with("/ingest/observe/v1/") and target.ends_with("/batches") and content_type == "application/json" and authorization.starts_with("Bearer ") {
    reply = if body.byte_len() > 65536 { problem(413, "too_large") } else if plan in ["", "lose"] { store(dir, body)? } else { problem(plan as Int, "planned") }
  }
  return when plan == "lose"
  connection.send(bytes.from_text(f"HTTP/1.1 {reply.status} Planned\r\nContent-Length: {reply.body.byte_len()}\r\nConnection: close\r\n\r\n{reply.body}"))
}

let dir = fp"{args[0]}"
(dir / "stored").mkdir()
let listener = net.listen("127.0.0.1", 0)?
(dir / "port").write_atomic(f"{listener.port}")
while true {
  let connection = listener.accept()?
  if let Err(failure) = serve(dir, connection) { eprint $failure.message }
  connection.close()
}
