##! Execute, resume, inspect, and wait on local or remote Codex and agy lanes.

use arguments
use events
use evidence
use policy
use record
use resources

## Errors raised while launching, resuming, inspecting, or waiting on a lane.
export error RunnerError = Failed | Refused | Timeout | ResourceWarning

type ExecOutcome = {
  state: Str,
  exit_code: Int?,
}

## Exit code and output of a script run on a lane host.
export type SshResult = {
  code: Int,
  stdout: Str,
  stderr: Str,
}

## Combined run directory path and persisted RunRecord.
export type LaneResult = {
  run_dir: Path,
  rec: record.RunRecord,
}

## The prompt that resumes a lane whose turn ended with work outstanding.
export const CONTINUE_PROMPT = "Your previous turn ended while background work was still running, or while you said you were waiting. Do not end your turn until that work has finished: wait for it inline (poll its output with bounded sleeps), read its result, finish the original task, and report. If everything is already complete, reply with the final result."

## PATH prefix for scripts run on a lane host, since a login shell may ignore an exported PATH.
export const REMOTE_PATH = r"$PATH:/usr/local/sbin:/usr/local/bin:/opt/homebrew/bin:/opt/homebrew/sbin:/usr/sbin:/usr/bin:/sbin:/bin:$HOME/.local/bin:$HOME/.antigravity/bin:$HOME/.npm-global/bin"

## Single-quote text as one POSIX shell word.
export pure sh_quote(text: Str) -> Str {
  "'" + text.replace("'", with: "'\"'\"'") + "'"
}

# The longest tmux session name suffix agent-run derives from a run directory name.
const SESSION_NAME_CHARS = 36

## Derive a tmux session name from a run directory name.
export pure sanitize_session(raw: Str) -> Str {
  let clean = match regex.compile("[^A-Za-z0-9_-]+") {
    Ok(compiled) => compiled.replace(raw, with: "-")
    Err(_) => "run"
  }
  let trimmed = clean.trim()
  let base = if trimmed == "" { "run" } else { trimmed }
  # A longer name keeps a prefix and gains a digest of the whole raw name, so long names that share a prefix stay distinct.
  let capped = if base.count_chars() > SESSION_NAME_CHARS {
    let digest = bytes.from_text(raw).sha256().hex()[0..8]
    base[0..SESSION_NAME_CHARS - 9] + "-" + digest
  } else {
    base
  }
  f"agent-run-{capped}"
}

# How long a run-directory lock is waited for, in seconds. A remote resume holds the lock
# across its ssh calls (about 195s worst case), so the wait must exceed the longest hold.
const LOCK_WAIT_SECONDS = 300

## The run directory's lock: a descriptor of this process holding an exclusive flock(2) on
## `<run-dir>/.run.lock`. The kernel releases it when the descriptor closes, including when the
## process dies, so a launcher that crashed leaves no stale lock.
export type RunLock = { fd: Int }

## Take the run directory's lock, waiting for another launcher to release it. Lost updates to
## run.json are prevented only for callers that hold it.
export proc lock_run(run_dir: Path) -> Result[RunLock, Error] {
  # XSH has no lock call, so a child takes the lock on a descriptor it inherits from this
  # process. Perl ships with macOS, which has no flock(1); flock(1) covers hosts without perl.
  let inherited = unix.duplicate_fd(0, 10)?
  if let Err(failure) = unix.redirect_fd(inherited, fp"{run_dir}/.run.lock", true, true) {
    let _ = unix.close_fd(inherited)
    return Err(failure)
  }
  let script = "if command -v perl >/dev/null 2>&1; then " +
    r"""exec perl -MFcntl=:flock -e '$SIG{ALRM} = sub { exit 75 }; alarm $ARGV[1]; open(my $f, ">&=", $ARGV[0]) or die "agent-run: lock descriptor: $!\n"; flock($f, LOCK_EX) or die "agent-run: flock: $!\n"' """ +
    f"{inherited} {LOCK_WAIT_SECONDS}; fi; " +
    "command -v flock >/dev/null 2>&1 || { echo 'agent-run: neither perl nor flock is installed to lock the run directory' >&2; exit 127; }; " +
    f"flock -w {LOCK_WAIT_SECONDS} {inherited} || exit 75"
  let taken = ssh_run("localhost", script, p"/dev/null", LOCK_WAIT_SECONDS + 30)
  # The lock stays on a close-on-exec copy, so later children (a tmux server) cannot inherit it.
  let held = unix.duplicate_fd(inherited)
  let _ = unix.close_fd(inherited)
  let lock = RunLock(fd: held?)
  let result = match taken {
    Ok(found) => found
    Err(failure) => {
      unlock_run(lock)
      return Err(failure)
    }
  }
  if result.code == 0 { return Ok(lock) }
  unlock_run(lock)
  if result.code == 75 {
    return Err(RunnerError.Failed(f"run directory {run_dir.display()} is still locked by another agent-run after {LOCK_WAIT_SECONDS}s"))
  }
  Err(RunnerError.Failed(result.stderr.trim()))
}

## Release the run directory's lock.
export proc unlock_run(lock: RunLock) {
  let _ = unix.close_fd(lock.fd)
}

## Create a new lane's run directory. One that the caller chose with --out may already record a lane, whose
## record and session a second lane would replace, so it is refused. The lock it then returns keeps another
## launch out until run.json names the new lane, and the caller releases it.
export proc claim_run(run_dir: Path, chosen: Bool) -> Result[RunLock?, Error] {
  mkdir_p(run_dir)?
  if !chosen { return Ok(null) }
  let lock = lock_run(run_dir)?
  if !(fp"{run_dir}/run.json".exists() ?? true) or never_started(run_dir) { return Ok(lock) }
  unlock_run(lock)
  Err(RunnerError.Refused(f"{run_dir} already records a lane; choose another --out, or go on with that lane: agent-run resume {sh_quote(run_dir.display())} --brief FILE"))
}

