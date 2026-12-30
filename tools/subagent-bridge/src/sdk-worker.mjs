// Carries messages between pi_host.xsh and one Pi SDK session that has pi-subagents loaded. It decides nothing.
// Protocol 1, one JSON value per line. The first line of stdin describes the session, as pi_host.xsh writes it; the others are
// {id, method, params} for the pi-subagents RPC.
// stdout: {type: "ready", sessionFile}, {type: "reply", id, reply}, {type: "complete", event} and {type: "error", message}. It ends with stdin.
import { randomUUID } from "node:crypto"
import { createServer } from "node:http"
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

const placeholder = "sk-pi-codex-api-placeholder"
const catalog = { base_url: "https://api.openai.com/v1" }

async function directCatalog(model, thinking) {
  process.env.OPENAI_API_KEY = placeholder
  const noWrite = async () => { throw new Error("Direct API bridge credentials belong in vault") }
  const credentials = { read: async () => undefined, list: async () => [], modify: noWrite, delete: noWrite }
  const runtime = await ModelRuntime.create({ credentials, modelsPath: null, allowModelNetwork: false })
  const selected = runtime.getModel("openai", model)
  const used = await runtime.getAuth("openai")
  if (!selected || selected.id !== model || selected.api !== "openai-responses" || selected.baseUrl !== catalog.base_url ||
      !selected.reasoning || !thinking || selected.thinkingLevelMap?.[thinking] !== thinking || used?.auth.apiKey !== placeholder)
    throw new Error("Pinned direct OpenAI model, effort or placeholder authentication unavailable")
  return { runtime, selected }
}

async function directApiRuntime({ directApi, provider, model, thinking, modelsPath, auth }) {
  const { agentDir, socketDir, wireEffort, limits } = directApi
  if (provider !== "openai" || modelsPath || auth || !agentDir || getAgentDir() !== agentDir ||
      !socketDir || wireEffort !== thinking || ![limits?.maxRequests, limits?.maxOutputTokens, limits?.maxRequestBytes, limits?.maxUsd].every(value => value > 0))
    throw new Error("Invalid admitted direct OpenAI API setup")
  process.umask(0o077)
  apiKey = readCredential({ placeholder })
  // Pi installs undici globals on first configuration. Subsequent configurations preserve our wrapper.
  const sdkEntry = import.meta.resolve("@earendil-works/pi-coding-agent")
  const { configureHttpDispatcher } = await import(new URL("./core/http-dispatcher.js", sdkEntry).href)
  configureHttpDispatcher()
  const { runtime, selected } = await directCatalog(model, thinking)
  guardTransport({ key: apiKey, catalog, placeholder, models: new Set([model]), wireEffort, limits, price: selected.cost,
    onRejected: () => say({ type: "directApiRejected", status: 429 }) })
  await relay(socketDir + "/api", globalThis.fetch)
  return runtime
}

// pi-subagents calls the model from a detached process. That process gets this socket and never the key, so every request passes the guard here.
async function relay(socketPath, guarded) {
  const server = createServer(async (incoming, outgoing) => {
    const stopped = new AbortController()
    outgoing.on("close", () => stopped.abort())
    try {
      const chunks = []
      for await (const chunk of incoming) chunks.push(chunk)
      const { host, connection, expect, "content-length": _length, "transfer-encoding": _encoding, ...headers } = incoming.headers
      const response = await guarded(new URL(incoming.url, catalog.base_url), {
        method: incoming.method, headers, body: chunks.length ? Buffer.concat(chunks) : undefined, signal: stopped.signal,
      })
      const passed = Object.fromEntries(response.headers)
      for (const name of ["content-length", "content-encoding", "transfer-encoding", "connection"]) delete passed[name]
      outgoing.writeHead(response.status, passed)
      for await (const chunk of response.body ?? []) outgoing.write(chunk)
      outgoing.end()
    } catch (error) {
      if (outgoing.headersSent) return outgoing.destroy()
      outgoing.writeHead(403, { "content-type": "application/json" })
      outgoing.end(JSON.stringify({ error: { message: String(error?.message ?? error).replaceAll(apiKey, "[redacted]") } }))
    }
  })
  await new Promise((resolve, reject) => { server.once("error", reject).listen(socketPath, resolve) })
  process.env.USR_BRIDGE_PI_SOCKET = socketPath
  process.env.NODE_OPTIONS = `${process.env.NODE_OPTIONS ?? ""} --import=${new URL("./child-guard.mjs", import.meta.url).href}`.trim()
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
  if (process.argv[2] === "--check-direct") {
    const { selected } = await directCatalog(process.argv[3], process.argv[4])
    say(selected.cost)
    return
  }
  const lines = createInterface({ input: process.stdin })[Symbol.asyncIterator]()
  const { session, events, sessionFile } = await open(JSON.parse((await lines.next()).value))
  let run
  events.on("subagent:async-complete", event => {
    if ([event, event.details].some(at => at && [at.runId, at.id, at.asyncId].includes(run))) run = undefined
    say({ type: "complete", event })
  })
  const call = (method, params, answered) => {
    const requestId = randomUUID()
    const unsubscribe = events.on("subagents:rpc:v1:reply:" + requestId, reply => {
      unsubscribe()
      answered(reply)
    })
    events.emit("subagents:rpc:v1:request", { version: 1, requestId, method, params })
  }
  // A run whose host has gone must not go on spending or editing.
  const stopRun = () => run && Promise.race([
    new Promise(resolve => { call("stop", { id: run }, resolve) }),
    new Promise(resolve => { setTimeout(resolve, 10_000) }),
  ])
  // Linux ends stdin when the host is killed. On macOS Node never sees the end of a named pipe, so there only the parent changes.
  const host = process.ppid
  const watch = setInterval(async () => {
    if (process.ppid === host) return
    clearInterval(watch)
    await stopRun()
    process.exit(1)
  }, 1000)
  say({ type: "ready", sessionFile })
  for await (const line of lines) {
    const { id, method, params } = JSON.parse(line)
    call(method, params, reply => {
      const { asyncId, runId } = reply?.data?.details ?? {}
      if (method === "spawn" || method === "resume") run = asyncId ?? runId
      say({ type: "reply", id, reply })
    })
  }
  await stopRun()
  session.dispose()
}

void main().then(() => process.exit(0), error => {
  say({ type: "error", message: error instanceof Error ? error.message : String(error) })
  process.exit(1)
})
