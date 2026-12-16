import { createHash, randomUUID } from 'node:crypto'
import { createServer } from 'node:http'
import https from 'node:https'
import { execFileSync, spawn, spawnSync } from 'node:child_process'
import { chmodSync, copyFileSync, existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, statSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { pathToFileURL, fileURLToPath } from 'node:url'
import { extractRequestPrefix } from './cache-prefix.mjs'
import { installSignalGuard } from './cache-runtime.mjs'
import { FX_TARGET, pin } from './pin.mjs'

const root = fileURLToPath(new URL('../../../../', import.meta.url))
let activeGuard = null
const scratchRoot = join(root, '.work/tmp')
const FX_BINARY = process.env.FX_BIN ?? join(root, '.work/tmp/fx-spike', FX_TARGET, 'installed-home/.local/bin/fx')
const PI_BINARY = process.env.PI_BIN ?? '/Users/josh/.local/bin/pi'
const QUOTA_PATTERN = /GoUsageLimitError|FreeUsageLimitError|usage limit reached|monthly usage limit|insufficient_quota|available balance/i
const FX_CONTEXT_WINDOW = 32000
const FX_AUTO_COMPACT_PERCENT = 50
const PI_CONTEXT_WINDOW = 32000
const PI_RESERVE_TOKENS = 20096
const PI_KEEP_RECENT_TOKENS = 4000
const STEADY_STATE_FIRST_TURN = 4

const MAIN_PROMPT = `Complete these steps in strict order. Use exactly one tool call per assistant turn and never batch or parallelize tool calls:
1. Read notes.txt completely with the file read tool.
2. Write out/step1.txt containing exactly one line: one
3. Write out/step2.txt containing exactly one line: two
4. Write out/step3.txt containing exactly one line: three
5. Write out/step4.txt containing exactly one line: four
6. Run the command \`python3 check.py\` with the shell tool.
7. Reply with exactly: PROOF: cache task complete
Do not modify notes.txt or check.py, and do not write any other files.`

const RESUME_PROMPT = `Continue the same task in this same session. Use exactly one tool call per assistant turn and never batch or parallelize tool calls:
1. Write out/step5.txt containing exactly one line: five
2. Run the command \`python3 check.py\` with the shell tool.
3. Reply with exactly: PROOF: cache resume complete
Do not modify notes.txt or check.py, and do not write any other files.`

const CHECK_PY = `from pathlib import Path

expected = {
    "step1.txt": "one",
    "step2.txt": "two",
    "step3.txt": "three",
    "step4.txt": "four",
    "step5.txt": "five",
}
out = Path("out")
for name in ("step1.txt", "step2.txt", "step3.txt", "step4.txt"):
    actual = (out / name).read_text().strip()
    assert actual == expected[name], f"{name}: {actual!r} != {expected[name]!r}"
step5 = out / "step5.txt"
if step5.exists():
    actual = step5.read_text().strip()
    assert actual == expected["step5.txt"], f"step5.txt: {actual!r} != {expected['step5.txt']!r}"
print("check passed")
`

function sha256(value) {
  return createHash('sha256').update(value).digest('hex')
}

function round(value, digits = 4) {
  if (typeof value !== 'number' || !Number.isFinite(value)) return null
  const factor = 10 ** digits
  return Math.round(value * factor) / factor
}

function killGroup(pid, signal = 'SIGTERM') {
  try { process.kill(-pid, signal); return true } catch { }
  try { process.kill(pid, signal); return true } catch { return false }
}

function ensureDir(path) {
  mkdirSync(path, { recursive: true })
  return path
}

function makeFixtureRepo(dir) {
  ensureDir(dir)
  ensureDir(join(dir, 'out'))
  const words = 'alpha beta gamma delta epsilon zeta eta theta iota kappa lambda mu nu xi omicron pi rho sigma tau upsilon phi chi psi omega'
  const lines = []
  for (let index = 1; index <= 420; index++) lines.push(`record ${String(index).padStart(4, '0')}: ${words}`)
  writeFileSync(join(dir, 'notes.txt'), lines.join('\n') + '\n')
  writeFileSync(join(dir, 'check.py'), CHECK_PY)
  return dir
}

function exportOpenCodeToken() {
  const raw = execFileSync('opencode', ['auth', 'export', 'opencode'], { encoding: 'utf8', timeout: 15000, maxBuffer: 1_000_000, stdio: ['ignore', 'pipe', 'ignore'] })
  const creds = JSON.parse(raw)
  const match = Array.isArray(creds) && creds.find(entry => entry?.active && entry?.value?.type === 'oauth')
  const token = match?.value?.access
  if (typeof token !== 'string' || token.length === 0 || token.length >= 4096) throw new Error('OpenCode Go OAuth access token unavailable from opencode auth export')
  return token
}

function parseProxyUsage(text) {
  const usages = []
  for (const line of String(text ?? '').split('\n')) {
    if (!line.startsWith('data: ')) continue
    const payload = line.slice('data: '.length).trim()
    if (!payload || payload === '[DONE]') continue
    let value
    try { value = JSON.parse(payload) } catch { continue }
    if (value?.usage && typeof value.usage === 'object') usages.push(value.usage)
  }
  for (const usage of usages.reverse()) {
    if (typeof usage.prompt_tokens === 'number' || typeof usage.input_tokens === 'number') {
      const prompt = usage.prompt_tokens ?? usage.input_tokens
      const cached = usage.prompt_tokens_details?.cached_tokens ?? usage.input_tokens_details?.cached_tokens ?? usage.cache_read_input_tokens ?? usage.cacheRead ?? null
      return {
        raw: usage,
        prompt_tokens: prompt,
        completion_tokens: usage.completion_tokens ?? usage.output_tokens ?? null,
        cached_tokens: cached,
        reasoning_tokens: usage.completion_tokens_details?.reasoning_tokens ?? usage.output_tokens_details?.reasoning_tokens ?? usage.reasoning_tokens ?? null,
      }
    }
  }
  return null
}

function startProxy() {
  const records = []
  let currentPhase = 'init'
  let onQuota = null
  const server = createServer(async (req, res) => {
    const chunks = []
    for await (const chunk of req) chunks.push(chunk)
    const raw = Buffer.concat(chunks).toString('utf8')
    const headers = Object.fromEntries(Object.entries(req.headers).map(([key, value]) => [key, key.toLowerCase() === 'authorization' ? '<redacted>' : value]))
    const record = {
      index: records.length + 1,
      phase: currentPhase,
      method: req.method,
      url: req.url,
      headers,
      raw,
      body: null,
      prefix: null,
      status: null,
      response_text: '',
      response_usage: null,
      response_headers: null,
      upstream_error: null,
    }
    try {
      record.body = JSON.parse(raw)
      record.prefix = extractRequestPrefix(raw)
    } catch { }
    records.push(record)
    const upstream = https.request({
      hostname: new URL('https://opencode.ai').hostname,
      port: 443,
      path: req.url,
      method: req.method,
      headers: { ...req.headers, host: 'opencode.ai', 'accept-encoding': 'identity' },
    }, response => {
      record.status = response.statusCode ?? null
      record.response_headers = response.headers
      res.writeHead(response.statusCode ?? 502, response.headers)
      response.on('data', chunk => {
        record.response_text += chunk.toString('utf8')
        res.write(chunk)
      })
      response.on('end', () => {
        record.response_usage = parseProxyUsage(record.response_text)
        res.end()
        if (record.status === 429 || record.status === 402 || QUOTA_PATTERN.test(record.response_text)) {
          record.quota_signal = true
          if (onQuota) onQuota(record)
        }
      })
      response.on('error', error => { record.upstream_error = String(error); res.end() })
    })
    upstream.on('error', error => {
      record.upstream_error = String(error)
      if (!res.headersSent) res.writeHead(502, { 'content-type': 'text/plain' })
      res.end('proxy: ' + String(error))
    })
    req.on('aborted', () => upstream.destroy())
    upstream.end(raw)
  })
  return new Promise(resolve => server.listen(0, '127.0.0.1', () => {
    resolve({
      records,
      setPhase(phase) { currentPhase = phase },
      setOnQuota(handler) { onQuota = handler },
      baseUrl: `http://127.0.0.1:${server.address().port}/inference/go/openai/v1`,
      close: () => { server.closeAllConnections(); return new Promise(done => server.close(done)) },
    })
  }))
}

function runChild({ binary, args, cwd, env, timeoutMs = 300000, onQuota }) {
  return new Promise(resolve => {
    if (activeGuard?.interrupted) {
      resolve({ code: null, signal: activeGuard.interrupted, stdout: '', stderr: 'interrupted', timedOut: false, quotaKilled: false, elapsedMs: 0 })
      return
    }
    const startedAt = performance.now()
    const child = spawn(binary, args, { cwd, env, detached: true, stdio: ['ignore', 'pipe', 'pipe'] })
    activeGuard?.track(child)
    let stdout = '', stderr = '', timedOut = false, quotaKilled = false
    const stop = () => {
      quotaKilled = true
      killGroup(child.pid, 'SIGTERM')
      setTimeout(() => killGroup(child.pid, 'SIGKILL'), 1500)
    }
    if (onQuota) onQuota.register(child, stop)
    child.stdout.on('data', chunk => {
      stdout += chunk
      if (stdout.length > 32 * 1024 * 1024) killGroup(child.pid, 'SIGKILL')
      if (QUOTA_PATTERN.test(chunk.toString('utf8'))) stop()
    })
    child.stderr.on('data', chunk => {
      stderr += chunk
      if (stderr.length > 4 * 1024 * 1024) killGroup(child.pid, 'SIGKILL')
      if (QUOTA_PATTERN.test(chunk.toString('utf8'))) stop()
    })
    const timer = setTimeout(() => { timedOut = true; killGroup(child.pid, 'SIGTERM'); setTimeout(() => killGroup(child.pid, 'SIGKILL'), 1500) }, timeoutMs)
    child.once('close', (code, signal) => {
      clearTimeout(timer)
      if (onQuota) onQuota.unregister(child)
      resolve({ code, signal, stdout, stderr, timedOut, quotaKilled, elapsedMs: performance.now() - startedAt })
    })
  })
}

function parseJsonLines(text) {
  const rows = []
  for (const line of String(text ?? '').split('\n')) {
    if (!line.trim()) continue
    try { rows.push(JSON.parse(line)) } catch { }
  }
  return rows
}

function fxLogRows(profile, sessionId) {
  const path = join(profile, 'sessions/v2', sessionId, 'log.jsonl')
  if (!existsSync(path)) return []
  return parseJsonLines(readFileSync(path, 'utf8'))
}

function fxModelCalls(rows) {
  return rows.filter(row => row.type === 'model_call').map(row => ({
    at: row.ts ?? null,
    seq: row.seq ?? null,
    purpose: row.data?.purpose ?? null,
    outcome: row.data?.outcome ?? null,
    failure: row.data?.failure ?? null,
    input_tokens: row.data?.input_tokens ?? null,
    output_tokens: row.data?.output_tokens ?? null,
    cache_read_tokens: row.data?.cache_read_tokens ?? null,
    cache_write_tokens: row.data?.cache_write_tokens ?? null,
    reasoning_tokens: row.data?.reasoning_tokens ?? null,
  }))
}

function fxCompactionRows(rows) {
  return rows.filter(row => row.type !== 'model_call' && (String(row.kind ?? '').includes('compact') || String(row.type ?? '').includes('compact')))
}

function providerFields(provider) {
  const raw = provider?.raw ?? null
  const opencode = raw?.opencode ?? null
  const tokens = opencode?.tokens ?? null
  const write5m = tokens?.cache_write_5m ?? null
  const write1h = tokens?.cache_write_1h ?? null
  return {
    prompt_tokens: provider?.prompt_tokens ?? null,
    cached_tokens: provider?.cached_tokens ?? tokens?.cache_read ?? null,
    uncached_input: tokens?.input ?? null,
    output_tokens: provider?.completion_tokens ?? tokens?.output ?? null,
    reasoning_tokens: provider?.reasoning_tokens ?? tokens?.reasoning ?? null,
    cache_write_tokens: write5m != null || write1h != null ? (write5m ?? 0) + (write1h ?? 0) : null,
    allowance_cost: opencode?.allowance ?? null,
    list_cost: opencode?.list_cost ?? null,
    billing_source: opencode?.billing_source ?? null,
  }
}

export function sessionLogValue(row, key, fallbackKey) {
  return Object.hasOwn(row, key) ? row[key] : (row[fallbackKey] ?? null)
}

export function normalizeFxRows(calls, providerUsages = []) {
  return calls.map((row, index) => {
    const provider = providerUsages[index] ?? null
    const providerPresent = provider != null
    const fields = providerFields(provider)
    const sessionInput = sessionLogValue(row, 'session_log_input_tokens', 'input_tokens')
    const sessionOutput = sessionLogValue(row, 'session_log_output_tokens', 'output_tokens')
    const sessionCacheRead = sessionLogValue(row, 'session_log_cache_read_tokens', 'cache_read_tokens')
    const sessionReasoning = sessionLogValue(row, 'session_log_reasoning_tokens', 'reasoning_tokens')
    const promptTotal = sessionInput ?? fields.prompt_tokens
    const cacheRead = fields.cached_tokens ?? sessionCacheRead
    const uncached = promptTotal != null && cacheRead != null ? Math.max(0, promptTotal - cacheRead) : fields.uncached_input
    const output = sessionOutput ?? fields.output_tokens
    const reasoning = fields.reasoning_tokens ?? sessionReasoning
    return {
      ...row,
      session_log_input_tokens: sessionInput,
      session_log_output_tokens: sessionOutput,
      session_log_cache_read_tokens: sessionCacheRead,
      session_log_reasoning_tokens: sessionReasoning,
      input_tokens: sessionInput,
      output_tokens: output,
      cache_read_tokens: cacheRead,
      cache_write_tokens: fields.cache_write_tokens ?? row.cache_write_tokens ?? null,
      reasoning_tokens: reasoning,
      prompt_total: promptTotal,
      uncached_input: uncached,
      cache_hit_rate: promptTotal > 0 && cacheRead != null ? round(cacheRead / promptTotal, 6) : null,
      allowance_cost: fields.allowance_cost,
      list_cost: fields.list_cost,
      billing_source: fields.billing_source,
      provider_present: providerPresent,
      provider_matches_session_log: providerPresent &&
        (fields.prompt_tokens == null || promptTotal == null || fields.prompt_tokens === promptTotal) &&
        (fields.uncached_input == null || uncached == null || fields.uncached_input === uncached) &&
        (fields.output_tokens == null || output == null || fields.output_tokens === output),
      provider_fields: fields,
    }
  })
}

function piSessionFiles(sessionDir) {
  const files = []
  const walk = directory => {
    for (const entry of readdirSync(directory, { withFileTypes: true })) {
      const path = join(directory, entry.name)
      if (entry.isDirectory()) walk(path)
      else if (entry.isFile() && entry.name.endsWith('.jsonl')) files.push(path)
    }
  }
  if (existsSync(sessionDir)) walk(sessionDir)
  return files.sort((left, right) => statSync(right).mtimeMs - statSync(left).mtimeMs)
}

function readPiSession(sessionDir, sessionId) {
  const files = piSessionFiles(sessionDir)
  for (const path of files) {
    const rows = parseJsonLines(readFileSync(path, 'utf8'))
    const header = rows.find(row => row.type === 'session')
    if (path.includes(sessionId) || header?.id === sessionId) return { path, rows }
  }
  return files.length ? { path: files[0], rows: parseJsonLines(readFileSync(files[0], 'utf8')) } : null
}

function piUsageRows(rows) {
  const out = []
  for (const row of rows) {
    if (row.type === 'message' && row.message?.role === 'assistant') {
      const usage = row.message.usage ?? {}
      out.push({
        kind: 'turn',
        at: row.timestamp ?? null,
        input_tokens: usage.input ?? null,
        output_tokens: usage.output ?? null,
        cache_read_tokens: usage.cacheRead ?? null,
        cache_write_tokens: usage.cacheWrite ?? null,
        reasoning_tokens: usage.reasoning ?? usage.reasoningTokens ?? null,
        stop_reason: row.message.stopReason ?? null,
        error_message: row.message.errorMessage ?? null,
      })
    } else if (row.type === 'compaction') {
      const usage = row.usage ?? {}
      out.push({
        kind: 'compaction',
        at: row.timestamp ?? null,
        input_tokens: usage.input ?? null,
        output_tokens: usage.output ?? null,
        cache_read_tokens: usage.cacheRead ?? null,
        cache_write_tokens: usage.cacheWrite ?? null,
        reasoning_tokens: usage.reasoning ?? usage.reasoningTokens ?? null,
        tokens_before: row.tokensBefore ?? null,
      })
    } else if (row.type === 'usage') {
      const usage = row.usage ?? {}
      out.push({
        kind: `usage:${row.kind ?? 'unknown'}`,
        at: row.timestamp ?? null,
        input_tokens: usage.input ?? null,
        output_tokens: usage.output ?? null,
        cache_read_tokens: usage.cacheRead ?? null,
        cache_write_tokens: usage.cacheWrite ?? null,
        reasoning_tokens: usage.reasoning ?? usage.reasoningTokens ?? null,
      })
    }
  }
  return out
}

export function normalizePiRows(rows, providerUsages = []) {
  return rows.map((row, index) => {
    const provider = providerUsages[index] ?? null
    const providerPresent = provider != null
    const fields = providerFields(provider)
    const sessionInput = sessionLogValue(row, 'session_log_input_tokens', 'input_tokens')
    const sessionCacheRead = sessionLogValue(row, 'session_log_cache_read_tokens', 'cache_read_tokens')
    const sessionCacheWrite = sessionLogValue(row, 'session_log_cache_write_tokens', 'cache_write_tokens')
    const sessionOutput = sessionLogValue(row, 'session_log_output_tokens', 'output_tokens')
    const sessionReasoning = sessionLogValue(row, 'session_log_reasoning_tokens', 'reasoning_tokens')
    const uncached = sessionInput
    const cacheRead = fields.cached_tokens ?? sessionCacheRead
    const cacheWrite = fields.cache_write_tokens ?? sessionCacheWrite
    const promptTotal = fields.prompt_tokens ??
      (uncached != null && cacheRead != null && cacheWrite != null ? uncached + cacheRead + cacheWrite : null)
    const output = sessionOutput ?? fields.output_tokens
    const reasoning = fields.reasoning_tokens ?? sessionReasoning
    return {
      ...row,
      session_log_input_tokens: sessionInput,
      session_log_cache_read_tokens: sessionCacheRead,
      session_log_cache_write_tokens: sessionCacheWrite,
      session_log_output_tokens: sessionOutput,
      session_log_reasoning_tokens: sessionReasoning,
      input_tokens: uncached,
      output_tokens: output,
      cache_read_tokens: cacheRead,
      cache_write_tokens: cacheWrite,
      reasoning_tokens: reasoning,
      purpose: row.kind === 'turn' ? 'turn' : row.kind === 'compaction' ? 'compaction' : row.kind,
      prompt_total: promptTotal,
      uncached_input: uncached,
      cache_hit_rate: promptTotal > 0 && cacheRead != null ? round(cacheRead / promptTotal, 6) : null,
      allowance_cost: fields.allowance_cost,
      list_cost: fields.list_cost,
      billing_source: fields.billing_source,
      provider_present: providerPresent,
      provider_matches_session_log: providerPresent &&
        (fields.prompt_tokens == null || promptTotal == null || fields.prompt_tokens === promptTotal) &&
        (fields.uncached_input == null || uncached == null || fields.uncached_input === uncached) &&
        (fields.output_tokens == null || output == null || fields.output_tokens === output) &&
        (fields.reasoning_tokens == null || reasoning == null || fields.reasoning_tokens === reasoning),
      provider_fields: fields,
    }
  })
}

function medianOf(values) {
  const sorted = [...values].sort((left, right) => left - right)
  if (!sorted.length) return null
  return sorted.length % 2 ? sorted[Math.floor(sorted.length / 2)] : (sorted[sorted.length / 2 - 1] + sorted[sorted.length / 2]) / 2
}

function sumField(rows, field) {
  return rows.reduce((total, row) => total + (typeof row[field] === 'number' ? row[field] : 0), 0)
}

function totalsFor(rows) {
  return {
    calls: rows.length,
    provider_calls: rows.length,
    turn_calls: rows.filter(row => row.purpose === 'turn').length,
    compaction_calls: rows.filter(row => row.purpose === 'compaction').length,
    prompt_total: sumField(rows, 'prompt_total'),
    uncached_input: sumField(rows, 'uncached_input'),
    cache_read: sumField(rows, 'cache_read_tokens'),
    cache_write: sumField(rows, 'cache_write_tokens'),
    output: sumField(rows, 'output_tokens'),
    reasoning: sumField(rows, 'reasoning_tokens'),
    allowance_cost: round(sumField(rows, 'allowance_cost'), 8),
    list_cost: round(sumField(rows, 'list_cost'), 8),
    provider_present_calls: rows.filter(row => row.provider_present).length,
    provider_matched_calls: rows.filter(row => row.provider_present && row.provider_matches_session_log).length,
  }
}

export function analyzeUsage(rows, label) {
  let sawCompaction = false
  let turnIndex = 0
  const timeline = rows.map(row => {
    if (row.purpose === 'compaction') {
      sawCompaction = true
      return { kind: 'compaction', ...row }
    }
    if (row.purpose === 'turn') {
      turnIndex++
      const firstAfterCompaction = sawCompaction
      if (firstAfterCompaction) sawCompaction = false
      return { kind: 'turn', turn_index: turnIndex, first_after_compaction: firstAfterCompaction, ...row }
    }
    return { kind: row.purpose ?? row.kind ?? 'other', ...row }
  })
  const turns = timeline.filter(row => row.kind === 'turn')
  const compactions = timeline.filter(row => row.kind === 'compaction')
  const steadyTurns = turns.filter(row => row.turn_index >= STEADY_STATE_FIRST_TURN && !row.first_after_compaction)
  const steadyHits = steadyTurns.map(row => row.cache_hit_rate).filter(value => typeof value === 'number')
  const steadyMin = steadyHits.length ? Math.min(...steadyHits) : null
  const steadyMedian = medianOf(steadyHits)
  const firstPostCompaction = turns.find(row => row.first_after_compaction) ?? null
  return {
    label,
    timeline,
    turns,
    compactions,
    totals: totalsFor(timeline),
    compaction_cost: totalsFor(compactions),
    turn_only_totals: totalsFor(turns),
    cold_first_turn_hit_rate: turns[0]?.cache_hit_rate ?? null,
    steady_state_definition: `turn_index >= ${STEADY_STATE_FIRST_TURN} and not first_after_compaction`,
    steady_turns: steadyTurns.map(row => ({
      turn_index: row.turn_index,
      cache_hit_rate: row.cache_hit_rate,
      prompt_total: row.prompt_total,
      cache_read_tokens: row.cache_read_tokens,
      uncached_input: row.uncached_input,
    })),
    steady_min_hit_rate: steadyMin,
    steady_median_hit_rate: steadyMedian === null ? null : round(steadyMedian, 6),
    steady_all_at_least_99pct: steadyHits.length > 0 && steadyHits.every(value => value >= 0.99),
    first_post_compaction_turn: firstPostCompaction ? {
      turn_index: firstPostCompaction.turn_index,
      cache_hit_rate: firstPostCompaction.cache_hit_rate,
      prompt_total: firstPostCompaction.prompt_total,
      cache_read_tokens: firstPostCompaction.cache_read_tokens,
      uncached_input: firstPostCompaction.uncached_input,
    } : null,
    per_turn_hit_rate: turns.map(row => round(row.cache_hit_rate, 6)),
  }
}

function verifyAcceptance(repo, finalText, proof) {
  const problem = []
  const expected = { 'step1.txt': 'one', 'step2.txt': 'two', 'step3.txt': 'three', 'step4.txt': 'four' }
  for (const [name, value] of Object.entries(expected)) {
    const path = join(repo, 'out', name)
    if (!existsSync(path)) problem.push(`missing out/${name}`)
    else if (readFileSync(path, 'utf8').trim() !== value) problem.push(`out/${name} content mismatch: ${JSON.stringify(readFileSync(path, 'utf8').trim())}`)
  }
  const check = spawnSync('/usr/bin/python3', ['check.py'], { cwd: repo, encoding: 'utf8', timeout: 15000 })
  if (check.status !== 0) problem.push('python3 check.py exit ' + check.status + ': ' + (check.stderr || check.stdout).slice(0, 300))
  if (!String(finalText ?? '').includes(proof)) problem.push('missing final proof phrase: ' + JSON.stringify(proof) + ' in ' + JSON.stringify(String(finalText ?? '').slice(-400)))
  return { passed: problem.length === 0, problems: problem, check_stdout: check.stdout?.trim() ?? null }
}

function verifyResumeAcceptance(repo, finalText, proof) {
  const main = verifyAcceptance(repo, finalText, proof)
  const problems = [...main.problems]
  const path = join(repo, 'out', 'step5.txt')
  if (!existsSync(path)) problems.push('missing out/step5.txt')
  else if (readFileSync(path, 'utf8').trim() !== 'five') problems.push(`out/step5.txt content mismatch: ${JSON.stringify(readFileSync(path, 'utf8').trim())}`)
  return { passed: problems.length === 0, problems, check_stdout: main.check_stdout }
}

function piEventsUsage(stdout) {
  const events = parseJsonLines(stdout)
  const assistant = events.filter(row => row.type === 'message_end' && row.message?.role === 'assistant')
  const text = assistant.flatMap(row => (row.message.content ?? []).filter(block => block.type === 'text').map(block => block.text)).join('')
  const errors = assistant.map(row => row.message.errorMessage).filter(Boolean)
  return { events: events.length, assistant_messages: assistant.length, final_text: text, errors }
}

function phaseProxySummary(records, phase) {
  const phaseRecords = records.filter(record => record.phase === phase)
  const headers = phaseRecords.map(record => record.headers['x-opencode-session'] ?? null)
  return {
    provider_requests: phaseRecords.length,
    statuses: phaseRecords.map(record => record.status),
    headers,
    distinct_headers: [...new Set(headers)],
    header_stable: headers.length > 0 && headers.every(header => header === headers[0]),
    usage_from_sse: phaseRecords.map(record => record.response_usage),
    prefix_hashes: phaseRecords.map(record => record.prefix?.hashes.prefix_sha256 ?? null),
    prefix_stable: phaseRecords.length > 0 && phaseRecords.every(record => (record.prefix?.hashes.prefix_sha256 ?? null) === (phaseRecords[0].prefix?.hashes.prefix_sha256 ?? null)),
    urls: phaseRecords.map(record => record.url),
  }
}

function phaseRows(report, phase, key) {
  const entry = report.phases?.[phase]
  if (!entry || entry.skipped) return []
  return entry[key] ?? []
}

function phaseSummary(analysis) {
  if (!analysis) return null
  return {
    per_turn_hit_rate: analysis.per_turn_hit_rate,
    steady_min_hit_rate: analysis.steady_min_hit_rate,
    steady_median_hit_rate: analysis.steady_median_hit_rate,
    steady_all_at_least_99pct: analysis.steady_all_at_least_99pct,
    steady_turns: analysis.steady_turns,
    first_post_compaction_turn: analysis.first_post_compaction_turn,
    compaction_calls: analysis.totals?.compaction_calls ?? null,
    totals: analysis.totals,
  }
}

export function finalizeLiveReport(report) {
  report.config = {
    fx: {
      context_window: FX_CONTEXT_WINDOW,
      auto_compact_percent: FX_AUTO_COMPACT_PERCENT,
      cache_warming: false,
      session_titles: false,
      max_agent_steps: 30,
    },
    pi: {
      contextWindow: PI_CONTEXT_WINDOW,
      compaction: { enabled: true, reserveTokens: PI_RESERVE_TOKENS, keepRecentTokens: PI_KEEP_RECENT_TOKENS },
      cacheWarming: 'off',
    },
  }
  const fxMainCalls = phaseRows(report, 'fx-main', 'raw_model_calls')
  const fxResumeCalls = phaseRows(report, 'fx-resume', 'raw_model_calls')
  const piMainCalls = phaseRows(report, 'pi-main', 'raw_usage_rows')
  const piResumeCalls = phaseRows(report, 'pi-resume', 'raw_usage_rows')
  const fxCalls = [...fxMainCalls, ...fxResumeCalls]
  const piCalls = [...piMainCalls, ...piResumeCalls]
  const fxMainAnalysis = report.phases?.['fx-main']?.analysis ?? null
  const piMainAnalysis = report.phases?.['pi-main']?.analysis ?? null
  const fxResumeAnalysis = report.phases?.['fx-resume']?.analysis ?? null
  const piResumeAnalysis = report.phases?.['pi-resume']?.analysis ?? null
  const fxHeadersMain = report.phases?.['fx-main']?.proxy?.headers ?? null
  const fxHeadersResume = report.phases?.['fx-resume']?.proxy?.headers ?? null
  const unmatchedFx = fxCalls.filter(row => !(row.provider_present && row.provider_matches_session_log))
  const unmatchedPi = piCalls.filter(row => !(row.provider_present && row.provider_matches_session_log))
  report.analysis_notes = {
    normalization: 'Token totals are normalized from raw provider SSE usage captured by the local recording proxy. FX prompt_total = input_tokens (provider prompt_tokens), uncached_input = prompt_total - cached_tokens, cache_read = prompt_tokens_details.cached_tokens (same as opencode.tokens.cache_read); Pi prompt_total = input + cacheRead + cacheWrite (equal to provider prompt_tokens), uncached_input = input. cache_hit_rate = cache_read / prompt_total. Output includes reasoning; reasoning is reported separately and not added to output.',
    fx_session_log_gap: 'Pinned FX 0.0.20 model_call log rows persist input_tokens and output_tokens only; cache_read_tokens/cache_write_tokens/reasoning_tokens are absent. Raw provider SSE fields supply cache and reasoning and are cross-checked against FX log input/output.',
    pi_session_log: 'Pi session rows persist input (uncached), cacheRead, cacheWrite, output, reasoning; each row is cross-checked against provider SSE usage.',
    provider_crosscheck: {
      fx_calls: fxCalls.length,
      fx_provider_matched: fxCalls.length - unmatchedFx.length,
      fx_unmatched: unmatchedFx.map(row => ({ seq: row.seq, at: row.at, provider_present: row.provider_present, provider_matches_session_log: row.provider_matches_session_log })),
      pi_calls: piCalls.length,
      pi_provider_matched: piCalls.length - unmatchedPi.length,
      pi_unmatched: unmatchedPi.map(row => ({ kind: row.kind, at: row.at, provider_present: row.provider_present, provider_matches_session_log: row.provider_matches_session_log })),
    },
  }
  report.comparison = {
    accepted: {
      fx_main: report.phases?.['fx-main']?.acceptance_passed ?? null,
      fx_resume: report.phases?.['fx-resume']?.acceptance_passed ?? null,
      pi_main: report.phases?.['pi-main']?.acceptance_passed ?? null,
      pi_resume: report.phases?.['pi-resume']?.acceptance_passed ?? null,
    },
    main_plus_resume_totals: { fx: totalsFor(fxCalls), pi: totalsFor(piCalls) },
    main_only_totals: { fx: totalsFor(fxMainCalls), pi: totalsFor(piMainCalls) },
    resume_only_totals: { fx: totalsFor(fxResumeCalls), pi: totalsFor(piResumeCalls) },
    steady_state: {
      definition: `turn_index >= ${STEADY_STATE_FIRST_TURN} and not first_after_compaction within main session`,
      fx: {
        min: fxMainAnalysis?.steady_min_hit_rate ?? null,
        median: fxMainAnalysis?.steady_median_hit_rate ?? null,
        turns: fxMainAnalysis?.steady_turns ?? null,
        all_at_least_99pct: fxMainAnalysis?.steady_all_at_least_99pct ?? null,
      },
      pi: {
        min: piMainAnalysis?.steady_min_hit_rate ?? null,
        median: piMainAnalysis?.steady_median_hit_rate ?? null,
        turns: piMainAnalysis?.steady_turns ?? null,
        all_at_least_99pct: piMainAnalysis?.steady_all_at_least_99pct ?? null,
      },
    },
    post_resumption_first_turn: {
      fx: fxResumeAnalysis?.per_turn_hit_rate?.[0] ?? null,
      pi: piResumeAnalysis?.per_turn_hit_rate?.[0] ?? null,
    },
    resume_turns: {
      fx: fxResumeAnalysis?.turns?.map(row => ({
        turn_index: row.turn_index,
        cache_hit_rate: row.cache_hit_rate,
        prompt_total: row.prompt_total,
        cache_read_tokens: row.cache_read_tokens,
        uncached_input: row.uncached_input,
      })) ?? null,
      pi: piResumeAnalysis?.turns?.map(row => ({
        turn_index: row.turn_index,
        cache_hit_rate: row.cache_hit_rate,
        prompt_total: row.prompt_total,
        cache_read_tokens: row.cache_read_tokens,
        uncached_input: row.uncached_input,
      })) ?? null,
    },
    compaction: {
      config: report.config,
      fx_reached: (fxMainAnalysis?.compaction_cost?.calls ?? 0) > 0,
      pi_reached: (piMainAnalysis?.compaction_cost?.calls ?? 0) > 0,
      fx_first_post_compaction_turn: fxMainAnalysis?.first_post_compaction_turn ?? null,
      fx_compaction_cost: fxMainAnalysis?.compaction_cost ?? null,
      pi_first_post_compaction_turn: piMainAnalysis?.first_post_compaction_turn ?? null,
      pi_compaction_cost: piMainAnalysis?.compaction_cost ?? null,
    },
    session_affinity: {
      fx_main: fxHeadersMain,
      fx_resume: fxHeadersResume,
      fx_resume_header_changed: fxHeadersMain?.[0] != null && fxHeadersResume?.[0] != null ? fxHeadersResume[0] !== fxHeadersMain[0] : null,
      pi_main: report.phases?.['pi-main']?.proxy?.headers ?? null,
      pi_resume: report.phases?.['pi-resume']?.proxy?.headers ?? null,
      fx_helper_invocations: {
        main: report.phases?.['fx-main']?.helper_invocations ?? null,
        resume: report.phases?.['fx-resume']?.helper_invocations ?? null,
      },
    },
    phases: Object.fromEntries(Object.entries(report.phases ?? {}).map(([name, entry]) => [name, entry.skipped ? { skipped: true, reason: entry.reason } : {
      exit_code: entry.exit_code,
      acceptance_passed: entry.acceptance_passed,
      session_id: entry.session_id,
      helper_invocations: entry.helper_invocations ?? null,
      headers: entry.proxy?.headers ?? null,
      distinct_headers: entry.proxy?.distinct_headers ?? null,
      prefix_hashes: entry.proxy?.prefix_hashes ?? null,
      prefix_stable: entry.proxy?.prefix_stable ?? null,
      summary: phaseSummary(entry.analysis),
    }])),
  }
  report.spend = {
    fx_turn_and_compaction_calls: fxCalls.length,
    pi_turn_and_compaction_calls: piCalls.length,
    provider_http_requests: report.proxy_records?.length ?? (fxCalls.length + piCalls.length),
    fx_sessions: report.phases?.['fx-main']?.session_id ? 1 : 0,
    pi_sessions: report.phases?.['pi-main']?.session_id ? 1 : 0,
    allowance_cost: round((totalsFor(fxCalls).allowance_cost + totalsFor(piCalls).allowance_cost), 8),
    list_cost: round((totalsFor(fxCalls).list_cost + totalsFor(piCalls).list_cost), 8),
    by_phase: Object.fromEntries(Object.entries(report.phases ?? {}).filter(([, entry]) => !entry.skipped).map(([name, entry]) => [name, entry.analysis?.totals ?? null])),
    fx: {
      calls: fxCalls.length,
      allowance_cost: totalsFor(fxCalls).allowance_cost,
      list_cost: totalsFor(fxCalls).list_cost,
    },
    pi: {
      calls: piCalls.length,
      allowance_cost: totalsFor(piCalls).allowance_cost,
      list_cost: totalsFor(piCalls).list_cost,
    },
  }
  return report
}

export function recomputeLiveReport(report) {
  for (const [phase, entry] of Object.entries(report.phases ?? {})) {
    if (!entry || entry.skipped) continue
    const providerUsages = entry.proxy?.usage_from_sse ?? []
    if (phase.startsWith('fx-') && Array.isArray(entry.raw_model_calls)) {
      entry.raw_model_calls = normalizeFxRows(entry.raw_model_calls, providerUsages)
      entry.analysis = analyzeUsage(entry.raw_model_calls, phase)
    } else if (phase.startsWith('pi-') && Array.isArray(entry.raw_usage_rows)) {
      entry.raw_usage_rows = normalizePiRows(entry.raw_usage_rows, providerUsages)
      entry.analysis = analyzeUsage(entry.raw_usage_rows, phase)
    }
  }
  finalizeLiveReport(report)
  report.recomputed_at = new Date().toISOString()
  return report
}

export async function runCacheLiveCheck(options = {}) {
  if (!pin) throw new Error('No pinned FX artifact for ' + FX_TARGET)
  if (!existsSync(FX_BINARY)) throw new Error('Pinned FX missing; run npm --prefix tools/pi-subagent-bridge run spike:fx -- --setup')
  const binaryHash = sha256(readFileSync(FX_BINARY))
  if (binaryHash !== pin.binary_sha256) throw new Error('FX binary does not match the checked-in release pin')
  if (!existsSync(PI_BINARY)) throw new Error('Pi binary missing at ' + PI_BINARY)
  ensureDir(scratchRoot)
  const runRoot = mkdtempSync(join(scratchRoot, 'fx-cache-live-'))
  const proxy = await startProxy()
  const report = {
    script: 'cache-live.mjs',
    command: 'node tools/pi-subagent-bridge/experiment/fx/cache-live.mjs ' + process.argv.slice(2).join(' ').trim(),
    started_at: new Date().toISOString(),
    pin: { version: pin.version, binary_sha256: binaryHash },
    runtime: { node: process.version, pi: { path: PI_BINARY, version: execFileSync(PI_BINARY, ['--version'], { encoding: 'utf8', timeout: 10000 }).trim() } },
    model: { provider: 'opencode-go', model: 'deepseek-v4.1-flash', effort: 'high' },
    budget: {
      included_go_allowance_only: true,
      extra_usage_purchases: false,
      bounded_sessions: { fx: 1, pi: 1, fx_resumption: 1, pi_resumption: 1 },
      notes: 'Stops on first quota/429/402 response; live concurrency beyond 4 is unmeasured by design.',
    },
    prompts: { main: MAIN_PROMPT, resume: RESUME_PROMPT },
    run_root: runRoot,
    proxy_base_url: proxy.baseUrl,
    phases: {},
    stopped_by_quota: false,
    quota_stop: null,
    live_concurrency: {
      deterministic_1_4: 'covered by cache-prefix.mjs (4 concurrent sessions identical prefix)',
      live_1_4_8_16: 'unmeasured: bounded live comparison uses one FX and one Pi session plus one resumption each; no extra concurrency spend without explicit quota headroom',
    },
  }
  let stopped = false
  let quotaCallback = null
  proxy.setOnQuota(record => {
    report.stopped_by_quota = true
    report.quota_stop = { phase: record.phase, status: record.status, error: record.response_text.slice(0, 500) }
    if (quotaCallback) quotaCallback()
  })
  const activeStoppers = new Set()
  const quotaHandle = {
    register(child, stop) { activeStoppers.add(stop); quotaCallback = () => { for (const stopper of activeStoppers) stopper() } },
    unregister(child) { activeStoppers.clear(); quotaCallback = null },
  }
  function detectQuotaFromRun(result, rows, phaseRecords, phase) {
    const text = [result.stderr, result.stdout].join('\n')
    const errors = rows?.filter?.(row => row.error_message || row.stop_reason === 'error') ?? []
    const hit = result.quotaKilled || QUOTA_PATTERN.test(text) || errors.some(row => QUOTA_PATTERN.test(String(row.error_message ?? ''))) || phaseRecords.some(record => record.quota_signal || record.status === 429 || record.status === 402)
    if (hit) {
      report.stopped_by_quota = true
      report.quota_stop = report.quota_stop ?? { phase, error: text.slice(-800) }
      stopped = true
    }
    return hit
  }
  const guard = installSignalGuard('cache-live')
  activeGuard = guard
  try {
    const token = exportOpenCodeToken()
    const secretDir = ensureDir(join(runRoot, 'secrets'))
    const tokenJsonPath = join(secretDir, 'opencode-auth.json')
    writeFileSync(tokenJsonPath, JSON.stringify([{ active: true, integrationID: 'opencode', value: { type: 'oauth', access: token } }]), { mode: 0o600 })
    const binDir = ensureDir(join(runRoot, 'bin'))
    const fakeOpenCode = join(binDir, 'opencode')
    const shimLogPath = join(runRoot, 'opencode-shim-invocations.log')
    writeFileSync(fakeOpenCode, `#!/bin/sh
if [ "$1" = auth ] && [ "$2" = export ] && [ "$3" = opencode ]; then
  printf '%s\\n' "$$" >> ${JSON.stringify(shimLogPath)}
  cat ${JSON.stringify(tokenJsonPath)}
  exit 0
fi
exit 1
`)
    chmodSync(fakeOpenCode, 0o755)
    const shimCount = () => existsSync(shimLogPath) ? readFileSync(shimLogPath, 'utf8').trim().split('\n').filter(Boolean).length : 0
    const basePath = [binDir, '/Users/josh/.local/bin', '/usr/bin', '/bin', '/usr/sbin', '/sbin'].join(':')
    const baseSettings = JSON.parse(readFileSync(join(root, 'tools/sync/fx-settings.json'), 'utf8'))
    const fxAuthCommand = baseSettings.providers['opencode-go'].auth.command
    const fxHome = join(runRoot, 'fx-home')
    const fxProfile = ensureDir(fxHome)
    const fxRepo = makeFixtureRepo(join(runRoot, 'repo-fx'))
    const fxSettings = {
      auto_upgrade: false,
      cache_warming: false,
      session_titles: false,
      max_agent_steps: 30,
      auto_compact_percent: FX_AUTO_COMPACT_PERCENT,
      provider: 'opencode-go',
      models: { 'opencode-go': 'deepseek-v4.1-flash' },
      providers: {
        'opencode-go': {
          protocol: 'openai-chat-completions',
          base_url: proxy.baseUrl,
          auth: { type: 'command', command: fxAuthCommand },
          model_metadata: {
            'deepseek-v4.1-flash': {
              context_window: FX_CONTEXT_WINDOW,
              max_output_tokens: 8192,
              supports_tool_use: true,
              supports_vision: true,
              reasoning_efforts: { high: { reasoning_effort: 'high' } },
            },
          },
        },
      },
      permission: { '*': 'deny', read: 'allow', edit: 'allow', write: 'allow', shell: 'allow', bash: 'allow', subagent: 'deny', toolbox: 'deny', web_fetch: 'deny', web_search: 'deny' },
      workspaces: { [fxRepo]: { enableAllProjectMcpServers: false } },
    }
    writeFileSync(join(fxProfile, 'settings.json'), JSON.stringify(fxSettings), { mode: 0o600 })
    const fxEnv = {
      PATH: basePath,
      HOME: join(runRoot, 'fx-user-home'),
      FX_HOME: fxProfile,
      FX_AUTO_UPGRADE: '0',
      FX_DISABLE_KEYCHAIN: '1',
      FX_HERDR: '0',
      FX_SOUND: 'off',
      SHELL: '/bin/sh',
      TMPDIR: runRoot,
    }
    ensureDir(fxEnv.HOME)

    let fxSessionId = null
    let fxMainRowsBefore = 0
    async function runFxPhase(phase, extraArgs, prompt, verify) {
      if (stopped) { report.phases[phase] = { skipped: true, reason: 'stopped at quota' }; return null }
      proxy.setPhase(phase)
      const phaseStart = proxy.records.length
      const shimBefore = shimCount()
      const logPath = fxSessionId ? join(fxProfile, 'sessions/v2', fxSessionId, 'log.jsonl') : null
      const rowsBefore = logPath && existsSync(logPath) ? parseJsonLines(readFileSync(logPath, 'utf8')).length : 0
      const result = await runChild({
        binary: FX_BINARY,
        args: ['ask', '--json', '--provider', 'opencode-go', '--model', 'deepseek-v4.1-flash', '--effort', 'high', '--config', 'max_agent_steps=30', ...extraArgs, '--', prompt],
        cwd: fxRepo,
        env: fxEnv,
        timeoutMs: 300000,
        onQuota: quotaHandle,
      })
      let parsed = null
      try { parsed = JSON.parse(result.stdout) } catch { }
      if (parsed?.session_id) fxSessionId = fxSessionId ?? parsed.session_id
      const sessionRows = fxSessionId ? fxLogRows(fxProfile, fxSessionId) : []
      const newRows = sessionRows.slice(rowsBefore)
      const phaseRecords = proxy.records.slice(phaseStart)
      const providerUsages = phaseRecords.map(record => record.response_usage)
      const calls = normalizeFxRows(fxModelCalls(newRows), providerUsages)
      const compactions = fxCompactionRows(newRows)
      const analysis = analyzeUsage(calls, phase)
      const acceptance = verify(parsed?.final_output ?? '')
      const stdoutPath = join(runRoot, `${phase}.stdout.json`)
      const stderrPath = join(runRoot, `${phase}.stderr`)
      writeFileSync(stdoutPath, result.stdout)
      writeFileSync(stderrPath, result.stderr)
      const quotaHit = detectQuotaFromRun(result, calls, phaseRecords, phase)
      const entry = {
        phase,
        exit_code: result.code,
        signal: result.signal,
        timed_out: result.timedOut,
        quota_killed: result.quotaKilled,
        elapsed_ms: round(result.elapsedMs, 1),
        session_id: fxSessionId,
        returned_session_id: parsed?.session_id ?? null,
        json_usage: parsed?.usage ?? null,
        json_error: parsed?.error ?? null,
        steps: parsed?.steps ?? null,
        final_output: parsed?.final_output ?? null,
        acceptance,
        acceptance_passed: acceptance.passed,
        helper_invocations: shimCount() - shimBefore,
        proxy: phaseProxySummary(proxy.records, phase),
        raw_model_calls: calls,
        raw_compaction_records: compactions,
        compaction_trace_lines: fxCompactionRows(sessionRows).length,
        analysis,
        stdout_path: stdoutPath,
        stderr_path: stderrPath,
        stderr_tail: result.stderr.slice(-1500),
        quota_hit: quotaHit,
      }
      report.phases[phase] = entry
      return entry
    }

    const fxMain = await runFxPhase('fx-main', [], MAIN_PROMPT, finalText => verifyAcceptance(fxRepo, finalText, 'PROOF: cache task complete'))
    if (!fxMain?.quota_hit && !stopped) {
      await runFxPhase('fx-resume', fxSessionId ? ['--resume', fxSessionId] : [], RESUME_PROMPT, finalText => verifyResumeAcceptance(fxRepo, finalText, 'PROOF: cache resume complete'))
    } else {
      report.phases['fx-resume'] = { skipped: true, reason: 'stopped before fx resume' }
    }

    const piAgentDir = ensureDir(join(runRoot, 'pi-agent'))
    const piSessions = ensureDir(join(runRoot, 'pi-sessions'))
    const sourceAuth = join(process.env.HOME ?? '/Users/josh', '.pi/agent/auth.json')
    if (!existsSync(sourceAuth)) throw new Error('Pi opencode-go auth missing at ' + sourceAuth)
    copyFileSync(sourceAuth, join(piAgentDir, 'auth.json'))
    writeFileSync(join(piAgentDir, 'settings.json'), JSON.stringify({
      defaultProvider: 'opencode-go',
      defaultModel: 'deepseek-v4.1-flash',
      defaultThinkingLevel: 'high',
      quietStartup: true,
      cacheWarming: 'off',
      enableInstallTelemetry: false,
      hideThinkingBlock: true,
      defaultProjectTrust: 'always',
      compaction: { enabled: true, reserveTokens: PI_RESERVE_TOKENS, keepRecentTokens: PI_KEEP_RECENT_TOKENS },
    }))
    writeFileSync(join(piAgentDir, 'models.json'), JSON.stringify({
      providers: {
        'opencode-go': {
          baseUrl: proxy.baseUrl,
          modelOverrides: {
            'deepseek-v4.1-flash': { contextWindow: PI_CONTEXT_WINDOW, maxTokens: 8192 },
          },
        },
      },
    }))
    const piRepo = makeFixtureRepo(join(runRoot, 'repo-pi'))
    const piEnv = {
      ...process.env,
      PATH: basePath,
      HOME: join(runRoot, 'pi-user-home'),
      PI_TELEMETRY: '0',
      PI_OFFLINE: '1',
      PI_SKIP_VERSION_CHECK: '1',
      TMPDIR: runRoot,
    }
    ensureDir(piEnv.HOME)
    const piSessionId = randomUUID()
    const piArgs = prompt => [
      '-p', '--mode', 'json',
      '--model', 'opencode-go/deepseek-v4.1-flash:high', '--thinking', 'high',
      '--agent-dir', piAgentDir, '--session-dir', piSessions, '--session-id', piSessionId,
      '--no-extensions', '--no-skills', '--no-prompt-templates', '--no-mcp', '--no-context-files', '--approve',
      '--', prompt,
    ]
    async function runPiPhase(phase, prompt, verify) {
      if (stopped) { report.phases[phase] = { skipped: true, reason: 'stopped at quota' }; return null }
      proxy.setPhase(phase)
      const phaseStart = proxy.records.length
      const sessionBefore = readPiSession(piSessions, piSessionId)
      const entryCountBefore = sessionBefore?.rows.length ?? 0
      const result = await runChild({
        binary: PI_BINARY,
        args: piArgs(prompt),
        cwd: piRepo,
        env: piEnv,
        timeoutMs: 300000,
        onQuota: quotaHandle,
      })
      const stdoutPath = join(runRoot, `${phase}.stdout.jsonl`)
      const stderrPath = join(runRoot, `${phase}.stderr`)
      writeFileSync(stdoutPath, result.stdout)
      writeFileSync(stderrPath, result.stderr)
      const events = piEventsUsage(result.stdout)
      const session = readPiSession(piSessions, piSessionId)
      const newEntries = (session?.rows ?? []).slice(entryCountBefore)
      const phaseRecords = proxy.records.slice(phaseStart)
      const providerUsages = phaseRecords.map(record => record.response_usage)
      const usageRows = normalizePiRows(piUsageRows(newEntries), providerUsages)
      const analysis = analyzeUsage(usageRows, phase)
      const combinedText = events.final_text || [...newEntries].reverse().filter(row => row.type === 'message' && row.message?.role === 'assistant').flatMap(row => (row.message.content ?? []).filter(block => block.type === 'text').map(block => block.text)).join('')
      const acceptance = verify(combinedText)
      const quotaHit = detectQuotaFromRun(result, usageRows, phaseRecords, phase) || events.errors.some(error => QUOTA_PATTERN.test(String(error)))
      if (quotaHit) {
        report.stopped_by_quota = true
        report.quota_stop = report.quota_stop ?? { phase, error: events.errors.join('; ').slice(0, 800) }
        stopped = true
      }
      const entry = {
        phase,
        exit_code: result.code,
        signal: result.signal,
        timed_out: result.timedOut,
        quota_killed: result.quotaKilled,
        elapsed_ms: round(result.elapsedMs, 1),
        session_id: piSessionId,
        session_path: session?.path ?? null,
        acceptance,
        acceptance_passed: acceptance.passed,
        final_text: combinedText.slice(0, 2000),
        errors: events.errors,
        assistant_messages_reported: events.assistant_messages,
        proxy: phaseProxySummary(proxy.records, phase),
        raw_usage_rows: usageRows,
        analysis,
        stdout_path: stdoutPath,
        stderr_path: stderrPath,
        stderr_tail: result.stderr.slice(-1500),
        quota_hit: quotaHit,
      }
      report.phases[phase] = entry
      return entry
    }

    if (!stopped) {
      const piMain = await runPiPhase('pi-main', MAIN_PROMPT, finalText => verifyAcceptance(piRepo, finalText, 'PROOF: cache task complete'))
      if (!piMain?.quota_hit && !stopped) await runPiPhase('pi-resume', RESUME_PROMPT, finalText => verifyResumeAcceptance(piRepo, finalText, 'PROOF: cache resume complete'))
      else report.phases['pi-resume'] = { skipped: true, reason: 'stopped before pi resume' }
    } else {
      report.phases['pi-main'] = { skipped: true, reason: 'stopped at quota' }
      report.phases['pi-resume'] = { skipped: true, reason: 'stopped at quota' }
    }

    report.proxy_records = proxy.records.map(record => ({
      index: record.index,
      phase: record.phase,
      method: record.method,
      url: record.url,
      status: record.status,
      session_header: record.headers['x-opencode-session'] ?? null,
      prefix_sha256: record.prefix?.hashes.prefix_sha256 ?? null,
      response_usage: record.response_usage,
      quota_signal: record.quota_signal ?? false,
    }))
    finalizeLiveReport(report)
    writeFileSync(join(runRoot, 'proxy-captures.json'), JSON.stringify(proxy.records.map(record => ({ ...record, raw: record.raw, response_text: record.response_text })), null, 2))
  } finally {
    await proxy.close()
    activeGuard = null
    guard.finish()
  }
  report.finished_at = new Date().toISOString()
  const outputPath = options.output ?? join(scratchRoot, 'fx-cache-live.json')
  writeFileSync(outputPath, JSON.stringify(report, null, 2))
  report.output_path = outputPath
  return report
}

function printSummary(report) {
  console.log(JSON.stringify({
    output: report.output_path,
    run_root: report.run_root,
    stopped_by_quota: report.stopped_by_quota,
    quota_stop: report.quota_stop,
    config: report.config,
    phases: Object.fromEntries(Object.entries(report.phases).map(([name, value]) => [name, value.skipped ? { skipped: true, reason: value.reason } : {
      exit_code: value.exit_code,
      acceptance_passed: value.acceptance_passed,
      session_id: value.session_id,
      provider_requests: value.proxy?.provider_requests,
      per_turn_hit_rate: value.analysis?.per_turn_hit_rate,
      steady_min_hit_rate: value.analysis?.steady_min_hit_rate,
      steady_median_hit_rate: value.analysis?.steady_median_hit_rate,
      first_post_compaction_turn: value.analysis?.first_post_compaction_turn,
      compaction_calls: value.analysis?.totals?.compaction_calls,
      totals: value.analysis?.totals,
      headers: value.proxy?.headers,
      helper_invocations: value.helper_invocations,
    }])),
    comparison: report.comparison,
    spend: report.spend,
  }, null, 2))
}

const USAGE = `Usage: node tools/pi-subagent-bridge/experiment/fx/cache-live.mjs [--output path]
       node tools/pi-subagent-bridge/experiment/fx/cache-live.mjs --analyze-report report.json [--output path]

Run or recompute the bounded live FX-vs-Pi cache comparison.

Options:
  --output path         Write the JSON report to path
  --analyze-report file Recompute from a saved report without provider calls
  -h, --help            Show this help

Signals: SIGINT/SIGTERM stop active children, clean up, and die by the signal (shell exit 130); a second signal forces exit.

Examples:
  TMPDIR="$PWD/.work/tmp" node tools/pi-subagent-bridge/experiment/fx/cache-live.mjs
  node tools/pi-subagent-bridge/experiment/fx/cache-live.mjs --analyze-report .work/tmp/fx-cache-live-raw-initial.json --output .work/tmp/fx-cache-live.json`

async function main() {
  const args = process.argv.slice(2)
  if (args.includes('-h') || args.includes('--help')) {
    console.log(USAGE)
    return
  }
  let output
  let analyzeReport
  for (let index = 0; index < args.length; index++) {
    if (args[index] === '--output' || args[index] === '--analyze-report') {
      const option = args[index]
      const value = args[++index]
      if (!value || value.startsWith('--')) {
        console.error(`cache-live.mjs: ${option} requires a path\n\n` + USAGE)
        process.exitCode = 2
        return
      }
      if (option === '--output') output = value
      else analyzeReport = value
    } else {
      console.error(`cache-live.mjs: unknown argument ${args[index]}\n\n` + USAGE)
      process.exitCode = 2
      return
    }
  }
  if (analyzeReport) {
    const report = recomputeLiveReport(JSON.parse(readFileSync(analyzeReport, 'utf8')))
    const outputPath = output ?? join(scratchRoot, 'fx-cache-live-recomputed.json')
    writeFileSync(outputPath, JSON.stringify(report, null, 2))
    report.output_path = outputPath
    printSummary(report)
    return
  }
  const report = await runCacheLiveCheck({ output })
  printSummary(report)
}

if (import.meta.url === pathToFileURL(process.argv[1] ?? '').href) await main()
