##! HTTP/1.1 hub server with snapshot reads and a serialized async writer.

use mail_lib
use mail_store
use mail_json

type HttpConnection = {id: Int, handle: TcpConnection, buffer: Bytes, last_active: Float, state: Str, close_after: Bool}

type ParseResult = {state: Str, method: Str, target: Str, version: Str, headers: Map[Str, Str], body: Bytes, consumed: Int}

type WriteJob = {conn_id: Int, host: Str, data: Map[Any]}

type WorkerReply = {ok: Bool, result: Any, error_kind: Str, error_message: Str, roster: Map[Str, Float], roster_saved: Bool}

const MAX_QUEUED_WRITES = 128

proc empty_map() -> Map[Any] {
  var table: Map[Any] = {}
  table
}

proc empty_strings() -> Map[Str, Str] {
  var table: Map[Str, Str] = {}
  table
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

proc parse_int_decimal(text: Str) -> Int? {
  match text.parse_int() {
    Ok(value) => value
    Err(_) => null
  }
}

proc parse_request(buffer: Bytes) -> ParseResult {
  let missing = ParseResult(state: "more", method: "", target: "", version: "", headers: empty_strings(), body: bytes.from_text(""), consumed: 0)
  let broken = ParseResult(state: "bad", method: "", target: "", version: "", headers: empty_strings(), body: bytes.from_text(""), consumed: 0)
  let end = match header_end(buffer) {
    null => {
      if buffer.len() > 65536 {
        return broken
      }
      return missing
    }
    value => value ?? 0
  }
  let head_bytes = buffer.slice(0, length: end)
  let head_text = match head_bytes.utf8() {
    Ok(text) => text
    Err(_) => { return broken }
  }
  var lines: List[Str] = []
  if "\r\n" in head_text {
    lines = head_text.split("\r\n")
  } else {
    lines = head_text.split("\n")
  }
  if lines.len() == 0 {
    return broken
  }
  let request_parts = lines[0].split(" ")
  if request_parts.len() < 3 {
    return broken
  }
  let method = request_parts[0]
  let target = request_parts[1]
  let version = request_parts[2]
  var headers = empty_strings()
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
      if !(name in headers) {
        headers[name] = value
      }
    } else {
      return broken
    }
  }
  if method == "POST" {
    let length_raw = if "content-length" in headers {
      match headers.get("content-length") {
        Ok(value) => value
        Err(_) => "0"
      }
    } else {
      "0"
    }
    let length = parse_int_decimal(length_raw)
    if length == null {
      return ParseResult(state: "badpost", method: method, target: target, version: version, headers: headers, body: bytes.from_text(""), consumed: 0)
    }
    let amount = length ?? 0
    if amount <= 0 or amount > 1048576 {
      return ParseResult(state: "badpost", method: method, target: target, version: version, headers: headers, body: bytes.from_text(""), consumed: 0)
    }
    if buffer.len() < end + amount {
      return missing
    }
    let body = buffer.slice(end, length: amount)
    return ParseResult(state: "ready", method: method, target: target, version: version, headers: headers, body: body, consumed: end + amount)
  }
  ParseResult(state: "ready", method: method, target: target, version: version, headers: headers, body: bytes.from_text(""), consumed: end)
}

proc header_value(headers: Map[Str, Str], name: Str, fallback: Str) -> Str {
  if name in headers {
    match headers.get(name) {
      Ok(value) => return value
      Err(_) => {}
    }
  }
  fallback
}

proc request_close(headers: Map[Str, Str], version: Str) -> Bool {
  let connection = header_value(headers, "connection", "").lower()
  if version == "HTTP/1.0" {
    return !("keep-alive" in connection)
  }
  "close" in connection
}

proc status_reason(status: Int) -> Str {
  if status == 200 { return "OK" }
  if status == 400 { return "Bad Request" }
  if status == 401 { return "Unauthorized" }
  if status == 403 { return "Forbidden" }
  if status == 503 { return "Service Unavailable" }
  if status == 501 { return "Unsupported method" }
  "Internal Server Error"
}

