use api_job
use osc7577
use pi_api
use pi_api_profile

const PROG = "pi-codex-api-interactive"
const USAGE = """
usage: pi-codex-api-interactive [-h] [-c | -r | --session ID_OR_PATH |
                                --no-session] [--name NAME] [--model MODEL]
                                [--thinking {off,minimal,low,medium,high,xhigh,max}]
                                [--fullscreen] [--list-models] [--version]
                                [-p]
                                [prompt ...]
"""
const HELP_BODY = """
usage: pi-codex-api-interactive [-h] [-c | -r | --session ID_OR_PATH |
                                --no-session] [--name NAME] [--model MODEL]
                                [--thinking {off,minimal,low,medium,high,xhigh,max}]
                                [--fullscreen] [--list-models] [--version]
                                [-p]
                                [prompt ...]

Open the full Pi terminal UI using CODEX_API_KEY from vault and the OpenAI Responses API.

positional arguments:
  prompt                optional initial prompt; -- ends option parsing

options:
  -h, --help            show this help message and exit
  -c, --continue        continue the most recent session in this directory
  -r, --resume          open Pi's session picker
  --session ID_OR_PATH  resume a saved session in this API profile
  --no-session          do not persist this session
  --name NAME           name the session
  --model MODEL         direct OpenAI model ID; default gpt-6.2-sol
  --thinking {off,minimal,low,medium,high,xhigh,max}
                        reasoning level; default medium
  --fullscreen          use Pi's fullscreen terminal layout
  --list-models         list this profile's allowed models offline
  --version             show the verified Pi runtime version
  -p, --print           run the initial prompt without the terminal UI

Examples:
  pi-codex-api-interactive
  pi-codex-api-interactive 'Review this project'
  pi-codex-api-interactive --continue
  pi-codex-api-interactive --resume
  pi-codex-api-interactive --list-models

Defaults to openai/gpt-6.2-sol with medium reasoning. /model and /settings
can select other direct OpenAI Responses models and supported reasoning levels.
Astra is excluded from the catalog and rejected at the request boundary.
Native Pi scout/mechanic use Luna/medium, worker and expert
use Sol/medium. No god tier or automatic model fallback. They run
in the foreground; no remote/background workers,
alternate harnesses, model overrides, or grandchildren are allowed.

Uses Pi's native editor, tools, /new, /resume, /fork, /tree, /compact and skills.
Sessions persist separately under $XDG_DATA_HOME/pi-codex-api/sessions
(default ~/.local/share/pi-codex-api/sessions). Settings and authentication
are isolated per launch; other Pi logins are unchanged. Resume with this command.
No clean Git tree is required. Project instructions remain available; project
settings, ambient extensions, MCP and package installation are disabled.

Requires vault CODEX_API_KEY, node and usr's verified Pi 1.10.0 runtime.
Install with sh sync tools pi. Runtime/policy preflight happens before vault.
--help, --version and --list-models do not unlock vault or send API requests.
The real key travels through a private pipe and stays out of tool environments.
Uses ordinary OpenAI API billing, not ChatGPT/Codex subscription usage.
There is no spending cap; paid API funds may be used after credits run out.
Native model guards are not an OS sandbox for arbitrary shell commands.

Typed Ctrl-C retains Pi's native interrupt/clear behavior; Ctrl-D exits.
OS INT/TERM/HUP/QUIT stops the owned Pi process and removes temporary settings;
saved history and edits remain. A second signal forces the process to stop.
Resume with --continue or --resume. Exit: 0 normal exit; 1 launcher/runtime
failure; 2 invalid arguments; otherwise Pi's status. OS interrupts retain
signal death (130/143 for INT/TERM in a shell).
"""
const BACKSTOP = "\x1b[?2004l\x1b[?1000l\x1b[?1002l\x1b[?1003l\x1b[?1006l\x1b[<u\x1b[?25h\x1b[?1049l"
const FORCE_NANOSECONDS = 5000000000

type Outcome = {code: Int, signal: Str}

pure specs() -> List[pi_api.Spec] {
  [pi_api.help_spec(), pi_api.flag_spec("continue_session", ["-c", "--continue"], true), pi_api.flag_spec("resume", ["-r", "--resume"], true),
   pi_api.value_spec("session", ["--session"], [], true), pi_api.flag_spec("no_session", ["--no-session"], true),
   pi_api.value_spec("name", ["--name"], [], false), pi_api.value_spec("model", ["--model"], [], false),
   pi_api.value_spec("thinking", ["--thinking"], ["off", "minimal", "low", "medium", "high", "xhigh", "max"], false),
   pi_api.flag_spec("fullscreen", ["--fullscreen"], false), pi_api.flag_spec("list_models", ["--list-models"], false),
   pi_api.flag_spec("version", ["--version"], false), pi_api.flag_spec("print_mode", ["-p", "--print"], false)]
}

