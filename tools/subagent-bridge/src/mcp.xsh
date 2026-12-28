##! Serves the worker tools over MCP and each repository's owner endpoint. Every call runs in a process of its own, so it always uses the current source.
##!
##! One loop serves everything, so nothing in it may wait for another process, and a failure ends only the request it belongs to.

use bridge_access
use json_record as records
use owner_endpoint
use process_table
use provider_access
use xsh_program

error ServerError = Usage | Unavailable

# Who waits for the receipt of a command: a connection, by its number, and the request it made.
type Waiter = {peer: Int, id: Any}
type Run = {endpoint: owner_endpoint.Endpoint, command: owner_endpoint.Control, waiters: List[Waiter]}
# A request that needs a process. Its ID is JSON text, because XSH cannot hold every JSON value.
# The ID of a cancellation is that of the request it withdraws.
type Request = {id: Str?, method: Str, tool: Str, cwd: Str, line: Bytes}
type Preparation = {cwd: Str, requests: List[Request]}
enum Purpose { Reading(Request), Listing(Str), Preparing(Preparation), Tool(Str), Owner(Run) }
# Each lane has its own limits, so that waiting calls never delay or refuse a cancellation or an owner's command.
enum Lane { Calls, Cancels, Commands, Reads }
type Child = {output: List[Bytes], errors: Int, purpose: Purpose, lane: Lane}
type Peer = {number: Int, directory: Str, input: Bytes, output: Bytes, ended: Bool}
# The state directory of a repository a call named, while its .git is still the same file.
type Place = {directory: Str, device: Int, inode: Int, born: Int?}

const USAGE = "usage: subagent-bridge mcp [--repo <dir>]"
const PREFIX = "subagent-bridge: "
const UNKNOWN_TOOL = "Error: Unknown tool"
const MCP_LINE_LIMIT = 100000
const OWNER_LINE_LIMIT = 1000000
const CHUNK = 65536
const POLL_LIMIT = 64
# A pipe that poll calls writable takes this much without waiting.
const PIECE = 512
# With this much waiting for the client, the server reads no more of its requests.
const OUTPUT_LIMIT = 100000
# How long a server that was told to end waits for the client to read the last replies.
const LAST_REPLIES = 2000000000
const TURN = 20ms
const WAITING_LIMIT = 256
# A running call takes three descriptors: its two files and the process. With every lane full, this many connections leave about 20 of
# the 256 that macOS gives a process, for more repositories.
const PEER_LIMIT = 64
const FAILURE_TAIL = 2000
const WOULD_BLOCK = [11, 35]
const NEWLINE = b"\n"
const NUL = rx"\x00"
const SHUTTING_DOWN = "The server is shutting down"
const SCRATCH_NAME = rx"^subagent-bridge-([0-9]+)-[0-9a-f-]{36}-[0-9]+$"

let source = module.path() ?? p"mcp.xsh"
let root = source.parent().parent().parent().parent()

var owner_id = ""
var serial = 0
var input = b""
var input_open = true
# Replies that the client has not taken yet.
var output = b""
var leaving_at: Int? = null
var overlong = false
var stopping = false
var refusing = false
var endpoints: Map[owner_endpoint.Endpoint] = {}
var waiting: List[Request] = []
# What the client cancelled while a line was being read, because that line may hold the request.
var cancelled: List[Str] = []
var places: Map[Place] = {}
var children: Map[Child] = {}
var peers: Map[Peer] = {}

proc writable(fd: Int) -> Bool {
  (unix.poll_fds([Watch(fd:, events: ["writable"])], timeout: 0ms) ?? []) != []
}

# A client may close stderr, or never read it, and keep using the server. What does not fit is dropped.
proc complain(message: Str) {
  let text = bytes.from_text(PREFIX + message + "\n")
  var at = 0
  while at < text.len() and writable(2) {
    at += unix.write_fd(2, text[at..][..PIECE]) ?? { |_| return }
  }
}

# Without its client the server ends like after a signal, so running commands still get their receipts.
proc send(id: Str, member: Str, value: Str) -> Result[Unit, Error] {
  output = bytes.concat([output, bytes.from_text("{\"jsonrpc\":\"2.0\",\"id\":" + id + ",\"" + member + "\":" + value + "}\n")])
  flush_output()
}