proc send_reply(conn: HttpConnection, status: Int, payload: Any, close: Bool) -> Result[HttpConnection, Error] {
  let body = mail_json.compact(payload)?
  let body_bytes = bytes.from_text(body)
  let reason = status_reason(status)
  var head = f"HTTP/1.1 {status} {reason}\r\nContent-Type: application/json\r\nContent-Length: {body_bytes.len()}\r\n"
  if close {
    head += "Connection: close\r\n"
  }
  head += "\r\n"
  let packet = bytes.concat([bytes.from_text(head), body_bytes])
  match conn.handle.send(packet, timeout: time.seconds(10)) {
    Ok(_) => {
      if close {
        let _ = conn.handle.close()
        Ok(HttpConnection(id: conn.id, handle: conn.handle, buffer: conn.buffer, last_active: monotonic_seconds_ok(), state: "closed", close_after: false))
      } else {
        Ok(HttpConnection(id: conn.id, handle: conn.handle, buffer: conn.buffer, last_active: monotonic_seconds_ok(), state: "reading", close_after: false))
      }
    }
    Err(_) => {
      let _ = conn.handle.close()
      Ok(HttpConnection(id: conn.id, handle: conn.handle, buffer: conn.buffer, last_active: monotonic_seconds_ok(), state: "closed", close_after: false))
    }
  }
}

proc error_map(message: Str) -> Map[Any] {
  var payload: Map[Any] = {}
  payload["error"] = message
  payload
}

proc result_map(result: Any) -> Map[Any] {
  var payload: Map[Any] = {}
  payload["result"] = result
  payload
}

proc error_status(failure: Error) -> Int {
  if failure is mail_lib.MailError.Access {
    return 403
  }
  if failure is mail_lib.MailError.Conflict {
    return 503
  }
  if failure is mail_lib.MailError.Invalid or failure is mail_lib.MailError.MissingKey or failure is mail_lib.MailError.TypeMismatch {
    return 400
  }
  0
}

proc kind_status(kind: Str) -> Int {
  if kind == "access" { return 403 }
  if kind == "conflict" { return 503 }
  if kind == "invalid" or kind == "missing" or kind == "type" { return 400 }
  0
}

proc find_connection(conns: List[HttpConnection], id: Int) -> Int? {
  var index = 0
  while index < conns.len() {
    if conns[index].id == id {
      return index
    }
    index += 1
  }
  null
}

proc authenticate(root: Path, headers: Map[Str, Str]) -> Result[Str?, Error] {
  let token = header_value(headers, "authorization", "")
  let raw = mail_lib.read_json_file(root / "hosts.json", empty_map())?
  let hosts = mail_lib.as_map(raw)?
  for key in hosts.keys() {
    let name = mail_lib.as_string(key, "host")?
    let value = match hosts.get(key) {
      Ok(found) => found
      Err(_) => null
    }
    let secret = mail_lib.as_string(value, "token")?
    if mail_lib.constant_time_equal(token, "Bearer " + secret) {
      return Ok(name)
    }
  }
  Ok(null)
}

proc first_query_value(query: Map[Str, List[Str]], key: Str, fallback: Str) -> Str {
  if key in query {
    match query.get(key) {
      Ok(values) => {
        if values.len() > 0 {
          return values[0]
        }
      }
      Err(_) => {}
    }
  }
  fallback
}

proc spawn_worker(worker: Path, exe: Path, root: Path, host: Str, data: Map[Any], roster: Map[Str, Float], roster_due: Bool, delay_ms: Int, out: Path, err: Path) -> Result[ProcessHandle, Error] {
  var request: Map[Any] = {}
  request["root"] = root.display()
  request["host"] = host
  request["data"] = data
  request["roster"] = mail_store.roster_to_value(roster)
  request["roster_due"] = roster_due
  request["delay_ms"] = delay_ms
  let text = mail_json.compact(request)?
  spawn process.command_argv(exe, [exe.display(), worker.display()], stdin: bytes.from_text(text), stdout: out, stderr: err)?
}

proc parse_worker_reply(out: Path) -> Result[WorkerReply, Error] {
  if !(out.exists() ?? false) {
    return Err(mail_lib.MailError.HostIo("worker produced no output"))
  }
  let text = out.read_text()?
  let decoded = mail_lib.decode_json_text(text.trim())?
  let table = mail_lib.as_map(decoded)?
  let ok_value = mail_lib.required_field(table, "ok")?
  let ok = if ok_value is Bool {
    match ok_value.require(Bool) {
      Ok(flag) => flag
      Err(_) => false
    }
  } else {
    false
  }
  let result = mail_lib.field_or(table, "result", null)
  let error_kind = match mail_lib.field_or(table, "error_kind", "") {
    value => match mail_lib.as_string(value, "error_kind") {
      Ok(text) => text
      Err(_) => "hostio"
    }
  }
  let error_message = match mail_lib.field_or(table, "error_message", "") {
    value => match mail_lib.as_string(value, "error_message") {
      Ok(text) => text
      Err(_) => "worker failed"
    }
  }
  let roster = mail_store.roster_from_json_value(mail_lib.field_or(table, "roster", null))?
  let saved_value = mail_lib.field_or(table, "roster_saved", false)
  let saved = if saved_value is Bool {
    match saved_value.require(Bool) {
      Ok(flag) => flag
      Err(_) => false
    }
  } else {
    false
  }
  Ok(WorkerReply(ok: ok, result: result, error_kind: error_kind, error_message: error_message, roster: roster, roster_saved: saved))
}

