##! Scripted `xfx stencil status --json` and `xfx stencil broker` fixture for the bridge tests.

use bytes
use env
use fs
use io
use json
use net
use random

const TEXT = "PROOF fixture\nACCEPTANCE: met"
const DEFAULT_STATUS = """{"account":{"email":"private-email@example.invalid","subject":"stencil-fixture"},"configured":true,"expires_at":9999999999999,"expired":false,"scopes":["openid","profile","email","offline_access"]}"""

error FixtureError = Failed(message: Str)

type Header = {name: Str, value: Str}
type Request = {method: Str, target: Str, headers: List[Header], body: Bytes}
type Head = {consumed: Int, headers: List[Header], method: Str, target: Str, version: Str}

proc fail(message: Str) -> Error {
  FixtureError.Failed(message)
}

proc home_dir() -> Str {
  env.get_or("HOME", "") ?? ""
}

proc state_path(name: Str) -> Str {
  let state = env.get_or("XFX_STATE_HOME", "") ?? ""
  if state != "" { f"{state}/{name}" } else { f"{home_dir()}/{name}" }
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

proc header_value(headers: List[Header], wanted: Str) -> Str {
  for header in headers {
    if header.name.lower() == wanted { return header.value }
  }
  ""
}

proc error_body(code: Str, message: Str) -> Str {
  json.encode({error: {code: code, message: message}}) ?? "{}"
}

proc read_request(conn: TcpConnection) -> Result[Request, Error] {
  var raw = b""
  var head: Head? = null
  while head == null {
    let part = conn.recv(8192, timeout: 10s)?
    if part.is_empty() { return Err(fail("peer closed before the request head")) }
    raw = bytes.concat([raw, part])
    if raw.len() > 65536 { return Err(fail("request head too large")) }
    let parsed: Head? = net.parse_request_head(raw)?
    if parsed != null { head = parsed }
  }
  guard let request_head = head else { return Err(fail("missing request head")) }
  let sizes = [header.value.parse_int() ?? -1 for header in request_head.headers if header.name.lower() == "content-length"]
  let want = if sizes.len() == 1 { sizes[0] } else { 0 }
  if sizes.len() > 1 or want < 0 or want > 4194304 { return Err(fail("invalid Content-Length")) }
  var body = raw[request_head.consumed..]
  while body.len() < want {
    let part = conn.recv(65536, timeout: 10s)?
    if part.is_empty() { return Err(fail("peer closed before the request body")) }
    body = bytes.concat([body, part])
    if body.len() > 4194304 { return Err(fail("request body too large")) }
  }
  Ok(Request(method: request_head.method, target: request_head.target, headers: request_head.headers, body: body.slice(0, want)))
}

proc respond(conn: TcpConnection, status: Int, reason: Str, content_type: Str, body: Str) -> Result[Unit, Error] {
  let data = bytes.from_text(body)
  let head = f"HTTP/1.1 {status} {reason}\r\nContent-Type: {content_type}\r\nContent-Length: {data.len()}\r\nConnection: close\r\n\r\n"
  conn.send(bytes.from_text(head), timeout: 10s)?
  conn.send(data, timeout: 10s)?
  conn.close()?
  Ok()
}

proc log_request(method: Str, path: Str, model: Str, authorized: Bool, stream_true: Bool) {
  let location = fp"{state_path("xfx-broker-requests.jsonl")}"
  let existing = location.read_text() ?? ""
  let entry = json.encode({method: method, path: path, model: model, authorized: authorized, stream_true: stream_true}) ?? "{}"
  let _ = location.write(existing + entry + "\n", mode: 0o600)
}

proc sse_reply(model: Str) -> Str {
  let first = json.encode({id: "chat_fixture", model: model, choices: [{index: 0, delta: {role: "assistant", content: TEXT}, finish_reason: null}]}) ?? "{}"
  let second = json.encode({id: "chat_fixture", model: model, choices: [{index: 0, delta: {}, finish_reason: "stop"}], usage: {prompt_tokens: 5, completion_tokens: 2, total_tokens: 7}}) ?? "{}"
  "data: " + first + "\n\ndata: " + second + "\n\ndata: [DONE]\n\n"
}

proc handle(conn: TcpConnection, key: Str) -> Result[Unit, Error] {
  let request = match read_request(conn) {
    Ok(found) => found
    Err(failure) => {
      respond(conn, 400, "Bad Request", "application/json", error_body("invalid_request", failure.message))?
      return Ok(())
    }
  }
  let path = if let q = request.target.find("?") { request.target[0..q] } else { request.target }
  var model = ""
  var stream_true = false
  if request.method == "POST" and path == "/v1/chat/completions" {
    match json.decode(request.body.utf8() ?? "") {
      Ok(value) => {
        let fields = as_object(value)
        model = text_of(get_or_null(fields, "model"))
        stream_true = get_or_null(fields, "stream") == true
      }
      Err(_) => ()
    }
  }
  let authorized = header_value(request.headers, "authorization") == "Bearer " + key
  log_request(request.method, path, model, authorized, stream_true)
  if !authorized {
    respond(conn, 401, "Unauthorized", "application/json", error_body("unauthorized", "missing or invalid broker key"))?
    return Ok(())
  }
  if request.method == "GET" and path == "/v1/models" {
    respond(conn, 200, "OK", "application/json", json.encode({object: "list", data: [{id: "meta/muse-glimmer-1.5", available: true, poolTier: "free", contextWindow: 1048576}]})?)?
    return Ok(())
  }
  if request.method != "POST" or path != "/v1/chat/completions" {
    respond(conn, 404, "Not Found", "application/json", error_body("unsupported_route", "the stencil broker serves only POST /v1/chat/completions and GET /v1/models"))?
    return Ok(())
  }
  if model == "" {
    respond(conn, 400, "Bad Request", "application/json", error_body("invalid_request", "chat completions request has no model"))?
    return Ok(())
  }
  if model != "meta/muse-glimmer-1.5" {
    respond(conn, 403, "Forbidden", "application/json", error_body("model_not_allowed", "only meta/muse-glimmer-1.5 is served by the free Stencil route"))?
    return Ok(())
  }
  respond(conn, 200, "OK", "text/event-stream", sse_reply(model))?
  Ok(())
}

proc run_status() -> Result[Unit, Error] {
  if (fp"{state_path("xfx-stencil-status-fail")}".exists() ?? false) { return Err(fail("stencil status failed")) }
  let location = fp"{state_path("xfx-stencil-status.json")}"
  if location.exists() ?? false {
    print ((location.read_text() ?? "") + "\n")
    return Ok()
  }
  print (DEFAULT_STATUS + "\n")
  Ok()
}

proc run_broker() -> Result[Unit, Error] {
  var key_file = ""
  var port = 0
  var index = 1
  while index < args.len() {
    let word = args[index]
    if word == "--key-file" or word == "--port" or word == "--auth-base" or word == "--api-base" {
      if index + 1 >= args.len() { return Err(fail(f"missing value for {word}")) }
      let value = args[index + 1] ?? ""
      if word == "--key-file" { key_file = value }
      if word == "--port" { port = value.parse_int() ?? 0 }
      index += 2
      continue
    }
    return Err(fail(f"unknown broker option: {word}"))
  }
  if key_file == "" { return Err(fail("broker requires --key-file")) }
  let parent = fp"{key_file}".parent()
  parent.mkdir(parents: true)?
  let location = fp"{key_file}"
  if (location.exists() ?? false) { let _ = location.remove() }
  let raw_key = random.secure_bytes(32)?
  let key = raw_key.hex()
  if key == "" { return Err(fail("cannot generate broker key")) }
  location.write(key + "\n", mode: 0o600)?
  let _ = location.chmod(0o600)
  let listener = net.listen("127.0.0.1", port)?
  print f"xfx stencil broker listening on 127.0.0.1:{listener.port}"
  io.flush_stdout()?
  loop {
    match listener.accept(timeout: 1s) {
      Ok(conn) => {
        match handle(conn, key) {
          Ok(_) => ()
          Err(_) => { let _ = conn.close() }
        }
      }
      Err(NetError.Timeout {..}) => ()
      Err(failure) => { return Err(fail(f"accept failed: {failure.message}")) }
    }
  }
}

let ran = if args.is_empty() { Err(fail("missing stencil command")) } else if args[0] == "status" { run_status() } else if args[0] == "broker" { run_broker() } else { Err(fail(f"unsupported stencil command: {args[0]}")) }
match ran {
  Ok(_) => {}
  Err(failure) => {
    eprint f"xfx: {failure.message}"
    exit 1
  }
}