# Whether the lane that run.json records ended without a session, as when its harness is not installed: nothing of it can be lost.
proc never_started(run_dir: Path) -> Bool {
  guard let rec = record.load(run_dir) else { return false }
  var seen: record.RunRecord = rec
  if rec.host == null {
    match refresh_local(run_dir, rec) {
      Ok(found) => { seen = found }
      Err(_) => { return false }
    }
  }
  if seen.ids.thread_id != null or seen.ids.conversation_id != null or seen.ids.session_id != null { return false }
  if rec.host != null { seen.completion.execution.status == "failed" } else { seen.completion.transport.state != "running" }
}

## Release what claim_run returned.
export proc release_claim(lock: RunLock?) {
  if let held = lock { unlock_run(held) }
}

## Resolve raw against the working directory and normalize it.
export proc absolute_path(raw: Str) -> Result[Path, Error] {
  let location = Path(raw)
  if location.starts_with(p"/") {
    return Ok(location.normalize())
  }
  let here = p".".resolve()?
  Ok(fp"{here}/{location}".normalize())
}

## Create location and any missing parents.
export proc mkdir_p(location: Path) -> Result[Unit, Error] {
  if location.is_dir() ?? false { return Ok() }
  let parent = location.parent()
  if parent != location {
    mkdir_p(parent)?
  }
  if !(location.is_dir() ?? false) {
    location.mkdir()?
  }
  Ok()
}

## Choose a timestamped run directory: local lanes under the cwd, remote lanes under the scratch directory.
export proc default_run_dir(cwd: Str, harness: Str, host: Str?) -> Result[Path, Error] {
  let stamp = time.now()
  let pid = process.current_pid()?
  let name = f"{stamp}-{harness}-{pid}"
  if host != null {
    let tmp = env.get("TMPDIR") ?? ""
    let base = if tmp != "" { Path(tmp) } else { fp"{p".".resolve()?}/.work/tmp" }
    return Ok(fp"{base}/agent-run/{name}")
  }
  Ok(fp"{cwd}/.work/tmp/agent-run/{name}")
}

proc codex_config_blocks_text(text: Str) -> Bool {
  var approval_never = false
  var sandbox_full = false
  let approval_re = match regex.compile("^approval_policy\\s*=\\s*\"never\"\\s*(#.*)?$") {
    Ok(compiled) => compiled
    Err(_) => { return true }
  }
  let sandbox_re = match regex.compile("^sandbox_mode\\s*=\\s*\"danger-full-access\"\\s*(#.*)?$") {
    Ok(compiled) => compiled
    Err(_) => { return true }
  }
  for line in text.lines() {
    let trimmed = line.trim()
    if trimmed == "" or trimmed.starts_with("#") { continue }
    if trimmed.starts_with("[") { break }
    if approval_re.matches(trimmed) { approval_never = true }
    if sandbox_re.matches(trimmed) { sandbox_full = true }
  }
  !(approval_never and sandbox_full)
}

## Return true if local Codex config would block trusted lane work and needs the bypass flag.
export proc codex_config_needs_bypass() -> Bool {
  let override = env.get("CODEX_HOME") ?? ""
  let home = env.get("HOME") ?? ""
  let config_path = if override != "" {
    fp"{override}/config.toml"
  } else if home != "" {
    fp"{home}/.codex/config.toml"
  } else {
    return true
  }
  let text = match config_path.read_text() {
    Ok(content) => content
    Err(_) => { return true }
  }
  codex_config_blocks_text(text)
}

## Build argv for `codex exec`.
export proc codex_run_argv(model: Str, effort: Str?, cwd: Str, last_msg: Path, bypass: Bool) -> List[Str] {
  var argv = ["codex", "exec", "-C", cwd, "-m", model]
  if let eff = effort {
    argv = argv + ["-c", f"model_reasoning_effort={eff}"]
  }
  if bypass {
    argv = argv + ["--dangerously-bypass-approvals-and-sandbox"]
  }
  argv + ["--json", "-o", last_msg.display(), "-"]
}

## Build argv for `codex exec resume`.
export proc codex_resume_argv(model: Str, effort: Str?, thread_id: Str, last_msg: Path, bypass: Bool) -> List[Str] {
  var argv = ["codex", "exec", "resume", "-m", model]
  if let eff = effort {
    argv = argv + ["-c", f"model_reasoning_effort={eff}"]
  }
  if bypass {
    argv = argv + ["--dangerously-bypass-approvals-and-sandbox"]
  }
  argv + ["--json", "-o", last_msg.display(), thread_id, "-"]
}

## Build argv for `agy` single-turn non-interactive execution.
export proc agy_run_argv(model: Str, profile: Str?, brief_text: Str) -> List[Str] {
  var argv = ["agy", "--model", model, "--dangerously-skip-permissions", "--output-format", "stream-json"]
  if let agent = profile {
    argv = argv + ["--agent", agent]
  }
  argv + ["-p", brief_text]
}

## Build argv for `agy --conversation` resume execution.
export proc agy_resume_argv(model: Str, profile: Str?, conversation_id: Str, brief_text: Str) -> List[Str] {
  var argv = ["agy", "--conversation", conversation_id, "--model", model, "--dangerously-skip-permissions", "--output-format", "stream-json"]
  if let agent = profile {
    argv = argv + ["--agent", agent]
  }
  argv + ["-p", brief_text]
}

