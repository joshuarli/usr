##! The Boss CLI adapter: Boss's `subagent-bridge` contract (`campaign list --json`, `campaign ack`,
##! `start`, `status`, `reply`, `steer`, `resume`, `cancel`) over XFX child records and XD delegation
##! records. `dotfiles/base/.local/bin/subagent-bridge` dispatches these verbs here while the bridge
##! engine is off in `harnesses.json`; the execute layer is `tools/session/boss_command.xsh`.
##!
##! Prints one JSON answer on standard output and exits 0 on success; a refusal prints one
##! `subagent-bridge: Error: ...` line on standard error and exits 1.

use boss_command
use json
use view
use xd_records

const TIERS = ["scout", "mechanic", "worker", "expert"]
const SESSION = rx"^[A-Za-z0-9][A-Za-z0-9_-]{0,63}$"
const REVISION = rx"^[a-f0-9]{40}$"
const PATH_BAD = rx"[*?\[\]\\\x00]"
const SCOPE_FIELDS = ["base_revision", "writable_paths", "acceptance_proof", "attempt_limit", "stop_on"]

error AdapterError = Invalid(message: Str)

pure invalid(message: Str) -> Error {
  AdapterError.Invalid(message: message)
}

proc usage_start() -> Str { "usage: subagent-bridge start CWD TITLE TIER SCOPE_JSON_FILE BRIEF_FILE" }
proc usage_status() -> Str { "usage: subagent-bridge status CWD SESSION_ID" }
proc usage_cancel() -> Str { "usage: subagent-bridge cancel CWD SESSION_ID" }
proc usage_reply() -> Str { "usage: subagent-bridge reply CWD SESSION_ID QUESTION_ID REPLY_FILE" }
proc usage_steer() -> Str { "usage: subagent-bridge steer CWD SESSION_ID NOTE_FILE" }
proc usage_resume() -> Str { "usage: subagent-bridge resume CWD SESSION_ID FEEDBACK_FILE" }
proc usage_campaign() -> Str { "usage: subagent-bridge campaign list --json [ROOT...] | subagent-bridge campaign ack ID..." }

proc required_text(value: Any, label: Str, limit: Int?) -> Result[Str, Error] {
  guard let text = view.string(value) else { return Err(invalid(f"Invalid {label}")) }
  if text.trim() == "" { return Err(invalid(f"Invalid {label}")) }
  if let bound = limit {
    if text.count_chars() > bound { return Err(invalid(f"Invalid {label}")) }
  }
  Ok(text)
}

proc shown_word(word: Str) -> Str {
  if word.find("\n") != null or word.count_chars() > 80 {
    return f"{json.encode(word[..80])?}…"
  }
  word
}

proc read_argument(verb: Str, label: Str, word: Str) -> Result[Str, Error] {
  let refusal = invalid(f"{verb}: {label} must be a path to a readable file; got {shown_word(word)}")
  if word == "" { return Err(refusal) }
  let location = fp"{word}"
  let text = match location.read_text() {
    Ok(found) => found,
    Err(_) => { return Err(refusal) },
  }
  Ok(text)
}

proc read_scope(verb: Str, word: Str, tier: Str) -> Result[Map[Any], Error] {
  let text = read_argument(verb, "SCOPE_JSON_FILE", word)?
  let decoded = match json.decode(text) {
    Ok(value) => value,
    Err(_) => {
      return Err(invalid(f"{verb}: SCOPE_JSON_FILE must be a path to a readable file; got {shown_word(word)}"))
    },
  }
  scope_of(decoded, tier)
}

proc valid_path(name: Str) -> Bool {
  if name == "" or name.starts_with("/") or name.count_chars() > 512 or PATH_BAD.matches(name) { return false }
  let body = if name.ends_with("/") { name[..-1] } else { name }
  for part in body.split("/") {
    if part in ["", ".", "..", ".git", ".work"] { return false }
  }
  true
}

proc stop_text(value: Any) -> Str? {
  var items: List[Str] = []
  if value is Str {
    guard let text = view.string(value) else { return null }
    items = [text]
  } else if value is List[Any] {
    for item in view.elements(value) {
      guard let text = view.string(item) else { return null }
      items += [text]
    }
  } else {
    return null
  }
  if items.is_empty() or items.len() > 20 { return null }
  for item in items {
    if item.trim() == "" { return null }
  }
  let joined = items.join("; ")
  if joined.count_chars() > 2000 { null } else { joined }
}

