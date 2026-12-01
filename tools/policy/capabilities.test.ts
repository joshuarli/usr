import test from "node:test"
import assert from "node:assert/strict"
import { existsSync } from "node:fs"
import { dirname, resolve } from "node:path"
import { fileURLToPath } from "node:url"
import { HARNESS_IDS, SWITCH_IDS, HARNESS_LABELS, type HarnessSwitches } from "../pi-subagent-bridge/src/harnesses.ts"
import { CAPABILITIES, CAPABILITY_STATUSES, capabilityEvidenceTable, capabilityGaps, capabilityTable } from "../pi-subagent-bridge/src/capabilities.ts"

const ROOT = resolve(dirname(fileURLToPath(import.meta.url)), "../..")
const ALL_ENABLED = Object.fromEntries(SWITCH_IDS.map(id => [id, true])) as HarnessSwitches

test("every capability covers every harness and verifies only a named existing check", () => {
  assert.equal(new Set(CAPABILITIES.map(capability => capability.id)).size, CAPABILITIES.length)
  for (const capability of CAPABILITIES) {
    for (const id of HARNESS_IDS) {
      assert.ok(CAPABILITY_STATUSES.some(status => status === capability.status[id]), `${capability.id}/${id}`)
      if (capability.status[id] !== "verified") continue
      const check = capability.evidence[id]
      assert.ok(check, `${capability.id}/${id} is verified without a check`)
      assert.ok(existsSync(resolve(ROOT, check)), `${capability.id}/${id} names missing ${check}`)
    }
  }
})

test("gaps are only enabled, unverified cells", () => {
  assert.deepEqual(capabilityGaps(Object.fromEntries(SWITCH_IDS.map(id => [id, false])) as HarnessSwitches), [])
  const gaps = capabilityGaps(ALL_ENABLED)
  assert.ok(gaps.some(gap => gap.harness === "command-code" && gap.capability === "native"))
  assert.ok(!gaps.some(gap => gap.harness === "claude"))
  for (const gap of gaps) assert.equal(CAPABILITIES.find(capability => capability.id === gap.capability)?.status[gap.harness], "unverified")
})

test("rendered tables show every harness and every verified check", () => {
  const table = capabilityTable(ALL_ENABLED)
  for (const capability of CAPABILITIES) assert.ok(table.includes(" " + capability.label + " |"))
  for (const id of HARNESS_IDS) assert.ok(table.includes(`| ${HARNESS_LABELS[id]} |`), id)
  const evidence = capabilityEvidenceTable()
  for (const capability of CAPABILITIES) {
    for (const id of HARNESS_IDS) {
      if (capability.status[id] !== "verified") continue
      assert.ok(evidence.includes(`\`${capability.evidence[id]}\``), `${capability.id}/${id}`)
    }
  }
})
