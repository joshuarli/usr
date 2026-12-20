import test from "node:test"
import assert from "node:assert/strict"
import { COMMANDS, COMMAND_NAMES, cliArguments, decodeCommand, toolSchema, usage } from "../src/commands.ts"
import { SCOPE_SCHEMA } from "../src/scope.ts"
import { BRIDGE_TIERS } from "../src/tier-policy.ts"
import { spawnSync } from "node:child_process"
import { join } from "node:path"
import { bridgeFixture } from "./bridge-fixture.ts"
import { ALL_HARNESSES } from "./harness-fixtures.ts"

const scope = { base_revision: "a".repeat(40), writable_paths: ["src/"], acceptance_proof: "Run a check", attempt_limit: 1, stop_on: "Scope change" }
const session_id = "usrw_01234567-89ab-cdef-0123-456789abcdef"
const files: Record<string, string> = { "scope.json": JSON.stringify(scope), "brief.txt": "Do the work", "feedback.txt": "Fix it", "note.txt": "Look here", "reply.txt": "answer" }
const read = (path: string) => {
  const text = files[path]
  if (text === undefined) throw new Error("no such file: " + path)
  return text
}

test("every command decodes once into its typed shape", () => {
  assert.deepEqual(decodeCommand("model_check", { cwd: "/w", tier: "scout" }), { name: "model_check", cwd: "/w", tier: "scout" })
  assert.deepEqual(decodeCommand("start", { cwd: "/w", title: "t", tier: "worker", scope, brief: "b" }),
    { name: "start", cwd: "/w", title: "t", tier: "worker", scope, brief: "b" })
  assert.deepEqual(decodeCommand("status", { cwd: "/w", session_id }), { name: "status", cwd: "/w", session_id })
  assert.deepEqual(decodeCommand("resume", { cwd: "/w", session_id, feedback: "f" }), { name: "resume", cwd: "/w", session_id, feedback: "f" })
  assert.deepEqual(decodeCommand("steer", { cwd: "/w", session_id, note: "n" }), { name: "steer", cwd: "/w", session_id, note: "n" })
  assert.deepEqual(decodeCommand("reply", { cwd: "/w", session_id, question_id: "q", message: "answer" }),
    { name: "reply", cwd: "/w", session_id, question_id: "q", message: "answer" })
  assert.deepEqual(decodeCommand("handoff", { cwd: "/w", session_id }), { name: "handoff", cwd: "/w", session_id })
  assert.deepEqual(decodeCommand("cancel", { cwd: "/w", session_id }), { name: "cancel", cwd: "/w", session_id })
})

test("every command but start defaults cwd to the directory the bridge runs in", () => {
  assert.deepEqual(decodeCommand("status", { session_id }), { name: "status", cwd: process.cwd(), session_id })
  assert.deepEqual(decodeCommand("model_check", { tier: "scout" }), { name: "model_check", cwd: process.cwd(), tier: "scout" })
  assert.throws(() => decodeCommand("status", { cwd: "", session_id }), /Invalid cwd/)
  for (const name of COMMAND_NAMES) assert.equal(toolSchema(name).required.includes("cwd"), name === "start", name)
})

test("start accepts a scope that an MCP client sent as a JSON-encoded object", () => {
  assert.deepEqual(decodeCommand("start", { cwd: "/w", title: "t", tier: "worker", scope: JSON.stringify(scope), brief: "b" }),
    { name: "start", cwd: "/w", title: "t", tier: "worker", scope, brief: "b" })
  for (const encoded of ["[]", "null", "\"x\"", "{not json"])
    assert.throws(() => decodeCommand("start", { cwd: "/w", title: "t", tier: "worker", scope: encoded, brief: "b" }), /scope must be an object/, encoded)
  assert.throws(() => decodeCommand("start", { cwd: "/w", title: "t", tier: "worker", scope: JSON.stringify({ ...scope, extra: 1 }), brief: "b" }),
    /Unknown scope field: extra/)
})

