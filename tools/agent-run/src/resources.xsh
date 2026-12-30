##! Connects lanes to the Stats resource collector of the host they run on. A host without one changes nothing.

## How often a waiting supervisor asks for warnings, in nanoseconds.
export const ASK_INTERVAL_NS = 2000000000

## Names this launcher as the root of the lane, so memory its processes use is charged to the run.
export proc register(harness: Str, run_dir: Path, cwd: Str) {
  let pid = process.current_pid()?
  let worktree = fp"{cwd}".name()
  let run_id = run_dir.name()
  let _ = try run.capture --text --timeout=2s stats register --pid $pid --agent $harness --run $run_id --worktree $worktree
}

## The sh lines with which a lane script records its own pid in the file `pid_file` and registers itself.
## The arguments are quoted for sh. Registration waits for a process scan, so the lane does not wait for it.
export pure register_script(pid_file: Str, harness: Str, run_id: Str, worktree: Str) -> Str {
  "printf '%s\\n' \"$$\" > " + pid_file + "\n" +
  "command -v stats >/dev/null 2>&1 && stats register --pid \"$$\" --agent " + harness + " --run " + run_id + " --worktree " + worktree + " >/dev/null 2>&1 </dev/null &"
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
