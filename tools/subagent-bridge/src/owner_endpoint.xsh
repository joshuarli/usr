##! One repository's owner endpoint: its files, its journal, and the answers to its JSON-RPC requests. mcp.xsh owns the connections and runs the commands.

use json_record as records
use process_table
use session_record
use session_run
use session_snapshot

error OwnerError = Invalid
error RpcError = Refused(message: Str, code: Int)

## The version of the endpoint's files and methods.
export const PROTOCOL = 1

const CAPABILITIES = ["status", "steer", "interrupt", "resume"]
const DISCOVERY_ORDER = ["owner_protocol", "owner_id", "owner_generation", "pid", "proc_start", "socket", "capabilities"]
const JOURNAL_ORDER = ["type", "command_id", "method", "request_hash", "owner_id", "owner_generation", "target", "receipt", "recorded_at"]
const PARAMETERS: Map[List[Str]] = {
  hello: [], jobs: [], status: ["target"], steer: ["target", "command_id", "note"], interrupt: ["target", "command_id"],
  resume: ["target", "command_id", "feedback"], command: ["command_id"],
}
const OWNER_ID = rx"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$"
const UNSAFE = rx"[/\\\x00]"
const ALREADY_EXISTS = 17
const GENERATION_WAIT = 5000
const LOCKED = "Another process holds the owner generation lock"
const TEXT_LIMIT = 32000
const ID_LIMIT = 128

## An open endpoint. The state directory is the repository's; the listener belongs to this process.
export type Endpoint = {directory: Path, owner_id: Str, generation: Int, listener: Int}
## The run a request is about.
export type Target = {job_id: Str, run_id: Str, owner_generation: Int}
## A steer, interrupt or resume, with the hash that tells a retry from another command under the same ID.
export type Control = {method: Str, target: Target, command_id: Str, text: Str?, request_hash: Str}
## What a request needs: a reply that is ready, or a command the caller runs or joins.
export enum Answer { Ready(Str), Requested(Any, Control) }
## What a command needs: a receipt that already holds, or a process that is given this input.
export enum Start { Settled(Any), Run(Str) }

type Entry = {receipt: Any, request_hash: Str}

## Whether a text has the form of an owner ID.
export pure is_owner_id(value: Str) -> Bool {
  OWNER_ID.matches(value)
}

## The directory that holds a repository's owner files.
export pure owner_directory(directory: Path) -> Path {
  directory / "owner"
}

pure socket_of(endpoint: Endpoint) -> Path {
  owner_directory(endpoint.directory) / f"{endpoint.owner_id}.sock"
}

pure discovery_of(endpoint: Endpoint) -> Path {
  owner_directory(endpoint.directory) / f"{endpoint.owner_id}.json"
}

pure journal_of(directory: Path, owner_id: Str) -> Path {
  owner_directory(directory) / owner_id / "commands.jsonl"
}

proc private_directory(location: Path) -> Result[Unit, Error] {
  location.mkdir()?
  location.chmod(0o700)
}

proc write_private(directory: Path, name: Str, text: Str) -> Result[Unit, Error] {
  with root = fs.open_root(directory)? {
    root.write_atomic(fp"{name}".require()?, text, mode: 0o600)
  }
}

# The kernel frees this lock when its holder dies, so only one process at a time judges the directory lock below.
proc election_lock(owner: Path, deadline: Int) -> Result[FsLock, Error] {
  while true {
    match fs.lock(owner / "generation.flock", nonblocking: true, mode: 0o600) {
      Ok(held) => { return Ok(held) }
      Err(is WouldBlock) => {
        return Err(OwnerError.Invalid(LOCKED)) when time.now() >= deadline
        time.sleep(10ms)?
      }
      Err(failure) => { return Err(failure) }
    }
  }
}

