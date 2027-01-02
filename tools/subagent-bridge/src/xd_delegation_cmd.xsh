##! One short XD store owner for the bridge's durable delegation records: `xd.lease` claims and releases and
##! `xd.worker` launch, supervision and compensated stop, driven through `xd.delegate` from the XD checkout.
##!
##!   xd_delegation_cmd.xsh OP STORE SPEC_JSON
##!
##! OP is ensure, launch, wait, release or cancel. Prints one JSON object on stdout; a refusal or failure
##! prints {"error": "..."} and exits 1. The caller sets XSH_MODULE_PATH with the XD checkout on it.

use json
use process
use time
use xd.delegate
use xd.gate
use xd.model
use xd.runtime as xdrt

## A worker checkpoint phase as xd.worker records it.
enum Phase: Str {
  Launching = "launching", Running = "running", Checking = "checking", Stopping = "stopping",
  Exited = "exited", Stopped = "stopped", Failed = "failed", Cancelled = "cancelled",
}

proc phase_of(text: Str) -> Result[Phase, Error] {
  if text == "launching" { return Ok(.Launching) }
  if text == "running" { return Ok(.Running) }
  if text == "checking" { return Ok(.Checking) }
  if text == "stopping" { return Ok(.Stopping) }
  if text == "exited" { return Ok(.Exited) }
  if text == "stopped" { return Ok(.Stopped) }
  if text == "failed" { return Ok(.Failed) }
  if text == "cancelled" { return Ok(.Cancelled) }
  fail f"unknown xd.worker phase {text}"
}

pure text_of(fields: Map[Any], key: Str) -> Str? {
  if let Ok(value) = (fields.get(key) ?? null).require(Str) { return value }
  null
}

pure int_of(fields: Map[Any], key: Str) -> Int? {
  if let Ok(value) = (fields.get(key) ?? null).require(Int) { return value }
  null
}

pure bool_of(fields: Map[Any], key: Str) -> Bool {
  if let Ok(value) = (fields.get(key) ?? null).require(Bool) { return value }
  false
}

proc need_text(fields: Map[Any], key: Str, label: Str) -> Result[Str, Error] {
  guard let value = text_of(fields, key) else { fail f"{label} is required" }
  Ok(value)
}

proc need_strings(fields: Map[Any], key: Str, label: Str) -> Result[List[Str], Error] {
  guard let items = (fields.get(key) ?? null).require(List[Any]) else { fail f"{label} must be an array of strings" }
  var words: List[Str] = []
  for item in items {
    guard let word = item.require(Str) else { fail f"{label} must be an array of strings" }
    words += [word]
  }
  Ok(words)
}

pure map_of(value: Any) -> Map[Any] {
  if let Ok(fields) = value.require(Map[Any]) { return fields }
  {}
}

pure verdict_name(verdict: model.Verdict?) -> Str {
  if let found = verdict {
    if found == .Completed { return "completed" }
    if found == .Failed { return "failed" }
    if found == .Cancelled { return "cancelled" }
    if found == .Faulted { return "faulted" }
  }
  ""
}

pure delivery_name(delivery: xdrt.Delivery) -> Str {
  if delivery == .Delivered { return "delivered" }
  if delivery == .Repeated { return "duplicate" }
  if delivery == .Differs { return "conflict" }
  if delivery == .Shut { return "closed" }
  if delivery == .Missing { return "not-found" }
  "full"
}

pure admission_name(admission: xdrt.Admission) -> Str {
  if admission == .Admitted { return "admitted" }
  if admission == .Duplicate { return "duplicate" }
  if admission == .Conflict { return "conflict" }
  "full"
}

proc open_store(store: Path) -> Result[xdrt.Owner, Error] {
  let parent = store.parent()
  if !(parent.exists() ?? false) {
    parent.mkdir(parents: true)?
    parent.chmod(0o700)?
  }
  xdrt.open(store, delegate.kinds())
}

