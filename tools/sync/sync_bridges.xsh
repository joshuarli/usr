##! Remove or check the OpenCode worker bridge and the agent-mail MCP registration as `opencode-worker.py` and `mail_mcp.py` do.

use sync_json_text

const PI_BRIDGE = "pi-subagent-bridge"
const LEGACY_BRIDGE = "usr-opencode-worker"
const MAIL = "agent-mail"
const LEGACY_MCP = "claude-intercom"
const OPENCODE_PREFIX = "sync: OpenCode worker bridge: "
const MAIL_PREFIX = "sync: agent-mail: "
const OPENCODE_SCHEMA = "https://opencode.ai/config.json"
const LEGACY_TREES = ["agent-intercom-claude", "agent-intercom-codex", "agent-intercom-opencode"]
const LEGACY_SHIMS = ["claude-intercom-hook", "claude-intercom-mcp", "claude-intercom-worker", "cci", "ccim",
                      "codex-intercom-mcp", "codex-intercom-bridge", "coi"]
const LEGACY_MARKERS = ["agent-intercom", "claude-intercom", "codex-intercom", "claude-server.mjs", "codex-server.mjs"]
const LEGACY_PI_KEYS = ["brokerCommand", "brokerArgs", "inboundTrigger", "confirmSend", "usrBrokerProfile"]
const LEGACY_PI_STATE_FILES = ["broker-access.json", "broker-admin.json"]
const LEGACY_PI_STATE_DIRS = ["inbox", "outbox", "opencode-control"]
const LEGACY_PI_SOCKETS = ["remote-gateway.sock"]
const CLAUDE_ENTRY = "{\"type\": \"stdio\", \"command\": \"agent-mail\", \"args\": [\"mcp\"]}"
const PI_ENTRY = "{\"command\": \"agent-mail\", \"args\": [\"mcp\"]}"

## A failure the Python helper reports: `Die` is its handled `ValueError` and `Crash` an uncaught exception whose traceback ends with the message.
export error BridgeError = Die | Crash

## What `opencode-worker.py` reads from its environment; an empty `config_home` or `state_home` means unset, and `path` is the search path for `opencode`.
export type OpencodeEnv = {root: Str, home: Str, config_home: Str, state_home: Str, session: Bool, path: Str}

## What `mail_mcp.py` reads from its environment and the harness switchboard; an empty text means unset.
export type MailEnv = {home: Str, data_home: Str, config_home: Str, claude: Bool, pi: Bool}

type Document = {found: List[sync_json_text.Token], original: Str?}

proc die(message: Str) -> Error {
  BridgeError.Die(message)
}

proc prefixed(prefix: Str, failure: Error) -> Error {
  return failure when failure is BridgeError.Crash
  BridgeError.Die(prefix + failure.message)
}

pure normalized(text: Str) -> Str {
  var parts: List[Str] = []
  for part in text.split("/") {
    if part != "" and part != "." { parts = parts.push(part) }
  }
  let body = parts.join("/")
  if text.starts_with("/") { "/" + body } else if body == "" { "." } else { body }
}

pure basename(text: Str) -> Str {
  var last = ""
  for part in text.split("/") {
    if part != "" and part != "." { last = part }
  }
  last
}

pure strerror(code: Int) -> Str {
  match code {
    1 => "Operation not permitted"
    2 => "No such file or directory"
    13 => "Permission denied"
    17 => "File exists"
    20 => "Not a directory"
    21 => "Is a directory"
    39 => "Directory not empty"
    66 => "Directory not empty"
    else => "Input/output error"
  }
}

pure failure_reason(reason: Str) -> Str {
  if reason == "" { "command failed" } else { reason }
}

proc os_failure(failure: Error, location: Path) -> Error {
  let code = failure.errno ?? 0
  BridgeError.Die(f"[Errno {code}] {strerror(code)}: '{location}'")
}

proc kind_of(location: Path, follow: Bool) -> Str {
  match fs.stat(location, follow_symlinks: follow) {
    Ok(found) => found.kind
    Err(_) => ""
  }
}

proc exists_following(location: Path) -> Bool {
  kind_of(location, true) != ""
}

proc is_file_following(location: Path) -> Bool {
  kind_of(location, true) == "file"
}

proc is_dir_following(location: Path) -> Bool {
  kind_of(location, true) == "dir"
}

proc is_symlink(location: Path) -> Bool {
  kind_of(location, false) == "symlink"
}

proc present_without_following(location: Path) -> Bool {
  kind_of(location, false) != ""
}

proc resolve_from(location: Path, depth: Int) -> Path {
  match location.resolve() {
    Ok(found) => { return found }
    Err(_) => {}
  }
  return location when depth > 40
  if is_symlink(location) {
    let link = match location.readlink() {
      Ok(found) => found
      Err(_) => { return location }
    }
    let next = if link.starts_with(p"/") { link } else { fp"{location.parent()}/{link}" }
    return resolve_from(next.normalize(), depth + 1)
  }
  let parent = location.parent()
  return location when parent == location
  fp"{resolve_from(parent, depth + 1)}/{location.basename()}"
}

proc resolved(location: Path) -> Path {
  resolve_from(location.normalize(), 0)
}

proc read_all(location: Path) -> Result[Str, Error] {
  match location.read_text() {
    Ok(text) => Ok(text)
    Err(failure) => Err(os_failure(failure, location))
  }
}

