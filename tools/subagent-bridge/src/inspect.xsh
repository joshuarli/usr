##! Prints the snapshot of one worker session, and releases the lease of a session that has ended.

use bridge_access
use durable_sessions
use process_table
use session_location
use session_record
use session_snapshot as snapshots
use session_settle

error InspectError = Usage | Invalid

proc inspect(argv: List[Str]) -> Result[Unit, Error] {
  bridge_access.require_parent()?
  return Err(InspectError.Usage("usage: subagent-bridge inspect PATH SESSION_ID")) when argv.len() != 2 or "" in argv
  if durable_sessions.is_id(argv[1]) {
    snapshots.yield_to_workers()
    let report = durable_sessions.load(argv[0], argv[1], true)?
    io.write_stdout(durable_sessions.snapshot(report)? + "\n")?
    return Ok(())
  }
  return Err(InspectError.Invalid("Invalid worker ID")) when !session_record.is_session_id(argv[1])
  snapshots.yield_to_workers()
  let directory = session_location.resolve(argv[0], argv[1])?.state_directory
  let context = snapshots.context(directory, process_table.rows())
  let entry = match snapshots.load(directory, argv[1]) {
    snapshots.Readable(session) => {
      let observation = snapshots.observe(session, context)
      session_settle.release_ended(session, observation.state, directory)
      snapshots.snapshot(snapshots.judge(session, observation, .Full)?, directory)?
    }
    snapshots.Damaged(unread) => snapshots.unread_snapshot(unread)?
  }
  io.write_stdout(entry + "\n")
}

inspect(args) ?? { |failure|
  io.write_stderr(f"subagent-bridge: Error: {durable_sessions.rendered(failure)}\n")?
  exit 1
}
