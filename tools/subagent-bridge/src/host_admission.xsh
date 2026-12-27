##! Host resource admission: on a host with the experimental cgroup tree, every bridge worker starts in its own budgeted leaf.

use json_record as records
use process_table

## Nothing started. Busy: the tree had no room or the disk is below its floor, so retry when another leaf ends. Final: waiting changes nothing.
export error AdmissionError = Busy(message: Str) | Final(message: Str)
## Whether a worker runs is not known, so its worktree stays leased.
export error StartError = Unproven
## A worker to start. LEAF names its budget leaf, or is null when this host does not admit workers. ENVIRONMENT is the whole environment.
export type Worker = {argv: List[Str], environment: Map[Bytes], leaf: Str?}

## Where a run that the session already recorded writes.
export type Planned = {output: Str, errors: Str, started_at: Str}

## The launcher's exit status when the tree's committed budgets have no room (EX_TEMPFAIL).
export const BUSY_EXIT = 75
## A worker's memory budget; docs/host-admission.md records the measurements behind it.
export const MEMORY_MAX = "4G"
## A worker's process budget.
export const PIDS_MAX = 4096
## How long one operation may wait for room. Codex gives an MCP tool call 60 seconds by default, so the rest of the call still fits.
export const BUDGET_WINDOW_MS = 45000
const BUDGET_RETRY_MS = 5000
const NEVER_FITS_EXIT = 69
const UNENFORCED_EXIT = 78
const DEFAULT_TREE = "/sys/fs/cgroup/experimental"
const START_LIMIT_MS = 15000
const LEAF_EXIT_MS = 5000
const KILL_LIMIT_MS = 2000
const LIMITS = ["memory_reserved", "cpu_lanes", "disk_free_min"]
# The bridge's own settings, which agent-admit must see the same way inside a worker environment built from scratch.
const FORWARDED = ["USR_ADMISSION_TREE", "USR_ADMISSION_LAUNCHER", "USR_ADMISSION_REGISTRY"]
# A session that recorded where its run will write finds the worker by this PID when the bridge ends before it can record one.
const RECORD_PID = r"""printf "%s\n" "$$" > "$1" || exit 1; shift; exec "$@"
"""
const PREFIX = rx"^agent-admit: "
const SUFFIX = rx"; [^ \t]+ did not start$"

proc checkout() -> Path {
  (module.path() ?? p".").parent() / "../../.."
}

proc launcher() -> Path {
  checkout() / "dotfiles/base/.local/bin/agent-admit"
}

proc setting(name: Str, default: Str) -> Str {
  let value = env.get_or(name, "") ?? ""
  if value == "" { default } else { value }
}

## The leaf of the worker run that writes OUTPUT.
export pure leaf_of(executor: Str, output: Path) -> Str {
  f"bridge-{executor}-{output.name().split(".")[0]}"
}

# A registry that cannot be read counts as one with limits, so agent-admit decides and says why.
proc declares_limits() -> Bool {
  let registry = records.read(fp"{setting("USR_ADMISSION_REGISTRY", (checkout() / "tools/sync/hosts.json").display())}") ?? { |_| return true }
  let hosts = records.field(records.object(registry) ?? {}, "hosts")
  return true when !(hosts is List[Any])
  let name = (system.hostname() ?? { |_| return true }).split(".")[0]
  for entry in hosts {
    let host = records.object(entry) ?? {}
    return LIMITS |> any { |limit| records.field(host, limit) != null } when records.field(host, "name") == name
  }
  false
}

# The bridge's environment decides, whatever the worker's says.
proc admits() -> Bool {
  return false when setting("USR_ADMISSION", "") == "off"
  (fp"{setting("USR_ADMISSION_TREE", DEFAULT_TREE)}".exists() ?? false) or declares_limits()
}

## ARGV for a run that the session planned: it first records its PID beside the planned output.
export pure recording(argv: List[Str], planned: Planned?) -> List[Str] {
  if planned == null { argv } else { ["/bin/sh", "-c", RECORD_PID, "bridge-launch", f"{planned.output}.pid", @argv] }
}

