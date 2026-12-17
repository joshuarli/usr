import { createHash } from 'node:crypto'
import { createServer } from 'node:http'
import { spawn, execFileSync } from 'node:child_process'
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { pathToFileURL, fileURLToPath } from 'node:url'
import { FX_TARGET, pin } from './pin.mjs'
import { installSignalGuard } from './cache-runtime.mjs'

let activeGuard = null

export const PREFIX_BOUNDARY = Object.freeze({
  definition: 'Exact raw request bytes up to the messages array + all contiguous leading system messages (in order) + every top-level field after messages (tools, tool_choice, parallel_tool_calls, max_tokens, effort/request fields), excluding conversation messages after the leading system prefix.',
  rationale: 'OpenAI Chat Completions prompt caching matches the stable prompt prefix: model/request parameters, tool schemas, and system instructions before the growing conversation.',
  components: ['head_sha256 (bytes before messages array)', 'system_sha256 (leading system messages array bytes)', 'tools_sha256 (tools field bytes)', 'tail_sha256 (fields after messages)', 'prefix_sha256 (head + system array + tail bytes)'],
})

const root = fileURLToPath(new URL('../../../../', import.meta.url))

function sha256(bytes) {
  return createHash('sha256').update(bytes).digest('hex')
}

function skipWs(raw, index) {
  while (index < raw.length && /\s/.test(raw[index])) index++
  return index
}

function skipString(raw, index) {
  if (raw[index] !== '"') throw new Error('JSON string expected at ' + index)
  index++
  while (index < raw.length) {
    const ch = raw[index++]
    if (ch === '\\') { index++; continue }
    if (ch === '"') return index
  }
  throw new Error('unterminated JSON string')
}

function skipValue(raw, index) {
  index = skipWs(raw, index)
  const ch = raw[index]
  if (ch === '"') return skipString(raw, index)
  if (ch === '{' || ch === '[') {
    const close = ch === '{' ? '}' : ']'
    let depth = 0
    while (index < raw.length) {
      const c = raw[index]
      if (c === '"') { index = skipString(raw, index); continue }
      if (c === '{' || c === '[') depth++
      else if (c === '}' || c === ']') {
        depth--
        if (depth === 0) return index + 1
      }
      index++
    }
    throw new Error('unterminated JSON container')
  }
  while (index < raw.length && !/[,\]\}\s]/.test(raw[index])) index++
  return index
}

function objectFields(raw) {
  const fields = []
  let index = skipWs(raw, 0)
  if (raw[index] !== '{') throw new Error('JSON object expected')
  index++
  index = skipWs(raw, index)
  if (raw[index] === '}') return fields
  while (index < raw.length) {
    index = skipWs(raw, index)
    const keyStart = index
    const keyEnd = skipString(raw, index)
    const key = JSON.parse(raw.slice(keyStart, keyEnd))
    index = skipWs(raw, keyEnd)
    if (raw[index] !== ':') throw new Error('colon expected after ' + key)
    index = skipWs(raw, index + 1)
    const valueStart = index
    const valueEnd = skipValue(raw, valueStart)
    fields.push({ key, keyStart, valueStart, valueEnd })
    index = skipWs(raw, valueEnd)
    if (raw[index] === ',') { index++; continue }
    if (raw[index] === '}') break
    throw new Error('unexpected JSON separator at ' + index)
  }
  return fields
}

function arrayElements(raw, valueStart, valueEnd) {
  const elements = []
  let index = skipWs(raw, valueStart)
  if (raw[index] !== '[') throw new Error('array expected')
  index++
  index = skipWs(raw, index)
  if (raw[index] === ']') return elements
  while (index < valueEnd) {
    index = skipWs(raw, index)
    const start = index
    const end = skipValue(raw, start)
    elements.push({ start, end })
    index = skipWs(raw, end)
    if (raw[index] === ',') { index++; continue }
    if (raw[index] === ']') break
    throw new Error('unexpected array separator')
  }
  return elements
}

function parseToolboxMenu(systemMessages) {
  for (const message of systemMessages) {
    const content = message.content ?? ''
    const start = content.indexOf('<toolbox>')
    if (start < 0) continue
    const end = content.indexOf('</toolbox>', start)
    const block = content.slice(start, end < 0 ? undefined : end + '</toolbox>'.length)
    const sections = { skills: [], mcp_servers: [], tools: [] }
    let current = null
    for (const line of block.split('\n')) {
      if (line === 'Skills') current = 'skills'
      else if (line === 'MCP servers') current = 'mcp_servers'
      else if (line === 'Tools') current = 'tools'
      else if (line.startsWith('- ') && current) sections[current].push(line.slice(2))
    }
    return { sha256: sha256(block), block, sections }
  }
  return null
}

