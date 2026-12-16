import { execFileSync } from 'node:child_process'
import { existsSync, mkdirSync, readdirSync, readFileSync, writeFileSync } from 'node:fs'
import { randomUUID } from 'node:crypto'
import { join } from 'node:path'
import {
  FX_BINARY, PI_BINARY, SCRATCH_ROOT, ensureScratch, killGroup, parseJsonLines,
  prepareFxWorker, preparePiWorker, round, runWorker, runtimeIdentity, sleep,
  startFixtureServer, textResponse, toolResponse,
} from './bench-lib.mjs'

const argv = process.argv.slice(2)
const runRoot = ensureScratch()
const identity = runtimeIdentity()
const PROMPT = 'Reply with the exact word RESUMED.'
const FILES = { 'arithmetic.py': 'def add(a, b):\n    return a - b\n', 'check.py': 'from arithmetic import add\nassert add(2, 3) == 5\nprint("check passed")\n' }
const SLOW = 'import os, pathlib\npathlib.Path("partial-write").write_text("preserve this edit")\npathlib.Path("tool.pid").write_text(str(os.getpid()))\npathlib.Path("tool-ready").write_text("ready")\nwith open("gate", "rb") as gate: gate.read(1)\npathlib.Path("late-write").write_text("late")\n'
const SHELL_RULES = { 'python3 slow.py': 'allow' }

function toolCall(harness, path = 'arithmetic.py') {
  return harness === 'fx'
    ? { name: 'read_file', args: { path } }
    : { name: 'read', args: { path } }
}

function slowCall(harness) {
  return harness === 'fx'
    ? { name: 'shell', args: { action: 'run', command: 'python3 slow.py' } }
    : { name: 'bash', args: { command: 'python3 slow.py' } }
}

function prepare(harness, parent, port, { files = FILES, shellRules = SHELL_RULES, sessionId } = {}) {
  return harness === 'fx'
    ? prepareFxWorker(parent, { port, prompt: PROMPT, files, shellRules })
    : preparePiWorker(parent, { port, prompt: PROMPT, files, settingsOverrides: { retry: { enabled: true } }, sessionId })
}

function spawnSpec(harness, worker, extraArgs = []) {
  return harness === 'fx'
    ? { binary: FX_BINARY, args: worker.args(PROMPT, extraArgs), cwd: worker.work, env: worker.env }
    : { binary: PI_BINARY, args: worker.args(PROMPT, extraArgs), cwd: worker.work, env: worker.env }
}

function processState(pid) {
  try {
    const value = execFileSync('ps', ['-p', String(pid), '-o', 'stat='], { encoding: 'utf8', timeout: 1000, stdio: ['ignore', 'pipe', 'ignore'] }).trim()
    return value && !value.startsWith('Z') ? value : null
  } catch { return null }
}

async function waitFor(check, timeoutMs = 10000, intervalMs = 20) {
  const deadline = Date.now() + timeoutMs
  while (Date.now() < deadline) {
    const value = check()
    if (value) return value
    await sleep(intervalMs)
  }
  return null
}

function addGate(worker) {
  execFileSync('/usr/bin/mkfifo', [join(worker.work, 'gate')])
}

function fxSessionId(worker) {
  try {
    const dirs = readdirSync(join(worker.profile, 'sessions/v2'), { withFileTypes: true }).filter(entry => entry.isDirectory() && entry.name !== '.tmp')
    return dirs.length === 1 ? dirs[0].name : null
  } catch { return null }
}

function fxLogLines(worker) {
  const id = fxSessionId(worker)
  if (!id) return []
  try { return parseJsonLines(readFileSync(join(worker.profile, 'sessions/v2', id, 'log.jsonl'), 'utf8')) } catch { return [] }
}

