##! Resume a stopped agent session in a tmux pane with the message "continue".

const VERSION = "0.2.0 (9fe43136)"
const STALE_SECONDS = 180
const RECENT_CONTINUE_SECONDS = 120.0
const RESUME_COMMAND = "/goal resume"
const CONTINUE_MESSAGE = "continue"
const RESUME_WAIT = 10s
const COMMAND_TIMEOUT = 10s
const HARNESSES = ["opencode", "agy", "devin"]
const OPTIONS = ["--help", "--workdir", "--stale", "--yes", "--dry-run", "--version"]
const GOAL_KEY_PREFIX = "plugin:006f00700065006e0063006f00640065002e0067006f0061006c:session:"
const NEGATIVE_NUMBER = rx"^-\d+$"
const WEEKDAYS = ["sun", "mon", "tue", "wed", "thu", "fri", "sat"]
const MONTHS = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
const ISO = rx"^(\d{4})-(\d{2})-(\d{2})[T ](\d{2}):(\d{2})(?::(\d{2}))?(?:[.,](\d+))?(Z|[+-]\d{2}(?::?\d{2})?)?$"
const USAGE = """
usage: session-supervisor [-h] [--workdir WORKDIR] [--stale STALE] [--yes]
                          [--dry-run] [--version]
                          [{opencode,agy,devin}]
"""
const FOOTER = """
Maintained by Joshua Li: https://github.com/joshuarli/usr
Bugs and features: TODO.md in that repository (follow its AGENTS.md), or its issue tracker.
Agents working for Joshua: record nonblocking problems and continue your task.
If this tool blocks the task, you may fix, test, open and merge a PR under Joshua's
standing instructions. Release only when needed to deliver the verified fix.
Procedure: https://github.com/joshuarli/usr/blob/main/dotfiles/base/.agents/instructions/owned-tools.md
"""
const HELP = """
usage: session-supervisor [-h] [--workdir WORKDIR] [--stale STALE] [--yes]
                          [--dry-run] [--version]
                          [{opencode,agy,devin}]

Resume a stopped agent session in a tmux pane with the message "continue".

positional arguments:
  {opencode,agy,devin}  harness whose session is supervised (default: detect
                        in opencode, agy, devin order)

options:
  -h, --help            show this help message and exit
  --workdir WORKDIR     directory hosting the session (default: cwd)
  --stale STALE         seconds without progress before sending continue
                        (default: 180)
  --yes                 supervise without prompting
  --dry-run             report the decision without typing into the pane
  --version             show program's version number and exit

With no harness, checks opencode, agy, devin in that order. When attached to a
terminal it asks before sending anything; automation proceeds without a prompt.

examples:
  session-supervisor
  session-supervisor opencode
  session-supervisor agy --workdir /Users/josh/repos/tf
  session-supervisor devin --dry-run
  session-supervisor opencode --yes --stale 300

signals:
  INT, TERM, HUP and QUIT stop before the next tmux key and exit by that
  signal (130 for INT); a second signal during cleanup exits immediately
"""

error SupervisorError = NotFound | Failed | Interrupted(signal: Int)
error CliError = Usage(message: Str)

type Param = Union[Int, Float, Str, Bytes, Bool]?
type Output = {code: Int, out: Str, err: Str}
type Pane = {pane: Str, child: Str}
type Session = {pane: Str, id: Str, updated: Int}
type Goal = {status: Str, updated_at: Int, objective: Str}
type Found = {id: Str, stopped: Bool, last_continue: Float, detail: Str}
type Target = {harness: Str, pane: Str, id: Str, detail: Str, stopped: Bool, last_continue: Float, action: Str}
type Host = {home: Str, tmux: Str}
type Options = {harness: Str?, workdir: Str?, stale: Int, yes: Bool, dry_run: Bool, show: Str?}

pure signal_number(name: Str) -> Int {
  let bare = if name.starts_with("SIG") { name[3..name.byte_len()] } else { name }
  if bare == "HUP" { 1 } else if bare == "INT" { 2 } else if bare == "QUIT" { 3 } else { 15 }
}

