##! Evaluation commands run in a process group of their own, stopped as a group on timeout or when they leave processes behind.

use value

const GRACE = 5s

## What went wrong with a command: kind is start, timeout, background or exit.
export type Problem = {kind: Str, message: Str, leaked: Bool, pgid: Int}

## A finished command: its exit code (negative for a signal), captured output and any problem found around it.
export type Ran = {exit: Int, stdout: Str, stderr: Str, problem: Problem?}

## Whether any process still belongs to the group; a group this user may not signal still exists.
export proc group_exists(pgid: Int) -> Bool {
  if pgid <= 0 { return false }
  match process.kill_group(pgid, "0") {
    Ok(_) => true
    Err(failure) => (failure.errno ?? 0) == 1
  }
}

## Kill what remains of the group and wait for it to go; true when it could not be stopped.
export proc stop_group(pgid: Int) -> Bool {
  if !group_exists(pgid) { return false }
  var leaked = false
  match process.kill_group(pgid, "KILL") {
    Ok(_) => {}
    Err(failure) => { if (failure.errno ?? 0) == 1 { leaked = true } }
  }
  let started = time.monotonic() ?? 0
  while group_exists(pgid) and ((time.monotonic() ?? 0) - started) < 5000000000 {
    time.sleep(50ms)
  }
  leaked or group_exists(pgid)
}

## Stop every process the caller started: terminate its group, then kill what survives the grace period.
export proc stop_children() -> Unit {
  let me = process.current_pid() ?? 0
  let listed = run.capture --text pgrep -P $me
  var groups: List[Int] = []
  for line in listed.stdout.lines() {
    let pid = line.trim().parse_int() ?? 0
    if pid > 0 { groups = groups + [pid] }
  }
  for pgid in groups {
    let _ = process.kill_group(pgid, "TERM")
  }
  let started = time.monotonic() ?? 0
  while !([pgid for pgid in groups if group_exists(pgid)].is_empty()) and ((time.monotonic() ?? 0) - started) < 1000000000 {
    time.sleep(50ms)
  }
  for pgid in groups {
    if group_exists(pgid) {
      let _ = process.kill_group(pgid, "KILL")
    }
  }
}

## Report the interruption, stop the evaluation processes, and die by the signal itself so the caller sees it.
export proc die_by(signal: Str) -> Unit {
  let _ = io.write_stderr("experiment: interrupted; durable state is retained\n")
  stop_children()
  let replaced = unix.exec(process.command_argv("sh", ["sh", "-c", f"kill -s {signal} $$"]))
  match replaced {
    Ok(_) => {}
    Err(_) => {}
  }
}

proc text_of(file: Path) -> Str {
  match file.read_bytes() {
    Ok(data) => data.utf8() ?? ""
    Err(_) => ""
  }
}

proc timed_out(label: Str, leaked: Bool, pgid: Int) -> Problem {
  Problem(kind: "timeout", message: label + " timed out", leaked: leaked, pgid: if leaked { pgid } else { 0 })
}

proc exit_code(status: Status) -> Int {
  match status.exit_code() {
    Ok(code) => code
    Err(_) => -(status.signal_number() ?? 0)
  }
}

## Run a command in its own session, capture its output, and stop its whole group on timeout or leftovers.
export proc run_owned(command: List[Str], cwd: Path, variables: Map[Str], timeout: Float, label: Str, scratch: Path) -> Result[Ran, Error] {
  scratch.parent().mkdir(true)?
  let out_file = fp"{scratch}.out"
  let err_file = fp"{scratch}.err"
  var overlay: Map[Bytes] = {}
  for {key: name, value: item} in variables { overlay = overlay.set(name, bytes.from_text(item)) }
  let plan = process.command_argv(command[0], command, cwd: cwd, env: overlay, stdout: out_file, stderr: err_file, new_session: true)
  let launched = spawn plan
  let handle = match launched {
    Ok(found) => found
    Err(error) => { return Ok(Ran(exit: 0, stdout: "", stderr: "", problem: Problem(kind: "start", message: error.message, leaked: false, pgid: 0))) }
  }
  let pgid = handle.pid
  let budget = (timeout * 1000000000.0).round()?
  let began = time.monotonic()?
  var expired = false
  while !expired {
    if let child = process.wait_timeout([handle], 100ms)? {
      let found = Ran(exit: exit_code(child.status), stdout: text_of(out_file), stderr: text_of(err_file), problem: null)
      let _ = out_file.remove()
      let _ = err_file.remove()
      if group_exists(pgid) {
        let leaked = stop_group(pgid)
        return Ok(Ran(exit: found.exit, stdout: found.stdout, stderr: found.stderr,
                      problem: Problem(kind: "background", message: label + " left background processes; terminated them", leaked: leaked,
                                       pgid: if leaked { pgid } else { 0 })))
      }
      return Ok(found)
    }
    expired = (time.monotonic()? - began) >= budget
  }
  let _ = handle.cancel(signal: "TERM", kill_after: GRACE)
  let leaked = stop_group(pgid)
  let ran = Ran(exit: 0, stdout: text_of(out_file), stderr: text_of(err_file), problem: timed_out(label, leaked, pgid))
  let _ = out_file.remove()
  let _ = err_file.remove()
  Ok(ran)
}