test("malformed arguments are refused before any value reaches the bridge", () => {
  const valid = { cwd: "/w", title: "t", tier: "scout", scope: { ...scope, writable_paths: [] }, brief: "b" }
  const cases: Array<[Parameters<typeof decodeCommand>[0], unknown, RegExp]> = [
    ["start", null, /must be an object/], ["start", [], /must be an object/],
    ["start", { cwd: "/w", title: "t", tier: "scout", brief: "b" }, /Missing tool argument: scope/],
    ["start", { ...valid, extra: 1 }, /Unknown tool argument: extra/],
    ["start", { ...valid, cwd: " " }, /Invalid cwd/], ["start", { ...valid, tier: "god" }, /Unknown bridge tier/],
    ["start", { ...valid, title: "" }, /Invalid title/], ["start", { ...valid, brief: "x".repeat(32001) }, /Invalid brief/],
    ["start", { ...valid, scope: { ...valid.scope, extra: true } }, /Unknown scope field: extra/],
    ["start", { ...valid, scope: { ...valid.scope, stop_on: ["scope", 1] } }, /stop_on must be one non-empty string, or a list of at most 20 non-empty strings, of at most 2000 characters in total, such as "Stop on: ambiguity; new dependency; \.\.\."/],
    ["start", { title: "t", tier: "scout", scope: valid.scope, brief: "b" }, /Missing tool argument: cwd/],
    ["start", { ...valid, tier: "worker" }, /scouts are read-only|writers need/],
    ["model_check", { cwd: "/w" }, /Missing tool argument: tier/],
    ["status", { cwd: "/w", session_id: "x".repeat(65) }, /Invalid session_id/],
    ["resume", { cwd: "/w", session_id, feedback: " " }, /Invalid feedback/],
    ["steer", { cwd: "/w", session_id, note: "" }, /Invalid note/],
    ["cancel", { cwd: "/w", session_id, note: "n" }, /Unknown tool argument: note/],
  ]
  for (const [name, args, message] of cases) assert.throws(() => decodeCommand(name, args), message, name)
})

function startDescription(switches: typeof ALL_HARNESSES): string {
  const fixture = bridgeFixture(switches)
  try {
    const result = spawnSync(process.execPath, ["--experimental-strip-types", "--input-type=module", "-e",
      "const { COMMANDS } = await import(process.argv[1]); process.stdout.write(COMMANDS.start.description)",
      join(fixture.source, "commands.ts")], { encoding: "utf8", timeout: 30000 })
    assert.equal(result.status, 0, result.stderr)
    return result.stdout
  } finally { fixture.close() }
}

test("start routes are listed in policy order from the enabled switches and read as disabled when the bridge is off", () => {
  assert.match(startDescription(ALL_HARNESSES), /scout: fx then codex then pi then pi; mechanic: fx then codex then pi then pi; worker: fx then codex then pi then pi; expert: pi, no fallback\)/)
  assert.match(startDescription({ ...ALL_HARNESSES, "fx-worker": false }),
    /scout: pi then codex then pi; mechanic: pi then codex then pi; worker: pi then codex then pi; expert: pi, no fallback\)/)
  assert.match(startDescription({ ...ALL_HARNESSES, fx: false }),
    /scout: pi then codex then pi; mechanic: pi then codex then pi; worker: pi then codex then pi; expert: pi, no fallback\)/)
  assert.match(startDescription({ ...ALL_HARNESSES, "opencode-go": false }),
    /scout: codex then pi; mechanic: codex then pi; worker: codex then pi; expert: pi, no fallback\)/)
  assert.match(startDescription({ ...ALL_HARNESSES, "subagent-bridge": false }),
    /\(scout: disabled; mechanic: disabled; worker: disabled; expert: disabled\)/)
})

test("MCP input schemas are derived from the shared field list", () => {
  assert.deepEqual(COMMAND_NAMES.map(name => COMMANDS[name].tool),
    ["worker_model_check", "worker_start", "worker_status", "worker_resume", "worker_steer", "worker_reply", "worker_handoff", "worker_cancel"])
  const start = toolSchema("start")
  assert.deepEqual(Object.keys(start.properties), ["cwd", "title", "tier", "scope", "brief"])
  assert.deepEqual(start.required, ["cwd", "title", "tier", "scope", "brief"])
  assert.equal(start.additionalProperties, false)
  assert.deepEqual(start.properties.scope, SCOPE_SCHEMA)
  assert.deepEqual(start.properties.tier, { type: "string", minLength: 1, maxLength: 8, enum: BRIDGE_TIERS })
  assert.match(startDescription(ALL_HARNESSES), /scout: fx then codex then pi then pi; mechanic: fx then codex then pi then pi; worker: fx then codex then pi then pi; expert: pi, no fallback\)/)
  assert.deepEqual(toolSchema("steer").required, ["session_id", "note"])
  for (const name of COMMAND_NAMES) {
    const sample = { cwd: "/w", title: "t", tier: "scout", scope: { ...scope, writable_paths: [] }, brief: "b", session_id, feedback: "f", note: "n", question_id: "q", message: "answer" }
    const args = Object.fromEntries(toolSchema(name).required.map(field => [field, sample[field]]))
    assert.equal(decodeCommand(name, args).name, name)
  }
})

