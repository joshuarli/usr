##! The execute layer of the Boss CLI adapter (`tools/session/boss_adapter.xsh`): Boss's worker-bridge
##! contract over XFX child records (`$FX_HOME/sessions/v2/<id>/child.json`) and XD delegation records
##! (`tools/session/xd_records.xsh`).
##!
##! Reads come from the durable records; mutations call the installed XFX release's `subagent` surface
##! (through `tools/session/boss_xfx.xsh` run by that release's own runtime) and its XD delegation CLI
##! (`integrations/xd/src/xd_delegate_cmd.xsh`). There is no bridge engine and no `.work/worker-bridge`
##! state.

use view
use xd_records

## The adapter's own refusal message.
export error BossError = Failed(message: Str)

const HELD = ["blocked_admission", "blocked_partial_work", "blocked_fallback"]
const TEXT_LIMIT = 5000
const PARENT_ERROR = "USR_BRIDGE_PARENT_ID must be one line of at most 256 characters without control characters or surrounding whitespace, and not \"unknown\""
const LINE_BREAKING = rx"[\x00-\x1F\x7F-\x9F\x{2028}\x{2029}]"
const STOPPED_ON = rx"(?i)^STOPPED_ON:\s*(.+)$"
const EMPHASIS = rx"[`*]"
const SPACES = rx"\s+"
const INVALID_STOP = "stopped without a listed stop condition"
const ALREADY_EXISTS = 17

pure failed(message: Str) -> Error {
  BossError.Failed(message)
}

## Renders any adapter or reader error as one diagnostic line.
export pure rendered(failure: Error) -> Str {
  match failure {
    BossError.Failed {message} => message
    else => xd_records.rendered(failure)
  }
}

type Session = {places: xd_records.Places, base: Path, id: Str, record: xd_records.ChildRecord}
type Tree = {head: Str, changed: List[Str], outside: List[Str], on_lane: Bool, commits: Int}
type View = {
  record: xd_records.ChildRecord,
  links: xd_records.Links,
  state: Str,
  attention: Str,
  claim: Str,
  stopped_on: Str?,
  valid_stop: Bool,
  incomplete: Str?,
  error: Str?,
  reason: Str?,
  text: Str?,
  questions: List[Any],
  title: Str,
  worktree: Str,
  base_revision: Str,
}
type Ran = {ok: Bool, code: Int, out: Str, err: Str}
type Release = {released: Bool, note: Str}

proc env_text(name: Str) -> Str? {
  match env.get(name) {
    Ok(value) => if value.trim() == "" { null } else { value }
    Err(_) => null
  }
}

pure head_text(text: Str, limit: Int) -> Str {
  if text.count_chars() <= limit { return text }
  text[..limit]
}

pure tail_text(text: Str, limit: Int) -> Str {
  let chars = text.count_chars()
  if chars <= limit { return text }
  text[chars - limit..]
}

pure collapsed(text: Str) -> Str {
  SPACES.replace(text.trim(), with: " ")
}

proc iso_time(milliseconds: Int) -> Str? {
  match time.format(milliseconds * 1000000, "%Y-%m-%dT%H:%M:%SZ", utc: true) {
    Ok(text) => text,
    Err(_) => null,
  }
}

# --- XFX child records ---------------------------------------------------------------------------

proc child_base(places: xd_records.Places) -> Path {
  places.fx_home / "sessions/v2"
}

proc load_session(id: Str) -> Result[Session, Error] {
  let places = xd_records.places_of()?
  let base = child_base(places)
  let path = base / f"{id}/child.json"
  if !(path.exists() ?? false) { return Err(failed(f"no session record at {path.display()}")) }
  let record = xd_records.load_child_at(base, id)?
  Ok(Session(places: places, base: base, id: id, record: record))
}

proc links_of(session: Session) -> Result[xd_records.Links, Error] {
  let wanted = xd_records.wanted_tasks(session.record)?
  if wanted.is_empty() { return Ok(xd_records.Links(lease: null, worker: null)) }
  let store = xd_records.xd_store_of(session.places)?
  let xd = xd_records.xd_of()?
  xd_records.linked_records(xd, store, session.record)
}

