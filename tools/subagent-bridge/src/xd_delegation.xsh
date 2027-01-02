##! The bridge's side of XD's durable delegation records (`xd.lease`, `xd.worker`), opt-in behind
##! `USR_XD_DELEGATE=1`. Every call runs one short owner process (`xd_delegation_cmd.xsh`) in the pinned
##! XSH runtime with the XD checkout on `XSH_MODULE_PATH`, so the bridge process itself imports no XD module.

use json_record as records
use xsh_program

## The durable delegation records are enabled for this bridge call.
export proc enabled() -> Bool {
  (env.get_or("USR_XD_DELEGATE", "") ?? "") == "1"
}

## Where the helper process runs and which store it opens.
export type Context = {store: Path, xd: Path, cwd: Path, directory: Path, scratch: Str, environment: Map[Bytes]}

## One claim of the worktree's `xd.lease` record, with the caller's scope verdict.
export type Claim = {
  cwd: Str, holder: Str, target: Str, base: Str, writable: List[Str], branch: Str?, scope_ok: Bool, reason: Str?,
}

## A lease record's committed state.
export type Lease = {
  name: Str, state: Str, epoch: Int, holder: Str?, target: Str?, base: Str?, writable: List[Str], branch: Str?,
  refused: Str?, claimed_at: Int?,
}

## A worker record's launch identity and scheduling.
export type Worker = {id: Str, name: Str, phase: Str, pid: Int?, start: Int?, due: Int?, alive: Bool}

## The lease and the worker a launch call left running.
export type Admitted = {lease: Lease, worker: Worker, created: Bool}

## How an XD worker record ended: its stored verdict, or unmatched while it still runs.
export enum Verdict: Str { Completed = "completed", Failed = "failed", Cancelled = "cancelled", Faulted = "faulted" }

## What a worker record ended with, after its lease release.
export type Finished = {verdict: Verdict?, outcome: Map[Any], lease: Lease?}

## What cancelling a worker and its turn task did.
export type Cancellation = {marked: Bool, settled: Bool, was_live: Bool, verdict: Verdict?, outcome: Map[Any], lease: Lease?, note: Str?}

## One worker launch: its whole argv, its log file (exit status in `<log>.exit`) and poll interval.
export type Launch = {argv: List[Str], log: Str, poll_ms: Int}

pure encoded(values: Map[Str]) -> Map[Bytes] {
  {name: bytes.from_text(value) for {key: name, value} in values}
}

## The process environment that lets the helper load `xd.delegate` from the XD checkout.
export proc default_environment(xd: Path, directory: Path) -> Result[Map[Bytes], Error] {
  var values: Map[Str] = {
    HOME: env.get("HOME")?, PATH: env.get_or("PATH", "/usr/bin:/bin") ?? "/usr/bin:/bin", SHELL: "/bin/sh",
    TMPDIR: directory.display(), USR_SCOPED_WORKER: "1", XSH_MODULE_PATH: f"{xd}", XSH_PREPARED_CACHE: "off",
  }
  let cache = env.get_or("SYNC_XSH_CACHE", "") ?? ""
  if cache != "" { values["SYNC_XSH_CACHE"] = cache }
  Ok(encoded(values))
}

proc parse_json(text: Str) -> Any {
  let trimmed = text.trim()
  if trimmed == "" { return null }
  if let Ok(value) = json.decode(trimmed) { return value }
  null
}

proc parse_lease(value: Any) -> Result[Lease, Error] {
  guard let fields = records.object(value) else { fail "the XD delegation lease is not an object" }
  let name = records.text(fields, "name") ?? ""
  let state = records.text(fields, "state") ?? ""
  let writable = match records.field(fields, "writable").require(List[Str]) {
    Ok(found) => found,
    Err(_) => []
  }
  Ok(Lease(name: name, state: state, epoch: records.integer(fields, "epoch") ?? 0, holder: records.text(fields, "holder"),
           target: records.text(fields, "target"), base: records.text(fields, "base"), writable: writable,
           branch: records.text(fields, "branch"), refused: records.text(fields, "refused"),
           claimed_at: records.integer(fields, "claimed_at")))
}

proc parse_worker(value: Any) -> Result[Worker, Error] {
  guard let fields = records.object(value) else { fail "the XD delegation worker is not an object" }
  Ok(Worker(id: records.text(fields, "id") ?? "", name: records.text(fields, "name") ?? "", phase: records.text(fields, "phase") ?? "",
            pid: records.integer(fields, "pid"), start: records.integer(fields, "start"), due: records.integer(fields, "due"),
            alive: records.field(fields, "alive") == true))
}