pure chosen(parsed: pi_api.Parsed, name: Str) -> Str? {
  if name in parsed.values { parsed.values[name] } else { null }
}

# A path must name a session of this profile's own history, because Pi would continue any file.
proc session_named(given: Str?, sessions: Path) -> Result[Str?, Error] {
  if given == null { return Ok(null) }
  let name = given ?? ""
  if "/" not in name and !name.ends_with(".jsonl") { return Ok(name) }
  let found = Path(name).resolve() ?? { |failure| fail f"--session names no file: {name}" }
  if !found.display().starts_with(f"{sessions.resolve()?}/") { fail "--session paths must be inside this API profile's history; use /import to copy external history" }
  Ok(found.display())
}

proc project_root() -> Result[Path, Error] {
  Ok(process.script_path()?.resolve()?.parent().parent().parent())
}

proc session_directory() -> Result[Path, Error] {
  let given = env.get("XDG_DATA_HOME") ?? ""
  let data = if given == "" { f"{env.get("HOME") ?? ""}/.local/share" } else { given }
  if !data.starts_with("/") { fail "XDG_DATA_HOME must be absolute" }
  let base = fp"{data}/pi-codex-api"
  let sessions = fp"{base}/sessions"
  for location in [base, sessions] {
    if api_job.entry_kind(location) == "symlink" { fail f"refusing symlinked Pi API history directory: {location}" }
    api_job.private_directory(location, true)?
  }
  Ok(sessions)
}

proc tty_pair() -> Bool {
  unix.isatty(0) and unix.isatty(1)
}

proc ready_only(output: Bytes) -> Result[Bool, Error] {
  let text = output.utf8() ?? { |failure| fail "Pi API preflight returned an invalid response" }
  let decoded = json.decode(text) ?? { |failure| fail "Pi API preflight returned an invalid response" }
  match decoded.require(Map[Any]) {
    Ok(fields) => Ok((fields.get("type") ?? null) == "pi_api.ready" and (fields.get("provider") ?? null) == "openai")
    Err(_) => Ok(false)
  }
}

proc list_models(command: List[Str], overlay: Map[Bytes]) -> Result[Outcome, Error] {
  let argv = pi_api.isolated(command, pi_api.OWN_ENVIRONMENT)?
  let started = spawn process.command_argv(argv[0], argv, env: overlay, stdin: p"/dev/null", same_group: true)
  let child = started?
  defer { api_job.stop_process(child) }
  let ended = api_job.wait_exit(child)?
  if ended.signal != 0 { return Ok(Outcome(code: 0, signal: api_job.signal_name(ended.signal)?)) }
  Ok(Outcome(code: ended.code, signal: ""))
}

proc launch(command: List[Str], overlay: Map[Bytes], key: Str) -> Result[Outcome, Error] {
  let terminal = if unix.isatty(0) { unix.tty_attrs(0)? } else { null }
  var descriptor = api_job.key_descriptor(key)?
  defer { if descriptor >= 0 { api_job.close_fd(descriptor) } }
  var environment = overlay
  environment["PI_CODEX_API_KEY_FD"] = bytes.from_text(f"{descriptor}")
  let argv = pi_api.isolated(command, pi_api.OWN_ENVIRONMENT + ["PI_CODEX_API_KEY_FD"])?
  let started = spawn process.command_argv(argv[0], argv, env: environment, same_group: true)
  api_job.close_fd(descriptor)
  descriptor = -1
  let child = started?
  defer { api_job.stop_process(child) }
  var interrupted = ""
  var deadline = 0
  var outcome = Outcome(code: 0, signal: "")
  var finished = false
  while !finished {
    for name in unix.take_signals()? {
      let repeated = interrupted != ""
      if !repeated { interrupted = name }
      deadline = time.monotonic()? + FORCE_NANOSECONDS
      let _ = try { process.kill(child.pid, if repeated { "KILL" } else { "TERM" }) }
    }
    if let done = process.wait_timeout([child], time.millis(100))? {
      if done.status.signaled() {
        outcome = Outcome(code: 0, signal: api_job.signal_name(done.status.signal_number()?)?)
      } else {
        outcome = Outcome(code: done.status.exit_code()?, signal: "")
      }
      finished = true
    } else if deadline > 0 and time.monotonic()? >= deadline {
      let _ = try { process.kill(child.pid, "KILL") }
    }
  }
  if let saved = terminal {
    let _ = try { unix.set_tty_attrs(saved, 0) }
    if (outcome.code != 0 or outcome.signal != "") and unix.isatty(1) { api_job.raw_say(BACKSTOP) }
  }
  if interrupted != "" { return Ok(Outcome(code: 0, signal: interrupted)) }
  Ok(outcome)
}

