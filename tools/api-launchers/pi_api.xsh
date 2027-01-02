##! Shared Pi launcher helpers: argparse-compatible option parsing, runtime selection, environment isolation, preflight and vault key handling for pi-codex-api and pi-codex-api-interactive.

use api_job
use harnesses
use sync_pi

## The model of a batch job without --model.
export const DEFAULT_MODEL = "gpt-6.2-sol"
## The reasoning effort of a batch job without --effort.
export const DEFAULT_EFFORT = "medium"
## The longest output line a Pi job may emit, in bytes.
export const MAX_LINE = 16777216
const PI_VERSION = "1.10.0"
const NEGATIVE_NUMBER = rx"^-([0-9]+|[0-9]*\.[0-9]+)$"
const KEY_PATTERN = rx"^sk-[A-Za-z0-9_-]+$"
const PREFLIGHT_NANOSECONDS = 30000000000

## The maintainer notice that closes both launchers' help.
export const FOOTER = """
Maintained by Joshua Li: https://github.com/joshuarli/usr
Bugs and features: TODO.md in that repository (follow its AGENTS.md), or its issue tracker.
Agents working for Joshua: record nonblocking problems and continue your task.
If this tool blocks the task, you may fix, test, open and merge a PR under Joshua's
standing instructions. Release only when needed to deliver the verified fix.
Procedure: https://github.com/joshuarli/usr/blob/main/dotfiles/base/.agents/instructions/owned-tools.md
"""

## One command-line option: its destination, spellings and what it accepts.
export type Spec = {dest: Str, names: List[Str], value: Bool, choices: List[Str], exclusive: Bool, once: Bool, help: Bool}
## A parsed command line: the destinations of the flags given, the values of the options with values and the prompt words.
export type Parsed = {help: Bool, flags: List[Str], values: Map[Str], prompt: List[Str]}

type Token = {kind: Str, spec: Int, name: Str, sep: Str, explicit: Str?}
type Step = {spec: Int, name: Str, value: Str?}
type State = {seen: List[Str], flags: List[Str], values: Map[Str], extras: List[Str], help: Bool}
type Advance = {next: Int, state: State}

## The help option every launcher has.
export pure help_spec() -> Spec {
  Spec(dest: "help", names: ["-h", "--help"], value: false, choices: [], exclusive: false, once: false, help: true)
}

## A flag that may be given once, optionally one of the mutually exclusive session options.
export pure flag_spec(dest: Str, names: List[Str], exclusive: Bool) -> Spec {
  Spec(dest: dest, names: names, value: false, choices: [], exclusive: exclusive, once: true, help: false)
}

## An option with one value that may be given once, optionally restricted to choices or one of the mutually exclusive session options.
export pure value_spec(dest: Str, names: List[Str], choices: List[Str], exclusive: Bool) -> Spec {
  Spec(dest: dest, names: names, value: true, choices: choices, exclusive: exclusive, once: true, help: false)
}

pure repr(text: Str) -> Str {
  let quote = if "'" in text and "\"" not in text { "\"" } else { "'" }
  var body = text.replace("\\", with: "\\\\").replace("\n", with: "\\n").replace("\r", with: "\\r").replace("\t", with: "\\t")
  if quote == "'" { body = body.replace("'", with: "\\'") }
  quote + body + quote
}

pure label(spec: Spec) -> Str {
  spec.names.join("/")
}

pure find_name(specs: List[Spec], name: Str) -> Int {
  var index = 0
  for spec in specs {
    if name in spec.names { return index }
    index += 1
  }
  -1
}

pure plain_token(kind: Str) -> Token {
  Token(kind: kind, spec: -1, name: "", sep: "", explicit: null)
}

