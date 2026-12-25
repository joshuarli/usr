##! What a Pi API session may do: its settings, native worker roles, model scope and guards, written for tools/pi/codex-api.mjs to apply.

const PROVIDER = "openai"
const PLACEHOLDER = "sk-pi-codex-api-placeholder"
const CODING_TOOLS = ["read", "bash", "edit", "write", "grep", "find", "ls"]
const READ_TOOLS = ["read", "grep", "find", "ls"]
const UNEXPECTED = ["auth.json", "models.json", "models-store.json", "mcp.json"]
const BATCH_ROLE = "pi-codex-api-worker"
const TIMEOUT_MS = 14400000

## One model at one reasoning level.
export type Lane = {model: Str, thinking: Str}
## A native worker that the session may start.
export type Role = {name: Str, lane: Lane, tools: List[Str], description: Str, prompt: Str}
## Where a session runs: the verified Pi release, its private profile directory and its history.
export type Place = {root: Path, runtime: Path, profile: Path, sessions: Path}
## The choices of an interactive launch.
export type Options = {
  continue_last: Bool = false, resume: Bool = false, session: Str? = null, no_session: Bool = false, name: Str? = null, model: Str? = null, thinking: Str? = null,
  fullscreen: Bool = false, list_models: Bool = false, print: Bool = false, prompt: Str = "",
}

## Whether the profile offers codemode.
export proc codemode(root: Path) -> Result[Bool, Error] {
  json.get(json.read(root / "tools/pi/codemode-policy.json")?, ["enabled"], false).require(Bool)
}

## The interactive roles. They spend direct API credits, so they do not follow the subscription-backed worker policy.
export pure roles(scripted: Bool) -> List[Role] {
  let luna = Lane(model: "gpt-6-luna", thinking: "medium")
  let sol = Lane(model: "gpt-6.2-sol", thinking: "medium")
  let coding = if scripted { [@CODING_TOOLS, "codemode"] } else { CODING_TOOLS }
  [Role(name: f"pi-codex-api-{kind.name}", lane: kind.lane, tools: kind.tools,
     description: f"Native OpenAI {kind.lane.model}/{kind.lane.thinking} {kind.name} for focused coding tasks",
     prompt: "Complete the assigned task and report findings, changes, and verification. Do not delegate further.")
   for kind in [{name: "scout", lane: luna, tools: READ_TOOLS}, {name: "mechanic", lane: luna, tools: coding},
     {name: "worker", lane: sol, tools: coding}, {name: "expert", lane: sol, tools: coding}]]
}

pure only(wanted: Bool, value: Str) -> List[Str] {
  if wanted { [value] } else { [] }
}

pure unique(values: List[Str]) -> List[Str] {
  var kept: List[Str] = []
  for value in values { if value not in kept { kept += [value] } }
  kept
}

## The models that children may use, for all of them and for each role.
export pure model_scope(offered: List[Role], per_agent: Bool) -> Map[Any] {
  var scope: Map[Any] = {enforce: true, strict: true, allow: unique([f"{PROVIDER}/{role.lane.model}" for role in offered])}
  if per_agent { scope["agents"] = {[role.name]: {allow: [f"{PROVIDER}/{role.lane.model}"]} for role in offered} }
  scope
}

## What the guard in the parent and in every child enforces.
export pure policy(offered: List[Role]) -> Map[Any] {
  {catalog: {provider: PROVIDER, api: "openai-responses", base_url: "https://api.openai.com/v1", prefix: "gpt-", denied: "astra"}, lanes: [role.lane for role in offered]}
}

pure definition(role: Role) -> Map[Any] {
  {description: role.description, systemPrompt: role.prompt, model: f"{PROVIDER}/{role.lane.model}", thinking: role.lane.thinking, runner: {type: "pi"},
    tools: role.tools, extensions: [], defaultContext: "fresh", defaultAsync: false, defaultTimeoutMs: TIMEOUT_MS, inheritProjectContext: true}
}

pure common(place: Place, offered: List[Role], guards: List[Str], mode: Map[Any]) -> Map[Any] {
  let extensions = [(place.root / "dotfiles/base/.pi/agent/extensions" / name).display() for name in guards]
  let package = place.runtime / "node_modules/@earendil-works/pi-coding-agent"
  let shared: Map[Any] = {
    runtime: place.runtime.display(), profile: place.profile.display(), sessions: place.sessions.display(), policy: policy(offered),
    roles: {[role.name]: definition(role) for role in offered},
    ceiling: {allowedAgents: [role.name for role in offered], allowedTools: unique([tool for role in offered for tool in role.tools])},
    extensions: extensions, child_extensions: [(place.root / "tools/pi/codex-api-guard.mjs").display(), @extensions],
    environment: {
      PI_CODING_AGENT_DIR: place.profile.display(), PI_CODING_AGENT_SESSION_DIR: place.sessions.display(),
      PI_SUBAGENTS_PI_CODING_AGENT_PACKAGE_ROOT: package.display(), PI_SUBAGENTS_TEMP_ROOT: f"{place.profile}/tmp", PI_OFFLINE: "1", PI_PROGRAM_STATUS: "1", PI_SKIP_VERSION_CHECK: "1", OPENAI_API_KEY: PLACEHOLDER,
    },
  }
  var setup = mode
  for {key, value} in shared { setup[key] = value }
  setup
}

