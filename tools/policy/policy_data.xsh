##! The model policy: typed tiers, efforts, switches, model pins and route plans, and the pure rules over them.

## A checkout switch in harnesses.json. The first fourteen are harnesses.
export enum Switch: Str {
  Claude = "claude", Codex = "codex", Pi = "pi", OpenCode = "opencode", OpenCodeGo = "opencode-go", Devin = "devin",
  Antigravity = "antigravity", Copilot = "copilot", Fx = "fx", Grok = "grok", Muse = "muse", DeepSeek = "deepseek", OpenRouter = "openrouter",
  Xfx = "xfx",
  SubagentBridge = "subagent-bridge", DevinFree = "devin-free", FxWorker = "fx-worker", XfxWorker = "xfx-worker",
  CodexBridgeWorker = "codex-bridge-worker", VercelTokenPass = "vercel-token-pass", XfxSubscription = "xfx-subscription", DirectApi = "pi-codex-api"
}

## A reasoning effort any harness may be pinned to.
export enum Effort: Str { Off = "off", Low = "low", Medium = "medium", High = "high", XHigh = "xhigh", Max = "max" }

## A model provider that Pi reaches.
export enum PiProvider: Str { GoProvider = "opencode-go", OpenRouterProvider = "openrouter", GatewayProvider = "vercel-ai-gateway", DirectApiProvider = "openai" }

## A provider that FX reaches: the OpenCode Go connection, or its built-in Vercel AI Gateway provider.
export enum FxProvider: Str { FxGo = "opencode-go", FxGateway = "gateway" }

## The provider an XFX worker reaches: OpenCode Go, the dedicated-key gateway and OpenRouter routes, the opt-in subscription broker, the free Stencil broker, or the direct OpenAI API-credit route.
export enum XfxProvider: Str { XfxGo = "opencode-go", XfxGateway = "gateway", XfxOpenRouter = "openrouter", XfxSubscriptionProvider = "subscription", XfxStencilProvider = "stencil", XfxDirect = "openai" }
## A wire protocol an XFX connection speaks.
export enum XfxProtocol: Str { XfxGatewayProtocol = "vercel-ai-gateway", XfxChatProtocol = "openai-chat-completions", XfxResponsesProtocol = "openai-responses" }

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
## The local bounds usr policy puts on one opt-in subscription route because there is no API spend cap.
export type XfxSubscriptionBudgets = {
  maxAgentSteps: Int, wallMs: Int, maxToolCalls: Int, maxOutputTokens: Int, maxAttempts: Int, maxContinuations: Int,
}
## The opt-in subscription pin: one exact model, one exact effort, its runtime and local budgets.
export type XfxSubscriptionPin = {provider: XfxProvider, model: Str, effort: Effort, runtimeVersion: Str, budgets: XfxSubscriptionBudgets}
## The free Stencil pin: one exact model, one exact effort and its runtime.
export type XfxStencilPin = {provider: XfxProvider, model: Str, effort: Effort, runtimeVersion: Str}
## One dedicated-key XFX provider connection: its profile, protocol, pinned endpoint and key-file path.
export type XfxFileConnection = {profileName: Str, protocol: XfxProtocol, baseUrl: Str, keyPath: Str}
## The opt-in subscription broker connection: its profile, protocol and loopback placeholder endpoint.
export type XfxBrokerConnection = {profileName: Str, protocol: XfxProtocol, baseUrl: Str}
## One model of the direct OpenAI API-credit route, its context window and the reasoning efforts it admits.
export type XfxDirectModel = {model: Str, efforts: List[Effort], contextWindow: Int}
## The direct OpenAI API-credit XFX profile: its connection, default model and effort, model allowlist and role pins.
export type XfxDirectPins = {
  profileName: Str, protocol: XfxProtocol, baseUrl: Str, keyPath: Str,
  model: Str, effort: Effort, models: List[XfxDirectModel], roles: Map[XfxPin],
}
## The XFX provider connections for the dedicated-key gateway, OpenRouter ZDR, direct OpenAI API-credit, subscription broker and Stencil broker routes.
export type XfxConnections = {gateway: XfxFileConnection, openRouter: XfxFileConnection, direct: XfxFileConnection, subscription: XfxBrokerConnection, stencil: XfxBrokerConnection}

