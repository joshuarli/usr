use api_job
use policy_data as data
use xfx_api as api

const PROG = "xfx-codex-api"
const USAGE = """
usage: xfx-codex-api [-h] [--model MODEL] [--effort {low,medium,high}]
                     [--role {scout,mechanic,worker,expert}] [--list-models]
                     [prompt ...]
"""
const HELP_BODY = """
usage: xfx-codex-api [-h] [--model MODEL] [--effort {low,medium,high}]
                     [--role {scout,mechanic,worker,expert}] [--list-models]
                     [prompt ...]

Run one XFX coding job on OpenAI's Responses API with CODEX_API_KEY from vault.

positional arguments:
  prompt                task to run; uses $EDITOR when omitted; -- ends options

options:
  -h, --help            show this help message and exit
  --model MODEL         direct OpenAI model ID; default by role (worker: gpt-6.2-sol)
  --effort {low,medium,high}
                        reasoning effort; default medium
  --role {scout,mechanic,worker,expert}
                        native XFX role; scout is read-only, worker is the default,
                        expert may select gpt-6.3-astra at medium
  --list-models         list the direct model allowlist offline (no vault)

Examples:
  xfx-codex-api 'Review and fix the failing tests'
  xfx-codex-api --model gpt-6-luna --effort low --role mechanic 'Rename the helper'
  xfx-codex-api --role expert --model gpt-6.3-astra 'Review the design'
  xfx-codex-api -- 'Explain --help'

Runs the pinned XFX on the retained direct API-credit route (harnesses.json
pi-codex-api and xfx). Requires a clean Git worktree, vault, and the pinned XFX
installed by sh sync tools xfx. The vault key is written only to a 0600 file in
a private per-job XFX home; it never enters the child environment, logs or
output, and the private home is removed at exit. The model allowlist is
gpt-6-luna, gpt-6.2-sol and gpt-6.3-astra; Astra is admitted
only as gpt-6.3-astra at medium for the expert role, and the prohibited model
families are refused before vault opens. XFX itself refuses models outside the
declared profile allowlist. Uses ordinary OpenAI API billing, not
ChatGPT/Codex subscription usage; there is no dollar estimate or spending cap
beyond the API key and the XFX turn timeout.

Ctrl-C or SIGTERM stops the owned XFX process group, keeps the log and edits,
removes the private key/profile home and exits by that signal (130/143 in a
shell). A second signal forces the process to stop. Exit: 0 completed; 1
launcher, runtime or XFX failure; 2 invalid arguments; otherwise XFX's status.
"""

proc project_root() -> Result[Path, Error] {
  Ok(process.script_path()?.resolve()?.parent().parent().parent())
}

pure specs() -> List[api.Spec] {
  [api.help_spec(), api.value_spec("model", ["--model"]), api.value_spec("effort", ["--effort"]),
   api.value_spec("role", ["--role"]), api.flag_spec("list_models", ["--list-models"])]
}

proc launch(argv: List[Str]) -> Result[Int, Error] {
  let root = project_root()?
  let parsed = api.parse(PROG, specs(), argv)?
  if parsed.help {
    api_job.say(HELP_BODY + "\n\n" + api.FOOTER)
    return Ok(0)
  }
  if "list_models" in parsed.flags {
    api_job.say(api.model_list())
    return Ok(0)
  }
  let role = parsed.values.get("role") ?? "worker"
  if role not in api.ROLES { api_job.usage_fail(f"argument --role: invalid choice: '{role}' (choose from {[f"'{name}'" for name in api.ROLES].join(", ")})")? }
  let pin = api.role_pin(role)?
  let model = parsed.values.get("model") ?? pin.model
  if model.trim() == "" { api_job.usage_fail("argument --model: expected a model ID")? }
  let effort = parsed.values.get("effort") ?? f"{data.XFX_DIRECT_EFFORT}"
  if effort not in api.EFFORTS { api_job.usage_fail(f"argument --effort: invalid choice: '{effort}' (choose from {[f"'{name}'" for name in api.EFFORTS].join(", ")})")? }
  let prompt = api_job.compose_prompt(parsed.prompt)?
  if prompt.trim() == "" { api_job.usage_fail("no prompt entered")? }
  api.select_lane(role, model, effort)?
  api.check_switches(root)?
  let top = Path(api_job.capture(["git", "rev-parse", "--show-toplevel"])?.trim())
  if api_job.capture(["git", "-C", top.display(), "status", "--porcelain"])? != "" { fail "working tree is not clean; commit or stash first" }
  let scratch = fs.tempdir()?
  defer { let _ = try { scratch.close() } }
  let private = scratch.host_path()?
  api_job.private_directory(private, true)?
  let overlay = api.overlay_for(private)
  let binary = api.binary(overlay)?
  let key_path = private / data.XFX_DIRECT_KEY_FILE
  let settings = api.profile_text(data.pins(), role, model, effort, api.base_url()?, key_path.display(), false, true, model, effort)?
  let key = api.vault_key(overlay)?
  let _ = api.write_private(private, key, settings)?
  let log = api_job.log_path(top, PROG)?
  api_job.complain(f"raw log: {log}")
  let start = time.monotonic()?
  let command = api.isolated(api.ask_argv(binary, model, effort, prompt, false), api.OWN_ENVIRONMENT)?
  let outcome = api.run_ask(command, overlay, key, log)?
  api.report(top, log, start, key, outcome)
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
