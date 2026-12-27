##! Test helper processes for agent mail seams that need a live server.

use mail_lib
use mail_store
use mail_client
use mail_hub
use mail_json

type FakeConn = {id: Int, handle: TcpConnection, buffer: Bytes, action: Map[Any], complete: Bool, handled: Bool, closed: Bool}

proc arg_text(index: Int) -> Str {
  if index < args.len() {
    return args[index]
  }
  ""
}

proc parse_int_arg(text: Str) -> Int {
  match text.parse_int() {
    Ok(value) => value
    Err(_) => 0
  }
}

proc append_line(path: Path, line: Str) -> Result[Unit, Error] {
  var previous = ""
  match path.exists() {
    Ok(found) => {
      if found {
        previous = path.read_text()?
      }
    }
    Err(_) => {}
  }
  let staged = Path(f"{path}.part")
  staged.write(previous + line)?
  staged.rename(to: path, overwrite: true)?
  Ok()
}

proc header_end(buffer: Bytes) -> Int? {
  if let at = buffer.find(bytes.from_text("\r\n\r\n")) {
    return at + 4
  }
  if let at = buffer.find(bytes.from_text("\n\n")) {
    return at + 2
  }
  null
}

proc request_complete(buffer: Bytes) -> Bool {
  let end = match header_end(buffer) {
    null => { return false }
    value => value ?? 0
  }
  var head_text = ""
  match buffer.slice(0, end).utf8() {
    Ok(text) => { head_text = text }
    Err(_) => { return true }
  }
  var lines: List[Str] = []
  if "\r\n" in head_text {
    lines = head_text.split("\r\n")
  } else {
    lines = head_text.split("\n")
  }
  if lines.len() == 0 {
    return true
  }
  let parts = lines[0].split(" ")
  let method = if parts.len() > 0 { parts[0] } else { "" }
  var length = 0
  var index = 1
  while index < lines.len() {
    let line = lines[index]
    index += 1
    if let colon = line.find(":") {
      let name = line[0..colon].trim().lower()
      let value = line[colon + 1..].trim()
      if name == "content-length" {
        match value.parse_int() {
          Ok(parsed) => { length = parsed }
          Err(_) => {}
        }
      }
    }
  }
  if method == "POST" {
    return buffer.len() >= end + length
  }
  true
}

proc action_field(action: Map[Any], key: Str, fallback: Any) -> Any {
  mail_lib.field_or(action, key, fallback)
}

proc action_text(action: Map[Any], key: Str, fallback: Str) -> Str {
  let value = action_field(action, key, fallback)
  if value is Str {
    match value.require(Str) {
      Ok(text) => return text
      Err(_) => {}
    }
  }
  fallback
}

proc action_code(action: Map[Any], fallback: Int) -> Int {
  let value = action_field(action, "status", fallback)
  if value is Int {
    match value.require(Int) {
      Ok(code) => return code
      Err(_) => {}
    }
  }
  fallback
}

