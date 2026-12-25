use api_job
use pi_api
use pi_api_profile

const PROG = "pi-codex-api"
const USAGE = """
usage: pi-codex-api [-h] [--model MODEL]
                    [--effort {off,minimal,low,medium,high,xhigh,max}]
                    [prompt ...]
"""
const HELP_BODY = """
usage: pi-codex-api [-h] [--model MODEL]
                    [--effort {off,minimal,low,medium,high,xhigh,max}]
                    [prompt ...]

Run a Pi coding job using CODEX_API_KEY from vault on the OpenAI Responses API.

positional arguments:
  prompt      prompt words; use -- before literal dash-prefixed words

options:
  -h, --help  show this help message and exit
  --version   print the name and version
  --model MODEL
              direct OpenAI model ID; default gpt-6.2-sol
  --effort {off,minimal,low,medium,high,xhigh,max}
              reasoning effort; default medium; the model must support it

With no prompt, opens $EDITOR (which may include arguments).
Requires node, git, vault, usr's verified Pi 1.10.0 runtime,
and a clean Git working tree. Install the pinned runtime with sh sync tools pi.

Setup and examples:
  vault set CODEX_API_KEY
  pi-codex-api 'Review and fix the failing tests'
  pi-codex-api --model gpt-6-luna 'Rename the helper and update its callers'
  pi-codex-api --effort high 'Simplify the parser'
  pi-codex-api -- 'Explain why --help is not a prompt option here'
  pi-codex-api

Defaults to openai/gpt-6.2-sol with medium reasoning. --model and --effort set
the parent and its native workers alike; nothing else can change them.
pi-codex-api-interactive --list-models shows the allowed models without vault.
Use -- to end option parsing when the prompt contains literal option words.
Native delegation is limited to a foreground worker with no grandchildren.
Astra, alternate providers, custom worker roles, and background jobs are denied.

The key must belong to the API organization linked to your ChatGPT API-credit
benefit. Direct Responses API usage can consume that grant; Codex API-key usage
cannot. This launcher uses Pi, not the Codex service or ChatGPT login. It reuses
the CODEX_API_KEY vault entry; an inherited key or saved login cannot select auth.
The vault key travels over a private pipe and stays out of tool environments.

Runs without an OS sandbox, like claude-api. Reads project instructions and
standard skills, but starts with private settings and no ambient extensions,
MCP servers, custom providers, or package installation. Native spawn restrictions
are not an account spending limit or a sandbox for arbitrary shell commands.

Environment: EDITOR, PATH, HOME, and absolute XDG_DATA_HOME select local tools
and the installed Pi runtime. An absolute USR_PI_RUNTIME_PIN selects a reviewed
release pin, as in sync. The runtime is verified before unlocking vault; there
is no automatic install. Inherited OpenAI/Codex credentials, provider settings,
Pi profile/subagent variables, and Node preload options are ignored.

Streams messages and tool progress. Keeps a private JSONL log in .work/logs/
(directory 0700, file 0600) and reports usage and Pi's estimated model cost.
The log and any edits survive failure; temporary auth/session state is removed.
The estimate is not an invoice. There is no dollar cap or --budget option;
requests can use paid API funds once credits run out. Check API billing.

Ctrl-C/TERM stops the owned process group and preserves the partial log and edits.
A second signal exits immediately. Each rerun starts a new job; inspect edits first.
Exit: 0 completed; 1 runtime/protocol failure; 2 invalid options or prompt/editor
failure; otherwise the SDK process status. Interrupts retain signal death
(130/143 in a shell).
"""
const EFFORTS = ["off", "minimal", "low", "medium", "high", "xhigh", "max"]
const USAGE_FIELDS = ["input", "output", "cacheRead", "cacheWrite"]

type Job = {failed: Bool, found: Bool, result: Map[Any]}
type Watch = {events: List[Str], fd: Int}
type Outcome = {code: Int, found: Bool, result: Map[Any]}

pure spaced(value: Any) -> Str {
  match value.require(Map[Any]) {
    Ok(fields) => {
      let parts = [f"{json.encode(key) ?? "null"}: {spaced(item)}" for {key, value: item} in fields]
      "{" + parts.join(", ") + "}"
    }
    Err(_) => match value.require(List[Any]) {
      Ok(items) => "[" + [spaced(item) for item in items].join(", ") + "]"
      Err(_) => json.encode(value) ?? "null"
    }
  }
}