proc publish(dest: Path, value: Str, mode: Int) -> Result[Unit, Error] {
  let stage = fs.tempdir_in(dest.parent())?
  defer { stage.close()? }
  let file = fp"{stage.host_path()?}/record"
  file.write(value)?
  file.chmod(mode)?
  file.rename(to: dest, overwrite: true)
}

pure is_digit(char: Str) -> Bool {
  char in ["0", "1", "2", "3", "4", "5", "6", "7", "8", "9"]
}

pure hex_value(char: Str) -> Int {
  let digits = "0123456789abcdef".split("")
  var found = -1
  var index = 0
  for digit in digits {
    if digit == char.lower() { found = index }
    index += 1
  }
  found
}

proc is_control(char: Str) -> Bool {
  (bytes.from_text(char).byte_at(0) ?? 255) < 32
}

proc json_failure(chars: List[Str], message: Str, at: Int) -> Error {
  var line = 1
  var last = -1
  var index = 0
  while index < at {
    if chars[index] == "\n" {
      line += 1
      last = index
    }
    index += 1
  }
  let column = if line > 1 { at - last } else { at + 1 }
  die(f"{message}: line {line} column {column} (char {at})")
}

pure skip_space(chars: List[Str], start: Int) -> Int {
  var index = start
  while index < chars.len() and chars[index] in [" ", "\t", "\n", "\r"] { index += 1 }
  index
}

pure word_at(chars: List[Str], at: Int, word: Str) -> Bool {
  let letters = word.split("")
  return false when at + letters.len() > chars.len()
  chars[at..at + letters.len()] == letters
}

proc scan_number(chars: List[Str], start: Int) -> Result[Int, Error] {
  let size = chars.len()
  var index = start
  if chars[index] == "-" {
    index += 1
    return Err(json_failure(chars, "Expecting value", start)) when index >= size
  }
  if is_digit(chars[index]) and chars[index] != "0" {
    index += 1
    while index < size and is_digit(chars[index]) { index += 1 }
  } else if chars[index] == "0" {
    index += 1
  } else {
    return Err(json_failure(chars, "Expecting value", start))
  }
  if index + 1 < size and chars[index] == "." and is_digit(chars[index + 1]) {
    index += 2
    while index < size and is_digit(chars[index]) { index += 1 }
  }
  if index + 1 < size and chars[index] in ["e", "E"] {
    let mark = index
    index += 1
    if index + 1 < size and chars[index] in ["-", "+"] { index += 1 }
    while index < size and is_digit(chars[index]) { index += 1 }
    if !is_digit(chars[index - 1]) { index = mark }
  }
  Ok(index)
}

proc scan_string(chars: List[Str], start: Int) -> Result[Int, Error] {
  let size = chars.len()
  let begin = start - 1
  var index = start
  while true {
    var closed = false
    while index < size {
      let char = chars[index]
      if char == "\"" or char == "\\" {
        closed = true
        break
      }
      return Err(json_failure(chars, "Invalid control character at", index)) when is_control(char)
      index += 1
    }
    return Err(json_failure(chars, "Unterminated string starting at", begin)) when !closed
    let next = index + 1
    return Ok(next) when chars[index] == "\""
    return Err(json_failure(chars, "Unterminated string starting at", begin)) when next == size
    if chars[next] != "u" {
      return Err(json_failure(chars, "Invalid \\escape", next - 1)) when chars[next] not in ["\"", "\\", "/", "b", "f", "n", "r", "t"]
      index = next + 1
      continue
    }
    let digits = next + 1
    return Err(json_failure(chars, "Invalid \\uXXXX escape", next)) when digits + 4 >= size
    var code = 0
    for offset in range(4) {
      let value = hex_value(chars[digits + offset])
      return Err(json_failure(chars, "Invalid \\uXXXX escape", next)) when value < 0
      code = code * 16 + value
    }
    index = digits + 4
    if code >= 55296 and code < 56320 and index + 6 < size and chars[index] == "\\" and chars[index + 1] == "u" {
      for offset in range(4) {
        return Err(json_failure(chars, "Invalid \\uXXXX escape", index + 1)) when hex_value(chars[index + 2 + offset]) < 0
      }
      index += 6
    }
  }
  Ok(index)
}

proc scan_object(chars: List[Str], start: Int) -> Result[Int, Error] {
  let size = chars.len()
  var index = skip_space(chars, start)
  if index >= size or chars[index] != "}" {
    while true {
      return Err(json_failure(chars, "Expecting property name enclosed in double quotes", index)) when index >= size or chars[index] != "\""
      index = skip_space(chars, scan_string(chars, index + 1)?)
      return Err(json_failure(chars, "Expecting ':' delimiter", index)) when index >= size or chars[index] != ":"
      index = skip_space(chars, index + 1)
      index = skip_space(chars, scan_value(chars, index)?)
      break when index < size and chars[index] == "}"
      return Err(json_failure(chars, "Expecting ',' delimiter", index)) when index >= size or chars[index] != ","
      let comma = index
      index = skip_space(chars, index + 1)
      return Err(json_failure(chars, "Illegal trailing comma before end of object", comma)) when index < size and chars[index] == "}"
    }
  }
  Ok(index + 1)
}

proc scan_array(chars: List[Str], start: Int) -> Result[Int, Error] {
  let size = chars.len()
  var index = skip_space(chars, start)
  if index >= size or chars[index] != "]" {
    while true {
      index = skip_space(chars, scan_value(chars, index)?)
      break when index < size and chars[index] == "]"
      return Err(json_failure(chars, "Expecting ',' delimiter", index)) when index >= size or chars[index] != ","
      let comma = index
      index = skip_space(chars, index + 1)
      return Err(json_failure(chars, "Illegal trailing comma before end of array", comma)) when index < size and chars[index] == "]"
    }
  }
  Ok(index + 1)
}

