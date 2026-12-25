##! Shared limits, files, guards and process-table helpers of the FX supervisors.

use bridge_access
use json_record as records
use policy_data as data

const MAX_SECRET_BYTES = 16384
const WOULD_BLOCK = [11, 35]
const NOT_PERMITTED = 1
const RETRY_AFTER = rx"""\"retry_after_s\":([0-9]{1,10})\b"""
const QUOTA_FAILURE = rx"""\"failure\":\"quota(?:_exhausted)?[\"]"""
const MODEL_CALL_TS = rx"""\"ts\":([0-9]{13})\b"""
const MODEL_CALL_TYPE = "\"type\":\"model_call\""
const PURPOSE_PREFIX = "\"purpose\":\""

## A directory of appended session logs watched for provider exhaustion.
export type ExhaustionWatch = {dir: Str, retry_after_seconds: Int}
## A spent provider allowance and the reset time when known.
export type Exhaustion = {resets_at: Str?}
## The watcher's baselined offsets and newest turn exhaustion.
export type Watcher = {dir: Str, retry_after_seconds: Int, offsets: Map[Int], newest: Exhaustion?}
## What one scan found and the watcher after it.
export type Scan = {watcher: Watcher, spent: Exhaustion?}
## A named pipe with its nonblocking read end and a write end held until the child has its own.
export type Fifo = {location: Path, reader: Int, holder: Int}
## One recorded descendant and its start time.
export type Member = {pid: Int, start: Str}

## The source checkout root above a script under tools/subagent-bridge/src.
export pure source_root(script: Path) -> Path {
  script.parent().parent().parent().parent()
}

pure other_purpose(line: Str) -> Bool {
  var from = 0
  loop {
    guard let at = line.find(PURPOSE_PREFIX, from) else { return false }
    let rest = line.byte_slice(at + PURPOSE_PREFIX.byte_len())
    if !rest.starts_with("turn\"") { return true }
    from = at + PURPOSE_PREFIX.byte_len()
  }
  false
}

proc exhaustion_in(line: Str, retry_after_seconds: Int) -> Result[Exhaustion?, Error] {
  let retry_match = RETRY_AFTER.captures(line)
  var seconds: Int? = null
  if retry_match.len() > 1 { seconds = retry_match[1].parse_int() ?? null }
  let failed = QUOTA_FAILURE.matches(line)
  let bounded = seconds != null and seconds <= retry_after_seconds
  if !failed and (seconds == null or bounded) { return Ok(null) }
  let at = MODEL_CALL_TS.captures(line)
  var resets: Str? = null
  if at.len() > 1 and seconds != null {
    let base = at[1].parse_int() ?? 0
    resets = time.format_ms(base + (seconds ?? 0) * 1000, "%Y-%m-%dT%H:%M:%S.%3NZ", utc: true)?
  }
  Ok(Exhaustion(resets_at: resets))
}

proc scan(watcher: Watcher, baseline: Bool) -> Result[Scan, Error] {
  var current = watcher
  var first: Exhaustion? = null
  var newest = watcher.newest
  let entries = match fs.children(fp"{current.dir}") {
    Ok(list) => list
    Err(_) => { return Ok(Scan(watcher: current, spent: null)) }
  }
  for entry in entries {
    continue when entry.kind != "dir"
    let path = fp"{current.dir}/{entry.name}/log.jsonl"
    let info = match fs.stat(path, follow_symlinks: true) {
      Ok(found) => found
      Err(_) => { continue }
    }
    let key = path.display()
    var offset = current.offsets.get(key) ?? -1
    if offset < 0 {
      offset = if baseline { info.size } else { 0 }
      current.offsets[key] = offset
    }
    if info.size <= offset {
      if info.size < offset { current.offsets[key] = 0 }
      continue
    }
    let bytes = match read_range(path, offset, info.size - offset) {
      Ok(data) => data
      Err(_) => { continue }
    }
    let chunk = bytes.decode_lossy()
    var last = -1
    var from = 0
    loop {
      guard let at = chunk.find("\n", from) else { break }
      last = at
      from = at + 1
    }
    if last < 0 { continue }
    let before = chunk.byte_slice(0, last)
    current.offsets[key] = offset + records.units(before) + 1
    for line in before.split("\n") {
      let found = exhaustion_in(line, current.retry_after_seconds)?
      if first == null and found != null { first = found }
      if MODEL_CALL_TYPE in line and !other_purpose(line) { newest = found }
    }
  }
  current.newest = newest
  Ok(Scan(watcher: current, spent: first))
}

## Watches session logs from their current contents for a quota failure or a retry delay beyond the bound.
export proc exhaustion_watcher(watch: ExhaustionWatch) -> Result[Watcher, Error] {
  let offsets: Map[Int] = {}
  let watcher = Watcher(dir: watch.dir, retry_after_seconds: watch.retry_after_seconds, offsets:, newest: null)
  let scanned = scan(watcher, true)?
  Ok(scanned.watcher)
}

