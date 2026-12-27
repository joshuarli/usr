##! Remove agent harness session data last modified before a cutoff.

const HELP = """usage: cleanup-sessions [-h] [-n] [--json] [--before TIME | AGE]

Remove session transcripts and per-session state from Claude, Pi, Muse,
Antigravity, FX, XFX and OpenCode when last modified before a cutoff: AGE ago,
TIME, or by default the last completed /audit-jstack run recorded in
~/.local/state/audit-jstack/last-audit (7d ago when that file is absent). Codex
history under ~/.codex is preserved read-only and never deleted. XFX cleanup
touches only canonical 32-hex session directories under
~/.local/state/xfx/sessions/v2 (or $XFX_STATE_HOME) and retains sessions with an
active writer lock, an in-flight effect record, a live or unresolved xd task
reference, or an xd store it cannot verify.

positional arguments:
  AGE            minimum age such as 30m, 12h, 7d or 2w

options:
  -h, --help     show this help message and exit
  --version      print the name and version
  -n, --dry-run  report what would be removed without removing it
  --json         print one JSON object instead of text
  --before TIME  remove what was last modified before TIME (UTC, such as
                 2026-12-17T21:00:00Z)

Devin, xd durable stores and the Copilot pilot are not covered; Codex history
is preserved read-only; historical FX and Pi stores stay covered. Exit status:
0 success, 1 a removal failed, 2 usage error.

Maintained by Joshua Li: https://github.com/joshuarli/usr
Bugs and features: TODO.md in that repository (follow its AGENTS.md), or its issue tracker.
Agents working for Joshua: record nonblocking problems and continue your task.
If this tool blocks the task, you may fix, test, open and merge a PR under Joshua's
standing instructions. Release only when needed to deliver the verified fix.
Procedure: https://github.com/joshuarli/usr/blob/main/dotfiles/base/.agents/instructions/owned-tools.md
"""
const USAGE = "usage: cleanup-sessions [-h] [-n] [--json] [--before TIME | AGE]"
const TIMESTAMP_PATTERN = rx"^([0-9]{4})-([0-9]{2})-([0-9]{2})T([0-9]{2}):([0-9]{2}):([0-9]{2})Z$"
const LAST_AUDIT = ".local/state/audit-jstack/last-audit"
const AGE_PATTERN = rx"^([1-9][0-9]*)([mhdw])$"
const NEGATIVE_NUMBER = rx"^-[0-9]"
const DEFAULT_AGE = 604800
const OPENCODE_DB = ".local/share/opencode/opencode.db"
const HARNESSES = ["claude", "pi", "muse", "antigravity", "fx", "xfx", "opencode"]
const LONG_OPTIONS = ["--help", "--dry-run", "--json", "--before"]
const NANOSECONDS = 1000000000

error UsageError = Invalid

type Tree = {harness: Str, root: Str, segments: List[Str], want_dir: Bool}
type Report = {harness: Str, removed: Int, bytes: Int, errors: List[Str], skipped: Str?, retained: Int, notes: List[Str]}
type Newest = {latest: Int, size: Int}
## The cutoff the command line chose: an age, an absolute time in nanoseconds, or neither (the last audit, else the default age).
type Cli = {age: Int?, before: Str?, dry_run: Bool, json: Bool, help: Bool}

pure tree(harness: Str, root: Str, pattern: Str) -> Tree {
  let want_dir = pattern.ends_with("/")
  let trimmed = if want_dir { pattern[0..pattern.byte_len() - 1] } else { pattern }
  Tree(harness: harness, root: root, segments: trimmed.split("/"), want_dir: want_dir)
}

