import type { Tier } from "./tier-policy.ts"

const ATTEMPT_LIMITS = [1, 2] as const
type AttemptLimit = (typeof ATTEMPT_LIMITS)[number]
const PATH_LIMIT = 512
const STOP_LIMIT = 2000
const STOP_ITEMS = 20

/** The public scope contract and its decoder share the same limits and field set. */
export const SCOPE_SCHEMA = {
  type: "object",
  properties: {
    base_revision: { type: "string", pattern: "^[a-f0-9]{40}$" },
    writable_paths: { type: "array", maxItems: 20, uniqueItems: true,
      items: { type: "string", minLength: 1, maxLength: PATH_LIMIT },
      description: "Exact files or directory prefixes ending in /; empty only for scout" },
    acceptance_proof: { type: "string", minLength: 1, maxLength: 2000, pattern: "\\S" },
    attempt_limit: { type: "integer", enum: ATTEMPT_LIMITS },
    stop_on: { anyOf: [
      { type: "string", minLength: 1, maxLength: STOP_LIMIT, pattern: "\\S" },
      { type: "array", minItems: 1, maxItems: STOP_ITEMS, items: { type: "string", minLength: 1, maxLength: STOP_LIMIT, pattern: "\\S" } },
    ], description: "Stop conditions: one string, or a list of at most " + STOP_ITEMS + " that is joined with \"; \" and at most " + STOP_LIMIT + " characters in total" },
  },
  required: ["base_revision", "writable_paths", "acceptance_proof", "attempt_limit", "stop_on"],
  additionalProperties: false,
} as const

const PROPERTIES = SCOPE_SCHEMA.properties
const REVISION_LENGTH = Number(PROPERTIES.base_revision.pattern.match(/\{(\d+)\}/)?.[1] ?? 40)
const MAX_WRITABLE_PATHS = PROPERTIES.writable_paths.maxItems
const MAX_PATH_LENGTH = PROPERTIES.writable_paths.items.maxLength
const MAX_PROOF_LENGTH = PROPERTIES.acceptance_proof.maxLength
const ATTEMPT_LIMIT_EXPECTATION = ATTEMPT_LIMITS.join(" or ")

const SPECS = {
  base_revision: {
    expectation: REVISION_LENGTH + " hex characters: one string of exactly " + REVISION_LENGTH + " lowercase hex digits (0-9, a-f)",
    example: "0123456789abcdef0123456789abcdef01234567".slice(0, REVISION_LENGTH).padEnd(REVISION_LENGTH, "0"),
  },
  writable_paths: {
    expectation: "an array of unique relative path strings, at most " + MAX_WRITABLE_PATHS + " items, each a non-empty string of at most " + MAX_PATH_LENGTH + " characters with no leading /, no *, ?, [, ] or \\ characters, and no . / .. / .git / .work segments",
    example: ["src/"],
  },
  acceptance_proof: {
    expectation: "one non-empty string of at most " + MAX_PROOF_LENGTH + " characters",
    example: "cd tools/subagent-bridge && npm test exits 0",
  },
  attempt_limit: {
    expectation: "the integer " + ATTEMPT_LIMIT_EXPECTATION,
    example: ATTEMPT_LIMITS[0],
  },
  stop_on: {
    expectation: "one non-empty string, or a list of at most " + STOP_ITEMS + " non-empty strings, of at most " + STOP_LIMIT + " characters in total",
    example: "Stop on: ambiguity; new dependency; ...",
  },
} as const

type ScopeField = keyof typeof SPECS

function requirement(field: ScopeField): string {
  return field + " must be " + SPECS[field].expectation + ", such as " + JSON.stringify(SPECS[field].example)
}

function got(value: unknown): string {
  if (value === null) return "null"
  if (Array.isArray(value)) return "array"
  if (typeof value === "string") return "string"
  return typeof value
}

function fieldError(field: ScopeField, detail?: string, value?: unknown): string {
  return requirement(field) + (value === undefined ? "" : " (got " + got(value) + ")") + (detail ? "; " + detail : "")
}

function scopeExample(): string {
  return JSON.stringify({
    base_revision: SPECS.base_revision.example,
    writable_paths: SPECS.writable_paths.example,
    acceptance_proof: SPECS.acceptance_proof.example,
    attempt_limit: SPECS.attempt_limit.example,
    stop_on: SPECS.stop_on.example,
  })
}