proc run_process(program: Str, argv: List[Str], work_dir: Path, stdin_path: Path, stdout_path: Path, stderr_path: Path, timeout_seconds: Int?) -> Result[ExecOutcome, Error] {
  let plan = if let secs = timeout_seconds {
    process.command_argv(program, argv, cwd: work_dir, stdin: stdin_path, stdout: stdout_path, stderr: stderr_path, timeout: time.seconds(secs))
  } else {
    process.command_argv(program, argv, cwd: work_dir, stdin: stdin_path, stdout: stdout_path, stderr: stderr_path)
  }
  let args = resources.begin(program, stdout_path, work_dir, timeout_seconds)
  let result = if timeout_seconds != null or args.len() == 0 {
    process.run(plan)
  } else {
    resources.run_reporting(plan, args, stdout_path)
  }
  let status = match result {
    Ok(found) => found
    Err(failure) => {
      if failure is ProcessError.Timeout {
        let _ = resources.report(args, stdout_path, "timed-out", 0)
        return Ok(ExecOutcome(state: "timed-out", exit_code: null))
      }
      return Err(RunnerError.Failed(f"failed to launch {program}: {failure.message}"))
    }
  }
  let code = if status.signaled() {
    0 - status.signal_number()?
  } else if status.exited() {
    status.exit_code()?
  } else {
    return Err(RunnerError.Failed(f"failed to spawn {program}"))
  }
  let _ = resources.report(args, stdout_path, "completed", 0)
  Ok(ExecOutcome(state: "exited", exit_code: code))
}

## Run a POSIX sh script on host with a timeout: over non-interactive ssh, or directly for this machine.
export proc ssh_run(host: Str, script: Str, stdin_path: Path, timeout_seconds: Int) -> Result[SshResult, Error] {
  if host.starts_with("-") {
    return Err(RunnerError.Failed(f"refusing host {host}: a host name must not start with -"))
  }
  let scratch = fs.tempdir()?
  defer { let _ = scratch.close() }
  let dir = scratch.host_path()?
  let out = fp"{dir}/stdout"
  let err = fp"{dir}/stderr"
  let program = if arguments.is_local_host(host) { "sh" } else { "ssh" }
  let argv = if arguments.is_local_host(host) {
    ["sh", "-c", script]
  } else {
    ["ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=10", "--", host, "sh -c " + sh_quote(script)]
  }
  let plan = process.command_argv(program, argv, stdin: stdin_path, stdout: out, stderr: err, timeout: time.seconds(timeout_seconds))
  let status = match process.run(plan) {
    Ok(found) => found
    Err(failure) => {
      if failure is ProcessError.Timeout {
        return Err(RunnerError.Timeout(f"ssh to {host} timed out"))
      }
      return Err(RunnerError.Failed(f"ssh to {host} failed: {failure.message}"))
    }
  }
  let code = if status.signaled() {
    0 - status.signal_number()?
  } else if status.exited() {
    status.exit_code()?
  } else {
    return Err(RunnerError.Failed("failed to spawn ssh"))
  }
  Ok(SshResult(code: code, stdout: out.read_text()?, stderr: err.read_text()?))
}

proc build_remote_exec_script(
  harness: Str,
  binary_abs: Str,
  model: Str,
  effort: Str?,
  profile: Str?,
  cwd: Str,
  remote_run_dir: Str,
  brief_remote: Str,
  events_remote: Str,
  stderr_remote: Str,
  last_remote: Str,
  exit_remote: Str,
  codex_bypass: Bool,
  resume_id: Str?,
  timeout: Int?,
) -> Str {
  var cmd = ""
  if harness == "codex" {
    var parts: List[Str] = [sh_quote(binary_abs), "exec"]
    if let tid = resume_id {
      parts = parts + ["resume", "-m", sh_quote(model)]
      if let eff = effort {
        parts = parts + ["-c", sh_quote(f"model_reasoning_effort={eff}")]
      }
      if codex_bypass { parts = parts.push("--dangerously-bypass-approvals-and-sandbox") }
      parts = parts + ["--json", "-o", sh_quote(last_remote), sh_quote(tid), "-"]
    } else {
      parts = parts + ["-C", sh_quote(cwd), "-m", sh_quote(model)]
      if let eff = effort {
        parts = parts + ["-c", sh_quote(f"model_reasoning_effort={eff}")]
      }
      if codex_bypass { parts = parts.push("--dangerously-bypass-approvals-and-sandbox") }
      parts = parts + ["--json", "-o", sh_quote(last_remote), "-"]
    }
    cmd = parts.join(separator: " ") + f" < {sh_quote(brief_remote)} > {sh_quote(events_remote)} 2> {sh_quote(stderr_remote)}"
  } else {
    var parts: List[Str] = [sh_quote(binary_abs)]
    if let cid = resume_id {
      parts = parts + ["--conversation", sh_quote(cid)]
    }
    parts = parts + ["--model", sh_quote(model), "--dangerously-skip-permissions", "--output-format", "stream-json"]
    if let agent = profile {
      parts = parts + ["--agent", sh_quote(agent)]
    }
    cmd = "brief_text=$(cat " + sh_quote(brief_remote) + ")\n" +
      parts.join(separator: " ") + r""" -p "$brief_text" > """ + sh_quote(events_remote) + " 2> " + sh_quote(stderr_remote)
  }
  "#!/bin/sh\n" +
  "PATH=" + REMOTE_PATH + "\n" +
  "export PATH\n" +
  "cd " + sh_quote(cwd) + " || { printf '%s\\n' 127 > " + sh_quote(exit_remote) + "; exit 127; }\n" +
  "set +e\n" +
  resources.register_script(sh_quote(remote_run_dir + "/pid"), sh_quote(harness), sh_quote(Path(remote_run_dir).basename()), sh_quote(Path(cwd).basename()), timeout) + "\n" +
  cmd + "\n" +
  r"""rc=$?""" + "\n" +
  resources.complete_script(sh_quote(events_remote)) + "\n" +
  r"""printf '%s\n' "$rc" > """ + sh_quote(exit_remote + ".tmp") + " && mv -f " + sh_quote(exit_remote + ".tmp") + " " + sh_quote(exit_remote) + "\n" +
  r"""exit $rc""" + "\n"
}

