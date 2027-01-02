##! A loopback GitHub GraphQL API for agent-run accept tests. Usage: fake_github_api.xsh DIR
##!
##! It writes its port to DIR/port and answers POST requests to /api/graphql from DIR/query.json or
##! DIR/mutation.json. The Nth request of a kind reads DIR/query-N.json or DIR/mutation-N.json first when
##! present. Each request appends one line to DIR/requests.log: method, target and the body on one line.

type Request = {method: Str, target: Str, body: Str}

proc enc(value: Any) -> Str {
  match json.encode(value) {
    Ok(text) => text
    Err(_) => ""
  }
}

proc read_request(connection: TcpConnection) -> Result[Request?, Error] {
  var data = b""
  loop {
    if let end = data.find(b"\r\n\r\n", 0) {
      let lines = data[..end].utf8()?.split("\r\n")
      let parts = lines[0].split(" ")
      var length = 0
      for line in lines {
        if line.lower().starts_with("content-length:") { length = line["content-length:".byte_len()..].trim().parse_int() ?? 0 }
      }
      let body = data[end + 4..]
      if body.len() >= length {
        return Ok(Request(method: parts[0], target: parts[1], body: body[..length].utf8()?))
      }
    }
    let piece = connection.recv(65536, timeout: 5s)?
    return Ok(null) when piece.is_empty()
    data = bytes.concat([data, piece])
  }
  Ok(null)
}

proc count_request(dir: Path, kind: Str) -> Result[Int, Error] {
  let file = dir / f"count-{kind}"
  let previous = if file.exists() { file.read_text()?.trim().parse_int() ?? 0 } else { 0 }
  let next = previous + 1
  file.write(f"{next}\n")?
  Ok(next)
}

proc reply_body(dir: Path, kind: Str, count: Int) -> Result[Str?, Error] {
  let numbered = dir / f"{kind}-{count}.json"
  let plain = dir / f"{kind}.json"
  if numbered.exists() { return Ok(numbered.read_text()?) }
  if plain.exists() { return Ok(plain.read_text()?) }
  Ok(null)
}

proc answer(dir: Path, connection: TcpConnection) -> Result[Unit, Error] {
  let request = read_request(connection)?
  guard let seen = request else { return Ok() }
  let log = dir / "requests.log"
  let earlier = if log.exists() { log.read_text()? } else { "" }
  log.write(f"{earlier}{seen.method} {seen.target} {seen.body.replace("\n", with: " ")}\n")?
  if seen.method != "POST" or seen.target != "/api/graphql" {
    let body = "{\"message\": \"Not Found\"}"
    let head = f"HTTP/1.1 404 Not Found\r\nContent-Type: application/json\r\nContent-Length: {body.byte_len()}\r\nConnection: close\r\n\r\n"
    connection.send(bytes.from_text(head + body), timeout: 5s)?
    return Ok()
  }
  let kind = if "enablePullRequestAutoMerge" in seen.body { "mutation" } else { "query" }
  let count = count_request(dir, kind)?
  var status = 200
  var body = ""
  if let found = reply_body(dir, kind, count)? {
    body = found
    let status_file = dir / f"{kind}-status"
    if status_file.exists() { status = status_file.read_text()?.trim().parse_int() ?? 200 }
  } else {
    status = 404
    body = enc({message: f"no {kind} fixture"}) + "\n"
  }
  let head = f"HTTP/1.1 {status} Fake\r\nContent-Type: application/json\r\nContent-Length: {body.byte_len()}\r\nConnection: close\r\n\r\n"
  connection.send(bytes.from_text(head + body), timeout: 5s)?
  Ok()
}

let dir = fp"{args[0]}"
let listener = net.listen("127.0.0.1", 0)?
(dir / "port").write_atomic(f"{listener.port}")
while true {
  let connection = listener.accept()?
  if let Err(failure) = answer(dir, connection) { eprint $failure.message }
  connection.close()
}
