##! Settles the lease of a session whose run has ended.

use fx_run
use session_record
use worktree_lease

const ENDED = ["succeeded", "failed", "turn_limit", "cancelled", "canceled", "interrupted", "timed_out"]

## Releases the lease of an ended session on its own worktree, unless an FX child of it may still run. The report never fails for a lease that stays.
export proc release_ended(session: session_record.Session, state: Str, directory: Path) {
  return when state not in ENDED
  match session.execution {
    session_record.Process(ran) => { return when (session.target.executor == session_record.Fx or session.target.executor == session_record.Xfx) and !fx_run.quiescent(ran) }
    else => ()
  }
  let _ = worktree_lease.release(directory, session.cwd, session.id) ?? false
}
