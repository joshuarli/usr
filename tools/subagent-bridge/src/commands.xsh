##! The worker commands: their MCP tools, their command line and the decoding of their arguments.

use json_record as records
use policy_data as data
use session_record

error CommandError = Invalid

## A worker command, which is an MCP tool and a command of the launcher.
export type WorkerCommand = {name: Str, cli: Str, fields: List[Str], example: Str, description: Str}
# A label that ends in _FILE is a path on the command line and the content of that file in a tool call.
type Field = {label: Str, limit: Int, note: Str?, help: Str}

const FIELDS: Map[Field] = {
  cwd: Field(label: "CWD", limit: 32000, help: "For start: existing clean, separate worktree root; for session commands: repository primary checkout or the session's own worktree (required).",
             note: "For start (required): root of an EXISTING clean, separate git worktree under <repo>/.work/wt/<name>; for other commands: the repository primary checkout or the session's own worktree, by default the bridge process's cwd. Parent creates and owns it; relative paths resolve against the process cwd."),
  title: Field(label: "TITLE", limit: 100, help: "Short task title (required).", note: "Short scoped task name"),
  tier: Field(label: "TIER", limit: 8, note: null,
              help: "Routing tier: scout, mechanic, worker or expert. Expert admits its pinned Max routes in order, with opt-in XFX routes first when enabled, and never substitutes another model (required)."),
  scope: Field(label: "SCOPE_JSON_FILE", limit: 0, help: "Path to scope JSON file (required).", note: null),
  brief: Field(label: "BRIEF_FILE", limit: 32000, help: "Path to task brief text file (required).", note: "One bounded outcome and only the context needed"),
  session_id: Field(label: "SESSION_ID", limit: 64, help: "Worker session ID (required).", note: "usrw_ session ID returned by worker_start; never guess another session."),
  feedback: Field(label: "FEEDBACK_FILE", limit: 32000, help: "Path to feedback text file (required).", note: null),
  note: Field(label: "NOTE_FILE", limit: 32000, help: "Path to steering note text file (required).", note: null),
  question_id: Field(label: "QUESTION_ID", limit: 128, help: "Pending question ID from worker_status.pending_questions (required).",
                     note: "Pending question ID from worker_status.pending_questions; never guess."),
  message: Field(label: "REPLY_FILE", limit: 65536, help: "Path to the explicit reply text file (required).", note: "Explicit answer to the worker's pending question"),
}
const EXTENSION = ["extend_attempts", "extension_reason"]
const EXTENSION_USAGE = " [--extend-attempts N --reason TEXT]"
const SCOPE_SCHEMA = r"""{"type":"object","properties":{"base_revision":{"type":"string","pattern":"^[a-f0-9]{40}$"},"writable_paths":{"type":"array","maxItems":20,"uniqueItems":true,"items":{"type":"string","minLength":1,"maxLength":512},"description":"Exact files or directory prefixes ending in /; empty only for scout"},"acceptance_proof":{"type":"string","minLength":1,"maxLength":2000,"pattern":"\\S"},"attempt_limit":{"type":"integer","enum":[1,2]},"stop_on":{"anyOf":[{"type":"string","minLength":1,"maxLength":2000,"pattern":"\\S"},{"type":"array","minItems":1,"maxItems":20,"items":{"type":"string","minLength":1,"maxLength":2000,"pattern":"\\S"}}],"description":"Stop conditions: one string, or a list of at most 20 that is joined with \"; \" and at most 2000 characters in total"}},"required":["base_revision","writable_paths","acceptance_proof","attempt_limit","stop_on"],"additionalProperties":false}"""
const EXTENSION_SCHEMA = r""","extend_attempts":{"type":"integer","minimum":1,"maximum":2},"extension_reason":{"type":"string","minLength":1,"maxLength":2000,"pattern":"\\S"}"""
const EXTENSION_RULE = r""","dependentRequired":{"extend_attempts":["extension_reason"],"extension_reason":["extend_attempts"]}"""

