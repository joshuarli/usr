##! The model policy: typed tiers, efforts, switches, model pins and route plans, and the pure rules over them.

## A checkout switch in harnesses.json. The first fourteen are harnesses.
export enum Switch: Str {
  Claude = "claude", Codex = "codex", Pi = "pi", OpenCode = "opencode", OpenCodeGo = "opencode-go", Devin = "devin",
  Antigravity = "antigravity", Copilot = "copilot", Fx = "fx", Grok = "grok", Muse = "muse", DeepSeek = "deepseek", OpenRouter = "openrouter",
  Xfx = "xfx",
  SubagentBridge = "subagent-bridge", DevinFree = "devin-free", FxWorker = "fx-worker", XfxWorker = "xfx-worker",
  CodexBridgeWorker = "codex-bridge-worker", VercelTokenPass = "vercel-token-pass"
}

## A reasoning effort any harness may be pinned to.
export enum Effort: Str { Off = "off", Low = "low", Medium = "medium", High = "high", XHigh = "xhigh", Max = "max" }

## A model provider that Pi reaches.
export enum PiProvider: Str { GoProvider = "opencode-go", OpenRouterProvider = "openrouter", GatewayProvider = "vercel-ai-gateway" }

## A provider that FX reaches: the OpenCode Go connection, or its built-in Vercel AI Gateway provider.
export enum FxProvider: Str { FxGo = "opencode-go", FxGateway = "gateway" }

## The provider an XFX worker reaches: the OpenCode Go connection.
export enum XfxProvider: Str { XfxGo = "opencode-go" }

## The model class an Antigravity custom agent may select.
export enum Selector: Str { Flash = "flash", Pro = "pro" }

## A wire protocol FX can speak to a provider.
export enum FxProtocol: Str {
  ChatCompletions = "openai-chat-completions", Responses = "openai-responses", AnthropicMessages = "anthropic-messages"
}

## How a top-level Devin session picks models.
export enum DevinMode: Str { Free = "free", Fusion = "fusion" }

## One switch and its value.
export type SwitchState = {id: Switch, on: Bool}

## A model and the effort it runs at.
export type ModelPin = {model: Str, effort: Effort}
## A named native agent and its pin.
export type AgentPin = {name: Str, model: Str, effort: Effort}
## A model that Pi reaches through one provider.
export type PiPin = {providerID: PiProvider, id: Str, variant: Effort}
## An FX worker pin and the only FX release that may run it.
export type FxPin = {provider: FxProvider, model: Str, effort: Effort, runtimeVersion: Str}
## An opt-in XFX worker pin and the only XFX release that may run it.
export type XfxPin = {provider: XfxProvider, model: Str, effort: Effort, runtimeVersion: Str}

## One admitted route for bridge work.
export enum Route { CodexRoute(ModelPin), PiRoute(PiPin), FxRoute(FxPin), XfxRoute(XfxPin) }

## The ordered admission plan of a tier that may use every executor. The FX gateway route follows the FX OpenCode Go route, and the opt-in XFX route comes first.
export type LadderPlan = {pi: List[PiPin], codex: ModelPin, fx: FxPin, fxGateway: FxPin, xfx: XfxPin, terminal: PiPin}
## The ordered admission plan of a tier that only Pi runs.
export type PiOnlyPlan = {pi: List[PiPin], terminal: PiPin}
## The admission plan of one bridge tier. Its terminal route is paid and comes after every included route.
export enum AdmissionPlan { CodexLast(LadderPlan), PiOnly(PiOnlyPlan) }

