##! What a stored worker session is doing, as inspect, watch and campaign report it.

use capabilities as caps
use codex_run
use fx_run
use exhaustion
use json_record as records
use lane_git
use pi_run
use policy_data as data
use process_table
use session_record
use worker_log
use worker_usage

## The state one listing shares between its sessions: a single process table, and whether a damaged Pi record hides every Pi session.
export type Context = {directory: Path, processes: List[process_table.Row], damaged_pi: Str?}
## What a session's runner shows, before the worktree and the final message are judged.
export type Observation = {
  safe_fallback: Bool, state: Str, text: Str?, error: Any, usage: Map[Any], pid: Int?, last_activity: Int?, last_event: Str,
  tool: process_table.Activity?, questions: List[pi_run.Question],
}
## A worktree against the session's base revision and writable paths.
export type Tree = {head: Str, changed: List[Str], outside: List[Str], on_lane: Bool, commits: Int}
## A worktree a command read, could not read, or had no need to read.
export enum Worktree { Read(Tree), Unreadable(Str), Skipped }
## How much of the worktree a command reports, and so how much Git it needs.
export enum Detail { State, Reason, Full }
## A readable session with its judged state.
export type Look = {
  session: session_record.Session, observation: Observation, worktree: Worktree, state: Str, attention: Str, notice: Str?, claim: Str,
  stopped_on: Str?, valid_stop: Bool, reason: Str?,
}
## A session record that cannot be trusted, with what it still says about itself.
export type Unread = {id: Str, title: Str, worktree: Str, backend: Str, reason: Str}
## A stored session record.
export enum Stored { Readable(session_record.Session), Damaged(Unread) }

const QUOTA = rx"(?i)\b(402|429|token_pass_(?:quota|limit|credits?)_exceeded|rate[ -]?limit(ed)?|quota|usage[ -]?limit|allowance exhausted|insufficient credits|credits? exhausted|no credits remaining|resource_exhausted|too many requests)\b"
const UNAVAILABLE = rx"(?i)\b(model (?:is |was )?(?:unavailable|not available|not found|unsupported)|unknown model|unsupported model|no such model|model does not exist|provider unavailable|provider not found|not logged in|not authenticated|authentication required|missing credentials|flagged for possible cybersecurity risk|exited (?:with status -?\d+|on SIG[A-Z0-9]+) without a terminal event)\b"
const STOPPED_ON = rx"(?i)^STOPPED_ON:\s*(.+)$"
const EMPHASIS = rx"[`*]"
const SPACES = rx"\s+"
## The most characters a snapshot keeps from the end of an assistant text.
export const TEXT_LIMIT = 5000
const PI_LOG_TAIL = 500
const EVENT_LOG_TAIL = 65536
const EVENT_LINES = 50
const EVENT_TEXT = 160
## How often a parent may steer one session.
export const STEER_LIMIT = 2
## How often a session may go on, for free, after a turn that ended too early.
export const CONTINUATION_LIMIT = 2
## The notice for a turn that ended without a listed stop condition.
export const INVALID_STOP = "stopped without a listed stop condition"
const UNKNOWN = "unknown"
## The field order of one session snapshot.
export const ORDER = [
  "observed_at", "id", "admitting_parent", "title", "tier", "worktree", "base_revision", "head", "backend", "model", "effort", "execution_state",
  "attention", "last_assistant_text", "error", "usage", "pid", "last_activity", "last_event", "tool", "pending_questions", "changed_paths",
  "out_of_scope_paths", "head_unchanged", "head_on_lane", "commits_since_base", "acceptance_claim", "stopped_on", "stop_condition_valid",
  "incomplete_reason", "continuations", "attempt_extensions", "continuation_limit", "steers", "steer_limit", "pending_steer", "last_steer",
  "fallback_reason", "fallback_notice", "fallback_detail", "reason", "owner_id", "owner_generation", "owner_active", "worktree_missing",
]

## Reads the state shared by every session of a listing.
export proc context(directory: Path, processes: List[process_table.Row]) -> Context {
  Context(directory:, processes:, damaged_pi: pi_run.damage(directory))
}

## Lowers this process to background priority, so that inspection never competes with the workers it looks at.
export proc yield_to_workers() {
  let _ = process.nice(19) ?? 0
  let _ = process.set_io_priority(0, "idle") ?? { |_| () }
}

