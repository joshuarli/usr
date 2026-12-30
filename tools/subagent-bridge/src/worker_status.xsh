##! Reports how a session stands, and first moves it on: to its next route when its provider is gone, or for another turn when it stopped without cause.

use exhaustion
use host_admission as admission
use session_location
use session_lock
use session_record
use session_settle
use session_snapshot as snapshots
use worker_launch
use worker_record
use worker_report
use worker_routes
use worker_session

# SEEN is what the decision was made on, or null when a new turn has started since.
type Moved = {job: worker_record.Job, seen: snapshots.Observation?, waiting: Str?}

const STOP_LEAD = "CONTINUE THE SAME TASK FROM WHERE THE PREVIOUS TURN ENDED WITHOUT A LISTED STOP CONDITION: "
const STOP_NOTE = "No listed stop condition applies; continue until the acceptance proof holds or a listed stop condition is established"

pure stays(job: worker_record.Job, seen: snapshots.Observation?) -> Moved {
  Moved(job:, seen:, waiting: null)
}

proc move_on(job: worker_record.Job, observation: snapshots.Observation) -> Result[Moved, Error] {
  let session = job.session
  worker_launch.release_leaf(job)?
  let switches = worker_routes.switches()?
  let routes = [target for target in worker_routes.ladder(session.plan, session.target, worker_routes.order()?) if worker_routes.enabled(target, switches)]
  let failure = match worker_routes.admit(job, routes, session.target, snapshots.shown(observation.error), null) {
    Ok(next) => { return Ok(stays(next, null)) }
    Err(problem) => problem
  }
  if failure is admission.AdmissionError.Busy {
    return Ok(Moved(job: worker_record.save(job)?, seen: observation, waiting: f"The fallback waits for room on this host, and the next worker_status starts it: {failure.message}"))
  }
  let settled = if failure is worker_routes.RouteError or worker_launch.nothing_started(failure) { job } else { worker_record.load(job.directory, session.id, session.cwd)? }
  Ok(stays(worker_record.save(worker_record.changed(settled, {fallback_blocked: f"Fallback blocked: {failure.message}"})?)?, observation))
}

proc may_go_on(job: worker_record.Job, observation: snapshots.Observation) -> Result[Bool, Error] {
  let session = job.session
  return Ok(false) when observation.state != "succeeded" or session.continuations >= snapshots.CONTINUATION_LIMIT or observation.questions != []
  let look = snapshots.judge(session, observation, .State)?
  return Ok(false) when look.claim != "not_met" or look.valid_stop or !worker_session.untouched(job)?
  Ok(worker_routes.continuable(session.target, worker_routes.switches()?) and (session.target.executor == .Pi or worker_routes.available(session.target)))
}

proc go_on(job: worker_record.Job) -> Result[worker_record.Job, Error] {
  guard let token = worker_session.native_session(job)? else { return Ok(job) }
  worker_launch.check_again(job, token)?
  match worker_launch.again(job, token, STOP_LEAD, STOP_NOTE, {continuations: job.session.continuations + 1}, null) {
    Ok(next) => Ok(next)
    Err(failure) => if failure is admission.AdmissionError { Ok(job) } else { Err(failure) }
  }
}

proc moved(job: worker_record.Job) -> Result[Moved, Error] {
  let session = job.session
  let observation = worker_session.observe(job)
  if snapshots.cut_off(observation, session.target) and !(session.execution is session_record.Transition(_)) {
    let _ = exhaustion.record(job.directory, session.target, snapshots.shown(observation.error), time.now())?
  }
  if snapshots.can_fall_back(session, observation) {
    return if worker_session.untouched(job)? { move_on(job, observation) } else { Ok(stays(job, observation)) }
  }
  if may_go_on(job, observation)? {
    let next = go_on(job)?
    return Ok(stays(next, null)) when next != job
  }
  if session.fallback_blocked == null or session.target.executor == .Pi { session_settle.release_ended(session, observation.state, job.directory) }
  Ok(stays(job, observation))
}

## Moves a session on where it can, or frees its worktree when it has ended.
export proc advance(place: session_location.Location, id: Str) -> Result[Moved, Error] {
  let held = worker_session.hold(place, id)?
  defer { let _ = session_lock.release(held.lock) }
  moved(held.job)
}

proc look_at(job: worker_record.Job) -> Result[snapshots.Look, Error] {
  snapshots.judge(job.session, worker_session.observe(job), .Full)
}

# The worktree is gone, or another process is steering the session.
proc only_look(place: session_location.Location, id: Str) -> Result[Map[Any], Error] {
  worker_report.status(look_at(worker_record.load(place.state_directory, id, place.worktree)?)?, place.state_directory)
}

## Answers worker_status.
export proc status(given: Str, id: Str) -> Result[Map[Any], Error] {
  let place = session_location.resolve(given, id)?
  if !(fp"{place.worktree}".exists() ?? false) {
    let job = worker_record.load(place.state_directory, id, place.worktree)?
    session_settle.release_ended(job.session, worker_session.observe(job).state, place.state_directory)
    return only_look(place, id)
  }
  let advanced = match advance(place, id) {
    Ok(found) => found
    Err(failure) => { return if failure is worker_session.Refusal.SteerPending { only_look(place, id) } else { Err(failure) } }
  }
  let look = if let seen = advanced.seen { snapshots.judge(advanced.job.session, seen, .Full)? } else { look_at(advanced.job)? }
  # The route that was just started has failed already. The ladder is finite, so this ends.
  if advanced.seen == null and look.state == "failed" and snapshots.can_fall_back(look.session, look.observation) { return status(given, id) }
  worker_report.status(if advanced.waiting == null { look } else { {...look, state: "queued", notice: advanced.waiting} }, place.state_directory)
}
