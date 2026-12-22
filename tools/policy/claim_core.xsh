##! Shared model-policy edit claim: record validation, lock protocol, liveness, gate and CLI.

error ClaimError = Failed(message: Str)

## A claim goes stale only when its recorded process is gone AND it is older than this bound.
export const STALE_BOUND_MS = 12 * 60 * 60 * 1000

const LOCK_STALE_MS = 30000
const LOCK_WAIT_MS = 5000
const SCHEMA = 1
const CLAIM_FILE = "claim.json"
const LOCK_DIR = "lock"
const MAX_SAFE_INTEGER = 9007199254740991
const PS_ROW = rx"^\s*(\d+)\s+(\d+)\s+(.*\S)\s*$"
const SHELL_COMMAND = rx"(?:^|\s)-c(?:\s|$)"
const XSH_DIGEST = rx"^[0-9a-f]{64}$"

## The checkout-wide policy claim record stored in claim.json, schema 1.
export type ClaimRecord = {
  schema_version: Int,
  area: Str,
  owner: Str,
  branch: Str?,
  worktree: Str,
  pid: Int,
  host: Str,
  started: Str,
  started_epoch_ms: Int,
}

## The liveness and age reading of one claim record.
export type Verdict = {
  stale: Bool,
  alive: Bool,
  age_ms: Int,
  host_matches: Bool,
  reasons: List[Str],
}

type Layout = {worktree: Path, common_root: Path, state_dir: Path, claim_path: Path, lock_path: Path}
type Row = {ppid: Int, args: Str}
type LockState = {notes: List[Str]}
type Gate = {proceed: Bool, notices: List[Str], message: Str}
type GateProceed = {proceed: Bool, notices: List[Str]}
type GateRefuse = {proceed: Bool, message: Str}
enum ClaimState { NoClaim, ValidClaim(ClaimRecord), CorruptClaim(Str, Int) }
enum AcquireOutcome {
  Acquired(ClaimRecord, List[Str]),
  AlreadyHeld(ClaimRecord, List[Str]),
  TookOver(ClaimRecord, Str, List[Str]),
  Conflict(ClaimRecord, Verdict, List[Str]),
}
enum ReleaseOutcome {
  ReleaseNone(List[Str]),
  ReleaseReleased(ClaimRecord, List[Str]),
  RemovedStale(ClaimRecord, List[Str]),
  RemovedBroken(ClaimRecord?, List[Str]),
  ReleaseConflict(ClaimRecord, Verdict, List[Str]),
}

pure fail(message: Str) -> Error {
  ClaimError.Failed(message)
}

proc git(cwd: Path, argv: List[Str]) -> Result[Str, Error] {
  let result = env ({GIT_OPTIONAL_LOCKS: "0"}) {
    run.capture --text --timeout=10s git -C $cwd @argv
  }?
  if result.status.ok { return Ok(result.stdout.trim()) }
  let command_line = "git -C " + cwd.display() + " " + argv.join(separator: " ")
  Err(fail("Command failed: " + command_line + "\n" + result.stderr))
}

proc realpath(location: Path) -> Path {
  match location.resolve() {
    Ok(found) => found
    Err(_) => location
  }
}

proc repo_layout(cwd: Path) -> Result[Layout, Error] {
  let common = git(cwd, ["rev-parse", "--path-format=absolute", "--git-common-dir"])?
  let worktree = git(cwd, ["rev-parse", "--path-format=absolute", "--show-toplevel"])?
  let common_root = realpath(Path(common)).dirname()
  let state_dir = fp"{common_root}/.work/policy-claim"
  Ok(Layout(worktree: realpath(Path(worktree)), common_root: common_root, state_dir: state_dir,
            claim_path: fp"{state_dir}/{CLAIM_FILE}", lock_path: fp"{state_dir}/{LOCK_DIR}"))
}

