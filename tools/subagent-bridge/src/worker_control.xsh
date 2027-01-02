##! The commands that act on a stored session: another turn, a note to a running one, an answer, a new owner and an end.

use codex_worker
use fx_run
use fx_worker
use xfx_worker
use host_admission as admission
use json_record as records
use lane_git
use pi_run
use pi_worker
use process_table
use session_location
use session_lock
use session_record
use session_snapshot as snapshots
use worker_launch
use worker_record
use worker_report
use worker_routes
use worker_session
use worktree_lease
use xd_delegation

## Reviewed attempts that a parent adds to a session, with the reason.
export type Extension = {attempts: Int, reason: Str}

const EXTENSION_LIMIT = 2
const END_LIMIT_MS = 2000
const STOP_LIMIT_MS = 15000
const LIMIT_LEAD = "CONTINUE THE SAME TASK FROM WHERE THE TURN LIMIT STOPPED IT: "
const UNFINISHED_LEAD = "CONTINUE THE SAME TASK FROM WHERE THE PREVIOUS TURN ENDED WITHOUT AN ACCEPTANCE LINE: "
const CORRECTION_LEAD = "SAME-SCOPE CORRECTION ONLY: "
const STEER_LEAD = "PARENT STEERING (same scope and write boundaries): "

proc hold(given: Str, id: Str) -> Result[worker_session.Held, Error] {
  worker_session.hold(session_location.resolve_for_change(given, id)?, id)
}

proc require_continuable(job: worker_record.Job) -> Result[Unit, Error] {
  return Ok() when worker_routes.continuable(job.session.target, worker_routes.switches()?)
  Err(worker_session.Refusal.Invalid(f"{worker_routes.name_of(job.session.target)} is disabled in harnesses.json"))
}

proc require_settled(job: worker_record.Job, purpose: Str) -> Result[Unit, Error] {
  if let reason = worker_session.drift(job)? {
    return Err(worker_session.Refusal.OutOfScope(f"Cannot {purpose} changed HEAD or out-of-scope work: {reason}"))
  }
  return Ok() when !(job.session.execution is session_record.Transition(_)) and job.session.fallback_blocked == null
  Err(worker_session.Refusal.Interrupted(f"Worker transition interrupted; inspect the session before you {purpose} it"))
}

pure with_extension(job: worker_record.Job, extension: Extension, at: Str) -> List[Any] {
  let earlier = records.field(job.record, "attempt_extensions").require(List[Any]) ?? []
  earlier + [{added: extension.attempts, reason: extension.reason, at}]
}

## Gives an ended session another turn. A turn that a limit cut short or that ended without an acceptance line goes on for free, twice at most;
## any other turn is a correction and uses an attempt.
export proc resume(given: Str, id: Str, feedback: Str, extension: Extension?, effect: worker_session.Effect?) -> Result[Map[Any], Error] {
  let held = hold(given, id)?
  defer { let _ = session_lock.release(held.lock) }
  let job = held.job
  let session = job.session
  require_continuable(job)?
  let observation = worker_session.observe(job)
  if worker_session.active(observation.state) or observation.state in ["interrupted", "unknown_or_interrupted"] {
    return Err(worker_session.Refusal.AlreadyRunning(f"Worker run not known complete (state {observation.state})"))
  }
  let cut_short = observation.state == "turn_limit"
  let more = session.continuations < snapshots.CONTINUATION_LIMIT
  return Err(worker_session.Refusal.ContinuationLimit("Turn-limit continuation limit reached")) when cut_short and !more
  let free = cut_short or (more and observation.state == "succeeded" and snapshots.unfinished(observation.text))
  let added = extension?.attempts ?? 0
  if !free and session.extensions + added > EXTENSION_LIMIT { return Err(worker_session.Refusal.AttemptLimit("Attempt extension limit reached")) }
  require_settled(job, "resume")?
  let attempts = records.integer(job.record, "attempts") ?? 0
  let allowed = records.integer(records.object(records.field(job.record, "scope")) ?? {}, "attempt_limit") ?? 1
  if !free and attempts >= allowed + session.extensions + added { return Err(worker_session.Refusal.AttemptLimit("Task attempt limit reached")) }
  guard let token = worker_session.native_session(job)? else { return Err(worker_session.Refusal.NoIdentity("No resumable worker session")) }
  worker_launch.check_again(job, token)?
  var members: Map[Any] = if free { {continuations: session.continuations + 1} } else { {attempts: attempts + 1} }
  if !free and extension != null { members["attempt_extensions"] = with_extension(job, extension, records.iso(time.now())?) }
  let lead = if cut_short { LIMIT_LEAD } else if free { UNFINISHED_LEAD } else { CORRECTION_LEAD }
  worker_session.announce(effect)?
  let next = worker_launch.again(job, token, lead, feedback, members, admission.budget_deadline()?)?
  var answer = worker_report.admission(next)?
  if extension != null {
    answer["extension_used"] = !free
    if free { answer["extension_note"] = "Attempt extension was not used because this resume is a free continuation." }
  }
  Ok(answer)
}

