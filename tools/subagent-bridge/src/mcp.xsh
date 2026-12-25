##! Serves the worker tools over MCP and each repository's owner endpoint. Every call runs in a process of its own, so it always uses the current source.

use bridge_access
use json_record as records
use lane_git
use owner_endpoint

error ServerError = Usage | Unavailable

# Who waits for the receipt of a command: a connection, by its number, and the request it made.
type Waiter = {peer: Int, id: Any}
type Run = {endpoint: owner_endpoint.Endpoint, command: owner_endpoint.Control, waiters: List[Waiter]}
enum Purpose { Listing(Any), Tool(Any), Owner(Run) }
type Child = {output: List[Bytes], errors: Path, purpose: Purpose}
type Peer = {number: Int, directory: Str, input: Bytes, output: Bytes, ended: Bool}

const USAGE = "usage: subagent-bridge mcp [--repo <dir>]"
const PREFIX = "subagent-bridge: "
const UNKNOWN_TOOL = "Error: Unknown tool"
const MCP_LINE_LIMIT = 100000
const OWNER_LINE_LIMIT = 1000000
const CHUNK = 65536
const POLL_LIMIT = 64
const CHILD_LIMIT = 24
const PEER_LIMIT = 24
const FAILURE_TAIL = 2000
const WOULD_BLOCK = [11, 35]
const NEWLINE = b"\n"

let source = module.path() ?? p"mcp.xsh"
let root = source.parent().parent().parent().parent()

var owner_id = ""
var scratch = p"."
var serial = 0
var input = b""
var input_open = true
var overlong = false
var stopping = false
var endpoints: Map[owner_endpoint.Endpoint] = {}
var children: Map[Child] = {}
var peers: Map[Peer] = {}

proc complain(message: Str) {
  io.write_stderr(PREFIX + message + "\n")?
  io.flush_stderr()?
}

proc send(id: Any, member: Str, value: Str) -> Result[Unit, Error] {
  io.write_stdout("{\"jsonrpc\":\"2.0\",\"id\":" + json.encode(id)? + ",\"" + member + "\":" + value + "}\n")?
  io.flush_stdout()
}

proc send_error(id: Any, code: Int, message: Str) -> Result[Unit, Error] {
  send(id, "error", json.encode({code, message})?)
}

proc send_text(id: Any, text: Str, failed: Bool) -> Result[Unit, Error] {
  var result: Map[Any] = {content: [{type: "text", text}]}
  if failed { result["isError"] = true }
  send(id, "result", json.encode(result)?)
}

# The launcher's module path is for this program; a worker's own XSH programs must not inherit it.
proc child_environment(owner: owner_endpoint.Endpoint?) -> Result[Map[Bytes], Error] {
  var variables: Map[Bytes] = {}
  for entry in env.entries()? {
    let name = entry.name.utf8() ?? ""
    if name not in ["", "XSH_MODULE_PATH"] { variables[name] = entry.value }
  }
  if owner != null {
    variables["USR_BRIDGE_OWNER_ID"] = bytes.from_text(owner.owner_id)
    variables["USR_BRIDGE_OWNER_GENERATION"] = bytes.from_text(f"{owner.generation}")
  }
  Ok(variables)
}

proc node() -> Str {
  let managed = fp"{env.get("HOME") ?? "/"}/.local/share/nodejs/current/bin/node"
  match fs.stat(managed, follow_symlinks: true) {
    Ok(found) => if found.kind == "file" and fs.executable(found.mode) { managed.display() } else { "node" }
    Err(_) => "node"
  }
}

proc start(operation: Str, request: Str, owner: owner_endpoint.Endpoint?, purpose: Purpose) -> Result[Unit, Error] {
  serial += 1
  let output = scratch / f"{serial}"
  let errors = scratch / f"{serial}.err"
  let argv = [node(), "--experimental-strip-types", (source.parent() / "cli.ts").display(), operation]
  fs.mkfifo(output, 0o600)?
  defer { output.remove()? }
  let fd = unix.open_fd(output, nonblock: true)?
  errdefer { unix.close_fd(fd)? }
  let _ = process.spawn(process.command_argv(argv[0], argv, env: child_environment(owner)?, env_clear: true, stdin: bytes.from_text(request),
                                             stdout: output, stderr: errors))?
  children[f"{fd}"] = Child(output: [], errors:, purpose:)
  Ok()
}