## The price limit of an OpenRouter request, in dollars per million tokens.
export type MaxPrice = {prompt: Str, completion: Str}
## The routing constraints sent with every OpenRouter request.
export type OpenRouterRouting = {zdr: Bool, data_collection: Str, require_parameters: Bool, allow_fallbacks: Bool, max_price: MaxPrice}
## The pins, delegation and tools of the Pi tier profiles.
export type NativePi = {
  goModels: Map[PiPin], delegation: Map[List[Str]],
  openRouterModels: Map[PiPin], openRouterAgentNames: Map[Str], openRouterDelegation: Map[List[Str]],
  openRouterRouting: OpenRouterRouting, openRouterThinkingLevelMap: Map[Str?],
  tokenPassModels: Map[PiPin], tokenPassAgentNames: Map[Str], tokenPassDelegation: Map[List[Str]],
  tools: Map[List[Str]], maxSubagentDepth: Int, modelAllowlist: List[Str]
}
## The paid agent that replaces a free OpenCode tier after its usage limit.
export type Failover = {agent: Str, model: Str}
## The OpenCode native tiers.
export type OpenCodePins = {models: Map[Str], efforts: Map[Effort], failover: Map[Failover]}
## Whether FX asks the model to think.
export type FxThinking = {type: Str}
## The request fields FX sends for one effort. Without thinking there is no reasoning effort.
export type FxEffort = {thinking: FxThinking, reasoning_effort: Effort?}
## One FX native profile.
export type FxProfile = {description: Str, tools: List[Str]}
## Why FX has no OpenRouter profiles.
export type FxOpenRouter = {projected: Bool, reason: Str}
## The FX connection, its limits and its native profiles.
export type FxPins = {
  protocol: FxProtocol, baseUrl: Str, contextWindow: Int, maxOutputTokens: Int, supportsToolUse: Bool, supportsVision: Bool,
  interactiveEffort: Effort, authCommand: List[Str], reasoningEfforts: Map[FxEffort], profileMcpServers: List[Str],
  profiles: Map[FxProfile], openRouter: FxOpenRouter
}
## The FX binary the bridge accepts on one platform, and the shell its workers use.
export type FxTarget = {binarySha256: Str, shell: Str}
## The FX worker runtime. Gateway pins spend the Vercel Token Pass subscription, never metered Gateway credits.
export type FxWorkerPins = {runtimeVersion: Str, targets: Map[FxTarget], tiers: Map[FxPin], gatewayTiers: Map[FxPin]}
## The opt-in XFX worker runtime and its tier pins.
export type XfxWorkerPins = {runtimeVersion: Str, tiers: Map[XfxPin]}
## One XFX native profile: its tool scope and whether it is the interactive profile.
export type XfxProfile = {tools: List[Str], interactive: Bool}
## The XFX loopback route, native profiles and omitted OpenRouter profiles.
export type XfxPins = {endpoint: Str, profiles: Map[XfxProfile], openRouter: FxOpenRouter}
## The lower tiers' native fallback models.
export type NativeFallback = {tiers: List[Str], claudeModels: Map[Str], codexModels: Map[Str], codexEfforts: Map[Effort]}
## One Antigravity native agent.
export type AntigravityAgent = {name: Str, model: Str, effort: Effort, selector: Selector}
## The Antigravity models and native agents.
export type AntigravityPins = {
  models: List[Str], main: ModelPin, interactive: ModelPin, god: ModelPin, tiers: Map[AntigravityAgent], manualCarbon: Str
}
## Every pin that does not depend on a switch.
export type Pins = {
  tiers: List[Str], nativePi: NativePi, opencode: OpenCodePins, fx: FxPins, fxWorker: FxWorkerPins, xfxWorker: XfxWorkerPins, xfx: XfxPins, devinNative: Map[AgentPin],
  copilotNative: Map[AgentPin], codexNative: Map[ModelPin], nativeFallback: NativeFallback, claudeNative: Map[ModelPin],
  antigravityDirect: AntigravityPins, bannedModels: List[Str]
}
## The models of a top-level Devin session.
export type DevinSession = {mode: DevinMode, model: Str, subagentModel: Str?}
## The policy that one set of switches selects.
export type Policy = {switches: List[SwitchState], routes: Map[List[Route]], devinSession: DevinSession, pins: Pins}

