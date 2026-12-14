##! Process, signal and private-file helpers shared by the Codex API job launchers.

const STOP_SIGNALS = ["INT", "TERM", "HUP", "QUIT"]
## The prefix of the error message that reports an interrupting signal.
export const INTERRUPT_TAG = "interrupted-by-signal:"
## The prefix of the error message that reports an invalid command line.
export const USAGE_TAG = "usage-error:"
const POLL_MS = 200
const STOP_GRACE_MS = 5000
const SAFE_WORD = rx"^[A-Za-z0-9_@%+=:,./-]+$"

## The environment names a launcher must not pass on to the API client.
export const API_ENVIRONMENT = ["CODEX_API_KEY", "CODEX_ACCESS_TOKEN", "OPENAI_API_KEY", "OPENAI_BASE_URL", "OPENAI_IDENTITY_TOKEN_FILE",
                                "OPENAI_IDENTITY_TOKEN_SOURCE", "OPENAI_FEDERATION_RULE_ID", "OPENAI_SPIFFE_AUDIENCE", "OPENAI_SPIFFE_ID",
                                "OPENAI_WORKLOAD_IDENTITY_CONTEXT"]

## How a process ended: its exit code, or the signal that killed it (code is 0 then).
export type Exit = {code: Int, signal: Int}
## A finished foreground process and what it wrote to its standard output.
export type Finished = {code: Int, signal: Int, output: Bytes}
## A named pipe with its nonblocking read end and a write end held until the child has its own.
export type Fifo = {location: Path, reader: Int, holder: Int}

## Fail with a message that the launcher reports as an invalid command line.
export pure usage_fail(message: Str) -> Result[Unit, Error] {
  fail USAGE_TAG + message
}

## The message of a usage error, or null for any other error.
export pure usage_message(error: Error) -> Str? {
  if error.message.starts_with(USAGE_TAG) { error.message.byte_slice(USAGE_TAG.byte_len()) } else { null }
}

## The signal name that interrupted the launcher, or null for any other error.
export pure interrupted_by(error: Error) -> Str? {
  if error.message.starts_with(INTERRUPT_TAG) { error.message.byte_slice(INTERRUPT_TAG.byte_len()) } else { null }
}

## Start catching the stop signals; check_signals reports the first one.
export proc watch_signals() -> Result[Unit, Error] {
  unix.signal_setup(STOP_SIGNALS)
}

## Fail with the interrupting signal's name once one has arrived; a second signal then ends the launcher at once.
export proc check_signals() -> Result[Unit, Error] {
  let names = unix.take_signals()?
  if names.is_empty() { return Ok() }
  let _ = try { process.set_signal_action(names[0], "default") }
  fail INTERRUPT_TAG + names[0]
}

## End this process by the signal that interrupted it, so the caller sees a signal death.
export proc die_by(name: Str) -> Result[Unit, Error] {
  process.set_signal_action(name, "default")?
  process.kill(process.current_pid()?, name)?
  time.sleep(5s)?
  Ok()
}

## A word that a POSIX shell reads back as exactly the text.
export pure shell_quote(text: Str) -> Str {
  if SAFE_WORD.matches(text) { text } else { "'" + text.replace("'", with: "'\"'\"'") + "'" }
}

## Words that a POSIX shell reads back as exactly the argument list.
export pure shell_join(words: List[Str]) -> Str {
  [shell_quote(word) for word in words].join(" ")
}

## argv run with the named variables removed from its environment.
export pure without_environment(argv: List[Str], names: List[Str]) -> List[Str] {
  var words = ["/usr/bin/env"]
  for name in names { words = words + ["-u", name] }
  words + argv
}

## Two digits, as a clock shows them.
export pure two_digits(value: Int) -> Str {
  if value < 10 { f"0{value}" } else { f"{value}" }
}

## Run argv with no input and return its standard output; a nonzero exit fails.
export proc capture(argv: List[Str]) -> Result[Str, Error] {
  let scratch = fs.tempdir()?
  defer { let _ = try { scratch.close() } }
  let output = fp"{scratch.host_path()?}/output"
  let status = process.run(process.command_argv(argv[0], argv, stdin: p"/dev/null", stdout: output, stderr: p"/dev/null"))?
  check_signals()?
  if !status.ok {
    if status.signaled() { fail f"{shell_join(argv)} failed (exit -{status.signal_number() ?? 0})" }
    let code = status.exit_code() ?? -1
    if code < 0 { fail f"{shell_join(argv)} could not be started" }
    fail f"{shell_join(argv)} failed (exit {code})"
  }
  output.read_text()
}

## Create a named pipe in directory and open both of its ends; the holder keeps the pipe open until the child has its own writer.
export proc open_fifo(directory: Path, name: Str) -> Result[Fifo, Error] {
  let location = fp"{directory}/{name}"
  fs.mkfifo(location, 0o600)?
  let reader = unix.open_fd(location, nonblock: true)?
  let holder = unix.open_fd(location, write: true, nonblock: true) ?? { |failure|
    let _ = unix.close_fd(reader)
    return Err(failure)
  }
  Ok(Fifo(location: location, reader: reader, holder: holder))
}