proc launch_remote(
  host: Str,
  harness: Str,
  resolved: policy.ResolvedTarget,
  profile: Str?,
  cwd: Str,
  run_dir: Path,
  brief_copy: Path,
  remote_run_dir: Str,
  tmux_session: Str,
  turn: Int,
  resume_id: Str?,
  timeout: Int?,
) -> Result[record.RunRecord, Error] {
  let probe_script = "PATH=" + REMOTE_PATH + "; export PATH; " +
    "mkdir -p " + sh_quote(remote_run_dir) + " || exit 1; " +
    "bin=$(command -v " + sh_quote(harness) + " || true); " +
    "tm=$(command -v tmux || true); " +
    r"""printf 'BIN=%s\nTMUX=%s\n' "$bin" "$tm"; """ +
    r"""if [ -f "${CODEX_HOME:-$HOME/.codex}/config.toml" ]; then printf 'CFG_START\n'; cat "${CODEX_HOME:-$HOME/.codex}/config.toml"; fi"""
  let probed = ssh_run(host, probe_script, p"/dev/null", 30)?
  if probed.code != 0 {
    return Err(RunnerError.Failed(f"remote probe on {host} failed (exit {probed.code}): {probed.stderr.trim()}"))
  }
  var binary_abs = ""
  var tmux_abs = ""
  var in_cfg = false
  var cfg_lines: List[Str] = []
  for line in probed.stdout.lines() {
    if in_cfg {
      cfg_lines = cfg_lines.push(line)
    } else if line == "CFG_START" {
      in_cfg = true
    } else if line.starts_with("BIN=") {
      binary_abs = line[4..].trim()
    } else if line.starts_with("TMUX=") {
      tmux_abs = line[5..].trim()
    }
  }
  if binary_abs == "" {
    return Err(RunnerError.Failed(f"remote host {host}: {harness} not found on PATH"))
  }
  if tmux_abs == "" {
    return Err(RunnerError.Failed(f"remote host {host}: tmux not found on PATH"))
  }
  let codex_bypass = if harness == "codex" {
    if !in_cfg { true } else { codex_config_blocks_text(cfg_lines.join(separator: "\n")) }
  } else {
    false
  }
  let brief_remote = f"{remote_run_dir}/brief-turn-{turn}.md"
  let copy_res = ssh_run(host, f"cat > {sh_quote(brief_remote)}", brief_copy, 30)?
  if copy_res.code != 0 {
    return Err(RunnerError.Failed(f"failed to copy brief to {host}: {copy_res.stderr.trim()}"))
  }
  let events_remote = f"{remote_run_dir}/events.jsonl"
  let stderr_remote = f"{remote_run_dir}/stderr.log"
  let last_remote = f"{remote_run_dir}/last.md"
  let exit_remote = f"{remote_run_dir}/exit_code"
  let exec_remote = f"{remote_run_dir}/exec-turn-{turn}.sh"
  let exec_script = build_remote_exec_script(
    harness, binary_abs, resolved.model, resolved.effort, profile, cwd,
    remote_run_dir, brief_remote, events_remote, stderr_remote, last_remote, exit_remote,
    codex_bypass, resume_id, timeout,
  )
  let script_local = fp"{run_dir}/remote-exec-turn-{turn}.sh"
  script_local.write(exec_script)?
  let upload_script = ssh_run(host, f"rm -f {sh_quote(exit_remote)} && cat > {sh_quote(exec_remote)} && chmod 700 {sh_quote(exec_remote)}", script_local, 30)?
  if upload_script.code != 0 {
    return Err(RunnerError.Failed(f"failed to stage remote runner on {host}: {upload_script.stderr.trim()}"))
  }
  let start_cmd = f"{sh_quote(tmux_abs)} new-session -d -s {sh_quote(tmux_session)} /bin/sh {sh_quote(exec_remote)}"
  let started = ssh_run(host, start_cmd, p"/dev/null", 30)?
  if started.code != 0 {
    return Err(RunnerError.Failed(f"failed to start tmux session {tmux_session} on {host}: {started.stderr.trim()}"))
  }
  let events_local = fp"{run_dir}/events.jsonl"
  let stderr_local = fp"{run_dir}/stderr.log"
  let last_local = fp"{run_dir}/last.md"
  let rec = record.RunRecord(
    schema_version: 1,
    harness: harness,
    tier: resolved.tier,
    requested: record.Requested(model: resolved.model, effort: resolved.effort),
    profile: profile,
    cwd: cwd,
    host: host,
    remote: record.RemoteInfo(run_dir: remote_run_dir, tmux_session: tmux_session),
    ids: record.Ids(
      thread_id: if harness == "codex" { resume_id } else { null },
      conversation_id: if harness == "agy" { resume_id } else { null },
      session_id: null,
    ),
    model_evidence: evidence.ModelEvidence(
      level: "requested",
      requested: resolved.model,
      resolved: null,
      resolved_effort: null,
      source: null,
    ),
    completion: record.Completion(
      transport: record.Transport(state: "running", exit_code: null, terminal_event: null),
      execution: record.Execution(status: "running", detail: null, resumable: true, note: null),
      accepted: null,
    ),
    artifacts: record.Artifacts(
      brief: brief_copy.display(),
      events: events_local.display(),
      stderr: stderr_local.display(),
      last_message: last_local.display(),
    ),
    turns: turn,
    slot: null,
    turn_guard: null,
    only_mcp: null,
    claim: null,
    accept: null,
  )
  record.save(run_dir, rec)?
  Ok(rec)
}