## harnesses.json does not name exactly the known switches with boolean values.
export error SwitchError = Invalid

## The switches that are harnesses, in display order.
export const HARNESSES: List[Switch] = [Claude, Codex, Pi, OpenCode, OpenCodeGo, Devin, Antigravity, Copilot, Fx, Grok, Muse, DeepSeek, OpenRouter, Xfx]
## Every switch.
export const SWITCHES: List[Switch] = [@HARNESSES, SubagentBridge, DevinFree, FxWorker, XfxWorker, CodexBridgeWorker, VercelTokenPass]

## The bridge tiers, weakest first.
export const TIERS = ["scout", "mechanic", "worker", "expert"]
## Every role a pin table may name, in the order generated text lists them.
export const ROLES = [@TIERS, "god"]
## The generations below a top-level Pi session.
export const MAX_SUBAGENT_DEPTH = 2
# pi-subagents silently defaults an unset run to 30 minutes; the deadline is explicit instead.
## How long one Pi worker may run.
export const PI_RUN_DEADLINE_MS = 14400000

## The children each tier may start.
export const DELEGATION: Map[List[Str]] = {
  scout: ["scout"],
  mechanic: ["scout", "mechanic"],
  worker: ["scout", "mechanic", "worker"],
  expert: ["scout", "mechanic", "worker", "expert"],
}

const GO_MODEL = "deepseek-v4.1-flash"
## The only model OpenRouter and the Vercel gateway may serve.
export const CHECKPOINT = "deepseek/deepseek-v4.1-flash-1214"

## The OpenCode Go pin of each tier.
export const GO_TIER_MODELS: Map[PiPin] = {
  scout: PiPin(providerID: GoProvider, id: GO_MODEL, variant: Low),
  mechanic: PiPin(providerID: GoProvider, id: GO_MODEL, variant: High),
  worker: PiPin(providerID: GoProvider, id: GO_MODEL, variant: High),
  expert: PiPin(providerID: GoProvider, id: GO_MODEL, variant: Max),
}
## The OpenRouter pin of each tier.
export const OPENROUTER_TIER_MODELS: Map[PiPin] = {
  scout: PiPin(providerID: OpenRouterProvider, id: CHECKPOINT, variant: Off),
  mechanic: PiPin(providerID: OpenRouterProvider, id: CHECKPOINT, variant: Low),
  worker: PiPin(providerID: OpenRouterProvider, id: CHECKPOINT, variant: High),
  expert: PiPin(providerID: OpenRouterProvider, id: CHECKPOINT, variant: Max),
}
## The Token Pass pin of each tier. Token Pass uses Pi's own gateway provider and an exact included checkpoint.
export const TOKEN_PASS_TIER_MODELS: Map[PiPin] = {
  scout: PiPin(providerID: GatewayProvider, id: CHECKPOINT, variant: Off),
  mechanic: PiPin(providerID: GatewayProvider, id: CHECKPOINT, variant: Low),
  worker: PiPin(providerID: GatewayProvider, id: CHECKPOINT, variant: High),
  expert: PiPin(providerID: GatewayProvider, id: CHECKPOINT, variant: Max),
}

const OPENROUTER_ROUTING = OpenRouterRouting(
  zdr: true, data_collection: "deny", require_parameters: true, allow_fallbacks: false,
  max_price: MaxPrice(prompt: "0.15", completion: "0.60"),
)
# A level the model does not support stays null, so admission fails closed instead of clamping.
const OPENROUTER_THINKING: Map[Str?] = {
  off: "none", minimal: null, low: "low", medium: null, high: "high", xhigh: null, max: "max",
}

