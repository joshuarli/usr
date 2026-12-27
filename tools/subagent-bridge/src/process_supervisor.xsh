##! Supervises one FX CLI worker, bounding its output, recording its receipt and stopping its process.

use fx_supervision as fx
use json_record as records

const MAX_BYTES = 1048576
const RECEIPT_TAIL = 4096
const POLL_MAX_MS = 50
const ESCALATION_MS = 2000
const EXHAUSTION_INTERVAL_MS = 2000

type Job = {
  nonce: Str, executable: Str, args: List[Str], cwd: Str, env_base: Any, env_files: Any,
  wall_ms: Int, output: Str, errors: Str, exhaustion: fx.ExhaustionWatch?
}
type Watch = {fd: Int, events: List[Str]}

var reason = "exit"
var stdout_bytes: Bytes = b""
var stderr_bytes: Bytes = b""
var quota_resets_at: Str? = null
var escalation_ns: Int? = null
var scratch_dir: Path? = null
var supervisor_pid = 0
var nonce_text = ""
var output_path = ""
var wait_ms = 0

proc parse_job(text: Str) -> Result[Job, Error] {
  let document = json.decode(text)?
  let job = document.require(Map[Any])?
  let args_raw = records.field(job, "args").require(List[Any])?
  var argv: List[Str] = []
  for item in args_raw { argv += [item.require(Str)?] }
  var exhaustion: fx.ExhaustionWatch? = null
  let raw_exhaustion = records.field(job, "exhaustion")
  if raw_exhaustion != null {
    let watch = raw_exhaustion.require(Map[Any])?
    exhaustion = fx.ExhaustionWatch(dir: records.field(watch, "dir").require(Str)?,
                                    retry_after_seconds: records.field(watch, "retry_after_seconds").require(Int)?)
  }
  Ok(Job(nonce: records.field(job, "nonce").require(Str)?,
         executable: records.field(job, "executable").require(Str)?,
         args: argv, cwd: records.field(job, "cwd").require(Str)?,
         env_base: records.field(job, "env"), env_files: records.field(job, "env_files"),
         wall_ms: records.field(job, "wallMs").require(Int)?,
         output: records.field(job, "output").require(Str)?,
         errors: records.field(job, "errors").require(Str)?, exhaustion:))
}

proc opt_int(value: Int?) -> Str {
  if value == null { "null" } else { f"{value ?? 0}" }
}

proc signal_text(number: Int) -> Str {
  for entry in process.signals() {
    if entry.number == number { return "SIG" + entry.name }
  }
  f"signal {number}"
}

proc receipt_text(full: Bool, child_pid: Int?, code: Int?, signal: Str?, resets_at: Str?) -> Result[Str, Error] {
  var parts: List[Str] = [
    "\"schema\":1",
    "\"nonce\":" + json.encode(nonce_text)?,
    "\"supervisor_pid\":" + f"{supervisor_pid}",
    "\"child_pid\":" + opt_int(child_pid),
    "\"code\":" + opt_int(code),
    "\"signal\":" + fx.quoted(signal)?,
    "\"reason\":" + json.encode(reason)?,
  ]
  if full { parts += ["\"quota_resets_at\":" + fx.quoted(resets_at)?] }
  parts += ["\"stdout\":" + json.encode(stdout_bytes.decode_lossy())?,
            "\"stderr\":" + json.encode(stderr_bytes.decode_lossy())?]
  Ok("{" + parts.join(",") + "}")
}

proc emit(full: Bool, child_pid: Int?, code: Int?, signal: Str?, resets_at: Str?) -> Result[Unit, Error] {
  let text = receipt_text(full, child_pid, code, signal, resets_at)?
  fx.write_receipt(output_path, text)
}

proc stop_for(why: Str, child: ProcessHandle) {
  if reason != "exit" { return }
  reason = why
  let _ = process.kill(child.pid, "TERM")
  escalation_ns = (time.monotonic() ?? 0) + ESCALATION_MS * 1000000
}