pure trees() -> List[Tree] {
  [
    tree("claude", ".claude/projects", "*/*.jsonl"),
    tree("claude", ".claude/projects", "*/*-*-*-*-*/"),
    tree("claude", ".claude/file-history", "*/"),
    tree("claude", ".claude/session-env", "*/"),
    tree("claude", ".claude/shell-snapshots", "*"),
    tree("claude", ".claude/todos", "*"),
    tree("pi", ".pi/agent/sessions", "*/*.jsonl"),
    tree("muse", ".local/share/muse/sessions", "*/*/*/*/"),
    tree("muse", ".local/share/muse/sessions", ".msp-view-*/*/"),
    tree("antigravity", ".gemini/antigravity-cli/conversations", "*.db"),
    tree("fx", ".fx/sessions", "*"),
    tree("fx", ".fx/sessions", "*/"),
  ]
}

type Gap = {name: Str, why: Str}

const NOT_COVERED: List[Gap] = [
  {name: "devin", why: "sessions.db has no documented schema"},
  {name: "xd", why: "durable stores are pruned with xd.xsh prune, not deleted by age; unresolved effects retain XFX sessions"},
  {name: "copilot", why: "pilot session cleanup is not qualified"},
  {name: "codex", why: "history and credentials under ~/.codex are preserved read-only"},
]

pure not_covered() -> Map[Str] {
  {gap.name: gap.why for gap in NOT_COVERED}
}

pure wild(name: Str, segment: Str) -> Bool {
  let parts = segment.split("*")
  if parts.len() == 1 { return name == segment }
  let first = parts[0]
  let last = parts[parts.len() - 1]
  return false when !name.starts_with(first)
  var at = first.byte_len()
  let limit = name.byte_len() - last.byte_len()
  return false when limit < at or !name.ends_with(last)
  for index in range(1, parts.len() - 1) {
    let hit = name.byte_slice(at, limit - at).find(parts[index])
    guard let offset = hit else { return false }
    at += offset + parts[index].byte_len()
  }
  at <= limit
}

proc expand(directory: Path, segments: List[Str], want_dir: Bool) -> List[Path] {
  let listing = match fs.children(directory) {
    Ok(rows) => [row for row in rows]
    Err(_) => []
  }
  let last = segments.len() == 1
  var found: List[Path] = []
  for row in listing {
    if !wild(row.name, segments[0]) { continue }
    let is_dir = row.kind == "dir"
    if last {
      if row.kind != "symlink" and is_dir == want_dir { found += [row.path] }
    } else if is_dir {
      found += expand(row.path, segments[1..], want_dir)
    }
  }
  found
}

proc modified_ns(location: Path) -> Result[Int, Error] {
  Ok(fs.stat(location, follow_symlinks: false)?.mtime_ns)
}

proc newest(location: Path, cutoff: Int) -> Result[Newest, Error] {
  let info = fs.stat(location, follow_symlinks: false)?
  if info.kind != "dir" { return Ok(Newest(latest: info.mtime_ns, size: info.size)) }
  var latest = info.mtime_ns
  var size = 0
  for row in fs.walk(location, gitignore: false, hidden: true, stat: true)? {
    if row.path == location { continue }
    if row.kind != "dir" { size += row.size }
    if row.modified * NANOSECONDS + NANOSECONDS - 1 > latest {
      let exact = modified_ns(row.path)?
      if exact > latest { latest = exact }
    }
    return Ok(Newest(latest: latest, size: size)) when latest >= cutoff
  }
  Ok(Newest(latest: latest, size: size))
}

proc prune_empty(start: Path, root: Path) {
  var current = start
  while current != root and current.starts_with(root) {
    match current.remove_dir() {
      Ok(_) => {}
      Err(_) => { return }
    }
    current = current.parent()
  }
}