pure safe_integer(value: Any) -> Int? {
  match value.require(Int) {
    Ok(whole) => {
      if whole >= 0 - MAX_SAFE_INTEGER and whole <= MAX_SAFE_INTEGER { return whole }
      return null
    }
    Err(_) => {}
  }
  match value.require(Float) {
    Ok(real) => {
      match real.floor() {
        Ok(whole) => {
          if real == whole.float() and whole >= 0 - MAX_SAFE_INTEGER and whole <= MAX_SAFE_INTEGER { return whole }
          return null
        }
        Err(_) => { return null }
      }
    }
    Err(_) => null
  }
}

proc node_string(value: Any) -> Str {
  if value == null { return "null" }
  if value is Bool { return if value.require(Bool) ?? false { "true" } else { "false" } }
  if value is Str { return value.require(Str) ?? "" }
  if value is Int { return f"{value.require(Int) ?? 0}" }
  if value is Float {
    let real = value.require(Float) ?? 0.0
    match real.floor() {
      Ok(whole) => {
        if real == whole.float() { return f"{whole}" }
      }
      Err(_) => {}
    }
    return f"{real}"
  }
  if value is List[Any] {
    let items = value.require(List[Any]) ?? []
    return [if item == null { "" } else { node_string(item) } for item in items].join(separator: ",")
  }
  "[object Object]"
}

proc required_string(table: Map[Any], field: Str) -> Result[Str, Error] {
  match table.get(field) {
    Ok(value) => {
      match value.require(Str) {
        Ok(text) => {
          if text != "" { return Ok(text) }
        }
        Err(_) => {}
      }
    }
    Err(_) => {}
  }
  Err(fail(f"claim field {field} is missing"))
}

## Validate one claim record from JSON text.
export proc parse_record(text: Str) -> Result[ClaimRecord, Error] {
  let decoded = match json.decode(text) {
    Ok(value) => value
    Err(failure) => { return Err(fail(failure.message)) }
  }
  let table = match decoded.require(Map[Any]) {
    Ok(value) => value
    Err(_) => { return Err(fail("claim is not an object")) }
  }
  let schema_value = table.get("schema_version")
  let schema_int = match schema_value {
    Ok(value) => safe_integer(value) ?? 0
    Err(_) => 0
  }
  if schema_int != SCHEMA {
    let shown = match schema_value {
      Ok(value) => node_string(value)
      Err(_) => "undefined"
    }
    return Err(fail("unsupported claim schema version: " + shown))
  }
  let area_value = table.get("area")
  let area_ok = match area_value {
    Ok(value) => match value.require(Str) {
      Ok(text) => text == "policy"
      Err(_) => false
    }
    Err(_) => false
  }
  if !area_ok {
    let shown = match area_value {
      Ok(value) => node_string(value)
      Err(_) => "undefined"
    }
    return Err(fail("unsupported claim area: " + shown))
  }
  let owner = required_string(table, "owner")?
  let worktree = required_string(table, "worktree")?
  let host = required_string(table, "host")?
  let started = required_string(table, "started")?
  var branch: Str? = null
  match table.get("branch") {
    Ok(value) => {
      if value != null {
        match value.require(Str) {
          Ok(text) => { branch = text }
          Err(_) => { return Err(fail("claim field branch is invalid")) }
        }
      }
    }
    Err(_) => { return Err(fail("claim field branch is invalid")) }
  }
  let pid_int = match table.get("pid") {
    Ok(value) => safe_integer(value) ?? 0
    Err(_) => 0
  }
  if pid_int <= 0 { return Err(fail("claim field pid is invalid")) }
  let started_ms = match table.get("started_epoch_ms") {
    Ok(value) => safe_integer(value) ?? 0
    Err(_) => 0
  }
  if started_ms <= 0 { return Err(fail("claim field started_epoch_ms is invalid")) }
  Ok(ClaimRecord(schema_version: SCHEMA, area: "policy", owner: owner, branch: branch, worktree: worktree,
                 pid: pid_int, host: host, started: started, started_epoch_ms: started_ms))
}

