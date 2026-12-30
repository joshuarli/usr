##! Connects local lanes to the Stats resource collector. A host without one changes nothing.

## How often a waiting supervisor asks for warnings, in nanoseconds.
export const ASK_INTERVAL_NS = 2000000000

## Names this launcher as the root of the lane, so memory its processes use is charged to the run.
export proc register(harness: Str, run_dir: Path, cwd: Str) {
  let pid = process.current_pid()?
  let worktree = fp"{cwd}".name()
  let run_id = run_dir.name()
  let _ = try run.capture --text --timeout=2s stats register --pid $pid --agent $harness --run $run_id --worktree $worktree
}

## What this session has not been told about the memory use of a worker's processes. It is empty
## when there is nothing to tell and when the host has no collector.
export proc news(pid: Int) -> Str {
  let hook = f"{e"HOME" ?? ""}/.local/bin/usr-hook"
  match try run.capture --text --timeout=2s $hook lane $pid {
    Ok(answer) => if answer.status.ok { answer.stdout.trim() } else { "" }
    Err(_) => ""
  }
}
