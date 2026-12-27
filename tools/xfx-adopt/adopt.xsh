##! Copy-on-first-use adoption of legacy FX session history into the canonical XFX state home.

error UsageError = Invalid(message: Str)
error AdoptError = Failed(message: Str)

type Cli = {json: Bool, help: Bool}
type Roots = {state: Path, legacy: Path}
type Outcome = {id: Str, status: Str, reason: Str?}
type Report = {schema: Int, state_home: Str, legacy_home: Str, sessions: List[Outcome], copied: Int, already: Int, refused: Int}
type SourceEntry = {relative: Str, path: Path, kind: Str}

const USAGE = "usage: xfx-adopt [-h] [--json]"
const HELP = USAGE + """

Copy legacy FX sessions from $FX_HOME/sessions/v2 into the canonical
$XFX_STATE_HOME/sessions/v2 once, without changing $FX_HOME.

XFX_STATE_HOME defaults to $HOME/.local/state/xfx. FX_HOME defaults to
$HOME/.fx. Existing canonical sessions are never overwritten; compact
checkpoints win, an identical canonical log is left in place, and a differing
canonical log is refused. Each session is copied into a temporary hidden
directory, every copied file is verified by SHA-256 and fsynced, and the
session directory is published atomically. A refused session exits 1.

options:
  -h, --help  show this help message and exit
  --json      print one JSON object instead of text
"""
const SESSION_ID = rx"^[A-Za-z0-9_-]{1,128}$"

proc fail(message: Str) -> Error { AdoptError.Failed(message) }

proc text_of(value: Any) -> Str? {
  if value is Str {
    if let Ok(found) = value.require(Str) { found } else { null }
  } else { null }
}

proc kind_at(location: Path) -> Result[Str?, Error] {
  match fs.stat(location, follow_symlinks: false) {
    Ok(info) => Ok(info.kind)
    Err(failure) => {
      if failure.errno == 2 or failure.errno == 20 { return Ok(null) }
      Err(failure)
    }
  }
}

proc absolute_override(name: Str, value: Str) -> Result[Path, Error] {
  if !value.starts_with("/") { return Err(fail(f"{name} must be an absolute path: {value}")) }
  for part in value.split("/") {
    if part == "." or part == ".." { return Err(fail(f"{name} must not contain . or .. segments: {value}")) }
  }
  let location = fp"{value}"
  if location.display() == "/" { return Err(fail(f"{name} must not be the filesystem root")) }
  Ok(location)
}

proc default_under(name: Str, home: Str, relative: Str) -> Result[Path, Error] {
  if !home.starts_with("/") { return Err(fail(f"{name} cannot be derived from a relative HOME: {home}")) }
  for part in home.split("/") {
    if part == "." or part == ".." { return Err(fail(f"{name} cannot be derived from a HOME with . or .. segments: {home}")) }
  }
  Ok(fp"{home}/{relative}")
}

proc resolve_roots() -> Result[Roots, Error] {
  let home = env.get_or("HOME", "") ?? ""
  let state_text = env.get_or("XFX_STATE_HOME", "") ?? ""
  let legacy_text = env.get_or("FX_HOME", "") ?? ""
  let state = if state_text != "" {
    absolute_override("XFX_STATE_HOME", state_text)?
  } else {
    if home == "" { return Err(fail("no state home: set XFX_STATE_HOME or HOME")) }
    default_under("XFX_STATE_HOME", home, ".local/state/xfx")?
  }
  let legacy = if legacy_text != "" {
    absolute_override("FX_HOME", legacy_text)?
  } else {
    if home == "" { return Err(fail("no legacy home: set FX_HOME or HOME")) }
    default_under("FX_HOME", home, ".fx")?
  }
  if state == legacy or state.starts_with(legacy) or legacy.starts_with(state) {
    return Err(fail("xfx state home overlaps legacy FX home"))
  }
  Ok(Roots(state: state, legacy: legacy))
}

