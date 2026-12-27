##! Trusted-side loopback provider proxy for the XFX OpenCode Go connection: holds the upstream token, forwards streaming chat completions to one fixed upstream URL and model, and never exposes the token to the worker.

use process_table

const MAX_REQUEST = 4194304
const MAX_ERROR = 65536
const HEAD_TIMEOUT = 30s
const HEADERS_TIMEOUT = 120s
const BODY_IDLE = 600s
const HEAD_IDLE = 600s
const TARGET = "/v1/chat/completions"

type Header = {name: Str, value: Str}
type Request = {method: Str, target: Str, body: Bytes}
type Head = {consumed: Int, headers: List[Header], method: Str, target: Str, version: Str}
type Grant = {token: Str, headers: List[Header]}

proc fail(message: Str) -> Error {
  NetError.Other(message, status: null)
}

proc option(name: Str) -> Result[Str, Error] {
  var index = 0
  while index + 1 < args.len() {
    if args[index] == name { return Ok(args[index + 1]) }
    index += 1
  }
  Err(fail(f"missing {name}"))
}

proc content_length(lines: List[Str]) -> Int? {
  for line in lines {
    if line.lower().starts_with("content-length:") {
      let value = line.lower()["content-length:".count_chars()..].trim()
      match value.parse_int() {
        Ok(number) => { return number }
        Err(_) => { return null }
      }
    }
  }
  null
}

proc header_value(headers: List[Header], wanted: Str) -> Str {
  for header in headers {
    if header.name.lower() == wanted { return header.value }
  }
  ""
}

proc media_type(value: Str) -> Str {
  value.split(";")[0].trim().lower()
}

proc answer(conn: TcpConnection, status: Int, reason: Str, content_type: Str, body: Bytes) {
  let head = f"HTTP/1.1 {status} {reason}\r\nContent-Type: {content_type}\r\nContent-Length: {body.len()}\r\nConnection: close\r\n\r\n"
  let _ = conn.send(bytes.from_text(head))
  let _ = conn.send(body)
  let _ = conn.close()
}

proc refuse(conn: TcpConnection, status: Int, reason: Str, detail: Str) {
  answer(conn, status, reason, "text/plain", bytes.from_text(detail + "\n"))
}

proc read_request(conn: TcpConnection) -> Result[Request, Error] {
  var raw = b""
  var head: Head? = null
  while head == null {
    let part = conn.recv(8192, timeout: HEAD_TIMEOUT)?
    if part.is_empty() { return Err(fail("peer closed before the request head")) }
    raw = bytes.concat([raw, part])
    if raw.len() > MAX_REQUEST { return Err(fail("request head too large")) }
    let parsed: Head? = net.parse_request_head(raw)?
    if parsed != null { head = parsed }
  }
  guard let request_head = head else { return Err(fail("missing request head")) }
  let head_bytes = request_head.consumed
  let lines: List[Str] = []
  let sizes = [header.value.parse_int() ?? -1 for header in request_head.headers if header.name.lower() == "content-length"]
  let want = if sizes.len() == 1 { sizes[0] } else { 0 }
  if sizes.len() > 1 or want < 0 or want > MAX_REQUEST { return Err(fail("invalid Content-Length")) }
  var body = raw[head_bytes..]
  while body.len() < want {
    let part = conn.recv(8192, timeout: HEAD_TIMEOUT)?
    if part.is_empty() { return Err(fail("peer closed before the request body")) }
    body = bytes.concat([body, part])
    if body.len() > MAX_REQUEST { return Err(fail("request body too large")) }
  }
  Ok({method: request_head.method, target: request_head.target, body: body.slice(0, want)})
}

