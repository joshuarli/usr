import { readFileSync, writeFileSync, renameSync, unlinkSync, lstatSync, realpathSync, mkdirSync } from "node:fs"
import { dirname, join, resolve } from "node:path"
import { fileURLToPath, pathToFileURL } from "node:url"
import { POLICY, DEVIN_FREE_MODEL, DEVIN_FUSION_MODEL, isBannedModel, fxConnection, type Route } from "../subagent-bridge/src/policy.ts"
import { isTier, PI_RUN_DEADLINE_MS, FX_TOOL_NAMES, OPENROUTER_PROVIDER_ID, type Tier, type BridgeTier } from "../subagent-bridge/src/tier-policy.ts"
import { gateGenerate } from "./claim-gate.ts"
import { HARNESS_IDS, bridgeEnabled as bridgeSwitchEnabled, harnessEnabled, HARNESS_LABELS, piProviderEnabled, type HarnessId } from "../subagent-bridge/src/harnesses.ts"
import { CAPABILITY_STATUSES, capabilityDefinitions, capabilityEvidenceTable, capabilityTable } from "../subagent-bridge/src/capabilities.ts"
import { NATIVE_PARENTS, resumeCommands, resumeLocations, resumeDetails } from "./harness-context.ts"
import { PIN_CHECK, NATIVE_SCOPE, BRIDGE_PROCEDURE, BRIDGE_FALLBACK } from "./orchestration.ts"
import { LANE_PUSH_PERMISSION } from "../subagent-bridge/src/lane-contract.ts"
import { SHARED_RULES } from "./contract-rules.ts"

export type Policy = Omit<typeof POLICY, "rootRoutes" | "tiers"> & {
  readonly tiers: readonly BridgeTier[]
  readonly rootRoutes: Readonly<Record<BridgeTier, readonly Route[]>>
}
type Json = null | boolean | number | string | Json[] | { [key: string]: Json }
type JsonObject = { [key: string]: Json }
type Blocks = Readonly<Record<string, string>>
export type Output = { readonly path: string; readonly content: string; readonly previous: string | null }

const ROOT = resolve(dirname(fileURLToPath(import.meta.url)), "../..")
const SOURCE = "tools/subagent-bridge/src/policy.ts"
const NOTICE = `<!-- Generated from ${SOURCE}; run make generate. -->`
const RULES_SOURCE = "tools/policy/contract-rules.ts"
const RULES_NOTICE = `<!-- Generated from ${RULES_SOURCE}; run make generate. -->`
const JSON_PATH = "tools/policy/policy.generated.json"
const FX_SETTINGS_PATH = "tools/sync/fx-settings.json"
const FX_PROFILE = "dotfiles/base/.fx/agents"
const PROFILE = "dotfiles/base/.pi/agent"
export const TEMPLATE_PATHS = ["tools/policy/templates/pi-settings.json", "tools/policy/templates/pi-models.json"] as const
const [PI_SETTINGS_SOURCE, PI_MODELS_SOURCE] = TEMPLATE_PATHS
const PI_MODELS_SCHEMA = "https://pi.dev/schemas/models.schema.json"
const PI_MODELS_COST_FIELDS = ["input", "output", "cacheRead", "cacheWrite"] as const
// Per-provider model overlays. `baseUrl`/`api` are pinned only when the
// overlay must name them; built-in providers supply their own defaults, so
// the gateway entry deliberately omits them (auth stays env/vault-owned).
const PI_MODELS_PROVIDERS: Readonly<Record<string, {
  readonly models: readonly { readonly id: string; readonly api: string; readonly baseUrl?: string; readonly input: readonly string[]; readonly cost: Readonly<Record<string, number>>; readonly contextWindow: number; readonly maxTokens: number; readonly thinking: Readonly<Record<string, string | null>>; readonly compat?: Readonly<Record<string, boolean>> }[]
}>> = {
  "opencode-go": { models: [{
    id: "muse-ember-1.1", api: "openai-responses", baseUrl: "https://opencode.ai/inference/go/openai/v1",
    input: ["text", "image"], cost: { input: 0.07, output: 0.35, cacheRead: 0.002, cacheWrite: 0 },
    contextWindow: 1048576, maxTokens: 270000,
    thinking: { off: null, minimal: "minimal", low: "low", medium: "medium", high: "high", xhigh: "xhigh", max: "max" },
  }]},
  // Pinned Pi 1.10.0's bundled gateway catalog lacks this checkpoint (live
  // gateway serves it; see docs/pi.md). Subscription-metered, so cost is 0:
  // the bridge's Token Pass guard fails closed on any other key/endpoint.
  "vercel-ai-gateway": { models: [{
    id: "deepseek/deepseek-v4.1-flash-1214", api: "anthropic-messages",
    input: ["text", "image"], cost: { input: 0, output: 0, cacheRead: 0, cacheWrite: 0 },
    contextWindow: 1048576, maxTokens: 262144,
    thinking: { off: "none", minimal: null, low: "low", medium: null, high: "high", xhigh: null, max: "max" },
    compat: { allowEmptySignature: true },
  }]},
}
const LABELS = { codex: "Codex", pi: "Pi", fx: "FX" } as const