proc scan_value(chars: List[Str], at: Int) -> Result[Int, Error] {
  return Err(json_failure(chars, "Expecting value", at)) when at >= chars.len()
  let char = chars[at]
  return scan_string(chars, at + 1) when char == "\""
  return scan_object(chars, at + 1) when char == "{"
  return scan_array(chars, at + 1) when char == "["
  for word in ["null", "true", "false", "NaN", "Infinity", "-Infinity"] {
    return Ok(at + word.count_chars()) when word_at(chars, at, word)
  }
  scan_number(chars, at)
}

proc python_json_error(text: Str) -> Str? {
  let chars = text.split("")
  match scan_value(chars, skip_space(chars, 0)) {
    Err(failure) => failure.message
    Ok(end) => {
      let after = skip_space(chars, end)
      if after == chars.len() { null } else { json_failure(chars, "Extra data", after).message }
    }
  }
}

proc parse_body(text: Str) -> Result[List[sync_json_text.Token], Error] {
  match sync_json_text.tokens(text) {
    Ok(found) => Ok(found)
    Err(failure) => Err(die(python_json_error(text) ?? failure.message))
  }
}

proc parse(text: Str) -> Result[List[sync_json_text.Token], Error] {
  parse_body(if text.starts_with("\u{feff}") { text[1..text.count_chars()] } else { text })
}

proc parse_str(text: Str) -> Result[List[sync_json_text.Token], Error] {
  return Err(die("Unexpected UTF-8 BOM (decode using utf-8-sig): line 1 column 1 (char 0)")) when text.starts_with("\u{feff}")
  parse_body(text)
}

proc is_text(found: List[sync_json_text.Token], at: Int, text: Str) -> Bool {
  found[at].kind == "str" and found[at].text == text
}

proc items(found: List[sync_json_text.Token], start: Int) -> List[Int] {
  var listed: List[Int] = []
  var index = start + 1
  while found[index].kind != "]" {
    listed = listed.push(index)
    let end = sync_json_text.value_end(found, index)
    index = if found[end].kind == "," { end + 1 } else { end }
  }
  listed
}

proc is_zero(found: List[sync_json_text.Token], at: Int) -> Bool {
  let item = found[at]
  return (item.text.parse_float() ?? 1.0) == 0.0 when item.kind == "num"
  false
}

proc is_none_or_false(found: List[sync_json_text.Token], at: Int) -> Bool {
  let item = found[at]
  return true when item.kind == "lit" and item.text != "true"
  is_zero(found, at)
}

proc truthy(found: List[sync_json_text.Token], at: Int) -> Bool {
  let item = found[at]
  return item.text != "" when item.kind == "str"
  return item.text == "true" when item.kind == "lit"
  return !is_zero(found, at) when item.kind == "num"
  return found[at + 1].kind != "}" when item.kind == "{"
  found[at + 1].kind != "]"
}

proc python_type(found: List[sync_json_text.Token], at: Int) -> Str {
  let item = found[at]
  return "dict" when item.kind == "{"
  return "list" when item.kind == "["
  return "NoneType" when item.kind == "lit" and item.text == "null"
  return "bool" when item.kind == "lit"
  return "float" when item.kind == "num" and ("." in item.text or "e" in item.text or "E" in item.text)
  "int"
}

proc entry_of(found: List[sync_json_text.Token], servers: Int?, name: Str) -> Int? {
  let at = if let object = servers { sync_json_text.lookup(found, object, name) } else { return null }
  let index = if let value = at { value } else { return null }
  return null when found[index].kind == "lit" and found[index].text == "null"
  index
}

proc compact(found: List[sync_json_text.Token], at: Int) -> Result[Str, Error] {
  let kind = found[at].kind
  if kind == "{" {
    var parts: List[Str] = []
    let ordered = sync_json_text.members(found, at) |> sort-by .key
    for member in ordered {
      let key = sync_json_text.render([sync_json_text.Token(kind: "str", text: member.key)], true)?
      parts = parts.push(key + ":" + compact(found, member.value)?)
    }
    return Ok("{" + parts.join(",") + "}")
  }
  if kind == "[" {
    var parts: List[Str] = []
    for index in items(found, at) {
      parts = parts.push(compact(found, index)?)
    }
    return Ok("[" + parts.join(",") + "]")
  }
  sync_json_text.render([found[at]], true)
}

proc json_object_in(file: Path, label: Str) -> Result[Document, Error] {
  return Err(die(f"refusing symlinked {label} configuration: {file}")) when is_symlink(file)
  return Ok(Document(found: parse("{}")?, original: null)) when !exists_following(file)
  let text = read_all(file)?
  let found = match parse(text) {
    Ok(tokens) => tokens
    Err(failure) => { return Err(die(f"cannot parse {file}: {failure.message}")) }
  }
  return Err(die(f"{file} must contain an object")) when found[0].kind != "{"
  Ok(Document(found: found, original: text))
}

