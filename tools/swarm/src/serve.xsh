##! The tools of an agent that works in a boxes environment, as an MCP server on standard input and output.
##!
##! They are meant to be the agent's only tools, so that nothing it does acts on this machine.

use environment
use text

type Argument = {name: Str, kind: Str, required: Bool, help: Str}
type Tool = {name: Str, summary: Str, arguments: List[Argument]}

type Call = {name: Str, arguments: Any}
type RunArguments = {command: Str, seconds: Int?}
type GitArguments = {args: List[Str]}
type ReadArguments = {path: Str, line: Int?}
type WriteArguments = {path: Str, content: Str}
type EditArguments = {path: Str, old: Str, new: Str}
type ListArguments = {path: Str?}
type SearchArguments = {pattern: Str, path: Str?}

# What one answer may add to the agent's context, and how much of that is kept for saying what was left out.
const ANSWER_BYTES = 32768
const NOTE_BYTES = 256
# How much of a file one answer shows, which leaves room for saying where to go on.
const PAGE_BYTES = 32000
const DEFAULT_SECONDS = 120
const LONGEST_SECONDS = 3600
const INVALID_PARAMS = -32602
const UNKNOWN_METHOD = -32601
const PATH_HELP = "relative to the workspace, or absolute inside the environment"

const TOOLS: List[Tool] = [
  Tool(name: "run", summary: "Run a line of POSIX shell in the workspace. Returns its output and errors together, and its exit status. It reads no input. When it ends or its time is up, what it left running in the background is ended too.", arguments: [
    Argument(name: "command", kind: "string", required: true, help: "the shell command"),
    Argument(name: "seconds", kind: "integer", required: false, help: "its time limit, 120 unless given and at most 3600"),
  ]),
  Tool(name: "git", summary: "Run Git in the workspace, without a shell.", arguments: [
    Argument(name: "args", kind: "array", required: true, help: "the arguments after git, such as [\"commit\", \"-m\", \"fix: handle empty input\"]"),
  ]),
  Tool(name: "read", summary: "Read a text file, from a line on. Long files are cut, and the answer says where to go on.", arguments: [
    Argument(name: "path", kind: "string", required: true, help: PATH_HELP),
    Argument(name: "line", kind: "integer", required: false, help: "the first line to return, 1 unless given"),
  ]),
  Tool(name: "write", summary: "Replace a file with new content, or make it and its directories.", arguments: [
    Argument(name: "path", kind: "string", required: true, help: PATH_HELP),
    Argument(name: "content", kind: "string", required: true, help: "the whole new content"),
  ]),
  Tool(name: "edit", summary: "Replace one exact piece of a text file. Fails unless the old text occurs exactly once.", arguments: [
    Argument(name: "path", kind: "string", required: true, help: PATH_HELP),
    Argument(name: "old", kind: "string", required: true, help: "the text to replace"),
    Argument(name: "new", kind: "string", required: true, help: "the text to put there"),
  ]),
  Tool(name: "list", summary: "List a directory: the kind and name of each entry, as JSON.", arguments: [
    Argument(name: "path", kind: "string", required: false, help: "the workspace unless given"),
  ]),
  Tool(name: "search", summary: "Find lines in the workspace's files, except those that Git ignores.", arguments: [
    Argument(name: "pattern", kind: "string", required: true, help: "an extended regular expression"),
    Argument(name: "path", kind: "string", required: false, help: "a file or directory to look in"),
  ]),
]

pure schema(tool: Tool) -> Map[Any] {
  var properties: Map[Any] = {}
  for argument in tool.arguments {
    var property: Map[Any] = {type: argument.kind, description: argument.help}
    if argument.kind == "array" { property["items"] = {type: "string"} }
    properties[argument.name] = property
  }
  {type: "object", properties: properties, required: [argument.name for argument in tool.arguments if argument.required], additionalProperties: false}
}

