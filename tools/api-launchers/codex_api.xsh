##! Run a Codex batch job with a vault API key and a private event log; the entry of the codex-api launcher.

use api_job

const DEFAULT_MODEL = "gpt-6.2-sol"
const SPAWN_MATCHER = "spawn_agent$|^Agent$"
const SPAWN_HOOK_KEY = "/<session-flags>/config.toml:pre_tool_use:0:0"
const API_CONFIG = ["model_provider=\"openai\"", "openai_base_url=\"https://api.openai.com/v1\"", "service_tier=\"default\"",
                    "cli_auth_credentials_store=\"ephemeral\""]
const CODEX_VERSION = rx"^codex-cli ([0-9]+)\.([0-9]+)\.([0-9]+)(\S*)$"
const NEGATIVE_NUMBER = rx"^-([0-9]+|[0-9]*\.[0-9]+)$"
const EFFORTS = ["none", "minimal", "low", "medium", "high", "xhigh", "max", "ultra"]
const VERIFY_SECONDS = 15
const MAX_REPLY_BYTES = 8388608
const USAGE_FIELDS = ["input_tokens", "cached_input_tokens", "cache_write_input_tokens", "output_tokens", "reasoning_output_tokens"]
const TOOL_ITEMS = ["command_execution", "mcp_tool_call", "web_search", "collab_tool_call"]

const USAGE = """
usage: codex-api [-h] [--model MODEL]
                 [--effort {none,minimal,low,medium,high,xhigh,max,ultra}]
                 ...
"""
const HELP = """
usage: codex-api [-h] [--model MODEL]
                 [--effort {none,minimal,low,medium,high,xhigh,max,ultra}]
                 ...

Run Codex non-interactively using CODEX_API_KEY from vault.

positional arguments:
  prompt                prompt words; options precede the prompt; -- ends
                        options

options:
  -h, --help            show this help message and exit
  --model MODEL         model ID (default: gpt-6.2-sol; repository model bans
                        apply)
  --effort {none,minimal,low,medium,high,xhigh,max,ultra}
                        reasoning effort (default: medium; model must support
                        it)

With no prompt, opens $EDITOR (which may include arguments).
Requires Codex 0.173.0+, vault, git, and a clean Git working tree.
Setup: vault set CODEX_API_KEY
Requires an API organization eligible for Codex API-key usage. The monthly API
credits benefit from ChatGPT subscriptions excludes Codex. Canceling that
benefit forfeits its unused promotional credits; ordinary API billing is separate.
Use pi-codex-api with this vault key for direct Responses API coding jobs.

Examples:
  codex-api 'Review and fix the failing tests'
  codex-api --model gpt-6.2-sol --effort high 'Simplify the parser'
  codex-api

Uses the OpenAI API at standard service tier, with approvals and sandboxing
bypassed like claude-api. Keeps your Codex configuration and saved login;
credentials for this invocation are ephemeral. Inherited API keys, alternate
inference URLs, and workload identity settings are ignored for this invocation.
CODEX_HOME is respected. Skill references use Codex syntax: '$skill-name'.

Native subagents default to gpt-6.2-sol/medium. A required tool hook rejects
Astra workers and custom agent roles; use the default role and an explicit
non-Astra model for other workers. Existing saved configuration is unchanged.

Streams messages and tool progress; saves raw JSONL under .work/logs/ (0700,
log files 0600). Reports Codex's token usage, not a dollar estimate or invoice.
There is no dollar budget limit; --budget is rejected. Check API billing for
actual charges, including tool, subagent, and background usage.

Ctrl-C/TERM stops the child, keeping the partial log for diagnosis. A rerun is
a new job; inspect any edits first. A second signal forces immediate exit.
Exit: 0 completed; 1 wrapper/stream failure; 2 invalid options or prompt/editor
failure; otherwise Codex's exit status. Interrupts retain signal death
(130/143 in a shell).

Maintained by Joshua Li: https://github.com/joshuarli/usr
"""

type Options = {help: Bool, model: Str, effort: Str, prompt: List[Str]}
type Hook = {settings: List[Str], digest: Str}
type State = {terminal: Str, usage: Map[Any], last_error: Str}
type Outcome = {code: Int, usage: Map[Any]}
type Reply = {message: Map[Any], lines: api_job.Lines}

pure option_name(token: Str) -> Str {
  if "=" in token { token.split("=", 1)[0] } else { token }
}

