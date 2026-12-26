##! Renders XFX profile settings and the scoped FX_HOME profile files from typed policy.

use policy_data as data

## The schema XFX prints for generated settings.
export const SCHEMA = "xfx.settings.generate/v1"
## The native XFX profiles generated from policy.
export const PROFILES = ["scout", "mechanic", "worker", "interactive"]
## A profile that cannot be rendered from the typed policy.
export error XfxProfileError = Invalid

type HookEntry = {matcher: Str, command: Str, timeout: Int}

const HOOKS: List[HookEntry] = [
  HookEntry(matcher: "shell", command: "h=\"$HOME/.local/bin/usr-hook\"; [ -x \"$h\" ] && exec \"$h\" shellrule; exec true", timeout: 5),
  HookEntry(matcher: "shell|edit_file|write_file", command: "h=\"$HOME/.local/bin/usr-hook\"; [ -x \"$h\" ] && exec \"$h\" disk; exec \"$HOME/.local/bin/agent-disk-pressure\" hook", timeout: 5),
  HookEntry(matcher: "edit_file|write_file", command: "h=\"$HOME/.local/bin/usr-hook\"; [ -x \"$h\" ] && exec \"$h\" standards; exec \"$HOME/.local/bin/standards\" hook", timeout: 5),
  HookEntry(matcher: "", command: "h=\"$HOME/.local/bin/usr-hook\"; [ -x \"$h\" ] && exec \"$h\" mail UserPromptSubmit; exec agent-mail hook UserPromptSubmit", timeout: 10),
]

proc invalid(message: Str) -> Error {
  XfxProfileError.Invalid(message)
}

pure permissions(profile: data.XfxProfile, tier: Str) -> Map[Str] {
  if profile.interactive {
    return {
      "*": "deny", read: "allow", edit: "ask", bash: "ask", shell: "ask", terminal: "ask",
      subagent: "deny", toolbox: "allow", web_fetch: "deny", web_search: "deny",
    }
  }
  if tier == "scout" {
    return {
      "*": "deny", read: "allow", edit: "deny", bash: "deny", shell: "deny", terminal: "deny",
      subagent: "deny", toolbox: "deny", web_fetch: "deny", web_search: "deny",
    }
  }
  {
    "*": "deny", read: "allow", edit: "allow", bash: "ask", shell: "ask", terminal: "ask",
    subagent: "deny", toolbox: "deny", web_fetch: "deny", web_search: "deny",
  }
}

proc tier_of(name: Str) -> Str {
  if name == "interactive" { "worker" } else { name }
}

## Renders one XFX profile settings.json document from the typed policy.
export proc settings(pins: data.Pins, name: Str) -> Result[Str, Error] {
  guard let profile = pins.xfx.profiles.get(name) else { return Err(invalid(f"Missing XFX profile: {name}")) }
  let tier = tier_of(name)
  guard let pin = pins.xfxWorker.tiers.get(tier) else { return Err(invalid(f"Missing XFX pin: {tier}")) }
  let provider = f"{pin.provider}"
  let protocol = if provider == "opencode-go" { "openai-chat-completions" } else { return Err(invalid(f"Unsupported XFX provider: {provider}")) }
  let connection: Map[Any] = {protocol: protocol, base_url: pins.xfx.endpoint, auth: {type: "none"}}
  let document: Map[Any] = {
    schema: SCHEMA, provider: provider, models: {[provider]: pin.model}, providers: {[provider]: connection},
    effort: f"{pin.effort}", tools: profile.tools, permission: permissions(profile, tier), interactive: profile.interactive,
  }
  Ok(json.encode(document, pretty: true)? + "\n")
}

## Renders the FX-compatible PreToolUse hook file for the scoped XFX profile.
export proc hooks_json() -> Result[Str, Error] {
  let groups = [{
    matcher: entry.matcher, hooks: [{type: "command", command: entry.command, timeout: entry.timeout}],
  } for entry in HOOKS]
  Ok(json.encode({hooks: {PreToolUse: groups}}, pretty: true)? + "\n")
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
  let payload = f"PreToolUse\u{0}{entry.matcher}\u{0}shell\u{0}{entry.command}\u{0}{entry.timeout * 1000}\u{0}proceed"
  Ok(hash.sha256(bytes.from_text(payload)).hex())
}

## Renders hooks-trust.json approving the profile hooks.json at HOME.
export proc hooks_trust(home: Path) -> Result[Str, Error] {
  var parts: List[Bytes] = []
  for entry in HOOKS {
    let digest = hook_digest(entry)?
    let id = digest[0..12]
    let id_bytes = bytes.from_text(id)
    parts = parts.push(u64le(id_bytes.len())?)
    parts = parts.push(id_bytes)
    parts = parts.push(bytes.from_text(digest))
  }
  let document: Map[Any] = {
    version: 1, folders: [], approved: [{path: f"{home}/hooks.json", hooks_sha256: bytes.concat(parts).hex()}],
  }
  Ok(json.encode(document, pretty: true)? + "\n")
}

## Renders the scoped XFX mcp.json exposing the shared agent-mail stdio server.
export proc mcp_json() -> Result[Str, Error] {
  Ok(json.encode({mcp: {"agent-mail": {command: "agent-mail", args: ["mcp"]}}}, pretty: true)? + "\n")
}