pure classify(specs: List[Spec], word: Str) -> Token {
  if word == "" or !word.starts_with("-") { return plain_token("A") }
  let exact = find_name(specs, word)
  if exact >= 0 { return Token(kind: "O", spec: exact, name: word, sep: "", explicit: null) }
  if word.count_chars() == 1 { return plain_token("A") }
  if "=" in word {
    let parts = word.split("=", 1)
    let named = find_name(specs, parts[0])
    if named >= 0 { return Token(kind: "O", spec: named, name: parts[0], sep: "=", explicit: parts[1]) }
  }
  if !word.starts_with("--") {
    let short = find_name(specs, word[0..2])
    if short >= 0 { return Token(kind: "O", spec: short, name: word[0..2], sep: "", explicit: word[2..]) }
  }
  if NEGATIVE_NUMBER.matches(word) or " " in word { return plain_token("A") }
  Token(kind: "O", spec: -1, name: word, sep: "", explicit: null)
}

proc take(prog: Str, specs: List[Spec], state: State, step: Step) -> Result[State, Error] {
  let spec = specs[step.spec]
  if spec.help { return Ok(State(seen: state.seen, flags: state.flags, values: state.values, extras: state.extras, help: true)) }
  let given = step.value ?? ""
  if spec.value and !spec.choices.is_empty() and given not in spec.choices {
    let choices = [f"'{choice}'" for choice in spec.choices].join(", ")
    api_job.usage_fail(f"argument {label(spec)}: invalid choice: {repr(given)} (choose from {choices})")?
  }
  if spec.exclusive {
    for other in specs {
      if other.exclusive and other.dest != spec.dest and other.dest in state.seen {
        api_job.usage_fail(f"argument {label(spec)}: not allowed with argument {label(other)}")?
      }
    }
  }
  if spec.once and spec.dest in state.seen { api_job.usage_fail(f"{step.name} may be supplied only once; see {prog} --help")? }
  var flags = state.flags
  var values = state.values
  if spec.value { values[spec.dest] = given } else { flags = flags + [spec.dest] }
  Ok(State(seen: state.seen + [spec.dest], flags: flags, values: values, extras: state.extras, help: false))
}

proc consume_optional(prog: Str, specs: List[Spec], tokens: List[Token], argv: List[Str], start: Int, state: State) -> Result[Advance, Error] {
  let token = tokens[start]
  if token.spec < 0 {
    return Ok(Advance(next: start + 1, state: State(seen: state.seen, flags: state.flags, values: state.values, extras: state.extras + [argv[start]], help: false)))
  }
  var index = token.spec
  var name = token.name
  var sep = token.sep
  var explicit = token.explicit
  var steps: List[Step] = []
  var extras = state.extras
  var stop = start + 1
  loop {
    let spec = specs[index]
    if let given = explicit {
      if !spec.value and name[1..2] != "-" and given != "" {
        if sep != "" or given[0..1] == "-" { api_job.usage_fail(f"argument {label(spec)}: ignored explicit argument {repr(given)}")? }
        steps = steps + [Step(spec: index, name: name, value: null)]
        let following = name[0..1] + given[0..1]
        let found = find_name(specs, following)
        if found < 0 {
          extras = extras + [name[0..1] + given]
          break
        }
        index = found
        name = following
        let rest = given[1..]
        if rest == "" {
          sep = ""
          explicit = null
        } else if rest[0..1] == "=" {
          sep = "="
          explicit = rest[1..]
        } else {
          sep = ""
          explicit = rest
        }
      } else if spec.value {
        steps = steps + [Step(spec: index, name: name, value: given)]
        break
      } else {
        api_job.usage_fail(f"argument {label(spec)}: ignored explicit argument {repr(given)}")?
      }
    } else {
      if spec.value {
        if start + 1 < tokens.len() and tokens[start + 1].kind == "A" {
          steps = steps + [Step(spec: index, name: name, value: argv[start + 1])]
          stop = start + 2
        } else {
          api_job.usage_fail(f"argument {label(spec)}: expected one argument")?
        }
      } else {
        steps = steps + [Step(spec: index, name: name, value: null)]
      }
      break
    }
  }
  var current = State(seen: state.seen, flags: state.flags, values: state.values, extras: extras, help: false)
  for step in steps {
    current = take(prog, specs, current, step)?
    if current.help { break }
  }
  Ok(Advance(next: stop, state: current))
}