function code(value: string): string {
  if (typeof value !== "string" || !/^[a-zA-Z0-9_./#:-]+$/.test(value)) throw new Error(`Invalid policy identifier: ${value}`)
  return "`" + value + "`"
}

/** The Claude Code expert pin as prose. */
function claudeExpert(policy: Policy): string {
  return `${code(policy.claudeNative.expert.model)} at ${code(policy.claudeNative.expert.effort)}`
}

function model(route: Route): string {
  return route.executor === "pi" ? `${route.providerID}/${route.model}`
    : route.executor === "fx" ? `${route.provider}/${route.model}` : route.model
}

function routeLabel(route: Route): string {
  return route.executor === "fx"
    ? `${LABELS[route.executor]} ${code(model(route))} (${code(route.effort)}, runtime ${code(route.runtimeVersion)})`
    : `${LABELS[route.executor]} ${code(model(route))} (${code(route.effort)})`
}

export function routingTable(policy: Policy): string {
  const rows = policy.tiers.map(tier => {
    const [primary, ...fallback] = policy.rootRoutes[tier]
    return `| ${tier} | ${primary ? routeLabel(primary) : "**Blocked. No enabled route.**"} | ${fallback.length ? fallback.map(routeLabel).join("; ") : "**None. Fail closed.**"} |`
  })
  return ["| Tier | Primary | Fallback (in order) |", "| --- | --- | --- |", ...rows].join("\n")
}

const NATIVE_DESCRIPTIONS: Record<typeof NATIVE_PARENTS[number], (policy: Policy) => string> = {
  opencode: openCode, devin, antigravity, copilot, muse,
}

function enabled(policy: Policy, id: HarnessId): boolean {
  return harnessEnabled(id, policy.harnesses)
}

function nativeParents(policy: Policy): string[] {
  return NATIVE_PARENTS.filter(id => enabled(policy, id)).map(id => HARNESS_LABELS[id])
}

function conjunction(values: readonly string[]): string {
  return values.length < 2 ? values.join("") : values.slice(0, -1).join(", ") + " and " + values.at(-1)
}

function bridgeEnabled(policy: Policy): boolean {
  return bridgeSwitchEnabled(policy.harnesses) && policy.tiers.some(tier => policy.rootRoutes[tier].length > 0)
}

function expertSummary(policy: Policy): string {
  const routes = policy.rootRoutes.expert
  if (!routes.length) return `The ${code("expert")} bridge tier has no enabled route and is blocked. `
  const labels = routes.map((route, index) => index === routes.length - 1 && route.executor === "pi" && route.providerID === OPENROUTER_PROVIDER_ID
    ? `the terminal OpenRouter route ${routeLabel(route)}` : routeLabel(route))
  const list = labels.length === 1 ? labels[0] : labels.slice(0, -1).join(", ") + ", then " + labels.at(-1)
  return `The ${code("expert")} tier admits only ${list}; ${routes.length > 1 ? "later routes are admission-only, and " : ""}unavailable or exhausted capacity blocks the lane. `
}

function godScope(policy: Policy): string {
  const parents = [enabled(policy, "codex") ? "Codex" : "", enabled(policy, "claude") ? "Claude Code" : ""].filter(Boolean)
  return parents.length
    ? `The ${code("god")} tier is native to ${conjunction(parents)} only and never a bridge tier. `
    : `There is no enabled ${code("god")} subagent tier. `
}

function summary(policy: Policy): string {
  const parents = nativeParents(policy)
  if (!bridgeSwitchEnabled(policy.harnesses)) return "The shared bridge is disabled in harnesses.json. All enabled harnesses use their native subagents directly, with their configured tier pins. If a harness has no native subagent capability, the parent does the work. No bridge probes, workers, fallback routes or scope registration are required. " +
    godScope(policy) + `The model families ${policy.bannedModels.map(code).join(" and ")} are prohibited, including every effort variant.`
  return `Bridge tiers: ${policy.tiers.map(code).join(", ")}. ` + expertSummary(policy) +
    (enabled(policy, "devin") ? "Devin is native-only and never supplies bridge workers. " : "") +
    (enabled(policy, "codex") && !policy.harnesses["codex-bridge-worker"] ? "Codex bridge workers are disabled; native Codex is unaffected. " : "") +
    (enabled(policy, "pi") && enabled(policy, "openrouter") && policy.rootRoutes.scout.some(route => route.executor === "pi" && route.providerID === "openrouter") ?
      "The OpenRouter terminal route admits only `deepseek/deepseek-v4.1-flash-1214` at each tier's pinned effort, after every included route, under strict ZDR and spend gates that fail closed. " : "") +
    (enabled(policy, "fx") && policy.harnesses["fx-worker"] && policy.rootRoutes.scout.some(route => route.executor === "fx") ?
      "The FX worker runtime puts an FX route first on scout, mechanic and worker; it fails closed when its pinned binary is unavailable or mismatched, and expert has no FX route. " : "") +
    (enabled(policy, "claude") ? `Claude Code expert assignments use native subagents pinned to ${claudeExpert(policy)}. ` : "") +
    (parents.length ? `Top-level ${conjunction(parents)} parents keep their native expert agents. ` : "") +
    (!bridgeEnabled(policy) ? "No bridge routes are enabled. " : "") +
    godScope(policy) +
    `The model families ${policy.bannedModels.map(code).join(" and ")} are prohibited, including every effort variant.`
}

function openCode(policy: Policy): string {
  if (!enabled(policy, "opencode")) return ""
  const failover = Object.entries(policy.opencode.failover)
  const failoverRule = failover.length
    ? "Scout and mechanic prefer their free pins. If a free-tier launch fails before any work with `FreeUsageLimitError` (`Free usage limit reached`), relaunch the same brief at the same tier and effort on the generated paid same-model agent instead of improvising another model or harness: " +
      failover.map(([name, pin]) => {
        const tier = policyTier(name)
        return `${code(tier)} uses ${code(pin.agent)} (${code(pin.model)} at ${code(policy.opencode.efforts[tier])})`
      }).join("; ") +
      ". Never use a paid fallback agent proactively or switch tiers, models, or harnesses; preserve any partial work before relaunching.\n\n"
    : ""
  return "**OpenCode exception:** A top-level OpenCode session never uses `subagent-bridge`, at any tier or as a fallback. " +
    "Delegate only through its configured native agents or built-in `general`/`explore`. Tier pins are fixed, so a free top-level model does not relax them. " +
    "The configured tier agents use these pins regardless of the top-level model:\n\n" +
    ["| Tier | Model | Effort |", "| --- | --- | --- |", ...openCodeTiers(policy).map(tier =>
      `| ${tier}${tier === "scout" ? " (read-only: no `shell`, no `edit`)" : ""} | ${code(policy.opencode.models[tier])} | ${policy.opencode.efforts[tier]} |`)].join("\n") +
    "\n\n" + failoverRule + "Bridge pins, fallbacks, and nesting rules do not apply on this path."
}

function devin(policy: Policy): string {
  if (!enabled(policy, "devin")) return ""
  if (policy.devinSession.mode === "fusion") return "**Devin exception:** Fusion owns its native lead/sidekick coordination and model selection. " +
    "Use Devin's built-in native subagents when useful. Skip this skill's tier ladder, `decide` routing, named `usr-*` assignments and bridge procedures. " +
    "Never invoke `subagent-bridge`, including probes, scope registration or fallback. The parent still reviews changes and verifies the result."
  const rows = Object.entries(policy.devinNative).map(([tier, pin]) =>
    `| ${tier} | ${code(pin.name)} | ${code(pin.model)} |`)
  return "**Devin exception:** A top-level Devin session never uses `subagent-bridge`, at any tier or as a fallback. " +
    "Use native `run_subagent` subagents with SWE-2.1 Max only. Both the main model and default subagent model are pinned, so built-in `subagent_explore` and `subagent_general` are available. " +
    "Skip the shared tier router and `decide`; the optional named profiles below also use the same model. Block unavailable capacity instead of choosing a paid model.\n\n" +
    ["| Tier | Native agent | Model |", "| --- | --- | --- |", ...rows].join("\n") +
    "\n\nThe parent supplies the native lane worktree, written scope, acceptance proof and independent review. Children are leaves. " +
    "Bridge pins, fallbacks, and nesting rules do not apply on this path."
}

function devinEntry(policy: Policy): string {
  if (!enabled(policy, "devin")) return ""
  return "**If this session is Devin, stop here.** " +
    (policy.devinSession.mode === "fusion"
      ? "Fusion owns its native lead/sidekick coordination; use the built-in native subagents without an extra tier ladder. "
      : "Use native subagents with SWE-2.1 Max only; the coordinator, explore default and optional named profiles are pinned to that model. ") +
    "Do not apply the rest of this skill, call `decide`, or invoke `subagent-bridge` for any purpose. Return to the task using Devin's native harness."
}

function copilot(policy: Policy): string {
  if (!enabled(policy, "copilot")) return ""
  const rows = Object.entries(policy.copilotNative).map(([tier, pin]) =>
    `| ${tier} | ${code(pin.name)} | ${code(pin.model)} | ${code(pin.effort)} |`)
  return "**Copilot CLI pilot:** A top-level Copilot session delegates only through the named native `task` agents below; never launch the shared bridge or use built-in agents as a fallback. Do not use Auto. The following candidate pins require authenticated model and effort attestation before delegation; block any unattested or unavailable lane.\n\n" +
    ["| Tier | Native agent | Candidate model | Effort |", "| --- | --- | --- | --- |", ...rows].join("\n") +
    "\n\nThe parent supplies the native lane worktree, written scope, acceptance proof and independent review. Children are leaves. Required model policy and strict tool lists are not worktree containment or proof of effective effort. See `docs/copilot-native.md`."
}

function nativeFallback(policy: Policy): string {
  if (!enabled(policy, "claude")) return ""
  const tiers = policy.nativeFallback.tiers.join("/")
  const mappings = policy.nativeFallback.tiers.map(tier => `${tier}: ${code(policy.nativeFallback.claudeModels[tier])} (${code(policy.claudeNative[tier].effort)})`).join("; ")
  const pass = " Pass the listed model and effort explicitly on each non-fork `Agent` invocation and verify both in `/tasks`. Do not silently substitute or override the parent-effort ceiling."
  const god = ` ${code("god")} uses ${code(policy.claudeNative.god.model)} with ${code(policy.claudeNative.god.effort)} effort only for an explicit, evidenced reasoning escalation after expert; observe the parent model and effort ceiling. Never use god for capacity fallback.`
  if (!bridgeSwitchEnabled(policy.harnesses)) return `**Claude Code native subagents:** Use tier-matched native subagents directly: ${mappings}. ${code("expert")} uses ${code(policy.claudeNative.expert.model)} with ${code(policy.claudeNative.expert.effort)} effort.${god}${pass} Keep the same brief, worktree, scope and independent parent verification; no bridge lane registration is needed. No hook gates native subagents. If a configured model is unavailable, keep the task with the parent instead of substituting another provider.`
  return `**Claude Code native subagents:** ${code("expert")} assignments use native subagents pinned to ${code(policy.claudeNative.expert.model)} with ${code(policy.claudeNative.expert.effort)} effort; if that model is unavailable the expert lane is blocked, never substituted.${god}${pass} ` +
    `When no approved bridge backend can run because it is unavailable or exhausted, ${tiers} use tier-matched native subagents with the same brief, worktree, scope, and independent verification: ${mappings}. ` +
    "A host or session whose environment sets `USR_DELEGATION=native`, such as a cloud environment without bridge providers, uses these native subagents directly; the runtime blocks bridge workers and provider probes while retaining local scope registration. " +
    "Preserve partial work before relaunch. Register native lanes with `scope-check --register` and record their final check with `scope-check --lane`. A hook denies a native `sonnet` subagent while a bridge route is available; it does not gate other native subagents. Return to the bridge when capacity recovers, unless `USR_DELEGATION=native` is set."
}

function codexNative(policy: Policy): string {
  if (!enabled(policy, "codex")) return ""
  const tiers = policy.nativeFallback.tiers.join("/")
  const mappings = Object.entries(policy.codexNative).map(([tier, pin]) =>
    `${tier}: ${code(pin.model)} (${code(pin.effort)})`).join("; ")
  const pins = `The native model and reasoning-effort pins are: ${mappings}. ` +
    "Use scouts for read-only checks, mechanics for localized edits and workers for component implementation. Judge worker results by the acceptance checks, review findings and corrections needed. Escalate implementation only when a concrete reasoning gap remains after correcting the brief or environment. " +
    "Pass both on every spawn; never rely on the unspecified-child defaults in `.codex/config.toml`. If the spawn tool requires a fresh context for model and reasoning-effort overrides, use `fork_turns=\"none\"` with a self-contained brief. If a configured pin is unavailable, report that lane unavailable instead of silently substituting another model. " +
    "If a provider refuses a lane, preserve its work and report the blocker; do not route around a refusal. "
  if (!bridgeSwitchEnabled(policy.harnesses)) return "**Codex native subagents:** Use tier-matched native subagents directly. " + pins +
    "Use the same brief, worktree, scope and independent verification, without bridge lane registration. No hook gates native subagents."
  return "**Codex native subagents:** " +
    `${code("expert")} and ${code("god")} assignments always use these native lanes. ${tiers} use them only when no approved bridge backend can run because it is unavailable or exhausted, or when the session sets \`USR_DELEGATION=native\`. ` +
    pins +
    "Use the same brief, worktree, scope registration, acceptance proof and independent verification as the bridge. Preserve partial work before relaunch. No hook gates native subagents."
}

function muse(policy: Policy): string {
  return enabled(policy, "muse") ? "**Muse Code exception:** Use native `subagent_spawn` with the named agent definitions in `~/.config/muse/agents/` (`usr-scout`, `usr-mechanic`, `usr-worker`, `usr-expert`). Their frontmatter owns the Ember model and effort pins. Do not override them or use anonymous/workflow children for tiered assignments. Check the account offers Ember and verify effective child model and effort; reject mismatches, including inherited fallback. No bridge or `decide` call. Give each writer an isolated worktree and explicit scope; independently verify the result. Children are leaves. Keep the task with the parent if the tier is unavailable or the orchestration skill's model and effort rules forbid it. Muse uses Meta's account data terms rather than OpenRouter ZDR; Contributor mode allows Meta to use prompts, code and outputs for training." : ""
}

const NATIVE_RULES: Readonly<Record<typeof NATIVE_PARENTS[number], string>> = {
  opencode: "A top-level OpenCode session delegates only through OpenCode native subagents with fixed tier pins. If a scout or mechanic free-pin launch fails before any work with a free usage limit, relaunch the same brief at the same tier and effort on the generated paid same-model fallback agent in `orchestrate`; never improvise another model or harness.",
  devin: "A top-level Devin session delegates only through Devin native subagents.",
  antigravity: "A top-level Antigravity CLI session delegates only through native `usr-*` subagents. Carbon is never a fallback; a manual Carbon session requires the owner's explicit request.",
  copilot: "A top-level Copilot CLI session is a native-only pilot: use the named `usr-*` agents after live model/effort attestation; block otherwise, never use Auto or the bridge.",
  muse: "A top-level Muse session delegates only through native named `usr-*` agents; use the configured Ember effort for each tier. Verify effective model and effort; if unavailable, stop rather than substitute or use the bridge.",
}

function isNativeParent(parent: HarnessId): parent is typeof NATIVE_PARENTS[number] {
  return NATIVE_PARENTS.some(id => id === parent)
}

function delegation(policy: Policy, lean: boolean, parent: HarnessId): string {
  if (parent === "devin" && enabled(policy, parent)) return "- A top-level Devin session uses native subagents directly, without bridge probes, fallback or lane registration. " +
    (policy.devinSession.mode === "fusion"
      ? "Fusion owns coordination, lead/sidekick selection and delegation. Keep its built-in native workflow; do not impose the usr tier ladder or named usr agents. "
      : "Free mode permits only SWE-2.1 Max for the coordinator and every native subagent. Use the built-in native profiles or the pinned usr profiles; if the model is unavailable, stop rather than substitute another model. ") +
    "Do not load `orchestrate` or call `decide` for delegation. `subagent-bridge` is always banned in Devin, even when its global switch is enabled. " +
    "Review changes and verify the result. " + `Never route to ${policy.bannedModels.map(code).join(" or ")}.`
  const parts = ["- Before delegation, read `orchestrate`, not earlier."]
  const claude = parent === "claude" && enabled(policy, "claude")
  if (!enabled(policy, parent)) parts.push(HARNESS_IDS.some(id => enabled(policy, id))
    ? "Delegation is blocked: this harness is disabled in harnesses.json."
    : "Delegation is blocked: no harness lane is enabled.")
  else if (!bridgeSwitchEnabled(policy.harnesses)) {
    parts.push("The shared bridge is disabled in harnesses.json; use this harness's native subagents directly, without bridge probes, fallback or lane registration.")
    if (claude) parts.push("Use the Claude Code native tier mappings in `orchestrate`.")
    else if (parent === "codex") parts.push("Codex native subagents use the explicit per-tier model and reasoning-effort mappings in `orchestrate`; never rely on the unspecified-child defaults.")
    else if (isNativeParent(parent)) parts.push(NATIVE_RULES[parent])
    else if (parent === "pi") parts.push("Use Pi's native subagent tool and enabled named tier profiles.")
    else parts.push("Use available native subagent tools; if this harness has none, keep the work in the parent.")
    parts.push("The parent supplies scope, worktree isolation, acceptance proof and independent review.")
  } else if (isNativeParent(parent))
    parts.push(enabled(policy, parent) ? NATIVE_RULES[parent] : `${HARNESS_LABELS[parent]} is disabled in harnesses.json; do not delegate.`)
  else if (bridgeEnabled(policy)) {
    parts.push(parent === "codex"
      ? "Codex scout/mechanic/worker coding subagents use `subagent-bridge` by default."
      : "All scout/mechanic/worker/expert coding subagents use `subagent-bridge` by default.")
    if (claude) parts.push(`Claude Code expert work uses native ${claudeExpert(policy)}; explicit god escalation uses the native mapping in \`orchestrate\` subject to its escalation and parent-effort rules. Only ${policy.nativeFallback.tiers.join("/")} may use tier-matched native subagents after bridge quota/backend exhaustion or when the environment sets \`USR_DELEGATION=native\`, with the same scope, worktree and independent parent review.`)
    else if (parent === "codex" && enabled(policy, "codex")) {
      parts.push("Codex native subagents always handle expert and god assignments; lower tiers use native subagents after bridge exhaustion or when `USR_DELEGATION=native` is set. Use the explicit per-tier model and reasoning-effort mappings in `orchestrate`; never rely on the unspecified-child defaults.")
    }
    else if (!lean) parts.push(expertSummary(policy).trim())
  } else parts.push(claude ? "Bridge delegation is blocked; use only the Claude Code native lanes."
    : parent === "codex" && enabled(policy, "codex") ? "Bridge delegation is blocked; Codex native subagents use the explicit tier mappings in `orchestrate`; never rely on the unspecified-child defaults."
    : "Delegation is blocked: no harness lane is enabled.")
  parts.push(parent === "codex" && enabled(policy, "codex")
    ? `The ${code("god")} tier is available only through Codex native subagents.`
    : claude ? `The ${code("god")} tier is available only through Claude Code native subagents, never the bridge.`
    : `No ${code("god")} subagent tier exists in this harness.`)
  parts.push(`Never route to ${policy.bannedModels.map(code).join(" or ")}.`)
  parts.push(lean ? "With verified, safely shareable evidence and meaningful tier uncertainty, consult `decide`; unavailable advice does not block." : "The parent scopes, verifies, reviews and integrates.")
  return parts.join(" ")
}

export const CHILD_CEILING = "**Compare models first.** Never launch a stronger model. A weaker model may use higher reasoning effort. On the same model, cap reasoning effort at the parent's level. If the pinned tier exceeds these limits, use your own model and effort or do the work yourself."
export const NATIVE_LANE_GUARD = "Before your first edit, confirm the brief names your assigned worktree, base revision, writable paths and acceptance proof. If any is missing, change nothing and reply `missing native scope` and `ACCEPTANCE: not met`. Stay within that worktree and scope; the parent verifies the resulting diff and proof."
const NATIVE_SCOPE_WITHOUT_BRIDGE = "**Native lanes are scoped by the parent.** Create the writer's worktree and branch following [Worktree lifecycle](#worktree-lifecycle). Put its assigned worktree, base revision, writable paths, acceptance proof and stop conditions in the brief. No bridge lane ID or scope-check command is required.\n\n" +
  `Workers commit only on their assigned branch and ${LANE_PUSH_PERMISSION}. They never amend pre-existing commits, merge, rebase, or switch branches. End with exact proof commands, exit codes and decisive output, plus \`ACCEPTANCE: met\` or \`ACCEPTANCE: not met\`. The parent checks \`git diff --check\`, the complete diff against the base revision (including committed changes), untracked paths and the final branch before integrating. A native subagent has no bridge containment; verify its scope independently.`

const NORMAL_SOURCE = "dotfiles/base/.agents/instructions/AGENTS.md"
const LEAN_SOURCE = "dotfiles/base/.agents/instructions/lean.md"
const ROUTING_ADVICE = "- With already-verified, safe-to-share task evidence and meaningful tier uncertainty, use `decide route --guide` and one evidence-backed `decide route` advisory call before launch. Skip for direct work, trivial delegation, missing evidence, unsafe disclosure, high-risk work, or only one eligible tier. Clef-flash cannot override the deterministic tier, pinned model/provider, owner scope, permissions, or harness-specific restrictions; unavailable advice never blocks execution."
const ANTIGRAVITY_GUIDANCE = "- Neon: turn the goal into executable acceptance evidence; settle consequential uncertainties with source, tests or a bounded experiment. As parent, split independent work into narrow Helium briefs; own integration and independently verify the full diff and decisive checks.\n- Helium: complete the assigned scope with the fewest useful tool calls; batch independent reads and checks, avoid repeated scans or speculative refactors, and escalate unresolved uncertainty with concrete evidence. As a top-level session, own acceptance and integration if delegating; as a leaf, return the result, exact proof and remaining blocker without further delegation.\n- Neon and Helium have a March 2026 knowledge cutoff and can hallucinate. Verify current APIs, versions and model identities against primary sources or the installed binary. Retry recoverable tool failures only with a bounded, in-scope approach. On unresolved model timeouts or quota exhaustion, preserve work and report the blocker; never substitute models or route around a provider refusal."
export const NORMAL_CONTRACTS: Readonly<Record<HarnessId, string | null>> = {
  codex: NORMAL_SOURCE,
  claude: "dotfiles/base/.agents/instructions/normal.claude.md",
  pi: "dotfiles/base/.pi/agent/AGENTS.md",
  opencode: "dotfiles/base/.config/opencode/AGENTS.md",
  "opencode-go": null,
  devin: "dotfiles/base/.config/devin/AGENTS.md",
  antigravity: "dotfiles/base/.gemini/config/AGENTS.md",
  copilot: "dotfiles/base/.copilot/copilot-instructions.md",
  fx: "dotfiles/base/.fx/AGENTS.md",
  grok: "dotfiles/base/.grok/AGENTS.md",
  muse: "dotfiles/base/.config/muse/AGENTS.md",
  deepseek: "dotfiles/base/.dsh/AGENTS.md",
  openrouter: null,
}
export const LEAN_CONTRACTS = {
  codex: LEAN_SOURCE,
  claude: "dotfiles/base/.agents/instructions/lean.claude.md",
} as const satisfies Partial<Record<HarnessId, string>>

function routingIntro(policy: Policy): string {
  if (!bridgeSwitchEnabled(policy.harnesses)) return "**Native subagents in every harness.** " + summary(policy)
  const parents = nativeParents(policy)
  const routing = bridgeEnabled(policy) ? "**All scout/mechanic/worker/expert coding subagents use `subagent-bridge` by default**" +
    (parents.length ? `, except top-level ${conjunction(parents)} native parents described below. ` : ". ") :
    "**Bridge delegation is blocked; no route is enabled.** "
  return routing + summary(policy)
}

function goBoundary(policy: Policy): string {
  if (!enabled(policy, "pi")) return ""
  if (!bridgeSwitchEnabled(policy.harnesses)) return "**Pi native subagents:** Use the enabled named tier profiles through Pi's native subagent tool with `options: { agentScope: \"user\" }`. Their model, tool and descendant limits remain in effect. No shared bridge or MCP registration is needed."
  if (!piProviderEnabled("opencode-go", policy.harnesses)) return ""
  return "**Pi OpenCode Go boundary:** Pi fallbacks use pinned OpenCode Go models; Zen models are unusable from headless SDK workers (the gateway rejects non-opencode-client User-Agents with `429 FreeUsageLimitError` — see `docs/pi.md#why-zen-is-not-a-pin`). Other OpenCode Go models and custom endpoints are forbidden. The native Pi `expert` profile authorizes new expert dispatches from Pi sessions through the native subagent tool."
}

function expertGuidance(policy: Policy): string {
  const parents = nativeParents(policy)
  const codex = enabled(policy, "codex") ? "Codex expert work uses its native pin; Codex also has a native `god` lane above expert. " : ""
  if (!bridgeSwitchEnabled(policy.harnesses)) return "**Expert assignments:** Use the harness's configured native expert lane when available. Keep the work with the parent if no native expert pin is configured. " + codex + "Reserve expert work for exceptional architectural decisions and independent adversarial review; never launch a bridge provider to supply a missing native lane."
  return "**Expert assignments:** " + expertSummary(policy) +
    (enabled(policy, "claude") ? `Claude Code parents use native ${claudeExpert(policy)} for expert work. ` : "") +
    codex +
    (parents.length ? `Native-only ${conjunction(parents)} parents keep their configured expert agent. ` : "") +
    "Reserve the lane for exceptional architectural decisions and independent adversarial review. There is no bridge tier above expert. " +
    (policy.rootRoutes.expert.length > 1
      ? "When the first pinned lane cannot be admitted before any edit, the next enabled pinned Max route may start the lane instead, with the terminal OpenRouter route last when enabled; never substitute any other model for a blocked expert lane."
      : "Never substitute a weaker model for a blocked expert lane.")
}

function coordinatorLanesSummary(policy: Policy): string {
  if (!enabled(policy, "antigravity")) return ""
  const codex = enabled(policy, "codex")
    ? " If a Codex lane is stopped by its provider, preserve its work and report the blocker; do not route around a refusal. For security-sensitive changes, require an independent reviewer within the permitted scope."
    : ""
  return "**Coordinator-launched headless lanes:** When a coordinator launches external CLI lanes instead of native subagents, use Antigravity CLI (`agy`) with `gemini-helium-high` for workers and `gemini-helium-xhigh` for experts; use `gemini-4-neon-medium` only for a coordinator session and `gemini-4-neon-high` only for explicit `god` mode." +
    codex +
    " This is a routing rule for coordinator-launched lanes, not a change to any harness's native subagent pins. See [references/pins.md](references/pins.md) and `docs/antigravity-native.md`."
}

function coordinatorLanesReference(policy: Policy): string {
  if (!enabled(policy, "antigravity")) return ""
  const lines = [
    "**Coordinator-launched headless lanes:** Owner direction (2026-12-19) for external CLI lanes launched by a coordinator; native subagent pins above remain unchanged.",
    "",
    "- **Routing:** Use `gemini-helium-high` for workers and `gemini-helium-xhigh` for experts. Reserve `gemini-4-neon-medium` for coordinator sessions and `gemini-4-neon-high` for explicit `god` mode.",
    "- **Antigravity headless recipe (`agy`):** `agy` has no `-C` flag, so `cd` into the worktree first (`AGENTS.md` in the working directory is honored): `agy -p \"<brief>\" --model gemini-helium-high --output-format stream-json --print-timeout <dur>`. Resume with `--conversation <id>` from the `init` event. Effort is encoded in the model ID (a conflicting `--effort` fails closed). Record lanes as `requested <model>` (`init` only echoes the requested model).",
  ]
  if (enabled(policy, "codex")) {
    lines.push(
      "- **Codex headless recipe (`codex exec`):** `codex exec -C <dir> -m <model> -c model_reasoning_effort=<e> --json -o <last.md> - < brief`; resume with `codex exec resume <thread_id>`; verify the served model from `~/.codex/sessions/**/rollout-*-<thread_id>.jsonl`.",
      "- **Codex provider refusal:** A lane stopped by the provider (`turn.failed`) is blocked. Preserve its work and report the blocker; do not route around a refusal.",
      "- **Independent review:** For security-sensitive changes, require independent review within the permitted scope.",
    )
  }
  lines.push("", "Full spike evidence, observed timings, event schema and gaps are in `docs/antigravity-native.md`.")
  return lines.join("\n")
}

function nesting(policy: Policy): string {
  if (!bridgeSwitchEnabled(policy.harnesses)) return "**Nesting:** Follow each native harness's configured depth and child-profile limits. A child may delegate only when its brief permits it; no shared bridge launch is allowed."
  const parts: string[] = []
  if (enabled(policy, "pi")) parts.push("On the bridge path, grant one level of Pi fanout in the brief only when the slice needs it; the bridge's guard enforces the rest.")
  const leaves = (["codex"] as const).filter(id => enabled(policy, id)).map(id => HARNESS_LABELS[id])
  if (leaves.length) parts.push(`${conjunction(leaves)} workers are leaves.`)
  return parts.length ? "**Nesting:** " + parts.join(" ") : ""
}

function devinReview(policy: Policy): string {
  if (!enabled(policy, "devin")) return ""
  return "**Devin needs the closest review.** Its past lanes optimized for literal acceptance proof, including attempts to weaken checks to satisfy a gate. When a lane is available:\n\n" +
    "- State in the brief that no check, guard or test may be removed or weakened to satisfy a mutation, lint or test gate; a surviving mutant in protective code is killed with a test or reported under `stop_on`.\n" +
    "- Require tests that pass on every supported OS and architecture.\n" +
    "- Read every deleted line in its diff, especially validation, path and archive handling, and error paths, and run the acceptance proof yourself before integrating.\n" +
    "- Prefer doing security-sensitive work directly when independent verification is unavailable."
}

function antigravity(policy: Policy): string {
  if (!enabled(policy, "antigravity")) return ""
  const a = policy.antigravityDirect
  const rows = Object.entries(a.tiers).map(([tier, pin]) =>
    `| ${tier} | ${code(pin.name)} | ${code(pin.model)} | ${code(pin.effort)} | ${code(pin.selector)} |`).join("\n")
  return "**Antigravity CLI exception:** A top-level `agy` session delegates only through native `invoke_subagent`. Never invoke the shared bridge or use another harness as fallback. The `god` label is a direct parent-session mode, not a bridge tier. Native `usr-*` definitions live under `~/.gemini/config/agents/`.\n\n" +
    "| Tier | Native agent | Target model | Target effort | CLI selector |\n| --- | --- | --- | --- | --- |\n" + rows +
    "\n\nThe CLI's documented agent schema accepts `model: flash/pro` selectors, not exact model IDs or effort pins. Treat these as target allocations, check actual child model and effort on first use, and block any lane resolving to Carbon or an unexpected model. Carbon may only be selected manually by the owner, outside delegation. See `docs/antigravity-native.md`."
}

function directModels(policy: Policy): string {
  if (!enabled(policy, "antigravity")) return ""
  const a = policy.antigravityDirect
  return `Antigravity main: ${code(a.main.model)} (${code(a.main.effort)}) for coordination; default interactive: ${code(a.interactive.model)} (${code(a.interactive.effort)}); direct god mode: ${code(a.god.model)} (${code(a.god.effort)}). Native \`usr-*\` subagents only: ${Object.entries(a.tiers).map(([tier,p])=>`${tier} ${code(p.name)} targets ${code(p.model)} (${code(p.effort)})`).join("; ")}. ` +
    "Never use `subagent-bridge` from agy. Custom-agent `model: flash/pro` is only a tier selector, not an enforced exact model or effort pin. " +
    `Allowed direct models: ${a.models.map(code).join(", ")}. ` +
    `Verify \`agy models\` and actual child runtime models before using lanes; fail closed for Carbon or mismatched tiers. Carbon (${code(a.manualCarbon)}) is manual owner-only, never an automatic fallback. Do not purchase API credits.`
}

export function replaceBlocks(text: string, blocks: Blocks, yaml = false): string {
  const marker = yaml ? /^# policy:(begin|end) ([a-z0-9-]+)$/gm : /^<!-- policy:(begin|end) ([a-z0-9-]+) -->$/gm
  const candidates = text.split("\n").filter(line => line.includes(yaml ? "# policy:" : "<!-- policy:"))
  const found = [...text.matchAll(marker)]
  if (found.length !== candidates.length) throw new Error("Malformed generated policy marker")
  const seen = new Set<string>()
  let active: string | null = null
  for (const match of found) {
    const [, kind, id] = match
    if (!(id in blocks)) throw new Error(`Unknown generated policy block: ${id}`)
    if (kind === "begin") {
      if (active !== null || seen.has(id)) throw new Error(`Duplicate or nested generated policy block: ${id}`)
      active = id
      seen.add(id)
    } else {
      if (active !== id) throw new Error(`Unmatched generated policy block: ${id}`)
      active = null
    }
  }
  if (active !== null || Object.keys(blocks).some(id => !seen.has(id))) throw new Error("Missing generated policy block marker")
  for (const [id, body] of Object.entries(blocks)) {
    if (body.includes("policy:begin") || body.includes("policy:end")) throw new Error("Generated content contains a marker")
    const start = yaml ? `# policy:begin ${id}` : `<!-- policy:begin ${id} -->`
    const end = yaml ? `# policy:end ${id}` : `<!-- policy:end ${id} -->`
    const from = text.indexOf(start) + start.length
    const to = text.indexOf(end, from)
    const notice = yaml ? `# Generated from ${SOURCE}; run make generate.` : id === "shared-rules" ? RULES_NOTICE : NOTICE
    text = text.slice(0, from) + (body.trim() ? `\n${notice}\n${body.trim()}\n` : "\n") + text.slice(to)
  }
  return text
}

function object(value: Json | undefined, name: string): JsonObject {
  if (!value || Array.isArray(value) || typeof value !== "object") throw new Error(`Expected object: ${name}`)
  return value
}

function policyTier(name: string): Tier {
  if (!isTier(name)) throw new Error(`Unknown native policy tier: ${name}`)
  return name
}

function openCodeTiers(policy: Policy): Tier[] {
  return Object.keys(policy.opencode.efforts).map(policyTier)
}

function profiles(policy: Policy) {
  return [
    ...Object.entries(policy.nativePi.goModels).map(([name, pin]) => {
      const tier = policyTier(name)
      return { name, tier, pin, allowed: policy.nativePi.delegation[tier] }
    }),
    ...Object.entries(policy.nativePi.openRouterModels).map(([key, pin]) => {
      const tier = policyTier(key)
      const name = (policy.nativePi.openRouterAgentNames as Readonly<Record<string, string>>)[tier]
      const allowed = (policy.nativePi.openRouterDelegation as Readonly<Record<string, readonly string[]>>)[tier]
      if (!name || !allowed) throw new Error(`Missing OpenRouter profile mapping: ${tier}`)
      return { name, tier, pin, allowed }
    }),
    ...Object.entries(policy.nativePi.tokenPassModels).map(([key, pin]) => {
      const tier = policyTier(key)
      const name = policy.nativePi.tokenPassAgentNames[tier]
      const allowed = policy.nativePi.tokenPassDelegation[tier]
      if (!name || !allowed) throw new Error(`Missing Token Pass profile mapping: ${tier}`)
      return { name, tier, pin, allowed }
    }),
  ]
}

function validateFx(policy: Policy): void {
  const fx = policy.fx
  if (!["openai-chat-completions", "openai-responses", "anthropic-messages"].includes(fx.protocol))
    throw new Error(`Invalid FX protocol: ${fx.protocol}`)
  if (!/^https:\/\/[^\s]+$/.test(fx.baseUrl) || /gateway|spark/i.test(fx.baseUrl))
    throw new Error(`Invalid FX connection URL: ${fx.baseUrl}`)
  if (!Number.isSafeInteger(fx.contextWindow) || fx.contextWindow < 1) throw new Error("Invalid FX context window")
  if (!Number.isSafeInteger(fx.maxOutputTokens) || fx.maxOutputTokens < 1 || fx.maxOutputTokens >= fx.contextWindow)
    throw new Error("Invalid FX max output tokens")
  if (typeof fx.supportsToolUse !== "boolean" || typeof fx.supportsVision !== "boolean")
    throw new Error("FX model capability flags must be boolean")
  if (!Array.isArray(fx.authCommand) || fx.authCommand.length === 0 || fx.authCommand.length > 16 ||
      fx.authCommand.some(argument => typeof argument !== "string" || argument.length === 0 || argument.length > 1024))
    throw new Error("Invalid FX auth command")
  code(fx.interactiveEffort)
  if (!Object.hasOwn(fx.reasoningEfforts, fx.interactiveEffort))
    throw new Error(`Missing FX reasoning effort: ${fx.interactiveEffort}`)
  for (const [effort, fields] of Object.entries(fx.reasoningEfforts)) {
    code(effort)
    if (!fields || typeof fields !== "object" || Array.isArray(fields))
      throw new Error(`Invalid FX reasoning effort fields: ${effort}`)
  }
  if (fx.openRouter.projected !== false || typeof fx.openRouter.reason !== "string" || !fx.openRouter.reason.trim())
    throw new Error("FX OpenRouter profiles must stay omitted with a recorded reason")
  if (!Array.isArray(fx.profileMcpServers) || new Set(fx.profileMcpServers).size !== fx.profileMcpServers.length ||
      fx.profileMcpServers.some(server => typeof server !== "string" || !server))
    throw new Error("Invalid FX profile MCP server list")
  const pins = Object.values(policy.nativePi.goModels)
  if (pins.length === 0) throw new Error("FX requires model pins")
  const provider = pins[0].providerID
  if (!/^[a-z][a-z0-9-]*$/.test(provider) || ["gateway", "codex", "grok", "google"].includes(provider) ||
      /gateway|spark/i.test(provider))
    throw new Error(`FX provider must be a configured connection: ${provider}`)
  for (const pin of pins) {
    if (pin.providerID !== provider) throw new Error(`FX profiles share one provider connection: ${pin.providerID}`)
    if (/gateway|spark/i.test(pin.id) || isBannedModel(pin.id, policy.bannedModels))
      throw new Error(`Prohibited FX model: ${pin.id}`)
    if (!Object.hasOwn(fx.reasoningEfforts, pin.variant))
      throw new Error(`Missing FX reasoning effort: ${pin.variant}`)
  }
  const validTools = new Set<string>(FX_TOOL_NAMES)
  for (const name of Object.keys(fx.profiles))
    if (!(policy.tiers as readonly string[]).includes(name))
      throw new Error(`FX profile has no configured tier: ${name}`)
  for (const tier of policy.tiers) {
    if (!policy.nativePi.goModels[tier]) throw new Error(`Missing FX model pin: ${tier}`)
    const profile = fx.profiles[tier]
    if (!profile) throw new Error(`Missing FX profile: ${tier}`)
    if (typeof profile.description !== "string" || !profile.description.trim())
      throw new Error(`Missing FX profile description: ${tier}`)
    if (!Array.isArray(profile.tools) || profile.tools.length === 0)
      throw new Error(`Missing FX profile tools: ${tier}`)
    if (new Set(profile.tools).size !== profile.tools.length)
      throw new Error(`Duplicate FX profile tool: ${tier}`)
    for (const tool of profile.tools) if (!validTools.has(tool)) throw new Error(`Unknown FX tool: ${tool}`)
    if (!profile.tools.includes("toolbox"))
      throw new Error(`FX profile must allow toolbox for skills: ${tier}`)
    if (tier === "scout" && profile.tools.some(tool => tool === "shell" || tool === "edit_file" || tool === "write_file"))
      throw new Error("FX scout profile must stay read-only")
  }
}

function fxSettings(policy: Policy): string {
  const fx = policy.fx
  const pins = Object.values(policy.nativePi.goModels)
  const main = policy.nativePi.goModels.worker
  return JSON.stringify({
    provider: main.providerID,
    providers: {
      [main.providerID]: fxConnection(main.id, fx, pins.map(pin => pin.id), pins),
    },
    models: { [main.providerID]: main.id },
    effort: fx.interactiveEffort,
    permission_mode: "auto",
    auto_upgrade: false,
    session_titles: false,
    context: true,
    experimental: { hooks: true },
  }, null, 2) + "\n"
}

function piModels(policy: Policy, source: string): string {
  const root = object(JSON.parse(source) as Json, "Pi models template")
  if (Object.keys(root).sort().join(",") !== "$schema,providers" || root.$schema !== PI_MODELS_SCHEMA)
    throw new Error("Invalid Pi models overlay: template must define only the Pi models schema and providers")
  const providers = object(root.providers, "Pi models providers")
  const providerIDs = Object.keys(providers)
  if (providerIDs.length !== Object.keys(PI_MODELS_PROVIDERS).length ||
      Object.keys(PI_MODELS_PROVIDERS).some(id => !providerIDs.includes(id)))
    throw new Error("Invalid Pi models overlay: provider set must match the pinned overlays")
  for (const [providerID, spec] of Object.entries(PI_MODELS_PROVIDERS)) {
    const provider = object(providers[providerID], `Pi models ${providerID} provider`)
    if (Object.keys(provider).join(",") !== "models")
      throw new Error("Invalid Pi models overlay: provider entry may only list models")
    if (!Array.isArray(provider.models) || provider.models.length !== spec.models.length)
      throw new Error("Invalid Pi models overlay: expected the pinned model entries")
    for (const [index, entry] of provider.models.entries()) {
      const expected = spec.models[index]!
      const model = object(entry, "Pi models model")
      const hasBaseUrl = "baseUrl" in expected
      const requiredFields = ["id", "name", "api", ...(hasBaseUrl ? ["baseUrl"] : []), "reasoning", "input", "cost", "contextWindow", "maxTokens", "thinkingLevelMap", ...(expected.compat ? ["compat"] : [])]
      const keys = Object.keys(model)
      if (keys.length !== requiredFields.length || requiredFields.some(key => !keys.includes(key)))
        throw new Error("Invalid Pi models overlay: model fields do not match the permitted schema")
      if (model.id !== expected.id) throw new Error(`Invalid Pi models overlay: unexpected model ${String(model.id)}`)
      code(expected.id)
      if (isBannedModel(expected.id, policy.bannedModels)) throw new Error(`Invalid Pi models overlay: prohibited model ${expected.id}`)
      if (typeof model.name !== "string" || !model.name.trim())
        throw new Error("Invalid Pi models overlay: model name is required")
      if (model.api !== expected.api) throw new Error(`Invalid Pi models overlay: model api must be ${expected.api}`)
      if (hasBaseUrl && model.baseUrl !== expected.baseUrl)
        throw new Error("Invalid Pi models overlay: model baseUrl must match the verified endpoint")
      if (!hasBaseUrl && "baseUrl" in model)
        throw new Error("Invalid Pi models overlay: model baseUrl must inherit the built-in provider endpoint")
      if (model.reasoning !== true) throw new Error("Invalid Pi models overlay: reasoning must be true")
      if (!Array.isArray(model.input) || model.input.length !== expected.input.length ||
          expected.input.some((value, i) => (model.input as unknown[])[i] !== value))
        throw new Error("Invalid Pi models overlay: model input must match the pinned modalities")
      const cost = object(model.cost, "Pi models cost")
      if (Object.keys(cost).length !== PI_MODELS_COST_FIELDS.length || PI_MODELS_COST_FIELDS.some(key => !(key in cost)))
        throw new Error("Invalid Pi models overlay: cost fields must be input, output, cacheRead and cacheWrite")
      for (const field of PI_MODELS_COST_FIELDS)
        if (typeof cost[field] !== "number" || !Number.isFinite(cost[field]) || cost[field] < 0 || cost[field] !== expected.cost[field])
          throw new Error(`Invalid Pi models overlay: invalid cost ${field}`)
      if (hasBaseUrl && (expected.cost.input <= 0 || expected.cost.output <= 0))
        throw new Error("Invalid Pi models overlay: paid model cost must be positive")
      if (model.contextWindow !== expected.contextWindow || model.maxTokens !== expected.maxTokens)
        throw new Error("Invalid Pi models overlay: invalid contextWindow or maxTokens")
      const thinking = object(model.thinkingLevelMap, "Pi models thinkingLevelMap")
      const levels = Object.keys(thinking)
      if (levels.length !== Object.keys(expected.thinking).length ||
          Object.keys(expected.thinking).some(level => !(level in thinking)) ||
          Object.entries(expected.thinking).some(([level, value]) => thinking[level] !== value))
        throw new Error("Invalid Pi models overlay: thinkingLevelMap must match the pinned levels")
      if (expected.compat) {
        const compat = object(model.compat, "Pi models compat")
        if (Object.keys(compat).length !== Object.keys(expected.compat).length ||
            Object.entries(expected.compat).some(([key, value]) => compat[key] !== value))
          throw new Error("Invalid Pi models overlay: compat must match the pinned values")
      }
    }
  }
  return JSON.stringify(root, null, 2) + "\n"
}

function fxProfile(policy: Policy, tier: Tier): string {
  const pin = policy.nativePi.goModels[tier]
  const profile = policy.fx.profiles[tier]
  if (!pin || !profile) throw new Error(`Missing FX profile: ${tier}`)
  return JSON.stringify({
    description: profile.description,
    model: pin.id,
    effort: pin.variant,
    tools: [...profile.tools],
    mcp_servers: [...policy.fx.profileMcpServers],
  }, null, 2) + "\n"
}

function validatePolicy(policy: Policy): ReturnType<typeof profiles> {
  if (new Set(policy.tiers).size !== policy.tiers.length) throw new Error("Duplicate policy tier")
  if (!Number.isSafeInteger(policy.nativePi.maxSubagentDepth) || policy.nativePi.maxSubagentDepth < 1)
    throw new Error("Invalid native Pi depth")
  const validateModel = (value: string) => {
    code(value)
    if (isBannedModel(value, policy.bannedModels))
      throw new Error(`Prohibited model in active policy: ${value}`)
  }
  for (const tier of policy.tiers) {
    code(tier)
    for (const route of policy.rootRoutes[tier]) {
      validateModel(route.model)
      code(route.effort)
      if (route.executor === "fx") { code(route.provider); code(route.runtimeVersion) }
    }
  }
  const nativeProfiles = profiles(policy)
  for (const profile of nativeProfiles) {
    code(profile.name)
    code(profile.pin.providerID)
    validateModel(profile.pin.id)
    code(profile.pin.variant)
    if (!profile.allowed || !policy.nativePi.tools[profile.tier]) throw new Error(`Missing native constraints: ${profile.name}`)
    for (const value of [...profile.allowed, ...policy.nativePi.tools[profile.tier]]) code(value)
  }
  const profileNames = new Set(nativeProfiles.map(profile => profile.name))
  for (const profile of nativeProfiles)
    if (profile.allowed.some(name => !profileNames.has(name))) throw new Error(`Unknown descendant in ${profile.name}`)
  const routing = policy.nativePi.openRouterRouting as { zdr?: unknown; data_collection?: unknown; require_parameters?: unknown; allow_fallbacks?: unknown; max_price?: { prompt?: unknown; completion?: unknown } }
  if (!routing || routing.zdr !== true || routing.data_collection !== "deny" || routing.require_parameters !== true ||
      routing.allow_fallbacks !== false || routing.max_price?.prompt !== "0.15" || routing.max_price?.completion !== "0.60")
    throw new Error("OpenRouter routing must stay strict ZDR with data_collection deny, require_parameters, no fallbacks and the pinned price caps")
  for (const value of policy.antigravityDirect.models) validateModel(value)
  validateModel(policy.antigravityDirect.main.model)
  validateModel(policy.antigravityDirect.interactive.model)
  validateModel(policy.antigravityDirect.god.model)
  if (new Set(Object.values(policy.antigravityDirect.tiers).map(pin => pin.name)).size !== Object.keys(policy.antigravityDirect.tiers).length)
    throw new Error("Duplicate Antigravity native agent name")
  for (const pin of Object.values(policy.antigravityDirect.tiers)) {
    code(pin.name); validateModel(pin.model); code(pin.effort)
    if (!["flash", "pro"].includes(pin.selector)) throw new Error("Invalid Antigravity CLI model selector")
  }
  code(policy.antigravityDirect.manualCarbon)
  for (const value of Object.values(policy.opencode.models)) validateModel(value)
  const openCodeTierNames = new Set<string>(openCodeTiers(policy))
  const openCodeFailoverAgents = new Set<string>()
  for (const [name, pin] of Object.entries(policy.opencode.failover)) {
    const tier = policyTier(name)
    if (!openCodeTierNames.has(tier)) throw new Error(`OpenCode failover has no configured tier: ${name}`)
    if (!/^[a-z][a-z0-9-]*$/.test(pin.agent)) throw new Error(`Invalid OpenCode failover agent name: ${pin.agent}`)
    if (openCodeTierNames.has(pin.agent)) throw new Error(`OpenCode failover agent collides with tier agent: ${pin.agent}`)
    if (openCodeFailoverAgents.has(pin.agent)) throw new Error(`Duplicate OpenCode failover agent name: ${pin.agent}`)
    openCodeFailoverAgents.add(pin.agent)
    validateModel(pin.model)
  }
  for (const [tier, pin] of Object.entries(policy.devinNative)) {
    if (pin.name !== `usr-${tier}`) throw new Error(`Invalid Devin native agent name: ${pin.name}`)
    validateModel(pin.model)
    code(pin.effort)
    if (pin.model !== `swe-2-1-${pin.effort}`) throw new Error(`Devin native ${tier} does not pin the matching SWE-2.1 variant`)
    if (pin.model !== DEVIN_FREE_MODEL) throw new Error(`Devin native ${tier} must use SWE-2.1 Max`)
  }
  const free = policy.harnesses["devin-free"]
  if (policy.devinSession.mode !== (free ? "free" : "fusion") ||
      policy.devinSession.model !== (free ? DEVIN_FREE_MODEL : DEVIN_FUSION_MODEL) ||
      policy.devinSession.subagentModel !== (free ? DEVIN_FREE_MODEL : null))
    throw new Error("Devin session policy disagrees with devin-free")
  for (const [tier, pin] of Object.entries(policy.copilotNative)) {
    if (pin.name !== `usr-${tier}`) throw new Error(`Invalid Copilot native agent name: ${pin.name}`)
    validateModel(pin.model.toLowerCase())
    if (pin.model.toLowerCase() === "auto") throw new Error("Copilot native agents cannot use Auto")
    code(pin.effort)
  }
  for (const value of Object.values(policy.nativeFallback.claudeModels)) validateModel(value)
  const claudeTiers = [...policy.nativeFallback.tiers, "expert", "god"]
  if (Object.keys(policy.claudeNative).length !== claudeTiers.length ||
      claudeTiers.some(tier => !Object.hasOwn(policy.claudeNative, tier)))
    throw new Error("Claude native pins must cover the fallback tiers, expert and god")
  if (typeof policy.claudeNative.expert.effort !== "string") throw new Error("Claude native expert pin requires an effort")
  if (typeof policy.claudeNative.god.effort !== "string") throw new Error("Claude native god pin requires an effort")
  for (const tier of policy.nativeFallback.tiers) {
    if (typeof policy.claudeNative[tier].effort !== "string") throw new Error(`Claude native ${tier} pin requires an effort`)
  }
  for (const pin of Object.values(policy.claudeNative)) { validateModel(pin.model); code(pin.effort) }
  if (Object.keys(policy.nativeFallback.codexModels).length !== policy.nativeFallback.tiers.length ||
      Object.keys(policy.nativeFallback.codexEfforts).length !== policy.nativeFallback.tiers.length)
    throw new Error("Codex native fallback must map every fallback tier")
  for (const value of Object.values(policy.nativeFallback.codexModels)) validateModel(value)
  for (const value of Object.values(policy.nativeFallback.codexEfforts)) code(value)
  const codexTiers = [...policy.nativeFallback.tiers, "expert", "god"]
  if (Object.keys(policy.codexNative).length !== codexTiers.length ||
      codexTiers.some(tier => !Object.hasOwn(policy.codexNative, tier)))
    throw new Error("Codex native pins must cover the fallback tiers, expert and god")
  for (const pin of Object.values(policy.codexNative)) { validateModel(pin.model); code(pin.effort) }
  for (const tier of policy.nativeFallback.tiers) {
    const pin = policy.codexNative[tier]
    if (pin.model !== policy.nativeFallback.codexModels[tier] || pin.effort !== policy.nativeFallback.codexEfforts[tier])
      throw new Error(`Codex native and fallback pins disagree for ${tier}`)
  }
  validateFx(policy)
  return nativeProfiles
}

function validateCapabilities(policy: Policy): void {
  const ids = new Set<string>()
  for (const capability of policy.capabilities) {
    if (ids.has(capability.id)) throw new Error(`Duplicate capability: ${capability.id}`)
    ids.add(capability.id)
    code(capability.label)
    if (!capability.detail.trim()) throw new Error(`Missing capability detail: ${capability.id}`)
    for (const id of HARNESS_IDS) {
      if (!Object.hasOwn(capability.status, id)) throw new Error(`Capability ${capability.id} has no status for ${id}`)
      if (!CAPABILITY_STATUSES.some(status => status === capability.status[id]))
        throw new Error(`Capability ${capability.id} has an invalid status for ${id}`)
      if (capability.status[id] === "verified") {
        const check = capability.evidence[id]
        if (!check) throw new Error(`Capability ${capability.id} is verified on ${id} without a named check`)
      }
    }
    for (const id of Object.keys(capability.evidence)) {
      if (!HARNESS_IDS.some(harness => harness === id)) throw new Error(`Capability ${capability.id} names an unknown harness: ${id}`)
    }
  }
}

function destination(root: string, path: string): string {
  const full = resolve(root, path)
  const base = realpathSync(root)
  let ancestor = dirname(full)
  while (true) {
    try {
      const parent = realpathSync(ancestor)
      if (parent !== base && !parent.startsWith(base + "/")) throw new Error(`Generated destination escapes repository: ${path}`)
      break
    } catch (error) {
      if (error instanceof Error && "code" in error && error.code === "ENOENT") {
        const next = dirname(ancestor)
        if (next === ancestor) throw error
        ancestor = next
        continue
      }
      throw error
    }
  }
  try {
    if (lstatSync(full).isSymbolicLink()) throw new Error(`Generated destination is a symlink: ${path}`)
  } catch (error) {
    if (!(error instanceof Error && "code" in error && error.code === "ENOENT")) throw error
  }
  return full
}

/** Render projections; `sources` substitutes authored input text not yet written to `root`. */
export function renderOutputs(root: string, policy: Policy = POLICY, sources: ReadonlyMap<string, string> = new Map()): Output[] {
  const nativeProfiles = validatePolicy(policy)
  validateCapabilities(policy)
  const outputs: Output[] = []
  const inputs = new Map<string, string>()
  function read(path: string): string {
    if (!inputs.has(path)) inputs.set(path, sources.get(path) ?? readFileSync(destination(root, path), "utf8"))
    return inputs.get(path)!
  }
  function optionalRead(path: string): string | null {
    try { return read(path) } catch (error) {
      if (error instanceof Error && "code" in error && error.code === "ENOENT") return null
      throw error
    }
  }
  function emit(path: string, content: string, previous: string | null): void {
    if (outputs.some(output => output.path === path)) throw new Error(`Duplicate generated destination: ${path}`)
    outputs.push({ path, content, previous })
  }
  function document(path: string, blocks: Blocks, format: "markdown" | "yaml" = "markdown"): void {
    const previous = read(path)
    emit(path, replaceBlocks(previous, blocks, format === "yaml"), previous)
  }
  function project(path: string, source: string, blocks: Blocks): void {
    emit(path, replaceBlocks(read(source), blocks), read(path))
  }
  function nativeAgent(path: string, fields: readonly string[], tier: string): void {
    const previous = read(path)
    const frontmatter = replaceBlocks(previous, { "native-agent": fields.join("\n") }, true)
    emit(path, tier === "scout" ? frontmatter : replaceBlocks(frontmatter, { "lane-guard": NATIVE_LANE_GUARD }), previous)
  }
  function json(path: string, project: (data: JsonObject) => void, source = path): void {
    const previous = read(path)
    const value = object(JSON.parse(source === path ? previous : read(source)) as Json, source)
    project(value)
    emit(path, JSON.stringify(value, null, 2) + "\n", previous)
  }
  for (const path of TEMPLATE_PATHS) {
    const content = read(path)
    emit(path, content, content)
  }
  let previousPolicy: string | null = null
  try { previousPolicy = read(JSON_PATH) } catch (error) {
    if (!(error instanceof Error && "code" in error && error.code === "ENOENT")) throw error
  }
  if (previousPolicy !== null) {
    const previous = object(JSON.parse(previousPolicy) as Json, "previous policy snapshot")
    if (previous.schema_version !== 1) throw new Error("Unsupported previous policy snapshot schema")
    const native = object(previous.nativePi, "previous nativePi")
    const oldNames = [...Object.keys(object(native.goModels, "previous goModels")),
      ...Object.values(object(native.agentNames ?? {}, "previous agentNames")),
      ...Object.values(object(native.devinAgentNames ?? {}, "previous devinAgentNames")),
      ...Object.values(object(native.openRouterAgentNames ?? {}, "previous openRouterAgentNames")),
      ...Object.values(object(native.tokenPassAgentNames ?? {}, "previous tokenPassAgentNames"))]
    const previousFx = previous.fx === undefined ? null : object(previous.fx, "previous fx")
    const oldFxNames = previousFx === null ? [] : Object.keys(object(previousFx.profiles, "previous FX profiles"))
    if (oldFxNames.some(name => !/^[a-z][a-z0-9-]*$/.test(name)))
      throw new Error("Invalid previous policy profile membership")
    const previousOpenCode = object(previous.opencode, "previous opencode")
    const oldOpenCode = Object.keys(object(previousOpenCode.efforts, "previous OpenCode efforts"))
    const oldOpenCodeFailover = Object.values(object(previousOpenCode.failover ?? {}, "previous OpenCode failover"))
      .map(pin => {
        const agent = object(pin, "previous OpenCode failover pin").agent
        if (typeof agent !== "string" || !/^[a-z][a-z0-9-]*$/.test(agent))
          throw new Error("Invalid previous policy profile membership")
        return agent
      })
    if (oldNames.some(name => typeof name !== "string" || !/^[a-z][a-z0-9-]*$/.test(name)) ||
        oldOpenCode.some(name => !/^[a-z][a-z0-9-]*$/.test(name)))
      throw new Error("Invalid previous policy profile membership")
    const names = new Set(nativeProfiles.map(profile => profile.name))
    const settings = object(JSON.parse(read(`${PROFILE}/settings.json`)) as Json, "Pi settings")
    const sub = object(settings.subagents, "Pi subagents")
    const overrides = object(sub.agentOverrides, "Pi overrides")
    const scopes = object(object(sub.modelScope, "Pi modelScope").agents, "Pi modelScope agents")
    for (const name of oldNames) {
      if (typeof name !== "string" || names.has(name)) continue
      const path = `${PROFILE}/agents/${name}.md`
      let present = name in overrides || name in scopes
      try { read(path); present = true } catch (error) {
        if (!(error instanceof Error && "code" in error && error.code === "ENOENT")) throw error
      }
      if (present) throw new Error(`Retired native profile ${name}: explicitly remove ${path} and its Pi agentOverrides/modelScope entries, then regenerate`)
    }
    const open = object(JSON.parse(read("dotfiles/base/.config/opencode/opencode.json")) as Json, "OpenCode settings")
    const agents = object(open.agents, "OpenCode agents")
    const current = new Set<string>(openCodeTiers(policy))
    for (const name of oldOpenCode)
      if (!current.has(name) && name in agents)
        throw new Error(`Retired OpenCode tier ${name}: explicitly remove its managed agents entry, then regenerate`)
    const currentFailover = new Set<string>(Object.values(policy.opencode.failover).map(pin => pin.agent))
    for (const name of oldOpenCodeFailover)
      if (!currentFailover.has(name) && name in agents)
        throw new Error(`Retired OpenCode failover agent ${name}: explicitly remove its managed agents entry, then regenerate`)
    const currentFx = new Set<string>(policy.tiers)
    for (const name of oldFxNames) {
      if (currentFx.has(name)) continue
      const path = `${FX_PROFILE}/${name}/profile.json`
      let present = false
      try { read(path); present = true } catch (error) {
        if (!(error instanceof Error && "code" in error && error.code === "ENOENT")) throw error
      }
      if (present) throw new Error(`Retired FX native profile ${name}: explicitly remove ${path}, then regenerate`)
    }
  }
  const table = routingTable(policy)
  const direct = directModels(policy)
  document("dotfiles/base/.agents/skills/orchestrate/SKILL.md", {
    "devin-entry": devinEntry(policy),
    "routing-intro": routingIntro(policy),
    "go-boundary": goBoundary(policy),
    "expert-guidance": expertGuidance(policy),
    "coordinator-lanes": coordinatorLanesSummary(policy),
    "devin-review": devinReview(policy),
    "nesting": nesting(policy),
    "pin-check": (bridgeSwitchEnabled(policy.harnesses) ? PIN_CHECK : "Use the native tier mappings in [references/pins.md](references/pins.md). Bridge model-check and worker tools are disabled.") + "\n\n" + CHILD_CEILING,
    "native-scope": bridgeSwitchEnabled(policy.harnesses) ? NATIVE_SCOPE : NATIVE_SCOPE_WITHOUT_BRIDGE,
    "bridge": bridgeSwitchEnabled(policy.harnesses) ? BRIDGE_PROCEDURE + "\n\n" + BRIDGE_FALLBACK : "",
  })
  document("dotfiles/base/.agents/skills/orchestrate/references/pins.md", {
    "native-parents": [...NATIVE_PARENTS.map(id => NATIVE_DESCRIPTIONS[id](policy)), nativeFallback(policy), codexNative(policy)].filter(Boolean).join("\n\n"),
    "coordinator-lanes": coordinatorLanesReference(policy),
  })
  document("dotfiles/base/.codex/config.toml", {
    "bridge-mcp": bridgeSwitchEnabled(policy.harnesses) && enabled(policy, "codex") ? '[mcp_servers.subagent-bridge]\ncommand = "subagent-bridge"\nargs = ["mcp"]' : "",
  }, "yaml")
  for (const [parent, path] of Object.entries(NORMAL_CONTRACTS) as [HarnessId, string | null][]) {
    if (path === null) continue
    const blocks = {
      delegation: delegation(policy, false, parent) + (parent === "antigravity" && direct ? "\n- " + direct : ""),
      "routing-advice": parent === "devin" ? "" : ROUTING_ADVICE,
      "shared-rules": SHARED_RULES,
    }
    if (parent === "antigravity") {
      const guidance = enabled(policy, parent) ? "\n" + ANTIGRAVITY_GUIDANCE : ""
      project(path, LEAN_SOURCE, {
        delegation: delegation(policy, false, parent) + "\n" + ROUTING_ADVICE + guidance + (direct ? "\n- " + direct : ""),
        "shared-rules": SHARED_RULES,
      })
    } else project(path, NORMAL_SOURCE, blocks)
  }
  for (const [parent, path] of Object.entries(LEAN_CONTRACTS) as [HarnessId, string][])
    project(path, LEAN_SOURCE, { delegation: delegation(policy, true, parent), "shared-rules": SHARED_RULES })
  document("tools/subagent-bridge/README.md", {
    "routing-summary": summary(policy) + "\n\n" + table,
    "pi-nesting": piProviderEnabled("opencode-go", policy.harnesses) ? ["| Pi parent | Allowed nested child |", "| --- | --- |", ...Object.keys(policy.nativePi.goModels).map(policyTier).map(tier =>
      `| ${tier}${tier === "expert" ? " (native Pi)" : ""} | ${policy.nativePi.delegation[tier].join(", ")} |`)].join("\n") : "",
  })
  document("dotfiles/base/.agents/skills/resume-session/SKILL.md", { "resume-commands": resumeCommands(policy.harnesses) })
  document("dotfiles/base/.agents/skills/resume-session/references/locate.md", {
    "resume-locations": resumeLocations(), "resume-details": resumeDetails(),
  })
  document("docs/pi.md", { "routing-summary": summary(policy) })
  document("docs/agent-setup.md", {
    "routing-summary": summary(policy),
    "capability-definitions": capabilityDefinitions(),
    "capability-matrix": capabilityTable(policy.harnesses),
    "capability-evidence": capabilityEvidenceTable(),
  })
  for (const [tier, pin] of Object.entries(policy.antigravityDirect.tiers)) {
    const fields = [`model: ${pin.selector}`, "subagent: true", "mainAgent: false"]
    nativeAgent(`dotfiles/base/.gemini/config/agents/${pin.name}.md`, fields, tier)
  }
  for (const [tier, pin] of Object.entries(policy.copilotNative)) {
    const fields = [`model: ${pin.model}`, `reasoning-effort: ${pin.effort}`, "model-policy: required"]
    nativeAgent(`dotfiles/base/.copilot/agents/${pin.name}.agent.md`, fields, tier)
  }
  for (const [tier, pin] of Object.entries(policy.devinNative)) {
    nativeAgent(`dotfiles/base/.config/devin/agents/${pin.name}.md`, [`model: ${pin.model}`], tier)
  }
  json("dotfiles/base/.config/devin/config.json", settings => {
    const agent = object(settings.agent, "Devin agent")
    agent.model = policy.devinSession.model
    agent.pinned_models = policy.devinSession.mode === "free" ? [policy.devinSession.model] : []
    if (policy.devinSession.subagentModel === null) delete agent.subagent_model
    else agent.subagent_model = policy.devinSession.subagentModel
    settings.subagents_enabled = true
  })
  const activeProfiles = nativeProfiles.filter(profile => piProviderEnabled(profile.pin.providerID, policy.harnesses))
  const activeNames = new Set(activeProfiles.map(profile => profile.name))
  for (const profile of nativeProfiles) {
    const frontmatter = [
      `model: ${profile.pin.providerID}/${profile.pin.id}`, `thinking: ${profile.pin.variant}`, "tools:",
      ...policy.nativePi.tools[profile.tier].map(tool => `  - ${tool}`),
      "allowNestedSubagents: true", `maxSubagentDepth: ${policy.nativePi.maxSubagentDepth}`, `timeoutMs: ${PI_RUN_DEADLINE_MS}`,
      profile.allowed.some(name => activeNames.has(name)) ? "allowedAgents:" : "allowedAgents: []",
      ...profile.allowed.filter(name => activeNames.has(name)).map(name => `  - ${name}`),
    ].join("\n")
    document(`${PROFILE}/agents/${profile.name}.md`, { "native-profile": frontmatter }, "yaml")
  }
  json(`${PROFILE}/settings.json`, settings => {
    const sub = object(settings.subagents, "subagents")
    const overrides = object(sub.agentOverrides, "subagents.agentOverrides")
    const scope = object(sub.modelScope, "subagents.modelScope")
    const agents = object(scope.agents, "subagents.modelScope.agents")
    scope.enforce = true
    scope.strict = true
    scope.allow = policy.nativePi.modelAllowlist.filter(pin => piProviderEnabled(pin.split("/")[0], policy.harnesses))
    for (const profile of nativeProfiles) {
      if (!activeNames.has(profile.name)) {
        delete overrides[profile.name]
        delete agents[profile.name]
        continue
      }
      const pin = `${profile.pin.providerID}/${profile.pin.id}`
      const override = object(overrides[profile.name] ??= {}, `agentOverrides.${profile.name}`)
      override.model = pin
      override.thinking = profile.pin.variant
      object(agents[profile.name] ??= {}, `modelScope.agents.${profile.name}`).allow = [pin]
    }
  }, PI_SETTINGS_SOURCE)
  emit(`${PROFILE}/models.json`, piModels(policy, read(PI_MODELS_SOURCE)), optionalRead(`${PROFILE}/models.json`))
  json(`${PROFILE}/extensions/subagent/config.json`, settings => { settings.maxSubagentDepth = policy.nativePi.maxSubagentDepth })
  json("dotfiles/base/.config/opencode/opencode.json", settings => {
    const agents = object(settings.agents, "OpenCode agents")
    for (const tier of openCodeTiers(policy))
      object(agents[tier], `OpenCode agents.${tier}`).model = `${policy.opencode.models[tier]}#${policy.opencode.efforts[tier]}`
    for (const [name, fallback] of Object.entries(policy.opencode.failover)) {
      const tier = policyTier(name)
      const inherited = JSON.parse(JSON.stringify(object(agents[tier], `OpenCode agents.${tier}`))) as JsonObject
      inherited.description = `Paid fallback for the ${tier} tier after the free model's usage limit; same brief, tier and effort`
      inherited.model = `${fallback.model}#${policy.opencode.efforts[tier]}`
      agents[fallback.agent] = inherited
    }
  })
  emit(FX_SETTINGS_PATH, fxSettings(policy), optionalRead(FX_SETTINGS_PATH))
  for (const name of policy.tiers) {
    const tier = policyTier(name)
    const path = `${FX_PROFILE}/${tier}/profile.json`
    emit(path, fxProfile(policy, tier), optionalRead(path))
  }
  emit(JSON_PATH, JSON.stringify(policy, null, 2) + "\n", previousPolicy)
  return outputs.sort((a, b) => a.path < b.path ? -1 : a.path > b.path ? 1 : 0)
}

export function writeOutputs(root: string, outputs: readonly Output[]): string[] {
  const changed = outputs.filter(output => output.content !== output.previous)
  for (const output of outputs) {
    let actual: string | null = null
    try {
      const full = destination(root, output.path)
      actual = readFileSync(full, "utf8")
    } catch (error) {
      if (!(error instanceof Error && "code" in error && error.code === "ENOENT")) throw error
    }
    if (actual !== output.previous) throw new Error(`Generated input changed while rendering: ${output.path}`)
  }
  const staged: { path: string; destination: string }[] = []
  try {
    for (const output of changed) {
      const lexicalRoot = resolve(root)
      const full = resolve(lexicalRoot, output.path)
      if (full === lexicalRoot || !full.startsWith(lexicalRoot + "/")) throw new Error(`Generated destination escapes repository: ${output.path}`)
      mkdirSync(dirname(full), { recursive: true })
      const target = destination(root, output.path)
      const path = target + ".policy-tmp"
      writeFileSync(path, output.content, { flag: "wx", mode: 0o644 })
      staged.push({ path, destination: target })
    }
    for (const file of staged) renameSync(file.path, file.destination)
  } finally {
    for (const file of staged) {
      try { unlinkSync(file.path) } catch (error) {
        if (!(error instanceof Error && "code" in error && error.code === "ENOENT")) throw error
      }
    }
  }
  return changed.map(output => output.path)
}

export function main(args: readonly string[], root = ROOT): number {
  if (args.length > 1 || (args.length === 1 && !["--check", "--json"].includes(args[0])))
    throw new Error("usage: node tools/policy/generate.ts [--check|--json]")
  if (args[0] === "--json") {
    process.stdout.write(JSON.stringify(POLICY, null, 2) + "\n")
    return 0
  }
  if (args[0] !== "--check") {
    // Write mode is where policy edits become real: refuse to regenerate while
    // another live session holds the checkout-wide policy claim. Check mode is
    // read-only and never blocked.
    const gate = gateGenerate(root)
    if (!gate.proceed) {
      process.stderr.write(gate.message + "\n")
      return 1
    }
    for (const notice of gate.notices) process.stderr.write(`policy generation: ${notice}\n`)
  }
  const outputs = renderOutputs(root)
  const changed = outputs.filter(output => output.content !== output.previous)
  if (args[0] === "--check") {
    for (const output of changed) process.stderr.write(`Stale policy output: ${output.path}; run make generate\n`)
    return changed.length ? 1 : 0
  }
  for (const path of writeOutputs(root, outputs)) process.stdout.write(path + "\n")
  return 0
}

if (process.argv[1] && import.meta.url === pathToFileURL(resolve(process.argv[1])).href) {
  try { process.exitCode = main(process.argv.slice(2)) }
  catch (error) {
    process.stderr.write(`policy generation: ${error instanceof Error ? error.message : String(error)}\n`)
    process.exitCode = 1
  }
}