## The first exhaustion since the last look, in any model call.
export proc exhaustion_hit(watcher: Watcher) -> Result[Scan, Error] {
  scan(watcher, false)
}

## The exhaustion that failed the newest turn call, for a run that ended by itself.
export proc exhaustion_ended(watcher: Watcher) -> Result[Scan, Error] {
  let scanned = scan(watcher, false)?
  Ok(Scan(watcher: scanned.watcher, spent: scanned.watcher.newest))
}

## Reads a byte range of a file, ignoring close failures.
export proc read_range(location: Path, offset: Int, length: Int) -> Result[Bytes, Error] {
  if length <= 0 { return Ok(b"") }
  let file = fs.open_file(location, writable: false)?
  let data = file.read_at(offset: offset, length: length) ?? { |failure|
    let _ = file.close()
    return Err(failure)
  }
  let _ = file.close()
  Ok(data)
}

## The start time of a process as ps prints it, or null when it cannot be read.
export proc start_of(pid: Int) -> Str? {
  let ran = try run.capture --text --timeout=2s ps -o lstart= -p $pid
  match ran {
    Ok(out) => {
      if !out.status.ok { return null }
      let text = out.stdout.trim()
      return if text == "" { null } else { text }
    }
    Err(_) => null
  }
}

## Every descendant of root and its start time, in breadth-first order.
export proc descendants(root: Int) -> List[Member] {
  let ran = try run.capture --text --timeout=2s ps -A -o "pid=,ppid=,lstart="
  let rows = match ran {
    Ok(out) => if out.status.ok { out.stdout } else { "" }
    Err(_) => ""
  }
  var children: Map[List[Member]] = {}
  for line in rows.split("\n") {
    let fields = line.fields()
    if fields.len() < 3 { continue }
    guard let pid = fields[0].parse_int() else { continue }
    guard let parent = fields[1].parse_int() else { continue }
    let start = fields[2..].join(" ")
    let members: List[Member] = children.get(f"{parent}") ?? []
    children[f"{parent}"] = members + [Member(pid:, start:)]
  }
  var found: List[Member] = []
  var queue: List[Int] = [root]
  while !queue.is_empty() {
    let head = queue[0]
    queue = queue[1..]
    for child in children.get(f"{head}") ?? [] {
      found += [child]
      queue += [child.pid]
    }
  }
  found
}

## Whether a process group still holds any member.
export proc group_alive(pgid: Int) -> Bool {
  match process.kill_group(pgid, "0") {
    Ok(_) => true
    Err(failure) => (failure.errno ?? 0) == NOT_PERMITTED
  }
}

proc env_text(value: Any) -> Result[Str, Error] {
  if value is Str { return Ok(value) }
  if value is Int { return Ok(f"{value}") }
  if value is Float { return Ok(json.encode(value)?) }
  if value is Bool { return Ok(if value { "true" } else { "false" }) }
  if value == null { return Ok("null") }
  if value is List[Any] { return Ok("[object Array]") }
  if value is Map[Any] { return Ok("[object Object]") }
  fail "Invalid FX environment value"
}

proc read_secret(location: Path) -> Result[Bytes, Error] {
  match location.read_bytes() {
    Ok(data) => Ok(data)
    Err(is NotFound) => { fail f"ENOENT: no such file or directory, open '{location}'" }
    Err(is PermissionDenied) => { fail f"EACCES: permission denied, open '{location}'" }
    Err(failure) => { fail failure.message }
  }
}

## Reads secret environment values from their files at spawn time so job records never hold them.
export proc secret_environment(base: Any, files: Any) -> Result[Map[Bytes], Error] {
  var env: Map[Bytes] = {}
  if base is Map[Any] {
    for {key, value} in base {
      env[key] = bytes.from_text(env_text(value)?)
    }
  } else if base != null {
    fail "Invalid FX environment"
  }
  if files is Map[Any] {
    for {key, value} in files {
      guard let path = value.require(Str) else { fail f"Invalid FX secret env file mapping: {key}" }
      let content = read_secret(Path(path))?
      if content.len() > MAX_SECRET_BYTES { fail f"secret env file too large: {key}" }
      env[key] = bytes.from_text(content.decode_lossy().trim_end())
    }
  } else if files != null {
    fail "Invalid FX secret env files"
  }
  Ok(env)
}

## Writes a receipt atomically with mode 0600.
export proc write_receipt(output: Str, text: Str) -> Result[Unit, Error] {
  let temporary = fp"{output}.tmp"
  temporary.write(text, mode: 0o600)?
  temporary.rename(to: fp"{output}", overwrite: true)?
  Ok()
}

## Creates a named pipe and opens both ends, the reader first so a writer can open.
export proc open_fifo(directory: Path, name: Str) -> Result[Fifo, Error] {
  let location = fp"{directory}/{name}"
  fs.mkfifo(location, 0o600)?
  let reader = unix.open_fd(location, nonblock: true)?
  let holder = unix.open_fd(location, write: true, nonblock: true) ?? { |failure|
    let _ = unix.close_fd(reader)
    return Err(failure)
  }
  Ok(Fifo(location:, reader:, holder:))
}

