use api_job
use osc7577
use policy_data as data
use xfx_api as api

const PROG = "xfx-codex-api-interactive"
const USAGE = """
usage: xfx-codex-api-interactive [-h] [-c | --resume ID] [--model MODEL]
                                 [--effort {low,medium,high}]
                                 [--role {scout,mechanic,worker,expert}]
                                 [--list-models] [--version] [-p]
                                 [prompt ...]
"""
const HELP_BODY = """
usage: xfx-codex-api-interactive [-h] [-c | --resume ID] [--model MODEL]
                                 [--effort {low,medium,high}]
                                 [--role {scout,mechanic,worker,expert}]
                                 [--list-models] [--version] [-p]
                                 [prompt ...]

Open the XFX terminal UI on OpenAI's Responses API with CODEX_API_KEY from vault.

positional arguments:
  prompt                optional initial prompt; -- ends option parsing

options:
  -h, --help            show this help message and exit
  -c, --continue        continue the most recent session in this directory
  --resume ID           resume a saved session of this API profile
  --model MODEL         direct OpenAI model ID; default by role (worker: gpt-6.2-sol)
  --effort {low,medium,high}
                        reasoning level; default medium
  --role {scout,mechanic,worker,expert}
                        native XFX role; scout is read-only, worker is the default,
                        expert may select gpt-6.3-astra at medium
  --list-models         list this profile's allowed models offline
  --version             show the pinned XFX version
  -p, --print           run the initial prompt without the terminal UI

Examples:
  xfx-codex-api-interactive
  xfx-codex-api-interactive 'Review this project'
  xfx-codex-api-interactive --continue
  xfx-codex-api-interactive --resume ID
  xfx-codex-api-interactive --list-models

Defaults to openai/gpt-6.2-sol with medium reasoning. The interactive model
picker omits Astra; --role expert admits gpt-6.3-astra at medium only. Native
XFX child turns pin the selected role's lane; no automatic escalation.
Sessions persist under $XDG_STATE_HOME/xfx-codex-api (default
~/.local/state/xfx-codex-api). Settings and the 0600 key file are isolated per
launch and removed at exit; the key never enters the child environment, logs or
output. Resume with this command.

Requires the retained direct route (harnesses.json pi-codex-api and xfx), vault
CODEX_API_KEY and the pinned XFX installed by sh sync tools xfx.
--help, --version and --list-models do not unlock vault or send API requests.
Uses ordinary OpenAI API billing, not ChatGPT/Codex subscription usage.
There is no dollar estimate or spending cap beyond the API key and the XFX
turn timeout. Native model guards are not an OS sandbox for arbitrary shell
commands.

Ctrl-C retains XFX's native interrupt behavior; Ctrl-D exits. OS INT/TERM/HUP/
QUIT stops the owned XFX process, removes the private settings and key file,
and exits by that signal (130/143 in a shell); a second signal forces the
process to stop. Resume with --continue or --resume. Exit: 0 normal exit; 1
launcher, runtime or XFX failure; 2 invalid arguments; otherwise XFX's status.
"""

const BACKSTOP = "\x1b[?2004l\x1b[?1000l\x1b[?1002l\x1b[?1003l\x1b[?1006l\x1b[<u\x1b[?25h\x1b[?1049l"
const FORCE_NANOSECONDS = 5000000000
const SESSION_ID = rx"^[0-9a-f]{32}$"

type Outcome = {code: Int, signal: Str}

pure specs() -> List[api.Spec] {
  [api.help_spec(), api.flag_spec("continue_session", ["-c", "--continue"]), api.value_spec("resume", ["--resume"]),
   api.value_spec("model", ["--model"]), api.value_spec("effort", ["--effort"]), api.value_spec("role", ["--role"]),
   api.flag_spec("list_models", ["--list-models"]), api.flag_spec("version", ["--version"]), api.flag_spec("print_mode", ["-p", "--print"])]
}

pure chosen(parsed: api.Parsed, name: Str) -> Str? {
  if name in parsed.values { parsed.values[name] } else { null }
}

proc project_root() -> Result[Path, Error] {
  Ok(process.script_path()?.resolve()?.parent().parent().parent())
}

proc state_home() -> Result[Path, Error] {
  let given = env.get("XDG_STATE_HOME") ?? ""
  let home = if given == "" { f"{env.get("HOME") ?? ""}/.local/state" } else { given }
  if !home.starts_with("/") { fail "XDG_STATE_HOME must be absolute" }
  let base = fp"{home}/xfx-codex-api"
  if api_job.entry_kind(base) == "symlink" { fail f"refusing symlinked XFX API state directory: {base}" }
  api_job.private_directory(base, true)?
  Ok(base)
}

proc session_exists(base: Path, id: Str) -> Bool {
  match fs.stat(base / "sessions/v2" / id, follow_symlinks: false) {
    Ok(info) => info.kind == "dir"
    Err(_) => false
  }
}

proc session_named(given: Str?, base: Path) -> Result[Str?, Error] {
  if given == null { return Ok(null) }
  let id = given ?? ""
  if !SESSION_ID.matches(id) { fail f"--resume names no session of this API profile: {id}" }
  if !session_exists(base, id) { fail f"--resume names no saved session of this API profile: {id}" }
  Ok(id)
}