proc row_of(owner: xdrt.Owner, id: Str) -> Result[xdrt.Row, Error] {
  let row = xdrt.inspect(owner.db, id)?
  guard let found = row else { fail f"xd task {id} is missing" }
  Ok(found)
}

proc lease_of_row(row: xdrt.Row) -> Result[delegate.LeaseState, Error] {
  guard let text = row.checkpoint else { fail f"xd lease {row.id} has no committed state" }
  Ok(json.decode(text)?.require(delegate.LeaseState)?)
}

pure lease_map(name: Str, state: delegate.LeaseState) -> Map[Any] {
  {name: name, state: state.state, epoch: state.epoch, holder: state.holder, target: state.target, base: state.base,
   writable: state.writable, branch: state.branch, refused: state.refused, claimed_at: state.claimed_at}
}

proc worker_state_of(row: xdrt.Row) -> Result[delegate.WorkerState, Error] {
  guard let text = row.checkpoint else { fail f"xd worker {row.id} has no committed state" }
  Ok(json.decode(text)?.require(delegate.WorkerState)?)
}

proc worker_input_of(row: xdrt.Row) -> Result[delegate.WorkerInput, Error] {
  Ok(json.decode(row.input)?.require(delegate.WorkerInput)?)
}

# Whether PID and START still name the same live process in the host table.
proc identity_alive(pid: Int?, start: Int?) -> Bool {
  if pid == null or start == null { return false }
  let want_pid = pid ?? 0
  let want_start = start ?? 0
  let listed = process.list() ?? { |_| return false }
  for row in listed {
    if row.pid == want_pid {
      if row.status.starts_with("Z") or row.status.starts_with("X") { return false }
      return row.start_time_ms == want_start
    }
  }
  false
}

proc process_alive(pid: Int) -> Bool {
  if pid <= 0 { return false }
  let listed = process.list() ?? { |_| return true }
  for row in listed {
    if row.pid == pid { return !(row.status.starts_with("Z") or row.status.starts_with("X")) }
  }
  false
}

proc child_workers(owner: xdrt.Owner, lease: Str) -> Result[List[xdrt.Row], Error] {
  let prefix = f"{lease}/"
  var found: List[xdrt.Row] = []
  var after = prefix
  loop {
    let page = xdrt.list(owner.db, after: after, limit: 100, finished: true)?
    break when page.is_empty()
    var stop = false
    for row in page {
      if row.id.starts_with(prefix) {
        if row.kind == delegate.WORKER_KIND { found += [row] }
      } else {
        stop = true
      }
    }
    break when stop or page.len() < 100
    after = page[-1].id
  }
  Ok(found)
}

proc lease_snapshot_in(db: SqliteDb, name: Str) -> Result[delegate.LeaseState?, Error] {
  let row = xdrt.inspect(db, name)?
  if let found = row {
    if found.phase == .Done { return Ok(null) }
    return Ok(lease_of_row(found)?)
  }
  Ok(null)
}

proc lease_snapshot(store: Path, name: Str) -> Result[delegate.LeaseState?, Error] {
  if !(store.exists() ?? false) { return Ok(null) }
  let visit = match gate.enter(store) {
    Ok(found) => found,
    Err(failure) => {
      if failure is model.XdError.Held { return Ok(null) }
      return Err(failure)
    }
  }
  let result = lease_snapshot_in(visit.db, name)
  let _ = gate.leave(visit)
  result
}

proc open_or_refuse(store: Path, lease: Str, holder: Str) -> Result[xdrt.Owner, Error] {
  match open_store(store) {
    Ok(owner) => Ok(owner),
    Err(failure) => {
      if failure is model.XdError.Held {
        match lease_snapshot(store, lease) {
          Ok(found) => {
            if let state = found {
              if state.state == "held" and state.holder != holder {
                fail f"Worktree already has active worker {state.holder ?? "another holder"} (xd lease {lease}, epoch {state.epoch})"
              }
              if state.state == "held" {
                fail f"xd lease {lease} is held by {holder} at epoch {state.epoch}, and the XD store has another owner"
              }
            }
          }
          Err(_) => ()
        }
        fail f"the XD store has another owner ({failure.message})"
      }
      Err(failure)
    }
  }
}