pure steer_answer(job: worker_record.Job, status: Str, interrupted: Bool) -> Map[Any] {
  {session_id: job.session.id, backend: session_record.backend(job.session), status, interrupted, steers: job.session.steers, steer_limit: snapshots.STEER_LIMIT}
}

proc signalling(job: worker_record.Job, note: Str, previous_output: Str?) -> Result[worker_record.Job, Error] {
  worktree_lease.ensure(job.directory, job.session.cwd, job.session.id)?
  let pending: Map[Any] = {note, requested_at: records.iso(time.now())?, phase: "signaling", caller_pid: process.current_pid()?, previous_output}
  worker_record.save(worker_record.changed(job, {pending_steer: pending})?)
}

proc steer_pi(job: worker_record.Job, pi_id: Str, note: Str, effect: worker_session.Effect?) -> Result[Map[Any], Error] {
  worker_session.announce(effect)?
  let steering = signalling(job, note, null)?
  let receipt = pi_worker.steer(job.session.cwd, pi_id, job.session.target, note, time.now() + END_LIMIT_MS * 5) ?? { |failure|
    let _ = worker_session.steered(steering, false)
    return Err(failure)
  }
  if receipt.accepted {
    var answer = steer_answer(worker_session.steered(steering, true)?, "steered", false)
    answer["receipt"] = {session_id: pi_id, receipt: receipt.answer}
    return Ok(answer)
  }
  let pending = (steering.session.pending_steer ?? {}).set("request_id", receipt.request_id)
  let waiting = worker_record.save(worker_record.changed(steering, {pending_steer: pending})?)?
  Ok(steer_answer(waiting, "pending", false).set("receipt", {session_id: pi_id, receipt: receipt.answer.set("request_id", receipt.request_id).set("accepted", false)}))
}

proc ask_to_end(job: worker_record.Job, ran: process_table.Run) -> Bool {
  let directory = fp"{job.session.cwd}"
  if job.session.target.executor == .Fx { fx_worker.cancel(ran, directory) } else if job.session.target.executor == .Xfx { xfx_worker.cancel(ran, directory) } else { codex_worker.cancel(ran, directory) }
}

proc ended(job: worker_record.Job, ran: process_table.Run) -> Result[Unit, Error] {
  if !ask_to_end(job, ran) {
    return Err(worker_session.Refusal.NotOwned("Worker run is not owned by this bridge process; refusing to signal an unverified PID"))
  }
  let deadline = time.now() + STOP_LIMIT_MS
  while process_table.alive(ran) {
    if time.now() >= deadline {
      return Err(worker_session.Refusal.AlreadyRunning("Worker process did not terminate after interruption; inspect it before retrying"))
    }
    time.sleep(50ms)
  }
  Ok()
}

