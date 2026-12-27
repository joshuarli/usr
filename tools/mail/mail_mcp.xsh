##! Stdio JSON-RPC MCP server for agent mail.

use mail_lib
use mail_client
use mail_json

# A line this long and its newline stay under the 512 bytes that any writable pipe takes at once.
const LINE_LIMIT = 500

type ToolField = {name: Str, kind: Str}

type ToolDef = {name: Str, fields: List[ToolField]}

proc empty_map() -> Map[Any] {
  var table: Map[Any] = {}
  table
}

proc tool_defs() -> List[ToolDef] {
  [
    ToolDef(name: "send", fields: [ToolField(name: "to", kind: "string"), ToolField(name: "text", kind: "string")]),
    ToolDef(name: "ask", fields: [ToolField(name: "to", kind: "string"), ToolField(name: "text", kind: "string")]),
    ToolDef(name: "reply", fields: [ToolField(name: "id", kind: "string"), ToolField(name: "text", kind: "string")]),
    ToolDef(name: "pending", fields: [ToolField(name: "ack", kind: "boolean")]),
    ToolDef(name: "whoami", fields: []),
    ToolDef(name: "list", fields: [])
  ]
}

proc find_tool(name: Str) -> ToolDef? {
  for tool in tool_defs() {
    if tool.name == name {
      return tool
    }
  }
  null
}

proc field_defined(tool: ToolDef, name: Str) -> Bool {
  for field in tool.fields {
    if field.name == name {
      return true
    }
  }
  false
}

proc validate_arguments(tool: ToolDef, arguments: Any) -> Result[List[mail_lib.Field], Error] {
  if !(arguments is Map[Any]) {
    return Err(mail_lib.MailError.Invalid("arguments must be an object"))
  }
  let table = match arguments.require(Map[Any]) {
    Ok(found) => found
    Err(_) => { return Err(mail_lib.MailError.Invalid("arguments must be an object")) }
  }
  var keys: List[Str] = []
  for key in table.keys() {
    let name = match mail_lib.as_string(key, "argument") {
      Ok(text) => text
      Err(_) => { return Err(mail_lib.MailError.Invalid("arguments must be an object")) }
    }
    keys = keys.push(name)
  }
  var unknown: List[Str] = []
  for key in keys {
    if !field_defined(tool, key) {
      unknown = unknown.push(key)
    }
  }
  if unknown.len() > 0 {
    let sorted = unknown |> sort()
    return Err(mail_lib.MailError.Invalid("unknown argument: " + sorted.join(separator: ", ")))
  }
  var missing: List[Str] = []
  for field in tool.fields {
    if field.name != "ack" and !(field.name in keys) {
      missing = missing.push(field.name)
    }
  }
  if missing.len() > 0 {
    let sorted = missing |> sort()
    return Err(mail_lib.MailError.Invalid("missing argument: " + sorted.join(separator: ", ")))
  }
  var ordered: List[mail_lib.Field] = []
  for field in tool.fields {
    if field.name in keys {
      let value = match table.get(field.name) {
        Ok(found) => found
        Err(_) => null
      }
      if field.kind == "string" {
        if !(value is Str) {
          return Err(mail_lib.MailError.Invalid(f"{field.name} must be a string"))
        }
      } else if field.kind == "boolean" {
        if !(value is Bool) {
          return Err(mail_lib.MailError.Invalid(f"{field.name} must be a boolean"))
        }
      }
      ordered = ordered.push(mail_lib.Field(key: field.name, value: value))
    }
  }
  Ok(ordered)
}

# A client may never read stderr, so a line is cut to LINE_LIMIT and dropped when the pipe has no room for it.
proc complain(message: Str) {
  let ready = match unix.poll_fds([{fd: 2, events: ["writable"]}], timeout: 0ms) {
    Ok(events) => events
    Err(_) => []
  }
  if ready.len() == 0 { return }
  let line = bytes.from_text(f"agent-mail: {message}")
  let end = if line.len() < LINE_LIMIT { line.len() } else { LINE_LIMIT }
  let _ = io.write_stderr(line[0..end].decode_lossy() + "\n")
  let _ = io.flush_stderr()
}