# ROUTES in a description stands for the routes that the current switches admit.
## Every worker command.
export const COMMANDS: List[WorkerCommand] = [
  WorkerCommand(name: "model_check", cli: "model-check", fields: ["cwd", "tier"], example: "model-check /work/project scout",
                description: "Read-only: inspect this tier's pinned models, provider availability and approved fallbacks."),
  WorkerCommand(name: "start", cli: "start", fields: ["cwd", "title", "tier", "scope", "brief"], example: "start /work/project task worker scope.json brief.txt",
                description: "Delegate a scoped task using policy routes (ROUTES). Never start a duplicate. Admission is not completion: run the returned watch command as a background task to learn when the worker ends. run_deadline_ms and run_step_limit expose the admitted wall-clock and step budgets; each is null when the backend has no such cap."),
  WorkerCommand(name: "status", cli: "status", fields: ["cwd", "session_id"], example: "status /work/project usrw_12345678-1234-1234-1234-123456789abc",
                description: "Observe actual backend/model, claimed proof, changed/out-of-scope paths, and HEAD. Reports continuations used against the continuation cap and steers used against the steer cap. A run that ends without a final `ACCEPTANCE: met` line reports state incomplete, `incomplete_reason`, and acceptance_blocked. A process run whose recorded process is gone without a terminal receipt or whose PID identity changed is interrupted. A run that reaches its wall-clock deadline reports state timed_out with the partial output, distinct from a provider failure. run_deadline_ms and run_step_limit show the effective budgets (null when unbounded or unrecorded). A timed-out or cancelled supervised run whose termination the supervisor verified can be resumed in the same native session with worker_resume. When fallback_reason is set, fallback_notice identifies the switch. The original provider message is kept in fallback_detail for diagnosis; error is null once the fallback has safely taken over. `pending_questions` lists blocking worker questions with their IDs, and `tool` reports a live descendant command with its age; a live tool call is activity, not a stall. `usage` is one normalized record: measured wall_ms, optional token categories, reported or estimated USD cost, provenance, and the untouched backend value in native; missing values are null, never zero."),
  WorkerCommand(name: "resume", cli: "resume", fields: ["cwd", "session_id", "feedback"], example: "resume /work/project usrw_12345678-1234-1234-1234-123456789abc feedback.txt",
                description: "Parent ONLY: enqueue targeted feedback in the SAME inactive worker session. Cannot change model, worktree, or ownership boundaries. Never retry unchanged failures."),
  WorkerCommand(name: "rollback", cli: "rollback", fields: ["cwd", "session_id", "feedback"], example: "rollback /work/project usrw_12345678-1234-1234-1234-123456789abc feedback.txt",
                description: "Parent ONLY: roll a settled session back to the incumbent worker route with a fresh native session in the same worktree, lease and session record. Never reuses the pilot native session, never touches the worktree."),
  WorkerCommand(name: "steer", cli: "steer", fields: ["cwd", "session_id", "note"], example: "steer /work/project usrw_12345678-1234-1234-1234-123456789abc note.txt",
                description: "Parent ONLY: redirect a RUNNING worker in the same scope and write boundaries. RPC workers receive the note directly. Process workers are interrupted, termination is proven, and the same session resumes with the note; attempts are unchanged and a separate steer cap applies. A finished session is refused; use worker_resume. A worker blocked on a pending question must be answered with worker_reply instead."),
  WorkerCommand(name: "reply", cli: "reply", fields: ["cwd", "session_id", "question_id", "message"], example: "reply /work/project usrw_12345678-1234-1234-1234-123456789abc 12345678-1234-1234-1234-123456789abc reply.txt",
                description: "Parent ONLY: answer one pending worker question reported by worker_status.pending_questions. Writes the explicit reply to the worker's native supervisor channel and leaves the run in the same scope; it does not count as a steer."),
  WorkerCommand(name: "handoff", cli: "handoff", fields: ["cwd", "session_id"], example: "handoff /work/project usrw_12345678-1234-1234-1234-123456789abc",
                description: "Parent ONLY: rebind a persisted job to the current owner generation after the original MCP client restarted or the harness changed. Refuses while the recorded owner process still runs. Job ID, worktree lease, process identity and command receipts are unchanged."),
  WorkerCommand(name: "cancel", cli: "cancel", fields: ["cwd", "session_id"], example: "cancel /work/project usrw_12345678-1234-1234-1234-123456789abc",
                description: "Interrupt this owned usr worker session. Never delete the worktree or branch; parent preserves and reviews its changes. A worker that already ended at a provider usage limit with partial edits (blocked_partial_work) is not signaled; the call releases the worktree lease instead, after you preserve the work. A session whose admission never started a worker (blocked_admission) is released the same way. A run that ended without a terminal receipt (unknown_or_interrupted) is released once no recorded process is live and the worktree has no uncommitted changes; otherwise the note says why the lease is kept."),
]