# The plan is stored before the launch, so that a crash between them leaves a run that the next command finds.
proc relaunched(job: worker_record.Job, token: Str, note: Str) -> Result[worker_record.Job, Error] {
  let target = job.session.target
  let output = f"{job.directory}/{records.uuid()?}{if target.executor == .Fx { ".fx.json" } else if target.executor == .Xfx { ".xfx.json" } else { ".ndjson" }}"
  let planned = admission.Planned(output:, errors: f"{output}.stderr", started_at: records.iso(time.now())?)
  let pending = (job.session.pending_steer ?? {}).set("phase", "relaunching").set("planned_run", {output, errors: planned.errors, started_at: planned.started_at})
  let ready = worker_record.save(worker_record.changed(job, {pending_steer: pending})?)?
  match worker_launch.turn_again(ready, token, STEER_LEAD, note, planned, null) {
    Ok(next) => worker_record.on_process(ready, target, next)
    Err(failure) => {
      guard let found = worker_session.recovered(records.object(pending["planned_run"]) ?? {}) else { return Err(failure) }
      worker_record.on_process(ready, target, found)
    }
  }
}

# Each try has a plan of its own, because a refused launch leaves the files of the one before.
proc started_with(job: worker_record.Job, ran: process_table.Run, token: Str, note: Str) -> Result[worker_record.Job, Error] {
  ended(job, ran)?
  worker_launch.release_leaf(job)?
  let deadline = admission.budget_deadline()?
  loop {
    match relaunched(job, token, note) {
      Ok(next) => { return Ok(next) }
      Err(failure) => { return Err(failure) when !admission.may_retry(failure, deadline)? }
    }
  }
}

proc steer_process(job: worker_record.Job, ran: process_table.Run, note: Str, effect: worker_session.Effect?) -> Result[Map[Any], Error] {
  guard let token = worker_session.native_session(job)? else {
    return Err(worker_session.Refusal.NoIdentity("Worker session identity is not recorded; steering is unavailable until it is"))
  }
  worker_launch.check_again(job, token)?
  worker_session.announce(effect)?
  let steering = signalling(job, note, ran.output)?
  let next = started_with(steering, ran, token, note) ?? { |failure|
    if let Ok(current) = worker_record.load(job.directory, job.session.id, job.session.cwd) { let _ = worker_session.steered(current, false) }
    return Err(failure)
  }
  Ok(steer_answer(worker_session.steered(next, true)?, "steered", true))
}

## Redirects a running worker. Pi takes the note as it runs; a process is ended and its native session goes on with the note.
export proc steer(given: Str, id: Str, note: Str, effect: worker_session.Effect?) -> Result[Map[Any], Error] {
  let held = hold(given, id)?
  defer { let _ = session_lock.release(held.lock) }
  let job = held.job
  let session = job.session
  require_continuable(job)?
  return Err(worker_session.Refusal.SteerPending("A steer is already pending for this session")) when session.pending_steer != null
  return Err(worker_session.Refusal.SteerLimit("Steer limit reached for this session")) when session.steers >= snapshots.STEER_LIMIT
  require_settled(job, "steer")?
  let observation = worker_session.observe(job)
  if observation.questions != [] {
    let question = observation.questions[0]
    return Err(worker_session.Refusal.Invalid(f"Pi worker is blocked on question {question.id} ({question.reason}): {snapshots.question_text(question)}; answer it with worker_reply {session.cwd} {session.id} {question.id} REPLY_FILE"))
  }
  if !worker_session.active(observation.state) {
    return Err(worker_session.Refusal.NotRunning(f"Worker run is not running (state {observation.state}); use worker_resume for a finished session"))
  }
  match session.execution {
    session_record.PiSession(pi_id) => steer_pi(job, pi_id, note, effect)
    session_record.Process(ran) => steer_process(job, ran, note, effect)
    session_record.Xd(_) => Err(worker_session.Refusal.Invalid("A durable XD task is driven by xd-drive; steering is unavailable"))
    session_record.Transition(_) => Err(worker_session.Refusal.Interrupted("Worker transition interrupted; inspect the session before you steer it"))
  }
}