proc invoke(context: Context, op: Str, spec: Map[Any], timeout: Duration) -> Result[Map[Any], Error] {
  let words = xsh_program.argv("xd_delegation_cmd.xsh", [op, context.store.display(), json.encode(spec)?])?
  let out_path = fp"{context.scratch}.{op}.out"
  let err_path = fp"{context.scratch}.{op}.err"
  let _ = out_path.remove()
  let _ = err_path.remove()
  let plan = process.command_argv(words[0], words, cwd: context.cwd, env: context.environment, env_clear: true, stdin: p"/dev/null",
                                 stdout: out_path, stderr: err_path)
  let child = spawn plan?
  let waited = match process.wait_timeout([child], timeout) {
    Ok(found) => found,
    Err(failure) => {
      let _ = child.cancel(signal: "KILL", kill_after: 2s)
      fail f"xd delegation {op} wait failed: {failure.message}"
    }
  }
  let out_text = out_path.read_text() ?? ""
  let err_text = err_path.read_text() ?? ""
  let _ = out_path.remove()
  let _ = err_path.remove()
  guard let finished = waited else {
    let _ = child.cancel(signal: "KILL", kill_after: 2s)
    fail f"xd delegation {op} did not finish within {timeout}"
  }
  let code = if finished.status.signaled() { 0 - finished.status.signal_number()? } else { finished.status.exit_code()? }
  let parsed = parse_json(out_text)
  if code != 0 {
    if let fields = records.object(parsed) {
      if let message = records.text(fields, "error") { fail message }
    }
    let detail = err_text.trim()
    if detail != "" { fail f"xd delegation {op} exited with status {code}: {detail}" }
    fail f"xd delegation {op} exited with status {code}"
  }
  guard let fields = records.object(parsed) else { fail f"xd delegation {op} printed no JSON object: {records.head(out_text, 400)}" }
  Ok(fields)
}

## Claims or records a refused scope for the worktree's lease; a refusal names the holder or the scope reason.
export proc ensure(context: Context, claim: Claim) -> Result[Lease, Error] {
  let spec: Map[Any] = {
    cwd: claim.cwd, holder: claim.holder, target: claim.target, base: claim.base, writable: claim.writable, branch: claim.branch,
    scope_ok: claim.scope_ok, reason: claim.reason,
  }
  let result = invoke(context, "ensure", spec, 60s)?
  parse_lease(records.field(result, "lease"))
}

## Ensures the lane, reconciles or settles existing workers, and launches one fresh worker when none is live.
export proc launch(context: Context, claim: Claim, request: Launch) -> Result[Admitted, Error] {
  let spec: Map[Any] = {
    cwd: claim.cwd, holder: claim.holder, target: claim.target, base: claim.base, writable: claim.writable, branch: claim.branch,
    argv: request.argv, log: request.log, poll_ms: request.poll_ms,
  }
  let result = invoke(context, "launch", spec, 120s)?
  let lease = parse_lease(records.field(result, "lease"))?
  let worker = parse_worker(records.field(result, "worker"))?
  Ok(Admitted(lease: lease, worker: worker, created: records.field(result, "created") == true))
}

## Waits until the worker record ends, polling it on its deadline and reading its exit status, and returns its outcome.
export proc await_worker(context: Context, lease: Str, worker: Str, timeout_ms: Int) -> Result[Finished, Error] {
  let spec: Map[Any] = {lease: lease, worker: worker, parent: process.current_pid()?, deadline: time.now() + timeout_ms}
  let result = invoke(context, "wait", spec, time.millis(timeout_ms + 30000))?
  var final_lease: Lease? = null
  if let fields = records.object(records.field(result, "lease")) { final_lease = parse_lease(fields)? }
  let verdict_text = records.text(result, "verdict") ?? ""
  var verdict: Verdict? = null
  if verdict_text == "completed" { verdict = .Completed }
  if verdict_text == "failed" { verdict = .Failed }
  if verdict_text == "cancelled" { verdict = .Cancelled }
  if verdict_text == "faulted" { verdict = .Faulted }
  if verdict_text != "" and verdict == null { fail f"the XD delegation verdict {json.encode(verdict_text)?} is unknown" }
  Ok(Finished(verdict: verdict, outcome: records.object(records.field(result, "outcome")) ?? {}, lease: final_lease))
}

## Releases the lane when still held by HOLDER (at EPOCH when given); a wrong holder or epoch is ignored.
export proc release(context: Context, cwd: Str, holder: Str, epoch: Int?) -> Result[Bool, Error] {
  let spec: Map[Any] = {cwd: cwd, holder: holder, epoch: epoch}
  let result = invoke(context, "release", spec, 60s)?
  Ok(records.field(result, "released") == true)
}

## Marks the worker and turn task cancelled in the store and runs the worker's compensated stop when the store is free.
export proc cancel(context: Context, lease: Str, worker: Str?, task: Str, reason: Str, cwd: Str, holder: Str,
                    epoch: Int?) -> Result[Cancellation, Error] {
  let spec: Map[Any] = {lease: lease, worker: worker, task: task, reason: reason, cwd: cwd, holder: holder, epoch: epoch}
  let result = invoke(context, "cancel", spec, 60s)?
  var final_lease: Lease? = null
  if let fields = records.object(records.field(result, "lease")) { final_lease = parse_lease(fields)? }
  var verdict: Verdict? = null
  if let text = records.text(result, "verdict") {
    if text == "completed" { verdict = .Completed }
    if text == "failed" { verdict = .Failed }
    if text == "cancelled" { verdict = .Cancelled }
    if text == "faulted" { verdict = .Faulted }
    if text != "" and verdict == null { fail f"the XD delegation verdict {json.encode(text)?} is unknown" }
  }
  Ok(Cancellation(marked: records.field(result, "marked") == true, settled: records.field(result, "settled") == true,
               was_live: records.field(result, "was_live") == true, verdict: verdict,
               outcome: records.object(records.field(result, "outcome")) ?? {}, lease: final_lease,
               note: records.text(result, "note")))
}
