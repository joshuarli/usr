##! Runs one steer, interrupt or resume that the owner endpoint accepted, and prints its receipt.

use bridge_access
use codex_worker
use json_record as records
use owner_endpoint
use session_location
use session_lock
use worker_control
use worker_session
use worktree_lease

error EffectError = Invalid

let root = (module.path() ?? p"owner_effect.xsh").parent().parent().parent().parent()

pure reason_of(failure: Error, method: Str) -> Str {
  return "worktree-busy" when failure is worktree_lease.LeaseError.Taken
  if failure is worker_session.Refusal {
    match failure {
      worker_session.Refusal.NotRunning {..} => { return if method == "resume" { "already-running" } else { "not-running" } }
      worker_session.Refusal.AlreadyRunning {..} => { return "already-running" }
      worker_session.Refusal.SteerLimit {..} => { return "steer-limit" }
      worker_session.Refusal.ContinuationLimit {..} => { return "continuation-limit" }
      worker_session.Refusal.AttemptLimit {..} => { return "attempt-limit" }
      worker_session.Refusal.OutOfScope {..} => { return "scope-violation" }
      worker_session.Refusal.Interrupted {..} => { return "interrupted-transition" }
      worker_session.Refusal.NoIdentity {..} => { return "no-session-identity" }
      worker_session.Refusal.NotOwned {..} => { return "not-owned-process" }
      worker_session.Refusal.InUse {..} => { return "lock-conflict" }
      else => ()
    }
  }
  if method == "interrupt" { f"failed: {records.head(failure.message, 240)}" } else { "rejected" }
}

proc receipt_of(method: Str, cwd: Str, id: Str, text: Str, effect: worker_session.Effect) -> Result[Map[Any], Error] {
  let command_id = records.field(effect.entry, "command_id")
  match method {
    "resume" => {
      let _ = worker_control.resume(cwd, id, text, null, effect)?
      Ok({receipt: "accepted", command_id})
    }
    "steer" => Ok({receipt: if worker_control.steer(cwd, id, text, effect)?["status"] == "steered" { "accepted" } else { "pending" }, command_id})
    "interrupt" => {
      return Ok({receipt: "accepted", command_id}) when worker_control.interrupt(cwd, id, effect)?["interrupted"] == true
      let held = worker_session.hold(session_location.resolve(cwd, id)?, id)?
      defer { let _ = session_lock.release(held.lock) }
      if worker_session.active(worker_session.observe(held.job).state) { Ok({receipt: "uncertain", command_id}) } else { Ok({receipt: "rejected", reason: "not-running"}) }
    }
    else => Err(EffectError.Invalid(f"Unknown owner command: {method}"))
  }
}

proc perform() -> Result[Map[Any], Error] {
  let request = json.decode(io.stdin_bytes()?.decode_lossy())?.require(Map[Any])?
  let method = records.text(request, "method") ?? ""
  if method == "interrupt" { bridge_access.require_parent()? } else { bridge_access.require_enabled(root)? }
  let effect = worker_session.Effect(journal: fp"{records.text(request, "journal") ?? ""}", entry: records.object(records.field(request, "admitted")) ?? {})
  let command_id = records.text(effect.entry, "command_id") ?? ""
  match receipt_of(method, records.text(request, "cwd") ?? "", records.text(request, "job_id") ?? "", records.text(request, "text") ?? "", effect) {
    Ok(receipt) => Ok(receipt)
    Err(failure) => {
      if owner_endpoint.may_be_admitted(effect.journal, command_id) { Ok({receipt: "uncertain", command_id}) } else { Ok({receipt: "rejected", reason: reason_of(failure, method)}) }
    }
  }
}

match perform() {
  Ok(receipt) => io.write_stdout(json.encode(receipt)? + "\n")?
  Err(failure) => {
    io.write_stderr(f"subagent-bridge: Error: {failure.message}\n")?
    exit 1
  }
}