## Answers a question that a Pi worker waits on.
export proc reply(given: Str, id: Str, question_id: Str, message: Str) -> Result[Map[Any], Error] {
  let held = hold(given, id)?
  defer { let _ = session_lock.release(held.lock) }
  require_continuable(held.job)?
  let pi_id = match held.job.session.execution {
    session_record.PiSession(found) => found
    else => { return Err(worker_session.Refusal.Invalid("Pending questions apply only to Pi execution")) }
  }
  guard let host = pi_run.host(held.job.directory, pi_id) else {
    return Err(worker_session.Refusal.NoIdentity("No native Pi run identity is recorded for this session"))
  }
  let replied_at = pi_run.answer(host, question_id, message, time.now())?
  Ok({session_id: id, backend: "pi", status: "answered", question_id, replied_at})
}

## The owner that started this command, or null outside an MCP server.
export proc current_owner() -> session_record.Owner? {
  let owner_id = (env.get_or("USR_BRIDGE_OWNER_ID", "") ?? "").trim()
  let generation = (env.get_or("USR_BRIDGE_OWNER_GENERATION", "") ?? "").parse_int() ?? 0
  if owner_id == "" or generation <= 0 { null } else { session_record.Owner(id: owner_id, generation:) }
}

## An owner as records and answers hold it.
export pure owner_record(owner: session_record.Owner) -> Map[Any] {
  {owner_id: owner.id, owner_generation: owner.generation}
}

## Gives a session to the owner that asks, once the recorded one is gone.
export proc handoff(given: Str, id: Str) -> Result[Map[Any], Error] {
  let held = hold(given, id)?
  defer { let _ = session_lock.release(held.lock) }
  let job = held.job
  guard let owner = current_owner() else {
    return Err(worker_session.Refusal.Invalid("No current owner identity is available; run worker_handoff through the owning MCP server"))
  }
  let previous = job.session.owner
  let answer: Map[Any] = {session_id: id, changed: previous != owner, owner: owner_record(owner), previous_owner: if previous == null { null } else { owner_record(previous) }}
  return Ok(answer) when previous == owner
  if previous != null and snapshots.owner_active(job.directory, previous) {
    return Err(worker_session.Refusal.Invalid(f"The recorded owner process is still running; stop it before handing off job {id}"))
  }
  let _ = worker_record.save(worker_record.changed(job, {owner: owner_record(owner)})?)?
  Ok(answer.set("verification", if previous == null { "session had no owner" } else { "recorded owner process is gone" }))
}

proc ended_answer(job: worker_record.Job, released: Bool, note: Str) -> Map[Any] {
  {session_id: job.session.id, interrupted: false, released, note}
}

const FX_LEFT = "part of its FX process tree is live or was not confirmed stopped"

proc fx_left(session: session_record.Session) -> Bool {
  match session.execution {
    session_record.Process(ran) => (session.target.executor == session_record.Fx or session.target.executor == session_record.Xfx) and !fx_run.gone(ran)
    else => false
  }
}

proc let_go(job: worker_record.Job, state: Str) -> Result[Map[Any], Error] {
  let session = job.session
  return Ok(ended_answer(job, false, f"The worker ended, but the worktree lease is kept: {FX_LEFT}.")) when fx_left(session)
  let unadmitted = state == "blocked_admission"
  if unadmitted and session.target.executor == .Pi and pi_worker.may_be_live(job.directory, session.cwd)? {
    return Err(worker_session.Refusal.AlreadyRunning("A Pi run is live or was interrupted while launching in this worktree; the lease is retained. Inspect it before cancelling"))
  }
  let _ = worker_record.save(worker_record.changed(job, {cancel_requested: true})?)?
  Ok(ended_answer(job, worktree_lease.release(job.directory, session.cwd, session.id)?, if unadmitted {
    "No worker was admitted; the worktree lease is released and the worktree is left untouched."
  } else if state == "blocked_fallback" {
    "The worker ended and no other route could take the task; the worktree lease is released and the worktree is left untouched."
  } else {
    "Worker already ended at a provider usage limit with partial edits; the worktree lease is released and the edits are left untouched. Preserve the work before dispatching again."
  }))
}

