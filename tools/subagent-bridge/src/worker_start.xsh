##! Admits a new worker session, and tells which routes could take one.

use host_admission as admission
use json_record as records
use lane_git
use policy_data as data
use session_location
use session_record
use worker_control
use worker_launch
use worker_record
use worker_report
use worker_routes
use worker_status
use worktree_lease

## Why no session was admitted.
export error StartError = Refused | Uncertain

const PARENT = "USR_BRIDGE_PARENT_ID"
const NO_ROUTE = "No enabled routes for this tier in harnesses.json"

pure refused(message: Str) -> Error {
  StartError.Refused(message)
}

## The routes that the switches let a new session of a tier take, in order.
export pure routes_of(tier: Str, switches: List[data.SwitchState], order: List[data.RouteId]) -> Result[List[session_record.Target], Error] {
  let plan = session_record.plan_of(worker_routes.plan(tier, switches)?)?
  Ok([target for target in worker_routes.ladder(plan, null, order) if worker_routes.enabled(target, switches)])
}

proc lane_report(directory: Path, target: session_record.Target, served: List[Str]) -> Result[Map[Any], Error] {
  let pins = worker_record.selection(target)
  var lane: Map[Any] = if target.executor == .Pi { {backend: "pi", model: pins} } else { pins.set("backend", f"{target.executor}") }
  let limit = worker_routes.limited(directory, target)?
  if target.executor == .Pi and target.provider == "openrouter" {
    lane["issue"] = "Terminal OpenRouter route: admitted only after every included route, and only when the ZDR/budget preflight passes at admission"
  } else if limit != null {
    lane["issue"] = limit
  }
  lane["available"] = "issue" not in lane and worker_routes.serves(served, target)
  Ok(lane)
}

pure first_of(targets: List[session_record.Target], lanes: List[Map[Any]], wanted: Str) -> Map[Any]? {
  for index in range(targets.len()) {
    let target = targets[index]
    let kind = if session_record.direct(target) { "direct_api" } else if target.executor == .Pi and target.provider == "openrouter" { "terminal" } else if target.executor == .Fx and target.provider == "gateway" { "fx_gateway" } else { f"{target.executor}" }
    return lanes[index] when kind == wanted
  }
  null
}

## Answers worker_model_check for a tier: its enabled routes in order, and which could take a worker now.
export proc model_check(cwd: Str, tier: Str) -> Result[Map[Any], Error] {
  let directory = lane_git.state_directory(path.absolute(fp"{cwd}")?) ?? { |_| return Err(refused(f"not a Git worktree: {cwd}")) }
  let targets = routes_of(tier, worker_routes.switches()?, worker_routes.order()?)?
  let served = worker_routes.serving(targets)
  let lanes = [lane_report(directory, target, served)? for target in targets]
  let nothing: Map[Any] = {backend: "none", model: null, available: false, issue: NO_ROUTE}
  var answer: Map[Any] = {
    primary: if lanes == [] { nothing } else { lanes[0] }, fallback: if lanes.len() < 2 { null } else { lanes[1] },
    codex: first_of(targets, lanes, "codex"), fx: first_of(targets, lanes, "fx"), fx_gateway: first_of(targets, lanes, "fx_gateway"),
    xfx: first_of(targets, lanes, "xfx"),
    pi_fallback: first_of(targets, lanes, "pi"), terminal: first_of(targets, lanes, "terminal"),
  }
  if let lane = first_of(targets, lanes, "direct_api") { answer["direct_api"] = lane }
  if data.plan_of(tier) is data.PiOnly(_) {
    answer["note"] = "The expert lane admits only its pinned routes in order. No model overrides are allowed."
  }
  Ok(answer)
}

## The admitting parent recorded from USR_BRIDGE_PARENT_ID, or null when none is set.
export proc parent_id() -> Result[Str?, Error] {
  let given = env.get(PARENT) ?? null
  return Ok(null) when given == null
  return Ok(given) when session_record.is_parent_id(given)
  Err(refused(f"{PARENT} must be one line of at most 256 characters without control characters or surrounding whitespace, and not \"unknown\""))
}