# A client that is slow to read, or has stopped, must not hold up the owners' commands or a signal.
proc flush_output() -> Result[Unit, Error] {
  var at = 0
  while at < output.len() and writable(1) {
    match unix.write_fd(1, output[at..][..PIECE]) {
      Ok(count) => { at += count }
      Err(failure) => {
        output = b""
        complain(f"Error: a reply was lost: {failure.message}")
        stop(true)? when !refusing
        return Ok()
      }
    }
  }
  output = output[at..]
  Ok()
}

proc send_error(id: Str, code: Int, message: Str) -> Result[Unit, Error] {
  send(id, "error", json.encode({code, message})?)
}

proc send_text(id: Str, text: Str, failed: Bool) -> Result[Unit, Error] {
  var result: Map[Any] = {content: [{type: "text", text}]}
  if failed { result["isError"] = true }
  send(id, "result", json.encode(result)?)
}

proc child_environment(owner: owner_endpoint.Endpoint?) -> Result[Map[Bytes], Error] {
  var variables = provider_access.base_environment()?
  if owner != null {
    variables["USR_BRIDGE_OWNER_ID"] = bytes.from_text(owner.owner_id)
    variables["USR_BRIDGE_OWNER_GENERATION"] = bytes.from_text(f"{owner.generation}")
  }
  Ok(variables)
}

proc temporary() -> Result[Path, Error] {
  let base = env.get_or("TMPDIR", "") ?? ""
  if base == "" { Ok(p"/tmp") } else { path.absolute(fp"{base}") }
}

# A server that was killed while it started a process leaves its private directory.
proc sweep() {
  for entry in fs.children(temporary() ?? { |_| return }) ?? { |_| return } {
    continue when !SCRATCH_NAME.matches(entry.name)
    if !process_table.exists(SCRATCH_NAME.captures(entry.name)[1].parse_int() ?? 0) { let _ = entry.path.remove() }
  }
}

# The private directory only lends its files names; once both ends are open it is gone.
proc start(argv: List[Str], variables: Map[Bytes], request: Bytes, purpose: Purpose, lane: Lane) -> Result[Unit, Error] {
  serial += 1
  let parent = temporary()?
  parent.mkdir()?
  let name = f"subagent-bridge-{process.current_pid()?}-{owner_id}-{serial}"
  with held = fs.open_root(parent)? { held.mkdir(fp"{name}".require()?, mode: 0o700) }?
  let scratch = parent / name
  defer { let _ = scratch.remove() }
  fs.mkfifo(scratch / "out", 0o600)?
  let fd = unix.open_fd(scratch / "out", nonblock: true)?
  errdefer { close_fd(fd) }
  (scratch / "err").write("", mode: 0o600)?
  let errors = unix.open_fd(scratch / "err")?
  errdefer { close_fd(errors) }
  let _ = process.spawn(process.command_argv(argv[0], argv, env: variables, env_clear: true, stdin: request, stdout: scratch / "out",
                                             stderr: scratch / "err"))?
  children[f"{fd}"] = Child(output: [], errors:, purpose:, lane:)
  Ok()
}

# Runs one of the bridge's own XSH programs.
proc start_program(name: Str, argv: List[Str], owner: owner_endpoint.Endpoint?, given: Bytes, purpose: Purpose, lane: Lane) -> Result[Unit, Error] {
  var variables = child_environment(owner)?
  variables["XSH_MODULE_PATH"] = bytes.from_text((root / "tools/policy").display())
  start(xsh_program.argv(name, given: argv)?, variables, given, purpose, lane)
}

# The calls a preparation holds all start when it ends, so each of them counts already.
proc running(lane: Lane) -> Int {
  var count = 0
  for child in children.values() {
    continue when child.lane != lane
    let held = match child.purpose {
      Preparing(preparation) => preparation.requests.len()
      else => 1
    }
    count += if held == 0 { 1 } else { held }
  }
  count
}

pure lane_of(request: Request) -> Lane {
  if request.method == "" { .Reads } else if request.tool == "worker_cancel" { .Cancels } else { .Calls }
}

pure limit_of(lane: Lane) -> Int {
  match lane {
    Calls => 24
    Cancels => 8
    Commands => 16
    Reads => 4
  }
}

proc refuse(request: Request, reason: Str) -> Result[Unit, Error] {
  if request.id != null { return send_error(request.id, -32000, reason) }
  complain(f"Error: a request was lost: {reason}")
  Ok()
}

