import { createHash } from 'node:crypto'
import { createServer } from 'node:http'
import { spawn, spawnSync, execFileSync } from 'node:child_process'
import { chmodSync, existsSync, mkdirSync, mkdtempSync, readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { pathToFileURL, fileURLToPath } from 'node:url'
import { FX_TARGET, pin } from './pin.mjs'
import { installSignalGuard } from './cache-runtime.mjs'

const root = fileURLToPath(new URL('../../../../', import.meta.url))
let activeGuard = null

function sha256(value) {
  return createHash('sha256').update(value).digest('hex')
}

function sseFinal(model, index) {
  const base = { id: 'resp-' + index, object: 'chat.completion.chunk', model }
  const chunks = [
    { ...base, choices: [{ index: 0, delta: { role: 'assistant', content: 'affinity fixture complete' }, finish_reason: 'stop' }] },
    { ...base, choices: [], usage: { prompt_tokens: 10, completion_tokens: 5, total_tokens: 15 } },
  ]
  return chunks.map(chunk => 'data: ' + JSON.stringify(chunk) + '\n\n').join('') + 'data: [DONE]\n\n'
}

function sseTool(model, index, callIndex) {
  const base = { id: 'resp-' + index, object: 'chat.completion.chunk', model }
  const chunks = [
    { ...base, choices: [{ index: 0, delta: { role: 'assistant', tool_calls: [{ index: 0, id: 'call_' + callIndex, type: 'function', function: { name: 'read_file', arguments: '{"path":"a.txt"}' } }] }, finish_reason: 'tool_calls' }] },
    { ...base, choices: [], usage: { prompt_tokens: 10, completion_tokens: 5, total_tokens: 15 } },
  ]
  return chunks.map(chunk => 'data: ' + JSON.stringify(chunk) + '\n\n').join('') + 'data: [DONE]\n\n'
}

function lastUserContent(body) {
  for (let index = (body.messages?.length ?? 0) - 1; index >= 0; index--) {
    if (body.messages[index]?.role === 'user') return String(body.messages[index].content ?? '')
  }
  return ''
}

function spawnFx(binary, args, { cwd, env }) {
  return new Promise(resolve => {
    if (activeGuard?.interrupted) {
      resolve({ code: null, signal: activeGuard.interrupted, stdout: '', stderr: 'interrupted', json: null, timedOut: false })
      return
    }
    const child = spawn(binary, args, { cwd, env, detached: true, stdio: ['ignore', 'pipe', 'pipe'] })
    activeGuard?.track(child)
    let stdout = '', stderr = '', timedOut = false
    child.stdout.on('data', chunk => { stdout += chunk; if (stdout.length > 4 * 1024 * 1024) killGroup(child.pid, 'SIGKILL') })
    child.stderr.on('data', chunk => { stderr += chunk; if (stderr.length > 1024 * 1024) killGroup(child.pid, 'SIGKILL') })
    const timer = setTimeout(() => { timedOut = true; killGroup(child.pid, 'SIGKILL') }, 30000)
    child.once('close', (code, signal) => {
      clearTimeout(timer)
      let json = null
      try { json = JSON.parse(stdout) } catch { }
      resolve({ code, signal, stdout, stderr, json, timedOut })
    })
  })
}

function killGroup(pid, signal) {
  try { process.kill(-pid, signal); return } catch { }
  try { process.kill(pid, signal) } catch { }
}

async function runAcp(binary, env, cwd, port) {
  if (activeGuard?.interrupted) return { error: 'interrupted' }
  const child = spawn(binary, ['acp', '--provider', 'fixture', '--model', 'fixture-model', '--effort', 'high'], { cwd, env, detached: true, stdio: ['pipe', 'pipe', 'pipe'] })
  activeGuard?.track(child)
  let buffer = '', nextId = 0, stderr = ''
  const pending = new Map()
  child.once('close', (code, signal) => {
    for (const [id, resolve] of pending) {
      pending.delete(id)
      resolve({ id, error: { code: -32000, message: `ACP process exited ${code ?? signal}` } })
    }
  })
  child.stderr.setEncoding('utf8')
  child.stderr.on('data', chunk => { stderr += chunk })
  child.stdout.setEncoding('utf8')
  child.stdout.on('data', chunk => {
    buffer += chunk
    let index
    while ((index = buffer.indexOf('\n')) >= 0) {
      const line = buffer.slice(0, index)
      buffer = buffer.slice(index + 1)
      if (!line.trim()) continue
      let message
      try { message = JSON.parse(line) } catch { continue }
      if (message.id !== undefined && pending.has(message.id)) {
        pending.get(message.id)(message)
        pending.delete(message.id)
      }
    }
  })
  const send = (method, params) => new Promise((resolve, reject) => {
    const id = ++nextId
    const timer = setTimeout(() => { pending.delete(id); reject(new Error('ACP timeout waiting for ' + method)) }, 20000)
    pending.set(id, message => { clearTimeout(timer); resolve(message) })
    child.stdin.write(JSON.stringify({ jsonrpc: '2.0', id, method, params }) + '\n')
  })
  try {
    const initialize = await send('initialize', { protocolVersion: 1, clientCapabilities: { fs: { readTextFile: false, writeTextFile: false }, terminal: false } })
    if (initialize.error) throw new Error('ACP initialize failed: ' + JSON.stringify(initialize.error))
    const sessionA = await send('session/new', { cwd, mcpServers: [] })
    if (sessionA.error) throw new Error('ACP session/new failed: ' + JSON.stringify(sessionA.error))
    const promptA1 = await send('session/prompt', { sessionId: sessionA.result.sessionId, prompt: [{ type: 'text', text: 'acp affinity a1' }] })
    const promptA2 = await send('session/prompt', { sessionId: sessionA.result.sessionId, prompt: [{ type: 'text', text: 'acp affinity a2' }] })
    const sessionB = await send('session/new', { cwd, mcpServers: [] })
    if (sessionB.error) throw new Error('ACP second session/new failed: ' + JSON.stringify(sessionB.error))
    const promptB1 = await send('session/prompt', { sessionId: sessionB.result.sessionId, prompt: [{ type: 'text', text: 'acp affinity b1' }] })
    for (const [name, response] of [['a1', promptA1], ['a2', promptA2], ['b1', promptB1]]) {
      if (response.error) throw new Error(`ACP prompt ${name} failed: ` + JSON.stringify(response.error))
    }
    return { session_ids: [sessionA.result.sessionId, sessionB.result.sessionId], prompts: 3, stderr }
  } finally {
    child.stdin.end()
    await new Promise(resolve => {
      const timer = setTimeout(() => { killGroup(child.pid, 'SIGKILL'); resolve() }, 3000)
      child.once('close', () => { clearTimeout(timer); resolve() })
    })
  }
}

export async function runCacheAffinityCheck(options = {}) {
  const binary = options.binary ?? process.env.FX_BIN ?? join(root, '.work/tmp/fx-spike', FX_TARGET, 'installed-home/.local/bin/fx')
  if (!pin) throw new Error('No pinned FX artifact for ' + FX_TARGET)
  if (!existsSync(binary)) throw new Error('Pinned FX missing; run npm --prefix tools/pi-subagent-bridge run spike:fx -- --setup')
  const binaryHash = sha256(readFileSync(binary))
  if (binaryHash !== pin.binary_sha256) throw new Error('FX binary does not match the checked-in release pin')
  const scratchRoot = join(root, '.work/tmp')
  mkdirSync(scratchRoot, { recursive: true })
  const runRoot = mkdtempSync(join(scratchRoot, 'fx-cache-affinity-'))
  const home = join(runRoot, 'home'), profile = join(home, '.fx'), repo = join(home, 'repo')
  for (const directory of [home, profile, repo]) mkdirSync(directory, { recursive: true })
  writeFileSync(join(repo, 'a.txt'), 'affinity fixture file\n')
  const countPath = join(runRoot, 'auth-invocations.count')
  const logPath = join(runRoot, 'auth-invocations.log')
  const helperPath = join(runRoot, 'auth-helper.sh')
  writeFileSync(helperPath, `#!/bin/sh
set -eu
count=0
if [ -f ${JSON.stringify(countPath)} ]; then count=$(cat ${JSON.stringify(countPath)}); fi
count=$((count + 1))
printf '%s\\n' "$count" > ${JSON.stringify(countPath)}
printf '%s\\n' "$$" >> ${JSON.stringify(logPath)}
printf '{"token":"fixture-token","headers":{"x-opencode-session":"fixture-session-%s"}}\\n' "$count"
`)
  chmodSync(helperPath, 0o755)
  const requests = []
  let currentPhase = 'init'
  const counts = new Map()
  const scripts = new Map()
  const actionsFor = (body) => {
    const prompt = lastUserContent(body)
    const key = currentPhase + '|' + prompt
    const sequence = scripts.get(key)
    if (sequence) {
      const step = counts.get(key) ?? 0
      counts.set(key, step + 1)
      const action = sequence[step]
      if (!action) throw new Error('request budget exceeded in ' + currentPhase)
      return action
    }
    if (currentPhase === 'acp') return { final: true }
    throw new Error('unscripted request in ' + currentPhase + ' for ' + JSON.stringify(prompt))
  }
  const server = createServer(async (req, res) => {
    try {
      let raw = ''
      for await (const chunk of req) raw += chunk
      const body = JSON.parse(raw)
      const record = { index: requests.length + 1, phase: currentPhase, headers: req.headers, body }
      requests.push(record)
      const action = actionsFor(body)
      res.writeHead(200, { 'content-type': 'text/event-stream' })
      res.end(action.final ? sseFinal(body.model, record.index) : sseTool(body.model, record.index, record.index))
    } catch (error) {
      res.writeHead(500, { 'content-type': 'text/plain' })
      res.end('fixture error: ' + String(error))
    }
  })
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve))
  const settings = {
    auto_upgrade: false,
    cache_warming: false,
    session_titles: false,
    max_agent_steps: 10,
    provider: 'fixture',
    models: { fixture: 'fixture-model' },
    providers: {
      fixture: {
        protocol: 'openai-chat-completions',
        base_url: `http://127.0.0.1:${server.address().port}/v1`,
        auth: { type: 'command', command: [helperPath] },
        model_metadata: { 'fixture-model': { context_window: 32768, max_output_tokens: 2048, supports_tool_use: true, reasoning_efforts: { high: { reasoning_effort: 'high' } } } },
      },
    },
    permission: { '*': 'deny', read: 'allow', edit: 'deny', write: 'deny', shell: 'deny', bash: 'deny', toolbox: 'deny', subagent: 'deny', web_fetch: 'deny', web_search: 'deny' },
    workspaces: { [repo]: { enableAllProjectMcpServers: false } },
  }
  writeFileSync(join(profile, 'settings.json'), JSON.stringify(settings))
  const env = {
    PATH: '/usr/bin:/bin',
    HOME: home,
    FX_HOME: profile,
    FX_AUTO_UPGRADE: '0',
    FX_DISABLE_KEYCHAIN: '1',
    FX_HERDR: '0',
    FX_SOUND: 'off',
    SHELL: '/bin/sh',
    TMPDIR: runRoot,
  }
  function invocationCount() {
    return existsSync(countPath) ? Number(readFileSync(countPath, 'utf8').trim()) : 0
  }
  async function run(phase, prompt, extraArgs = []) {
    currentPhase = phase
    scripts.set(phase + '|' + prompt, [{ tool: true }, { final: true }])
    const start = requests.length
    const before = invocationCount()
    const child = await spawnFx(binary, ['ask', '--json', '--provider', 'fixture', '--model', 'fixture-model', '--effort', 'high', '--config', 'max_agent_steps=10', ...extraArgs, '--', prompt], { cwd: repo, env })
    const records = requests.slice(start)
    return { child, records, helperInvocations: invocationCount() - before }
  }
  const report = {
    script: 'cache-affinity.mjs',
    started_at: new Date().toISOString(),
    pin: { version: pin.version, binary_sha256: binaryHash },
    run_root: runRoot,
    loopback: {},
    generated_helper: null,
    failures: [],
    verdict: null,
  }
  function fail(message) { report.failures.push(message) }
  const guard = installSignalGuard('cache-affinity')
  activeGuard = guard
  try {
    const baseline = await run('baseline', 'affinity baseline session')
    const baselineHeader = baseline.records[0]?.headers['x-opencode-session'] ?? null
    report.loopback.baseline = {
      exit_code: baseline.child.code,
      session_id: baseline.child.json?.session_id ?? null,
      helper_invocations: baseline.helperInvocations,
      requests: baseline.records.map(record => ({ index: record.index, header: record.headers['x-opencode-session'] ?? null })),
      stable_across_turns: baseline.records.length > 1 && baseline.records.every(record => (record.headers['x-opencode-session'] ?? null) === baselineHeader),
    }
    if (baseline.child.code !== 0) fail('baseline exit ' + baseline.child.code + ': ' + baseline.child.stderr.slice(0, 500))
    if (baseline.records.length !== 2) fail('baseline expected 2 requests, got ' + baseline.records.length)
    if (!report.loopback.baseline.stable_across_turns) fail('baseline session header unstable across turns')
    if (baseline.helperInvocations !== 1) fail('baseline helper invoked ' + baseline.helperInvocations + ' times, expected 1 per process')

    const fresh = await run('fresh', 'affinity fresh session')
    const freshHeader = fresh.records[0]?.headers['x-opencode-session'] ?? null
    report.loopback.fresh_process = {
      exit_code: fresh.child.code,
      session_id: fresh.child.json?.session_id ?? null,
      helper_invocations: fresh.helperInvocations,
      requests: fresh.records.map(record => ({ index: record.index, header: record.headers['x-opencode-session'] ?? null })),
      stable_across_turns: fresh.records.length > 1 && fresh.records.every(record => (record.headers['x-opencode-session'] ?? null) === freshHeader),
      same_header_as_baseline: freshHeader === baselineHeader,
    }
    if (fresh.child.code !== 0) fail('fresh exit ' + fresh.child.code + ': ' + fresh.child.stderr.slice(0, 500))
    if (fresh.helperInvocations !== 1) fail('fresh helper invoked ' + fresh.helperInvocations + ' times, expected 1 per process')
    if (freshHeader === baselineHeader) fail('fresh process reused baseline header unexpectedly')

    const resume = await run('resume', 'affinity resume prompt', ['--resume', baseline.child.json?.session_id])
    const resumeHeader = resume.records[0]?.headers['x-opencode-session'] ?? null
    report.loopback.resume_new_process = {
      exit_code: resume.child.code,
      original_session_id: baseline.child.json?.session_id ?? null,
      returned_session_id: resume.child.json?.session_id ?? null,
      session_id_retained: resume.child.json?.session_id === baseline.child.json?.session_id,
      helper_invocations: resume.helperInvocations,
      requests: resume.records.map(record => ({ index: record.index, header: record.headers['x-opencode-session'] ?? null })),
      stable_across_resume_turns: resume.records.length > 1 && resume.records.every(record => (record.headers['x-opencode-session'] ?? null) === resumeHeader),
      same_header_as_baseline: resumeHeader === baselineHeader,
    }
    if (resume.child.code !== 0) fail('resume exit ' + resume.child.code + ': ' + resume.child.stderr.slice(0, 500))
    if (resume.helperInvocations !== 1) fail('resume helper invoked ' + resume.helperInvocations + ' times, expected 1 per process')
    if (!report.loopback.resume_new_process.session_id_retained) fail('resume did not retain native session id')
    if (!report.loopback.resume_new_process.stable_across_resume_turns) fail('resume session header unstable across resumed turns')

    currentPhase = 'acp'
    const acpStart = requests.length
    const acpBefore = invocationCount()
    let acpResult
    try {
      acpResult = await runAcp(binary, env, repo, server.address().port)
    } catch (error) {
      acpResult = { error: String(error) }
      fail('ACP scenario failed: ' + String(error))
    }
    const acpRecords = requests.slice(acpStart)
    const acpHeaders = acpRecords.map(record => record.headers['x-opencode-session'] ?? null)
    report.loopback.acp_multi_session_one_process = {
      ...acpResult,
      helper_invocations: invocationCount() - acpBefore,
      requests: acpRecords.map(record => ({ index: record.index, header: record.headers['x-opencode-session'] ?? null })),
      same_header_across_sessions_and_prompts: acpHeaders.length === 3 && acpHeaders.every(header => header === acpHeaders[0]),
    }
    if (report.loopback.acp_multi_session_one_process.helper_invocations !== 1) fail('ACP helper invoked ' + report.loopback.acp_multi_session_one_process.helper_invocations + ' times, expected 1 per process')
    if (!report.loopback.acp_multi_session_one_process.same_header_across_sessions_and_prompts) fail('ACP header changed within one process across sessions/prompts')
  } finally {
    server.closeAllConnections()
    await new Promise(resolve => server.close(resolve))
    activeGuard = null
    guard.finish()
  }

  const settingsPath = join(root, 'tools/sync/fx-settings.json')
  try {
    const settings = JSON.parse(readFileSync(settingsPath, 'utf8'))
    const command = settings?.providers?.['opencode-go']?.auth?.command
    if (!Array.isArray(command) || command.length === 0) throw new Error('generated auth command missing')
    const runCommand = () => spawnSync(command[0], command.slice(1), { encoding: 'utf8', timeout: 15000, env: process.env })
    const first = runCommand(), second = runCommand()
    const decode = result => {
      if (result.status !== 0) throw new Error('generated helper exit ' + result.status + ': ' + result.stderr.slice(0, 300))
      const value = JSON.parse(result.stdout)
      const token = String(value.token ?? '')
      return { session: value.headers?.['x-opencode-session'] ?? null, token_sha256: sha256(token), token_length: token.length }
    }
    const a = decode(first), b = decode(second)
    report.generated_helper = {
      command_sha256: sha256(JSON.stringify(command)),
      invocations: 2,
      invocation_1: a,
      invocation_2: b,
      values_differ: a.session !== b.session && a.session !== null && b.session !== null,
      uuid_shape: [a.session, b.session].map(value => typeof value === 'string' && /^[0-9a-fA-F-]{36}$/.test(value)),
    }
  } catch (error) {
    report.generated_helper = { error: String(error) }
    fail('generated helper probe failed: ' + String(error))
  }

  report.finding = {
    within_process_turns_stable: report.loopback.baseline?.stable_across_turns === true,
    helper_cached_per_fx_process: [report.loopback.baseline?.helper_invocations, report.loopback.fresh_process?.helper_invocations, report.loopback.resume_new_process?.helper_invocations, report.loopback.acp_multi_session_one_process?.helper_invocations].every(value => value === 1),
    fresh_process_new_header: report.loopback.fresh_process?.same_header_as_baseline === false,
    resume_new_process_new_header: report.loopback.resume_new_process?.same_header_as_baseline === false,
    acp_sessions_share_one_header_in_one_process: report.loopback.acp_multi_session_one_process?.same_header_across_sessions_and_prompts === true,
    generated_helper_mints_fresh_uuid_per_invocation: report.generated_helper?.values_differ === true,
  }
  report.verdict = report.failures.length === 0 ? 'pass' : 'fail'
  const outputPath = options.output ?? join(scratchRoot, 'fx-cache-affinity.json')
  writeFileSync(outputPath, JSON.stringify(report, null, 2))
  report.output_path = outputPath
  return report
}