proc runner_alive(runner: xd_records.ChildRun) -> Bool {
  if runner.pid <= 0 { return true }
  let listed = match process.list() {
    Ok(found) => found
    Err(_) => { return true },
  }
  for row in listed {
    if row.pid == runner.pid {
      if row.status.starts_with("Z") { return false }
      if let started = runner.start_ms {
        if started > 0 { return row.start_time_ms == started }
      }
      return true
    }
  }
  false
}

# --- state and acceptance ------------------------------------------------------------------------

pure plain(line: Str) -> Str {
  EMPHASIS.replace(line, with: "").trim()
}

pure claim_of(text: Str) -> Str {
  let lines = text.trim_end().split("\n")
  match plain(lines[-1]).lower() {
    "acceptance: met" => "met"
    "acceptance: not met" => "not_met"
    else => "missing",
  }
}

pure stop_named(text: Str) -> Str? {
  let lines = text.trim_end().split("\n")
  return null when lines.len() < 2
  let line = plain(lines[-2])
  return null when !STOPPED_ON.matches(line)
  let named = (STOPPED_ON.captures(line)[1] ?? "").trim()
  if named == "" { null } else { named }
}

pure folded(text: Str) -> Str {
  SPACES.replace(text.trim(), with: " ").lower()
}

type Acceptance = {claim: Str, stopped_on: Str?, valid_stop: Bool}

pure claim_and_stop(text: Str, stop_on: Str) -> Acceptance {
  let bounded = tail_text(text, TEXT_LIMIT)
  let claim = claim_of(bounded)
  let stopped_on = stop_named(bounded)
  Acceptance(claim: claim, stopped_on: stopped_on, valid_stop: stopped_on != null and folded(stopped_on ?? "") in folded(stop_on))
}

pure attention_of(state: Str) -> Str {
  match state {
    "queued" | "running" => "active",
    "succeeded" | "incomplete" | "failed" | "cancelled" => "finished",
    "interrupted" | "unknown" => "gone",
    "blocked_admission" | "blocked_partial_work" | "blocked_fallback" => "needs_attention",
    else => "unknown",
  }
}

proc effective_state(record: xd_records.ChildRecord, links: xd_records.Links) -> Str {
  let state = match record.state {
    xd_records.ChildQueued => "queued",
    xd_records.ChildRunning => "running",
    xd_records.ChildQuestion => "running",
    xd_records.ChildCompleted => "succeeded",
    xd_records.ChildCancelled => "cancelled",
    xd_records.ChildFailed => "failed",
    xd_records.ChildRefused => "failed",
    xd_records.ChildStepLimit => "failed",
    xd_records.ChildTokenLimit => "failed",
    xd_records.ChildStoppedOn => "failed",
  }
  if record.state != xd_records.ChildQueued and record.state != xd_records.ChildRunning { return state }
  if let found = links.worker {
    let done = found.task_phase == xd_records.PhaseDone
    var ended = false
    if let phase = found.phase {
      ended = match phase {
        xd_records.WorkerExited | xd_records.WorkerStopped => true,
        xd_records.WorkerCancelled | xd_records.WorkerFailed => true,
        else => false,
      }
    }
    if done or ended {
      if let verdict = found.verdict {
        match verdict {
          xd_records.TaskCancelled => { return "cancelled" },
          xd_records.TaskFailed => { return "failed" },
          xd_records.TaskFaulted => { return "failed" },
          xd_records.TaskCompleted => { return "interrupted" },
        }
      }
      return "interrupted"
    }
    return state
  }
  if let runner = record.runner {
    if !runner_alive(runner) { return "interrupted" }
  }
  state
}

proc incomplete_reason_of(state: Str, claim: Str, valid_stop: Bool, text: Str?) -> Str? {
  if state != "incomplete" { return null }
  if claim == "missing" {
    let end = collapsed(head_text(tail_text(text ?? "", TEXT_LIMIT).trim(), 200))
    return f"turn ended without an acceptance line; last assistant text: {if end == "" { "(none)" } else { end }}"
  }
  if claim == "not_met" and !valid_stop { INVALID_STOP } else { null }
}

proc title_of(prompt: Str?) -> Str {
  let text = collapsed(prompt ?? "")
  if text == "" { "unknown" } else { head_text(text, 100) }
}

