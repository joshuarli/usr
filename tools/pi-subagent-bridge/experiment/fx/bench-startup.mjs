import { mkdirSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import {
  DEFAULT_USAGE, FX_BINARY, PI_BINARY, SCRATCH_ROOT, ensureScratch, fixtureSettings, footprint,
  gateReady, killGroup, median, prepareFxWorker, preparePiWorker, round, runWorker,
  runtimeIdentity, sampleTreeRssKiB, sleep, startFixtureServer, textResponse, treeRows, readPsTable,
} from './bench-lib.mjs'

const argv = process.argv.slice(2)
const options = { rounds: 3, concurrency: [1, 4, 8, 16], settleMs: 250, sampleMs: 20 }
for (let index = 0; index < argv.length; index++) {
  const key = argv[index]
  if (key === '--rounds') options.rounds = Number(argv[++index])
  else if (key === '--concurrency') options.concurrency = argv[++index].split(',').map(Number)
  else if (key === '--settle-ms') options.settleMs = Number(argv[++index])
  else if (key === '--sample-ms') options.sampleMs = Number(argv[++index])
  else throw new Error('unknown option ' + key)
}

const runRoot = ensureScratch()
const identity = runtimeIdentity()

function prepareWorker(harness, parent, port) {
  return harness === 'fx'
    ? prepareFxWorker(parent, { port, prompt: 'Reply with one short line.' })
    : preparePiWorker(parent, { port, prompt: 'Reply with one short line.' })
}

function spawnSpec(harness, worker) {
  return harness === 'fx'
    ? { binary: FX_BINARY, args: worker.args(), cwd: worker.work, env: worker.env }
    : { binary: PI_BINARY, args: worker.args(), cwd: worker.work, env: worker.env }
}

function verifySimpleResult(harness, result) {
  if (result.code !== 0 || result.timedOut) return false
  return result.stdout.includes('PROOF local') && result.stderr.length < 20000
}

async function timingBatch(harness, concurrency, roundIndex) {
  const parent = join(runRoot, `timing-${harness}-${concurrency}-${roundIndex}`)
  mkdirSync(parent, { recursive: true })
  const prepared = []
  for (let index = 0; index < concurrency; index++) {
    const server = await startFixtureServer(record => textResponse(record.body.model, `resp-${harness}-${concurrency}-${roundIndex}-${index}`, 'PROOF local', DEFAULT_USAGE))
    const worker = prepareWorker(harness, parent, server.port)
    prepared.push({ server, worker })
  }
  const results = await Promise.all(prepared.map(({ server, worker }, index) => {
    const spec = spawnSpec(harness, worker)
    return runWorker({ ...spec, timeoutMs: 30000, server }).then(result => ({ index, result }))
  }))
  const batches = []
  for (const { index, result } of results) {
    batches.push({
      harness, concurrency, round: roundIndex, worker: index,
      first_event_ms: round(result.firstStdoutMs, 2),
      first_provider_request_ms: round(result.firstRequestMs, 2),
      total_ms: round(result.totalMs, 2),
      exit_code: result.code, signal: result.signal, timed_out: result.timedOut,
      ok: verifySimpleResult(harness, result),
    })
    await prepared[index].server.close()
  }
  return batches
}

async function rssBatch(harness, concurrency, roundIndex) {
  const parent = join(runRoot, `rss-${harness}-${concurrency}-${roundIndex}`)
  mkdirSync(parent, { recursive: true })
  const gates = []
  const prepared = []
  for (let index = 0; index < concurrency; index++) {
    let release
    const gate = new Promise(resolve => { release = resolve })
    const server = await startFixtureServer(async record => {
      await gate
      return textResponse(record.body.model, `resp-hold-${harness}-${concurrency}-${roundIndex}-${index}`, 'PROOF local', DEFAULT_USAGE)
    })
    const worker = prepareWorker(harness, parent, server.port)
    prepared.push({ server, worker, release })
    gates.push(server.firstRequest)
  }
  const childPids = new Map()
  const runs = prepared.map(({ server, worker }, index) => {
    const spec = spawnSpec(harness, worker)
    return runWorker({ ...spec, timeoutMs: 30000, server, onSpawn: child => { childPids.set(index, child.pid) } })
      .then(result => ({ index, result }))
  })
  const roots = () => [...childPids.values()].filter(Boolean)
  const firstSample = sampleTreeRssKiB(roots())
  let peakAggregateKiB = firstSample.total
  let lastAggregateKiB = firstSample.total
  const perWorkerPeakKiB = Object.fromEntries(roots().map(pid => [pid, firstSample.byRoot[pid] ?? 0]))
  const timer = setInterval(() => {
    const sample = sampleTreeRssKiB(roots())
    if (sample.total > peakAggregateKiB) peakAggregateKiB = sample.total
    lastAggregateKiB = sample.total
    for (const [pid, rss] of Object.entries(sample.byRoot)) {
      if (rss > (perWorkerPeakKiB[pid] ?? 0)) perWorkerPeakKiB[pid] = rss
    }
  }, options.sampleMs)
  try {
    await Promise.race([
      Promise.all(gates),
      sleep(20000).then(() => { throw new Error(`${harness} concurrency ${concurrency}: workers did not reach provider request`) }),
    ])
    await sleep(options.settleMs)
    const table = readPsTable()
    let footprintCurrentKiB = 0, footprintPeakKiB = 0, footprintProcesses = 0
    for (const rootPid of roots()) {
      for (const row of treeRows([rootPid], table)) {
        const sample = footprint(row[0])
        if (!sample) continue
        footprintProcesses++
        footprintCurrentKiB += sample.currentKiB ?? 0
        footprintPeakKiB += sample.peakKiB ?? 0
      }
    }
    clearInterval(timer)
    const steadySample = sampleTreeRssKiB(roots())
    if (steadySample.total > peakAggregateKiB) peakAggregateKiB = steadySample.total
    lastAggregateKiB = steadySample.total
    for (const { release } of prepared) release()
    const settled = await Promise.all(runs)
    for (const { result } of settled) {
      if (!verifySimpleResult(harness, result)) throw new Error(`${harness} concurrency ${concurrency} RSS worker failed: code=${result.code} signal=${result.signal} stderr=${result.stderr.slice(0, 500)}`)
    }
    for (const { server } of prepared) await server.close()
    return {
      harness, concurrency, round: roundIndex,
      sampled_peak_aggregate_ps_kib: Math.round(peakAggregateKiB),
      steady_aggregate_ps_kib: Math.round(lastAggregateKiB),
      sum_worker_peak_ps_kib: Math.round(Object.values(perWorkerPeakKiB).reduce((sum, value) => sum + value, 0)),
      aggregate_footprint_current_kib: Math.round(footprintCurrentKiB),
      aggregate_footprint_peak_kib: Math.round(footprintPeakKiB),
      footprint_processes: footprintProcesses,
      worker_sampled_peak_ps_kib: Object.fromEntries(Object.entries(perWorkerPeakKiB).map(([pid, value]) => [pid, Math.round(value)])),
      workers_exited_clean: settled.every(({ result }) => result.code === 0 && !result.timedOut),
    }
  } finally {
    clearInterval(timer)
    for (const { release } of prepared) release()
    for (const pid of roots()) killGroup(pid, 'SIGKILL')
  }
}

const report = {
  script: 'bench-startup.mjs',
  command: 'node tools/pi-subagent-bridge/experiment/fx/bench-startup.mjs ' + argv.join(' '),
  started_at: new Date().toISOString(),
  identity,
  options,
  method: {
    timing: 'per-worker cold process spawn wall time to first stdout byte and to first loopback provider request; no tool calls; response held only in RSS batches',
    rss: '20ms ps -axo pid=,ppid=,rss= sampling of each worker process tree summed across concurrent workers; footprint -p phys_footprint and phys_footprint_peak sampled once while all workers are held at the provider request',
    limits: 'ps sampling can miss sub-interval peaks; footprint peak is per process and its sum is an upper bound, not simultaneous aggregate; warm filesystem caches, cold processes with private profiles; host load gate recorded',
  },
  gate_before: gateReady(),
  timing: [],
  rss: [],
}

for (let roundIndex = 0; roundIndex < options.rounds; roundIndex++) {
  for (const concurrency of options.concurrency) {
    const order = roundIndex % 2 === 0 ? ['fx', 'pi'] : ['pi', 'fx']
    for (const harness of order) {
      const batch = await timingBatch(harness, concurrency, roundIndex)
      report.timing.push(...batch)
    }
  }
}
for (let roundIndex = 0; roundIndex < options.rounds; roundIndex++) {
  for (const concurrency of options.concurrency) {
    const order = roundIndex % 2 === 0 ? ['fx', 'pi'] : ['pi', 'fx']
    for (const harness of order) {
      const batch = await rssBatch(harness, concurrency, roundIndex)
      report.rss.push(batch)
    }
  }
}
report.gate_after = gateReady()
report.finished_at = new Date().toISOString()

const summary = { harnesses: {} }
for (const harness of ['fx', 'pi']) {
  summary.harnesses[harness] = { concurrency: {} }
  for (const concurrency of options.concurrency) {
    const timing = report.timing.filter(row => row.harness === harness && row.concurrency === concurrency)
    const rss = report.rss.filter(row => row.harness === harness && row.concurrency === concurrency)
    summary.harnesses[harness].concurrency[concurrency] = {
      workers: timing.length,
      all_ok: timing.every(row => row.ok),
      first_event_ms: {
        median: round(median(timing.map(row => row.first_event_ms)), 2),
        min: round(Math.min(...timing.map(row => row.first_event_ms)), 2),
        max: round(Math.max(...timing.map(row => row.first_event_ms)), 2),
      },
      first_provider_request_ms: {
        median: round(median(timing.map(row => row.first_provider_request_ms)), 2),
        min: round(Math.min(...timing.map(row => row.first_provider_request_ms)), 2),
        max: round(Math.max(...timing.map(row => row.first_provider_request_ms)), 2),
      },
      total_ms: {
        median: round(median(timing.map(row => row.total_ms)), 2),
        min: round(Math.min(...timing.map(row => row.total_ms)), 2),
        max: round(Math.max(...timing.map(row => row.total_ms)), 2),
      },
      rss_rounds: rss.length,
      sampled_peak_aggregate_ps_mib: {
        median: round(median(rss.map(row => row.sampled_peak_aggregate_ps_kib)) / 1024, 2),
        min: round(Math.min(...rss.map(row => row.sampled_peak_aggregate_ps_kib)) / 1024, 2),
        max: round(Math.max(...rss.map(row => row.sampled_peak_aggregate_ps_kib)) / 1024, 2),
      },
      steady_aggregate_ps_mib: round(median(rss.map(row => row.steady_aggregate_ps_kib)) / 1024, 2),
      aggregate_footprint_current_mib: round(median(rss.map(row => row.aggregate_footprint_current_kib)) / 1024, 2),
      aggregate_footprint_peak_sum_mib: round(median(rss.map(row => row.aggregate_footprint_peak_kib)) / 1024, 2),
      all_workers_exited_clean: rss.every(row => row.workers_exited_clean),
    }
  }
}
report.summary = summary
const outputPath = join(SCRATCH_ROOT, 'fx-bench-startup.json')
writeFileSync(outputPath, JSON.stringify(report, null, 2))
console.log(JSON.stringify({ report: outputPath, identity, gate_before: report.gate_before.exit, gate_after: report.gate_after.exit, summary }, null, 2))
