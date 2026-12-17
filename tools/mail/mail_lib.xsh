##! Durable agent mail state, client, configuration and hook operations.

use mail_json

## Failure classes carried from mail operations to their HTTP or CLI boundary.
export error MailError = Access(message: Str) | Conflict(message: Str) | Invalid(message: Str) | MissingKey(message: Str) | TypeMismatch(message: Str) | HostIo(message: Str)

## One operation field in wire order.
export type Field = {key: Str, value: Any}

type ProcessRow = {parent: Int, started: Str, command: Str}

## A parsed HTTP endpoint.
export type Endpoint = {scheme: Str, host: Str, port: Int, base_path: Str}

## The outcome of one HTTP attempt.
export type HttpReply = {kind: Str, status: Int, body: Bytes, message: Str, retryable: Bool}

## A credential file's decoded values.
export type Config = {host: Str, token: Str, url: Str}

## One connected client identity.
export type Client = {host: Str, token: Str, url: Str, identity: Str}

## One private store view.
export type Store = {root: Path, roster: Map[Str, Float], roster_saved: Float?, generation: Int, snapshots: Map[Str, Bytes]?}

## The result of handling one store operation.
export type Outcome = {result: Any, roster: Map[Str, Float]}

## Validate an agent mail name.
export proc validate_name(value: Str) -> Result[Str, Error] {
  let data = bytes.from_text(value)
  if data.len() < 1 or data.len() > 128 {
    return Err(MailError.Invalid("invalid name"))
  }
  var index = 0
  while index < data.len() {
    let byte = data.byte_at(index) ?? 0
    let first = index == 0
    let letter = (byte >= 65 and byte <= 90) or (byte >= 97 and byte <= 122)
    let digit = byte >= 48 and byte <= 57
    let extra = !first and (byte == 46 or byte == 95 or byte == 45)
    if !(letter or digit or extra) {
      return Err(MailError.Invalid("invalid name"))
    }
    index += 1
  }
  Ok(value)
}

## Validate a HOST/SESSION identity.
export proc validate_identity(value: Str) -> Result[Str, Error] {
  let parts = value.split("/")
  if parts.len() != 2 {
    return Err(MailError.Invalid("identity must be HOST/SESSION"))
  }
  let host = validate_name(parts[0])?
  let session = validate_name(parts[1])?
  Ok(host + "/" + session)
}

## Decode JSON with Python-shaped malformed input diagnostics.
export proc decode_json_text(text: Str) -> Result[Any, Error] {
  match mail_json.decode(text) {
    Ok(value) => Ok(value)
    Err(error) => Err(MailError.Invalid(f"{error.message}"))
  }
}

## Read a JSON object field, reporting a missing key as Python KeyError text.
export proc required_field(table: Map[Any], key: Str) -> Result[Any, Error] {
  match table.get(key) {
    Ok(value) => Ok(value)
    Err(_) => Err(MailError.MissingKey(f"'{key}'"))
  }
}

## Read a required string field.
export proc string_field(table: Map[Any], key: Str) -> Result[Str, Error] {
  let value = required_field(table, key)?
  if value is Str {
    match value.require(Str) {
      Ok(text) => Ok(text)
      Err(_) => Err(MailError.TypeMismatch(f"{key} must be a string"))
    }
  } else {
    Err(MailError.TypeMismatch(f"{key} must be a string"))
  }
}

## Internal helper used across mail modules.
export proc has_field(table: Map[Any], key: Str) -> Bool {
  key in table
}

## Internal helper used across mail modules.
export proc field_or(table: Map[Any], key: Str, fallback: Any) -> Any {
  if key in table {
    match table.get(key) {
      Ok(value) => value
      Err(_) => fallback
    }
  } else {
    fallback
  }
}

## Internal helper used across mail modules.
export proc as_map(value: Any) -> Result[Map[Any], Error] {
  if value is Map[Any] {
    match value.require(Map[Any]) {
      Ok(table) => Ok(table)
      Err(_) => Err(MailError.TypeMismatch("expected an object"))
    }
  } else {
    Err(MailError.TypeMismatch("expected an object"))
  }
}

