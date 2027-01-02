##! Builds the real XD fixture store of the bridge-sessions-xd check.
##!
##! Creates one `xd.lease` and one `xd.worker` record per durable child scenario through the real XD
##! delegation module: a completed worker (exit 0, lease released), two running workers (held lease,
##! checkpoint phase running) and a cancelled worker (verdict cancelled, phase stopped, lease released).
##!
##!   make_xd_records.xsh STORE BASE WORKSPACE WORKTREE_COMPLETED CHILD_COMPLETED WORKTREE_RUNNING CHILD_RUNNING
##!     WORKTREE_CANCELLED CHILD_CANCELLED WORKTREE_QUESTION CHILD_QUESTION WORKTREE_INTERRUPTED CHILD_INTERRUPTED
##!
##! Prints one JSON summary {leases, workers, pids} and exits 0.

use json
use time
use xd.delegate
use xd.model
use xd.runtime as xdrt

proc drive_idle(owner: xdrt.Owner, name: Str) -> Result[delegate.Report, Error] {
  delegate.drive(owner, name, delegate.Options(stop_on_idle: true, store_path: null))
}

proc drive_done(owner: xdrt.Owner, name: Str) -> Result[delegate.Report, Error] {
  delegate.drive(owner, name, delegate.Options(stop_on_idle: false, store_path: null))
}

proc claim_of(base: Str, workspace: Str, worktree: Str, holder: Str) -> delegate.LeaseInput {
  delegate.LeaseInput(v: 1, cwd: worktree, holder: holder, target: workspace, base: base, writable: ["src"], branch: null, scope_ok: true, reason: null)
}

proc admit(owner: xdrt.Owner, lease: Str, base: Str, workspace: Str, worktree: Str, holder: Str) -> Result[Unit, Error] {
  let input = claim_of(base, workspace, worktree, holder)
  let admitted = xdrt.submit(owner.db, model.Child(name: lease, kind: delegate.LEASE_KIND, version: delegate.VERSION, input: input), time.now())?
  if admitted != .Admitted { fail f"lease {lease} was not admitted: {admitted}" }
  let _ = drive_idle(owner, lease)?
  Ok(())
}

proc worker(owner: xdrt.Owner, lease: Str, command: Str, cwd: Str, log: Str) -> Result[Str, Error] {
  let name = "w-1"
  let request = delegate.WorkerRequest(v: 1, name: name, argv: ["/bin/sh", "-c", command], cwd: cwd, log: log, poll_ms: 20)
  let delivered = delegate.send(owner.db, lease, delegate.LeaseCommand(v: 1, kind: "worker", body: request), time.now())?
  if delivered != .Delivered { fail f"lease {lease} did not accept worker {name}: {delivered}" }
  let _ = drive_idle(owner, lease)?
  Ok(f"{lease}/{name}")
}

proc checkpoint_of(owner: xdrt.Owner, task: Str) -> Result[Map[Any], Error] {
  guard let row = xdrt.inspect(owner.db, task)? else { fail f"task {task} is missing" }
  let text = row.checkpoint ?? ""
  if text == "" { return Ok({}) }
  let decoded = json.decode(text)?
  Ok(decoded.require(Map[Any])?)
}

proc pid_of(owner: xdrt.Owner, task: Str) -> Result[Int, Error] {
  let state = checkpoint_of(owner, task)?
  Ok((state.get("pid") ?? null).require(Int) ?? 0)
}

if args.len() != 13 {
  eprint "usage: make_xd_records.xsh STORE BASE WORKSPACE WORKTREE_COMPLETED CHILD_COMPLETED WORKTREE_RUNNING CHILD_RUNNING WORKTREE_CANCELLED CHILD_CANCELLED WORKTREE_QUESTION CHILD_QUESTION WORKTREE_INTERRUPTED CHILD_INTERRUPTED"
  exit 2
}
let store = Path(args[0])
let base = args[1]
let workspace = args[2]
let tree_completed = args[3]
let child_completed = args[4]
let tree_running = args[5]
let child_running = args[6]
let tree_cancelled = args[7]
let child_cancelled = args[8]
let tree_question = args[9]
let child_question = args[10]
let tree_interrupted = args[11]
let child_interrupted = args[12]
let logs = store.parent()
let owner = xdrt.open(store, delegate.kinds())?
defer { let _ = xdrt.close(owner) }

let lease_completed = delegate.lease_name(tree_completed)
admit(owner, lease_completed, base, workspace, tree_completed, child_completed)?
let worker_completed = worker(owner, lease_completed, "exit 0", tree_completed, f"{logs}/{child_completed}.worker.log")?
let _ = drive_done(owner, worker_completed)?

let lease_running = delegate.lease_name(tree_running)
admit(owner, lease_running, base, workspace, tree_running, child_running)?
let worker_running = worker(owner, lease_running, "exec sleep 300", tree_running, f"{logs}/{child_running}.worker.log")?
let _ = drive_idle(owner, worker_running)?
let pid_running = pid_of(owner, worker_running)?

let lease_cancelled = delegate.lease_name(tree_cancelled)
admit(owner, lease_cancelled, base, workspace, tree_cancelled, child_cancelled)?
let worker_cancelled = worker(owner, lease_cancelled, "exec sleep 300", tree_cancelled, f"{logs}/{child_cancelled}.worker.log")?
let _ = drive_idle(owner, worker_cancelled)?
let pid_cancelled = pid_of(owner, worker_cancelled)?
let _ = xdrt.cancel(owner.db, worker_cancelled, "fixture cancel")?
let _ = drive_idle(owner, worker_cancelled)?

let lease_question = delegate.lease_name(tree_question)
admit(owner, lease_question, base, workspace, tree_question, child_question)?
let worker_question = worker(owner, lease_question, "exec sleep 300", tree_question, f"{logs}/{child_question}.worker.log")?
let _ = drive_idle(owner, worker_question)?
let pid_question = pid_of(owner, worker_question)?

let lease_interrupted = delegate.lease_name(tree_interrupted)
admit(owner, lease_interrupted, base, workspace, tree_interrupted, child_interrupted)?
let worker_interrupted = worker(owner, lease_interrupted, "exit 0", tree_interrupted, f"{logs}/{child_interrupted}.worker.log")?
let _ = drive_done(owner, worker_interrupted)?

let summary: Map[Any] = {
  leases: {
    completed: lease_completed, running: lease_running, cancelled: lease_cancelled,
    question: lease_question, interrupted: lease_interrupted,
  },
  workers: {
    completed: worker_completed, running: worker_running, cancelled: worker_cancelled,
    question: worker_question, interrupted: worker_interrupted,
  },
  pids: {running: pid_running, cancelled: pid_cancelled, question: pid_question},
}
print (json.encode(summary)?)
