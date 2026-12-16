import test from 'node:test'
import assert from 'node:assert/strict'
import { existsSync, readFileSync } from 'node:fs'
import { createHash } from 'node:crypto'
import { join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { runCacheAffinityCheck } from './cache-affinity.mjs'
import { FX_TARGET, pin } from './pin.mjs'

const root = fileURLToPath(new URL('../../../../', import.meta.url))
const pinnedBinary = join(root, '.work/tmp/fx-spike', FX_TARGET, 'installed-home/.local/bin/fx')

test('loopback session affinity isolates helper caching per FX process', async t => {
  if (!existsSync(pinnedBinary)) {
    t.skip('Pinned FX missing; run npm --prefix tools/pi-subagent-bridge run spike:fx -- --setup')
    return
  }
  const sha = createHash('sha256').update(readFileSync(pinnedBinary)).digest('hex')
  assert.equal(sha, pin.binary_sha256)
  const report = await runCacheAffinityCheck({ binary: pinnedBinary, output: join(root, '.work/tmp/fx-cache-affinity-test.json') })
  assert.equal(report.verdict, 'pass', JSON.stringify(report.failures, null, 2))
  assert.equal(report.finding.within_process_turns_stable, true)
  assert.equal(report.finding.helper_cached_per_fx_process, true)
  assert.equal(report.finding.fresh_process_new_header, true)
  assert.equal(report.finding.resume_new_process_new_header, true)
  assert.equal(report.finding.acp_sessions_share_one_header_in_one_process, true)
  assert.equal(report.finding.generated_helper_mints_fresh_uuid_per_invocation, true)
})
