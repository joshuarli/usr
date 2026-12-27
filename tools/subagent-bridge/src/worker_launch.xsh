##! Starts a session's worker on the target its record names, for a first turn or a later one.

use codex_worker
use fx_worker
use host_admission as admission
use json_record as records
use xfx_worker
use lane_git
use pi_run
use pi_worker
use process_table
use session_record
use worker_prompt
use worker_record
use worktree_lease

pure read_only(job: worker_record.Job) -> Bool {
  job.session.tier == "scout"
}

pure fx_request(job: worker_record.Job, target: session_record.Target, prompt: Str, token: Str?, planned: admission.Planned?) -> fx_worker.Request {
  fx_worker.Request(directory: fp"{job.session.cwd}", logs: job.directory, prompt:, target:, read_only: read_only(job), resume: token, planned:)
}

pure xfx_request(job: worker_record.Job, target: session_record.Target, prompt: Str, token: Str?, planned: admission.Planned?) -> xfx_worker.Request {
  xfx_worker.Request(directory: fp"{job.session.cwd}", logs: job.directory, prompt:, target:, tier: job.session.tier, read_only: read_only(job), resume: token, planned:)
}

## Whether a failure proves that no worker started.
export pure nothing_started(failure: Error) -> Bool {
  failure is admission.AdmissionError or failure is codex_worker.CodexError or failure is fx_worker.FxError or failure is xfx_worker.XfxError
}

# TOKEN names the native session to continue. Until DEADLINE the turn waits for room on the host.
proc turn(job: worker_record.Job, target: session_record.Target, prompt: Str, token: Str?, planned: admission.Planned?, deadline: Int?) -> Result[process_table.Run, Error] {
  loop {
    let ran = if target.executor == .Fx {
      fx_worker.start(fx_request(job, target, prompt, token, planned))
    } else if target.executor == .Xfx {
      xfx_worker.start(xfx_request(job, target, prompt, token, planned))
    } else {
      codex_worker.start(codex_worker.Request(directory: fp"{job.session.cwd}", logs: job.directory, prompt:, model: target.model, effort: target.effort,
                                              read_only: read_only(job), resume: token, planned:))
    }
    match ran {
      Ok(found) => { return Ok(found) }
      Err(failure) => { return Err(failure) when deadline == null or !admission.may_retry(failure, deadline ?? 0)? }
    }
  }
}

proc pinned_subscription(job: worker_record.Job, ran: process_table.Run) -> Result[worker_record.Job, Error] {
  let record = records.object(records.read(fp"{ran.output}.job.json") ?? null) ?? {}
  let pin = records.field(record, "subscription")
  worker_record.save(worker_record.changed(job, {subscription: pin})?)
}

## Takes the worktree and gives a session its first turn on TARGET, with MEMBERS of its record changed.
export proc fresh(job: worker_record.Job, target: session_record.Target, members: Map[Any], deadline: Int?) -> Result[worker_record.Job, Error] {
  let session = job.session
  worktree_lease.ensure(job.directory, session.cwd, session.id)?
  let next = worker_record.save(worker_record.moving(job, target, members:)?)?
  if target.executor != .Pi {
    let ran = turn(next, target, worker_prompt.text(next), null, null, deadline)?
    return pinned_subscription(worker_record.save(worker_record.on_process(next, target, ran)?)?, ran)
  }
  let lane = lane_git.Lane(worktree: session.cwd, state_directory: job.directory)
  let id = pi_worker.start(pi_worker.Request(lane:, title: session.title, target:, read_only: read_only(job), prompt: worker_prompt.pi_text(next)), deadline)?
  worker_record.save(worker_record.on_pi(next, target, id)?)
}

## Gives the ended run of a session back its place on the host, so that the next run does not compete with it for memory.
export proc release_leaf(job: worker_record.Job) -> Result[Unit, Error] {
  let output = match job.session.execution {
    session_record.PiSession(id) => pi_run.host(job.directory, id)?.output
    session_record.Process(ran) => ran.output
    session_record.Transition(_) => null
    session_record.Xd(_) => null
  }
  if output == null { Ok() } else { admission.release_leaf(admission.leaf_of(f"{job.session.target.executor}", fp"{output}")) }
}

## Refuses a later turn that could not start, without any effect. TOKEN is what the ended run gave to continue it.
export proc check_again(job: worker_record.Job, token: Str) -> Result[Unit, Error] {
  let session = job.session
  match session.target.executor {
    session_record.Pi => pi_worker.preflight_resume(session.cwd, token, session.target)
    session_record.Fx => fx_worker.preflight_resume(fx_request(job, session.target, "", token, null))
    session_record.Xfx => xfx_worker.preflight_resume(xfx_request(job, session.target, "", token, null))
    session_record.Codex => Ok()
  }
}

## Starts a later Codex or FX turn. The prompt comes again, because the native session may have lost it.
export proc turn_again(job: worker_record.Job, token: Str, lead: Str, note: Str, planned: admission.Planned?, deadline: Int?) -> Result[process_table.Run, Error] {
  turn(job, job.session.target, f"{worker_prompt.text(job)}\n{lead}{note}", token, planned, deadline)
}

proc started_again(job: worker_record.Job, token: Str, lead: Str, note: Str, members: Map[Any], deadline: Int?) -> Result[worker_record.Job, Error] {
  let session = job.session
  let target = session.target
  worktree_lease.ensure(job.directory, session.cwd, session.id)?
  let next = worker_record.save(worker_record.moving(job, target, members: members.set("cancel_requested", null))?)?
  if target.executor == .Pi {
    pi_worker.resume(session.cwd, token, target, lead + note, deadline)?
    return worker_record.save(worker_record.on_pi(next, target, token)?)
  }
  let ran = turn_again(next, token, lead, note, null, deadline)?
  pinned_subscription(worker_record.save(worker_record.on_process(next, target, ran)?)?, ran)
}

## Gives a session another turn on its own target. When the host admits no worker, the record and the lease go back to what they were.
export proc again(job: worker_record.Job, token: Str, lead: Str, note: Str, members: Map[Any], deadline: Int?) -> Result[worker_record.Job, Error] {
  let held = worktree_lease.holder(job.directory, job.session.cwd)? == job.session.id
  match started_again(job, token, lead, note, members, deadline) {
    Ok(next) => Ok(next)
    Err(failure) => {
      if failure is admission.AdmissionError {
        let _ = worker_record.save(job)?
        if !held { let _ = worktree_lease.release(job.directory, job.session.cwd, job.session.id)? }
      }
      Err(failure)
    }
  }
}

## Starts a fresh native session for a settled job on TARGET, with LEAD and NOTE after its usual prompt. A launch refused by host admission restores the record and the lease.
export proc refresh(job: worker_record.Job, target: session_record.Target, lead: Str, note: Str, members: Map[Any], deadline: Int?) -> Result[worker_record.Job, Error] {
  let session = job.session
  let held = worktree_lease.holder(job.directory, session.cwd)? == session.id
  worktree_lease.ensure(job.directory, session.cwd, session.id)?
  let next = worker_record.save(worker_record.moving(job, target, members: members.set("cancel_requested", null))?)?
  let prompt = f"{worker_prompt.text(next)}\n{lead}{note}"
  match turn(next, target, prompt, null, null, deadline) {
    Ok(ran) => pinned_subscription(worker_record.save(worker_record.on_process(next, target, ran)?)?, ran)
    Err(failure) => {
      if failure is admission.AdmissionError {
        let _ = worker_record.save(job)?
        if !held { let _ = worktree_lease.release(job.directory, session.cwd, session.id)? }
      }
      Err(failure)
    }
  }
}
