import test from 'node:test'
import assert from 'node:assert/strict'
import { existsSync, readFileSync } from 'node:fs'
import { createHash } from 'node:crypto'
import { join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { diffPrefixes, extractRequestPrefix, PREFIX_BOUNDARY, runCachePrefixCheck } from './cache-prefix.mjs'
import { FX_TARGET, pin } from './pin.mjs'

const root = fileURLToPath(new URL('../../../../', import.meta.url))
const pinnedBinary = join(root, '.work/tmp/fx-spike', FX_TARGET, 'installed-home/.local/bin/fx')

function body({ model = 'fixture-model', system = ['system prompt', '<toolbox>\nSkills\n- alpha: A\n</toolbox>'], tools = [{ type: 'function', function: { name: 'read_file', description: 'read', parameters: { type: 'object' } } }], messages = [{ role: 'user', content: 'hello' }] } = {}) {
  return JSON.stringify({
    model,
    stream: true,
    stream_options: { include_usage: true },
    messages: [...system.map(content => ({ role: 'system', content })), ...messages],
    tools,
    max_tokens: 2048,
    reasoning_effort: 'high',
  })
}

test('prefix extraction hashes the stable request prefix byte-for-byte', () => {
  const rawA = body()
  const rawB = body({ messages: [{ role: 'user', content: 'hello' }, { role: 'assistant', content: 'reply' }, { role: 'user', content: 'next' }] })
  const a = extractRequestPrefix(rawA)
  const b = extractRequestPrefix(rawB)
  assert.equal(a.hashes.prefix_sha256, b.hashes.prefix_sha256)
  assert.equal(a.hashes.system_sha256, b.hashes.system_sha256)
  assert.equal(a.hashes.tools_sha256, b.hashes.tools_sha256)
  assert.equal(a.leadingSystemCount, 2)
  assert.equal(b.leadingSystemCount, 2)
  assert.deepEqual(a.toolNames, ['read_file'])
  assert.equal(a.toolboxMenu.sections.skills[0], 'alpha: A')
  assert.equal(a.hashes.prefix_sha256, createHash('sha256').update(Buffer.concat([
    Buffer.from(rawA.slice(0, rawA.indexOf('"messages"') + '"messages":'.length)),
    Buffer.from(a.systemJson),
    Buffer.from(rawA.slice(rawA.indexOf('"tools"'), rawA.length - 1)),
  ])).digest('hex'))
  assert.ok(PREFIX_BOUNDARY.definition.includes('leading system messages'))
})

test('prefix extraction ignores conversation history but detects system, tool, and parameter changes with precise diffs', () => {
  const base = extractRequestPrefix(body())
  const changedSystem = extractRequestPrefix(body({ system: ['system prompt', '<toolbox>\nSkills\n- beta: B\n</toolbox>'] }))
  const systemDiff = diffPrefixes(base, changedSystem, 'base', 'changed')
  assert.equal(systemDiff.length, 1)
  assert.match(systemDiff[0], /leading system message\[1\] content differs at byte/)
  assert.match(systemDiff[0], /alpha: A/)

  const reorderedTools = extractRequestPrefix(body({ tools: [
    { type: 'function', function: { name: 'shell', description: 'shell', parameters: { type: 'object' } } },
    { type: 'function', function: { name: 'read_file', description: 'read', parameters: { type: 'object' } } },
  ] }))
  const orderDiff = diffPrefixes(base, reorderedTools, 'base', 'reordered')
  assert.ok(orderDiff.some(line => /tool names\/order differ/.test(line)))
  assert.ok(orderDiff.some(line => /shell/.test(line)))

  const schemaChanged = extractRequestPrefix(body({ tools: [{ type: 'function', function: { name: 'read_file', description: 'changed', parameters: { type: 'object' } } }] }))
  const schemaDiff = diffPrefixes(base, schemaChanged, 'base', 'schema')
  assert.ok(schemaDiff.some(line => /tool\[0\] "read_file" schema differs/.test(line)))
  assert.match(schemaDiff[0], /changed/)

  const modelChanged = extractRequestPrefix(body({ model: 'other-model' }))
  const modelDiff = diffPrefixes(base, modelChanged, 'base', 'model')
  assert.ok(modelDiff.some(line => /field model/.test(line)))
})

test('synthetic failure diff reports added and removed leading system messages', () => {
  const base = extractRequestPrefix(body({ system: ['system prompt'] }))
  const extra = extractRequestPrefix(body({ system: ['system prompt', 'extra system note'] }))
  const diffs = diffPrefixes(base, extra, 'base', 'extra')
  assert.ok(diffs.some(line => /leading system message count differs/.test(line)))
  assert.ok(diffs.some(line => /only in extra/.test(line)))
  assert.ok(diffs.some(line => /extra system note/.test(line)))
})

test('deterministic loopback prefix check passes against pinned FX binary', async t => {
  if (!existsSync(pinnedBinary)) {
    t.skip('Pinned FX missing; run npm --prefix tools/pi-subagent-bridge run spike:fx -- --setup')
    return
  }
  const sha = createHash('sha256').update(readFileSync(pinnedBinary)).digest('hex')
  assert.equal(sha, pin.binary_sha256)
  const report = await runCachePrefixCheck({ binary: pinnedBinary, output: join(root, '.work/tmp/fx-cache-prefix-test.json') })
  assert.equal(report.verdict, 'pass', JSON.stringify(report.failures, null, 2))
  assert.equal(report.scenarios.same_session_multi_turn.requests.length, 3)
  assert.equal(report.scenarios.fresh_session_same_profile.requests.length, 3)
  assert.equal(report.scenarios.concurrent_4_sessions.sessions.length, 4)
  assert.equal(report.scenarios.toolbox_discovery_toggling_resume.session_id_retained, true)
})