pure described(tool: Tool) -> Map[Any] {
  {name: tool.name, description: tool.summary, inputSchema: schema(tool)}
}

# The start and the end of something long. The end matters most in what a command prints.
pure cut(data: Bytes) -> Bytes {
  if data.len() <= ANSWER_BYTES { return data }
  let kept = ANSWER_BYTES - NOTE_BYTES
  let start = kept / 4
  bytes.concat([data.slice(0, start), bytes.from_text(f"\n[{data.len() - kept} bytes left out here]\n"), data.slice(data.len() - kept + start)])
}

# Any answer in the form in which an agent gets it. It is cut again because what cannot be shown takes more room when it is spelled out.
pure shown(data: Bytes) -> Str {
  let spelled = text.escaped(text.decoded(cut(data)))
  text.decoded(cut(bytes.from_text(spelled)))
}

# What tells an agent that it does not see everything that was printed.
pure dropped(reply: environment.Reply) -> Str {
  if reply.cut { f"\n[it printed more than {reply.output.len()} bytes, or exited 123, the code boxes uses when output passed that limit; what followed was dropped]" } else { "" }
}

pure ended(reply: environment.Reply, seconds: Int) -> Bytes {
  let complaint = if reply.errors.trim() == "" { "" } else { f"\n{reply.errors.trim()}" }
  let how = if reply.timed_out { f"ended after {seconds} seconds" } else { f"exit status {reply.status}" }
  bytes.concat([reply.output, bytes.from_text(f"{complaint}{dropped(reply)}\n[{how}]")])
}

proc read_from(target: environment.Environment, location: Str, line: Int) -> Result[Bytes, Error] {
  let reply = environment.read(target, location, environment.FILE_BYTES)?
  let lines = text.decoded(reply.output).split("\n")
  if line < 1 or line > lines.len() { return Err(environment.EnvironmentError.Refused(f"line must be from 1 to {lines.len()}")) }
  var out = ""
  var next = line
  while next <= lines.len() and (next == line or out.byte_len() + lines[next - 1].byte_len() < PAGE_BYTES) {
    out += if next == line { lines[next - 1] } else { f"\n{lines[next - 1]}" }
    next += 1
  }
  let page = bytes.from_text(out)
  let note = if page.len() > PAGE_BYTES {
    f"\n[line {line} is cut here; read the rest with run]"
  } else if next <= lines.len() {
    f"\n[cut before line {next}]"
  } else if reply.cut {
    f"\n[the file goes on after {environment.FILE_BYTES} bytes; read the rest with run]"
  } else {
    ""
  }
  Ok(bytes.concat([page.slice(0, PAGE_BYTES), bytes.from_text(note)]))
}

proc edit_piece(target: environment.Environment, wanted: EditArguments) -> Result[Bytes, Error] {
  let reply = environment.read(target, wanted.path, environment.FILE_BYTES)?
  if reply.cut { return Err(environment.EnvironmentError.Refused(f"{wanted.path} is larger than {environment.FILE_BYTES} bytes")) }
  let current = match reply.output.utf8() {
    Ok(found) => found
    Err(_) => { return Err(environment.EnvironmentError.Refused(f"{wanted.path} is not UTF-8 text")) }
  }
  let count = if wanted.old == "" { 0 } else { current.split(wanted.old).len() - 1 }
  if count != 1 { return Err(environment.EnvironmentError.Refused(f"the old text occurs {count} times in {wanted.path}, not once")) }
  environment.write(target, wanted.path, bytes.from_text(current.replace(wanted.old, with: wanted.new)))?
  Ok(bytes.from_text("edited"))
}