proc settle_unclear(job: worker_record.Job) -> Result[Map[Any], Error] {
  let session = job.session
  let kept = if fx_left(session) {
    FX_LEFT
  } else if lane_git.read(fp"{session.cwd}", ["status", "--porcelain", "--untracked-files=all"])? != "" {
    "the worktree has uncommitted changes; commit or remove them, then cancel again"
  } else {
    ""
  }
  return Ok(ended_answer(job, false, f"The run ended without a result, but the worktree lease is kept: {kept}.")) when kept != ""
  Ok(ended_answer(job, worktree_lease.release(job.directory, session.cwd, session.id)?,
                  "The run ended without a result and no recorded process is live; the worktree is clean and holds no lease for this session."))
}

proc xd_delegate_lane(session: session_record.Session) -> Bool {
  match session.execution {
    session_record.Xd(turn) => xd_delegation.enabled() and turn.lease != null and turn.xd_src != null,
    else => false
  }
}

proc cancel_xd(job: worker_record.Job, effect: worker_session.Effect?) -> Result[Map[Any], Error] {
  let session = job.session
  let turn = match session.execution {
    session_record.Xd(found) => found,
    else => { return Err(worker_session.Refusal.Invalid("The session is not a durable XD lane")) }
  }
  let source = turn.xd_src ?? ""
  if source == "" { return Err(worker_session.Refusal.Invalid("The durable XD lane has no recorded XD source checkout; cancel it in the XD store and reconcile it with xd-drive")) }
  let xd = fp"{source}"
  let environment = match xd_delegation.default_environment(xd, job.directory) {
    Ok(found) => found,
    Err(failure) => { return Err(worker_session.Refusal.Invalid(f"Invalid XD delegation environment: {failure.message}")) }
  }
  let scratch = f"{job.directory.display()}/{session.id}.xd-cancel-{records.uuid()?}"
  let context = xd_delegation.Context(store: fp"{turn.store}", xd: xd, cwd: job.directory, directory: job.directory, scratch: scratch, environment: environment)
  worker_session.announce(effect)?
  let reason = "the bridge cancelled the durable XD lane"
  let cancelled = match xd_delegation.cancel(context, turn.lease ?? "", turn.worker, turn.task, reason, session.cwd, session.id, turn.epoch) {
    Ok(found) => found,
    Err(failure) => { return Err(worker_session.Refusal.Invalid(f"XD cancellation failed: {failure.message}")) }
  }
  let _ = worker_record.save(worker_record.changed(job, {cancel_requested: true})?)
  let note = if let detail = cancelled.note {
    detail
  } else if cancelled.settled {
    f"The XD worker {turn.worker ?? "(not launched)"} was cancelled in the store and its stop compensated; only the matched process identity is signaled."
  } else {
    "The XD worker was marked cancelled in the store; the running owner performs its stop when it releases the store."
  }
  Ok({session_id: session.id, interrupted: cancelled.was_live, note: note})
}

proc stop(job: worker_record.Job, effect: worker_session.Effect?) -> Result[Map[Any], Error] {
  let session = job.session
  if session.execution is session_record.Xd(_) {
    if xd_delegate_lane(session) { return cancel_xd(job, effect) }
    return Err(worker_session.Refusal.Invalid("A durable XD task is driven by xd-drive; cancel it in the XD store (xd.xsh cancel STORE ...) and reconcile it with xd-drive"))
  }
  worker_session.announce(effect)?
  let interrupted = match session.execution {
    session_record.PiSession(pi_id) => pi_worker.cancel(session.cwd, pi_id, session.target)?
    session_record.Process(ran) => {
      let _ = worker_record.save(worker_record.changed(job, {cancel_requested: true})?)?
      let asked = ask_to_end(job, ran)
      if !asked { let _ = worker_record.save(job)? }
      asked
    }
    session_record.Xd(_) => false
    session_record.Transition(_) => false
  }
  Ok({session_id: session.id, interrupted, note: "A run is signaled only while its recorded PID identity still matches; an unverified or reused PID is never signaled."})
}

