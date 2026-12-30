##! Names the run a session is on, so that a command meant for an earlier run is refused.

use json_record as records
use process_table
use session_record

## A session record that decoded, with the text the identity also depends on.
export type Stored = {session: session_record.Session, record: Map[Any]}

type Member = {name: Str, value: Str}

## Reads a session, or null when it is absent or damaged.
export proc load(directory: Path, id: Str) -> Stored? {
  return null when !session_record.is_session_id(id)
  let record = records.object(records.read(directory / f"{id}.json") ?? null) ?? {}
  let session = session_record.decode(record, id) ?? { |_| return null }
  Stored(session:, record:)
}

# The identity is a hash of JSON text, so members keep the order that earlier bridge versions wrote.
pure written(members: List[Member]) -> Str {
  "{" + [f"\"{member.name}\":{member.value}" for member in members].join(",") + "}"
}

pure member(name: Str, value: Any) -> Result[Member, Error] {
  Ok(Member(name:, value: json.encode(value)?))
}

pure selection(target: session_record.Target) -> Result[Str, Error] {
  Ok(written(match target.executor {
    session_record.Codex => [member("model", target.model)?, member("effort", target.effort)?]
    session_record.Fx => [member("model", target.model)?, member("effort", target.effort)?, member("provider", target.provider)?,
                          member("runtimeVersion", target.runtime)?]
    session_record.Xfx => [member("model", target.model)?, member("effort", target.effort)?, member("provider", target.provider)?,
                           member("runtimeVersion", target.runtime)?]
    session_record.Pi => {
      let credentials = if session_record.direct(target) { [member("credentialClass", session_record.DIRECT_CREDENTIAL)?] } else { [] }
      [member("providerID", target.provider)?, member("id", target.model)?, member("variant", target.effort)?, @credentials]
    }
  }))
}

pure process_run(ran: process_table.Run, unknown_start: Bool) -> Result[Str, Error] {
  let start = if ran.proc_start != null or unknown_start { [member("proc_start", ran.proc_start)?] } else { [] }
  Ok(written([member("pid", ran.pid)?, member("output", ran.output)?, member("errors", ran.errors)?, member("started_at", ran.started_at)?, @start]))
}

proc pi_run(directory: Path, session_id: Str) -> Result[Str, Error] {
  let state = records.object(records.read(directory / f"{session_id}.pi.json") ?? null) ?? {}
  guard let ran = records.object(records.field(state, "run")).require(Map[Any]) else { return Ok("null") }
  Ok(written([member("pid", records.integer(ran, "pid"))?, member("startedAt", records.text(ran, "startedAt"))?,
              member("runId", records.text(ran, "runId"))?, member("log", records.text(ran, "log"))?]))
}

## The identifier of the session's current run. It changes when a resume, a fallback or a steer starts another process.
export proc run_id(directory: Path, stored: Stored) -> Result[Str, Error] {
  let session = stored.session
  let execution = records.object(records.field(stored.record, "execution")) ?? {}
  let attempts = member("attempts", records.field(stored.record, "attempts"))?
  let continuations = member("continuations", session.continuations)?
  let steers = member("steers", session.steers)?
  let members = match session.execution {
    session_record.Process(ran) => [
      member("kind", "process")?, member("executor", f"{session.target.executor}")?, Member(name: "selection", value: selection(session.target)?),
      Member(name: "run", value: process_run(ran, true)?), attempts, continuations, steers,
    ]
    session_record.PiSession(id) => [
      member("kind", "pi")?, Member(name: "selection", value: selection(session.target)?), member("session_id", id)?,
      Member(name: "pi_run", value: pi_run(directory, id)?), attempts, continuations,
    ]
    session_record.Xd(turn) => [
      member("kind", "xd")?, member("executor", f"{session.target.executor}")?, Member(name: "selection", value: selection(session.target)?),
      member("store", turn.store)?, member("session", turn.session)?, member("generation", turn.generation)?,
      member("status", turn.status)?, member("submitted", turn.submitted)?, attempts, continuations, steers,
    ]
    session_record.Transition(admitting) => {
      let destination = [member("executor", f"{session.target.executor}")?, Member(name: "selection", value: selection(session.target)?)]
      let to = if admitting { [@destination, member("admitting", true)?] } else { destination }
      let previous = if "previous_run" in execution {
        let recorded = records.object(execution["previous_run"]) ?? {}
        process_run(session_record.run_of(recorded)?, "proc_start" in recorded)?
      } else {
        "null"
      }
      [member("kind", "transition")?, Member(name: "to", value: written(to)), Member(name: "previous_run", value: previous),
       member("pi_id", records.text(execution, "pi_id"))?, attempts, continuations, steers]
    }
  }
  Ok("run_" + hash.sha256(bytes.from_text(written(members))).hex()[..32])
}
