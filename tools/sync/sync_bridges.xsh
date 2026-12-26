##! Remove or check the OpenCode worker bridge and the agent-mail MCP registration.

use sync_json_text
use sync_ownership
use sync_pi

const BRIDGE = "subagent-bridge"
const LEGACY_BRIDGE = "pi-subagent-bridge"
const MAIL = "agent-mail"
const LEGACY_MCP = "claude-intercom"
const OPENCODE_PREFIX = "sync: OpenCode worker bridge: "
const MAIL_PREFIX = "sync: agent-mail: "
const CLAUDE_PREFIX = "sync: Claude worker bridge: "
const PI_PREFIX = "sync: Pi worker bridge: "
const LAUNCHER = "/dotfiles/base/.local/bin/subagent-bridge"
const STRIP_TYPES = "--experimental-strip-types"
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
const PI_ENTRY = "{\"command\": \"agent-mail\", \"args\": [\"mcp\"], \"exposure\": \"direct\"}"
const XFX_ENTRY = "{\"command\": \"agent-mail\", \"args\": [\"mcp\"]}"

## A failure the Python helper reports: `Die` is its handled `ValueError` and `Crash` an uncaught exception whose traceback ends with the message.
export error BridgeError = Die | Crash

## OpenCode environment; an empty `config_home` or `state_home` means unset, and `path` is the search path for `opencode`.
export type OpencodeEnv = {root: Str, home: Str, config_home: Str, state_home: Str, session: Bool, path: Str}

## Agent-mail environment and harness switches; an empty text means unset.
export type MailEnv = {home: Str, data_home: Str, config_home: Str, claude: Bool, pi: Bool, xfx: Bool}

type Document = {found: List[sync_json_text.Token], original: Str?}

proc die(message: Str) -> Error {
  BridgeError.Die(message)
}

