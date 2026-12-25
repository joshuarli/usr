##! Calls the owner endpoint of a running bridge server and prints its answer as JSON.

use bridge_access
use json_record as records
use lane_git
use owner_endpoint

error OwnerError = Usage | Invalid

type Flags = Map[Str]
type Call = {params: Any, flags: Flags}

const USAGE = "usage: subagent-bridge owner <hello|jobs|status|steer|interrupt|resume|command> --repo <dir> --owner <owner_id> [options]"
const TARGETED = ["status", "steer", "interrupt", "resume"]
const COMMANDED = ["steer", "interrupt", "resume", "command"]
const TEXTS: Map[Str] = {steer: "note", resume: "feedback"}
const REPOSITORY = ["--repo"]
const OWNER = ["--owner"]
const TIMEOUT = ["--timeout"]
const JOB = ["--job", "--job-id"]
const RUN = ["--run", "--run-id"]
const GENERATION = ["--generation", "--owner-generation"]
const COMMAND = ["--command", "--command-id"]
const POSITIVE = rx"^[1-9][0-9]*$"
const DEFAULT_TIMEOUT = 10000
const CHUNK = 65536

pure invalid(message: Str) -> Error {
  OwnerError.Invalid(message)
}

pure flags_of(argv: List[Str]) -> Result[Flags, Error] {
  var flags: Flags = {}
  for index in range(argv.len()) {
    continue when index % 2 == 1
    let name = argv[index]
    return Err(invalid(f"Unexpected argument: {name}")) when !name.starts_with("--")
    return Err(invalid(f"Missing value for {name}")) when index + 1 == argv.len()
    return Err(invalid(f"Duplicate flag: {name}")) when name in flags
    flags[name] = argv[index + 1]
  }
  Ok(flags)
}

pure one_of(flags: Flags, names: List[Str]) -> Result[Str?, Error] {
  let given = [flags[name] for name in names if name in flags]
  return Err(invalid(f"Conflicting flags: {names.join(", ")}")) when given.len() > 1
  Ok(if given == [] { null } else { given[0] })
}

pure required(flags: Flags, label: Str, names: List[Str]) -> Result[Str, Error] {
  let value = one_of(flags, names)? ?? ""
  return Err(invalid(f"Missing required {label} flag ({names[0]})")) when value == ""
  Ok(value)
}

pure positive(text: Str, refusal: Str) -> Result[Int, Error] {
  return Err(invalid(refusal)) when !POSITIVE.matches(text)
  Ok(text.parse_int() ?? { |_| return Err(invalid(refusal)) })
}

proc text_of(flags: Flags, name: Str) -> Result[Str, Error] {
  let inline = one_of(flags, [f"--{name}"])?
  let location = one_of(flags, [f"--{name}-file"])?
  return Err(invalid(f"Pass either --{name} or --{name}-file, not both")) when inline != null and location != null
  if inline != null { return Ok(inline) }
  if location != null { return records.read_file(path.absolute(fp"{location}")?) }
  Err(invalid(f"Missing required --{name} or --{name}-file"))
}

proc params_of(method: Str, flags: Flags) -> Result[Any, Error] {
  var known = [@REPOSITORY, @OWNER, @TIMEOUT]
  var params: Map[Any] = {}
  if method in TARGETED {
    known += [@JOB, @RUN, @GENERATION]
    params["target"] = {
      job_id: required(flags, "job_id", JOB)?, run_id: required(flags, "run_id", RUN)?,
      owner_generation: positive(required(flags, "generation", GENERATION)?, "Invalid --generation: expected positive integer")?,
    }
  }
  if method in COMMANDED {
    known += COMMAND
    params["command_id"] = required(flags, "command_id", COMMAND)?
  }
  if method in TEXTS {
    let name = TEXTS[method]
    known += [f"--{name}", f"--{name}-file"]
    params[name] = text_of(flags, name)?
  }
  for {key} in flags { return Err(invalid(f"Unknown flag: {key}")) when key not in known }
  Ok(params)
}