proc place_of(cwd: Str, directory: Str) -> Place? {
  let found = fs.stat(fp"{cwd}/.git") ?? { |_| return null }
  Place(directory:, device: found.dev, inode: found.ino, born: found.birth_ns)
}

proc open_endpoint_of(cwd: Str) -> owner_endpoint.Endpoint? {
  let known = places.get(cwd) ?? null
  return null when known == null or place_of(cwd, known.directory) != known
  endpoints.get(known.directory) ?? null
}

# A call works without an owner; its session then cannot be controlled through one.
proc dispatch(request: Request, owner: owner_endpoint.Endpoint?) -> Result[Unit, Error] {
  return refuse(request, SHUTTING_DOWN) when refusing
  let id = request.id ?? "null"
  match start_program("cli.xsh", ["--bridge-dispatch"], owner, request.line, Tool(id), lane_of(request)) {
    Ok(_) => Ok()
    Err(failure) => send_text(id, f"Error: {failure.message}", true)
  }
}

proc join_preparation(request: Request) -> Bool {
  for {key, value: child} in children {
    match child.purpose {
      Preparing(preparation) => {
        continue when preparation.cwd != request.cwd or child.lane != lane_of(request)
        children[key] = {...child, purpose: Preparing({...preparation, requests: preparation.requests + [request]})}
        return true
      }
      else => ()
    }
  }
  false
}

proc prepare(cwd: Str, requests: List[Request], lane: Lane) -> Result[Unit, Error] {
  start_program("owner_prepare.xsh", [cwd, @endpoints.keys()], null, b"", Preparing(Preparation(cwd:, requests:)), lane)
}

proc call(request: Request) -> Result[Unit, Error] {
  return dispatch(request, null) when request.cwd == "" or !bridge_access.delegation_enabled(root)
  let owner = open_endpoint_of(request.cwd)
  return dispatch(request, owner) when owner != null or stopping
  return Ok() when join_preparation(request)
  match prepare(request.cwd, [request], lane_of(request)) {
    Ok(_) => Ok()
    Err(_) => dispatch(request, null)
  }
}

proc prepared(preparation: Preparation, output: Str, failure: Str) -> Result[Unit, Error] {
  let owner = endpoint_from(preparation.cwd, output)
  if owner == null and preparation.requests == [] and !stopping { complain(failure) }
  for request in preparation.requests { dispatch(request, owner)? }
  Ok()
}

proc endpoint_from(cwd: Str, output: Str) -> owner_endpoint.Endpoint? {
  let found = records.object(json.decode(output) ?? null) ?? {}
  let directory = records.text(found, "directory") ?? ""
  return null when directory == ""
  let place = place_of(cwd, directory)
  if place != null { places[cwd] = place }
  return endpoints[directory] when directory in endpoints
  let generation = records.integer(found, "generation")
  return null when generation == null or stopping
  let endpoint = owner_endpoint.open(fp"{directory}", owner_id, generation) ?? { |failure|
    complain(f"Error: no owner endpoint for {directory}: {failure.message}")
    return null
  }
  endpoints[directory] = endpoint
  endpoint
}

proc list_tools(id: Str) -> Result[Unit, Error] {
  return send(id, "result", "{\"tools\":[]}") when !bridge_access.delegation_enabled(root)
  match start_program("cli.xsh", ["--bridge-schemas"], null, b"", Listing(id), .Calls) {
    Ok(_) => Ok()
    Err(failure) => send_error(id, -32603, failure.message)
  }
}

# The reading takes longer than a turn of the loop may.
proc repair(request: Request) -> Result[Unit, Error] {
  match start_program("mcp_repair.xsh", [], null, request.line, Reading(request), .Reads) {
    Ok(_) => { }
    Err(failure) => complain(f"Error: a request was lost: {failure.message}")
  }
  Ok()
}

proc begin(request: Request) -> Result[Unit, Error] {
  match request.method {
    "tools/call" => call(request)
    "tools/list" => list_tools(request.id ?? "null")
    else => repair(request)
  }
}

proc start_waiting() -> Result[Unit, Error] {
  let jobs = waiting
  waiting = []
  for job in jobs {
    if running(lane_of(job)) < limit_of(lane_of(job)) { begin(job)? } else if stopping { refuse(job, SHUTTING_DOWN)? } else { waiting += [job] }
  }
  Ok()
}