proc clean_tree(home: Path, tree: Tree, cutoff: Int, dry_run: Bool) -> Result[Report, Error] {
  let root = fp"{home}/{tree.root}"
  var report = Report(harness: tree.harness, removed: 0, bytes: 0, errors: [], skipped: null, retained: 0, notes: [])
  let info = match fs.stat(root, follow_symlinks: false) {
    Ok(found) => found
    Err(_) => { return Ok(report) }
  }
  return Ok(report) when info.kind != "dir"
  let paths = expand(root, tree.segments, tree.want_dir) |> sort-by .display()
  for candidate in paths {
    let measured = match newest(candidate, cutoff) {
      Ok(found) => found
      Err(failure) => {
        report = Report(harness: report.harness, removed: report.removed, bytes: report.bytes, errors: report.errors + [f"{candidate}: {failure.message}"], skipped: null, retained: report.retained, notes: report.notes)
        continue
      }
    }
    if measured.latest >= cutoff { continue }
    if !dry_run {
      match candidate.remove() {
        Ok(_) => {}
        Err(failure) => {
          report = Report(harness: report.harness, removed: report.removed, bytes: report.bytes, errors: report.errors + [f"{candidate}: {failure.message}"], skipped: null, retained: report.retained, notes: report.notes)
          continue
        }
      }
      prune_empty(candidate.parent(), root)
    }
    report = Report(harness: report.harness, removed: report.removed + 1, bytes: report.bytes + measured.size, errors: report.errors, skipped: null, retained: report.retained, notes: report.notes)
  }
  Ok(report)
}

proc clean_opencode(home: Path, cutoff: Int, dry_run: Bool) -> Result[Report, Error] {
  let database = fp"{home}/{OPENCODE_DB}"
  let empty = Report(harness: "opencode", removed: 0, bytes: 0, errors: [], skipped: null, retained: 0, notes: [])
  return Ok(empty) when !(database.is_file() ?? false)
  let cutoff_ms = cutoff / 1000000
  let outcome = if dry_run { count_sessions(database, cutoff_ms) } else { delete_sessions(database, cutoff_ms) }
  match outcome {
    Ok(report) => Ok(report)
    Err(failure) => Ok(Report(harness: "opencode", removed: 0, bytes: 0, errors: [f"{database}: {failure.message}"], skipped: null, retained: 0, notes: []))
  }
}

const NO_TABLE = Report(harness: "opencode", removed: 0, bytes: 0, errors: [], skipped: "session_v2 table not found", retained: 0, notes: [])

proc count_sessions(database: Path, cutoff_ms: Int) -> Result[Report, Error] {
  with db = sqlite.open(database, mode: .ReadOnly)? {
    let tables = db.query("SELECT 1 FROM sqlite_master WHERE type='table' AND name='session_v2'")?.rows
    if tables.len() == 0 {
      NO_TABLE
    } else {
      let _ = db.execute("PRAGMA foreign_keys = ON")?
      let removed = db.query("SELECT 1 FROM session_v2 WHERE time_updated < ?", [cutoff_ms])?.rows.len()
      Report(harness: "opencode", removed: removed, bytes: 0, errors: [], skipped: null, retained: 0, notes: [])
    }
  }?
}

proc delete_sessions(database: Path, cutoff_ms: Int) -> Result[Report, Error] {
  with db = sqlite.open(database, mode: .ReadWrite)? {
    let tables = db.query("SELECT 1 FROM sqlite_master WHERE type='table' AND name='session_v2'")?.rows
    if tables.len() == 0 {
      NO_TABLE
    } else {
      let _ = db.execute("PRAGMA foreign_keys = ON")?
      db.begin()
      let removed = db.execute("DELETE FROM session_v2 WHERE time_updated < ?", [cutoff_ms])?
      db.commit()
      Report(harness: "opencode", removed: removed, bytes: 0, errors: [], skipped: null, retained: 0, notes: [])
    }
  }?
}

proc as_text(value: Any) -> Str? {
  if value is Str {
    match value.require(Str) {
      Ok(found) => found
      Err(_) => null
    }
  } else { null }
}

proc as_map(value: Any) -> Map[Any]? {
  if value is Map[Any] {
    match value.require(Map[Any]) {
      Ok(found) => found
      Err(_) => null
    }
  } else { null }
}