pure assistant_texts(event: Map[Any]) -> List[Str] {
  var texts: List[Str] = []
  match (event.get("message") ?? null).require(Map[Any]) {
    Ok(message) => {
      if (message.get("role") ?? null) == "assistant" {
        match (message.get("content") ?? null).require(List[Any]) {
          Ok(parts) => {
            for part in parts {
              match part.require(Map[Any]) {
                Ok(fields) => {
                  if (fields.get("type") ?? null) == "text" {
                    if let text is Str = fields.get("text") ?? null { texts = texts + [text] }
                  }
                }
                Err(_) => {}
              }
            }
          }
          Err(_) => {}
        }
      }
    }
    Err(_) => {}
  }
  texts
}

pure token_counts(result: Map[Any]) -> List[Str] {
  var tokens: List[Str] = []
  match (result.get("usage") ?? null).require(Map[Any]) {
    Ok(usage) => {
      for name in USAGE_FIELDS {
        if let value is Int = usage.get(name) ?? null {
          if value >= 0 { tokens = tokens + [f"{name}={value}"] }
        }
      }
    }
    Err(_) => {}
  }
  tokens
}

proc progress(event: Map[Any], kind: Str, start: Int) -> Result[Unit, Error] {
  if kind == "message_end" {
    for text in assistant_texts(event) { api_job.say(text) }
  } else if kind == "tool_execution_start" {
    let elapsed = (time.monotonic()? - start) / 1000000000
    let args = spaced(event.get("args") ?? {})
    let tool = (event.get("toolName") ?? "tool").require(Str) ?? "tool"
    let shown = if args.count_chars() > 240 { args[0..240] } else { args }
    api_job.say(f"> {api_job.two_digits(elapsed / 60)}:{api_job.two_digits(elapsed % 60)} {tool}: {shown}")
  } else if kind == "pi_api.error" {
    let message = (event.get("message") ?? "SDK failure").require(Str) ?? "SDK failure"
    api_job.complain(f"{PROG}: {message}")
  }
  Ok()
}

proc handle_stdout(line: Bytes, key: Str, log: Int, start: Int, job: Job) -> Result[Job, Error] {
  let text = api_job.lossy_text(line).replace(key, with: "[REDACTED]")
  api_job.write_all(log, bytes.from_text(text + "\n"))?
  let invalid = "invalid Pi event; inspect the private log"
  let decoded = json.decode(text) ?? { |failure| fail invalid }
  let event = decoded.require(Map[Any]) ?? { |failure| fail invalid }
  let kind = (event.get("type") ?? null).require(Str) ?? { |failure| fail invalid }
  if job.found { fail "Pi emitted events after its final result" }
  progress(event, kind, start)?
  let failed = job.failed or kind == "pi_api.error"
  if kind == "pi_api.result" { return Ok(Job(failed: failed, found: true, result: event)) }
  Ok(Job(failed: failed, found: false, result: job.result))
}

proc handle_stderr(line: Bytes, key: Str, log: Int) -> Result[Unit, Error] {
  let text = api_job.lossy_text(line).replace(key, with: "[REDACTED]")
  api_job.write_all(log, bytes.from_text(f"{{\"type\": \"pi_api.stderr\", \"text\": {json.encode(text)?}}}\n"))?
  api_job.complain(text)
  Ok()
}

proc pump_events(reader_out: Int, reader_err: Int, log: Int, key: Str, start: Int) -> Result[Job, Error] {
  let empty: Map[Any] = {}
  var job = Job(failed: false, found: false, result: empty)
  var out_lines = api_job.no_lines()
  var err_lines = api_job.no_lines()
  var out_open = true
  var err_open = true
  while out_open or err_open {
    api_job.check_signals()?
    var watched: List[Watch] = []
    if out_open { watched = watched + [{fd: reader_out, events: ["readable"]}] }
    if err_open { watched = watched + [{fd: reader_err, events: ["readable"]}] }
    for ready in unix.poll_fds(watched, timeout: time.millis(200))? {
      let chunk = unix.read_fd(ready.fd, 65536)?
      let stdout = ready.fd == reader_out
      var lines = if stdout { out_lines } else { err_lines }
      if chunk.is_empty() {
        if stdout { out_open = false } else { err_open = false }
        if !lines.partial.is_empty() { lines = api_job.feed(lines, bytes.from_text("\n")) }
      } else {
        if lines.partial.len() + chunk.len() > pi_api.MAX_LINE { fail "Pi output line exceeds 16 MiB" }
        lines = api_job.feed(lines, chunk)
      }
      for line in lines.ready {
        if stdout { job = handle_stdout(line, key, log, start, job)? } else { handle_stderr(line, key, log)? }
      }
      lines = api_job.Lines(ready: [], partial: lines.partial)
      if stdout { out_lines = lines } else { err_lines = lines }
    }
  }
  Ok(job)
}

