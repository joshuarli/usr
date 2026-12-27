##! Credential loading, enrollment, the HTTP client and hook delivery.

use mail_lib
use mail_json

proc empty_map() -> Map[Any] {
  var table: Map[Any] = {}
  table
}

proc strip_trailing_slashes(text: Str) -> Str {
  var out = text
  while out.ends_with("/") {
    out = out[0..out.count_chars() - 1]
  }
  out
}

## Load and validate the private host credential.
export proc load_config() -> Result[mail_lib.Config, Error] {
  let path = mail_lib.config_path()?
  let info = match fs.stat(path, follow_symlinks: true) {
    Ok(entry) => entry
    Err(failure) => {
      let code = failure.errno ?? 2
      return Err(mail_lib.MailError.HostIo(mail_lib.path_error_text(path, code)))
    }
  }
  let linked = match fs.stat(path, follow_symlinks: false) {
    Ok(entry) => entry
    Err(_) => { return Err(mail_lib.MailError.Invalid(f"insecure credential: {path.display()}")) }
  }
  let owner = unix.id()?.uid
  if linked.kind == "symlink" or info.kind != "file" or info.uid != owner or info.mode.bit_and(0o077) != 0 {
    return Err(mail_lib.MailError.Invalid(f"insecure credential: {path.display()}"))
  }
  let text = path.read_text()?
  let decoded = mail_lib.decode_json_text(text)?
  let table = mail_lib.as_map(decoded)?
  let host_value = mail_lib.required_field(table, "host")?
  if !(host_value is Str) {
    return Err(mail_lib.MailError.Invalid("invalid name"))
  }
  let host_text = match host_value.require(Str) {
    Ok(text) => text
    Err(_) => { return Err(mail_lib.MailError.Invalid("invalid name")) }
  }
  let host = mail_lib.validate_name(host_text)?
  let token_value = mail_lib.required_field(table, "token")?
  let token = mail_lib.as_string(token_value, "token")?
  let url_value = mail_lib.required_field(table, "url")?
  let url = mail_lib.as_string(url_value, "url")?
  Ok(mail_lib.Config(host: host, token: token, url: url))
}

## Enroll a host and write its private credential under the hub state root.
export proc enroll(state: Str, host_name: Str, url: Str) -> Result[Path, Error] {
  let root = Path(state)
  mail_lib.private_dir(root)?
  let host = mail_lib.validate_name(host_name)?
  mail_lib.validate_origin(url)?
  let lock = mail_lib.lock_exclusive(root / "lock")?
  defer { let _ = fs.unlock(lock) }
  let hosts_raw = mail_lib.read_json_file(root / "hosts.json", empty_map())?
  var hosts = mail_lib.as_map(hosts_raw)?
  if host in hosts {
    return Err(mail_lib.MailError.Invalid("host already enrolled"))
  }
  let token = mail_lib.token_urlsafe()?
  hosts[host] = token
  let path = root / "enrollments" / (host + ".json")
  var credential: Map[Any] = {}
  credential["host"] = host
  credential["token"] = token
  credential["url"] = strip_trailing_slashes(url)
  mail_lib.write_json_file(path, credential)?
  mail_lib.write_json_file(root / "hosts.json", hosts)?
  Ok(path)
}

## Build a client from the host credential and derived session identity.
export proc client_new() -> Result[mail_lib.Client, Error] {
  let config = load_config()?
  let session = mail_lib.session_name()?
  Ok(mail_lib.Client(host: config.host, token: config.token, url: config.url, identity: config.host + "/" + session))
}

proc socket_error_text(code: Int) -> Str {
  f"[Errno {code}] {mail_lib.os_error_message(code)}"
}

proc transport_reply(message: Str, retryable: Bool) -> mail_lib.HttpReply {
  mail_lib.HttpReply(kind: "transport", status: 0, body: bytes.from_text(""), message: message, retryable: retryable)
}

