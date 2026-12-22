/** Host resource admission: on a host with the experimental cgroup tree, every bridge worker starts in its own budgeted leaf. */
import { spawnSync } from "node:child_process"
import { existsSync, readFileSync, rmSync } from "node:fs"
import { join } from "node:path"
import { fileURLToPath } from "node:url"

export const AGENT_ADMIT = fileURLToPath(new URL("../../../dotfiles/base/.local/bin/agent-admit", import.meta.url))
export const DEFAULT_TREE = "/sys/fs/cgroup/experimental"
/** The launcher's exit status when the tree's committed budgets have no room (EX_TEMPFAIL). */
export const BUSY_EXIT = 75
/** Per-worker leaf budget; docs/host-admission.md records the measurements behind it. */
export const WORKER_BUDGET = { memoryMax: "4G", pidsMax: 4096 } as const
const ADMISSION_TIMEOUT_MS = 15_000

/** The tree had no room for this worker. Nothing started; retry when another leaf ends. */
export class HostBudgetBusyError extends Error {}
/** The launcher refused the request for another reason or never finished it. Nothing started. */
export class HostAdmissionError extends Error {}
/** The host's admission launcher refused or never started the worker, so no route can start one now. */
export function notAdmittedByHost(error: unknown): boolean {
  return error instanceof HostBudgetBusyError || error instanceof HostAdmissionError
}

type Spawned = { readonly executable: string; readonly args: readonly string[]; readonly env: NodeJS.ProcessEnv }
export type WorkerCommand =
  | Spawned & { readonly kind: "direct" }
  | Spawned & { readonly kind: "admitted"; readonly leaf: string; readonly ready: string | null }

/** The bridge's own settings that agent-admit must see the same way inside a worker environment built from scratch. */
const FORWARDED = ["USR_ADMISSION_TREE", "USR_ADMISSION_LAUNCHER"] as const

/** The tree that budgets new workers, or null where it does not exist or the operator opted out. */
export function admissionTree(env: NodeJS.ProcessEnv = process.env): string | null {
  if (env.USR_ADMISSION === "off") return null
  const tree = env.USR_ADMISSION_TREE || DEFAULT_TREE
  return existsSync(tree) ? tree : null
}

/**
 * Wraps a worker command so it starts in experimental/agent/LEAF and keeps its process ID.
 * The bridge's environment decides whether it is admitted; `env` is the worker's, and the
 * result's `env` is what to spawn it with. With `readyDir`, the leaf writes a marker there
 * just before the worker starts, for awaitAdmission; without it the caller reads the outcome
 * from the exit status.
 */
export function workerCommand(executable: string, args: readonly string[], leaf: string, readyDir: string | null,
  env: NodeJS.ProcessEnv): WorkerCommand {
  if (admissionTree() === null) return { kind: "direct", executable, args, env }
  if (!existsSync(AGENT_ADMIT)) throw new HostAdmissionError(`host admission needs ${AGENT_ADMIT}, which this checkout lacks; no worker started.`)
  const ready = readyDir === null ? null : join(readyDir, leaf + ".admitted")
  return {
    kind: "admitted", leaf, ready, executable: "/bin/sh",
    env: { ...env, ...Object.fromEntries(FORWARDED.flatMap(key => process.env[key] === undefined ? [] : [[key, process.env[key]]])) },
    args: admitArguments(leaf, ready, [executable, ...args]),
  }
}

function admitArguments(leaf: string, ready: string | null, command: readonly string[]): string[] {
  return [AGENT_ADMIT, "--class", "agent", "--name", leaf, "--memory-max", WORKER_BUDGET.memoryMax,
    "--pids-max", String(WORKER_BUDGET.pidsMax), ...(ready === null ? [] : ["--ready", ready]), "--", ...command]
}

/** The error for an admission that ended with `status` before the worker started. */
export function refusal(status: number | null, leaf: string, hint = ""): HostBudgetBusyError | HostAdmissionError {
  const tail = hint ? " " + hint : ""
  if (status === BUSY_EXIT)
    return new HostBudgetBusyError(`host budget busy: experimental/agent/${leaf} (${WORKER_BUDGET.memoryMax}) was refused and no worker started; retry when another leaf ends.${tail}`)
  return new HostAdmissionError(`host admission for experimental/agent/${leaf} ended with status ${status ?? "unknown"} and no worker started.${tail}`)
}

type ChildState = { readonly kind: "running" } | { readonly kind: "exited"; readonly status: number | null }

/**
 * An exited child stays an unreaped zombie until the event loop runs, so /proc still holds its wait
 * status. The kernel reports it only to the zombie's owner: once the launcher runs as root under doas,
 * the field reads 0, so the status is unknown.
 */
function childState(pid: number): ChildState {
  let stat: string, status: string
  try {
    stat = readFileSync(`/proc/${pid}/stat`, "utf8")
    status = readFileSync(`/proc/${pid}/status`, "utf8")
  } catch { return { kind: "exited", status: null } }
  const fields = stat.slice(stat.lastIndexOf(")") + 2).split(" ")
  if (fields[0] !== "Z" && fields[0] !== "X") return { kind: "running" }
  if (Number(/^Uid:\s+(\d+)/m.exec(status)?.[1]) !== process.getuid?.()) return { kind: "exited", status: null }
  const wait = Number(fields[49])
  if (!Number.isSafeInteger(wait)) return { kind: "exited", status: null }
  return { kind: "exited", status: (wait & 0x7f) === 0 ? (wait >> 8) & 0xff : 128 + (wait & 0x7f) }
}

/**
 * The launcher's status for this leaf, asked again with a no-op command and reaped synchronously, for a
 * refusal whose status the kernel hid. A no-op that now fits means the refusal was a budget that has
 * since freed, which the caller retries like any busy budget.
 */
function launcherStatus(command: Extract<WorkerCommand, { kind: "admitted" }>): number | null {
  const probe = spawnSync("/bin/sh", admitArguments(command.leaf, null, ["true"]), { env: command.env, stdio: "ignore", timeout: ADMISSION_TIMEOUT_MS })
  return probe.status === 0 ? BUSY_EXIT : probe.status
}

/**
 * Blocks until the spawned child `pid` runs inside its leaf, or throws when the launcher refused it.
 * Call it before yielding to the event loop after spawning, so an early exit is still an unreaped zombie.
 */
export function awaitAdmission(pid: number, command: WorkerCommand, hint = "", timeoutMs = ADMISSION_TIMEOUT_MS): void {
  if (command.kind === "direct" || command.ready === null) return
  const { leaf, ready } = command
  const sleeper = new Int32Array(new SharedArrayBuffer(4))
  const until = Date.now() + timeoutMs
  for (;;) {
    if (existsSync(ready)) { rmSync(ready, { force: true }); return }
    const state = childState(pid)
    if (state.kind === "exited") {
      if (existsSync(ready)) { rmSync(ready, { force: true }); return }
      throw refusal(state.status ?? launcherStatus(command), leaf, hint)
    }
    if (Date.now() >= until) {
      try { process.kill(-pid, "SIGKILL") } catch { /* the group already ended */ }
      throw new HostAdmissionError(`host admission for experimental/agent/${leaf} did not finish within ${timeoutMs} ms; the worker was stopped.${hint ? " " + hint : ""}`)
    }
    Atomics.wait(sleeper, 0, 0, 10)
  }
}