## One admitted route for bridge work.
export enum Route { CodexRoute(ModelPin), PiRoute(PiPin), FxRoute(FxPin) }
## A route as harnesses.json names it: its executor and, when that reaches several, its provider.
export enum RouteId: Str {
  PiDirect = "pi:openai", XfxDirectRoute = "xfx:openai", XfxGoRoute = "xfx:opencode-go", XfxGatewayRoute = "xfx:gateway", XfxSubscriptionRoute = "xfx:subscription",
  FxGoRoute = "fx:opencode-go", FxGatewayRoute = "fx:gateway", CodexOnly = "codex", PiGo = "pi:opencode-go", PiGateway = "pi:vercel-ai-gateway",
  XfxOpenRouterRoute = "xfx:openrouter", PiOpenRouter = "pi:openrouter"
}

## The routes of a tier that may use every executor.
export type LadderPlan = {
  pi: List[PiPin], codex: ModelPin, fx: FxPin, fxGateway: FxPin, directApi: PiPin, terminal: PiPin,
}
## The routes of a tier that never uses Codex or FX.
export type PiOnlyPlan = {pi: List[PiPin], directApi: PiPin, terminal: PiPin}
## The routes one bridge tier may take. The route order of harnesses.json ranks them, with the terminal OpenRouter route last.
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
## The opt-in XFX worker runtime, its tier pins for each provider and its opt-in subscription pin.
export type XfxWorkerPins = {
  runtimeVersion: Str, tiers: Map[XfxPin], gatewayTiers: Map[XfxPin], openRouterTiers: Map[XfxPin], subscription: XfxSubscriptionPin, stencil: XfxStencilPin,
}
## One XFX native profile: its provider connection, tool scope and whether it is the interactive profile.
export type XfxProfile = {tools: List[Str], interactive: Bool, provider: XfxProvider}
## The XFX loopback route, profile directory, native profiles, OpenRouter metadata, provider connections and direct API profile.
export type XfxPins = {endpoint: Str, profileDir: Str, profiles: Map[XfxProfile], openRouter: FxOpenRouter, connections: XfxConnections, direct: XfxDirectPins}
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
export type Policy = {switches: List[SwitchState], routeOrder: List[RouteId], routes: Map[List[Route]], devinSession: DevinSession, pins: Pins}

## harnesses.json does not name exactly the known switches with boolean values, or every bridge route once.
export error SwitchError = Invalid

## The switches that are harnesses, in display order.
export const HARNESSES: List[Switch] = [Claude, Codex, Pi, OpenCode, OpenCodeGo, Devin, Antigravity, Copilot, Fx, Grok, Muse, DeepSeek, OpenRouter, Xfx]
## Every switch.
export const SWITCHES: List[Switch] = [@HARNESSES, SubagentBridge, DevinFree, FxWorker, XfxWorker, CodexBridgeWorker, VercelTokenPass, XfxSubscription, DirectApi]