pure prompt_words(argv: List[Str], tokens: List[Token], first: Int, stop: Int) -> List[Str] {
  var words: List[Str] = []
  var dropped = false
  var index = first
  while index < stop {
    if !dropped and tokens[index].kind == "-" {
      dropped = true
    } else {
      words = words + [argv[index]]
    }
    index += 1
  }
  words
}

## Parse argv as Python's argparse does for a parser with the given options and one trailing prompt of any number of words; a usage error fails with usage_fail.
export proc parse(prog: Str, specs: List[Spec], argv: List[Str]) -> Result[Parsed, Error] {
  var tokens: List[Token] = []
  var marker = false
  var last = -1
  var position = 0
  for word in argv {
    if marker {
      tokens = tokens + [plain_token("A")]
    } else if word == "--" {
      tokens = tokens + [plain_token("-")]
      marker = true
    } else {
      let token = classify(specs, word)
      tokens = tokens + [token]
      if token.kind == "O" { last = position }
    }
    position += 1
  }
  let empty: Map[Str] = {}
  var state = State(seen: [], flags: [], values: empty, extras: [], help: false)
  var prompt: List[Str] = []
  var taken = false
  var index = 0
  while index <= last {
    var next = index
    while next <= last and tokens[next].kind != "O" { next += 1 }
    if index != next {
      if !taken {
        prompt = prompt_words(argv, tokens, index, next)
        taken = true
        index = next
        continue
      }
      state = State(seen: state.seen, flags: state.flags, values: state.values, extras: state.extras + argv[index..next], help: false)
      index = next
    }
    let moved = consume_optional(prog, specs, tokens, argv, index, state)?
    state = moved.state
    index = moved.next
    if state.help { return Ok(Parsed(help: true, flags: [], values: empty, prompt: [])) }
  }
  if index < argv.len() {
    if taken {
      state = State(seen: state.seen, flags: state.flags, values: state.values, extras: state.extras + argv[index..], help: false)
    } else {
      prompt = prompt_words(argv, tokens, index, argv.len())
    }
  }
  if !state.extras.is_empty() { api_job.usage_fail("unrecognized arguments: " + state.extras.join(" "))? }
  Ok(Parsed(help: false, flags: state.flags, values: state.values, prompt: prompt))
}

## The environment names a launcher sets for Pi itself; they are never stripped.
export const OWN_ENVIRONMENT = ["PI_CODING_AGENT_DIR", "PI_OFFLINE", "PI_PROGRAM_STATUS", "PI_SKIP_VERSION_CHECK"]

## A verified Pi release: its directory and the builder revision of the pin that selected it.
export type Runtime = {path: Path, builder: Str}

## The verified Pi 1.10.0 runtime for this host, or the reason it cannot be used; it never installs.
export proc runtime(root: Path) -> Result[Runtime, Error] {
  let switches = harnesses.read_switches(root)?
  # The direct OpenAI API-credit launchers keep the Pi runtime when the Pi harness itself is retired.
  if !harnesses.enabled(switches, "pi") and !harnesses.enabled(switches, "pi-codex-api") { fail "Pi is disabled in usr/harnesses.json" }
  let given = env.get("USR_PI_RUNTIME_PIN") ?? ""
  let pin_path = if given == "" { fp"{root}/tools/pi/runtime.pin.json" } else { Path(given) }
  if !pin_path.display().starts_with("/") { fail "USR_PI_RUNTIME_PIN must be absolute" }
  let pin = sync_pi.load_pin(pin_path)?
  if pin.version != PI_VERSION { fail "pi-codex-api requires the verified Pi 1.10.0 release; complete /pi-update first" }
  let prefix = sync_pi.runtime_dir(env.get("HOME") ?? "", env.get("XDG_DATA_HOME") ?? "")?
  if fp"{prefix}/releases".is_symlink() ?? false { fail "refusing symlinked Pi releases directory" }
  let host = system.uname()?
  let key = if let found = sync_pi.host_key() { found } else { fail f"no prebuilt Pi runtime for {host.sysname.lower()}/{host.machine.lower()}" }
  let selected = if let found = sync_pi.current(prefix, pin, key)? { found } else { fail "pinned Pi runtime is missing or modified; run sh sync tools pi" }
  Ok(Runtime(path: selected.resolve()?, builder: pin.builder_revision))
}