proc collect_remote_evidence(host: Str, harness: Str, requested: Str, thread_id: Str?, conversation_id: Str?) -> evidence.ModelEvidence {
  let fallback = evidence.ModelEvidence(
    level: "requested",
    requested: requested,
    resolved: null,
    resolved_effort: null,
    source: null,
  )
  if harness == "codex" {
    let tid = if let value = thread_id { value } else { return fallback }
    let script = r"""base="${CODEX_HOME:-$HOME/.codex}"; """ +
      r"""found=$(find "$base/sessions" "$base/archived_sessions" -type f -name """ + sh_quote(f"rollout-*-{tid}.jsonl") + " 2>/dev/null | head -n 1); " +
      r"""if [ -n "$found" ]; then printf 'SRC=%s\n' "$found"; cat "$found"; fi"""
    let res = match ssh_run(host, script, p"/dev/null", 20) {
      Ok(found) => found
      Err(_) => { return fallback }
    }
    if res.code != 0 or !res.stdout.starts_with("SRC=") { return fallback }
    let lines = res.stdout.lines()
    let source = lines[0][4..].trim()
    let body = lines[1..].join(separator: "\n")
    return evidence.parse_codex_rollout_text(body, requested, f"{host}:{source}")
  }
  let cid = if let value = conversation_id { value } else { return fallback }
  let script = r"""base="${ANTIGRAVITY_HOME:-$HOME/.gemini/antigravity-cli}"; """ +
    r"""found="$base/brain/""" + cid + r"""/.system_generated/logs/transcript_full.jsonl"; """ +
    r"""if [ -f "$found" ]; then printf 'SRC=%s\n' "$found"; cat "$found"; fi"""
  let res = match ssh_run(host, script, p"/dev/null", 20) {
    Ok(found) => found
    Err(_) => { return fallback }
  }
  if res.code != 0 or !res.stdout.starts_with("SRC=") { return fallback }
  let lines = res.stdout.lines()
  let source = lines[0][4..].trim()
  let body = lines[1..].join(separator: "\n")
  evidence.parse_agy_transcript_text(body, requested, f"{host}:{source}")
}

proc refresh_remote(run_dir: Path, rec: record.RunRecord) -> Result[record.RunRecord, Error] {
  let host = if let value = rec.host { value } else { return Ok(rec) }
  let remote = if let info = rec.remote { info } else { return Ok(rec) }
  let rdir = remote.run_dir
  let sess = remote.tmux_session
  let script = "PATH=" + REMOTE_PATH + "; export PATH; " +
    "tm=$(command -v tmux || true); " +
    r"""if [ -n "$tm" ] && "$tm" has-session -t """ + sh_quote("=" + sess) + r""" 2>/dev/null; then printf 'ALIVE=1\n'; else printf 'ALIVE=0\n'; fi; """ +
    "if [ -f " + sh_quote(rdir + "/exit_code") + r""" ]; then printf 'EXIT=%s\n' "$(cat """ + sh_quote(rdir + "/exit_code") + r""")"; else printf 'EXIT=\n'; fi; """ +
    "printf 'EVENTS_BEGIN\\n'; " +
    "if [ -f " + sh_quote(rdir + "/events.jsonl") + " ]; then cat " + sh_quote(rdir + "/events.jsonl") + "; fi"
  let res = ssh_run(host, script, p"/dev/null", 30)?
  if res.code != 0 {
    return Err(RunnerError.Failed(f"failed to inspect remote run on {host}: {res.stderr.trim()}"))
  }
  var alive = false
  var exit_code: Int? = null
  var in_events = false
  var event_lines: List[Str] = []
  for line in res.stdout.lines() {
    if in_events {
      event_lines = event_lines.push(line)
    } else if line == "EVENTS_BEGIN" {
      in_events = true
    } else if line == "ALIVE=1" {
      alive = true
    } else if line.starts_with("EXIT=") {
      let raw_exit = line[5..].trim()
      if raw_exit != "" {
        if let Ok(code) = raw_exit.parse_int() { exit_code = code }
      }
    }
  }
  let events_text = event_lines.join(separator: "\n")
  let events_local = Path(rec.artifacts.events)
  events_local.write(events_text)?
  let transport_state = if exit_code != null {
    "exited"
  } else if alive {
    "running"
  } else {
    "unknown"
  }
  let parsed = events.parse(rec.harness, events_text, exit_code, transport_state)
  let tid = if parsed.thread_id != null { parsed.thread_id } else { rec.ids.thread_id }
  let cid = if parsed.conversation_id != null { parsed.conversation_id } else { rec.ids.conversation_id }
  if let msg = parsed.last_message {
    let last_path = Path(rec.artifacts.last_message)
    if !(last_path.is_file() ?? false) { last_path.write(msg)? }
  }
  let ev = collect_remote_evidence(host, rec.harness, rec.requested.model, tid, cid)
  let updated = record.RunRecord(
    schema_version: rec.schema_version,
    harness: rec.harness,
    tier: rec.tier,
    requested: rec.requested,
    profile: rec.profile,
    cwd: rec.cwd,
    host: rec.host,
    remote: rec.remote,
    ids: record.Ids(thread_id: tid, conversation_id: cid, session_id: rec.ids.session_id),
    model_evidence: ev,
    completion: record.Completion(
      transport: record.Transport(state: transport_state, exit_code: exit_code, terminal_event: parsed.terminal_event),
      execution: record.Execution(
        status: parsed.execution_status,
        detail: parsed.detail,
        resumable: parsed.resumable,
        note: parsed.note,
      ),
      accepted: null,
    ),
    artifacts: rec.artifacts,
    turns: rec.turns,
    slot: rec.slot,
    turn_guard: rec.turn_guard,
    only_mcp: rec.only_mcp,
    claim: rec.claim,
    accept: rec.accept,
  )
  record.save(run_dir, updated)?
  Ok(updated)
}