## Reads one session record; a record that cannot be used stays in the listing with the reason.
export proc load(directory: Path, id: Str) -> Stored {
  let location = directory / f"{id}.json"
  let value = match records.read(location) {
    Ok(decoded) => decoded
    Err(records.FileError.Missing {..}) => { return Damaged(unread(id, null, f"no session record at {location}")) }
    Err(failure) => { return Damaged(unread(id, null, f"unreadable session record at {location}: {failure.message}")) }
  }
  match session_record.decode(value, id) {
    Ok(session) => Readable(session)
    Err(failure) => Damaged(unread(id, value, failure.message))
  }
}

pure unread(id: Str, value: Any, reason: Str) -> Unread {
  let record = records.object(value) ?? {}
  Unread(id:, title: known(record, "title"), worktree: known(record, "cwd"), backend: known(record, "backend"), reason:)
}

pure known(record: Map[Any], name: Str) -> Str {
  let value = records.text(record, name) ?? ""
  if value == "" { UNKNOWN } else { value }
}

## What a state asks of the parent.
export pure attention_of(state: Str) -> Str {
  match state {
    "running" | "queued" | "idle_or_queued" => "active"
    "waiting" => "needs_attention"
    "succeeded" | "incomplete" | "failed" | "turn_limit" | "cancelled" | "canceled" | "timed_out" => "finished"
    "interrupted" | "unknown_or_interrupted" => "gone"
    "blocked_partial_work" | "blocked_admission" | "blocked_transition" | "blocked_fallback" => "needs_attention"
    else => UNKNOWN
  }
}

proc last_activity(files: List[Str?], record: Path) -> Int? {
  var latest: Int? = null
  for name in files {
    let modified = if name == null or name == "" { null } else { worker_log.modified(fp"{name}") }
    latest = if modified != null and modified > (latest ?? -1) { modified } else { latest }
  }
  if latest == null { worker_log.modified(record) } else { latest }
}

pure tool_event(line: Str) -> Str? {
  return null when "tool_queued" not in line
  let record = records.object(json.decode(line) ?? null) ?? {}
  let event = records.object(records.field(record, "event")) ?? {}
  return null when records.field(record, "type") != "event" or records.field(event, "type") != "tool_queued"
  let input = records.object(records.field(event, "input")) ?? {}
  let detail = if records.field(input, "description") != null { input["description"] } else { records.field(input, "command") }
  f"{shown(records.field(event, "toolName"))}: {records.head(shown(detail), EVENT_TEXT)}"
}

proc last_tool_event(output: Str) -> Str {
  let lines = [line for line in worker_log.tail(fp"{output}", EVENT_LOG_TAIL).split("\n") if line != ""][-EVENT_LINES..]
  for index in range(lines.len()) {
    let event = tool_event(lines[lines.len() - 1 - index])
    if event != null { return event }
  }
  ""
}

## A value of a record as a person reads it: text as it is, nothing for null, and JSON for the rest.
export pure shown(value: Any) -> Str {
  if value == null { "" } else if value is Str { value } else { json.encode(value) ?? "" }
}

proc withheld(state: Str, error: Str, record: Path) -> Observation {
  Observation(safe_fallback: false, state:, text: null, error:, usage: worker_usage.usage(null, null, time.now()), pid: null, last_activity: worker_log.modified(record),
              last_event: "", tool: null, questions: [])
}

proc observe_pi(session: session_record.Session, id: Str, record: Path, context: Context) -> Result[Observation, Error] {
  let status = pi_run.status(session.cwd, id, session.target, context.damaged_pi)?
  let host = pi_run.host(context.directory, id) ?? pi_run.Host(pid: null, output: null, errors: null, started_at: null)
  Ok(Observation(
    safe_fallback: status.safe_fallback, state: status.state, text: status.text, error: status.error, usage: worker_usage.usage(status.usage, host.started_at, time.now()), pid: host.pid,
    last_activity: last_activity([host.output, host.errors], record),
    last_event: if host.errors == null { "" } else { worker_log.tail(fp"{host.errors ?? ""}", PI_LOG_TAIL).trim_end() },
    tool: process_table.activity(context.processes, host.pid), questions: pi_run.questions(host, time.now())?,
  ))
}

