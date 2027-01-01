##! Starts, steers and stops the bridge's Pi workers. A worker is a `pi_host.xsh` process for each turn. `pi_run.xsh` reads how one stands.

use host_admission as admission
use json_record as records
use lane_git
use node_program
use pi_access
use pi_profile
use pi_run
use policy_data as data
use process_table
use process_tree
use provider_access as access
use session_record
use xsh_program

## Refused: the request breaks a rule and nothing started. Uncertain: a session exists, but whether its worker started is not known.
export error WorkerError = Refused | Uncertain
## A new Pi session. A read-only worker is a scout.
export type Request = {lane: lane_git.Lane, title: Str, target: session_record.Target, read_only: Bool, prompt: Str}
## What became of a steer: accepted by the worker, or pending when it did not answer in time. ANSWER is what pi-subagents said.
export type Receipt = {request_id: Str, accepted: Bool, answer: Map[Any]}

const STEER_WAIT_MS = 5000
const RESULT_NAME = rx"\.jsonl$"
const RECORD_NAME = rx"^ses_[a-f0-9]{32}\.pi\.json$"

let source = module.path() ?? p"pi_worker.xsh"
let checkout = source.parent().parent().parent().parent()

pure refused(message: Str) -> Error {
  WorkerError.Refused(message)
}

proc installed() -> Bool {
  (source.parent() / "../node_modules/@earendil-works/pi-coding-agent/package.json").exists() ?? false
}

# The provider of a target whose model and effort some tier has pinned, or null.
pure pinned(target: session_record.Target) -> data.PiProvider? {
  let provider = pi_profile.provider_of(target.provider ?? "")
  return null when provider == null
  for {value: pin} in pi_profile.pins_of(provider) { return provider when pin.id == target.model and f"{pin.variant}" == target.effort }
  null
}

pure holding(names: List[Str], key: Str?) -> Map[Str]? {
  if key == null { return null }
  let held: Map[Str] = {[name]: key for name in names}
  held
}

# The credentials of one provider, or null when it has none. A login in Pi's own directory also serves OpenCode Go, without a key.
proc credentials(provider: data.PiProvider) -> Map[Str]? {
  match provider {
    data.DirectApiProvider => {
      let empty: Map[Str] = {}
      empty
    }
    data.OpenRouterProvider => holding(["OPENROUTER_API_KEY"], access.openrouter_key())
    data.GatewayProvider => holding(["VERCEL_TOKEN_PASS_API_KEY", "AI_GATEWAY_API_KEY"], access.token_pass_key())
    data.GoProvider => {
      let key = access.opencode_key()
      let nothing: Map[Str] = {}
      if key == null and pi_access.signed_in(pi_profile.agent_directory(), provider) { nothing } else { holding(["OPENCODE_API_KEY"], key) }
    }
  }
}

# Pi's files must not redirect the gateway, and its agents must be the approved ones, or a worker would be refused after it started.
proc gateway_ready(keys: Map[Str]) -> Result[Unit, Error] {
  let directory = pi_profile.agent_directory()
  pi_access.require_native(directory, .GatewayProvider, keys["AI_GATEWAY_API_KEY"])?
  pi_profile.check(directory, data.parse_switches((checkout / "harnesses.json").read_text()?)?, .GatewayProvider)
}

proc usable(provider: data.PiProvider) -> Bool {
  guard let keys = credentials(provider) else { return false }
  provider != .GatewayProvider or gateway_ready(keys) is Ok(_)
}

proc environment(keys: Map[Str], direct: Bool) -> Result[Map[Bytes], Error] {
  var variables = if direct { access.direct_environment()? } else { access.worker_environment()? }
  let tools = path.absolute(checkout)? / "tools"
  variables["XSH_MODULE_PATH"] = bytes.from_text(f"{tools}/policy:{tools}/api-launchers")
  let given: Map[Str] = {PI_OFFLINE: "1", PI_SKIP_VERSION_CHECK: "1", PI_SUBAGENT_MAX_DEPTH: f"{data.MAX_SUBAGENT_DEPTH}"}
  for table in [given, keys] {
    for {key: name, value} in table { variables[name] = bytes.from_text(value) }
  }
  Ok(variables)
}