## The member of harnesses.json that ranks the bridge routes. Every other member is a switch.
export const ROUTE_ORDER = "bridge-route-order"
## Every bridge route.
export const ROUTE_IDS: List[RouteId] = [
  PiDirect, XfxDirectRoute, XfxGoRoute, XfxGatewayRoute, XfxSubscriptionRoute, FxGoRoute, FxGatewayRoute, CodexOnly, PiGo, PiGateway, XfxOpenRouterRoute, PiOpenRouter,
]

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
export const XFX_TOOL_NAMES = ["read_file", "write_file", "edit_file", "shell", "toolbox", "subagent"]
## The tool scope of the read-only XFX scout profile.
export const XFX_SCOUT_TOOLS = ["read_file"]
## The tool scope of the XFX writer route profiles.
export const XFX_WRITER_TOOLS = ["read_file", "write_file", "edit_file", "shell"]
## The tool scope of the delegating XFX tier profiles.
export const XFX_NATIVE_WRITER_TOOLS = ["read_file", "write_file", "edit_file", "shell", "subagent"]
## The tool scope of the interactive XFX profile.
export const XFX_INTERACTIVE_TOOLS = ["read_file", "write_file", "edit_file", "shell", "toolbox", "subagent"]
## How many steps one native XFX child turn may take.
export const XFX_SUBAGENT_MAX_STEPS = 100
## How long one native XFX child turn may run, in seconds; XFX limits this setting to 3600.
export const XFX_SUBAGENT_TIMEOUT_SECONDS = 3600
## Whether a generated XFX profile can delegate to native children: the native tier profiles except the read-only scout, and the interactive profile.
export pure xfx_delegates(name: Str) -> Bool {
  name == "interactive" or name == "openai" or (name in TIERS and name != "scout")
}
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
## Direct Responses API bridge lanes mirror native Codex, except god remains native-only.
export const DIRECT_API_TIER_MODELS: Map[ModelPin] = {
  ...CODEX_TIER_MODELS,
  expert: ModelPin(model: CODEX_FRONTIER, effort: Medium),
}
## What one direct API turn may send. OpenAI's own spend limits on the key, project and organization bound the cost.
export const DIRECT_API_LIMITS = {maxRequests: 200, maxOutputTokens: 32768}
## The part of a 272,000-token window that Pi leaves free. Lanes share the account's tokens per minute, and each request sends the history again.
export const DIRECT_API_COMPACTION_RESERVE = 122000
const CODEX_NATIVE: Map[ModelPin] = {
  ...DIRECT_API_TIER_MODELS,
  god: ModelPin(model: CODEX_FRONTIER, effort: High),
}

