import assert from 'node:assert/strict'
import { createHash } from 'node:crypto'
import { createServer } from 'node:http'
import { execFileSync, spawn } from 'node:child_process'
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { requirePin } from './pin.mjs'

const root = fileURLToPath(new URL('../../../../', import.meta.url))
const binary = process.argv[2]
if (!binary) throw new Error('usage: stream-conflict-repro.mjs <path-to-pinned-fx-binary>')
const pin = requirePin()
const sha = createHash('sha256').update(readFileSync(binary)).digest('hex')
if (sha !== pin.binary_sha256) throw new Error('FX binary does not match the checked-in release pin')

const scratch = join(root, '.work/tmp')
mkdirSync(scratch, { recursive: true })
const runRoot = mkdtempSync(join(scratch, 'fx-conflict-repro-'))
const home = join(runRoot, 'home'), repo = join(home, 'repo'), cwd = join(repo, '.work/wt/pilot'), profile = join(home, '.fx')
mkdirSync(repo, { recursive: true }); mkdirSync(profile, { recursive: true })
const git = (...args) => execFileSync('git', ['-C', repo, ...args], { encoding: 'utf8', timeout: 10000 }).trim()
git('init', '-q'); git('config', 'user.name', 'Fixture'); git('config', 'user.email', 'fixture@example.com')
writeFileSync(join(repo, 'a.txt'), 'fixture\n')
git('add', '.'); git('commit', '-qm', 'fixture')
writeFileSync(join(repo, '.git/info/exclude'), '/.work/\n')
mkdirSync(join(repo, '.work/wt'), { recursive: true }); git('worktree', 'add', '-qb', 'pilot', cwd)

const base = { id: 'resp-1', object: 'chat.completion.chunk', model: 'fixture-model' }
const text = { ...base, choices: [{ index: 0, delta: { role: 'assistant', content: 'partial assistant text' } }] }
const stop = (extra = {}) => ({ ...base, ...extra, choices: [{ index: 0, delta: {}, finish_reason: 'stop' }] })
const usage = { ...base, choices: [], usage: { prompt_tokens: 10, completion_tokens: 5, total_tokens: 15 } }
const toolStart = { ...base, choices: [{ index: 0, delta: { role: 'assistant', tool_calls: [{ index: 0, id: 'call-a', type: 'function', function: { name: 'read_file', arguments: '{"path":"a.txt"}' } }] } }] }
const CASES = {
  'changed-response-model': [text, stop({ model: 'other-model' }), usage, '[DONE]'],
  'changed-response-id': [text, stop({ id: 'resp-2' }), usage, '[DONE]'],
  'changed-tool-call-id': [toolStart, { ...base, choices: [{ index: 0, delta: { tool_calls: [{ index: 0, id: 'call-b' }] } }] }],
  'duplicate-tool-call-index': [{ ...base, choices: [{ index: 0, delta: { role: 'assistant', tool_calls: [{ index: 0, id: 'call-a', type: 'function', function: { name: 'read_file', arguments: '{"path":"a.txt"}' } }, { index: 0, id: 'call-b', type: 'function', function: { name: 'read_file', arguments: '{"path":"a.txt"}' } }] } }] }],
  'decreased-usage-count': [{ ...text, usage: { prompt_tokens: 10, completion_tokens: 5, total_tokens: 15 } }, { ...base, choices: [{ index: 0, delta: {}, finish_reason: 'stop' }], usage: { prompt_tokens: 10, completion_tokens: 2, total_tokens: 12 } }],
  'clean-stream': [text, stop(), usage, '[DONE]'],
}
let chunks = []
let requestCount = 0
const server = createServer(async (req, res) => {
  let raw = ''
  for await (const chunk of req) raw += chunk
  requestCount++
  const body = JSON.parse(raw)
  assert.equal(body.model, 'fixture-model')
  res.writeHead(200, { 'content-type': 'text/event-stream' })
  res.end(chunks.map(chunk => 'data: ' + (typeof chunk === 'string' ? chunk : JSON.stringify(chunk)) + '\n\n').join(''))
})
await new Promise(resolve => server.listen(0, '127.0.0.1', resolve))
const env = { PATH: '/usr/bin:/bin:/usr/sbin:/sbin', HOME: home, FX_HOME: profile, FX_AUTO_UPGRADE: '0', FX_DISABLE_KEYCHAIN: '1', FX_HERDR: '0', FX_SOUND: 'off', SHELL: '/bin/sh', TMPDIR: runRoot }
writeFileSync(join(profile, 'settings.json'), JSON.stringify({
  auto_upgrade: false, cache_warming: false, session_titles: false, max_agent_steps: 5,
  provider: 'fixture', models: { fixture: 'fixture-model' },
  providers: { fixture: { protocol: 'openai-chat-completions', base_url: `http://127.0.0.1:${server.address().port}/v1`, auth: { type: 'none' }, model_metadata: { 'fixture-model': { context_window: 32768, max_output_tokens: 2048, supports_tool_use: true, reasoning_efforts: { high: { reasoning_effort: 'high' } } } } } },
  permission: { '*': 'deny', read: 'allow', edit: 'allow', bash: 'deny', shell: 'deny', subagent: 'deny' },
  workspaces: { [cwd]: { enableAllProjectMcpServers: false } },
}))