proc remove_scratch() {
  let location = scratch_dir
  if location != null { let _ = location.remove() }
}

proc main() -> Result[Unit, Error] {
  if args.is_empty() { fail "missing FX supervisor job file" }
  let job = parse_job(fp"{args[0]}".read_text()?)?
  nonce_text = job.nonce
  output_path = job.output
  let source = module.path() ?? p"process_supervisor.xsh"
  let root = fx.source_root(source)
  supervisor_pid = process.current_pid()?
  match fx.assert_enabled(root) {
    Ok(_) => ()
    Err(failure) => {
      reason = "spawn"
      stdout_bytes = b""
      stderr_bytes = bytes.from_text("Error: " + failure.message)
      let _ = emit(false, null, null, null, null)?
      exit 1
    }
  }
  let errors_path = fp"{job.errors}"
  let error_file = match fs.open_file(errors_path, writable: true, create: true, exclusive: true) {
    Ok(file) => file
    Err(failure) => { fail failure.message }
  }
  errdefer { let _ = error_file.close() }
  let _ = errors_path.chmod(0o600)
  let child_env = match fx.secret_environment(job.env_base, job.env_files) {
    Ok(environment) => environment
    Err(failure) => {
      let _ = error_file.close()
      reason = "spawn"
      stderr_bytes = bytes.from_text("Error: " + failure.message)
      let _ = emit(false, null, null, null, null)?
      exit 1
    }
  }
  let scratch = fs.tempdir()?
  defer { let _ = scratch.close() }
  let directory = scratch.host_path()?
  scratch_dir = directory
  let out_fifo = fx.open_fifo(directory, "out")?
  defer { fx.close_fd(out_fifo.reader) }
  let err_fifo = fx.open_fifo(directory, "err")?
  defer { fx.close_fd(err_fifo.reader) }
  let child_argv: List[Str] = [job.executable, @job.args]
  let plan = process.command_argv(job.executable, child_argv, cwd: fp"{job.cwd}", env: child_env, env_clear: true,
                                 stdin: p"/dev/null", stdout: out_fifo.location, stderr: err_fifo.location, same_group: true)
  match spawn plan {
    Err(failure) => {
      fx.close_fd(out_fifo.holder)
      fx.close_fd(err_fifo.holder)
      reason = "spawn"
      stdout_bytes = b""
      stderr_bytes = bytes.from_text(records.head(fx.spawn_error_message(job.executable, failure), RECEIPT_TAIL))
      let _ = error_file.close()
      emit(true, null, fx.spawn_error_code(failure), null, null)?
      return Ok()
    }
    Ok(child) => {
      fx.close_fd(out_fifo.holder)
      fx.close_fd(err_fifo.holder)
      let started_ns = time.monotonic()?
      let deadline_ns = started_ns + job.wall_ms * 1000000
      var watcher: fx.Watcher? = null
      var next_quota_ns = started_ns + EXHAUSTION_INTERVAL_MS * 1000000
      if let watch = job.exhaustion {
        watcher = fx.exhaustion_watcher(watch)?
      }
      match unix.signal_setup(["INT", "TERM", "HUP", "QUIT"]) {
        Ok(_) => ()
        Err(failure) => { fail failure.message }
      }
      let native_text = "{\"nonce\":" + json.encode(job.nonce)? + ",\"supervisor_pid\":" + f"{supervisor_pid}" +
        ",\"child_pid\":" + f"{child.pid}" + "}"
      match (fp"{job.output}.native.json").write(native_text, mode: 0o600) {
        Ok(_) => ()
        Err(_) => stop_for("supervision", child)
      }
      var stdout_eof = false
      var stderr_eof = false
      var child_exited = false
      var child_code: Int? = null
      var child_signal: Str? = null
      var error_offset = 0
      var child_handle: ProcessHandle? = child
      while !(child_exited and stdout_eof and stderr_eof) {
        let now = time.monotonic()?
        let expiry = escalation_ns
        if expiry != null and now >= (expiry ?? 0) {
          remove_scratch()
          escalation_ns = null
          match process.kill_group(supervisor_pid, "KILL") {
            Ok(_) => ()
            Err(failure) => { fail failure.message }
          }
        }
        if reason == "exit" and now >= deadline_ns { stop_for("deadline", child) }
        if watcher != null and now >= next_quota_ns {
          next_quota_ns = now + EXHAUSTION_INTERVAL_MS * 1000000
          let watched = watcher
          let scanned = fx.exhaustion_hit(watched)?
          watcher = scanned.watcher
          if scanned.spent != null and reason == "exit" {
            let spent = scanned.spent
            quota_resets_at = spent.resets_at
            stop_for("exhausted", child)
          }
        }
        let signals = unix.take_signals()?
        if !signals.is_empty() { stop_for("cancelled", child) }
        var watches: List[Watch] = []
        if !stdout_eof { watches += [Watch(fd: out_fifo.reader, events: ["readable"])] }
        if !stderr_eof { watches += [Watch(fd: err_fifo.reader, events: ["readable"])] }
        let remaining = deadline_ns - now
        let timeout_ms = if remaining <= 0 { 1 } else if remaining < POLL_MAX_MS * 1000000 { (remaining + 999999) / 1000000 } else { POLL_MAX_MS }
        let ready = if watches.is_empty() {
          let _ = time.sleep(time.millis(timeout_ms))
          []
        } else {
          unix.poll_fds(watches, timeout: time.millis(timeout_ms))?
        }
        let arrived = unix.take_signals()?
        if !arrived.is_empty() { stop_for("cancelled", child) }
        for entry in ready {
          if entry.fd == out_fifo.reader and !stdout_eof {
            let chunk = fx.read_chunk(out_fifo.reader)
            if chunk != null {
              let data = chunk ?? b""
              if data.is_empty() { stdout_eof = true } else if stdout_bytes.len() + data.len() > MAX_BYTES { stop_for("oversized", child) } else { stdout_bytes = bytes.concat([stdout_bytes, data]) }
            }
          } else if entry.fd == err_fifo.reader and !stderr_eof {
            let chunk = fx.read_chunk(err_fifo.reader)
            if chunk != null {
              let data = chunk ?? b""
              if data.is_empty() { stderr_eof = true } else if stderr_bytes.len() + data.len() > MAX_BYTES { stop_for("oversized", child) } else {
                stderr_bytes = bytes.concat([stderr_bytes, data])
                match error_file.write_at(offset: error_offset, data: data) {
                  Ok(_) => { error_offset += data.len() }
                  Err(_) => stop_for("supervision", child)
                }
              }
            }
          }
        }
        if !child_exited and child_handle != null {
          let handle = child_handle
          if let finished = process.wait_timeout([handle], 0ms)? {
            child_exited = true
            child_handle = null
            if finished.status.signaled() {
              child_code = null
              child_signal = signal_text(finished.status.signal_number()?)
            } else {
              child_code = finished.status.exit_code()?
              child_signal = null
            }
          }
        }
        let late_signals = unix.take_signals()?
        if !late_signals.is_empty() { stop_for("cancelled", child) }
      }
      if reason == "exit" and watcher != null {
        let watched = watcher
        let ended = fx.exhaustion_ended(watched)?
        watcher = ended.watcher
        if ended.spent != null {
          reason = "exhausted"
          let spent = ended.spent
          quota_resets_at = spent.resets_at
        }
      }
      match error_file.close() {
        Ok(_) => ()
        Err(_) => { reason = "supervision" }
      }
      emit(true, child.pid, child_code, child_signal, quota_resets_at)?
      Ok()
    }
  }
}

if args.len() > 0 and args[0] == "--orphan" {
  exit fx.run_orphan(args[1..])
}
match main() {
  Ok(_) => exit 0
  Err(failure) => {
    eprint f"process_supervisor: {failure.message}"
    exit 1
  }
}