proc mtime_ms(location: Path) -> Int {
  match fs.stat(location, follow_symlinks: true) {
    Ok(info) => info.mtime_ns / 1000000
    Err(_) => 0
  }
}

proc read_claim(claim_path: Path) -> Result[ClaimState, Error] {
  let raw = match claim_path.read_bytes() {
    Ok(data) => data
    Err(failure) => {
      if failure.errno == 2 { return Ok(NoClaim) }
      return Err(failure)
    }
  }
  let text = match raw.utf8() {
    Ok(value) => value
    Err(failure) => { return Ok(CorruptClaim(failure.message, mtime_ms(claim_path))) }
  }
  match parse_record(text) {
    Ok(record) => Ok(ValidClaim(record))
    Err(failure) => Ok(CorruptClaim(failure.message, mtime_ms(claim_path)))
  }
}

## Process liveness by POSIX signal zero; EPERM still means the process exists.
export proc pid_alive(pid: Int) -> Bool {
  match process.kill(pid, signal: "0") {
    Ok(_) => true
    Err(failure) => (failure.errno ?? 0) == 1
  }
}

pure format_age(milliseconds: Int) -> Str {
  let minutes = milliseconds / 60000
  if minutes < 1 { return "under a minute" }
  if minutes < 60 { return f"{minutes}m" }
  let hours = minutes / 60
  if hours < 48 {
    let remainder = minutes % 60
    if remainder != 0 { return f"{hours}h{remainder}m" }
    return f"{hours}h"
  }
  let days = hours / 24
  let remainder = hours % 24
  if remainder != 0 { return f"{days}d{remainder}h" }
  f"{days}d"
}

## Staleness needs both a dead (or unverifiable) process and an age beyond the bound.
export proc evaluate(record: ClaimRecord, now_ms: Int, stale_bound_ms: Int) -> Result[Verdict, Error] {
  let host = system.hostname()?
  let host_matches = record.host == host
  let alive = if host_matches { pid_alive(record.pid) } else { false }
  let raw_age = now_ms - record.started_epoch_ms
  let age_ms = if raw_age < 0 { 0 } else { raw_age }
  var reasons: List[Str] = []
  if !host_matches {
    reasons = reasons.push(f"recorded host {record.host} is not this host, so process liveness cannot be verified")
  }
  if alive {
    reasons = reasons.push(f"pid {record.pid} is alive")
  } else if host_matches {
    reasons = reasons.push(f"pid {record.pid} is gone")
  } else {
    reasons = reasons.push(f"pid {record.pid} is gone or unverifiable")
  }
  if age_ms > stale_bound_ms {
    reasons = reasons.push(f"age {format_age(age_ms)} exceeds the {format_age(stale_bound_ms)} stale bound")
  } else {
    reasons = reasons.push(f"age {format_age(age_ms)} is within the {format_age(stale_bound_ms)} stale bound")
  }
  Ok(Verdict(stale: !alive and age_ms > stale_bound_ms, alive: alive, age_ms: age_ms, host_matches: host_matches, reasons: reasons))
}

pure sanitize(value: Str) -> Str {
  var out = ""
  var pending_space = false
  var units = 0
  for letter in value {
    let code = letter.ord() ?? 0
    let whitespace = letter.trim() == "" or code <= 31 or (code >= 127 and code <= 159)
    if whitespace {
      if out != "" { pending_space = true }
    } else {
      if pending_space {
        out += " "
        pending_space = false
        units += 1
      }
      let width = if code > 65535 { 2 } else { 1 }
      if units + width > 80 { break }
      out += letter
      units += width
    }
  }
  out
}