pure positional_token(token: Str) -> Bool {
  if token == "" or token == "-" or !token.starts_with("-") { return true }
  if token in ["-h", "--help", "--model", "--effort"] { return false }
  if "=" in token and option_name(token) in ["--model", "--effort", "--help", "-h"] { return false }
  if token.starts_with("-h") and !token.starts_with("--") { return false }
  number_like(token) or " " in token
}

pure number_like(token: Str) -> Bool {
  NEGATIVE_NUMBER.matches(token)
}

pure choices_text() -> Str {
  [f"'{name}'" for name in EFFORTS].join(", ")
}

proc parse(argv: List[Str]) -> Result[Options, Error] {
  var model = DEFAULT_MODEL
  var effort = "medium"
  var seen: List[Str] = []
  var extras: List[Str] = []
  var prompt: List[Str] = []
  var index = 0
  while index < argv.len() {
    let token = argv[index]
    if token == "--" or positional_token(token) {
      prompt = argv[index..]
      break
    }
    let name = option_name(token)
    if token in ["-h", "--help"] { return Ok(Options(help: true, model: model, effort: effort, prompt: [])) }
    if token.starts_with("--help=") or token.starts_with("-h=") {
      api_job.usage_fail(f"argument -h/--help: ignored explicit argument '{token.split("=", 1)[1]}'")?
    }
    if token.starts_with("-h") and !token.starts_with("--") { return Ok(Options(help: true, model: model, effort: effort, prompt: [])) }
    var explicit: Str? = null
    if "=" in token { explicit = token.split("=", 1)[1] }
    if name in ["--model", "--effort"] {
      var value = ""
      if let given = explicit {
        value = given
        index += 1
      } else {
        let following = if index + 1 < argv.len() { argv[index + 1] } else { null }
        let next = following ?? "--"
        if next == "--" or !positional_token(next) { api_job.usage_fail(f"argument {name}: expected one argument")? }
        value = next
        index += 2
      }
      if name == "--effort" and value not in EFFORTS {
        api_job.usage_fail(f"argument --effort: invalid choice: '{value}' (choose from {choices_text()})")?
      }
      if name in seen { api_job.usage_fail(f"{name} may only be given once; see codex-api --help")? }
      seen = seen + [name]
      if name == "--model" { model = value } else { effort = value }
      continue
    }
    extras = extras + [token]
    index += 1
  }
  if !extras.is_empty() { api_job.usage_fail("unrecognized arguments: " + extras.join(" "))? }
  Ok(Options(help: false, model: model, effort: effort, prompt: prompt))
}

proc project_root() -> Result[Path, Error] {
  Ok(process.script_path()?.resolve()?.parent().parent().parent())
}

proc banned_models(root: Path) -> Result[List[Str], Error] {
  let location = fp"{root}/tools/policy/policy.generated.json"
  let policy = json.decode(location.read_text()?)?
  let invalid = f"invalid model policy: {location}"
  let object = policy.require(Map[Any]) ?? { |failure| fail invalid }
  let families = (object.get("bannedModels") ?? null).require(List[Str]) ?? { |failure| fail invalid }
  Ok(families)
}

proc prohibited_model(root: Path, model: Str, worker: Bool) -> Result[Bool, Error] {
  let parts = model.trim().split("/")
  let identifier = parts[parts.len() - 1].lower()
  if worker and "astra" in identifier { return Ok(true) }
  for family in banned_models(root)? {
    if identifier == family or identifier.starts_with(family + "-") { return Ok(true) }
  }
  Ok(false)
}

proc denied(error: Error) -> Int {
  api_job.complain(f"codex-api: spawn denied: {error.message}")
  2
}

proc check_spawn(root: Path) -> Result[Unit, Error] {
  let event = json.decode(io.stdin_text()?)?
  let object = event.require(Map[Any]) ?? { |failure| fail "invalid spawn arguments" }
  let arguments = (object.get("tool_input") ?? null).require(Map[Any]) ?? { |failure| fail "invalid spawn arguments" }
  let role = arguments.get("agent_type") ?? null
  if role != null {
    let name = role.require(Str) ?? { |failure| fail "custom roles are disabled; omit agent_type or use default" }
    if name != "" and name != "default" { fail "custom roles are disabled; omit agent_type or use default" }
  }
  let model = arguments.get("model") ?? null
  if model != null {
    let name = model.require(Str) ?? { |failure| fail "invalid worker model" }
    if name.trim() == "" { fail "invalid worker model" }
    if prohibited_model(root, name, true)? { fail f"prohibited worker model: {name}; Astra workers are disabled" }
  }
  Ok()
}

