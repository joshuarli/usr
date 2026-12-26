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
## The standard output is captured when capturing, or else it is this process's own. The overlay adds to the environment.
export proc foreground(argv: List[Str], capturing: Bool, overlay: Map[Bytes]) -> Result[Finished, Error] {
  let scratch = fs.tempdir()?
  defer { let _ = try { scratch.close() } }
  var pipeline = Fifo(location: p"/dev/null", reader: -1, holder: -1)
  var plan = process.command_argv(argv[0], argv, env: overlay, same_group: true)
  if capturing {
    pipeline = open_fifo(scratch.host_path()?, "output")?
    plan = process.command_argv(argv[0], argv, env: overlay, stdout: pipeline.location, same_group: true)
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

## Write text to standard output exactly as given and flush it.
export proc raw_say(text: Str) {
  let _ = try {
    io.write_stdout(text)?
    io.flush_stdout()?
  }
}

## Write text to standard error exactly as given and flush it.
export proc raw_complain(text: Str) {
  let _ = try {
    io.write_stderr(text)?
    io.flush_stderr()?
  }
}

## Write a line to standard error and flush it.
export proc complain(text: Str) {
  let _ = try {
    io.write_stderr(text + "\n")?
    io.flush_stderr()?
  }
}

## The name of a signal number.
export pure signal_name(number: Int) -> Result[Str, Error] {
  for entry in process.signals() {
    if entry.number == number { return Ok(entry.name) }
  }
  fail f"unknown signal {number}"
}

## An empty environment overlay.
export pure no_overlay() -> Map[Bytes] {
  let empty: Map[Bytes] = {}
  empty
}

## What a path is, without following a final symbolic link: "file", "dir", "symlink", or "" when it is missing.
export proc entry_kind(location: Path) -> Str {
  match fs.stat(location, follow_symlinks: false) {
    Ok(entry) => entry.kind
    Err(_) => ""
  }
}

## Create a directory and its missing parents with mode 0700, refusing a symbolic link; an existing directory keeps its mode unless always.
export proc private_directory(directory: Path, always: Bool) -> Result[Unit, Error] {
  let kind = entry_kind(directory)
  if kind == "symlink" { fail f"refusing symlinked directory: {directory}" }
  if kind == "" {
    directory.mkdir(true)?
    directory.chmod(0o700)?
  } else if always {
    directory.chmod(0o700)?
  }
  Ok()
}

## The words of a prompt typed in the editor named by EDITOR, which may include arguments, or the given words joined.
export proc compose_prompt(words: List[Str]) -> Result[Str, Error] {
  if !words.is_empty() { return Ok(words.join(" ")) }
  let command = env.get("EDITOR") ?? ""
  let editor = process.argv_words(command) ?? { |failure| fail USAGE_TAG + "No closing quotation" }
  if editor.is_empty() { usage_fail("EDITOR is not set; set EDITOR to compose a prompt")? }
  let scratch = fs.tempdir()?
  defer { let _ = try { scratch.close() } }
  let prompt = fp"{scratch.host_path()?}/prompt.txt"
  prompt.touch()?
  prompt.chmod(0o600)?
  let finished = foreground(editor + [prompt.display()], false, no_overlay())?
  if finished.code != 0 or finished.signal != 0 { usage_fail("editor failed; no prompt was sent")? }
  let text = prompt.read_text() ?? { |failure| fail USAGE_TAG + failure.message }
  Ok(text)
}

## Create a private job log named prefix, the time and a random suffix under root/.work/logs, and keep .work/ out of the repository.
export proc log_path(root: Path, prefix: Str) -> Result[Path, Error] {
  let logs = fp"{root}/.work/logs"
  private_directory(fp"{root}/.work", false)?
  private_directory(logs, true)?
  let exclude = fp"{capture(["git", "rev-parse", "--path-format=absolute", "--git-path", "info/exclude"])?.trim()}"
  exclude.parent().mkdir(true)?
  let existing = if entry_kind(exclude) == "" { "" } else { exclude.read_text()? }
  if ".work/" not in existing.lines() {
    # Every worktree shares this file, and other jobs and tools add to it at the same time, so it is only ever appended to.
    exclude.touch(create: true)?
    let fd = unix.open_fd(exclude, write: true, flags: ["append"])?
    defer { let _ = unix.close_fd(fd) }
    unix.write_all_fd(fd, bytes.from_text((if existing != "" and !existing.ends_with("\n") { "\n" } else { "" }) + ".work/\n"))?
  }
  let stamp = time.format(time.now() * 1000000, "%Y%m%dT%H%M%S")?
  let sibling = fs.temp_sibling(fp"{logs}/{prefix}")?
  let suffix = sibling.name().split(".")[2]
  let log = fp"{logs}/{prefix}-{stamp}-{suffix}.jsonl"
  log.touch()?
  log.chmod(0o600)?
  Ok(log)
}

## The Git status and diff summary of root, as the final report prints it.
export proc git_changes(root: Path) -> Result[Str, Error] {
  let status = capture(["git", "-C", root.display(), "status", "--short"])?
  let stat = capture(["git", "-C", root.display(), "diff", "--stat"])?
  Ok(status + stat)
}

## Print changes without adding a line after its last one.
export proc say_block(text: Str) {
  if text == "" { return }
  say(text.byte_slice(0, length: text.byte_len() - (if text.ends_with("\n") { 1 } else { 0 })))
}

pure valid_width(rest: Bytes) -> Int {
  for width in [4, 3, 2, 1] {
    if width <= rest.len() {
      match rest.slice(0, length: width).utf8() {
        Ok(_) => { return width }
        Err(_) => {}
      }
    }
  }
  0
}

## Replace each byte that is not part of valid UTF-8 with the replacement character.
export pure lossy_text(data: Bytes) -> Str {
  match data.utf8() {
    Ok(text) => text
    Err(_) => {
      var out = ""
      var index = 0
      while index < data.len() {
        let rest = data.slice(index, length: 4)
        let size = valid_width(rest)
        if size == 0 {
          out = out + "�"
          index += 1
        } else {
          out = out + (rest.slice(0, length: size).utf8() ?? "")
          index += size
        }
      }
      out
    }
  }
}

## A descriptor, inherited by the next child, that holds the key and nothing else; the pipe has no name left and carries no file.
export proc key_descriptor(key: Str) -> Result[Int, Error] {
  let scratch = fs.tempdir()?
  defer { let _ = try { scratch.close() } }
  let location = fp"{scratch.host_path()?}/key"
  fs.mkfifo(location, 0o600)?
  let reader = unix.open_fd(location, nonblock: true)?
  let writer = unix.open_fd(location, write: true, nonblock: true) ?? { |failure|
    close_fd(reader)
    return Err(failure)
  }
  let written = try { write_all(writer, bytes.from_text(key))? }
  close_fd(writer)
  location.remove()?
  match written {
    Ok(_) => {}
    Err(failure) => {
      close_fd(reader)
      return Err(failure)
    }
  }
  let moved = try {
    let high = unix.duplicate_fd(reader, 100)?
    unix.dup_fd(high, high)?
    high
  }
  close_fd(reader)
  moved
}