# The socket an owner's discovery file names.
proc socket_of(repository: Str, owner_id: Str) -> Result[Path, Error] {
  return Err(invalid("Invalid owner_id")) when !owner_endpoint.is_owner_id(owner_id)
  let directory = lane_git.state_directory(path.absolute(fp"{repository}")?)?
  let record = records.read(owner_endpoint.owner_directory(directory) / f"{owner_id}.json")?.require(Map[Any]) ?? { |_| return Err(invalid("Invalid owner metadata file")) }
  let protocol = records.field(record, "owner_protocol")
  return Err(invalid(f"Unsupported owner_protocol: {json.encode(protocol)?}")) when protocol != owner_endpoint.PROTOCOL
  return Err(invalid("Owner metadata id mismatch")) when records.field(record, "owner_id") != owner_id
  return Err(invalid("Invalid owner metadata generation")) when (records.integer(record, "owner_generation") ?? 0) < 1
  return Err(invalid("Invalid owner metadata pid")) when (records.integer(record, "pid") ?? 0) < 1
  let socket = records.text(record, "socket") ?? ""
  return Err(invalid("Invalid owner metadata socket path")) when socket == ""
  return Err(invalid("Invalid owner metadata capabilities")) when records.field(record, "capabilities").require(List[Any]) is Err(_)
  Ok(fp"{socket}")
}

proc exchange(socket: Path, line: Str, limit: Int) -> Result[Str, Error] {
  let expired = invalid(f"Owner RPC timed out after {limit}ms")
  let deadline = time.now() + limit
  let fd = unix.connect_stream(socket, time.millis(limit))?
  defer { unix.close_fd(fd)? }
  unix.write_all_fd(fd, bytes.from_text(line))?
  var held = b""
  while true {
    let left = deadline - time.now()
    return Err(expired) when left <= 0 or unix.poll_fds([{fd, events: ["readable"]}], timeout: time.millis(left))? == []
    let chunk = unix.read_fd(fd, CHUNK)?
    held = bytes.concat([held, chunk])
    let end = held.find(b"\n")
    if end != null { return Ok(held[..end].decode_lossy()) }
    if chunk.is_empty() {
      return Err(invalid("Owner socket closed before replying")) when held.is_empty()
      return Ok(held.decode_lossy())
    }
  }
  Err(expired)
}

proc call(socket: Path, method: Str, params: Any, limit: Int) -> Result[Any, Error] {
  let id = records.uuid()?
  let answer = exchange(socket, json.encode({jsonrpc: "2.0", id, method, params})? + "\n", limit)?
  let refusal = invalid("Invalid JSON-RPC response from owner endpoint")
  let response = json.decode(answer)?.require(Map[Any]) ?? { |_| return Err(refusal) }
  return Err(refusal) when records.field(response, "jsonrpc") != "2.0" or records.field(response, "id") != id
  return Ok(records.field(response, "result")) when "error" not in response
  let failure = records.object(response["error"]) ?? {}
  Err(invalid(records.text(failure, "message") ?? "Malformed JSON-RPC error from owner endpoint"))
}

proc run_command(argv: List[Str]) -> Result[Unit, Error] {
  bridge_access.require_parent()?
  if argv == [] { return io.write_stdout(USAGE + "\n") }
  guard let source = module.path() else { return Err(invalid("owner has no source checkout")) }
  bridge_access.require_configured(source.parent().parent().parent().parent())?
  let method = argv[0]
  bridge_access.require_owner_access(method)?
  return Err(OwnerError.Usage(USAGE)) when method not in [@TARGETED, "hello", "jobs", "command"]
  let flags = flags_of(argv[1..])?
  let repository = required(flags, "repo", REPOSITORY)?
  let owner_id = required(flags, "owner", OWNER)?
  let timeout = one_of(flags, TIMEOUT)?
  let limit = if timeout == null { DEFAULT_TIMEOUT } else { positive(timeout, "Invalid --timeout: expected positive integer ms")? }
  let params = params_of(method, flags)?
  io.write_stdout(json.encode(call(socket_of(repository, owner_id)?, method, params, limit)?, pretty: true)? + "\n")
}

match run_command(args) {
  Ok(_) => exit 0
  Err(failure) => {
    io.write_stderr(f"subagent-bridge: Error: {failure.message}\n")?
    exit 1
  }
}