proc write_json(file: Path, found: List[sync_json_text.Token], original: Str?, concurrent: Str) -> Result[Unit, Error] {
  file.parent().mkdir(parents: true)?
  let payload = sync_json_text.render(found, false)? + "\n"
  return Ok() when original == payload
  if let before = original {
    return Err(die(concurrent)) when read_all(file)? != before
  }
  let mode = if original != null and exists_following(file) { fs.stat(file, follow_symlinks: true)?.mode.bit_and(4095) } else { 384 }
  publish(file, payload, mode)
}

proc remove_file(location: Path) -> Result[Unit, Error] {
  if kind_of(location, false) == "dir" {
    let host = system.uname()?
    let code = if host.sysname == "Darwin" { 1 } else { 21 }
    return Err(die(f"[Errno {code}] {strerror(code)}: '{location}'"))
  }
  match location.unlink() {
    Ok(_) => Ok()
    Err(failure) => if failure.errno == 2 { Ok() } else { Err(os_failure(failure, location)) }
  }
}

proc which(name: Str, search: Str) -> Path? {
  for directory in search.split(":") {
    let candidate = if directory == "" { Path(name) } else { fp"{directory}/{name}" }
    let found = fs.stat(candidate, follow_symlinks: true)
    if found is Ok(_) {
      if kind_of(candidate, true) == "file" and fs.executable((found?).mode) { return candidate }
    }
  }
  null
}

proc load_owner(ctx: OpencodeEnv) -> Result[Str?, Error] {
  let owner = Path(owner_path(ctx))
  return Err(die(f"refusing symlinked MCP ownership record: {owner}")) when is_symlink(owner)
  return Ok(null) when !exists_following(owner)
  let found = parse_str(read_all(owner)?)?
  let invalid = die(f"invalid MCP ownership record: {owner}")
  return Err(invalid) when found[0].kind != "{"
  let schema = if let at = sync_json_text.lookup(found, 0, "schema") { at } else { return Err(invalid) }
  let one = found[schema].kind == "num" and (found[schema].text.parse_float() ?? 0.0) == 1.0
  return Err(invalid) when !one and !(found[schema].kind == "lit" and found[schema].text == "true")
  let recorded = if let at = sync_json_text.lookup(found, 0, "fingerprint") { at } else { return Err(invalid) }
  let text = found[recorded].text
  if found[recorded].kind == "str" {
    return Err(invalid) when !regex.compile("^[0-9a-f]{64}$")?.matches(text)
    return Ok(text)
  }
  return Ok(null) when found[recorded].kind == "num" and regex.compile("^[1-9][0-9]{63}$")?.matches(text)
  Err(invalid)
}

pure owner_path(ctx: OpencodeEnv) -> Str {
  let base = if ctx.state_home == "" { normalized(ctx.home) + "/.local/state" } else { ctx.state_home }
  normalized(base + "/sync/opencode-mcp-owner.json")
}

pure config_path(ctx: OpencodeEnv) -> Str {
  let base = if ctx.config_home == "" { normalized(ctx.home) + "/.config" } else { ctx.config_home }
  normalized(base + "/opencode/opencode.json")
}

proc owned_entry(ctx: OpencodeEnv, found: List[sync_json_text.Token], at: Int) -> Result[Bool, Error] {
  return Ok(false) when found[at].kind != "{"
  for member in sync_json_text.members(found, at) {
    return Ok(false) when member.key not in ["type", "command", "codemode"]
  }
  if let kind = sync_json_text.lookup(found, at, "type") {
    return Ok(false) when !is_text(found, kind, "local")
  }
  if let codemode = sync_json_text.lookup(found, at, "codemode") {
    return Ok(false) when !is_none_or_false(found, codemode)
  }
  let command = if let value = sync_json_text.lookup(found, at, "command") { value } else { return Ok(false) }
  return Ok(false) when found[command].kind != "["
  let parts = items(found, command)
  if parts.len() == 2 and is_text(found, parts[0], PI_BRIDGE) and is_text(found, parts[1], "mcp") {
    return Ok(true)
  }
  return Ok(false) when parts.len() != 3
  if found[parts[0]].kind != "str" {
    let name = python_type(found, parts[0])
    return Err(BridgeError.Crash(f"TypeError: argument should be a str or an os.PathLike object where __fspath__ returns a str, not '{name}'"))
  }
  return Ok(false) when basename(found[parts[0]].text) != "node"
  return Ok(false) when !is_text(found, parts[1], "--experimental-strip-types")
  return Ok(false) when found[parts[2]].kind != "str"
  let server = found[parts[2]].text
  return Ok(false) when !server.starts_with("/")
  return Ok(false) when !(server.ends_with("/tools/pi-subagent-bridge/src/server.ts") or server.ends_with("/tools/opencode-worker/src/server.ts"))
  let home = normalized(ctx.home)
  let username = basename(home)
  var known = [normalized(ctx.root + "/tools/pi-subagent-bridge/src/server.ts")]
  for root in [home, normalized("/Users/" + username), normalized("/home/" + username)] {
    known = known.push(normalized(root + "/usr/tools/pi-subagent-bridge/src/server.ts"))
    known = known.push(normalized(root + "/usr/tools/opencode-worker/src/server.ts"))
  }
  return Ok(true) when server in known
  let recorded = load_owner(ctx)?
  if let fingerprint = recorded {
    return Ok(fingerprint == bytes.from_text(compact(found, at)?).sha256().hex())
  }
  Ok(false)
}

proc servers_index(found: List[sync_json_text.Token]) -> Int? {
  if let mcp = sync_json_text.lookup(found, 0, "mcp") {
    return sync_json_text.lookup(found, mcp, "servers")
  }
  null
}