## Internal helper used across mail modules.
export proc as_list(value: Any) -> Result[List[Any], Error] {
  if value is List[Any] {
    match value.require(List[Any]) {
      Ok(items) => Ok(items)
      Err(_) => Err(MailError.TypeMismatch("expected a list"))
    }
  } else {
    Err(MailError.TypeMismatch("expected a list"))
  }
}

## Internal helper used across mail modules.
export proc as_string(value: Any, label: Str) -> Result[Str, Error] {
  if value is Str {
    match value.require(Str) {
      Ok(text) => Ok(text)
      Err(_) => Err(MailError.TypeMismatch(f"{label} must be a string"))
    }
  } else {
    Err(MailError.TypeMismatch(f"{label} must be a string"))
  }
}

## Internal helper used across mail modules.
export proc as_int(value: Any, label: Str) -> Result[Int, Error] {
  if value is Int {
    match value.require(Int) {
      Ok(number) => Ok(number)
      Err(_) => Err(MailError.TypeMismatch(f"{label} must be an integer"))
    }
  } else {
    Err(MailError.TypeMismatch(f"{label} must be an integer"))
  }
}

## Internal helper used across mail modules.
export proc python_truthy(value: Any) -> Bool {
  if value == null {
    return false
  }
  if value is Bool {
    match value.require(Bool) {
      Ok(flag) => { return flag }
      Err(_) => { return false }
    }
  }
  if value is Int {
    match value.require(Int) {
      Ok(number) => { return number != 0 }
      Err(_) => { return false }
    }
  }
  if value is Float {
    match value.require(Float) {
      Ok(number) => { return number != 0.0 }
      Err(_) => { return false }
    }
  }
  if value is Str {
    match value.require(Str) {
      Ok(text) => { return !text.is_empty() }
      Err(_) => { return false }
    }
  }
  if value is List[Any] {
    match value.require(List[Any]) {
      Ok(items) => { return items.len() > 0 }
      Err(_) => { return false }
    }
  }
  if value is Map[Any] {
    match value.require(Map[Any]) {
      Ok(table) => { return table.len() > 0 }
      Err(_) => { return false }
    }
  }
  true
}

## Internal helper used across mail modules.
export proc python_str(value: Any) -> Str {
  if value == null {
    return "None"
  }
  if value is Str {
    match value.require(Str) {
      Ok(text) => { return text }
      Err(_) => { return "" }
    }
  }
  if value is Bool {
    match value.require(Bool) {
      Ok(flag) => { return if flag { "True" } else { "False" } }
      Err(_) => { return "False" }
    }
  }
  if value is Int {
    match value.require(Int) {
      Ok(number) => { return f"{number}" }
      Err(_) => { return "0" }
    }
  }
  match mail_json.compact(value) {
    Ok(text) => text
    Err(_) => ""
  }
}

## Internal helper used across mail modules.
export proc current_seconds() -> Float {
  time.now().float() / 1000.0
}

## Internal helper used across mail modules.
export proc monotonic_seconds() -> Float {
  match time.monotonic() {
    Ok(nanos) => nanos.float() / 1000000000.0
    Err(_) => 0.0
  }
}

proc path_exists(path: Path) -> Result[Bool, Error] {
  match path.exists() {
    Ok(found) => Ok(found)
    Err(_) => Ok(false)
  }
}

proc hex_encode(data: Bytes) -> Str {
  let digits = "0123456789abcdef"
  var out = ""
  var index = 0
  while index < data.len() {
    let byte = data.byte_at(index) ?? 0
    out += digits[byte / 16..byte / 16 + 1] + digits[byte % 16..byte % 16 + 1]
    index += 1
  }
  out
}

## Internal helper used across mail modules.
export proc random_hex(count: Int) -> Result[Str, Error] {
  let data = p"/dev/urandom".read_prefix(count)?
  Ok(hex_encode(data))
}