## Serve the hub until a signal interrupts it.
export proc serve_hub(listen_host: Str, port: Int, root: Path, delay_ms: Int = 0) -> Result[Unit, Error] {
  var store = mail_store.store_open(root)?
  let listener = net.listen(listen_host, port)?
  defer { let _ = listener.close() }
  let exe = applet.current_exe()?
  let entry = process.script_path()?
  let worker = entry.resolve()?.parent() / "mail_worker.xsh"
  let scratch = fs.tempdir()?
  defer { let _ = scratch.close() }
  let scratch_base = scratch.host_path()?
  let worker_out = scratch_base / "worker.out"
  let worker_err = scratch_base / "worker.err"
  var conns: List[HttpConnection] = []
  var next_id = 1
  var writer_active = false
  var writer_handle: ProcessHandle? = null
  var writer_conn = -1
  var writer_close = false
  var roster_saved: Float? = null
  var queue: List[WriteJob] = []
  loop {
    let signals = unix.take_signals()?
    if signals.len() > 0 {
      if writer_active {
        if let held = writer_handle {
          let _ = held.cancel("TERM", 500ms)
        }
      }
      let _ = worker_out.remove(missing_ok: true)
      let _ = worker_err.remove(missing_ok: true)
      mail_lib.exit_interrupted(signals[0])
    }
    if writer_active {
      var finished = false
      if let held = writer_handle {
        match process.wait_timeout([held], time.millis(0)) {
          Ok(found) => {
            if found != null {
              finished = true
            }
          }
          Err(_) => { finished = true }
        }
      } else {
        finished = true
      }
      if finished {
        let reply_result = parse_worker_reply(worker_out)
        let _ = worker_out.remove(missing_ok: true)
        let _ = worker_err.remove(missing_ok: true)
        writer_active = false
        writer_handle = null
        match reply_result {
          Ok(reply) => {
            let merged = mail_store.merge_rosters(store.roster, reply.roster)
            var saved_at = roster_saved
            if reply.roster_saved {
              saved_at = monotonic_seconds_ok()
            }
            if reply.ok {
              store = mail_lib.Store(root: store.root, roster: merged, roster_saved: saved_at, generation: store.generation + 1, snapshots: null)
              roster_saved = saved_at
            } else {
              store = mail_lib.Store(root: store.root, roster: merged, roster_saved: saved_at, generation: store.generation, snapshots: store.snapshots)
              roster_saved = saved_at
            }
            if let index = find_connection(conns, writer_conn) {
              if conns[index].state != "closed" {
                if reply.ok {
                  let payload = result_map(reply.result)
                  match send_reply(conns[index], 200, payload, conns[index].close_after or writer_close) {
                    Ok(updated) => { conns[index] = updated }
                    Err(_) => { conns[index].state = "closed" }
                  }
                } else {
                  let status = kind_status(reply.error_kind)
                  if status > 0 {
                    let payload = error_map(reply.error_message)
                    match send_reply(conns[index], status, payload, conns[index].close_after or writer_close) {
                      Ok(updated) => { conns[index] = updated }
                      Err(_) => { conns[index].state = "closed" }
                    }
                  } else {
                    let _ = conns[index].handle.close()
                    conns[index].state = "closed"
                  }
                }
              }
            }
          }
          Err(_) => {
            if let index = find_connection(conns, writer_conn) {
              if conns[index].state != "closed" {
                let _ = conns[index].handle.close()
                conns[index].state = "closed"
              }
            }
          }
        }
        if queue.len() > 0 {
          let job = queue[0]
          var remaining: List[WriteJob] = []
          var qi = 1
          while qi < queue.len() {
            remaining = remaining.push(queue[qi])
            qi += 1
          }
          queue = remaining
          if store.snapshots == null {
            match mail_store.store_snapshot(root) {
              Ok(snapshot) => {
                store = mail_lib.Store(root: store.root, roster: store.roster, roster_saved: roster_saved, generation: store.generation, snapshots: snapshot)
              }
              Err(_) => {}
            }
          }
          let due = if roster_saved == null {
            true
          } else {
            monotonic_seconds_ok() - (roster_saved ?? 0.0) >= 60.0
          }
          match spawn_worker(worker, exe, root, job.host, job.data, store.roster, due, delay_ms, worker_out, worker_err) {
            Ok(child) => {
              writer_active = true
              writer_handle = child
              writer_conn = job.conn_id
              writer_close = false
              if let index = find_connection(conns, job.conn_id) {
                writer_close = conns[index].close_after
                conns[index].state = "waiting"
              }
            }
            Err(_) => {
              if let index = find_connection(conns, job.conn_id) {
                if conns[index].state != "closed" {
                  let _ = conns[index].handle.close()
                  conns[index].state = "closed"
                }
              }
            }
          }
        }
      }
    }
    var accepted = 0
    while accepted < 32 {
      let pause = if accepted == 0 { time.millis(1) } else { time.millis(0) }
      match listener.accept(timeout: pause) {
        Ok(handle) => {
          conns = conns.push(HttpConnection(id: next_id, handle: handle, buffer: bytes.from_text(""), last_active: monotonic_seconds_ok(), state: "reading", close_after: false))
          next_id += 1
          accepted += 1
        }
        Err(failure) => {
          if failure is NetError.Timeout {
            break
          }
          break
        }
      }
    }
    var index = 0
    while index < conns.len() {
      if conns[index].state == "reading" {
        let now = monotonic_seconds_ok()
        match conns[index].handle.recv(65536, timeout: time.millis(0)) {
          Ok(chunk) => {
            if chunk.len() == 0 {
              let _ = conns[index].handle.close()
              conns[index].state = "closed"
            } else {
              conns[index].buffer = bytes.concat([conns[index].buffer, chunk])
              conns[index].last_active = now
            }
          }
          Err(failure) => {
            if failure is NetError.Timeout {
            } else {
              let _ = conns[index].handle.close()
              conns[index].state = "closed"
            }
          }
        }
        if conns[index].state == "reading" and now - conns[index].last_active > 10.0 {
          let _ = conns[index].handle.close()
          conns[index].state = "closed"
        }
        if conns[index].state == "reading" {
          let parsed = parse_request(conns[index].buffer)
          if parsed.state == "bad" {
            let payload = error_map("invalid request")
            match send_reply(conns[index], 400, payload, true) {
              Ok(updated) => { conns[index] = updated }
              Err(_) => { conns[index].state = "closed" }
            }
          } else if parsed.state == "badpost" {
            let payload = error_map("invalid request")
            match send_reply(conns[index], 400, payload, true) {
              Ok(updated) => { conns[index] = updated }
              Err(_) => { conns[index].state = "closed" }
            }
          } else if parsed.state == "ready" {
            conns[index].buffer = conns[index].buffer.slice(parsed.consumed)
            let close_after = request_close(parsed.headers, parsed.version)
            conns[index].close_after = close_after
            if parsed.method == "GET" {
              var query_text = ""
              if let query_at = parsed.target.find("?") {
                query_text = parsed.target[query_at + 1..]
              }
              let query_result = mail_lib.parse_query(query_text)
              match query_result {
                Err(_) => {
                  let payload = error_map("invalid request")
                  match send_reply(conns[index], 400, payload, close_after) {
                    Ok(updated) => { conns[index] = updated }
                    Err(_) => { conns[index].state = "closed" }
                  }
                }
                Ok(query) => {
                  let identity = first_query_value(query, "identity", "")
                  var invalid_cursor = false
                  var after_value: Int? = null
                  if "after" in query {
                    let raw_after = first_query_value(query, "after", "")
                    let parsed_after = parse_int_decimal(raw_after)
                    if parsed_after == null {
                      invalid_cursor = true
                    } else {
                      after_value = parsed_after
                    }
                  }
                  if invalid_cursor {
                    let payload = error_map("invalid cursor")
                    match send_reply(conns[index], 400, payload, close_after) {
                      Ok(updated) => { conns[index] = updated }
                      Err(_) => { conns[index].state = "closed" }
                    }
                  } else {
                    var data = empty_map()
                    data["op"] = "pending"
                    data["identity"] = identity
                    if let value = after_value {
                      data["after"] = value
                    }
                    data["ack"] = first_query_value(query, "ack", "false") == "true"
                    match authenticate(root, parsed.headers) {
                      Err(failure) => {
                        let status = error_status(failure)
                        if status > 0 {
                          let payload = error_map(f"{failure.message}")
                          match send_reply(conns[index], status, payload, close_after) {
                            Ok(updated) => { conns[index] = updated }
                            Err(_) => { conns[index].state = "closed" }
                          }
                        } else {
                          let _ = conns[index].handle.close()
                          conns[index].state = "closed"
                        }
                      }
                      Ok(host_value) => {
                        if host_value == null {
                          let payload = error_map("unauthorized")
                          match send_reply(conns[index], 401, payload, close_after) {
                            Ok(updated) => { conns[index] = updated }
                            Err(_) => { conns[index].state = "closed" }
                          }
                        } else {
                          let host = host_value ?? ""
                          let ack_value = mail_lib.field_or(data, "ack", false)
                          let is_read = !mail_lib.python_truthy(ack_value)
                          if is_read {
                            match mail_store.store_read(store, host, data) {
                              Ok(outcome) => {
                                store = mail_store.store_with_roster(store, outcome.roster)
                                let payload = result_map(outcome.result)
                                match send_reply(conns[index], 200, payload, close_after) {
                                  Ok(updated) => { conns[index] = updated }
                                  Err(_) => { conns[index].state = "closed" }
                                }
                              }
                              Err(failure) => {
                                let status = error_status(failure)
                                if status > 0 {
                                  let payload = error_map(f"{failure.message}")
                                  match send_reply(conns[index], status, payload, close_after) {
                                    Ok(updated) => { conns[index] = updated }
                                    Err(_) => { conns[index].state = "closed" }
                                  }
                                } else {
                                  let _ = conns[index].handle.close()
                                  conns[index].state = "closed"
                                }
                              }
                            }
                          } else if writer_active {
                            if queue.len() >= MAX_QUEUED_WRITES {
                              let payload = error_map("busy")
                              match send_reply(conns[index], 503, payload, close_after) {
                                Ok(updated) => { conns[index] = updated }
                                Err(_) => { conns[index].state = "closed" }
                              }
                            } else {
                              queue = queue.push(WriteJob(conn_id: conns[index].id, host: host, data: data))
                              conns[index].state = "waiting"
                            }
                          } else {
                            if store.snapshots == null {
                              match mail_store.store_snapshot(root) {
                                Ok(snapshot) => {
                                  store = mail_lib.Store(root: store.root, roster: store.roster, roster_saved: roster_saved, generation: store.generation, snapshots: snapshot)
                                }
                                Err(_) => {}
                              }
                            }
                            let due = if roster_saved == null {
                              true
                            } else {
                              monotonic_seconds_ok() - (roster_saved ?? 0.0) >= 60.0
                            }
                            match spawn_worker(worker, exe, root, host, data, store.roster, due, delay_ms, worker_out, worker_err) {
                              Ok(child) => {
                                writer_active = true
                                writer_handle = child
                                writer_conn = conns[index].id
                                writer_close = close_after
                                conns[index].state = "waiting"
                              }
                              Err(_) => {
                                let _ = conns[index].handle.close()
                                conns[index].state = "closed"
                              }
                            }
                          }
                        }
                      }
                    }
                  }
                }
              }
            } else if parsed.method == "POST" {
              let body_text = match parsed.body.utf8() {
                Ok(text) => text
                Err(_) => {
                  let payload = error_map("invalid request")
                  match send_reply(conns[index], 400, payload, close_after) {
                    Ok(updated) => { conns[index] = updated }
                    Err(_) => { conns[index].state = "closed" }
                  }
                  index += 1
                  continue
                }
              }
              let decoded = match mail_lib.decode_json_text(body_text) {
                Ok(value) => value
                Err(_) => {
                  let payload = error_map("invalid request")
                  match send_reply(conns[index], 400, payload, close_after) {
                    Ok(updated) => { conns[index] = updated }
                    Err(_) => { conns[index].state = "closed" }
                  }
                  index += 1
                  continue
                }
              }
              let data = match mail_lib.as_map(decoded) {
                Ok(table) => table
                Err(_) => {
                  let payload = error_map("invalid request")
                  match send_reply(conns[index], 400, payload, close_after) {
                    Ok(updated) => { conns[index] = updated }
                    Err(_) => { conns[index].state = "closed" }
                  }
                  index += 1
                  continue
                }
              }
              match authenticate(root, parsed.headers) {
                Err(failure) => {
                  let status = error_status(failure)
                  if status > 0 {
                    let payload = error_map(f"{failure.message}")
                    match send_reply(conns[index], status, payload, close_after) {
                      Ok(updated) => { conns[index] = updated }
                      Err(_) => { conns[index].state = "closed" }
                    }
                  } else {
                    let _ = conns[index].handle.close()
                    conns[index].state = "closed"
                  }
                }
                Ok(host_value) => {
                  if host_value == null {
                    let payload = error_map("unauthorized")
                    match send_reply(conns[index], 401, payload, close_after) {
                      Ok(updated) => { conns[index] = updated }
                      Err(_) => { conns[index].state = "closed" }
                    }
                  } else {
                    let host = host_value ?? ""
                    let op_value = mail_lib.field_or(data, "op", null)
                    let op = if op_value is Str {
                      match op_value.require(Str) {
                        Ok(text) => text
                        Err(_) => ""
                      }
                    } else {
                      ""
                    }
                    let ack_value = mail_lib.field_or(data, "ack", null)
                    let is_read = op == "list" or op == "whoami" or op == "open_asks" or (op == "pending" and !mail_lib.python_truthy(ack_value))
                    if is_read {
                      match mail_store.store_read(store, host, data) {
                        Ok(outcome) => {
                          store = mail_store.store_with_roster(store, outcome.roster)
                          let payload = result_map(outcome.result)
                          match send_reply(conns[index], 200, payload, close_after) {
                            Ok(updated) => { conns[index] = updated }
                            Err(_) => { conns[index].state = "closed" }
                          }
                        }
                        Err(failure) => {
                          let status = error_status(failure)
                          if status > 0 {
                            let payload = error_map(f"{failure.message}")
                            match send_reply(conns[index], status, payload, close_after) {
                              Ok(updated) => { conns[index] = updated }
                              Err(_) => { conns[index].state = "closed" }
                            }
                          } else {
                            let _ = conns[index].handle.close()
                            conns[index].state = "closed"
                          }
                        }
                      }
                    } else if writer_active {
                      if queue.len() >= MAX_QUEUED_WRITES {
                        let payload = error_map("busy")
                        match send_reply(conns[index], 503, payload, close_after) {
                          Ok(updated) => { conns[index] = updated }
                          Err(_) => { conns[index].state = "closed" }
                        }
                      } else {
                        queue = queue.push(WriteJob(conn_id: conns[index].id, host: host, data: data))
                        conns[index].state = "waiting"
                      }
                    } else {
                      if store.snapshots == null {
                        match mail_store.store_snapshot(root) {
                          Ok(snapshot) => {
                            store = mail_lib.Store(root: store.root, roster: store.roster, roster_saved: roster_saved, generation: store.generation, snapshots: snapshot)
                          }
                          Err(_) => {}
                        }
                      }
                      let due = if roster_saved == null {
                        true
                      } else {
                        monotonic_seconds_ok() - (roster_saved ?? 0.0) >= 60.0
                      }
                      match spawn_worker(worker, exe, root, host, data, store.roster, due, delay_ms, worker_out, worker_err) {
                        Ok(child) => {
                          writer_active = true
                          writer_handle = child
                          writer_conn = conns[index].id
                          writer_close = close_after
                          conns[index].state = "waiting"
                        }
                        Err(_) => {
                          let _ = conns[index].handle.close()
                          conns[index].state = "closed"
                        }
                      }
                    }
                  }
                }
              }
            } else {
              let payload = error_map("unsupported method")
              match send_reply(conns[index], 501, payload, true) {
                Ok(updated) => { conns[index] = updated }
                Err(_) => { conns[index].state = "closed" }
              }
            }
          }
        }
      }
      index += 1
    }
    var kept: List[HttpConnection] = []
    for connection in conns {
      if connection.state != "closed" {
        kept = kept.push(connection)
      }
    }
    conns = kept
  }
  Ok()
}

proc monotonic_seconds_ok() -> Float {
  match time.monotonic() {
    Ok(nanos) => nanos.float() / 1000000000.0
    Err(_) => 0.0
  }
}
