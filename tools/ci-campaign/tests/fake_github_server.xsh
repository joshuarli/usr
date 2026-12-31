##! A pretended GitHub API on this machine, for fetch.xsh. Usage: fake_github_server.xsh DIR
##!
##! It writes its port to DIR/port, answers from DIR/routes, keeps each request's key and Authorization header as a line
##! of DIR/requests.log, and runs until it is killed. It holds one listening socket throughout, so a request that arrives
##! while another is served waits its turn instead of being refused.

type Request = {method: Str, target: Str, auth: Str, body: Str}
type Cursor = {after: Str?}
type GraphQl = {variables: Cursor}

proc read_request(connection: TcpConnection) -> Result[Request?, Error] {
  var got = b""
  while true {
    let head = net.parse_request_head(got)?
    if head != null {
      var auth = ""
      var length = 0
      for header in head.headers {
        let name = header.name.lower()
        if name == "authorization" { auth = header.value }
        if name == "content-length" { length = header.value as Int }
      }
      if got.len() >= head.consumed + length {
        return Ok(Request(method: head.method, target: head.target, auth:, body: got[head.consumed..] as Str))
      }
    }
    let piece = connection.recv(65536, timeout: 5s)?
    return Ok(null) when piece.is_empty()
    got = bytes.concat([got, piece])
  }
  Ok(null)
}

proc route_key(request: Request) -> Result[Str, Error] {
  var path = request.target.byte_slice(1, request.target.byte_len() - 1)
  # An enterprise host serves GraphQL at api/graphql, so api/v3/graphql stays unrouted.
  if path.starts_with("api/v3/") and path != "api/v3/graphql" { path = path.byte_slice(7, path.byte_len() - 7) }
  if path == "api/graphql" { path = "graphql" }
  var key = f"{request.method} {path}"
  if path == "graphql" {
    let after = json.decode(request.body)?.require(GraphQl)?.variables.after
    key += "#" + (after ?? "None")
  }
  Ok(key)
}

proc answer(dir: Path, connection: TcpConnection) {
  let request = read_request(connection)?
  return when request == null
  let key = route_key(request)?
  let log = dir / "requests.log"
  let earlier = if log.exists() { log.read_text()? } else { "" }
  log.write(f"{earlier}{key}\t{request.auth}\n")
  return when key == "POST interrupted"
  let name = regex.compile("[^A-Za-z0-9]")?.replace(key, with: "_")
  let route = dir / "routes"
  var status = "404"
  var headers = ""
  var body = bytes.from_text("{\"message\": \"Not Found\"}")
  if (route / f"{name}.status").exists() {
    status = (route / f"{name}.status").read_text()?
    headers = [f"{line}\r\n" for line in (route / f"{name}.headers").read_lines()?].join("")
    body = (route / f"{name}.body").read_bytes()?
  }
  let head = f"HTTP/1.1 {status} Fake\r\n{headers}Content-Type: application/json\r\nContent-Length: {body.len()}\r\nConnection: close\r\n\r\n"
  connection.send(bytes.concat([bytes.from_text(head), body]))
}

let dir = fp"{args[0]}"
let listener = net.listen("127.0.0.1", 0)?
(dir / "port").write_atomic(f"{listener.port}")
while true {
  let connection = listener.accept()?
  if let Err(failure) = answer(dir, connection) { eprint $failure.message }
  connection.close()
}