proc observe_process(session: session_record.Session, ran: process_table.Run, record: Path, context: Context) -> Observation {
  let outcome = if session.target.executor == session_record.Fx or session.target.executor == session_record.Xfx { fx_run.outcome(ran, session.target) } else { codex_run.outcome(ran) }
  let cancelled = session.cancel_requested and outcome.state in ["failed", "interrupted"]
  let error: Any = if cancelled {
    null
  } else if outcome.state == "interrupted" {
    "Worker process is gone or its recorded PID identity changed; the run is terminal and cannot be replayed"
  } else if outcome.state == "failed" {
    outcome.error
  } else {
    null
  }
  Observation(
    safe_fallback: false, state: if cancelled { "cancelled" } else { outcome.state }, text: outcome.text, error:,
    usage: worker_usage.usage(outcome.usage, ran.started_at, time.now()), pid: ran.pid, last_activity: last_activity([ran.output, ran.errors], record),
    last_event: last_tool_event(ran.output), tool: process_table.activity(context.processes, ran.pid), questions: [],
  )
}

pure xd_verdict_state(verdict: Str?) -> Str {
  match verdict ?? "" {
    "completed" => "succeeded"
    "cancelled" => "cancelled"
    else => "failed"
  }
}

## Whether the recorded XD owner process is still the same live process.
export proc xd_owner_alive(turn: session_record.XdTurn) -> Bool {
  guard let pid = turn.owner_pid else { return false }
  return false when pid <= 0 or !process_table.exists(pid)
  return true when turn.owner_start == null
  process_table.start_time(pid) == turn.owner_start
}

proc xd_report(turn: session_record.XdTurn) -> Map[Any]? {
  return null when turn.status == "running" or turn.status == "failed"
  let value = records.read(fp"{turn.report}") ?? { |_| return null }
  records.object(value)
}

proc observe_xd(session: session_record.Session, turn: session_record.XdTurn, record: Path, context: Context) -> Observation {
  let report = xd_report(turn) ?? {}
  let outcome = records.object(records.field(report, "outcome")) ?? {}
  let text_value = records.text(outcome, "text")
  let stop = records.text(outcome, "stop") ?? ""
  let pid = if turn.status == "running" { turn.owner_pid } else { null }
  let usage = worker_usage.usage(null, null, time.now())
  let activity = last_activity([turn.report], record)
  if turn.status == "running" {
    return if xd_owner_alive(turn) {
      Observation(safe_fallback: false, state: "running", text: null, error: null, usage:, pid:, last_activity: activity, last_event: "",
                  tool: process_table.activity(context.processes, pid), questions: [])
    } else {
      Observation(safe_fallback: false, state: "unknown_or_interrupted", text: null,
                  error: "The XD owner process is gone or its recorded identity changed; the durable task remains in the store and xd-drive can reconcile it",
                  usage:, pid:, last_activity: activity, last_event: "", tool: null, questions: [])
    }
  }
  if turn.status == "done" {
    let state = xd_verdict_state(turn.verdict)
    let error: Any = if state == "failed" {
      if stop == "" { "The XFX turn failed" } else { f"The XFX turn stopped: {stop}" }
    } else { null }
    let text: Str? = if state == "succeeded" { text_value } else { null }
    return Observation(safe_fallback: false, state:, text:, error:, usage:, pid: null, last_activity: activity, last_event: stop, tool: null, questions: [])
  }
  if turn.status == "crashed" {
    let point = turn.point ?? ""
    return Observation(safe_fallback: false, state: "interrupted", text: null, error: null, usage:, pid: null, last_activity: activity,
                       last_event: if point == "" { "crashed" } else { f"crashed at {point}" }, tool: null, questions: [])
  }
  if turn.status == "idle" {
    let reason = if turn.due != null { f"waiting for a signal or deadline at {turn.due ?? 0}" } else { "waiting for an operator signal or resolve" }
    return Observation(safe_fallback: false, state: "waiting", text: null, error: reason, usage:, pid: null, last_activity: activity, last_event: "idle", tool: null, questions: [])
  }
  Observation(safe_fallback: false, state: "failed", text: null, error: turn.error ?? "The XD owner failed", usage:, pid: null, last_activity: activity, last_event: "",
              tool: null, questions: [])
}

## What the session's runner shows now.
export proc observe(session: session_record.Session, context: Context) -> Observation {
  let record = context.directory / f"{session.id}.json"
  match session.execution {
    session_record.Process(ran) => observe_process(session, ran, record, context)
    session_record.PiSession(id) => observe_pi(session, id, record, context) ?? { |failure| return withheld(UNKNOWN, failure.message, record) }
    session_record.Xd(turn) => observe_xd(session, turn, record, context)
    session_record.Transition(_) => if session.target.executor == .Pi {
      withheld("blocked_admission", "Pi admission interrupted or uncertain; inspect this session before recovery", record)
    } else {
      withheld("blocked_transition", f"{session.target.executor} transition interrupted; inspect persisted state and worktree before recovery", record)
    }
  }
}