## An agent or session identifier from the environment when present, else user@host.
export proc owner_identity() -> Result[Str, Error] {
  let known = [["USR_SESSION_ID", "session"], ["CLAUDE_CODE_SESSION_ID", "claude-code"], ["PI_SESSION_ID", "pi"],
               ["CODEX_SESSION_ID", "codex"], ["OPENCODE_SESSION_ID", "opencode"], ["DEVIN_SESSION_ID", "devin"],
               ["AGENT_SESSION_ID", "agent"]]
  for pair in known {
    match env.get(pair[0]) {
      Ok(value) => {
        if value.trim() != "" { return Ok(pair[1] + ":" + sanitize(value)) }
      }
      Err(_) => {}
    }
  }
  let user = match user.current() {
    Ok(info) => info.name
    Err(_) => "unknown"
  }
  let host = system.hostname()?
  Ok(f"{user}@{host}")
}

## Find the invoking session process id from ps output, skipping transient shells, make, launchers, XSH and node.
export pure session_pid_from(ps_output: Str, start_pid: Int) -> Int {
  var rows: Map[Row] = {}
  for line in ps_output.split("\n") {
    if PS_ROW.matches(line) {
      let caps = PS_ROW.captures(line)
      if caps.len() >= 4 {
        let pid = caps[1].parse_int() ?? 0
        let ppid = caps[2].parse_int() ?? 0
        rows[f"{pid}"] = Row(ppid: ppid, args: caps[3])
      }
    }
  }
  var current = start_pid
  for _ in range(10) {
    let row = rows.get(f"{current}") ?? Row(ppid: 0, args: "")
    if row.ppid == current or row.ppid <= 0 { break }
    let words = row.args.fields()
    let first = if words.len() > 0 { words[0] } else { "" }
    let base = Path(first).basename()
    let command = if base.starts_with("-") { base[1..base.byte_len()] } else { base }
    let shell = command in ["sh", "dash", "bash", "zsh"]
    let transient_shell = shell and SHELL_COMMAND.matches(row.args)
    let build = command == "make" or command == "gmake"
    var launcher = command == "claim.sh"
    if !launcher {
      for word in words {
        if Path(word).basename() == "claim.sh" { launcher = true }
      }
    }
    let xsh_runtime = command == "xsh" or XSH_DIGEST.matches(command)
    let node_generator = command == "node" and "tools/policy/" in row.args
    if !transient_shell and !build and !launcher and !xsh_runtime and !node_generator { return current }
    current = row.ppid
  }
  start_pid
}

proc session_pid() -> Int {
  let start = match process.parent_pid() {
    Ok(pid) => pid
    Err(_) => 0
  }
  match try run.capture --text --timeout=10s ps -eo pid=,ppid=,args= {
    Ok(result) => if result.status.ok { session_pid_from(result.stdout, start) } else { start }
    Err(_) => start
  }
}

proc build_record(layout: Layout, now_ms: Int) -> Result[ClaimRecord, Error] {
  var branch: Str? = null
  match git(layout.worktree, ["symbolic-ref", "--quiet", "--short", "HEAD"]) {
    Ok(text) => { if text != "" { branch = text } }
    Err(_) => {}
  }
  let owner = owner_identity()?
  let host = system.hostname()?
  let started = time.format_ms(now_ms, "%Y-%m-%dT%H:%M:%S.%3NZ", utc: true)?
  Ok(ClaimRecord(schema_version: SCHEMA, area: "policy", owner: owner, branch: branch,
                 worktree: layout.worktree.display(), pid: session_pid(), host: host,
                 started: started, started_epoch_ms: now_ms))
}

proc write_claim_atomic(layout: Layout, record: ClaimRecord) -> Result[Unit, Error] {
  let temporary = fp"{layout.state_dir}/claim.json.tmp.{process.current_pid()?}"
  let content = json.encode(record, pretty: true, field_order: ["schema_version", "area", "owner", "branch",
    "worktree", "pid", "host", "started", "started_epoch_ms"])? + "\n"
  temporary.write(content, mode: 0o600)?
  temporary.rename(to: layout.claim_path, overwrite: true)?
  Ok()
}