## Create missing ancestors and require an owner-private final directory.
export proc private_dir(path: Path) -> Result[Unit, Error] {
  var missing: List[Path] = []
  var current = path
  while !path_exists(current)? {
    missing = missing.push(current)
    let parent = current.parent()
    if parent == current {
      break
    }
    current = parent
  }
  var index = missing.len() - 1
  while index >= 0 {
    let directory = missing[index]
    match directory.mkdir() {
      Ok(_) => {
        directory.chmod(0o700)?
      }
      Err(error) => {
        match directory.is_dir() {
          Ok(true) => {}
          else => { return Err(MailError.HostIo(f"{error.message}")) }
        }
      }
    }
    index -= 1
  }
  let info = match fs.stat(path, follow_symlinks: false) {
    Ok(entry) => entry
    Err(_) => { return Err(MailError.Invalid(f"insecure directory: {path.display()}")) }
  }
  let uid = unix.id()?.uid
  if info.kind != "dir" or info.uid != uid or info.mode.bit_and(0o077) != 0 {
    return Err(MailError.Invalid(f"insecure directory: {path.display()}"))
  }
  Ok()
}

## Atomically replace path with data using a private temporary file and plain fsyncs.
export proc atomic_write(path: Path, data: Bytes, dir_sync_delay_ms: Int = 0) -> Result[Unit, Error] {
  private_dir(path.parent())?
  var tmp = path.parent() / ("." + path.name() + "." + random_hex(8)?)
  var chosen = false
  var attempts = 0
  while attempts < 16 {
    tmp = path.parent() / ("." + path.name() + "." + random_hex(8)?)
    if !path_exists(tmp)? {
      chosen = true
      break
    }
    attempts += 1
  }
  if !chosen {
    return Err(MailError.HostIo("cannot allocate temporary file"))
  }
  var published = false
  defer {
    if !published {
      let _ = tmp.remove(missing_ok: true)
    }
  }
  tmp.write(data, mode: 0o600)?
  fs.sync_path(tmp)?
  tmp.rename(to: path, overwrite: true)?
  published = true
  if dir_sync_delay_ms > 0 {
    time.sleep(time.millis(dir_sync_delay_ms))?
  }
  fs.sync_path(path.parent())?
  Ok()
}

## Encode and atomically write one compact JSON document.
export proc write_json_file(path: Path, value: Any, dir_sync_delay_ms: Int = 0) -> Result[Unit, Error] {
  let text = mail_json.compact(value)?
  atomic_write(path, bytes.from_text(text), dir_sync_delay_ms)?
  Ok()
}

## Read one JSON document, returning default when the path is absent.
export proc read_json_file(path: Path, default: Any) -> Result[Any, Error] {
  if !path_exists(path)? {
    return Ok(default)
  }
  let text = path.read_text()?
  decode_json_text(text)
}

## Acquire the exclusive advisory lock on path, creating it privately when absent.
export proc lock_exclusive(path: Path) -> Result[FsLock, Error] {
  private_dir(path.parent())?
  if !path_exists(path)? {
    match path.write("", mode: 0o600) {
      Ok(_) => {}
      Err(failure) => { return Err(failure) }
    }
  }
  fs.lock(path)
}

## Internal helper used across mail modules.
export proc random_uuid_hex() -> Result[Str, Error] {
  let data = p"/dev/urandom".read_prefix(16)?
  var values: List[Int] = []
  var index = 0
  while index < 16 {
    values = values.push(data.byte_at(index) ?? 0)
    index += 1
  }
  values[6] = values[6].bit_and(15).bit_or(64)
  values[8] = values[8].bit_and(63).bit_or(128)
  let bytes_value = bytes.from_ints(values)?
  Ok(hex_encode(bytes_value))
}

## Generate a URL-safe random bearer token.
export proc token_urlsafe() -> Result[Str, Error] {
  let data = p"/dev/urandom".read_prefix(32)?
  let encoded = data.base64().replace("+", with: "-").replace("/", with: "_").replace("=", with: "")
  Ok(encoded)
}

## Internal helper used across mail modules.
export proc digest_hex(text: Str) -> Str {
  bytes.from_text(text).sha256().hex()
}

## Internal helper used across mail modules.
export proc constant_time_equal(left: Str, right: Str) -> Bool {
  let a = bytes.from_text(left)
  let b = bytes.from_text(right)
  if a.len() != b.len() {
    return false
  }
  var difference = false
  var index = 0
  while index < a.len() {
    if a.byte_at(index) != b.byte_at(index) {
      difference = true
    }
    index += 1
  }
  !difference
}

