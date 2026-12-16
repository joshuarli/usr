import test from 'node:test'
import assert from 'node:assert/strict'
import { spawn, spawnSync } from 'node:child_process'
import { fileURLToPath, pathToFileURL } from 'node:url'
import { join } from 'node:path'

const directory = fileURLToPath(new URL('.', import.meta.url))

for (const script of ['cache-prefix.mjs', 'cache-affinity.mjs', 'cache-live.mjs']) {
  test(`${script} exposes help and rejects unknown options with exit 2`, () => {
    const path = join(directory, script)
    const help = spawnSync(process.execPath, [path, '--help'], { encoding: 'utf8', timeout: 10000 })
    assert.equal(help.status, 0, help.stderr)
    assert.match(help.stdout, /^Usage:/)
    assert.match(help.stdout, /SIGINT\/SIGTERM/)
    assert.match(help.stdout, /Example/)
    const bad = spawnSync(process.execPath, [path, '--not-an-option'], { encoding: 'utf8', timeout: 10000 })
    assert.equal(bad.status, 2)
    assert.match(bad.stderr, /unknown argument --not-an-option/)
    assert.match(bad.stderr, /\n\nUsage:/)
  })
}

test('signal guard kills tracked children and the parent dies by SIGINT', async () => {
  const runtimeUrl = pathToFileURL(join(directory, 'cache-runtime.mjs')).href
  const script = `
import { spawn } from 'node:child_process'
import { installSignalGuard } from ${JSON.stringify(runtimeUrl)}
const guard = installSignalGuard('cache-test')
const child = spawn(process.execPath, ['-e', 'setInterval(() => {}, 1000)'], { detached: true, stdio: 'ignore' })
guard.track(child)
process.stdout.write(String(child.pid) + '\\n')
await new Promise(resolve => child.once('close', resolve))
guard.finish()
`
  const parent = spawn(process.execPath, ['--input-type=module', '-e', script], { detached: true, stdio: ['ignore', 'pipe', 'pipe'] })
  let stdout = '', stderr = ''
  parent.stdout.setEncoding('utf8')
  parent.stderr.setEncoding('utf8')
  parent.stdout.on('data', chunk => { stdout += chunk })
  parent.stderr.on('data', chunk => { stderr += chunk })
  try {
    while (!stdout.includes('\n')) {
      await new Promise(resolve => setTimeout(resolve, 10))
      if (parent.exitCode !== null) throw new Error('parent exited before reporting child pid: ' + stderr)
    }
    const childPid = Number(stdout.trim().split('\n')[0])
    assert.ok(Number.isSafeInteger(childPid) && childPid > 0)
    const closed = new Promise(resolve => parent.once('close', (code, signal) => resolve({ code, signal })))
    process.kill(parent.pid, 'SIGINT')
    const result = await Promise.race([
      closed,
      new Promise((_, reject) => setTimeout(() => reject(new Error('parent did not stop after SIGINT')), 5000)),
    ])
    assert.equal(result.signal, 'SIGINT')
    assert.equal(result.code, null)
    assert.match(stderr, /SIGINT received, stopping active children/)
    let alive = true
    for (let attempt = 0; attempt < 40; attempt++) {
      try {
        process.kill(childPid, 0)
        await new Promise(resolve => setTimeout(resolve, 50))
      } catch {
        alive = false
        break
      }
    }
    assert.equal(alive, false, 'tracked child survived parent signal')
  } finally {
    if (parent.exitCode === null && parent.signalCode === null) {
      try { process.kill(-parent.pid, 'SIGKILL') } catch { }
    }
  }
})
