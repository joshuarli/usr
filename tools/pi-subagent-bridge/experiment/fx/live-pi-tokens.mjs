import { copyFileSync, existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { spawn, execFileSync } from 'node:child_process'
import { join } from 'node:path'
import { SCRATCH_ROOT, PI_BINARY, parseJsonLines, round } from './bench-lib.mjs'
import { TASKS, provisionRepo, toolchainPath } from './live-pilot.mjs'
import { workerEnvironment } from '../../src/worker-env.ts'

const argv = process.argv.slice(2)
const selected = []
const wallIndex = argv.indexOf('--wall-ms')
const wallMs = wallIndex >= 0 ? Number(argv[wallIndex + 1]) : 900000
if (argv.includes('--tasks')) {
  const value = argv[argv.indexOf('--tasks') + 1]
  selected.push(...value.split(','))
} else {
  selected.push(...TASKS.map(task => task.key))
}
const maxJobs = 4
if (selected.length > maxJobs) throw new Error('bounded live benchmark permits at most ' + maxJobs + ' jobs')

mkdirSync(SCRATCH_ROOT, { recursive: true })
const runRoot = mkdtempSync(join(SCRATCH_ROOT, 'live-pi-'))
const home = join(runRoot, 'home'), repo = join(home, 'repo')
mkdirSync(home, { recursive: true })
const agentDir = join(runRoot, 'pi-agent')
mkdirSync(agentDir, { recursive: true, mode: 0o700 })
const sourceAuth = join(process.env.HOME ?? '', '.pi/agent/auth.json')
const sourceModels = join(process.env.HOME ?? '', '.pi/agent/models-store.json')
if (!existsSync(sourceAuth)) throw new Error('Pi opencode-go auth is unavailable at ' + sourceAuth)
const auth = JSON.parse(readFileSync(sourceAuth, 'utf8'))
if (!auth['opencode-go']) throw new Error('Pi auth has no opencode-go credential')
copyFileSync(sourceAuth, join(agentDir, 'auth.json'))
if (existsSync(sourceModels)) copyFileSync(sourceModels, join(agentDir, 'models-store.json'))
writeFileSync(join(agentDir, 'settings.json'), JSON.stringify({
  defaultProvider: 'opencode-go',
  defaultModel: 'deepseek-v4.1-flash',
  defaultThinkingLevel: 'high',
  quietStartup: true,
  cacheWarming: 'off',
  enableInstallTelemetry: false,
  hideThinkingBlock: true,
  defaultProjectTrust: 'always',
}))

const env = {
  ...workerEnvironment(),
  PATH: toolchainPath() + ':' + (process.env.PATH ?? '/usr/bin:/bin'),
  PI_TELEMETRY: '0',
  PI_OFFLINE: '1',
  PI_SKIP_VERSION_CHECK: '1',
  CARGO_HOME: join(SCRATCH_ROOT, 'cargo-home'),
  CARGO_NET_OFFLINE: 'true',
}
const baseArgs = [
  '-p', '--mode', 'json', '--model', 'opencode-go/deepseek-v4.1-flash:high', '--thinking', 'high',
  '--agent-dir', agentDir, '--no-session', '--session-dir', join(repo, '.work', 'pi-sessions'),
  '--no-extensions', '--no-skills', '--no-prompt-templates', '--no-mcp', '--no-context-files', '--approve',
]

function checkModelAvailable() {
  const output = execFileSync(PI_BINARY, ['--agent-dir', agentDir, '--no-extensions', '--no-skills', '--no-prompt-templates', '--no-mcp', '--no-context-files', '--list-models', 'opencode-go'], { encoding: 'utf8', env, timeout: 30000 })
  if (!output.includes('deepseek-v4.1-flash')) throw new Error('Pinned Pi model opencode-go/deepseek-v4.1-flash is unavailable')
  return output.split('\n').find(line => line.includes('deepseek-v4.1-flash'))?.trim() ?? ''
}

function extractUsage(records) {
  const assistantMessages = []
  let finalText = ''
  const toolCalls = []
  const toolDurations = []
  for (const record of records) {
    if (record.type === 'message_end' && record.message?.role === 'assistant') {
      assistantMessages.push(record.message)
      const text = (record.message.content ?? []).filter(block => block.type === 'text').map(block => block.text).join('')
      if (text) finalText = text
    } else if (record.type === 'tool_execution_start') {
      toolCalls.push({ id: record.toolCallId, name: record.toolName })
    } else if (record.type === 'tool_execution_end') {
      const call = toolCalls.find(item => item.id === record.toolCallId)
      if (call) { call.isError = record.isError; call.durationMs = record.durationMs; toolDurations.push(record.durationMs) }
    }
  }
  const usageRows = assistantMessages.map(message => ({
    stopReason: message.stopReason ?? null,
    errorMessage: message.errorMessage ?? null,
    usage: message.usage ?? null,
  }))
  const sum = field => assistantMessages.reduce((total, message) => total + (typeof message.usage?.[field] === 'number' ? message.usage[field] : 0), 0)
  const uncachedInput = sum('input'), cacheRead = sum('cacheRead'), cacheWrite = sum('cacheWrite'), output = sum('output'), reasoning = sum('reasoning')
  const promptTotal = uncachedInput + cacheRead + cacheWrite
  return {
    finalText,
    assistantMessageCount: assistantMessages.length,
    usageByMessage: usageRows,
    toolCalls,
    toolDurations,
    errorMessages: usageRows.map(row => row.errorMessage).filter(Boolean),
    tokens: {
      uncached_input: uncachedInput,
      cache_read: cacheRead,
      cache_write: cacheWrite,
      prompt_total: promptTotal,
      output,
      reasoning_reported: reasoning,
      cache_read_ratio: promptTotal > 0 ? round(cacheRead / promptTotal, 4) : null,
    },
  }
}

async function runTask(task, index) {
  const wt = join(repo, '.work', 'wt', 'pi-' + task.key)
  execFileSync('git', ['-C', repo, 'worktree', 'add', '-qb', 'pi-' + task.key, wt, repoBase], { encoding: 'utf8', timeout: 10000 })
  const started = performance.now()
  const child = spawn(PI_BINARY, [...baseArgs, '--', task.prompt], { cwd: wt, env, detached: true, stdio: ['ignore', 'pipe', 'pipe'] })
  let stdout = '', stderr = '', timedOut = false
  child.stdout.on('data', chunk => { stdout += chunk; if (stdout.length > 16 * 1024 * 1024) { try { process.kill(-child.pid, 'SIGKILL') } catch { } } })
  child.stderr.on('data', chunk => { stderr += chunk; if (stderr.length > 2 * 1024 * 1024) { try { process.kill(-child.pid, 'SIGKILL') } catch { } } })
  const timer = setTimeout(() => {
    timedOut = true
    try { process.kill(-child.pid, 'SIGKILL') } catch { try { child.kill('SIGKILL') } catch { } }
  }, wallMs)
  const exit = await new Promise(resolve => child.once('close', (code, signal) => resolve({ code, signal })))
  clearTimeout(timer)
  const elapsedMs = performance.now() - started
  const records = parseJsonLines(stdout)
  const extracted = extractUsage(records)
  let parentChecksPassed = false, checkError = null
  try { task.verify(wt, extracted.finalText); parentChecksPassed = true } catch (error) { checkError = String(error).slice(0, 600) }
  const errorText = [stderr, ...extracted.errorMessages].join('\n')
  const quotaError = /GoUsageLimitError|FreeUsageLimitError|Monthly usage limit reached|available balance|insufficient_quota|quota|usage limit|allowance/i.test(errorText)
  const providerError = extracted.usageByMessage.some(row => row.stopReason === 'error') || quotaError
  const status = execFileSync('git', ['-C', wt, 'status', '--porcelain'], { encoding: 'utf8' }).trim()
  const stdoutPath = join(runRoot, `job-${index}-${task.key}.stdout.jsonl`)
  const stderrPath = join(runRoot, `job-${index}-${task.key}.stderr`)
  writeFileSync(stdoutPath, stdout)
  writeFileSync(stderrPath, stderr)
  return {
    index, task: task.key, tier: task.tier,
    command: `${PI_BINARY} ${[...baseArgs, '--', task.prompt].join(' ')}`,
    model: 'opencode-go/deepseek-v4.1-flash', effort: 'high', wall_ms_bound: wallMs,
    exit_code: exit.code, exit_signal: exit.signal, timed_out: timedOut,
    elapsed_ms: round(elapsedMs, 1),
    state: timedOut ? 'timed_out' : providerError ? 'provider_error' : exit.code === 0 ? 'succeeded' : 'failed',
    provider_error: providerError, quota_error: quotaError,
    assistant_message_count: extracted.assistantMessageCount,
    tokens: extracted.tokens,
    usage_by_message: extracted.usageByMessage,
    tool_call_count: extracted.toolCalls.length,
    tool_calls: extracted.toolCalls.map(call => ({ name: call.name, isError: call.isError ?? null })),
    final_text: extracted.finalText.slice(0, 2000),
    parent_checks_passed: parentChecksPassed,
    check_error: checkError,
    worktree_changes: status ? status.split('\n').filter(Boolean) : [],
    error_text_tail: errorText.slice(-1000),
    stderr_tail: stderr.slice(-1000),
    raw_stdout_path: stdoutPath, raw_stderr_path: stderrPath,
  }
}

const report = {
  script: 'live-pi-tokens.mjs',
  command: 'node tools/pi-subagent-bridge/experiment/fx/live-pi-tokens.mjs ' + argv.join(' '),
  started_at: new Date().toISOString(),
  provider: 'opencode-go',
  model: 'deepseek-v4.1-flash',
  effort: 'high',
  runtime: { pi: { path: PI_BINARY, version: execFileSync(PI_BINARY, ['--version'], { encoding: 'utf8' }).trim() }, node: process.version },
  isolation: {
    agent_dir: agentDir,
    flags: baseArgs,
    note: 'private git fixture and worktrees; isolated Pi agent dir copied auth.json/models-store.json and minimal settings; wrapper explicit extensions remain; cacheWarming off; no-session; ambient skills/templates/context/MCP suppressed',
  },
  budget: { max_new_live_jobs: maxJobs, planned_jobs: selected.length, strict_go_allowance: true, extra_usage_purchases: false },
  jobs: [],
}
let repoBase = null
let stoppedByQuota = false
try {
  report.model_preflight_line = checkModelAvailable()
  repoBase = provisionRepo(repo)
  report.fixture_base_commit = repoBase
  for (let index = 0; index < selected.length; index++) {
    const task = TASKS.find(item => item.key === selected[index])
    if (!task) throw new Error('unknown task ' + selected[index])
    if (stoppedByQuota) {
      report.jobs.push({ index, task: task.key, skipped: true, reason: 'stopped at first quota error' })
      continue
    }
    const job = await runTask(task, index)
    report.jobs.push(job)
    if (job.quota_error) stoppedByQuota = true
  }
} finally {
  rmSync(join(agentDir, 'auth.json'), { force: true })
  rmSync(join(agentDir, 'models-store.json'), { force: true })
  report.finished_at = new Date().toISOString()
  report.jobs_run = report.jobs.filter(job => !job.skipped).length
  report.total_tokens = report.jobs.filter(job => job.tokens).reduce((total, job) => ({
    uncached_input: total.uncached_input + job.tokens.uncached_input,
    cache_read: total.cache_read + job.tokens.cache_read,
    cache_write: total.cache_write + job.tokens.cache_write,
    prompt_total: total.prompt_total + job.tokens.prompt_total,
    output: total.output + job.tokens.output,
    reasoning_reported: total.reasoning_reported + job.tokens.reasoning_reported,
  }), { uncached_input: 0, cache_read: 0, cache_write: 0, prompt_total: 0, output: 0, reasoning_reported: 0 })
  report.stopped_by_quota = stoppedByQuota
  report.run_root = runRoot
  writeFileSync(join(runRoot, 'report.json'), JSON.stringify(report, null, 2))
  writeFileSync(join(SCRATCH_ROOT, 'fx-bench-live-pi.json'), JSON.stringify(report, null, 2))
  console.log(JSON.stringify(report, null, 2))
}
