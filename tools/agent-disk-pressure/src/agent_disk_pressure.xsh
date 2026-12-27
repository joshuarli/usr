##! Request one bounded cleanup pass only below 16 GiB of available system disk space.
##!
##! The hook never deletes anything and never runs Git, df, du or a subprocess. A healthy event with no
##! earlier notice reads one set of file-system counters and creates no state. Harnesses that share a state
##! directory share one 30 minute cooldown. The command line is in agent-disk-pressure.xsh; the disk reading,
##! the clock and the state directory are arguments so that tests can fix them.

const NOTICE_INTERVAL = 1800.0
const INPUT_LIMIT = 1048576
const STATE_LIMIT = 4096
const THRESHOLD_GIB = 16
const NOTICE_FILE = "notice.json"
const LOCK_FILE = "notice.lock"
const EVENTS = ["SessionStart", "UserPromptSubmit", "PostToolUse", "PostToolUseFailure"]
const ENOENT = 2
const EEXIST = 17

## The available space, in bytes, below which cleanup is requested.
export const THRESHOLD_BYTES = 17179869184

## Unsafe is a state directory, lock or notice that is not a private file of this user; Counters is a disk reading that cannot be trusted.
export error PressureError = Unsafe | Counters

## One reading of the system disk: the path measured, the bytes available to this user and the total bytes.
export type Sample = {path: Str, available: Int, total: Int}

## Where readings come from. Disk is the real volume. The others fix a reading for a test: Fixed repeats one, Falling returns the first and then the second, and Unavailable has no trustworthy counters.
export enum Source { Disk, Fixed(Sample), Falling(Sample, Sample), Unavailable }

## Whether a reading is below the threshold. It counts only space available to this user, not blocks reserved for root.
export pure low(sample: Sample) -> Bool {
  sample.available < THRESHOLD_BYTES
}

## A reading from raw counters, or an error when they cannot be right.
export pure sample_from(path: Str, unit: Int, blocks: Int, blocks_available: Int) -> Result[Sample, Error] {
  let available = if blocks_available < 0 { 0 } else { blocks_available }
  if blocks <= 0 or unit <= 0 or available > blocks { return Err(PressureError.Counters("invalid system disk counters")) }
  Ok(Sample(path: path, available: available * unit, total: blocks * unit))
}

## The volume measured: the writable boot volume on macOS, where / can be a sealed system snapshot, and / elsewhere.
export pure volume(darwin: Bool) -> Str {
  if darwin { "/System/Volumes/Data" } else { "/" }
}

proc read_disk() -> Result[Sample, Error] {
  let path = volume(system.uname()?.sysname == "Darwin")
  let found = fs.statvfs(Path(path))?
  let unit = if found.fragment_size != 0 { found.fragment_size } else { found.block_size }
  sample_from(path, unit, found.blocks, found.blocks_available)
}

# The nth reading of one decision: index 0 is the early check and 1 the check under the lock.
proc take(source: Source, index: Int) -> Result[Sample, Error] {
  match source {
    Disk => read_disk()
    Fixed(sample) => Ok(sample)
    Falling(first, later) => Ok(if index == 0 { first } else { later })
    Unavailable => Err(PressureError.Counters("system disk counters are unavailable"))
  }
}

## A reading as the JSON that status prints.
export proc status_json(sample: Sample) -> Result[Str, Error] {
  let percent = json.encode(sample.available.float() * 100.0 / sample.total.float())?
  Ok(f"{{\"path\": {json.encode(sample.path)?}, \"available_bytes\": {sample.available}, \"total_bytes\": {sample.total}, " +
     f"\"free_percent\": {percent}, \"below_threshold\": {if low(sample) { "true" } else { "false" }}, \"threshold_bytes\": {THRESHOLD_BYTES}}}")
}