# Servers written in TypeScript take only this directory lock, for milliseconds. One that stays belongs to a process that died.
proc directory_lock(lock: Path, deadline: Int) -> Result[Unit, Error] {
  while true {
    match lock.mkdir(parents: false) {
      Ok(_) => { return Ok() }
      Err(failure) => { return Err(failure) when failure.errno != ALREADY_EXISTS }
    }
    let made = match fs.stat(lock) {
      Ok(found) => found.mtime_ns / 1000000
      Err(_) => time.now()
    }
    if time.now() - made >= GENERATION_WAIT {
      lock.remove()?
    } else {
      return Err(OwnerError.Invalid(LOCKED)) when time.now() >= deadline
      time.sleep(10ms)?
    }
  }
}

## Creates a repository's private owner directory and takes its next generation. It can wait for other processes for some seconds.
export proc take_generation(directory: Path) -> Result[Int, Error] {
  let owner = owner_directory(directory)
  private_directory(owner)?
  let deadline = time.now() + GENERATION_WAIT
  with held = election_lock(owner, deadline)? {
    let lock = owner / "generation.lock"
    directory_lock(lock, deadline)?
    defer { lock.remove()? }
    let counter = owner / "generation.json"
    let current = if counter.exists()? { records.integer(records.object(records.read(counter)?) ?? {}, "generation") ?? -1 } else { 0 }
    return Err(OwnerError.Invalid("Invalid persisted owner generation counter")) when current < 0
    write_private(owner, "generation.json", json.encode({generation: current + 1})? + "\n")?
    current + 1
  }
}

## Opens the endpoint of a repository, under a generation taken for it: a listening socket and the discovery file that names it.
export proc open(directory: Path, owner_id: Str, generation: Int) -> Result[Endpoint, Error] {
  let owner = owner_directory(directory)
  private_directory(owner / owner_id)?
  let socket = owner / f"{owner_id}.sock"
  socket.remove()?
  let endpoint = Endpoint(directory:, owner_id:, generation:, listener: unix.listen_stream(socket)?)
  errdefer { close(endpoint) }
  let pid = process.current_pid()?
  let discovery = {
    owner_protocol: PROTOCOL, owner_id, owner_generation: generation, pid, proc_start: process_table.start_time(pid), socket: socket.display(),
    capabilities: CAPABILITIES,
  }
  write_private(owner, f"{owner_id}.json", json.encode(discovery, field_order: DISCOVERY_ORDER)? + "\n")?
  Ok(endpoint)
}

## Removes the discovery file, so that no client finds an endpoint that is about to stop.
export proc retire(endpoint: Endpoint) -> Result[Unit, Error] {
  discovery_of(endpoint).remove()
}

## Closes the endpoint and removes its socket and discovery file; the journal stays.
export proc close(endpoint: Endpoint) -> Result[Unit, Error] {
  unix.close_fd(endpoint.listener)?
  socket_of(endpoint).remove()?
  retire(endpoint)
}

## A reply line that carries a result.
export pure reply(id: Any, result: Any) -> Result[Str, Error] {
  Ok(json.encode({jsonrpc: "2.0", id, result}, field_order: ["jsonrpc", "id", "result"])? + "\n")
}

pure refused(message: Str, code: Int = -32602) -> Error {
  RpcError.Refused(message:, code:)
}

pure known_fields(record: Map[Any], allowed: List[Str], label: Str, code: Int = -32602) -> Result[Unit, Error] {
  for {key} in record { return Err(refused(f"Unknown field in {label}: {key}", code:)) when key not in allowed }
  Ok()
}

pure command_id_of(params: Map[Any]) -> Result[Str, Error] {
  let id = records.text(params, "command_id") ?? ""
  return Err(refused("Invalid command_id")) when id.trim() == "" or records.units(id) > ID_LIMIT or UNSAFE.matches(id)
  Ok(id)
}

