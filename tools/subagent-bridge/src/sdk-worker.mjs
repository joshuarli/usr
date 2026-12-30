// Carries messages between pi_host.xsh and one Pi SDK session that has pi-subagents loaded. It decides nothing.
// Protocol 1, one JSON value per line. The first line of stdin describes the session, as pi_host.xsh writes it; the others are
// {id, method, params} for the pi-subagents RPC.
// stdout: {type: "ready", sessionFile}, {type: "reply", id, reply}, {type: "complete", event} and {type: "error", message}. It ends with stdin.
import { randomUUID } from "node:crypto"
import { createRequire } from "node:module"
import { createInterface } from "node:readline"
import { registerRequiredChildExtensions } from "pi-subagents/required-child-extensions"
import { guardTransport, readCredential } from "../../pi/codex-api-transport.mjs"
import {
  createAgentSession, DefaultResourceLoader, getAgentDir, ModelRuntime, SessionManager, SettingsManager,
} from "@earendil-works/pi-coding-agent"

const write = process.stdout.write.bind(process.stdout)
process.stdout.write = process.stderr.write.bind(process.stderr)
// XSH's JSON reader refuses a lone surrogate, such as a text cut in the middle of an emoji.
let apiKey
const say = message => {
  const encoded = JSON.stringify(message, (_key, value) => typeof value === "string" ? value.toWellFormed() : value)
  write((apiKey ? encoded.replaceAll(apiKey, "[redacted]") : encoded) + "\n")
}

// Optional direct API setup is supplied by the XSH admission host, never by a worker brief.
// The private agent directory and isolated environment must be prepared before spawning Node.
async function directApiRuntime(setup) {
  const { directApi, provider, model, thinking } = setup
  if (provider !== "openai" || setup.modelsPath || setup.auth ||
      !directApi.agentDir || getAgentDir() !== directApi.agentDir ||
      directApi.wireEffort !== (thinking === "off" ? "none" : thinking))
    throw new Error("Invalid admitted direct OpenAI API setup")
  const placeholder = "sk-pi-codex-api-placeholder"
  const catalog = { base_url: "https://api.openai.com/v1" }
  apiKey = readCredential({ placeholder })
  process.env.OPENAI_API_KEY = placeholder
  // Install after Pi configures its HTTP dispatcher, as in pi-codex-api.
  const sdkEntry = import.meta.resolve("@earendil-works/pi-coding-agent")
  const { configureHttpDispatcher } = await import(new URL("./core/http-dispatcher.js", sdkEntry).href)
  configureHttpDispatcher()
  guardTransport({ key: apiKey, catalog, placeholder, models: new Set([model]), wireEffort: directApi.wireEffort })
  const noWrite = async () => { throw new Error("Direct API bridge credentials belong in vault") }
  const credentials = { read: async () => undefined, list: async () => [], modify: noWrite, delete: noWrite }
  const runtime = await ModelRuntime.create({ credentials, modelsPath: null, allowModelNetwork: false })
  const selected = runtime.getModel(provider, model)
  const used = await runtime.getAuth(provider)
  if (!selected || selected.api !== "openai-responses" || selected.baseUrl !== catalog.base_url ||
      !selected.reasoning || used?.auth.apiKey !== placeholder)
    throw new Error("Pinned direct OpenAI model or placeholder authentication unavailable")
  return runtime
}

async function open(setup) {
  if (setup.version !== 1) throw new Error("Unsupported Pi host protocol: " + setup.version)
  const runtime = setup.directApi ? await directApiRuntime(setup) : await ModelRuntime.create(setup.modelsPath ? { modelsPath: setup.modelsPath } : {})
  const model = runtime.getModel(setup.provider, setup.model)
  if (!model || !runtime.hasConfiguredAuth(setup.provider)) throw new Error("Pinned Pi provider/model unavailable or credentials not configured")
  if (setup.auth) {
    const used = await runtime.getAuth(setup.provider), url = new URL(model.baseUrl)
    if (url.origin !== setup.auth.origin || url.username || url.password || !used?.auth.apiKey || used.auth.apiKey !== process.env[setup.auth.variable])
      throw new Error("Pi would use another credential or endpoint than the pinned one; admission refused")
  }
  if (!setup.childExtensions?.length) throw new Error("The Pi host named no guard for child agents")
  const { cwd, sessionDir, thinking } = setup, agentDir = getAgentDir()
  const sessionManager = setup.priorSessionFile
    ? SessionManager.open(setup.priorSessionFile, sessionDir, cwd)
    : SessionManager.create(cwd, sessionDir)
  registerRequiredChildExtensions({ sessionId: sessionManager.getSessionId(), extensions: setup.childExtensions, requireForAllRunners: true })
  const settingsManager = SettingsManager.inMemory({ retry: { enabled: false }, compaction: { enabled: false } })
  let events
  const resourceLoader = new DefaultResourceLoader({
    cwd, agentDir, settingsManager,
    noExtensions: true, noSkills: true, noPromptTemplates: true, noThemes: true, noContextFiles: true,
    additionalExtensionPaths: [createRequire(import.meta.url).resolve("pi-subagents")],
    extensionFactories: [pi => { events = pi.events }],
  })
  await resourceLoader.reload()
  const errors = resourceLoader.getExtensions().errors
  if (errors.length > 0) throw new Error("Pi extension initialization failed: " + errors.map(({ error }) => error).join("; "))
  const { session } = await createAgentSession({
    cwd, agentDir, modelRuntime: runtime, model, thinkingLevel: thinking, sessionManager, settingsManager, resourceLoader, noTools: "builtin",
  })
  // pi-subagents wakes its parent with a model turn when a run ends. Nobody reads that turn, so it must not reach a paid model.
  session.agent.streamFunction = () => new Promise(() => {})
  await session.bindExtensions({})
  if (session.model?.provider !== setup.provider || session.model.id !== setup.model || session.thinkingLevel !== thinking)
    throw new Error("Pi SDK changed or clamped the pinned model/effort")
  if (!events) throw new Error("Pi extension RPC is unavailable")
  if (!session.sessionFile) throw new Error("Pi host session is not durable")
  return { session, events, sessionFile: session.sessionFile }
}

async function main() {
  const lines = createInterface({ input: process.stdin })[Symbol.asyncIterator]()
  const { session, events, sessionFile } = await open(JSON.parse((await lines.next()).value))
  events.on("subagent:async-complete", event => { say({ type: "complete", event }) })
  say({ type: "ready", sessionFile })
  for await (const line of lines) {
    const { id, method, params } = JSON.parse(line), requestId = randomUUID()
    const unsubscribe = events.on("subagents:rpc:v1:reply:" + requestId, reply => {
      unsubscribe()
      say({ type: "reply", id, reply })
    })
    events.emit("subagents:rpc:v1:request", { version: 1, requestId, method, params })
  }
  session.dispose()
}

void main().then(() => process.exit(0), error => {
  say({ type: "error", message: error instanceof Error ? error.message : String(error) })
  process.exit(1)
})