## Format a string as application/x-www-form-urlencoded text.
export proc quote_plus(text: Str) -> Str {
  let digits = "0123456789ABCDEF"
  var out = ""
  var index = 0
  while index < text.count_chars() {
    let ch = text[index..index + 1]
    let data = bytes.from_text(ch)
    if data.len() == 1 {
      let byte = data.byte_at(0) ?? 0
      let safe = (byte >= 65 and byte <= 90) or (byte >= 97 and byte <= 122) or (byte >= 48 and byte <= 57) or byte == 95 or byte == 46 or byte == 45 or byte == 126
      if safe {
        out += ch
      } else if byte == 32 {
        out += "+"
      } else {
        out += "%" + digits[byte / 16..byte / 16 + 1] + digits[byte % 16..byte % 16 + 1]
      }
    } else {
      var offset = 0
      while offset < data.len() {
        let byte = data.byte_at(offset) ?? 0
        out += "%" + digits[byte / 16..byte / 16 + 1] + digits[byte % 16..byte % 16 + 1]
        offset += 1
      }
    }
    index += 1
  }
  out
}

## Encode ordered query fields as Python urlencode does.
export proc urlencode_fields(fields: List[Field]) -> Str {
  var parts: List[Str] = []
  for field in fields {
    parts = parts.push(quote_plus(field.key) + "=" + quote_plus(python_str(field.value)))
  }
  parts.join(separator: "&")
}

## Decode one form-encoded query value.
export proc unquote_plus(text: Str) -> Result[Str, Error] {
  match text.percent_decode(plus_as_space: true) {
    Ok(decoded) => Ok(decoded)
    Err(_) => Err(MailError.Invalid("invalid query encoding"))
  }
}

## Parse a query string as urllib.parse.parse_qs does with blank values dropped.
export proc parse_query(query: Str) -> Result[Map[Str, List[Str]], Error] {
  var result: Map[Str, List[Str]] = {}
  if query == "" {
    return Ok(result)
  }
  let parts = query.split("&")
  for part in parts {
    if part == "" {
      continue
    }
    var raw_key = part
    var raw_value = ""
    if let at = part.find("=") {
      raw_key = part[0..at]
      raw_value = part[at + 1..]
    }
    let key = unquote_plus(raw_key)?
    let value = unquote_plus(raw_value)?
    if value == "" {
      continue
    }
    var existing: List[Str] = []
    if key in result {
      match result.get(key) {
        Ok(found) => { existing = found }
        Err(_) => {}
      }
    }
    existing = existing.push(value)
    result[key] = existing
  }
  Ok(result)
}

## Platform strerror wording for one errno value.
export proc os_error_message(code: Int) -> Str {
  let macos = match system.uname() {
    Ok(info) => info.sysname == "Darwin"
    Err(_) => false
  }
  if code == 1 { return "Operation not permitted" }
  if code == 2 { return "No such file or directory" }
  if code == 13 { return "Permission denied" }
  if code == 17 { return "File exists" }
  if code == 20 { return "Not a directory" }
  if code == 21 { return "Is a directory" }
  if code == 22 { return "Invalid argument" }
  if code == 32 { return "Broken pipe" }
  if code == 50 { return "Network is down" }
  if code == 51 { return "Network is unreachable" }
  if code == 54 { return "Connection reset by peer" }
  if code == 60 { return "Operation timed out" }
  if code == 61 { return "Connection refused" }
  if code == 64 { return "Host is down" }
  if code == 65 { return "No route to host" }
  if macos {
    if code == 48 { return "Address already in use" }
  } else {
    if code == 98 { return "Address already in use" }
    if code == 100 { return "Network is down" }
    if code == 101 { return "Network is unreachable" }
    if code == 104 { return "Connection reset by peer" }
    if code == 110 { return "Connection timed out" }
    if code == 111 { return "Connection refused" }
    if code == 112 { return "Host is down" }
    if code == 113 { return "No route to host" }
  }
  f"Unknown error {code}"
}

## Python OSError text for a failing path operation.
export proc path_error_text(path: Path, code: Int) -> Str {
  f"[Errno {code}] {os_error_message(code)}: '{path.display()}'"
}

