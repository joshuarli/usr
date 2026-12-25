/** Host resource admission: on a host with the experimental cgroup tree, every bridge worker starts in its own budgeted leaf. */
import { AsyncLocalStorage } from "node:async_hooks"
import { spawnSync } from "node:child_process"
import { existsSync, readFileSync, rmdirSync, rmSync } from "node:fs"
import { hostname } from "node:os"
import { basename, join } from "node:path"
import { fileURLToPath } from "node:url"

export const AGENT_ADMIT = fileURLToPath(new URL("../../../dotfiles/base/.local/bin/agent-admit", import.meta.url))
export const DEFAULT_TREE = "/sys/fs/cgroup/experimental"
const HOST_REGISTRY = fileURLToPath(new URL("../../sync/hosts.json", import.meta.url))
/** The launcher's exit status when the tree's committed budgets have no room (EX_TEMPFAIL). */
export const BUSY_EXIT = 75
/** agent-admit's exit status when the host can never hold the budget (EX_UNAVAILABLE). */
const NEVER_FITS_EXIT = 69
/** agent-admit's exit status when the host declares limits that nothing enforces (EX_CONFIG). */
const UNENFORCED_EXIT = 78
/** Per-worker leaf budget; docs/host-admission.md records the measurements behind it. */
export const WORKER_BUDGET = { memoryMax: "4G", pidsMax: 4096 } as const
const ADMISSION_TIMEOUT_MS = 15_000
const LEAF_EXIT_MS = 5_000
export type BudgetWait = { readonly windowMs: number; readonly retryMs: number }
/** Codex gives an MCP tool call 60 seconds by default, so the window leaves time for the rest of the call. */
export const BUDGET_WAIT: BudgetWait = { windowMs: 45_000, retryMs: 5_000 }

/** The tree had no room for this worker, or the disk is below the host's floor. Nothing started; retry when another leaf ends. */
export class HostBudgetBusyError extends Error {}
/** Admission refused for a reason that waiting does not change, or never finished. Nothing started. */
export class HostAdmissionError extends Error {}
/** The host's admission launcher refused or never started the worker, so no route can start one now. */
export function notAdmittedByHost(error: unknown): boolean {
  return error instanceof HostBudgetBusyError || error instanceof HostAdmissionError
}

const budgetWait = new AsyncLocalStorage<{ readonly until: number; readonly retryMs: number }>()
/** Runs an operation whose worker launches may wait for room; its launches share one window. */
export function waitingForBudget<T>(wait: BudgetWait, operation: () => T): T {
  return budgetWait.run({ until: Date.now() + wait.windowMs, retryMs: wait.retryMs }, operation)
}
/** Launches a worker, trying again while the host is busy. Outside waitingForBudget it tries once. */
export async function launchWhenAdmitted<T>(launch: () => T): Promise<T> {
  const wait = budgetWait.getStore()
  for (;;) {
    try { return launch() } catch (error) {
      if (!(error instanceof HostBudgetBusyError) || wait === undefined || Date.now() + wait.retryMs >= wait.until) throw error
    }
    await new Promise(resolve => setTimeout(resolve, wait.retryMs))
  }
}

type Spawned = { readonly executable: string; readonly args: readonly string[]; readonly env: NodeJS.ProcessEnv }
export type WorkerCommand =
  | Spawned & { readonly kind: "direct" }
  | Spawned & { readonly kind: "admitted"; readonly leaf: string; readonly ready: string | null }

/** The bridge's own settings that agent-admit must see the same way inside a worker environment built from scratch. */
const FORWARDED = ["USR_ADMISSION_TREE", "USR_ADMISSION_LAUNCHER", "USR_ADMISSION_REGISTRY"] as const

/** The leaf of the worker run that writes `output`. */
export function leafOf(executor: "codex" | "fx" | "pi", output: string): string {
  return "bridge-" + executor + "-" + basename(output).split(".")[0]
}

/**
 * Removes an ended worker's leaf, so its memory no longer counts against the tree. The kernel refuses while
 * a process of the worker is still leaving; after `waitMs` the leaf stays and the launcher removes it later.
 */
export async function releaseLeaf(leaf: string, waitMs = LEAF_EXIT_MS): Promise<void> {
  const path = join(process.env.USR_ADMISSION_TREE || DEFAULT_TREE, "agent", leaf), until = Date.now() + waitMs
  for (;;) {
    try { rmdirSync(path); return } catch (error) {
      if ((error as NodeJS.ErrnoException).code !== "EBUSY" || Date.now() >= until) return
    }
    await new Promise(resolve => setTimeout(resolve, 50))
  }
}