proc scope_of(value: Any, tier: Str) -> Result[Map[Any], Error] {
  guard let scope = view.fields(value) else {
    return Err(invalid(f"scope must be an object with fields {SCOPE_FIELDS.join(", ")}"))
  }
  for key in SCOPE_FIELDS {
    if !(key in scope) { return Err(invalid(f"Missing scope field: {key}")) }
  }
  for {key} in scope {
    if !(key in SCOPE_FIELDS) {
      return Err(invalid(f"Unknown scope field: {key}; allowed fields are {SCOPE_FIELDS.join(", ")}"))
    }
  }
  let base = view.string(scope.get("base_revision") ?? null) ?? ""
  if !REVISION.matches(base) { return Err(invalid("base_revision must be 40 lowercase hex characters")) }
  let raw_paths = scope.get("writable_paths") ?? null
  if !(raw_paths is List[Any]) { return Err(invalid("writable_paths must be an array of relative paths")) }
  var writable: List[Str] = []
  for item in view.elements(raw_paths) {
    guard let name = view.string(item) else { return Err(invalid("writable_paths must contain only strings")) }
    if !valid_path(name) { return Err(invalid(f"Invalid writable path: {json.encode(name)?}")) }
    if name in writable { return Err(invalid("Duplicate writable_paths")) }
    writable += [name]
  }
  if writable.len() > 20 { return Err(invalid("writable_paths must name at most 20 paths")) }
  if tier == "scout" and !writable.is_empty() {
    return Err(invalid("writable_paths: scouts are read-only and writable_paths must be an empty array []"))
  }
  if tier != "scout" and writable.is_empty() {
    return Err(invalid("writable_paths: writers need specific writable_paths; the array must be non-empty"))
  }
  guard let proof = view.string(scope.get("acceptance_proof") ?? null) else {
    return Err(invalid("acceptance_proof must be one non-empty string"))
  }
  if proof.trim() == "" or proof.count_chars() > 2000 {
    return Err(invalid("acceptance_proof must be one non-empty string of at most 2000 characters"))
  }
  let stop = stop_text(scope.get("stop_on") ?? null)
  if stop == null { return Err(invalid("stop_on must be one non-empty string or a list of at most 20 non-empty strings")) }
  let attempt_limit = view.integer(scope.get("attempt_limit") ?? null)
  if attempt_limit == null or (attempt_limit != 1 and attempt_limit != 2) {
    return Err(invalid("attempt_limit must be the integer 1 or 2"))
  }
  Ok({
    base_revision: base,
    writable_paths: writable,
    acceptance_proof: proof,
    attempt_limit: attempt_limit,
    stop_on: stop ?? "",
  })
}

proc decode_campaign(words: List[Str]) -> Result[Map[Any], Error] {
  if words.is_empty() { return Err(invalid(usage_campaign())) }
  if words[0] == "list" {
    if !("--json" in words[1..]) { return Err(invalid(usage_campaign())) }
    let roots = [word for word in words[1..] if word != "--json"]
    return Ok({name: "campaign_list", roots: roots})
  }
  if words[0] == "ack" {
    let ids = words[1..]
    if ids == [] { return Err(invalid(usage_campaign())) }
    return Ok({name: "campaign_ack", ids: ids})
  }
  Err(invalid(usage_campaign()))
}

proc decode_start(words: List[Str]) -> Result[Map[Any], Error] {
  if words.len() != 6 or "" in words { return Err(invalid(usage_start())) }
  let cwd = words[1]
  let title = required_text(words[2], "title", 100)?
  let tier = words[3]
  if !(tier in TIERS) { return Err(invalid("Unknown bridge tier")) }
  let scope = read_scope("start", words[4], tier)?
  let brief = read_argument("start", "BRIEF_FILE", words[5])?
  let checked = required_text(brief, "brief", null)?
  Ok({name: "start", cwd: cwd, title: title, tier: tier, scope: scope, brief: checked})
}

proc decode_session(verb: Str, words: List[Str], usage: Str) -> Result[Map[Any], Error] {
  if words.len() != 3 or "" in words { return Err(invalid(usage)) }
  let session = required_text(words[2], "session_id", 64)?
  if !SESSION.matches(session) { return Err(invalid("Invalid session_id")) }
  Ok({name: verb, cwd: words[1], session_id: session})
}

proc decode_reply(words: List[Str]) -> Result[Map[Any], Error] {
  if words.len() != 5 or "" in words { return Err(invalid(usage_reply())) }
  let session = required_text(words[2], "session_id", 64)?
  if !SESSION.matches(session) { return Err(invalid("Invalid session_id")) }
  let question = required_text(words[3], "question_id", 128)?
  let message = read_argument("reply", "REPLY_FILE", words[4])?
  let checked = required_text(message, "message", 65536)?
  Ok({name: "reply", cwd: words[1], session_id: session, question_id: question, message: checked})
}

proc decode_steer(words: List[Str]) -> Result[Map[Any], Error] {
  if words.len() != 4 or "" in words { return Err(invalid(usage_steer())) }
  let session = required_text(words[2], "session_id", 64)?
  if !SESSION.matches(session) { return Err(invalid("Invalid session_id")) }
  let note = read_argument("steer", "NOTE_FILE", words[3])?
  let checked = required_text(note, "note", null)?
  Ok({name: "steer", cwd: words[1], session_id: session, note: checked})
}

proc decode_resume(words: List[Str]) -> Result[Map[Any], Error] {
  if words.len() != 4 or "" in words { return Err(invalid(usage_resume())) }
  let session = required_text(words[2], "session_id", 64)?
  if !SESSION.matches(session) { return Err(invalid("Invalid session_id")) }
  let feedback = read_argument("resume", "FEEDBACK_FILE", words[3])?
  let checked = required_text(feedback, "feedback", null)?
  Ok({name: "resume", cwd: words[1], session_id: session, feedback: checked})
}

proc decode(words: List[Str]) -> Result[Map[Any], Error] {
  match words[0] {
    "campaign" => decode_campaign(words[1..]),
    "start" => decode_start(words),
    "status" => decode_session("status", words, usage_status()),
    "cancel" => decode_session("cancel", words, usage_cancel()),
    "reply" => decode_reply(words),
    "steer" => decode_steer(words),
    "resume" => decode_resume(words),
    else => Err(invalid(f"usage: subagent-bridge COMMAND [ARGS...]")),
  }
}

proc run_command(words: List[Str]) -> Result[Int, Error] {
  if words == [] { return Err(invalid("usage: subagent-bridge COMMAND [ARGS...]")) }
  let command = decode(words)?
  let answer = boss_command.perform(command)?
  if answer != null {
    io.write_stdout(json.encode(answer)? + "\n")?
  }
  Ok(0)
}

match run_command(args) {
  Ok(code) => exit code
  Err(failure) => {
    io.write_stderr(f"subagent-bridge: Error: {xd_records.rendered(failure)}\n")?
    exit 1
  }
}