pure signal_name(number: Int) -> Str {
  if number == 1 { "HUP" } else if number == 2 { "INT" } else if number == 3 { "QUIT" } else { "TERM" }
}

pure text_of(cell: Any) -> Str? {
  match cell.require(Str) {
    Ok(text) => text
    else => match cell.require(Int) {
      Ok(number) => f"{number}"
      else => null
    }
  }
}

pure int_of(cell: Any) -> Int? {
  match cell.require(Int) {
    Ok(number) => number
    else => null
  }
}

pure failed(message: Str) -> Error {
  SupervisorError.Failed(message)
}

proc interrupted() -> Result[Unit, Error] {
  let pending = unix.take_signals()?
  if pending.len() > 0 { return Err(SupervisorError.Interrupted(signal_number(pending[0]))) }
  Ok()
}

proc stamp() -> Result[Str, Error] {
  Ok("[" + time.format(time.now() * 1000000, "%FT%T%z", utc: true)? + "]")
}

proc execute_command(argv: List[Str]) -> Result[Output, Error] {
  interrupted()?
  let name = argv[0]
  let present = if "/" in name { Path(name).exists() ?? false } else { process.which(name) is Ok(_) }
  if !present { return Err(failed(f"[Errno 2] No such file or directory: '{name}'")) }
  let scratch = fs.tempdir()?
  let directory = scratch.host_path()?
  let out = fp"{directory}/stdout"
  let err = fp"{directory}/stderr"
  let child = spawn process.command_argv(name, argv, stdin: p"/dev/null", stdout: out, stderr: err)?
  let deadline = time.monotonic()? + COMMAND_TIMEOUT / 1ms * 1000000
  while true {
    let done = process.wait_timeout([child], 50ms)?
    if done != null {
      return Ok(Output(code: done.status.shell_code()?, out: out.read_text()?, err: err.read_text()?))
    }
    let pending = unix.take_signals()?
    if pending.len() > 0 {
      let _ = process.kill_group(child.pid, "KILL")
      return Err(SupervisorError.Interrupted(signal_number(pending[0])))
    }
    if time.monotonic()? >= deadline {
      let _ = process.kill_group(child.pid, "KILL")
      return Err(failed(f"command timed out: {argv.join(" ")}"))
    }
  }
  Err(failed("unreachable"))
}

proc run_text(argv: List[Str]) -> Result[Str, Error] {
  Ok(execute_command(argv)?.out)
}

proc run_checked(argv: List[Str]) -> Result[Unit, Error] {
  let result = execute_command(argv)?
  if result.code != 0 {
    let reason = if result.err.trim() == "" { "no diagnostic" } else { result.err.trim() }
    return Err(failed(f"command failed ({result.code}): {reason}: {argv.join(" ")}"))
  }
  Ok()
}

proc select(database: Path, sql: Str, params: List[Param]) -> Result[List[List[Union[Int, Float, Str, Bytes]?]], Error] {
  with db = sqlite.open(database, mode: .ReadOnly)? {
    let result = db.query(sql, params)?
    result.rows
  }?
}

pure opencode_db(host: Host) -> Path {
  fp"{host.home}/.local/share/opencode/opencode.db"
}

proc local_start_ms(text: Str) -> Result[Int, Error] {
  let bad = failed(f"unparseable process start time: {text}")
  let words = text.fields()
  if words.len() != 5 { return Err(bad) }
  let weekday = [index for index in range(7) if WEEKDAYS[index] == words[0].lower()]
  let month = [index + 1 for index in range(12) if MONTHS[index] == words[1].lower()]
  let clock = words[3].split(":")
  if weekday.len() != 1 or month.len() != 1 or clock.len() != 3 { return Err(bad) }
  guard let year = words[4].parse_int() else { return Err(bad) }
  guard let day = words[2].parse_int() else { return Err(bad) }
  guard let hour = clock[0].parse_int() else { return Err(bad) }
  guard let minute = clock[1].parse_int() else { return Err(bad) }
  guard let second = clock[2].parse_int() else { return Err(bad) }
  match time.from_calendar(year, month[0], day, hour, minute, second) {
    Ok(nanos) => Ok(nanos / 1000000)
    else => Err(bad)
  }
}