export function extractRequestPrefix(raw) {
  if (typeof raw !== 'string' || raw.length === 0) throw new Error('request body must be a non-empty serialized string')
  const fields = objectFields(raw)
  const body = JSON.parse(raw)
  const byKey = new Map(fields.map(field => [field.key, field]))
  const messages = byKey.get('messages')
  if (!messages) throw new Error('request has no messages field')
  const messageRanges = arrayElements(raw, messages.valueStart, messages.valueEnd)
  const messageValues = messageRanges.map(range => JSON.parse(raw.slice(range.start, range.end)))
  let leadingSystemCount = 0
  while (leadingSystemCount < messageValues.length && messageValues[leadingSystemCount]?.role === 'system') leadingSystemCount++
  const systemRanges = messageRanges.slice(0, leadingSystemCount)
  const systemRawParts = systemRanges.map(range => raw.slice(range.start, range.end))
  const systemJson = '[' + systemRawParts.join(',') + ']'
  const headRaw = raw.slice(0, messages.valueStart)
  const trailingFields = fields.filter(field => field.keyStart > messages.valueEnd)
  const tailRaw = trailingFields.length === 0 ? '' : raw.slice(trailingFields[0].keyStart, raw.length - 1)
  const toolsField = byKey.get('tools')
  const toolsRaw = toolsField ? raw.slice(toolsField.valueStart, toolsField.valueEnd) : ''
  const composite = Buffer.concat([Buffer.from(headRaw), Buffer.from('['), Buffer.from(systemRawParts.join(',')), Buffer.from(']'), Buffer.from(tailRaw)])
  const systemMessages = messageValues.slice(0, leadingSystemCount)
  const tools = body.tools ?? []
  const menu = parseToolboxMenu(systemMessages)
  const trailingObject = {}
  for (const field of trailingFields) trailingObject[field.key] = raw.slice(field.valueStart, field.valueEnd)
  return {
    raw,
    body,
    messageCount: messageValues.length,
    leadingSystemCount,
    headRaw,
    systemRawParts,
    systemJson,
    systemMessages,
    toolsRaw,
    tools,
    toolNames: tools.map(tool => tool?.function?.name ?? tool?.name ?? null),
    tailRaw,
    trailingFields: trailingObject,
    toolboxMenu: menu,
    toolboxMenuSha256: menu?.sha256 ?? null,
    hashes: {
      head_sha256: sha256(headRaw),
      system_sha256: sha256(systemJson),
      tools_sha256: sha256(toolsRaw),
      tail_sha256: sha256(tailRaw),
      prefix_sha256: sha256(composite),
    },
    bytes: {
      head: Buffer.byteLength(headRaw),
      system: Buffer.byteLength(systemJson),
      tools: Buffer.byteLength(toolsRaw),
      tail: Buffer.byteLength(tailRaw),
      prefix: composite.length,
    },
  }
}

function firstDiffIndex(left, right) {
  const limit = Math.min(left.length, right.length)
  for (let index = 0; index < limit; index++) if (left[index] !== right[index]) return index
  return left.length === right.length ? -1 : limit
}

function snippet(value, around) {
  const start = Math.max(0, around - 80)
  const end = Math.min(value.length, around + 120)
  return value.slice(start, end)
}

