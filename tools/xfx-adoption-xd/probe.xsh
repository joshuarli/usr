##! Store-level probes for XD's durable delegation records on the fixture's real XD store: lease claim,
##! release and takeover rules, worker exit status, poll deadlines, Once launch reconciliation by process
##! identity and identity-checked stop compensation.
##!
##!   probe.xsh all STORE TMP
##!   probe.xsh claim-worktree STORE WORKTREE BASE BRANCH
##!   probe.xsh try-release STORE WORKTREE HOLDER EPOCH
##!   probe.xsh release STORE WORKTREE HOLDER EPOCH
##!
##! Prints one JSON object on stdout; failures print {"error": "..."} and exit 1.

use json
use process
use time
use xd.delegate
use xd.gate
use xd.model
use xd.runtime as xdrt

const BASE = "0123456789abcdef0123456789abcdef01234567"

proc check(condition: Bool, message: Str) -> Result[Unit, Error] {
  if !condition { fail message }
  Ok(())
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

pure map_of(value: Any) -> Map[Any] {
  if let Ok(fields) = value.require(Map[Any]) { return fields }
  {}
}

proc drive_idle(owner: xdrt.Owner, name: Str) -> Result[delegate.Report, Error] {
  delegate.drive(owner, name, delegate.Options(stop_on_idle: true, store_path: null))
}

proc drive_done(owner: xdrt.Owner, name: Str) -> Result[delegate.Report, Error] {
  delegate.drive(owner, name, delegate.Options(stop_on_idle: false, store_path: null))
}

proc row_of(owner: xdrt.Owner, name: Str) -> Result[xdrt.Row, Error] {
  let row = xdrt.inspect(owner.db, name)?
  guard let found = row else { fail f"xd task {name} is missing" }
  Ok(found)
}

proc lease_state(owner: xdrt.Owner, name: Str) -> Result[delegate.LeaseState, Error] {
  let row = row_of(owner, name)?
  guard let text = row.checkpoint else { fail f"xd lease {name} has no committed state" }
  Ok(json.decode(text)?.require(delegate.LeaseState)?)
}

proc worker_state(owner: xdrt.Owner, name: Str) -> Result[delegate.WorkerState, Error] {
  let row = row_of(owner, name)?
  guard let text = row.checkpoint else { fail f"xd worker {name} has no committed state" }
  Ok(json.decode(text)?.require(delegate.WorkerState)?)
}

proc send_lease(db: SqliteDb, name: Str, kind: Str, body: Any, now: Int) -> Result[Unit, Error] {
  let delivered = delegate.send(db, name, delegate.LeaseCommand(v: 1, kind: kind, body: body), now)?
  if delivered != .Delivered { fail f"lease command {kind} was not delivered: {delivered}" }
  Ok(())
}

proc hold_lease(owner: xdrt.Owner, cwd: Str, holder: Str) -> Result[Str, Error] {
  let name = delegate.lease_name(cwd)
  let input = delegate.LeaseInput(v: 1, cwd: cwd, holder: holder, target: "/work/target", base: BASE, writable: ["src"],
                                  branch: "lane-1", scope_ok: true, reason: null)
  let admitted = xdrt.submit(owner.db, model.Child(name: name, kind: delegate.LEASE_KIND, version: delegate.VERSION, input: input), time.now())?
  if admitted != .Admitted { fail f"lease {name} was not admitted: {admitted}" }
  let _ = drive_idle(owner, name)?
  let state = lease_state(owner, name)?
  if state.state != "held" { fail f"lease {name} was not held: {state.state}" }
  Ok(name)
}

proc claim_of(holder: Str, scope_ok: Bool = true, reason: Str? = null) -> delegate.Claim {
  delegate.Claim(v: 1, holder: holder, target: "/work/target", base: BASE, writable: ["src"], branch: "lane-1",
                 scope_ok: scope_ok, reason: reason)
}

proc takeover_of(holder: Str, epoch: Int, scope_ok: Bool = true, reason: Str? = null) -> delegate.Takeover {
  delegate.Takeover(v: 1, epoch: epoch, holder: holder, target: "/work/target", base: BASE, writable: ["src"], branch: "lane-1",
                    scope_ok: scope_ok, reason: reason)
}

proc add_worker(owner: xdrt.Owner, lease: Str, name: Str, argv: List[Str], cwd: Str, log: Str, poll_ms: Int) -> Result[Str, Error] {
  let request = delegate.WorkerRequest(v: 1, name: name, argv: argv, cwd: cwd, log: log, poll_ms: poll_ms)
  send_lease(owner.db, lease, "worker", request, time.now())?
  let _ = drive_idle(owner, lease)?
  let id = f"{lease}/{name}"
  let _ = row_of(owner, id)?
  Ok(id)
}

proc marker_count(marker: Str) -> Int {
  var count = 0
  let listed = process.list() ?? { |_| return 0 }
  for row in listed {
    if marker in row.argv { count += 1 }
  }
  count
}

proc process_alive(pid: Int) -> Bool {
  match process.kill(pid, signal: "0") {
    Ok(_) => true,
    Err(failure) => failure.errno == 1
  }
}

proc wait_gone(pid: Int, limit_ms: Int) -> Bool {
  let deadline = time.now() + limit_ms
  loop {
    if !process_alive(pid) { return true }
    if time.now() >= deadline { return false }
    let _ = time.sleep(20ms)
  }
  false
}

proc next_perform(owner: xdrt.Owner, now: Int) -> Result[xdrt.Effect, Error] {
  let turn = xdrt.next(owner, now)?
  match turn {
    xdrt.Perform(effect) => Ok(effect),
    else => fail "expected a Perform turn"
  }
}

proc commit_step(owner: xdrt.Owner, view: xdrt.View, step: model.Step, now: Int) -> Result[Unit, Error] {
  match xdrt.commit(owner, view, step, now)? {
    xdrt.Committed(_) => Ok(()),
    xdrt.Broke(_, why) => fail f"xd refused the step: {why}"
  }
}

proc settle_step(owner: xdrt.Owner, effect: xdrt.Effect, finding: model.Finding, now: Int) -> Result[Unit, Error] {
  let _ = xdrt.settle(owner, effect, finding, now)?
  Ok(())
}

proc stop_payload_pid(owner: xdrt.Owner, pid: Int, start: Int) -> Result[delegate.StopApplied, Error] {
  let effect = xdrt.Effect(task: "probe-stop", number: 1, key: "probe-stop-key", operation: "worker.stop",
                           payload: delegate.StopPayload(v: 1, pid: pid, start: start), attempt: 1, probe: 0, fence: 0, ticket: 0, note: null)
  let finding = delegate.perform(effect)?
  let value = if let .Applied(inner) = finding { inner } else { fail "the stop effect did not apply" }
  Ok(value.require(delegate.StopApplied)?)
}

proc probe_all(store: Path, tmp: Path) -> Result[Map[Any], Error] {
  let owner = xdrt.open(store, delegate.kinds())?
  # Lease laws: one holder per worktree, epoch and holder checked release and takeover, refused scope.
  let lease_a = delegate.lease_name("/work/probe-lease-a")
  let input_a = delegate.LeaseInput(v: 1, cwd: "/work/probe-lease-a", holder: "h-a", target: "/work/target", base: BASE, writable: ["src"],
                                    branch: "lane-1", scope_ok: true, reason: null)
  let admitted_a = xdrt.submit(owner.db, model.Child(name: lease_a, kind: delegate.LEASE_KIND, version: delegate.VERSION, input: input_a), time.now())?
  check(admitted_a == .Admitted, "the probe lease was not admitted")?
  let _ = drive_idle(owner, lease_a)?
  let first = lease_state(owner, lease_a)?
  check(first.state == "held" and first.holder == "h-a" and first.epoch == 1, "the claim did not commit held at epoch 1")?
  check(first.target == "/work/target" and first.base == BASE and first.writable == ["src"] and first.branch == "lane-1" and first.claimed_at != null,
        "the claim did not commit the lane fields together")?
  send_lease(owner.db, lease_a, "release", delegate.Release(v: 1, epoch: 2, holder: "h-a"), time.now())?
  let _ = drive_idle(owner, lease_a)?
  check((lease_state(owner, lease_a)?).state == "held", "a release at a wrong epoch was honoured")?
  send_lease(owner.db, lease_a, "release", delegate.Release(v: 1, epoch: 1, holder: "h-b"), time.now())?
  let _ = drive_idle(owner, lease_a)?
  check((lease_state(owner, lease_a)?).state == "held", "a release by a wrong holder was honoured")?
  send_lease(owner.db, lease_a, "claim", claim_of("h-b"), time.now())?
  let _ = drive_idle(owner, lease_a)?
  let contended = lease_state(owner, lease_a)?
  check(contended.holder == "h-a" and contended.epoch == 1 and contended.refused != null, "a claim on a held lease took it")?
  send_lease(owner.db, lease_a, "release", delegate.Release(v: 1, epoch: 1, holder: "h-a"), time.now())?
  let _ = drive_idle(owner, lease_a)?
  check((lease_state(owner, lease_a)?).state == "free", "the matching release did not free the lease")?
  send_lease(owner.db, lease_a, "claim", claim_of("h-b"), time.now())?
  let _ = drive_idle(owner, lease_a)?
  let second = lease_state(owner, lease_a)?
  check(second.state == "held" and second.holder == "h-b" and second.epoch == 2, "the next claim did not advance the epoch")?
  send_lease(owner.db, lease_a, "release", delegate.Release(v: 1, epoch: 1, holder: "h-a"), time.now())?
  let _ = drive_idle(owner, lease_a)?
  check((lease_state(owner, lease_a)?).holder == "h-b", "a late release by the old holder freed the new claim")?
  send_lease(owner.db, lease_a, "takeover", takeover_of("h-c", 1), time.now())?
  let _ = drive_idle(owner, lease_a)?
  check((lease_state(owner, lease_a)?).holder == "h-b", "a takeover at a stale epoch was honoured")?
  send_lease(owner.db, lease_a, "takeover", takeover_of("h-c", 2), time.now())?
  let _ = drive_idle(owner, lease_a)?
  let taken = lease_state(owner, lease_a)?
  check(taken.state == "held" and taken.holder == "h-c" and taken.epoch == 3, "the takeover did not advance the epoch")?
  send_lease(owner.db, lease_a, "takeover", takeover_of("h-d", 3, false, "outside writable paths"), time.now())?
  let _ = drive_idle(owner, lease_a)?
  let refused_takeover = lease_state(owner, lease_a)?
  check(refused_takeover.holder == "h-c" and refused_takeover.epoch == 3 and refused_takeover.refused == "outside writable paths",
        "a refused takeover changed the holder")?
  send_lease(owner.db, lease_a, "release", delegate.Release(v: 1, epoch: 3, holder: "h-c"), time.now())?
  let _ = drive_idle(owner, lease_a)?
  send_lease(owner.db, lease_a, "claim", claim_of("h-x", false, "outside writable paths"), time.now())?
  let _ = drive_idle(owner, lease_a)?
  let refused_scope = lease_state(owner, lease_a)?
  check(refused_scope.state == "free" and refused_scope.holder == null and refused_scope.refused == "outside writable paths",
        "a refused scope left a held lease")?
  send_lease(owner.db, lease_a, "claim", claim_of("h-e"), time.now())?
  let _ = drive_idle(owner, lease_a)?
  check((lease_state(owner, lease_a)?).epoch == 4, "the claim after a refusal did not advance the epoch")?

  # Worker exit status from <log>.exit, poll observation count and the poll deadline.
  let lease_exit = hold_lease(owner, "/work/probe-exit", "h-w")?
  let exit_log = f"{tmp.display()}/probe-exit.log"
  let exit_worker = add_worker(owner, lease_exit, "w1", ["/bin/sh", "-c", "echo hello; exit 7"], tmp.display(), exit_log, 25)?
  let exit_report = drive_done(owner, exit_worker)?
  let exit_outcome = map_of(exit_report.outcome)
  check(exit_report.verdict == model.Completed and text_of(exit_outcome, "phase") == "exited" and int_of(exit_outcome, "exit") == 7,
        "the worker exit status was not reported from the status file")?
  check(int_of(exit_outcome, "log_bytes") == 6, "the log size was not observed")?
  check((fp"{exit_log}".read_text() ?? "") == "hello\n", "the worker log content is wrong")?
  check(((fp"{exit_log}.exit".read_text() ?? "").trim()) == "7", "the exit status file is wrong")?
  let exit_polls = [entry for entry in xdrt.effects(owner.db, exit_worker)? if entry.operation == "worker.poll"]
  check(exit_polls.len() >= 1, "the worker was not polled")?
  check((lease_state(owner, lease_exit)?).state == "free", "the lease was not released when the worker ended")?

  let lease_slow = hold_lease(owner, "/work/probe-slow", "h-w")?
  let slow_log = f"{tmp.display()}/probe-slow.log"
  let slow_worker = add_worker(owner, lease_slow, "w1", ["/bin/sh", "-c", "sleep 0.3; exit 5"], tmp.display(), slow_log, 50)?
  let slow_row = row_of(owner, slow_worker)?
  check(slow_row.due != null, "the worker was not scheduled on its poll deadline")?
  let started = time.now()
  let slow_report = drive_done(owner, slow_worker)?
  let elapsed = time.now() - started
  let slow_outcome = map_of(slow_report.outcome)
  check(elapsed >= 250, f"the worker ended before its poll deadline elapsed ({elapsed} ms)")?
  check(int_of(slow_outcome, "exit") == 5, "the slow worker exit status is wrong")?
  let slow_polls = [entry for entry in xdrt.effects(owner.db, slow_worker)? if entry.operation == "worker.poll"]
  check(slow_polls.len() >= 2, f"the worker was not polled repeatedly by deadline ({slow_polls.len()} polls)")?

  # Once launch reconciled by process identity: never a second spawn, then stop by identity.
  let lease_recon = hold_lease(owner, "/work/probe-recon", "h-r")?
  let recon_log = f"{tmp.display()}/probe-recon.log"
  let recon_request = delegate.WorkerRequest(v: 1, name: "once", argv: ["/bin/sh", "-c", "sleep 60"], cwd: tmp.display(), log: recon_log, poll_ms: 5000)
  send_lease(owner.db, lease_recon, "worker", recon_request, time.now())?
  # Drive the lease advance, the worker start advance and its launch perform, leaving the effect unsettled.
  let now = time.now()
  let first_turn = xdrt.next(owner, now)?
  match first_turn {
    xdrt.Advance(view) => { commit_step(owner, view, delegate.lease_step(view, now)?, now)? }
    else => { fail "expected the lease advance" }
  }
  let second_turn = xdrt.next(owner, time.now())?
  match second_turn {
    xdrt.Advance(view) => { commit_step(owner, view, delegate.worker_step(view, time.now())?, time.now())? }
    else => { fail "expected the worker start advance" }
  }
  let launch_effect = next_perform(owner, time.now())?
  check(launch_effect.operation == "worker.launch", "the worker start did not create a launch effect")?
  let launch_finding = delegate.perform(launch_effect)?
  let launch_value = if let .Applied(inner) = launch_finding { inner } else { fail "the launch did not apply" }
  let launched = launch_value.require(delegate.LaunchApplied)?
  let recon_worker = f"{lease_recon}/once"
  let marker = f"xd-worker:{launch_effect.key}"
  check(launched.start != null and marker_count(marker) == 1, "the launch did not start one marked process")?
  # Close the owner without settling the launch effect: the next owner must reconcile it by identity.
  let _ = xdrt.close(owner)
  let owner2 = xdrt.open(store, delegate.kinds())?
  let rec_turn = xdrt.next(owner2, time.now())?
  match rec_turn {
    xdrt.Reconcile(effect) => {
      check(effect.operation == "worker.launch" and effect.key == launch_effect.key, "the next owner did not reconcile the doubtful launch")?
      let reconciled = delegate.reconcile(effect)?
      let found_value = if let .Applied(inner) = reconciled { inner } else { fail "the reconcile did not apply" }
      let found = found_value.require(delegate.LaunchApplied)?
      check(found.pid == launched.pid and found.start == launched.start, "the reconcile found another process")?
      check(marker_count(marker) == 1, "the reconcile spawned a second process")?
      settle_step(owner2, effect, reconciled, time.now())?
    }
    else => { fail "expected a Reconcile turn for the doubtful launch" }
  }
  let run_turn = xdrt.next(owner2, time.now())?
  match run_turn {
    xdrt.Advance(view) => { commit_step(owner2, view, delegate.worker_step(view, time.now())?, time.now())? }
    else => { fail "expected the worker to run after reconciliation" }
  }
  let settled_worker = worker_state(owner2, recon_worker)?
  check(settled_worker.phase == "running" and settled_worker.pid == launched.pid and settled_worker.start == launched.start,
        "the reconciled worker identity is wrong")?
  check(xdrt.cancel(owner2.db, recon_worker, "probe stop")? == .Marked, "the worker was not cancelled")?
  let stop_report = drive_done(owner2, recon_worker)?
  let stop_outcome = map_of(stop_report.outcome)
  check(stop_report.verdict == model.Cancelled and text_of(stop_outcome, "phase") == "stopped" and bool_of(stop_outcome, "stopped")
        and bool_of(stop_outcome, "gone"), "the cancelled worker was not stopped by identity")?
  check(wait_gone(launched.pid, 5000), "the stopped worker process still runs")?
  check(marker_count(marker) == 0, "the stopped worker process remains")?
  check((lease_state(owner2, lease_recon)?).state == "free", "the cancelled worker's lease was not released")?

  # Stop identity: a mismatched start time is reported reused and never signalled; the matching identity is stopped.
  let holder = process.spawn(process.command_argv("/bin/sh", ["/bin/sh", "-c", "sleep 30"], stdin: p"/dev/null", stdout: p"/dev/null", stderr: p"/dev/null"))?
  var probe_pid = holder.pid
  var probe_start = 0
  let deadline = time.now() + 5000
  loop {
    if let Ok(listed) = process.list() {
      for row in listed {
        if row.pid == probe_pid {
          probe_start = row.start_time_ms
          break
        }
      }
    }
    if probe_start > 0 or time.now() >= deadline { break }
    let _ = time.sleep(20ms)
  }
  check(probe_start > 0, "the probe process has no start time")?
  let mismatched = stop_payload_pid(owner2, probe_pid, probe_start + 1)?
  check(!mismatched.stopped and !mismatched.gone and mismatched.reused, "a mismatched identity was signalled")?
  check(process_alive(probe_pid), "the mismatched process was killed")?
  let matched = stop_payload_pid(owner2, probe_pid, probe_start)?
  check(matched.stopped and matched.gone and !matched.reused, "the matched identity was not stopped")?
  check(wait_gone(probe_pid, 5000), "the matched process still runs")?

  # A worker admitted at an earlier epoch does not release a later claim when it ends.
  let lease_old = hold_lease(owner2, "/work/probe-old", "h-o")?
  let old_log = f"{tmp.display()}/probe-old.log"
  let old_worker = add_worker(owner2, lease_old, "w1", ["/bin/sh", "-c", "sleep 60"], tmp.display(), old_log, 5000)?
  send_lease(owner2.db, lease_old, "release", delegate.Release(v: 1, epoch: 1, holder: "h-o"), time.now())?
  let _ = drive_idle(owner2, lease_old)?
  check((lease_state(owner2, lease_old)?).state == "free", "the old lease did not free")?
  send_lease(owner2.db, lease_old, "claim", claim_of("h-o"), time.now())?
  let _ = drive_idle(owner2, lease_old)?
  let reclaimed = lease_state(owner2, lease_old)?
  check(reclaimed.state == "held" and reclaimed.epoch == 2, "the later claim did not advance the epoch")?
  check(xdrt.cancel(owner2.db, old_worker, "probe old epoch")? == .Marked, "the old worker was not cancelled")?
  let old_report = drive_done(owner2, old_worker)?
  check(old_report.verdict == model.Cancelled, "the old worker did not end cancelled")?
  let after_old = lease_state(owner2, lease_old)?
  check(after_old.state == "held" and after_old.holder == "h-o" and after_old.epoch == 2,
        "an earlier-epoch worker ending released a later claim")?
  let _ = xdrt.close(owner2)
  Ok({lease_laws: true, takeover: true, worker_exit: true, worker_poll: true, launch_reconcile: true, stop_identity: true,
      old_epoch_worker: true})
}

proc probe_worktree_claim(store: Path, worktree: Str, base: Str, branch: Str) -> Result[Map[Any], Error] {
  let owner = xdrt.open(store, delegate.kinds())?
  defer { let _ = xdrt.close(owner) }
  let name = delegate.lease_name(worktree)
  let row = xdrt.inspect(owner.db, name)?
  if let found = row {
    if found.phase == .Done { fail f"xd lease {name} has ended" }
    let state = lease_state(owner, name)?
    if state.state == "held" { fail f"xd lease {name} is already held by {state.holder ?? "another holder"}" }
  }
  let claim = delegate.Claim(v: 1, holder: "probe-other", target: "/work/probe-target", base: base, writable: ["src/"], branch: branch,
                             scope_ok: true, reason: null)
  if row == null {
    let input = delegate.LeaseInput(v: 1, cwd: worktree, holder: "probe-other", target: "/work/probe-target", base: base, writable: ["src/"],
                                    branch: branch, scope_ok: true, reason: null)
    let admitted = xdrt.submit(owner.db, model.Child(name: name, kind: delegate.LEASE_KIND, version: delegate.VERSION, input: input), time.now())?
    if admitted != .Admitted { fail f"xd lease {name} could not be created: {admitted}" }
  } else {
    let answer = delegate.send(owner.db, name, delegate.LeaseCommand(v: 1, kind: "claim", body: claim), time.now())?
    if answer != .Delivered { fail f"xd lease {name} did not accept a claim command: {answer}" }
  }
  let _ = drive_idle(owner, name)?
  let held = lease_state(owner, name)?
  if held.state != "held" { fail f"xd lease {name} claim refused: {held.refused ?? "scope refused"}" }
  Ok({name: name, state: held.state, epoch: held.epoch, holder: held.holder, target: held.target, base: held.base,
      writable: held.writable, branch: held.branch})
}

proc probe_try_release(store: Path, worktree: Str, holder: Str, epoch: Int) -> Result[Map[Any], Error] {
  let owner = xdrt.open(store, delegate.kinds())?
  defer { let _ = xdrt.close(owner) }
  let name = delegate.lease_name(worktree)
  send_lease(owner.db, name, "release", delegate.Release(v: 1, epoch: epoch, holder: holder), time.now())?
  let _ = drive_idle(owner, name)?
  let state = lease_state(owner, name)?
  Ok({name: name, state: state.state, epoch: state.epoch, holder: state.holder})
}

proc probe_release(store: Path, worktree: Str, holder: Str, epoch: Int) -> Result[Map[Any], Error] {
  let owner = xdrt.open(store, delegate.kinds())?
  defer { let _ = xdrt.close(owner) }
  let name = delegate.lease_name(worktree)
  let before = lease_state(owner, name)?
  var released = false
  if before.state == "held" and before.holder == holder and before.epoch == epoch {
    send_lease(owner.db, name, "release", delegate.Release(v: 1, epoch: epoch, holder: holder), time.now())?
    let _ = drive_idle(owner, name)?
    released = true
  }
  let after = lease_state(owner, name)?
  Ok({released: released, name: name, state: after.state, epoch: after.epoch, holder: after.holder})
}

proc dispatch(words: List[Str]) -> Result[Map[Any], Error] {
  if words.len() >= 3 and words[0] == "all" { return probe_all(fp"{words[1]}", fp"{words[2]}") }
  if words.len() >= 5 and words[0] == "claim-worktree" {
    return probe_worktree_claim(fp"{words[1]}", words[2], words[3], words[4])
  }
  if words.len() >= 5 and words[0] == "try-release" {
    return probe_try_release(fp"{words[1]}", words[2], words[3], words[4].parse_int()?)
  }
  if words.len() >= 5 and words[0] == "release" {
    return probe_release(fp"{words[1]}", words[2], words[3], words[4].parse_int()?)
  }
  fail "usage: probe.xsh OP STORE ..."
}

match dispatch(args) {
  Ok(value) => { print (json.encode(value)?) }
  Err(cause) => {
    print (json.encode({error: cause.message})?)
    exit 1
  }
}