# Pi itself may have written the file in an earlier start, but only with these contents.
proc owned(location: Path, value: Map[Any]) -> Result[Unit, Error] {
  let text = json.encode(value)? + "\n"
  location.parent().mkdir(parents: true)?
  if location.exists()? {
    if location.read_text()? != text { fail f"The Pi API profile contains unexpected configuration: {location.name()}" }
    return Ok()
  }
  location.write(text, mode: 0o600)
}

proc written(place: Place, settings: Map[Any], setup: Map[Any]) -> Result[Path, Error] {
  for name in UNEXPECTED { if (place.profile / name).exists()? { fail f"The Pi API profile contains unexpected configuration: {name}" } }
  owned(place.profile / "settings.json", settings)?
  owned(place.profile / "extensions/subagent/config.json", {
    toolActivation: "eager", enableSlashCommands: false, asyncByDefault: false, maxSubagentDepth: 1, programStatus: false, scheduledRuns: {enabled: false},
    disabledFeatures: ["agent-management", "watchdog", "panes", "missions", "external-machines", "extension-bindings", "workflow-scripts"],
  })?
  let location = place.profile / "setup.json"
  location.write(json.encode(setup)?, mode: 0o600)?
  Ok(location)
}

## Writes the profile and setup of one unattended job; returns the setup file.
export proc batch(place: Place, lane: Lane, prompt: Str) -> Result[Path, Error] {
  let worker = Role(name: BATCH_ROLE, lane:, tools: CODING_TOOLS, description: f"Local {lane.model} worker for a focused delegated coding task",
    prompt: "Complete the assigned task in the current project and report your findings or edits.")
  let effort = if lane.thinking == "off" { "none" } else { lane.thinking }
  let setup = common(place, [worker], ["git-execution-guard.js", "shell-rule.js", "disk-pressure.js"], {
    batch: true, parent: lane, wire_effort: effort, tools: [@CODING_TOOLS, "subagent"], parent_extensions: [], commands: [],
    session: Options(), list_models: false, print: true, prompt: prompt, status: null,
    system: f"For a focused delegated coding task, call subagent with agent \"{BATCH_ROLE}\" and a task. The worker runs in the foreground.",
    refusal: f"Use {BATCH_ROLE} with a task and optional async:false. Model and launch overrides are disabled.",
  })
  written(place, {
    defaultProvider: PROVIDER, defaultModel: lane.model, defaultThinkingLevel: lane.thinking, cacheWarming: "off", packages: [],
    subagents: {
      disableBuiltins: true, defaultProvider: PROVIDER, defaultModel: lane.model, defaultThinking: lane.thinking, maxThinking: lane.thinking,
      defaultExtensions: [], agentExcludeDirs: ["~/.agents"], modelScope: model_scope([worker], false),
    },
  }, setup)
}

## Writes the profile and setup of one session at the terminal, or of one printed prompt; returns the setup file.
export proc interactive(place: Place, options: Options, scripted: Bool) -> Result[Path, Error] {
  let offered = roles(scripted)
  let listed = [f"{role.name} ({role.lane.model}/{role.lane.thinking})" for role in offered].join(", ")
  let parent: Map[Any] = {model: options.model, thinking: options.thinking}
  let tools = [@CODING_TOOLS, "subagent", @only(scripted, "codemode")]
  let goal = place.root / "dotfiles/base/.pi/agent/extensions/pi-goal/index.ts"
  let setup = common(place, offered, ["git-execution-guard.js", "disk-pressure.js"], {
    batch: false, parent: parent, wire_effort: null, tools: tools, parent_extensions: only(!options.print, goal.display()), commands: only(!options.print, "goal"),
    session: options, list_models: options.list_models, print: options.print, fullscreen: options.fullscreen, prompt: options.prompt,
    status: "OpenAI API · Luna/Sol lanes · no Astra",
    system: f"Use native subagent with one of {listed} and task. This profile spends API credits: choose the cheapest capable lane, scout for read-only discovery, mechanic for mechanical edits, worker for substantive implementation, expert only for difficult judgment. Prefer doing trivial tasks directly to spawning a child. Do not automatically escalate or substitute a more expensive model on failure; report the failed lane and wait for explicit approval before escalating. No god tier. Delegate in the foreground without model, runner, or background overrides. Scout is read-only; other roles can edit. No further delegation.",
    refusal: "Use a pi-codex-api scout/mechanic/worker/expert with a task. Only foreground native Pi jobs without launch overrides are allowed.",
  })
  let first = offered[0].lane
  written(place, {
    defaultProvider: PROVIDER, defaultModel: options.model ?? "gpt-6.2-sol", defaultThinkingLevel: options.thinking ?? "medium",
    theme: "dark", quietStartup: true, lastChangelogVersion: "1.10.0", cacheWarming: "off", packages: [], skills: ["~/.agents/skills"],
    subagents: {
      disableBuiltins: true, defaultProvider: PROVIDER, defaultModel: first.model, defaultThinking: first.thinking, maxThinking: "high",
      defaultExtensions: [], agentExcludeDirs: ["~/.agents"], modelScope: model_scope(offered, true),
    },
  }, setup)
}