export function diffPrefixes(expected, actual, expectedLabel = 'expected', actualLabel = 'actual') {
  const diffs = []
  if (expected.hashes.head_sha256 !== actual.hashes.head_sha256) {
    let detail = `head bytes differ (${expected.bytes.head} vs ${actual.bytes.head})`
    const keys = new Set([...Object.keys(expected.body), ...Object.keys(actual.body)])
    for (const key of keys) {
      if (key === 'messages') continue
      const left = JSON.stringify(expected.body[key])
      const right = JSON.stringify(actual.body[key])
      if (left !== right) { detail += `; field ${key}: ${left} vs ${right}`; break }
    }
    diffs.push(`${expectedLabel} vs ${actualLabel}: ${detail}`)
  }
  if (expected.hashes.system_sha256 !== actual.hashes.system_sha256) {
    const left = expected.systemMessages
    const right = actual.systemMessages
    if (left.length !== right.length) diffs.push(`${expectedLabel} vs ${actualLabel}: leading system message count differs (${left.length} vs ${right.length})`)
    let reported = false
    for (let index = 0; index < Math.max(left.length, right.length); index++) {
      const a = left[index], b = right[index]
      if (!a || !b) {
        const extra = a ? expectedLabel : actualLabel
        const message = a ?? b
        diffs.push(`${expectedLabel} vs ${actualLabel}: leading system message[${index}] only in ${extra} (role=${message.role}, bytes=${JSON.stringify(message.content ?? '').length}, preview=${JSON.stringify(String(message.content ?? '').slice(0, 140))})`)
        reported = true
        continue
      }
      if (JSON.stringify(a) !== JSON.stringify(b)) {
        const offset = firstDiffIndex(String(a.content ?? ''), String(b.content ?? ''))
        diffs.push(`${expectedLabel} vs ${actualLabel}: leading system message[${index}] content differs at byte ${offset}; ${expectedLabel}=${JSON.stringify(snippet(String(a.content ?? ''), offset))} ${actualLabel}=${JSON.stringify(snippet(String(b.content ?? ''), offset))}`)
        reported = true
        break
      }
    }
    if (!reported && expected.hashes.system_sha256 !== actual.hashes.system_sha256) {
      const offset = firstDiffIndex(expected.systemJson, actual.systemJson)
      diffs.push(`${expectedLabel} vs ${actualLabel}: leading system array bytes differ at offset ${offset}; serialization/order changed`)
    }
  }
  if (expected.hashes.tools_sha256 !== actual.hashes.tools_sha256) {
    const leftNames = expected.toolNames
    const rightNames = actual.toolNames
    if (JSON.stringify(leftNames) !== JSON.stringify(rightNames)) {
      diffs.push(`${expectedLabel} vs ${actualLabel}: tool names/order differ; ${expectedLabel}=${JSON.stringify(leftNames)} ${actualLabel}=${JSON.stringify(rightNames)}`)
    } else {
      for (let index = 0; index < expected.tools.length; index++) {
        const left = JSON.stringify(expected.tools[index])
        const right = JSON.stringify(actual.tools[index])
        if (left !== right) {
          const offset = firstDiffIndex(left, right)
          diffs.push(`${expectedLabel} vs ${actualLabel}: tool[${index}] ${JSON.stringify(leftNames[index])} schema differs at byte ${offset}; ${expectedLabel}=${JSON.stringify(snippet(left, offset))} ${actualLabel}=${JSON.stringify(snippet(right, offset))}`)
          break
        }
      }
      if (expected.hashes.tools_sha256 !== actual.hashes.tools_sha256 && diffs.length === 0) {
        const offset = firstDiffIndex(expected.toolsRaw, actual.toolsRaw)
        diffs.push(`${expectedLabel} vs ${actualLabel}: tools bytes differ at offset ${offset} without semantic JSON change`)
      }
    }
  }
  if (expected.hashes.tail_sha256 !== actual.hashes.tail_sha256) {
    for (const key of new Set([...Object.keys(expected.trailingFields), ...Object.keys(actual.trailingFields)])) {
      if (key === 'tools') continue
      if (expected.trailingFields[key] !== actual.trailingFields[key]) {
        diffs.push(`${expectedLabel} vs ${actualLabel}: trailing field ${key} differs: ${expected.trailingFields[key]} vs ${actual.trailingFields[key]}`)
      }
    }
    if (expected.hashes.tools_sha256 === actual.hashes.tools_sha256 && !diffs.some(line => line.includes('tools'))) {
      const offset = firstDiffIndex(expected.tailRaw, actual.tailRaw)
      diffs.push(`${expectedLabel} vs ${actualLabel}: trailing request fields differ at raw offset ${offset}`)
    }
  }
  if (expected.hashes.prefix_sha256 !== actual.hashes.prefix_sha256 && diffs.length === 0) {
    const offset = firstDiffIndex(expected.hashes.prefix_sha256, actual.hashes.prefix_sha256)
    diffs.push(`${expectedLabel} vs ${actualLabel}: composite prefix hash differs (${expected.hashes.prefix_sha256} vs ${actual.hashes.prefix_sha256}), no component diff located`)
  }
  return diffs
}

function summarizeRequest(record) {
  const prefix = record.prefix
  return {
    phase: record.phase,
    prompt: record.prompt,
    index: record.index,
    header_session: record.headers['x-opencode-session'] ?? null,
    message_count: prefix.messageCount,
    leading_system_count: prefix.leadingSystemCount,
    tool_names: prefix.toolNames,
    toolbox_menu_sha256: prefix.toolboxMenuSha256,
    toolbox_menu: prefix.toolboxMenu?.block ?? null,
    toolbox_sections: prefix.toolboxMenu?.sections ?? null,
    prefix_bytes: prefix.bytes.prefix,
    hashes: prefix.hashes,
    component_bytes: prefix.bytes,
    raw_path: record.rawPath,
  }
}

function lastUserContent(body) {
  for (let index = (body.messages?.length ?? 0) - 1; index >= 0; index--) {
    if (body.messages[index]?.role === 'user') return String(body.messages[index].content ?? '')
  }
  return ''
}

function makeFixture(rootDir) {
  const home = join(rootDir, 'home')
  const profile = join(home, '.fx')
  const repo = join(home, 'repo')
  const work = repo
  for (const directory of [home, profile, repo, join(profile, 'skills/zeta'), join(profile, 'skills/alpha'), join(profile, 'skills/middle'), join(repo, 'out')]) {
    mkdirSync(directory, { recursive: true })
  }
  const skill = (name, description) => `---\nname: ${name}\ndescription: ${description}\n---\n${name} instructions\n`
  writeFileSync(join(profile, 'skills/zeta/SKILL.md'), skill('zeta', 'Zeta skill description.'))
  writeFileSync(join(profile, 'skills/alpha/SKILL.md'), skill('alpha', 'Alpha skill description.'))
  writeFileSync(join(profile, 'skills/middle/SKILL.md'), skill('middle', 'Middle skill description.'))
  writeFileSync(join(profile, 'AGENTS.md'), 'Host rules for the cache-prefix fixture.\n')
  writeFileSync(join(repo, 'AGENTS.md'), 'Workspace rules for the cache-prefix fixture.\n')
  writeFileSync(join(repo, 'a.txt'), 'alpha file\n')
  writeFileSync(join(repo, 'b.txt'), 'beta file\n')
  writeFileSync(join(repo, 'check.py'), 'from pathlib import Path\nprint("cache prefix fixture ok")\n')
  const git = (...args) => execFileSync('git', ['-C', repo, ...args], { encoding: 'utf8', timeout: 10000 }).trim()
  git('init', '-q')
  git('config', 'user.name', 'Cache Fixture')
  git('config', 'user.email', 'cache@example.com')
  git('add', '.')
  git('commit', '-qm', 'cache prefix fixture')
  return { home, profile, repo, work }
}