proc enqueue(request: Request) -> Result[Unit, Error] {
  return refuse(request, "Too many requests are waiting") when [job for job in waiting if lane_of(job) == lane_of(request)].len() >= WAITING_LIMIT
  waiting += [request]
  Ok()
}

# A line that waits for a place is still to be read.
proc reading() -> Bool {
  running(.Reads) > 0 or [job for job in waiting if lane_of(job) == Reads] != []
}

# Only a request without a process of its own can be withdrawn; MCP wants no reply to it.
proc withdraw(id: Str) {
  if reading() and id not in cancelled { cancelled += [id] }
  waiting = [job for job in waiting if job.id != id]
  for {key, value: child} in children {
    match child.purpose {
      Preparing(preparation) => {
        children[key] = {...child, purpose: Preparing({...preparation, requests: [held for held in preparation.requests if held.id != id]})}
      }
      else => ()
    }
  }
}

proc answer(request: Request) -> Result[Unit, Error] {
  let id = request.id
  return Ok() when id == null
  match request.method {
    "initialize" => send(id, "result", json.encode({
      protocolVersion: "2025-06-18", capabilities: {tools: {listChanged: false}}, serverInfo: {name: "subagent-bridge", version: "0.3.0"},
    })?)
    "ping" => send(id, "result", "{}")
    "tools/list" | "tools/call" => enqueue(request)
    "notifications/cancelled" => {
      withdraw(id)
      Ok()
    }
    "notifications/initialized" => Ok()
    else => send_error(id, -32601, f"Method not found: {request.method}")
  }
}

# Empty when the directory cannot be used; the call itself then says what is wrong with it.
proc directory_of(given: Map[Any]) -> Str {
  let cwd = if "cwd" in given { (records.text(given, "cwd") ?? "").trim() } else { (fs.cwd() ?? { |_| return "" }).display() }
  return "" when cwd == "" or NUL.matches(cwd)
  (path.absolute(fp"{cwd}") ?? { |_| return "" }).display()
}

proc request_of(message: Map[Any], line: Bytes) -> Result[Request, Error] {
  let params = records.object(records.field(message, "params")) ?? {}
  let given = records.object(records.field(params, "arguments")) ?? {}
  let method = records.text(message, "method") ?? "undefined"
  let holder = if method == "notifications/cancelled" { params } else { message }
  let name = if method == "notifications/cancelled" { "requestId" } else { "id" }
  Ok(Request(id: if name in holder { json.encode(holder[name])? } else { null }, method:,
             tool: records.text(params, "name") ?? "", cwd: directory_of(given), line:))
}

proc take_line(line: Bytes) -> Result[Unit, Error] {
  if overlong or line.len() > MCP_LINE_LIMIT {
    overlong = false
    return complain("oversized MCP request")
  }
  let text = line.decode_lossy().trim()
  match json.decode(text) {
    Ok(value) => {
      let message = records.object(value) ?? {}
      if records.field(message, "jsonrpc") == "2.0" { answer(request_of(message, line)?) } else { Ok() }
    }
    Err(_) => if text.starts_with("{") { enqueue(Request(id: null, method: "", tool: "", cwd: "", line:)) } else { complain("invalid MCP JSON") }
  }
}

proc read_back(request: Request, output: Str) -> Result[Unit, Error] {
  guard let message = records.object(json.decode(output) ?? null) else { return complain("invalid MCP JSON") }
  let read = request_of(message, bytes.from_text(output))?
  let id = records.text(message, "id")
  if records.field(message, "jsonrpc") == "2.0" and id != null and id not in cancelled { answer({...read, id}) } else { Ok() }
}

proc take_requests() -> Result[Unit, Error] {
  while true {
    let end = input.find(NEWLINE)
    if end == null {
      if !input_open and !input.is_empty() {
        let last = input
        input = b""
        take_line(last)?
      } else if input.len() > MCP_LINE_LIMIT {
        overlong = true
        input = b""
      }
      return Ok()
    }
    let line = input[..end]
    input = input[end + 1..]
    take_line(line)?
  }
}

# Null means that nothing waits; empty bytes mean that the other end is closed.
proc read_chunk(fd: Int) -> Bytes? {
  match unix.read_fd(fd, CHUNK) {
    Ok(chunk) => chunk
    Err(failure) => if (failure.errno ?? 0) in WOULD_BLOCK { null } else { b"" }
  }
}