proc refresh_local(run_dir: Path, rec: record.RunRecord) -> Result[record.RunRecord, Error] {
  let events_path = Path(rec.artifacts.events)
  let events_text = match events_path.read_text() {
    Ok(content) => content
    Err(_) => ""
  }
  let transport_state = if rec.completion.transport.state == "running" and !launcher_alive(run_dir) {
    "unknown"
  } else {
    rec.completion.transport.state
  }
  let parsed = events.parse(rec.harness, events_text, rec.completion.transport.exit_code, transport_state)
  let tid = if parsed.thread_id != null { parsed.thread_id } else { rec.ids.thread_id }
  let cid = if parsed.conversation_id != null { parsed.conversation_id } else { rec.ids.conversation_id }
  let ev = evidence.collect_local(rec.harness, rec.requested.model, tid, cid)
  let updated = record.RunRecord(
    schema_version: rec.schema_version,
    harness: rec.harness,
    tier: rec.tier,
    requested: rec.requested,
    profile: rec.profile,
    cwd: rec.cwd,
    host: rec.host,
    remote: rec.remote,
    ids: record.Ids(thread_id: tid, conversation_id: cid, session_id: rec.ids.session_id),
    model_evidence: ev,
    completion: record.Completion(
      transport: record.Transport(
        state: transport_state,
        exit_code: rec.completion.transport.exit_code,
        terminal_event: parsed.terminal_event,
      ),
      execution: record.Execution(
        status: parsed.execution_status,
        detail: parsed.detail,
        resumable: parsed.resumable,
        note: parsed.note,
      ),
      accepted: null,
    ),
    artifacts: rec.artifacts,
    turns: rec.turns,
    slot: rec.slot,
    turn_guard: rec.turn_guard,
    only_mcp: rec.only_mcp,
    claim: rec.claim,
    accept: rec.accept,
  )
  if transport_state == "running" { return Ok(updated) }
  record.save(run_dir, updated)?
  Ok(updated)
}

proc launcher_pid(run_dir: Path) -> Int? {
  let text = fp"{run_dir}/launcher.pid".read_text() ?? ""
  text.trim().parse_int() ?? null
}

proc launcher_alive(run_dir: Path) -> Bool {
  let pid = launcher_pid(run_dir)
  return false when pid == null
  match process.kill(pid, signal: "0") {
    Ok(_) => true
    Err(_) => false
  }
}

proc save_running_local(
  run_dir: Path,
  harness: Str,
  resolved: policy.ResolvedTarget,
  profile: Str?,
  cwd: Str,
  ids: record.Ids,
  artifacts: record.Artifacts,
  turns: Int,
) -> Result[Unit, Error] {
  let rec = record.RunRecord(
    schema_version: 1,
    harness: harness,
    tier: resolved.tier,
    requested: record.Requested(model: resolved.model, effort: resolved.effort),
    profile: profile,
    cwd: cwd,
    host: null,
    remote: null,
    ids: ids,
    model_evidence: evidence.ModelEvidence(
      level: "requested",
      requested: resolved.model,
      resolved: null,
      resolved_effort: null,
      source: null,
    ),
    completion: record.Completion(
      transport: record.Transport(state: "running", exit_code: null, terminal_event: null),
      execution: record.Execution(status: "running", detail: null, resumable: true, note: null),
      accepted: null,
    ),
    artifacts: artifacts,
    turns: turns,
    slot: null,
    turn_guard: null,
    only_mcp: null,
    claim: null,
    accept: null,
  )
  fp"{run_dir}/launcher.pid".write(f"{process.current_pid()?}")?
  record.save(run_dir, rec)?

  Ok(())
}

# Record a new lane; a remote one is started too, and its record returned.
proc start_lane(opts: arguments.RunOptions, resolved: policy.ResolvedTarget, cwd: Str, run_dir: Path, brief_text: Str) -> Result[record.RunRecord?, Error] {
  let brief_copy = fp"{run_dir}/brief.md"
  brief_copy.write(brief_text)?
  if let host = opts.host {
    let run_name = run_dir.basename()
    let remote_run_dir = f"{cwd}/.work/tmp/agent-run/{run_name}"
    return Ok(launch_remote(host, opts.harness, resolved, opts.profile, cwd, run_dir, brief_copy, remote_run_dir, sanitize_session(run_name), 1, null, opts.timeout_seconds)?)
  }
  save_running_local(
    run_dir, opts.harness, resolved, opts.profile, cwd,
    record.Ids(thread_id: null, conversation_id: null, session_id: null),
    record.Artifacts(brief: brief_copy.display(), events: fp"{run_dir}/events.jsonl".display(), stderr: fp"{run_dir}/stderr.log".display(), last_message: fp"{run_dir}/last.md".display()),
    1,
  )?
  Ok(null)
}

