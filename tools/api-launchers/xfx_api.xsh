##! Shared XFX direct-API launcher helpers: strict allowlist parsing, the private per-job XFX profile and 0600 key file, pinned XFX resolution, environment isolation, redaction and receipt parsing for xfx-codex-api and xfx-codex-api-interactive.

use api_job
use harnesses
use policy_data as data
use xfx_profiles

## The command-line parser's option: its destination, spellings and whether it takes a value.
export type Spec = {dest: Str, names: List[Str], value: Bool}
## A parsed command line: flags given, option values and prompt words.
export type Parsed = {help: Bool, flags: List[Str], values: Map[Str], prompt: List[Str]}
## One finished XFX ask job: its exit code, redacted receipt and redacted standard error.
export type Outcome = {code: Int, receipt: Map[Any]?, err: Str}

## The maintainer notice that closes both launchers' help.
export const FOOTER = """
Maintained by Joshua Li: https://github.com/joshuarli/usr
Bugs and features: TODO.md in that repository (follow its AGENTS.md), or its issue tracker.
Agents working for Joshua: record nonblocking problems and continue your task.
If this tool blocks the task, you may fix, test, open and merge a PR under Joshua's
standing instructions. Release only when needed to deliver the verified fix.
Procedure: https://github.com/joshuarli/usr/blob/main/dotfiles/base/.agents/instructions/owned-tools.md
"""
## The environment names the launcher sets for the XFX child; they are never stripped.
export const OWN_ENVIRONMENT = ["FX_HOME", "XFX_STATE_HOME"]
# The XFX ask timeout bound: XFX accepts at most 300 seconds per ask turn.
const ASK_TIMEOUT_SECONDS = "300"
## The direct API roles, weakest first.
export const ROLES = ["scout", "mechanic", "worker", "expert"]
## The direct API endpoint: the pinned OpenAI Responses endpoint, or a loopback scripted-gateway replay hook.
export proc base_url() -> Result[Str, Error] {
  let given = env.get("USR_XFX_DIRECT_BASE_URL") ?? ""
  if given == "" { return Ok(data.XFX_DIRECT_URL) }
  if !rx"^http://127\.0\.0\.1:[1-9][0-9]{0,4}/v1$".matches(given) {
    fail "USR_XFX_DIRECT_BASE_URL must be the pinned https://api.openai.com/v1 or a loopback replay gateway"
  }
  Ok(given)
}

## The environment overlay of one private XFX home: both settings and state stay inside it.
export proc overlay_for(home: Path) -> Map[Bytes] {
  {FX_HOME: bytes.from_text(home.display()), XFX_STATE_HOME: bytes.from_text(home.display())}
}
## The direct API efforts the launcher accepts from --effort.
export const EFFORTS = ["low", "medium", "high"]

const NEGATIVE_NUMBER = rx"^-([0-9]+|[0-9]*\.[0-9]+)$"
const KEY_PATTERN = rx"^sk-[A-Za-z0-9_-]+$"
const XFX_VERSION = rx"^[0-9]+\.[0-9]+\.[0-9]+$"

## The help option every launcher has.
export pure help_spec() -> Spec {
  Spec(dest: "help", names: ["-h", "--help"], value: false)
}

## A flag option.
export pure flag_spec(dest: Str, names: List[Str]) -> Spec {
  Spec(dest: dest, names: names, value: false)
}

## An option with one value.
export pure value_spec(dest: Str, names: List[Str]) -> Spec {
  Spec(dest: dest, names: names, value: true)
}

pure find_name(specs: List[Spec], name: Str) -> Int {
  var index = 0
  for spec in specs {
    if name in spec.names { return index }
    index += 1
  }
  -1
}

pure option_kind(specs: List[Spec], word: Str) -> Bool {
  if word == "" or !word.starts_with("-") { return false }
  if find_name(specs, word) >= 0 { return true }
  if word.count_chars() == 1 { return false }
  if "=" in word {
    let parts = word.split("=", 1)
    return find_name(specs, parts[0]) >= 0
  }
  if !word.starts_with("--") { return find_name(specs, word[0..2]) >= 0 }
  if NEGATIVE_NUMBER.matches(word) or " " in word { return false }
  true
}

