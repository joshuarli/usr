import { mkdirSync, readdirSync, readFileSync, statSync, writeFileSync } from 'node:fs'
import { execFileSync } from 'node:child_process'
import { join } from 'node:path'
import {
  DEFAULT_USAGE, FX_BINARY, PI_BINARY, SCRATCH_ROOT, ensureScratch, gateReady, killGroup, median,
  parseJsonLines, prepareFxWorker, preparePiWorker, round, runWorker, runtimeIdentity,
  startFixtureServer, textResponse, toolResponse,
} from './bench-lib.mjs'

const argv = process.argv.slice(2)
const options = { rounds: 3, cycles: [0, 1, 2] }
for (let index = 0; index < argv.length; index++) {
  const key = argv[index]
  if (key === '--rounds') options.rounds = Number(argv[++index])
  else if (key === '--cycles') options.cycles = argv[++index].split(',').map(Number)
  else throw new Error('unknown option ' + key)
}

const runRoot = ensureScratch()
const identity = runtimeIdentity()
const FIXED = 'def add(a, b):\n    return a + b\n'
const FILES = {
  'arithmetic.py': 'def add(a, b):\n    return a - b\n',
  'check.py': 'from arithmetic import add\nassert add(2, 3) == 5\nprint("check passed")\n',
}
const SHELL_RULES = { 'python3 check.py': 'allow' }

function scriptedCalls(harness, cycles) {
  const calls = []
  for (let cycle = 0; cycle < cycles; cycle++) {
    if (harness === 'fx') {
      calls.push({ name: 'read_file', args: { path: 'arithmetic.py' } })
      calls.push({ name: 'write_file', args: { path: 'arithmetic.py', content: FIXED } })
      calls.push({ name: 'shell', args: { action: 'run', command: 'python3 check.py' } })
    } else {
      calls.push({ name: 'read', args: { path: 'arithmetic.py' } })
      calls.push({ name: 'write', args: { path: 'arithmetic.py', content: FIXED } })
      calls.push({ name: 'bash', args: { command: 'python3 check.py' } })
    }
  }
  return calls
}

function prepareWorker(harness, parent, port, cycles) {
  return harness === 'fx'
    ? prepareFxWorker(parent, { port, prompt: 'Fix arithmetic.add and run the check.', files: FILES, shellRules: SHELL_RULES })
    : preparePiWorker(parent, { port, prompt: 'Fix arithmetic.add and run the check.', files: FILES, settingsOverrides: {} })
}

function spawnSpec(harness, worker) {
  return harness === 'fx'
    ? { binary: FX_BINARY, args: worker.args(), cwd: worker.work, env: worker.env }
    : { binary: PI_BINARY, args: worker.args(), cwd: worker.work, env: worker.env }
}

function fxSessionData(worker) {
  const sessions = join(worker.profile, 'sessions/v2')
  let bytes = 0, logPath = null, sessionDir = null
  for (const entry of readdirSync(sessions, { withFileTypes: true })) {
    if (!entry.isDirectory() || entry.name === '.tmp') continue
    sessionDir = join(sessions, entry.name)
    logPath = join(sessionDir, 'log.jsonl')
    for (const file of readdirSync(sessionDir)) {
      const path = join(sessionDir, file)
      try { if (statSync(path).isFile()) bytes += statSync(path).size } catch { }
    }
  }
  const records = logPath && readFileSync(logPath, 'utf8') ? parseJsonLines(readFileSync(logPath, 'utf8')) : []
  const running = new Map(), durations = []
  for (const record of records) {
    if (record.kind !== 'item') continue
    if (record.type === 'tool_running') running.set(record.data.call_id, record.ts)
    else if (record.type === 'tool_call' && running.has(record.data.call_id)) {
      durations.push({ name: record.data.tool_name, durationMs: record.ts - running.get(record.data.call_id) })
      running.delete(record.data.call_id)
    }
  }
  return { bytes, records: records.length, durations }
}

function piSessionBytes(worker) {
  let bytes = 0, files = 0
  for (const name of readdirSync(worker.sessions)) {
    const path = join(worker.sessions, name)
    if (!statSync(path).isFile() || !name.endsWith('.jsonl')) continue
    bytes += statSync(path).size
    files++
  }
  return { bytes, files }
}

