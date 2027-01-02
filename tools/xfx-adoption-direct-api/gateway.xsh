##! Scripted loopback OpenAI Responses gateway for the direct-API adoption check.
##! Validates every request against the fixture request shape (path, Bearer key file, model allowlist,
##! reasoning.effort, service_tier, tools, gateway fields and headers), records a redacted request log
##! and answers from the scenario steps. Usage: gateway.xsh FIXTURE_JSON SCENARIO_JSON KEY_FILE PORT_FILE LOG_FILE

use bytes
use json
use net

type Header = {name: Str, value: Str}
type Request = {method: Str, target: Str, headers: List[Header], body_text: Str}

proc object_of(value: Any) -> Map[Any] {
  match value.require(Map[Any]) {
    Ok(found) => found,
    Err(_) => {
      let empty: Map[Any] = {}
      empty
    }
  }
}

proc list_any(value: Any) -> List[Any] {
  match value.require(List[Any]) {
    Ok(items) => items,
    Err(_) => []
  }
}

proc list_str(value: Any) -> List[Str] {
  match value.require(List[Str]) {
    Ok(items) => items,
    Err(_) => []
  }
}

proc str_of(value: Any) -> Str {
  match value.require(Str) {
    Ok(text) => text,
    Err(_) => ""
  }
}

proc at(value: Any, place: List[Any]) -> Any {
  json.get(value, place, null)
}

proc header(request: Request, name: Str) -> Str {
  for found in request.headers {
    if found.name.lower() == name { return found.value.trim() }
  }
  ""
}

proc has_header(request: Request, name: Str) -> Bool {
  request.headers |> any { |found| found.name.lower() == name }
}

proc allowed_efforts(fixture: Any, model: Str) -> List[Str] {
  for entry in list_any(at(fixture, ["settings", "model_allowlist"])) {
    let fields = object_of(entry)
    if (fields.get("model") ?? null) == model { return list_str(fields.get("efforts") ?? null) }
  }
  []
}

proc append(location: Path, text: Str) -> Result[Unit, Error] {
  let existing = location.read_text() ?? ""
  location.write(existing + text, mode: 0o600)?
  Ok(())
}

proc read_request(conn: TcpConnection) -> Result[Request, Error] {
  var raw = b""
  while net.parse_request_head(raw)? == null {
    let part = conn.recv(8192)?
    if part.is_empty() { fail "connection closed before the request head" }
    raw = bytes.concat([raw, part])
  }
  guard let head = net.parse_request_head(raw)? else { fail "missing request head" }
  let sizes = [h.value.parse_int() ?? 0 for h in head.headers if h.name.lower() == "content-length"]
  let want = if sizes.is_empty() { 0 } else { sizes[0] }
  var body = raw[head.consumed..]
  while body.len() < want {
    let part = conn.recv(65536)?
    if part.is_empty() { break }
    body = bytes.concat([body, part])
  }
  var headers: List[Header] = []
  for item in head.headers { headers = headers + [Header(name: item.name, value: item.value)] }
  Ok(Request(method: head.method, target: head.target, headers:, body_text: body.utf8() ?? ""))
}

proc respond(conn: TcpConnection, status: Int, content_type: Str, body: Str, extra: Str = "") -> Result[Unit, Error] {
  let data = bytes.from_text(body)
  let reason = if status == 200 { "OK" } else { "Error" }
  let head = f"HTTP/1.1 {status} {reason}\r\nContent-Type: {content_type}\r\n{extra}Content-Length: {data.len()}\r\nConnection: close\r\n\r\n"
  let _ = conn.send(bytes.concat([bytes.from_text(head), data]), timeout: 60s)
  let _ = conn.close()
  Ok()
}

proc sse(events: List[Any]) -> Str {
  [f"data: {json.encode(event)?}\n\n" for event in events].join("")
}