## The cleanup request for a low reading. The space is truncated, not rounded, so 15.999 GiB never reads as a healthy 16.00 GiB.
export pure cleanup_message(sample: Sample) -> Str {
  let hundredths = sample.available * 100 / 1073741824
  let cents = hundredths % 100
  let gib = f"{hundredths / 100}.{if cents < 10 { "0" } else { "" }}{cents}"
  f"System disk pressure: {sample.path} has {gib} GiB available, strictly below {THRESHOLD_GIB} GiB. " +
  "The coordinator should use the cleanup skill for one bounded pass over its own " +
  "completed worktrees and known disposable scratch. If you are a delegated worker, " +
  "relay this to the parent; do not expand your scope. Recheck agent-disk-pressure status " +
  "before removing anything and after each batch; stop at >=16 GiB. Preserve active, " +
  "leased, dirty, parked, unknown-owner and unintegrated work. Use worktree-retire " +
  "for accepted lanes; never rm a worktree. If no safe candidates remain, report " +
  "the blocker and continue the original task where feasible. Do not poll or repeat " +
  "a fruitless pass. This notice is shared for 30 minutes by harnesses using the same state directory."
}

## The state directory of this host. It is under XDG_STATE_HOME when that is absolute and under the home directory otherwise, with one directory per host so that a shared home cannot let another machine suppress this host's notice.
export proc state_directory() -> Result[Path, Error] {
  let configured = env.get("XDG_STATE_HOME") ?? ""
  let home = env.get("HOME") ?? ""
  let base = if configured.starts_with("/") {
    Path(configured)
  } else if home != "" {
    fp"{home}/.local/state"
  } else {
    fp"{user.current()?.home}/.local/state"
  }
  let host = hash.sha256(bytes.from_text(system.uname()?.nodename)).hex()
  Ok(fp"{base}/usr-disk-pressure/{host[0..16]}")
}

# A regular file that this user owns and that has no other name.
pure private_file(kind: Str, owner: Int, links: Int, uid: Int) -> Bool {
  kind == "file" and owner == uid and links == 1
}

# Creates the host directory private to its owner and refuses one that someone else owns or that is not a directory.
proc ensure_directory(directory: Path, uid: Int) -> Result[Unit, Error] {
  match fs.stat(directory, follow_symlinks: false) {
    Ok(_) => {}
    Err(_) => {
      let parent = directory.parent()
      parent.mkdir(parents: true)?
      match fs.open_root(parent)?.mkdir(Path(directory.name()).require(RelPath)?, mode: 0o700) {
        Ok(_) => {}
        Err(failure) => { if failure.errno != EEXIST { return Err(failure) } }
      }
    }
  }
  let info = fs.stat(directory, follow_symlinks: false)?
  if info.kind != "dir" or info.uid != uid { return Err(PressureError.Unsafe("unsafe disk pressure state directory")) }
  Ok()
}

# The exclusive lock on the notice, or null when another process holds it. The lock file is never unlinked: removing it would let two processes lock different files.
proc claim(directory: Path, uid: Int) -> Result[FsLock?, Error] {
  ensure_directory(directory, uid)?
  let target = fp"{directory}/{LOCK_FILE}"
  match fs.stat(target, follow_symlinks: false) {
    Ok(info) => {
      if !private_file(info.kind, info.uid, info.nlink, uid) { return Err(PressureError.Unsafe("unsafe disk pressure lock")) }
    }
    Err(failure) => {
      if failure.errno != ENOENT { return Err(failure) }
      target.write("", 0o600)?
    }
  }
  match fs.lock(target, nonblocking: true) {
    Ok(lock) => {
      let named = fs.stat(target, follow_symlinks: false)?
      let held = fs.lock_identity(lock)?
      if !private_file(named.kind, named.uid, named.nlink, uid) or named.dev != held.dev or named.ino != held.ino {
        return Err(PressureError.Unsafe("unsafe disk pressure lock"))
      }
      Ok(lock)
    }
    Err(failure) => {
      if failure.errno == 11 or failure.errno == 35 { return Ok(null) }
      Err(failure)
    }
  }
}

pure whole_one(value: Any) -> Bool {
  if value is Int { return value.require(Int) is Ok(1) }
  if value is Float { return value.require(Float) is Ok(1.0) }
  if value is Bool { return value.require(Bool) is Ok(true) }
  false
}