pure value_word(word: Str) -> Bool {
  !word.starts_with("-") or word.count_chars() == 1 or NEGATIVE_NUMBER.matches(word) or " " in word
}

## Parse argv as the direct launcher's options plus trailing prompt words.
export proc parse(prog: Str, specs: List[Spec], argv: List[Str]) -> Result[Parsed, Error] {
  let empty: Map[Str] = {}
  var seen: List[Str] = []
  var flags: List[Str] = []
  var values = empty
  var prompt: List[Str] = []
  var literal = false
  var index = 0
  while index < argv.len() {
    let word = argv[index]
    if literal {
      prompt = prompt + [word]
      index += 1
      continue
    }
    if word == "--" {
      literal = true
      index += 1
      continue
    }
    if !option_kind(specs, word) {
      prompt = prompt + [word]
      index += 1
      continue
    }
    var name = word
    var explicit: Str? = null
    if "=" in word and find_name(specs, word) < 0 {
      let parts = word.split("=", 1)
      name = parts[0]
      explicit = parts[1]
    }
    var found = find_name(specs, name)
    if found < 0 and !word.starts_with("--") and word.count_chars() > 2 and find_name(specs, word[0..2]) >= 0 {
      found = find_name(specs, word[0..2])
      name = word[0..2]
      explicit = word[2..]
    }
    if found < 0 {
      api_job.usage_fail(f"unrecognized arguments: {word}")?
    }
    let spec = specs[found]
    if spec.dest in seen {
      api_job.usage_fail(f"{name} may be supplied only once; see {prog} --help")?
    }
    seen = seen + [spec.dest]
    if spec.dest == "help" { return Ok(Parsed(help: true, flags: [], values: empty, prompt: [])) }
    if spec.value {
      var value = ""
      if let given = explicit {
        value = given
        index += 1
      } else {
        if index + 1 >= argv.len() or !value_word(argv[index + 1]) {
          api_job.usage_fail(f"argument {name}: expected one argument")?
        }
        value = argv[index + 1]
        index += 2
      }
      values[spec.dest] = value
    } else {
      if explicit != null {
        api_job.usage_fail(f"argument {name}: ignored explicit argument")?
      }
      flags = flags + [spec.dest]
      index += 1
    }
  }
  Ok(Parsed(help: false, flags:, values:, prompt:))
}

## The switches a direct launcher requires: the retained direct-route switch and the XFX harness.
export proc check_switches(root: Path) -> Result[Unit, Error] {
  let switches = harnesses.read_switches(root)?
  if !harnesses.enabled(switches, "pi-codex-api") { fail "the direct OpenAI API-credit route is disabled in harnesses.json (pi-codex-api: false)" }
  if !harnesses.enabled(switches, "xfx") { fail "XFX is disabled in usr/harnesses.json" }
  Ok()
}

## The pinned XFX version the launcher requires.
export pure pinned_version() -> Str {
  data.XFX_WORKER_RUNTIME_VERSION
}

proc is_regular(location: Path) -> Bool {
  match fs.stat(location, follow_symlinks: true) {
    Ok(info) => info.kind == "file"
    Err(_) => false
  }
}

# The environment names to strip from an XFX child: inherited OpenAI, Codex, Pi, Azure, Anthropic, FX and XFX settings plus Node preload paths and the terminal resume token, except the keep names.
proc ignored_names(keep: List[Str]) -> Result[List[Str], Error] {
  var names: List[Str] = []
  for entry in env.entries()? {
    match entry.name.utf8() {
      Ok(name) => {
        let prefixed = name.starts_with("OPENAI_") or name.starts_with("CODEX_") or name.starts_with("PI_") or
          name.starts_with("AZURE_OPENAI_") or name.starts_with("ANTHROPIC_") or name.starts_with("FX_") or name.starts_with("XFX_")
        if (prefixed or name in ["NODE_OPTIONS", "NODE_PATH", "OSC7577_TOKEN"]) and name not in keep { names = names + [name] }
      }
      Err(_) => {}
    }
  }
  Ok(names)
}

## argv run with every ignored inherited name stripped, keeping the names in keep.
export proc isolated(argv: List[Str], keep: List[Str]) -> Result[List[Str], Error] {
  Ok(api_job.without_environment(argv, ignored_names(keep)?))
}

