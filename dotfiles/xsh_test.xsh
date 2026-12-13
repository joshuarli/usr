##! Shared helpers for the XSH tests of the dotfiles scripts.

## Raised when a test expectation does not hold.
export error TestError = Failed

## Exit code (the negated signal number after a death by signal), standard output and standard error of one process.
export type Run = {code: Int, out: Str, err: Str}

## Fails with detail unless condition holds.
export proc expect(condition: Bool, detail: Str) -> Result[Unit, Error] {
  return Err(TestError.Failed(detail)) when !condition
  Ok()
}

## Fails unless both strings are equal.
export proc same(label: Str, got: Str, want: Str) -> Result[Unit, Error] {
  expect(got == want, f"{label}: expected {json.encode(want)?}, got {json.encode(got)?}")
}

## Fails unless both integers are equal.
export proc same_int(label: Str, got: Int, want: Int) -> Result[Unit, Error] {
  expect(got == want, f"{label}: expected {want}, got {got}")
}

## Fails unless text contains needle.
export proc has(label: Str, text: Str, needle: Str) -> Result[Unit, Error] {
  expect(needle in text, f"{label}: expected {json.encode(needle)?} in {json.encode(text)?}")
}

## Fails when text contains needle.
export proc lacks(label: Str, text: Str, needle: Str) -> Result[Unit, Error] {
  expect(needle not in text, f"{label}: unexpected {json.encode(needle)?} in {json.encode(text)?}")
}

## Builds a one-entry map from a computed key.
export pure single(key: Str, value: Str) -> Map[Str] {
  var table: Map[Str] = {}
  table[key] = value
  table
}

pure overlay_bytes(overlay: Map[Str]) -> Map[Bytes] {
  {key: bytes.from_text(value) for {key, value} in overlay}
}

pure unset_arguments(names: List[Str]) -> List[Str] {
  [word for name in names for word in ["-u", name]]
}

## Runs argv in dir with overlay added to the environment and the names in drop removed, feeding input on standard input.
export proc exec(argv: List[Str], dir: Path, overlay: Map[Str] = {}, drop: List[Str] = [], input: Str = "", limit: Duration = 60s) -> Result[Run, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let temp = scratch.host_path()?
  let out = fp"{temp}/stdout"
  let err = fp"{temp}/stderr"
  let words = if drop.len() == 0 { argv } else { ["/usr/bin/env"] + unset_arguments(drop) + argv }
  let status = process.run(process.command_argv(words[0], words, cwd: dir, env: overlay_bytes(overlay),
                                                 stdin: bytes.from_text(input), stdout: out, stderr: err, timeout: limit))?
  let code = if status.signaled() { 0 - status.signal_number()? } else { status.exit_code()? }
  Ok(Run(code: code, out: out.read_text()?, err: err.read_text()?))
}

## The outcome of one process and its process identifier.
export type Launched = {run: Run, pid: Int}

## Runs argv in dir feeding input on standard input like exec, and reports the process identifier it ran under.
export proc exec_launched(argv: List[Str], dir: Path, input: Str = "", limit: Duration = 60s) -> Result[Launched, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let temp = scratch.host_path()?
  let out = fp"{temp}/stdout"
  let err = fp"{temp}/stderr"
  let child = spawn process.command_argv(argv[0], argv, cwd: dir, stdin: bytes.from_text(input), stdout: out, stderr: err)?
  let status = reaped([child], limit)?
  let code = if status.signaled() { 0 - status.signal_number()? } else { status.exit_code()? }
  Ok(Launched(run: Run(code: code, out: out.read_text()?, err: err.read_text()?), pid: child.pid))
}

## Starts a quiet process whose command line ends in marker, ignoring the named signals, and returns once it runs.
export proc hold(marker: Str, ignored: List[Str] = []) -> Result[ProcessHandle, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let ready = fp"{scratch.host_path()?}/ready"
  let traps = if ignored.len() == 0 { "" } else { f"trap '' {ignored.join(separator: " ")}; " }
  let child = spawn process.command_argv("sh", ["sh", "-c", traps + "echo ready; exec sleep \"$1\"", "sh", marker],
                                          stdin: p"/dev/null", stdout: ready, stderr: p"/dev/null")?
  for _ in range(1000) {
    return Ok(child) when ready.exists()? and ready.read_text()? == "ready\n"
    time.sleep(10ms)?
  }
  Err(TestError.Failed(f"{marker} never became ready"))
}

## Waits up to limit for one of the handles to exit and returns its status.
export proc reaped(children: List[ProcessHandle], limit: Duration) -> Result[Status, Error] {
  let done = process.wait_timeout(children, limit)?
  guard let finished = done else { return Err(TestError.Failed("process did not exit")) }
  Ok(finished.status)
}

## Fails unless status shows a death by the signal.
export proc killed_by(label: Str, status: Status, signal: Int) -> Result[Unit, Error] {
  expect(status.signaled(), f"{label}: not signaled")?
  same_int(label, status.signal_number()?, signal)
}

## Fails unless the process is still running.
export proc running(label: Str, child: ProcessHandle) -> Result[Unit, Error] {
  let done = process.wait_timeout([child], 200ms)?
  expect(done == null, f"{label}: exited")
}

## Writes an executable file.
export proc write_exec(location: Path, text: Str) -> Result[Unit, Error] {
  location.write(text, mode: 0o755)?
  Ok()
}

## Sends the named signal to a process without waiting for it.
export proc send_signal(pid: Int, name: Str) -> Result[Unit, Error] {
  let status = process.run(process.command_argv("kill", ["kill", f"-{name}", f"{pid}"]))?
  same_int(f"kill -{name} {pid}", status.exit_code()?, 0)
}

## A child process reaped through unix.reap_child_events.
export type Reaped = {pid: Int, status: Status}

## Text read from a pseudo-terminal, and whether the terminal closed.
export type Tty = {text: Str, closed: Bool}

## Reads a pseudo-terminal master until seen appears in the output (any text when seen is empty), the terminal closes, or polls 50 ms waits pass.
export proc pty_read(master: Int, seen: Str, polls: Int, before: Str = "") -> Result[Tty, Error] {
  var text = before
  for _ in range(polls) {
    return Ok(Tty(text: text, closed: false)) when !seen.is_empty() and seen in text
    let events = unix.poll_fd(master, ["readable"], 50)?
    if "readable" in events {
      match unix.read_fd(master, 65536) {
        Ok(chunk) => {
          return Ok(Tty(text: text, closed: true)) when chunk.is_empty()
          text += chunk.utf8()?
        }
        Err(_) => { return Ok(Tty(text: text, closed: true)) }
      }
    } else if "hangup" in events {
      return Ok(Tty(text: text, closed: true))
    }
  }
  Ok(Tty(text: text, closed: false))
}

## Prints the outcome of one named case and says whether it passed.
export proc report(name: Str, outcome: Result[Unit, Error]) -> Bool {
  match outcome {
    Ok(_) => {
      print f"PASS {name}"
      true
    }
    Err(failure) => {
      eprint f"FAIL {name}: {failure.message}"
      false
    }
  }
}
