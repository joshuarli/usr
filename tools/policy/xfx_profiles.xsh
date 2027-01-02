##! Renders XFX profile settings and the scoped FX_HOME profile files from typed policy.

use policy_data as data

## The schema XFX prints for generated settings.
export const SCHEMA = "xfx.settings.generate/v1"
## A profile that cannot be rendered from the typed policy.
export error XfxProfileError = Invalid

## Hook events XFX reads from hooks.json, in parse order.
export const HOOK_EVENTS = ["PreToolUse", "PostToolUse", "UserPromptSubmit", "SessionStart", "Stop"]

type HookEntry = {event: Str, matcher: Str, command: Str, timeout: Int}

# Retained by principal decision (docs/verification/xfx-xd-retirement-2026-12-26.md:144): disk-pressure, mail, shellrule and standards; goal is the usr-native pi-goal mapping (tools/agent-goal).
const HOOKS: List[HookEntry] = [
  HookEntry(event: "PreToolUse", matcher: "shell", command: "h=\"$HOME/.local/bin/usr-hook\"; [ -x \"$h\" ] && exec \"$h\" shellrule; exec true", timeout: 5),
  HookEntry(event: "PostToolUse", matcher: "shell|edit_file|write_file", command: "h=\"$HOME/.local/bin/usr-hook\"; [ -x \"$h\" ] && exec \"$h\" disk; exec \"$HOME/.local/bin/agent-disk-pressure\" hook", timeout: 5),
  HookEntry(event: "PostToolUse", matcher: "edit_file|write_file", command: "h=\"$HOME/.local/bin/usr-hook\"; [ -x \"$h\" ] && exec \"$h\" standards; exec \"$HOME/.local/bin/standards\" hook", timeout: 5),
  HookEntry(event: "PostToolUse", matcher: "", command: "h=\"$HOME/.local/bin/usr-hook\"; [ -x \"$h\" ] && exec \"$h\" mail PostToolUse; exec agent-mail hook PostToolUse", timeout: 10),
  HookEntry(event: "UserPromptSubmit", matcher: "", command: "h=\"$HOME/.local/bin/usr-hook\"; [ -x \"$h\" ] && exec \"$h\" mail UserPromptSubmit; exec agent-mail hook UserPromptSubmit", timeout: 10),
  HookEntry(event: "SessionStart", matcher: "", command: "h=\"$HOME/.local/bin/usr-hook\"; [ -x \"$h\" ] && exec \"$h\" disk; exec \"$HOME/.local/bin/agent-disk-pressure\" hook", timeout: 5),
  HookEntry(event: "Stop", matcher: "", command: "h=\"$HOME/.local/bin/usr-hook\"; [ -x \"$h\" ] && exec \"$h\" mail Stop; exec agent-mail hook Stop", timeout: 10),
  HookEntry(event: "Stop", matcher: "", command: "h=\"$HOME/.local/bin/agent-goal\"; [ -x \"$h\" ] && exec \"$h\" hook; exec true", timeout: 10),
]

proc invalid(message: Str) -> Error {
  XfxProfileError.Invalid(message)
}

## MCP goal tool names XFX exposes from the scoped `goal` server, allowed on non-scout profiles.
export const GOAL_MCP_TOOLS = ["mcp_goal_create_goal", "mcp_goal_get_goal", "mcp_goal_update_goal"]

## MCP agent-mail tool names XFX exposes from the scoped `agent-mail` server, allowed on non-scout profiles.
export const MAIL_MCP_TOOLS = [
  "mcp_agent-mail_send", "mcp_agent-mail_ask", "mcp_agent-mail_reply",
  "mcp_agent-mail_pending", "mcp_agent-mail_whoami", "mcp_agent-mail_list",
]

# The goal MCP tool allows granted on non-scout profiles.
pure goal_allows() -> Map[Str] {
  {[tool]: "allow" for tool in GOAL_MCP_TOOLS}
}

# The agent-mail MCP tool allows granted on non-scout profiles.
pure mail_allows() -> Map[Str] {
  {[tool]: "allow" for tool in MAIL_MCP_TOOLS}
}

pure permissions(profile: data.XfxProfile, tier: Str, name: Str) -> Map[Str] {
  let child = if data.xfx_delegates(name) { "allow" } else { "deny" }
  if profile.interactive {
    return {
      "*": "deny", read: "allow", edit: "ask", bash: "ask", shell: "ask", terminal: "ask",
      subagent: child, toolbox: "allow", web_fetch: "deny", web_search: "deny",
      ...goal_allows(), ...mail_allows(),
    }
  }
  if tier == "scout" {
    return {
      "*": "deny", read: "allow", edit: "deny", bash: "deny", shell: "deny", terminal: "deny",
      subagent: child, toolbox: "deny", web_fetch: "deny", web_search: "deny",
    }
  }
  {
    "*": "deny", read: "allow", edit: "allow", bash: "ask", shell: "ask", terminal: "ask",
    subagent: child, toolbox: "deny", web_fetch: "deny", web_search: "deny",
    ...goal_allows(), ...mail_allows(),
  }
}