proc configuration(ctx: OpencodeEnv) -> Result[Document, Error] {
  let target = resolved(Path(config_path(ctx)))
  return Ok(Document(found: parse("{}")?, original: null)) when !exists_following(target)
  let text = read_all(target)?
  let found = match parse(text) {
    Ok(tokens) => tokens
    Err(failure) => { return Err(die(f"cannot parse {target}: {failure.message}")) }
  }
  return Err(die("OpenCode configuration must be an object")) when found[0].kind != "{"
  if let mcp = sync_json_text.lookup(found, 0, "mcp") {
    return Err(die("OpenCode mcp must be an object")) when found[mcp].kind != "{"
    if let servers = sync_json_text.lookup(found, mcp, "servers") {
      return Err(die("OpenCode mcp.servers must be an object")) when found[servers].kind != "{"
    }
  }
  Ok(Document(found: found, original: text))
}

proc pending_owned(ctx: OpencodeEnv, found: List[sync_json_text.Token]) -> Result[List[Str], Error] {
  var names: List[Str] = []
  if let servers = servers_index(found) {
    for name in [PI_BRIDGE, LEGACY_BRIDGE] {
      if let entry = sync_json_text.lookup(found, servers, name) {
        if owned_entry(ctx, found, entry)? { names = names.push(name) }
      }
    }
  }
  Ok(names)
}

proc update_configuration(ctx: OpencodeEnv, found: List[sync_json_text.Token], original: Str?) -> Result[Unit, Error] {
  write_json(resolved(Path(config_path(ctx))), found, original, "OpenCode configuration changed concurrently; retry sync")
}

proc service_is_running(binary: Str) -> Result[Bool, Error] {
  let result = run.capture --text --timeout=60s $binary service status
  if !result.status.ok {
    let reason = result.stderr.trim()
    return Err(die("cannot check OpenCode service status: " + failure_reason(reason)))
  }
  Ok(result.stdout.trim().lower() != "stopped")
}

proc restart_opencode_service(ctx: OpencodeEnv) -> Result[Unit, Error] {
  if ctx.session {
    print "sync: OpenCode registration changed; not restarting the service from inside an OpenCode session; run `opencode service restart`"
    return Ok()
  }
  let located = if let found = which("opencode", ctx.path) { found } else { return Ok() }
  let binary = located.display()
  if !service_is_running(binary)? {
    print "sync: OpenCode service not running; MCP registration takes effect when opencode next starts"
    return Ok()
  }
  let result = run.capture --text --timeout=120s $binary service restart
  if !result.status.ok {
    let reason = result.stderr.trim()
    return Err(die("OpenCode service restart failed: " + failure_reason(reason) + "; run `opencode service restart` manually"))
  }
  print "sync: restarted opencode service to pick up the new MCP registration"
  Ok()
}

proc remove_inner(ctx: OpencodeEnv) -> Result[Unit, Error] {
  let document = configuration(ctx)?
  var found = document.found
  let names = pending_owned(ctx, found)?
  for name in names {
    if let servers = servers_index(found) { found = sync_json_text.remove_member(found, servers, name) }
  }
  if let mcp = sync_json_text.lookup(found, 0, "mcp") {
    let servers = sync_json_text.lookup(found, mcp, "servers")
    let empty = if let at = servers { found[at + 1].kind == "}" } else { true }
    if empty {
      return Err(BridgeError.Crash("KeyError: 'servers'")) when servers == null
      found = sync_json_text.remove_member(found, mcp, "servers")
      if found[mcp + 1].kind == "}" { found = sync_json_text.remove_member(found, 0, "mcp") }
    }
  }
  if names.len() > 0 {
    update_configuration(ctx, found, document.original)?
    let joined = names.join(", ")
    print f"sync: unregistered {joined}"
    restart_opencode_service(ctx)?
  }
  remove_file(Path(owner_path(ctx)))
}

proc verify_inner(ctx: OpencodeEnv) -> Result[Unit, Error] {
  let document = configuration(ctx)?
  return Err(die(f"{PI_BRIDGE} MCP registration is still present")) when pending_owned(ctx, document.found)?.len() > 0
  print f"ok: {PI_BRIDGE} not registered with OpenCode"
  Ok()
}

proc opencode_result(outcome: Result[Unit, Error]) -> Result[Unit, Error] {
  match outcome {
    Ok(_) => Ok()
    Err(failure) => Err(prefixed(OPENCODE_PREFIX, failure))
  }
}

## Unregister usr's owned OpenCode MCP entries, restart a running OpenCode service, and drop the ownership record, as `opencode-worker.py remove` does.
export proc opencode_remove(ctx: OpencodeEnv) -> Result[Unit, Error] {
  opencode_result(remove_inner(ctx))
}

## Fail while an owned OpenCode MCP entry is still registered, as `opencode-worker.py verify-absent` does.
export proc opencode_verify_absent(ctx: OpencodeEnv) -> Result[Unit, Error] {
  opencode_result(verify_inner(ctx))
}

proc home_of(ctx: MailEnv) -> Result[Str, Error] {
  let home = normalized(ctx.home)
  return Err(die("HOME must be absolute")) when !home.starts_with("/")
  Ok(home)
}

proc base_of(ctx: MailEnv, variable: Str, value: Str, fallback: Str) -> Result[Str, Error] {
  let base = normalized(if value == "" { fallback } else { value })
  return Err(die(f"{variable} must be absolute")) when !base.starts_with("/")
  Ok(base)
}

