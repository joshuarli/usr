##! Read-only reporting for XFX and XD durable sessions.
##!
##! A durable session exists only as an XFX child record (`$FX_HOME/sessions/v2/<id>/child.json`),
##! its XFX journal (`xfx observe --json --session <id>`) and the XD `xd.lease`/`xd.worker` records
##! the child links. This module discovers and judges them for the bridge's read-only inspect, watch
##! and campaign commands, without a `.work/worker-bridge` directory and without writing any state.

use json_record as records
use lane_git
use pi_run
use process_table
use session_snapshot as snapshots
use view
use worker_usage
use xd_records

## The shape of an XFX child session id.
export const CHILD_ID = rx"^[0-9a-f]{32}$"

## A durable reporting request that cannot be answered.
export error DurableError = Refused(message: Str)

## One readable durable session as report, watch and campaign judge it.
export type Report = {
  id: Str,
  child: xd_records.ChildRecord,
  document: Map[Any]?,
  links: xd_records.Links,
  state: Str,
  attention: Str,
  text: Str?,
  error: Str?,
  reason: Str?,
  claim: Str,
  stopped_on: Str?,
  valid_stop: Bool,
  incomplete: Str?,
  question: pi_run.Question?,
  last_activity: Int?,
  last_event: Str,
  pid: Int?,
  usage: Map[Any],
  title: Str,
  worktree: Str,
  record: Path,
  xd_linked: Bool,
}

## One durable session as a campaign row.
export type Entry = {
  id: Str,
  state: Str,
  attention: Str,
  worktree: Str,
  title: Str,
  record: Path,
  missing: Bool,
  budgets: Str,
  snapshot: Str,
}

type Tree = {head: Str, changed: List[Str], outside: List[Str], on_lane: Bool, commits: Int}

pure refused(message: Str) -> Error {
  DurableError.Refused(message)
}

## Whether an id names an XFX child session.
export pure is_id(id: Str) -> Bool {
  CHILD_ID.matches(id)
}

## Renders a durable or shared reader error as one diagnostic line.
export proc rendered(failure: Error) -> Str {
  xd_records.rendered(failure)
}

proc places() -> Result[xd_records.Places, Error] {
  xd_records.places_of()
}

proc xd_store(places: xd_records.Places) -> Result[Path, Error] {
  xd_records.xd_store_of(places)
}

proc xd_command() -> Result[xd_records.Xd, Error] {
  xd_records.xd_of()
}

proc child_store(places: xd_records.Places) -> Result[Path, Error] {
  xd_records.child_store(places)
}

proc child_at(base: Path, id: Str) -> Result[xd_records.ChildRecord, Error] {
  xd_records.load_child_at(base, id)
}

proc wanted(record: xd_records.ChildRecord) -> Result[List[Str], Error] {
  xd_records.wanted_tasks(record)
}

proc resolved_root(given: Str) -> Result[Path, Error] {
  let absolute = match path.absolute(fp"{given}") {
    Ok(found) => found.normalize(),
    Err(_) => { return Err(refused(f"not a Git worktree: {given}")) },
  }
  match absolute.resolve() {
    Ok(found) => Ok(found),
    Err(_) => Err(refused(f"not a Git worktree: {absolute.display()}")),
  }
}

## The resolved Git common directory of a repository path.
export proc root_common(root: Path) -> Result[Str, Error] {
  let real = match root.resolve() {
    Ok(found) => found,
    Err(_) => { return Err(refused(f"not a Git worktree: {root.display()}")) },
  }
  let common = match lane_git.read(real, ["rev-parse", "--path-format=absolute", "--git-common-dir"]) {
    Ok(found) => found,
    Err(_) => { return Err(refused(f"not a Git worktree: {root.display()}")) },
  }
  if common == "" { return Err(refused(f"not a Git worktree: {root.display()}")) }
  match fp"{common}".resolve() {
    Ok(found) => Ok(found.display()),
    Err(_) => Ok(common),
  }
}

## Whether a child's recorded workspace belongs to the repository whose common Git directory is COMMON.
export proc same_workspace(root: Path, common: Str, workspace: Str) -> Bool {
  let location = fp"{workspace}"
  let absolute = match path.absolute(location) {
    Ok(found) => found.normalize(),
    Err(_) => location,
  }
  let repo_root = fp"{common}".parent()
  if absolute.display() == repo_root.display() or absolute.display() == root.display() { return true }
  let linked = match lane_git.read(location, ["rev-parse", "--path-format=absolute", "--git-common-dir"]) {
    Ok(found) => found,
    Err(_) => "",
  }
  if linked == "" { return false }
  match fp"{linked}".resolve() {
    Ok(found) => found.display() == common,
    Err(_) => linked == common,
  }
}