## The direct API model allowlist, one line per model, for --list-models without opening vault.
export pure model_list() -> Str {
  var lines: List[Str] = []
  for entry in data.XFX_DIRECT_MODELS {
    let moods = [f"{effort}" for effort in entry.efforts].join(", ")
    let suffix = if entry.model == data.XFX_DIRECT_EXPERT_MODEL { " (expert role only)" } else { "" }
    lines = lines + [f"openai/{entry.model} {moods}{suffix}"]
  }
  lines.join("\n")
}

## The strict allowlist check: a known model, one of its admitted efforts, and Astra only as the expert pin at medium.
export proc select_lane(role: Str, model: Str, effort: Str) -> Result[Unit, Error] {
  if data.banned(model, data.BANNED_MODELS) { fail f"prohibited model family: {model}" }
  let efforts = data.xfx_direct_efforts(model)
  if efforts == [] { fail f"model {model} is outside the direct OpenAI allowlist; list allowed models with --list-models" }
  if model == data.XFX_DIRECT_EXPERT_MODEL and (role != "expert" or effort != f"{data.XFX_DIRECT_EXPERT_EFFORT}") {
    fail f"{model} is admitted only as the pinned expert model at {data.XFX_DIRECT_EXPERT_EFFORT}"
  }
  if effort not in [f"{each}" for each in efforts] {
    fail f"{model} does not admit effort {effort}; choose from {[f"'{each}'" for each in efforts].join(", ")}"
  }
  Ok()
}

## The role's pinned lane from the typed policy.
export proc role_pin(role: Str) -> Result[data.XfxPin, Error] {
  if role not in ROLES { fail f"unknown role: {role}" }
  Ok(data.pins().xfx.direct.roles[role])
}

## Resolve the pinned XFX executable and verify its version without opening vault.
export proc binary(overlay: Map[Bytes]) -> Result[Path, Error] {
  let given = env.get("USR_XFX_EXEC") ?? ""
  let candidate = if given != "" {
    if !given.starts_with("/") { fail "USR_XFX_EXEC must be absolute" }
    Path(given)
  } else {
    match process.which("xfx") {
      Ok(found) => found
      Err(_) => fail "xfx is not on PATH; run sh sync tools xfx"
    }
  }
  if !is_regular(candidate) { fail f"xfx executable is missing: {candidate.display()}" }
  let scratch = fs.tempdir()?
  defer { let _ = try { scratch.close() } }
  let out = fp"{scratch.host_path()?}/version"
  let err = fp"{scratch.host_path()?}/version.err"
  let argv = isolated([candidate.display(), "--version"], [])?
  let started = spawn process.command_argv(argv[0], argv, env: overlay, stdin: p"/dev/null", stdout: out, stderr: err)
  let child = started?
  defer { api_job.stop_group(child) }
  let ended = api_job.wait_exit(child)?
  if ended.signal != 0 { fail api_job.INTERRUPT_TAG + api_job.signal_name(ended.signal)? }
  let text = (out.read_text() ?? "").trim()
  if ended.code != 0 or !XFX_VERSION.matches(text) {
    let detail = (err.read_text() ?? "").trim()
    var message = f"xfx --version failed; the pinned XFX {pinned_version()} is required"
    if detail != "" { message = message + f": {detail}" }
    fail message
  }
  if text != pinned_version() { fail f"xfx must be the pinned XFX {pinned_version()}; found {text}" }
  Ok(candidate)
}

## Read CODEX_API_KEY from vault in the foreground, so vault keeps the terminal, and check its shape; the key is never printed.
export proc vault_key(overlay: Map[Bytes]) -> Result[Str, Error] {
  let fetched = api_job.foreground(isolated(["vault", "get", "CODEX_API_KEY"], OWN_ENVIRONMENT)?, true, overlay)?
  if fetched.signal != 0 { fail api_job.INTERRUPT_TAG + api_job.signal_name(fetched.signal)? }
  if fetched.code != 0 { fail f"vault get CODEX_API_KEY failed (exit {fetched.code})" }
  var text = fetched.output.utf8() ?? { |failure| fail "vault CODEX_API_KEY must be a nonempty sk- API key; run vault set CODEX_API_KEY" }
  if text.ends_with("\n") { text = text[0..text.count_chars() - 1] }
  if text.count_chars() > 4096 or !KEY_PATTERN.matches(text) { fail "vault CODEX_API_KEY must be a nonempty sk- API key; run vault set CODEX_API_KEY" }
  Ok(text)
}

