##! Stdio MCP fixture for the FX loopback checks: echo, touch, data and files over JSON-RPC, recording each tools/call when FX_FIXTURE_MCP_LOG is set.

error FixtureError = Failed(message: Str)

type FileEntry = {path: Str, text: Str}

const FILE_LIMIT = 262144
const PROTOCOL_VERSION = "2025-03-26"

proc fail(message: Str) -> Error {
  FixtureError.Failed(message)
}

proc get_any(table: Map[Any], key: Str) -> Any {
  match table.get(key) {
    Ok(value) => value
    Err(_) => null
  }
}

proc map_or_empty(value: Any) -> Map[Any] {
  match value.require(Map[Any]) {
    Ok(table) => table
    Err(_) => {
      let empty: Map[Any] = {}
      empty
    }
  }
}

proc text_or(value: Any, fallback: Str) -> Str {
  match value.require(Str) {
    Ok(text) => text
    Err(_) => fallback
  }
}

proc int_or(value: Any, fallback: Int) -> Int {
  match value.require(Int) {
    Ok(number) => number
    Err(_) => {
      match value.require(Str) {
        Ok(text) => match text.parse_int() {
          Ok(number) => number
          Err(_) => fallback
        }
        Err(_) => fallback
      }
    }
  }
}

proc repeat_text(text: Str, count: Int) -> Str {
  var out = ""
  for _ in range(count) {
    out += text
  }
  out
}

proc send(message: Map[Any]) -> Result[Unit, Error] {
  let encoded = json.encode(message)?
  io.write_stdout(encoded + "\n")?
  io.flush_stdout()?
  Ok()
}

proc record(log_path: Path?, entry: Map[Any]) -> Result[Unit, Error] {
  guard let location = log_path else { return Ok(()) }
  var record_value = entry
  record_value["pid"] = process.current_pid()?
  let line = json.encode(record_value)? + "\n"
  var previous = ""
  if location.exists()? {
    previous = location.read_text()?
  }
  location.write(previous + line)?
  Ok()
}

proc walk(dir: Path, workspace: Path, files: List[FileEntry]) -> Result[List[FileEntry], Error] {
  var found = files
  let entries = fs.children(dir, ordered: true)?
  for entry in entries {
    if entry.name == ".git" or entry.name == ".work" {
      continue
    }
    let location = entry.path
    if entry.kind == "dir" {
      found = walk(location, workspace, found)?
    } else if entry.kind == "file" and entry.size <= FILE_LIMIT {
      let text = location.read_bytes()?.decode_lossy()
      found = found.push(FileEntry(path: location.relative_to(workspace).display(), text: text))
    } else if entry.kind == "symlink" {
      match fs.stat(location, follow_symlinks: true) {
        Ok(info) => {
          if info.kind == "dir" {
            found = walk(location, workspace, found)?
          } else if info.kind == "file" and info.size <= FILE_LIMIT {
            let text = location.read_bytes()?.decode_lossy()
            found = found.push(FileEntry(path: location.relative_to(workspace).display(), text: text))
          }
        }
        Err(_) => {}
      }
    }
  }
  Ok(found)
}

proc call_tool(name: Str, args: Map[Any], workspace: Path) -> Result[Str, Error] {
  if name == "echo" {
    return Ok(text_or(get_any(args, "text"), ""))
  }
  if name == "touch" {
    let location = workspace / text_or(get_any(args, "path"), "")
    location.write("touched\n")?
    return Ok("TOUCHED")
  }
  if name == "data" {
    let rows = int_or(get_any(args, "rows"), 100)
    let pad_count = int_or(get_any(args, "pad"), 80)
    let pad = repeat_text("p", if pad_count > 0 { pad_count } else { 0 })
    var items: List[Any] = []
    for index in range(if rows > 0 { rows } else { 0 }) {
      var item: Map[Any] = {}
      item["id"] = index + 1
      item["keep"] = index % 7 == 0
      item["label"] = f"row-{index + 1}"
      item["payload"] = pad
      items = items.push(item)
    }
    var payload: Map[Any] = {}
    payload["items"] = items
    payload["total"] = rows
    return Ok(json.encode(payload)?)
  }
  if name == "files" {
    let relative = text_or(get_any(args, "root"), ".")
    let base = workspace / relative
    let rows = walk(base, workspace, [])?
    return Ok(json.encode(rows)?)
  }
  Err(fail("unknown tool " + name))
}

proc tools() -> List[Any] {
  var echo_schema: Map[Any] = {}
  echo_schema["type"] = "object"
  var echo_props: Map[Any] = {}
  echo_props["text"] = {type: "string"}
  echo_schema["properties"] = echo_props
  echo_schema["required"] = ["text"]

  var touch_schema: Map[Any] = {}
  touch_schema["type"] = "object"
  var touch_props: Map[Any] = {}
  touch_props["path"] = {type: "string"}
  touch_schema["properties"] = touch_props
  touch_schema["required"] = ["path"]

  var data_schema: Map[Any] = {}
  data_schema["type"] = "object"
  var data_props: Map[Any] = {}
  data_props["rows"] = {type: "integer"}
  data_props["pad"] = {type: "integer"}
  data_schema["properties"] = data_props

  var files_schema: Map[Any] = {}
  files_schema["type"] = "object"
  var files_props: Map[Any] = {}
  files_props["root"] = {type: "string"}
  files_schema["properties"] = files_props

  var listed: List[Any] = []
  listed = listed.push({name: "echo", description: "Echo text back.", inputSchema: echo_schema})
  listed = listed.push({name: "touch", description: "Write a marker file (side-effecting test tool).", inputSchema: touch_schema})
  listed = listed.push({name: "data", description: "Return structured rows for filtering.", inputSchema: data_schema})
  listed = listed.push({name: "files", description: "Return workspace files as JSON for filtering.", inputSchema: files_schema})
  listed
}

