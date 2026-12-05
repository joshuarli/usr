##! Sync's pi-auth and pi-extensions tasks for the XSH executor, with Python sync's details and file formats.

use check_graph
use sync_json_text

## A pi task failure, carrying Python sync's `Class: message` detail.
export error PiTaskError = Failed

const PROVIDER = "opencode-go"
const ENTRY = "{\"type\": \"api_key\", \"key\": \"!opencode auth export opencode | jaq -r '.[] | select(.active) | .value.access'\"}"
const MAX_AUTH_BYTES = 1000000

## The Pi credential file: `PI_CODING_AGENT_DIR` when absolute, else `~/.pi/agent`, then `auth.json`.
export proc auth_path(home: Path) -> Result[Path, Error] {
  let custom = env.get_or("PI_CODING_AGENT_DIR", "")?
  let agent = if custom != "" and custom.starts_with("/") { Path(custom) } else { fp"{home}/.pi/agent" }
  Ok(fp"{agent}/auth.json")
}

pure hex_byte(value: Int) -> Str {
  let digits = "0123456789abcdef"
  "0x" + digits[value / 16..value / 16 + 1] + digits[value % 16..value % 16 + 1]
}

proc continuation(data: Bytes, at: Int, low: Int, high: Int) -> Bool {
  let value = data.byte_at(at) ?? -1
  value >= low and value <= high
}

proc decode_failure(data: Bytes, start: Int, end: Int, reason: Str) -> Str {
  if end - start == 1 {
    return f"'utf-8' codec can't decode byte {hex_byte(data.byte_at(start) ?? 0)} in position {start}: {reason}"
  }
  f"'utf-8' codec can't decode bytes in position {start}-{end - 1}: {reason}"
}

## The message CPython's UTF-8 decoder raises for `data`, or null when it decodes.
export proc utf8_error(data: Bytes) -> Str? {
  let size = data.len()
  var index = 0
  while index < size {
    let lead = data.byte_at(index) ?? 0
    if lead < 128 {
      index += 1
      continue
    }
    if lead < 194 or lead > 244 { return decode_failure(data, index, index + 1, "invalid start byte") }
    let width = if lead < 224 { 2 } else if lead < 240 { 3 } else { 4 }
    let low = if lead == 224 { 160 } else if lead == 240 { 144 } else { 128 }
    let high = if lead == 237 { 159 } else if lead == 244 { 143 } else { 191 }
    var good = 1
    while good < width and index + good < size {
      let first = good == 1
      if !continuation(data, index + good, if first { low } else { 128 }, if first { high } else { 191 }) {
        return decode_failure(data, index, index + good, "invalid continuation byte")
      }
      good += 1
    }
    if good < width { return decode_failure(data, index, size, "unexpected end of data") }
    index += width
  }
  null
}

proc read_python_text(location: Path) -> Result[Str, Error] {
  let stat = fs.stat(location, follow_symlinks: true)?
  return Err(PiTaskError.Failed(f"[Errno 21] Is a directory: '{location}'")) when stat.kind == "dir"
  let data = match location.read_bytes() {
    Ok(found) => found
    Err(failure) => {
      return Err(PiTaskError.Failed(f"[Errno 13] Permission denied: '{location}'")) when failure.errno == 13
      return Err(PiTaskError.Failed(f"[Errno 2] No such file or directory: '{location}'")) when failure.errno == 2
      return Err(failure)
    }
  }
  if let problem = utf8_error(data) { return Err(PiTaskError.Failed(problem)) }
  data.utf8()
}

proc parse_python(text: Str) -> Result[List[sync_json_text.Token], Error] {
  match sync_json_text.tokens(text) {
    Ok(found) => Ok(found)
    Err(failure) => Err(PiTaskError.Failed(sync_json_text.python_error(text) ?? failure.message))
  }
}

proc load_auth(location: Path) -> Result[List[sync_json_text.Token], Error] {
  let stat = fs.stat(location, follow_symlinks: true)?
  return Err(PiTaskError.Failed("file too large to be a Pi credential file")) when stat.size > MAX_AUTH_BYTES
  let found = parse_python(read_python_text(location)?)?
  return Err(PiTaskError.Failed("expected a JSON object")) when found.len() == 0 or found[0].kind != "{"
  Ok(found)
}