## The FX release that may start or resume bridge work.
export const FX_WORKER_RUNTIME_VERSION = "0.0.21"
## The XFX release that may start bridge work on the opt-in XFX route.
export const XFX_WORKER_RUNTIME_VERSION = "0.0.21"
## The generated XFX profile directory below the checkout root.
export const XFX_PROFILE_DIR = "dotfiles/base/.fx/profiles"
## The XFX gateway (Vercel Token Pass) profile name.
export const XFX_GATEWAY_PROFILE = "gateway"
## The XFX gateway protocol; XFX admits its pinned endpoint only.
export const XFX_GATEWAY_PROTOCOL = XfxGatewayProtocol
## The XFX gateway's pinned upstream endpoint.
export const XFX_GATEWAY_URL = "https://ai-gateway.vercel.sh/v1"
## The XFX OpenRouter ZDR profile name.
export const XFX_OPENROUTER_PROFILE = "openrouter"
## The XFX OpenRouter protocol; XFX admits its pinned endpoint only.
export const XFX_OPENROUTER_PROTOCOL = XfxChatProtocol
## The XFX OpenRouter's pinned upstream endpoint, where strict ZDR and spend gates apply.
export const XFX_OPENROUTER_URL = "https://openrouter.ai/api/v1"
## The opt-in subscription worker profile name.
export const XFX_SUBSCRIPTION_PROFILE = "subscription"
## The subscription protocol; XFX speaks Responses through the loopback broker.
export const XFX_SUBSCRIPTION_PROTOCOL = XfxResponsesProtocol
## The loopback broker placeholder the worker launcher substitutes with its ephemeral port.
export const XFX_SUBSCRIPTION_URL = "http://127.0.0.1:0/v1"
## The dedicated Token Pass key file name the worker launcher writes with mode 0600.
export const XFX_TOKEN_PASS_KEY_FILE = ".token-pass-key"
## The dedicated OpenRouter key file name the worker launcher writes with mode 0600.
export const XFX_OPENROUTER_KEY_FILE = ".openrouter-key"
## The absolute placeholder key path in generated gateway profiles; the launcher substitutes its private file.
export const XFX_TOKEN_PASS_KEY_PATH = "/xfx/trusted/.token-pass-key"
## The absolute placeholder key path in generated OpenRouter profiles; the launcher substitutes its private file.
export const XFX_OPENROUTER_KEY_PATH = "/xfx/trusted/.openrouter-key"
## The free Stencil worker profile name.
export const XFX_STENCIL_PROFILE = "stencil"
## The Stencil protocol; XFX speaks Chat Completions through the loopback broker.
export const XFX_STENCIL_PROTOCOL = XfxChatProtocol
## The loopback broker placeholder the worker launcher substitutes with its ephemeral port.
export const XFX_STENCIL_URL = "http://127.0.0.1:0/v1"
## The single free Stencil model id served by the broker.
export const XFX_STENCIL_MODEL = "meta/muse-glimmer-1.5"
## The single pinned Stencil effort.
export const XFX_STENCIL_EFFORT = Low
## The single pinned subscription model id; pinned pending the parked G2 entitlement discovery.
export const XFX_SUBSCRIPTION_MODEL = "gpt-5"
## The single pinned subscription effort; XFX refuses max on the Responses route.
export const XFX_SUBSCRIPTION_EFFORT = High
## The direct OpenAI API-credit XFX profile name.
export const XFX_DIRECT_PROFILE = "openai"
## The direct OpenAI API-credit protocol; XFX admits it at the pinned OpenAI endpoint only.
export const XFX_DIRECT_PROTOCOL = XfxResponsesProtocol
## The direct OpenAI API-credit pinned endpoint.
export const XFX_DIRECT_URL = "https://api.openai.com/v1"
## The dedicated direct API key file name the launcher writes with mode 0600.
export const XFX_DIRECT_KEY_FILE = ".openai-api-key"
## The absolute placeholder key path in the generated direct profile; the launcher substitutes its private file.
export const XFX_DIRECT_KEY_PATH = "/xfx/trusted/.openai-api-key"
## The direct API profile's default model, matching the Pi direct profile's worker lane.
export const XFX_DIRECT_MODEL = "gpt-6.2-sol"
## The direct API profile's default reasoning effort.
export const XFX_DIRECT_EFFORT = Medium
## How many model steps one xfx-codex-api job may take; it matches the direct route request budget.
export const XFX_DIRECT_MAX_AGENT_STEPS = 200
## The direct API expert model that only the expert role may pin.
export const XFX_DIRECT_EXPERT_MODEL = "gpt-6.3-astra"
## The direct API expert model's sole admitted reasoning effort.
export const XFX_DIRECT_EXPERT_EFFORT = Medium
## The direct API model allowlist: each admitted model, its context window (XFX-8's declared sizes) and the reasoning efforts it permits.
export const XFX_DIRECT_MODELS: List[XfxDirectModel] = [
  XfxDirectModel(model: "gpt-6-luna", efforts: [Low, Medium, High], contextWindow: 200000),
  XfxDirectModel(model: "gpt-6.2-sol", efforts: [Low, Medium, High], contextWindow: 258400),
  XfxDirectModel(model: XFX_DIRECT_EXPERT_MODEL, efforts: [XFX_DIRECT_EXPERT_EFFORT], contextWindow: 258400),
]
## The direct API role pins of the XFX launcher profile: scout and mechanic use Luna, worker and expert use Sol; expert may select Astra at medium.
export const XFX_DIRECT_ROLES: Map[XfxPin] = {
  scout: XfxPin(provider: XfxDirect, model: "gpt-6-luna", effort: Medium, runtimeVersion: XFX_WORKER_RUNTIME_VERSION),
  mechanic: XfxPin(provider: XfxDirect, model: "gpt-6-luna", effort: Medium, runtimeVersion: XFX_WORKER_RUNTIME_VERSION),
  worker: XfxPin(provider: XfxDirect, model: XFX_DIRECT_MODEL, effort: XFX_DIRECT_EFFORT, runtimeVersion: XFX_WORKER_RUNTIME_VERSION),
  expert: XfxPin(provider: XfxDirect, model: XFX_DIRECT_MODEL, effort: XFX_DIRECT_EFFORT, runtimeVersion: XFX_WORKER_RUNTIME_VERSION),
}
## The reasoning efforts admitted for a direct API model, or none outside the allowlist.
export pure xfx_direct_efforts(model: Str) -> List[Effort] {
  for entry in XFX_DIRECT_MODELS { return entry.efforts when entry.model == model }
  []
}
## The policy-owned local budgets of the opt-in subscription route.
export const XFX_SUBSCRIPTION_BUDGETS = XfxSubscriptionBudgets(
  maxAgentSteps: 1000, wallMs: 14400000, maxToolCalls: 256, maxOutputTokens: 128000, maxAttempts: 2, maxContinuations: 2,
)
## The XFX gateway (Token Pass) pin of each XFX tier. XFX admits low, high or max only.
export const XFX_GATEWAY_TIER_MODELS: Map[XfxPin] = {
  scout: XfxPin(provider: XfxGateway, model: CHECKPOINT, effort: Low, runtimeVersion: XFX_WORKER_RUNTIME_VERSION),
  mechanic: XfxPin(provider: XfxGateway, model: CHECKPOINT, effort: High, runtimeVersion: XFX_WORKER_RUNTIME_VERSION),
  worker: XfxPin(provider: XfxGateway, model: CHECKPOINT, effort: Max, runtimeVersion: XFX_WORKER_RUNTIME_VERSION),
  expert: XfxPin(provider: XfxGateway, model: CHECKPOINT, effort: Max, runtimeVersion: XFX_WORKER_RUNTIME_VERSION),
}
## The XFX OpenRouter ZDR pin of each XFX tier, with the same single approved checkpoint and tier efforts as gateway.
export const XFX_OPENROUTER_TIER_MODELS: Map[XfxPin] = {
  scout: XfxPin(provider: XfxOpenRouter, model: CHECKPOINT, effort: Low, runtimeVersion: XFX_WORKER_RUNTIME_VERSION),
  mechanic: XfxPin(provider: XfxOpenRouter, model: CHECKPOINT, effort: High, runtimeVersion: XFX_WORKER_RUNTIME_VERSION),
  worker: XfxPin(provider: XfxOpenRouter, model: CHECKPOINT, effort: Max, runtimeVersion: XFX_WORKER_RUNTIME_VERSION),
  expert: XfxPin(provider: XfxOpenRouter, model: CHECKPOINT, effort: Max, runtimeVersion: XFX_WORKER_RUNTIME_VERSION),
}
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
      continue when name == ROUTE_ORDER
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