proc handle(message: Map[Any], workspace: Path, log_path: Path?) -> Result[Unit, Error] {
  let method = text_or(get_any(message, "method"), "")
  let has_id = "id" in message
  let id_value = get_any(message, "id")
  if method == "initialize" {
    let params = map_or_empty(get_any(message, "params"))
    let requested = text_or(get_any(params, "protocolVersion"), PROTOCOL_VERSION)
    let negotiated = if requested == "2025-11-25" { requested } else { PROTOCOL_VERSION }
    var capabilities: Map[Any] = {}
    capabilities["tools"] = {}
    var server_info: Map[Any] = {}
    server_info["name"] = "code-mode-fixture"
    server_info["version"] = "1.0.0"
    var result: Map[Any] = {}
    result["protocolVersion"] = negotiated
    result["capabilities"] = capabilities
    result["serverInfo"] = server_info
    result["instructions"] = "Filter tool data in the shell before returning to the model."
    var envelope: Map[Any] = {}
    envelope["jsonrpc"] = "2.0"
    envelope["id"] = id_value
    envelope["result"] = result
    send(envelope)?
    return Ok(())
  }
  if method == "notifications/initialized" {
    return Ok(())
  }
  if method == "tools/list" {
    var result: Map[Any] = {}
    result["tools"] = tools()
    var envelope: Map[Any] = {}
    envelope["jsonrpc"] = "2.0"
    envelope["id"] = id_value
    envelope["result"] = result
    send(envelope)?
    return Ok(())
  }
  if method == "tools/call" {
    let params = map_or_empty(get_any(message, "params"))
    let name = text_or(get_any(params, "name"), "")
    let args = map_or_empty(get_any(params, "arguments"))
    match call_tool(name, args, workspace) {
      Ok(text) => {
        var entry: Map[Any] = {}
        entry["method"] = "tools/call"
        entry["name"] = name
        entry["arguments"] = args
        entry["result_bytes"] = text.byte_len()
        record(log_path, entry)?
        var content: Map[Any] = {}
        content["type"] = "text"
        content["text"] = text
        var result: Map[Any] = {}
        result["content"] = [content]
        var envelope: Map[Any] = {}
        envelope["jsonrpc"] = "2.0"
        envelope["id"] = id_value
        envelope["result"] = result
        send(envelope)?
      }
      Err(failure) => {
        var entry: Map[Any] = {}
        entry["method"] = "tools/call"
        entry["name"] = name
        entry["arguments"] = args
        entry["error"] = failure.message
        record(log_path, entry)?
        var error_object: Map[Any] = {}
        error_object["code"] = -32603
        error_object["message"] = failure.message
        var envelope: Map[Any] = {}
        envelope["jsonrpc"] = "2.0"
        envelope["id"] = id_value
        envelope["error"] = error_object
        send(envelope)?
      }
    }
    return Ok(())
  }
  if has_id {
    var error_object: Map[Any] = {}
    error_object["code"] = -32601
    error_object["message"] = "Method not found"
    var envelope: Map[Any] = {}
    envelope["jsonrpc"] = "2.0"
    envelope["id"] = id_value
    envelope["error"] = error_object
    send(envelope)?
  }
  Ok(())
}

proc handle_line(line: Str, workspace: Path, log_path: Path?) -> Result[Unit, Error] {
  let decoded = json.decode(line)?
  let message = match decoded.require(Map[Any]) {
    Ok(table) => table
    Err(_) => { return Err(fail("invalid JSON-RPC message")) }
  }
  handle(message, workspace, log_path)
}

proc main() -> Result[Int, Error] {
  let workspace_text = env.get("FX_FIXTURE_WORKSPACE") ?? fs.cwd()?.display() ?? "."
  let workspace = match Path(workspace_text).resolve() {
    Ok(located) => located
    Err(_) => Path(workspace_text)
  }
  let log_text = env.get("FX_FIXTURE_MCP_LOG") ?? ""
  let log_path: Path? = if log_text == "" { null } else { Path(log_text) }
  var buffer = ""
  loop {
    let ready = unix.poll_fds([{fd: 0, events: ["readable"]}], timeout: 100ms) ?? []
    var readable = false
    for event in ready {
      if "readable" in event.events or "hangup" in event.events or "error" in event.events or "invalid" in event.events {
        readable = true
      }
    }
    if !readable {
      continue
    }
    let chunk = match io.stdin_read(65536) {
      Ok(data) => data
      Err(_) => bytes.from_text("")
    }
    if chunk.len() == 0 {
      break
    }
    buffer += chunk.decode_lossy()
    var continuing = true
    while continuing {
      if let at = buffer.find("\n") {
        let raw = buffer[0..at]
        buffer = buffer[at + 1..]
        var line = raw
        while line.ends_with("\r") {
          line = line[..line.count_chars() - 1]
        }
        if line != "" {
          handle_line(line, workspace, log_path)?
        }
      } else {
        continuing = false
      }
    }
  }
  Ok(0)
}

match main() {
  Ok(code) => exit code
  Err(failure) => {
    eprint f"fx_mcp_fixture: {failure.message}"
    exit 1
  }
}