proc ensure_lease(owner: xdrt.Owner, spec: Map[Any], scope_ok: Bool, reason: Str?) -> Result[delegate.LeaseState, Error] {
  let cwd = need_text(spec, "cwd", "cwd")?
  let holder = need_text(spec, "holder", "holder")?
  let target = need_text(spec, "target", "target")?
  let base = need_text(spec, "base", "base")?
  let writable = need_strings(spec, "writable", "writable")?
  let branch = text_of(spec, "branch")
  let name = delegate.lease_name(cwd)
  let now = time.now()
  let row = xdrt.inspect(owner.db, name)?
  if let found = row {
    if found.phase == .Done {
      fail f"xd lease {name} has ended ({verdict_name(found.verdict)}); a finished lease record cannot be reclaimed"
    }
    let state = lease_of_row(found)?
    if state.state == "held" {
      if state.holder == holder { return Ok(state) }
      fail f"Worktree already has active worker {state.holder ?? "another holder"} (xd lease {name}, epoch {state.epoch})"
    }
    let claim = delegate.Claim(v: 1, holder: holder, target: target, base: base, writable: writable, branch: branch,
                               scope_ok: scope_ok, reason: reason)
    let delivered = delegate.send(owner.db, name, delegate.LeaseCommand(v: 1, kind: "claim", body: claim), now)?
    if delivered != .Delivered { fail f"xd lease {name} did not accept a claim command ({delivery_name(delivered)})" }
    let _ = delegate.drive(owner, name, delegate.Options(stop_on_idle: true, store_path: null))?
    let after = lease_of_row(row_of(owner, name)?)?
    if after.state != "held" { fail f"xd lease {name} claim refused: {after.refused ?? "scope refused"}" }
    if after.holder != holder { fail f"xd lease {name} was claimed by {after.holder ?? "another holder"}" }
    return Ok(after)
  }
  let input = delegate.LeaseInput(v: 1, cwd: cwd, holder: holder, target: target, base: base, writable: writable, branch: branch,
                                  scope_ok: scope_ok, reason: reason)
  let admitted = xdrt.submit(owner.db, model.Child(name: name, kind: delegate.LEASE_KIND, version: delegate.VERSION, input: input), now)?
  if admitted != .Admitted { fail f"xd lease {name} could not be created ({admission_name(admitted)})" }
  let _ = delegate.drive(owner, name, delegate.Options(stop_on_idle: true, store_path: null))?
  let after = lease_of_row(row_of(owner, name)?)?
  if after.state != "held" { fail f"xd lease {name} claim refused: {after.refused ?? "scope refused"}" }
  if after.holder != holder { fail f"xd lease {name} was claimed by {after.holder ?? "another holder"}" }
  Ok(after)
}

proc op_ensure(store: Path, spec: Map[Any]) -> Result[Map[Any], Error] {
  let cwd = need_text(spec, "cwd", "cwd")?
  let holder = need_text(spec, "holder", "holder")?
  let name = delegate.lease_name(cwd)
  let scope_ok = bool_of(spec, "scope_ok")
  let reason = text_of(spec, "reason")
  let owner = open_or_refuse(store, name, holder)?
  defer { let _ = xdrt.close(owner) }
  let state = ensure_lease(owner, spec, scope_ok, reason)?
  Ok({lease: lease_map(name, state)})
}

