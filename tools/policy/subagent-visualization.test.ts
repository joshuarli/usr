import test from "node:test"
import assert from "node:assert/strict"
import { mkdirSync, mkdtempSync, readFileSync, rmSync, statSync, writeFileSync } from "node:fs"
import { dirname, join, resolve } from "node:path"
import { fileURLToPath } from "node:url"
import { POLICY, policyForHarnesses } from "../pi-subagent-bridge/src/policy.ts"
import { SWITCH_IDS, HARNESS_SWITCHES, parseHarnessSwitches } from "../pi-subagent-bridge/src/harnesses.ts"
import { html as renderHtml, main } from "./subagent-visualization.ts"

const ROOT = resolve(dirname(fileURLToPath(import.meta.url)), "../..")
const DESTINATION = "docs/subagents.html"

function fixture() {
  mkdirSync(join(ROOT, ".work/tmp"), { recursive: true })
  const root = mkdtempSync(join(ROOT, ".work/tmp", "visualization-"))
  mkdirSync(join(root, "docs"))
  return { root, path: join(root, DESTINATION), close: () => rmSync(root, { recursive: true, force: true }) }
}

test("renders a self-contained HTML visualization with layered lane strength", () => {
  const f = fixture()
  try {
    assert.equal(main([], f.root), 0)
    const html = readFileSync(f.path, "utf8")
    assert.match(html, /^<!doctype html>/)
    assert.match(html, /Generated from tools\/policy\/subagent-visualization\.ts/)
    assert.match(html, /<style>/)
    assert.doesNotMatch(html, /<script|<link|src="https?:/)
    for (const label of ["Bridge primary", "Bridge fallback", "Native", "Pilot / opt-in", "Undefined"]) {
      assert.ok(html.includes(label), `missing lane kind ${label}`)
    }
    assert.match(html, /Thinking:/)
    assert.match(html, /Route rank/)
    if (POLICY.harnesses["pi-subagent-bridge"]) {
      assert.match(html, /<svg[^>]*role="img"/)
      assert.match(html, /<path class="edge"/)
      assert.match(html, /<foreignObject/)
    } else {
      assert.match(html, /Every enabled harness uses its native subagents directly/)
      assert.doesNotMatch(html, /worker_model_check → worker_start/)
    }
    for (const tier of POLICY.tiers) {
      for (const route of POLICY.rootRoutes[tier]) {
        const id = route.executor === "pi" ? `${route.providerID}/${route.model}` : route.model
        const tail = id.slice(id.lastIndexOf("/") + 1)
        assert.ok(html.includes(id) || html.includes(tail), `missing route ${id}`)
      }
    }
    const mtime = statSync(f.path).mtimeMs
    assert.equal(main([], f.root), 0)
    assert.equal(statSync(f.path).mtimeMs, mtime)
  } finally { f.close() }
})

test("check mode detects a stale HTML output without repairing it", () => {
  const f = fixture()
  try {
    assert.equal(main([], f.root), 0)
    const original = readFileSync(f.path, "utf8")
    const stale = original.replace("Subagent architecture", "stale title")
    writeFileSync(f.path, stale)
    assert.equal(main(["--check"], f.root), 1)
    assert.equal(readFileSync(f.path, "utf8"), stale)
    assert.equal(main([], f.root), 0)
    assert.equal(main(["--check"], f.root), 0)
  } finally { f.close() }
})

test("native lane map labels Copilot candidates and preserves unspecified effort", () => {
  const f = fixture()
  try {
    assert.equal(main([], f.root), 0)
    const html = renderHtml(policyForHarnesses({ ...HARNESS_SWITCHES, "pi-subagent-bridge": true }))
    const graph = html.match(/<svg[\s\S]*?<\/svg>/)![0]
    assert.match(graph, /Native tier assignment\?[\s\S]*?Copilot/)
    assert.match(graph, /Codex expert\/god/)
    const headers = [...html.matchAll(/<thead><tr>(.*?)<\/tr><\/thead>/g)][0]![1]
    const names = [...headers.matchAll(/<th>(.*?)<\/th>/g)].map(match => match[1])
    const copilot = names.indexOf("Copilot (unqualified pilot)") - 1
    assert.ok(copilot >= 0)
    for (const [tier, pin] of Object.entries(POLICY.copilotNative)) {
      const row = html.match(new RegExp(`<tr><th>${tier}</th>(.*?)</tr>`))![1]
      const cells = [...row.matchAll(/<td>(.*?)<\/td>/g)].map(match => match[1]!)
      for (const value of [pin.name, pin.model, pin.effort, "candidate; attest first"]) {
        assert.ok(cells[copilot]!.includes(value), `${tier} missing ${value}`)
      }
    }
    const quota = html.match(/<tr><th>quota exhaustion<\/th>(.*?)<\/tr>/)![1]
    const cells = [...quota.matchAll(/<td>(.*?)<\/td>/g)].map(match => match[1]!)
    assert.match(cells[copilot]!, /blocked/)
    assert.match(cells[copilot]!, /no bridge fallback/)
  } finally { f.close() }
})

test("Codex expert and god stay native in either bridge state without adding another harness lane", () => {
  for (const bridge of [false, true]) {
    const policy = policyForHarnesses({ ...HARNESS_SWITCHES, "pi-subagent-bridge": bridge })
    const html = renderHtml(policy)
    const headers = html.match(/<thead><tr>(.*?)<\/tr><\/thead>/)![1]
    const codex = [...headers.matchAll(/<th>(.*?)<\/th>/g)].map(match => match[1]).indexOf("Codex") - 1
    assert.ok(codex >= 0)
    const claude = [...headers.matchAll(/<th>(.*?)<\/th>/g)].map(match => match[1]).indexOf("Claude Code") - 1
    assert.ok(claude >= 0)
    for (const tier of ["expert", "god"] as const) {
      const row = html.match(new RegExp(`<tr><th>${tier}</th>(.*?)</tr>`))![1]
      const cells = [...row.matchAll(/<td>(.*?)<\/td>/g)].map(match => match[1]!)
      const pin = policy.codexNative[tier]
      for (const value of ["native subagent", pin.model, pin.effort])
        assert.ok(cells[codex]!.includes(value), `${bridge}: ${tier} missing ${value}`)
      if (tier === "god")
        for (const [index, cell] of cells.entries()) {
          if (index === codex) continue
          if (index === claude) {
            const pin = policy.claudeNative.god
            for (const value of ["native subagent", pin.model, pin.effort])
              assert.ok(cell.includes(value), `${bridge}: god claude missing ${value}`)
          } else assert.match(cell, /not configured[\s\S]*native Codex or Claude only/)
        }
    }
    const disabled = renderHtml(policyForHarnesses({ ...policy.harnesses, codex: false }))
    const godRow = disabled.match(/<tr><th>god<\/th>(.*?)<\/tr>/)![1]
    assert.ok(godRow.includes(policy.claudeNative.god.model), `${bridge}: god row without codex must stay on Claude`)
    for (const pin of Object.values(policy.codexNative)) assert.equal(disabled.includes(pin.model), false, pin.model)
  }
})

test("OpenCode lane map names paid failover agents and the relaunch rule", () => {
  const html = renderHtml(policyForHarnesses({ ...HARNESS_SWITCHES, opencode: true, "pi-subagent-bridge": true }))
  for (const [tier, pin] of Object.entries(POLICY.opencode.failover))
    assert.ok(html.includes(`${pin.agent} paid on free limit`), tier)
  assert.match(html, /paid same-model agents/)
  assert.match(html, /relaunch the same brief at the same tier and effort/)
})

test("the opt-in FX worker route appears in the visualization only when enabled", () => {
  const disabled = renderHtml(policyForHarnesses({ ...HARNESS_SWITCHES, "pi-subagent-bridge": true, "fx-worker": false }))
  const enabled = renderHtml(policyForHarnesses({ ...HARNESS_SWITCHES, "pi-subagent-bridge": true, "fx-worker": true }))
  assert.doesNotMatch(disabled, /opencode-go\/deepseek-v4\.1-flash/)
  assert.match(enabled, /opencode-go\/deepseek-v4\.1-flash/)
  const graph = enabled.match(/<svg[\s\S]*?<\/svg>/)![0]
  assert.match(graph, /opencode-go\/deepseek-v4\.1-flash/)
  assert.doesNotMatch(disabled.match(/<svg[\s\S]*?<\/svg>/)![0], /opencode-go\/deepseek-v4\.1-flash/)
})

test("visualization removes disabled native lanes and renders an entirely blocked configuration", () => {
  assert.doesNotMatch(renderHtml(), /Command Code|thinkingmachines\/inkling|usr-worker-hy4/)
  for (const [id, label] of [["claude", "Claude Code"], ["codex", "Codex"],
    ["opencode", "OpenCode"], ["devin", "Devin"], ["antigravity", "Antigravity"], ["copilot", "Copilot"]] as const) {
    const config = { ...HARNESS_SWITCHES, [id]: false }
    assert.ok(!renderHtml(policyForHarnesses(config)).includes(label), id)
  }
  const disabled = parseHarnessSwitches(Object.fromEntries(SWITCH_IDS.map(id => [id, false])))
  const blocked = renderHtml(policyForHarnesses(disabled))
  assert.match(blocked, /Blocked: no enabled harnesses/)
  assert.match(blocked, /No active routes/)
  assert.doesNotMatch(blocked, /undefined<|Command Code|Claude Code|Antigravity|Copilot|swe-2/)
  assert.equal(renderHtml(), renderHtml(POLICY))
})