enum ReferenceKind { Bad, Found, Absent }
type Reference = {kind: ReferenceKind, session: Str?}
type Collected = {ok: Bool, sessions: List[Str], notes: List[Str]}
type XdGuard = {available: Bool, sessions: List[Str], notes: List[Str]}

## The kind at a path, null when it is missing; any other stat failure is returned as an error so callers can fail closed.
proc kind_checked(location: Path) -> Result[Str?, Error] {
  match fs.stat(location, follow_symlinks: false) {
    Ok(info) => Ok(info.kind)
    Err(failure) => {
      if failure.errno == 2 or failure.errno == 20 { return Ok(null) }
      Err(failure)
    }
  }
}

proc kind_at(location: Path) -> Str? {
  match fs.stat(location, follow_symlinks: false) {
    Ok(info) => info.kind
    Err(_) => null
  }
}

proc xfx_state_home(home: Path) -> Path {
  let given = env.get("XFX_STATE_HOME") ?? ""
  if given != "" { return Path(given) }
  fp"{home}/.local/state/xfx"
}

proc fx_legacy_home(home: Path) -> Path {
  let given = env.get("FX_HOME") ?? ""
  if given != "" { return Path(given) }
  fp"{home}/.fx"
}

proc xd_state_home(home: Path) -> Path {
  let given = env.get("XD_STATE_HOME") ?? ""
  if given != "" { return Path(given) }
  let xdg = env.get("XDG_STATE_HOME") ?? ""
  if xdg != "" { return fp"{xdg}/xd" }
  fp"{home}/.local/state/xd"
}

proc lock_active(location: Path) -> Bool {
  let kind = kind_at(location)
  if kind == null or kind == "dir" { return false }
  if kind != "file" { return true }
  match fs.lock(location, nonblocking: true, mode: 0o600) {
    Ok(lock) => {
      let _ = fs.unlock(lock)
      false
    }
    Err(_) => true
  }
}

proc has_effect_files(session: Path) -> Bool {
  let listing = match fs.children(session) {
    Ok(rows) => [row for row in rows]
    Err(_) => []
  }
  for row in listing {
    if row.name.starts_with("effect-") and row.name.ends_with(".json") { return true }
  }
  false
}

proc reference_of(value: Any) -> Reference {
  var decoded = value
  if let text = as_text(value) {
    match json.decode(text) {
      Ok(found) => { decoded = found }
      Err(_) => { return Reference(kind: .Bad, session: null) }
    }
  }
  if let record = as_map(decoded) {
    let session = as_text(record.get("session") ?? null)
    if session == null or session == "" { return Reference(kind: .Absent, session: null) }
    return Reference(kind: .Found, session: session)
  }
  Reference(kind: .Bad, session: null)
}

proc collect_refs(output: Str, field: Str, sessions: List[Str], ok: Bool, notes: List[Str]) -> Collected {
  var found_sessions = sessions
  var found_notes = notes
  var good = ok
  for line in output.split("\n") {
    let text = line.trim()
    if text == "" { continue }
    let decoded = match json.decode(text) {
      Ok(value) => value
      Err(_) => {
        good = false
        found_notes = found_notes + ["xd.xsh emitted a malformed JSON line"]
        continue
      }
    }
    var row: Map[Any] = {}
    if let found = as_map(decoded) { row = found } else {
      good = false
      found_notes = found_notes + ["xd.xsh emitted a non-object row"]
      continue
    }
    let value = row.get(field) ?? null
    if value == null {
      good = false
      found_notes = found_notes + [f"xd.xsh row has no {field}"]
      continue
    }
    let reference = reference_of(value)
    match reference.kind {
      Bad => {
        good = false
        found_notes = found_notes + [f"xd.xsh {field} is not valid JSON"]
      }
      Found => {
        if let session = reference.session {
          if !(session in found_sessions) { found_sessions = found_sessions + [session] }
        }
      }
      Absent => {}
    }
  }
  Collected(ok: good, sessions: found_sessions, notes: found_notes)
}