## The worker that runs ARGV in the leaf LEAF when this host admits workers, and as it is otherwise.
export proc worker(argv: List[Str], leaf: Str, environment: Map[Bytes]) -> Result[Worker, Error] {
  return Ok(Worker(argv:, environment:, leaf: null)) when !admits()
  if !launcher().exists() {
    return Err(AdmissionError.Final(f"host admission needs {launcher()}, which this checkout lacks; no worker started."))
  }
  var variables = environment
  for name in FORWARDED {
    if let value = env.get(name) ?? null { variables[name] = bytes.from_text(value) }
  }
  Ok(Worker(argv:, environment: variables, leaf:))
}

proc admitted(leaf: Str, ready: Path?, argv: List[Str]) -> List[Str] {
  let marker = if ready == null { ["--unrecorded"] } else { ["--ready", ready.display()] }
  ["/bin/sh", launcher().display(), "--class", "agent", "--name", leaf, "--memory-max", MEMORY_MAX, "--pids-max", f"{PIDS_MAX}", @marker, "--", @argv]
}

## The last line of what agent-admit or the launcher wrote, which tells a full budget from a disk below the host's floor.
export pure refusal_reason(written: Str) -> Str {
  let lines = written.trim().lines()
  return "" when lines.is_empty()
  SUFFIX.replace(PREFIX.replace(lines[-1], with: ""), with: "")[..300]
}

## The error of an admission that ended with STATUS before the worker started.
export pure refusal(status: Int?, leaf: Str, reason: Str, hint = "") -> Error {
  let tail = if hint == "" { "" } else { f" {hint}" }
  let why = if reason == "" { "the launcher gave no reason" } else { reason }
  if status == BUSY_EXIT {
    AdmissionError.Busy(f"host budget busy: experimental/agent/{leaf} ({MEMORY_MAX}) was refused and no worker started: {why}. Retry once that has cleared.{tail}")
  } else if status == NEVER_FITS_EXIT {
    AdmissionError.Final(f"this host can never hold a bridge worker: its limit is below the {MEMORY_MAX} each one reserves. No worker started; start it on another host instead of retrying.{tail}")
  } else if status == UNENFORCED_EXIT {
    AdmissionError.Final(f"this host's declared admission limits are not enforced or not readable, so no worker started; retrying does not help until its budget tree is set up.{tail}")
  } else {
    AdmissionError.Final(f"host admission for experimental/agent/{leaf} ended with status {if status == null { "unknown" } else { f"{status}" }} and no worker started.{tail}")
  }
}

## Whether STATUS says that admission refused, not how an admitted command ended.
export pure is_refusal(status: Int) -> Bool {
  status in [BUSY_EXIT, NEVER_FITS_EXIT, UNENFORCED_EXIT]
}

# A worker outlives the bridge call that starts it, so no handle holds it and its exit status is lost. The launcher says again, with a
# command that does nothing, why it refused. That it now admits one means that room has been freed since, which a retry can use.
proc asked_again(started: Worker, leaf: Str, directory: Path, hint: Str) -> Error {
  let argv = admitted(leaf, null, ["true"])
  let ran = process.capture(process.command_argv(argv[0], argv, cwd: directory, env: started.environment, env_clear: true, stdin: b"", timeout: time.millis(START_LIMIT_MS))) ?? { |failure|
    return refusal(null, leaf, "", hint: f"{failure.message} {hint}".trim())
  }
  return refusal(BUSY_EXIT, leaf, "the host was full and has since freed room", hint:) when ran.status.ok
  refusal(if ran.status.exited() { ran.status.exit_code() ?? null } else { null }, leaf, refusal_reason(ran.stderr.decode_lossy()), hint:)
}