proc parse_args(argv: List[Str]) -> Result[Cli, UsageError] {
  var json = false
  var help = false
  for arg in argv {
    match arg {
      "-h" | "--help" => { help = true }
      "--json" => { json = true }
      else => return Err(UsageError.Invalid(f"unrecognized argument: {arg}"))
    }
  }
  Ok(Cli(json: json, help: help))
}

proc scan_legacy(legacy: Path) -> Result[List[Str], Error] {
  match kind_at(legacy)? {
    null => return Ok([])
    "dir" => {}
    "symlink" => return Err(fail(f"refusing symlinked legacy FX home {legacy.display()}"))
    else => return Err(fail(f"legacy FX home is not a directory: {legacy.display()}"))
  }
  let sessions = legacy / "sessions"
  match kind_at(sessions)? {
    null => return Ok([])
    "dir" => {}
    "symlink" => return Err(fail(f"refusing symlinked legacy sessions directory {sessions.display()}"))
    else => return Err(fail(f"legacy sessions path is not a directory: {sessions.display()}"))
  }
  let base = sessions / "v2"
  match kind_at(base)? {
    null => return Ok([])
    "dir" => {}
    "symlink" => return Err(fail(f"refusing symlinked legacy store root {base.display()}"))
    else => return Err(fail(f"legacy store root is not a directory: {base.display()}"))
  }
  var ids: List[Str] = []
  for row in fs.children(base, stat: true, ordered: true)? {
    if row.name.starts_with(".") { continue }
    if !SESSION_ID.matches(row.name) { continue }
    if row.kind == "dir" or row.kind == "symlink" { ids += [row.name] }
  }
  Ok(ids |> sort-by .)
}

proc ensure_state_dirs(state: Path) -> Result[Unit, Error] {
  match kind_at(state)? {
    null => {
      state.mkdir(parents: true)?
      state.chmod(0o700)?
    }
    "dir" => {}
    "symlink" => return Err(fail(f"refusing symlinked XFX state home {state.display()}"))
    else => return Err(fail(f"XFX state home is not a directory: {state.display()}"))
  }
  let sessions = state / "sessions"
  match kind_at(sessions)? {
    null => {
      sessions.mkdir(parents: false)?
      sessions.chmod(0o700)?
    }
    "dir" => {}
    "symlink" => return Err(fail(f"refusing symlinked XFX sessions directory {sessions.display()}"))
    else => return Err(fail(f"XFX sessions path is not a directory: {sessions.display()}"))
  }
  let base = sessions / "v2"
  match kind_at(base)? {
    null => {
      base.mkdir(parents: false)?
      base.chmod(0o700)?
    }
    "dir" => {}
    "symlink" => return Err(fail(f"refusing symlinked XFX store root {base.display()}"))
    else => return Err(fail(f"XFX store root is not a directory: {base.display()}"))
  }
  Ok(())
}

proc lock_active(location: Path) -> Bool {
  let kind = match fs.stat(location, follow_symlinks: false) {
    Ok(info) => info.kind
    Err(_) => "missing"
  }
  if kind == "missing" or kind == "dir" { return false }
  if kind != "file" { return true }
  match fs.lock(location, nonblocking: true, mode: 0o600) {
    Ok(lock) => {
      let _ = fs.unlock(lock)
      false
    }
    Err(_) => true
  }
}

proc validate_log(id: Str, log: Path) -> Result[Unit, Error] {
  match kind_at(log)? {
    null => return Err(fail("legacy session has no log.jsonl"))
    "file" => {}
    "symlink" => return Err(fail("legacy log.jsonl is a symlink"))
    else => return Err(fail("legacy log.jsonl is not a regular file"))
  }
  let text = match log.read_text() {
    Ok(value) => value
    Err(failure) => { return Err(fail(f"cannot read legacy log.jsonl: {failure.message}")) }
  }
  if !text.ends_with("\n") { return Err(fail("legacy log.jsonl is truncated (missing final newline)")) }
  let lines = text.split("\n")
  let records = lines[0..lines.len() - 1]
  if records.is_empty() { return Err(fail("legacy log.jsonl is empty")) }
  var first = true
  for line in records {
    if line.is_empty() { return Err(fail("legacy log.jsonl contains an empty record")) }
    let decoded = match json.decode(line) {
      Ok(value) => value
      Err(_) => { return Err(fail("legacy log.jsonl contains malformed JSON")) }
    }
    let record = match decoded.require(Map[Any]) {
      Ok(value) => value
      Err(_) => { return Err(fail("legacy log.jsonl contains a non-object record")) }
    }
    if first {
      let kind = text_of(record.get("kind") ?? null) ?? ""
      let recorded = text_of(record.get("id") ?? null) ?? ""
      if kind != "session_created" { return Err(fail("legacy log.jsonl does not start with session_created")) }
      if recorded != id { return Err(fail(f"legacy log.jsonl records session {recorded}, not {id}")) }
      first = false
    }
  }
  Ok(())
}