proc probe_xd(home: Path) -> XdGuard {
  let root = xd_state_home(home)
  var xd_guard = XdGuard(available: true, sessions: [], notes: [])
  let root_kind = match kind_checked(root) {
    Ok(found) => found
    Err(failure) => {
      return XdGuard(available: false, sessions: [],
                     notes: [f"cannot inspect xd state home {root}: {failure.message}; cannot verify xd stores"])
    }
  }
  if root_kind != null and root_kind != "dir" {
    return XdGuard(available: false, sessions: [],
                   notes: [f"xd state home {root} is not a trusted directory ({root_kind}); cannot verify xd stores"])
  }
  for store in [fp"{root}/interactive.sqlite", fp"{root}/fleet.sqlite"] {
    let store_kind = match kind_checked(store) {
      Ok(found) => found
      Err(failure) => {
        return XdGuard(available: false, sessions: [],
                       notes: [f"cannot inspect xd store {store}: {failure.message}; cannot verify xd stores"])
      }
    }
    if store_kind == null { continue }
    if store_kind != "file" {
      return XdGuard(available: false, sessions: [],
                     notes: [f"xd store {store} is not a regular file ({store_kind}); cannot verify xd stores"])
    }
    let store_text = store.display()
    if process.which("xd.xsh") is Err(_) {
      xd_guard = XdGuard(available: false, sessions: xd_guard.sessions,
                         notes: xd_guard.notes + ["xd.xsh is not on PATH"])
      continue
    }
    for query in [{command: "unresolved", field: "payload"}, {command: "list", field: "input"}] {
      let words = [query.command, store_text]
      let outcome = env ({}) { run.capture --text xd.xsh @words }
      match outcome {
        Err(error) => {
          xd_guard = XdGuard(available: false, sessions: xd_guard.sessions,
                             notes: xd_guard.notes + [f"cannot run xd.xsh: {error.message}"])
        }
        Ok(captured) => {
          if !captured.status.ok {
            xd_guard = XdGuard(available: false, sessions: xd_guard.sessions,
                               notes: xd_guard.notes + [f"xd.xsh {query.command} failed for {store_text}: {captured.stderr.trim()}"])
          } else {
            let collected = collect_refs(captured.stdout, query.field, xd_guard.sessions, xd_guard.available, xd_guard.notes)
            xd_guard = XdGuard(available: collected.ok, sessions: collected.sessions, notes: collected.notes)
          }
        }
      }
    }
  }
  xd_guard
}

proc report_error(report: Report, message: Str) -> Report {
  Report(harness: report.harness, removed: report.removed, bytes: report.bytes, errors: report.errors + [message],
         skipped: report.skipped, retained: report.retained, notes: report.notes)
}

proc report_retained(report: Report, note: Str) -> Report {
  Report(harness: report.harness, removed: report.removed, bytes: report.bytes, errors: report.errors,
         skipped: report.skipped, retained: report.retained + 1, notes: report.notes + [note])
}

proc report_removed(report: Report, size: Int) -> Report {
  Report(harness: report.harness, removed: report.removed + 1, bytes: report.bytes + size, errors: report.errors,
         skipped: report.skipped, retained: report.retained, notes: report.notes)
}

proc report_skipped(harness: Str, reason: Str?) -> Report {
  Report(harness: harness, removed: 0, bytes: 0, errors: [], skipped: reason, retained: 0, notes: [])
}

