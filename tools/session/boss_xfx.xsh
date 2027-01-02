##! XFX-side helper of the Boss CLI adapter (`tools/session/boss_command.xsh`).
##!
##! Run by the installed XFX release's own XSH runtime with the release's `src`, `modules` and
##! `xd` directories on XSH_MODULE_PATH. Reads one JSON request from standard input, calls the
##! XFX `subagent` surface (`composition.child` and `session.child`) and prints one JSON result
##! `{ok: true, body: ...}` or `{ok: false, error: ...}` on standard output.

use composition.child as actions
use composition.subagent as tool
use config.identity
use io
use json
use permission.mode as pmode
use session.child

proc succeeded(body: Any) {
  print (json.encode({ok: true, body: body})?)
}

proc failed(message: Str) {
  print (json.encode({ok: false, error: message})?)
  exit 1
}

proc home_dir() -> Result[Path, Error] {
  Ok(fp"{e"FX_HOME" ?? f"{e"HOME"?}/.fx"}")
}

# Boss workers are unattended leaves: the XFX worktree admission is their write bound, and the
# profile's interactive `ask` rules would deny every shell call inside a background child.
proc ask_context(home: Path, profile: Str, prompt: Str) -> Result[identity.Ask, Error] {
  let parsed = identity.parse(["--profile", profile, "ask", "--no-save", "--", prompt])?
  Ok({...parsed, home: home, permission_mode: pmode.FullAccess})
}

proc field_text(request: Map[Any], key: Str) -> Result[Str, Error] {
  let text = (request.get(key) ?? null).require(Str) ?? ""
  fail f"missing {key}" if text == ""
  Ok(text)
}

proc field_map(request: Map[Any], key: Str) -> Result[Map[Any], Error] {
  let raw = request.get(key) ?? null
  guard let found = raw.require(Map[Any]) else { fail f"missing {key}" }
  Ok(found)
}

proc outcome_body(outcome: tool.Outcome) -> Result[Any, Error] {
  return Err(error.failure(outcome.text)) unless outcome.success
  let decoded = json.decode(outcome.text) ?? { |cause| return Err(error.failure(f"subagent returned invalid JSON: {cause.message}")) }
  Ok(decoded)
}

proc start_child(home: Path, request: Map[Any]) -> Result[Any, Error] {
  let profile = field_text(request, "profile")?
  let parent = field_text(request, "parent")?
  let workspace = field_text(request, "workspace")?
  let prompt = field_text(request, "prompt")?
  let admission = field_map(request, "admission")?
  let cmd = ask_context(home, profile, prompt)?
  let given: Map[Any] = {action: "start", prompt: prompt, admission: admission}
  let call = match tool.parse(given) {
    Ok(found) => found
    Err(outcome) => { return Err(error.failure(outcome.text)) }
  }
  outcome_body(actions.perform(cmd, parent, workspace, call)?)
}

proc resume_child(home: Path, request: Map[Any]) -> Result[Any, Error] {
  let profile = field_text(request, "profile")?
  let parent = field_text(request, "parent")?
  let workspace = field_text(request, "workspace")?
  let session = field_text(request, "session")?
  let prompt = field_text(request, "prompt")?
  let cmd = ask_context(home, profile, prompt)?
  let given: Map[Any] = {action: "start", prompt: prompt, session: session}
  let call = match tool.parse(given) {
    Ok(found) => found
    Err(outcome) => { return Err(error.failure(outcome.text)) }
  }
  outcome_body(actions.perform(cmd, parent, workspace, call)?)
}

proc answer_child(home: Path, request: Map[Any]) -> Result[Any, Error] {
  let session = field_text(request, "session")?
  let question = field_text(request, "question")?
  let text = field_text(request, "text")?
  let caller = field_text(request, "caller")?
  let workspace = field_text(request, "workspace")?
  let record = child.answer_question(home, session, caller, workspace, question, text)?
  Ok({session: session, status: f"{record.state}", answered: question})
}

proc steer_child(home: Path, request: Map[Any]) -> Result[Any, Error] {
  let session = field_text(request, "session")?
  let text = field_text(request, "text")?
  let caller = field_text(request, "caller")?
  let workspace = field_text(request, "workspace")?
  let record = child.request_steer(home, session, caller, workspace, text)?
  Ok({session: session, status: f"{record.state}", steered: true, pending_steers: record.steers.len()})
}

proc cancel_child(home: Path, request: Map[Any]) -> Result[Any, Error] {
  let session = field_text(request, "session")?
  let caller = field_text(request, "caller")?
  let workspace = field_text(request, "workspace")?
  let record = child.cancel(home, session, caller, workspace)?
  Ok({session: session, status: f"{record.state}", cancelled: record.state == child.STATE_CANCELLED})
}

proc dispatch(home: Path) -> Result[Any, Error] {
  let input = io.stdin_bytes()?.decode_lossy()
  let request = json.decode(input)?.require(Map[Any])?
  let action = field_text(request, "action")?
  match action {
    "start" => start_child(home, request)
    "resume" => resume_child(home, request)
    "answer" => answer_child(home, request)
    "steer" => steer_child(home, request)
    "cancel" => cancel_child(home, request)
    else => { fail f"unknown helper action {action}" }
  }
}

match home_dir() {
  Ok(home) => match dispatch(home) {
    Ok(body) => succeeded(body)
    Err(cause) => failed(cause.message)
  }
  Err(cause) => failed(cause.message)
}