proc ensure_state_dir(layout: Layout) -> Result[Unit, Error] {
  if !layout.state_dir.exists()? {
    let made = with root = fs.open_root(layout.common_root)? {
      root.mkdir(Path(".work/policy-claim").require(RelPath)?, parents: true, mode: 0o700)
    }
    match made {
      Ok(_) => {}
      Err(failure) => { if (failure.errno ?? 0) != 17 { return Err(failure) } }
    }
    let work_dir = fp"{layout.common_root}/.work"
    if fs.stat(layout.common_root)?.mode.bit_and(0o2000) != 0 and fs.stat(work_dir)?.mode.bit_and(0o2000) == 0 {
      work_dir.chmod(0o2700)?
    }
    if fs.stat(work_dir)?.mode.bit_and(0o2000) != 0 and fs.stat(layout.state_dir)?.mode.bit_and(0o2000) == 0 {
      layout.state_dir.chmod(0o2700)?
    }
  }
  Ok()
}

proc acquire_lock(layout: Layout) -> Result[LockState, Error] {
  ensure_state_dir(layout)?
  let deadline = time.now() + LOCK_WAIT_MS
  let candidate = fp"{layout.state_dir}/.lock-candidate.{process.current_pid()?}"
  let _ = candidate.remove()
  var notes: List[Str] = []
  while true {
    match candidate.mkdir() {
      Ok(_) => {}
      Err(failure) => { if (failure.errno ?? 0) != 17 { return Err(failure) } }
    }
    match fs.rename_noreplace(candidate, layout.lock_path) {
      Ok(_) => { break }
      Err(failure) => {
        let _ = candidate.remove()
        if (failure.errno ?? 0) != 17 { return Err(failure) }
        var age_ms = LOCK_STALE_MS + 1
        match fs.stat(layout.lock_path, follow_symlinks: true) {
          Ok(info) => { age_ms = time.now() - info.mtime_ns / 1000000 }
          Err(_) => {}
        }
        if age_ms > LOCK_STALE_MS {
          notes = notes.push(f"policy claim lock was older than {format_age(LOCK_STALE_MS)}; its holder crashed, breaking the abandoned lock")
          let _ = layout.lock_path.remove_dir()
          continue
        }
        if time.now() > deadline { return Err(fail("policy claim lock stayed busy; retry the command")) }
        time.sleep(40ms)?
      }
    }
  }
  Ok(LockState(notes: notes))
}

proc is_self(record: ClaimRecord, layout: Layout) -> Bool {
  realpath(Path(record.worktree)) == layout.worktree
}

proc describe(record: ClaimRecord, verdict: Verdict, now_ms: Int) -> Str {
  let age = format_age(max_value(0, now_ms - record.started_epoch_ms))
  let branch = if record.branch == null { "(detached HEAD)" } else { record.branch ?? "" }
  let status = if verdict.alive { " (alive)" } else { " (gone)" }
  [f"  owner:    {record.owner}", f"  branch:   {branch}", f"  worktree: {record.worktree}",
   f"  pid:      {record.pid}{status}", f"  started:  {record.started} ({age} ago)"].join(separator: "\n")
}

pure max_value(left: Int, right: Int) -> Int {
  if left > right { left } else { right }
}

const SEE_OR_BREAK = "Run `make policy-claims` to inspect the claim, or `sh tools/policy/claim.sh break` to break it after coordinating with the owner."

proc conflict_message(record: ClaimRecord, verdict: Verdict) -> Str {
  var lines: List[Str] = ["policy claim held by another live session:", describe(record, verdict, time.now())]
  for reason in verdict.reasons { lines = lines.push(f"  {reason}") }
  lines = lines.push(SEE_OR_BREAK)
  lines.join(separator: "\n")
}