proc clean_xfx(home: Path, cutoff: Int, dry_run: Bool) -> Result[Report, Error] {
  let state = xfx_state_home(home)
  let legacy = fx_legacy_home(home)
  if state == legacy or state.starts_with(legacy) {
    return Ok(report_skipped("xfx", "xfx state home overlaps legacy FX home"))
  }
  let state_kind = kind_at(state)
  if state_kind == null { return Ok(report_skipped("xfx", null)) }
  if state_kind != "dir" {
    return Ok(report_skipped("xfx", if state_kind == "symlink" { "xfx state home is a symlink" } else { "xfx state home is not a directory" }))
  }
  let sessions_kind = kind_at(fp"{state}/sessions")
  if sessions_kind == null { return Ok(report_skipped("xfx", null)) }
  if sessions_kind != "dir" {
    return Ok(report_skipped("xfx", if sessions_kind == "symlink" { "xfx sessions directory is a symlink" } else { "xfx sessions path is not a directory" }))
  }
  let base = fp"{state}/sessions/v2"
  let base_kind = kind_at(base)
  if base_kind == null { return Ok(report_skipped("xfx", null)) }
  if base_kind != "dir" {
    return Ok(report_skipped("xfx", if base_kind == "symlink" { "xfx store root is a symlink" } else { "xfx store root is not a directory" }))
  }
  var report = Report(harness: "xfx", removed: 0, bytes: 0, errors: [], skipped: null, retained: 0, notes: [])
  let xd_guard = probe_xd(home)
  let identifier_pattern = regex.compile("^[0-9a-f]{32}$")?
  let candidates = [candidate for candidate in (expand(base, ["*"], true) |> sort-by .display())
                    if identifier_pattern.matches(candidate.basename())]
  for candidate in candidates {
    let identifier = candidate.basename()
    let measured = match newest(candidate, cutoff) {
      Ok(found) => found
      Err(failure) => {
        report = report_error(report, f"{candidate}: {failure.message}")
        continue
      }
    }
    if measured.latest >= cutoff { continue }
    var reasons: List[Str] = []
    for lock in [fp"{state}/writer-{identifier}.lock", fp"{candidate}/writer-{identifier}.lock",
                 fp"{candidate}/writer.lock", fp"{legacy}/writer-{identifier}.lock"] {
      if lock_active(lock) { reasons = reasons + [f"active writer lock {lock.display()}"] }
    }
    if has_effect_files(candidate) { reasons = reasons + ["in-flight effect record"] }
    if !xd_guard.available {
      reasons = reasons + ["cannot verify xd stores: " + xd_guard.notes.join(separator: "; ")]
    } else if identifier in xd_guard.sessions {
      reasons = reasons + ["referenced by a live or unresolved xd task"]
    }
    if !reasons.is_empty() {
      report = report_retained(report, f"{identifier}: " + reasons.join(separator: "; "))
      continue
    }
    if !dry_run {
      match candidate.remove() {
        Ok(_) => {}
        Err(failure) => {
          report = report_error(report, f"{candidate}: {failure.message}")
          continue
        }
      }
      prune_empty(candidate.parent(), base)
    }
    report = report_removed(report, measured.size)
  }
  Ok(report)
}

pure human(size: Int) -> Str {
  var value = size.float()
  for unit in ["B", "KiB", "MiB", "GiB"] {
    if value < 1024.0 or unit == "GiB" {
      return if unit == "B" { f"{size} B" } else { f"{value.format(1)} {unit}" }
    }
    value = value / 1024.0
  }
  f"{size} B"
}

pure parse_age(text: Str) -> Result[Int, Error] {
  let found = AGE_PATTERN.captures(text)
  let bad = UsageError.Invalid(f"argument AGE: invalid age '{text}': use a positive count and m, h, d or w, such as 7d")
  return Err(bad) when found.len() == 0
  guard let count = found[1].parse_int() else { return Err(bad) }
  let unit = if found[2] == "m" { 60 } else if found[2] == "h" { 3600 } else if found[2] == "d" { 86400 } else { 604800 }
  return Err(bad) when count > 4000000000000 / unit
  Ok(count * unit)
}

