import test from "node:test"
import assert from "node:assert/strict"
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs"
import { tmpdir } from "node:os"
import { join } from "node:path"
import { finalizeCompletion, statusResult } from "../src/sdk-worker.ts"
import type { Rpc } from "../src/native-delegation.ts"

test("sdk-worker RPC status captures pi-subagents usage", async () => {
  const usage = { input: 11, output: 7, cacheRead: 3, cacheWrite: 0, cost: 0.4, turns: 2 }
  const rpc: Rpc = async (method) => {
    assert.equal(method, "status")
    return { success: true, data: { details: { state: "succeeded", success: true,
      results: [{ success: true, output: "proof", usage }] } } }
  }
  const result = await statusResult(rpc, "run-status", "/session.jsonl")
  assert.equal(result?.state, "succeeded")
  assert.deepEqual(result?.usage, usage)
})

test("sdk-worker completion prefers pi-subagents artifact usage and falls back to event summaries", () => {
  const root = mkdtempSync(join(tmpdir(), "sdk-worker-usage-"))
  try {
    const artifacts = join(root, "subagent-artifacts")
    mkdirSync(artifacts, { recursive: true })
    const artifactUsage = { input: 216204, output: 100210, cacheRead: 6041728, cacheWrite: 0, cost: 0.110681784, turns: 46 }
    writeFileSync(join(artifacts, "run-final_worker_meta.json"), JSON.stringify({ runId: "run-final", exitCode: 0, usage: artifactUsage }))
    writeFileSync(join(artifacts, "run-final_worker_output.md"), "proof\nACCEPTANCE: met")
    const event = {
      success: true, results: [{ success: true, output: "proof\nACCEPTANCE: met" }],
      totalTokens: { input: 1, output: 1, total: 2 },
      totalCost: { inputTokens: 1, outputTokens: 1, costUsd: 0.1 },
    }
    const fromArtifact = finalizeCompletion(event, "run-final", "/session.jsonl", { sessionDir: root }, null)
    assert.equal(fromArtifact.state, "succeeded")
    assert.deepEqual(fromArtifact.usage, artifactUsage)
    rmSync(join(artifacts, "run-final_worker_meta.json"))
    const fromEvent = finalizeCompletion(event, "run-final", "/session.jsonl", { sessionDir: root }, null)
    assert.deepEqual(fromEvent.usage, { input: 1, output: 1, totalTokens: 2, cost: 0.1 })
  } finally { rmSync(root, { recursive: true, force: true }) }
})
