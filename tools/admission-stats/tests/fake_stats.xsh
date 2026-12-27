##! A pretended Stats receiver on this machine, for dotfiles/agent-admit-stats-test.xsh. Usage: fake_stats.xsh DIR
##!
##! It writes its port to DIR/port, keeps each request's body as a line of DIR/requests and each event it stores as a file
##! in DIR/stored, and runs until it is killed. Each line of DIR/plan spoils one request: a number answers with that
##! status, and `lose` stores the events but closes the connection without an answer. A batch with an event that contains
##! the text in DIR/refuse is refused with the code in DIR/code.

type Received = {eventId: Str}
type Sent = {events: List[Any]}
type Reply = {status: Int, body: Str}

proc optional(file: Path) -> Result[Str, Error] {
  if file.exists() { file.read_text() } else { Ok("") }
}

proc request_body(connection: TcpConnection) -> Result[Str, Error] {
  var got = b""
  while true {
    let parts = (got.utf8() ?? "").split("\r\n\r\n", maxsplit: 1)
    if parts.len() > 1 {
      let length = [line.split(":")[1].trim() as Int for line in parts[0].lines() if line.lower().starts_with("content-length:")][0]
      return Ok(parts[1]) when parts[1].byte_len() >= length
    }
    let piece = connection.recv(65536, timeout: 5s)?
    return Ok("") when piece.is_empty()
    got = bytes.concat([got, piece])
  }
  Ok("")
}

pure problem(status: Int, code: Str) -> Reply {
  Reply(status:, body: "{\"error\":{\"code\":\"" + code + "\"}}")
}

proc store(dir: Path, body: Str) -> Result[Reply, Error] {
  let refused = optional(dir / "refuse")?
  return Ok(problem(400, (dir / "code").read_text()?)) when refused != "" and refused in body
  var fresh: Map[Str] = {}
  var duplicate = 0
  for event in json.decode(body)?.require(Sent)?.events {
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
  let body = request_body(connection)?
  return when body == ""
  (dir / "requests").write(optional(dir / "requests")? + body + "\n")
  let plan = planned(dir)?
  let reply = if plan in ["", "lose"] { store(dir, body)? } else { problem(plan as Int, "planned") }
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