test("CLI arguments become the same named arguments, reading file-valued ones", () => {
  assert.deepEqual(decodeCommand("start", cliArguments("start", ["/w", "t", "worker", "scope.json", "brief.txt"], read)),
    decodeCommand("start", { cwd: "/w", title: "t", tier: "worker", scope, brief: "Do the work" }))
  assert.deepEqual(cliArguments("resume", ["/w", session_id, "feedback.txt"], read), { cwd: "/w", session_id, feedback: "Fix it" })
  assert.deepEqual(cliArguments("steer", ["/w", session_id, "note.txt"], read), { cwd: "/w", session_id, note: "Look here" })
  assert.deepEqual(cliArguments("reply", ["/w", session_id, "q", "reply.txt"], read),
    { cwd: "/w", session_id, question_id: "q", message: "answer" })
  assert.deepEqual(cliArguments("handoff", ["/w", session_id], read), { cwd: "/w", session_id })
  assert.deepEqual(cliArguments("status", ["/w", session_id], read), { cwd: "/w", session_id })
  assert.equal(usage("start"), "usage: subagent-bridge start CWD TITLE TIER SCOPE_JSON_FILE BRIEF_FILE")
  assert.equal(usage("model_check"), "usage: subagent-bridge model-check CWD TIER")
  for (const rest of [[], ["/w"], ["/w", "scout", "extra"], ["", "scout"]])
    assert.throws(() => cliArguments("model_check", rest, read), /^Error: usage: subagent-bridge model-check CWD TIER$/)
  assert.throws(() => cliArguments("start", ["/w", "t", "worker", "missing.json", "brief.txt"], read),
    /^Error: start: SCOPE_JSON_FILE must be a path to a readable file; got missing\.json$/)
  const feedback = "please do the whole thing.\nsecond line of feedback\n" .repeat(30)
  assert.throws(() => cliArguments("resume", ["/w", session_id, feedback], read),
    (error: Error) => /resume: FEEDBACK_FILE must be a path to a readable file/.test(error.message)
      && !error.message.includes(feedback) && error.message.includes('"please do the whole thing'))
})

test("attempt extensions require a bounded count and a reason", () => {
  const base = { cwd: "/w", session_id, feedback: "Fix it" }
  assert.deepEqual(decodeCommand("resume", cliArguments("resume", ["/w", session_id, "feedback.txt", "--extend-attempts", "2", "--reason", "Reviewed"], read)),
    { name: "resume", ...base, extension: { extend_attempts: 2, extension_reason: "Reviewed" } })
  for (const extra of [{ extend_attempts: 1 }, { extension_reason: "why" }, { extend_attempts: 3, extension_reason: "why" }, { extend_attempts: 1, extension_reason: " " }])
    assert.throws(() => decodeCommand("resume", { ...base, ...extra }))
})

test("string field bounds agree between schema and decoder", () => {
  const sample = { cwd: "/w", title: "t", tier: "worker", scope, brief: "b", session_id, feedback: "f", note: "n", question_id: "q", message: "answer" }
  for (const [name, field, max] of [["start", "cwd", 32000], ["model_check", "tier", 8], ["start", "title", 100], ["start", "brief", 32000], ["status", "session_id", 64], ["resume", "feedback", 32000], ["steer", "note", 32000], ["reply", "question_id", 128], ["reply", "message", 65536]] as const) {
    const args = Object.fromEntries(toolSchema(name).required.map(key => [key, sample[key]]))
    const schema = toolSchema(name).properties[field] as { minLength?: number; maxLength?: number }
    assert.throws(() => decodeCommand(name, { ...args, [field]: "" }), field)
    assert.throws(() => decodeCommand(name, { ...args, [field]: "x".repeat(max + 1) }), field)
    assert.equal(schema.minLength, 1, field)
    assert.equal(schema.maxLength, max, field)
  }
})

test("disabled harness names do not enter MCP tool descriptions", () => {
  for (const command of Object.values(COMMANDS)) assert.doesNotMatch(command.description, /command[- ]code/i)
})
