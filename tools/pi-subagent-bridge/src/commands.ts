import { ROOT_PLANS, routesOf, selectableRoutes } from "./policy.ts"
import { BRIDGE_TIERS, isBridgeTier, type BridgeTier } from "./tier-policy.ts"
import { SCOPE_SCHEMA, isRecord, parseScope, requiredText, type Scope } from "./scope.ts"

export type Command =
  | { readonly name: "model_check"; readonly cwd: string; readonly tier: BridgeTier }
  | { readonly name: "start"; readonly cwd: string; readonly title: string; readonly tier: BridgeTier; readonly scope: Scope; readonly brief: string; readonly model?: string }
  | { readonly name: "status"; readonly cwd: string; readonly session_id: string }
  | { readonly name: "resume"; readonly cwd: string; readonly session_id: string; readonly feedback: string; readonly extension?: { extend_attempts: number; extension_reason: string } }
  | { readonly name: "steer"; readonly cwd: string; readonly session_id: string; readonly note: string }
  | { readonly name: "reply"; readonly cwd: string; readonly session_id: string; readonly question_id: string; readonly message: string }
  | { readonly name: "handoff"; readonly cwd: string; readonly session_id: string }
  | { readonly name: "cancel"; readonly cwd: string; readonly session_id: string }
export type CommandName = Command["name"]
export const COMMAND_NAMES = ["model_check", "start", "status", "resume", "steer", "reply", "handoff", "cancel"] as const satisfies readonly CommandName[]

type Field = "cwd" | "title" | "tier" | "scope" | "brief" | "model" | "session_id" | "feedback" | "note" | "question_id" | "message"
function textField(label: string, name: string, maxLength: number, description?: string, file?: "text") {
  const minLength = 1
  return { label, file, schema: { type: "string", minLength, maxLength, ...(description ? { description } : {}) },
    decode: (value: unknown) => requiredText(value, name, maxLength) }
}
const FIELDS = {
  cwd: textField("CWD", "cwd", 32000, "For start: root of an EXISTING clean, separate git worktree under <repo>/.work/wt/<name>; for session commands: the repository primary checkout or the session's own worktree. Parent creates and owns it; relative paths resolve against the process cwd."),
  title: textField("TITLE", "title", 100, "Short scoped task name"),
  tier: { label: "TIER", schema: { type: "string", minLength: 1, maxLength: Math.max(...BRIDGE_TIERS.map(value => value.length)), enum: BRIDGE_TIERS }, file: undefined,
    decode: (value: unknown): BridgeTier => { if (!isBridgeTier(value)) throw new Error("Unknown bridge tier"); return value } },
  scope: { label: "SCOPE_JSON_FILE", file: "json" as const, schema: SCOPE_SCHEMA },
  brief: textField("BRIEF_FILE", "brief", 32000, "One bounded outcome and only the context needed", "text"),
  model: textField("ROUTE", "model", 64, "Optional route id from worker_model_check.selectable (or a full admitted model id); default uses the tier's first enabled route"),
  session_id: textField("SESSION_ID", "session_id", 64, "usrw_ session ID returned by worker_start; never guess another session."),
  feedback: textField("FEEDBACK_FILE", "feedback", 32000, undefined, "text"),
  note: textField("NOTE_FILE", "note", 32000, undefined, "text"),
  question_id: textField("QUESTION_ID", "question_id", 128, "Pending question ID from worker_status.pending_questions; never guess."),
  message: textField("REPLY_FILE", "message", 65536, "Explicit answer to the worker's pending question", "text"),
} satisfies Record<Field, { readonly schema: object; readonly label: string; readonly file?: "text" | "json"; readonly decode?: (value: unknown) => unknown }>
const OPTIONAL_FIELDS: Partial<Record<CommandName, readonly Field[]>> = { start: ["model"] }

const routingSummary = BRIDGE_TIERS.map(name => {
  const routes = routesOf(ROOT_PLANS[name])
  const selectable = selectableRoutes(ROOT_PLANS[name])
  const commandIds = selectable.filter(route => route.executor === "command-code").map(route => route.id)
  const defaultCommand = selectable.find(route => route.executor === "command-code" && route.default)?.id ?? commandIds[0]
  const labels = routes.map(route => route.executor === "command-code"
    ? (commandIds.length > 1 && defaultCommand
      ? `${defaultCommand} (or ${commandIds.filter(id => id !== defaultCommand).join(", ")})`
      : defaultCommand ?? "command-code")
    : route.executor)
  return `${name}: ${labels.join(" then ") || "disabled"}${routes.length === 1 ? ", no fallback" : ""}`
}).join("; ")

