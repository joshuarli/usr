##! Opens a stored session for one command at a time, and holds what every command on a session shares.

use codex_run
use fx_run
use json_record as records
use lane_git
use process_table
use session_location
use session_lock
use session_record
use session_snapshot as snapshots
use pi_worker
use worker_record

## Why a command on a session was refused.
export error Refusal = NotRunning | AlreadyRunning | SteerLimit | ContinuationLimit | AttemptLimit | OutOfScope | Interrupted | NoIdentity | NotOwned | InUse | SteerPending | Invalid
## The journal entry that an owner's command writes just before its effect.
export type Effect = {journal: Path, entry: Map[Any]}
## A session that this process has locked.
export type Held = {lock: session_lock.Held, job: worker_record.Job}

const BLOCKING = ["running", "queued"]

## Journals an owner's command. A parent's command has no journal.
export proc announce(effect: Effect?) -> Result[Unit, Error] {
  if effect != null { records.append(effect.journal, effect.entry.set("recorded_at", records.iso(time.now())?))? }
  Ok()
}

## What the session's runner shows now.
export proc observe(job: worker_record.Job) -> snapshots.Observation {
  snapshots.observe(job.session, snapshots.context(job.directory, process_table.rows()))
}

## Whether a state is that of a run that has not ended.
export pure active(state: Str) -> Bool {
  state in BLOCKING
}

## Whether the worktree is as the session found it.
export proc untouched(job: worker_record.Job) -> Result[Bool, Error] {
  let cwd = fp"{job.session.cwd}"
  let base = job.session.scope.base_revision
  Ok(lane_git.head_of(cwd)? == base and lane_git.changes(cwd, base)? == [])
}

## How the worktree left the session's lane or writable paths, or null when it did not.
export proc drift(job: worker_record.Job) -> Result[Str?, Error] {
  let session = job.session
  let cwd = fp"{session.cwd}"
  let base = session.scope.base_revision
  let lane = lane_git.lane_head(cwd, lane_git.head_of(cwd)?, base, if session.tier == "scout" { null } else { session.lane_branch })?
  let strayed = lane_git.outside(lane_git.changes(cwd, base)?, session.scope.writable_paths)
  var details: List[Str] = []
  if let reason = lane.drift { details += [reason] }
  if strayed != [] { details += [f"out-of-scope: {strayed[..5].join(", ")}{if strayed.len() > 5 { f" (+{strayed.len() - 5} more)" } else { "" }}"] }
  Ok(if details == [] { null } else { details.join("; ") })
}

## What a later turn needs to go on in the worker's own session, or null while the run has named none.
export proc native_session(job: worker_record.Job) -> Result[Str?, Error] {
  match job.session.execution {
    session_record.PiSession(id) => Ok(id)
    session_record.Process(ran) => if job.session.target.executor == session_record.Fx or job.session.target.executor == session_record.Xfx { fx_run.continuation(ran, job.session.target) } else { Ok(codex_run.thread(ran)) }
    session_record.Transition(_) => Ok(null)
    session_record.Xd(_) => Ok(null)
  }
}

## Closes the pending steer of a session. Only one that reached the worker counts against the limit.
export proc steered(job: worker_record.Job, reached: Bool) -> Result[worker_record.Job, Error] {
  guard let pending = job.session.pending_steer else { return Ok(job) }
  let last: Map[Any] = {
    note: pending["note"], requested_at: pending["requested_at"], outcome: if reached { "completed" } else { "failed" }, at: records.iso(time.now())?,
  }
  let members: Map[Any] = {pending_steer: null, last_steer: last}
  worker_record.save(worker_record.changed(job, if reached { members.set("steers", job.session.steers + 1) } else { members })?)
}

proc recorded_pid(output: Str) -> Int {
  let marker = f"bridge-launch {output}.pid "
  let written = (records.read_file(fp"{output}.pid") ?? "").trim().parse_int() ?? 0
  return written when written > 0
  for row in process_table.rows() { return row.pid when marker in row.command }
  0
}

## The run that a relaunch planned before it was cut off, or null when it never came to be.
export proc recovered(planned: Map[Any]) -> process_table.Run? {
  let output = records.text(planned, "output") ?? ""
  let pid = recorded_pid(output)
  return null when pid <= 0
  let wrote = ((fs.stat(fp"{output}") ?? { |_| return null }).size) > 0
  return null when !process_table.exists(pid) and !wrote
  process_table.Run(pid:, output:, errors: records.text(planned, "errors") ?? "", started_at: records.text(planned, "started_at") ?? "",
                    proc_start: process_table.start_time(pid))
}

proc settled_pi_steer(job: worker_record.Job, pi_id: Str, pending: Map[Any]) -> Result[worker_record.Job, Error] {
  guard let request = records.text(pending, "request_id") else { return steered(job, false) }
  if let taken = pi_worker.steer_receipt(job.directory, pi_id, request) { return steered(job, taken) }
  if active(observe(job).state) { Ok(job) } else { steered(job, false) }
}

# Whoever steers a session holds its lock, so a pending steer seen under the lock was cut off, or waits for the answer of a Pi worker.
proc settled_steer(job: worker_record.Job) -> Result[worker_record.Job, Error] {
  guard let pending = job.session.pending_steer else { return Ok(job) }
  match job.session.execution {
    session_record.PiSession(id) => settled_pi_steer(job, id, pending)
    session_record.Transition(_) => steered(job, false)
    session_record.Xd(_) => steered(job, false)
    session_record.Process(ran) => {
      let previous = records.text(pending, "previous_output")
      return steered(job, true) when previous != null and ran.output != previous
      let found = if let planned = records.object(records.field(pending, "planned_run")) { recovered(planned) } else { null }
      if found == null { steered(job, false) } else { steered(worker_record.on_process(job, job.session.target, found)?, true) }
    }
  }
}

proc lock_refusal(place: session_location.Location, id: Str, failure: Error) -> Error {
  return failure when !(failure is session_lock.LockError)
  if failure is session_lock.LockError.Unverified {
    return Refusal.InUse(f"Worker session lock has no recorded holder; remove {place.state_directory / id}.json.lock once no bridge process is running")
  }
  let steering = match worker_record.load(place.state_directory, id, place.worktree) {
    Ok(job) => job.session.pending_steer != null
    Err(_) => false
  }
  if steering {
    Refusal.SteerPending("A steer is already pending for this session")
  } else {
    Refusal.InUse("Worker session transition in progress or interrupted; inspect and retry safely")
  }
}

## Locks a session and reads it. The caller gives the lock back.
export proc hold(place: session_location.Location, id: Str) -> Result[Held, Error] {
  let lock = session_lock.acquire(place.state_directory / f"{id}.json.lock") ?? { |failure| return Err(lock_refusal(place, id, failure)) }
  errdefer { let _ = session_lock.release(lock) }
  Ok(Held(lock:, job: settled_steer(worker_record.load(place.state_directory, id, place.worktree)?)?))
}
