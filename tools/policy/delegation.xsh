##! Whether a session may delegate through the bridge, read from the environment markers and harnesses.json at each call.

use capabilities as caps
use policy_data as data

## A native-only session is refused bridge commands.
export error DelegationError = Refused

const DEVIN_AGENT = rx"^devin_.+_agent$"

# A marker holding invalid text is still set, so it must not read as an absent one.
proc marker(name: Str) -> Str {
  env.get_or(name, "") ?? "unreadable"
}

## The native harness that owns this session and is owed native subagents, or null when none does.
export proc native_parent() -> Str? {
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
  Err(DelegationError.Refused(if parent == "Devin" {
    "Devin sessions cannot use subagent-bridge; use Devin native subagents in both free and Fusion modes"
  } else {
    f"{parent} sessions cannot use subagent-bridge; use native subagents"
  }))
}

## Whether this session selects native delegation instead of bridge workers.
export proc native_session() -> Bool {
  marker("USR_DELEGATION") == "native"
}

proc switches(root: Path) -> Map[Any] {
  let content = match (root / "harnesses.json").read_bytes() {
    Ok(found) => found
    Err(_) => { return {} }
  }
  let decoded = match json.decode(content.decode_lossy()) {
    Ok(value) => value
    Err(_) => { return {} }
  }
  decoded.require(Map[Any]) ?? {}
}

## Whether worker tools are offered. A server outlives changes to harnesses.json, so switches it does not know are ignored here.
export proc delegation_enabled(root: Path) -> Bool {
  return false when native_parent() != null or native_session()
  (switches(root).get("subagent-bridge") ?? null) == true
}