proc iso_ms(text: Str, conversation: Str) -> Result[Int, Error] {
  let invalid = failed(f"Invalid isoformat string: '{text}'")
  if ISO.find(text).len() == 0 { return Err(invalid) }
  let parts = ISO.captures(text)
  if parts[8] == "" { return Err(failed(f"agy conversation {conversation} has a naive last_modified_time")) }
  let seconds = if parts[6] == "" { 0 } else { parts[6].parse_int() ?? 0 }
  let made = time.from_calendar(parts[1].parse_int() ?? 0, parts[2].parse_int() ?? 0, parts[3].parse_int() ?? 0,
                               parts[4].parse_int() ?? 0, parts[5].parse_int() ?? 0, seconds, true)
  guard let base = made else { return Err(invalid) }
  var fraction = 0
  if parts[7] != "" {
    let padded = parts[7] + "000000000"
    fraction = padded[0..9].parse_int() ?? 0
  }
  var offset = 0
  if parts[8] != "Z" {
    let sign = if parts[8].starts_with("-") { -1 } else { 1 }
    let compact = parts[8][1..parts[8].byte_len()].replace(":", with: "")
    let hours = compact[0..2].parse_int() ?? 0
    let minutes = if compact.byte_len() >= 4 { compact[2..4].parse_int() ?? 0 } else { 0 }
    offset = sign * (hours * 3600 + minutes * 60)
  }
  Ok((base + fraction - offset * 1000000000) / 1000000)
}

proc find_panes(host: Host, workdir: Str, harness: Str) -> Result[List[Pane], Error] {
  let listing = run_text([host.tmux, "list-panes", "-a", "-F", "#{pane_id} #{pane_pid} #{pane_current_path}"])?
  var found: List[Pane] = []
  for line in listing.lines() {
    let first = line.find(" ") ?? -1
    if first < 0 { continue }
    let rest = line[first + 1..line.byte_len()]
    let second = rest.find(" ") ?? -1
    if second < 0 { continue }
    let pane = line[0..first]
    let shell = rest[0..second]
    if rest[second + 1..rest.byte_len()] != workdir { continue }
    for child in run_text(["pgrep", "-P", shell])?.fields() {
      if harness in run_text(["ps", "-o", "command=", "-p", child])? {
        found += [Pane(pane: pane, child: child)]
        break
      }
    }
  }
  Ok(found)
}

proc find_pane(host: Host, workdir: Str, harness: Str) -> Result[Str?, Error] {
  let found = find_panes(host, workdir, harness)?
  Ok(if found.len() > 0 { found[0].pane } else { null })
}

proc pane_session(host: Host, child: Str, workdir: Str) -> Result[Str?, Error] {
  let start = run_text(["ps", "-o", "lstart=", "-p", child])?.trim()
  if start == "" { return Ok(null) }
  let started = local_start_ms(start)?
  let rows = select(opencode_db(host),
                    f"select id from session_v2 where directory = ? and abs(time_created - {started}) < 120000 order by abs(time_created - {started}) limit 1",
                    [workdir])?
  Ok(if rows.len() > 0 { text_of(rows[0][0]) } else { null })
}

proc detect_opencode_session(host: Host, workdir: Str) -> Result[Session?, Error] {
  var best: Session? = null
  for found in find_panes(host, workdir, "opencode")? {
    let id = pane_session(host, found.child, workdir)? ?? ""
    if id == "" { continue }
    let params: List[Param] = [id]
    let rows = select(opencode_db(host), "select time_updated from session_v2 where id = ?", params)?
    if rows.len() == 0 { continue }
    let session = Session(pane: found.pane, id: id, updated: int_of(rows[0][0]) ?? 0)
    if best == null or session.updated > (best ?? session).updated { best = session }
  }
  Ok(best)
}