## Close the descriptor of a pipe; ignore one already closed.
export proc close_fd(descriptor: Int) {
  let _ = try { unix.close_fd(descriptor) }
}

## Read what a descriptor has within wait_ms: null while nothing arrived, empty bytes at end of file.
export proc read_ready(reader: Int, wait_ms: Int) -> Result[Bytes?, Error] {
  let ready = unix.poll_fds([{fd: reader, events: ["readable"]}], timeout: time.millis(wait_ms))?
  if ready.is_empty() { return Ok(null) }
  let chunk = unix.read_fd(reader, 65536)?
  Ok(chunk)
}

## Write all of data to a descriptor.
export proc write_all(descriptor: Int, data: Bytes) -> Result[Unit, Error] {
  var rest = data
  while !rest.is_empty() {
    let count = unix.write_fd(descriptor, rest)?
    rest = rest.slice(count)
  }
  Ok()
}

## Stop a child that leads its own process group and any descendants: TERM, a grace period, then KILL.
export proc stop_group(child: ProcessHandle) {
  let _ = try { process.kill_group(child.pid, "TERM") }
  let _ = try { process.wait_timeout([child], time.millis(STOP_GRACE_MS)) }
  let _ = try { process.kill_group(child.pid, "KILL") }
  let _ = try { process.wait_timeout([child], time.millis(STOP_GRACE_MS)) }
}

## Stop a child that shares this process group: TERM, a grace period, then KILL.
export proc stop_process(child: ProcessHandle) {
  let _ = try { process.kill(child.pid, "TERM") }
  let _ = try { process.wait_timeout([child], time.millis(STOP_GRACE_MS)) }
  let _ = try { process.kill(child.pid, "KILL") }
  let _ = try { process.wait_timeout([child], time.millis(STOP_GRACE_MS)) }
}

## Wait for a child to end, checking for stop signals between short waits.
export proc wait_exit(child: ProcessHandle) -> Result[Exit, Error] {
  loop {
    check_signals()?
    if let done = process.wait_timeout([child], time.millis(POLL_MS))? {
      if done.status.signaled() { return Ok(Exit(code: 0, signal: done.status.signal_number()?)) }
      return Ok(Exit(code: done.status.exit_code()?, signal: 0))
    }
  }
}

proc pump(child: ProcessHandle, reader: Int, capturing: Bool) -> Result[Finished, Error] {
  var chunks: List[Bytes] = []
  var finished = !capturing
  while !finished {
    check_signals()?
    if let chunk = read_ready(reader, POLL_MS)? {
      if chunk.is_empty() { finished = true } else { chunks = chunks + [chunk] }
    }
  }
  let ended = wait_exit(child)?
  Ok(Finished(code: ended.code, signal: ended.signal, output: bytes.concat(chunks)))
}

## Run argv in this process group, so it keeps the controlling terminal, with this process's input and errors.
## The standard output is captured when capturing, or else it is this process's own.
export proc foreground(argv: List[Str], capturing: Bool) -> Result[Finished, Error] {
  let scratch = fs.tempdir()?
  defer { let _ = try { scratch.close() } }
  var pipeline = Fifo(location: p"/dev/null", reader: -1, holder: -1)
  var plan = process.command_argv(argv[0], argv, same_group: true)
  if capturing {
    pipeline = open_fifo(scratch.host_path()?, "output")?
    plan = process.command_argv(argv[0], argv, stdout: pipeline.location, same_group: true)
  }
  defer { close_fd(pipeline.reader) }
  let started = spawn plan
  close_fd(pipeline.holder)
  let child = started ?? { |failure| return Err(failure) }
  let outcome = pump(child, pipeline.reader, capturing)
  let result = outcome ?? { |failure|
    stop_process(child)
    return Err(failure)
  }
  Ok(result)
}

## The complete lines read so far and the unfinished line after them.
export type Lines = {ready: List[Bytes], partial: Bytes}

## No lines yet.
export pure no_lines() -> Lines {
  Lines(ready: [], partial: bytes.from_text(""))
}

## Add a chunk of output to the lines read so far.
export pure feed(state: Lines, chunk: Bytes) -> Lines {
  let joined = bytes.concat([state.partial, chunk])
  if joined.is_empty() { return Lines(ready: state.ready, partial: joined) }
  let all = joined.lines()
  if (joined.byte_at(joined.len() - 1) ?? 0) == 10 { return Lines(ready: state.ready + all, partial: bytes.from_text("")) }
  Lines(ready: state.ready + all[0..all.len() - 1], partial: all[all.len() - 1])
}

## Write a line to standard output and flush it, so a reader of a file or pipe sees it at once.
export proc say(text: Str) {
  let _ = try {
    io.write_stdout(text + "\n")?
    io.flush_stdout()?
  }
}

## Write a line to standard error and flush it.
export proc complain(text: Str) {
  let _ = try {
    io.write_stderr(text + "\n")?
    io.flush_stderr()?
  }
}
