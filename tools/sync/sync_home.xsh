##! Declare sync's home graph and select its goals exactly as Python sync's `graph`, `default_goals`, `bridge_goals` and `tools_goals` do.

use sync_host
use sync_inventory

## The declared home graph: task names in declaration order with their prerequisites, exclusive resources and reconcile flags.
export type Home = {declared: List[Str], needs: Map[List[Str]], resources: Map[List[Str]], reconcile: Set[Str]}

## What selects the graph: the platform, whether this host runs Alpine or Laputa, and the harness switchboard.
export type Shape = {platform: Str, alpine: Bool, laputa: Bool, switches: Map[Bool]}

const BRIDGE = "subagent-bridge"
const FIXED_TOOLS = ["uv", "nodejs", "claude", "opencode", "pi"]

proc add(home: Home, name: Str, needs: List[Str], resources: List[Str], reconcile: Bool) -> Home {
  Home(declared: home.declared.push(name), needs: home.needs.set(name, needs), resources: home.resources.set(name, resources),
       reconcile: if reconcile { home.reconcile.add(name) } else { home.reconcile })
}

## The shape of this host's graph.
export proc shape(platform: Str, switches: Map[Bool]) -> Result[Shape, Error] {
  Ok(Shape(platform: platform, alpine: platform == "linux" and sync_host.is_alpine()?,
           laputa: platform == "linux" and sync_inventory.os_id()? == "laputa", switches: switches))
}

## Declare every task for `names` as Python's `graph` does; `setup` orders tools after links and host provisioning.
export proc declare(shape: Shape, names: List[Str], setup: Bool, tools_only: Bool) -> Result[Home, Error] {
  var home = Home(declared: [], needs: {}, resources: {}, reconcile: set.empty())
  home = add(home, "links", [], ["home-links"], false)
  if shape.alpine { home = add(home, "host:alpine", [], ["host:packages"], true) }
  if shape.laputa { home = add(home, "host:laputa", [], [], false) }
  if shape.platform == "darwin" { home = add(home, "host:mac-packages", [], ["host:packages"], false) }
  for tool in sync_inventory.declared(names + FIXED_TOOLS) {
    var needs: List[Str] = if setup { ["links"] } else { [] }
    if shape.alpine and setup { needs = needs.push("host:alpine") }
    needs = needs + [f"tool:{need}" for need in sync_inventory.prerequisites(tool)]
    home = add(home, f"tool:{tool}", needs, [f"tool:{tool}"], true)
  }
  home = add(home, "pi-extensions", ["links", "tool:pi"], ["pi-config"], true)
  let active = shape.switches.get(BRIDGE)?
  let pi_bridge = if active { ["pi-extensions", "tool:nodejs", "tool:pi"] } else { ["links"] }
  let claude_bridge = if !active { ["links"] } else if shape.switches.get("pi")? { pi_bridge } else { ["links", "tool:nodejs"] }
  home = add(home, "claude-mcp", claude_bridge, ["claude-config", "pi-sdk-install"], false)
  home = add(home, "pi-mcp", pi_bridge, ["pi-config", "pi-sdk-install"], false)
  home = add(home, "pi-auth", if tools_only { ["tool:pi"] } else { ["links", "tool:pi"] }, ["pi-config"], false)
  home = add(home, "opencode-mcp", ["links"], ["opencode-config"], false)
  home = add(home, "mail-mcp", ["links"], ["claude-config", "opencode-config", "pi-config"], false)
  home = add(home, "kache", if shape.platform == "darwin" { ["links", "host:mac-packages"] } else { ["links"] }, ["toolchain"], false)
  Ok(home)
}

## The bridge registrations to reconcile; a disabled bridge selects removal of all three registrations.
export proc bridge_goals(switches: Map[Bool]) -> Result[List[Str], Error] {
  let active = switches.get(BRIDGE)?
  var goals: List[Str] = if active { [] } else { ["claude-mcp", "pi-mcp", "opencode-mcp"] }
  let lane = switches.get("codex")? or (switches.get("pi")? and (switches.get("opencode-go")? or switches.get("devin")?))
  if active and switches.get("claude")? and lane { goals = goals.push("claude-mcp") }
  if switches.get("pi")? {
    if active { goals = goals.push("pi-mcp") }
    if switches.get("opencode-go")? { goals = goals.push("pi-auth") }
  }
  if active and switches.get("opencode")? { goals = goals.push("opencode-mcp") }
  Ok(goals + mail_goals(switches)?)
}

proc mail_goals(switches: Map[Bool]) -> Result[List[Str], Error] {
  let used = switches.get("claude")? or switches.get("codex")? or switches.get("opencode")? or switches.get("pi")?
  Ok(if used { ["mail-mcp"] } else { [] })
}

## The goals of `apply`, `plan` and `doctor`: links, the default tools, host packages, the profile's bridges, and kache.
export proc default_goals(shape: Shape, profile: Str, tools: List[Str], rustup: Bool) -> Result[List[Str], Error] {
  var goals = ["links"] + [f"tool:{name}" for name in tools]
  if shape.platform == "darwin" { goals = goals.push("host:mac-packages") }
  if shape.laputa { goals = goals.push("host:laputa") }
  if profile not in ["server", "control-plane", "laputa"] {
    goals = goals + bridge_goals(shape.switches)?
  } else if !shape.switches.get(BRIDGE)? {
    goals = goals + ["claude-mcp", "pi-mcp", "opencode-mcp"]
  }
  if profile == "laputa" { goals = goals + mail_goals(shape.switches)? }
  if shape.platform == "darwin" or rustup { goals = goals.push("kache") }
  Ok(goals)
}

## The goals of `apply`, `plan` and `doctor` on a CPU older than x86-64-v3, which runs only the portable `tools` and no bridge or kache.
export pure portable_goals(shape: Shape, tools: List[Str]) -> List[Str] {
  ["links"] + (if shape.alpine { ["host:alpine"] } else { [] }) + [f"tool:{name}" for name in tools]
}

## The goals of `tools`: the chosen tools, plus pi-auth when Pi uses the default agent directory with opencode-go.
export proc tools_goals(switches: Map[Bool], chosen: List[Str], agent_dir: Str) -> Result[List[Str], Error] {
  var goals = [f"tool:{name}" for name in chosen]
  if "pi" in chosen and switches.get("pi")? and switches.get("opencode-go")? and agent_dir == "" { goals = goals.push("pi-auth") }
  Ok(goals)
}
