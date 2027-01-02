##! Lists, waits for and acknowledges the worker sessions of several repositories, without releasing any lease.

use bridge_access
use durable_sessions
use json_record as records
use lane_git
use process_table
use session_record
use session_snapshot as snapshots

error CampaignError = Refused

type Entry = {id: Str, state: Str, attention: Str, worktree: Str, title: Str, record: Path, missing: Bool, budgets: Str, snapshot: Str}
type Root = {path: Path, state: Path}

const USAGE = """usage: subagent-bridge campaign wait [--timeout DURATION] [ROOT...]
       subagent-bridge campaign ack ID...
       subagent-bridge campaign list [--json] [ROOT...]"""
const TICK = 2
const POLL_MS = 10000
const DURATION = rx"^(\d+)([smh]?)$"
const NATIVE_ID = rx"^usrn_[a-f0-9-]{36}$"
const NATIVE_ORDER = ["id", "kind", "cwd", "branch", "scope", "title", "registered_at", "last_scope_check"]
const BREAKS = rx"[\t\r\n]+"
const UNIT_SECONDS: Map[Int] = {"": 1, s: 1, m: 60, h: 3600}

pure refused(message: Str) -> Error {
  CampaignError.Refused(message)
}

pure seconds_of(text: Str) -> Result[Int, Error] {
  return Err(refused(f"invalid duration: {text}")) when !DURATION.matches(text)
  let part = DURATION.captures(text)
  Ok((part[1] ?? "").parse_int()? * UNIT_SECONDS[part[2] ?? ""])
}

pure human_age(seconds: Int) -> Str {
  if seconds < 60 {
    f"{seconds}s"
  } else if seconds < 3600 {
    f"{seconds / 60}m"
  } else if seconds < 86400 {
    f"{seconds / 3600}h{seconds % 3600 / 60}m"
  } else {
    f"{seconds / 86400}d{seconds % 86400 / 3600}h"
  }
}

proc home() -> Result[Path, Error] {
  let configured = env.get_or("HOME", "")?
  if configured != "" { Ok(fp"{configured}") } else { Ok(user.current()?.home) }
}

proc acked_file() -> Result[Path, Error] {
  let configured = env.get_or("XDG_STATE_HOME", "")?
  let base = if configured != "" { fp"{configured}" } else { home()? / ".local" / "state" }
  Ok(path.absolute(base / "worker-campaign" / "acked")?)
}

proc read_acked() -> Result[List[Str], Error] {
  Ok([id for id in (records.read_file(acked_file()?) ?? "").split("\n") if id != ""])
}

proc state_directories(given: List[Str]) -> Result[List[Root], Error] {
  let requested = if given == [] { env.get_or("WORKER_CAMPAIGN_ROOTS", "")?.split(":") } else { given }
  var roots: List[Root] = []
  for name in requested {
    continue when name == ""
    let absolute = path.absolute(fp"{name}")?.resolve() ?? { |_| return Err(refused(f"no such root: {name}")) }
    let directory = lane_git.state_directory(absolute) ?? { |_| return Err(refused(f"not a Git repository: {absolute}")) }
    if roots |> any { |found| found.state == directory } { continue }
    roots += [Root(path: absolute, state: directory)]
  }
  return Err(refused("no ROOT given and WORKER_CAMPAIGN_ROOTS is empty")) when roots == []
  Ok(roots)
}

proc names_in(directory: Path) -> List[Str] {
  let listed = fs.children(directory) ?? { |_| return [] }
  [entry.name[..-5] for entry in listed if entry.name.ends_with(".json")] |> sort()
}

pure budget(name: Str, used: Int) -> Str {
  if used > 0 { f" {name}={used}" } else { "" }
}

proc entry_of(id: Str, context: snapshots.Context, json: Bool) -> Result[Entry, Error] {
  let record = context.directory / f"{id}.json"
  let session = match snapshots.load(context.directory, id) {
    snapshots.Readable(session) => session
    snapshots.Damaged(unread) => { return unread_entry(unread, record, json, false) }
  }
  if session.owner != null and fp"{session.cwd}".resolve() is Err(_) {
    let reason = match lane_git.state_directory(fp"{session.cwd}") {
      Ok(_) => "the recorded worktree is gone"
      Err(failure) => failure.message
    }
    return unread_entry(snapshots.Unread(id:, title: session.title, worktree: session.cwd, backend: session_record.backend(session), reason:), record, json, true)
  }
  let look = snapshots.judge(session, snapshots.observe(session, context), if json { .Full } else { .State })?
  Ok(Entry(id:, state: look.state, attention: look.attention, worktree: session.cwd, title: session.title, record:, missing: false,
           budgets: budget("continuations", session.continuations) + budget("steers", session.steers),
           snapshot: if json { snapshots.snapshot(look, context.directory)? } else { "" }))
}

proc unread_entry(unread: snapshots.Unread, record: Path, json: Bool, missing: Bool) -> Result[Entry, Error] {
  Ok(Entry(id: unread.id, state: "unknown", attention: "unknown", worktree: unread.worktree, title: unread.title, record:, missing:, budgets: "",
           snapshot: if json { snapshots.unread_snapshot(unread, worktree_missing: missing)? } else { "" }))
}