proc reply_of(status: Int, body: Bytes) -> mail_lib.HttpReply {
  mail_lib.HttpReply(kind: "response", status: status, body: body, message: "", retryable: false)
}

proc recv_timeout_failure() -> mail_lib.HttpReply {
  transport_reply("timed out", true)
}

proc recv_io_failure(failure: Error) -> mail_lib.HttpReply {
  if failure is NetError.Timeout {
    return recv_timeout_failure()
  }
  if let code = failure.errno {
    let retryable = code == 32 or code == 53 or code == 54 or code == 60 or code == 61 or code == 64 or code == 104 or code == 110 or code == 111
    transport_reply(socket_error_text(code), retryable)
  } else {
    transport_reply(f"{failure.message}", true)
  }
}

proc header_separator(data: Bytes) -> Int? {
  if let at = data.find(bytes.from_text("\r\n\r\n")) {
    return at + 4
  }
  if let at = data.find(bytes.from_text("\n\n")) {
    return at + 2
  }
  null
}

proc parse_hex(text: Str) -> Int? {
  var value = 0
  var index = 0
  let digits = "0123456789abcdef"
  let lower = text.lower()
  if lower == "" {
    return null
  }
  while index < lower.count_chars() {
    let ch = lower[index..index + 1]
    var found = -1
    var bit = 0
    while bit < 16 {
      if digits[bit..bit + 1] == ch {
        found = bit
      }
      bit += 1
    }
    if found < 0 {
      return null
    }
    value = value * 16 + found
    index += 1
  }
  value
}