async function runOnce(harness, cycles, roundIndex) {
  const parent = join(runRoot, `workload-${harness}-c${cycles}-r${roundIndex}`)
  mkdirSync(parent, { recursive: true })
  const calls = scriptedCalls(harness, cycles)
  const turns = calls.length + 1
  const server = await startFixtureServer(record => {
    const index = record.index
    if (index <= calls.length) {
      const call = calls[index - 1]
      return toolResponse(record.body.model, `resp-${index}`, `call_${index}`, call.name, call.args, DEFAULT_USAGE)
    }
    if (index !== turns) throw new Error('unexpected extra provider request ' + index)
    return textResponse(record.body.model, `resp-${index}`, 'PROOF: check passed', DEFAULT_USAGE)
  })
  const worker = prepareWorker(harness, parent, server.port, cycles)
  const spec = spawnSpec(harness, worker)
  const result = await runWorker({ ...spec, timeoutMs: 60000, server, lineTimings: true })
  await server.close()
  if (result.code !== 0 || result.timedOut) throw new Error(`${harness} cycles ${cycles} failed: code=${result.code} signal=${result.signal} stderr=${result.stderr.slice(0, 1000)}`)
  if (server.requests.length !== turns) throw new Error(`${harness} cycles ${cycles}: expected ${turns} provider requests, got ${server.requests.length}`)
  if (!result.stdout.includes('PROOF: check passed')) throw new Error(`${harness} cycles ${cycles}: missing final proof`)
  if (cycles > 0 && !readFileSync(join(worker.work, 'arithmetic.py'), 'utf8').includes('return a + b')) throw new Error(`${harness}: fix not applied`)
  const toolDurations = []
  const toolSpans = []
  let fxResult = null
  if (harness === 'fx') {
    const running = new Map()
    for (const event of result.events) {
      let value
      try { value = JSON.parse(event.line) } catch { continue }
      if (value.type === 'tool_start') running.set(value.call_id, event.at)
      else if (value.type === 'tool_end' && running.has(value.call_id)) {
        toolSpans.push({ name: value.name, durationMs: event.at - running.get(value.call_id) })
        running.delete(value.call_id)
      } else if (value.type === 'result') fxResult = value
    }
    const session = fxSessionData(worker)
    toolDurations.push(...session.durations)
    const internalShell = (fxResult.tool_calls ?? []).map(call => call.command_result?.duration_ms).filter(value => typeof value === 'number')
    return {
      harness, cycles, round: roundIndex, turns,
      total_ms: round(result.totalMs, 2), per_turn_ms: round(result.totalMs / turns, 2),
      stdout_bytes: Buffer.byteLength(result.stdout), event_lines: result.events.length,
      session_bytes: session.bytes, session_records: session.records,
      tool_calls: fxResult.tool_calls?.length ?? 0,
      tool_durations_internal: toolDurations,
      tool_durations_event_span: toolSpans,
      shell_command_ms: internalShell,
      requests: server.requests.length,
    }
  }
  const running = new Map()
  for (const event of result.events) {
    let value
    try { value = JSON.parse(event.line) } catch { continue }
    if (value.type === 'tool_execution_start') running.set(value.toolCallId, { at: event.at, name: value.toolName })
    else if (value.type === 'tool_execution_end' && running.has(value.toolCallId)) {
      const started = running.get(value.toolCallId)
      toolSpans.push({ name: value.toolName, durationMs: event.at - started.at })
      toolDurations.push({ name: value.toolName, durationMs: value.durationMs })
      running.delete(value.toolCallId)
    }
  }
  const session = piSessionBytes(worker)
  return {
    harness, cycles, round: roundIndex, turns,
    total_ms: round(result.totalMs, 2), per_turn_ms: round(result.totalMs / turns, 2),
    stdout_bytes: Buffer.byteLength(result.stdout), event_lines: result.events.length,
    session_bytes: session.bytes, session_files: session.files,
    tool_calls: toolDurations.length,
    tool_durations_internal: toolDurations,
    tool_durations_event_span: toolSpans,
    requests: server.requests.length,
  }
}

function directCheckBaseline() {
  const parent = join(runRoot, 'direct-check')
  mkdirSync(parent, { recursive: true })
  writeFileSync(join(parent, 'arithmetic.py'), FIXED)
  writeFileSync(join(parent, 'check.py'), FILES['check.py'])
  const samples = []
  for (let index = 0; index < 12; index++) {
    const started = performance.now()
    execFileSync('/usr/bin/python3', ['check.py'], { cwd: parent, stdio: 'pipe' })
    samples.push(performance.now() - started)
  }
  return { samples_ms: samples.map(value => round(value, 2)), median_ms: round(median(samples), 2), min_ms: round(Math.min(...samples), 2), max_ms: round(Math.max(...samples), 2) }
}