proc judge(record: xd_records.ChildRecord, links: xd_records.Links) -> View {
  let text = record.result_text
  let accepted = claim_and_stop(text ?? "", record.stop_on ?? "")
  let claim = accepted.claim
  let valid_stop = accepted.valid_stop
  let stopped_on = accepted.stopped_on
  var state = effective_state(record, links)
  var lease_held = false
  if let lease = links.lease { lease_held = lease.state == xd_records.LeaseHeld }
  if lease_held and state in ["failed", "interrupted", "cancelled"] {
    let exhausted = record.route_status == xd_records.RouteExhausted or (record.fallback_detail ?? "") != ""
    let never_started = record.worker == null and record.runner == null and record.last_run == null
    state = if never_started {
      "blocked_admission"
    } else if exhausted {
      "blocked_fallback"
    } else {
      "blocked_partial_work"
    }
  }
  if state == "succeeded" and claim != "met" and !valid_stop { state = "incomplete" }
  let incomplete = incomplete_reason_of(state, claim, valid_stop, text)
  var error: Str? = null
  if record.error != null and (record.error ?? "") != "" {
    error = record.error
  } else if state == "failed" {
    error = if record.state == xd_records.ChildFailed { "The XFX child failed" } else { f"The XFX child ended {f"{record.state}"}" }
  } else if state == "interrupted" {
    error = "The XFX child runner or XD worker exited without a terminal child result"
  }
  var questions: List[Any] = []
  var reason: Str? = null
  if let asked = record.pending_question {
    var created: Any = null
    if asked.asked_at > 0 {
      if let stamp = iso_time(asked.asked_at) { created = stamp }
    }
    questions = [{id: asked.id, reason: "question", body: asked.text, created_at: created, expires_at: null}]
    reason = f"Worker question {asked.id} (question): {head_text(collapsed(asked.text), 400)}"
  } else if state == "incomplete" and claim == "not_met" {
    reason = INVALID_STOP
  } else if state == "unknown" {
    reason = if error != null and error != "" { error } else { "execution state is unknown" }
  }
  let attention = if !questions.is_empty() { "needs_attention" } else { attention_of(state) }
  let worktree = record.worktree ?? record.workspace
  let base_revision = record.base_revision ?? "unknown"
  View(
    record: record, links: links, state: state, attention: attention, claim: claim, stopped_on: stopped_on,
    valid_stop: valid_stop, incomplete: incomplete, error: error, reason: reason, text: text, questions: questions,
    title: title_of(record.prompt), worktree: worktree, base_revision: base_revision,
  )
}

# --- worktree facts ------------------------------------------------------------------------------

proc git_run(cwd: Path, words: List[Str]) -> Str? {
  if !(cwd.is_dir() ?? false) { return null }
  let environment: Map[Bytes] = {GIT_OPTIONAL_LOCKS: bytes.from_text("0")}
  let plan = process.command_argv("git", ["git", "-C", cwd.display(), @words], stdin: b"", env: environment, timeout: 15s)
  match process.capture(plan, max_output: 4194304) {
    Ok(ran) => if ran.status.ok { ran.stdout.utf8() ?? "" } else { null },
    Err(_) => null,
  }
}

proc git_line(cwd: Path, words: List[Str]) -> Str {
  if let text = git_run(cwd, words) { return text.trim() }
  ""
}

pure owns_path(writable: List[Str], candidate: Str) -> Bool {
  for entry in writable {
    if candidate == entry { return true }
    if entry.ends_with("/") and candidate.starts_with(entry) { return true }
  }
  false
}