proc guard_spawn(root: Path) -> Int {
  match check_spawn(root) {
    Ok(_) => 0
    Err(error) => denied(error)
  }
}

type Release = {valid: Bool, numbers: List[Int], suffix: Str}

pure parse_release(version: Str) -> Release {
  let found = CODEX_VERSION.captures(version)
  if found.len() != 5 { return Release(valid: false, numbers: [], suffix: "") }
  let numbers = [found[1].parse_uint() ?? -1, found[2].parse_uint() ?? -1, found[3].parse_uint() ?? -1]
  if -1 in numbers { return Release(valid: false, numbers: [], suffix: "") }
  Release(valid: true, numbers: numbers, suffix: found[4])
}

pure supports_hooks(release: Release) -> Bool {
  if !release.valid { return false }
  let floor = [0, 173, 0]
  for index in range(3) {
    if release.numbers[index] > floor[index] { return true }
    if release.numbers[index] < floor[index] { return false }
  }
  !release.suffix.starts_with("-")
}

proc require_hook_support() -> Result[Unit, Error] {
  let version = api_job.capture(["codex", "--version"])?.trim()
  if supports_hooks(parse_release(version)) { return Ok() }
  fail f"Codex 0.173.0+ is required for the Astra spawn guard (found '{version}'); update codex"
}

proc spawn_guard_config(directory: Path, launcher: Path) -> Result[Hook, Error] {
  let role = fp"{directory}/default.toml"
  role.touch()?
  role.chmod(0o600)?
  role.write("name = \"default\"\ndescription = \"Default worker for Codex API runs.\"\n")?
  let hook_command = api_job.shell_join(["/bin/sh", launcher.display(), "--guard-spawn"])
  let normalized = json.encode({event_name: "pre_tool_use", matcher: SPAWN_MATCHER, hooks: [{type: "command", command: hook_command, timeout: 5, async: false, onFailure: "block"}]})?
  let digest = bytes.from_text(normalized).sha256().hex()
  let settings = [
    "features.hooks=true",
    "agents.default_subagent_model=" + json.encode(DEFAULT_MODEL)?,
    "agents.default_subagent_reasoning_effort=\"medium\"",
    "agents.default.config_file=" + json.encode(role.display())?,
    "agents.default.description=\"Default worker for Codex API runs.\"",
    "hooks.PreToolUse=[{matcher=" + json.encode(SPAWN_MATCHER)? + ",hooks=[{type=\"command\",command=" + json.encode(hook_command)? + ",timeout=5,onFailure=\"block\"}]}]",
    "hooks.state={" + json.encode(SPAWN_HOOK_KEY)? + "={trusted_hash=\"sha256:" + digest + "\"}}",
  ]
  Ok(Hook(settings: settings, digest: "sha256:" + digest))
}

pure config_arguments(settings: List[Str]) -> List[Str] {
  var words: List[Str] = []
  for setting in API_CONFIG + settings { words = words + ["-c", setting] }
  words
}

proc read_reply(reader: Int, state: api_job.Lines, deadline: Int, request_id: Int) -> Result[Reply, Error] {
  var current = state
  let timed_out = "Codex hook verification timed out; no API job started"
  loop {
    if time.monotonic()? >= deadline { fail timed_out }
    api_job.check_signals()?
    if current.ready.is_empty() {
      let left = (deadline - time.monotonic()?) / 1000000
      if let data = api_job.read_ready(reader, if left > 200 { 200 } else if left > 0 { left } else { 1 })? {
        if data.is_empty() { fail "Codex hook verification exited early; check Codex configuration" }
        current = api_job.feed(current, data)
        if current.partial.len() > MAX_REPLY_BYTES { fail "Codex hook verification response is too large" }
      }
      continue
    }
    let first = current.ready[0]
    current = api_job.Lines(ready: current.ready[1..], partial: current.partial)
    let text = first.utf8() ?? { |failure| fail "invalid Codex hook verification response" }
    let decoded = json.decode(text) ?? { |failure| fail "invalid Codex hook verification response" }
    match decoded.require(Map[Any]) {
      Ok(message) => {
        if let number is Int = message.get("id") ?? null {
          if number == request_id { return Ok(Reply(message: message, lines: current)) }
        }
      }
      Err(_) => {}
    }
  }
}