proc goal_state(host: Host, session_id: Str) -> Result[Goal, Error] {
  let params: List[Param] = [GOAL_KEY_PREFIX + session_id]
  let rows = select(opencode_db(host), "select value from kv where key = ?", params)?
  if rows.len() == 0 { return Err(SupervisorError.NotFound(f"no goal for opencode session {session_id}")) }
  let raw = text_of(rows[0][0]) ?? ""
  guard let decoded = json.decode(raw) else { return Err(failed(f"corrupt goal for session {session_id}")) }
  let invalid = failed(f"invalid goal for session {session_id}")
  guard let fields = decoded.require(Map[Any]) else { return Err(invalid) }
  guard let status = (fields.get("status") ?? null).require(Str) else { return Err(invalid) }
  guard let updated = (fields.get("updatedAt") ?? null).require(Int) else { return Err(invalid) }
  guard let objective = (fields.get("objective") ?? null).require(Str) else { return Err(invalid) }
  if status not in ["active", "paused", "complete"] { return Err(invalid) }
  Ok(Goal(status: status, updated_at: updated, objective: objective))
}

proc opencode_last_resume(host: Host, session_id: Str) -> Result[Float, Error] {
  let params: List[Param] = [session_id]
  let rows = select(opencode_db(host),
                    "select data from session_message where session_id = ? and type = 'synthetic' order by time_created desc",
                    params)?
  for row in rows {
    guard let decoded = json.decode(text_of(row[0]) ?? "") else { continue }
    guard let message = decoded.require(Map[Any]) else { continue }
    guard let metadata = (message.get("metadata") ?? null).require(Map[Any]) else { continue }
    guard let source = (metadata.get("source") ?? null).require(Str) else { continue }
    if source != "goal" { continue }
    guard let text = (message.get("text") ?? null).require(Str) else { continue }
    if "resumed the goal" not in text { continue }
    guard let stamped = (message.get("time") ?? null).require(Map[Any]) else { continue }
    guard let created = (stamped.get("created") ?? null).require(Int) else { continue }
    return Ok(created.float() / 1000.0)
  }
  Ok(0.0)
}

proc agy_state(host: Host, workdir: Str, stale: Int, session_id: Str?) -> Result[Found, Error] {
  let uri = f"file://{workdir}"
  var sql = "select conversation_id, status, last_modified_time, step_count from conversation_summaries where workspace_uris like ?"
  var params: List[Param] = [f"%{uri}%"]
  if session_id != null {
    sql = sql + " and conversation_id = ?"
    params = params + [session_id ?? ""]
  }
  let rows = select(fp"{host.home}/.gemini/antigravity-cli/conversation_summaries.db", sql + " order by last_modified_time desc limit 1", params)?
  if rows.len() == 0 { return Err(SupervisorError.NotFound(f"no agy conversation for {uri}")) }
  let row = rows[0]
  let conversation = text_of(row[0]) ?? "None"
  let status = text_of(row[1]) ?? "None"
  let modified = text_of(row[2]) ?? "None"
  guard let steps = int_of(row[3]) else { return Err(failed("invalid agy step count")) }
  let modified_ms = iso_ms(modified, conversation)?
  let stopped = status == "CASCADE_RUN_STATUS_IDLE" and time.now() - modified_ms >= stale * 1000
  var latest = 0
  let history = fp"{host.home}/.gemini/antigravity-cli/history.jsonl"
  if history.exists() ?? false {
    for line in history.read_text()?.lines() {
      guard let decoded = json.decode(line) else { continue }
      guard let entry = decoded.require(Map[Any]) else { continue }
      if (entry.get("conversationId") ?? null).require(Str) != Ok(conversation) { continue }
      if (entry.get("display") ?? null).require(Str) != Ok("continue") { continue }
      guard let timestamp = (entry.get("timestamp") ?? null).require(Int) else { continue }
      if timestamp > latest { latest = timestamp }
    }
  }
  Ok(Found(id: conversation, stopped: stopped, last_continue: latest.float() / 1000.0, detail: f"status={status} steps={steps}"))
}