proc read_reply(conn: TcpConnection, timeout: Duration) -> Result[mail_lib.HttpReply, Error] {
  var buffer = bytes.from_text("")
  var header_end: Int? = null
  while header_end == null {
    match conn.recv(65536, timeout: timeout) {
      Ok(chunk) => {
        if chunk.len() == 0 {
          if buffer.len() == 0 {
            return Ok(transport_reply("Remote end closed connection without response", true))
          }
          return Ok(transport_reply("Remote end closed connection without response", true))
        }
        buffer = bytes.concat([buffer, chunk])
        header_end = header_separator(buffer)
      }
      Err(failure) => {
        if failure is NetError.Timeout {
          return Ok(recv_timeout_failure())
        }
        return Ok(recv_io_failure(failure))
      }
    }
  }
  let end = header_end ?? 0
  let head_bytes = buffer.slice(0, end)
  let head_text = head_bytes.utf8()?
  var lines: List[Str] = []
  if "\r\n" in head_text {
    lines = head_text.split("\r\n")
  } else {
    lines = head_text.split("\n")
  }
  if lines.len() == 0 {
    return Err(mail_lib.MailError.HostIo("invalid HTTP response"))
  }
  let status_parts = lines[0].split(" ")
  if status_parts.len() < 2 {
    return Err(mail_lib.MailError.HostIo("invalid HTTP response"))
  }
  let status = status_parts[1].parse_int()?
  var content_length: Int? = null
  var chunked = false
  var index = 1
  while index < lines.len() {
    let line = lines[index]
    index += 1
    if line == "" {
      continue
    }
    if let colon = line.find(":") {
      let name = line[0..colon].trim().lower()
      let value = line[colon + 1..].trim()
      if name == "content-length" and content_length == null {
        content_length = value.parse_int()?
      } else if name == "transfer-encoding" {
        chunked = value.lower() == "chunked"
      }
    }
  }
  var rest = buffer.slice(end)
  if status == 204 or status == 304 {
    return Ok(reply_of(status, bytes.from_text("")))
  }
  if chunked {
    var chunks: List[Bytes] = []
    loop {
      var line_end: Int? = null
      while line_end == null {
        if let at = rest.find(bytes.from_text("\r\n")) {
          line_end = at
          break
        }
        match conn.recv(65536, timeout: timeout) {
          Ok(chunk) => {
            if chunk.len() == 0 {
              return Ok(transport_reply("Remote end closed connection without response", true))
            }
            rest = bytes.concat([rest, chunk])
          }
          Err(failure) => {
            if failure is NetError.Timeout {
              return Ok(recv_timeout_failure())
            }
            return Ok(recv_io_failure(failure))
          }
        }
      }
      let at = line_end ?? 0
      let line_text = rest.slice(0, at).utf8()?
      let size_text = line_text.split(";")[0].trim()
      let size = parse_hex(size_text)
      if size == null {
        return Err(mail_lib.MailError.HostIo("invalid HTTP chunk"))
      }
      let amount = size ?? 0
      rest = rest.slice(at + 2)
      if amount == 0 {
        var done = false
        while !done {
          var trail_end: Int? = null
          while trail_end == null {
            if let found = rest.find(bytes.from_text("\r\n")) {
              trail_end = found
              break
            }
            match conn.recv(65536, timeout: timeout) {
              Ok(chunk) => {
                if chunk.len() == 0 {
                  return Ok(reply_of(status, bytes.concat(chunks)))
                }
                rest = bytes.concat([rest, chunk])
              }
              Err(failure) => {
                if failure is NetError.Timeout {
                  return Ok(recv_timeout_failure())
                }
                return Ok(recv_io_failure(failure))
              }
            }
          }
          let trail_at = trail_end ?? 0
          if trail_at == 0 {
            done = true
          } else {
            rest = rest.slice(trail_at + 2)
          }
        }
        return Ok(reply_of(status, bytes.concat(chunks)))
      }
      while rest.len() < amount + 2 {
        match conn.recv(65536, timeout: timeout) {
          Ok(chunk) => {
            if chunk.len() == 0 {
              return Ok(transport_reply("Remote end closed connection without response", true))
            }
            rest = bytes.concat([rest, chunk])
          }
          Err(failure) => {
            if failure is NetError.Timeout {
              return Ok(recv_timeout_failure())
            }
            return Ok(recv_io_failure(failure))
          }
        }
      }
      chunks = chunks.push(rest.slice(0, amount))
      rest = rest.slice(amount + 2)
    }
  }
  if content_length != null {
    let length = content_length ?? 0
    while rest.len() < length {
      match conn.recv(65536, timeout: timeout) {
        Ok(chunk) => {
          if chunk.len() == 0 {
            return Ok(transport_reply("Remote end closed connection without response", true))
          }
          rest = bytes.concat([rest, chunk])
        }
        Err(failure) => {
          if failure is NetError.Timeout {
            return Ok(recv_timeout_failure())
          }
          return Ok(recv_io_failure(failure))
        }
      }
    }
    return Ok(reply_of(status, rest.slice(0, length)))
  }
  var body_chunks: List[Bytes] = [rest]
  loop {
    match conn.recv(65536, timeout: timeout) {
      Ok(chunk) => {
        if chunk.len() == 0 {
          break
        }
        body_chunks = body_chunks.push(chunk)
      }
      Err(failure) => {
        if failure is NetError.Timeout {
          return Ok(recv_timeout_failure())
        }
        return Ok(recv_io_failure(failure))
      }
    }
  }
  Ok(reply_of(status, bytes.concat(body_chunks)))
}