proc emit_message(message: Any) {
  match mail_json.compact(message) {
    Ok(text) => {
      print $text
      let _ = io.flush_stdout()
    }
    Err(failure) => {
      complain(failure.message)
    }
  }
}

proc emit_error(id_value: Any, code: Int, message: Str) {
  var failure: Map[Any] = {}
  failure["code"] = code
  failure["message"] = message
  var envelope: Map[Any] = {}
  envelope["jsonrpc"] = "2.0"
  envelope["id"] = id_value
  envelope["error"] = failure
  emit_message(envelope)
}

proc emit_result(id_value: Any, result: Any) {
  var envelope: Map[Any] = {}
  envelope["jsonrpc"] = "2.0"
  envelope["id"] = id_value
  envelope["result"] = result
  emit_message(envelope)
}

proc tool_list_result() -> Map[Any] {
  var tools: List[Any] = []
  for tool in tool_defs() {
    var properties: Map[Any] = {}
    var required: List[Any] = []
    for field in tool.fields {
      var property: Map[Any] = {}
      property["type"] = field.kind
      properties[field.name] = property
      if field.name != "ack" {
        required = required.push(field.name)
      }
    }
    var schema: Map[Any] = {}
    schema["type"] = "object"
    schema["properties"] = properties
    schema["required"] = required
    schema["additionalProperties"] = false
    var entry: Map[Any] = {}
    entry["name"] = tool.name
    entry["description"] = "agent-mail " + tool.name
    entry["inputSchema"] = schema
    tools = tools.push(entry)
  }
  var result: Map[Any] = {}
  result["tools"] = tools
  result
}

proc initialize_result() -> Map[Any] {
  var capabilities: Map[Any] = {}
  capabilities["tools"] = empty_map()
  var experimental: Map[Any] = {}
  experimental["claude/channel"] = empty_map()
  capabilities["experimental"] = experimental
  var info: Map[Any] = {}
  info["name"] = "agent-mail"
  info["version"] = "1"
  var result: Map[Any] = {}
  result["protocolVersion"] = "2025-06-18"
  result["capabilities"] = capabilities
  result["serverInfo"] = info
  result
}

proc call_tool(client: mail_lib.Client, request: Map[Any]) -> Result[Map[Any], Error] {
  let params_value = mail_lib.required_field(request, "params")?
  let params = mail_lib.as_map(params_value)?
  let name_value = mail_lib.required_field(params, "name")?
  let tool_name = mail_lib.as_string(name_value, "name")?
  let tool = match find_tool(tool_name) {
    null => { return Err(mail_lib.MailError.Invalid("unknown tool")) }
    found => found ?? ToolDef(name: "", fields: [])
  }
  let arguments = mail_lib.field_or(params, "arguments", empty_map())
  let fields = validate_arguments(tool, arguments)?
  let value = mail_client.client_call(client, tool_name, fields)?
  let text = mail_json.spaced(value)?
  var content_item: Map[Any] = {}
  content_item["type"] = "text"
  content_item["text"] = text
  var content: List[Any] = [content_item]
  var result: Map[Any] = {}
  result["content"] = content
  result
}

proc handle_line(client: mail_lib.Client, line: Str) -> Result[Bool, Error] {
  let decoded = match mail_json.decode(line) {
    Ok(value) => value
    Err(failure) => {
      emit_error(null, -32602, f"{failure.message}")
      return Ok(false)
    }
  }
  let request = match mail_lib.as_map(decoded) {
    Ok(table) => table
    Err(failure) => {
      emit_error(null, -32602, f"{failure.message}")
      return Ok(false)
    }
  }
  let method_value = match mail_lib.required_field(request, "method") {
    Ok(value) => value
    Err(failure) => {
      let id_value = mail_lib.field_or(request, "id", null)
      emit_error(id_value, -32602, f"{failure.message}")
      return Ok(false)
    }
  }
  if !mail_lib.has_field(request, "id") {
    return Ok(false)
  }
  let id_value = mail_lib.field_or(request, "id", null)
  let method = if method_value is Str {
    match method_value.require(Str) {
      Ok(text) => text
      Err(_) => ""
    }
  } else {
    ""
  }
  if method == "initialize" {
    emit_result(id_value, initialize_result())
    return Ok(true)
  }
  if method == "tools/list" {
    emit_result(id_value, tool_list_result())
    return Ok(false)
  }
  if method == "tools/call" {
    match call_tool(client, request) {
      Ok(result) => {
        emit_result(id_value, result)
        Ok(false)
      }
      Err(failure) => {
        emit_error(id_value, -32602, f"{failure.message}")
        Ok(false)
      }
    }
  } else {
    emit_error(id_value, -32601, "method not found")
    Ok(false)
  }
}

