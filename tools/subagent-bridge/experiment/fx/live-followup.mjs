import { createHash, randomUUID } from 'node:crypto'
import { createServer } from 'node:http'
import https from 'node:https'
import { execFileSync, spawn } from 'node:child_process'
import { existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { FX_DEFAULT_MAX_STEPS, makeFxAdapter } from '../../src/fx.ts'
import { makeHybridBridge } from '../../src/hybrid.ts'
import { optionalPiAdapter } from '../../src/optional-pi.ts'
import { GO_TIER_MODELS } from '../../src/tier-policy.ts'
import { OwnerManager } from '../../src/owner.ts'
import { requirePin } from './pin.mjs'
import { PROFILES, TASKS, liveBridge, profileAuth, provisionRepo, runBridgeJob, runContinuation, toolchainPath } from './live-pilot.mjs'

const root = fileURLToPath(new URL('../../../../', import.meta.url))
const pin = requirePin()
const scratch = join(root, '.work/tmp')
const args = process.argv.slice(2)
const binary = args[0], mode = args[1], flags = new Set(args.slice(2))
if (!binary || !['multi', 'multi-pi', 'compaction'].includes(mode)) throw new Error('usage: live-followup.mjs <binary> <multi|multi-pi|compaction> [--continuation] [--direct] [--production-budget]')
const budget = { wall_ms: 900000, max_steps: flags.has('--production-budget') ? FX_DEFAULT_MAX_STEPS : 20 }
const binaryHash = createHash('sha256').update(readFileSync(binary)).digest('hex')
if (binaryHash !== pin.binary_sha256) throw new Error('FX binary does not match the checked-in release pin')

function proxyStreams(runRoot, targetOrigin) {
  const records = []
  const server = createServer(async (req, res) => {
    const chunks = []
    for await (const chunk of req) chunks.push(chunk)
    const raw = Buffer.concat(chunks).toString('utf8')
    const record = { index: records.length + 1, method: req.method, url: req.url, headers: Object.fromEntries(Object.entries(req.headers).map(([k, v]) => [k, k === 'authorization' ? '<redacted>' : v])), request: raw, status: null, chunks: [] }
    records.push(record)
    const upstream = https.request({ hostname: new URL(targetOrigin).hostname, port: 443, path: req.url, method: req.method, headers: { ...req.headers, host: new URL(targetOrigin).host, 'accept-encoding': 'identity' } }, response => {
      record.status = response.statusCode ?? null
      record.response_headers = response.headers
      res.writeHead(response.statusCode ?? 502, response.headers)
      response.on('data', chunk => { record.chunks.push(chunk.toString('utf8')); res.write(chunk) })
      response.on('end', () => res.end())
      response.on('error', () => res.end())
    })
    upstream.on('error', error => { record.upstream_error = String(error); if (!res.headersSent) res.writeHead(502, { 'content-type': 'text/plain' }); res.end('proxy: ' + String(error)) })
    req.on('aborted', () => upstream.destroy())
    upstream.end(raw)
  })
  return new Promise(resolve => server.listen(0, '127.0.0.1', () => resolve({
    base_url: `http://127.0.0.1:${server.address().port}/inference/go/openai/v1`,
    finish: () => { writeFileSync(join(runRoot, 'proxy-captures.json'), JSON.stringify(records, null, 2)); for (const record of records) writeFileSync(join(runRoot, `proxy-${record.index}.sse`), record.chunks.join('')); return { requests: records.length, captures: records.map(r => ({ index: r.index, status: r.status, bytes: r.chunks.join('').length, chunks: r.chunks.length, error: r.upstream_error ?? null })) } },
    close: () => { server.closeAllConnections(); return new Promise(r => server.close(r)) },
  })))
}

async function multiFollowup() {
  const profile = PROFILES['opencode-go']
  const runRoot = mkdtempSync(join(scratch, 'fx-followup-multi-'))
  const auth = profileAuth(profile, runRoot)
  if (!auth.ready) throw new Error('OpenCode Go auth unavailable: ' + auth.setup)
  auth.refresh()
  const direct = flags.has('--direct')
  const proxy = direct ? null : await proxyStreams(runRoot, 'https://opencode.ai')
  let owner = null
  try {
    const home = join(runRoot, 'home'), repo = join(home, 'repo')
    mkdirSync(home, { recursive: true })
    const base = provisionRepo(repo)
    const connection = proxy ? { ...profile.connection, base_url: proxy.base_url } : profile.connection
    const fx = makeFxAdapter({
      transport: 'acp', shell: pin.shell, binary, binarySha256: pin.binary_sha256, home, provider: profile.provider, connection,
      allowedCommands: ['python3', 'python3 *', 'node', 'node *', 'cargo', 'cargo *', 'git status*', 'git diff*', 'git log*', 'git show*'],
      wallMs: budget.wall_ms, maxSteps: budget.max_steps, pathEnv: toolchainPath(), secretEnvFiles: auth.secretEnvFiles,
      extraEnv: { CARGO_HOME: join(scratch, 'fx-live-cargo-home') },
    })
    const bridge = liveBridge(fx, profile.selections), ownerManager = new OwnerManager(bridge)
    owner = ownerManager
    await owner.ensureRepo(repo)
    const task = TASKS.find(item => item.key === 'multi')
    const result = await runBridgeJob(bridge, repo, 'fx-multi', task, base)
    let continuation = null
    if (flags.has('--continuation')) continuation = await runContinuation(bridge, owner, repo, join(repo, '.work', 'wt', 'fx-multi'), result)
    const captured = proxy ? proxy.finish() : { requests: null, captures: [], direct: true, note: 'fleet profile rejects custom endpoint, so no proxy capture' }
    const report = { mode, root: runRoot, task: 'multi', selection: profile.selections.worker, budget, result, continuation, proxy: captured }
    writeFileSync(join(runRoot, 'report.json'), JSON.stringify(report, null, 2))
    console.log(JSON.stringify(report, null, 2))
  } finally {
    if (owner) await owner.close().catch(() => {})
    if (proxy) await proxy.close().catch(() => {})
    if (auth.secretDir) rmSync(auth.secretDir, { recursive: true, force: true })
  }
}

/** The incumbent comparator: the same multi task and brief through the bridge on the Pi OpenCode Go worker pin. */
async function piMultiFollowup() {
  const runRoot = mkdtempSync(join(scratch, 'pi-followup-multi-'))
  let owner = null
  try {
    const home = join(runRoot, 'home'), repo = join(home, 'repo')
    mkdirSync(home, { recursive: true })
    const base = provisionRepo(repo)
    const bridge = makeHybridBridge(optionalPiAdapter(), undefined, () => ({ kind: 'pi-only', pi: [GO_TIER_MODELS.worker] }))
    owner = new OwnerManager(bridge)
    await owner.ensureRepo(repo)
    const task = TASKS.find(item => item.key === 'multi')
    const result = await runBridgeJob(bridge, repo, 'pi-multi', task, base)
    const report = { mode, root: runRoot, task: 'multi', selection: GO_TIER_MODELS.worker, result }
    writeFileSync(join(runRoot, 'report.json'), JSON.stringify(report, null, 2))
    console.log(JSON.stringify(report, null, 2))
  } finally {
    if (owner) await owner.close().catch(() => {})
  }
}

function parseTraceLines(logPath) {
  if (!existsSync(logPath)) return []
  return readFileSync(logPath, 'utf8').split('\n').filter(line => /context_compaction|compaction|stream_error|auto_compact/.test(line))
}

function sessionLogSummary(fxHome) {
  const sessions = join(fxHome, 'sessions/v2')
  const rows = [], ids = []
  if (existsSync(sessions)) for (const entry of readdirSync(sessions, { withFileTypes: true })) {
    if (!entry.isDirectory() || entry.name === '.tmp') continue
    ids.push(entry.name)
    const path = join(sessions, entry.name, 'log.jsonl')
    if (!existsSync(path)) continue
    for (const line of readFileSync(path, 'utf8').trim().split('\n')) {
      let value
      try { value = JSON.parse(line) } catch { continue }
      if (value.type === 'model_call' || String(value.kind ?? '').includes('compact') || String(value.type ?? '').includes('compact')) rows.push(value)
    }
  }
  return { sessions: ids, rows }
}

async function compactionJob() {
  const profile = PROFILES['opencode-go']
  const runRoot = mkdtempSync(join(scratch, 'fx-followup-compaction-'))
  const auth = profileAuth(profile, runRoot)
  if (!auth.ready) throw new Error('OpenCode Go auth unavailable: ' + auth.setup)
  auth.refresh()
  const home = join(runRoot, 'home'), repo = join(home, 'repo'), cwd = join(repo, '.work/wt/compaction'), fxHome = join(home, '.fx')
  mkdirSync(repo, { recursive: true }); mkdirSync(fxHome, { recursive: true })
  const git = (...gitArgs) => execFileSync('git', ['-C', repo, ...gitArgs], { encoding: 'utf8', timeout: 10000 }).trim()
  git('init', '-q'); git('config', 'user.name', 'Live Fixture'); git('config', 'user.email', 'live@example.com')
  const words = 'alpha beta gamma delta epsilon zeta eta theta iota kappa lambda mu nu xi omicron pi rho sigma tau upsilon phi chi psi omega\n'
  writeFileSync(join(repo, 'notes.txt'), words.repeat(900))
  writeFileSync(join(repo, '.gitignore'), '.work/\n')
  git('add', '.'); git('commit', '-qm', 'compaction fixture')
  writeFileSync(join(repo, '.git/info/exclude'), '/.work/\n')
  mkdirSync(join(repo, '.work/wt'), { recursive: true }); git('worktree', 'add', '-qb', 'compaction', cwd)
  const connection = { ...profile.connection, model_metadata: { 'deepseek-v4.1-flash': { context_window: 20000, max_output_tokens: 4096, supports_tool_use: true, reasoning_efforts: { high: { reasoning_effort: 'high' } } } } }
  const shellRules = Object.fromEntries(['git status*', 'git diff*'].map(command => [command, 'allow']))
  const settings = {
    auto_upgrade: false, cache_warming: false, session_titles: false, max_agent_steps: 6, auto_compact_percent: 10,
    provider: profile.provider, models: { [profile.provider]: 'deepseek-v4.1-flash' }, providers: { [profile.provider]: connection },
    permission: { '*': 'deny', read: 'allow', glob: 'allow', grep: 'allow', edit: 'allow', bash: shellRules, shell: shellRules, subagent: 'deny', toolbox: 'deny', web_fetch: 'deny', web_search: 'deny' },
    workspaces: { [cwd]: { enableAllProjectMcpServers: false } },
  }
  writeFileSync(join(fxHome, 'settings.json'), JSON.stringify(settings), { mode: 0o600 })
  const env = { HOME: home, PATH: toolchainPath() + ':/usr/sbin:/sbin', SHELL: pin.shell, FX_HOME: fxHome, FX_AUTO_UPGRADE: '0', FX_DISABLE_KEYCHAIN: '1', FX_HERDR: '0', FX_SOUND: 'off', FX_MAX_AGENT_STEPS: '6', TMPDIR: runRoot, LIVE_PROVIDER_TOKEN: readFileSync(auth.secretEnvFiles.LIVE_PROVIDER_TOKEN, 'utf8').trim(), LIVE_PROVIDER_SESSION: randomUUID() }
  const acpLog = join(runRoot, 'fx-acp.log'), errorsPath = join(runRoot, 'stderr.txt')
  const child = spawn(binary, ['acp', '--provider', profile.provider, '--model', 'deepseek-v4.1-flash', '--effort', 'high', '--log-file', acpLog], { cwd, env, detached: true, stdio: ['pipe', 'pipe', 'pipe'] })
  let stderr = ''
  child.stderr.setEncoding('utf8'); child.stderr.on('data', chunk => { stderr += chunk; writeFileSync(errorsPath, stderr) })
  let buffer = '', nextId = 0
  const pending = new Map()
  const events = []
  child.stdout.setEncoding('utf8')
  child.stdout.on('data', chunk => {
    buffer += chunk
    let index
    while ((index = buffer.indexOf('\n')) >= 0) {
      const line = buffer.slice(0, index); buffer = buffer.slice(index + 1)
      if (!line.trim()) continue
      let message
      try { message = JSON.parse(line) } catch { continue }
      if (message.id !== undefined && pending.has(message.id)) { pending.get(message.id)(message); pending.delete(message.id) }
      else if (message.method === 'session/update') events.push(message.params?.update)
    }
  })
  const send = (method, params) => new Promise(resolve => { const id = ++nextId; pending.set(id, resolve); child.stdin.write(JSON.stringify({ jsonrpc: '2.0', id, method, params }) + '\n') })
  const report = { mode, root: runRoot, settings: { context_window: 20000, max_output_tokens: 4096, auto_compact_percent: 10 }, events: 0 }
  try {
    const init = await send('initialize', { protocolVersion: 1, clientCapabilities: { fs: { readTextFile: false, writeTextFile: false }, terminal: false } })
    report.agent = init.result?.agentInfo
    const opened = await send('session/new', { cwd, mcpServers: [] })
    report.configOptions = Object.fromEntries((opened.result?.configOptions ?? []).map(option => [option.id, option.currentValue]))
    const sessionId = opened.result.sessionId
    report.session_id = sessionId
    const prompt = 'Read notes.txt completely with read_file. Then reply with the first word and the last word of the file in one short sentence. Do not edit files or run shell commands.'
    const response = await send('session/prompt', { sessionId, prompt: [{ type: 'text', text: prompt }] })
    report.prompt_response = response
    report.events = events.length
    report.final_text = events.filter(update => update?.sessionUpdate === 'agent_message_chunk').map(update => update.content?.text ?? '').join('')
    report.stop_reason = response.result?.stopReason ?? null
    report.acp_usage = response.result?.usage ?? null
    report.error = response.error ?? null
  } catch (error) { report.error = String(error) } finally {
    child.stdin.end()
    await new Promise(resolve => { const timer = setTimeout(() => { try { process.kill(-child.pid, 'SIGKILL') } catch {} resolve() }, 3000); child.once('close', () => { clearTimeout(timer); resolve() }) })
  }
  report.stderr_tail = stderr.slice(-4000)
  report.trace_lines = parseTraceLines(acpLog)
  const log = sessionLogSummary(fxHome)
  report.sessions = log.sessions
  report.model_calls = log.rows.filter(row => row.type === 'model_call').map(row => ({ purpose: row.data?.purpose, outcome: row.data?.outcome, failure: row.data?.failure, input_tokens: row.data?.input_tokens, output_tokens: row.data?.output_tokens, cache_read_tokens: row.data?.cache_read_tokens, reasoning_tokens: row.data?.reasoning_tokens }))
  report.compaction_records = log.rows.filter(row => row.type !== 'model_call')
  const fields = ['input_tokens', 'output_tokens', 'cache_read_tokens', 'cache_write_tokens', 'reasoning_tokens']
  const sumRows = rows => Object.fromEntries(fields.map(field => [field, rows.reduce((total, row) => total + (typeof row[field] === 'number' ? row[field] : 0), 0)]))
  const turn = report.model_calls.filter(row => row.purpose === 'turn')
  report.turn_usage_sum = sumRows(turn)
  report.all_usage_sum = sumRows(report.model_calls)
  report.compaction_calls = report.model_calls.filter(row => row.purpose !== 'turn')
  const acpFields = { inputTokens: 'input_tokens', outputTokens: 'output_tokens', cacheReadTokens: 'cache_read_tokens', cacheWriteTokens: 'cache_write_tokens', reasoningTokens: 'reasoning_tokens' }
  report.usage_reconciles_to_turns = report.acp_usage != null && Object.entries(acpFields).every(([acpKey, rowKey]) => (report.acp_usage[acpKey] ?? null) === (report.turn_usage_sum[rowKey] || null))
  report.automatic_compaction_ran = report.compaction_calls.some(row => row.purpose === 'compaction') && log.rows.some(row => row.kind === 'compacted')
  writeFileSync(join(runRoot, 'report.json'), JSON.stringify(report, null, 2))
  console.log(JSON.stringify(report, null, 2))
  if (auth.secretDir) rmSync(auth.secretDir, { recursive: true, force: true })
}

if (mode === 'multi') await multiFollowup()
else if (mode === 'multi-pi') await piMultiFollowup()
else await compactionJob()