proc tty_pair() -> Bool {
  unix.isatty(0) and unix.isatty(1)
}

proc launch_tui(argv: List[Str], overlay: Map[Bytes]) -> Result[Outcome, Error] {
  let terminal = if unix.isatty(0) { unix.tty_attrs(0)? } else { null }
  let started = spawn process.command_argv(argv[0], argv, env: overlay, same_group: true)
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
  let parsed = api.parse(PROG, specs(), argv)?
  if parsed.help {
    api_job.say(HELP_BODY + "\n\n" + api.FOOTER)
    return Ok(Outcome(code: 0, signal: ""))
  }
  if "list_models" in parsed.flags {
    api_job.say(api.model_list())
    return Ok(Outcome(code: 0, signal: ""))
  }
  let printing = "print_mode" in parsed.flags
  if printing and parsed.prompt.is_empty() { api_job.usage_fail("--print requires a prompt")? }
  if printing and "resume" in parsed.values { api_job.usage_fail("--print does not accept --resume or --continue")? }
  if printing and "continue_session" in parsed.flags { api_job.usage_fail("--print does not accept --resume or --continue")? }
  if "resume" in parsed.values and "continue_session" in parsed.flags { api_job.usage_fail("argument --resume: not allowed with argument -c/--continue")? }
  let role = parsed.values.get("role") ?? "worker"
  if role not in api.ROLES { api_job.usage_fail(f"argument --role: invalid choice: '{role}' (choose from {[f"'{name}'" for name in api.ROLES].join(", ")})")? }
  let pin = api.role_pin(role)?
  let model = parsed.values.get("model") ?? pin.model
  if model.trim() == "" { api_job.usage_fail("argument --model: expected a model ID")? }
  let effort = parsed.values.get("effort") ?? f"{data.XFX_DIRECT_EFFORT}"
  if effort not in api.EFFORTS { api_job.usage_fail(f"argument --effort: invalid choice: '{effort}' (choose from {[f"'{name}'" for name in api.EFFORTS].join(", ")})")? }
  api.select_lane(role, model, effort)?
  api.check_switches(root)?
  if "version" in parsed.flags {
    let _ = api.binary(api.no_overlay())?
    api_job.say(f"{PROG} (XFX {api.pinned_version()})")
    if unix.isatty(1) { api_job.say(api.FOOTER) }
    return Ok(Outcome(code: 0, signal: ""))
  }
  let base = state_home()?
  let resume = session_named(chosen(parsed, "resume"), base)?
  if !(printing or "version" in parsed.flags) and !tty_pair() {
    api_job.usage_fail("interactive mode requires a terminal; use xfx-codex-api for a batch prompt")?
  }
  let scratch = fs.tempdir()?
  defer { let _ = try { scratch.close() } }
  let private = scratch.host_path()?
  api_job.private_directory(private, true)?
  let overlay = api.overlay_for(base)
  let binary = api.binary(overlay)?
  let key_path = private / data.XFX_DIRECT_KEY_FILE
  let child_pin = data.XFX_DIRECT_ROLES[role]
  let settings = api.profile_text(data.pins(), role, model, effort, api.base_url()?, key_path.display(), true, false, child_pin.model, f"{child_pin.effort}")?
  let settings_path = base / "settings.json"
  if api_job.entry_kind(settings_path) == "symlink" { fail f"refusing symlinked XFX API settings file: {settings_path}" }
  let key = api.vault_key(overlay)?
  let _ = api.write_private(private, key, settings)?
  settings_path.write(settings, mode: 0o600)?
  defer { let _ = try { settings_path.remove() } }
  if printing {
    let prompt = parsed.prompt.join(" ")
    let command = api.isolated(api.ask_argv(binary, model, effort, prompt, true), api.OWN_ENVIRONMENT)?
    let outcome = api.run_ask(command, overlay, key, null)?
    if outcome.code == 0 {
      if let receipt = outcome.receipt {
        match (receipt.get("final_output") ?? receipt.get("output") ?? null).require(Str) {
          Ok(text) => { api_job.say(api.redact(text, key)) }
          Err(_) => {}
        }
      }
    } else if let message = api.receipt_error(outcome.receipt) {
      api_job.complain(f"{PROG}: {api.redact(message, key)}")
    } else if outcome.err.trim() != "" {
      api_job.raw_complain(api.redact(outcome.err, key))
    }
    return Ok(Outcome(code: outcome.code, signal: ""))
  }
  var tui_argv: List[Str] = [binary.display(), "tui", "--model", model, "--effort", effort]
  if let id = resume { tui_argv = tui_argv + ["--resume", id] } else if "continue_session" in parsed.flags { tui_argv = tui_argv + ["--continue"] }
  let command = api.isolated(tui_argv, api.OWN_ENVIRONMENT)?
  let resume_token = env.get("OSC7577_TOKEN") ?? ""
  let pid = process.current_pid()?
  var reported_resume = false
  if osc7577.valid_token(resume_token) {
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
  let outcome = match launch_tui(command, overlay) {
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
  api_job.complain("Resume this API profile with: xfx-codex-api-interactive --continue")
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