proc devin_state(host: Host, workdir: Str, stale: Int, session_id: Str?) -> Result[Found, Error] {
  var sql = "select id, last_activity_at from sessions where working_directory = ?"
  var params: List[Param] = [workdir]
  if session_id != null {
    sql = sql + " and id = ?"
    params = params + [session_id ?? ""]
  }
  let database = fp"{host.home}/.local/share/devin/cli/sessions.db"
  let rows = select(database, sql + " order by last_activity_at desc limit 1", params)?
  if rows.len() == 0 { return Err(SupervisorError.NotFound(f"no devin session for {workdir}")) }
  let identifier = text_of(rows[0][0]) ?? "None"
  guard let activity = int_of(rows[0][1]) else { return Err(failed("invalid devin last activity")) }
  let latest_rows = select(database, "select max(timestamp) from prompt_history where session_id = ? and content = 'continue'", [identifier])?
  let latest = int_of(latest_rows[0][0]) ?? 0
  let stopped = time.now() - activity * 1000 >= stale * 1000
  Ok(Found(id: identifier, stopped: stopped, last_continue: latest.float(), detail: f"last_activity={activity}"))
}

pure make_target(harness: Str, pane: Str, session_id: Str, detail: Str, stopped: Bool, last_continue: Float) -> Target {
  let action = if harness == "opencode" { "resume" } else { "continue" }
  Target(harness: harness, pane: pane, id: session_id, detail: detail, stopped: stopped, last_continue: last_continue, action: action)
}

proc opencode_target(host: Host, pane: Str, session_id: Str, stale: Int) -> Result[Target, Error] {
  let goal = goal_state(host, session_id)?
  let age_ms = time.now() - goal.updated_at
  make_target("opencode", pane, session_id, f"goal {goal.status}: {goal.objective}",
              goal.status == "paused" and age_ms >= stale * 1000, opencode_last_resume(host, session_id)?)
}

proc target_for(host: Host, harness: Str, workdir: Str, stale: Int) -> Result[Target?, Error] {
  if harness == "opencode" {
    guard let session = detect_opencode_session(host, workdir)? else { return Ok(null) }
    match opencode_target(host, session.pane, session.id, stale) {
      Ok(target) => return Ok(target)
      Err(SupervisorError.NotFound {..}) => return Ok(null)
      Err(other) => return Err(other)
    }
  }
  guard let pane = find_pane(host, workdir, harness)? else { return Ok(null) }
  let state = if harness == "agy" { agy_state(host, workdir, stale, null)? } else { devin_state(host, workdir, stale, null)? }
  Ok(make_target(harness, pane, state.id, state.detail, state.stopped, state.last_continue))
}

proc refresh_target(host: Host, target: Target, workdir: Str, stale: Int) -> Result[Target?, Error] {
  if target.harness == "opencode" {
    match opencode_target(host, target.pane, target.id, stale) {
      Ok(fresh) => return Ok(fresh)
      Err(SupervisorError.NotFound {..}) => return Ok(null)
      Err(other) => return Err(other)
    }
  }
  let session: Str? = target.id
  let looked = if target.harness == "agy" { agy_state(host, workdir, stale, session) } else { devin_state(host, workdir, stale, session) }
  match looked {
    Ok(state) => Ok(make_target(target.harness, target.pane, target.id, state.detail, state.stopped, state.last_continue))
    Err(SupervisorError.NotFound {..}) => Ok(null)
    Err(other) => Err(other)
  }
}

proc confirm(prompt: Str) -> Result[Bool, Error] {
  io.write_stdout(f"{prompt} [y/N] ")?
  io.flush_stdout()?
  loop {
    interrupted()?
    let ready = unix.poll_fds([{fd: 0, events: ["readable"]}], 200ms)?
    if ready.len() > 0 { break }
  }
  let answer = io.stdin_line()?.trim().lower()
  Ok(answer in ["y", "yes"])
}