## Whether a session's error says that its provider has cut it off.
export pure cut_off(observation: Observation, target: session_record.Target) -> Bool {
  QUOTA.matches(shown(observation.error)) or exhaustion.go_entitlement_error(target.provider, shown(observation.error))
}

## Whether a run ended for want of its provider, so that another route may take over as long as the worktree is untouched.
export pure can_fall_back(session: session_record.Session, observation: Observation) -> Bool {
  return false when session.execution is session_record.Xd(_)
  if session.plan.directApi != null {
    if session.cancel_requested or session.attempts != 1 or session.steers > 0 or session.continuations > 0 { return false }
    if session_record.direct(session.target) {
      return observation.state == "failed" and session.fallback_blocked == null and observation.safe_fallback
    }
  }
  let error = shown(observation.error)
  let laddered = (session.plan.kind == "pi-only" and session.plan.directApi != null and session.target.provider != "openrouter") or session.plan.kind in ["fx-fallback", "xfx-fallback"] or (session.plan.kind == "codex-last" and (session.target.executor != .Fx or session.plan.fx != null))
  laddered and session.fallback_blocked == null and observation.state == "failed" and (cut_off(observation, session.target) or UNAVAILABLE.matches(error))
}

pure plain(line: Str) -> Str {
  EMPHASIS.replace(line, with: "").trim()
}

