##! Connects lanes to the Stats resource collector of the host they run on. A host without one changes nothing.

## How often a waiting supervisor asks for warnings, in nanoseconds.
export const ASK_INTERVAL_NS = 2000000000

## Keep the existing registration on older collectors that reject workload fields.
export proc begin(harness: Str, events: Path, cwd: Path, timeout: Int?) -> List[Str] {
  let pid = process.current_pid()?
  let root = ["register", "--pid", f"{pid}", "--agent", harness, "--run", events.parent().name(), "--worktree", cwd.name()]
  let args = if let seconds = timeout { root + ["--timeout-seconds", f"{seconds}"] } else { root }
  match try run.capture --text --timeout=2s stats @args --state running --output-bytes 0 {
    Ok(answer) => if answer.status.ok { return args }
    Err(_) => return []
  }
  let _ = try run.capture --text --timeout=2s stats @root
  []
}

## Report counts only. An unchanged output file does not establish a stall.
export proc report(args: List[Str], events: Path, state: Str, previous: Int) -> Int {
  if args.len() == 0 { return previous }
  let size = match fs.stat(events, follow_symlinks: false) {
    Ok(info) => info.size
    Err(_) => previous
  }
  if state == "running" and size <= previous { return previous }
  let count = if size > previous { size } else { previous }
  let _ = try run.capture --text --timeout=2s stats @args --state $state --output-bytes $count
  count
}

## The sh lines with which a lane script records its own pid in the file `pid_file` and registers itself.
## The arguments are quoted for sh. Registration waits for a process scan, so the lane does not wait for it.
export pure register_script(pid_file: Str, harness: Str, run_id: Str, worktree: Str, timeout: Int?) -> Str {
  let deadline = if let seconds = timeout { f" --timeout-seconds {seconds}" } else { "" }
  "printf '%s\\n' \"$$\" > " + pid_file + "\n" +
  "stats_lane() { stats register --pid \"$$\" --agent " + harness + " --run " + run_id + " --worktree " + worktree + " \"$@\"; }\n" +
  "stats_state() { stats_lane" + deadline + " --state \"$1\" --output-bytes \"$2\"; }\n" +
  r"""stats_start=
if command -v stats >/dev/null 2>&1; then
  (stats_state running 0 || { stats_lane; exit 1; }) >/dev/null 2>&1 </dev/null &
  stats_start=$!
fi"""
}

## Order completion after registration even for a command that exits immediately.
export pure complete_script(events: Str) -> Str {
  "stats_events=" + events + "\n" +
  r"""if [ -n "$stats_start" ] && wait "$stats_start"; then
  bytes=0
  if [ -f "$stats_events" ]; then bytes=$(wc -c < "$stats_events") || bytes=0; fi
  stats_state completed "${bytes##* }" >/dev/null 2>&1 </dev/null || :
fi"""
}

## The sh that prints the active warnings about the lane whose pid is in `pid_file` (quoted for sh).
export pure warnings_script(path: Str, pid_file: Str) -> Str {
  "PATH=" + path + "; export PATH; [ -f " + pid_file + " ] && command -v stats >/dev/null 2>&1 && exec stats warnings --json --pid \"$(cat " + pid_file + ")\""
}

proc untold(words: List[Str], input: Path) -> Str {
  let hook = f"{e"HOME" ?? ""}/.local/bin/usr-hook"
  match try run.capture --text --timeout=2s $hook lane @words < $input {
    Ok(answer) => if answer.status.ok { answer.stdout.trim() } else { "" }
    Err(_) => ""
  }
}

## What this session has not been told about the memory use of a worker's processes. It is empty
## when there is nothing to tell and when the host has no collector.
export proc news(pid: Int) -> Str {
  untold([f"{pid}"], p"/dev/null")
}

## The same for the warnings that another host printed into `printed`.
export proc news_from(host: Str, printed: Path) -> Str {
  untold(["--from", host], printed)
}

## Sample event file size on unbounded runs. Timed plans retain process.run's timeout handling.
export proc run_reporting(plan: Command, args: List[Str], events: Path) -> Result[Status, ProcessError] {
  let child = spawn plan ?
  var reported = 0
  while true {
    if let finished = process.wait_timeout([child], 10s)? {
      return Ok(finished.status)
    }
    reported = report(args, events, "running", reported)
  }
}