function makeSse(record, action) {
  const id = 'resp-' + record.index
  const base = { id, object: 'chat.completion.chunk', model: record.body.model, choices: [{ index: 0 }] }
  const delta = action?.final
    ? { role: 'assistant', content: action.final }
    : { role: 'assistant', tool_calls: [{ index: 0, id: 'call_' + record.index, type: 'function', function: { name: action.tool, arguments: JSON.stringify(action.args ?? {}) } }] }
  const chunks = [
    { ...base, choices: [{ index: 0, delta, finish_reason: action?.final ? 'stop' : 'tool_calls' }] },
    { ...base, choices: [], usage: { prompt_tokens: 100, completion_tokens: 5, total_tokens: 105, prompt_tokens_details: { cached_tokens: 50 } } },
  ]
  return { status: 200, headers: { 'content-type': 'text/event-stream' }, text: chunks.map(chunk => 'data: ' + JSON.stringify(chunk) + '\n\n').join('') + 'data: [DONE]\n\n' }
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
      let parsed = null
      try { parsed = JSON.parse(stdout) } catch { }
      resolve({ code, signal, stdout, stderr, json: parsed, timedOut })
    })
  })
}

function killGroup(pid, signal) {
  try { process.kill(-pid, signal); return } catch { }
  try { process.kill(pid, signal) } catch { }
}

