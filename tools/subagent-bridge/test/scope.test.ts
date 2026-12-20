import test from "node:test"
import assert from "node:assert/strict"
import { parseScope, SCOPE_SCHEMA } from "../src/scope.ts"
import { outside } from "../src/git.ts"

function scope() {
  return { base_revision: "a".repeat(40), writable_paths: ["src/"],
    acceptance_proof: "Run the focused check", attempt_limit: 1, stop_on: "Scope expansion" }
}

test("scope construction rejects unknown fields and absent required fields", () => {
  assert.equal(SCOPE_SCHEMA.additionalProperties, false)
  assert.throws(() => parseScope({ ...scope(), model: "unapproved" }, "worker"), /Unknown scope field: model/)
  for (const field of SCOPE_SCHEMA.required) {
    const missing: Record<string, unknown> = scope()
    delete missing[field]
    assert.throws(() => parseScope(missing, "worker"), field)
  }
  for (const invalid of [null, [], "scope"]) assert.throws(() => parseScope(invalid, "worker"), /scope must be an object/)
})

test("scope construction preserves read-only and write-boundary restrictions", () => {
  assert.throws(() => parseScope(scope(), "scout"), /scouts are read-only/)
  const readOnly = { ...scope(), writable_paths: [] }
  assert.deepEqual(parseScope(readOnly, "scout"), readOnly)
  assert.throws(() => parseScope(readOnly, "worker"), /writers need specific writable_paths/)
  for (const path of ["", "/tmp/", "../outside", "src/../outside", ".git/config", ".work/state", "src/*", "src\\file"]) {
    assert.throws(() => parseScope({ ...scope(), writable_paths: [path] }, "worker"), /Invalid writable path/, path)
  }
  assert.throws(() => parseScope({ ...scope(), writable_paths: ["src/", "src/"] }, "worker"), /Duplicate writable_paths/)
  const input = scope(), parsed = parseScope(input, "worker", input.base_revision)
  input.writable_paths.push("unapproved/")
  assert.deepEqual(parsed.writable_paths, ["src/"])
  assert.throws(() => parseScope(scope(), "worker", "b".repeat(40)), /differs from HEAD/)
})

test("scope decoder applies its public field bounds", () => {
  assert.deepEqual(SCOPE_SCHEMA.properties.attempt_limit.enum, [1, 2])
  for (const attempt_limit of [0, 1.5, 3, "1"]) {
    assert.throws(() => parseScope({ ...scope(), attempt_limit }, "worker"), /attempt_limit/)
  }
  assert.throws(() => parseScope({ ...scope(), acceptance_proof: " " }, "worker"), /acceptance_proof must be one non-empty string of at most 2000 characters/)
  assert.throws(() => parseScope({ ...scope(), network: true }, "worker"), /Unknown scope field: network/)
  const max = SCOPE_SCHEMA.properties.writable_paths.maxItems
  assert.throws(() => parseScope({ ...scope(), writable_paths: Array.from({ length: max + 1 }, (_, i) => `src/${i}`) }, "worker"), /writable_paths must be.*at most 20/)
})

test("a list of stop conditions is stored as one string", () => {
  assert.equal(parseScope({ ...scope(), stop_on: ["Scope expansion", "New dependency"] }, "worker").stop_on, "Scope expansion; New dependency")
})

test("scope errors name the field, expected type and limits, and a valid example", () => {
  const stop = /stop_on must be one non-empty string, or a list of at most 20 non-empty strings, of at most 2000 characters in total, such as "Stop on: ambiguity; new dependency; \.\.\."/
  for (const stop_on of [[], ["a", ""], ["a", 1], ["x".repeat(1500), "y".repeat(1500)], Array(21).fill("a")])
    assert.throws(() => parseScope({ ...scope(), stop_on }, "worker"), stop)
  assert.throws(() => parseScope({ ...scope(), stop_on: "" }, "worker"), stop)
  assert.throws(() => parseScope({ ...scope(), base_revision: "xyz" }, "worker"), /base_revision must be 40 hex characters.*such as "0123456789abcdef0123456789abcdef01234567"/)
  assert.throws(() => parseScope({ ...scope(), writable_paths: "src/" }, "worker"), /writable_paths must be an array of unique relative path strings.*at most 20.*such as \["src\/"\]/)
  assert.throws(() => parseScope({ ...scope(), acceptance_proof: ["proof"] }, "worker"), /acceptance_proof must be one non-empty string of at most 2000 characters.*such as "cd tools\/subagent-bridge/)
  assert.throws(() => parseScope({ ...scope(), attempt_limit: 3 }, "worker"), /attempt_limit must be the integer 1 or 2, such as 1/)
  assert.throws(() => parseScope({ ...scope(), extra_field: true }, "worker"), /Unknown scope field: extra_field.*allowed fields are .*such as \{/)
  const missing: Record<string, unknown> = scope()
  delete missing.stop_on
  assert.throws(() => parseScope(missing, "worker"), /Missing scope field: stop_on; stop_on must be one non-empty string.*such as/)
  assert.throws(() => parseScope({ ...scope(), writable_paths: ["../secret"] }, "worker"), /Invalid writable path.*writable_paths must be an array of unique relative path strings.*such as/)
  assert.throws(() => parseScope({ ...scope(), writable_paths: ["src/", "src/"] }, "worker"), /Duplicate writable_paths; writable_paths must be an array of unique relative path strings.*such as/)
  assert.throws(() => parseScope(scope(), "scout"), /writable_paths: scouts are read-only.*such as \[\]/)
  assert.throws(() => parseScope({ ...scope(), writable_paths: [] }, "worker"), /writable_paths: writers need specific writable_paths.*such as \["src\/"\]/)
  assert.throws(() => parseScope([], "worker"), /scope must be an object.*such as \{/)
})

test("a writable directory owns its descendants with or without a trailing slash", () => {
  const changed = ["kernel/core/x.rs", "kernel", "kernelx/y.rs", "test/a.c", "docs/README.md"]
  assert.deepEqual(outside(changed, ["kernel", "test/"]), ["kernelx/y.rs", "docs/README.md"])
  assert.deepEqual(outside(["src/a.ts"], ["src/a.ts"]), [])
  assert.deepEqual(outside(["src/a.tsx"], ["src/a.ts"]), ["src/a.tsx"])
})
