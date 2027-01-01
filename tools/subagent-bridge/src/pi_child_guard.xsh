##! Decides what a Pi worker may do with subagents. `child-guard.mjs` asks it in each Pi child: {"event":"session"} for the agents the child may
##! start, {"event":"call","tool":...,"input":...} for a tool call. USR_BRIDGE_PI_AGENT names the root agent whose rules hold for all of them.

use json_record as records
use pi_profile
use policy_data as data

error GuardError = Invalid

const DISABLED = "subagent-bridge is disabled in harnesses.json; use the current harness's native subagents"
const DENIED_FIELDS = [
  "model", "cwd", "worktree", "tools", "skills", "runner", "machine", "script", "workflow", "tasks", "chain", "parallel", "count", "commands",
  "extensions", "subagentOnlyExtensions",
]
const CONTROL_ACTIONS = ["list", "get", "status", "children.list", "lane.status", "guide", "interrupt", "stop", "steer", "resume"]
const CONTROL_FIELDS = ["action", "id", "index", "message", "mode", "view", "lines"]
const START_FIELDS = ["agent", "task", "async", "options"]
const TASK_LIMIT = 32000

let root = (module.path() ?? p"pi_child_guard.xsh").parent().parent().parent().parent()

pure outside(request: Map[Any], fields: List[Str]) -> Bool {
  request.keys() |> any { |name| name not in fields }
}

pure control_refusal(request: Map[Any], agent: Str, switches: List[data.SwitchState]) -> Str? {
  let action = records.text(request, "action") ?? ""
  if action not in CONTROL_ACTIONS or outside(request, CONTROL_FIELDS) {
    return "Nested delegation permits only read/control actions and explicit single-child starts"
  }
  return null when action not in ["resume", "steer"]
  return DISABLED when !data.on(switches, .SubagentBridge)
  if data.pi_provider_enabled(pi_profile.provider_of_agent(agent), switches) { null } else { "This Pi provider is disabled in harnesses.json" }
}

pure start_refusal(request: Map[Any], agent: Str, tier: Str, switches: List[data.SwitchState]) -> Str? {
  return DISABLED when !data.on(switches, .SubagentBridge)
  return "Nested delegation accepts only agent, task, async, and an options.agentScope pin" when outside(request, START_FIELDS)
  let options = records.object(records.field(request, "options")) ?? {}
  if options.keys() != ["agentScope"] or options["agentScope"] != "user" {
    return "Nested delegation requires options.agentScope=user with no other options"
  }
  let task = records.text(request, "task") ?? ""
  return "Nested delegation requires a nonempty bounded task" when task.trim() == "" or records.units(task) > TASK_LIMIT
  let child = records.text(request, "agent") ?? ""
  return f"Tier {tier} cannot delegate to {if child == "" { "an unnamed agent" } else { child }}" when child not in pi_profile.children_of(pi_profile.provider_of_agent(agent), tier)
  if data.pi_provider_enabled(pi_profile.provider_of_agent(child), switches) { null } else { "The requested Pi provider is disabled in harnesses.json" }
}

# Why a tool call is refused, or null. Only the subagent tools are judged here.
pure refusal(agent: Str, tier: Str, tool: Str, input: Any, switches: List[data.SwitchState]) -> Str? {
  return "Nested workflow scripts are not permitted by usr tier policy" when tool == "subagent_launch"
  return null when tool != "subagent"
  let request = records.object(input)
  return "Malformed nested subagent request" when request == null
  if request.keys() |> any { |name| name in DENIED_FIELDS } {
    return "Nested delegation cannot override model, worktree, provider, tools, or workflow execution"
  }
  if "action" in request { control_refusal(request, agent, switches) } else { start_refusal(request, agent, tier, switches) }
}

proc decide() -> Result[Map[Any], Error] {
  let agent = env.get_or("USR_BRIDGE_PI_AGENT", "")?
  let tier = pi_profile.tier_of_agent(agent)
  return Err(GuardError.Invalid("the root agent is not one of the bridge's tiers")) when tier == null
  let switches = data.parse_switches((root / "harnesses.json").read_text()?)?
  let asked = json.decode(io.stdin_bytes()?.decode_lossy())?.require(Map[Any])?
  match records.text(asked, "event") ?? "" {
    "session" => {
      let children = pi_profile.children_of(pi_profile.provider_of_agent(agent), tier)
      Ok({allowedAgents: if data.on(switches, .SubagentBridge) { pi_profile.enabled_children(children, switches) } else { [] }})
    }
    "call" => Ok({reason: refusal(agent, tier, records.text(asked, "tool") ?? "", records.field(asked, "input"), switches)})
    else => Err(GuardError.Invalid("unknown event"))
  }
}

match decide() {
  Ok(answer) => io.write_stdout(json.encode(answer)? + "\n")?
  Err(failure) => {
    io.write_stderr(f"pi_child_guard: {failure.message}\n")?
    exit 1
  }
}
