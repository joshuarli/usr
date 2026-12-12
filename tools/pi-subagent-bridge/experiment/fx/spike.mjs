import { existsSync, mkdirSync, readFileSync, statSync, writeFileSync } from 'node:fs'
import { fileURLToPath } from 'node:url'
import { join } from 'node:path'
import { createHash } from 'node:crypto'
import { spawnSync, execFileSync } from 'node:child_process'
import { protocolPilot } from './protocol.mjs'
import { bridgePilot } from './bridge-pilot.mjs'
import { livePilot } from './live-pilot.mjs'
import { FX_TARGET, pin } from './pin.mjs'

const root = fileURLToPath(new URL('../../../../', import.meta.url))
const scratch = join(root, '.work/tmp'), installHome = join(scratch, 'fx-spike', FX_TARGET, 'installed-home'), binary = join(installHome, '.local/bin/fx')
const args = process.argv.slice(2), mode = args[0] ?? '--local'
const liveProfile = mode === '--live' ? args[1] : undefined
if (args.length > (mode === '--live' ? 2 : 1) || !['--setup', '--local-protocol', '--local-acp', '--local', '--live', '--bench'].includes(mode) || (mode === '--live' && args.length === 2 && !args[1])) throw new Error('usage: spike:fx [--setup|--local-protocol|--local-acp|--local|--live [profile]|--bench]')
mkdirSync(scratch, { recursive: true })
if (mode === '--setup') {
  const launcher = fileURLToPath(new URL('./run-xsh.sh', import.meta.url))
  const result = spawnSync('sh', [launcher, 'setup.xsh', FX_TARGET], { stdio: 'inherit', timeout: 300000, env: { ...process.env, TMPDIR: scratch } })
  process.exitCode = result.status ?? 1
} else if (mode === '--live') {
  if (!pin) throw new Error('No pinned FX artifact for ' + FX_TARGET)
  if (!existsSync(binary)) throw new Error('Pinned FX missing; run npm run spike:fx -- --setup')
  const binaryHash = createHash('sha256').update(readFileSync(binary)).digest('hex')
  if (binaryHash !== pin.binary_sha256) throw new Error('FX binary does not match the checked-in release pin')
  const outcome = await livePilot(binary, scratch, liveProfile)
  process.exitCode = outcome.exitCode
} else {
  if (!pin) throw new Error('No pinned FX artifact for ' + FX_TARGET)
  if (!existsSync(binary)) throw new Error('Pinned FX missing; run npm run spike:fx -- --setup')
  const binaryHash = createHash('sha256').update(readFileSync(binary)).digest('hex')
  if (binaryHash !== pin.binary_sha256) throw new Error('FX binary does not match the checked-in release pin')
  console.log(JSON.stringify({ mode, runtime: pin.version, provider: 'loopback fixture only', live_account: false, production_routing: false }))
  const source_revision = execFileSync('git', ['-C', root, 'rev-parse', 'HEAD'], { encoding: 'utf8', timeout: 10000 }).trim()
  const tracked_source_dirty = spawnSync('git', ['-C', root, 'diff', '--quiet', 'HEAD', '--', 'tools/pi-subagent-bridge/src', 'tools/pi-subagent-bridge/experiment', 'tools/pi-subagent-bridge/package.json'], { timeout: 10000 }).status !== 0
  const report = { source_revision, tracked_source_dirty, pin, installed_binary_bytes: statSync(binary).size, platform: process.platform + '-' + process.arch, protocol: mode === '--local-protocol' || mode === '--local' ? await protocolPilot(binary, scratch) : undefined, bridge: mode === '--local' || mode === '--bench' ? await bridgePilot(binary, scratch, { benchmark: mode === '--bench' }) : undefined, acp: mode === '--local' || mode === '--local-acp' ? await bridgePilot(binary, scratch, { transport: 'acp' }) : undefined }
  const output = join(scratch, mode === '--bench' ? 'fx-benchmark.json' : 'fx-qualification.json')
  writeFileSync(output, JSON.stringify(report, null, 2))
  const deferred = report.bridge?.benchmark?.status === 'deferred'
  if (deferred) process.exitCode = 75
  console.log(JSON.stringify({ status: deferred ? 'deferred' : 'passed', report: output, protocol_root: report.protocol?.root, bridge_root: report.bridge?.root, acp_root: report.acp?.root, benchmark: report.bridge?.benchmark }))
}