proc tree_of(worktree: Str, base: Str, branch: Str?, writable: List[Str]) -> Tree? {
  if worktree == "" or base == "" { return null }
  let cwd = fp"{worktree}"
  if !(cwd.is_dir() ?? false) { return null }
  let changed_text = if let found = git_run(cwd, ["diff", "--no-renames", "--name-only", "-z", base, "--"]) { found } else { return null }
  let untracked_text = if let found = git_run(cwd, ["ls-files", "--others", "--exclude-standard", "--full-name", "-z", "--", ":/"]) { found } else { return null }
  var names: List[Str] = []
  for name in changed_text.split("\0") + untracked_text.split("\0") {
    if name != "" and !(name in names) { names += [name] }
  }
  names = names |> sort
  let head = git_line(cwd, ["rev-parse", "HEAD"])
  if head == "" { return null }
  let commits = if head == base { 0 } else { git_line(cwd, ["rev-list", "--count", f"{base}..{head}"]).parse_int() ?? 0 }
  var on_lane = true
  if head != base {
    let lane_branch = branch ?? ""
    if lane_branch == "" {
      on_lane = false
    } else if git_line(cwd, ["symbolic-ref", "--quiet", "--short", "HEAD"]) != lane_branch {
      on_lane = false
    } else if git_run(cwd, ["merge-base", "--is-ancestor", base, head]) == null {
      on_lane = false
    } else if git_line(cwd, ["rev-list", "--merges", f"{base}..{head}"]) != "" {
      on_lane = false
    }
  }
  let outside_paths = [name for name in names if !owns_path(writable, name)]
  Tree(head: head, changed: names, outside: outside_paths, on_lane: on_lane, commits: commits)
}

proc snapshot(id: Str, view: View) -> Map[Any] {
  let record = view.record
  let base = view.base_revision
  var changed: Any = "unknown"
  var outside: Any = "unknown"
  var commits: Any = "unknown"
  var head: Any = "unknown"
  var head_unchanged: Any = "unknown"
  var head_on_lane: Any = "unknown"
  if let tree = tree_of(view.worktree, base, record.branch, record.writable_paths) {
    changed = tree.changed
    outside = tree.outside
    commits = tree.commits
    head = tree.head
    head_unchanged = tree.head == base
    head_on_lane = tree.on_lane
  }
  var last_activity: Any = "unknown"
  if let stamp = record.updated_at {
    if stamp > 0 {
      if let shown = iso_time(stamp) { last_activity = shown }
    }
  }
  let backend = if record.worker != null or record.lease_epoch != null { "xd" } else { "xfx" }
  let body: Map[Any] = {
    id: id,
    admitting_parent: record.parent,
    title: view.title,
    tier: "unknown",
    worktree: view.worktree,
    base_revision: base,
    head: head,
    backend: backend,
    model: record.model ?? "unknown",
    effort: record.effort ?? "unknown",
    execution_state: view.state,
    state: view.state,
    attention: view.attention,
    pending_questions: view.questions,
    last_assistant_text: if view.text == null { null } else { tail_text(view.text ?? "", TEXT_LIMIT) },
    acceptance_claim: view.claim,
    stopped_on: view.stopped_on,
    stop_condition_valid: view.valid_stop,
    incomplete_reason: view.incomplete,
    reason: view.reason,
    error: view.error,
    changed_paths: changed,
    out_of_scope_paths: outside,
    commits_since_base: commits,
    head_unchanged: head_unchanged,
    head_on_lane: head_on_lane,
    steers: record.steer_count,
    fallback_detail: record.fallback_detail,
    last_activity: last_activity,
    xd_lease: view.links.lease,
    xd_worker: view.links.worker,
  }
  body
}

# --- workspace resolution ------------------------------------------------------------------------

proc common_dir(root: Path) -> Str? {
  let text = if let raw = git_run(root, ["rev-parse", "--path-format=absolute", "--git-common-dir"]) { raw.trim() } else { "" }
  if text == "" { return null }
  if let Ok(found) = fp"{text}".resolve() { return found.display() }
  text
}

proc same_workspace(root_common: Str, workspace: Str) -> Bool {
  let location = fp"{workspace}"
  let absolute = match path.absolute(location) {
    Ok(found) => found.normalize(),
    Err(_) => location,
  }
  let common = fp"{root_common}"
  if absolute.display() == common.parent().display() { return true }
  if let linked = common_dir(location) { return linked == root_common }
  false
}

proc require_workspace(cwd: Str, session: Session) -> Result[Unit, Error] {
  let root = fp"{cwd}"
  guard let found = common_dir(root) else { return Err(failed(f"not a Git worktree: {root.display()}")) }
  guard let expected = common_dir(fp"{session.record.workspace}") else {
    return Err(failed(f"not a Git worktree: {session.record.workspace}"))
  }
  if found != expected {
    return Err(failed(f"Session {session.id} belongs to a different repository: {session.record.workspace}"))
  }
  Ok()
}