const READ_TOOLS = ["read", "grep", "find", "ls", "subagent", "subagent_supervisor"]
const WRITE_TOOLS = ["read", "bash", "edit", "write", "grep", "find", "ls", "subagent", "subagent_supervisor"]
const TIER_TOOLS: Map[List[Str]] = {scout: READ_TOOLS, mechanic: WRITE_TOOLS, worker: WRITE_TOOLS, expert: WRITE_TOOLS}
## Every tool FX provides.
export const FX_TOOL_NAMES = ["read_file", "glob_files", "grep_files", "edit_file", "write_file", "shell", "toolbox", "subagent"]
## Every tool XFX provides and the tool scopes of its native profiles.
export const XFX_TOOL_NAMES = ["read_file", "write_file", "edit_file", "shell", "toolbox"]
const XFX_SCOUT_TOOLS = ["read_file"]
const XFX_WRITER_TOOLS = ["read_file", "write_file", "edit_file", "shell"]
const XFX_INTERACTIVE_TOOLS = ["read_file", "write_file", "edit_file", "shell", "toolbox"]
const FX_TOOL_FOR_PI_TOOL: Map[Str] = {
  read: "read_file", bash: "shell", edit: "edit_file", write: "write_file", grep: "grep_files", find: "glob_files", ls: "glob_files",
  subagent: "subagent", subagent_supervisor: "subagent",
}

const CODEX_SMALL = "gpt-6-luna"
const CODEX_CODING = "gpt-6.1-terra"
const CODEX_FRONTIER = "gpt-6.3-astra"
## The Codex pin of each tier the bridge may give to Codex.
export const CODEX_TIER_MODELS: Map[ModelPin] = {
  scout: ModelPin(model: CODEX_SMALL, effort: Medium),
  mechanic: ModelPin(model: CODEX_SMALL, effort: High),
  worker: ModelPin(model: CODEX_CODING, effort: High),
}
const CODEX_NATIVE: Map[ModelPin] = {
  ...CODEX_TIER_MODELS,
  expert: ModelPin(model: CODEX_FRONTIER, effort: Medium),
  god: ModelPin(model: CODEX_FRONTIER, effort: High),
}

## The FX release that may start or resume bridge work.
export const FX_WORKER_RUNTIME_VERSION = "0.0.21"
## The XFX release that may start bridge work on the opt-in XFX route.
export const XFX_WORKER_RUNTIME_VERSION = "0.0.21"
const FX_TARGETS: Map[FxTarget] = {
  "darwin-arm64": FxTarget(binarySha256: "dd461d7fc59a1bb9c5ce2be2c2da88ded36b106a4bdcb491d6a39305dfb67597", shell: "/bin/sh"),
  "linux-arm64": FxTarget(binarySha256: "b4498250ac69aca70e6cecc450cb261e789aaaaf7903def1add8c3458dd2706e", shell: "/bin/bash"),
  "linux-x64": FxTarget(binarySha256: "689b2a5a3158c272019575c345a5735f172e3e1e64352b5a851f5d6abed30845", shell: "/bin/bash"),
}
const FX_THINKS = FxThinking("enabled")
const FX_EFFORTS: Map[FxEffort] = {
  off: FxEffort(thinking: FxThinking("disabled"), reasoning_effort: null),
  low: FxEffort(thinking: FX_THINKS, reasoning_effort: Low),
  medium: FxEffort(thinking: FX_THINKS, reasoning_effort: Medium),
  high: FxEffort(thinking: FX_THINKS, reasoning_effort: High),
  xhigh: FxEffort(thinking: FX_THINKS, reasoning_effort: XHigh),
  max: FxEffort(thinking: FX_THINKS, reasoning_effort: Max),
}
const FX_AUTH = r"""
token=$(opencode auth export opencode | jaq -er 'first(.[] | select(.active) | .value.access)') || exit 1
[ -n "$token" ] || exit 1
session="${FX_OPENCODE_SESSION:-}"
if [ -z "$session" ]; then
session_file="${FX_HOME:-$HOME/.fx}/.opencode-session"
session=$(cat "$session_file" 2>/dev/null) || session=""
if [ -z "$session" ]; then
candidate=$(uuidgen 2>/dev/null || cat /proc/sys/kernel/random/uuid 2>/dev/null || od -An -N16 -tx1 /dev/urandom | tr -d ' \n') || exit 1
[ -n "$candidate" ] || exit 1
tmp="$session_file.$$"
(umask 077; printf '%s\n' "$candidate" > "$tmp" && ln "$tmp" "$session_file") 2>/dev/null
rm -f "$tmp"
session=$(cat "$session_file" 2>/dev/null) || session=""
[ -n "$session" ] || session="$candidate"
fi
fi
[ -n "$session" ] || exit 1
printf '%s\n%s\n' "$token" "$session" | jaq -Rsc 'split("\n") | {token: .[0], headers: {"x-opencode-session": .[1]}}'
"""