# The text of JSON bytes, which may start with a byte order mark: the earlier Python reference decoded one.
pure json_text(data: Bytes) -> Result[Str, Error] {
  let text = data.utf8()?
  Ok(if text.starts_with("\u{FEFF}") { text[1..text.byte_len()] } else { text })
}

# The time of the last notice, or null for state that is not the version 1 record with a finite, non-negative time.
pure parse_notice(data: Bytes) -> Float? {
  let text = match json_text(data) {
    Ok(found) => found
    Err(_) => { return null }
  }
  let decoded = match json.decode(text) {
    Ok(found) => found
    Err(_) => { return null }
  }
  let fields = match decoded.require(Map[Any]) {
    Ok(found) => found
    Err(_) => { return null }
  }
  if !whole_one(fields.get("version") ?? null) { return null }
  let stamp = fields.get("notified_at") ?? null
  if stamp is Int {
    return match stamp.require(Int) {
      Ok(seconds) => if seconds >= 0 { seconds.float() } else { null }
      Err(_) => null
    }
  }
  if stamp is Float {
    return match stamp.require(Float) {
      Ok(seconds) => if seconds >= 0.0 { seconds } else { null }
      Err(_) => null
    }
  }
  null
}

# The last notice time, null when there is none or it cannot be used, and an error for state that is not safe to read.
proc read_notice(directory: Path, uid: Int) -> Result[Float?, Error] {
  let target = fp"{directory}/{NOTICE_FILE}"
  let info = match fs.stat(target, follow_symlinks: false) {
    Ok(found) => found
    Err(failure) => {
      if failure.errno == ENOENT { return Ok(null) }
      return Err(failure)
    }
  }
  if !private_file(info.kind, info.uid, info.nlink, uid) { return Err(PressureError.Unsafe("unsafe disk pressure state")) }
  if info.size > STATE_LIMIT { return Ok(null) }
  let snapshot = fs.open_root(directory)?.read_regular(Path(NOTICE_FILE).require(RelPath)?, max_bytes: STATE_LIMIT)?
  if !private_file(snapshot.kind, snapshot.uid, snapshot.nlink, uid) { return Err(PressureError.Unsafe("unsafe disk pressure state")) }
  Ok(parse_notice(snapshot.data))
}

# Replaces the notice atomically. A failure here must leave the cleanup request unsent so that competing cleaners do not start.
proc save_notice(directory: Path, now: Float) -> Result[Unit, Error] {
  let text = f"{{\"version\": 1, \"notified_at\": {json.encode(now)?}}}\n"
  fs.open_root(directory)?.write_atomic(Path(NOTICE_FILE).require(RelPath)?, text, mode: 0o600)
}

## The cleanup request, or null when none is due. A healthy disk with no earlier notice is answered from one reading without creating state; recovery clears the notice and rearms; a notice younger than 30 minutes, or one in the future, is not repeated unless the clock moved back before it. A scoped worker never claims a notice.
export proc notification(directory: Path, source: Source, now: Float, scoped: Bool) -> Result[Str?, Error] {
  if scoped { return Ok(null) }
  let sample = take(source, 0)?
  let target = fp"{directory}/{NOTICE_FILE}"
  if !low(sample) and !(fs.stat(target) is Ok(_)) { return Ok(null) }
  let uid = user.current()?.uid
  guard let held = claim(directory, uid)? else { return Ok(null) }
  let previous = read_notice(directory, uid)?
  let fresh = take(source, 1)?
  if !low(fresh) {
    target.remove()?
    return Ok(null)
  }
  if previous != null {
    let age = now - (previous ?? 0.0)
    if age >= 0.0 and age < NOTICE_INTERVAL { return Ok(null) }
  }
  save_notice(directory, now)?
  Ok(cleanup_message(fresh))
}

