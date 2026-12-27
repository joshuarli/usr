##! Runs one decoded worker command and returns its answer.

use json_record as records
use worker_control
use worker_start
use worker_status

error CommandError = Unknown

pure text(command: Map[Any], name: Str) -> Str {
  records.text(command, name) ?? ""
}

pure extension_of(command: Map[Any]) -> worker_control.Extension? {
  guard let given = records.object(records.field(command, "extension")) else { return null }
  worker_control.Extension(attempts: records.integer(given, "extend_attempts") ?? 0, reason: text(given, "extension_reason"))
}

## Runs a command whose arguments `commands.xsh` has decoded.
export proc perform(command: Map[Any]) -> Result[Map[Any], Error] {
  let cwd = text(command, "cwd")
  let id = text(command, "session_id")
  match text(command, "name") {
    "model_check" => worker_start.model_check(cwd, text(command, "tier"))
    "start" => worker_start.start(command)
    "status" => worker_status.status(cwd, id)
    "resume" => worker_control.resume(cwd, id, text(command, "feedback"), extension_of(command), null)
    "rollback" => worker_control.rollback(cwd, id, text(command, "feedback"), null)
    "steer" => worker_control.steer(cwd, id, text(command, "note"), null)
    "reply" => worker_control.reply(cwd, id, text(command, "question_id"), text(command, "message"))
    "handoff" => worker_control.handoff(cwd, id)
    "cancel" => worker_control.cancel(cwd, id)
    else => Err(CommandError.Unknown("Unknown worker command"))
  }
}
