##! The tools of a read-only Codex scout, served over MCP on stdin and stdout: read a file, search and list. A scout has no shell.

use json_record as records

error ScoutError = Invalid | Failed

const PROTOCOL = "2025-06-18"
const READ_LIMIT = 131072
const SEARCH_LIMIT = 1048576
const PATTERN_LIMIT = 2000
const SEARCH_TIMEOUT = 10s
const NO_MATCH = 1
const CHUNK = 65536
const UNKNOWN_METHOD = -32601
const NEWLINE = b"\n"
const NUL = rx"\x00"
const TOOLS = r"""[
{"name":"read_file","annotations":{"readOnlyHint":true,"destructiveHint":false,"openWorldHint":false},"description":"Read up to 128 KiB from a regular file. Paths can be relative to the worktree or absolute.","inputSchema":{"type":"object","properties":{"path":{"type":"string"},"offset":{"type":"integer","minimum":0}},"required":["path"],"additionalProperties":false}},
{"name":"search_files","annotations":{"readOnlyHint":true,"destructiveHint":false,"openWorldHint":false},"description":"Search file contents with a ripgrep regular expression. Results include file names and line numbers.","inputSchema":{"type":"object","properties":{"pattern":{"type":"string"},"path":{"type":"string"}},"required":["pattern"],"additionalProperties":false}},
{"name":"list_files","annotations":{"readOnlyHint":true,"destructiveHint":false,"openWorldHint":false},"description":"List files under a path using ripgrep's ignore rules.","inputSchema":{"type":"object","properties":{"path":{"type":"string"}},"additionalProperties":false}}
]"""

proc read_file(location: Path, offset: Int) -> Result[Str, Error] {
  let opened = fs.open_file(location.resolve()?, writable: false)?
  Ok(opened.read_at(offset:, length: READ_LIMIT)?.decode_lossy())
}

proc ripgrep(argv: List[Str]) -> Result[Str, Error] {
  let ran = process.capture(process.command_argv("rg", ["rg", @argv], stdin: b"", timeout: SEARCH_TIMEOUT), max_output: SEARCH_LIMIT)?
  return Ok(ran.stdout.decode_lossy()) when ran.status.ok
  return Ok("") when ran.status.exited() and ran.status.exit_code()? == NO_MATCH
  Err(ScoutError.Failed(f"rg failed: {ran.stderr.decode_lossy().trim()}"))
}

proc perform(params: Map[Any]) -> Result[Str, Error] {
  let given = if "arguments" in params { records.object(params["arguments"]) } else { records.object({}) }
  return Err(ScoutError.Invalid("Invalid arguments")) when given == null
  let location = if "path" in given { records.text(given, "path") ?? "" } else { "." }
  return Err(ScoutError.Invalid("Invalid path")) when location == "" or NUL.matches(location)
  let name = records.text(params, "name") ?? ""
  if name == "read_file" {
    let offset = if "offset" in given { records.integer(given, "offset") ?? -1 } else { 0 }
    return Err(ScoutError.Invalid("Invalid offset")) when offset < 0
    return read_file(fp"{location}", offset)
  }
  return ripgrep(["--files", "--", location]) when name == "list_files"
  let pattern = records.text(given, "pattern")
  if name == "search_files" and pattern != null and pattern.count_chars() <= PATTERN_LIMIT {
    return ripgrep(["--line-number", "--no-heading", "--color", "never", "-e", pattern, "--", location])
  }
  Err(ScoutError.Invalid("Invalid tool or arguments"))
}

proc reply(id: Any, member: Str, value: Any) -> Result[Unit, Error] {
  var message: Map[Any] = {jsonrpc: "2.0", id}
  message[member] = value
  io.write_stdout(json.encode(message)? + "\n")?
  io.flush_stdout()
}

proc answer(line: Str) -> Result[Unit, Error] {
  let message = records.object(json.decode(line) ?? null) ?? {}
  return Ok() when "id" not in message
  let id = message["id"]
  let params = records.object(records.field(message, "params")) ?? {}
  match records.text(message, "method") ?? "" {
    "initialize" => reply(id, "result", {protocolVersion: records.text(params, "protocolVersion") ?? PROTOCOL, capabilities: {tools: {}}, serverInfo: {name: "bridge-scout", version: "1"}})
    "tools/list" => reply(id, "result", {tools: json.decode(TOOLS)?})
    "tools/call" => match perform(params) {
      Ok(text) => reply(id, "result", {content: [{type: "text", text}]})
      Err(failure) => reply(id, "result", {isError: true, content: [{type: "text", text: f"Error: {failure.message}"}]})
    }
    "ping" => reply(id, "result", {})
    else => reply(id, "error", {code: UNKNOWN_METHOD, message: "Method not found"})
  }
}

var input = b""
loop {
  let end = input.find(NEWLINE)
  if end != null {
    let line = input[..end]
    input = input[end + 1..]
    answer(line.decode_lossy())?
    continue
  }
  let chunk = unix.read_fd(0, CHUNK)?
  break when chunk.is_empty()
  input = bytes.concat([input, chunk])
}
answer(input.decode_lossy())? when !input.is_empty()
