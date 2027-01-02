##! Builds the real XD fixture store for the witness MCP check: two xd.lease claims, two
##! xd.worker records that really launch /bin/sh and exit 0 and 7, and a held second claim.
##!
##!   make_store.xsh STORE WORKTREE_ONE CHILD_ONE WORKTREE_TWO CHILD_TWO
##!
##! Prints one JSON summary {lease1, lease2, worker1, worker2} and exits 0.

use json
use time
use xd.delegate
use xd.model
use xd.runtime as xdrt

const BASE = "0123456789abcdef0123456789abcdef01234567"

proc drive_idle(owner: xdrt.Owner, name: Str) -> Result[delegate.Report, Error] {
  delegate.drive(owner, name, delegate.Options(stop_on_idle: true, store_path: null))
}

proc drive_done(owner: xdrt.Owner, name: Str) -> Result[delegate.Report, Error] {
  delegate.drive(owner, name, delegate.Options(stop_on_idle: false, store_path: null))
}

proc admit_lease(owner: xdrt.Owner, lease: Str, worktree: Str, holder: Str, branch: Str) -> Result[Unit, Error] {
  let input = delegate.LeaseInput(v: 1, cwd: worktree, holder: holder, target: "/work/target", base: BASE,
    writable: ["src"], branch: branch, scope_ok: true, reason: null)
  let admitted = xdrt.submit(owner.db, model.Child(name: lease, kind: delegate.LEASE_KIND, version: delegate.VERSION, input: input), time.now())?
  if admitted != .Admitted { fail f"lease {lease} was not admitted: {admitted}" }
  let _ = drive_idle(owner, lease)?
  Ok(())
}

proc send_worker(owner: xdrt.Owner, lease: Str, name: Str, command: Str, cwd: Str, log: Str) -> Result[Unit, Error] {
  let request = delegate.WorkerRequest(v: 1, name: name, argv: ["/bin/sh", "-c", command], cwd: cwd, log: log, poll_ms: 20)
  let delivered = delegate.send(owner.db, lease, delegate.LeaseCommand(v: 1, kind: "worker", body: request), time.now())?
  if delivered != .Delivered { fail f"lease {lease} did not accept worker {name}: {delivered}" }
  let _ = drive_idle(owner, lease)?
  let report = drive_done(owner, f"{lease}/{name}")?
  if report.status != .Done { fail f"worker {lease}/{name} did not finish: {report.status}" }
  Ok(())
}

proc send_claim(owner: xdrt.Owner, lease: Str, holder: Str, branch: Str) -> Result[Unit, Error] {
  let claim = delegate.Claim(v: 1, holder: holder, target: "/work/target", base: BASE, writable: ["src"], branch: branch,
    scope_ok: true, reason: null)
  let delivered = delegate.send(owner.db, lease, delegate.LeaseCommand(v: 1, kind: "claim", body: claim), time.now())?
  if delivered != .Delivered { fail f"lease {lease} did not accept the claim: {delivered}" }
  let _ = drive_idle(owner, lease)?
  Ok(())
}

if args.len() != 5 {
  eprint "usage: make_store.xsh STORE WORKTREE_ONE CHILD_ONE WORKTREE_TWO CHILD_TWO"
  exit 2
}
let store = Path(args[0])
let work1 = args[1]
let child1 = args[2]
let work2 = args[3]
let child2 = args[4]
let logs = store.parent()
let lease1 = delegate.lease_name(work1)
let lease2 = delegate.lease_name(work2)
let owner = xdrt.open(store, delegate.kinds())?
defer { let _ = xdrt.close(owner) }
admit_lease(owner, lease1, work1, child1, "branch-one")?
send_worker(owner, lease1, "w1", "exit 0", work1, f"{logs}/{child1}.worker.log")?
admit_lease(owner, lease2, work2, child2, "branch-two")?
send_worker(owner, lease2, "w1", "exit 7", work2, f"{logs}/{child2}.worker.log")?
send_claim(owner, lease2, child2, "branch-two")?
print (json.encode({lease1: lease1, lease2: lease2, worker1: f"{lease1}/w1", worker2: f"{lease2}/w1"})?)
