import test from "node:test"
import assert from "node:assert/strict"
import { bridgePiProviderEnabled, piProviderEnabled } from "../src/harnesses.ts"
import { ROOT_PLANS, routesOf } from "../src/policy.ts"
import { PI_MODEL_ALLOWLIST, tierForModel, BRIDGE_TIERS } from "../src/tier-policy.ts"
import { piPort } from "../src/pi-port.ts"
import { ALL_HARNESSES } from "./harness-fixtures.ts"

test("Devin is native-only even when all switches are on", async () => {
  for (const free of [false, true]) {
    const switches = { ...ALL_HARNESSES, "devin-free": free }
    assert.equal(piProviderEnabled("devin", switches), false)
    assert.equal(bridgePiProviderEnabled("devin", switches), false)
    assert.ok(!PI_MODEL_ALLOWLIST.some(pin => pin.startsWith("devin/")))
    for (const tier of BRIDGE_TIERS)
      assert.ok(!routesOf(ROOT_PLANS[tier], switches).some(route => route.executor === "pi" && route.providerID === "devin"))
    const model = { providerID: "devin", id: "swe-2.1", variant: "max" }
    assert.throws(() => tierForModel(model, false), /Unapproved/)
    await assert.rejects(piPort({ switches }).create({ cwd: "/absent", label: "fixture", readOnly: false, model }), /disabled in harnesses.json/)
  }
})