## Reads the route order of harnesses.json text: every route once, on or off, with the terminal OpenRouter route last.
export proc parse_route_order(text: Str) -> Result[List[RouteId], Error] {
  let members = json.decode(text)?.require(Map[Any]) ?? {}
  return Err(SwitchError.Invalid(f"harnesses.json: {ROUTE_ORDER} is missing")) when ROUTE_ORDER not in members
  let names = members[ROUTE_ORDER].require(List[Str]) ?? { |_| return Err(SwitchError.Invalid(f"harnesses.json: {ROUTE_ORDER} must be a list of route names")) }
  let order: List[RouteId] = collect {
    for name in names {
      yield name.require(RouteId) ?? { |_| return Err(SwitchError.Invalid(f"harnesses.json: {ROUTE_ORDER} names an unknown route: {name}")) }
    }
  }
  for id in ROUTE_IDS {
    let count = [each for each in order if each == id].len()
    return Err(SwitchError.Invalid(f"harnesses.json: {ROUTE_ORDER} must name {id} once, not {count} times")) when count != 1
  }
  return Err(SwitchError.Invalid(f"harnesses.json: {ROUTE_ORDER} must end with {PiOpenRouter}, the terminal route")) when order[-1] != PiOpenRouter
  Ok(order)
}

## Whether Pi may use a provider under these switches. The direct OpenAI API-credit route is the Pi SDK worker's own
## switch (`pi-codex-api`) and stays available while the Pi harness switch retires native Pi sessions.
export pure pi_provider_enabled(provider: PiProvider, switches: List[SwitchState]) -> Bool {
  return on(switches, DirectApi) when provider == DirectApiProvider
  on(switches, Pi) and on(switches, match provider {
    GoProvider => OpenCodeGo
    OpenRouterProvider => OpenRouter
    GatewayProvider => VercelTokenPass
    DirectApiProvider => DirectApi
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

## Whether the XFX-native direct OpenAI API-credit route is enabled: the retained direct-route switch and XFX.
export pure xfx_direct_enabled(switches: List[SwitchState]) -> Bool {
  on(switches, DirectApi) and on(switches, Xfx)
}

pure route_enabled(route: Route, switches: List[SwitchState]) -> Bool {
  match route {
    CodexRoute(_) => on(switches, Codex) and on(switches, CodexBridgeWorker)
    PiRoute(pin) => pi_provider_enabled(pin.providerID, switches)
    FxRoute(pin) => fx_worker_enabled(switches) and (pin.provider != .FxGateway or on(switches, VercelTokenPass))
  }
}

## The private Pi provider pin for a bridge tier.
export pure direct_api_pin(tier: Str) -> PiPin {
  let pin = DIRECT_API_TIER_MODELS[tier]
  PiPin(providerID: DirectApiProvider, id: pin.model, variant: pin.effort)
}

## The admission plan of a bridge tier.
export pure plan_of(tier: Str) -> AdmissionPlan {
  let pi = [GO_TIER_MODELS[tier], TOKEN_PASS_TIER_MODELS[tier]]
  let directApi = direct_api_pin(tier)
  let terminal = OPENROUTER_TIER_MODELS[tier]
  if tier in CODEX_TIER_MODELS {
    CodexLast(LadderPlan(pi:, codex: CODEX_TIER_MODELS[tier], fx: fx_pin(tier), fxGateway: fx_gateway_pin(tier), directApi:, terminal:))
  } else {
    PiOnly(PiOnlyPlan(pi:, directApi:, terminal:))
  }
}

pure route_name(route: Route) -> Str {
  match route {
    CodexRoute(_) => "codex"
    PiRoute(pin) => f"pi:{pin.providerID}"
    FxRoute(pin) => f"fx:{pin.provider}"
  }
}

## The routes a plan admits under these switches, in the given order.
export pure routes_of(plan: AdmissionPlan, switches: List[SwitchState], order: List[RouteId]) -> List[Route] {
  return [] when !on(switches, SubagentBridge)
  let planned = match plan {
    PiOnly(only) => [PiRoute(pin) for pin in [@only.pi, only.directApi, only.terminal]],
    CodexLast(ladder) => [
      FxRoute(ladder.fx), FxRoute(ladder.fxGateway), CodexRoute(ladder.codex),
      @[PiRoute(pin) for pin in [@ladder.pi, ladder.directApi, ladder.terminal]],
    ]
  }
  collect {
    for id in order {
      for route in planned { yield route when route_name(route) == f"{id}" and route_enabled(route, switches) }
    }
  }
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

pure xfx_stencil_pin() -> XfxStencilPin {
  XfxStencilPin(provider: XfxStencilProvider, model: XFX_STENCIL_MODEL, effort: XFX_STENCIL_EFFORT, runtimeVersion: XFX_WORKER_RUNTIME_VERSION)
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
    xfxWorker: XfxWorkerPins(
      runtimeVersion: XFX_WORKER_RUNTIME_VERSION, tiers: {tier: xfx_pin(tier) for tier in TIERS},
      gatewayTiers: {tier: XFX_GATEWAY_TIER_MODELS[tier] for tier in TIERS},
      openRouterTiers: {tier: XFX_OPENROUTER_TIER_MODELS[tier] for tier in TIERS},
      subscription: XfxSubscriptionPin(
        provider: XfxSubscriptionProvider, model: XFX_SUBSCRIPTION_MODEL, effort: XFX_SUBSCRIPTION_EFFORT,
        runtimeVersion: XFX_WORKER_RUNTIME_VERSION, budgets: XFX_SUBSCRIPTION_BUDGETS,
      ),
      stencil: xfx_stencil_pin(),
    ),
    xfx: XfxPins(
      endpoint: "http://127.0.0.1:4100/v1",
      profileDir: XFX_PROFILE_DIR,
      profiles: {
        scout: XfxProfile(tools: XFX_SCOUT_TOOLS, interactive: false, provider: XfxGo),
        mechanic: XfxProfile(tools: XFX_NATIVE_WRITER_TOOLS, interactive: false, provider: XfxGo),
        worker: XfxProfile(tools: XFX_NATIVE_WRITER_TOOLS, interactive: false, provider: XfxGo),
        expert: XfxProfile(tools: XFX_NATIVE_WRITER_TOOLS, interactive: false, provider: XfxGo),
        interactive: XfxProfile(tools: XFX_INTERACTIVE_TOOLS, interactive: true, provider: XfxGo),
        gateway: XfxProfile(tools: XFX_WRITER_TOOLS, interactive: false, provider: XfxGateway),
        openrouter: XfxProfile(tools: XFX_WRITER_TOOLS, interactive: false, provider: XfxOpenRouter),
        subscription: XfxProfile(tools: XFX_WRITER_TOOLS, interactive: false, provider: XfxSubscriptionProvider),
        stencil: XfxProfile(tools: XFX_WRITER_TOOLS, interactive: false, provider: XfxStencilProvider),
        openai: XfxProfile(tools: XFX_INTERACTIVE_TOOLS, interactive: true, provider: XfxDirect),
      },
      openRouter: FxOpenRouter(true, "XFX projects a dedicated OpenRouter ZDR route with the single approved checkpoint deepseek/deepseek-v4.1-flash-1214 at low, high or max effort behind a dedicated key file; the producer enforces zdr, data_collection deny, require_parameters, no allow_fallbacks and max_price spend caps. The generated OpenCode Go profiles stay separate."),
      connections: XfxConnections(
        gateway: XfxFileConnection(profileName: XFX_GATEWAY_PROFILE, protocol: XFX_GATEWAY_PROTOCOL, baseUrl: XFX_GATEWAY_URL, keyPath: XFX_TOKEN_PASS_KEY_PATH),
        openRouter: XfxFileConnection(profileName: XFX_OPENROUTER_PROFILE, protocol: XFX_OPENROUTER_PROTOCOL, baseUrl: XFX_OPENROUTER_URL, keyPath: XFX_OPENROUTER_KEY_PATH),
        direct: XfxFileConnection(profileName: XFX_DIRECT_PROFILE, protocol: XFX_DIRECT_PROTOCOL, baseUrl: XFX_DIRECT_URL, keyPath: XFX_DIRECT_KEY_PATH),
        subscription: XfxBrokerConnection(profileName: XFX_SUBSCRIPTION_PROFILE, protocol: XFX_SUBSCRIPTION_PROTOCOL, baseUrl: XFX_SUBSCRIPTION_URL),
        stencil: XfxBrokerConnection(profileName: XFX_STENCIL_PROFILE, protocol: XFX_STENCIL_PROTOCOL, baseUrl: XFX_STENCIL_URL),
      ),
      direct: XfxDirectPins(
        profileName: XFX_DIRECT_PROFILE, protocol: XFX_DIRECT_PROTOCOL, baseUrl: XFX_DIRECT_URL, keyPath: XFX_DIRECT_KEY_PATH,
        model: XFX_DIRECT_MODEL, effort: XFX_DIRECT_EFFORT, models: XFX_DIRECT_MODELS, roles: XFX_DIRECT_ROLES,
      ),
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

## The policy these switches and this route order select.
export pure policy_for(switches: List[SwitchState], order: List[RouteId]) -> Policy {
  let devin = if on(switches, DevinFree) {
    DevinSession(mode: Free, model: DEVIN_FREE_MODEL, subagentModel: DEVIN_FREE_MODEL)
  } else {
    DevinSession(mode: Fusion, model: DEVIN_FUSION_MODEL, subagentModel: null)
  }
  Policy(switches:, routeOrder: order, routes: {tier: routes_of(plan_of(tier), switches, order) for tier in TIERS}, devinSession: devin, pins: pins())
}

## Whether a model, with or without a provider prefix, belongs to a prohibited family.
export pure banned(model: Str, families: List[Str]) -> Bool {
  let id = model.split("/")[-1]
  for family in families { return true when id == family or id.starts_with(family + "-") }
  false
}