pure invalid(message: Str) -> Error {
  CommandError.Invalid(message)
}

## The name of a command's MCP tool.
export pure tool_of(command: WorkerCommand) -> Str {
  f"worker_{command.name}"
}

## The command with this tool name, or null.
export pure of_tool(name: Str) -> WorkerCommand? {
  for command in COMMANDS { return command when tool_of(command) == name }
  null
}

## The command with this name on the command line, where tool names work too, or null.
export pure of_word(word: Str) -> WorkerCommand? {
  for command in COMMANDS { return command when command.cli == word }
  of_tool(word)
}

## The arguments of a command as its usage line shows them.
export pure operands(command: WorkerCommand) -> Str {
  [FIELDS[field].label for field in command.fields].join(" ") + (if command.name == "resume" { EXTENSION_USAGE } else { "" })
}

## The help lines of a command's arguments.
export pure details(command: WorkerCommand) -> List[Str] {
  let shown = [f"{FIELDS[field].label}  {FIELDS[field].help}" for field in command.fields]
  if command.name == "resume" { shown + ["--extend-attempts N --reason TEXT  Add one or two reviewed attempts, with a reason."] } else { shown }
}

## The usage line of a command.
export pure usage(command: WorkerCommand) -> Str {
  f"usage: subagent-bridge {command.cli} {operands(command)}"
}

pure executor(route: data.Route) -> Str {
  match route {
    data.CodexRoute(_) => "codex"
    data.PiRoute(_) => "pi"
    data.FxRoute(_) => "fx"
    data.XfxRoute(_) => "xfx"
  }
}

pure routes(switches: List[data.SwitchState]) -> Str {
  [{
    let names = [executor(route) for route in data.routes_of(data.plan_of(tier), switches)]
    f"{tier}: {if names == [] { "disabled" } else { names.join(" then ") }}{if names.len() == 1 { ", no fallback" } else { "" }}"
  } for tier in data.TIERS].join("; ")
}

## What a command does, with the routes these switches admit.
export pure described(command: WorkerCommand, switches: List[data.SwitchState]) -> Str {
  command.description.replace("ROUTES", with: routes(switches))
}

# A start names its lane's worktree; every other command may use the directory the bridge runs in.
pure required_fields(command: WorkerCommand) -> List[Str] {
  [field for field in command.fields if command.name == "start" or field != "cwd"]
}

pure field_schema(name: Str) -> Result[Str, Error] {
  return Ok(SCOPE_SCHEMA) when name == "scope"
  let field = FIELDS[name]
  let more = if name == "tier" { f",\"enum\":{json.encode(data.TIERS)?}" } else if field.note == null { "" } else { f",\"description\":{json.encode(field.note)?}" }
  Ok("{" + f"\"type\":\"string\",\"minLength\":1,\"maxLength\":{field.limit}{more}" + "}")
}

pure input_schema(command: WorkerCommand) -> Result[Str, Error] {
  let extended = command.name == "resume"
  let properties = [f"\"{field}\":{field_schema(field)?}" for field in command.fields].join(",") + (if extended { EXTENSION_SCHEMA } else { "" })
  let required = json.encode(required_fields(command))? + (if extended { EXTENSION_RULE } else { "" })
  Ok("{\"type\":\"object\",\"properties\":{" + properties + "},\"required\":" + required + ",\"additionalProperties\":false}")
}