proc send(descriptor: Int, message: Str) -> Result[Unit, Error] {
  api_job.write_all(descriptor, bytes.from_text(message + "\n"))
}

proc request(descriptor: Int, reader: Int, state: api_job.Lines, deadline: Int, identifier: Int, method: Str, params: Str) -> Result[Reply, Error] {
  send(descriptor, f"{{\"id\":{identifier},\"method\":{json.encode(method)?},\"params\":{params}}}")?
  let reply = read_reply(reader, state, deadline, identifier)?
  if "error" in reply.message { fail f"Codex {method} failed; cannot verify the Astra spawn guard" }
  Ok(reply)
}

proc check_hooks(reply: Reply, digest: Str) -> Result[Unit, Error] {
  let result = reply.message.get("result") ?? null
  var entries: List[Map[Any]] = []
  if let object is Map[Any] = result {
    if let groups is List[Any] = object.get("data") ?? null {
      for section in groups {
        let invalid = "invalid Codex hook verification response"
        let members = section.require(Map[Any]) ?? { |failure| fail invalid }
        let hooks = (members.get("hooks") ?? null).require(List[Any]) ?? { |failure| fail invalid }
        for hook in hooks {
          if let entry is Map[Any] = hook { entries = entries + [entry] }
        }
      }
    }
  }
  let matches = [entry for entry in entries if (entry.get("key") ?? null) == SPAWN_HOOK_KEY]
  let inactive = "Astra spawn guard is inactive, untrusted, or incompatible; no API job started"
  if matches.len() != 1 { fail inactive }
  if (matches[0].get("enabled") ?? null) != true or (matches[0].get("trustStatus") ?? null) != "trusted" or (matches[0].get("currentHash") ?? null) != digest { fail inactive }
  Ok()
}

proc verify_spawn_guard(hook: Hook) -> Result[Unit, Error] {
  let scratch = fs.tempdir()?
  defer { let _ = try { scratch.close() } }
  let directory = scratch.host_path()?
  let responses = api_job.open_fifo(directory, "responses")?
  var holder = responses.holder
  var probe = -1
  var writer = -1
  defer {
    api_job.close_fd(responses.reader)
    if holder >= 0 { api_job.close_fd(holder) }
    if probe >= 0 { api_job.close_fd(probe) }
    if writer >= 0 { api_job.close_fd(writer) }
  }
  let requests = fp"{directory}/requests"
  fs.mkfifo(requests, 0o600)?
  probe = unix.open_fd(requests, nonblock: true)?
  writer = unix.open_fd(requests, write: true, nonblock: true)?
  let argv = api_job.without_environment(["codex", "--no-daemon", "app-server", "--stdio"] + config_arguments(hook.settings), api_job.API_ENVIRONMENT)
  let started = spawn process.command_argv(argv[0], argv, stdin: requests, stdout: responses.location, stderr: p"/dev/null")
  api_job.close_fd(holder)
  holder = -1
  let child = started?
  defer { api_job.stop_group(child) }
  let deadline = time.monotonic()? + VERIFY_SECONDS * 1000000000
  let initialized = request(writer, responses.reader, api_job.no_lines(), deadline, 1, "initialize",
                            "{\"clientInfo\":{\"name\":\"codex-api\",\"version\":\"1\"},\"capabilities\":{\"experimentalApi\":true}}")?
  api_job.close_fd(probe)
  probe = -1
  send(writer, "{\"method\":\"initialized\"}")?
  let cwd = json.encode(fs.cwd()?.display())?
  let hooks = request(writer, responses.reader, initialized.lines, deadline, 2, "hooks/list", f"{{\"cwds\":[{cwd}]}}")?
  check_hooks(hooks, hook.digest)
}

proc compose_prompt(words: List[Str]) -> Result[Str, Error] {
  let given = if !words.is_empty() and words[0] == "--" { words[1..] } else { words }
  if !given.is_empty() { return Ok(given.join(" ")) }
  let command = env.get("EDITOR") ?? ""
  let editor = process.argv_words(command) ?? { |failure| fail api_job.USAGE_TAG + "No closing quotation" }
  if editor.is_empty() { api_job.usage_fail("EDITOR is not set; set EDITOR to compose a prompt")? }
  let scratch = fs.tempdir()?
  defer { let _ = try { scratch.close() } }
  let prompt = fp"{scratch.host_path()?}/prompt.txt"
  prompt.touch()?
  prompt.chmod(0o600)?
  let finished = api_job.foreground(editor + [prompt.display()], false)?
  if finished.code != 0 or finished.signal != 0 { api_job.usage_fail("editor failed; no prompt was sent")? }
  let text = prompt.read_text() ?? { |failure| fail api_job.USAGE_TAG + failure.message }
  Ok(text)
}