proc bin_dir(ctx: MailEnv) -> Result[Path, Error] {
  Ok(fp"{home_of(ctx)?}/.local/bin")
}

proc claude_config(ctx: MailEnv) -> Result[Path, Error] {
  Ok(fp"{home_of(ctx)?}/.claude.json")
}

proc pi_config(ctx: MailEnv) -> Result[Path, Error] {
  Ok(fp"{home_of(ctx)?}/.pi/agent/mcp.json")
}

proc legacy_root(ctx: MailEnv) -> Result[Path, Error] {
  let home = home_of(ctx)?
  Ok(fp"{base_of(ctx, "XDG_DATA_HOME", ctx.data_home, home + "/.local/share")?}/agent-intercom")
}

proc legacy_pi_dir(ctx: MailEnv) -> Result[Path, Error] {
  Ok(fp"{home_of(ctx)?}/.pi/agent/intercom")
}

proc config_base(ctx: MailEnv) -> Result[Str, Error] {
  let home = home_of(ctx)?
  base_of(ctx, "XDG_CONFIG_HOME", ctx.config_home, home + "/.config")
}

proc legacy_opencode_config(ctx: MailEnv) -> Result[Path, Error] {
  Ok(fp"{config_base(ctx)?}/opencode/opencode.jsonc")
}

proc enrolled(ctx: MailEnv) -> Result[Bool, Error] {
  let credential = fp"{config_base(ctx)?}/agent-mail/host.json"
  Ok(is_file_following(credential) and !is_symlink(credential))
}

proc mail_entry(found: List[sync_json_text.Token], at: Int) -> Bool {
  return false when found[at].kind != "{"
  for member in sync_json_text.members(found, at) {
    return false when member.key not in ["type", "command", "args", "env"]
  }
  if let kind = sync_json_text.lookup(found, at, "type") {
    return false when !is_text(found, kind, "stdio")
  }
  if let environment = sync_json_text.lookup(found, at, "env") {
    return false when truthy(found, environment)
  }
  let command = if let value = sync_json_text.lookup(found, at, "command") { value } else { return false }
  return false when found[command].kind != "str" or basename(found[command].text) != MAIL
  let args = if let value = sync_json_text.lookup(found, at, "args") { value } else { return false }
  return false when found[args].kind != "["
  let parts = items(found, args)
  parts.len() == 1 and is_text(found, parts[0], "mcp")
}

proc legacy_entry(found: List[sync_json_text.Token], at: Int) -> Bool {
  return false when found[at].kind != "{"
  let command = if let value = sync_json_text.lookup(found, at, "command") { value } else { return false }
  return false when found[command].kind != "str"
  let name = basename(found[command].text)
  return true when name in LEGACY_SHIMS
  return false when name != "node"
  let args = if let value = sync_json_text.lookup(found, at, "args") { value } else { return false }
  return false when found[args].kind != "["
  let parts = items(found, args)
  return false when parts.len() != 1 or found[parts[0]].kind != "str"
  found[parts[0]].text.ends_with("/agent-intercom-claude/dist/claude-server.mjs")
}

proc sync_servers(file: Path, label: Str, desired: Str, action: Str) -> Result[Str, Error] {
  let document = json_object_in(file, label)?
  var found = document.found
  let first = sync_json_text.lookup(found, 0, "mcpServers")
  if let at = first {
    return Err(die(f"{file} mcpServers must be an object")) when found[at].kind != "{"
  }
  let current = entry_of(found, first, MAIL)
  if let at = current {
    return Err(die(f"{file} already names a different {MAIL} MCP server; leaving it unchanged")) when !mail_entry(found, at)
  }
  let retired = if let at = entry_of(found, first, LEGACY_MCP) { legacy_entry(found, at) } else { false }
  if action == "check" {
    return Err(die(f"{MAIL} MCP registration is missing from {file}")) when current == null
    return Err(die(f"{file} still registers the retired {LEGACY_MCP} MCP server")) when retired
    return Ok("current")
  }
  var changed = false
  if retired {
    found = sync_json_text.remove_member(found, first ?? 0, LEGACY_MCP)
    changed = true
  }
  if action == "remove" {
    if current != null {
      found = sync_json_text.remove_member(found, sync_json_text.lookup(found, 0, "mcpServers") ?? 0, MAIL)
      changed = true
    }
    return Ok("absent") when !changed
    let servers = sync_json_text.lookup(found, 0, "mcpServers") ?? 0
    if found[servers + 1].kind == "}" { found = sync_json_text.remove_member(found, 0, "mcpServers") }
    write_json(file, found, document.original, f"{file} changed concurrently; retry sync")?
    return Ok("removed")
  }
  if current == null {
    if let servers = sync_json_text.lookup(found, 0, "mcpServers") {
      found = sync_json_text.set_member(found, servers, MAIL, parse(desired)?)
    } else {
      found = sync_json_text.set_member(found, 0, "mcpServers", parse("{\"agent-mail\": " + desired + "}")?)
    }
    changed = true
  }
  if changed {
    write_json(file, found, document.original, f"{file} changed concurrently; retry sync")?
  }
  Ok(if changed { "registered" } else { "current" })
}