proc read_input() {
  let chunk = read_chunk(0)
  if chunk == null { return }
  input_open = !chunk.is_empty()
  input = bytes.concat([input, chunk])
}

proc close_fd(fd: Int) {
  let _ = unix.close_fd(fd)
}

proc drop_peer(key: Str) {
  close_fd(key.parse_int() ?? -1)
  peers = peers.remove(key)
}

proc flush(key: Str) {
  var peer = peers[key]
  while !peer.output.is_empty() {
    match unix.write_fd(key.parse_int() ?? -1, peer.output) {
      Ok(count) => { peer.output = peer.output[count..] }
      Err(failure) => {
        if (failure.errno ?? 0) not in WOULD_BLOCK {
          peer.output = b""
          peer.ended = true
        }
        break
      }
    }
  }
  peers[key] = peer
}

proc tell(number: Int, line: Str) {
  for {key, value: peer} in peers {
    continue when peer.number != number
    peers[key] = {...peer, output: bytes.concat([peer.output, bytes.from_text(line)])}
    flush(key)
  }
}

proc tell_receipt(waiter: Waiter, receipt: Any) -> Result[Unit, Error] {
  tell(waiter.peer, owner_endpoint.reply(waiter.id, receipt)?)
  Ok()
}

proc tell_failure(waiter: Waiter, message: Str) -> Result[Unit, Error] {
  tell(waiter.peer, owner_endpoint.reply_error(waiter.id, -32603, message)?)
  Ok()
}

proc running_commands(directory: Str) -> List[Str] {
  var ids: List[Str] = []
  for child in children.values() {
    match child.purpose {
      Owner(ran) => { ids += [ran.command.command_id] when ran.endpoint.directory.display() == directory }
      else => ()
    }
  }
  ids
}

# A command already running answers every request that repeats it.
proc join_command(directory: Str, command: owner_endpoint.Control, waiter: Waiter) -> Result[Bool, Error] {
  for {key, value: child} in children {
    match child.purpose {
      Owner(ran) => {
        continue when ran.endpoint.directory.display() != directory or ran.command.command_id != command.command_id
        if ran.command.request_hash == command.request_hash {
          children[key] = {...child, purpose: Owner({...ran, waiters: ran.waiters + [waiter]})}
        } else {
          tell_receipt(waiter, owner_endpoint.conflict())?
        }
        return Ok(true)
      }
      else => ()
    }
  }
  Ok(false)
}

# An effect may have happened even when its receipt cannot be journaled, so the reply then says both.
proc conclude(ran: Run, output: Str, failure: Str) -> Result[Unit, Error] {
  let receipt = owner_endpoint.outcome(ran.endpoint, ran.command, output, failure)
  match owner_endpoint.settle(ran.endpoint, ran.command, receipt) {
    Ok(_) => { for waiter in ran.waiters { tell_receipt(waiter, receipt)? } }
    Err(problem) => {
      let message = f"Command {ran.command.command_id} ended with the receipt {json.encode(receipt)?}, which could not be journaled: {problem.message}"
      complain(f"Error: {message}")
      for waiter in ran.waiters { tell_failure(waiter, message)? }
    }
  }
  Ok()
}

proc begin_command(directory: Str, command: owner_endpoint.Control, waiter: Waiter) -> Result[Unit, Error] {
  let endpoint = endpoints[directory]
  let ran = Run(endpoint:, command:, waiters: [waiter])
  let begun = owner_endpoint.begin(endpoint, command) ?? { |failure| return tell_failure(waiter, failure.message) }
  match begun {
    owner_endpoint.Settled(receipt) => tell_receipt(waiter, receipt)
    owner_endpoint.Run(request) => match start_program("owner_effect.xsh", [], endpoint, bytes.from_text(request), Owner(ran), .Commands) {
      Ok(_) => Ok()
      Err(failure) => tell_failure(waiter, f"The command did not start: {failure.message}")
    }
  }
}

# False when the line has to wait for another command to end.
proc take_owner_line(peer: Peer, line: Str) -> Result[Bool, Error] {
  return Ok(true) when line == ""
  match owner_endpoint.answer(endpoints[peer.directory], line, running_commands(peer.directory), stopping)? {
    owner_endpoint.Ready(reply) => tell(peer.number, reply)
    owner_endpoint.Requested(id, command) => {
      let waiter = Waiter(peer: peer.number, id:)
      return Ok(true) when join_command(peer.directory, command, waiter)?
      return Ok(false) when running(.Commands) >= limit_of(.Commands)
      begin_command(peer.directory, command, waiter)?
    }
  }
  Ok(true)
}