proc discover(roots: List[Root], skipped: List[Str], json: Bool) -> Result[List[Entry], Error] {
  let processes = process_table.rows()
  var seen = skipped
  var entries: List[Entry] = []
  for root in roots {
    let ids = [id for id in names_in(root.state) if session_record.is_session_id(id) and id not in seen]
    if ids != [] {
      let context = snapshots.context(root.state, processes)
      entries += [entry_of(id, context, json)? for id in ids]
      seen += ids
    }
    for row in durable_sessions.entries(root.path, json)? {
      if row.id in seen { continue }
      seen += [row.id]
      entries += [Entry(id: row.id, state: row.state, attention: row.attention, worktree: row.worktree, title: row.title, record: row.record,
                        missing: row.missing, budgets: row.budgets, snapshot: row.snapshot)]
    }
  }
  Ok(entries)
}

pure cell(text: Str) -> Str {
  BREAKS.replace(text, with: " ")
}

pure missing_mark(entry: Entry) -> Str {
  if entry.missing { " worktree-missing" } else { "" }
}

proc wait_for_attention(argv: List[Str]) -> Result[Int, Error] {
  var timeout: Int? = null
  var words = argv
  while words != [] and words[0].starts_with("-") {
    let flag = words[0]
    words = words[1..]
    break when flag == "--"
    if flag == "--timeout" and words != [] {
      timeout = seconds_of(words[0])?
      words = words[1..]
    } else if flag.starts_with("--timeout=") {
      timeout = seconds_of(flag.split("=", maxsplit: 1)[1])?
    } else {
      return Err(refused(USAGE))
    }
  }
  let directories = state_directories(words)?
  let deadline = if timeout == null { null } else { time.now() + timeout * 1000 }
  while true {
    let pending = discover(directories, read_acked()?, false)?
    let finished = [entry for entry in pending if entry.attention != "active"]
    if finished != [] {
      for entry in finished { print f"{entry.id} {entry.state} {entry.worktree} {cell(entry.title)}{missing_mark(entry)}" }
      return Ok(0)
    }
    let remaining = if deadline == null { POLL_MS } else { deadline - time.now() }
    if remaining <= 0 {
      print f"tick: {pending.len()} running"
      return Ok(TICK)
    }
    time.sleep(1ms * (if remaining < POLL_MS { remaining } else { POLL_MS }))?
  }
  Ok(0)
}

proc native_lanes(roots: List[Root]) -> Result[List[Map[Any]], Error] {
  Ok(collect {
    for root in roots {
      for id in names_in(root.state) {
        continue when !NATIVE_ID.matches(id)
        let lane = records.object(records.read(root.state / f"{id}.json")?) ?? {}
        yield lane when records.field(lane, "kind") == "native" and records.field(lane, "id") == id
      }
    }
  })
}

pure native_line(lane: Map[Any]) -> Str {
  let last = records.object(records.field(lane, "last_scope_check"))
  let scope = if last == null { "unchecked" } else if records.field(last, "in_scope") == true { "in" } else { "out" }
  f"{snapshots.shown(records.field(lane, "id"))} native {snapshots.shown(records.field(lane, "cwd"))} {cell(snapshots.shown(records.field(lane, "title")))} scope={scope}"
}

proc list(argv: List[Str]) -> Result[Int, Error] {
  let as_json = "--json" in argv
  let roots = state_directories([word for word in argv if word != "--json"])?
  let entries = discover(roots, [], as_json)?
  let lanes = native_lanes(roots)?
  if as_json {
    let shown = [@[entry.snapshot for entry in entries], @[json.encode(lane, field_order: NATIVE_ORDER)? for lane in lanes]]
    io.write_stdout(f"[{shown.join(",")}]\n")?
    return Ok(0)
  }
  let now = time.now()
  for entry in entries {
    let written = match fs.stat(entry.record, follow_symlinks: true) {
      Ok(stat) => stat.mtime_ns / 1000000
      Err(_) => now
    }
    let age = human_age(if now > written { (now - written) / 1000 } else { 0 })
    print f"{entry.id} {entry.state} {age} {entry.worktree}{entry.budgets}{missing_mark(entry)}"
  }
  for lane in lanes { print f"{native_line(lane)}" }
  Ok(0)
}

proc make_private(directory: Path) -> Result[Unit, Error] {
  var base = directory
  while !base.exists()? { base = base.parent() }
  if base != directory { lane_git.make_private(base, directory.relative_to(base))? }
  directory.chmod(0o700)
}

proc ack(ids: List[Str]) -> Result[Int, Error] {
  return Err(refused(USAGE)) when ids == []
  let file = acked_file()?
  let directory = file.parent()
  make_private(directory)?
  # Several orchestrators share this file; without the lock, one that acknowledges at the same moment loses the other's IDs.
  with _lock = fs.lock(directory)? {
    let merged = [id for id in read_acked()? + ids if id != ""] |> sort() |> unique-by .
    with state = fs.open_root(directory)? {
      state.write_atomic(p"acked".require()?, [f"{id}\n" for id in merged].join(""), mode: 0o600)
    }?
  }
  Ok(0)
}

proc run_command(argv: List[Str]) -> Result[Int, Error] {
  guard let source = module.path() else { return Err(refused("campaign has no source checkout")) }
  bridge_access.require_configured(source.parent().parent().parent().parent())?
  for signal in ["INT", "TERM"] { process.set_signal_action(signal, "default")? }
  snapshots.yield_to_workers()
  let ran = match (if argv == [] { "" } else { argv[0] }) {
    "wait" => wait_for_attention(argv[1..])
    "ack" => ack(argv[1..])
    "list" => list(argv[1..])
    else => Err(refused(USAGE))
  }
  match ran {
    Err(CampaignError.Refused {message}) => {
      eprint $message
      Ok(1)
    }
    settled => settled
  }
}

match run_command(args) {
  Ok(code) => exit code
  Err(failure) => {
    io.write_stderr(f"subagent-bridge: Error: {durable_sessions.rendered(failure)}\n")?
    exit 1
  }
}