proc corrupt_claim_error(layout: Layout, detail: Str) -> Str {
  f"policy claim file {layout.claim_path} is corrupt ({detail}) and too recent to override; inspect it and run `sh tools/policy/claim.sh break` if it should be removed"
}

proc acquire(cwd: Path, now_ms: Int) -> Result[AcquireOutcome, Error] {
  let layout = repo_layout(cwd)?
  let record = build_record(layout, now_ms)?
  let lock = acquire_lock(layout)?
  defer { let _ = layout.lock_path.remove_dir() }
  let notes = lock.notes
  let state = read_claim(layout.claim_path)?
  match state {
    ValidClaim(existing) => {
      if is_self(existing, layout) { return Ok(AlreadyHeld(existing, notes)) }
      let verdict = evaluate(existing, now_ms, STALE_BOUND_MS)?
      if !verdict.stale { return Ok(Conflict(existing, verdict, notes)) }
      write_claim_atomic(layout, record)?
      let reason_lines = [f"  {reason}" for reason in verdict.reasons].join(separator: "\n")
      let prior = f"stale claim taken over (never silently):\n{describe(existing, verdict, now_ms)}\n{reason_lines}"
      return Ok(TookOver(record, prior, notes))
    }
    CorruptClaim(detail, modified_ms) => {
      let age_ms = max_value(0, now_ms - modified_ms)
      if modified_ms > 0 and age_ms <= STALE_BOUND_MS {
        return Err(fail(corrupt_claim_error(layout, detail)))
      }
      write_claim_atomic(layout, record)?
      let prior = f"corrupt claim file older than the {format_age(STALE_BOUND_MS)} bound replaced ({detail})"
      return Ok(TookOver(record, prior, notes))
    }
    NoClaim => {
      write_claim_atomic(layout, record)?
      Ok(Acquired(record, notes))
    }
  }
}

proc release(cwd: Path, now_ms: Int, force: Bool) -> Result[ReleaseOutcome, Error] {
  let layout = repo_layout(cwd)?
  let lock = acquire_lock(layout)?
  defer { let _ = layout.lock_path.remove_dir() }
  let notes = lock.notes
  let state = read_claim(layout.claim_path)?
  match state {
    NoClaim => Ok(ReleaseNone(notes))
    CorruptClaim(detail, modified_ms) => {
      let age_ms = max_value(0, now_ms - modified_ms)
      if !force and modified_ms > 0 and age_ms <= STALE_BOUND_MS {
        return Err(fail(corrupt_claim_error(layout, detail)))
      }
      layout.claim_path.unlink()?
      Ok(RemovedBroken(null, notes.push(f"removed corrupt claim file ({detail})")))
    }
    ValidClaim(existing) => {
      if !force and !is_self(existing, layout) {
        let verdict = evaluate(existing, now_ms, STALE_BOUND_MS)?
        if !verdict.stale { return Ok(ReleaseConflict(existing, verdict, notes)) }
        layout.claim_path.unlink()?
        let updated = notes.push(f"removed another session's stale claim:\n{describe(existing, verdict, now_ms)}")
        return Ok(RemovedStale(existing, updated))
      }
      let prior = existing
      layout.claim_path.unlink()?
      if force and !is_self(prior, layout) { Ok(RemovedBroken(prior, notes)) } else { Ok(ReleaseReleased(prior, notes)) }
    }
  }
}