proc open_endpoint(directory: Str) -> Result[owner_endpoint.Endpoint, Error] {
  if directory in endpoints { return Ok(endpoints[directory]) }
  let endpoint = owner_endpoint.open(fp"{directory}", owner_id)?
  endpoints[directory] = endpoint
  Ok(endpoint)
}

proc endpoint_for(cwd: Str) -> Result[owner_endpoint.Endpoint, Error] {
  return Err(ServerError.Unavailable("Invalid repo")) when cwd.trim() == ""
  open_endpoint(lane_git.writable_state_directory(path.absolute(fp"{cwd}")?)?.display())
}

# A call works without an owner; its session then cannot be controlled through one.
proc calling_owner(params: Map[Any]) -> owner_endpoint.Endpoint? {
  return null when !bridge_access.delegation_enabled(root)
  let given = records.object(records.field(params, "arguments")) ?? {}
  let cwd = if "cwd" in given { records.text(given, "cwd") ?? "" } else { (fs.cwd() ?? p"").display() }
  endpoint_for(cwd) ?? null
}

proc answer(message: Map[Any]) -> Result[Unit, Error] {
  return Ok() when "id" not in message
  let id = message["id"]
  let method = records.text(message, "method") ?? "undefined"
  match method {
    "initialize" => send(id, "result", json.encode({
      protocolVersion: "2025-06-18", capabilities: {tools: {listChanged: false}}, serverInfo: {name: "subagent-bridge", version: "0.3.0"},
    })?)
    "ping" => send(id, "result", "{}")
    "tools/list" => {
      return send(id, "result", "{\"tools\":[]}") when !bridge_access.delegation_enabled(root)
      match start("--bridge-schemas", "", null, Listing(id)) {
        Ok(_) => Ok()
        Err(failure) => send_error(id, -32603, failure.message)
      }
    }
    "tools/call" => {
      let params = records.object(records.field(message, "params")) ?? {}
      match start("--bridge-dispatch", json.encode(params)?, calling_owner(params), Tool(id)) {
        Ok(_) => Ok()
        Err(failure) => send_text(id, f"Error: {failure.message}", true)
      }
    }
    "notifications/initialized" | "notifications/cancelled" => Ok()
    else => send_error(id, -32601, f"Method not found: {method}")
  }
}

proc take_line(line: Bytes) -> Result[Unit, Error] {
  if overlong or line.len() > MCP_LINE_LIMIT {
    overlong = false
    return complain("oversized MCP request")
  }
  let value = json.decode(line.decode_lossy()) ?? { |_| return complain("invalid MCP JSON") }
  let message = records.object(value) ?? {}
  if records.field(message, "jsonrpc") == "2.0" { answer(message) } else { Ok() }
}

# Requests stay in the buffer while the limit of running calls is reached.
proc take_requests() -> Result[Unit, Error] {
  while children.len() < CHILD_LIMIT {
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
  Ok()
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

proc drop_peer(key: Str) {
  unix.close_fd(key.parse_int()?)?
  peers = peers.remove(key)
}

proc flush(key: Str) {
  var peer = peers[key]
  while !peer.output.is_empty() {
    match unix.write_fd(key.parse_int()?, peer.output) {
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
          tell(waiter.peer, owner_endpoint.reply(waiter.id, owner_endpoint.conflict())?)
        }
        return Ok(true)
      }
      else => ()
    }
  }
  Ok(false)
}

proc take_command(directory: Str, command: owner_endpoint.Control, waiter: Waiter) -> Result[Unit, Error] {
  return Ok() when join_command(directory, command, waiter)?
  let endpoint = endpoints[directory]
  let request = match owner_endpoint.begin(endpoint, command)? {
    owner_endpoint.Settled(receipt) => { return tell(waiter.peer, owner_endpoint.reply(waiter.id, receipt)?) }
    owner_endpoint.Run(request) => request
  }
  match start("--bridge-owner", request, endpoint, Owner(Run(endpoint:, command:, waiters: [waiter]))) {
    Ok(_) => Ok()
    Err(failure) => tell(waiter.peer, owner_endpoint.reply(waiter.id, owner_endpoint.settle(endpoint, command, "", failure.message)?)?)
  }
}