proc left(pid: Int) -> Result[Bool, Error] {
  let deadline = time.monotonic()? + KILL_LIMIT_MS * 1000000
  while process_table.exists(pid) {
    return Ok(false) when time.monotonic()? >= deadline
    time.sleep(10ms)?
  }
  Ok(true)
}

proc await_start(pid: Int, started: Worker, leaf: Str, ready: Path, directory: Path, hint: Str) {
  let deadline = time.monotonic()? + START_LIMIT_MS * 1000000
  loop {
    let running = process_table.exists(pid)
    return ready.unlink() when ready.exists()
    return Err(asked_again(started, leaf, directory, hint)) when !running
    if time.monotonic()? >= deadline {
      let _ = process.kill_group(pid, signal: "KILL")
      return Err(StartError.Unproven(f"host admission for experimental/agent/{leaf} did not finish within {START_LIMIT_MS} ms, and process {pid} could not be stopped")) when !left(pid)?
      return Err(AdmissionError.Final(f"host admission for experimental/agent/{leaf} did not finish within {START_LIMIT_MS} ms; the worker was stopped.{if hint == "" { "" } else { f" {hint}" }}"))
    }
    time.sleep(10ms)
  }
}

## The argv that runs STARTED as a synchronous child of the caller, in its leaf when it has one, and creates READY when it starts.
export proc command(started: Worker, ready: Path) -> List[Str] {
  if let leaf = started.leaf { return admitted(leaf, ready, started.argv) }
  started.argv
}

## Starts a worker in DIRECTORY as the leader of its own session, and returns its PID once it runs, in its leaf when it has one. OUTPUT and
## ERRORS must not exist; without them the worker writes its own records. LOGS holds the marker of its start. HINT ends the message of a refusal.
export proc start(started: Worker, directory: Path, logs: Path, output: Path? = null, errors: Path? = null, hint = "") -> Result[Int, Error] {
  for each in [output, errors] {
    continue when each == null
    each.write_new("")
    each.chmod(0o600)
  }
  let ready = fp"{logs}/{started.leaf ?? "direct"}.admitted"
  let argv = if let leaf = started.leaf { admitted(leaf, ready, started.argv) } else { started.argv }
  let command = process.command_argv(argv[0], argv, cwd: directory, env: started.environment, env_clear: true, stdin: p"/dev/null",
                                     stdout: output ?? p"/dev/null", stderr: errors ?? p"/dev/null", stdout_append: true, stderr_append: true, new_session: true)
  let child = process.spawn(command)?
  if let leaf = started.leaf { await_start(child.pid, started, leaf, ready, directory, hint) }
  Ok(child.pid)
}

## The moment until which one operation's worker starts may wait for room.
export proc budget_deadline(window_ms = BUDGET_WINDOW_MS) -> Result[Int, Error] {
  Ok(time.monotonic()? + window_ms * 1000000)
}

## Whether to start again after FAILURE: only a busy host is asked again, after a pause, and only when that ends before DEADLINE.
export proc may_retry(failure: Error, deadline: Int, pause_ms = BUDGET_RETRY_MS) -> Result[Bool, Error] {
  return Ok(false) when !(failure is AdmissionError.Busy) or time.monotonic()? + pause_ms * 1000000 >= deadline
  time.sleep(time.millis(pause_ms))
  Ok(true)
}

## Removes the leaf of a worker that has ended, so its memory no longer counts against the tree. The kernel refuses while a process of the
## worker is still leaving; after WAIT_MS the leaf stays, and the launcher removes it later.
export proc release_leaf(leaf: Str, wait_ms = LEAF_EXIT_MS) -> Result[Unit, Error] {
  let location = fp"{setting("USR_ADMISSION_TREE", DEFAULT_TREE)}/agent/{leaf}"
  let deadline = time.monotonic()? + wait_ms * 1000000
  while location.exists() {
    match location.remove_dir() {
      Ok(_) => return
      Err(_) => return when time.monotonic()? >= deadline
    }
    time.sleep(50ms)
  }
  Ok()
}
