##! Which sessions may use the bridge's local commands, read from the environment and harnesses.json at each call.

use delegation
use policy_data as data

## The bridge refuses this session or is switched off.
export error AccessError = Refused

const RECOVERY = ["hello", "jobs", "status", "command", "interrupt"]

## Refuses every bridge command to a session that must use its harness's native subagents.
export proc require_parent() -> Result[Unit, Error] {
  delegation.require_parent()?
  Ok()
}

## Refuses local bookkeeping when the session or harnesses.json rules the bridge out.
export proc require_configured(root: Path) -> Result[Unit, Error] {
  require_parent()?
  let switches = data.parse_switches((root / "harnesses.json").read_text()?)?
  return Ok() when data.on(switches, .SubagentBridge)
  Err(AccessError.Refused("subagent-bridge is disabled in harnesses.json; use the current harness's native subagents"))
}

proc require_delegation() -> Result[Unit, Error] {
  return Ok() when !delegation.native_session()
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
  delegation.delegation_enabled(root)
}