proc handle(conn: TcpConnection, upstream: Str, model: Str, token: Str, headers: List[Header]) -> Result[Unit, Error] {
  let request = match read_request(conn) {
    Ok(found) => found
    Err(failure) => {
      refuse(conn, 400, "Bad Request", "malformed request: " + failure.message)
      return Ok(())
    }
  }
  if request.method != "POST" or request.target != TARGET {
    refuse(conn, 404, "Not Found", "only POST /v1/chat/completions is served")
    return Ok(())
  }
  let decoded = match json.decode(request.body as Str) {
    Ok(value) => value
    Err(_) => {
      refuse(conn, 400, "Bad Request", "invalid JSON request")
      return Ok(())
    }
  }
  let fields = match decoded.require(Map[Any]) {
    Ok(found) => found
    Err(_) => {
      refuse(conn, 400, "Bad Request", "request is not an object")
      return Ok(())
    }
  }
  let streaming = fields.get("stream") ?? false
  let requested = fields.get("model") ?? ""
  if streaming != true or requested != model {
    refuse(conn, 400, "Bad Request", "only a streaming request for the configured model is served")
    return Ok(())
  }
  var forwarded = headers
  forwarded += [Header(name: "Content-Type", value: "application/json"), Header(name: "Authorization", value: f"Bearer {token}")]
  let response = match net.open({
    method: "POST", url: upstream, body: request.body, headers: forwarded,
    redirects: 0, redirect_limit: "return", headers_timeout: HEADERS_TIMEOUT, body_idle_timeout: BODY_IDLE,
  }) {
    Ok(found) => found
    Err(failure) => {
      refuse(conn, 502, "Bad Gateway", "provider request failed: " + failure.message)
      return Ok(())
    }
  }
  defer { let _ = response.close() }
  if response.status != 200 {
    var body = b""
    var reading = true
    while reading {
      match response.read(max_bytes: 8192, timeout: HEAD_IDLE) {
        Ok(chunk) => {
          if chunk == null { reading = false } else {
            let part = chunk ?? b""
            if body.len() + part.len() > MAX_ERROR { reading = false } else { body = bytes.concat([body, part]) }
          }
        }
        Err(_) => { reading = false }
      }
    }
    let kind = header_value(response.headers, "content-type")
    answer(conn, response.status, response.reason, if kind == "" { "text/plain" } else { kind }, body)
    return Ok(())
  }
  let kind = media_type(header_value(response.headers, "content-type"))
  if kind != "text/event-stream" {
    refuse(conn, 502, "Bad Gateway", "provider response is not an event stream")
    return Ok(())
  }
  let response_head = "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nCache-Control: no-cache\r\nConnection: close\r\n\r\n"
  match conn.send(bytes.from_text(response_head)) {
    Ok(_) => ()
    Err(_) => { let _ = conn.close(); return Ok(()) }
  }
  loop {
    match response.read(max_bytes: 65536, timeout: HEAD_IDLE) {
      Ok(chunk) => {
        if chunk == null { break }
        let part = chunk ?? b""
        match conn.send(part) {
          Ok(_) => ()
          Err(_) => { break }
        }
      }
      Err(_) => { break }
    }
  }
  let _ = conn.close()
  Ok(())
}

proc authorization(words: List[Str]) -> Result[Grant, Error] {
  let ran = process.capture(process.command_argv(words[0], words, stdin: b"", timeout: 15s))?
  if !ran.status.ok { fail "provider authorization command failed" }
  let decoded = json.decode(ran.stdout.utf8() ?? "")?.require(Map[Any])?
  var token = ""
  let raw_token = decoded.get("token") ?? null
  if raw_token is Str { token = raw_token.require(Str) ?? "" }
  if token == "" { fail "provider authorization returned no token" }
  var headers: List[Header] = []
  let raw_headers = decoded.get("headers") ?? null
  if raw_headers is Map[Any] {
    let fields = raw_headers.require(Map[Any]) ?? {}
    for {key: name, value} in fields {
      if value is Str and name != "" { headers += [Header(name: name, value: value.require(Str) ?? "")] }
    }
  }
  Ok({token: token, headers: headers})
}

proc main() -> Result[Unit, Error] {
  let port_file = option("--port-file")?
  let upstream = option("--upstream")?
  let model = option("--model")?
  let auth_file = option("--auth-file")?
  let parent_file = option("--parent-file")?
  let words = (json.decode(fp"{auth_file}".read_text()?)?).require(List[Str])?
  if words.is_empty() { fail "empty authorization command" }
  let grant = authorization(words)?
  let listener = net.listen("127.0.0.1", 0)?
  let temporary = fp"{port_file}.tmp"
  temporary.write(f"{listener.port}\n", mode: 0o600)?
  temporary.rename(to: fp"{port_file}", overwrite: true)?
  let started_ns = time.monotonic()?
  var ready = true
  while ready {
    let parent_text = (fp"{parent_file}".read_text() ?? "").trim()
    if parent_text != "" {
      let parent = parent_text.parse_int() ?? 0
      if parent <= 0 or !process_table.exists(parent) { break }
    } else if time.monotonic()? - started_ns > 20000000000 {
      break
    }
    let accepted = listener.accept(timeout: 1s)
    match accepted {
      Ok(conn) => {
        match handle(conn, upstream, model, grant.token, grant.headers) {
          Ok(_) => ()
          Err(_) => { let _ = conn.close() }
        }
      }
      Err(NetError.Timeout {..}) => ()
      Err(failure) => { return Err(fail(f"accept failed: {failure.message}")) }
    }
  }
  Ok()
}

match main() {
  Ok(_) => {}
  Err(failure) => {
    eprint f"xfx_provider_proxy: {failure.message}"
    exit 1
  }
}
