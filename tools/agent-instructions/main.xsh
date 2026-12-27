##! SessionStart and SubagentStart hook: emit the one selected instruction contract as hook context.

const INPUT_LIMIT = 1048576
const CONTRACT_LIMIT = 32768
const CLAUDE_CHILD = ".agents/instructions/child.claude.md"
const NATIVE_DELEGATION = "\n\nThis session's environment sets `USR_DELEGATION=native`: delegate assignments to the tier-matched native subagents in `orchestrate`. The bridge runtime blocks worker delegation and provider probes. Use inspect/watch/cancel for existing work; local scope bookkeeping also requires the global bridge switch to be enabled.\n"

enum Harness: Str { Claude = "claude", Codex = "codex" }

error HookError = InvalidInput | UnreadableContract | Usage

type Output = {hookEventName: Str, additionalContext: Str}
type Envelope = {hookSpecificOutput: Output}

pure text_field(payload: Map[Any], name: Str) -> Str? {
  let value = payload.get(name) ?? null
  if value == null { return null }
  match value.require(Str) {
    Ok(text) => text
    Err(_) => null
  }
}

## The tracked contract this event loads, or null for an event that loads none. A Claude child does not report its model.
pure select_contract(harness: Harness, payload: Map[Any]) -> Str? {
  let event = text_field(payload, "hook_event_name")
  if harness == .Claude and event == "SubagentStart" { return CLAUDE_CHILD }
  if event != "SessionStart" and event != "SubagentStart" { return null }
  let model = text_field(payload, "model")
  match harness {
    Claude => if model == "claude-opus-5-6" or model == "claude-opus-5-5" { ".agents/instructions/lean.claude.md" } else { ".agents/instructions/normal.claude.md" }
    Codex => if model == "gpt-6.3-astra" or model == "gpt-6.2-sol" { ".agents/instructions/lean.md" } else { ".agents/instructions/AGENTS.md" }
  }
}

proc read_contract(base: Path, relative: Str) -> Result[Str, Error] {
  let source = fp"{base}/{relative}"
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
  let selected = select_contract(harness, payload)
  if selected == null { return 0 }
  let contract = match read_contract(base, selected) {
    Ok(text) => text
    Err(_) => {
      eprint "agent-instructions: cannot read selected contract"
      return 1
    }
  }
  let notice = if selected != CLAUDE_CHILD and (env.get("USR_DELEGATION") ?? "") == "native" { NATIVE_DELEGATION } else { "" }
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
