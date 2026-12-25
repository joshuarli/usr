import { bridgeDelegationEnabled } from "./harnesses.ts"
import { NATIVE_FALLBACK } from "./policy.ts"
import { isRecord } from "./scope.ts"
import type { BridgeTier } from "./tier-policy.ts"

const GUARDED_MODEL = "sonnet"
const GUARDED_TIERS = (["mechanic", "worker"] as const).filter(tier => NATIVE_FALLBACK.claudeModels[tier] === GUARDED_MODEL)

const REASON = "Native " + GUARDED_MODEL + " subagents are the fallback for " + GUARDED_TIERS.join(" and ") +
  " lanes, and subagent-bridge has an available route. Start the lane with worker_start instead. Native " + GUARDED_MODEL +
  " is allowed once worker_model_check shows no available route, or in a session started with USR_DELEGATION=native. " +
  "If the owner asked for native subagents here, report this block instead of changing the model."

const CHECK_DEADLINE_MS = 10_000
const UNFINISHED = "The check for an available subagent-bridge route did not finish, so native " + GUARDED_MODEL +
  " stays blocked. Run worker_model_check to see what stalls and try again, or use a session started with USR_DELEGATION=native. " +
  "If the owner asked for native subagents here, report this block instead of changing the model."

function hasAvailableRoute(report: unknown): boolean {
  return isRecord(report) && Object.values(report).some(lane => isRecord(lane) && lane.available === true)
}

/** The reason to deny a Claude Code `Agent` call, or null to allow it. An unreadable bridge state rejects, and the caller allows the call. A check that is still running at the deadline denies, and its signal aborts. */
export async function nativeSonnetDenial(event: unknown, modelCheck: (cwd: string, tier: BridgeTier, signal: AbortSignal) => Promise<unknown>,
  deadlineMs = CHECK_DEADLINE_MS): Promise<string | null> {
  if (!isRecord(event) || event.tool_name !== "Agent" || !isRecord(event.tool_input) || typeof event.cwd !== "string") return null
  const { model } = event.tool_input
  if (typeof model !== "string" || !model.includes(GUARDED_MODEL) || !bridgeDelegationEnabled()) return null
  const cwd = event.cwd
  const checks = new AbortController()
  let deadline: NodeJS.Timeout | undefined
  try {
    const reports = await Promise.race([
      Promise.all(GUARDED_TIERS.map(tier => modelCheck(cwd, tier, checks.signal))),
      new Promise<null>(resolve => { deadline = setTimeout(() => resolve(null), deadlineMs) }),
    ])
    if (reports === null) return UNFINISHED
    return reports.length > 0 && reports.every(hasAvailableRoute) ? REASON : null
  } finally {
    clearTimeout(deadline)
    checks.abort()
  }
}