proc fake_server() -> Result[Int, Error] {
  let port_file = Path(arg_text(1))
  let log_file = Path(arg_text(2))
  let script_file = Path(arg_text(3))
  let parsed = mail_lib.decode_json_text(script_file.read_text()?)?
  let actions = mail_lib.as_list(parsed)?
  let _ = unix.signal_setup(["INT", "TERM", "HUP", "QUIT"])?
  let listener = net.listen("127.0.0.1", 0)?
  defer { let _ = listener.close() }
  log_file.write("")?
  port_file.write(f"{listener.port}\n")?
  var active: List[FakeConn] = []
  var next_id = 1
  var action_index = 0
  loop {
    let signals = unix.take_signals()?
    if signals.len() > 0 {
      return Ok(0)
    }
    match listener.accept(timeout: time.millis(2)) {
      Ok(handle) => {
        var action: Map[Any] = {}
        if action_index < actions.len() {
          let item = actions[action_index]
          match mail_lib.as_map(item) {
            Ok(table) => { action = table }
            Err(_) => {}
          }
        }
        action_index += 1
        append_line(log_file, "accept\n")?
        active = active.push(FakeConn(id: next_id, handle: handle, buffer: bytes.from_text(""), action: action, complete: false, handled: false, closed: false))
        next_id += 1
      }
      Err(failure) => {
        if failure is NetError.Timeout {
        } else {
          return Err(failure)
        }
      }
    }
    var index = 0
    while index < active.len() {
      if !active[index].complete and !active[index].closed {
        match active[index].handle.recv(65536, timeout: time.millis(0)) {
          Ok(chunk) => {
            if chunk.len() == 0 {
              active[index].closed = true
            } else {
              active[index].buffer = bytes.concat([active[index].buffer, chunk])
              if request_complete(active[index].buffer) {
                active[index].complete = true
              }
            }
          }
          Err(failure) => {
            if failure is NetError.Timeout {
            } else {
              active[index].closed = true
            }
          }
        }
      }
      if active[index].complete and !active[index].handled and !active[index].closed {
        active[index].handled = true
        let mode = action_text(active[index].action, "mode", "close")
        if mode == "hang" {
          append_line(log_file, "hang\n")?
        } else if mode == "close" {
          append_line(log_file, "close\n")?
          let _ = active[index].handle.close()
          active[index].closed = true
        } else {
          let status = if mode == "503" { 503 } else { action_code(active[index].action, 200) }
          let reason = if status == 503 { "Service Unavailable" } else if status == 200 { "OK" } else { "Bad Request" }
          let body = if mode == "503" {
            action_text(active[index].action, "body", r"""{"error":"busy"}""")
          } else {
            action_text(active[index].action, "body", r"""{"result":[]}""")
          }
          let body_bytes = bytes.from_text(body)
          let head = f"HTTP/1.1 {status} {reason}\r\nContent-Type: application/json\r\nContent-Length: {body_bytes.len()}\r\nConnection: close\r\n\r\n"
          let packet = bytes.concat([bytes.from_text(head), body_bytes])
          let _ = active[index].handle.send(packet, timeout: time.seconds(5))
          let _ = active[index].handle.close()
          append_line(log_file, f"reply {status}\n")?
          active[index].closed = true
        }
      }
      index += 1
    }
    var kept: List[FakeConn] = []
    for item in active {
      if !item.closed {
        kept = kept.push(item)
      }
    }
    active = kept
  }
  Ok(0)
}

proc store_churn() -> Result[Int, Error] {
  let root = Path(arg_text(1))
  let count = parse_int_arg(arg_text(2))
  let store = mail_store.store_open(root)?
  let raw = mail_lib.decode_json_text(r"""{"op":"pending","identity":"host/recipient"}""")?
  let data = mail_lib.as_map(raw)?
  match mail_store.store_read_churn(store, "host", data, count) {
    Ok(_) => print "ok"
    Err(failure) => print f"error:{failure.message}"
  }
  Ok(0)
}

proc client_probe() -> Result[Int, Error] {
  let url = arg_text(1)
  let token = arg_text(2)
  let op = arg_text(3)
  let timeout_ms = parse_int_arg(arg_text(4))
  let fields_raw = mail_lib.decode_json_text(arg_text(5))?
  let pairs = mail_lib.as_list(fields_raw)?
  var fields: List[mail_lib.Field] = []
  for pair in pairs {
    let items = mail_lib.as_list(pair)?
    if items.len() >= 2 {
      let key = mail_lib.as_string(items[0], "field")?
      fields = fields.push(mail_lib.Field(key: key, value: items[1]))
    }
  }
  let client = mail_lib.Client(host: "host", token: token, url: url, identity: "host/session")
  var response: Map[Any] = {}
  match mail_client.client_call_timeout(client, op, fields, time.millis(timeout_ms)) {
    Ok(result) => {
      response["ok"] = true
      response["result"] = result
    }
    Err(failure) => {
      response["ok"] = false
      response["error"] = f"{failure.message}"
    }
  }
  print (mail_json.compact(response)?)
  Ok(0)
}

proc serve_delayed_hub() -> Result[Int, Error] {
  let state = Path(arg_text(1))
  let host = arg_text(2)
  let port = parse_int_arg(arg_text(3))
  let delay_ms = parse_int_arg(arg_text(4))
  let _ = unix.signal_setup(["INT", "TERM", "HUP", "QUIT"])?
  match mail_hub.serve_hub(host, port, state, delay_ms) {
    Ok(_) => Ok(0)
    Err(failure) => Err(failure)
  }
}

proc main() -> Result[Int, Error] {
  let command = arg_text(0)
  if command == "fake-server" {
    return fake_server()
  }
  if command == "store-churn" {
    return store_churn()
  }
  if command == "client-probe" {
    return client_probe()
  }
  if command == "serve-delayed-hub" {
    return serve_delayed_hub()
  }
  Err(mail_lib.MailError.Invalid(f"unknown helper command: {command}"))
}

match main() {
  Ok(code) => exit code
  Err(failure) => {
    let _ = io.write_stderr(f"mail-test-helper: {failure.message}\n")
    exit 1
  }
}
