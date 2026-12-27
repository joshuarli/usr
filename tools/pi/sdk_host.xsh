##! Client for sdk-host.mjs, which holds one Pi SDK session, and the scripted loopback model that a fixture session talks to.

## Why the host, its session or the scripted model failed.
export error HostError = Exited | Refused | Expired | Unplanned

## A running host: its process, the two FIFO descriptors and the scripted model's listener.
export type Host = {child: ProcessHandle, input: Int, output: Int, listener: TcpListener, log: Path}

## One tool call that the scripted model asks for.
export type Call = {name: Str, args: Any}

## One answer of the scripted model: tool calls, or the text that ends the turn when there are none.
export type Step = {calls: List[Call], text: Str}

## What one request to the host did: its result, the milliseconds it took inside the host, the session's events and the bodies the model received.
export type Turn = {result: Any, ms: Float, events: List[Any], requests: List[Any]}

type Opened = {ready: Int}
type Reply = {id: Int?, result: Any?, ms: Float?, error: Str?, event: Str?}
## One model request waiting on the scripted listener: its connection and decoded body.
export type Request = {conn: TcpConnection, body: Any}
type Body = {model: Str}

const PROTOCOL = 1
const CHUNK = 65536
const TURN = 2ms
const SECOND = 1000000000

## Parses the JSON lines that the host has written so far; an empty list means none is waiting.
export proc arrived(host: Host) -> Result[List[Any], Error] {
  var chunks: List[Bytes] = []
  while true {
    let whole = chunks.len() == 0 or chunks[chunks.len() - 1].ends_with(b"\n")
    let ready = unix.poll_fds([{fd: host.output, events: ["readable"]}], timeout: if whole { 0ms } else { 10s })?
    if ready == [] and whole { break }
    if ready == [] or "readable" not in ready[0].events { return Err(HostError.Exited(f"the Pi SDK host ended: {host.log.read_text()?.trim()}")) }
    let chunk = unix.read_fd(host.output, CHUNK)?
    if chunk.is_empty() { return Err(HostError.Exited(f"the Pi SDK host ended: {host.log.read_text()?.trim()}")) }
    chunks += [chunk]
  }
  Ok([json.decode(line)? for line in bytes.concat(chunks).utf8()?.lines()])
}

## Writes one request to the host.
export proc send(host: Host, id: Int, op: Str, fields: Map[Any]) -> Result[Unit, Error] {
  var request = fields
  request["id"] = id
  request["op"] = op
  unix.write_all_fd(host.input, bytes.from_text(json.encode(request)? + "\n"))
}

## Starts the host for a runtime directory, its FIFOs and log in dir, with overlay added to the environment. With offline it and its Node children reach only loopback addresses. The names in drop are removed from the inherited environment, and with clean none of it is inherited.
export proc start(root: Path, runtime: Path, dir: Path, overlay: Map[Str], offline: Bool = true, drop: List[Str] = [], clean: Bool = false) -> Result[Host, Error] {
  let requests = dir / "host.in"
  let replies = dir / "host.out"
  fs.mkfifo(requests, 0o600)?
  fs.mkfifo(replies, 0o600)?
  let output = unix.open_fd(replies, nonblock: true)?
  # Opening a FIFO waits for its other end, so this reader stays until the child holds its own.
  let reader = unix.open_fd(requests, nonblock: true)?
  defer { unix.close_fd(reader)? }
  let input = unix.open_fd(requests, write: true)?
  var variables: Map[Bytes] = {}
  if !clean and drop.len() > 0 {
    for entry in env.entries()? {
      let name = entry.name.utf8()?
      if name not in drop { variables[name] = entry.value }
    }
  }
  for {key, value} in overlay { variables[key] = bytes.from_text(value) }
  if offline { variables["NODE_OPTIONS"] = bytes.from_text(f"--import {root}/tools/pi/loopback-only.mjs") }
  let log = dir / "host.log"
  let child = spawn process.command_argv("node", ["node", f"{root}/tools/pi/sdk-host.mjs", runtime.display()],
                                         env: variables, stdin: requests, stdout: replies, stderr: log, env_clear: clean or drop.len() > 0)?
  let host = Host(child: child, input: input, output: output, listener: net.listen("127.0.0.1", 0)?, log: log)
  let limit = time.monotonic()? + 60 * SECOND
  while time.monotonic()? < limit {
    let lines = arrived(host)?
    if lines.len() > 0 {
      let protocol = lines[0].require(Opened)?.ready
      return Ok(host) when protocol == PROTOCOL
      return Err(HostError.Refused(f"the Pi SDK host speaks protocol {protocol}, not {PROTOCOL}"))
    }
    time.sleep(TURN)?
  }
  Err(HostError.Expired("the Pi SDK host did not start within 60 s"))
}

## Ends the host, which also closes a session that is still open, and waits for it.
export proc stop(host: Host) -> Result[Unit, Error] {
  send(host, 0, "quit", {})?
  unix.close_fd(host.input)?
  let ended = process.wait_timeout([host.child], 15s)?
  unix.close_fd(host.output)?
  host.listener.close()?
  if ended == null {
    host.child.cancel()?
    return Err(HostError.Expired("the Pi SDK host did not end within 15 s"))
  }
  Ok()
}