## Ends a session's worker, or frees the worktree of a session whose worker cannot go on. It never touches the worktree itself.
export proc cancel(given: Str, id: Str) -> Result[Map[Any], Error] {
  let held = hold(given, id)?
  defer { let _ = session_lock.release(held.lock) }
  if xd_delegate_lane(held.job.session) { return cancel_xd(held.job, null) }
  let state = snapshots.judge(held.job.session, worker_session.observe(held.job), .State)?.state
  match state {
    "blocked_admission" | "blocked_partial_work" | "blocked_fallback" => let_go(held.job, state)
    "unknown_or_interrupted" => settle_unclear(held.job)
    else => stop(held.job, null)
  }
}

## Ends a session's worker for its owner, and does nothing to a session that is not running.
export proc interrupt(given: Str, id: Str, effect: worker_session.Effect) -> Result[Map[Any], Error] {
  let held = hold(given, id)?
  defer { let _ = session_lock.release(held.lock) }
  let state = worker_session.observe(held.job).state
  return Err(worker_session.Refusal.NotRunning(f"Worker run is not running (state {state})")) when !worker_session.active(state)
  stop(held.job, effect)
}

const ROLLBACK_LEAD = "ROUTE ROLLBACK CONTINUATION: the previous worker route ended on a settled session. The acknowledged work already in this worktree is kept; continue from it without redoing it. Parent note: "

## Rolls a settled session back to its incumbent FX route with a fresh native session in the same worktree, lease and session record.
export proc rollback(given: Str, id: Str, feedback: Str, effect: worker_session.Effect?) -> Result[Map[Any], Error] {
  let held = hold(given, id)?
  defer { let _ = session_lock.release(held.lock) }
  let job = held.job
  let session = job.session
  let observation = worker_session.observe(job)
  if worker_session.active(observation.state) or observation.state in ["interrupted", "unknown_or_interrupted"] {
    return Err(worker_session.Refusal.AlreadyRunning(f"Worker run not known complete (state {observation.state})"))
  }
  require_settled(job, "rollback")?
  let attempts = records.integer(job.record, "attempts") ?? 0
  let allowed = records.integer(records.object(records.field(job.record, "scope")) ?? {}, "attempt_limit") ?? 1
  if attempts >= allowed + session.extensions { return Err(worker_session.Refusal.AttemptLimit("Task attempt limit reached")) }
  let incumbent = session.plan.fx
  return Err(worker_session.Refusal.Invalid("No incumbent FX route is admitted for this session")) when incumbent == null
  let target = incumbent ?? session.target
  if target == session.target {
    return Err(worker_session.Refusal.Invalid("The session is already on the incumbent FX route; use worker_resume"))
  }
  if !worker_routes.continuable(target, worker_routes.switches()?) {
    return Err(worker_session.Refusal.Invalid(f"The incumbent FX route {worker_routes.name_of(target)} is disabled in harnesses.json"))
  }
  if !fx_worker.available(target) {
    return Err(worker_session.Refusal.Invalid("The incumbent FX worker is unavailable or not pinned"))
  }
  var earlier: List[Any] = []
  let raw_switches = records.field(job.record, "route_switches")
  if raw_switches != null {
    if !(raw_switches is List[Any]) { return Err(worker_session.Refusal.Invalid("Persisted route_switches is malformed; refusing to roll back")) }
    earlier = raw_switches.require(List[Any]) ?? []
  }
  var prior_id = ""
  let prior_execution = records.object(records.field(job.record, "execution")) ?? {}
  let prior_run = records.object(records.field(prior_execution, "run")) ?? {}
  let prior_output = records.text(prior_run, "output") ?? ""
  if prior_output != "" {
    if let Ok(native) = records.read(fp"{prior_output}.native.json") {
      prior_id = records.text(records.object(native) ?? {}, "session_id") ?? ""
    }
  }
  var switches = earlier
  var entry: Map[Any] = {from: session_record.backend(session), to: f"{target.executor}", at: records.iso(time.now())?}
  if prior_id != "" { entry["previous_native"] = prior_id }
  switches += [entry]
  let members: Map[Any] = {attempts: attempts + 1, route_switches: switches}
  worker_session.announce(effect)?
  let next = worker_launch.refresh(job, target, ROLLBACK_LEAD, feedback, members, admission.budget_deadline()?)?
  worker_report.admission(next)
}