proc shim_is_ours(launcher: Path) -> Bool {
  if is_symlink(launcher) {
    let target = match launcher.readlink() {
      Ok(found) => found.display()
      Err(_) => { return false }
    }
    return "agent-intercom" in target
  }
  let stat = match fs.stat(launcher, follow_symlinks: true) {
    Ok(found) => found
    Err(_) => { return false }
  }
  return false when stat.kind != "file" or stat.size > 65536
  let body = match launcher.read_text() {
    Ok(text) => text
    Err(_) => match launcher.read_bytes() {
      Ok(raw) => raw.strings().join("\n")
      Err(_) => { return false }
    }
  }
  for marker in LEGACY_MARKERS {
    return true when marker in body
  }
  false
}

proc remove_shims(ctx: MailEnv) -> Result[List[Str], Error] {
  var removed: List[Str] = []
  let directory = bin_dir(ctx)?
  for name in LEGACY_SHIMS {
    let launcher = fp"{directory}/{name}"
    continue when !present_without_following(launcher)
    if shim_is_ours(launcher) {
      launcher.unlink()?
      removed = removed.push(launcher.display())
    } else {
      eprint f"sync: keeping unrecognized launcher {launcher}"
    }
  }
  Ok(removed)
}

proc object_in(location: Path) -> Document? {
  let text = match location.read_text() {
    Ok(found) => found
    Err(_) => { return null }
  }
  match parse(text) {
    Ok(found) => Document(found: found, original: text)
    Err(_) => null
  }
}

proc tree_is_ours(directory: Path, name: Str) -> Bool {
  if let receipt = object_in(fp"{directory}/.usr-companion.json") {
    let found = receipt.found
    if found.len() > 0 and found[0].kind == "{" {
      if let at = sync_json_text.lookup(found, 0, "companion") {
        return true when is_text(found, at, name)
      }
    }
  }
  let manifest = if let value = object_in(fp"{directory}/package.json") { value } else { return false }
  let found = manifest.found
  return false when found.len() == 0 or found[0].kind != "{"
  if let at = sync_json_text.lookup(found, 0, "name") {
    return is_text(found, at, f"@dataforxyz/{name}")
  }
  false
}

proc remove_tree(directory: Path, name: Str) -> Result[Bool, Error] {
  if is_symlink(directory) or !is_dir_following(directory) {
    eprint f"sync: keeping unrecognized install root {directory}"
    return Ok(false)
  }
  if !tree_is_ours(directory, name) {
    eprint f"sync: keeping unrecognized install tree {directory}"
    return Ok(false)
  }
  directory.remove()?
  Ok(true)
}

proc sorted_children(directory: Path) -> Result[List[Path], Error] {
  let listed = fs.children(directory)? |> sort-by .name |> map .path
  Ok(listed)
}

proc remove_legacy_trees(ctx: MailEnv) -> Result[Unit, Error] {
  let root = legacy_root(ctx)?
  return Err(die(f"refusing symlinked legacy install root: {root}")) when is_symlink(root)
  for name in LEGACY_TREES {
    let directory = fp"{root}/{name}"
    continue when !present_without_following(directory)
    let _ = remove_tree(directory, name)?
  }
  if is_dir_following(root) {
    for extra in sorted_children(root)? {
      eprint f"sync: keeping unrecognized install tree {extra}"
    }
    let _ = root.remove_dir()
  }
  Ok()
}

proc legacy_pi_state(location: Path) -> Result[Bool, Error] {
  let stat = fs.stat(location, follow_symlinks: false)?
  let name = basename(location.display())
  if name in LEGACY_PI_STATE_FILES and stat.kind == "file" {
    location.unlink()?
    return Ok(true)
  }
  if name in LEGACY_PI_SOCKETS and stat.kind == "socket" {
    location.unlink()?
    return Ok(true)
  }
  if name in LEGACY_PI_STATE_DIRS and stat.kind == "dir" {
    let message = regex.compile("^[0-9a-f]{64}[.]json$")?
    let entries = fs.children(location)? |> collect()
    for entry in entries {
      return Ok(false) when entry.kind != "file" or !message.matches(entry.name)
    }
    for entry in entries { entry.path.unlink()? }
    location.remove_dir()?
    return Ok(true)
  }
  Ok(false)
}

proc remove_legacy_pi(ctx: MailEnv) -> Result[Unit, Error] {
  let directory = legacy_pi_dir(ctx)?
  return Err(die(f"refusing symlinked legacy Pi configuration: {directory}")) when is_symlink(directory)
  let file = fp"{directory}/config.json"
  return Err(die(f"refusing symlinked legacy Pi configuration: {file}")) when is_symlink(file)
  if is_file_following(file) {
    var ours = false
    if let loaded = object_in(file) {
      let found = loaded.found
      if found.len() > 0 and found[0].kind == "{" {
        for key in LEGACY_PI_KEYS {
          if sync_json_text.lookup(found, 0, key) != null { ours = true }
        }
      }
    }
    if ours {
      file.unlink()?
    } else {
      eprint f"sync: keeping unrecognized Pi configuration {file}"
    }
  }
  if is_dir_following(directory) {
    for extra in sorted_children(directory)? {
      if !legacy_pi_state(extra)? { eprint f"sync: keeping unrecognized Pi configuration {extra}" }
    }
    let _ = directory.remove_dir()
  }
  Ok()
}

proc plugin_is_ours(ctx: MailEnv, found: List[sync_json_text.Token], at: Int) -> Result[Bool, Error] {
  let root = f"{legacy_root(ctx)?}/agent-intercom-opencode"
  let item = found[at]
  return Ok(item.kind == "str" and (item.text == root or (item.text.starts_with(root + "/dist/") and item.text.ends_with(".mjs"))))
}