proc home_directory() -> Result[Path, Error] {
  match env.get("HOME") {
    Ok(value) => {
      if value != "" {
        return Ok(Path(value))
      }
    }
    Err(_) => {}
  }
  let account = user.current()?
  Ok(account.home)
}

## Path of the private host credential.
export proc config_path() -> Result[Path, Error] {
  let home = home_directory()?
  let xdg = env.get_or("XDG_CONFIG_HOME", "")?
  let base = if xdg != "" { Path(xdg) } else { home / ".config" }
  Ok(base / "agent-mail/host.json")
}

## Private state directory for a client session's hook cursor.
export proc client_state() -> Result[Path, Error] {
  let home = home_directory()?
  let xdg = env.get_or("XDG_STATE_HOME", "")?
  let base = if xdg != "" { Path(xdg) } else { home / ".local/state" }
  Ok(base / "agent-mail")
}

proc basename_of(command: Str) -> Str {
  let parts = command.split("/")
  parts[parts.len() - 1]
}

## Derive the session name from the override or nearest agent ancestor process.
export proc session_name() -> Result[Str, Error] {
  match env.get("AGENT_MAIL_SESSION") {
    Ok(value) => { return validate_name(value) }
    Err(_) => {}
  }
  let ps_path = process.which("ps")?
  let scratch = fs.tempdir()?
  defer { let _ = scratch.close() }
  let base = scratch.host_path()?
  let out = base / "ps"
  let status = process.run(process.command_argv(ps_path, [ps_path.display(), "-axo", "pid=,ppid=,lstart=,comm="], env: {LC_ALL: "C"}, stdin: p"/dev/null", stdout: out, stderr: p"/dev/null"))?
  if status.signaled() or status.exit_code()? != 0 {
    return Err(MailError.HostIo("ps failed"))
  }
  let output = out.read_text()?
  let pattern = regex.compile("^\\s*(\\d+)\\s+(\\d+)\\s+(\\S+\\s+\\S+\\s+\\d+\\s+\\S+\\s+\\d+)\\s+(.+?)\\s*$")?
  var processes: Map[Int, ProcessRow] = {}
  for line in output.lines() {
    if pattern.matches(line) {
      let caps = pattern.captures(line)
      if caps.len() >= 5 {
        let pid = caps[1].parse_int()?
        let parent = caps[2].parse_int()?
        processes[pid] = ProcessRow(parent: parent, started: caps[3], command: caps[4])
      }
    }
  }
  let agents = ["claude", "codex", "pi", "opencode", "devin", "agy", "dsh", "fx", "muse"]
  var pid = process.parent_pid()?
  while pid > 1 {
    if !(pid in processes) {
      return Err(MailError.Invalid(f"cannot inspect ancestor {pid}"))
    }
    let row = match processes.get(pid) {
      Ok(value) => value
      Err(_) => { return Err(MailError.Invalid(f"cannot inspect ancestor {pid}")) }
    }
    let command = basename_of(row.command)
    if command in agents {
      let digest = digest_hex(row.started)
      return Ok(f"{command}-{pid}-{digest[0..16]}")
    }
    pid = row.parent
  }
  Err(MailError.Invalid("cannot find an ancestor agent process; set AGENT_MAIL_SESSION"))
}

proc last_at_sign(text: Str) -> Int? {
  var found: Int? = null
  var index = 0
  while index < text.count_chars() {
    if text[index..index + 1] == "@" {
      found = index
    }
    index += 1
  }
  found
}