proc runner_alive(runner: xd_records.ChildRun) -> Bool {
  if runner.pid <= 0 { return true }
  let listed = match process.list() {
    Ok(found) => found,
    Err(_) => { return true },
  }
  for row in listed {
    if row.pid == runner.pid {
      if row.status.starts_with("Z") { return false }
      if let started = runner.start_ms {
        if started > 0 { return row.start_time_ms == started }
      }
      if let named = runner.start {
        if named != "" { return process_table.start_time(runner.pid) == named }
      }
      return true
    }
  }
  false
}

pure maximum(a: Int?, b: Int?) -> Int? {
  if a == null { return b }
  if b == null { return a }
  if (a ?? 0) > (b ?? 0) { a } else { b }
}

proc journal_modified(places: xd_records.Places, id: Str) -> Int? {
  var latest: Int? = null
  for base in [places.xfx_state, places.fx_home] {
    let directory = base / f"sessions/v2/{id}"
    for relative in ["checkpoint.json", "log.jsonl", "segments"] {
      let location = directory / relative
      match fs.stat(location, follow_symlinks: true) {
        Ok(info) => { latest = maximum(latest, info.mtime_ns / 1000000) },
        Err(_) => (),
      }
    }
  }
  latest
}

proc file_modified(location: Path) -> Int? {
  match fs.stat(location, follow_symlinks: true) {
    Ok(info) => info.mtime_ns / 1000000,
    Err(_) => null,
  }
}

pure title_of(prompt: Str?) -> Str {
  let text = (prompt ?? "").trim()
  if text == "" { "unknown" } else { records.head(text, 100) }
}