proc missing() -> check_graph.Probe {
  check_graph.Probe(current: false, detail: "Pi credential file missing the opencode-go provider", conflict: false)
}

## Whether Pi's credential file names the opencode-go provider; an unreadable or symlinked file is a conflict.
export proc auth_status(home: Path) -> Result[check_graph.Probe, Error] {
  let location = auth_path(home)?
  if location.is_symlink() ?? false {
    return Ok(check_graph.Probe(current: false, detail: "refusing to manage a symlinked Pi credential file", conflict: true))
  }
  return Ok(missing()) when !(location.exists() ?? false)
  let found = match load_auth(location) {
    Ok(value) => value
    Err(failure) => { return Ok(check_graph.Probe(current: false, detail: f"unreadable Pi credential file: {failure.message}", conflict: true)) }
  }
  return Ok(check_graph.Probe(current: true, detail: "opencode-go provider configured", conflict: false)) when sync_json_text.lookup(found, 0, PROVIDER) != null
  Ok(missing())
}

## Add the opencode-go provider to Pi's credential file, preserving existing entries and never rewriting an unreadable file.
export proc auth_apply(home: Path) -> Result[Unit, Error] {
  let location = auth_path(home)?
  if location.is_symlink() ?? false {
    return Err(PiTaskError.Failed(f"RuntimeError: refusing to manage a symlinked Pi credential file: {location}"))
  }
  var found = sync_json_text.tokens("{}")?
  if location.exists() ?? false {
    found = match load_auth(location) {
      Ok(value) => value
      Err(failure) => { return Err(PiTaskError.Failed(f"RuntimeError: refusing to rewrite unreadable Pi credential file: {failure.message}")) }
    }
    return Ok() when sync_json_text.lookup(found, 0, PROVIDER) != null
  }
  let agent = location.parent()
  agent.mkdir(parents: true)?
  let merged = sync_json_text.set_member(found, 0, PROVIDER, sync_json_text.tokens(ENTRY)?)
  let stage = fs.tempdir_in(agent)?
  defer { let _ = stage.close() }
  let staged = fp"{stage.host_path()?}/auth.json"
  staged.write(sync_json_text.render(merged, true)? + "\n")?
  staged.chmod(384)?
  staged.rename(to: location, overwrite: true)
}

proc package_problem(root: Path) -> Result[Str?, Error] {
  let settings = fp"{root}/dotfiles/base/.pi/agent/settings.json"
  let text = match read_python_text(settings) {
    Ok(found) => found
    Err(failure) => {
      return Ok(f"[Errno 2] No such file or directory: '{settings}'") when failure.errno == 2
      return Ok(failure.message) when failure is PiTaskError.Failed
      return Err(failure)
    }
  }
  let found = match parse_python(text) {
    Ok(value) => value
    Err(failure) => { return Ok(failure.message) }
  }
  return Err(PiTaskError.Failed("AttributeError: Pi settings must be a JSON object")) when found[0].kind != "{"
  let at = sync_json_text.lookup(found, 0, "packages")
  let start = if let value = at { value } else { return Ok("Pi packages must be an array") }
  return Ok("Pi packages must be an array") when found[start].kind != "["
  return Ok("Pi npm/git/package installs are forbidden by offline usr runtime") when found[start + 1].kind != "]"
  Ok(null)
}

## Whether the usr Pi profile installs no network packages.
export proc extensions_status(root: Path) -> Result[check_graph.Probe, Error] {
  if let problem = package_problem(root)? {
    return Ok(check_graph.Probe(current: false, detail: "Invalid Pi package profile: " + problem, conflict: true))
  }
  Ok(check_graph.Probe(current: true, detail: "Pi extensions are bundled locally (no npm)", conflict: false))
}

## Refuse a Pi profile that would install network packages; sync never downloads Pi packages.
export proc extensions_apply(root: Path) -> Result[Unit, Error] {
  if let problem = package_problem(root)? {
    let kind = if problem.starts_with("[Errno 2]") { "FileNotFoundError" } else if problem.starts_with("[Errno") { "OSError" } else if problem.starts_with("'utf-8'") { "UnicodeDecodeError" } else if problem.starts_with("Pi ") { "ValueError" } else { "JSONDecodeError" }
    return Err(PiTaskError.Failed(f"{kind}: {problem}"))
  }
  Ok()
}