## Validate that a URL is an HTTP(S) origin as urlsplit accepts it.
export proc validate_origin(url: Str) -> Result[Unit, Error] {
  let trimmed = url.trim()
  let parts = trimmed.split("://", 1)
  if parts.len() != 2 {
    return Err(MailError.Invalid("URL must be an HTTP(S) origin"))
  }
  let scheme = parts[0].lower()
  if scheme != "http" and scheme != "https" {
    return Err(MailError.Invalid("URL must be an HTTP(S) origin"))
  }
  var rest = parts[1]
  var fragment = ""
  if let hash_at = rest.find("#") {
    fragment = rest[hash_at + 1..]
    rest = rest[0..hash_at]
  }
  var query = ""
  if let query_at = rest.find("?") {
    query = rest[query_at + 1..]
    rest = rest[0..query_at]
  }
  var path = ""
  if let slash_at = rest.find("/") {
    path = rest[slash_at..]
    rest = rest[0..slash_at]
  }
  if path != "" and path != "/" {
    return Err(MailError.Invalid("URL must be an HTTP(S) origin"))
  }
  if query != "" or fragment != "" {
    return Err(MailError.Invalid("URL must be an HTTP(S) origin"))
  }
  var authority = rest
  if let at = last_at_sign(authority) {
    let user = authority[0..at]
    if user != "" {
      return Err(MailError.Invalid("URL must be an HTTP(S) origin"))
    }
    authority = authority[at + 1..]
  }
  if authority == "" {
    return Err(MailError.Invalid("URL must be an HTTP(S) origin"))
  }
  if authority.starts_with("[") {
    let close = authority.find("]")
    if close == null {
      return Err(MailError.Invalid("URL must be an HTTP(S) origin"))
    }
    let at = close ?? 0
    if at <= 1 {
      return Err(MailError.Invalid("URL must be an HTTP(S) origin"))
    }
    let host = authority[1..at]
    if host == "" {
      return Err(MailError.Invalid("URL must be an HTTP(S) origin"))
    }
    let suffix = authority[at + 1..]
    if suffix != "" and !suffix.starts_with(":") {
      return Err(MailError.Invalid("URL must be an HTTP(S) origin"))
    }
  } else {
    var host = authority
    if let colon = authority.find(":") {
      host = authority[0..colon]
    }
    if host == "" {
      return Err(MailError.Invalid("URL must be an HTTP(S) origin"))
    }
  }
  Ok()
}

## Parse a client base URL into connection endpoint fields.
export proc parse_endpoint(url: Str) -> Result[Endpoint, Error] {
  let trimmed = url.trim()
  let parts = trimmed.split("://", 1)
  if parts.len() != 2 {
    return Err(MailError.HostIo(f"<urlopen error unknown url type: {trimmed}>"))
  }
  let scheme = parts[0].lower()
  if scheme != "http" and scheme != "https" {
    return Err(MailError.Invalid(f"unknown url type: {scheme}"))
  }
  var rest = parts[1]
  var base_path = ""
  if let slash_at = rest.find("/") {
    base_path = rest[slash_at..]
    rest = rest[0..slash_at]
  }
  if let question_at = base_path.find("?") {
    base_path = base_path[0..question_at]
  }
  var authority = rest
  if let at = last_at_sign(authority) {
    authority = authority[at + 1..]
  }
  var host = authority
  var port = if scheme == "https" { 443 } else { 80 }
  if authority.starts_with("[") {
    let close = authority.find("]")
    if close == null {
      return Err(MailError.Invalid("invalid URL"))
    }
    let at = close ?? 0
    host = authority[1..at]
    let suffix = authority[at + 1..]
    if suffix.starts_with(":") {
      let digits = suffix[1..]
      if digits != "" {
        port = digits.parse_int()?
      }
    } else if suffix != "" {
      return Err(MailError.Invalid("invalid URL"))
    }
  } else if authority.find(":") != null {
    var colon = 0
    var index = 0
    while index < authority.count_chars() {
      if authority[index..index + 1] == ":" {
        colon = index
      }
      index += 1
    }
    host = authority[0..colon]
    let digits = authority[colon + 1..]
    if digits != "" {
      port = digits.parse_int()?
    }
  }
  if host == "" {
    return Err(MailError.Invalid("invalid URL"))
  }
  Ok(Endpoint(scheme: scheme, host: host, port: port, base_path: base_path))
}

## Report an interrupt and terminate by the received signal, as the Python entry did.
export proc exit_interrupted(name: Str) {
  eprint "agent-mail: interrupted; saved data is retained"
  let _ = io.flush_stderr()
  let _ = io.flush_stdout()
  let _ = process.set_signal_action(name, "default")
  match process.current_pid() {
    Ok(pid) => { let _ = process.kill(pid, name) }
    Err(_) => {}
  }
  exit 1
}
