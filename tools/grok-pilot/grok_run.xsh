##! One bounded headless Grok Build run: streaming-json events, a classified terminal state, and
##! the session, model and spend evidence the CLI reported. Nothing here retries, picks a model or
##! picks a session. A field Grok did not report stays absent: unknown is never zero.

error RunError = Refused

const SPEND_FIELDS = ["usage", "modelUsage", "num_turns", "total_cost_usd", "total_cost_usd_ticks", "cost_is_partial", "usage_is_incomplete"]
const INHERITED = ["HOME", "PATH", "TMPDIR", "USER", "LANG"]

## The sandbox profiles a run may use. Tool calls are approved automatically, so `off` is not one of them.
export enum Sandbox: Str { Strict = "strict", ReadOnly = "read-only", Workspace = "workspace" }
## How a run ended: Grok's stop reasons, then the endings this runner adds. An unfamiliar stop reason is `unknown`.
export enum Ending: Str {
  EndTurn = "end_turn", Refusal = "refusal", MaxTokens = "max_tokens", MaxTurnRequests = "max_turn_requests", Cancelled = "cancelled",
  HookBlocked = "hook_blocked", HookStopped = "hook_stopped", Quota = "quota", Failed = "error", TimedOut = "timeout", NotStarted = "spawn_error",
  Truncated = "truncated", Protocol = "protocol", Unknown = "unknown",
}
## One headless run. `resume` continues that session; otherwise a new session UUID is chosen.
export type Options = {bin: Str, cwd: Path, prompt: Str, model: Str?, effort: Str?, resume: Str?, sandbox: Sandbox, timeout: Int, max_turns: Int}
## What one run reported. `ok` needs end_turn, exit 0, and no contradicted session or model.
export type Outcome = {classification: Ending, stop_reason: Str?, ok: Bool, exit_code: Int?, error_message: Str?, requested_session: Str, session_id: Str?,
                       requested_model: Str?, requested_effort: Str?, models: List[Str], spend: Map[Any], text: Str, events: Int, malformed_events: Int, elapsed_ms: Int}
type Ended = {exit_code: Int?, failure: Ending?}
## The exit code and combined output of one Grok subcommand.
export type Answer = {code: Int, text: Str}

## An error this pilot reports to its caller.
export pure refuse(reason: Str) -> Error {
  RunError.Refused(reason)
}

## Parse `--name value` pairs, refusing any name outside `allowed`.
export pure flags(words: List[Str], allowed: List[Str]) -> Result[Map[Str], Error] {
  var found: Map[Str] = {}
  var index = 0
  while index < words.len() {
    let word = words[index]
    return Err(refuse(f"unknown argument {word}")) when !word.starts_with("--") or word.byte_slice(2) not in allowed
    return Err(refuse(f"{word} needs a value")) when index + 1 >= words.len()
    found[word.byte_slice(2)] = words[index + 1]
    index += 2
  }
  Ok(found)
}

## The value of one flag, or null.
export pure flag(given: Map[Str], name: Str) -> Str? {
  match given.get(name) {
    Ok(value) => value
    Err(_) => null
  }
}

## A flag that must be a positive integer.
export pure positive(given: Map[Str], name: Str, fallback: Int) -> Result[Int, Error] {
  let text = flag(given, name) ?? f"{fallback}"
  let value = text.parse_int() ?? 0
  return Err(refuse(f"--{name} must be a positive integer")) when value <= 0
  Ok(value)
}

proc new_session_id() -> Result[Str, Error] {
  let hex = random.bytes(16)?.hex()
  Ok(f"{hex[0..8]}-{hex[8..12]}-4{hex[13..16]}-8{hex[17..20]}-{hex[20..32]}")
}

# The child sees only these variables: its shell tool can reach the network on macOS, and an inherited xAI API key would be billed when no login is active.
proc child_env() -> Result[Map[Bytes], Error] {
  var found: Map[Bytes] = {}
  for name in INHERITED {
    let value = env.get_or(name, "")?
    if value != "" { found[name] = bytes.from_text(value) }
  }
  Ok(found)
}

## Run a Grok subcommand that needs no model, in the environment every run gets.
export proc ask(bin: Str, word: Str) -> Result[Answer, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let output = fp"{scratch.host_path()?}/out"
  let errors = fp"{scratch.host_path()?}/err"
  let status = process.run(process.command_argv(bin, [bin, word], env: child_env()?, env_clear: true, stdin: p"/dev/null", stdout: output, stderr: errors, timeout: 60s))?
  Ok(Answer(code: if status.exited() { status.exit_code()? } else { -1 }, text: (output.read_text()? + errors.read_text()?).trim()))
}