proc tier_of(pins: data.Pins, name: Str) -> Str {
  if name in pins.xfxWorker.tiers { name } else { "worker" }
}

proc encoded(profile: data.XfxProfile, name: Str, provider: Str, model: Str, effort: data.Effort, connection: Map[Any], tier: Str, max_steps: Int?) -> Result[Str, Error] {
  var document: Map[Any] = {
    schema: SCHEMA, provider: provider, models: {[provider]: model}, providers: {[provider]: connection},
    effort: f"{effort}", tools: profile.tools, permission: permissions(profile, tier, name), interactive: profile.interactive,
  }
  if data.xfx_delegates(name) {
    document["subagent"] = {
      model: model, effort: f"{effort}", max_steps: data.XFX_SUBAGENT_MAX_STEPS, timeout_seconds: data.XFX_SUBAGENT_TIMEOUT_SECONDS,
    }
  }
  if let steps = max_steps { document["max_agent_steps"] = steps }
  Ok(json.encode(document, pretty: true)? + "\n")
}

proc go_settings(pins: data.Pins, profile: data.XfxProfile, name: Str) -> Result[Str, Error] {
  let tier = tier_of(pins, name)
  guard let pin = pins.xfxWorker.tiers.get(tier) else { return Err(invalid(f"Missing XFX pin: {tier}")) }
  return Err(invalid(f"Unsupported XFX provider: {pin.provider}")) when pin.provider != .XfxGo
  let provider = f"{pin.provider}"
  let connection: Map[Any] = {protocol: "openai-chat-completions", base_url: pins.xfx.endpoint, auth: {type: "none"}}
  encoded(profile, name, provider, pin.model, pin.effort, connection, tier, null)
}

proc file_settings(pins: data.Pins, profile: data.XfxProfile, name: Str, connection: data.XfxFileConnection, tiers: Map[data.XfxPin], expected: data.XfxProvider, label: Str) -> Result[Str, Error] {
  return Err(invalid(f"XFX {label} profile disagrees with its provider: {name}")) when profile.provider != expected
  return Err(invalid(f"XFX {label} profile disagrees with its connection: {name}")) when connection.profileName != name
  let tier = tier_of(pins, name)
  guard let pin = tiers.get(tier) else { return Err(invalid(f"Missing XFX pin: {tier}")) }
  let provider = f"{profile.provider}"
  let wire: Map[Any] = {protocol: f"{connection.protocol}", base_url: connection.baseUrl, auth: {type: "file", path: connection.keyPath}}
  encoded(profile, name, provider, pin.model, pin.effort, wire, tier, null)
}

proc stencil_settings(pins: data.Pins, profile: data.XfxProfile, name: Str) -> Result[Str, Error] {
  let connection = pins.xfx.connections.stencil
  return Err(invalid(f"XFX stencil profile disagrees with its provider: {name}")) when profile.provider != .XfxStencilProvider
  return Err(invalid(f"XFX stencil profile disagrees with its connection: {name}")) when connection.profileName != name
  let pin = pins.xfxWorker.stencil
  return Err(invalid(f"Unsupported XFX provider: {pin.provider}")) when pin.provider != .XfxStencilProvider
  let provider = f"{pin.provider}"
  let wire: Map[Any] = {protocol: f"{connection.protocol}", base_url: connection.baseUrl, auth: {type: "broker"}}
  encoded(profile, name, provider, pin.model, pin.effort, wire, "worker", null)
}

## The tools of one direct API launcher role: scout stays read-only, the writer roles edit and shell.
export pure direct_role_tools(role: Str) -> List[Str] {
  if role == "scout" { ["read_file"] } else { ["read_file", "write_file", "edit_file", "shell", "subagent"] }
}

## The permission map of one direct API launcher role; headless jobs allow the role's tools, interactive sessions ask for edits and shell.
export pure direct_permissions(role: Str, headless: Bool) -> Map[Any] {
  if role == "scout" {
    return {"*": "deny", read: "allow", edit: "deny", bash: "deny", shell: "deny", terminal: "deny", subagent: "deny", toolbox: "deny", web_fetch: "deny", web_search: "deny"}
  }
  let mode = if headless { "allow" } else { "ask" }
  {"*": "deny", read: "allow", edit: "allow", bash: mode, shell: mode, terminal: mode, subagent: "allow", toolbox: "deny", web_fetch: "deny", web_search: "deny"}
}

