##! Reads a JSON-RPC message that XSH's JSON reader refuses although JavaScript clients can send it, and prints it in a form that XSH reads.
##!
##! Half a surrogate pair becomes U+FFFD, a number out of range and anything nested too deeply become null, and the last of repeated members
##! counts. The ID comes back as its own JSON text, because the reply must repeat it.

error RepairError = Invalid

# What an array or object may hold next.
enum Expected { First, Next, Colon, Value, Separator }
type Frame = {object: Bool, name: Str, members: Map[Any], items: List[Any], expected: Expected}

# Deeper than any tool argument and within what XSH's JSON reader takes.
const DEPTH_LIMIT = 100
const NESTING_LIMIT = 1000
const TOKEN = rx"""("(?:[^"\\\x00-\x1F]|\\["\\/bfnrt]|\\u[0-9a-fA-F]{4})*"|-?(?:0|[1-9][0-9]*)(?:\.[0-9]+)?(?:[eE][+-]?[0-9]+)?|true|false|null|[^ \t\r\n])"""
const PIECE = rx"""(\\u[dD][89abAB][0-9a-fA-F]{2}\\u[dD][c-fC-F][0-9a-fA-F]{2}|\\u[0-9a-fA-F]{4}|\\.|[^\\]+)"""
const HALF = rx"""^\\u[dD][89a-fA-F][0-9a-fA-F]{2}$"""

var stack: List[Frame] = []
var message: Any = null
var ended = false
var id: Str? = null
var request_id: Str? = null

pure invalid() -> Error {
  RepairError.Invalid("invalid MCP JSON")
}

pure text_of(token: Str) -> Result[Str, Error] {
  let whole = [if HALF.matches(piece.text) { r"\uFFFD" } else { piece.text } for piece in PIECE.find(token)].join("")
  json.decode(whole)?.require(Str)
}

pure scalar(token: Str) -> Result[Any, Error] {
  if token.starts_with("\"") { return Ok(text_of(token)?) }
  return Ok(json.decode(token) ?? null) when token in ["true", "false", "null"] or token.starts_with("-") or token[..1] in "0123456789"
  Err(invalid())
}

# RAW is the text of a scalar, which a value loses when XSH cannot hold it.
proc keep(value: Any, raw: Str?) -> Result[Unit, Error] {
  if stack == [] {
    message = value
    ended = true
    return Ok()
  }
  let at = stack.len() - 1
  let frame = stack[at]
  if frame.object {
    if at == 0 and frame.name == "id" { id = raw ?? json.encode(value)? }
    if at == 1 and stack[0].name == "params" and frame.name == "requestId" { request_id = raw ?? json.encode(value)? }
    stack[at] = {...frame, members: frame.members.set(frame.name, value), expected: Separator}
  } else {
    stack[at] = {...frame, items: frame.items + [value], expected: Separator}
  }
  Ok()
}

proc close(frame: Frame, token: Str) -> Result[Unit, Error] {
  return Err(invalid()) when token != (if frame.object { "}" } else { "]" })
  stack = stack[..-1]
  keep(if stack.len() >= DEPTH_LIMIT { null } else if frame.object { frame.members } else { frame.items }, null)
}

proc begin(token: Str) -> Result[Unit, Error] {
  return keep(scalar(token)?, token) when token not in ["{", "["]
  return Err(invalid()) when stack.len() >= NESTING_LIMIT
  stack += [Frame(object: token == "{", name: "", members: {}, items: [], expected: First)]
  Ok()
}

proc take(token: Str) -> Result[Unit, Error] {
  if stack == [] { return if ended { Err(invalid()) } else { begin(token) } }
  let at = stack.len() - 1
  let frame = stack[at]
  if token in ["}", "]"] { return if frame.expected in [First, Separator] { close(frame, token) } else { Err(invalid()) } }
  match frame.expected {
    Separator => {
      return Err(invalid()) when token != ","
      stack[at] = {...frame, expected: Next}
    }
    Colon => {
      return Err(invalid()) when token != ":"
      stack[at] = {...frame, expected: Value}
    }
    Value => { return begin(token) }
    else => {
      return begin(token) when !frame.object
      return Err(invalid()) when !token.starts_with("\"")
      stack[at] = {...frame, name: text_of(token)?, expected: Colon}
    }
  }
  Ok()
}

proc repair() -> Result[Str, Error] {
  for found in TOKEN.find(io.stdin_bytes()?.decode_lossy()) { take(found.text)? }
  return Err(invalid()) when !ended
  let read = message.require(Map[Any]) ?? { |_| return Err(invalid()) }
  var shown = {name: read[name] for name in ["jsonrpc", "method", "params"] if name in read}
  let own = if (shown.get("method") ?? null) == "notifications/cancelled" { request_id } else { id }
  if own != null { shown["id"] = own }
  json.encode(shown)
}

match repair() {
  Ok(text) => io.write_stdout(text + "\n")?
  Err(failure) => {
    io.write_stderr(f"{failure.message}\n")?
    exit 1
  }
}