proc http_attempt(client: mail_lib.Client, method: Str, target: Str, body: Bytes?, timeout: Duration) -> Result[mail_lib.HttpReply, Error] {
  let endpoint = mail_lib.parse_endpoint(client.url)?
  let connection = match net.connect(endpoint.host, endpoint.port, timeout: timeout) {
    Ok(conn) => conn
    Err(failure) => {
      if failure is NetError.ConnectTimeout or failure is NetError.Timeout {
        return Ok(transport_reply("<urlopen error timed out>", true))
      }
      if let code = failure.errno {
        return Ok(transport_reply(f"<urlopen error {socket_error_text(code)}>", true))
      }
      return Ok(transport_reply(f"<urlopen error {failure.message}>", true))
    }
  }
  defer { let _ = connection.close() }
  var host_header = endpoint.host
  if ":" in endpoint.host {
    host_header = "[" + endpoint.host + "]"
  }
  let default_port = if endpoint.scheme == "https" { 443 } else { 80 }
  if endpoint.port != default_port {
    host_header += f":{endpoint.port}"
  }
  let path = endpoint.base_path + target
  var head = f"{method} {path} HTTP/1.1\r\n"
  head += f"Host: {host_header}\r\n"
  head += "Accept-Encoding: identity\r\n"
  head += "Content-Type: application/json\r\n"
  head += f"Authorization: Bearer {client.token}\r\n"
  head += "Connection: close\r\n"
  var payload = bytes.from_text(head)
  if let data = body {
    let body_bytes = data ?? bytes.from_text("")
    head += f"Content-Length: {body_bytes.len()}\r\n\r\n"
    payload = bytes.concat([bytes.from_text(head), body_bytes])
  } else {
    head += "\r\n"
    payload = bytes.from_text(head)
  }
  match connection.send(payload, timeout: timeout) {
    Ok(_) => {}
    Err(failure) => {
      if failure is NetError.Timeout {
        return Ok(transport_reply("<urlopen error timed out>", true))
      }
      if let code = failure.errno {
        return Ok(transport_reply(f"<urlopen error {socket_error_text(code)}>", true))
      }
      return Ok(transport_reply(f"<urlopen error {failure.message}>", true))
    }
  }
  read_reply(connection, timeout)
}

proc spaced_scalar(value: Any) -> Result[Str, Error] {
  if value is Str {
    match value.require(Str) {
      Ok(text) => { return Ok(mail_json.string(text)) }
      Err(_) => {}
    }
  }
  mail_json.spaced(value)
}

proc client_execute(client: mail_lib.Client, method: Str, target: Str, body: Bytes?, is_read: Bool, timeout: Duration) -> Result[Any, Error] {
  let attempts = if is_read { 2 } else { 1 }
  var attempt = 0
  while attempt < attempts {
    let reply = http_attempt(client, method, target, body, timeout)?
    if reply.kind == "transport" {
      if is_read and attempt == 0 and reply.retryable {
        attempt += 1
        continue
      }
      return Err(mail_lib.MailError.HostIo(reply.message))
    }
    if reply.status >= 200 and reply.status < 300 {
      let text = reply.body.utf8()?
      let decoded = mail_lib.decode_json_text(text)?
      let table = mail_lib.as_map(decoded)?
      let result = mail_lib.required_field(table, "result")?
      return Ok(result)
    }
    if reply.status == 503 and is_read and attempt == 0 {
      attempt += 1
      continue
    }
    let text = reply.body.utf8()?
    let decoded = mail_lib.decode_json_text(text)?
    let table = mail_lib.as_map(decoded)?
    let error_value = mail_lib.required_field(table, "error")?
    let message = if error_value is Str {
      match error_value.require(Str) {
        Ok(found) => found
        Err(_) => ""
      }
    } else {
      mail_lib.python_str(error_value)
    }
    return Err(mail_lib.MailError.Invalid(message))
  }
  Err(mail_lib.MailError.HostIo("request failed"))
}

proc pending_is_read(fields: List[mail_lib.Field]) -> Bool {
  for field in fields {
    if field.key == "ack" {
      return !mail_lib.python_truthy(field.value)
    }
  }
  true
}

## Issue a pending read or acknowledgement over HTTP with an explicit timeout.
export proc client_pending_timeout(client: mail_lib.Client, fields: List[mail_lib.Field], timeout: Duration) -> Result[Any, Error] {
  var query: List[mail_lib.Field] = [mail_lib.Field(key: "identity", value: client.identity)]
  for field in fields {
    if field.key == "ack" {
      let lowered = mail_lib.python_str(field.value).lower()
      query = query.push(mail_lib.Field(key: field.key, value: lowered))
    } else {
      query = query.push(field)
    }
  }
  let target = "/pending?" + mail_lib.urlencode_fields(query)
  let is_read = pending_is_read(fields)
  client_execute(client, "GET", target, null, is_read, timeout)
}