proc type_line(host: Host, pane: Str, text: Str) -> Result[Unit, Error] {
  run_checked([host.tmux, "send-keys", "-t", pane, "-l", text])?
  run_checked([host.tmux, "send-keys", "-t", pane, "Enter"])?
  Ok()
}

proc send_keys(host: Host, pane: Str, text: Str) -> Result[Unit, Error] {
  run_checked([host.tmux, "send-keys", "-t", pane, "C-u"])?
  let typed = type_line(host, pane, text)
  if typed is Err(_) {
    let cleanup = execute_command([host.tmux, "send-keys", "-t", pane, "C-u"])?
    if cleanup.code != 0 {
      eprint f"session-supervisor: line cleanup failed in {pane}: {cleanup.err.trim()}"
    }
  }
  typed
}

proc wait_for_active(host: Host, session_id: Str) -> Result[Bool, Error] {
  let deadline = time.monotonic()? + RESUME_WAIT / 1ms * 1000000
  while time.monotonic()? < deadline {
    if goal_state(host, session_id)?.status == "active" { return Ok(true) }
    interrupted()?
    time.sleep(200ms)?
  }
  Ok(false)
}

proc supervise(host: Host, target: Target, dry_run: Bool) -> Result[Bool, Error] {
  if dry_run { return Ok(true) }
  if target.action == "resume" {
    send_keys(host, target.pane, RESUME_COMMAND)?
    if !wait_for_active(host, target.id)? { return Ok(false) }
  }
  send_keys(host, target.pane, CONTINUE_MESSAGE)?
  Ok(true)
}

proc execute(host: Host, options: Options) -> Result[Int, Error] {
  let workdir = Path(options.workdir ?? fs.cwd()?.display()).resolve()?.display()
  let now_stamp = stamp()?
  let harnesses = if options.harness != null { [options.harness ?? ""] } else { HARNESSES }
  var found: Target? = null
  for harness in harnesses {
    found = target_for(host, harness, workdir, options.stale)?
    if found != null { break }
  }
  if found == null {
    print f"{now_stamp} no agent session in {workdir}; no action"
    return Ok(0)
  }
  var target = found ?? make_target("", "", "", "", false, 0.0)
  print f"{now_stamp} found {target.harness} {target.id} in {target.pane}: {target.detail}"
  if !options.yes and unix.isatty(0) and !confirm("Supervise this session?")? {
    print f"{now_stamp} declined; no action"
    return Ok(0)
  }
  let fresh = refresh_target(host, target, workdir, options.stale)?
  if fresh == null {
    print f"{now_stamp} {target.harness} {target.id} is no longer available; no action"
    return Ok(0)
  }
  target = fresh ?? target
  if !target.stopped {
    print f"{now_stamp} {target.harness} {target.id} active: {target.detail}; no action"
    return Ok(0)
  }
  if target.last_continue != 0.0 and time.now().float() / 1000.0 - target.last_continue < RECENT_CONTINUE_SECONDS {
    print f"{now_stamp} {target.harness} {target.id} stopped but continue was just sent; no action"
    return Ok(0)
  }
  if !supervise(host, target, options.dry_run)? {
    eprint f"{now_stamp} {target.harness} {target.id} did not resume; no continue sent"
    return Ok(1)
  }
  let verb = if options.dry_run { "would send" } else { "sent" }
  print f"{now_stamp} {target.harness} {target.id} stopped: {target.detail}; {verb} continue to {target.pane}"
  Ok(0)
}

pure is_option(word: Str) -> Bool {
  word.starts_with("-") and word.byte_len() > 1 and NEGATIVE_NUMBER.find(word).len() == 0
}

pure option_named(name: Str) -> Str? {
  if name in OPTIONS { return name }
  let matches = [option for option in OPTIONS if option.starts_with(name)]
  if matches.len() == 1 { matches[0] } else { null }
}

pure parse_stale(text: Str) -> Result[Int, CliError] {
  match text.trim().parse_int() {
    Ok(value) => Ok(value)
    else => Err(CliError.Usage(f"argument --stale: invalid int value: '{text}'"))
  }
}