pure target_of(params: Map[Any]) -> Result[Target, Error] {
  let target = records.field(params, "target").require(Map[Any]) ?? { |_| return Err(refused("Invalid target object")) }
  known_fields(target, ["job_id", "run_id", "owner_generation"], "target")?
  let job_id = records.text(target, "job_id") ?? ""
  return Err(refused("Invalid target.job_id")) when job_id == "" or records.units(job_id) > ID_LIMIT or UNSAFE.matches(job_id)
  let run_id = records.text(target, "run_id") ?? ""
  return Err(refused("Invalid target.run_id")) when run_id == "" or records.units(run_id) > ID_LIMIT
  let owner_generation = records.integer(target, "owner_generation") ?? 0
  return Err(refused("Invalid target.owner_generation")) when owner_generation < 1
  Ok(Target(job_id:, run_id:, owner_generation:))
}

pure text_of(params: Map[Any], name: Str) -> Result[Str, Error] {
  let text = records.text(params, name) ?? ""
  return Err(refused(f"Invalid {name}")) when text.trim() == "" or records.units(text) > TEXT_LIMIT
  Ok(text)
}

# Journals written by earlier bridge versions hold this hash, so its input keeps their member order.
pure hash_of(method: Str, target: Target, text: Str?) -> Result[Str, Error] {
  let fields = json.encode(target, field_order: ["job_id", "run_id", "owner_generation"])?
  let request = "{\"method\":" + json.encode(method)? + ",\"target\":" + fields + ",\"payload\":" + json.encode(text)? + "}"
  Ok(hash.sha256(bytes.from_text(request)).hex())
}

pure command_of(method: Str, params: Map[Any]) -> Result[Control, Error] {
  let target = target_of(params)?
  let command_id = command_id_of(params)?
  let text = match method {
    "steer" => text_of(params, "note")?
    "resume" => text_of(params, "feedback")?
    else => null
  }
  Ok(Control(method:, target:, command_id:, text:, request_hash: hash_of(method, target, text)?))
}

proc append(endpoint: Endpoint, entry: Map[Any]) -> Result[Unit, Error] {
  let journal = journal_of(endpoint.directory, endpoint.owner_id)
  journal.write("", mode: 0o600)? when !journal.exists()?
  let fd = unix.open_fd(journal, write: true, flags: ["append"])?
  defer { unix.close_fd(fd)? }
  unix.write_all_fd(fd, bytes.from_text(json.encode(entry, field_order: JOURNAL_ORDER)? + "\n"))
}

pure entry_of(endpoint: Endpoint, command: Control, kind: Str, detail: Str, value: Any) -> Map[Any] {
  {type: kind, command_id: command.command_id, method: command.method, request_hash: command.request_hash, owner_id: endpoint.owner_id,
   owner_generation: endpoint.generation, [detail]: value}
}

proc record_result(endpoint: Endpoint, command: Control, receipt: Any) -> Result[Any, Error] {
  var entry = entry_of(endpoint, command, "result", "receipt", receipt)
  entry["recorded_at"] = records.iso(time.now())?
  append(endpoint, entry)?
  Ok(receipt)
}

pure uncertain(command_id: Str) -> Any {
  {receipt: "uncertain", command_id}
}

proc journaled(journal: Path, command_id: Str) -> Result[Entry?, Error] {
  var admitted: Entry? = null
  var settled: Entry? = null
  let text = match records.read_file(journal) {
    Ok(found) => found
    Err(records.FileError.Missing) => ""
    Err(failure) => { return Err(failure) }
  }
  for line in text.split("\n") {
    continue when command_id not in line and "\\" not in line
    let record = records.object(json.decode(line) ?? null) ?? {}
    continue when records.text(record, "command_id") != command_id
    let request_hash = records.text(record, "request_hash") ?? ""
    match records.text(record, "type") ?? "" {
      "admitted" => { admitted = Entry(receipt: uncertain(command_id), request_hash:) }
      "result" => { settled = Entry(receipt: records.field(record, "receipt"), request_hash:) }
      else => ()
    }
  }
  Ok(if settled == null { admitted } else { settled })
}