## Issue one pending request with the default client timeout.
export proc client_pending(client: mail_lib.Client, fields: List[mail_lib.Field]) -> Result[Any, Error] {
  client_pending_timeout(client, fields, time.seconds(30))
}

## Issue one command request with an explicit timeout.
export proc client_call_timeout(client: mail_lib.Client, op: Str, fields: List[mail_lib.Field], timeout: Duration) -> Result[Any, Error] {
  if op == "pending" {
    return client_pending_timeout(client, fields, timeout)
  }
  var body = "{" + mail_json.string("op") + ": " + mail_json.string(op) + ", " + mail_json.string("identity") + ": " + mail_json.string(client.identity)
  for field in fields {
    body += ", " + mail_json.string(field.key) + ": " + spaced_scalar(field.value)?
  }
  body += "}"
  let is_read = op == "list" or op == "whoami" or op == "open_asks"
  client_execute(client, "POST", "/command", bytes.from_text(body), is_read, timeout)
}

## Issue one command request with the default client timeout.
export proc client_call(client: mail_lib.Client, op: Str, fields: List[mail_lib.Field]) -> Result[Any, Error] {
  client_call_timeout(client, op, fields, time.seconds(30))
}

## Run one Claude hook event against the hub.
export proc hook_event(client: mail_lib.Client, event: Str) -> Result[Unit, Error] {
  if event == "Stop" {
    let asks_raw = client_call(client, "open_asks", [])?
    let asks = mail_lib.as_list(asks_raw)?
    if asks.len() == 0 {
      return Ok()
    }
    var lines: List[Str] = []
    for item in asks {
      let ask = mail_lib.as_map(item)?
      let id = mail_lib.string_field(ask, "id")?
      let from = mail_lib.string_field(ask, "from")?
      let text = mail_lib.string_field(ask, "text")?
      lines = lines.push(id + " from " + from + ": " + text)
    }
    let reason = "Unanswered asks:\n" + lines.join(separator: "\n")
    let line = "{" + mail_json.string("decision") + ": " + mail_json.string("block") + ", " + mail_json.string("reason") + ": " + mail_json.string(reason) + "}"
    io.write_stdout(line + "\n")?
    return Ok()
  }
  let state = mail_lib.client_state()?
  mail_lib.private_dir(state)?
  let key = mail_lib.digest_hex(client.identity)
  let lock = mail_lib.lock_exclusive(state / (key + ".lock"))?
  defer { let _ = fs.unlock(lock) }
  let cursor = state / (key + ".json")
  let after = mail_lib.read_json_file(cursor, 0)?
  let messages_raw = client_pending(client, [mail_lib.Field(key: "after", value: after)])?
  let messages = mail_lib.as_list(messages_raw)?
  if messages.len() == 0 {
    return Ok()
  }
  var lines: List[Str] = []
  for item in messages {
    let message = mail_lib.as_map(item)?
    let kind = mail_lib.string_field(message, "type")?
    let from = mail_lib.string_field(message, "from")?
    let id = mail_lib.string_field(message, "id")?
    let text = mail_lib.string_field(message, "text")?
    lines = lines.push(kind + " from " + from + " [" + id + "]: " + text)
  }
  let context = lines.join(separator: "\n")
  let line = "{" + mail_json.string("hookSpecificOutput") + ": {" + mail_json.string("hookEventName") + ": " + mail_json.string(event) + ", " + mail_json.string("additionalContext") + ": " + mail_json.string(context) + "}}"
  io.write_stdout(line + "\n")?
  io.flush_stdout()?
  let last_item = messages[messages.len() - 1]
  let last = mail_lib.as_map(last_item)?
  let sequence = mail_lib.required_field(last, "sequence")?
  mail_lib.write_json_file(cursor, sequence)?
  Ok()
}
