import { readFileSync } from "node:fs"
import { join } from "node:path"
import { processStartTime } from "./process-run.ts"
import { isRecord } from "./scope.ts"

export type OwnerRecordStatus = { generation: number | null; alive: boolean }

export function ownerDirectoryFor(stateDirectory: string): string {
  return join(stateDirectory, "owner")
}

/** Read the recorded owner generation and whether its recorded process still runs. */
export function ownerRecordStatus(stateDirectory: string, ownerId: string): OwnerRecordStatus {
  let value: unknown
  try { value = JSON.parse(readFileSync(join(ownerDirectoryFor(stateDirectory), ownerId + ".json"), "utf8")) } catch {
    return { generation: null, alive: false }
  }
  if (!isRecord(value) || value.owner_id !== ownerId ||
      typeof value.owner_generation !== "number" || !Number.isSafeInteger(value.owner_generation) ||
      typeof value.pid !== "number" || !Number.isSafeInteger(value.pid) || value.pid <= 0)
    return { generation: null, alive: false }
  let alive = false
  try { process.kill(value.pid, 0); alive = true } catch (error) { alive = (error as NodeJS.ErrnoException).code === "EPERM" }
  if (alive && typeof value.proc_start === "string" && value.proc_start !== processStartTime(value.pid)) alive = false
  return { generation: value.owner_generation, alive }
}