proc directory_kind(directory: Path) -> Str {
  match fs.stat(directory, follow_symlinks: false) {
    Ok(entry) => entry.kind
    Err(_) => ""
  }
}

proc log_path(root: Path) -> Result[Path, Error] {
  let work = fp"{root}/.work"
  let logs = fp"{root}/.work/logs"
  for directory in [work, logs] {
    let kind = directory_kind(directory)
    if kind == "symlink" { fail f"refusing symlinked log directory: {directory}" }
    if kind == "" {
      directory.mkdir()?
      directory.chmod(0o700)?
    }
  }
  logs.chmod(0o700)?
  let exclude = fp"{api_job.capture(["git", "rev-parse", "--path-format=absolute", "--git-path", "info/exclude"])?.trim()}"
  exclude.parent().mkdir(true)?
  let existing = if directory_kind(exclude) == "" { "" } else { exclude.read_text()? }
  if ".work/" not in existing.lines() {
    exclude.write(existing + (if existing != "" and !existing.ends_with("\n") { "\n" } else { "" }) + ".work/\n")?
  }
  let stamp = time.format(time.now() * 1000000, "%Y%m%dT%H%M%S")?
  let sibling = fs.temp_sibling(fp"{logs}/codex-api")?
  let suffix = sibling.name().split(".")[2]
  let log = fp"{logs}/codex-api-{stamp}-{suffix}.jsonl"
  log.touch()?
  log.chmod(0o600)?
  Ok(log)
}

pure compact(value: Any) -> Str {
  json.encode(value) ?? "null"
}

proc progress(event: Map[Any], kind: Str, start: Int) -> Result[Unit, Error] {
  let item = event.get("item") ?? null
  if let fields is Map[Any] = item {
    let item_type = (fields.get("type") ?? null).require(Str) ?? ""
    if kind == "item.completed" and item_type == "agent_message" {
      let message = (fields.get("text") ?? "").require(Str) ?? ""
      api_job.say(message)
    } else if kind == "item.started" and item_type in TOOL_ITEMS {
      let detail = if "command" in fields { fields.get("command") ?? null } else if "tool" in fields { fields.get("tool") ?? null } else { fields.get("query") ?? "" }
      let elapsed = (time.monotonic()? - start) / 1000000000
      let text = compact(detail)
      let shown = if text.count_chars() > 240 { text[0..240] } else { text }
      api_job.say(f"> {api_job.two_digits(elapsed / 60)}:{api_job.two_digits(elapsed % 60)} {item_type}: {shown}")
    } else if kind == "item.completed" and item_type == "file_change" {
      api_job.say(f"> file_change: {compact(fields.get("changes") ?? [])}")
    } else if kind == "item.completed" {
      let code = fields.get("exit_code") ?? null
      var failed = (fields.get("status") ?? null) == "failed"
      if !failed and code != null { failed = code != 0 }
      if failed {
        let shown = if "exit_code" in fields { compact(code) } else { "unknown" }
        api_job.say(f"> tool failed: {item_type} (exit {shown})")
      }
    }
  }
  Ok()
}

pure failure_message(value: Any) -> Str {
  var current = value
  for _ in range(8) {
    if let text is Str = current {
      let decoded = json.decode(text) ?? { |failure| return text }
      if let object is Map[Any] = decoded { current = object } else { return text }
    } else if let object is Map[Any] = current {
      if (object.get("code") ?? null) == "codex_byok_restricted_by_api_credit_promo" {
        return """
OpenAI rejected this organization for Codex API-key usage (codex_byok_restricted_by_api_credit_promo).
The monthly API credits benefit from ChatGPT subscriptions excludes Codex.
Use pi-codex-api with this key for coding jobs on the ordinary Responses API.
Use normal ChatGPT-signed-in Codex, or a key from an eligible API organization that is not enrolled in the benefit.
Canceling the benefit forfeits its unused promotional credits. Details: https://help.openai.com/en/articles/20001626
"""
      }
      if "error" in object { current = object.get("error") ?? null } else if "message" in object { current = object.get("message") ?? null } else { break }
    } else {
      break
    }
  }
  compact(current)
}