# --- installed XFX release and the XD delegation CLI ---------------------------------------------

proc has_install(root: Path) -> Bool {
  ((root / "bin/xsh").exists() ?? false) and ((root / "src/entry_subagent.xsh").exists() ?? false)
}

proc xfx_executable() -> Result[Path, Error] {
  if let given = env_text("XFX_EXEC") { return Ok(fp"{given}") }
  match process.which("xfx") {
    Ok(found) => Ok(fp"{found.display()}"),
    Err(_) => Err(failed("XFX executable not found: install xfx or set XFX_EXEC")),
  }
}

proc install_root() -> Result[Path, Error] {
  let executable = xfx_executable()?
  if has_install(executable.parent()) { return Ok(executable.parent()) }
  match executable.resolve() {
    Ok(real) => { if has_install(real.parent()) { return Ok(real.parent()) } },
    Err(_) => (),
  }
  match executable.read_text() {
    Ok(text) => {
      for part in text.split("'") {
        if part.ends_with("/xfx") {
          let candidate = fp"{part}"
          if has_install(candidate.parent()) { return Ok(candidate.parent()) }
        }
      }
    }
    Err(_) => (),
  }
  Err(failed(f"XFX install not found for {executable.display()}: need bin/xsh and src/entry_subagent.xsh beside the launcher"))
}

proc helper_path() -> Result[Path, Error] {
  guard let source = module.path() else { return Err(failed("the Boss adapter cannot locate its helper")) }
  Ok(source.parent() / "boss_xfx.xsh")
}

proc run_install_tool(install: Path, script: Path, words: List[Str], input: Str, places: xd_records.Places) -> Result[Ran, Error] {
  let xsh = install / "bin/xsh"
  if !(xsh.exists() ?? false) { return Err(failed(f"the XFX install at {install.display()} lacks bin/xsh")) }
  let module_path = f"{install}/src:{install}/modules:{install}/xd"
  var environment: Map[Bytes] = {
    XSH_MODULE_PATH: bytes.from_text(module_path),
    FX_HOME: bytes.from_text(places.fx_home.display()),
    XFX_STATE_HOME: bytes.from_text(places.xfx_state.display()),
    XD_STATE_HOME: bytes.from_text(places.xd_state.display()),
  }
  var argv: List[Str] = [xsh.display(), script.display()]
  if !words.is_empty() {
    argv += ["--"]
    argv += words
  }
  let plan = process.command_argv(xsh.display(), argv, stdin: bytes.from_text(input), env: environment, timeout: 240s)
  match process.capture(plan, max_output: 4194304) {
    Ok(captured) => {
      let code = if captured.status.signaled() { 0 - (captured.status.signal_number() ?? 0) } else { captured.status.exit_code() ?? 1 }
      Ok(Ran(ok: captured.status.ok, code: code, out: captured.stdout.utf8() ?? "", err: captured.stderr.utf8() ?? ""))
    }
    Err(cause) => Err(failed(f"cannot run {script.display()}: {cause.message}")),
  }
}

proc call_helper(places: xd_records.Places, request: Map[Any]) -> Result[Any, Error] {
  let install = install_root()?
  let helper = helper_path()?
  let ran = run_install_tool(install, helper, [], json.encode(request)?, places)?
  let out = ran.out.trim()
  if out == "" {
    let detail = if ran.err.trim() != "" { ran.err.trim() } else { f"exit {ran.code}" }
    return Err(failed(f"XFX helper failed: {detail}"))
  }
  let decoded = match json.decode(out) {
    Ok(value) => value,
    Err(cause) => { return Err(failed(f"XFX helper returned invalid JSON ({cause.message}): {out}")) },
  }
  guard let fields = view.fields(decoded) else { return Err(failed("XFX helper returned a non-object")) }
  if view.is_true(fields.get("ok") ?? null) { return Ok(fields.get("body") ?? null) }
  let message = view.text_member(fields, "error") ?? (if ran.err.trim() != "" { ran.err.trim() } else { "XFX helper failed" })
  Err(failed(message))
}