proc remove_legacy_opencode(ctx: MailEnv) -> Result[Bool, Error] {
  let target = legacy_opencode_config(ctx)?
  let document = json_object_in(target, "OpenCode")?
  return Ok(false) when document.original == null
  var found = document.found
  var kept: List[Int] = []
  var total = 0
  let listed = sync_json_text.lookup(found, 0, "plugins")
  if let plugins = listed {
    let valid = found[plugins].kind == "["
    var values: List[Int] = []
    if valid { values = items(found, plugins) }
    var all_text = valid
    for at in values { if found[at].kind != "str" { all_text = false } }
    return Err(die(f"{target} plugins must be a list of paths")) when !all_text
    total = values.len()
    for at in values {
      if !plugin_is_ours(ctx, found, at)? { kept = kept.push(at) }
    }
  }
  return Ok(false) when kept.len() == total
  var replacement: List[sync_json_text.Token] = [sync_json_text.Token(kind: "[", text: "[")]
  for at in kept {
    if replacement.len() > 1 { replacement = replacement.push(sync_json_text.Token(kind: ",", text: ",")) }
    replacement = replacement + sync_json_text.string(found[at].text)
  }
  replacement = replacement.push(sync_json_text.Token(kind: "]", text: "]"))
  if kept.len() > 0 {
    found = sync_json_text.set_member(found, 0, "plugins", replacement)
  } else {
    found = sync_json_text.remove_member(found, 0, "plugins")
  }
  let members = sync_json_text.members(found, 0)
  if members.len() == 1 and members[0].key == "$schema" and is_text(found, members[0].value, OPENCODE_SCHEMA) {
    target.unlink()?
  } else {
    write_json(target, found, document.original, f"{target} changed concurrently; retry sync")?
  }
  Ok(true)
}

proc install_inner(ctx: MailEnv) -> Result[Unit, Error] {
  if ctx.claude {
    let result = sync_servers(claude_config(ctx)?, "Claude", CLAUDE_ENTRY, "install")?
    if result == "registered" { print "sync: registered agent-mail MCP server for Claude Code" }
  }
  if ctx.pi {
    let result = sync_servers(pi_config(ctx)?, "Pi", PI_ENTRY, "install")?
    if result == "registered" { print "sync: registered agent-mail MCP server for Pi" }
  }
  for launcher in remove_shims(ctx)? { print f"sync: removed retired Intercom launcher {launcher}" }
  remove_legacy_trees(ctx)?
  remove_legacy_pi(ctx)?
  if remove_legacy_opencode(ctx)? { print "sync: removed retired OpenCode Intercom plugin registration" }
  if !enrolled(ctx)? {
    eprint "sync: agent-mail is not enrolled on this host; copy host.json from the hub host (docs/mail.md)"
  }
  Ok()
}

proc check_inner(ctx: MailEnv) -> Result[Unit, Error] {
  if ctx.claude { let _ = sync_servers(claude_config(ctx)?, "Claude", CLAUDE_ENTRY, "check")? }
  if ctx.pi { let _ = sync_servers(pi_config(ctx)?, "Pi", PI_ENTRY, "check")? }
  let directory = bin_dir(ctx)?
  for name in LEGACY_SHIMS {
    return Err(die("retired Intercom launchers are still installed")) when shim_is_ours(fp"{directory}/{name}")
  }
  let root = legacy_root(ctx)?
  return Err(die(f"retired Intercom install root is still present: {root}")) when exists_following(root)
  let intercom = legacy_pi_dir(ctx)?
  return Err(die(f"retired Pi Intercom configuration is still present: {intercom}")) when exists_following(intercom)
  print "ok: agent-mail MCP registered and Intercom installation retired"
  Ok()
}

proc remove_inner_mail(ctx: MailEnv) -> Result[Unit, Error] {
  for launcher in remove_shims(ctx)? { print f"sync: removed retired Intercom launcher {launcher}" }
  remove_legacy_trees(ctx)?
  remove_legacy_pi(ctx)?
  let _ = remove_legacy_opencode(ctx)?
  let claude = claude_config(ctx)?
  let pi = pi_config(ctx)?
  if sync_servers(claude, "Claude", CLAUDE_ENTRY, "remove")? == "removed" {
    print f"sync: unregistered agent-mail MCP server from {claude}"
  }
  if sync_servers(pi, "Pi", PI_ENTRY, "remove")? == "removed" {
    print f"sync: unregistered agent-mail MCP server from {pi}"
  }
  Ok()
}

proc mail_result(outcome: Result[Unit, Error]) -> Result[Unit, Error] {
  match outcome {
    Ok(_) => Ok()
    Err(failure) => Err(prefixed(MAIL_PREFIX, failure))
  }
}

## Register `agent-mail` for the enabled harnesses and retire the Intercom installation, as `mail_mcp.py install` does.
export proc mail_install(ctx: MailEnv) -> Result[Unit, Error] {
  mail_result(install_inner(ctx))
}

## Fail unless `agent-mail` is registered and Intercom is retired, as `mail_mcp.py check` does.
export proc mail_check(ctx: MailEnv) -> Result[Unit, Error] {
  mail_result(check_inner(ctx))
}

## Retire the Intercom installation and unregister `agent-mail`, as `mail_mcp.py remove` does.
export proc mail_remove(ctx: MailEnv) -> Result[Unit, Error] {
  mail_result(remove_inner_mail(ctx))
}