## Launch a new Codex or agy lane locally or on a remote SSH host.
export proc run_lane(root: Path, opts: arguments.RunOptions) -> Result[LaneResult, Error] {
  let resolved = policy.resolve(root, opts.harness, opts.tier, opts.model, opts.effort)?
  let brief_src = absolute_path(opts.brief)?
  let brief_text = match brief_src.read_text() {
    Ok(content) => content
    Err(failure) => { return Err(RunnerError.Failed(f"cannot read brief {brief_src.display()}: {failure.message}")) }
  }
  var cwd_str = opts.cwd
  if opts.host == null {
    let cwd_path = absolute_path(opts.cwd)?
    if !(cwd_path.is_dir() ?? false) {
      return Err(RunnerError.Failed(f"--cwd is not a directory: {cwd_path.display()}"))
    }
    cwd_str = cwd_path.resolve()?.display()
  }
  let run_dir = if let location = opts.out {
    absolute_path(location)?
  } else {
    default_run_dir(cwd_str, opts.harness, opts.host)?
  }
  let claim = claim_run(run_dir, opts.out != null)?
  let started = start_lane(opts, resolved, cwd_str, run_dir, brief_text)
  release_claim(claim)
  if let rec = started? { return Ok(LaneResult(run_dir: run_dir, rec: rec)) }
  let brief_copy = fp"{run_dir}/brief.md"
  let events_path = fp"{run_dir}/events.jsonl"
  let stderr_path = fp"{run_dir}/stderr.log"
  let last_path = fp"{run_dir}/last.md"
  let outcome = if opts.harness == "codex" {
    let bypass = codex_config_needs_bypass()
    let argv = codex_run_argv(resolved.model, resolved.effort, cwd_str, last_path, bypass)
    run_process("codex", argv, Path(cwd_str), brief_copy, events_path, stderr_path, opts.timeout_seconds)?
  } else {
    let argv = agy_run_argv(resolved.model, opts.profile, brief_text)
    run_process("agy", argv, Path(cwd_str), p"/dev/null", events_path, stderr_path, opts.timeout_seconds)?
  }
  let events_text = match events_path.read_text() {
    Ok(content) => content
    Err(_) => ""
  }
  let parsed = events.parse(opts.harness, events_text, outcome.exit_code, outcome.state)
  if opts.harness == "agy" {
    if let msg = parsed.last_message {
      last_path.write(msg)?
    }
  }
  let ev = evidence.collect_local(opts.harness, resolved.model, parsed.thread_id, parsed.conversation_id)
  let rec = record.RunRecord(
    schema_version: 1,
    harness: opts.harness,
    tier: resolved.tier,
    requested: record.Requested(model: resolved.model, effort: resolved.effort),
    profile: opts.profile,
    cwd: cwd_str,
    host: null,
    remote: null,
    ids: record.Ids(thread_id: parsed.thread_id, conversation_id: parsed.conversation_id, session_id: null),
    model_evidence: ev,
    completion: record.Completion(
      transport: record.Transport(state: outcome.state, exit_code: outcome.exit_code, terminal_event: parsed.terminal_event),
      execution: record.Execution(
        status: parsed.execution_status,
        detail: parsed.detail,
        resumable: parsed.resumable,
        note: parsed.note,
      ),
      accepted: null,
    ),
    artifacts: record.Artifacts(
      brief: brief_copy.display(),
      events: events_path.display(),
      stderr: stderr_path.display(),
      last_message: last_path.display(),
    ),
    turns: 1,
    slot: null,
    turn_guard: null,
    only_mcp: null,
    claim: null,
    accept: null,
  )
  record.save(run_dir, rec)?
  Ok(LaneResult(run_dir: run_dir, rec: rec))
}

# What a resumed turn on this machine needs once it is recorded; rec is set instead when the turn started on another host.
type Resumed = {existing: record.RunRecord, resolved: policy.ResolvedTarget, resume_id: Str, brief_text: Str, turn: Int, rec: record.RunRecord?}

# Check that a lane can go on and record its next turn. The caller holds the run directory's lock, so of two resumes one is refused.
proc start_resume(root: Path, run_dir: Path, opts: arguments.ResumeOptions) -> Result[Resumed, Error] {
  let existing = record.load(run_dir)?
  if existing.host == null and existing.completion.transport.state == "running" and launcher_alive(run_dir) {
    return Err(RunnerError.Refused("the lane is still running; wait for it before resuming"))
  }
  if existing.completion.execution.status == "provider-refused" or !existing.completion.execution.resumable {
    let reason = existing.completion.execution.note ?? "this run cannot be resumed; start a fresh thread"
    return Err(RunnerError.Refused(reason))
  }
  let resolved = policy.resolve(root, existing.harness, existing.tier, if existing.tier == null { existing.requested.model } else { null }, if existing.tier == null { existing.requested.effort } else { null })?
  let resume_id = if existing.harness == "codex" {
    if let value = existing.ids.thread_id { value } else {
      return Err(RunnerError.Failed("cannot resume codex run: no thread_id recorded in run.json"))
    }
  } else {
    if let value = existing.ids.conversation_id { value } else {
      return Err(RunnerError.Failed("cannot resume agy run: no conversation_id recorded in run.json"))
    }
  }
  let brief_text = if let brief_path = opts.brief {
    let brief_src = absolute_path(brief_path)?
    match brief_src.read_text() {
      Ok(content) => content
      Err(failure) => { return Err(RunnerError.Failed(f"cannot read brief {brief_src.display()}: {failure.message}")) }
    }
  } else {
    CONTINUE_PROMPT
  }
  let next_turn = existing.turns + 1
  let brief_copy = fp"{run_dir}/brief-turn-{next_turn}.md"
  brief_copy.write(brief_text)?
  if let host = existing.host {
    let remote = if let info = existing.remote { info } else {
      return Err(RunnerError.Failed("remote run missing remote metadata"))
    }
    let rec = launch_remote(
      host, existing.harness, resolved, existing.profile, existing.cwd,
      run_dir, brief_copy, remote.run_dir, remote.tmux_session, next_turn, resume_id, opts.timeout_seconds,
    )?
    return Ok(Resumed(existing: existing, resolved: resolved, resume_id: resume_id, brief_text: brief_text, turn: next_turn, rec: rec))
  }
  save_running_local(
    run_dir, existing.harness, resolved, existing.profile, existing.cwd, existing.ids,
    record.Artifacts(brief: brief_copy.display(), events: fp"{run_dir}/events-turn-{next_turn}.jsonl".display(), stderr: fp"{run_dir}/stderr.log".display(), last_message: fp"{run_dir}/last.md".display()),
    next_turn,
  )?
  Ok(Resumed(existing: existing, resolved: resolved, resume_id: resume_id, brief_text: brief_text, turn: next_turn, rec: null))
}

