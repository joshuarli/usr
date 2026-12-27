##! The stored record of a worker session while a command changes it. Members this release does not know stay as they are.

use json_record as records
use process_table
use session_record

## A session's record with what it says.
export type Job = {directory: Path, record: Map[Any], session: session_record.Session}

pure run_record(ran: process_table.Run) -> Map[Any] {
  {pid: ran.pid, output: ran.output, errors: ran.errors, started_at: ran.started_at, proc_start: ran.proc_start}
}

## A target's pins in the form that records hold.
export pure selection(target: session_record.Target) -> Map[Any] {
  match target.executor {
    session_record.Codex => {model: target.model, effort: target.effort}
    session_record.Fx => {provider: target.provider, model: target.model, effort: target.effort, runtimeVersion: target.runtime}
    session_record.Xfx => {provider: target.provider, model: target.model, effort: target.effort, runtimeVersion: target.runtime}
    session_record.Pi => {providerID: target.provider, id: target.model, variant: target.effort}
  }
}

## The job of a record, refusing one that the bridge could not have stored.
export pure of(directory: Path, record: Map[Any], id: Str) -> Result[Job, Error] {
  Ok(Job(directory:, record:, session: session_record.decode(record, id)?))
}

## Reads a session that works in WORKTREE.
export proc load(directory: Path, id: Str, worktree: Str) -> Result[Job, Error] {
  let record = records.object(records.read(directory / f"{id}.json")?) ?? {}
  of(directory, record.set("cwd", worktree), id)
}

## The job with some members changed; null removes one.
export pure changed(job: Job, members: Map[Any]) -> Result[Job, Error] {
  var record = job.record
  for {key: name, value} in members { record = if value == null { record.remove(name) } else { record.set(name, value) } }
  of(job.directory, record, job.session.id)
}

## The process a session runs in, or ran in before an interrupted change of executor.
export pure process_of(job: Job) -> Result[process_table.Run?, Error] {
  match job.session.execution {
    session_record.Process(ran) => Ok(ran)
    session_record.PiSession(_) => Ok(null)
    session_record.Xd(_) => Ok(null)
    session_record.Transition(_) => {
      let execution = records.object(records.field(job.record, "execution")) ?? {}
      if "previous_run" in execution { Ok(session_record.run_of(execution["previous_run"])?) } else { Ok(null) }
    }
  }
}

pure pi_id(job: Job) -> Str? {
  match job.session.execution {
    session_record.PiSession(id) => id
    session_record.Transition(_) => records.text(records.object(records.field(job.record, "execution")) ?? {}, "pi_id")
    else => null
  }
}

## The job on its way to TARGET. It says so before anything starts, so that a crash leaves a session whose worker may run.
export pure moving(job: Job, target: session_record.Target, members: Map[Any] = {}) -> Result[Job, Error] {
  var execution: Map[Any] = {kind: "transition", to: {executor: f"{target.executor}", selection: selection(target)}}
  if target.executor == .Pi {
    if let id = pi_id(job) { execution["pi_id"] = id }
    if let ran = process_of(job)? { execution["previous_run"] = run_record(ran) }
  }
  changed(job, members.set("execution", execution))
}

## The job with TARGET running as a process.
export pure on_process(job: Job, target: session_record.Target, ran: process_table.Run) -> Result[Job, Error] {
  changed(job, {execution: {kind: "process", executor: f"{target.executor}", selection: selection(target), run: run_record(ran)}})
}

## The job with TARGET running as a Pi session.
export pure on_pi(job: Job, target: session_record.Target, id: Str) -> Result[Job, Error] {
  changed(job, {execution: {kind: "pi", selection: selection(target), session_id: id}})
}

## Stores the job and returns it. The last three members repeat the execution for readers of earlier releases.
export proc save(job: Job) -> Result[Job, Error] {
  let ran = process_of(job)?
  var record = job.record
  record["schema_version"] = if job.session.plan.kind in ["codex-last", "pi-only", "xfx-fallback"] { 5 } else { 3 }
  record["backend"] = session_record.backend(job.session)
  record = if ran == null { record.remove("command_run") } else { record.set("command_run", run_record(ran)) }
  let id = pi_id(job)
  record = if id == null { record.remove("pi_id") } else { record.set("pi_id", id) }
  with root = fs.open_root(job.directory)? {
    root.write_atomic(fp"{job.session.id}.json".require()?, json.encode(record)?, mode: 0o600)?
  }
  Ok(job)
}