# Progress line: stderr while SYNC_JSON_PROGRESS is set (sync --json), stdout otherwise.
proc note(line: Str) -> Result[Unit, Error] {
  if env.get_or("SYNC_JSON_PROGRESS", "")? != "" {
    eprint $line
  } else {
    print $line
  }
  Ok()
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

proc parse_body(text: Str) -> Result[List[sync_json_text.Token], Error] {
  match sync_json_text.tokens(text) {
    Ok(found) => Ok(found)
    Err(failure) => Err(die(sync_json_text.python_error(text) ?? failure.message))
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
  sync_ownership.replace_private(file, payload, mode)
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
  load_owner_at(Path(owner_path(ctx)))
}

proc load_owner_at(owner: Path) -> Result[Str?, Error] {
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

pure known_servers(root: Str, home: Str) -> List[Str] {
  let base = normalized(home)
  let username = basename(base)
  var known = [normalized(root + "/tools/subagent-bridge/src/server.ts")]
  for owner in [base, normalized("/Users/" + username), normalized("/home/" + username)] {
    known = known.push(normalized(owner + "/usr/tools/subagent-bridge/src/server.ts"))
    known = known.push(normalized(owner + "/usr/tools/pi-subagent-bridge/src/server.ts"))
  }
  known
}

pure known_launchers(root: Str, home: Str) -> List[Str] {
  let base = normalized(home)
  let username = basename(base)
  [normalized(root + LAUNCHER), @[normalized(owner + "/usr" + LAUNCHER) for owner in [base, normalized("/Users/" + username), normalized("/home/" + username)]]]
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
  if parts.len() == 2 and is_text(found, parts[0], BRIDGE) and is_text(found, parts[1], "mcp") {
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
  return Ok(false) when !(server.ends_with("/tools/subagent-bridge/src/server.ts") or server.ends_with("/tools/pi-subagent-bridge/src/server.ts"))
  return Ok(true) when server in known_servers(ctx.root, ctx.home)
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
    for name in [BRIDGE, LEGACY_BRIDGE] {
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
  let result = run.capture --text --timeout=60s /usr/bin/env -u TS_AUTHKEY -u GH_TOKEN $binary service status
  if !result.status.ok {
    let reason = result.stderr.trim()
    return Err(die("cannot check OpenCode service status: " + failure_reason(reason)))
  }
  Ok(result.stdout.trim().lower() != "stopped")
}

proc restart_opencode_service(ctx: OpencodeEnv) -> Result[Unit, Error] {
  if ctx.session {
    note("sync: OpenCode registration changed; not restarting the service from inside an OpenCode session; run `opencode service restart`")?
    return Ok()
  }
  let located = if let found = which("opencode", ctx.path) { found } else { return Ok() }
  let binary = located.display()
  if !service_is_running(binary)? {
    note("sync: OpenCode service not running; MCP registration takes effect when opencode next starts")?
    return Ok()
  }
  let result = run.capture --text --timeout=120s /usr/bin/env -u TS_AUTHKEY -u GH_TOKEN $binary service restart
  if !result.status.ok {
    let reason = result.stderr.trim()
    return Err(die("OpenCode service restart failed: " + failure_reason(reason) + "; run `opencode service restart` manually"))
  }
  note("sync: restarted opencode service to pick up the new MCP registration")?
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
    note(f"sync: unregistered {joined}")?
    restart_opencode_service(ctx)?
  }
  remove_file(Path(owner_path(ctx)))
}

proc verify_inner(ctx: OpencodeEnv) -> Result[Unit, Error] {
  let document = configuration(ctx)?
  return Err(die(f"{BRIDGE} MCP registration is still present")) when pending_owned(ctx, document.found)?.len() > 0
  Ok()
}

proc opencode_result(outcome: Result[Unit, Error]) -> Result[Unit, Error] {
  match outcome {
    Ok(_) => Ok()
    Err(failure) => Err(prefixed(OPENCODE_PREFIX, failure))
  }
}

## Unregister usr's owned OpenCode MCP entries, restart a running OpenCode service, and drop the ownership record.
export proc opencode_remove(ctx: OpencodeEnv) -> Result[Unit, Error] {
  opencode_result(remove_inner(ctx))
}

## Fail while an owned OpenCode MCP entry is still registered.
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

proc xfx_config(ctx: MailEnv) -> Result[Path, Error] {
  Ok(fp"{home_of(ctx)?}/.fx/profiles/interactive/mcp.json")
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

proc mail_entry(found: List[sync_json_text.Token], at: Int, pi: Bool) -> Bool {
  return false when found[at].kind != "{"
  for member in sync_json_text.members(found, at) {
    return false when member.key not in ["type", "command", "args", "env", "exposure"]
  }
  if let exposure = sync_json_text.lookup(found, at, "exposure") {
    return false when !pi or !is_text(found, exposure, "direct")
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

proc sync_servers(file: Path, label: Str, desired: Str, action: Str, section: Str = "mcpServers") -> Result[Str, Error] {
  let document = json_object_in(file, label)?
  var found = document.found
  let first = sync_json_text.lookup(found, 0, section)
  if let at = first {
    return Err(die(f"{file} {section} must be an object")) when found[at].kind != "{"
  }
  let current = entry_of(found, first, MAIL)
  let pi = label == "Pi"
  if let at = current {
    return Err(die(f"{file} already names a different {MAIL} MCP server; leaving it unchanged")) when !mail_entry(found, at, pi)
  }
  let needs_exposure = if let at = current { pi and sync_json_text.lookup(found, at, "exposure") == null } else { false }
  let retired = if let at = entry_of(found, first, LEGACY_MCP) { legacy_entry(found, at) } else { false }
  if action == "check" {
    return Err(die(f"{MAIL} MCP registration is missing from {file}")) when current == null
    return Err(die(f"{MAIL} MCP registration in {file} needs direct exposure; run sync")) when needs_exposure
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
      found = sync_json_text.remove_member(found, sync_json_text.lookup(found, 0, section) ?? 0, MAIL)
      changed = true
    }
    return Ok("absent") when !changed
    let servers = sync_json_text.lookup(found, 0, section) ?? 0
    if found[servers + 1].kind == "}" { found = sync_json_text.remove_member(found, 0, section) }
    write_json(file, found, document.original, f"{file} changed concurrently; retry sync")?
    return Ok("removed")
  }
  if needs_exposure {
    let servers = sync_json_text.lookup(found, 0, section) ?? 0
    let entry = sync_json_text.lookup(found, servers, MAIL) ?? 0
    found = sync_json_text.set_member(found, entry, "exposure", parse("\"direct\"")?)
    changed = true
  }
  if current == null {
    if let servers = sync_json_text.lookup(found, 0, section) {
      found = sync_json_text.set_member(found, servers, MAIL, parse(desired)?)
    } else {
      found = sync_json_text.set_member(found, 0, section, parse("{\"agent-mail\": " + desired + "}")?)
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
    if result == "registered" { note("sync: registered agent-mail MCP server for Claude Code")? }
  }
  if ctx.pi {
    let result = sync_servers(pi_config(ctx)?, "Pi", PI_ENTRY, "install")?
    if result == "registered" { note("sync: registered agent-mail MCP server for Pi")? }
  }
  if ctx.xfx {
    let result = sync_servers(xfx_config(ctx)?, "XFX", XFX_ENTRY, "install", "mcp")?
    if result == "registered" { note("sync: registered agent-mail MCP server for XFX")? }
  }
  for launcher in remove_shims(ctx)? { note(f"sync: removed retired Intercom launcher {launcher}")? }
  remove_legacy_trees(ctx)?
  remove_legacy_pi(ctx)?
  if remove_legacy_opencode(ctx)? { note("sync: removed retired OpenCode Intercom plugin registration")? }
  if !enrolled(ctx)? {
    eprint "sync: agent-mail is not enrolled on this host; copy host.json from the hub host (docs/mail.md)"
  }
  Ok()
}

proc check_inner(ctx: MailEnv) -> Result[Unit, Error] {
  if ctx.claude { let _ = sync_servers(claude_config(ctx)?, "Claude", CLAUDE_ENTRY, "check")? }
  if ctx.pi { let _ = sync_servers(pi_config(ctx)?, "Pi", PI_ENTRY, "check")? }
  if ctx.xfx { let _ = sync_servers(xfx_config(ctx)?, "XFX", XFX_ENTRY, "check", "mcp")? }
  let directory = bin_dir(ctx)?
  for name in LEGACY_SHIMS {
    return Err(die("retired Intercom launchers are still installed")) when shim_is_ours(fp"{directory}/{name}")
  }
  let root = legacy_root(ctx)?
  return Err(die(f"retired Intercom install root is still present: {root}")) when exists_following(root)
  let intercom = legacy_pi_dir(ctx)?
  return Err(die(f"retired Pi Intercom configuration is still present: {intercom}")) when exists_following(intercom)
  Ok()
}

proc remove_inner_mail(ctx: MailEnv) -> Result[Unit, Error] {
  for launcher in remove_shims(ctx)? { note(f"sync: removed retired Intercom launcher {launcher}")? }
  remove_legacy_trees(ctx)?
  remove_legacy_pi(ctx)?
  let _ = remove_legacy_opencode(ctx)?
  let claude = claude_config(ctx)?
  let pi = pi_config(ctx)?
  if sync_servers(claude, "Claude", CLAUDE_ENTRY, "remove")? == "removed" {
    note(f"sync: unregistered agent-mail MCP server from {claude}")?
  }
  if sync_servers(pi, "Pi", PI_ENTRY, "remove")? == "removed" {
    note(f"sync: unregistered agent-mail MCP server from {pi}")?
  }
  if ctx.xfx {
    let xfx = xfx_config(ctx)?
    if sync_servers(xfx, "XFX", XFX_ENTRY, "remove", "mcp")? == "removed" {
      note(f"sync: unregistered agent-mail MCP server from {xfx}")?
    }
  }
  Ok()
}

proc mail_result(outcome: Result[Unit, Error]) -> Result[Unit, Error] {
  match outcome {
    Ok(_) => Ok()
    Err(failure) => Err(prefixed(MAIL_PREFIX, failure))
  }
}

## Register `agent-mail` for the enabled harnesses and retire the Intercom installation.
export proc mail_install(ctx: MailEnv) -> Result[Unit, Error] {
  mail_result(install_inner(ctx))
}

## Fail unless `agent-mail` is registered and Intercom is retired.
export proc mail_check(ctx: MailEnv) -> Result[Unit, Error] {
  mail_result(check_inner(ctx))
}

## Retire the Intercom installation and unregister `agent-mail`.
export proc mail_remove(ctx: MailEnv) -> Result[Unit, Error] {
  mail_result(remove_inner_mail(ctx))
}

## What the Claude and Pi bridge workers (`bridge_worker.xsh`) read from the environment and the switchboard; an empty `state_home`, `data_home` or `path` means unset, and `enabled` is the `subagent-bridge` switch.
export type WorkerEnv = {root: Str, home: Str, state_home: Str, data_home: Str, path: Str, enabled: Bool}

type Worker = {label: Str, claude: Bool, prefix: Str, config: Str, owner: Str, registered: Str, script: Str}

pure claude_worker() -> Worker {
  Worker(label: "Claude", claude: true, prefix: CLAUDE_PREFIX, config: ".claude.json", owner: "claude-mcp-owner.json",
         registered: "Claude Code", script: "claude-worker.py")
}

pure pi_worker() -> Worker {
  Worker(label: "Pi", claude: false, prefix: PI_PREFIX, config: ".pi/agent/mcp.json", owner: "pi-mcp-owner.json",
         registered: "Pi", script: "pi-worker.py")
}

pure worker_config(ctx: WorkerEnv, worker: Worker) -> Path {
  Path(normalized(normalized(ctx.home) + "/" + worker.config))
}

pure worker_owner(ctx: WorkerEnv, worker: Worker) -> Path {
  let base = if ctx.state_home == "" { normalized(ctx.home) + "/.local/state" } else { ctx.state_home }
  Path(normalized(base + "/sync/" + worker.owner))
}

pure worker_launcher(ctx: WorkerEnv) -> Str {
  normalized(ctx.root + LAUNCHER)
}

proc managed_node(ctx: WorkerEnv) -> Str? {
  let managed = Path(normalized(ctx.home) + "/.local/share/nodejs/current/bin/node")
  match fs.stat(managed, follow_symlinks: true) {
    Ok(found) => {
      return managed.display() when found.kind == "file" and fs.executable(found.mode)
    }
    Err(_) => {}
  }
  if let located = which("node", ctx.path) { return located.display() }
  null
}

proc desired_entry(worker: Worker, launcher: Str) -> List[sync_json_text.Token] {
  let open = sync_json_text.Token(kind: "{", text: "{")
  let colon = sync_json_text.Token(kind: ":", text: ":")
  let comma = sync_json_text.Token(kind: ",", text: ",")
  var out = [open]
  if worker.claude { out = out + sync_json_text.string("type") + [colon] + sync_json_text.string("stdio") + [comma] }
  out = out + sync_json_text.string("command") + [colon] + sync_json_text.string(launcher) + [comma]
  out = out + sync_json_text.string("args") + [colon, sync_json_text.Token(kind: "[", text: "[")]
  out + sync_json_text.string("mcp") + [sync_json_text.Token(kind: "]", text: "]"), sync_json_text.Token(kind: "}", text: "}")]
}

proc fingerprint_of(entry: List[sync_json_text.Token]) -> Result[Str, Error] {
  Ok(bytes.from_text(compact(entry, 0)?).sha256().hex())
}

proc worker_owner_record(ctx: WorkerEnv, worker: Worker) -> Result[Str?, Error] {
  load_owner_at(worker_owner(ctx, worker))
}

proc save_owner(ctx: WorkerEnv, worker: Worker, entry: List[sync_json_text.Token]) -> Result[Unit, Error] {
  let owner = worker_owner(ctx, worker)
  owner.parent().mkdir(parents: true)?
  return Err(die(f"refusing symlinked MCP ownership record: {owner}")) when is_symlink(owner)
  sync_ownership.replace_private(owner, "{\"fingerprint\": \"" + fingerprint_of(entry)? + "\", \"schema\": 1}\n", 384)
}

proc matches_desired(found: List[sync_json_text.Token], at: Int, worker: Worker, launcher: Str) -> Bool {
  return false when found[at].kind != "{"
  let members = sync_json_text.members(found, at)
  return false when members.len() != (if worker.claude { 3 } else { 2 })
  if worker.claude {
    let kind = if let value = sync_json_text.lookup(found, at, "type") { value } else { return false }
    return false when !is_text(found, kind, "stdio")
  }
  let command = if let value = sync_json_text.lookup(found, at, "command") { value } else { return false }
  return false when !is_text(found, command, launcher)
  let args = if let value = sync_json_text.lookup(found, at, "args") { value } else { return false }
  return false when found[args].kind != "["
  let parts = items(found, args)
  parts.len() == 1 and is_text(found, parts[0], "mcp")
}

proc registered_program(found: List[sync_json_text.Token], command: Int, parts: List[Int]) -> Str? {
  if parts.len() == 1 and is_text(found, parts[0], "mcp") {
    let launcher = found[command].text
    return if launcher.starts_with("/") and launcher.ends_with(LAUNCHER) { launcher } else { null }
  }
  return null when basename(found[command].text) != "node" or parts.len() != 2 or !is_text(found, parts[0], STRIP_TYPES)
  return null when found[parts[1]].kind != "str"
  let server = found[parts[1]].text
  let bridge = server.ends_with("/tools/subagent-bridge/src/server.ts") or server.ends_with("/tools/pi-subagent-bridge/src/server.ts")
  if server.starts_with("/") and bridge { server } else { null }
}

proc worker_owned(ctx: WorkerEnv, worker: Worker, found: List[sync_json_text.Token], at: Int) -> Result[Bool, Error] {
  return Ok(false) when found[at].kind != "{"
  if worker.claude {
    if let kind = sync_json_text.lookup(found, at, "type") {
      return Ok(false) when !is_text(found, kind, "stdio")
    }
  }
  let command = if let value = sync_json_text.lookup(found, at, "command") { value } else { return Ok(false) }
  return Ok(false) when found[command].kind != "str"
  let args = if let value = sync_json_text.lookup(found, at, "args") { value } else { return Ok(false) }
  return Ok(false) when found[args].kind != "["
  let program = if let value = registered_program(found, command, items(found, args)) { value } else { return Ok(false) }
  if let variables = sync_json_text.lookup(found, at, "env") {
    return Ok(false) when truthy(found, variables)
  }
  for member in sync_json_text.members(found, at) {
    return Ok(false) when member.key not in (if worker.claude { ["type", "command", "args", "env"] } else { ["command", "args", "env"] })
  }
  return Ok(true) when program in known_servers(ctx.root, ctx.home) + known_launchers(ctx.root, ctx.home)
  let recorded = worker_owner_record(ctx, worker)?
  if let fingerprint = recorded {
    return Ok(fingerprint == bytes.from_text(compact(found, at)?).sha256().hex())
  }
  Ok(false)
}

proc worker_document(ctx: WorkerEnv, worker: Worker) -> Result[Document, Error] {
  let file = worker_config(ctx, worker)
  return Err(die(f"refusing symlinked {worker.label} configuration: {file}")) when is_symlink(file)
  return Ok(Document(found: parse("{}")?, original: null)) when !exists_following(file)
  let text = read_all(file)?
  let found = match parse(text) {
    Ok(tokens) => tokens
    Err(failure) => { return Err(die(f"cannot parse {file}: {failure.message}")) }
  }
  return Err(die(f"{worker.label} configuration must be an object")) when found[0].kind != "{"
  if let servers = sync_json_text.lookup(found, 0, "mcpServers") {
    return Err(die(f"{worker.label} mcpServers must be an object")) when found[servers].kind != "{"
  }
  Ok(Document(found: found, original: text))
}

proc worker_update(ctx: WorkerEnv, worker: Worker, found: List[sync_json_text.Token], original: Str?) -> Result[Unit, Error] {
  write_json(worker_config(ctx, worker), found, original, f"{worker.label} configuration changed concurrently; retry sync")
}

proc worker_runtime(ctx: WorkerEnv) -> Result[Path, Error] {
  match sync_pi.runtime_dir(ctx.home, ctx.data_home) {
    Ok(found) => Ok(found)
    Err(failure) => Err(die(failure.message))
  }
}

proc dependency_current(ctx: WorkerEnv) -> Result[Bool, Error] {
  let prefix = worker_runtime(ctx)?
  Ok(sync_pi.bridge_current(Path(normalized(ctx.root + "/tools/subagent-bridge")), prefix))
}

proc install_dependency(ctx: WorkerEnv) -> Result[Unit, Error] {
  let prefix = worker_runtime(ctx)?
  let legacy = match sync_pi.legacy_dir(ctx.home, ctx.data_home) {
    Ok(found) => found
    Err(failure) => { return Err(die(failure.message)) }
  }
  match sync_pi.link_bridge(Path(normalized(ctx.root + "/tools/subagent-bridge")), prefix, legacy) {
    Ok(_) => Ok()
    Err(failure) => Err(die(failure.message))
  }
}

proc worker_run(ctx: WorkerEnv, worker: Worker, requested: Str, core: Bool) -> Result[Unit, Error] {
  let document = worker_document(ctx, worker)?
  var found = document.found
  let servers = sync_json_text.lookup(found, 0, "mcpServers")
  let previous = entry_of(found, servers, BRIDGE)
  let legacy = entry_of(found, servers, LEGACY_BRIDGE)
  let launcher = worker_launcher(ctx)
  let desired = desired_entry(worker, launcher)
  if let at = previous {
    return Err(die(f"{BRIDGE} already names a different MCP server; leaving it unchanged")) when !worker_owned(ctx, worker, found, at)?
  }
  if let at = legacy {
    return Err(die(f"{LEGACY_BRIDGE} is not an owned bridge; leaving it unchanged")) when !worker_owned(ctx, worker, found, at)?
  }
  var action = requested
  if action != "remove" and !ctx.enabled {
    let pending = previous != null or legacy != null or exists_following(worker_owner(ctx, worker))
    if action == "plan" {
      if pending { note(f"MCP: unregister disabled {BRIDGE}")? }
      return Ok()
    }
    if action == "check" {
      return Err(die(f"disabled {BRIDGE} MCP registration or ownership record is still present")) when pending
      return Ok()
    }
    if action == "install" { action = "remove" }
  }
  let current = if let at = previous { matches_desired(found, at, worker, launcher) } else { false }
  if action == "plan" {
    if legacy != null { note(f"MCP: migrate owned {LEGACY_BRIDGE} to {BRIDGE}")? }
    if !core and !dependency_current(ctx)? { note("OFFLINE: link vendored Pi SDK and extensions")? }
    if !current or legacy != null {
      note(f"MCP: register {BRIDGE} with {worker.label} user scope")?
    } else if worker_owner_record(ctx, worker)? != fingerprint_of(desired)? {
      note(f"MCP: record ownership of {BRIDGE}")?
    }
    return Ok()
  }
  if action == "check" {
    return Err(die(f"legacy {LEGACY_BRIDGE} registration is still active")) when legacy != null
    return Err(die("Pi SDK worker dependency is not installed")) when !core and !dependency_current(ctx)?
    return Err(die(f"{BRIDGE} MCP registration is missing, unowned, or outdated")) when !current or worker_owner_record(ctx, worker)? != fingerprint_of(desired)?
    return Ok()
  }
  if action == "remove" {
    if legacy != null { found = sync_json_text.remove_member(found, sync_json_text.lookup(found, 0, "mcpServers") ?? 0, LEGACY_BRIDGE) }
    if previous != null { found = sync_json_text.remove_member(found, sync_json_text.lookup(found, 0, "mcpServers") ?? 0, BRIDGE) }
    if previous != null or legacy != null {
      worker_update(ctx, worker, found, document.original)?
      note(f"sync: unregistered {BRIDGE}")?
    }
    return remove_file(worker_owner(ctx, worker))
  }
  return Err(die(f"usage: {worker.script} {{plan|check|install|remove}} [--core]")) when action != "install"
  if !core { install_dependency(ctx)? }
  return Err(die("Node.js is missing")) when managed_node(ctx) == null
  if !current or legacy != null {
    if legacy != null { found = sync_json_text.remove_member(found, sync_json_text.lookup(found, 0, "mcpServers") ?? 0, LEGACY_BRIDGE) }
    if let present = sync_json_text.lookup(found, 0, "mcpServers") {
      found = sync_json_text.set_member(found, present, BRIDGE, desired)
    } else {
      let open = sync_json_text.Token(kind: "{", text: "{")
      let colon = sync_json_text.Token(kind: ":", text: ":")
      let wrapped = [open] + sync_json_text.string(BRIDGE) + [colon] + desired + [sync_json_text.Token(kind: "}", text: "}")]
      found = sync_json_text.set_member(found, 0, "mcpServers", wrapped)
    }
    worker_update(ctx, worker, found, document.original)?
    note(f"sync: registered {BRIDGE} for {worker.registered}")?
  }
  save_owner(ctx, worker, desired)
}

proc worker_result(worker: Worker, outcome: Result[Unit, Error]) -> Result[Unit, Error] {
  match outcome {
    Ok(_) => Ok()
    Err(failure) => Err(prefixed(worker.prefix, failure))
  }
}

## Run a Claude bridge worker action (`plan`, `check`, `install` or `remove`; `core` skips the dependency link), printing the lines the worker prints except `check`'s `ok:` line, and failing with the text it writes to stderr after `sync: Claude worker bridge: `.
export proc claude_run(ctx: WorkerEnv, action: Str, core: Bool) -> Result[Unit, Error] {
  let worker = claude_worker()
  worker_result(worker, worker_run(ctx, worker, action, core))
}

## Run a Pi bridge worker action (`plan`, `check`, `install` or `remove`; `core` skips the dependency link), printing the lines the worker prints except `check`'s `ok:` line, and failing with the text it writes to stderr after `sync: Pi worker bridge: `.
export proc pi_run(ctx: WorkerEnv, action: Str, core: Bool) -> Result[Unit, Error] {
  let worker = pi_worker()
  worker_result(worker, worker_run(ctx, worker, action, core))
}