pure truthy(value: Any) -> Bool {
  if value == null { return false }
  if value is Bool { return value == true }
  if value is Str {
    match value.require(Str) {
      Ok(text) => return text.byte_len() > 0
      Err(_) => return false
    }
  }
  if value is Int {
    match value.require(Int) {
      Ok(number) => return number != 0
      Err(_) => return false
    }
  }
  if value is Float {
    match value.require(Float) {
      Ok(number) => return number != 0.0
      Err(_) => return false
    }
  }
  if value is List[Any] {
    match value.require(List[Any]) {
      Ok(items) => return items.len() > 0
      Err(_) => return false
    }
  }
  if value is Map[Any] {
    match value.require(Map[Any]) {
      Ok(fields) => return fields.len() > 0
      Err(_) => return false
    }
  }
  true
}

# The name of an event that may carry a notice, or null for anything else, including events a child agent raised.
pure eligible(raw: Bytes) -> Str? {
  if raw.len() > INPUT_LIMIT { return null }
  let text = match json_text(raw) {
    Ok(found) => found
    Err(_) => { return null }
  }
  let decoded = match json.decode(text) {
    Ok(found) => found
    Err(_) => { return null }
  }
  let event = match decoded.require(Map[Any]) {
    Ok(found) => found
    Err(_) => { return null }
  }
  if truthy(event.get("agent_id") ?? null) { return null }
  let name = event.get("hook_event_name") ?? null
  if !(name is Str) { return null }
  return match name.require(Str) {
    Ok(found) => if found in EVENTS { found } else { null }
    Err(_) => null
  }
}

## What the hook prints for one event: the JSON that carries a notice, or nothing. Every failure is silent because the hook is advisory: it neither authorizes cleanup nor blocks work.
export proc hook_output(raw: Bytes, directory: Path, source: Source, now: Float, scoped: Bool) -> Str {
  guard let name = eligible(raw) else { return "" }
  let sent = match notification(directory, source, now, scoped) {
    Ok(found) => found
    Err(_) => { return "" }
  }
  guard let message = sent else { return "" }
  let event = match json.encode(name) {
    Ok(text) => text
    Err(_) => { return "" }
  }
  let context = match json.encode(message) {
    Ok(text) => text
    Err(_) => { return "" }
  }
  f"{{\"hookSpecificOutput\": {{\"hookEventName\": {event}, \"additionalContext\": {context}}}}}\n"
}

proc scoped_worker() -> Bool {
  (env.get("USR_SCOPED_WORKER") ?? "") == "1"
}

proc seconds_now() -> Float {
  time.now().float() / 1000.0
}

## The hook command: one event on standard input, the notice on standard output, always status 0.
export proc run_hook(source: Source) -> Result[Int, Error] {
  let raw = io.stdin_read(INPUT_LIMIT + 1) ?? bytes.from_text("")
  if raw.len() > INPUT_LIMIT { return Ok(0) }
  let directory = match state_directory() {
    Ok(found) => found
    Err(_) => { return Ok(0) }
  }
  let output = hook_output(raw, directory, source, seconds_now(), scoped_worker())
  if output != "" { io.write_stdout(output)? }
  Ok(0)
}

## The notify command: the rate-limited cleanup request on standard output. Status 2 and a line on standard error mean the check or the state failed.
export proc run_notify(source: Source) -> Result[Int, Error] {
  let sent = match notification(state_directory()?, source, seconds_now(), scoped_worker()) {
    Ok(found) => found
    Err(failure) => {
      eprint f"agent-disk-pressure: cannot check or record pressure: {failure.message}"
      return Ok(2)
    }
  }
  guard let message = sent else { return Ok(0) }
  io.write_stdout(message + "\n")?
  Ok(0)
}

## The status command: a fresh reading as JSON, status 0 when healthy, 1 when low and 2 when no trustworthy reading exists.
export proc run_status(source: Source) -> Result[Int, Error] {
  let sample = match take(source, 0) {
    Ok(found) => found
    Err(failure) => {
      eprint f"agent-disk-pressure: cannot check or record pressure: {failure.message}"
      return Ok(2)
    }
  }
  io.write_stdout(status_json(sample)? + "\n")?
  Ok(if low(sample) { 1 } else { 0 })
}