proc validate(fixture: Any, key: Str, request: Request, expect: Map[Any]) -> Result[List[Str], Error] {
  var violations: List[Str] = []
  if request.method != (at(fixture, ["request", "method"])).require(Str)? { violations = violations + [f"method {request.method}"] }
  if request.target != (at(fixture, ["request", "path"])).require(Str)? { violations = violations + [f"path {request.target}"] }
  if !header(request, "content-type").lower().starts_with("application/json") { violations = violations + ["content-type is not application/json"] }
  if header(request, "authorization") != f"Bearer {key}" { violations = violations + ["authorization mismatch"] }
  for name in list_str(at(fixture, ["request", "headers", "forbidden_names"])) {
    if has_header(request, name) { violations = violations + [f"forbidden header {name}"] }
  }
  let decoded = match json.decode(request.body_text) {
    Ok(value) => value,
    Err(_) => {
      violations = violations + ["body is not JSON"]
      return Ok(violations)
    }
  }
  let body = object_of(decoded)
  if body.is_empty() { violations = violations + ["body is not an object"] }
  for name in list_str(at(fixture, ["request", "body", "required"])) {
    if name not in body { violations = violations + [f"missing field {name}"] }
  }
  for name in list_str(at(fixture, ["request", "body", "forbidden"])) {
    if name in body { violations = violations + [f"forbidden field {name}"] }
  }
  if "service_tier" in body and body["service_tier"] != "default" { violations = violations + ["service_tier is not absent or default"] }
  if "store" in body and body["store"] != false { violations = violations + ["store is not false"] }
  if "stream" in body and body["stream"] != true { violations = violations + ["stream is not true"] }
  let model = (body.get("model") ?? null).require(Str) ?? ""
  if model == "" { violations = violations + ["model is missing"] }
  let efforts = allowed_efforts(fixture, model)
  if model != "" and efforts == [] { violations = violations + [f"model outside allowlist: {model}"] }
  let reasoning = object_of(body.get("reasoning") ?? null)
  let effort = (reasoning.get("effort") ?? null).require(Str) ?? ""
  if effort == "" { violations = violations + ["reasoning.effort is missing"] }
  if efforts != [] and effort != "" and effort not in efforts { violations = violations + [f"effort {effort} is not admitted for {model}"] }
  let want_model = (expect.get("expect_model") ?? null).require(Str) ?? ""
  let want_effort = (expect.get("expect_effort") ?? null).require(Str) ?? ""
  if want_model != "" and want_model != model { violations = violations + [f"expected model {want_model}, got {model}"] }
  if want_effort != "" and want_effort != effort { violations = violations + [f"expected effort {want_effort}, got {effort}"] }
  if "max_output_tokens" in body {
    match body["max_output_tokens"].require(Int) {
      Ok(limit) => {
        if limit < 1 or limit > 32768 { violations = violations + [f"max_output_tokens out of range: {limit}"] }
      }
      Err(_) => { violations = violations + ["max_output_tokens is not an integer"] }
    }
  }
  let allowed_tools = list_str(at(fixture, ["request", "body", "tool_types_allowed"]))
  let hosted = list_str(at(fixture, ["request", "body", "hosted_tool_types_forbidden"]))
  for item in list_any(body.get("tools") ?? null) {
    let tool = object_of(item)
    let kind = (tool.get("type") ?? null).require(Str) ?? ""
    if kind == "" { violations = violations + ["tool without a type"] } else if kind in hosted { violations = violations + [f"hosted tool {kind}"] } else if kind not in allowed_tools { violations = violations + [f"tool type {kind} is not admitted"] }
  }
  Ok(violations)
}

proc step_at(scenario: List[Any], index: Int) -> Map[Any] {
  if index >= scenario.len() { return object_of(null) }
  object_of(scenario[index])
}