function runCli(prompt) {
  return new Promise(resolve => {
    const child = spawn(binary, ['ask', '--json', '--provider', 'fixture', '--model', 'fixture-model', '--effort', 'high', '--config', 'max_agent_steps=5', '--', prompt], { cwd, env, stdio: ['ignore', 'pipe', 'pipe'] })
    let stdout = '', stderr = ''
    child.stdout.on('data', chunk => { stdout += chunk }); child.stderr.on('data', chunk => { stderr += chunk })
    child.once('close', code => resolve({ code, stdout, stderr }))
  })
}

async function runAcp(prompt) {
  const child = spawn(binary, ['acp', '--provider', 'fixture', '--model', 'fixture-model', '--effort', 'high'], { cwd, env, stdio: ['pipe', 'pipe', 'pipe'] })
  let buffer = '', nextId = 0, stderr = ''
  const pending = new Map()
  child.stderr.on('data', chunk => { stderr += chunk })
  child.stdout.setEncoding('utf8')
  child.stdout.on('data', chunk => {
    buffer += chunk
    let index
    while ((index = buffer.indexOf('\n')) >= 0) {
      const line = buffer.slice(0, index); buffer = buffer.slice(index + 1)
      if (!line.trim()) continue
      const message = JSON.parse(line)
      if (message.id !== undefined && pending.has(message.id)) { pending.get(message.id)(message); pending.delete(message.id) }
    }
  })
  const send = (method, params) => new Promise(resolve => { const id = ++nextId; pending.set(id, resolve); child.stdin.write(JSON.stringify({ jsonrpc: '2.0', id, method, params }) + '\n') })
  const init = await send('initialize', { protocolVersion: 1, clientCapabilities: { fs: { readTextFile: false, writeTextFile: false }, terminal: false } })
  const opened = await send('session/new', { cwd, mcpServers: [] })
  const response = await send('session/prompt', { sessionId: opened.result.sessionId, prompt: [{ type: 'text', text: prompt }] })
  child.stdin.end()
  await new Promise(resolve => child.once('close', resolve))
  return { agent: init.result?.agentInfo, error: response.error ?? null, stopReason: response.result?.stopReason ?? null, stderr }
}

const report = { version: pin.version, binary_sha256: sha, root: runRoot, cli: {}, acp: null }
try {
  for (const [name, stream] of Object.entries(CASES)) {
    chunks = stream; requestCount = 0
    const { code, stdout, stderr } = await runCli('stream conflict fixture')
    const result = JSON.parse(stdout)
    if (name === 'clean-stream') {
      assert.equal(code, 0, stderr)
      assert.equal(result.error, undefined)
    } else {
      assert.equal(code, 1, `${name}: ${stdout} ${stderr}`)
      assert.equal(result.error, 'ConflictingIdentity', `${name}: ${stdout} ${stderr}`)
    }
    report.cli[name] = { provider_requests: requestCount, exit_code: code, error: result.error ?? null, partial: result.partial ?? false, final_output: result.final_output ?? null, stderr }
  }
  chunks = CASES['changed-response-model']; requestCount = 0
  report.acp = await runAcp('acp stream conflict fixture')
  assert.equal(report.acp.agent?.version, pin.version)
  assert.deepEqual(report.acp.error, { code: -32603, message: 'ConflictingIdentity' })
  console.log(JSON.stringify(report, null, 2))
} finally {
  server.closeAllConnections()
  await new Promise(resolve => server.close(resolve))
  rmSync(runRoot, { recursive: true, force: true })
}