## The MCP tools as a JSON array. The members keep their order, because clients show it and cache the text.
export pure tools(switches: List[data.SwitchState]) -> Result[Str, Error] {
  var shown: List[Str] = []
  for command in COMMANDS {
    shown += ["{" + f"\"name\":\"{tool_of(command)}\",\"description\":{json.encode(described(command, switches))?},\"inputSchema\":{input_schema(command)?}" + "}"]
  }
  Ok("[" + shown.join(",") + "]")
}

# Some MCP clients send an object as JSON text.
pure scope_argument(value: Any, tier: Str) -> Result[Any, Error] {
  let given = if value is Str { json.decode(value) ?? value } else { value }
  let scope = session_record.scope_of(given, tier)?
  let record = given.require(Map[Any])?
  Ok({base_revision: scope.base_revision, writable_paths: scope.writable_paths, acceptance_proof: record["acceptance_proof"], attempt_limit: record["attempt_limit"],
      stop_on: scope.stop_on})
}

pure extension_of(given: Map[Any]) -> Result[Any, Error] {
  let attempts = records.field(given, "extend_attempts")
  return Err(invalid("extend_attempts must be 1 or 2")) when attempts != 1 and attempts != 2
  let reason = session_record.required(records.field(given, "extension_reason"), "extension_reason")?
  Ok({extend_attempts: attempts, extension_reason: reason})
}

## A command with checked arguments, as the worker lifecycle takes it. here is the directory of a command that names none.
export pure decode(command: WorkerCommand, arguments: Any, here: Str) -> Result[Map[Any], Error] {
  let given = arguments.require(Map[Any]) ?? { |_| return Err(invalid("Tool arguments must be an object")) }
  for field in required_fields(command) { return Err(invalid(f"Missing tool argument: {field}")) when field not in given }
  let known = command.fields + (if command.name == "resume" { EXTENSION } else { [] })
  for {key} in given { return Err(invalid(f"Unknown tool argument: {key}")) when key not in known }
  let tier = records.text(given, "tier") ?? ""
  return Err(invalid("Unknown bridge tier")) when "tier" in command.fields and tier not in data.TIERS
  var decoded: Map[Any] = {name: command.name}
  if EXTENSION[0] in given or EXTENSION[1] in given { decoded["extension"] = extension_of(given)? }
  for field in command.fields {
    let value = if field in given { given[field] } else { here }
    decoded[field] = if field == "scope" { scope_argument(value, tier)? } else { session_record.required(value, field, limit: FIELDS[field].limit)? }
  }
  Ok(decoded)
}

proc read_argument(command: WorkerCommand, field: Str, word: Str) -> Result[Any, Error] {
  let label = FIELDS[field].label
  return Ok(word) when !label.ends_with("_FILE")
  let shown = if "\n" in word or records.units(word) > 80 { f"{json.encode(records.head(word, 80))?}…" } else { word }
  let refusal = invalid(f"{command.cli}: {label} must be a path to a readable file; got {shown}")
  let text = records.read_file(fp"{word}") ?? { |_| return Err(refusal) }
  return Ok(text) when field != "scope"
  Ok(json.decode(text) ?? { |_| return Err(refusal) })
}

## The arguments of a command line by their field names, with the files read.
export proc from_words(command: WorkerCommand, words: List[Str]) -> Result[Map[Any], Error] {
  if command.name == "resume" and words.len() == 7 and words[3] == "--extend-attempts" and words[5] == "--reason" {
    var extended = from_words(command, words[..3])?
    extended["extend_attempts"] = words[4].parse_int() ?? 0
    extended["extension_reason"] = words[6]
    return Ok(extended)
  }
  return Err(invalid(usage(command))) when words.len() != command.fields.len() or "" in words
  var given: Map[Any] = {}
  for index in range(words.len()) { given[command.fields[index]] = read_argument(command, command.fields[index], words[index])? }
  Ok(given)
}