proc emit_notification(content: Str) {
  var params: Map[Any] = {}
  params["content"] = content
  var envelope: Map[Any] = {}
  envelope["jsonrpc"] = "2.0"
  envelope["method"] = "notifications/claude/channel"
  envelope["params"] = params
  emit_message(envelope)
}

## Run the stdio MCP server until standard input closes.
export proc run_mcp(client: mail_lib.Client) -> Result[Unit, Error] {
  var initialized = false
  var after_value: Any = 0
  var next_poll = 0.0
  # Kept as bytes, because a read can end inside a character.
  var buffer = b""
  loop {
    let signals = unix.take_signals()?
    if signals.len() > 0 {
      mail_lib.exit_interrupted(signals[0])
    }
    if initialized {
      let now = mail_lib.monotonic_seconds()
      if now >= next_poll {
        match mail_client.client_pending(client, [mail_lib.Field(key: "after", value: after_value)]) {
          Ok(value) => {
            let items = match mail_lib.as_list(value) {
              Ok(found) => found
              Err(_) => []
            }
            for item in items {
              let message = match mail_lib.as_map(item) {
                Ok(table) => table
                Err(_) => empty_map()
              }
              let content = match mail_json.spaced(item) {
                Ok(text) => text
                Err(_) => "null"
              }
              emit_notification(content)
              match mail_lib.required_field(message, "sequence") {
                Ok(sequence) => { after_value = sequence }
                Err(_) => {}
              }
            }
          }
          Err(failure) => {
            complain(failure.message)
          }
        }
        next_poll = mail_lib.monotonic_seconds() + 3.0
      }
    }
    var timeout_ms = 100
    if initialized {
      let remaining = next_poll - mail_lib.monotonic_seconds()
      if remaining <= 0.0 {
        timeout_ms = 1
      } else if remaining * 1000.0 >= 1.0 {
        timeout_ms = 1000
        if remaining < 1.0 {
          timeout_ms = match (remaining * 1000.0).round() {
            Ok(value) => value
            Err(_) => 1
          }
          if timeout_ms < 1 {
            timeout_ms = 1
          }
        }
      }
    }
    let ready = match unix.poll_fds([{fd: 0, events: ["readable"]}], timeout: time.millis(timeout_ms)) {
      Ok(events) => events
      Err(_) => []
    }
    var eof = false
    var readable = false
    for event in ready {
      if "readable" in event.events or "hangup" in event.events or "error" in event.events {
        readable = true
      }
    }
    if readable {
      let chunk = match io.stdin_read(65536) {
        Ok(data) => data
        Err(_) => bytes.from_text("")
      }
      if chunk.len() == 0 {
        eof = true
      } else {
        buffer = bytes.concat([buffer, chunk])
      }
    }
    var continuing = true
    while continuing {
      if let at = buffer.find(b"\n") {
        let line = buffer[0..at].decode_lossy()
        buffer = buffer[at + 1..]
        let did_initialize = handle_line(client, line)?
        if did_initialize {
          initialized = true
          next_poll = mail_lib.monotonic_seconds()
        }
      } else {
        continuing = false
      }
    }
    if eof {
      if buffer != b"" {
        let did_initialize = handle_line(client, buffer.decode_lossy())?
        if did_initialize {
          initialized = true
          next_poll = mail_lib.monotonic_seconds()
        }
      }
      return Ok()
    }
  }
  Ok()
}