proc op_launch(store: Path, spec: Map[Any]) -> Result[Map[Any], Error] {
  let cwd = need_text(spec, "cwd", "cwd")?
  let holder = need_text(spec, "holder", "holder")?
  let argv = need_strings(spec, "argv", "argv")?
  let log = need_text(spec, "log", "log")?
  let poll_ms = int_of(spec, "poll_ms") ?? 1000
  let name = delegate.lease_name(cwd)
  let owner = open_or_refuse(store, name, holder)?
  defer { let _ = xdrt.close(owner) }
  let _ = ensure_lease(owner, spec, true, null)?
  var adopted: Map[Any]? = null
  loop {
    let children = child_workers(owner, name)?
    var candidate: xdrt.Row? = null
    for row in children {
      if row.phase != .Done {
        let input = worker_input_of(row)?
        if input.holder == holder {
          candidate = row
          break
        }
      }
    }
    guard let found = candidate else { break }
    let initial = worker_state_of(found)?
    let phase = phase_of(initial.phase)?
    var drive_dead = false
    if phase == .Launching or phase == .Checking or phase == .Stopping {
      let _ = delegate.drive(owner, found.id, delegate.Options(stop_on_idle: true, store_path: null))?
      let after = row_of(owner, found.id)?
      if after.phase == .Done {
        let _ = ensure_lease(owner, spec, true, null)?
        continue
      }
      let state = worker_state_of(after)?
      if identity_alive(state.pid, state.start) {
        adopted = worker_map(found.id, found.name, state.phase, state.pid, state.start, after.due, true)
        break
      }
      drive_dead = true
    } else {
      if identity_alive(initial.pid, initial.start) {
        adopted = worker_map(found.id, found.name, initial.phase, initial.pid, initial.start, found.due, true)
        break
      }
      drive_dead = true
    }
    if drive_dead {
      let _ = delegate.drive(owner, found.id, delegate.Options(stop_on_idle: false, store_path: null))?
      let _ = ensure_lease(owner, spec, true, null)?
    }
  }
  if let worker = adopted {
    let lease_state = lease_of_row(row_of(owner, name)?)?
    return Ok({lease: lease_map(name, lease_state), worker: worker, created: false})
  }
  let children = child_workers(owner, name)?
  let taken = [row.id for row in children]
  var index = 1
  var chosen = ""
  loop {
    let candidate = f"w{index}"
    if f"{name}/{candidate}" not in taken {
      chosen = candidate
      break
    }
    index += 1
  }
  let worker_id = f"{name}/{chosen}"
  let request = delegate.WorkerRequest(v: 1, name: chosen, argv: argv, cwd: cwd, log: log, poll_ms: poll_ms)
  let delivered = delegate.send(owner.db, name, delegate.LeaseCommand(v: 1, kind: "worker", body: request), time.now())?
  if delivered != .Delivered { fail f"xd lease {name} did not accept a worker command ({delivery_name(delivered)})" }
  let _ = delegate.drive(owner, name, delegate.Options(stop_on_idle: true, store_path: null))?
  let row = xdrt.inspect(owner.db, worker_id)?
  guard let found = row else {
    let after = lease_of_row(row_of(owner, name)?)?
    fail f"xd worker {worker_id} was not created: {after.refused ?? "the worker command was refused"}"
  }
  if found.phase == .Done {
    let report = delegate.drive(owner, worker_id, delegate.Options(stop_on_idle: true, store_path: null))?
    let outcome = map_of(report.outcome)
    let note = records_note(outcome)
    fail f"xd worker {worker_id} ended before running: {note}"
  }
  let state = worker_state_of(found)?
  guard let pid = state.pid else { fail f"xd worker {worker_id} records no pid (phase {state.phase})" }
  guard let start = state.start else { fail f"xd worker {worker_id} records no process start (phase {state.phase})" }
  let lease_state = lease_of_row(row_of(owner, name)?)?
  Ok({lease: lease_map(name, lease_state),
      worker: worker_map(worker_id, chosen, state.phase, pid, start, found.due, true),
      created: true})
}

pure records_note(outcome: Map[Any]) -> Str {
  if let note = text_of(outcome, "note") { return note }
  if let phase = text_of(outcome, "phase") { return f"phase {phase}" }
  "the launch did not settle"
}