pure wire(sandbox: Sandbox) -> Str {
  match sandbox {
    Strict => "strict"
    ReadOnly => "read-only"
    Workspace => "workspace"
  }
}

pure argv_for(options: Options, sandbox: Str, session: Str) -> List[Str] {
  var argv = [options.bin, "-p", options.prompt, "--output-format", "streaming-json", "--no-auto-update", "--always-approve", "--sandbox", sandbox,
              "--max-turns", f"{options.max_turns}", "--no-subagents", "--no-memory", "--disable-web-search"]
  argv += if options.resume != null { ["--resume", session] } else { ["--session-id", session] }
  if let model = options.model { argv += ["--model", model] }
  if let effort = options.effort { argv += ["--effort", effort] }
  argv
}

pure text_field(event: Map[Any], name: Str) -> Str? {
  match event.get(name) {
    Ok(found) => found.require(Str) ?? null
    Err(_) => null
  }
}

pure quota_error(message: Str) -> Bool {
  let lower = message.lower()
  "usage limit" in lower or "rate limit" in lower or "quota" in lower or "429" in lower
}

pure classify(terminal: Map[Any]?, ended: Ended) -> Ending {
  if let failure = ended.failure { return failure }
  let signalled = ended.exit_code == 130 or ended.exit_code == 143
  if let event = terminal {
    if text_field(event, "type") == "error" {
      return .Cancelled when signalled
      return if quota_error(text_field(event, "message") ?? "") { .Quota } else { .Failed }
    }
    guard let reason = text_field(event, "stopReason") else { return .Protocol }
    return reason.require(Ending) ?? .Unknown
  }
  return .Cancelled when signalled
  if ended.exit_code == 0 { .Truncated } else { .Failed }
}

pure models_in(spend: Map[Any]) -> List[Str] {
  match spend.get("modelUsage") {
    Ok(found) => (found.require(Map[Any]) ?? {}).keys()
    Err(_) => []
  }
}

## Execute one run and report what Grok said about it.
export proc run_once(options: Options) -> Result[Outcome, Error] {
  let session = options.resume ?? new_session_id()?
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let output = fp"{scratch.host_path()?}/stdout.jsonl"
  let errors = fp"{scratch.host_path()?}/stderr.txt"
  let started = time.monotonic()?
  let status = process.run(process.command_argv(options.bin, argv_for(options, wire(options.sandbox), session), cwd: options.cwd, env: child_env()?, env_clear: true, stdin: p"/dev/null", stdout: output,
                                                stderr: errors, timeout: 1s * options.timeout))
  let elapsed = (time.monotonic()? - started) / 1000000
  let ended = match status {
    Ok(done) if done.kind == "exec" => Ended(exit_code: null, failure: .NotStarted)
    Ok(done) => Ended(exit_code: if done.signaled() { 128 + done.signal_number()? } else { done.exit_code()? }, failure: null)
    Err(ProcessError.Timeout {..}) => Ended(exit_code: null, failure: .TimedOut)
    Err(_) => Ended(exit_code: null, failure: .NotStarted)
  }

  var text = ""
  var terminal: Map[Any]? = null
  var events = 0
  var malformed = 0
  for line in (output.read_text() ?? "").lines() {
    continue when line.trim() == ""
    guard let event = try { json.decode(line)?.require(Map[Any])? } else {
      malformed += 1
      continue
    }
    events += 1
    let kind = text_field(event, "type") ?? ""
    if kind == "text" { text += text_field(event, "data") ?? "" }
    if kind == "end" or kind == "error" { terminal = event }
  }

  let last: Map[Any] = terminal ?? {}
  var spend: Map[Any] = {}
  for name in SPEND_FIELDS {
    if let Ok(value) = last.get(name) { spend[name] = value }
  }
  let classification = classify(terminal, ended)
  let reported = text_field(last, "sessionId")
  let models = models_in(spend)
  let message = if last.get("message") is Ok(_) { text_field(last, "message") } else { text_field(last, "error") }
  let session_contradicted = reported != null and reported != session
  let model_contradicted = options.model != null and models.len() > 0 and models != [options.model ?? ""]
  Ok(Outcome(classification: classification, stop_reason: text_field(last, "stopReason"), ok: classification == .EndTurn and ended.exit_code == 0 and !session_contradicted and !model_contradicted,
             exit_code: ended.exit_code, error_message: message, requested_session: session, session_id: reported,
             requested_model: options.model, requested_effort: options.effort, models: models, spend: spend, text: text, events: events,
             malformed_events: malformed, elapsed_ms: elapsed))
}