## The only model a Devin session may use in free mode.
export const DEVIN_FREE_MODEL = "swe-2-1-max"
## The Devin CLI's model family selector; Devin picks its lead and sidekick models.
export const DEVIN_FUSION_MODEL = "fusion"
const DEVIN_NATIVE: Map[AgentPin] = {
  scout: AgentPin(name: "usr-scout", model: DEVIN_FREE_MODEL, effort: Max),
  mechanic: AgentPin(name: "usr-mechanic", model: DEVIN_FREE_MODEL, effort: Max),
  worker: AgentPin(name: "usr-worker", model: DEVIN_FREE_MODEL, effort: Max),
  expert: AgentPin(name: "usr-expert", model: DEVIN_FREE_MODEL, effort: Max),
}
const COPILOT_NATIVE: Map[AgentPin] = {
  scout: AgentPin(name: "usr-scout", model: "mai-code-2-flash", effort: Low),
  mechanic: AgentPin(name: "usr-mechanic", model: "mai-code-2-flash", effort: Low),
  worker: AgentPin(name: "usr-worker", model: "mai-code-2", effort: Medium),
  expert: AgentPin(name: "usr-expert", model: "mai-code-2", effort: High),
}
# An Antigravity custom agent accepts only a flash or pro hint, so its exact model is a target allocation.
const ANTIGRAVITY = AntigravityPins(
  models: ["gemini-4-neon-high", "gemini-4-neon-medium", "gemini-helium-low", "gemini-helium-medium", "gemini-helium-high", "gemini-helium-xhigh"],
  main: ModelPin(model: "gemini-4-neon-medium", effort: Medium),
  interactive: ModelPin(model: "gemini-helium-high", effort: High),
  god: ModelPin(model: "gemini-4-neon-high", effort: High),
  tiers: {
    scout: AntigravityAgent(name: "usr-scout", model: "gemini-helium-medium", effort: Medium, selector: Flash),
    mechanic: AntigravityAgent(name: "usr-mechanic", model: "gemini-helium-low", effort: Low, selector: Flash),
    worker: AntigravityAgent(name: "usr-worker", model: "gemini-helium-high", effort: High, selector: Flash),
    expert: AntigravityAgent(name: "usr-expert", model: "gemini-helium-xhigh", effort: XHigh, selector: Flash),
  },
  manualCarbon: "gemini-4-carbon-high",
)
const OPENCODE = OpenCodePins(
  models: {scout: "opencode/hy4-flash-free", mechanic: "opencode/hy4-flash-free", worker: "opencode-go/deepseek-v4.1-flash", expert: "opencode-go/deepseek-v4.1-flash"},
  efforts: {scout: High, mechanic: High, worker: High, expert: Max},
  failover: {
    scout: Failover(agent: "scout-paid", model: "opencode-go/hy4-flash"),
    mechanic: Failover(agent: "mechanic-paid", model: "opencode-go/hy4-flash"),
  },
)
const CLAUDE_NATIVE: Map[ModelPin] = {
  scout: ModelPin(model: "haiku", effort: High),
  mechanic: ModelPin(model: "sonnet", effort: Low),
  worker: ModelPin(model: "sonnet", effort: Medium),
  expert: ModelPin(model: "opus", effort: Medium),
  god: ModelPin(model: "opus", effort: XHigh),
}
## Prohibited model families; each covers every effort-suffixed variant.
export const BANNED_MODELS = ["gemini-4-carbon", "gpt-6-astra", "gpt-6.1-astra", "gpt-6.2-astra", "claude-fable", "fable"]