## Nanoseconds since the epoch of a UTC timestamp such as 2026-12-17T21:00:00Z.
proc parse_timestamp(text: Str, what: Str) -> Result[Int, Error] {
  let found = TIMESTAMP_PATTERN.captures(text)
  let bad = UsageError.Invalid(f"{what}: invalid time '{text}': use UTC such as 2026-12-17T21:00:00Z")
  return Err(bad) when found.len() == 0
  let fields = [found[index].parse_int() ?? -1 for index in range(1, 7)]
  match time.from_calendar(fields[0], fields[1], fields[2], fields[3], fields[4], fields[5], true) {
    Ok(nanoseconds) => Ok(nanoseconds)
    Err(_) => Err(bad)
  }
}

pure resolve_option(name: Str) -> Result[Str?, Error] {
  for option in LONG_OPTIONS {
    return Ok(option) when option == name
  }
  let matched = [option for option in LONG_OPTIONS if option.starts_with(name)]
  if matched.len() > 1 { return Err(UsageError.Invalid(f"ambiguous option: {name} could match {matched.join(", ")}")) }
  if matched.len() == 1 { return Ok(matched[0]) }
  Ok(null)
}

pure option_label(option: Str) -> Str {
  if option == "--help" { "-h/--help" } else if option == "--dry-run" { "-n/--dry-run" } else { option }
}

type Parsed = {cli: Cli, extra: List[Str]}

pure parse_args(argv: List[Str]) -> Result[Parsed, Error] {
  var age: Int? = null
  var before: Str? = null
  var wants_before = false
  var dry_run = false
  var json_out = false
  var extra: List[Str] = []
  var only_positional = false
  for arg in argv {
    if wants_before {
      before = arg
      wants_before = false
      continue
    }
    if !only_positional and arg == "--" {
      only_positional = true
      continue
    }
    let is_option = !only_positional and arg.starts_with("-") and arg.byte_len() > 1 and !NEGATIVE_NUMBER.matches(arg)
    if !is_option {
      if age == null { age = parse_age(arg)? } else { extra += [arg] }
      continue
    }
    if arg.starts_with("--") {
      let pieces = arg.split("=", 1)
      let chosen = resolve_option(pieces[0])?
      guard let option = chosen else {
        extra += [arg]
        continue
      }
      if option == "--before" {
        if pieces.len() == 2 { before = pieces[1] } else { wants_before = true }
        continue
      }
      if pieces.len() == 2 { return Err(UsageError.Invalid(f"argument {option_label(option)}: ignored explicit argument '{pieces[1]}'")) }
      if option == "--help" { return Ok(Parsed(cli: Cli(age: null, before: null, dry_run: false, json: false, help: true), extra: [])) }
      if option == "--dry-run" { dry_run = true } else { json_out = true }
      continue
    }
    for index in range(1, arg.byte_len()) {
      let flag = arg[index..index + 1]
      if flag == "h" { return Ok(Parsed(cli: Cli(age: null, before: null, dry_run: false, json: false, help: true), extra: [])) }
      if flag == "n" {
        dry_run = true
      } else {
        extra += [f"-{arg[index..]}"]
        break
      }
    }
  }
  return Err(UsageError.Invalid("argument --before: expected one argument")) when wants_before
  return Err(UsageError.Invalid("argument --before: not allowed with argument AGE")) when before != null and age != null
  Ok(Parsed(cli: Cli(age: age, before: before, dry_run: dry_run, json: json_out, help: false), extra: extra))
}

proc replace_report(reports: List[Report], update: Report) -> List[Report] {
  [if row.harness == update.harness {
    Report(harness: row.harness, removed: row.removed + update.removed, bytes: row.bytes + update.bytes, errors: row.errors + update.errors, skipped: if update.skipped != null { update.skipped } else { row.skipped }, retained: row.retained + update.retained, notes: row.notes + update.notes)
  } else { row } for row in reports]
}

proc emit_json(cutoff: Int, dry_run: Bool, reports: List[Report]) -> Result[Unit, Error] {
  let document = {
    cutoff: time.format(cutoff, "%Y-%m-%dT%H:%M:%SZ", true)?,
    dry_run: dry_run,
    harnesses: reports,
    not_covered: not_covered(),
  }
  io.write_stdout(json.encode(document, pretty: true)? + "\n")
}

