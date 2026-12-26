##! Scripted `xfx subscription status --json` and `xfx subscription broker` fixture for the bridge tests.
##!
##! The broker generates a fresh 32-byte key, writes it mode 0600 to --key-file, listens on the loopback port and serves
##! only authorized POST /v1/responses and GET /v1/models. Behavior is scripted by files under HOME:
##! xfx-subscription-status.json (status JSON, default configured), xfx-subscription-broker-mode (sse|plan-limit|not-entitled|
##! unauthorized|stream-failed|fail), xfx-subscription-catalog.json (entitled models), xfx-broker-requests.jsonl (request log).

const TEXT = "PROOF fixture\nACCEPTANCE: met"
const DEFAULT_STATUS = """{"account":{"email":"private-email@example.invalid","subject":"acct-fixture"},"configured":true,"entitlement":{"cached":true,"expired":false,"expires_at":9999999999999,"fetched_at":1,"model_count":1},"expires_at":9999999999999,"expired":false,"host_id":"host-fixture","limits":{"known":false,"last_event":null},"plan_usage":true,"scopes":["chatgpt.tokens.use.direct"]}"""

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

proc log_request(method: Str, path: Str, model: Str, authorized: Bool, store_false: Bool, stream_true: Bool) {
  let location = fp"{state_path("xfx-broker-requests.jsonl")}"
  let existing = location.read_text() ?? ""
  let entry = json.encode({method: method, path: path, model: model, authorized: authorized, store_false: store_false, stream_true: stream_true}) ?? "{}"
  let _ = location.write(existing + entry + "\n", mode: 0o600)
}

proc catalog_models() -> Result[List[Str], Error] {
  let location = fp"{state_path("xfx-subscription-catalog.json")}"
  if !(location.exists() ?? false) { return Ok(["gpt-5"]) }
  let decoded = json.decode(location.read_text()?)?
  let items = decoded.require(List[Str]) ?? { |_| return Err(fail("invalid catalog")) }
  Ok(items)
}

proc sse_reply(model: Str, status: Int) -> Str {
  if status == 429 { return error_body("subscription_sharing_usage_limit_exceeded", "subscription sharing usage limit exceeded") }
  if status == 403 { return error_body("model_not_entitled", "model is not in the account entitlement catalog") }
  if status == 401 { return error_body("subscription_sharing_invalid_user", "subscription credential is no longer valid") }
  if status == 503 { return error_body("subscription_sharing_usage_unavailable", "subscription usage is unavailable") }
  let created = json.encode({type: "response.created", response: {id: "resp_fixture", model: model, status: "in_progress"}}) ?? "{}"
  let delta = json.encode({type: "response.output_text.delta", delta: TEXT}) ?? "{}"
  let completed = json.encode({type: "response.completed", response: {id: "resp_fixture", model: model, status: "completed",
                                                                  usage: {input_tokens: 10, output_tokens: 5, input_tokens_details: {cached_tokens: 0}}}}) ?? "{}"
  "data: " + created + "\n\ndata: " + delta + "\n\ndata: " + completed + "\n\n"
}

proc handle(conn: TcpConnection, key: Str, mode: Str) -> Result[Unit, Error] {
  let request = match read_request(conn) {
    Ok(found) => found
    Err(failure) => {
      respond(conn, 400, "Bad Request", "application/json", error_body("invalid_request", failure.message))?
      return Ok(())
    }
  }
  let path = if let q = request.target.find("?") { request.target[0..q] } else { request.target }
  var model = ""
  var store_false = false
  var stream_true = false
  if request.method == "POST" and path == "/v1/responses" {
    match json.decode(request.body.utf8() ?? "") {
      Ok(value) => {
        let fields = as_object(value)
        model = text_of(get_or_null(fields, "model"))
        store_false = get_or_null(fields, "store") == false
        stream_true = get_or_null(fields, "stream") == true
      }
      Err(_) => ()
    }
  }
  let authorized = header_value(request.headers, "authorization") == "Bearer " + key
  log_request(request.method, path, model, authorized, store_false, stream_true)
  if !authorized {
    respond(conn, 401, "Unauthorized", "application/json", error_body("unauthorized", "missing or invalid broker key"))?
    return Ok(())
  }
  if request.method == "GET" and path == "/v1/models" {
    let models = catalog_models()?
    let rows = [{id: item, visibility: "list"} for item in models]
    respond(conn, 200, "OK", "application/json", json.encode({object: "list", data: rows})?)? 
    return Ok(())
  }
  if request.method != "POST" or path != "/v1/responses" {
    respond(conn, 404, "Not Found", "application/json", error_body("unsupported_route", "the subscription broker serves only POST /v1/responses and GET /v1/models"))?
    return Ok(())
  }
  if model == "" {
    respond(conn, 400, "Bad Request", "application/json", error_body("invalid_request", "responses request has no model"))?
    return Ok(())
  }
  if mode == "plan-limit" {
    respond(conn, 429, "Too Many Requests", "application/json", sse_reply(model, 429))?
    return Ok(())
  }
  if mode == "not-entitled" {
    respond(conn, 403, "Forbidden", "application/json", sse_reply(model, 403))?
    return Ok(())
  }
  if mode == "unauthorized" {
    respond(conn, 401, "Unauthorized", "application/json", sse_reply(model, 401))?
    return Ok(())
  }
  if mode == "stream-failed" {
    let failed = json.encode({type: "response.failed", response: {id: "resp_fixture", model: model, status: "failed",
                                                                   error: {code: "subscription_sharing_usage_unavailable"}}}) ?? "{}"
    respond(conn, 200, "OK", "text/event-stream", "data: " + failed + "\n\n")?
    return Ok(())
  }
  let models = catalog_models()?
  if !(model in models) {
    respond(conn, 403, "Forbidden", "application/json", error_body("model_not_entitled", "model is not in the account entitlement catalog"))?
    return Ok(())
  }
  respond(conn, 200, "OK", "text/event-stream", sse_reply(model, 200))?
  Ok(())
}

proc run_status() -> Result[Unit, Error] {
  if (fp"{state_path("xfx-subscription-status-fail")}".exists() ?? false) { return Err(fail("subscription status failed")) }
  let location = fp"{state_path("xfx-subscription-status.json")}"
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
  let mode_path = fp"{home_dir()}/xfx-subscription-broker-mode"
  let mode = if (mode_path.exists() ?? false) { (mode_path.read_text() ?? "sse").trim() } else { "sse" }
  if mode == "fail" { return Err(fail("no subscription sign-in: run xfx subscription login first")) }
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
  print f"xfx subscription broker listening on 127.0.0.1:{listener.port}"
  io.flush_stdout()?
  loop {
    match listener.accept(timeout: 1s) {
      Ok(conn) => {
        match handle(conn, key, mode) {
          Ok(_) => ()
          Err(_) => { let _ = conn.close() }
        }
      }
      Err(NetError.Timeout {..}) => ()
      Err(failure) => { return Err(fail(f"accept failed: {failure.message}")) }
    }
  }
}

let ran = if args.is_empty() { Err(fail("missing subscription command")) } else if args[0] == "status" { run_status() } else if args[0] == "broker" { run_broker() } else { Err(fail(f"unsupported subscription command: {args[0]}")) }
match ran {
  Ok(_) => {}
  Err(failure) => {
    eprint f"xfx: {failure.message}"
    exit 1
  }
}