pure worker_map(id: Str, name: Str, phase: Str, pid: Int?, start: Int?, due: Int?, alive: Bool) -> Map[Any] {
  {id: id, name: name, phase: phase, pid: pid, start: start, due: due, alive: alive}
}

proc lease_value(owner: xdrt.Owner, lease: Str) -> Result[Any, Error] {
  let row = xdrt.inspect(owner.db, lease)?
  if let found = row {
    if found.phase != .Done { return Ok(lease_map(lease, lease_of_row(found)?)) }
  }
  Ok(null)
}

proc op_wait(store: Path, spec: Map[Any]) -> Result[Map[Any], Error] {
  let worker = need_text(spec, "worker", "worker")?
  let lease = need_text(spec, "lease", "lease")?
  let parent = int_of(spec, "parent") ?? 0
  let deadline = int_of(spec, "deadline") ?? 0
  loop {
    if parent > 0 and !process_alive(parent) { fail "the bridge process that started this wait is gone" }
    if deadline > 0 and time.now() >= deadline { fail f"xd worker {worker} did not finish before its deadline" }
    let owner = match open_store(store) {
      Ok(found) => found,
      Err(failure) => {
        if failure is model.XdError.Held {
          let _ = time.sleep(50ms)
          continue
        }
        return Err(failure)
      }
    }
    let row = xdrt.inspect(owner.db, worker)?
    if row == null {
      let _ = xdrt.close(owner)
      fail f"xd worker {worker} is missing"
    }
    let report = delegate.drive(owner, worker, delegate.Options(stop_on_idle: true, store_path: null))?
    let after = xdrt.inspect(owner.db, worker)?
    let lease_now = lease_value(owner, lease)?
    let _ = xdrt.close(owner)
    if let found = after {
      if found.phase == .Done {
        return Ok({verdict: verdict_name(report.verdict), outcome: map_of(report.outcome), lease: lease_now})
      }
    }
    let _ = time.sleep(100ms)
  }
  fail "unreachable"
}

proc op_release(store: Path, spec: Map[Any]) -> Result[Map[Any], Error] {
  let cwd = need_text(spec, "cwd", "cwd")?
  let holder = need_text(spec, "holder", "holder")?
  let wanted = int_of(spec, "epoch")
  let name = delegate.lease_name(cwd)
  if !(store.exists() ?? false) { return Ok({released: false, lease: null}) }
  let owner = match open_store(store) {
    Ok(found) => found,
    Err(failure) => {
      if failure is model.XdError.Held { return Ok({released: false, lease: null}) }
      return Err(failure)
    }
  }
  defer { let _ = xdrt.close(owner) }
  let row = xdrt.inspect(owner.db, name)?
  guard let found = row else { return Ok({released: false, lease: null}) }
  if found.phase == .Done { return Ok({released: false, lease: null}) }
  let state = lease_of_row(found)?
  if state.state != "held" or state.holder != holder { return Ok({released: false, lease: lease_map(name, state)}) }
  if wanted != null and state.epoch != (wanted ?? 0) { return Ok({released: false, lease: lease_map(name, state)}) }
  let release = delegate.Release(v: 1, epoch: state.epoch, holder: holder)
  let delivered = delegate.send(owner.db, name, delegate.LeaseCommand(v: 1, kind: "release", body: release), time.now())?
  if delivered != .Delivered { fail f"xd lease {name} did not accept a release command ({delivery_name(delivered)})" }
  let _ = delegate.drive(owner, name, delegate.Options(stop_on_idle: true, store_path: null))?
  let after = lease_of_row(row_of(owner, name)?)?
  Ok({released: after.state == "free", lease: lease_map(name, after)})
}