export async function runCachePrefixCheck(options = {}) {
  const binary = options.binary ?? process.env.FX_BIN ?? join(root, '.work/tmp/fx-spike', FX_TARGET, 'installed-home/.local/bin/fx')
  if (!pin) throw new Error('No pinned FX artifact for ' + FX_TARGET)
  if (!existsSync(binary)) throw new Error('Pinned FX missing; run npm --prefix tools/pi-subagent-bridge run spike:fx -- --setup')
  const binaryHash = sha256(readFileSync(binary))
  if (binaryHash !== pin.binary_sha256) throw new Error('FX binary does not match the checked-in release pin')
  const scratchRoot = join(root, '.work/tmp')
  mkdirSync(scratchRoot, { recursive: true })
  const runRoot = mkdtempSync(join(scratchRoot, 'fx-cache-prefix-'))
  const rawRoot = join(runRoot, 'requests')
  mkdirSync(rawRoot, { recursive: true })
  const fixture = makeFixture(runRoot)
  const counts = new Map()
  const scripts = new Map()
  const allRequests = []
  let currentPhase = 'init'
  let serverFailure = null
  function scriptKeyFor(phase, rawPrompt) {
    const prefix = phase + '|'
    for (const key of scripts.keys()) {
      if (!key.startsWith(prefix)) continue
      const prompt = key.slice(prefix.length)
      if (rawPrompt === prompt || rawPrompt.startsWith(prompt + '\n')) return { key, prompt }
    }
    return null
  }
  const server = createServer(async (req, res) => {
    try {
      let raw = ''
      for await (const chunk of req) {
        raw += chunk
        if (raw.length > 4 * 1024 * 1024) throw new Error('request body too large')
      }
      const body = JSON.parse(raw)
      const rawPrompt = lastUserContent(body)
      const matched = scriptKeyFor(currentPhase, rawPrompt)
      const prompt = matched?.prompt ?? rawPrompt
      const record = { index: allRequests.length + 1, phase: currentPhase, prompt, url: req.url, headers: req.headers, raw, body }
      allRequests.push(record)
      const key = matched?.key
      const sequence = key ? scripts.get(key) : undefined
      if (!sequence) throw new Error('unscripted request in phase ' + currentPhase + ' for prompt ' + JSON.stringify(rawPrompt))
      const step = counts.get(key) ?? 0
      counts.set(key, step + 1)
      const action = sequence[step]
      if (!action) throw new Error('provider request budget exceeded in phase ' + currentPhase + ' step ' + step + ' of ' + sequence.length)
      const response = makeSse(record, action)
      res.writeHead(response.status, response.headers)
      res.end(response.text)
    } catch (error) {
      serverFailure = String(error)
      res.writeHead(500, { 'content-type': 'text/plain' })
      res.end('fixture error: ' + String(error))
    }
  })
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve))
  const baseUrl = `http://127.0.0.1:${server.address().port}/v1`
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
        base_url: baseUrl,
        auth: { type: 'none' },
        model_metadata: { 'fixture-model': { context_window: 32768, max_output_tokens: 2048, supports_tool_use: true, reasoning_efforts: { high: { reasoning_effort: 'high' } } } },
      },
    },
    permission: {
      '*': 'deny', read: 'allow', edit: 'allow', write: 'allow', shell: 'deny', bash: 'deny',
      toolbox: 'allow', skill: 'allow', capability_search: 'allow', install_skill: 'allow',
      subagent: 'deny', web_fetch: 'deny', web_search: 'deny',
    },
    workspaces: { [fixture.work]: { enableAllProjectMcpServers: false } },
  }
  writeFileSync(join(fixture.profile, 'settings.json'), JSON.stringify(settings))
  const env = {
    PATH: '/usr/bin:/bin',
    HOME: fixture.home,
    FX_HOME: fixture.profile,
    FX_AUTO_UPGRADE: '0',
    FX_DISABLE_KEYCHAIN: '1',
    FX_HERDR: '0',
    FX_SOUND: 'off',
    SHELL: '/bin/sh',
    TMPDIR: runRoot,
  }

  const failures = []
  const scenarios = {}
  function fail(scenario, message, diffs = []) {
    failures.push({ scenario, message, diffs })
  }
  function prefixFor(record) {
    if (!record.prefix) record.prefix = extractRequestPrefix(record.raw)
    return record.prefix
  }
  async function runPhase({ phase, prompt, extraArgs = [], argsPrefix = [] }) {
    currentPhase = phase
    const sequence = scripts.get(phase + '|' + prompt)
    if (!sequence) throw new Error('missing scripted sequence for ' + phase + '|' + prompt)
    const start = allRequests.length
    const child = await spawnFx(binary, [...argsPrefix, 'ask', '--json', '--provider', 'fixture', '--model', 'fixture-model', '--effort', 'high', '--config', 'max_agent_steps=10', ...extraArgs, '--', prompt], { cwd: fixture.work, env })
    if (serverFailure) {
      const message = serverFailure
      serverFailure = null
      throw new Error('fixture server failed: ' + message)
    }
    const records = allRequests.slice(start)
    for (const record of records) {
      const prefix = prefixFor(record)
      const rawPath = join(rawRoot, `${phase}-${record.index}.json`)
      writeFileSync(rawPath, record.raw)
      record.rawPath = rawPath
    }
    return { child, records }
  }
  function registerScript(phase, prompt, actions) {
    scripts.set(phase + '|' + prompt, actions)
  }
  function assertSamePrefix(scenario, label, expectedRecord, actualRecord, expectedLabel = 'baseline', actualLabel = label) {
    const expected = prefixFor(expectedRecord)
    const actual = prefixFor(actualRecord)
    if (expected.hashes.prefix_sha256 !== actual.hashes.prefix_sha256) {
      fail(scenario, `${label} prefix differs from ${expectedLabel}`, diffPrefixes(expected, actual, expectedLabel, actualLabel))
    }
  }

  const guard = installSignalGuard('cache-prefix')
  activeGuard = guard
  try {
    const baselinePrompt = 'cache-prefix baseline session'
    registerScript('same_session_multi_turn', baselinePrompt, [
      { tool: 'read_file', args: { path: 'a.txt' } },
      { tool: 'toolbox', args: { open: 'alpha' } },
      { final: 'baseline complete' },
    ])
    const baselineRun = await runPhase({ phase: 'same_session_multi_turn', prompt: baselinePrompt })
    const baseline = baselineRun.records
    scenarios.same_session_multi_turn = {
      exit_code: baselineRun.child.code,
      session_id: baselineRun.child.json?.session_id ?? null,
      requests: baseline.map(summarizeRequest),
    }
    if (baselineRun.child.code !== 0) fail('same_session_multi_turn', 'FX exited non-zero: ' + baselineRun.child.stderr.slice(0, 800))
    if (baseline.length !== 3) fail('same_session_multi_turn', `expected 3 provider requests, got ${baseline.length}`)
    if (baseline.length >= 1) {
      for (let index = 1; index < baseline.length; index++) assertSamePrefix('same_session_multi_turn', `turn ${index + 1}`, baseline[0], baseline[index], 'turn 1', `turn ${index + 1}`)
      const first = baseline[0].prefix
      if (first.leadingSystemCount < 4) fail('same_session_multi_turn', `expected at least 4 leading system messages, got ${first.leadingSystemCount}`)
      if (!first.toolNames.includes('toolbox')) fail('same_session_multi_turn', 'toolbox tool schema missing from tools: ' + JSON.stringify(first.toolNames))
      const skillLines = first.toolboxMenu?.sections.skills ?? []
      const expectedSkills = ['alpha: Alpha skill description.', 'middle: Middle skill description.', 'zeta: Zeta skill description.']
      if (JSON.stringify(skillLines) !== JSON.stringify(expectedSkills)) {
        fail('same_session_multi_turn', `toolbox skill ordering differs: got ${JSON.stringify(skillLines)}, expected ${JSON.stringify(expectedSkills)}`)
      }
    }

    const freshPrompt = 'cache-prefix fresh session'
    registerScript('fresh_session_same_profile', freshPrompt, [
      { tool: 'read_file', args: { path: 'b.txt' } },
      { tool: 'toolbox', args: { open: 'middle' } },
      { final: 'fresh complete' },
    ])
    const freshRun = await runPhase({ phase: 'fresh_session_same_profile', prompt: freshPrompt })
    const fresh = freshRun.records
    scenarios.fresh_session_same_profile = {
      exit_code: freshRun.child.code,
      session_id: freshRun.child.json?.session_id ?? null,
      distinct_session_id: freshRun.child.json?.session_id !== baselineRun.child.json?.session_id,
      requests: fresh.map(summarizeRequest),
    }
    if (freshRun.child.code !== 0) fail('fresh_session_same_profile', 'FX exited non-zero: ' + freshRun.child.stderr.slice(0, 800))
    if (fresh.length !== 3) fail('fresh_session_same_profile', `expected 3 provider requests, got ${fresh.length}`)
    if (fresh.length && baseline.length) {
      for (let index = 0; index < fresh.length; index++) assertSamePrefix('fresh_session_same_profile', `fresh request ${index + 1}`, baseline[0], fresh[index], 'baseline turn 1', `fresh request ${index + 1}`)
    }
    if (baselineRun.child.json?.session_id && baselineRun.child.json.session_id === freshRun.child.json?.session_id) fail('fresh_session_same_profile', 'fresh session reused the baseline session id')

    const concurrentPrompts = [1, 2, 3, 4].map(index => `cache-prefix concurrent ${index}`)
    for (const prompt of concurrentPrompts) registerScript('concurrent_4_sessions', prompt, [
      { tool: 'read_file', args: { path: 'a.txt' } },
      { final: 'concurrent complete' },
    ])
    currentPhase = 'concurrent_4_sessions'
    const concurrentStart = allRequests.length
    const concurrentChildren = await Promise.all(concurrentPrompts.map(prompt => spawnFx(binary, ['ask', '--json', '--provider', 'fixture', '--model', 'fixture-model', '--effort', 'high', '--config', 'max_agent_steps=10', '--', prompt], { cwd: fixture.work, env })))
    const concurrentRecords = allRequests.slice(concurrentStart)
    for (const record of concurrentRecords) {
      prefixFor(record)
      record.rawPath = join(rawRoot, `concurrent_4_sessions-${record.index}.json`)
      writeFileSync(record.rawPath, record.raw)
    }
    const concurrentByPrompt = new Map(concurrentPrompts.map(prompt => [prompt, concurrentRecords.filter(record => record.prompt === prompt)]))
    scenarios.concurrent_4_sessions = {
      sessions: concurrentPrompts.map((prompt, index) => ({
        prompt,
        exit_code: concurrentChildren[index].code,
        session_id: concurrentChildren[index].json?.session_id ?? null,
        requests: (concurrentByPrompt.get(prompt) ?? []).map(summarizeRequest),
      })),
    }
    concurrentChildren.forEach((child, index) => {
      if (child.code !== 0) fail('concurrent_4_sessions', `session ${index + 1} exited non-zero: ${child.stderr.slice(0, 500)}`)
    })
    if (concurrentRecords.length !== 8) fail('concurrent_4_sessions', `expected 8 provider requests across 4 sessions, got ${concurrentRecords.length}`)
    for (const prompt of concurrentPrompts) {
      const records = concurrentByPrompt.get(prompt) ?? []
      if (records.length !== 2) fail('concurrent_4_sessions', `${prompt}: expected 2 provider requests, got ${records.length}`)
      for (let index = 0; index < records.length; index++) {
        if (baseline.length) assertSamePrefix('concurrent_4_sessions', `${prompt} request ${index + 1}`, baseline[0], records[index], 'baseline turn 1', `${prompt} request ${index + 1}`)
      }
    }

    const gammaDir = join(fixture.profile, 'skills/gamma')
    mkdirSync(gammaDir, { recursive: true })
    writeFileSync(join(gammaDir, 'SKILL.md'), '---\nname: gamma\ndescription: Gamma skill description.\n---\ngamma instructions\n')

    const resumePrompt = 'cache-prefix resume after skill discovery change'
    const baselineSessionId = baselineRun.child.json?.session_id
    registerScript('toolbox_discovery_toggling_resume', resumePrompt, [
      { tool: 'read_file', args: { path: 'b.txt' } },
      { final: 'resume complete' },
    ])
    const resumeRun = await runPhase({ phase: 'toolbox_discovery_toggling_resume', prompt: resumePrompt, extraArgs: baselineSessionId ? ['--resume', baselineSessionId] : [] })
    const resumed = resumeRun.records
    const resumedNoteMessages = resumed.flatMap(record => record.prefix.body.messages
      .filter(message => typeof message.content === 'string' && message.content.includes('The toolbox now holds') && message.content.includes('gamma'))
      .map(message => ({ record: record.index, role: message.role, preview: message.content.slice(-400) })))
    scenarios.toolbox_discovery_toggling_resume = {
      exit_code: resumeRun.child.code,
      original_session_id: baselineSessionId ?? null,
      returned_session_id: resumeRun.child.json?.session_id ?? null,
      session_id_retained: baselineSessionId != null && resumeRun.child.json?.session_id === baselineSessionId,
      requests: resumed.map(summarizeRequest),
      added_skill_gamma_in_prefix: resumed.some(record => record.prefix.toolboxMenu?.sections.skills.some(line => line.startsWith('gamma:'))),
      gamma_reported_as_change_note: resumedNoteMessages,
    }
    if (resumeRun.child.code !== 0) fail('toolbox_discovery_toggling', 'resume exited non-zero: ' + resumeRun.child.stderr.slice(0, 800))
    if (resumed.length !== 2) fail('toolbox_discovery_toggling', `expected 2 resumed provider requests, got ${resumed.length}`)
    if (resumed.length && baseline.length) {
      for (let index = 0; index < resumed.length; index++) assertSamePrefix('toolbox_discovery_toggling', `resumed request ${index + 1}`, baseline[0], resumed[index], 'baseline turn 1', `resumed request ${index + 1}`)
      const menu = resumed[0].prefix.toolboxMenu?.sections.skills ?? []
      if (menu.some(line => line.startsWith('gamma:'))) fail('toolbox_discovery_toggling', 'resumed session changed its toolbox menu to include the newly discovered skill gamma')
    }

    const gammaPrompts = ['cache-prefix fresh gamma a', 'cache-prefix fresh gamma b']
    for (const prompt of gammaPrompts) registerScript('toolbox_discovery_fresh', prompt, [
      { tool: 'read_file', args: { path: 'a.txt' } },
      { final: 'gamma complete' },
    ])
    currentPhase = 'toolbox_discovery_fresh'
    const gammaStart = allRequests.length
    const gammaChildren = await Promise.all(gammaPrompts.map(prompt => spawnFx(binary, ['ask', '--json', '--provider', 'fixture', '--model', 'fixture-model', '--effort', 'high', '--config', 'max_agent_steps=10', '--', prompt], { cwd: fixture.work, env })))
    const gammaRecords = allRequests.slice(gammaStart)
    for (const record of gammaRecords) {
      prefixFor(record)
      record.rawPath = join(rawRoot, `toolbox_discovery_fresh-${record.index}.json`)
      writeFileSync(record.rawPath, record.raw)
    }
    const gammaByPrompt = new Map(gammaPrompts.map(prompt => [prompt, gammaRecords.filter(record => record.prompt === prompt)]))
    scenarios.toolbox_discovery_fresh = {
      sessions: gammaPrompts.map((prompt, index) => ({
        prompt,
        exit_code: gammaChildren[index].code,
        session_id: gammaChildren[index].json?.session_id ?? null,
        requests: (gammaByPrompt.get(prompt) ?? []).map(summarizeRequest),
      })),
      expected_skill_order: ['alpha: Alpha skill description.', 'gamma: Gamma skill description.', 'middle: Middle skill description.', 'zeta: Zeta skill description.'],
    }
    gammaChildren.forEach((child, index) => {
      if (child.code !== 0) fail('toolbox_discovery_fresh', `fresh gamma session ${index + 1} exited non-zero: ${child.stderr.slice(0, 500)}`)
    })
    const firstGamma = gammaByPrompt.get(gammaPrompts[0]) ?? []
    const secondGamma = gammaByPrompt.get(gammaPrompts[1]) ?? []
    if (gammaRecords.length !== 4) fail('toolbox_discovery_fresh', `expected 4 provider requests across 2 fresh gamma sessions, got ${gammaRecords.length}`)
    if (firstGamma.length && secondGamma.length) {
      for (let index = 1; index < firstGamma.length; index++) assertSamePrefix('toolbox_discovery_fresh', `gamma turn ${index + 1}`, firstGamma[0], firstGamma[index], 'gamma turn 1', `gamma turn ${index + 1}`)
      for (let index = 0; index < secondGamma.length; index++) assertSamePrefix('toolbox_discovery_fresh', `second fresh gamma request ${index + 1}`, firstGamma[0], secondGamma[index], 'first fresh gamma', `second fresh gamma request ${index + 1}`)
      const skills = firstGamma[0].prefix.toolboxMenu?.sections.skills ?? []
      const expected = ['alpha: Alpha skill description.', 'gamma: Gamma skill description.', 'middle: Middle skill description.', 'zeta: Zeta skill description.']
      if (JSON.stringify(skills) !== JSON.stringify(expected)) fail('toolbox_discovery_fresh', `skill ordering differs: got ${JSON.stringify(skills)}, expected ${JSON.stringify(expected)}`)
      if (baseline.length) {
        scenarios.toolbox_discovery_fresh.expected_diff_from_baseline = diffPrefixes(baseline[0].prefix, firstGamma[0].prefix, 'baseline', 'fresh-gamma')
      }
    }

    const placementPrompts = ['cache-prefix placement a', 'cache-prefix placement b']
    for (const prompt of placementPrompts) registerScript('toolbox_placement_toggle', prompt, [
      { tool: 'read_file', args: { path: 'a.txt' } },
      { final: 'placement complete' },
    ])
    currentPhase = 'toolbox_placement_toggle'
    const placementStart = allRequests.length
    const placementArgs = ['--tool-placement', 'web_fetch=toolbox', 'ask', '--json', '--provider', 'fixture', '--model', 'fixture-model', '--effort', 'high', '--config', 'max_agent_steps=10', '--']
    const placementChildren = await Promise.all(placementPrompts.map(prompt => spawnFx(binary, [...placementArgs, prompt], { cwd: fixture.work, env })))
    const placementRecords = allRequests.slice(placementStart)
    for (const record of placementRecords) {
      prefixFor(record)
      record.rawPath = join(rawRoot, `toolbox_placement_toggle-${record.index}.json`)
      writeFileSync(record.rawPath, record.raw)
    }
    const placementByPrompt = new Map(placementPrompts.map(prompt => [prompt, placementRecords.filter(record => record.prompt === prompt)]))
    scenarios.toolbox_placement_toggle = {
      flag: '--tool-placement web_fetch=toolbox',
      sessions: placementPrompts.map((prompt, index) => ({
        prompt,
        exit_code: placementChildren[index].code,
        session_id: placementChildren[index].json?.session_id ?? null,
        requests: (placementByPrompt.get(prompt) ?? []).map(summarizeRequest),
      })),
    }
    placementChildren.forEach((child, index) => {
      if (child.code !== 0) fail('toolbox_placement_toggle', `placement session ${index + 1} exited non-zero: ${child.stderr.slice(0, 500)}`)
    })
    const firstPlacement = placementByPrompt.get(placementPrompts[0]) ?? []
    const secondPlacement = placementByPrompt.get(placementPrompts[1]) ?? []
    if (placementRecords.length !== 4) fail('toolbox_placement_toggle', `expected 4 provider requests across 2 placement sessions, got ${placementRecords.length}`)
    if (firstPlacement.length && secondPlacement.length) {
      for (let index = 1; index < firstPlacement.length; index++) assertSamePrefix('toolbox_placement_toggle', `placement turn ${index + 1}`, firstPlacement[0], firstPlacement[index], 'placement turn 1', `placement turn ${index + 1}`)
      for (let index = 0; index < secondPlacement.length; index++) assertSamePrefix('toolbox_placement_toggle', `second placement request ${index + 1}`, firstPlacement[0], secondPlacement[index], 'first placement', `second placement request ${index + 1}`)
      if (!firstPlacement[0].prefix.toolNames.includes('toolbox')) fail('toolbox_placement_toggle', 'toolbox missing from tools')
      if ((firstPlacement[0].prefix.toolboxMenu?.sections.tools ?? []).every(line => !line.startsWith('web_fetch'))) fail('toolbox_placement_toggle', 'web_fetch missing from toolbox menu Tools section after placement toggle: ' + JSON.stringify(firstPlacement[0].prefix.toolboxMenu?.sections.tools))
      if (firstGamma.length) {
        scenarios.toolbox_placement_toggle.expected_diff_from_fresh_gamma = diffPrefixes(firstGamma[0].prefix, firstPlacement[0].prefix, 'fresh-gamma', 'placement-toggle')
      }
    }
  } finally {
    server.closeAllConnections()
    await new Promise(resolve => server.close(resolve))
    activeGuard = null
    guard.finish()
  }

  const report = {
    script: 'cache-prefix.mjs',
    started_at: new Date().toISOString(),
    pin: { version: pin.version, tag: pin.tag, binary_sha256: binaryHash },
    platform: process.platform + '-' + process.arch,
    prefix_boundary: PREFIX_BOUNDARY,
    run_root: runRoot,
    scenarios,
    failures,
    verdict: failures.length === 0 ? 'pass' : 'fail',
  }
  const outputPath = options.output ?? join(scratchRoot, 'fx-cache-prefix.json')
  writeFileSync(outputPath, JSON.stringify(report, null, 2))
  report.output_path = outputPath
  return report
}