proc recorded(directory: Path, command_id: Str) -> Result[Entry?, Error] {
  let owners = [entry.name for entry in fs.children(owner_directory(directory))? if entry.kind == "dir" and is_owner_id(entry.name)]
  for owner_id in owners |> sort() {
    let found = journaled(journal_of(directory, owner_id), command_id)?
    if found != null { return Ok(found) }
  }
  Ok(null)
}

proc owned(endpoint: Endpoint, stored: session_run.Stored) -> Bool {
  let owner = stored.session.owner
  owner != null and owner.id == endpoint.owner_id and owner.generation == endpoint.generation
}

proc current_run(endpoint: Endpoint, target: Target) -> Result[session_run.Stored?, Error] {
  return Ok(null) when target.owner_generation != endpoint.generation
  let stored = session_run.load(endpoint.directory, target.job_id)
  return Ok(null) when stored == null or !owned(endpoint, stored)
  Ok(if session_run.run_id(endpoint.directory, stored)? == target.run_id { stored } else { null })
}

const STALE = {receipt: "rejected", reason: "stale-target"}

proc look_at(session: session_record.Session, context: session_snapshot.Context, detail: session_snapshot.Detail) -> Result[session_snapshot.Look, Error] {
  session_snapshot.judge(session, session_snapshot.observe(session, context), detail)
}

proc jobs(endpoint: Endpoint) -> Result[Any, Error] {
  let context = session_snapshot.context(endpoint.directory, process_table.rows())
  let names = [entry.name for entry in fs.children(endpoint.directory)? if entry.name.ends_with(".json")]
  var listed: List[Any] = []
  for name in names |> sort() {
    let stored = session_run.load(endpoint.directory, name[..-5])
    continue when stored == null or !owned(endpoint, stored)
    listed += [{job_id: stored.session.id, run_id: session_run.run_id(endpoint.directory, stored)?, owner_generation: endpoint.generation,
                state: look_at(stored.session, context, .State)?.state}]
  }
  Ok(listed)
}

proc status(endpoint: Endpoint, target: Target) -> Result[Any, Error] {
  let stored = current_run(endpoint, target)?
  return Ok(STALE) when stored == null
  let look = look_at(stored.session, session_snapshot.context(endpoint.directory, process_table.rows()), .Full)?
  var shown = json.decode(session_snapshot.snapshot(look, endpoint.directory)?)?.require(Map[Any])?
  shown["state"] = look.state
  shown["job_id"] = target.job_id
  shown["run_id"] = target.run_id
  Ok(shown)
}

proc respond(endpoint: Endpoint, request: Map[Any], in_flight: List[Str], closing: Bool) -> Result[Answer, Error] {
  known_fields(request, ["jsonrpc", "id", "method", "params"], "request", code: -32600)?
  let id = records.field(request, "id")
  return Err(refused("Invalid Request: jsonrpc must be '2.0'", code: -32600)) when records.field(request, "jsonrpc") != "2.0"
  return Err(refused("Invalid Request: id must be a string or finite number", code: -32600)) when !valid_id(id)
  let method = records.text(request, "method") ?? ""
  return Err(refused("Invalid Request: missing method", code: -32600)) when method == ""
  return Err(refused(f"Method not found: {method}", code: -32601)) when method not in PARAMETERS
  return Err(refused("Owner endpoint is shutting down", code: -32000)) when closing
  let given: Any = if "params" in request { request["params"] } else { {} }
  let params = given.require(Map[Any]) ?? { |_| return Err(refused("Invalid params: expected object")) }
  known_fields(params, PARAMETERS[method], f"params ({method})")?
  let result: Any = match method {
    "hello" => {owner_protocol: PROTOCOL, owner_id: endpoint.owner_id, owner_generation: endpoint.generation, capabilities: CAPABILITIES}
    "jobs" => jobs(endpoint)?
    "status" => status(endpoint, target_of(params)?)?
    "command" => {
      let command_id = command_id_of(params)?
      let known = recorded(endpoint.directory, command_id)?
      if command_id in in_flight { {receipt: "pending", command_id} } else { known?.receipt ?? {receipt: "rejected", reason: "unknown-command"} }
    }
    else => { return Ok(Requested(id, command_of(method, params)?)) }
  }
  Ok(Ready(reply(id, result)?))
}