proc take_owner_requests(key: Str) -> Result[Unit, Error] {
  while key in peers {
    let peer = peers[key]
    let end = peer.input.find(NEWLINE)
    return Ok() when end == null and (!peer.ended or peer.input.is_empty())
    let line = if end == null { peer.input } else { peer.input[..end] }
    return Ok() when !take_owner_line(peer, line.decode_lossy().trim())?
    if key in peers { peers[key].input = if end == null { b"" } else { peer.input[end + 1..] } }
  }
  Ok()
}

proc read_peer(key: Str) {
  let chunk = read_chunk(key.parse_int() ?? -1)
  if chunk == null { return }
  let peer = peers[key]
  let held = bytes.concat([peer.input, chunk])
  if held.len() > OWNER_LINE_LIMIT { return drop_peer(key) }
  peers[key] = {...peer, input: held, ended: chunk.is_empty()}
}

proc accept_peer(directory: Str) {
  let fd = unix.accept_stream(endpoints[directory].listener, 0ms) ?? { |_| return }
  serial += 1
  peers[f"{fd}"] = Peer(number: serial, directory:, input: b"", output: b"", ended: false)
}

# A failed call puts its message after the program's name as the last thing it writes.
pure reported(errors: Str) -> Str {
  let lines = errors.trim().split("\n")
  for back in range(lines.len()) {
    let at = lines.len() - 1 - back
    continue when !lines[at].starts_with(PREFIX)
    let text = lines[at..].join("\n")[PREFIX.count_chars()..]
    return text when text != ""
  }
  let tail = records.tail(errors.trim(), FAILURE_TAIL)
  f"Error: {if tail == "" { "the bridge call ended without a result or a message" } else { tail }}"
}

proc last_errors(fd: Int) -> Str {
  var held = b""
  while true {
    let chunk = read_chunk(fd) ?? b""
    if chunk.is_empty() { return held.decode_lossy() }
    held = bytes.concat([held, chunk])
    if held.len() > 2 * CHUNK { held = held[held.len() - CHUNK..] }
  }
}

proc finish(key: Str) -> Result[Unit, Error] {
  let child = children[key]
  children = children.remove(key)
  close_fd(key.parse_int() ?? -1)
  let output = bytes.concat(child.output).decode_lossy().trim()
  let failure = reported(last_errors(child.errors))
  close_fd(child.errors)
  let complete = json.decode(output) is Ok(_)
  match child.purpose {
    Reading(request) => read_back(request, output)
    Listing(id) => if complete { send(id, "result", "{\"tools\":" + output + "}") } else { send_error(id, -32603, failure) }
    Preparing(preparation) => prepared(preparation, output, failure)
    Tool(id) => if complete {
      send_text(id, output, false)
    } else if failure == UNKNOWN_TOOL {
      send_error(id, -32602, "Unknown tool")
    } else {
      send_text(id, failure, true)
    }
    Owner(ran) => conclude(ran, output, failure)
  }
}

proc read_child(key: Str) -> Result[Unit, Error] {
  let chunk = read_chunk(key.parse_int() ?? -1)
  return Ok() when chunk == null
  return finish(key) when chunk.is_empty()
  children[key].output += [chunk]
  Ok()
}

proc awaited(number: Int) -> Bool {
  for child in children.values() {
    match child.purpose {
      Owner(ran) => { if number in [waiter.peer for waiter in ran.waiters] { return true } }
      else => ()
    }
  }
  false
}

proc release_ended_peers() {
  for {key, value: peer} in peers {
    if peer.ended and peer.input.is_empty() and peer.output.is_empty() and !awaited(peer.number) { drop_peer(key) }
  }
}

type Watch = {fd: Int, events: List[Str]}

