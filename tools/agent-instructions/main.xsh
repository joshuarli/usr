##! SessionStart hook: emit the one selected instruction contract as hook context.

const INPUT_LIMIT = 1048576
const CONTRACT_LIMIT = 32768
const PROMPT_LIMIT = 2048
const PROMPT_NOTICE = "The submitted prompt exceeds 2,048 UTF-8 bytes. If owner-authored and not an explicit prompt-only request, read p in inline mode and apply simplify within the task; continue the original request in this turn. Skip delegated or generated input."
const NATIVE_DELEGATION = "\n\nThis session's environment sets `USR_DELEGATION=native`: delegate assignments to the tier-matched native subagents in `orchestrate`. The bridge runtime blocks worker delegation and provider probes. Use inspect/watch/cancel for existing work; local scope bookkeeping also requires the global bridge switch to be enabled.\n"

enum Harness: Str { Claude = "claude", Codex = "codex" }
enum Profile { Normal, Lean }

error HookError = InvalidInput | UnreadableContract | Usage

type Output = {hookEventName: Str, additionalContext: Str}
type Envelope = {hookSpecificOutput: Output}

pure contract_path(harness: Harness, profile: Profile) -> Str {
  match harness {
    Claude => match profile {
      Normal => ".agents/instructions/normal.claude.md"
      Lean => ".agents/instructions/lean.claude.md"
    }
    Codex => match profile {
      Normal => ".agents/instructions/AGENTS.md"
      Lean => ".agents/instructions/lean.md"
    }
  }
}

pure text_field(payload: Map[Any], name: Str) -> Str? {
  let value = payload.get(name) ?? null
  if value == null { return null }
  match value.require(Str) {
    Ok(text) => text
    Err(_) => null
  }
}

pure select_profile(harness: Harness, payload: Map[Any]) -> Profile? {
  let event = text_field(payload, "hook_event_name")
  if event == null { return null }
  let child_start = harness == .Codex and event == "SubagentStart"
  if event != "SessionStart" and !child_start { return null }
  let model = text_field(payload, "model")
  if harness == .Claude and model == "claude-opus-5-5" { return .Lean }
  if harness == .Codex and (model == "gpt-6.3-astra" or model == "gpt-6.2-sol") { return .Lean }
  .Normal
}

proc read_contract(base: Path, harness: Harness, profile: Profile) -> Result[Str, Error] {
  let source = fp"{base}/{contract_path(harness, profile)}"
  let size = fs.stat(source)?.size
  if size > CONTRACT_LIMIT { return Err(HookError.UnreadableContract("oversized contract")) }
  let text = bytes.read_at(source, 0, size, true)?.utf8()?
  if text.trim() == "" { return Err(HookError.UnreadableContract("empty contract")) }
  Ok(text)
}

proc read_payload() -> Result[Map[Any], Error] {
  let raw = io.stdin_read(INPUT_LIMIT + 1)?
  if raw.len() > INPUT_LIMIT { return Err(HookError.InvalidInput("oversized input")) }
  json.decode(raw.utf8()?)?.require(Map[Any])
}

proc hook(base: Path, harness: Harness) -> Int {
  let payload = match read_payload() {
    Ok(decoded) => decoded
    Err(_) => {
      eprint "agent-instructions: invalid hook input"
      return 1
    }
  }
  if text_field(payload, "hook_event_name") == "UserPromptSubmit" {
    let prompt = text_field(payload, "prompt") ?? ""
    if prompt.byte_len() <= PROMPT_LIMIT { return 0 }
    let envelope = Envelope(hookSpecificOutput: Output(hookEventName: "UserPromptSubmit", additionalContext: PROMPT_NOTICE))
    print (json.encode(envelope)?)
    return 0
  }
  let profile = select_profile(harness, payload)
  if profile == null { return 0 }
  let contract = match read_contract(base, harness, profile) {
    Ok(text) => text
    Err(_) => {
      eprint "agent-instructions: cannot read selected contract"
      return 1
    }
  }
  let notice = if (env.get("USR_DELEGATION") ?? "") == "native" { NATIVE_DELEGATION } else { "" }
  let event = text_field(payload, "hook_event_name") ?? ""
  let envelope = Envelope(hookSpecificOutput: Output(hookEventName: event, additionalContext: contract + notice))
  print (json.encode(envelope)?)
  0
}

proc usage() -> Int {
  eprint "usage: agent-instructions claude|codex"
  2
}

proc run_cli(argv: List[Str]) -> Int {
  if argv.len() != 2 { return usage() }
  match argv[1].require(Harness) {
    Ok(harness) => hook(Path(argv[0]), harness)
    Err(_) => usage()
  }
}

exit run_cli(args)