## The names of a pin table, weakest role first; names outside ROLES come last.
export pure role_order(names: List[Str]) -> List[Str] {
  [@[role for role in ROLES if role in names], @[name for name in names if name not in ROLES]]
}

## Whether a switch is on.
export pure on(switches: List[SwitchState], id: Switch) -> Bool {
  for state in switches { return state.on when state.id == id }
  false
}

## The switches with one of them set.
export pure with_switch(switches: List[SwitchState], id: Switch, value: Bool) -> List[SwitchState] {
  [if state.id == id { SwitchState(id:, on: value) } else { state } for state in switches]
}

## Reads harnesses.json text, keeping its order.
export proc parse_switches(text: Str) -> Result[List[SwitchState], Error] {
  let document = json.decode(text)?
  let values = document.require(Map[Any]) ?? { |_|
    return Err(SwitchError.Invalid("harnesses.json must contain an object of boolean switches"))
  }
  let states: List[SwitchState] = collect {
    for name in json.declared_keys(text, [])? {
      let id = name.require(Switch) ?? { |_| return Err(SwitchError.Invalid(f"Unknown switch in harnesses.json: {name}")) }
      let value = values[name].require(Bool) ?? { |_| return Err(SwitchError.Invalid(f"harnesses.json: {name} must be a boolean")) }
      yield SwitchState(id:, on: value)
    }
  }
  for id in SWITCHES {
    return Err(SwitchError.Invalid(f"Missing switch in harnesses.json: {id}")) when f"{id}" not in values
  }
  Ok(states)
}

## Whether Pi may use a provider under these switches.
export pure pi_provider_enabled(provider: PiProvider, switches: List[SwitchState]) -> Bool {
  on(switches, Pi) and on(switches, match provider {
    GoProvider => OpenCodeGo
    OpenRouterProvider => OpenRouter
    GatewayProvider => VercelTokenPass
  })
}

## Whether new bridge work may go to FX under these switches.
export pure fx_worker_enabled(switches: List[SwitchState]) -> Bool {
  on(switches, Fx) and on(switches, OpenCodeGo) and on(switches, FxWorker)
}

## Whether new bridge work may go to XFX under these switches.
export pure xfx_worker_enabled(switches: List[SwitchState]) -> Bool {
  on(switches, Xfx) and on(switches, OpenCodeGo) and on(switches, XfxWorker)
}

pure route_enabled(route: Route, switches: List[SwitchState]) -> Bool {
  match route {
    CodexRoute(_) => on(switches, Codex) and on(switches, CodexBridgeWorker)
    PiRoute(pin) => pi_provider_enabled(pin.providerID, switches)
    FxRoute(pin) => fx_worker_enabled(switches) and (pin.provider != .FxGateway or on(switches, VercelTokenPass))
    XfxRoute(_) => xfx_worker_enabled(switches)
  }
}

## The admission plan of a bridge tier.
export pure plan_of(tier: Str) -> AdmissionPlan {
  let pi = [GO_TIER_MODELS[tier], TOKEN_PASS_TIER_MODELS[tier]]
  let terminal = OPENROUTER_TIER_MODELS[tier]
  if tier in CODEX_TIER_MODELS {
    CodexLast(LadderPlan(pi:, codex: CODEX_TIER_MODELS[tier], fx: fx_pin(tier), fxGateway: fx_gateway_pin(tier), xfx: xfx_pin(tier), terminal:))
  } else {
    PiOnly(PiOnlyPlan(pi:, terminal:))
  }
}