# A session that has ended frees its worktree when somebody looks at it; a holder that stays is named by the claim.
proc settle_holder(lane: lane_git.Lane) -> Result[Unit, Error] {
  guard let holder = worktree_lease.holder(lane.state_directory, lane.worktree)? else { return Ok() }
  let _ = worker_status.advance(session_location.Location(state_directory: lane.state_directory, worktree: lane.worktree), holder) ?? { |_| return Ok() }
  Ok()
}

proc drafted(lane: lane_git.Lane, request: Map[Any], tier: Str, plan: Map[Any], first: session_record.Target) -> Result[worker_record.Job, Error] {
  let cwd = fp"{lane.worktree}"
  let id = f"usrw_{records.uuid()?}"
  var record: Map[Any] = {
    schema_version: 5, id, cwd: lane.worktree, tier, title: request["title"], scope: request["scope"], task: request["brief"],
    lane_branch: lane_git.current_branch(cwd)?, plan, attempts: 0,
    execution: {kind: "transition", to: {executor: f"{first.executor}", selection: worker_record.selection(first)}},
  }
  if let parent = parent_id()? { record["admitting_parent"] = parent }
  if let owner = worker_control.current_owner() { record["owner"] = worker_control.owner_record(owner) }
  worker_record.of(lane.state_directory, record, id)
}

# Nobody knows the ID of a session that no worker started for, so its record goes too.
proc withdraw(job: worker_record.Job) -> Result[Unit, Error] {
  let _ = worktree_lease.release(job.directory, job.session.cwd, job.session.id)?
  let record = job.directory / f"{job.session.id}.json"
  if record.exists()? { record.remove()? }
  Ok()
}

# FAILURE once nothing is left of the session, or what still holds the worktree.
proc undone(job: worker_record.Job, failure: Error) -> Error {
  match withdraw(job) {
    Ok(_) => failure
    Err(left) => StartError.Uncertain(f"{failure.message}; the worktree lease of session {job.session.id} could not be removed: {left.message}")
  }
}

pure explained(job: worker_record.Job, failure: Error) -> Error {
  return failure when !(failure is worker_routes.RouteError)
  if job.session.tier == "expert" {
    return refused(f"Expert admission blocked: no pinned lane could be admitted: {failure.message}. Retry when a pinned provider recovers; no other model may substitute for this lane.")
  }
  refused(f"No enabled route could take the worker, so none started: {failure.message}")
}

## Answers worker_start: starts a worker on the first route of its tier that can take it.
export proc start(request: Map[Any]) -> Result[Map[Any], Error] {
  let lane = lane_git.worker_lane(records.text(request, "cwd") ?? "")?
  let cwd = fp"{lane.worktree}"
  let tier = records.text(request, "tier") ?? ""
  let _ = lane_git.writable_state_directory(cwd)?
  return Err(refused("Worker worktree must start clean")) when lane_git.read(cwd, ["status", "--porcelain", "--untracked-files=all"])? != ""
  let switches = worker_routes.switches()?
  let routes = routes_of(tier, switches, worker_routes.order()?)?
  return Err(refused(NO_ROUTE)) when routes == []
  let job = drafted(lane, request, tier, worker_routes.plan(tier, switches)?, routes[0])?
  let head = lane_git.head_of(cwd)?
  let base = job.session.scope.base_revision
  return Err(refused(f"base_revision {base} differs from HEAD {head}")) when base != head
  settle_holder(lane)?
  worktree_lease.claim(job.directory, lane.worktree, job.session.id)?
  let _ = worker_record.save(job) ?? { |failure| return Err(undone(job, failure)) }
  match worker_routes.admit(job, routes, null, null, admission.budget_deadline()?) {
    Ok(admitted) => worker_report.admission(admitted)
    Err(failure) => {
      return Err(undone(job, explained(job, failure))) when failure is worker_routes.RouteError or worker_launch.nothing_started(failure)
      Err(StartError.Uncertain(f"{failure.message}; worktree lease retained for session {job.session.id}"))
    }
  }
}