/** Encodes a value for the bridge's XSH programs, whose JSON reader refuses a lone surrogate, such as a text cut in the middle of an emoji. */
export function jsonText(value: unknown): string {
  return JSON.stringify(value, (_key, member: unknown) => typeof member === "string" ? member.toWellFormed() : member)
}

export function isRecord(value: unknown): value is Record<string, unknown> {
  return value !== null && typeof value === "object" && !Array.isArray(value)
}
export function requiredText(value: unknown, name: string, max = 2000): string {
  if (typeof value !== "string" || !value.trim() || value.length > max) throw new Error("Invalid " + name)
  return value
}
function isAttemptLimit(value: unknown): value is AttemptLimit {
  return ATTEMPT_LIMITS.some(limit => value === limit)
}
function stopText(value: unknown): string | null {
  const items = Array.isArray(value) ? value : [value]
  if (!isStringList(items) || !items.length || items.length > STOP_ITEMS || items.some(item => !item.trim())) return null
  const text = items.join("; ")
  return text.length > STOP_LIMIT ? null : text
}
function isStringList(value: unknown): value is string[] {
  return Array.isArray(value) && value.every(item => typeof item === "string")
}

export function parseScope(value: unknown, tier: Tier, expectedRevision?: string) {
  if (!isRecord(value)) throw new Error("scope must be an object with fields " + SCOPE_SCHEMA.required.join(", ") + ", such as " + scopeExample())
  const fields = SCOPE_SCHEMA.properties
  for (const key of SCOPE_SCHEMA.required) {
    if (!Object.hasOwn(value, key)) throw new Error("Missing scope field: " + key + "; " + requirement(key as ScopeField))
  }
  for (const key of Object.keys(value)) {
    if (!Object.hasOwn(fields, key))
      throw new Error("Unknown scope field: " + key + "; allowed fields are " + SCOPE_SCHEMA.required.join(", ") + ", such as " + scopeExample())
  }
  if (typeof value.base_revision !== "string" || !new RegExp(fields.base_revision.pattern).test(value.base_revision))
    throw new Error(fieldError("base_revision", undefined, value.base_revision))
  const base_revision = value.base_revision
  if (expectedRevision !== undefined && base_revision !== expectedRevision)
    throw new Error(fieldError("base_revision", "differs from HEAD " + expectedRevision))
  if (!isStringList(value.writable_paths) || value.writable_paths.length > fields.writable_paths.maxItems)
    throw new Error(fieldError("writable_paths", "must name at most " + fields.writable_paths.maxItems + " exact files or directories", value.writable_paths))
  const writable_paths = [...value.writable_paths]
  if (tier === "scout" ? writable_paths.length > 0 : writable_paths.length === 0)
    throw new Error(tier === "scout"
      ? "writable_paths: scouts are read-only and writable_paths must be an empty array [] (type: array, limit: 0 items), such as []"
      : "writable_paths: writers need specific writable_paths; " + requirement("writable_paths") + " and the array must be non-empty")
  for (const path of writable_paths) {
    const segments = (path.endsWith("/") ? path.slice(0, -1) : path).split("/")
    if (path.startsWith("/") || path.length > fields.writable_paths.items.maxLength || path.includes("\\") || /[*?[\]\u0000]/.test(path) ||
        segments.some(segment => !segment || segment === "." || segment === ".." || segment === ".git" || segment === ".work"))
      throw new Error("Invalid writable path: " + JSON.stringify(path) + "; " + requirement("writable_paths"))
  }
  if (new Set(writable_paths).size !== writable_paths.length)
    throw new Error("Duplicate writable_paths; " + requirement("writable_paths"))
  if (typeof value.acceptance_proof !== "string" || !value.acceptance_proof.trim() || value.acceptance_proof.length > fields.acceptance_proof.maxLength)
    throw new Error(fieldError("acceptance_proof", undefined, value.acceptance_proof))
  const acceptance_proof = value.acceptance_proof
  const stop_on = stopText(value.stop_on)
  if (stop_on === null) throw new Error(fieldError("stop_on", undefined, value.stop_on))
  if (!isAttemptLimit(value.attempt_limit)) throw new Error(fieldError("attempt_limit", undefined, value.attempt_limit))
  return { base_revision, writable_paths, acceptance_proof, attempt_limit: value.attempt_limit, stop_on }
}
export type Scope = ReturnType<typeof parseScope>
