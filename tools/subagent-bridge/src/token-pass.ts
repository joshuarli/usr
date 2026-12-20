import { execFileSync } from "node:child_process"
import { TOKEN_PASS_PROVIDER_ID } from "./tier-policy.ts"

const SECRET = "VERCEL_TOKEN_PASS_API_KEY"
const FAILURE_TTL_MS = 60_000
let unavailableUntil = 0

export const TOKEN_PASS_MISSING_KEY =
  "Token Pass credentials unavailable: set the restricted VERCEL_TOKEN_PASS_API_KEY in vault or the environment"

function validKey(value: unknown): value is string {
  return typeof value === "string" && value.length > 0 && value.length < 4096 && !/\s/.test(value)
}

/** Only a dedicated, owner-provisioned Token Pass key authorizes this route.
 * An arbitrary AI_GATEWAY_API_KEY or saved Gateway login is not sufficient. */
export function ensureTokenPassApiKey(env: NodeJS.ProcessEnv = process.env): string | null {
  let key = env[SECRET]
  if (!validKey(key)) {
    if (Date.now() < unavailableUntil) return null
    try {
      key = execFileSync("vault", ["get", SECRET], {
        encoding: "utf8", timeout: 2000, maxBuffer: 4096, stdio: ["ignore", "pipe", "ignore"],
      }).trim()
    } catch { /* fail closed */ }
    if (!validKey(key)) {
      unavailableUntil = Date.now() + FAILURE_TTL_MS
      return null
    }
  }
  env[SECRET] = key
  env.AI_GATEWAY_API_KEY = key
  return key
}

/** Saved Pi credentials can override the environment. Refuse conflicting
 * credentials and non-native endpoints instead of risking metered inference. */
export async function tokenPassAuthMatches(
  runtime: { getAuth(provider: string): Promise<unknown> },
  model: { readonly baseUrl: string }, key: string,
): Promise<boolean> {
  try {
    const url = new URL(model.baseUrl)
    if (url.origin !== "https://ai-gateway.vercel.sh" || url.username || url.password) return false
    const resolution = await runtime.getAuth(TOKEN_PASS_PROVIDER_ID)
    if (!resolution || typeof resolution !== "object" || !("auth" in resolution)) return false
    const auth = resolution.auth
    return !!auth && typeof auth === "object" && "apiKey" in auth && auth.apiKey === key
  } catch { return false }
}