proc op_cancel(store: Path, spec: Map[Any]) -> Result[Map[Any], Error] {
  let worker = text_of(spec, "worker")
  let task = need_text(spec, "task", "task")?
  let reason = need_text(spec, "reason", "reason")?
  let cwd = text_of(spec, "cwd")
  let holder = text_of(spec, "holder")
  let epoch = int_of(spec, "epoch")
  if !(store.exists() ?? false) { fail f"the XD store {store} is missing" }
  var marked = false
  var was_live = false
  if store.exists() ?? false {
    let visit = match gate.enter(store) {
      Ok(found) => found,
      Err(failure) => {
        if failure is model.XdError.Held { return Ok({marked: false, settled: false, was_live: false, note: "the XD store is busy with another visitor"}) }
        return Err(failure)
      }
    }
    if let id = worker {
      let row = xdrt.inspect(visit.db, id)?
      if let found = row {
        if found.phase != .Done and found.cancelled == 0 { was_live = true }
        let answer = xdrt.cancel(visit.db, id, reason)?
        if answer != .Nowhere { marked = true }
      }
    }
    let answer = xdrt.cancel(visit.db, task, reason)?
    if answer != .Nowhere { marked = true }
    let _ = gate.leave(visit)
  }
  let owner = match open_store(store) {
    Ok(found) => found,
    Err(failure) => {
      if failure is model.XdError.Held {
        return Ok({marked: marked, settled: false, was_live: was_live, verdict: null, outcome: null, lease: null,
                   note: "the XD store owner is running; the worker stop runs when it releases the store"})
      }
      return Err(failure)
    }
  }
  defer { let _ = xdrt.close(owner) }
  var verdict: Any = null
  var outcome: Any = null
  if let id = worker {
    let row = xdrt.inspect(owner.db, id)?
    if let found = row {
      let settings = delegate.Options(stop_on_idle: found.phase == .Done, store_path: null)
      let report = delegate.drive(owner, id, settings)?
      verdict = verdict_name(report.verdict)
      outcome = map_of(report.outcome)
    }
  }
  var lease_now: Any = null
  if let name_cwd = cwd {
    if let who = holder {
      let name = delegate.lease_name(name_cwd)
      let row = xdrt.inspect(owner.db, name)?
      if let found = row {
        if found.phase != .Done {
          let state = lease_of_row(found)?
          if state.state == "held" and state.holder == who and (epoch == null or state.epoch == (epoch ?? 0)) {
            let release = delegate.Release(v: 1, epoch: state.epoch, holder: who)
            let delivered = delegate.send(owner.db, name, delegate.LeaseCommand(v: 1, kind: "release", body: release), time.now())?
            if delivered == .Delivered { let _ = delegate.drive(owner, name, delegate.Options(stop_on_idle: true, store_path: null))? }
          }
          let after_row = xdrt.inspect(owner.db, name)?
          if let after = after_row {
            if after.phase != .Done { lease_now = lease_map(name, lease_of_row(after)?) }
          }
        }
      }
    }
  }
  Ok({marked: marked, settled: true, was_live: was_live, verdict: verdict, outcome: outcome, lease: lease_now, note: null})
}

proc dispatch(op: Str, store: Path, spec: Map[Any]) -> Result[Map[Any], Error] {
  if op == "ensure" { return op_ensure(store, spec) }
  if op == "launch" { return op_launch(store, spec) }
  if op == "wait" { return op_wait(store, spec) }
  if op == "release" { return op_release(store, spec) }
  if op == "cancel" { return op_cancel(store, spec) }
  fail f"unknown xd delegation operation {op}"
}

match args {
  [op, store, spec_text] => {
    match dispatch(op, fp"{store}", json.decode(spec_text)?.require(Map[Any])?) {
      Ok(value) => { print (json.encode(value)?) }
      Err(cause) => {
        print (json.encode({error: cause.message})?)
        exit 1
      }
    }
  }
  else => {
    eprint "usage: xd_delegation_cmd.xsh OP STORE SPEC_JSON"
    exit 2
  }
}