async function cancelMidTool(harness) {
  const parent = join(runRoot, `cancel-${harness}`)
  mkdirSync(parent, { recursive: true })
  const server = await startFixtureServer(record => {
    const index = record.index
    const call = slowCall(harness)
    return index === 1
      ? toolResponse(record.body.model, `resp-${index}`, `call_${index}`, call.name, call.args)
      : textResponse(record.body.model, `resp-${index}`, 'UNEXPECTED second provider turn')
  })
  const worker = prepare(harness, parent, server.port, { files: { ...FILES, 'slow.py': SLOW } })
  addGate(worker)
  let child
  const runPromise = runWorker({ ...spawnSpec(harness, worker), timeoutMs: 20000, server, onSpawn: value => { child = value } })
  const ready = await waitFor(() => existsSync(join(worker.work, 'tool-ready')))
  if (!ready) {
    killGroup(child.pid, 'SIGKILL')
    await runPromise
    await server.close()
    return { scenario: 'cancel-mid-tool', harness, ok: false, error: 'tool did not start' }
  }
  const toolPid = Number(readFileSync(join(worker.work, 'tool.pid'), 'utf8'))
  const signalAt = performance.now()
  let graceful = true
  killGroup(child.pid, 'SIGTERM')
  let result = await Promise.race([runPromise.then(value => ({ value })), sleep(2000).then(() => null)])
  if (!result) {
    graceful = false
    killGroup(child.pid, 'SIGKILL')
    result = { value: await runPromise }
  }
  const exitMs = round(performance.now() - signalAt, 2)
  await sleep(500)
  const toolAliveAfter = processState(toolPid) !== null
  if (toolAliveAfter) { try { process.kill(toolPid, 'SIGKILL') } catch { } }
  killGroup(child.pid, 'SIGKILL')
  await server.close()
  const final = result.value
  return {
    scenario: 'cancel-mid-tool', harness, ok: true,
    signal: 'SIGTERM', graceful_exit_within_2000ms: graceful,
    exit_ms: exitMs, exit_code: final.code, exit_signal: final.signal,
    tool_alive_after_root_exit: toolAliveAfter,
    tool_process_cleaned: !toolAliveAfter,
    partial_write_preserved: existsSync(join(worker.work, 'partial-write')),
    late_write_created: existsSync(join(worker.work, 'late-write')),
    final_result_emitted: /"exit_code"\s*:\s*0/.test(final.stdout),
    provider_requests: server.requests.length,
    stdout_tail: final.stdout.slice(-400), stderr_tail: final.stderr.slice(-400),
  }
}

async function processDeathDuringTool(harness) {
  const parent = join(runRoot, `kill-tool-${harness}`)
  mkdirSync(parent, { recursive: true })
  const server = await startFixtureServer(record => {
    const call = slowCall(harness)
    return record.index === 1
      ? toolResponse(record.body.model, `resp-${record.index}`, `call_${record.index}`, call.name, call.args)
      : textResponse(record.body.model, `resp-${record.index}`, 'UNEXPECTED second turn')
  })
  const worker = prepare(harness, parent, server.port, { files: { ...FILES, 'slow.py': SLOW } })
  addGate(worker)
  let child
  const runPromise = runWorker({ ...spawnSpec(harness, worker), timeoutMs: 20000, server, onSpawn: value => { child = value } })
  const ready = await waitFor(() => existsSync(join(worker.work, 'tool-ready')))
  if (!ready) {
    killGroup(child.pid, 'SIGKILL')
    await runPromise
    await server.close()
    return { scenario: 'process-death-during-tool', harness, ok: false, error: 'tool did not start' }
  }
  const toolPid = Number(readFileSync(join(worker.work, 'tool.pid'), 'utf8'))
  try { process.kill(child.pid, 'SIGKILL') } catch { }
  const result = await runPromise
  await sleep(300)
  const orphanAlive = processState(toolPid) !== null
  if (orphanAlive) { try { process.kill(toolPid, 'SIGKILL') } catch { } }
  killGroup(child.pid, 'SIGKILL')
  await server.close()
  return {
    scenario: 'process-death-during-tool', harness, ok: true,
    root_killed_signal: result.signal, root_exit_code: result.code,
    tool_alive_after_root_sigkill: orphanAlive,
    tool_process_cleaned: !orphanAlive,
    post_kill_extra_provider_requests: Math.max(0, server.requests.length - 1),
  }
}

async function processDeathResume(harness) {
  const parent = join(runRoot, `kill-resume-${harness}`)
  mkdirSync(parent, { recursive: true })
  let releaseHeld
  const held = new Promise(resolve => { releaseHeld = resolve })
  let resumedBody = null
  const server = await startFixtureServer(record => {
    const call = toolCall(harness)
    if (record.index === 1) return toolResponse(record.body.model, `resp-${record.index}`, `call_${record.index}`, call.name, call.args)
    if (record.index === 2) return held.then(() => textResponse(record.body.model, `resp-${record.index}`, 'NEVER'))
    resumedBody = record.body
    return textResponse(record.body.model, `resp-${record.index}`, 'RESUMED')
  })
  const sessionId = harness === 'pi' ? randomUUID() : undefined
  const worker = prepare(harness, parent, server.port, { sessionId })
  let child
  const firstPromise = runWorker({ ...spawnSpec(harness, worker), timeoutMs: 20000, server, onSpawn: value => { child = value } })
  const reached = await waitFor(() => server.requests.length >= 2)
  if (!reached) {
    killGroup(child.pid, 'SIGKILL')
    await firstPromise
    await server.close()
    return { scenario: 'process-death-resume', harness, ok: false, error: 'second provider request not reached' }
  }
  await sleep(100)
  try { process.kill(child.pid, 'SIGKILL') } catch { }
  const firstResult = await firstPromise
  const nativeId = harness === 'fx' ? await waitFor(() => fxSessionId(worker), 2000) : sessionId
  const sessionFilePresent = harness === 'fx'
    ? nativeId !== null && existsSync(join(worker.profile, 'sessions/v2', nativeId, 'log.jsonl'))
    : readdirSync(worker.sessions).some(name => name.endsWith('.jsonl'))
  releaseHeld()
  const resumeExtra = harness === 'fx' ? ['--resume', nativeId] : []
  const resumeResult = await runWorker({ ...spawnSpec(harness, worker, resumeExtra), timeoutMs: 20000, server })
  const resumedMessages = resumedBody?.messages ?? []
  const toolHistoryPresent = resumedMessages.some(message => message.role === 'tool')
  const fileContentPresent = JSON.stringify(resumedMessages).includes('def add')
  await server.close()
  return {
    scenario: 'process-death-resume', harness, ok: true,
    killed_signal: firstResult.signal, killed_exit_code: firstResult.code,
    session_id: nativeId, session_persisted_after_kill: sessionFilePresent,
    resume_exit_code: resumeResult.code, resume_signal: resumeResult.signal,
    resumed_output_contains_proof: resumeResult.stdout.includes('RESUMED'),
    resumed_provider_requests: server.requests.length,
    resumed_message_count: resumedMessages.length,
    resumed_tool_history_present: toolHistoryPresent,
    resumed_file_content_present: fileContentPresent,
    resume_error_tail: resumeResult.code === 0 ? '' : (resumeResult.stderr + resumeResult.stdout).slice(-600),
  }
}