## Replace the key in captured text.
export pure redact(text: Str, key: Str) -> Str {
  text.replace(key, with: "[REDACTED]")
}

## The private direct profile for one job: the selected role's tools, permissions, allowlist and subagent pin with the real key file path.
export proc profile_text(pins: data.Pins, role: Str, model: Str, effort: Str, base_url: Str, key_path: Str, interactive: Bool, headless: Bool, child_model: Str, child_effort: Str) -> Result[Str, Error] {
  let provider = f"{pins.xfx.profiles[data.XFX_DIRECT_PROFILE].provider}"
  var doc: Any = json.decode(xfx_profiles.settings(pins, data.XFX_DIRECT_PROFILE)?)?.require(Map[Any])?
  doc = json.set(doc, ["providers", provider, "base_url"], base_url)?
  doc = json.set(doc, ["providers", provider, "auth", "path"], key_path)?
  doc = json.set(doc, ["models", provider], model)?
  doc = json.set(doc, ["effort"], effort)?
  doc = json.set(doc, ["tools"], xfx_profiles.direct_role_tools(role))?
  doc = json.set(doc, ["permission"], xfx_profiles.direct_permissions(role, headless))?
  doc = json.set(doc, ["interactive"], interactive)?
  let metadata = json.get(doc, ["providers", provider, "model_metadata"], null).require(Map[Any])?
  var selected: Map[Any] = {}
  for entry in pins.xfx.direct.models {
    if entry.model in metadata and (role == "expert" or entry.model != data.XFX_DIRECT_EXPERT_MODEL) {
      selected[entry.model] = metadata[entry.model]
    }
  }
  doc = json.set(doc, ["providers", provider, "model_metadata"], selected)?
  if role == "scout" {
    doc = json.remove(doc, ["subagent"])?
  } else {
    let route: Map[Any] = {provider: provider, model: child_model, effort: child_effort}
    let subagent: Map[Any] = {model: child_model, effort: child_effort, max_steps: data.XFX_SUBAGENT_MAX_STEPS, timeout_seconds: data.XFX_SUBAGENT_TIMEOUT_SECONDS, routes: [route]}
    doc = json.set(doc, ["subagent"], subagent)?
  }
  Ok(json.encode(doc, pretty: true)? + "\n")
}

## An empty environment overlay.
export pure no_overlay() -> Map[Bytes] {
  let empty: Map[Bytes] = {}
  empty
}

## Write the 0600 key file and the 0600 private settings for one job; both live in the private 0700 directory.
export proc write_private(home: Path, key: Str, settings_text: Str) -> Result[Path, Error] {
  let key_path = home / data.XFX_DIRECT_KEY_FILE
  key_path.write(key, mode: 0o600)?
  (home / "settings.json").write(settings_text, mode: 0o600)?
  Ok(key_path)
}

## The argv of one XFX ask turn: JSON receipt, model and effort passed for XFX's own allowlist check, and one prompt word after the option terminator.
export pure ask_argv(binary: Path, model: Str, effort: Str, prompt: Str, save: Bool) -> List[Str] {
  var argv: List[Str] = [binary.display(), "ask", "--json"]
  if !save { argv = argv + ["--no-save"] }
  argv = argv + ["--model", model, "--effort", effort, "--timeout", ASK_TIMEOUT_SECONDS,
    "--config", f"max_agent_steps={data.XFX_DIRECT_MAX_AGENT_STEPS}", "--", prompt]
  argv
}

pure last_json_object(text: Str) -> Map[Any]? {
  let lines = [line for line in text.lines() if line.trim() != ""]
  if lines.is_empty() { return null }
  let decoded = json.decode(lines[-1].trim()) ?? null
  if decoded == null { return null }
  match decoded.require(Map[Any]) {
    Ok(fields) => fields,
    Err(_) => null,
  }
}