## The routes a plan admits under these switches, in order.
export pure routes_of(plan: AdmissionPlan, switches: List[SwitchState]) -> List[Route] {
  return [] when !on(switches, SubagentBridge)
  let ordered = match plan {
    PiOnly(only) => [PiRoute(pin) for pin in [@only.pi, only.terminal]]
    CodexLast(ladder) => if xfx_worker_enabled(switches) {
      [XfxRoute(ladder.xfx), FxRoute(ladder.fx), FxRoute(ladder.fxGateway), CodexRoute(ladder.codex), @[PiRoute(pin) for pin in [@ladder.pi, ladder.terminal]]]
    } else if fx_worker_enabled(switches) {
      [FxRoute(ladder.fx), FxRoute(ladder.fxGateway), CodexRoute(ladder.codex), @[PiRoute(pin) for pin in [@ladder.pi, ladder.terminal]]]
    } else {
      [@[PiRoute(pin) for pin in ladder.pi], CodexRoute(ladder.codex), PiRoute(ladder.terminal)]
    }
  }
  [route for route in ordered if route_enabled(route, switches)]
}

pure fx_pin(tier: Str) -> FxPin {
  let pin = GO_TIER_MODELS[tier]
  FxPin(provider: FxGo, model: pin.id, effort: pin.variant, runtimeVersion: FX_WORKER_RUNTIME_VERSION)
}

pure fx_gateway_pin(tier: Str) -> FxPin {
  {...fx_pin(tier), provider: FxGateway, model: TOKEN_PASS_TIER_MODELS[tier].id}
}

pure xfx_pin(tier: Str) -> XfxPin {
  let pin = GO_TIER_MODELS[tier]
  XfxPin(provider: XfxGo, model: pin.id, effort: pin.variant, runtimeVersion: XFX_WORKER_RUNTIME_VERSION)
}

pure fx_tools(tier: Str) -> List[Str] {
  var tools = ["toolbox"]
  for tool in TIER_TOOLS[tier] {
    let mapped = FX_TOOL_FOR_PI_TOOL[tool]
    tools += [mapped] when mapped not in tools
  }
  tools
}

pure fx_profile(tier: Str, description: Str) -> FxProfile {
  FxProfile(description:, tools: fx_tools(tier))
}

## The pin as Pi writes it: provider and model.
export pure pi_model(pin: PiPin) -> Str {
  f"{pin.providerID}/{pin.id}"
}