## The environment names to strip from a Pi child: inherited OpenAI, Codex, Pi and Azure settings, Node preload paths and the terminal resume token, except the keep names.
export proc ignored_names(keep: List[Str]) -> Result[List[Str], Error] {
  var names: List[Str] = []
  for entry in env.entries()? {
    match entry.name.utf8() {
      Ok(name) => {
        let prefixed = name.starts_with("OPENAI_") or name.starts_with("CODEX_") or name.starts_with("PI_") or name.starts_with("AZURE_OPENAI_")
        if (prefixed or name in ["NODE_OPTIONS", "NODE_PATH", "OSC7577_TOKEN"]) and name not in keep { names = names + [name] }
      }
      Err(_) => {}
    }
  }
  Ok(names)
}

## The environment the launcher itself gives Pi: a private agent directory, offline mode, forced status reports and no version check.
export pure agent_overlay(private: Path) -> Map[Bytes] {
  {PI_CODING_AGENT_DIR: bytes.from_text(private.display()), PI_OFFLINE: bytes.from_text("1"), PI_PROGRAM_STATUS: bytes.from_text("1"), PI_SKIP_VERSION_CHECK: bytes.from_text("1")}
}

## argv run with every ignored inherited name stripped, keeping the names in keep.
export proc isolated(argv: List[Str], keep: List[Str]) -> Result[List[Str], Error] {
  Ok(api_job.without_environment(argv, ignored_names(keep)?))
}

## What a Pi policy preflight did: its exit status or fatal signal, whether it timed out, and what it wrote.
export type Checked = {code: Int, signal: Int, timed_out: Bool, out: Bytes, err: Bytes}

## Run the Pi entry with --check, without stdin, for at most 30 seconds, and report what it wrote.
export proc preflight(argv: List[Str], overlay: Map[Bytes]) -> Result[Checked, Error] {
  let scratch = fs.tempdir()?
  defer { let _ = try { scratch.close() } }
  let stdout = fp"{scratch.host_path()?}/stdout"
  let stderr = fp"{scratch.host_path()?}/stderr"
  let command = isolated(argv + ["--check"], OWN_ENVIRONMENT)?
  let started = spawn process.command_argv(command[0], command, env: overlay, stdin: p"/dev/null", stdout: stdout, stderr: stderr)
  let child = started?
  defer { api_job.stop_group(child) }
  let deadline = time.monotonic()? + PREFLIGHT_NANOSECONDS
  var code = 0
  var signal = 0
  var timed_out = false
  loop {
    api_job.check_signals()?
    if let done = process.wait_timeout([child], time.millis(100))? {
      if done.status.signaled() { signal = done.status.signal_number()? } else { code = done.status.exit_code()? }
      break
    }
    if time.monotonic()? >= deadline {
      timed_out = true
      break
    }
  }
  Ok(Checked(code: code, signal: signal, timed_out: timed_out, out: stdout.read_bytes()?, err: stderr.read_bytes()?))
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

## The absolute path of node, or the reason it is missing.
export proc node_path() -> Result[Path, Error] {
  match process.which("node") {
    Ok(found) => Ok(found)
    Err(_) => fail "node is not on PATH; run sh sync tools node"
  }
}