# New connections wait while the server holds as many as it may.
proc watched() -> Result[List[Watch], Error] {
  var watches = [Watch(fd: key.parse_int()?, events: ["readable"]) for key in children.keys()]
  if !output.is_empty() { watches += [Watch(fd: 1, events: ["writable"])] }
  if input_open and !stopping and output.len() < OUTPUT_LIMIT { watches += [Watch(fd: 0, events: ["readable"])] }
  for {key, value: peer} in peers {
    let events = [@(if peer.ended { [] } else { ["readable"] }), @(if peer.output.is_empty() { [] } else { ["writable"] })]
    watches += [Watch(fd: key.parse_int()?, events:)] when events != []
  }
  if peers.len() < PEER_LIMIT { watches += [Watch(fd: endpoint.listener, events: ["readable"]) for endpoint in endpoints.values()] }
  Ok(watches)
}

# One poll takes 64 descriptors; more of them are looked at in turns.
proc ready_of(watches: List[Watch]) -> Result[List[Watch], Error] {
  return unix.poll_fds(watches, timeout: TURN) when leaving_at != null and watches.len() <= POLL_LIMIT
  return unix.poll_fds(watches) when watches.len() <= POLL_LIMIT
  var ready: List[Watch] = []
  for turn in range((watches.len() + POLL_LIMIT - 1) / POLL_LIMIT) {
    ready += unix.poll_fds(watches[turn * POLL_LIMIT..(turn + 1) * POLL_LIMIT], timeout: if turn == 0 { TURN } else { 0ms })?
  }
  Ok(ready)
}

proc serve_ready(fd: Int, events: List[Str]) -> Result[Unit, Error] {
  let key = f"{fd}"
  return read_input() when fd == 0
  return flush_output() when fd == 1
  return read_child(key) when key in children
  if key in peers {
    flush(key) when "writable" in events
    read_peer(key) when !peers[key].ended
    return Ok()
  }
  for {key: directory, value: endpoint} in endpoints {
    if endpoint.listener == fd { accept_peer(directory) }
  }
  Ok()
}

# At the end of input the calls that a preparation holds still finish, because a client may send its requests and close.
proc stop(refuse_held: Bool) -> Result[Unit, Error] {
  stopping = true
  refusing = refuse_held
  input = b""
  for endpoint in endpoints.values() { let _ = owner_endpoint.retire(endpoint) }
  let queued = waiting
  waiting = []
  for request in queued { refuse(request, SHUTTING_DOWN)? }
  Ok()
}

proc close_all() {
  for {key} in peers { drop_peer(key) }
  for endpoint in endpoints.values() { let _ = owner_endpoint.close(endpoint) }
}

proc prepare_repositories(repositories: List[Str]) -> Result[Unit, Error] {
  return Ok() when !bridge_access.delegation_enabled(root)
  for repository in repositories {
    match prepare(path.absolute(fp"{repository}")?.display(), [], .Calls) {
      Ok(_) => ()
      Err(failure) => complain(f"Error: {failure.message}")
    }
  }
  Ok()
}

proc serve(repositories: List[Str]) -> Result[Unit, Error] {
  unix.signal_setup(["INT", "TERM"])?
  defer { close_all() }
  prepare_repositories(repositories)?
  while true {
    take_requests()? when !stopping
    start_waiting()?
    cancelled = [] when !reading()
    if !stopping and !input_open and input.is_empty() { stop(false)? }
    for {key} in peers { take_owner_requests(key)? }
    release_ended_peers()
    if stopping and children.is_empty() and waiting == [] {
      return Ok() when output.is_empty()
      let now = time.monotonic()?
      if leaving_at == null and refusing { leaving_at = now + LAST_REPLIES }
      return Ok() when now > (leaving_at ?? now)
    }
    let ready = ready_of(watched()?)?
    if unix.take_signals()? != [] and !refusing { stop(true)? }
    for entry in ready { serve_ready(entry.fd, entry.events)? }
  }
}

pure repositories_of(argv: List[Str]) -> Result[List[Str], Error] {
  var repositories: List[Str] = []
  for index in range(argv.len()) {
    if index % 2 == 1 {
      return Err(ServerError.Usage(USAGE)) when argv[index] == ""
      repositories += [argv[index]]
    } else {
      return Err(ServerError.Usage(USAGE)) when argv[index] != "--repo" or index + 1 == argv.len()
    }
  }
  Ok(repositories)
}

proc main() -> Result[Unit, Error] {
  bridge_access.require_parent()?
  let repositories = repositories_of(args)?
  owner_id = records.uuid()?
  sweep()
  serve(repositories)
}

match main() {
  Ok(_) => exit 0
  Err(failure) => {
    complain(f"Error: {failure.message}")
    exit 1
  }
}