proc gate_generate(root: Path) -> Gate {
  let layout = match repo_layout(root) {
    Ok(value) => value
    Err(failure) => {
      let first = failure.message.split("\n")[0]
      return Gate(proceed: true, notices: [f"policy claim check skipped: {root.display()} is not in a Git worktree ({first})"], message: "")
    }
  }
  let state = match read_claim(layout.claim_path) {
    Ok(value) => value
    Err(failure) => { return Gate(proceed: false, notices: [], message: f"policy claim could not be read: {failure.message}") }
  }
  match state {
    NoClaim => { return Gate(proceed: true, notices: [], message: "") }
    ValidClaim(existing) => {
      if is_self(existing, layout) { return Gate(proceed: true, notices: [], message: "") }
    }
    CorruptClaim(_, _) => {}
  }
  let now_ms = time.now()
  let outcome = match acquire(root, now_ms) {
    Ok(value) => value
    Err(failure) => { return Gate(proceed: false, notices: [], message: failure.message) }
  }
  match outcome {
    Conflict(record, verdict, _) => Gate(proceed: false, notices: [], message: conflict_message(record, verdict))
    Acquired(_, notes) => Gate(proceed: true, notices: notes, message: "")
    AlreadyHeld(_, notes) => Gate(proceed: true, notices: notes, message: "")
    TookOver(_, prior, notes) => Gate(proceed: true, notices: notes.push(prior), message: "")
  }
}

proc status_text(cwd: Path) -> Result[Str, Error] {
  let layout = repo_layout(cwd)?
  let state = read_claim(layout.claim_path)?
  match state {
    NoClaim => Ok(f"policy claim: none — the model-policy area is unclaimed in this checkout\n  state: {layout.claim_path}\n  claim it with `make policy-claim` before editing model policy")
    CorruptClaim(detail, modified_ms) => {
      let age = if modified_ms != 0 { format_age(max_value(0, time.now() - modified_ms)) } else { "unknown" }
      Ok(f"policy claim: CORRUPT — {layout.claim_path} cannot be parsed ({detail}); file age {age}\n  it blocks until it ages past the stale bound; inspect it and run `sh tools/policy/claim.sh break` if it should be removed")
    }
    ValidClaim(record) => {
      let now_ms = time.now()
      let verdict = evaluate(record, now_ms, STALE_BOUND_MS)?
      let self = is_self(record, layout)
      let head = if verdict.stale { "stale" } else if verdict.host_matches { "live" } else { "live unless aged out (pid unverifiable across hosts)" }
      let suffix = if self { " — held by this worktree" } else { "" }
      var lines: List[Str] = [f"policy claim: held — {head}{suffix}", describe(record, verdict, now_ms)]
      for reason in verdict.reasons { lines = lines.push(f"  {reason}") }
      lines = lines.push(f"  state: {layout.claim_path}")
      Ok(lines.join(separator: "\n"))
    }
  }
}

proc acquire_notes(outcome: AcquireOutcome) -> List[Str] {
  match outcome {
    Acquired(_, notes) => notes
    AlreadyHeld(_, notes) => notes
    TookOver(_, _, notes) => notes
    Conflict(_, _, notes) => notes
  }
}

proc release_notes(outcome: ReleaseOutcome) -> List[Str] {
  match outcome {
    ReleaseNone(notes) => notes
    ReleaseReleased(_, notes) => notes
    RemovedStale(_, notes) => notes
    RemovedBroken(_, notes) => notes
    ReleaseConflict(_, _, notes) => notes
  }
}

proc print_acquire_outcome(outcome: AcquireOutcome) -> Result[Int, Error] {
  for note in acquire_notes(outcome) { eprint f"policy claim: {note}" }
  match outcome {
    Conflict(record, verdict, _) => {
      eprint conflict_message(record, verdict)
      Ok(1)
    }
    else => Ok(0)
  }
}

proc print_release_outcome(outcome: ReleaseOutcome) -> Result[Int, Error] {
  for note in release_notes(outcome) { eprint f"policy claim: {note}" }
  match outcome {
    ReleaseConflict(record, verdict, _) => {
      eprint conflict_message(record, verdict)
      Ok(1)
    }
    else => Ok(0)
  }
}

const USAGE = "usage: sh tools/policy/claim.sh <claim|release|status|break|gate> [DIR]"

