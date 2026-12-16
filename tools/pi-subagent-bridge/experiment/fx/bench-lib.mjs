import { createServer } from 'node:http'
import { spawn, execFileSync } from 'node:child_process'
import { createHash } from 'node:crypto'
import { existsSync, mkdirSync, mkdtempSync, readFileSync, writeFileSync } from 'node:fs'
import { fileURLToPath } from 'node:url'
import { join } from 'node:path'

export const REPO_ROOT = fileURLToPath(new URL('../../../../', import.meta.url))
export const SCRATCH_ROOT = join(REPO_ROOT, '.work/tmp/fx-bench')
export const FX_BINARY = process.env.FX_BIN ?? join(REPO_ROOT, '.work/tmp/fx-spike/darwin-arm64/installed-home/.local/bin/fx')
export const PI_BINARY = process.env.PI_BIN ?? '/Users/josh/.local/bin/pi'
export const FX_PIN = JSON.parse(readFileSync(new URL('./pin.json', import.meta.url), 'utf8'))

export const FIXTURE_MODEL = 'fixture-model'
export const FIXTURE_PROVIDER = 'fixture'
export const DEFAULT_USAGE = { promptTokens: 200, cachedTokens: 100, completionTokens: 30, reasoningTokens: 10 }

export function ensureScratch() {
  mkdirSync(SCRATCH_ROOT, { recursive: true })
  return mkdtempSync(join(SCRATCH_ROOT, 'run-'))
}

export function sha256File(path) {
  return createHash('sha256').update(readFileSync(path)).digest('hex')
}

export function sseResponse(chunks) {
  return {
    status: 200,
    headers: { 'content-type': 'text/event-stream' },
    text: chunks.map(chunk => 'data: ' + JSON.stringify(chunk) + '\n\n').join('') + 'data: [DONE]\n\n',
  }
}

function usageRecord(usage = DEFAULT_USAGE) {
  return {
    prompt_tokens: usage.promptTokens,
    completion_tokens: usage.completionTokens,
    total_tokens: usage.promptTokens + usage.completionTokens,
    prompt_tokens_details: { cached_tokens: usage.cachedTokens },
    completion_tokens_details: { reasoning_tokens: usage.reasoningTokens },
  }
}

export function textResponse(model, id, content, usage = DEFAULT_USAGE) {
  return sseResponse([
    { id, object: 'chat.completion.chunk', created: 1, model, choices: [{ index: 0, delta: { role: 'assistant', content }, finish_reason: null }] },
    { id, object: 'chat.completion.chunk', created: 1, model, choices: [{ index: 0, delta: {}, finish_reason: 'stop' }], usage: usageRecord(usage) },
  ])
}

export function toolResponse(model, id, callId, name, args, usage = DEFAULT_USAGE) {
  return sseResponse([
    {
      id, object: 'chat.completion.chunk', created: 1, model,
      choices: [{ index: 0, delta: { role: 'assistant', tool_calls: [{ index: 0, id: callId, type: 'function', function: { name, arguments: JSON.stringify(args) } }] }, finish_reason: 'tool_calls' }],
    },
    { id, object: 'chat.completion.chunk', created: 1, model, choices: [{ index: 0, delta: {}, finish_reason: null }], usage: usageRecord(usage) },
  ])
}

export async function startFixtureServer(handler) {
  const requests = []
  let firstResolve
  const firstRequest = new Promise(resolve => { firstResolve = resolve })
  const server = createServer(async (req, res) => {
    try {
      let raw = ''
      for await (const chunk of req) raw += chunk
      const body = JSON.parse(raw)
      const record = { index: requests.length + 1, receivedAt: performance.now(), url: req.url, body, headers: req.headers }
      requests.push(record)
      if (requests.length === 1) firstResolve(record)
      const response = await handler(record, requests)
      if (!response) return
      res.writeHead(response.status ?? 200, response.headers ?? { 'content-type': 'text/event-stream' })
      res.end(response.text ?? '')
    } catch (error) {
      res.writeHead(500, { 'content-type': 'text/plain' })
      res.end('fixture error: ' + String(error))
    }
  })
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve))
  return {
    port: server.address().port,
    requests,
    firstRequest,
    close: () => { server.closeAllConnections(); return new Promise(resolve => server.close(resolve)) },
  }
}

export function fixtureSettings(overrides = {}) {
  return {
    defaultProvider: FIXTURE_PROVIDER,
    defaultModel: FIXTURE_MODEL,
    defaultThinkingLevel: 'high',
    quietStartup: true,
    cacheWarming: 'off',
    retry: { enabled: false },
    compaction: { enabled: true },
    ...overrides,
  }
}