export const COMMANDS: Record<CommandName, {
  readonly tool: string; readonly cli: string; readonly fields: readonly Field[]; readonly description: string
}> = {
  model_check: {
    tool: "worker_model_check", cli: "model-check", fields: ["cwd", "tier"],
    description: "Read-only: inspect this tier's pinned models, provider availability and approved fallbacks.",
  },
  start: {
    tool: "worker_start", cli: "start", fields: ["cwd", "title", "tier", "scope", "brief"],
    description: `Delegate a scoped task using policy routes (${routingSummary}). Pass model to select one route the tier already admits; unavailable selected routes fail admission instead of running another model. Never start a duplicate. Admission is not completion: run the returned watch command as a background task to learn when the worker ends. run_deadline_ms and run_step_limit expose the admitted wall-clock and step budgets; each is null when the backend has no such cap.`,
  },
  status: {
    tool: "worker_status", cli: "status", fields: ["cwd", "session_id"],
    description: "Observe actual backend/model, claimed proof, changed/out-of-scope paths, and HEAD. Reports continuations used against the continuation cap and steers used against the steer cap. A run that ends without a final `ACCEPTANCE: met` line reports state incomplete, `incomplete_reason`, and acceptance_blocked. A process run whose recorded process is gone without a terminal receipt or whose PID identity changed is interrupted. A run that reaches its wall-clock deadline reports state timed_out with the partial output, distinct from a provider failure. run_deadline_ms and run_step_limit show the effective budgets (null when unbounded or unrecorded). A timed-out or cancelled supervised run whose termination the supervisor verified can be resumed in the same native session with worker_resume. When fallback_reason is set, fallback_notice identifies the switch. The original provider message is kept in fallback_detail for diagnosis; error is null once the fallback has safely taken over. `pending_questions` lists blocking worker questions with their IDs, and `tool` reports a live descendant command with its age; a live tool call is activity, not a stall. `usage` is one normalized record: measured wall_ms, optional token categories, reported or estimated USD cost, provenance, and the untouched backend value in native; missing values are null, never zero.",
  },
  resume: {
    tool: "worker_resume", cli: "resume", fields: ["cwd", "session_id", "feedback"],
    description: "Parent ONLY: enqueue targeted feedback in the SAME inactive worker session. Cannot change model, worktree, or ownership boundaries. Never retry unchanged failures.",
  },
  steer: {
    tool: "worker_steer", cli: "steer", fields: ["cwd", "session_id", "note"],
    description: "Parent ONLY: redirect a RUNNING worker in the same scope and write boundaries. RPC workers receive the note directly. Process workers are interrupted, termination is proven, and the same session resumes with the note; attempts are unchanged and a separate steer cap applies. A finished session is refused; use worker_resume. A worker blocked on a pending question must be answered with worker_reply instead.",
  },
  reply: {
    tool: "worker_reply", cli: "reply", fields: ["cwd", "session_id", "question_id", "message"],
    description: "Parent ONLY: answer one pending worker question reported by worker_status.pending_questions. Writes the explicit reply to the worker's native supervisor channel and leaves the run in the same scope; it does not count as a steer.",
  },
  handoff: {
    tool: "worker_handoff", cli: "handoff", fields: ["cwd", "session_id"],
    description: "Parent ONLY: rebind a persisted job to the current owner generation after the original MCP client restarted or the harness changed. Refuses while the recorded owner process still runs. Job ID, worktree lease, process identity and command receipts are unchanged.",
  },
  cancel: {
    tool: "worker_cancel", cli: "cancel", fields: ["cwd", "session_id"],
    description: "Interrupt this owned usr worker session. Never delete the worktree or branch; parent preserves and reviews its changes. A worker that already ended at a provider usage limit with partial edits (blocked_partial_work) is not signaled; the call releases the worktree lease instead, after you preserve the work.",
  },
}

export function toolSchema(name: CommandName) {
  const fields = COMMANDS[name].fields
  const optional = OPTIONAL_FIELDS[name] ?? []
  const properties: Record<string, object> = { ...Object.fromEntries([...fields, ...optional].map(field => [field, FIELDS[field].schema])), ...(name === "resume" ? {
    extend_attempts: { type: "integer", minimum: 1, maximum: 2 }, extension_reason: { type: "string", minLength: 1, maxLength: 2000, pattern: "\\S" },
  } : {}) }
  return { type: "object", properties,
    required: fields, ...(name === "resume" ? { dependentRequired: { extend_attempts: ["extension_reason"], extension_reason: ["extend_attempts"] } } : {}), additionalProperties: false }
}
export function usage(name: CommandName): string {
  const { cli, fields } = COMMANDS[name]
  return "usage: pi-subagent-bridge " + [cli, ...fields.map(field => FIELDS[field].label)].join(" ") +
    (name === "start" ? " [--model ROUTE]" : "") +
    (name === "resume" ? " [--extend-attempts N --reason TEXT]" : "")
}

function parseJson(text: string): unknown {
  return JSON.parse(text)
}