proc run_job(command: List[Str], overlay: Map[Bytes], log: Path, key: Str, start: Int) -> Result[Outcome, Error] {
  let scratch = fs.tempdir()?
  defer { let _ = try { scratch.close() } }
  let output = api_job.open_fifo(scratch.host_path()?, "stdout")?
  var output_holder = output.holder
  let errors = api_job.open_fifo(scratch.host_path()?, "stderr")?
  var errors_holder = errors.holder
  let sink = unix.open_fd(log, write: true)?
  var descriptor = -1
  defer {
    api_job.close_fd(output.reader)
    api_job.close_fd(errors.reader)
    if output_holder >= 0 { api_job.close_fd(output_holder) }
    if errors_holder >= 0 { api_job.close_fd(errors_holder) }
    if descriptor >= 0 { api_job.close_fd(descriptor) }
    api_job.close_fd(sink)
  }
  descriptor = api_job.key_descriptor(key)?
  var environment = overlay
  environment["PI_CODEX_API_KEY_FD"] = bytes.from_text(f"{descriptor}")
  let argv = pi_api.isolated(command, pi_api.OWN_ENVIRONMENT + ["PI_CODEX_API_KEY_FD"])?
  let started = spawn process.command_argv(argv[0], argv, env: environment, stdin: p"/dev/null", stdout: output.location, stderr: errors.location)
  api_job.close_fd(descriptor)
  descriptor = -1
  api_job.close_fd(output_holder)
  output_holder = -1
  api_job.close_fd(errors_holder)
  errors_holder = -1
  let child = started?
  defer { api_job.stop_group(child) }
  let events = pump_events(output.reader, errors.reader, sink, key, start)?
  let ended = api_job.wait_exit(child)?
  if ended.signal != 0 { fail api_job.INTERRUPT_TAG + api_job.signal_name(ended.signal)? }
  if ended.code != 0 {
    api_job.complain(f"{PROG}: SDK exited with status {ended.code}")
    return Ok(Outcome(code: ended.code, found: events.found, result: events.result))
  }
  if events.failed or !events.found or (events.result.get("success") ?? null) != true {
    api_job.complain(f"{PROG}: no successful final result; inspect the log")
    return Ok(Outcome(code: 1, found: events.found, result: events.result))
  }
  Ok(Outcome(code: 0, found: true, result: events.result))
}

pure cost_text(value: Any) -> Str {
  if let amount is Float = value {
    if amount >= 0.0 { return amount.format(6) }
  } else if let amount is Int = value {
    if amount >= 0 { return amount.float().format(6) }
  }
  "unavailable"
}

proc report(root: Path, log: Path, start: Int, status: Int, outcome: Outcome) -> Result[Int, Error] {
  var code = status
  var changes = ""
  match api_job.git_changes(root) {
    Ok(text) => { changes = text }
    Err(error) => {
      if api_job.interrupted_by(error) != null { return Err(error) }
      api_job.complain(f"{PROG}: final Git summary failed: {error.message}")
      if code == 0 { code = 1 }
    }
  }
  let elapsed = (time.monotonic()? - start) / 1000000000
  api_job.say(f"\n---\n\n{if code == 0 { "completed" } else { "failed" }} | {elapsed / 60}m {elapsed % 60}s")
  let tokens = token_counts(outcome.result)
  api_job.say("reported tokens: " + (if tokens.is_empty() { "unavailable" } else { tokens.join(" ") }))
  let estimate = cost_text(outcome.result.get("cost") ?? null)
  api_job.say(f"Pi model-cost estimate: {if estimate == "unavailable" { estimate } else { "$" + estimate }}; actual charges: see API billing\nlog: {log}\n")
  api_job.say_block(changes)
  Ok(code)
}