## Which targets Pi can run now, in the order given: Pi is installed, a tier has the pin and its provider has usable credentials. The check
## spends no tokens. Only the direct route probes the SDK catalog.
export proc available(targets: List[session_record.Target]) -> List[Bool] {
  return [false for _ in targets] when !installed()
  var checked: Map[Bool] = {}
  var answers: List[Bool] = []
  for target in targets {
    let provider = pinned(target)
    if provider == data.DirectApiProvider {
      answers += [access.direct_key() != null and (node_program.supports(target.model, target.effort) ?? false)]
      continue
    }
    if provider != null and f"{provider}" not in checked { checked[f"{provider}"] = usable(provider) }
    answers += [provider != null and checked[f"{provider}"]]
  }
  answers
}

proc save(directory: Path, record: Map[Any]) -> Result[Unit, Error] {
  let id = records.text(record, "id") ?? ""
  with root = fs.open_root(directory)? {
    root.write_atomic(fp"{id}.pi.json".require()?, json.encode(record)? + "\n", mode: 0o600)
  }
}

proc private_file(location: Path, text: Str) -> Result[Unit, Error] {
  location.write_new(text)?
  location.chmod(0o600)
}

type Prior = {session_file: Str, run_id: Str}

# The native identity of an ended run, which a continuation needs.
proc prior_of(directory: Path, record: Map[Any]) -> Result[Prior?, Error] {
  return Ok(null) when records.field(record, "run") == null
  let stands = pi_run.standing(record)
  guard let result = stands.result else { return Err(refused("Pi session is not known terminal; no overlapping run")) }
  let session_file = records.text(result, "sessionFile") ?? ""
  return Err(refused("No durable Pi session to resume")) when !session_file.starts_with("/")
  let place = fp"{session_file}".normalize().display()
  if !place.starts_with(f"{directory}/pi-sessions/") or !RESULT_NAME.matches(place) {
    return Err(refused("Pi session file is outside the owned state directory"))
  }
  let run_id = records.text(result, "runId") ?? ""
  return Err(refused("No native subagent run identity for same-session correction")) when run_id == ""
  Ok(Prior(session_file:, run_id:))
}

proc launched(lane: lane_git.Lane, record: Map[Any], prompt: Str, prior: Prior?) -> Result[Map[Any], Error] {
  let directory = lane.state_directory
  let stem = f"{directory}/{records.uuid()?}"
  let output = fp"{stem}.result.json"
  let errors = fp"{stem}.stderr"
  let model = records.field(record, "model").require(Map[Any])?
  let named = records.text(model, "providerID") ?? ""
  let provider = pi_profile.provider_of(named)
  let found = if provider == null { null } else { credentials(provider) }
  guard let keys = found else { return Err(refused(f"No credentials for the Pi provider {named}; admission refused")) }
  lane_git.make_private(directory, p"pi-sessions")?
  private_file(fp"{stem}.steer.ndjson", "")?
  private_file(fp"{stem}.steer-receipts.ndjson", "")?
  var job: Map[Any] = {
    cwd: lane.worktree, model, readOnly: records.field(record, "readOnly"), prompt, sessionDir: f"{directory}/pi-sessions",
    resultPath: output.display(), controlPath: f"{stem}.steer.ndjson", receiptPath: f"{stem}.steer-receipts.ndjson",
  }
  if prior != null {
    job["priorSessionFile"] = prior.session_file
    job["priorRunId"] = prior.run_id
  }
  private_file(fp"{stem}.job.json", json.encode(job)?)?
  let worker = admission.worker(xsh_program.argv("pi_host.xsh", given: [f"{stem}.job.json"])?, admission.leaf_of("pi", output), environment(keys, provider == data.DirectApiProvider)?)?
  let pid = admission.start(worker, fp"{lane.worktree}", directory, errors:, hint: f"See {errors}.")?
  guard let proc_start = process_table.start_time(pid) else {
    let _ = process.kill_group(pid, signal: "KILL")
    return Err(refused("Cannot record Pi SDK worker process identity"))
  }
  Ok({pid, output: output.display(), errors: errors.display(), control: f"{stem}.steer.ndjson", receipts: f"{stem}.steer-receipts.ndjson",
      started_at: records.iso(time.now())?, proc_start})
}

