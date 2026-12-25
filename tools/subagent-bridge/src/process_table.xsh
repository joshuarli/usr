##! Whether the processes named in session records still run, and what they are running.

## The oldest live descendant of a worker process; while it runs the worker is not stalled.
export type Activity = {pid: Int, command: Str, running_ms: Int}
## A recorded worker process.
export type Run = {pid: Int, output: Str, errors: Str, started_at: Str, proc_start: Str?}
## A live process.
export type Row = {pid: Int, parent: Int, running_ms: Int, command: Str}

const COMMAND_LIMIT = 160
# The run's process only waits for the worker, its child; `codex.ts` writes the first text into its command and `fx.ts` starts the others.
const WAITING_COMMANDS = ["subagent-bridge exit recorder", "/process-supervisor.ts ", "/fx-acp-supervisor.ts "]
# The bridge's own tool servers run as long as the worker does and so are no sign of work.
const TOOL_SERVERS = ["/codex-scout.ts", "/fx-children-mcp.ts "]
const NOT_PERMITTED = 1
const NO_SUCH_PROCESS = 3
const CONTROL = rx"[\x00-\x1F\x7F-\x9F]"

## Every process except those that have exited and wait to be reaped; empty when the host does not say.
export proc rows() -> List[Row] {
  let listed = process.list() ?? { |_| return [] }
  [Row(pid: entry.pid, parent: entry.parent_pid, running_ms: entry.runtime_seconds * 1000, command: entry.argv)
   for entry in listed if !entry.status.starts_with("Z")]
}

pure one_of(row: Row, commands: List[Str]) -> Bool {
  commands |> any { |text| text in row.command }
}

pure children_of(all: List[Row], parents: List[Int]) -> List[Row] {
  [row for row in all if row.parent in parents and !one_of(row, TOOL_SERVERS)]
}

## The oldest live descendant of a worker, whose parent is the run's process when that only waits for the worker.
export pure activity(all: List[Row], root: Int?) -> Activity? {
  return null when root == null or root <= 0
  var best: Row? = null
  var pending = children_of(all, [root])
  if all |> any { |row| row.pid == root and one_of(row, WAITING_COMMANDS) } {
    pending = children_of(all, [worker.pid for worker in pending])
  }
  var seen: List[Int] = []
  while pending != [] {
    let row = pending[-1]
    pending = pending[..-1]
    continue when row.pid in seen
    seen += [row.pid]
    best = if best == null or row.running_ms > best.running_ms { row } else { best }
    pending += children_of(all, [row.pid])
  }
  return null when best == null
  Activity(pid: best.pid, command: CONTROL.replace(best.command, with: " ").trim()[..COMMAND_LIMIT], running_ms: best.running_ms)
}

## Whether a process exists, whoever owns it.
export proc exists(pid: Int) -> Bool {
  match process.kill(pid, signal: "0") {
    Ok(_) => true
    Err(failure) => failure.errno == NOT_PERMITTED
  }
}

## The kernel's start time of a process in the form session records hold, or null when it cannot be read.
export proc start_time(pid: Int) -> Str? {
  if p"/proc/self/stat".exists() ?? false {
    let stat = fp"/proc/{pid}/stat".read_bytes() ?? { |_| return null }
    let fields = stat.decode_lossy().split(")")[-1].fields()
    return if fields.len() > 19 { fields[19] } else { null }
  }
  let started = (try run.text --timeout=1s ps -o lstart= -p $pid) ?? ""
  if started.trim() == "" { null } else { started.trim() }
}

## Whether a PID can still name the process whose start time was recorded.
export proc may_match(pid: Int, recorded: Str) -> Bool {
  let current = start_time(pid)
  current == null or current == recorded
}

## Whether a recorded worker or its process group can still be running; an unreadable identity counts as running.
export proc alive(ran: Run) -> Bool {
  if !exists(ran.pid) {
    return match process.kill_group(ran.pid, signal: "0") {
      Ok(_) => true
      Err(failure) => failure.errno != NO_SUCH_PROCESS
    }
  }
  let recorded = ran.proc_start ?? ""
  recorded == "" or may_match(ran.pid, recorded)
}
