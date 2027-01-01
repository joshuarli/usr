##! What the worker commands answer about a session.

use fx_run
use json_record as records
use policy_data as data
use session_record
use session_snapshot as snapshots
use worker_record

proc budget(session: session_record.Session) -> Map[Any] {
  let limits = match session.execution {
    session_record.Process(ran) => if session.target.executor == session_record.Fx or session.target.executor == session_record.Xfx { fx_run.budget(ran) } else { fx_run.Budget(wall_ms: null, steps: null) }
    else => fx_run.Budget(wall_ms: if session.target.executor == .Pi { data.PI_RUN_DEADLINE_MS } else { null }, steps: null)
  }
  {run_deadline_ms: limits.wall_ms, run_step_limit: limits.steps}
}

## The answer to a start or a resume. Its watch command waits until the worker ends.
export proc admission(job: worker_record.Job) -> Result[Map[Any], Error] {
  let session = job.session
  let root = job.directory.parent().parent()
  var answer = budget(session)
  answer["session_id"] = session.id
  answer["backend"] = session_record.backend(session)
  answer["status"] = "admitted"
  if session_record.direct(session.target) { answer["model"] = session_record.pi_model(session.target) }
  answer["watch"] = f"subagent-bridge watch {json.encode(root.display())?} {session.id}"
  answer["fallback_reason"] = session.fallback_reason
  answer["fallback_notice"] = snapshots.inherited_notice(session, "running")
  Ok(answer)
}

## The answer to a status. DIRECTORY holds the session's record.
export proc status(look: snapshots.Look, directory: Path) -> Result[Map[Any], Error] {
  let session = look.session
  let observation = look.observation
  let state = if look.state == "succeeded" and look.claim != "met" { "incomplete" } else { look.state }
  let tree = match look.worktree {
    snapshots.Read(found) => found
    else => null
  }
  let owner = session.owner
  var answer = budget(session)
  let shown: Map[Any] = {
    session_id: session.id, backend: session_record.backend(session), tier: session.tier, model: snapshots.model_of(session.target),
    effort: session.target.effort, state, last_assistant_text: if let text = observation.text { records.tail(text, 5000) } else { null },
    error: observation.error, usage: observation.usage, children_active: [], changed_paths: if tree == null { "unknown" } else { tree.changed },
    out_of_scope_paths: if tree == null { "unknown" } else { tree.outside },
    head_unchanged: if tree == null { "unknown" } else { tree.head == session.scope.base_revision },
    head_on_lane: if tree == null { "unknown" } else { tree.on_lane }, commits_since_base: if tree == null { "unknown" } else { tree.commits },
    acceptance_claim: look.claim, stopped_on: look.stopped_on, stop_condition_valid: look.valid_stop, incomplete_reason: snapshots.incomplete_reason(look),
    attention: if observation.questions == [] { snapshots.attention_of(state) } else { "needs_attention" }, pending_questions: observation.questions,
    tool: observation.tool, pid: observation.pid, last_activity: if let at = observation.last_activity { records.iso(at)? } else { null },
    last_event: observation.last_event, reason: look.reason,
    acceptance_blocked: tree == null or !tree.on_lane or tree.outside != [] or look.claim != "met",
    continuations: session.continuations, continuation_limit: snapshots.CONTINUATION_LIMIT, attempt_extensions: session.extensions,
    steers: session.steers, steer_limit: snapshots.STEER_LIMIT, pending_steer: session.pending_steer, last_steer: session.last_steer,
    fallback_reason: session.fallback_reason, fallback_notice: look.notice, fallback_detail: session.fallback_detail, owner_id: owner?.id,
    owner_generation: owner?.generation, owner_active: if owner == null { null } else { snapshots.owner_active(directory, owner) },
    note: "Proof must be checked independently. Review the diff once before integration.",
  }
  for {key: name, value} in shown { answer[name] = value }
  if let turn = xd_of(session) {
    let report = records.object(records.read(fp"{turn.report}") ?? null) ?? {}
    answer["xd"] = {
      store: turn.store, session: turn.session, task: turn.task, status: turn.status, verdict: turn.verdict, generation: turn.generation,
      submitted: turn.submitted, due: turn.due, point: turn.point, receipt: turn.report, outcome: records.field(report, "outcome"),
    }
  }
  Ok(answer)
}

pure xd_of(session: session_record.Session) -> session_record.XdTurn? {
  match session.execution {
    session_record.Xd(turn) => turn
    else => null
  }
}