proc take_owner_line(peer: Peer, line: Str) -> Result[Unit, Error] {
  return Ok() when line == ""
  match owner_endpoint.answer(endpoints[peer.directory], line, running_commands(peer.directory), stopping)? {
    owner_endpoint.Ready(reply) => tell(peer.number, reply)
    owner_endpoint.Requested(id, command) => take_command(peer.directory, command, Waiter(peer: peer.number, id:))
  }
}

proc take_owner_requests(key: Str) -> Result[Unit, Error] {
  while children.len() < CHILD_LIMIT and key in peers {
    let peer = peers[key]
    let end = peer.input.find(NEWLINE)
    return Ok() when end == null and (!peer.ended or peer.input.is_empty())
    let line = if end == null { peer.input } else { peer.input[..end] }
    peers[key] = {...peer, input: if end == null { b"" } else { peer.input[end + 1..] }}
    take_owner_line(peer, line.decode_lossy().trim())?
  }
  Ok()
}

proc read_peer(key: Str) {
  let chunk = read_chunk(key.parse_int()?)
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

proc finish(key: Str) -> Result[Unit, Error] {
  let child = children[key]
  children = children.remove(key)
  unix.close_fd(key.parse_int()?)?
  let output = bytes.concat(child.output).decode_lossy().trim()
  let failure = reported(records.read_file(child.errors) ?? "")
  child.errors.remove()?
  let complete = json.decode(output) is Ok(_)
  match child.purpose {
    Listing(id) => if complete { send(id, "result", "{\"tools\":" + output + "}") } else { send_error(id, -32603, failure) }
    Tool(id) => if complete {
      send_text(id, output, false)
    } else if failure == UNKNOWN_TOOL {
      send_error(id, -32602, "Unknown tool")
    } else {
      send_text(id, failure, true)
    }
    Owner(ran) => {
      let receipt = owner_endpoint.settle(ran.endpoint, ran.command, output, failure)?
      for waiter in ran.waiters { tell(waiter.peer, owner_endpoint.reply(waiter.id, receipt)?) }
      Ok()
    }
  }
}

proc read_child(key: Str) -> Result[Unit, Error] {
  let chunk = read_chunk(key.parse_int()?)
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

# Input and new connections wait while calls and connections use up what one poll can watch.
proc watched() -> Result[List[Watch], Error] {
  var watches = [Watch(fd: key.parse_int()?, events: ["readable"]) for key in children.keys()]
  for {key, value: peer} in peers {
    let events = [@(if peer.ended { [] } else { ["readable"] }), @(if peer.output.is_empty() { [] } else { ["writable"] })]
    watches += [Watch(fd: key.parse_int()?, events:)] when events != []
  }
  if input_open and !stopping and children.len() < CHILD_LIMIT { watches += [Watch(fd: 0, events: ["readable"])] }
  if peers.len() < PEER_LIMIT { watches += [Watch(fd: endpoint.listener, events: ["readable"]) for endpoint in endpoints.values()] }
  Ok(watches[..POLL_LIMIT])
}

proc serve_ready(fd: Int, events: List[Str]) -> Result[Unit, Error] {
  let key = f"{fd}"
  return read_input() when fd == 0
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

proc stop() {
  stopping = true
  input = b""
  for endpoint in endpoints.values() { owner_endpoint.retire(endpoint)? }
}

proc close_all() {
  for {key} in peers { drop_peer(key) }
  for endpoint in endpoints.values() { owner_endpoint.close(endpoint)? }
}

proc serve(repositories: List[Str]) -> Result[Unit, Error] {
  unix.signal_setup(["INT", "TERM"])?
  defer { close_all() }
  if bridge_access.delegation_enabled(root) {
    for repository in repositories {
      let _ = endpoint_for(repository) ?? { |failure|
        complain(f"Error: {failure.message}")
        break
      }
    }
  }
  while true {
    take_requests()? when !stopping
    for {key} in peers { take_owner_requests(key)? }
    release_ended_peers()
    if !stopping and !input_open and input.is_empty() { stop() }
    return Ok() when stopping and children.is_empty()
    let ready = unix.poll_fds(watched()?)?
    if unix.take_signals()? != [] and !stopping { stop() }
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
  tempdir directory {
    scratch = directory
    serve(repositories)?
  }
  Ok()
}

match main() {
  Ok(_) => exit 0
  Err(failure) => {
    complain(f"Error: {failure.message}")
    exit 1
  }
}