pure signal_name(number: Int) -> Result[Str, Error] {
  for entry in process.signals() {
    if entry.number == number { return Ok(entry.name) }
  }
  fail f"unknown signal {number}"
}

proc handle_line(line: Bytes, state: State, start: Int) -> Result[State, Error] {
  let text = line.utf8() ?? { |failure| fail "invalid Codex JSONL; raw event saved in log" }
  let decoded = json.decode(text) ?? { |failure| fail "invalid Codex JSONL; raw event saved in log" }
  let event = decoded.require(Map[Any]) ?? { |failure| fail "invalid Codex event; raw event saved in log" }
  let kind = (event.get("type") ?? null).require(Str) ?? { |failure| fail "invalid Codex event; raw event saved in log" }
  progress(event, kind, start)?
  var last_error = state.last_error
  if kind in ["error", "turn.failed"] {
    let source = if "error" in event { event.get("error") ?? null } else if "message" in event { event.get("message") ?? null } else { kind }
    let message = failure_message(source)
    if message != last_error {
      api_job.complain(f"codex-api: {message}")
      last_error = message
    }
  }
  var terminal = state.terminal
  var usage = state.usage
  if kind in ["turn.started", "turn.completed", "turn.failed", "error"] {
    terminal = kind
    match (event.get("usage") ?? null).require(Map[Any]) {
      Ok(reported) => { usage = reported }
      Err(_) => {}
    }
  }
  Ok(State(terminal: terminal, usage: usage, last_error: last_error))
}

proc stream_events(child: ProcessHandle, reader: Int, log: Int, start: Int) -> Result[State, Error] {
  let empty: Map[Any] = {}
  var state = State(terminal: "", usage: empty, last_error: "")
  var lines = api_job.no_lines()
  var finished = false
  while !finished {
    api_job.check_signals()?
    if let chunk = api_job.read_ready(reader, 200)? {
      if chunk.is_empty() {
        finished = true
      } else {
        api_job.write_all(log, chunk)?
        lines = api_job.feed(lines, chunk)
        for line in lines.ready { state = handle_line(line, state, start)? }
        lines = api_job.Lines(ready: [], partial: lines.partial)
      }
    }
  }
  if !lines.partial.is_empty() { state = handle_line(lines.partial, state, start)? }
  Ok(state)
}

proc run_job(argv: List[Str], key: Str, log: Path, start: Int) -> Result[Outcome, Error] {
  let scratch = fs.tempdir()?
  defer { let _ = try { scratch.close() } }
  let output = api_job.open_fifo(scratch.host_path()?, "events")?
  var holder = output.holder
  let sink = unix.open_fd(log, write: true)?
  defer {
    api_job.close_fd(output.reader)
    if holder >= 0 { api_job.close_fd(holder) }
    api_job.close_fd(sink)
  }
  let overlay: Map[Bytes] = {CODEX_API_KEY: bytes.from_text(key)}
  let started = spawn process.command_argv(argv[0], argv, env: overlay, stdin: p"/dev/null", stdout: output.location)
  api_job.close_fd(holder)
  holder = -1
  let child = started?
  defer { api_job.stop_group(child) }
  let state = stream_events(child, output.reader, sink, start)?
  let ended = api_job.wait_exit(child)?
  if ended.signal != 0 { fail api_job.INTERRUPT_TAG + signal_name(ended.signal)? }
  if ended.code != 0 {
    api_job.complain(f"codex-api: Codex exited with status {ended.code}")
    return Ok(Outcome(code: ended.code, usage: state.usage))
  }
  if state.terminal != "turn.completed" {
    api_job.complain("codex-api: no successful final turn event; inspect the log")
    return Ok(Outcome(code: 1, usage: state.usage))
  }
  Ok(Outcome(code: 0, usage: state.usage))
}

