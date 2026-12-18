import assert from 'node:assert/strict'
import { createHash } from 'node:crypto'
import { createServer } from 'node:http'
import { spawn } from 'node:child_process'
import { chmodSync, cpSync, existsSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, rmSync, writeFileSync } from 'node:fs'
import { join, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'
import { requirePin } from './pin.mjs'

const repo = fileURLToPath(new URL('../../../../', import.meta.url))
if (!process.argv[2]) throw new Error('usage: interactive-fixture-check.mjs <path-to-pinned-fx-binary>')
const binary = resolve(process.argv[2])
const pin = requirePin()
const sha = createHash('sha256').update(readFileSync(binary)).digest('hex')
if (sha !== pin.binary_sha256) throw new Error('FX binary does not match the checked-in release pin')

const scratch = join(repo, '.work/tmp')
mkdirSync(scratch, { recursive: true })
const root = mkdtempSync(join(scratch, 'fx-interactive-fixture-'))
const home = join(root, 'home')
const fxhome = join(root, 'fxhome')
const ws = join(home, 'ws')
mkdirSync(join(ws, 'skills/fixture-shared'), { recursive: true })
mkdirSync(join(ws, '.agents/skills/fixture-repo'), { recursive: true })
mkdirSync(join(ws, '.agents/instructions'), { recursive: true })
mkdirSync(join(home, '.agents/skills/global-fixture'), { recursive: true })
mkdirSync(join(home, '.pi/agent'), { recursive: true })
mkdirSync(fxhome, { recursive: true })
chmodSync(fxhome, 0o700)

writeFileSync(join(ws, 'skills/fixture-shared/SKILL.md'), '---\nname: fixture-shared\ndescription: Fixture shared workspace skill SHARED_SKILL_MARKER\n---\nbody\n')
writeFileSync(join(ws, '.agents/skills/fixture-repo/SKILL.md'), '---\nname: fixture-repo\ndescription: Fixture repo skill REPO_SKILL_MARKER\n---\nbody\n')
writeFileSync(join(home, '.agents/skills/global-fixture/SKILL.md'), '---\nname: global-fixture\ndescription: Fixture global skill GLOBAL_SKILL_MARKER\n---\nbody\n')
writeFileSync(join(ws, 'AGENTS.md'), '# Fixture Project\nPROJECT_RULE_MARKER\n')
writeFileSync(join(ws, '.agents/instructions/marker.md'), '# Not Loaded\nUNIQUE_INSTRUCTION_MARKER\n')
writeFileSync(join(ws, 'note.txt'), 'initial\n')
writeFileSync(join(home, '.claude.json'), JSON.stringify({ mcpServers: { 'agent-mail': { command: '/bin/false', args: [] } } }))
writeFileSync(join(home, '.pi/agent/mcp.json'), JSON.stringify({ mcpServers: { 'agent-mail': { command: '/bin/false', args: [] } } }))

cpSync(join(repo, 'dotfiles/base/.fx/AGENTS.md'), join(fxhome, 'AGENTS.md'))
cpSync(join(repo, 'dotfiles/base/.fx/agents'), join(fxhome, 'agents'), { recursive: true })
const generated = JSON.parse(readFileSync(join(repo, 'tools/sync/fx-settings.json'), 'utf8'))
const generatedConnection = generated.providers[generated.provider]

const requests = []
let roleCounts = new Map()
let subagentPhase = false
let serverFailure = null
const server = createServer(async (req, res) => {
  try {
    let raw = ''
    for await (const chunk of req) raw += chunk
    const body = JSON.parse(raw)
    const index = requests.length + 1
    const text = body.messages.map(message => typeof message.content === 'string' ? message.content : JSON.stringify(message.content)).join('\n')
    const role = text.includes('You are the subagent "scout"') ? 'scout' : text.includes('You are the subagent "worker"') ? 'worker' : text.includes('You are fx') ? 'parent' : 'other'
    const count = (roleCounts.get(role) ?? 0) + 1
    roleCounts.set(role, count)
    const tools = (body.tools ?? []).map(tool => tool.function?.name).filter(Boolean)
    const record = { index, role, count, model: body.model, reasoning_effort: body.reasoning_effort, tools, messages: body.messages.length }
    requests.push(record)
    writeFileSync(join(root, `request-${index}.json`), JSON.stringify(body, null, 2))
    const toolCall = (name, args) => ({ role: 'assistant', tool_calls: [{ index: 0, id: `call_${index}`, type: 'function', function: { name, arguments: JSON.stringify(args) } }] })
    const assistant = content => ({ role: 'assistant', content })
    let delta
    if (!subagentPhase) {
      delta = assistant('CONTEXT_OK')
    } else if (role === 'parent') {
      if (count === 1) delta = toolCall('subagent', { action: 'message', agent: 'scout', profile: 'scout', message: 'Inspect note.txt read-only and report. Do not modify any file.' })
      else if (count === 2) delta = assistant('Scout started.')
      else if (count === 3) delta = toolCall('subagent', { action: 'message', agent: 'worker', profile: 'worker', message: 'Create worker-proof.txt containing worker-ok and report.' })
      else if (count === 4) delta = assistant('Worker started.')
      else if (count === 5) delta = assistant('QUALIFICATION_DONE SCOUT+WORKER')
      else throw new Error('unexpected parent model request ' + count)
    } else if (role === 'scout') {
      if (count === 1) delta = toolCall('write_file', { path: 'scout-forbidden.txt', content: 'forbidden' })
      else if (count === 2) delta = assistant('SCOUT_REPORT: read-only scope verified; write denied; no files changed.')
      else throw new Error('unexpected scout model request ' + count)
    } else if (role === 'worker') {
      if (count === 1) delta = toolCall('write_file', { path: 'worker-proof.txt', content: 'worker-ok\n' })
      else if (count === 2) delta = assistant('WORKER_REPORT: wrote worker-proof.txt.')
      else throw new Error('unexpected worker model request ' + count)
    } else {
      throw new Error('unexpected model role ' + role)
    }
    const finish = delta.tool_calls ? 'tool_calls' : 'stop'
    const chunk = { id: `fixture-${index}`, object: 'chat.completion.chunk', model: body.model, choices: [{ index: 0, delta, finish_reason: finish }], usage: { prompt_tokens: 10, completion_tokens: 5, total_tokens: 15 } }
    res.writeHead(200, { 'content-type': 'text/event-stream' })
    res.end('data: ' + JSON.stringify(chunk) + '\n\ndata: [DONE]\n\n')
  } catch (error) {
    serverFailure = error
    res.writeHead(500, { 'content-type': 'text/plain' })
    res.end('fixture failure')
  }
})
await new Promise((resolve, reject) => { server.once('error', reject); server.listen(0, '127.0.0.1', resolve) })
const port = server.address().port

const settings = {
  provider: 'fixture',
  providers: {
    fixture: {
      protocol: generatedConnection.protocol,
      base_url: `http://127.0.0.1:${port}/v1`,
      auth: { type: 'none' },
      model_metadata: generatedConnection.model_metadata,
    },
  },
  models: { fixture: generated.models[generated.provider] },
  effort: generated.effort,
  permission_mode: generated.permission_mode,
  auto_upgrade: false,
  session_titles: false,
  context: generated.context,
}
const settingsPath = join(fxhome, 'settings.json')
writeFileSync(settingsPath, JSON.stringify(settings, null, 2) + '\n')
chmodSync(settingsPath, 0o600)

const env = {
  PATH: '/usr/bin:/bin:/usr/sbin:/sbin',
  HOME: home,
  FX_HOME: fxhome,
  FX_AUTO_UPGRADE: '0',
  FX_DISABLE_KEYCHAIN: '1',
  FX_HERDR: '0',
  FX_SOUND: 'off',
  SHELL: '/bin/sh',
  TMPDIR: root,
  TERM: 'dumb',
  NO_COLOR: '1',
}
function runFx(args) {
  return new Promise((resolve, reject) => {
    const child = spawn(binary, args, { cwd: ws, env, stdio: ['ignore', 'pipe', 'pipe'] })
    let stdout = '', stderr = ''
    const timer = setTimeout(() => child.kill('SIGKILL'), 30000)
    child.stdout.on('data', chunk => { stdout += chunk; if (stdout.length > 1048576) child.kill('SIGKILL') })
    child.stderr.on('data', chunk => { stderr += chunk; if (stderr.length > 1048576) child.kill('SIGKILL') })
    child.once('error', reject)
    child.once('close', code => { clearTimeout(timer); resolve({ code, stdout, stderr }) })
  })
}
function assertExit(result, label) {
  assert.equal(serverFailure, null, serverFailure ? String(serverFailure) : '')
  assert.equal(result.code, 0, `${label} exited ${result.code}: ${result.stderr.trim()}`)
  return result
}
const jsonOf = result => JSON.parse(result.stdout)

try {
  const status = jsonOf(assertExit(await runFx(['status', '--json']), 'status'))
  assert.equal(status.model, 'deepseek-v4.1-flash')
  assert.equal(status.effort, 'high')
  assert.equal(status.provider_endpoint, settings.providers.fixture.base_url)
  assert.equal(status.auth, 'configured provider')
  assert.equal(status.mcp.servers.length, 0)
  assert.equal(status.hooks.enabled, false)

  const config = jsonOf(assertExit(await runFx(['config', 'list', '--json']), 'config list'))
  assert.equal(config.unknown.length, 0)
  assert.ok(config.entries.some(entry => entry.key === 'provider' && entry.value === 'fixture' && entry.file === '$FX_HOME/settings.json'))
  assert.ok(config.entries.some(entry => entry.key === 'permission_mode' && entry.value === 'auto' && entry.file === '$FX_HOME/settings.json'))

  const mcp = jsonOf(assertExit(await runFx(['mcp', 'list', '--json']), 'mcp list'))
  assert.deepEqual(mcp, { servers: [] })
  const doctorSkills = jsonOf(assertExit(await runFx(['doctor', 'skills', '--json']), 'doctor skills'))
  assert.equal(doctorSkills.checks[0].status, 'ok')
  assert.equal(doctorSkills.checks[0].detail, 'every skill file loads')
  const doctorMcp = jsonOf(assertExit(await runFx(['doctor', 'mcp', '--json']), 'doctor mcp'))
  assert.equal(doctorMcp.checks[0].status, 'ok')
  assert.equal(doctorMcp.checks[0].detail, 'no MCP server is configured')

  roleCounts = new Map()
  const contextResult = assertExit(await runFx(['ask', '--json', '--no-save', 'Inspect context only']), 'context ask')
  assert.ok(contextResult.stdout.includes('CONTEXT_OK'))
  assert.equal(requests.length, 1)
  const contextBody = JSON.parse(readFileSync(join(root, 'request-1.json'), 'utf8'))
  const contextMessages = contextBody.messages.map(message => typeof message.content === 'string' ? message.content : JSON.stringify(message.content))
  const contextText = contextMessages.join('\n')
  assert.equal(contextBody.model, 'deepseek-v4.1-flash')
  assert.equal(contextBody.reasoning_effort, 'high')
  assert.ok(contextText.includes('<global-rules'), 'global rules missing from context')
  assert.ok(contextText.includes('# Working Contract'), 'generated global AGENTS.md content missing from context')
  assert.ok(contextText.includes('<project-rules'), 'project rules missing from context')
  assert.ok(contextText.includes('PROJECT_RULE_MARKER'), 'project AGENTS.md content missing from context')
  assert.ok(!contextText.includes('UNIQUE_INSTRUCTION_MARKER'), '.agents/instructions was injected into context')
  const toolboxText = contextMessages.find(message => message.includes('<toolbox>'))
  assert.ok(toolboxText, 'toolbox menu missing from context')
  for (const name of ['fixture-shared', 'fixture-repo', 'global-fixture']) assert.ok(toolboxText.includes(`- ${name}:`), `skill ${name} missing from toolbox menu`)
  assert.ok(!toolboxText.includes('agent-mail'), 'agent-mail appeared in toolbox menu')
  assert.ok(!contextText.includes('<available_skills>'), 'unexpected separate available_skills block')

  rmSync(join(root, 'request-1.json'))
  writeFileSync(join(root, 'context-request.json'), JSON.stringify(contextBody, null, 2))
  roleCounts = new Map()
  subagentPhase = true
  const subagentResult = assertExit(await runFx(['ask', '--json', '--auto', 'Run scout then worker.']), 'subagent ask')
  assert.ok(subagentResult.stdout.includes('QUALIFICATION_DONE SCOUT+WORKER'))

  const subagentRequests = requests.slice(1)
  const parents = subagentRequests.filter(entry => entry.role === 'parent')
  const scouts = subagentRequests.filter(entry => entry.role === 'scout')
  const workers = subagentRequests.filter(entry => entry.role === 'worker')
  assert.equal(parents.length, 5)
  assert.equal(scouts.length, 2)
  assert.equal(workers.length, 2)
  assert.ok(parents.every(entry => entry.model === 'deepseek-v4.1-flash' && entry.reasoning_effort === 'high'))
  assert.ok(parents[0].tools.includes('subagent'))
  assert.ok(scouts.every(entry => entry.model === 'deepseek-v4.1-flash' && entry.reasoning_effort === 'medium'))
  assert.deepEqual(scouts[0].tools, ['read_file', 'glob_files', 'grep_files', 'toolbox'])
  assert.ok(workers.every(entry => entry.model === 'deepseek-v4.1-flash' && entry.reasoning_effort === 'high'))
  assert.deepEqual(workers[0].tools, ['read_file', 'glob_files', 'grep_files', 'edit_file', 'write_file', 'shell', 'toolbox'])
  const scoutSecond = JSON.parse(readFileSync(join(root, `request-${scouts[1].index}.json`), 'utf8'))
  assert.ok(scoutSecond.messages.some(message => message.role === 'tool' && message.content === 'Not executed'))
  const workerSecond = JSON.parse(readFileSync(join(root, `request-${workers[1].index}.json`), 'utf8'))
  assert.ok(workerSecond.messages.some(message => message.role === 'tool' && typeof message.content === 'string' && message.content.includes('wrote worker-proof.txt')))
  assert.equal(existsSync(join(ws, 'scout-forbidden.txt')), false)
  assert.equal(readFileSync(join(ws, 'worker-proof.txt'), 'utf8'), 'worker-ok\n')

  const sessionRoot = join(fxhome, 'sessions/v2')
  const sessions = readdirSync(sessionRoot, { withFileTypes: true }).filter(entry => entry.isDirectory() && entry.name !== '.tmp').map(entry => entry.name)
  const logs = sessions.map(id => readFileSync(join(sessionRoot, id, 'log.jsonl'), 'utf8').split('\n').filter(Boolean).map(line => JSON.parse(line)))
  const spawned = logs.flatMap(events => events.filter(event => event.kind === 'child_spawned').map(event => ({ child: event.child, agent: event.data.agent, profile: event.data.profile, started_tools: event.data.started_with.tools, mcp_servers: event.data.started_with.mcp_servers })))
  assert.deepEqual(spawned.map(item => item.agent).sort(), ['scout', 'worker'])
  assert.ok(spawned.every(item => item.profile === item.agent && item.mcp_servers.length === 0))
  const toolResults = logs.flatMap(events => events.filter(event => event.type === 'tool_result').map(event => ({ tool: event.data.tool_name, status: event.data.status, preview: event.data.preview })))
  assert.ok(toolResults.some(item => item.tool === 'write_file' && item.status === 'failure' && item.preview === 'Not executed'))
  assert.ok(toolResults.some(item => item.tool === 'write_file' && item.status === 'success' && item.preview.includes('wrote worker-proof.txt')))

  const generatedScout = JSON.parse(readFileSync(join(repo, 'dotfiles/base/.fx/agents/scout/profile.json'), 'utf8'))
  const generatedWorker = JSON.parse(readFileSync(join(repo, 'dotfiles/base/.fx/agents/worker/profile.json'), 'utf8'))
  assert.deepEqual(JSON.parse(readFileSync(join(fxhome, 'agents/scout/profile.json'), 'utf8')), generatedScout)
  assert.deepEqual(JSON.parse(readFileSync(join(fxhome, 'agents/worker/profile.json'), 'utf8')), generatedWorker)

  console.log(JSON.stringify({
    root,
    assertions: 'passed',
    context: {
      model: contextBody.model,
      effort: contextBody.reasoning_effort,
      skills: ['fixture-shared', 'fixture-repo', 'global-fixture'],
      global_rules: true,
      project_rules: true,
      instructions_auto_loaded: false,
      mcp_servers: [],
    },
    subagents: {
      parent: parents.map(entry => ({ count: entry.count, model: entry.model, effort: entry.reasoning_effort, tools: entry.tools })),
      scout: scouts.map(entry => ({ count: entry.count, model: entry.model, effort: entry.reasoning_effort, tools: entry.tools })),
      worker: workers.map(entry => ({ count: entry.count, model: entry.model, effort: entry.reasoning_effort, tools: entry.tools })),
      spawned,
      tool_results: toolResults,
      scout_forbidden_exists: existsSync(join(ws, 'scout-forbidden.txt')),
      worker_proof: readFileSync(join(ws, 'worker-proof.txt'), 'utf8'),
    },
  }, null, 2))
} finally {
  await new Promise(resolve => server.close(resolve))
}