proc xd_delegate(install: Path, places: xd_records.Places, words: List[Str]) -> Result[Str, Error] {
  let script = install / "integrations/xd/src/xd_delegate_cmd.xsh"
  if !(script.exists() ?? false) {
    return Err(failed(f"the XFX install at {install.display()} lacks integrations/xd/src/xd_delegate_cmd.xsh"))
  }
  let ran = run_install_tool(install, script, words, "", places)?
  if !ran.ok {
    let detail = if ran.err.trim() != "" { ran.err.trim() } else { ran.out.trim() }
    return Err(failed(f"xd delegation {words[0]} failed: {if detail == "" { f"exit {ran.code}" } else { detail }}"))
  }
  Ok(ran.out.trim())
}

# Reconcile one child that links an XD worker through the XD delegation CLI (one poll observation and
# the lease release when the worker ended at its holder and epoch), as XFX's own `subagent status` does.
# Best effort: reads below surface a missing store or corrupt record themselves.
proc sync_xd(places: xd_records.Places, id: Str) -> Result[Unit, Error] {
  let install = match install_root() {
    Ok(found) => found,
    Err(_) => { return Ok(()) },
  }
  let store = match xd_records.xd_store_of(places) {
    Ok(found) => found,
    Err(_) => { return Ok(()) },
  }
  let _ = xd_delegate(install, places, ["status", store.display(), places.fx_home.display(), id])
  Ok(())
}

proc release_lease(install: Path, places: xd_records.Places, session: Session) -> Result[Release, Error] {
  let store = xd_records.xd_store_of(places)?
  let text = xd_delegate(install, places, ["release", store.display(), places.fx_home.display(), session.id])?
  let decoded = match json.decode(text) {
    Ok(value) => value,
    Err(_) => null,
  }
  if decoded == null {
    return Ok({released: true, note: "The session had no XD worktree lease in the store."})
  }
  let fields = view.fields(decoded) ?? {}
  let state = view.text_member(fields, "state") ?? ""
  if state == "held" {
    return Ok({released: false, note: "The XD worktree lease is still held by another holder or at another epoch."})
  }
  Ok({released: true, note: f"The XD worktree lease of session {session.id} is {if state == "" { "released" } else { state }}."})
}

# --- commands ------------------------------------------------------------------------------------

proc parent_key() -> Result[Str, Error] {
  guard let given = env_text("USR_BRIDGE_PARENT_ID") else { return Ok("unknown") }
  if given == "" or given == "unknown" or given.count_chars() > 256 or given != given.trim() or LINE_BREAKING.matches(given) {
    return Err(failed(PARENT_ERROR))
  }
  Ok(given)
}

proc caller_of(record: xd_records.ChildRecord) -> Str {
  if record.parent != "" { return record.parent }
  record.owner
}

proc profile_for(record: xd_records.ChildRecord) -> Str {
  match record.effort ?? "" {
    "low" => "scout",
    "max" => "expert",
    else => "worker",
  }
}

proc campaign_list(command: Map[Any]) -> Result[Any, Error] {
  let places = xd_records.places_of()?
  var requested: List[Str] = []
  for item in view.elements(command.get("roots") ?? null) {
    if let name = view.string(item) { requested += [name] }
  }
  if requested.is_empty() {
    requested = [name for name in (env_text("WORKER_CAMPAIGN_ROOTS") ?? "").split(":") if name != ""]
  }
  if requested.is_empty() { return Err(failed("no ROOT given and WORKER_CAMPAIGN_ROOTS is empty")) }
  let base = child_base(places)
  let present = base.is_dir() ?? false
  var entries: List[Any] = []
  var seen: List[Str] = []
  for name in requested {
    let absolute = match path.absolute(fp"{name}") {
      Ok(found) => found,
      Err(_) => { return Err(failed(f"no such root: {name}")) },
    }
    let root = match absolute.resolve() {
      Ok(found) => found,
      Err(_) => { return Err(failed(f"no such root: {name}")) },
    }
    guard let common = common_dir(root) else { return Err(failed(f"not a Git repository: {absolute.display()}")) }
    if !present { continue }
    let listing = match fs.children(base) {
      Ok(found) => found,
      Err(error) => { return Err(failed(f"XFX child store {base.display()}: {error.message}")) },
    }
    var ids: List[Str] = []
    for row in listing {
      if row.kind != "dir" or !xd_records.SESSION_ID.matches(row.name) { continue }
      if !((base / f"{row.name}/child.json").exists() ?? false) { continue }
      ids += [row.name]
    }
    for id in ids |> sort {
      if id in seen { continue }
      let record = xd_records.load_child_at(base, id)?
      if !same_workspace(common, record.workspace) { continue }
      seen += [id]
      var links = xd_records.Links(lease: null, worker: null)
      let wanted = xd_records.wanted_tasks(record)?
      if !wanted.is_empty() { links = links_of(Session(places: places, base: base, id: id, record: record))? }
      let view = judge(record, links)
      entries += [snapshot(id, view)]
    }
  }
  Ok(entries)
}

