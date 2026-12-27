##! Stdio JSON-RPC MCP server for the Pi pi-goal mapping: create_goal, get_goal and update_goal.
##!
##! Announces the 2025-11-25 protocol revision over newline-delimited JSON, which the pinned XFX XMCP client
##! requires; it also serves other clients that use the same framing.

use goal_store
use io
use json

const PROTOCOL_VERSION = "2025-11-25"
const PROTOCOL_VERSIONS = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
const ALLOWED = ["objective", "tokenBudget"]

proc empty_map() -> Map[Any] {
  var value: Map[Any] = {}
  value
}

proc send(message: Map[Any]) -> Result[Unit, Error] {
  let text = json.encode(message)?
  io.write_stdout(text + "\n")?
  let _ = io.flush_stdout()
  Ok(())
}

proc result_envelope(id_value: Any, result: Map[Any]) -> Map[Any] {
  {jsonrpc: "2.0", id: id_value, result: result}
}

proc error_envelope(id_value: Any, code: Int, message: Str) -> Map[Any] {
  var failure: Map[Any] = {code: code, message: message}
  {jsonrpc: "2.0", id: id_value, error: failure}
}

proc negotiated_version(request: Map[Any]) -> Str {
  let params = match (request.get("params") ?? null).require(Map[Any]) {
    Ok(found) => found,
    Err(_) => empty_map()
  }
  let requested = match (params.get("protocolVersion") ?? null).require(Str) {
    Ok(found) => found,
    Err(_) => ""
  }
  if requested in PROTOCOL_VERSIONS { return requested }
  PROTOCOL_VERSION
}

proc initialize_result(request: Map[Any]) -> Map[Any] {
  var capabilities: Map[Any] = {tools: empty_map()}
  var info: Map[Any] = {name: "agent-goal", version: "1"}
  {protocolVersion: negotiated_version(request), capabilities: capabilities, serverInfo: info}
}

proc tool_def(name: Str, description: Str, properties: Map[Any], required: List[Any]) -> Map[Any] {
  var schema: Map[Any] = {type: "object", properties: properties, required: required, additionalProperties: false}
  {name: name, description: description, inputSchema: schema}
}

proc tools() -> List[Any] {
  var objective: Map[Any] = {type: "string", description: "The concrete objective to pursue as an active thread goal."}
  var budget: Map[Any] = {type: "number", description: "Optional positive token budget, only when explicitly requested."}
  var create_props: Map[Any] = {objective: objective, tokenBudget: budget}
  var status: Map[Any] = {type: "string", enum: ["complete"], description: "Only complete is accepted."}
  var status_props: Map[Any] = {status: status}
  [
    tool_def("create_goal", "Create or replace the active thread goal. Call only when explicitly requested; the objective is a concrete, evidence-checkable work contract, and tokenBudget is set only when explicitly requested.", create_props, ["objective"]),
    tool_def("get_goal", "Read the current thread goal, if one exists.", empty_map(), []),
    tool_def("update_goal", "Mark the current thread goal complete after a strict completion audit against concrete evidence. Usage stays accounted by the Stop hook.", status_props, ["status"]),
  ]
}

proc text_result(text: Str, is_error: Bool = false) -> Map[Any] {
  var content: List[Any] = [{type: "text", text: text}]
  var result: Map[Any] = {content: content}
  if is_error { result["isError"] = true }
  result
}

pure failure_text(message: Str) -> Str {
  message
}

proc goal_payload(record: goal_store.Goal) -> Map[Any] {
  let value: Any = goal_store.fields(record)
  {goal: value}
}

proc parse_budget(value: Any) -> Result[Int?, Error] {
  if value == null { return Ok(null) }
  if value is Int {
    let number = value.require(Int)?
    if number <= 0 { return Err(goal_store.GoalError.Invalid("tokenBudget must be a positive number when provided.")) }
    return Ok(number)
  }
  if value is Float {
    let number = value.require(Float)?
    let rounded = number.round() ?? 0
    if number <= 0.0 or number != rounded.float() {
      return Err(goal_store.GoalError.Invalid("tokenBudget must be a positive number when provided."))
    }
    return Ok(rounded)
  }
  Err(goal_store.GoalError.Invalid("tokenBudget must be a positive number when provided."))
}