# A record that says it is admitting covers the time in which a worker may run without being recorded.
proc dispatch(lane: lane_git.Lane, saved: Map[Any], prompt: Str, deadline: Int?) -> Result[Unit, Error] {
  var record = saved
  let prior = prior_of(lane.state_directory, record)?
  record["admitting"] = true
  save(lane.state_directory, record)?
  loop {
    match launched(lane, record, prompt, prior) {
      Ok(ran) => {
        record["run"] = ran
        record["admitting"] = false
        return save(lane.state_directory, record)
      }
      Err(failure) => {
        continue when deadline != null and admission.may_retry(failure, deadline ?? 0)?
        if prior == null or failure is admission.AdmissionError {
          record["admitting"] = false
          save(lane.state_directory, record)?
        }
        return Err(failure)
      }
    }
  }
}

## Creates a Pi session and starts its worker, waiting for room on the host until DEADLINE when there is one. Returns the session's ID.
export proc start(request: Request, deadline: Int?) -> Result[Str, Error] {
  let id = f"ses_{records.uuid()?.replace("-", with: "")}"
  let target = request.target
  let record: Map[Any] = {
    id, cwd: request.lane.worktree, title: request.title, model: session_record.pi_model(target), readOnly: request.read_only,
  }
  save(request.lane.state_directory, record)?
  match dispatch(request.lane, record, request.prompt, deadline) {
    Ok(_) => Ok(id)
    Err(failure) => {
      return Err(failure) when failure is admission.AdmissionError
      Err(WorkerError.Uncertain(f"Pi session {id} created but prompt admission failed: {failure.message}. Inspect before retrying."))
    }
  }
}

## Refuses to continue a session that is not this worktree's or still runs, without any effect.
export proc preflight_resume(cwd: Str, id: Str, target: session_record.Target) -> Result[Unit, Error] {
  let found = pi_run.owned(cwd, id, target)?
  return Err(refused("Worker is running or has queued input; do not enqueue competing feedback")) when pi_run.standing(found.record).state == "running"
  Ok()
}

## Continues an ended session with the parent's feedback.
export proc resume(cwd: Str, id: Str, target: session_record.Target, feedback: Str, deadline: Int?) -> Result[Unit, Error] {
  let found = pi_run.owned(cwd, id, target)?
  dispatch(found.lane, found.record, f"Parent feedback (same scope and write boundaries):\n{feedback}", deadline)
}

pure receipt_in(written: Str, request_id: Str) -> Map[Any]? {
  for line in written.split("\n") {
    let entry = records.object(json.decode(line) ?? null) ?? {}
    return entry when records.field(entry, "id") == request_id
  }
  null
}

## Whether a Pi session's worker took a steer that did not answer in time: true or false once it has said so, or null.
export proc steer_receipt(directory: Path, id: Str, request_id: Str) -> Bool? {
  let record = records.object(records.read(directory / f"{id}.pi.json") ?? null) ?? {}
  let receipts = records.text(records.object(records.field(record, "run")) ?? {}, "receipts") ?? ""
  return null when receipts == ""
  let found = receipt_in(records.read_file(fp"{receipts}") ?? "", request_id)
  if found == null { null } else { records.field(found, "ok") == true }
}

