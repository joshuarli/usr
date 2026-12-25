##! Which sessions may use the bridge's local commands, read from the environment and harnesses.json at each call.

use capabilities as caps
use json_record as records
use policy_data as data

## The bridge refuses this session or is switched off.
export error AccessError = Refused

const DEVIN_AGENT = rx"^devin_.+_agent$"
const RECOVERY = ["hello", "jobs", "status", "command", "interrupt"]

# A marker holding invalid text is still set, so it must not read as an absent one.
proc marker(name: Str) -> Str {
  env.get_or(name, "") ?? "unreadable"
}

proc native_parent() -> Str? {
  if marker("USR_DEVIN_NATIVE") == "1" or marker("DEVIN_SESSION_ID") != "" or DEVIN_AGENT.matches(marker("AI_AGENT")) {
    return "Devin"
  }
  let parent = marker("USR_NATIVE_PARENT")
  return null when parent == ""
  for id in data.HARNESSES { return caps.harness_label(id) when f"{id}" == parent }
  "Native-only"
}

## Refuses every bridge command to a session that must use its harness's native subagents.
export proc require_parent() -> Result[Unit, Error] {
  guard let parent = native_parent() else { return Ok() }
  Err(AccessError.Refused(if parent == "Devin" {
    "Devin sessions cannot use subagent-bridge; use Devin native subagents in both free and Fusion modes"
  } else {
    f"{parent} sessions cannot use subagent-bridge; use native subagents"
  }))
}

## Refuses local bookkeeping when the session or harnesses.json rules the bridge out.
export proc require_configured(root: Path) -> Result[Unit, Error] {
  require_parent()?
  let switches = data.parse_switches((root / "harnesses.json").read_text()?)?
  return Ok() when data.on(switches, .SubagentBridge)
  Err(AccessError.Refused("subagent-bridge is disabled in harnesses.json; use the current harness's native subagents"))
}

proc native_session() -> Bool {
  marker("USR_DELEGATION") == "native"
}

proc require_delegation() -> Result[Unit, Error] {
  return Ok() when !native_session()
  Err(AccessError.Refused("USR_DELEGATION=native disables bridge delegation and provider probes; use native subagents"))
}

## Refuses every command that can start or probe a worker unless the bridge serves this session.
export proc require_enabled(root: Path) -> Result[Unit, Error] {
  require_configured(root)?
  require_delegation()
}

## Refuses an owner method that can start a worker when the session selects native delegation.
export proc require_owner_access(method: Str) -> Result[Unit, Error] {
  require_parent()?
  if method in RECOVERY { Ok() } else { require_delegation() }
}

## Whether worker tools are offered. A server outlives changes to harnesses.json, so switches it does not know are ignored here.
export proc delegation_enabled(root: Path) -> Bool {
  return false when native_parent() != null or native_session()
  let switches = records.object(records.read(root / "harnesses.json") ?? null) ?? {}
  records.field(switches, "subagent-bridge") == true
}