proc read_request(conn: TcpConnection) -> Result[Any, Error] {
  var head = b""
  while true {
    let ends = regex.find_bytes("\\r\\n\\r\\n", head)?
    if !ends.is_empty() {
      var length = 0
      for line in head[..ends[0].start].utf8()?.split("\r\n") {
        let lower = line.lower()
        if lower.starts_with("content-length:") { length = lower["content-length:".count_chars()..].trim().parse_int()? }
      }
      var parts = [head[ends[0].start + 4..]]
      var size = parts[0].len()
      while size < length {
        let more = conn.recv(CHUNK, timeout: 30s)?
        if more.is_empty() { return Err(HostError.Exited("a model request ended early")) }
        parts += [more]
        size += more.len()
      }
      return json.decode(bytes.concat(parts).utf8()?)
    }
    let more = conn.recv(CHUNK, timeout: 30s)?
    if more.is_empty() { return Err(HostError.Exited("a model request ended early")) }
    head = bytes.concat([head, more])
  }
  Err(HostError.Exited("a model request ended early"))
}

## Takes the model request that is waiting on the listener, or null when none arrives within 2 ms.
export proc asked(host: Host) -> Result[Request?, Error] {
  match host.listener.accept(timeout: TURN) {
    Ok(conn) => Ok(Request(conn: conn, body: read_request(conn)?))
    Err(NetError.Timeout {..}) => Ok(null)
    Err(other) => Err(other)
  }
}

pure chunk(model: Str, delta: Any, finish: Str?) -> Result[Str, Error] {
  let event = {id: "fixture", object: "chat.completion.chunk", created: 1, model: model, choices: [{index: 0, delta: delta, finish_reason: finish}]}
  Ok(f"data: {json.encode(event)?}\n\n")
}

## Streams step as the chat completion for request; the calls are named call_TURN, or call_TURN_INDEX when a step has several.
export proc answer(request: Request, step: Step, turn: Int) -> Result[Unit, Error] {
  let model = request.body.require(Body)?.model
  var asked: List[Any] = []
  for call in step.calls {
    let id = if step.calls.len() == 1 { f"call_{turn}" } else { f"call_{turn}_{asked.len()}" }
    asked += [{index: asked.len(), id: id, type: "function", function: {name: call.name, arguments: json.encode(call.args)?}}]
  }
  let said: Any = if asked.len() == 0 { {role: "assistant", content: step.text} } else { {role: "assistant", tool_calls: asked} }
  let finish = if asked.len() == 0 { "stop" } else { "tool_calls" }
  let body = bytes.from_text(chunk(model, said, null)? + chunk(model, {}, finish)? + "data: [DONE]\n\n")
  request.conn.send(bytes.from_text(f"HTTP/1.1 200 OK\r\ncontent-type: text/event-stream\r\ncontent-length: {body.len()}\r\nconnection: close\r\n\r\n"), timeout: 10s)?
  request.conn.send(body, timeout: 30s)?
  request.conn.close()?
  Ok()
}

## Sends text as a complete HTTP 200 response with content_type and closes the connection.
export proc respond(request: Request, content_type: Str, text: Str) -> Result[Unit, Error] {
  let body = bytes.from_text(text)
  request.conn.send(bytes.from_text(f"HTTP/1.1 200 OK\r\ncontent-type: {content_type}\r\ncontent-length: {body.len()}\r\nconnection: close\r\n\r\n"), timeout: 10s)?
  request.conn.send(body, timeout: 30s)?
  request.conn.close()?
  Ok()
}

## Refuses a model request with status 500.
export proc refuse(request: Request) -> Result[Unit, Error] {
  request.conn.send(b"HTTP/1.1 500 Internal Server Error\r\ncontent-length: 0\r\nconnection: close\r\n\r\n", timeout: 10s)?
  request.conn.close()?
  Ok()
}

## Sends one request and answers the model from plan until the host replies. Fails when the host refuses, when the model is asked more than the plan holds or less, or after the given seconds.
export proc ask(host: Host, op: Str, fields: Map[Any] = {}, plan: List[Step] = [], seconds: Int = 120) -> Result[Turn, Error] {
  send(host, 1, op, fields)?
  let expires = time.monotonic()? + seconds * SECOND
  var events: List[Any] = []
  var requests: List[Any] = []
  while time.monotonic()? < expires {
    if let request = asked(host)? {
      requests += [request.body]
      if requests.len() > plan.len() {
        refuse(request)?
      } else {
        answer(request, plan[requests.len() - 1], requests.len())?
      }
    }
    for line in arrived(host)? {
      let reply = line.require(Reply)?
      if reply.event != null {
        events += [line]
        continue
      }
      if let refusal = reply.error { return Err(HostError.Refused(refusal)) }
      if requests.len() != plan.len() {
        return Err(HostError.Unplanned(f"the model was asked {requests.len()} times, the plan has {plan.len()} answers"))
      }
      return Ok(Turn(result: reply.result, ms: reply.ms ?? 0.0, events: events, requests: requests))
    }
  }
  Err(HostError.Expired(f"the Pi SDK host did not answer {op} within {seconds} s"))
}

## The models.json text that points the provider's models at the scripted model.
export proc models_json(host: Host, provider: Str, models: List[Str]) -> Result[Str, Error] {
  let entries = [{id: id, name: id, reasoning: false, contextWindow: 64000, maxTokens: 4096, input: ["text"]} for id in models]
  var providers: Map[Any] = {}
  providers[provider] = {baseUrl: f"http://127.0.0.1:{host.listener.port}/v1", api: "openai-completions", apiKey: "fixture-only", models: entries}
  json.encode({providers: providers})
}