const USAGE = `Usage: node tools/pi-subagent-bridge/experiment/fx/cache-prefix.mjs [--output path]

Run deterministic FX prompt-prefix checks against the pinned loopback fixture.

Options:
  --output path  Write the JSON report to path
  -h, --help     Show this help

Signals: SIGINT/SIGTERM stop active children, clean up, and die by the signal (shell exit 130); a second signal forces exit.

Example:
  TMPDIR="$PWD/.work/tmp" node tools/pi-subagent-bridge/experiment/fx/cache-prefix.mjs`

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
        console.error('cache-prefix.mjs: --output requires a path\n\n' + USAGE)
        process.exitCode = 2
        return
      }
    } else {
      console.error(`cache-prefix.mjs: unknown argument ${args[index]}\n\n` + USAGE)
      process.exitCode = 2
      return
    }
  }
  const report = await runCachePrefixCheck({ output })
  const summary = {
    verdict: report.verdict,
    output: report.output_path,
    run_root: report.run_root,
    scenarios: Object.fromEntries(Object.entries(report.scenarios).map(([name, value]) => [name, value.requests ? value.requests.length : value.sessions?.reduce((total, session) => total + session.requests.length, 0) ?? 0])),
    scenario_hashes: Object.fromEntries(Object.entries(report.scenarios).map(([name, value]) => {
      const first = value.requests?.[0]?.hashes ?? value.sessions?.[0]?.requests?.[0]?.hashes ?? null
      return [name, first?.prefix_sha256 ?? null]
    })),
    failures: report.failures,
  }
  console.log(JSON.stringify(summary, null, 2))
  if (report.failures.length) process.exitCode = 1
}

if (import.meta.url === pathToFileURL(process.argv[1] ?? '').href) await main()