proc call_tool(name: Str, arguments: Any) -> Result[Map[Any], Error] {
  let table = match arguments.require(Map[Any]) {
    Ok(found) => found,
    Err(_) => { return Ok(text_result("arguments must be an object", true)) }
  }
  if name == "create_goal" {
    for key in table.keys() {
      let key_name = match key.require(Str) {
        Ok(found) => found,
        Err(_) => { return Ok(text_result("arguments must be an object", true)) }
      }
      if key_name not in ALLOWED { return Ok(text_result(f"unknown argument: {key_name}", true)) }
    }
    let objective_value = table.get("objective") ?? null
    if !(objective_value is Str) { return Ok(text_result("objective is required.", true)) }
    let objective = objective_value.require(Str)?
    let budget = match parse_budget(table.get("tokenBudget") ?? null) {
      Ok(found) => found,
      Err(failure) => { return Ok(text_result(failure_text(failure.message), true)) }
    }
    match goal_store.create(objective, budget) {
      Ok(record) => {
        var payload = goal_payload(record)
        payload["remainingTokens"] = record.token_budget
        return Ok(text_result(json.encode(payload)?))
      },
      Err(failure) => return Ok(text_result(failure_text(failure.message), true))
    }
  }
  if name == "get_goal" {
    let existing = match goal_store.current() {
      Ok(found) => found,
      Err(failure) => { return Ok(text_result(failure_text(failure.message), true)) }
    }
    if let record = existing { return Ok(text_result(json.encode(goal_payload(record))?)) }
    return Ok(text_result(json.encode({goal: null})?))
  }
  if name == "update_goal" {
    let status_value = table.get("status") ?? null
    if !(status_value is Str) or status_value != "complete" {
      return Ok(text_result("update_goal only accepts status=complete.", true))
    }
    match goal_store.complete() {
      Ok(record) => return Ok(text_result(json.encode(goal_payload(record))?)),
      Err(failure) => return Ok(text_result(failure_text(failure.message), true))
    }
  }
  Err(goal_store.GoalError.Invalid("unknown tool"))
}

proc handle_line(line: Str) -> Result[Unit, Error] {
  let decoded = match json.decode(line) {
    Ok(found) => found,
    Err(_) => {
      send(error_envelope(null, -32700, "Parse error"))?
      return Ok(())
    }
  }
  let request = match decoded.require(Map[Any]) {
    Ok(found) => found,
    Err(_) => {
      send(error_envelope(null, -32600, "Invalid Request"))?
      return Ok(())
    }
  }
  if !("id" in request) { return Ok(()) }
  let id_value = request.get("id") ?? null
  let method = match (request.get("method") ?? null).require(Str) {
    Ok(found) => found,
    Err(_) => {
      send(error_envelope(id_value, -32600, "Invalid Request"))?
      return Ok(())
    }
  }
  if method == "initialize" {
    send(result_envelope(id_value, initialize_result(request)))?
    return Ok(())
  }
  if method == "tools/list" {
    var result: Map[Any] = {tools: tools()}
    send(result_envelope(id_value, result))?
    return Ok(())
  }
  if method == "tools/call" {
    let params = match (request.get("params") ?? null).require(Map[Any]) {
      Ok(found) => found,
      Err(_) => {
        send(error_envelope(id_value, -32602, "Invalid params"))?
        return Ok(())
      }
    }
    let name = match (params.get("name") ?? null).require(Str) {
      Ok(found) => found,
      Err(_) => {
        send(error_envelope(id_value, -32602, "unknown tool"))?
        return Ok(())
      }
    }
    let arguments = params.get("arguments") ?? empty_map()
    match call_tool(name, arguments) {
      Ok(result) => send(result_envelope(id_value, result))?,
      Err(failure) => send(error_envelope(id_value, -32602, failure.message))?
    }
    return Ok(())
  }
  send(error_envelope(id_value, -32601, "Method not found"))
}

## Serve newline-delimited JSON-RPC on standard input and output until input closes.
export proc serve() -> Result[Int, Error] {
  var buffer = ""
  loop {
    let chunk = match io.stdin_read(65536) {
      Ok(found) => found,
      Err(_) => bytes.from_text("")
    }
    if chunk.len() == 0 { break }
    buffer += chunk.utf8()?
    var continuing = true
    while continuing {
      if let at = buffer.find("\n") {
        let line = buffer[0..at]
        buffer = buffer[at + 1..]
        if line.trim() != "" { handle_line(line)? }
      } else {
        continuing = false
      }
    }
  }
  if buffer.trim() != "" { handle_line(buffer)? }
  Ok(0)
}
