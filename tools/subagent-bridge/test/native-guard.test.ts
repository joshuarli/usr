import test from "node:test"
import assert from "node:assert/strict"
import { spawnSync } from "node:child_process"
import { HARNESS_SWITCHES } from "../src/harnesses.ts"
import { nativeSonnetDenial } from "../src/native-guard.ts"
import { bridgeFixture } from "./bridge-fixture.ts"

const agent = (model?: string) => ({ tool_name: "Agent", cwd: "/w", tool_input: { prompt: "p", ...(model ? { model } : {}) } })
const open = { primary: { available: true }, fallback: null }
const exhausted = { primary: { available: false, issue: "exhausted" }, fallback: { available: false } }

test("a native sonnet lane is denied only while every guarded tier has a bridge route", async () => {
  const asked: string[] = []
  const reason = await nativeSonnetDenial(agent("sonnet"), async (cwd, tier) => { asked.push(cwd + " " + tier); return open })
  assert.match(reason ?? "", /worker_start.*USR_DELEGATION=native/s)
  assert.deepEqual(asked.sort(), ["/w mechanic", "/w worker"])
  assert.equal(await nativeSonnetDenial(agent("sonnet"), async () => exhausted), null)
  assert.equal(await nativeSonnetDenial(agent("sonnet"), async (_, tier) => tier === "worker" ? open : exhausted), null)
})

test("other models, tools and malformed events are allowed without a provider check", async () => {
  const unused = async () => { throw new Error("unexpected check") }
  for (const event of [agent("opus"), agent("haiku"), agent(), { ...agent("sonnet"), tool_name: "Bash" }, { ...agent("sonnet"), cwd: 1 }, null, []])
    assert.equal(await nativeSonnetDenial(event, unused), null)
})

test("the hook command allows native sonnet when delegation is native, the bridge is off or the check fails", () => {
  for (const [switches, env, status] of [
    [HARNESS_SWITCHES, { USR_DELEGATION: "native" }, 0],
    [{ ...HARNESS_SWITCHES, "subagent-bridge": false }, {}, 0],
    [{ ...HARNESS_SWITCHES, "subagent-bridge": true }, {}, 1],
  ] as const) {
    const fixture = bridgeFixture(switches)
    try {
      const result = spawnSync(process.execPath, [fixture.cli, "claude-agent-guard"], { encoding: "utf8", timeout: 30000,
        input: JSON.stringify({ ...agent("sonnet"), cwd: "/" }), env: { ...process.env, USR_DELEGATION: "", USR_NATIVE_PARENT: "", ...env } })
      assert.equal(result.status, status, result.stderr)
      assert.equal(result.stdout, "")
    } finally { fixture.close() }
  }
})