## Run one XFX ask turn, capture and redact its streams, optionally write the private JSON-lines log, and parse its receipt. The caller passes the already-isolated argv.
export proc run_ask(argv: List[Str], overlay: Map[Bytes], key: Str, log: Path?) -> Result[Outcome, Error] {
  let scratch = fs.tempdir()?
  defer { let _ = try { scratch.close() } }
  let out = fp"{scratch.host_path()?}/stdout"
  let err = fp"{scratch.host_path()?}/stderr"
  let started = spawn process.command_argv(argv[0], argv, env: overlay, stdin: p"/dev/null", stdout: out, stderr: err)
  let child = started?
  defer { api_job.stop_group(child) }
  let ended = api_job.wait_exit(child)?
  if ended.signal != 0 { fail api_job.INTERRUPT_TAG + api_job.signal_name(ended.signal)? }
  let stdout_text = redact(out.read_text() ?? "", key)
  let stderr_text = redact(err.read_text() ?? "", key)
  if let location = log {
    var lines = ""
    for line in stdout_text.lines() {
      if line.trim() != "" { lines = lines + json.encode({type: "xfx_api.stdout", text: line})? + "\n" }
    }
    for line in stderr_text.lines() {
      if line.trim() != "" { lines = lines + json.encode({type: "xfx_api.stderr", text: line})? + "\n" }
    }
    location.write(lines, mode: 0o600)?
  }
  let receipt = last_json_object(stdout_text)
  let code = if ended.code != 0 {
    ended.code
  } else if let found = receipt {
    if (found.get("exit_code") ?? null) == 0 { 0 } else { 1 }
  } else { 1 }
  Ok(Outcome(code:, receipt:, err: stderr_text))
}

# The receipt's usage tokens in the report's shape, or unavailable when XFX reported none.
pure token_text(receipt: Map[Any]?) -> Str {
  guard let found = receipt else { return "unavailable" }
  let usage = match (found.get("usage") ?? null).require(Map[Any]) {
    Ok(value) => value
    Err(_) => { return "unavailable" }
  }
  if usage.is_empty() { return "unavailable" }
  var parts: List[Str] = []
  let fields: List[List[Str]] = [
    ["input_tokens", "input"], ["output_tokens", "output"], ["cache_read_tokens", "cacheRead"], ["cache_write_tokens", "cacheWrite"],
  ]
  for pair in fields {
    match (usage.get(pair[0]) ?? null).require(Int) {
      Ok(value) => { parts = parts + [f"{pair[1]}={value}"] }
      Err(_) => {}
    }
  }
  if parts.is_empty() { return "unavailable" }
  parts.join(" ")
}

## The receipt's error message, or null.
export pure receipt_error(receipt: Map[Any]?) -> Str? {
  guard let found = receipt else { return null }
  for name in ["error", "message"] {
    match (found.get(name) ?? null).require(Str) {
      Ok(value) => { return value when value != "" }
      Err(_) => {}
    }
  }
  null
}

## Print the batch report and return its exit code; a Git summary failure makes a successful job fail.
export proc report(top: Path, log: Path, start: Int, key: Str, outcome: Outcome) -> Result[Int, Error] {
  var code = outcome.code
  var changes = ""
  match api_job.git_changes(top) {
    Ok(text) => { changes = text }
    Err(error) => {
      if api_job.interrupted_by(error) != null { return Err(error) }
      api_job.complain(f"xfx-codex-api: final Git summary failed: {error.message}")
      if code == 0 { code = 1 }
    }
  }
  let elapsed = (time.monotonic()? - start) / 1000000000
  api_job.say(f"\n---\n\n{if code == 0 { "completed" } else { "failed" }} | {elapsed / 60}m {elapsed % 60}s")
  if code != 0 {
    if let message = receipt_error(outcome.receipt) { api_job.complain(f"xfx-codex-api: {redact(message, key)}") }
  }
  api_job.say("reported tokens: " + token_text(outcome.receipt))
  api_job.say("XFX direct API usage; actual charges: see API billing")
  api_job.say(f"log: {log}\n")
  api_job.say_block(changes)
  Ok(code)
}