export function prepareFxWorker(parent, { port, prompt, files = {}, shellRules = {}, settingsOverrides = {} }) {
  const root = mkdtempSync(join(parent, 'fx-'))
  const home = join(root, 'home'), work = join(root, 'work'), profile = join(root, 'fx')
  for (const dir of [home, work, profile]) mkdirSync(dir, { recursive: true })
  for (const [name, content] of Object.entries(files)) writeFileSync(join(work, name), content)
  const settings = {
    auto_upgrade: false,
    cache_warming: false,
    session_titles: false,
    max_agent_steps: 20,
    provider: FIXTURE_PROVIDER,
    models: { [FIXTURE_PROVIDER]: FIXTURE_MODEL },
    providers: {
      [FIXTURE_PROVIDER]: {
        protocol: 'openai-chat-completions',
        base_url: `http://127.0.0.1:${port}/v1`,
        auth: { type: 'none' },
        model_metadata: { [FIXTURE_MODEL]: { context_window: 32768, max_output_tokens: 2048, supports_tool_use: true, reasoning_efforts: { high: { reasoning_effort: 'high' } } } },
      },
    },
    permission: { '*': 'deny', read: 'allow', edit: 'allow', write: 'allow', shell: shellRules, bash: shellRules, subagent: 'deny', toolbox: 'deny', web_fetch: 'deny', web_search: 'deny' },
    workspaces: { [work]: { enableAllProjectMcpServers: false } },
    ...settingsOverrides,
  }
  writeFileSync(join(profile, 'settings.json'), JSON.stringify(settings))
  const env = { PATH: '/usr/bin:/bin', HOME: home, FX_HOME: profile, FX_AUTO_UPGRADE: '0', FX_DISABLE_KEYCHAIN: '1', FX_HERDR: '0', FX_SOUND: 'off', SHELL: '/bin/sh', TMPDIR: root }
  const args = (text = prompt, extra = []) => ['ask', '--stream-events', '--provider', FIXTURE_PROVIDER, '--model', FIXTURE_MODEL, '--effort', 'high', '--config', 'max_agent_steps=20', ...extra, '--', text]
  return { root, home, work, profile, env, args, kind: 'fx' }
}

export function preparePiWorker(parent, { port, prompt, files = {}, settingsOverrides = {}, sessionId, timeoutMs }) {
  const root = mkdtempSync(join(parent, 'pi-'))
  const agent = join(root, 'agent'), work = join(root, 'work'), sessions = join(root, 'sessions')
  for (const dir of [agent, work, sessions]) mkdirSync(dir, { recursive: true })
  for (const [name, content] of Object.entries(files)) writeFileSync(join(work, name), content)
  writeFileSync(join(agent, 'models.json'), JSON.stringify({
    providers: {
      [FIXTURE_PROVIDER]: {
        baseUrl: `http://127.0.0.1:${port}/v1`,
        api: 'openai-completions',
        apiKey: 'fixture',
        models: [{
          id: FIXTURE_MODEL,
          reasoning: true,
          thinkingLevelMap: { high: 'high' },
          input: ['text'],
          cost: { input: 0, output: 0, cacheRead: 0, cacheWrite: 0 },
          contextWindow: 32768,
          maxTokens: 2048,
        }],
      },
    },
  }))
  writeFileSync(join(agent, 'settings.json'), JSON.stringify(fixtureSettings(settingsOverrides)))
  const env = { ...process.env, PATH: process.env.PATH ?? '/usr/bin:/bin', HOME: root, PI_OFFLINE: '1', PI_SKIP_VERSION_CHECK: '1', TMPDIR: root }
  delete env.PI_CODING_AGENT_DIR
  const args = (text = prompt, extra = []) => [
    '--print', '--mode', 'json', '--provider', FIXTURE_PROVIDER, '--model', FIXTURE_MODEL, '--thinking', 'high',
    '--agent-dir', agent, '--session-dir', sessions,
    '--no-extensions', '--no-skills', '--no-prompt-templates', '--no-mcp', '--no-context-files', '--approve',
    ...(sessionId ? ['--session-id', sessionId] : []), ...extra, '--', text,
  ]
  return { root, agent, work, sessions, env, args, kind: 'pi', timeoutMs }
}

export function runWorker({ binary, args, cwd, env, timeoutMs = 30000, server, onSpawn, lineTimings = false }) {
  return new Promise(resolve => {
    const startedAt = performance.now()
    const child = spawn(binary, args, { cwd, env, detached: true, stdio: ['ignore', 'pipe', 'pipe'] })
    if (onSpawn) onSpawn(child)
    let stdout = '', stderr = '', firstStdoutAt = null, timedOut = false, pending = ''
    const events = []
    child.stdout.on('data', chunk => {
      const at = performance.now()
      if (firstStdoutAt === null) firstStdoutAt = at
      const text = chunk.toString('utf8')
      stdout += text
      if (lineTimings) {
        pending += text
        let newline
        while ((newline = pending.indexOf('\n')) >= 0) {
          const line = pending.slice(0, newline)
          pending = pending.slice(newline + 1)
          if (line.trim()) events.push({ at, line })
        }
      }
      if (stdout.length > 4 * 1024 * 1024) killGroup(child.pid, 'SIGKILL')
    })
    child.stderr.on('data', chunk => {
      stderr += chunk
      if (stderr.length > 1024 * 1024) killGroup(child.pid, 'SIGKILL')
    })
    const timer = setTimeout(() => { timedOut = true; killGroup(child.pid, 'SIGKILL') }, timeoutMs)
    const done = (code, signal) => {
      clearTimeout(timer)
      const endedAt = performance.now()
      resolve({
        pid: child.pid,
        code,
        signal,
        timedOut,
        stdout,
        stderr,
        startedAt,
        firstStdoutAt,
        firstStdoutMs: firstStdoutAt === null ? null : firstStdoutAt - startedAt,
        totalMs: endedAt - startedAt,
        firstRequestMs: server?.requests[0] ? server.requests[0].receivedAt - startedAt : null,
        events,
      })
    }
    child.once('error', error => { stderr += String(error); done(null, null) })
    child.once('close', done)
  })
}