/** Some MCP clients send object-typed tool arguments as JSON-encoded strings. */
function objectArgument(value: unknown): unknown {
  if (typeof value !== "string") return value
  try { return parseJson(value) } catch { return value }
}

export function decodeCommand(name: CommandName, args: unknown): Command {
  if (!isRecord(args)) throw new Error("Tool arguments must be an object")
  const fields = COMMANDS[name].fields
  for (const field of fields) {
    if (!Object.hasOwn(args, field)) throw new Error("Missing tool argument: " + field)
  }
  const optional = OPTIONAL_FIELDS[name] ?? []
  for (const key of Object.keys(args)) {
    if (!fields.some(field => field === key) && !optional.some(field => field === key) && !(name === "resume" && (key === "extend_attempts" || key === "extension_reason"))) throw new Error("Unknown tool argument: " + key)
  }
  const dir = FIELDS.cwd.decode(args.cwd)
  switch (name) {
    case "model_check": return { name, cwd: dir, tier: FIELDS.tier.decode(args.tier) }
    case "start": {
      const requested = FIELDS.tier.decode(args.tier)
      const model = args.model === undefined ? undefined : FIELDS.model.decode(args.model)
      return { name, cwd: dir, title: FIELDS.title.decode(args.title), tier: requested,
        scope: parseScope(objectArgument(args.scope), requested), brief: FIELDS.brief.decode(args.brief),
        ...(model === undefined ? {} : { model }) }
    }
    case "status": return { name, cwd: dir, session_id: FIELDS.session_id.decode(args.session_id) }
    case "resume": {
      const hasExtension = args.extend_attempts !== undefined || args.extension_reason !== undefined
      if (hasExtension && args.extend_attempts !== 1 && args.extend_attempts !== 2) throw new Error("extend_attempts must be 1 or 2")
      const extension = hasExtension ? { extend_attempts: args.extend_attempts as number, extension_reason: requiredText(args.extension_reason, "extension_reason", 2000) } : undefined
      return { name, cwd: dir, session_id: FIELDS.session_id.decode(args.session_id), feedback: FIELDS.feedback.decode(args.feedback), ...(extension ? { extension } : {}) }
    }
    case "steer":
      return { name, cwd: dir, session_id: FIELDS.session_id.decode(args.session_id), note: FIELDS.note.decode(args.note) }
    case "reply":
      return { name, cwd: dir, session_id: FIELDS.session_id.decode(args.session_id),
        question_id: FIELDS.question_id.decode(args.question_id), message: FIELDS.message.decode(args.message) }
    case "handoff": return { name, cwd: dir, session_id: FIELDS.session_id.decode(args.session_id) }
    case "cancel": return { name, cwd: dir, session_id: FIELDS.session_id.decode(args.session_id) }
  }
}

function positionalArguments(name: CommandName, values: readonly string[], read: (path: string) => string): Record<string, unknown> {
  const fields = COMMANDS[name].fields
  if (values.length !== fields.length || values.some(value => !value)) throw new Error(usage(name))
  return Object.fromEntries(fields.map((field, index) => {
    const value = values[index]
    const file = FIELDS[field].file
    try {
      return [field, file === undefined ? value : file === "json" ? parseJson(read(value)) : read(value)]
    } catch {
      const shown = value.includes("\n") || value.length > 80 ? JSON.stringify(value.slice(0, 80)) + "…" : value
      throw new Error(COMMANDS[name].cli + ": " + FIELDS[field].label + " must be a path to a readable file; got " + shown)
    }
  }))
}
export function cliArguments(name: CommandName, rest: readonly string[], read: (path: string) => string): Record<string, unknown> {
  if (name === "resume" && rest.length === 7 && rest[3] === "--extend-attempts" && rest[5] === "--reason") {
    return { ...cliArguments(name, rest.slice(0, 3), read), extend_attempts: Number(rest[4]), extension_reason: rest[6] }
  }
  if (name === "start") {
    let values = rest
    let model: string | undefined
    if (rest.length === 7 && (rest[5] === "--model" || rest[5] === "--route")) {
      values = rest.slice(0, 5)
      model = rest[6]
    } else if (rest.length === 6 && (rest[5].startsWith("--model=") || rest[5].startsWith("--route="))) {
      values = rest.slice(0, 5)
      model = rest[5].slice(rest[5].indexOf("=") + 1)
    } else if (rest.length > 5 && (rest[5] === "--model" || rest[5] === "--route" || rest[5].startsWith("--model=") || rest[5].startsWith("--route="))) {
      throw new Error(usage(name))
    }
    const args = positionalArguments(name, values, read)
    if (model === undefined) return args
    if (!model) throw new Error(usage(name))
    return { ...args, model: FIELDS.model.decode(model) }
  }
  return positionalArguments(name, rest, read)
}