pure budget(steers: Int) -> Str {
  if steers > 0 { f" steers={steers}" } else { "" }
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

proc build(places: xd_records.Places, base: Path, id: Str, record: xd_records.ChildRecord, full: Bool) -> Result[Report, Error] {
  let wanted_names = wanted(record)?
  let active = record.state == xd_records.ChildQueued or record.state == xd_records.ChildRunning
  var links = xd_records.Links(lease: null, worker: null)
  if !wanted_names.is_empty() and (full or active) {
    let command = xd_command()?
    let store = xd_store(places)?
    links = xd_records.linked_records(command, store, record)?
  }
  var document: Map[Any]? = null
  if full {
    document = xd_records.optional_observation(places, id)?
  }
  let child_state = f"{record.state}"
  var state = effective_state(record, links)
  var text: Str? = null
  if record.result_text != null { text = record.result_text } else if document != null and state in ["succeeded", "failed", "cancelled", "incomplete"] {
    text = xd_records.last_assistant_text(document)
  }
  var error: Str? = null
  if record.error != null and record.error != "" {
    error = record.error
  } else if state == "failed" {
    error = if child_state == "failed" { "The XFX child failed" } else { f"The XFX child ended {child_state}" }
  } else if state == "interrupted" {
    error = "The XFX child runner or XD worker exited without a terminal child result"
  }
  let accepted = snapshots.acceptance(text ?? "", record.stop_on ?? "")
  let claim = accepted.claim
  let stopped_on = accepted.stopped_on
  let valid_stop = accepted.valid_stop
  if state == "succeeded" and claim == "not_met" and !valid_stop { state = "incomplete" }
  let incomplete = snapshots.incomplete_reason_of(state, claim, valid_stop, text)
  var question: pi_run.Question? = null
  if let pending = record.pending_question {
    var created: Str? = null
    if pending.asked_at > 0 {
      created = match records.iso(pending.asked_at) {
        Ok(found) => found,
        Err(_) => null,
      }
    }
    question = pi_run.Question(id: pending.id, reason: "question", body: pending.text, created_at: created, expires_at: null)
  }
  let attention = if question != null { "needs_attention" } else { snapshots.attention_of(state) }
  var reason: Str? = null
  if let asked = question {
    reason = snapshots.question_notice(asked)
  } else if state == "incomplete" and claim == "not_met" {
    reason = snapshots.INVALID_STOP
  } else if state == "unknown" {
    reason = if error != null and error != "" { error } else { "execution state is unknown" }
  }
  let record_path = base / f"{id}/child.json"
  var last_activity: Int? = null
  if record.updated_at != null and (record.updated_at ?? 0) > 0 { last_activity = record.updated_at }
  last_activity = maximum(last_activity, xd_records.observation_updated_at(document))
  last_activity = maximum(last_activity, journal_modified(places, id))
  last_activity = maximum(last_activity, file_modified(record_path))
  let last_event = xd_records.last_event_of(document)
  var pid: Int? = null
  if let runner = record.runner { pid = runner.pid }
  if pid == null {
    if let worker = links.worker { pid = worker.pid }
  }
  if pid == null {
    if let last = record.last_run { pid = last.pid }
  }
  let text_value = text
  let worktree = record.worktree ?? record.workspace
  var rows: List[xd_records.UsageRow] = []
  if let measured = document {
    let at = xd_records.At(resource: "XFX observation", path: id)
    rows = xd_records.usage_rows_of(at, measured)?
  }
  let totals = xd_records.totals_of(rows)
  let native_usage: Map[Any] = {
    calls: totals.calls,
    input_tokens: totals.input_tokens,
    output_tokens: totals.output_tokens,
    reasoning_tokens: totals.reasoning_tokens,
    cache_read_tokens: totals.cache_read_tokens,
    cache_write_tokens: totals.cache_write_tokens,
  }
  var started: Str? = null
  if record.created_at != null and (record.created_at ?? 0) > 0 {
    started = match records.iso(record.created_at ?? 0) {
      Ok(found) => found,
      Err(_) => null,
    }
  }
  let usage = worker_usage.usage(native_usage, started, time.now())
  Ok(Report(
    id: id,
    child: record,
    document: document,
    links: links,
    state: state,
    attention: attention,
    text: text_value,
    error: error,
    reason: reason,
    claim: claim,
    stopped_on: stopped_on,
    valid_stop: valid_stop,
    incomplete: incomplete,
    question: question,
    last_activity: last_activity,
    last_event: last_event,
    pid: pid,
    usage: usage,
    title: title_of(record.prompt),
    worktree: worktree,
    record: record_path,
    xd_linked: !wanted_names.is_empty(),
  ))
}

## Reads one durable session of the repository rooted at GIVEN.
export proc load(given: Str, id: Str, full: Bool) -> Result[Report, Error] {
  if !is_id(id) { return Err(refused("Invalid worker ID")) }
  let root = resolved_root(given)?
  let common = root_common(root)?
  let known = places()?
  let base = child_store(known)?
  let record = child_at(base, id)?
  if !same_workspace(root, common, record.workspace) {
    return Err(refused(f"Session {id} belongs to a different repository: {record.workspace}"))
  }
  build(known, base, id, record, full)
}

proc read_tree(report: Report) -> Tree? {
  let record = report.child
  let base = record.base_revision ?? ""
  if base == "" { return null }
  let cwd = fp"{report.worktree}"
  let changed = match lane_git.changes(cwd, base) {
    Ok(found) => found,
    Err(_) => { return null },
  }
  let head = match lane_git.head_of(cwd) {
    Ok(found) => found,
    Err(_) => { return null },
  }
  let lane = match lane_git.lane_head(cwd, head, base, record.branch) {
    Ok(found) => found,
    Err(_) => { return null },
  }
  Tree(head: head, changed: changed, outside: lane_git.outside(changed, record.writable_paths), on_lane: lane.drift == null,
       commits: lane.commits_since_base)
}

## The bridge-shaped JSON snapshot of one durable session.
export proc snapshot(report: Report) -> Result[Str, Error] {
  let child = report.child
  let base_revision = child.base_revision ?? "unknown"
  var questions: List[Any] = []
  if let asked = report.question { questions += [asked] }
  var entry: Map[Any] = {
    observed_at: records.iso(time.now())?,
    id: report.id,
    admitting_parent: child.parent,
    title: report.title,
    tier: "unknown",
    worktree: report.worktree,
    base_revision: base_revision,
    head: "unknown",
    backend: if report.xd_linked { "xd" } else { "xfx" },
    model: child.model ?? "unknown",
    effort: child.effort ?? "unknown",
    execution_state: report.state,
    attention: report.attention,
    last_assistant_text: if report.text == null { null } else { records.tail(report.text ?? "", snapshots.TEXT_LIMIT) },
    error: report.error,
    usage: report.usage,
    pid: if report.pid == null { "unknown" } else { report.pid },
    last_activity: if report.last_activity == null { "unknown" } else { records.iso(report.last_activity ?? 0)? },
    last_event: report.last_event,
    tool: null,
    pending_questions: questions,
    changed_paths: "unknown",
    out_of_scope_paths: "unknown",
    head_unchanged: "unknown",
    head_on_lane: "unknown",
    commits_since_base: "unknown",
    acceptance_claim: report.claim,
    stopped_on: report.stopped_on,
    stop_condition_valid: report.valid_stop,
    incomplete_reason: report.incomplete,
    continuations: 0,
    attempt_extensions: 0,
    continuation_limit: 2,
    steers: child.steer_count,
    steer_limit: 2,
    pending_steer: null,
    last_steer: null,
    fallback_reason: null,
    fallback_notice: null,
    fallback_detail: child.fallback_detail,
    reason: report.reason,
    owner_id: null,
    owner_generation: null,
    owner_active: "unknown",
  }
  if let tree = read_tree(report) {
    entry["head"] = tree.head
    entry["changed_paths"] = tree.changed
    entry["out_of_scope_paths"] = tree.outside
    entry["head_unchanged"] = tree.head == base_revision
    entry["head_on_lane"] = tree.on_lane
    entry["commits_since_base"] = tree.commits
  }
  entry["xd_lease"] = report.links.lease
  entry["xd_worker"] = report.links.worker
  json.encode(entry, field_order: snapshots.ORDER)
}

## The campaign rows of the XFX child sessions that belong to ROOT.
export proc entries(root: Path, as_json: Bool) -> Result[List[Entry], Error] {
  let known = match xd_records.places_of() {
    Ok(found) => found,
    Err(_) => { return Ok([]) },
  }
  let base = match xd_records.child_store_present(known) {
    Ok(found) => found,
    Err(failure) => { return Err(refused(xd_records.rendered(failure))) },
  }
  guard let store = base else { return Ok([]) }
  let common = root_common(root)?
  let listing = match fs.children(store) {
    Ok(found) => found,
    Err(error) => { return Err(refused(f"XFX child store {store.display()}: {error.message}")) },
  }
  var ids: List[Str] = []
  for row in listing {
    if row.kind != "dir" or !is_id(row.name) { continue }
    if !((store / f"{row.name}/child.json").is_file() ?? false) { continue }
    ids += [row.name]
  }
  var entries: List[Entry] = []
  for id in ids |> sort {
    let record_at = store / f"{id}/child.json"
    let loaded = xd_records.load_child_at(store, id)
    match loaded {
      Ok(record) => {
        if !same_workspace(root, common, record.workspace) { continue }
        let report = build(known, store, id, record, as_json)?
        let missing = fp"{report.worktree}".resolve() is Err(_)
        if missing {
          let why = match lane_git.state_directory(fp"{report.worktree}") {
            Ok(_) => "the recorded worktree is gone",
            Err(failure) => failure.message,
          }
          let unread = snapshots.Unread(id: id, title: report.title, worktree: report.worktree,
                                        backend: if report.xd_linked { "xd" } else { "xfx" }, reason: why)
          let shown = if as_json { snapshots.unread_snapshot(unread, worktree_missing: true)? } else { "" }
          entries += [Entry(id: id, state: "unknown", attention: "unknown", worktree: report.worktree, title: report.title, record: record_at,
                            missing: true, budgets: "", snapshot: shown)]
        } else {
          let shown = if as_json { snapshot(report)? } else { "" }
          entries += [Entry(id: id, state: report.state, attention: report.attention, worktree: report.worktree, title: report.title,
                            record: record_at, missing: false, budgets: budget(record.steer_count), snapshot: shown)]
        }
      }
      Err(failure) => {
        # A damaged record still names its workspace, so it can be attributed to its root like a damaged bridge record.
        let raw = xd_records.raw_child_object(store, id) ?? {}
        let workspace = view.string(raw.get("workspace") ?? null) ?? ""
        if workspace == "" or !same_workspace(root, common, workspace) { continue }
        let title = title_of(view.string(raw.get("prompt") ?? null))
        let worktree = view.string(raw.get("worktree") ?? null) ?? workspace
        let reason = xd_records.rendered(failure)
        let unread = snapshots.Unread(id: id, title: title, worktree: worktree, backend: "xfx", reason: reason)
        let shown = if as_json { snapshots.unread_snapshot(unread)? } else { "" }
        entries += [Entry(id: id, state: "unknown", attention: "unknown", worktree: worktree, title: title, record: record_at,
                          missing: false, budgets: "", snapshot: shown)]
      }
    }
  }
  Ok(entries)
}