pure claim_of(text: Str) -> Str {
  match plain(text.trim_end().split("\n")[-1]).lower() {
    "acceptance: met" => "met"
    "acceptance: not met" => "not_met"
    else => "missing"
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

pure continued_on(target: session_record.Target) -> Str {
  match target.executor {
    session_record.Codex => "Codex"
    session_record.Fx => "FX"
    session_record.Xfx => "XFX"
    session_record.Pi => f"{provider_label(target)} via the Pi SDK"
  }
}

pure provider_label(target: session_record.Target) -> Str {
  let provider = target.provider ?? ""
  for id in data.HARNESSES { return caps.harness_label(id) when f"{id}" == provider }
  provider
}

## What a parent should know about a session in STATE that has changed its route, or null.
export pure inherited_notice(session: session_record.Session, state: Str) -> Str? {
  let reason = session.fallback_reason ?? ""
  return null when reason == ""
  return "Provider transition blocked; inspect the owned session before retrying." when state.starts_with("blocked")
  let on_pi = session.target.executor == .Pi
  if on_pi and state == "timed_out" {
    return "The Pi run reached its pinned run deadline and was stopped; the worktree may hold partial work and the bridge will not re-dispatch automatically. Inspect changed_paths, then resume with worker_resume (same scope) or preserve the work before dispatching again."
  }
  if on_pi and state in ["failed", "interrupted", "cancelled", "canceled"] {
    return f"The task was admitted to the pinned {provider_label(session.target)} fallback after earlier approved lanes failed or were unavailable, but that Pi run ended in {state} (see error; it may have left partial edits). The worktree is retained and the lease is released. No automatic retry will occur: a fresh dispatch re-admits with the best available lane, and a provider usage-limit error (for example 429) means every pinned lane is exhausted — per the orchestrate quota-fallback rule, delegate to the harness's native subagents instead of restarting the bridge."
  }
  f"{reason} Automatic fallback is expected and needs no parent action. The worktree was verified untouched before switching, so no work was lost or replayed. The task continues on {continued_on(session.target)} with the same scope and approved tier pins; verify it normally with worker_status. Do not retry and do not start a duplicate worker."
}

proc read_tree(session: session_record.Session) -> Result[Worktree, Error] {
  let cwd = fp"{session.cwd}"
  let base = session.scope.base_revision
  let changed = lane_git.changes(cwd, base) ?? { |failure| return Ok(Unreadable(failure.message)) }
  let head = lane_git.head_of(cwd) ?? { |failure| return Ok(Unreadable(failure.message)) }
  let lane = lane_git.lane_head(cwd, head, base, if session.tier == "scout" { null } else { session.lane_branch })?
  Ok(Read(Tree(head:, changed:, outside: lane_git.outside(changed, session.scope.writable_paths), on_lane: lane.drift == null, commits: lane.commits_since_base)))
}

## Whether a turn ended without saying whether its acceptance proof holds and without naming a stop condition.
export pure unfinished(text: Str?) -> Bool {
  let end = records.tail(text ?? "", TEXT_LIMIT)
  claim_of(end) == "missing" and !(end.split("\n") |> any { |line| plain(line).lower().starts_with("stopped_on:") })
}

pure untouched(worktree: Worktree, base: Str) -> Bool {
  match worktree {
    Read(tree) => tree.head == base and tree.changed == []
    else => true
  }
}

## One line naming a pending worker question.
export pure question_notice(question: pi_run.Question) -> Str {
  f"Worker question {question.id} ({question.reason}): {question_text(question)}"
}

## The start of a question on one line.
export pure question_text(question: pi_run.Question) -> Str {
  records.head(SPACES.replace(question.body.trim(), with: " "), 400)
}

pure reason_of(observation: Observation, worktree: Worktree, notice: Str?) -> Str? {
  return question_notice(observation.questions[0]) when observation.questions != []
  match worktree {
    Unreadable(reason) => { return reason }
    else => ()
  }
  return notice when notice == INVALID_STOP
  return null when observation.state != UNKNOWN
  let error = shown(observation.error)
  if error == "" { "execution state is unknown" } else { error }
}

## What a turn's text says about its acceptance proof and stop condition.
export type Acceptance = {claim: Str, stopped_on: Str?, valid_stop: Bool}

## Reads the acceptance claim and stop condition from the end of a turn's text.
export pure acceptance(text: Str, stop_on: Str) -> Acceptance {
  let bounded = records.tail(text, TEXT_LIMIT)
  let claim = claim_of(bounded)
  let stopped_on = stop_named(bounded)
  Acceptance(claim:, stopped_on:, valid_stop: stopped_on != null and folded(stopped_on ?? "") in folded(stop_on))
}

## Judges an observed session, reading its worktree only when the detail or the state calls for it.
export proc judge(session: session_record.Session, observation: Observation, detail: Detail) -> Result[Look, Error] {
  let undecided = attention_of(observation.state) in ["needs_attention", UNKNOWN]
  let stopped = can_fall_back(session, observation)
  let worktree = if detail == Full or stopped or (detail == Reason and undecided) { read_tree(session)? } else { Skipped }
  let text = records.tail(observation.text ?? "", TEXT_LIMIT)
  let accepted = acceptance(text, session.scope.stop_on)
  let claim = accepted.claim
  let stopped_on = accepted.stopped_on
  let valid_stop = accepted.valid_stop
  let on_process = match session.execution {
    session_record.Process(_) => true
    else => false
  }
  let blocked = session.fallback_blocked ?? ""
  let settled = if on_process and blocked != "" {
    "blocked_fallback"
  } else if stopped and !untouched(worktree, session.scope.base_revision) {
    "blocked_partial_work"
  } else {
    observation.state
  }
  let invalid_stop = attention_of(settled) == "finished" and claim == "not_met" and !valid_stop
  let state = if invalid_stop { "incomplete" } else { settled }
  let notice = if invalid_stop {
    INVALID_STOP
  } else if settled == "blocked_fallback" {
    blocked
  } else if settled == "blocked_partial_work" {
    "The primary runner hit a provider usage limit, but the worktree already has edits, so no automatic switch happened. Inspect the worktree and decide manually; do not start a duplicate worker."
  } else if settled == "failed" and blocked != "" {
    blocked
  } else {
    inherited_notice(session, settled)
  }
  Ok(Look(session:, observation:, worktree:, state:, attention: if observation.questions == [] { attention_of(state) } else { "needs_attention" },
          notice:, claim:, stopped_on:, valid_stop:, reason: reason_of(observation, worktree, notice)))
}

## Why a session is incomplete, or null.
export pure incomplete_reason_of(state: Str, claim: Str, valid_stop: Bool, text: Str?) -> Str? {
  return null when state != "incomplete" and (state != "succeeded" or claim == "met")
  if claim == "missing" {
    let end = records.head(records.tail(text ?? "", TEXT_LIMIT).trim(), 200)
    return f"turn ended without an acceptance line; last assistant text: {if end == "" { "(none)" } else { end }}"
  }
  if claim == "not_met" and !valid_stop { INVALID_STOP } else { null }
}

## Why a session is incomplete, or null.
export pure incomplete_reason(look: Look) -> Str? {
  incomplete_reason_of(look.state, look.claim, look.valid_stop, look.observation.text)
}

## Whether the process that owns a session still runs.
export proc owner_active(directory: Path, owner: session_record.Owner) -> Bool {
  let record = records.object(records.read(directory / "owner" / f"{owner.id}.json") ?? null) ?? {}
  let pid = records.integer(record, "pid") ?? 0
  return false when records.field(record, "owner_id") != owner.id or records.integer(record, "owner_generation") == null or pid <= 0
  let started = records.text(record, "proc_start")
  process_table.exists(pid) and (started == null or started == process_table.start_time(pid))
}

pure or_unknown(value: Any) -> Any {
  if value == null { UNKNOWN } else { value }
}

## A session's model as reports name it.
export pure model_of(target: session_record.Target) -> Any {
  if target.executor == .Pi { session_record.pi_model(target) } else { target.model }
}

## The snapshot of a session as one JSON object.
export proc snapshot(look: Look, directory: Path) -> Result[Str, Error] {
  let session = look.session
  let observation = look.observation
  let tree: Tree? = match look.worktree {
    Read(tree) => tree
    else => null
  }
  var entry: Map[Any] = {
    observed_at: records.iso(time.now())?, id: session.id, admitting_parent: or_unknown(session.admitting_parent), title: session.title,
    tier: session.tier, worktree: session.cwd, base_revision: session.scope.base_revision, head: UNKNOWN, backend: session_record.backend(session),
    model: model_of(session.target), effort: session.target.effort, execution_state: look.state, attention: look.attention,
    last_assistant_text: if observation.text == null { null } else { records.tail(observation.text ?? "", TEXT_LIMIT) }, error: observation.error,
    usage: observation.usage, pid: or_unknown(observation.pid),
    last_activity: if observation.last_activity == null { UNKNOWN } else { records.iso(observation.last_activity ?? 0)? },
    last_event: observation.last_event, tool: observation.tool, pending_questions: observation.questions, changed_paths: UNKNOWN,
    out_of_scope_paths: UNKNOWN, head_unchanged: UNKNOWN, head_on_lane: UNKNOWN, commits_since_base: UNKNOWN, acceptance_claim: look.claim,
    stopped_on: look.stopped_on, stop_condition_valid: look.valid_stop, incomplete_reason: incomplete_reason(look), continuations: session.continuations,
    attempt_extensions: session.extensions, continuation_limit: CONTINUATION_LIMIT, steers: session.steers, steer_limit: STEER_LIMIT,
    pending_steer: session.pending_steer, last_steer: session.last_steer, fallback_reason: session.fallback_reason, fallback_notice: look.notice,
    fallback_detail: session.fallback_detail, reason: look.reason, owner_id: null, owner_generation: null, owner_active: UNKNOWN,
  }
  if tree != null {
    entry["head"] = tree.head
    entry["changed_paths"] = tree.changed
    entry["out_of_scope_paths"] = tree.outside
    entry["head_unchanged"] = tree.head == session.scope.base_revision
    entry["head_on_lane"] = tree.on_lane
    entry["commits_since_base"] = tree.commits
  }
  let owner = session.owner
  if owner != null {
    entry["owner_id"] = owner.id
    entry["owner_generation"] = owner.generation
    entry["owner_active"] = owner_active(directory, owner)
  }
  json.encode(entry, field_order: ORDER)
}

## The snapshot of a session whose record or worktree is gone or damaged; everything it cannot show is unknown.
export proc unread_snapshot(unread: Unread, worktree_missing: Bool = false) -> Result[Str, Error] {
  var entry: Map[Any] = {[name]: UNKNOWN for name in ORDER if name != "worktree_missing"}
  for name in ["tool", "incomplete_reason", "pending_steer", "last_steer", "owner_id", "owner_generation"] { entry[name] = null }
  entry["observed_at"] = records.iso(time.now())?
  entry["id"] = unread.id
  entry["title"] = unread.title
  entry["worktree"] = unread.worktree
  entry["backend"] = unread.backend
  entry["error"] = unread.reason
  entry["reason"] = unread.reason
  entry["pending_questions"] = []
  entry["continuation_limit"] = CONTINUATION_LIMIT
  entry["steer_limit"] = STEER_LIMIT
  if worktree_missing { entry["worktree_missing"] = true }
  json.encode(entry, field_order: ORDER)
}