proc open_session(argv: List[Str]) -> Result[Outcome, Error] {
  let root = project_root()?
  let parsed = pi_api.parse(PROG, specs(), argv)?
  if parsed.help {
    api_job.say(HELP_BODY + "\n\n" + pi_api.FOOTER)
    return Ok(Outcome(code: 0, signal: ""))
  }
  let printing = "print_mode" in parsed.flags
  if printing and parsed.prompt.is_empty() { api_job.usage_fail("--print requires a prompt")? }
  if "resume" in parsed.flags and !tty_pair() { api_job.usage_fail("--resume requires a terminal; use --continue or --session for pipes")? }
  if !(printing or "list_models" in parsed.flags or "version" in parsed.flags) and !tty_pair() {
    api_job.usage_fail("interactive mode requires a terminal; use --print with a prompt for pipes")?
  }
  process.set_rlimit("core", 0, 0)?
  let selected = pi_api.runtime(root)?
  if "version" in parsed.flags {
    api_job.say(f"{PROG} (Pi 1.10.0; pi-build {selected.builder})")
    if unix.isatty(1) { api_job.say(pi_api.FOOTER) }
    return Ok(Outcome(code: 0, signal: ""))
  }
  let node = pi_api.node_path()?
  let scratch = fs.tempdir()?
  defer { let _ = try { scratch.close() } }
  let private = scratch.host_path()?
  let overlay = pi_api.agent_overlay(private)
  let sessions = session_directory()?
  let options = pi_api_profile.Options(
    continue_last: "continue_session" in parsed.flags, resume: "resume" in parsed.flags, session: session_named(chosen(parsed, "session"), sessions)?,
    no_session: "no_session" in parsed.flags, name: chosen(parsed, "name"), model: chosen(parsed, "model"), thinking: chosen(parsed, "thinking"),
    fullscreen: "fullscreen" in parsed.flags, list_models: "list_models" in parsed.flags, print: printing, prompt: parsed.prompt.join(" "),
  )
  let place = pi_api_profile.Place(root:, runtime: selected.path, profile: private, sessions:)
  let setup = pi_api_profile.interactive(place, options, pi_api_profile.codemode(root)?)?
  let command = [node.display(), fp"{root}/tools/pi/codex-api.mjs".display(), setup.display()]
  let checked = pi_api.preflight(command, overlay)?
  if checked.timed_out { fail "Pi API policy preflight timed out; vault was not opened" }
  if checked.signal != 0 or checked.code != 0 {
    api_job.raw_complain(api_job.lossy_text(checked.err))
    fail "Pi API policy preflight failed; vault was not opened"
  }
  if !ready_only(checked.out)? { fail "Pi API preflight did not confirm readiness" }
  if "list_models" in parsed.flags { return list_models(command, overlay) }
  let key = pi_api.vault_key(overlay)?
  let resume_token = env.get("OSC7577_TOKEN") ?? ""
  let pid = process.current_pid()?
  var reported_resume = false
  if !printing and "no_session" not in parsed.flags and osc7577.valid_token(resume_token) {
    let seconds = time.now() / 1000
    let directory = match fs.cwd() {
      Ok(found) => found.display()
      Err(_) => ""
    }
    let sequence = if directory != "" { osc7577.report(resume_token, pid, seconds, [PROG, "--continue"], directory) } else { null }
    if let value = sequence {
      api_job.raw_say(value)
      reported_resume = true
    } else if let value = osc7577.clear(resume_token, pid, seconds) {
      api_job.raw_say(value)
    }
  }
  let outcome = match launch(command, overlay, key) {
    Ok(value) => value
    Err(error) => {
      if reported_resume {
        if let value = osc7577.clear(resume_token, pid, time.now() / 1000) { api_job.raw_say(value) }
      }
      return Err(error)
    }
  }
  if reported_resume and outcome.signal == "" {
    if let value = osc7577.clear(resume_token, pid, time.now() / 1000) { api_job.raw_say(value) }
  }
  if !printing and "no_session" not in parsed.flags { api_job.complain("Resume this API profile with: pi-codex-api-interactive --continue") }
  Ok(outcome)
}

api_job.watch_signals()?
match open_session(args) {
  Ok(outcome) => {
    if outcome.signal != "" {
      api_job.complain(f"{PROG}: interrupted; history and edits kept; resume with --continue")
      let _ = api_job.die_by(outcome.signal)
      exit 1
    }
    exit outcome.code
  }
  Err(error) => {
    if let name = api_job.interrupted_by(error) {
      api_job.complain(f"{PROG}: interrupted; history and edits kept")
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
