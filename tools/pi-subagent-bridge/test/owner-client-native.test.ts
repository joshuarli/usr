import test from "node:test"
import assert from "node:assert/strict"
import { mkdtempSync, rmSync } from "node:fs"
import { tmpdir } from "node:os"
import { join } from "node:path"
import { callOwner, callOwnerSocket, listOwnerIds, rawOwnerRpc, readOwnerDiscovery, runOwnerCli } from "../src/owner-client.ts"

function transportAttempt(error: unknown): boolean {
  return error instanceof Error && "syscall" in error && error.syscall === "connect" &&
    "code" in error && (error.code === "ENOENT" || error.code === "EPERM")
}

test("owner client enforces native restrictions before discovery or connection", async () => {
  const dir = mkdtempSync(join(tmpdir(), "owner-native-")), socket = join(dir, "absent.sock")
  const previous = { delegation: process.env.USR_DELEGATION, parent: process.env.USR_NATIVE_PARENT, scoped: process.env.USR_SCOPED_WORKER }
  try {
    delete process.env.USR_NATIVE_PARENT
    process.env.USR_DELEGATION = "native"
    for (const method of ["hello", "jobs", "status", "command", "interrupt"]) {
      await assert.rejects(callOwnerSocket(socket, method), transportAttempt)
      await assert.rejects(rawOwnerRpc(socket, JSON.stringify({ method })), transportAttempt)
    }
    for (const method of ["steer", "resume", "unknown"]) {
      await assert.rejects(callOwner("/nonexistent", "invalid", method), /USR_DELEGATION=native/)
      await assert.rejects(callOwnerSocket(socket, method), /USR_DELEGATION=native/)
      await assert.rejects(rawOwnerRpc(socket, JSON.stringify({ method })), /USR_DELEGATION=native/)
    }
    for (const line of ["{bad json", "[]", "{}", '{"method":"hello"}\n{"method":"resume"}'])
      await assert.rejects(rawOwnerRpc(socket, line), /USR_DELEGATION=native/)
    await assert.rejects(runOwnerCli(["steer", "--note-file", "/nonexistent"]), /USR_DELEGATION=native/)
    await assert.rejects(runOwnerCli(["resume", "--feedback-file", "/nonexistent"]), /USR_DELEGATION=native/)
    process.env.USR_NATIVE_PARENT = "command-code"
    process.env.USR_SCOPED_WORKER = "1"
    for (const method of ["hello", "jobs", "status", "command", "interrupt", "resume", "steer", "unknown"]) {
      await assert.rejects(callOwnerSocket(socket, method), /native/)
      await assert.rejects(rawOwnerRpc(socket, JSON.stringify({ method })), /native/)
      await assert.rejects(callOwner("/nonexistent", "invalid", method), /native/)
    }
    await assert.rejects(runOwnerCli(["--help"]), /native/)
    assert.throws(() => readOwnerDiscovery("/nonexistent", "invalid"), /native/)
    assert.throws(() => listOwnerIds("/nonexistent"), /native/)
    delete process.env.USR_NATIVE_PARENT
    delete process.env.USR_DELEGATION
    await assert.rejects(callOwnerSocket(socket, "steer"), transportAttempt)
    await assert.rejects(rawOwnerRpc(socket, "{bad json"), transportAttempt)
    await assert.rejects(rawOwnerRpc(socket, JSON.stringify({ method: "unknown" })), transportAttempt)
  } finally {
    if (previous.delegation === undefined) delete process.env.USR_DELEGATION; else process.env.USR_DELEGATION = previous.delegation
    if (previous.parent === undefined) delete process.env.USR_NATIVE_PARENT; else process.env.USR_NATIVE_PARENT = previous.parent
    if (previous.scoped === undefined) delete process.env.USR_SCOPED_WORKER; else process.env.USR_SCOPED_WORKER = previous.scoped
    rmSync(dir, { recursive: true, force: true })
  }
})