proc project_root() -> Result[Path, Error] {
  Ok(process.script_path()?.resolve()?.parent().parent().parent())
}

proc launch(argv: List[Str]) -> Result[Int, Error] {
  let root = project_root()?
  let parsed = pi_api.parse(PROG, [pi_api.help_spec(), pi_api.value_spec("model", ["--model"], [], false), pi_api.value_spec("effort", ["--effort"], EFFORTS, false)], argv)?
  if parsed.help {
    api_job.say(HELP_BODY + "\n\n" + pi_api.FOOTER)
    return Ok(0)
  }
  let model = parsed.values.get("model") ?? pi_api.DEFAULT_MODEL
  if model.trim() == "" { api_job.usage_fail("argument --model: expected a model ID")? }
  let effort = parsed.values.get("effort") ?? pi_api.DEFAULT_EFFORT
  let prompt = api_job.compose_prompt(parsed.prompt)?
  if prompt.trim() == "" { api_job.usage_fail("no prompt entered")? }
  let selected = pi_api.runtime(root)?
  let node = pi_api.node_path()?
  let top = Path(api_job.capture(["git", "rev-parse", "--show-toplevel"])?.trim())
  if api_job.capture(["git", "-C", top.display(), "status", "--porcelain"])? != "" { fail "working tree is not clean; commit or stash first" }
  let scratch = fs.tempdir()?
  defer { let _ = try { scratch.close() } }
  let private = scratch.host_path()?
  let overlay = pi_api.agent_overlay(private)
  let place = pi_api_profile.Place(root:, runtime: selected.path, profile: private, sessions: private / "sessions")
  let setup = pi_api_profile.batch(place, pi_api_profile.Lane(model:, thinking: effort), prompt)?
  let command = [node.display(), fp"{root}/tools/pi/codex-api.mjs".display(), setup.display()]
  let checked = pi_api.preflight(command, overlay)?
  if checked.timed_out { fail "Pi policy preflight timed out; no API job started" }
  if checked.signal != 0 { fail api_job.INTERRUPT_TAG + api_job.signal_name(checked.signal)? }
  if !checked.err.is_empty() { api_job.raw_complain(api_job.lossy_text(checked.err)) }
  if checked.code != 0 or !ready_only(checked.out, model, effort) {
    if let reason = refusal(checked.out) { api_job.complain(f"{PROG}: {reason}") }
    fail "Pi policy preflight failed; no API job started"
  }
  let key = pi_api.vault_key(overlay)?
  let log = api_job.log_path(top, PROG)?
  api_job.complain(f"raw log: {log}")
  let start = time.monotonic()?
  let outcome = run_job(command, overlay, log, key, start)?
  report(top, log, start, outcome.code, outcome)
}

pure refusal(output: Bytes) -> Str? {
  let decoded = json.decode(output.utf8() ?? "") ?? null
  let fields = decoded.require(Map[Any]) ?? { |failure| return null }
  if (fields.get("type") ?? null) != "pi_api.error" { return null }
  (fields.get("message") ?? null).require(Str) ?? null
}

proc ready_only(output: Bytes, model: Str, effort: Str) -> Bool {
  let text = output.utf8() ?? ""
  let lines = text.lines()
  if lines.len() != 1 { return false }
  let decoded = json.decode(lines[0]) ?? { |failure| return false }
  let fields = decoded.require(Map[Any]) ?? { |failure| return false }
  fields.len() == 4 and (fields.get("type") ?? null) == "pi_api.ready" and (fields.get("provider") ?? null) == "openai"
    and (fields.get("model") ?? null) == model and (fields.get("effort") ?? null) == effort
}

api_job.watch_signals()?
match launch(args) {
  Ok(code) => { exit code }
  Err(error) => {
    if let name = api_job.interrupted_by(error) {
      api_job.complain(f"{PROG}: interrupted; partial log and any edits kept")
      let _ = api_job.die_by(name)
      exit 1
    }
    if let message = api_job.usage_message(error) {
      api_job.complain(USAGE)
      api_job.complain(f"{PROG}: error: {message}")
      exit 2
    }
    api_job.complain(f"{PROG}: {error.message}")
    exit 1
  }
}