proc classified(id: Str, source: Path, destination: Path) -> Result[Outcome, Error] {
  match kind_at(destination)? {
    null => return Ok(Outcome(id: id, status: "refused", reason: "canonical session disappeared")),
    "symlink" => return Ok(Outcome(id: id, status: "refused", reason: "canonical session is a symlink")),
    "dir" => {}
    else => return Ok(Outcome(id: id, status: "refused", reason: "canonical session is not a directory")),
  }
  let canonical_log = destination / "log.jsonl"
  match kind_at(canonical_log)? {
    "file" => {
      let source_log = source / "log.jsonl"
      match kind_at(source_log)? {
        "file" => {
          let source_digest = match hash.sha256(source_log) {
            Ok(value) => value.hex()
            Err(_) => ""
          }
          let canonical_digest = match hash.sha256(canonical_log) {
            Ok(value) => value.hex()
            Err(_) => { return Ok(Outcome(id: id, status: "refused", reason: "cannot read canonical log.jsonl")) }
          }
          if source_digest != "" and source_digest == canonical_digest {
            Ok(Outcome(id: id, status: "already", reason: "identical canonical log exists"))
          } else {
            Ok(Outcome(id: id, status: "refused", reason: "canonical log differs from legacy log"))
          }
        }
        else => Ok(Outcome(id: id, status: "refused", reason: "canonical log exists and legacy log is unavailable"))
      }
    }
    null => {
      let compact = kind_at(destination / "checkpoint.json")? != null or kind_at(destination / "outcome.json")? != null or
        kind_at(destination / "transcript")? != null
      let reason = if compact { "canonical compact store exists" } else { "canonical session exists" }
      Ok(Outcome(id: id, status: "already", reason: reason))
    }
    else => Ok(Outcome(id: id, status: "refused", reason: "canonical log.jsonl is not a regular file"))
  }
}

proc copy_verified(source: Path, destination: Path) -> Result[Unit, Error] {
  let before = match hash.sha256(source) {
    Ok(value) => value.hex()
    Err(failure) => { return Err(fail(f"cannot read {source.display()}: {failure.message}")) }
  }
  match fs.copy_file(source, destination, overwrite: false, mode: 0o600) {
    Ok(_) => {}
    Err(failure) => { return Err(fail(f"cannot copy {source.display()}: {failure.message}")) }
  }
  fs.fsync(destination)?
  let copied = match hash.sha256(destination) {
    Ok(value) => value.hex()
    Err(failure) => { return Err(fail(f"cannot read copied file {destination.display()}: {failure.message}")) }
  }
  if copied != before { return Err(fail(f"digest mismatch copying {source.display()}")) }
  let after = match hash.sha256(source) {
    Ok(value) => value.hex()
    Err(failure) => { return Err(fail(f"cannot re-read {source.display()}: {failure.message}")) }
  }
  if after != before { return Err(fail(f"source changed while copying {source.display()}")) }
  Ok(())
}