const USAGE = `Usage: node tools/pi-subagent-bridge/experiment/fx/cache-affinity.mjs [--output path]

Run loopback FX command-auth session-affinity checks against the pinned fixture.

Options:
  --output path  Write the JSON report to path
  -h, --help     Show this help

Signals: SIGINT/SIGTERM stop active children, clean up, and die by the signal (shell exit 130); a second signal forces exit.

Example:
  TMPDIR="$PWD/.work/tmp" node tools/pi-subagent-bridge/experiment/fx/cache-affinity.mjs`

async function main() {
  const args = process.argv.slice(2)
  if (args.includes('-h') || args.includes('--help')) {
    console.log(USAGE)
    return
  }
  let output
  for (let index = 0; index < args.length; index++) {
    if (args[index] === '--output') {
      output = args[++index]
      if (!output || output.startsWith('--')) {
        console.error('cache-affinity.mjs: --output requires a path\n\n' + USAGE)
        process.exitCode = 2
        return
      }
    } else {
      console.error(`cache-affinity.mjs: unknown argument ${args[index]}\n\n` + USAGE)
      process.exitCode = 2
      return
    }
  }
  const report = await runCacheAffinityCheck({ output })
  console.log(JSON.stringify({ verdict: report.verdict, output: report.output_path, finding: report.finding, failures: report.failures }, null, 2))
  if (report.failures.length) process.exitCode = 1
}

if (import.meta.url === pathToFileURL(process.argv[1] ?? '').href) await main()