proc acked_file() -> Result[Path, Error] {
  let configured = env.get_or("XDG_STATE_HOME", "")?
  let base = if configured != "" {
    fp"{configured}"
  } else {
    home_path()? / ".local" / "state"
  }
  Ok(path.absolute(base / "worker-campaign" / "acked")?)
}

proc home_path() -> Result[Path, Error] {
  let configured = env.get_or("HOME", "")?
  if configured != "" { return Ok(fp"{configured}") }
  guard let found = user.current() else { return Err(failed("HOME is not set")) }
  Ok(found.home)
}

proc read_acked(file: Path) -> List[Str] {
  let text = match file.read_text() {
    Ok(found) => found,
    Err(_) => "",
  }
  [id for id in text.split("\n") if id != ""]
}

proc make_private(directory: Path) -> Result[Unit, Error] {
  var base = directory
  while !(base.exists() ?? false) { base = base.parent() }
  if base != directory {
    var cursor = base
    for part in directory.relative_to(base).display().split("/") {
      if part == "" { continue }
      cursor = cursor / part
      match cursor.mkdir() {
        Ok(_) => (),
        Err(failure) => { if failure.errno != ALREADY_EXISTS { return Err(failure) } },
      }
      cursor.chmod(0o700)?
    }
  }
  directory.chmod(0o700)?
  Ok(())
}

proc campaign_ack(command: Map[Any]) -> Result[Any, Error] {
  var ids: List[Str] = []
  for item in view.elements(command.get("ids") ?? null) {
    if let name = view.string(item) { ids += [name] }
  }
  if ids.is_empty() { return Err(failed("campaign ack needs at least one ID")) }
  let file = acked_file()?
  let directory = file.parent()
  make_private(directory)?
  with _lock = fs.lock(directory)? {
    var merged: List[Str] = []
    for id in read_acked(file) + ids {
      if id != "" and !(id in merged) { merged += [id] }
    }
    merged = merged |> sort
    with state = fs.open_root(directory)? {
      state.write_atomic(p"acked".require()?, [f"{id}\n" for id in merged].join(""), mode: 0o600)
    }?
  }
  Ok(null)
}

proc reload(places: xd_records.Places, id: Str) -> Result[Session, Error] {
  let base = child_base(places)
  let record = xd_records.load_child_at(base, id)?
  Ok(Session(places: places, base: base, id: id, record: record))
}

proc status(command: Map[Any]) -> Result[Any, Error] {
  let id = view.text_member(command, "session_id") ?? ""
  let session = load_session(id)?
  require_workspace(view.text_member(command, "cwd") ?? "", session)?
  var current = session
  if session.record.worker != null and session.record.worktree != null {
    sync_xd(session.places, id)?
    current = reload(session.places, id)?
  }
  let links = links_of(current)?
  let view = judge(current.record, links)
  Ok(snapshot(id, view))
}