## Every pin that does not depend on a switch.
export pure pins() -> Pins {
  let ladder = CODEX_TIER_MODELS.keys()
  Pins(
    tiers: TIERS,
    nativePi: NativePi(
      goModels: GO_TIER_MODELS, delegation: DELEGATION,
      openRouterModels: OPENROUTER_TIER_MODELS,
      openRouterAgentNames: {tier: f"openrouter-{tier}" for tier in TIERS},
      openRouterDelegation: {tier: [if child == tier { f"openrouter-{child}" } else { child } for child in DELEGATION[tier]] for tier in TIERS},
      openRouterRouting: OPENROUTER_ROUTING, openRouterThinkingLevelMap: OPENROUTER_THINKING,
      tokenPassModels: TOKEN_PASS_TIER_MODELS,
      tokenPassAgentNames: {tier: f"token-pass-{tier}" for tier in TIERS},
      tokenPassDelegation: {tier: [f"token-pass-{child}" for child in DELEGATION[tier]] for tier in TIERS},
      tools: TIER_TOOLS, maxSubagentDepth: MAX_SUBAGENT_DEPTH,
      modelAllowlist: [pi_model(table["scout"]) for table in [GO_TIER_MODELS, OPENROUTER_TIER_MODELS, TOKEN_PASS_TIER_MODELS]],
    ),
    opencode: OPENCODE,
    fx: FxPins(
      protocol: ChatCompletions, baseUrl: "https://opencode.ai/inference/go/openai/v1",
      contextWindow: 1000000, maxOutputTokens: 384000, supportsToolUse: true, supportsVision: true,
      interactiveEffort: High, authCommand: ["/bin/sh", "-c", FX_AUTH.trim()], reasoningEfforts: FX_EFFORTS, profileMcpServers: [],
      profiles: {
        scout: fx_profile("scout", "Read-only inventory and evidence gathering."),
        mechanic: fx_profile("mechanic", "Mechanical implementation with specified acceptance."),
        worker: fx_profile("worker", "Scoped coding and debugging with proof."),
        expert: fx_profile("expert", "Difficult scoped debugging and architectural investigation."),
      },
      openRouter: FxOpenRouter(false, "FX profiles cannot select a provider connection: their model and effort use the session provider, so OpenRouter profiles cannot coexist with the OpenCode Go main provider. All five OpenRouter constraints (zdr, data_collection, require_parameters, allow_fallbacks, max_price) are expressible in a custom connection's request fragment, but that fragment applies only to the configured connection and does not bind a profile to OpenRouter. FX also has no fail-closed ZDR endpoint or key-budget admission preflight."),
    ),
    fxWorker: FxWorkerPins(runtimeVersion: FX_WORKER_RUNTIME_VERSION, targets: FX_TARGETS, tiers: {tier: fx_pin(tier) for tier in ladder}, gatewayTiers: {tier: fx_gateway_pin(tier) for tier in ladder}),
    xfxWorker: XfxWorkerPins(runtimeVersion: XFX_WORKER_RUNTIME_VERSION, tiers: {tier: xfx_pin(tier) for tier in ladder}),
    xfx: XfxPins(
      endpoint: "http://127.0.0.1:4100/v1",
      profiles: {
        scout: XfxProfile(tools: XFX_SCOUT_TOOLS, interactive: false),
        mechanic: XfxProfile(tools: XFX_WRITER_TOOLS, interactive: false),
        worker: XfxProfile(tools: XFX_WRITER_TOOLS, interactive: false),
        interactive: XfxProfile(tools: XFX_INTERACTIVE_TOOLS, interactive: true),
      },
      openRouter: FxOpenRouter(false, "XFX profiles pin the generated loopback OpenCode Go connection only, so OpenRouter ZDR profiles stay omitted: XFX settings select one provider route, and the five OpenRouter constraints (zdr, data_collection, require_parameters, allow_fallbacks, max_price) cannot bind a profile to OpenRouter. There is no fail-closed ZDR endpoint or key-budget preflight."),
    ),
    devinNative: DEVIN_NATIVE, copilotNative: COPILOT_NATIVE, codexNative: CODEX_NATIVE,
    nativeFallback: NativeFallback(
      tiers: role_order(ladder),
      claudeModels: {tier: CLAUDE_NATIVE[tier].model for tier in ladder},
      codexModels: {tier: CODEX_TIER_MODELS[tier].model for tier in ladder},
      codexEfforts: {tier: CODEX_TIER_MODELS[tier].effort for tier in ladder},
    ),
    claudeNative: CLAUDE_NATIVE, antigravityDirect: ANTIGRAVITY, bannedModels: BANNED_MODELS,
  )
}

## The policy these switches select.
export pure policy_for(switches: List[SwitchState]) -> Policy {
  let devin = if on(switches, DevinFree) {
    DevinSession(mode: Free, model: DEVIN_FREE_MODEL, subagentModel: DEVIN_FREE_MODEL)
  } else {
    DevinSession(mode: Fusion, model: DEVIN_FUSION_MODEL, subagentModel: null)
  }
  Policy(switches:, routes: {tier: routes_of(plan_of(tier), switches) for tier in TIERS}, devinSession: devin, pins: pins())
}

## Whether a model, with or without a provider prefix, belongs to a prohibited family.
export pure banned(model: Str, families: List[Str]) -> Bool {
  let id = model.split("/")[-1]
  for family in families { return true when id == family or id.starts_with(family + "-") }
  false
}