## Passes a note to a running session's worker and waits a moment, at most until the epoch time DEADLINE_MS, for its answer.
export proc steer(cwd: Str, id: Str, target: session_record.Target, note: Str, deadline_ms: Int) -> Result[Receipt, Error] {
  let found = pi_run.owned(cwd, id, target)?
  let ran = records.object(records.field(found.record, "run")) ?? {}
  let control = records.text(ran, "control") ?? ""
  let receipts = records.text(ran, "receipts") ?? ""
  return Err(refused("Pi worker has no steering channel")) when control == "" or receipts == ""
  return Err(refused("Pi worker is not running; use worker_resume for a finished session")) when pi_run.standing(found.record).state != "running"
  let request_id = records.uuid()?
  records.append(fp"{control}", {id: request_id, message: f"PARENT STEERING (same scope and write boundaries):\n{note}"})?
  let own = time.now() + STEER_WAIT_MS
  let deadline = if deadline_ms < own { deadline_ms } else { own }
  while time.now() < deadline {
    let answer = receipt_in(records.read_file(fp"{receipts}") ?? "", request_id)
    if answer != null {
      if records.field(answer, "ok") != true {
        return Err(refused(f"pi-subagents RPC rejected steer: {records.text(answer, "error") ?? "unknown error"}"))
      }
      return Ok(Receipt(request_id:, accepted: true, answer: records.object(records.field(answer, "data")) ?? {}))
    }
    time.sleep(100ms)?
  }
  Ok(Receipt(request_id:, accepted: false, answer: {delivery_status: "pending"}))
}

pure with_survivors(record: Map[Any], tree: process_tree.Tree?) -> Map[Any] {
  let ran = records.object(records.field(record, "run")) ?? {}
  let root = records.integer(ran, "pid") ?? 0
  let others = if tree == null { [] } else { [member for {value: member} in tree.members if member.pid != root] }
  var saved = record
  saved["run"] = if others == [] { ran.remove("tree") } else { ran.set("tree", others) }
  saved
}

pure members_of(ran: Map[Any]) -> List[process_tree.Member] {
  var found: List[process_tree.Member] = []
  for value in records.field(ran, "tree").require(List[Any]) ?? [] {
    let entry = records.object(value) ?? {}
    let pid = records.integer(entry, "pid") ?? 0
    let proc_start = records.text(entry, "proc_start") ?? ""
    if pid > 0 and proc_start != "" { found += [process_tree.Member(pid:, proc_start:, ppid: records.integer(entry, "ppid"), pgid: records.integer(entry, "pgid"))] }
  }
  found
}

## Ends a session's worker and every process it started; false unless all of them are known to have ended. Those that remain stay recorded,
## so that the session counts as running while one of them can still edit the worktree.
export proc cancel(cwd: Str, id: Str, target: session_record.Target) -> Result[Bool, Error] {
  let found = pi_run.owned(cwd, id, target)?
  let directory = found.lane.state_directory
  guard let ran = records.object(records.field(found.record, "run")) else { return Ok(false) }
  let tree = process_tree.find(records.integer(ran, "pid") ?? 0, records.text(ran, "proc_start"), members_of(ran))
  return Ok(false) when tree == null
  let noted = save(directory, with_survivors(found.record, tree))
  let ended = process_tree.end(tree)
  let updated = save(directory, with_survivors(found.record, if ended.gone { null } else { ended.tree }))
  if !ended.gone and noted is Err(_) { updated? }
  Ok(ended.gone)
}

## Whether a Pi worker in a worktree runs, or may run because its start was cut off before it was recorded.
export proc may_be_live(directory: Path, worktree: Str) -> Result[Bool, Error] {
  for entry in fs.children(directory)? {
    continue when !RECORD_NAME.matches(entry.name)
    let record = records.read(entry.path)?.require(Map[Any])?
    continue when records.field(record, "cwd") != worktree
    return Ok(true) when pi_run.standing(record).state in ["running", "blocked_transition"]
  }
  Ok(false)
}