## Closes a descriptor, ignoring an error.
export proc close_fd(descriptor: Int) {
  let _ = unix.close_fd(descriptor)
}

## Reads one nonblocking chunk; null when nothing is ready, empty at end of file.
export proc read_chunk(descriptor: Int) -> Bytes? {
  match unix.read_fd(descriptor, 65536) {
    Ok(chunk) => chunk
    Err(failure) => if (failure.errno ?? 0) in WOULD_BLOCK { null } else { b"" }
  }
}

## Writes all bytes to a descriptor.
export proc write_all(descriptor: Int, data: Bytes) -> Result[Unit, Error] {
  var rest = data
  while !rest.is_empty() {
    let count = unix.write_fd(descriptor, rest)?
    if count == 0 { fail "short write to descriptor" }
    rest = rest.slice(count)
  }
  Ok()
}

proc number_text(value: Any) -> Result[Str, Error] {
  if value is Int { return Ok(f"{value}") }
  if value is Float {
    match value.floor() {
      Ok(whole) => if whole.float() == value { return Ok(f"{whole}") }
      Err(_) => ()
    }
  }
  json.encode(value)
}

## Encodes a parsed JSON value compactly, preserving its member order from the source text.
export proc ordered_json(text: Str, value: Any, path: List[Union[Str, Int]]) -> Result[Str, Error] {
  if value == null { return Ok("null") }
  if value is Bool { return json.encode(value)? }
  if value is Int { return Ok(f"{value}") }
  if value is Float { return number_text(value)? }
  if value is Str { return json.encode(value)? }
  if value is List[Any] {
    var parts: List[Str] = []
    var index = 0
    for item in value {
      let child = path + [index]
      parts += [ordered_json(text, item, child)?]
      index += 1
    }
    return Ok("[" + parts.join(",") + "]")
  }
  if value is Map[Any] {
    let keys = json.declared_keys(text, path)?
    var parts: List[Str] = []
    for key in keys {
      let child = path + [key]
      parts += [json.encode(key)? + ":" + ordered_json(text, value[key], child)?]
    }
    return Ok("{" + parts.join(",") + "}")
  }
  json.encode(value)
}

## JSON literal for a text, or null when it is absent.
export proc quoted(value: Str?) -> Result[Str, Error] {
  if value == null { return Ok("null") }
  json.encode(value)
}

## Whether the bridge and FX runtime switches allow this supervisor.
export proc assert_enabled(root: Path) -> Result[Unit, Error] {
  bridge_access.require_parent()?
  let switches = data.parse_switches((root / "harnesses.json").read_text()?)?
  if !data.on(switches, .SubagentBridge) {
    fail "subagent-bridge is disabled in harnesses.json; use the current harness's native subagents"
  }
  if (env.get_or("USR_DELEGATION", "") ?? "unreadable") == "native" {
    fail "USR_DELEGATION=native disables bridge delegation and provider probes; use native subagents"
  }
  if !data.on(switches, .Fx) { fail "FX is disabled in harnesses.json" }
  if !data.on(switches, .OpenCodeGo) { fail "OpenCode Go is disabled in harnesses.json" }
  Ok()
}

## The message Node reports when a child cannot start.
export pure spawn_error_message(executable: Str, failure: Error) -> Str {
  if failure is NotFound { return f"spawn {executable} ENOENT" }
  if failure is PermissionDenied { return f"spawn {executable} EACCES" }
  failure.message
}

## The negative error code Node reports with a failed spawn, or null.
export pure spawn_error_code(failure: Error) -> Int? {
  if failure is NotFound { return -2 }
  if failure is PermissionDenied { return -13 }
  null
}

## Starts a detached process-group leader, prints its pid and returns at once.
export proc run_orphan(argv: List[Str]) -> Int {
  if argv.is_empty() { return 2 }
  let source = module.path() ?? p"fx_supervision.xsh"
  match assert_enabled(source_root(source)) {
    Ok(_) => ()
    Err(failure) => {
      eprint f"Error: {failure.message}"
      return 1
    }
  }
  let executable = argv[0]
  let rest = argv[1..]
  var variables: Map[Bytes] = {}
  match env.entries() {
    Ok(entries) => {
      for entry in entries {
        let name = entry.name.utf8() ?? ""
        if name != "" { variables[name] = entry.value }
      }
    }
    Err(failure) => {
      eprint f"Error: {failure.message}"
      return 1
    }
  }
  let cwd = fs.cwd() ?? p"."
  let plan = process.command_argv(executable, [executable, @rest], env: variables, env_clear: true, cwd:, detach: true)
  match process.spawn(plan) {
    Ok(record) => {
      let _ = io.write_stdout(f"{record.pid}\n")
      let _ = io.flush_stdout()
      0
    }
    Err(_) => 1
  }
}