pure parse(argv: List[Str]) -> Result[Options, CliError] {
  var parsed = Options(harness: null, workdir: null, stale: STALE_SECONDS, yes: false, dry_run: false, show: null)
  var strays: List[Str] = []
  var literal = false
  var index = 0
  while index < argv.len() {
    let word = argv[index]
    index += 1
    if word == "--" and !literal {
      literal = true
      continue
    }
    if literal or !is_option(word) {
      if parsed.harness != null {
        strays += [word]
        continue
      }
      if word not in HARNESSES {
        return Err(CliError.Usage(f"argument harness: invalid choice: '{word}' (choose from 'opencode', 'agy', 'devin')"))
      }
      parsed.harness = word
      continue
    }
    if word == "-h" {
      parsed.show = "help"
      return Ok(parsed)
    }
    let equals = word.find("=") ?? -1
    let given = if equals < 0 or !word.starts_with("--") { word } else { word[0..equals] }
    let inline = if equals < 0 or !word.starts_with("--") { null } else { word[equals + 1..word.byte_len()] }
    let option = if given.starts_with("--") { option_named(given) } else { null }
    if option == null {
      strays += [word]
      continue
    }
    let name = option ?? ""
    if name == "--help" {
      parsed.show = "help"
      return Ok(parsed)
    }
    if name == "--version" {
      parsed.show = "version"
      return Ok(parsed)
    }
    if name in ["--yes", "--dry-run"] {
      if inline != null { return Err(CliError.Usage(f"argument {name}: ignored explicit argument '{inline ?? ""}'")) }
      if name == "--yes" { parsed.yes = true } else { parsed.dry_run = true }
      continue
    }
    var text = inline
    if text == null {
      if index >= argv.len() or is_option(argv[index]) or argv[index] == "--" {
        return Err(CliError.Usage(f"argument {name}: expected one argument"))
      }
      text = argv[index]
      index += 1
    }
    if name == "--workdir" { parsed.workdir = text }
    if name == "--stale" { parsed.stale = parse_stale(text ?? "")? }
  }
  if strays.len() > 0 { return Err(CliError.Usage(f"unrecognized arguments: {strays.join(" ")}")) }
  Ok(parsed)
}

proc tmux_path() -> Str {
  match process.which("tmux") {
    Ok(found) => found.display()
    else => "/opt/homebrew/bin/tmux"
  }
}

proc home_directory() -> Result[Str, Error] {
  Ok(env.get("HOME")?)
}

proc die_by(signal: Int) -> Int {
  let name = signal_name(signal)
  let _ = io.flush_stdout()
  let _ = io.flush_stderr()
  let _ = process.set_signal_action(name, "default")
  let _ = process.kill(process.current_pid() ?? 0, name)
  128 + signal
}

proc run_cli(argv: List[Str]) -> Int {
  match parse(argv) {
    Err(problem) => {
      eprint $USAGE
      eprint f"session-supervisor: error: {problem.message}"
      return 2
    }
    Ok(options) => {
      if options.show == "help" {
        print (HELP.trim() + "\n\n" + FOOTER.trim())
        return 0
      }
      if options.show == "version" {
        print f"session-supervisor {VERSION}"
        if unix.isatty(1) { print ("\n" + FOOTER.trim()) }
        return 0
      }
      let signalled = unix.signal_setup(["INT", "TERM", "HUP", "QUIT"])
      if signalled is Err(_) { return 1 }
      let host = match home_directory() {
        Ok(home) => Host(home: home, tmux: tmux_path())
        Err(problem) => {
          eprint f"session-supervisor: {problem.message}"
          return 1
        }
      }
      match execute(host, options) {
        Ok(code) => code
        Err(SupervisorError.Interrupted {signal}) => {
          eprint f"session-supervisor: interrupted by signal {signal}"
          die_by(signal)
        }
        Err(problem) => {
          eprint f"session-supervisor: {problem.message}"
          1
        }
      }
    }
  }
}

exit run_cli(args)