proc adopt_session(id: Str, roots: Roots) -> Result[Outcome, Error] {
  let source = roots.legacy / f"sessions/v2/{id}"
  let destination = roots.state / f"sessions/v2/{id}"
  match kind_at(source)? {
    "dir" => {}
    "symlink" => return Err(fail("legacy session is a symlink"))
    null => return Err(fail("legacy session is missing"))
    else => return Err(fail("legacy session is not a directory"))
  }
  if kind_at(destination)? != null { return classified(id, source, destination) }
  for lock in [source / "lock", roots.legacy / f"writer-{id}.lock", roots.state / f"writer-{id}.lock"] {
    if lock_active(lock) { return Err(fail(f"active writer lock {lock.display()}")) }
  }
  validate_log(id, source / "log.jsonl")?
  var entries: List[SourceEntry] = []
  for row in fs.walk(source, gitignore: false, stat: true, hidden: true)? {
    let relative = row.path.relative_to(source).display()
    if relative == "." { continue }
    entries += [SourceEntry(relative: relative, path: row.path, kind: row.kind)]
  }
  let ordered = entries |> sort-by .relative
  ensure_state_dirs(roots.state)?
  let base = roots.state / "sessions/v2"
  let temporary = fs.temp_sibling(destination)?
  temporary.mkdir(parents: false)?
  temporary.chmod(0o700)?
  var published = false
  defer {
    if !published { let _ = temporary.remove(missing_ok: true) }
  }
  var dirs: List[Path] = [temporary]
  for entry in ordered {
    let target = temporary / entry.relative
    if entry.relative == "lock" { continue }
    match entry.kind {
      "dir" => {
        target.mkdir(parents: false)?
        target.chmod(0o700)?
        dirs += [target]
      }
      "file" => {
        copy_verified(entry.path, target)?
      }
      "symlink" => return Err(fail(f"legacy session contains a symlink: {entry.relative}"))
      else => return Err(fail(f"legacy session contains a non-regular entry: {entry.relative}"))
    }
  }
  for directory in dirs { fs.fsync(directory)? }
  match fs.rename_noreplace(temporary, destination) {
    Ok(_) => {
      published = true
      fs.fsync(base)?
      Ok(Outcome(id: id, status: "copied", reason: null))
    }
    Err(failure) => {
      if kind_at(destination)? != null {
        let _ = temporary.remove(missing_ok: true)
        published = true
        return classified(id, source, destination)
      }
      Err(fail(f"cannot publish session {id}: {failure.message}"))
    }
  }
}

proc emit_text(report: Report) -> Result[Unit, Error] {
  for item in report.sessions {
    if item.reason != null {
      print f"{item.status} {item.id}: {item.reason ?? ""}"
    } else {
      print f"{item.status} {item.id}"
    }
  }
  print f"summary: copied {report.copied}, already {report.already}, refused {report.refused}"
  Ok(())
}

proc run_cli(argv: List[Str]) -> Result[Int, Error] {
  let parsed = match parse_args(argv) {
    Ok(found) => found
    Err(UsageError.Invalid {message: message}) => {
      eprint $USAGE
      eprint f"xfx-adopt: error: {message}"
      return Ok(2)
    }
    Err(failure) => { return Err(failure) }
  }
  if parsed.help {
    io.write_stdout(HELP)?
    return Ok(0)
  }
  let roots = resolve_roots()?
  let ids = scan_legacy(roots.legacy)?
  var outcomes: List[Outcome] = []
  for id in ids {
    let outcome = match adopt_session(id, roots) {
      Ok(value) => value
      Err(failure) => Outcome(id: id, status: "refused", reason: failure.message)
    }
    outcomes += [outcome]
  }
  let copied = [item for item in outcomes if item.status == "copied"].len()
  let already = [item for item in outcomes if item.status == "already"].len()
  let refused = [item for item in outcomes if item.status == "refused"].len()
  let report = Report(schema: 1, state_home: roots.state.display(), legacy_home: roots.legacy.display(),
    sessions: outcomes, copied: copied, already: already, refused: refused)
  if parsed.json {
    io.write_stdout(json.encode(report, pretty: true)? + "\n")?
  } else {
    emit_text(report)?
  }
  Ok(if refused > 0 { 1 } else { 0 })
}

match run_cli(args) {
  Ok(code) => { exit code }
  Err(failure) => {
    eprint f"xfx-adopt: {failure.message}"
    exit 1
  }
}