## Resume an existing lane run with a follow-up brief; refuses non-resumable and running ones.
export proc resume_lane(root: Path, opts: arguments.ResumeOptions) -> Result[LaneResult, Error] {
  let run_dir = absolute_path(opts.run_dir)?
  let lock = lock_run(run_dir)?
  let started = start_resume(root, run_dir, opts)
  unlock_run(lock)
  let {existing, resolved, resume_id, brief_text, turn: next_turn, rec: remote_rec} = started?
  if let rec = remote_rec { return Ok(LaneResult(run_dir: run_dir, rec: rec)) }
  let brief_copy = fp"{run_dir}/brief-turn-{next_turn}.md"
  let turn_events = fp"{run_dir}/events-turn-{next_turn}.jsonl"
  let stderr_path = fp"{run_dir}/stderr.log"
  let last_path = fp"{run_dir}/last.md"
  let outcome = if existing.harness == "codex" {
    let bypass = codex_config_needs_bypass()
    let argv = codex_resume_argv(resolved.model, resolved.effort, resume_id, last_path, bypass)
    run_process("codex", argv, Path(existing.cwd), brief_copy, turn_events, stderr_path, opts.timeout_seconds)?
  } else {
    let argv = agy_resume_argv(resolved.model, existing.profile, resume_id, brief_text)
    run_process("agy", argv, Path(existing.cwd), p"/dev/null", turn_events, stderr_path, opts.timeout_seconds)?
  }
  let turn_text = match turn_events.read_text() {
    Ok(content) => content
    Err(_) => ""
  }
  let events_path = Path(existing.artifacts.events)
  let prior_events = match events_path.read_text() {
    Ok(content) => content
    Err(_) => ""
  }
  let combined_events = if prior_events == "" {
    turn_text
  } else if prior_events.ends_with("\n") {
    prior_events + turn_text
  } else {
    prior_events + "\n" + turn_text
  }
  events_path.write(combined_events)?
  let parsed = events.parse(existing.harness, turn_text, outcome.exit_code, outcome.state)
  let tid = if existing.harness == "codex" {
    if parsed.thread_id != null { parsed.thread_id } else { existing.ids.thread_id }
  } else {
    null
  }
  let cid = if existing.harness == "agy" {
    if parsed.conversation_id != null { parsed.conversation_id } else { existing.ids.conversation_id }
  } else {
    null
  }
  if existing.harness == "agy" {
    if let msg = parsed.last_message {
      last_path.write(msg)?
    }
  }
  let ev = evidence.collect_local(existing.harness, resolved.model, tid, cid)
  let updated = record.RunRecord(
    schema_version: existing.schema_version,
    harness: existing.harness,
    tier: existing.tier,
    requested: existing.requested,
    profile: existing.profile,
    cwd: existing.cwd,
    host: null,
    remote: null,
    ids: record.Ids(thread_id: tid, conversation_id: cid, session_id: null),
    model_evidence: ev,
    completion: record.Completion(
      transport: record.Transport(state: outcome.state, exit_code: outcome.exit_code, terminal_event: parsed.terminal_event),
      execution: record.Execution(
        status: parsed.execution_status,
        detail: parsed.detail,
        resumable: parsed.resumable,
        note: parsed.note,
      ),
      accepted: null,
    ),
    artifacts: record.Artifacts(
      brief: brief_copy.display(),
      events: events_path.display(),
      stderr: stderr_path.display(),
      last_message: last_path.display(),
    ),
    turns: next_turn,
    slot: existing.slot,
    turn_guard: existing.turn_guard,
    only_mcp: existing.only_mcp,
    claim: existing.claim,
    accept: existing.accept,
  )
  record.save(run_dir, updated)?
  Ok(LaneResult(run_dir: run_dir, rec: updated))
}

## Refresh and return the status of a local or remote lane run.
export proc status_lane(opts: arguments.StatusOptions) -> Result[LaneResult, Error] {
  let run_dir = absolute_path(opts.run_dir)?
  let rec = record.load(run_dir)?
  let refreshed = if rec.host != null {
    refresh_remote(run_dir, rec)?
  } else {
    refresh_local(run_dir, rec)?
  }
  Ok(LaneResult(run_dir: run_dir, rec: refreshed))
}

proc lane_news(host: Str?, pid_file: Str) -> Result[Str, Error] {
  if host == null or arguments.is_local_host(host) {
    let pid = (Path(pid_file).read_text() ?? "").trim().parse_int() ?? null
    return Ok(if pid == null { "" } else { resources.news(pid) })
  }
  let asked = ssh_run(host, resources.warnings_script(REMOTE_PATH, sh_quote(pid_file)), p"/dev/null", 15)?
  return Ok("") when asked.code != 0
  let scratch = fs.tempdir()?
  defer { let _ = scratch.close() }
  let printed = fp"{scratch.host_path()?}/warnings.json"
  printed.write(asked.stdout)?
  Ok(resources.news_from(host, printed))
}

## Fails with ResourceWarning when the collector of the lane's host has a warning that this session was
## not told. `pid_file` holds the pid that the lane registered there.
export proc check_resources(host: Str?, pid_file: Str) -> Result[Unit, Error] {
  let news = lane_news(host, pid_file) ?? ""
  return Ok() when news == ""
  Err(RunnerError.ResourceWarning(f"the lane is still running, with a resource warning; wait again after you act on it\n{news}"))
}

## Poll a local or remote lane run until it reaches a terminal state or times out. It also ends the
## wait with ResourceWarning (see check_resources).
export proc wait_lane(opts: arguments.WaitOptions) -> Result[LaneResult, Error] {
  let run_dir = absolute_path(opts.run_dir)?
  let started = time.monotonic()?
  var asked = started - resources.ASK_INTERVAL_NS
  while true {
    let rec = record.load(run_dir)?
    let refreshed = if rec.host != null {
      refresh_remote(run_dir, rec)?
    } else {
      refresh_local(run_dir, rec)?
    }
    if refreshed.completion.transport.state != "running" and refreshed.completion.execution.status != "running" {
      return Ok(LaneResult(run_dir: run_dir, rec: refreshed))
    }
    if let limit = opts.timeout_seconds {
      let elapsed_ns = time.monotonic()? - started
      if elapsed_ns >= limit * 1000000000 {
        return Err(RunnerError.Timeout(f"wait timed out after {limit}s"))
      }
    }
    if time.monotonic()? - asked >= resources.ASK_INTERVAL_NS {
      asked = time.monotonic()?
      check_resources(rec.host, if let remote = rec.remote { remote.run_dir + "/pid" } else { fp"{run_dir}/launcher.pid".display() })?
    }
    time.sleep(250ms)?
  }
  Err(RunnerError.Failed("unreachable wait loop exit"))
}