/** Whether iac's registry declares limits for this host. One that cannot be read counts, so agent-admit decides and says why. */
function declaresLimits(): boolean {
  try {
    const { hosts } = JSON.parse(readFileSync(process.env.USR_ADMISSION_REGISTRY || HOST_REGISTRY, "utf8")) as
      { hosts: readonly { name: string; memory_reserved?: string | null; cpu_lanes?: number | null; disk_free_min?: string | null }[] }
    const own = hosts.find(host => host.name === hostname().split(".")[0])
    return own !== undefined && [own.memory_reserved, own.cpu_lanes, own.disk_free_min].some(limit => limit !== undefined && limit !== null)
  } catch { return true }
}

/** Whether agent-admit starts new workers: the host has the tree or declares limits, and the operator has not opted out. */
function admits(): boolean {
  if (process.env.USR_ADMISSION === "off") return false
  return existsSync(process.env.USR_ADMISSION_TREE || DEFAULT_TREE) || declaresLimits()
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
  if (!admits()) return { kind: "direct", executable, args, env }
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

/** agent-admit's or the launcher's own last line, which tells a full budget from a disk below the host's floor. */
export function refusalReason(stderr: string): string {
  const line = stderr.trim().split("\n").at(-1) ?? ""
  return line.replace(/^agent-admit: /, "").replace(/; \S+ did not start$/, "").slice(0, 300)
}

/** The error for an admission that ended with `status` before the worker started. */
export function refusal(status: number | null, leaf: string, reason: string, hint = ""): HostBudgetBusyError | HostAdmissionError {
  const tail = hint ? " " + hint : ""
  if (status === BUSY_EXIT)
    return new HostBudgetBusyError(`host budget busy: experimental/agent/${leaf} (${WORKER_BUDGET.memoryMax}) was refused and no worker started: ${reason || "the launcher gave no reason"}. Retry once that has cleared.${tail}`)
  if (status === NEVER_FITS_EXIT)
    return new HostAdmissionError(`this host can never hold a bridge worker: its limit is below the ${WORKER_BUDGET.memoryMax} each one reserves. No worker started; start it on another host instead of retrying.${tail}`)
  if (status === UNENFORCED_EXIT)
    return new HostAdmissionError(`this host's declared admission limits are not enforced or not readable, so no worker started; retrying does not help until its budget tree is set up.${tail}`)
  return new HostAdmissionError(`host admission for experimental/agent/${leaf} ended with status ${status ?? "unknown"} and no worker started.${tail}`)
}

/** Whether `status` says that admission refused, as opposed to how an admitted command ended. */
export function isRefusal(status: number | null): boolean {
  return status === BUSY_EXIT || status === NEVER_FITS_EXIT || status === UNENFORCED_EXIT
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
 * The launcher's answer for this leaf, asked again with a no-op command and reaped synchronously, for a
 * refusal whose status the kernel hid or whose reason went to the worker's log. A no-op that now fits
 * means the refusal was a budget that has since freed, which the caller retries like any busy budget.
 */
function askAgain(command: Extract<WorkerCommand, { kind: "admitted" }>, cwd: string): { status: number | null; reason: string } {
  const probe = spawnSync("/bin/sh", admitArguments(command.leaf, null, ["true"]),
    { cwd, env: command.env, stdio: ["ignore", "ignore", "pipe"], encoding: "utf8", timeout: ADMISSION_TIMEOUT_MS })
  return probe.status === 0 ? { status: BUSY_EXIT, reason: "the host was full and has since freed room" }
    : { status: probe.status, reason: refusalReason(probe.stderr ?? "") }
}

/**
 * Blocks until the spawned child `pid` runs inside its leaf, or throws when the launcher refused it.
 * Call it before yielding to the event loop after spawning, so an early exit is still an unreaped zombie.
 */
export function awaitAdmission(pid: number, command: WorkerCommand, cwd: string, hint = "", timeoutMs = ADMISSION_TIMEOUT_MS): void {
  if (command.kind === "direct" || command.ready === null) return
  const { leaf, ready } = command
  const sleeper = new Int32Array(new SharedArrayBuffer(4))
  const until = Date.now() + timeoutMs
  for (;;) {
    if (existsSync(ready)) { rmSync(ready, { force: true }); return }
    const state = childState(pid)
    if (state.kind === "exited") {
      if (existsSync(ready)) { rmSync(ready, { force: true }); return }
      if (state.status !== null && state.status !== BUSY_EXIT) throw refusal(state.status, leaf, "", hint)
      const again = askAgain(command, cwd)
      throw refusal(state.status ?? again.status, leaf, again.reason, hint)
    }
    if (Date.now() >= until) {
      try { process.kill(-pid, "SIGKILL") } catch { /* the group already ended */ }
      throw new HostAdmissionError(`host admission for experimental/agent/${leaf} did not finish within ${timeoutMs} ms; the worker was stopped.${hint ? " " + hint : ""}`)
    }
    Atomics.wait(sleeper, 0, 0, 10)
  }
}