proc emit_text(cutoff: Int, dry_run: Bool, reports: List[Report]) -> Result[Unit, Error] {
  let verb = if dry_run { "would remove" } else { "removed" }
  print f"cutoff {time.format(cutoff, "%Y-%m-%d %H:%M")?}"
  for report in reports {
    if report.skipped != null {
      print f"{report.harness}: skipped, {report.skipped ?? ""}"
      continue
    }
    let unit = if report.harness == "opencode" { "sessions" } else { "entries" }
    let sized = if report.harness == "opencode" { "" } else { f", {human(report.bytes)}" }
    print f"{report.harness}: {verb} {report.removed} {unit}{sized}"
    if report.retained > 0 { print f"{report.harness}: retained {report.retained} active or unresolved entries" }
    for note in report.notes { eprint f"cleanup-sessions: {report.harness}: retained {note}" }
    for failure in report.errors { eprint f"cleanup-sessions: {failure}" }
  }
  let listed = [f"{gap.name} ({gap.why})" for gap in NOT_COVERED]
  print f"not covered: {listed.join(", ")}"
  Ok()
}

## The cutoff in nanoseconds: --before, AGE, the recorded end of the last completed audit, or DEFAULT_AGE ago.
proc choose_cutoff(home: Path, options: Cli) -> Result[Int, Error] {
  if let before = options.before { return parse_timestamp(before, "argument --before") }
  let now = time.now() * 1000000
  if let age = options.age { return Ok(now - age * NANOSECONDS) }
  let marker = fp"{home}/{LAST_AUDIT}"
  return Ok(now - DEFAULT_AGE * NANOSECONDS) when !(fs.stat(marker, follow_symlinks: false) is Ok(_))
  parse_timestamp(marker.read_text()?.trim(), marker.display())
}

proc run_cli(argv: List[Str]) -> Result[Int, Error] {
  let parsed = match parse_args(argv) {
    Ok(found) => found
    Err(UsageError.Invalid {message: message}) => {
      eprint $USAGE
      eprint f"cleanup-sessions: error: {message}"
      return Ok(2)
    }
    Err(failure) => { return Err(failure) }
  }
  if parsed.cli.help {
    io.write_stdout(HELP)?
    return Ok(0)
  }
  if parsed.extra.len() > 0 {
    eprint $USAGE
    eprint f"cleanup-sessions: error: unrecognized arguments: {parsed.extra.join(" ")}"
    return Ok(2)
  }
  let configured = env.get("HOME") ?? ""
  let home = if configured == "" { user.current()?.home } else { Path(configured) }
  let cutoff = match choose_cutoff(home, parsed.cli) {
    Ok(found) => found
    Err(UsageError.Invalid {message: message}) => {
      eprint f"cleanup-sessions: error: {message}"
      return Ok(2)
    }
    Err(failure) => { return Err(failure) }
  }
  var reports = [Report(harness: name, removed: 0, bytes: 0, errors: [], skipped: null, retained: 0, notes: []) for name in HARNESSES]
  for entry in trees() {
    reports = replace_report(reports, clean_tree(home, entry, cutoff, parsed.cli.dry_run)?)
  }
  reports = replace_report(reports, clean_xfx(home, cutoff, parsed.cli.dry_run)?)
  reports = replace_report(reports, clean_opencode(home, cutoff, parsed.cli.dry_run)?)
  let failed = reports |> any { .errors.len() > 0 }
  if parsed.cli.json { emit_json(cutoff, parsed.cli.dry_run, reports)? } else { emit_text(cutoff, parsed.cli.dry_run, reports)? }
  Ok(if failed { 1 } else { 0 })
}

match run_cli(args) {
  Ok(code) => { exit code }
  Err(failure) => {
    eprint f"cleanup-sessions: {failure.message}"
    exit 1
  }
}