proc report(root: Path, log: Path, start: Int, status: Int, usage: Map[Any]) -> Result[Int, Error] {
  var code = status
  var changes = ""
  let summary = try {
    let short = api_job.capture(["git", "-C", root.display(), "status", "--short"])?
    let stat = api_job.capture(["git", "-C", root.display(), "diff", "--stat"])?
    short + stat
  }
  match summary {
    Ok(text) => { changes = text }
    Err(error) => {
      if api_job.interrupted_by(error) != null { return Err(error) }
      api_job.complain(f"codex-api: final Git summary failed: {error.message}")
      if code == 0 { code = 1 }
    }
  }
  let elapsed = (time.monotonic()? - start) / 1000000000
  api_job.say(f"\n---\n\n{if code == 0 { "completed" } else { "failed" }} | {elapsed / 60}m {elapsed % 60}s")
  var tokens: List[Str] = []
  for name in USAGE_FIELDS {
    if let value is Int = usage.get(name) ?? null {
      if value >= 0 { tokens = tokens + [f"{name}={value}"] }
    }
  }
  api_job.say("reported tokens: " + (if tokens.is_empty() { "unavailable" } else { tokens.join(" ") }))
  api_job.say(f"cost: not reported by Codex; see API billing\nlog: {log}\n")
  if changes != "" { api_job.say(changes.byte_slice(0, length: changes.byte_len() - (if changes.ends_with("\n") { 1 } else { 0 }))) }
  Ok(code)
}

proc job(argv: List[Str]) -> Result[Int, Error] {
  let root = project_root()?
  let options = parse(argv)?
  if options.help {
    api_job.say(HELP)
    return Ok(0)
  }
  if options.model.trim() == "" { api_job.usage_fail("--model cannot be empty")? }
  if prohibited_model(root, options.model, false)? { api_job.usage_fail(f"prohibited model: {options.model}")? }
  let prompt = compose_prompt(options.prompt)?
  if prompt.trim() == "" { api_job.usage_fail("no prompt entered")? }
  require_hook_support()?
  if "CODEX_API_KEY" not in api_job.capture(["vault", "ls"])?.lines() { fail "no CODEX_API_KEY in vault (vault set CODEX_API_KEY)" }
  let top = Path(api_job.capture(["git", "rev-parse", "--show-toplevel"])?.trim())
  if api_job.capture(["git", "-C", top.display(), "status", "--porcelain"])? != "" { fail "working tree is not clean; commit or stash first" }
  let scratch = fs.tempdir()?
  defer { let _ = try { scratch.close() } }
  let launcher = fp"{root}/dotfiles/base/.local/bin/codex-api"
  let hook = spawn_guard_config(scratch.host_path()?, launcher)?
  verify_spawn_guard(hook)?
  let fetched = api_job.foreground(api_job.without_environment(["vault", "get", "CODEX_API_KEY"], api_job.API_ENVIRONMENT), true)?
  if fetched.signal != 0 { fail api_job.INTERRUPT_TAG + signal_name(fetched.signal)? }
  if fetched.code != 0 { fail f"vault get CODEX_API_KEY failed (exit {fetched.code})" }
  var raw = fetched.output.utf8() ?? { |failure| fail "vault contains an empty or invalid CODEX_API_KEY" }
  if raw.ends_with("\n") { raw = raw.byte_slice(0, length: raw.byte_len() - 1) }
  if raw.trim() == "" or "\x00" in raw { fail "vault contains an empty or invalid CODEX_API_KEY" }
  let log = log_path(top)?
  api_job.complain(f"raw log: {log}")
  let start = time.monotonic()?
  let keep = [name for name in api_job.API_ENVIRONMENT if name != "CODEX_API_KEY"]
  let command = api_job.without_environment(["codex", "--no-daemon", "exec", "--json", "--color", "never", "--dangerously-bypass-approvals-and-sandbox",
                                              "--model", options.model, "-c", "model_reasoning_effort=" + json.encode(options.effort)?] +
                                             config_arguments(hook.settings) + ["--", prompt], keep)
  let outcome = run_job(command, raw, log, start)?
  report(top, log, start, outcome.code, outcome.usage)
}

if args == ["--guard-spawn"] {
  match project_root() {
    Ok(root) => { exit guard_spawn(root) }
    Err(error) => { exit denied(error) }
  }
}
api_job.watch_signals()?
match job(args) {
  Ok(code) => { exit code }
  Err(error) => {
    if let name = api_job.interrupted_by(error) {
      api_job.complain("codex-api: interrupted; partial log and any edits kept")
      let _ = api_job.die_by(name)
      exit 1
    }
    if let message = api_job.usage_message(error) {
      api_job.complain(USAGE)
      api_job.complain(f"codex-api: error: {message}")
      exit 2
    }
    api_job.complain(f"codex-api: {error.message}")
    exit 1
  }
}