## Run one claim command, returning its exit status.
export proc run_cli(argv: List[Str], cwd: Path) -> Result[Int, Error] {
  if argv.len() == 0 {
    eprint $USAGE
    return Ok(2)
  }
  let command = argv[0]
  if !(command in ["claim", "release", "status", "break", "gate"]) {
    eprint $USAGE
    return Ok(2)
  }
  if command == "gate" {
    if argv.len() > 2 {
      eprint $USAGE
      return Ok(2)
    }
    let root = if argv.len() == 2 { Path(argv[1]) } else { cwd }
    let gate = gate_generate(root)
    let reply = if gate.proceed {
      json.encode(GateProceed(proceed: true, notices: gate.notices))?
    } else {
      json.encode(GateRefuse(proceed: false, message: gate.message))?
    }
    io.write_stdout(reply + "\n")?
    return Ok(0)
  }
  if argv.len() != 1 {
    eprint $USAGE
    return Ok(2)
  }
  if command == "status" {
    match status_text(cwd) {
      Ok(text) => {
        io.write_stdout(text + "\n")?
        return Ok(0)
      }
      Err(failure) => {
        eprint f"policy claim: {failure.message}"
        return Ok(1)
      }
    }
  }
  if command == "claim" {
    let outcome = match acquire(cwd, time.now()) {
      Ok(value) => value
      Err(failure) => {
        eprint f"policy claim: {failure.message}"
        return Ok(1)
      }
    }
    let code = print_acquire_outcome(outcome)?
    match outcome {
      Acquired(record, _) => {
        io.write_stdout(f"policy claim held by this worktree ({record.owner}) since {record.started}; release it with `make policy-release` when policy work is done\n")?
      }
      AlreadyHeld(record, _) => {
        io.write_stdout(f"policy claim already held by this worktree since {record.started}\n")?
      }
      TookOver(record, prior, _) => {
        eprint f"policy claim: {prior}"
        io.write_stdout(f"policy claim held by this worktree ({record.owner}) since {record.started}; release it with `make policy-release` when policy work is done\n")?
      }
      Conflict(_, _, _) => {}
    }
    return Ok(code)
  }
  if command == "release" {
    let outcome = match release(cwd, time.now(), false) {
      Ok(value) => value
      Err(failure) => {
        eprint f"policy claim: {failure.message}"
        return Ok(1)
      }
    }
    let code = print_release_outcome(outcome)?
    match outcome {
      ReleaseNone(_) => io.write_stdout("policy claim: none held; nothing to release\n")?
      ReleaseReleased(prior, _) => io.write_stdout(f"policy claim released (was held since {prior.started})\n")?
      RemovedStale(_, _) => io.write_stdout("policy claim: removed another session's stale claim\n")?
      RemovedBroken(_, _) => io.write_stdout("policy claim: removed\n")?
      ReleaseConflict(_, _, _) => {}
    }
    return Ok(code)
  }
  let outcome = match release(cwd, time.now(), true) {
    Ok(value) => value
    Err(failure) => {
      eprint f"policy claim: {failure.message}"
      return Ok(1)
    }
  }
  let code = print_release_outcome(outcome)?
  match outcome {
    ReleaseNone(_) => io.write_stdout("policy claim: none held; nothing to break\n")?
    ReleaseReleased(prior, _) => io.write_stdout(f"policy claim broken; removed claim held by {prior.owner} since {prior.started}\n")?
    RemovedStale(prior, _) => io.write_stdout(f"policy claim broken; removed claim held by {prior.owner} since {prior.started}\n")?
    RemovedBroken(prior, _) => {
      if prior != null {
        let held = prior
        io.write_stdout(f"policy claim broken; removed claim held by {held.owner} since {held.started}\n")?
      } else {
        io.write_stdout("policy claim broken; corrupt claim removed\n")?
      }
    }
    ReleaseConflict(_, _, _) => {}
  }
  Ok(code)
}