async function providerExhaustion(harness) {
  const parent = join(runRoot, `exhaust-${harness}`)
  mkdirSync(parent, { recursive: true })
  const body = JSON.stringify({ type: 'GoUsageLimitError', message: 'usage limit reached (monthly, resets in 14d)' })
  const server = await startFixtureServer(() => ({ status: 429, headers: { 'content-type': 'application/json', 'retry-after': '60' }, text: body }))
  const worker = prepare(harness, parent, server.port)
  const budgetMs = harness === 'fx' ? 6000 : 15000
  const result = await runWorker({ ...spawnSpec(harness, worker), timeoutMs: budgetMs, server })
  const logLines = harness === 'fx' ? fxLogLines(worker) : []
  const quotaLogged = logLines.some(line => JSON.stringify(line).includes('"failure":"quota"') || JSON.stringify(line).includes('"failure": "quota"'))
  const combined = result.stdout + '\n' + result.stderr
  const quotaClassified = /GoUsageLimitError|quota|usage limit|429/i.test(combined)
  let piMessages = []
  if (harness === 'pi') {
    piMessages = parseJsonLines(result.stdout).filter(event => event.type === 'message_end' && event.message?.role === 'assistant')
      .map(event => ({ stopReason: event.message.stopReason, errorMessage: event.message.errorMessage ?? null }))
  }
  await server.close()
  return {
    scenario: 'provider-exhaustion', harness, ok: true,
    response_status: 429, response_body: body,
    exited_within_budget: !result.timedOut, timed_out: result.timedOut,
    elapsed_ms: round(result.totalMs, 2), exit_code: result.code, exit_signal: result.signal,
    provider_requests: server.requests.length,
    quota_text_classified: quotaClassified, quota_failure_logged: quotaLogged,
    candidate_failure_logged: logLines.some(line => /"failure"/.test(JSON.stringify(line))),
    pi_assistant_errors: piMessages,
    stdout_tail: result.stdout.slice(-600), stderr_tail: result.stderr.slice(-600),
  }
}

const report = {
  script: 'bench-recovery.mjs',
  command: 'node tools/pi-subagent-bridge/experiment/fx/bench-recovery.mjs ' + argv.join(' '),
  started_at: new Date().toISOString(),
  identity,
  scenarios: [],
}
if (argv.includes('--only')) {
  const only = argv[argv.indexOf('--only') + 1]
  if (only === 'cancel') for (const harness of ['fx', 'pi']) report.scenarios.push(await cancelMidTool(harness))
  else if (only === 'kill-tool') for (const harness of ['fx', 'pi']) report.scenarios.push(await processDeathDuringTool(harness))
  else if (only === 'kill-resume') for (const harness of ['fx', 'pi']) report.scenarios.push(await processDeathResume(harness))
  else if (only === 'exhaust') for (const harness of ['fx', 'pi']) report.scenarios.push(await providerExhaustion(harness))
  else throw new Error('unknown --only ' + only)
} else {
  for (const harness of ['fx', 'pi']) report.scenarios.push(await cancelMidTool(harness))
  for (const harness of ['fx', 'pi']) report.scenarios.push(await processDeathDuringTool(harness))
  for (const harness of ['fx', 'pi']) report.scenarios.push(await processDeathResume(harness))
  for (const harness of ['fx', 'pi']) report.scenarios.push(await providerExhaustion(harness))
}
report.finished_at = new Date().toISOString()
const outputPath = join(SCRATCH_ROOT, 'fx-bench-recovery.json')
writeFileSync(outputPath, JSON.stringify(report, null, 2))
console.log(JSON.stringify({ report: outputPath, identity, scenarios: report.scenarios }, null, 2))