pure valid_id(value: Any) -> Bool {
  value.require(Str) is Ok(_) or value.require(Int) is Ok(_) or value.require(Float) is Ok(_)
}

## Answers one request line. Commands in flight are named by their IDs, because their journal entries look abandoned.
export proc answer(endpoint: Endpoint, line: Str, in_flight: List[Str], closing: Bool) -> Result[Answer, Error] {
  let value = json.decode(line) ?? { |failure| return Ok(Ready(reply_error(null, -32700, f"Parse error: {failure.message}")?)) }
  guard let request = value.require(Map[Any]) else { return Ok(Ready(reply_error(null, -32600, "Invalid Request")?)) }
  let id = records.field(request, "id")
  let shown = if valid_id(id) { id } else { null }
  match respond(endpoint, request, in_flight, closing) {
    Ok(ready) => Ok(ready)
    Err(RpcError.Refused {message, code}) => Ok(Ready(reply_error(shown, code, message)?))
    Err(failure) => Ok(Ready(reply_error(shown, -32603, failure.message)?))
  }
}

## A reply line that carries an error.
export pure reply_error(id: Any, code: Int, message: Str) -> Result[Str, Error] {
  Ok(json.encode({jsonrpc: "2.0", id, error: {code, message}}, field_order: ["jsonrpc", "id", "error"])? + "\n")
}

## The receipt of a command whose ID is in flight for another request.
export pure conflict() -> Any {
  {receipt: "rejected", reason: "command-id-conflict"}
}

## Decides whether a command has to run. The process that runs it writes the given admitted entry just before its effect.
export proc begin(endpoint: Endpoint, command: Control) -> Result[Start, Error] {
  let known = recorded(endpoint.directory, command.command_id)?
  if known != null { return Ok(Settled(if known.request_hash in ["", command.request_hash] { known.receipt } else { conflict() })) }
  let stored = current_run(endpoint, command.target)?
  return Ok(Settled(record_result(endpoint, command, STALE)?)) when stored == null
  Ok(Run(json.encode({
    method: command.method, cwd: stored.session.cwd, job_id: command.target.job_id, text: command.text,
    journal: journal_of(endpoint.directory, endpoint.owner_id).display(),
    admitted: entry_of(endpoint, command, "admitted", "target", command.target),
  })?))
}

## Whether a command may have had its effect: only a journal that can be read proves that it was not admitted.
export proc may_be_admitted(journal: Path, command_id: Str) -> Bool {
  return true when !(journal.parent().exists() ?? false)
  match journaled(journal, command_id) {
    Ok(found) => found != null
    Err(_) => true
  }
}

## The outcome of a command that ran. Without a receipt from its process, the journal tells whether the effect may have happened.
export proc outcome(endpoint: Endpoint, command: Control, output: Str, failure: Str) -> Any {
  let reported = records.object(json.decode(output) ?? null) ?? {}
  return reported when records.text(reported, "receipt") != null
  return uncertain(command.command_id) when may_be_admitted(journal_of(endpoint.directory, endpoint.owner_id), command.command_id)
  {receipt: "rejected", reason: if command.method == "interrupt" { "failed: " + records.head(failure, 240) } else { "rejected" }}
}

## Journals the outcome of a command.
export proc settle(endpoint: Endpoint, command: Control, receipt: Any) -> Result[Unit, Error] {
  let _ = record_result(endpoint, command, receipt)?
  Ok()
}