proc direct_settings(pins: data.Pins, profile: data.XfxProfile, name: Str) -> Result[Str, Error] {
  let direct = pins.xfx.direct
  let connection = pins.xfx.connections.direct
  return Err(invalid(f"XFX direct profile disagrees with its provider: {name}")) when profile.provider != .XfxDirect
  return Err(invalid(f"XFX direct profile disagrees with its connection: {name}")) when connection.profileName != name or direct.profileName != name
  let provider = f"{profile.provider}"
  var metadata: Map[Any] = {}
  for entry in direct.models {
    var efforts: Map[Any] = {}
    for effort in entry.efforts { efforts[f"{effort}"] = {} }
    metadata[entry.model] = {context_window: entry.contextWindow, reasoning_efforts: efforts}
  }
  let wire: Map[Any] = {protocol: f"{connection.protocol}", base_url: connection.baseUrl, auth: {type: "file", path: connection.keyPath}, model_metadata: metadata}
  let child = direct.roles["worker"]
  let routes: List[Any] = [{provider: provider, model: child.model, effort: f"{child.effort}"}]
  let document: Map[Any] = {
    schema: SCHEMA, provider: provider, models: {[provider]: direct.model}, providers: {[provider]: wire},
    effort: f"{direct.effort}", tools: profile.tools, permission: permissions(profile, "worker", name), interactive: profile.interactive,
    subagent: {model: child.model, effort: f"{child.effort}", max_steps: data.XFX_SUBAGENT_MAX_STEPS, timeout_seconds: data.XFX_SUBAGENT_TIMEOUT_SECONDS, routes: routes},
  }
  Ok(json.encode(document, pretty: true)? + "\n")
}

proc subscription_settings(pins: data.Pins, profile: data.XfxProfile, name: Str) -> Result[Str, Error] {
  let connection = pins.xfx.connections.subscription
  return Err(invalid(f"XFX subscription profile disagrees with its provider: {name}")) when profile.provider != .XfxSubscriptionProvider
  return Err(invalid(f"XFX subscription profile disagrees with its connection: {name}")) when connection.profileName != name
  let sub = pins.xfxWorker.subscription
  return Err(invalid(f"Unsupported XFX provider: {sub.provider}")) when sub.provider != .XfxSubscriptionProvider
  let provider = f"{sub.provider}"
  let wire: Map[Any] = {protocol: f"{connection.protocol}", base_url: connection.baseUrl, auth: {type: "broker"}}
  encoded(profile, name, provider, sub.model, sub.effort, wire, "worker", sub.budgets.maxAgentSteps)
}

## Renders one XFX profile settings.json document from the typed policy.
export proc settings(pins: data.Pins, name: Str) -> Result[Str, Error] {
  guard let profile = pins.xfx.profiles.get(name) else { return Err(invalid(f"Missing XFX profile: {name}")) }
  match profile.provider {
    data.XfxGo => go_settings(pins, profile, name)
    data.XfxGateway => file_settings(pins, profile, name, pins.xfx.connections.gateway, pins.xfxWorker.gatewayTiers, .XfxGateway, "gateway")
    data.XfxOpenRouter => file_settings(pins, profile, name, pins.xfx.connections.openRouter, pins.xfxWorker.openRouterTiers, .XfxOpenRouter, "openrouter")
    data.XfxSubscriptionProvider => subscription_settings(pins, profile, name)
    data.XfxStencilProvider => stencil_settings(pins, profile, name)
    data.XfxDirect => direct_settings(pins, profile, name)
  }
}

pure groups_for(event: Str) -> List[Any] {
  [{
    matcher: entry.matcher, hooks: [{type: "command", command: entry.command, timeout: entry.timeout}],
  } for entry in HOOKS if entry.event == event]
}

## Renders the FX-compatible hook file for the scoped XFX profile, grouped per event in parse order.
export proc hooks_json() -> Result[Str, Error] {
  var hooks: Map[Any] = {}
  for event in HOOK_EVENTS { hooks[event] = groups_for(event) }
  Ok(json.encode({hooks: hooks}, pretty: true)? + "\n")
}

pure u64le(value: Int) -> Result[Bytes, Error] {
  var rest = value
  var out: List[Int] = []
  for _ in range(8) {
    out = out.push(rest % 256)
    rest = rest / 256
  }
  bytes.from_ints(out)?
}

pure hook_digest(entry: HookEntry) -> Result[Str, Error] {
  let payload = f"{entry.event}\u{0}{entry.matcher}\u{0}shell\u{0}{entry.command}\u{0}{entry.timeout * 1000}\u{0}proceed"
  Ok(hash.sha256(bytes.from_text(payload)).hex())
}

## Renders hooks-trust.json approving the profile hooks.json at HOME.
export proc hooks_trust(home: Path) -> Result[Str, Error] {
  var parts: List[Bytes] = []
  for event in HOOK_EVENTS {
    for entry in HOOKS {
      if entry.event == event {
        let digest = hook_digest(entry)?
        let id = digest[0..12]
        let id_bytes = bytes.from_text(id)
        parts = parts.push(u64le(id_bytes.len())?)
        parts = parts.push(id_bytes)
        parts = parts.push(bytes.from_text(digest))
      }
    }
  }
  let document: Map[Any] = {
    version: 1, folders: [], approved: [{path: f"{home}/hooks.json", hooks_sha256: bytes.concat(parts).hex()}],
  }
  Ok(json.encode(document, pretty: true)? + "\n")
}

## Renders the scoped XFX mcp.json exposing the shared agent-mail and goal stdio servers.
export proc mcp_json() -> Result[Str, Error] {
  Ok(json.encode({mcp: {
    "agent-mail": {command: "agent-mail", args: ["mcp"]},
    goal: {command: "agent-goal", args: ["mcp"]},
  }}, pretty: true)? + "\n")
}
