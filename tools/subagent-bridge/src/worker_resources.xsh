##! Asks the Stats resource collector about a running worker.

## What this session has not been told about the memory use of a worker's processes. It is empty
## when there is nothing to tell and when the host has no collector.
export proc news(pid: Int) -> Str {
  let hook = f"{e"HOME" ?? ""}/.local/bin/usr-hook"
  match try run.capture --text --timeout=2s $hook lane $pid {
    Ok(answer) => if answer.status.ok { answer.stdout.trim() } else { "" }
    Err(_) => ""
  }
}