export function killGroup(pid, signal = 'SIGTERM') {
  try { process.kill(-pid, signal); return true } catch { }
  try { process.kill(pid, signal); return true } catch { return false }
}

export function readPsTable() {
  try {
    return execFileSync('ps', ['-axo', 'pid=,ppid=,rss='], { encoding: 'utf8', timeout: 2000, stdio: ['ignore', 'pipe', 'ignore'] })
      .split('\n').map(line => line.trim().split(/\s+/).map(Number))
      .filter(row => row.length === 3 && row.every(Number.isFinite))
  } catch { return [] }
}

export function treeRows(rootPids, table = readPsTable()) {
  const byPid = new Map(table.map(row => [row[0], row]))
  const children = new Map()
  for (const [pid, ppid] of table) {
    if (!children.has(ppid)) children.set(ppid, [])
    children.get(ppid).push(pid)
  }
  const seen = new Set()
  const stack = [...rootPids]
  while (stack.length) {
    const pid = stack.pop()
    if (seen.has(pid)) continue
    seen.add(pid)
    for (const child of children.get(pid) ?? []) stack.push(child)
  }
  return [...seen].map(pid => byPid.get(pid)).filter(Boolean)
}

export function sampleTreeRssKiB(rootPids) {
  const table = readPsTable()
  let total = 0
  const byRoot = {}
  for (const root of rootPids) {
    const rows = treeRows([root], table)
    const sum = rows.reduce((acc, row) => acc + row[2], 0)
    byRoot[root] = sum
    total += sum
  }
  return { total, byRoot }
}

export function footprint(pid) {
  try {
    const text = execFileSync('/usr/bin/footprint', ['-p', String(pid)], { encoding: 'utf8', timeout: 5000, maxBuffer: 16 * 1024 * 1024, stdio: ['ignore', 'pipe', 'ignore'] })
    const parse = label => {
      const match = new RegExp(label + ':\\s+(\\d+(?:\\.\\d+)?)\\s*(B|KB|MB|GB)').exec(text)
      if (!match) return null
      const unit = { B: 1, KB: 1024, MB: 1024 ** 2, GB: 1024 ** 3 }[match[2]]
      return Number(match[1]) * unit / 1024
    }
    return { currentKiB: parse('phys_footprint'), peakKiB: parse('phys_footprint_peak') }
  } catch { return null }
}

export function median(values) {
  const sorted = values.filter(value => typeof value === 'number' && Number.isFinite(value)).sort((a, b) => a - b)
  if (!sorted.length) return null
  const mid = Math.floor(sorted.length / 2)
  return sorted.length % 2 ? sorted[mid] : (sorted[mid - 1] + sorted[mid]) / 2
}

export function round(value, digits = 2) {
  if (typeof value !== 'number' || !Number.isFinite(value)) return value
  const factor = 10 ** digits
  return Math.round(value * factor) / factor
}

export function parseJsonLines(text) {
  const records = []
  for (const line of text.split('\n')) {
    if (!line.trim()) continue
    try { records.push(JSON.parse(line)) } catch { }
  }
  return records
}

export function sleep(ms) {
  return new Promise(resolve => setTimeout(resolve, ms))
}

export function gateReady() {
  try {
    const result = execFileSync('perf-gate-ready', [], { encoding: 'utf8', timeout: 60000, stdio: ['ignore', 'pipe', 'pipe'] })
    return { exit: 0, output: result.trim() }
  } catch (error) {
    return { exit: typeof error.status === 'number' ? error.status : null, output: String(error.stdout ?? error.message ?? '').trim() }
  }
}

export function runtimeIdentity() {
  const fx = existsSync(FX_BINARY) ? { path: FX_BINARY, bytes: readFileSync(FX_BINARY).length, sha256: sha256File(FX_BINARY), version: execFileSync(FX_BINARY, ['--version'], { encoding: 'utf8' }).trim() } : null
  const piVersion = (() => { try { return execFileSync(PI_BINARY, ['--version'], { encoding: 'utf8', timeout: 10000 }).trim() } catch { return null } })()
  return {
    platform: process.platform + '-' + process.arch,
    node: process.version,
    fx,
    fx_pin: { version: FX_PIN.version, source_revision: FX_PIN.source_revision, binary_sha256: FX_PIN.targets['darwin-arm64']?.binary_sha256 },
    pi: { path: PI_BINARY, version: piVersion },
  }
}