proc cancel(command: Map[Any]) -> Result[Any, Error] {
  let id = view.text_member(command, "session_id") ?? ""
  let session = load_session(id)?
  require_workspace(view.text_member(command, "cwd") ?? "", session)?
  let links = links_of(session)?
  let view = judge(session.record, links)
  let places = session.places
  let install = install_root()?
  var lease_held = false
  if let lease = links.lease { lease_held = lease.state == xd_records.LeaseHeld }
  if view.state in HELD {
    if !lease_held {
      return Ok({released: false, note: f"Session {id} is {view.state} and holds no XD worktree lease."})
    }
    return Ok(release_lease(install, places, session)?)
  }
  if view.state in ["queued", "running"] {
    let request: Map[Any] = {
      action: "cancel", session: id, caller: caller_of(session.record), workspace: session.record.workspace,
    }
    let _ = call_helper(places, request)?
    let after = reload(places, id)?
    let after_links = links_of(after)?
    var still_held = false
    if let lease = after_links.lease { still_held = lease.state == xd_records.LeaseHeld }
    if still_held {
      return Ok(release_lease(install, places, after)?)
    }
    let stopped = f"{after.record.state}"
    return Ok({released: true, note: f"The XFX child {id} was cancelled ({stopped}); no XD worktree lease is held."})
  }
  if lease_held {
    return Ok(release_lease(install, places, session)?)
  }
  Ok({released: false, note: f"Session {id} already ended ({view.state}) and holds no XD worktree lease."})
}

proc reply(command: Map[Any]) -> Result[Any, Error] {
  let id = view.text_member(command, "session_id") ?? ""
  let session = load_session(id)?
  require_workspace(view.text_member(command, "cwd") ?? "", session)?
  let request: Map[Any] = {
    action: "answer",
    session: id,
    question: view.text_member(command, "question_id") ?? "",
    text: view.text_member(command, "message") ?? "",
    caller: caller_of(session.record),
    workspace: session.record.workspace,
  }
  call_helper(session.places, request)
}

proc steer(command: Map[Any]) -> Result[Any, Error] {
  let id = view.text_member(command, "session_id") ?? ""
  let session = load_session(id)?
  require_workspace(view.text_member(command, "cwd") ?? "", session)?
  let request: Map[Any] = {
    action: "steer",
    session: id,
    text: view.text_member(command, "note") ?? "",
    caller: caller_of(session.record),
    workspace: session.record.workspace,
  }
  call_helper(session.places, request)
}

proc resume(command: Map[Any]) -> Result[Any, Error] {
  let id = view.text_member(command, "session_id") ?? ""
  let session = load_session(id)?
  require_workspace(view.text_member(command, "cwd") ?? "", session)?
  let request: Map[Any] = {
    action: "resume",
    profile: profile_for(session.record),
    session: id,
    prompt: view.text_member(command, "feedback") ?? "",
    parent: caller_of(session.record),
    workspace: session.record.workspace,
  }
  call_helper(session.places, request)
}

proc start(command: Map[Any]) -> Result[Any, Error] {
  let places = xd_records.places_of()?
  let root = fp"{view.text_member(command, "cwd") ?? ""}"
  guard let common = common_dir(root) else { return Err(failed(f"not a Git worktree: {root.display()}")) }
  let workspace = fp"{common}".parent().display()
  let scope = view.fields(command.get("scope") ?? null) ?? {}
  let parent = parent_key()?
  let title = view.text_member(command, "title") ?? ""
  let brief = view.text_member(command, "brief") ?? ""
  let tier = view.text_member(command, "tier") ?? ""
  let admission: Map[Any] = {
    worktree: root.display(),
    base_revision: view.text_member(scope, "base_revision") ?? "",
    writable_paths: view.elements(scope.get("writable_paths") ?? null),
    acceptance_proof: view.text_member(scope, "acceptance_proof") ?? "",
    attempt_limit: view.integer(scope.get("attempt_limit") ?? null) ?? 1,
    stop_on: view.text_member(scope, "stop_on") ?? "",
  }
  let request: Map[Any] = {
    action: "start",
    profile: tier,
    prompt: f"{title}\n\n{brief}",
    parent: parent,
    workspace: workspace,
    admission: admission,
  }
  call_helper(places, request)
}

## Runs one decoded Boss adapter command and returns its answer (null prints nothing).
export proc perform(command: Map[Any]) -> Result[Any, Error] {
  let name = view.text_member(command, "name") ?? ""
  match name {
    "campaign_list" => campaign_list(command)
    "campaign_ack" => campaign_ack(command)
    "status" => status(command)
    "cancel" => cancel(command)
    "reply" => reply(command)
    "steer" => steer(command)
    "resume" => resume(command)
    "start" => start(command)
    else => Err(failed(f"unknown adapter command {name}")),
  }
}