proc perform(target: environment.Environment, call: Call) -> Result[Bytes, Error] {
  match call.name {
    "run" => {
      let wanted = call.arguments.require(RunArguments)?
      let seconds = wanted.seconds ?? DEFAULT_SECONDS
      if seconds < 1 or seconds > LONGEST_SECONDS { return Err(environment.EnvironmentError.Refused(f"seconds must be from 1 to {LONGEST_SECONDS}")) }
      Ok(ended(environment.command(target, wanted.command, environment.Bounds(seconds:, bytes: environment.FILE_BYTES))?, seconds))
    }
    "git" => {
      let bounds = environment.Bounds(seconds: DEFAULT_SECONDS, bytes: environment.FILE_BYTES)
      Ok(ended(environment.git(target, call.arguments.require(GitArguments)?.args, bounds)?, bounds.seconds))
    }
    "read" => {
      let wanted = call.arguments.require(ReadArguments)?
      read_from(target, wanted.path, wanted.line ?? 1)
    }
    "write" => {
      let wanted = call.arguments.require(WriteArguments)?
      environment.write(target, wanted.path, bytes.from_text(wanted.content))?
      Ok(bytes.from_text("written"))
    }
    "edit" => edit_piece(target, call.arguments.require(EditArguments)?)
    "list" => {
      let entries = environment.list(target, call.arguments.require(ListArguments)?.path ?? ".")?
      Ok(bytes.from_text([json.encode(entry)? for entry in entries].join("\n")))
    }
    "search" => {
      let wanted = call.arguments.require(SearchArguments)?
      let reply = environment.search(target, wanted.pattern, wanted.path ?? ".", environment.SHORT)?
      Ok(if reply.output.is_empty() { bytes.from_text("nothing matches") } else { bytes.concat([reply.output, bytes.from_text(dropped(reply))]) })
    }
    else => Err(environment.EnvironmentError.Refused(f"there is no tool {call.name}"))
  }
}

proc accepted(target: environment.Environment, allow_native: Bool) -> Result[Unit, Error] {
  let _ = environment.require_isolation(target, allow_native)?
  Ok()
}

proc answer(id: Any, outcome: Map[Any]) -> Result[Unit, Error] {
  var message: Map[Any] = {jsonrpc: "2.0", id: id}
  for {key, value} in outcome { message[key] = value }
  io.write_stdout(json.encode(message)? + "\n")?
  io.flush_stdout()
}

## Answer an agent's calls until its input ends. Nothing is sent to the environment before the first call, and no call is
## carried out unless the environment is isolated or `allow_native` is given.
export proc serve(target: environment.Environment, allow_native: Bool) -> Result[Unit, Error] {
  var checked = false
  loop {
    let line = io.stdin_line()?
    # A message is never empty, so this is the end.
    if line == "" { return Ok() }
    let message = json.decode(line)?.require(Map[Any])?
    if "id" not in message { continue }
    let id = message["id"]
    match (message.get("method") ?? null).require(Str) ?? "" {
      "initialize" => answer(id, {result: {protocolVersion: "2025-06-18", capabilities: {tools: {listChanged: false}}, serverInfo: {name: "environment", version: "1"}}})?
      "ping" => answer(id, {result: {pong: true}})?
      "tools/list" => answer(id, {result: {tools: [described(tool) for tool in TOOLS]}})?
      "tools/call" => match (message.get("params") ?? null).require(Call) {
        Ok(call) => {
          let allowed: Result[Unit, Error] = if checked { Ok() } else { accepted(target, allow_native) }
          checked = allowed is Ok(_)
          let outcome: Result[Bytes, Error] = match allowed {
            Ok(_) => perform(target, call)
            Err(failure) => Err(failure)
          }
          let said = match outcome {
            Ok(found) => found
            Err(failure) => bytes.from_text(failure.message)
          }
          answer(id, {result: {content: [{type: "text", text: shown(said)}], isError: outcome is Err(_)}})?
        }
        Err(failure) => answer(id, {error: {code: INVALID_PARAMS, message: failure.message}})?
      }
      else => answer(id, {error: {code: UNKNOWN_METHOD, message: "unknown method"}})?
    }
  }
  Ok()
}