proc answer(conn: TcpConnection, fixture: Any, scenario: List[Any], key: Str, index: Int, log: Path) -> Result[Unit, Error] {
  let request = read_request(conn)?
  let step = step_at(scenario, index)
  let expect = object_of(step.get("expect") ?? null)
  let violations = validate(fixture, key, request, expect)?
  let body = object_of(json.decode(request.body_text) ?? null)
  let reasoning = object_of(body.get("reasoning") ?? null)
  var tool_types: List[Str] = []
  var tool_names: List[Str] = []
  for item in list_any(body.get("tools") ?? null) {
    let tool = object_of(item)
    tool_types = tool_types + [(tool.get("type") ?? null).require(Str) ?? ""]
    var name = (tool.get("name") ?? null).require(Str) ?? ""
    if name == "" { name = (object_of(tool.get("function") ?? null).get("name") ?? null).require(Str) ?? "" }
    tool_names = tool_names + [name]
  }
  var input_types: List[Str] = []
  var call_ids: List[Str] = []
  for item in list_any(body.get("input") ?? null) {
    let fields = object_of(item)
    var kind = (fields.get("type") ?? null).require(Str) ?? ""
    if kind == "" { kind = (fields.get("role") ?? null).require(Str) ?? "" }
    input_types = input_types + [kind]
    let id = (fields.get("call_id") ?? null).require(Str) ?? ""
    if id != "" { call_ids = call_ids + [id] }
  }
  let status = (step.get("status") ?? 200).require(Int) ?? 500
  let auth_value = header(request, "authorization")
  let model_text = (body.get("model") ?? null).require(Str) ?? ""
  let effort_text = (reasoning.get("effort") ?? null).require(Str) ?? ""
  let tier = body.get("service_tier") ?? null
  let body_keys = body.keys()
  let entry: Map[Any] = {
    index: index, method: request.method, target: request.target,
    auth_present: auth_value != "", auth_valid: auth_value == f"Bearer {key}",
    model: model_text, effort: effort_text, service_tier: tier,
    tool_types: tool_types, tool_names: tool_names, input_types: input_types, call_ids: call_ids,
    body_keys: body_keys, violations: violations, status: status,
  }
  append(log, json.encode(entry)? + "\n")?
  if "events" in step {
    respond(conn, 200, "text/event-stream", sse(list_any(step["events"])))?
  } else if "body" in step or "status" in step {
    let content_type = (step.get("content_type") ?? "application/json").require(Str) ?? "application/json"
    let text = (step.get("body") ?? "").require(Str) ?? ""
    var extra = ""
    for {key, value} in object_of(step.get("headers") ?? null) { extra = extra + f"{key}: {str_of(value)}\r\n" }
    respond(conn, status, content_type, text, extra)?
  } else {
    respond(conn, 500, "text/plain", "scenario has no step for this request\n")?
  }
  Ok()
}

proc serve(fixture_path: Path, scenario_path: Path, key_path: Path, port_path: Path, log: Path) -> Result[Unit, Error] {
  let fixture = json.decode(fixture_path.read_text()?)?.require(Map[Any])?
  let scenario = list_any(json.decode(scenario_path.read_text()?) ?? null)
  let key = (key_path.read_text() ?? "").trim()
  let listener = net.listen("127.0.0.1", 0)?
  port_path.write(f"{listener.port}\n", mode: 0o600)?
  log.write("", mode: 0o600)?
  var index = 0
  loop {
    let conn = match listener.accept(timeout: 600s) {
      Ok(found) => found
      Err(_) => { break }
    }
    match answer(conn, fixture, scenario, key, index, log) {
      Ok(_) => { index += 1 }
      Err(failure) => {
        let _ = conn.close()
        eprint f"direct-api-gateway: {failure.message}"
        index += 1
      }
    }
  }
  Ok(())
}

match serve(fp"{args[0]}", fp"{args[1]}", fp"{args[2]}", fp"{args[3]}", fp"{args[4]}") {
  Ok(_) => exit 0
  Err(failure) => { eprint f"direct-api-gateway: {failure.message}"; exit 1 }
}