const report = {
  script: 'bench-workload.mjs',
  command: 'node tools/pi-subagent-bridge/experiment/fx/bench-workload.mjs ' + argv.join(' '),
  started_at: new Date().toISOString(),
  identity,
  options,
  method: {
    workload: 'identical scripted 3-tool cycle per repeated cycle (read arithmetic.py, write fixed arithmetic.py, python3 check.py) plus final text response; loopback fake provider; cycles=0 is one final text turn, cycles=1 is 4 turns, cycles=2 is 7 turns',
    events: 'stdout JSONL bytes from fx ask --stream-events vs pi --mode json; incremental per-turn bytes are (bytes cycles=2 - bytes cycles=0) / 6',
    session: 'persisted session bytes: FX sessions/v2/<id>/* total vs Pi session dir *.jsonl total; incremental per-turn bytes are (bytes cycles=2 - bytes cycles=0) / 6',
    tools: 'FX internal tool durations are session log tool_running->tool_call timestamp deltas plus shell command_result.duration_ms; Pi internal durations are tool_execution_end.durationMs; event-span is stdout line arrival delta (coarse due to pipe chunking)',
    limits: 'fake provider responds immediately; loopback server shares Node event loop; production model/tool latency not represented',
  },
  direct_python_check: directCheckBaseline(),
  samples: [],
}

for (const cycles of options.cycles) {
  for (let roundIndex = 0; roundIndex < options.rounds; roundIndex++) {
    const order = roundIndex % 2 === 0 ? ['fx', 'pi'] : ['pi', 'fx']
    for (const harness of order) report.samples.push(await runOnce(harness, cycles, roundIndex))
  }
}
report.gate_after = gateReady()

const byName = (rows, name) => rows.filter(row => row.name === name).map(row => row.durationMs)
function summarizeHarness(harness) {
  const rows = report.samples.filter(row => row.harness === harness)
  const standard = rows.filter(row => row.cycles === 1)
  const zero = rows.filter(row => row.cycles === 0)
  const two = rows.filter(row => row.cycles === 2)
  const internal = rows.flatMap(row => row.tool_durations_internal)
  const spans = rows.flatMap(row => row.tool_durations_event_span)
  const shellInternal = rows.flatMap(row => row.shell_command_ms ?? [])
  const readTool = harness === 'fx' ? 'read_file' : 'read'
  const writeTool = harness === 'fx' ? 'write_file' : 'write'
  const shellTool = harness === 'fx' ? 'shell' : 'bash'
  const eventSlope = median(two.map(row => (row.stdout_bytes - zero.find(match => match.round === row.round).stdout_bytes) / 6))
  const sessionSlope = median(two.map(row => (row.session_bytes - zero.find(match => match.round === row.round).session_bytes) / 6))
  const shellDurations = shellInternal.length ? shellInternal : byName(internal, shellTool)
  return {
    samples: rows.length,
    standard_4_turn: {
      total_ms_median: round(median(standard.map(row => row.total_ms)), 2),
      per_turn_ms_median: round(median(standard.map(row => row.per_turn_ms)), 2),
      stdout_bytes_median: round(median(standard.map(row => row.stdout_bytes)), 1),
      event_lines_median: round(median(standard.map(row => row.event_lines)), 1),
      session_bytes_median: round(median(standard.map(row => row.session_bytes)), 1),
      tool_calls_per_run: standard[0]?.tool_calls,
    },
    incremental_bytes_per_turn: {
      event_stdout: round(eventSlope, 1),
      session: round(sessionSlope, 1),
    },
    tool_durations_ms: {
      read: { internal_median: round(median(byName(internal, readTool)), 2), event_span_median: round(median(byName(spans, readTool)), 2), samples: byName(internal, readTool).length },
      write: { internal_median: round(median(byName(internal, writeTool)), 2), event_span_median: round(median(byName(spans, writeTool)), 2), samples: byName(internal, writeTool).length },
      shell: { internal_median: round(median(shellDurations), 2), event_span_median: round(median(byName(spans, shellTool)), 2), samples: shellDurations.length },
    },
    shell_overhead_vs_direct_ms: round(median(shellDurations) - report.direct_python_check.median_ms, 2),
  }
}
report.summary = { fx: summarizeHarness('fx'), pi: summarizeHarness('pi') }
const outputPath = join(SCRATCH_ROOT, 'fx-bench-workload.json')
writeFileSync(outputPath, JSON.stringify(report, null, 2))
console.log(JSON.stringify({ report: outputPath, identity, direct_python_check: report.direct_python_check, summary: report.summary, gate_after: report.gate_after.exit }, null, 2))
