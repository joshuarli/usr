##! Starts, continues and stops the bridge's FX workers, which run under `fx_acp_supervisor.xsh`. `fx_run.xsh` reads how one stands.

use fx_run
use fx_supervision
use host_admission as admission
use json_record as records
use policy_data as data
use policy_json
use process_table
use provider_access as access
use session_record
use xsh_program

## Refused: FX may not run this work. NotApproved: FX did not accept the worker's shell hook, so nothing started.
export error FxError = Refused(message: Str) | NotApproved(message: Str)
## One FX turn. RESUME is the token `fx_run.xsh` gave for the session to continue. A read-only worker gets no shell.
export type Request = {directory: Path, logs: Path, prompt: Str, target: session_record.Target, read_only: Bool, resume: Str?, planned: admission.Planned?}

type Grant = {cwd: Str, home: Str, settings: Map[Any], environment: Map[Str]}

## The wall time of an FX run, which Pi workers have too.
export const WALL_MS = 14400000
## The model steps of an FX run, about four hours at 14 seconds each. Pi workers have no such limit, but FX needs one.
export const MAX_STEPS = 1000
const LARGEST_MAX_STEPS = 2000
const PROBE_LIMIT = 5s
const GATEWAY = "gateway"
const PROVIDERS = ["opencode-go", GATEWAY]
# FX honors its deny rules for these; a reported call still stops the run.
const UNGATED_TOOLS = ["web_fetch", "web_search"]
const NATIVE_ID = rx"^[a-zA-Z0-9_-]{1,128}$"

let source = module.path() ?? p"fx_worker.xsh"

pure refused(message: Str) -> Error {
  FxError.Refused(message)
}

proc checkout() -> Result[Path, Error] {
  path.absolute(source.parent() / "../../..")
}

proc user_home() -> Result[Path, Error] {
  fp"{env.get("HOME")?}".resolve()
}

proc platform_target() -> Result[data.FxTarget, Error] {
  let host = system.uname()?
  let machine = if host.machine in ["arm64", "aarch64"] { "arm64" } else { "x64" }
  let targets = data.pins().fxWorker.targets
  let name = f"{host.sysname.lower()}-{machine}"
  if name in targets { Ok(targets[name]) } else { Err(refused(f"No FX worker is pinned for {name}")) }
}

# FX sees only this, so no credential of the caller reaches it.
proc environment(shell: Str, max_steps: Int) -> Result[Map[Str], Error] {
  let search = access.worker_environment()?["PATH"].utf8()?
  if search.split(":") |> any { |part| !part.starts_with("/") } { return Err(refused("FX PATH entries must be absolute")) }
  Ok({
    HOME: user_home()?.display(), PATH: search, SHELL: shell, FX_AUTO_UPGRADE: "0", FX_DISABLE_KEYCHAIN: "1", FX_HERDR: "0", FX_SOUND: "off",
    FX_MAX_AGENT_STEPS: f"{max_steps}", USR_SCOPED_WORKER: "1", GIT_EDITOR: ":", GIT_SEQUENCE_EDITOR: ":", GIT_MERGE_AUTOEDIT: "no",
  })
}

proc binary() -> Result[Path, Error] {
  Ok(fp"{env.get("HOME")?}/.local/bin/fx")
}

pure encoded(variables: Map[Str]) -> Map[Bytes] {
  {name: bytes.from_text(value) for {key: name, value} in variables}
}

proc genuine(pinned: data.FxTarget, runtime: Str) -> Result[Bool, Error] {
  let location = binary()?
  return Ok(false) when !(fs.access(fp"{pinned.shell}", execute: true) ?? false)
  return Ok(false) when hash.digest_file(location, "sha256")?.hex() != pinned.binarySha256
  let ran = process.capture(process.command_argv(location, [location.display(), "--version"], env: encoded(environment(pinned.shell, MAX_STEPS)?),
                                                 env_clear: true, stdin: b"", timeout: PROBE_LIMIT))?
  Ok(ran.status.ok and ran.stdout.utf8()?.trim() == runtime)
}

proc checked(target: session_record.Target) -> Result[Bool, Error] {
  fx_supervision.assert_enabled(checkout()?)?
  let runtime = target.runtime ?? ""
  let provider = target.provider ?? ""
  return Ok(false) when data.banned(target.model, data.BANNED_MODELS) or runtime != data.FX_WORKER_RUNTIME_VERSION or provider not in PROVIDERS
  return Ok(false) when provider == GATEWAY and access.token_pass_key() == null
  genuine(platform_target()?, runtime)
}

## Whether FX can run the target now: the switches allow it, its credentials exist and the installed binary is the pinned one.
export proc available(target: session_record.Target) -> Bool {
  checked(target) ?? false
}

# FX's allow rules match only single static commands, and its full-access mode ignores deny rules. An ask rule matches every command, so the
# supervisor decides each of a writer's calls. FX checks polling, typing into and stopping a running command under `terminal`.
proc settings(request: Request, cwd: Str, max_steps: Int, hooked: Bool) -> Result[Map[Any], Error] {
  let provider = request.target.provider ?? ""
  let shell = if request.read_only { "deny" } else { "ask" }
  let edit = if request.read_only { "deny" } else { "allow" }
  var found: Map[Any] = {
    auto_upgrade: false, cache_warming: false, session_titles: false, max_agent_steps: max_steps, provider, models: {[provider]: request.target.model},
    permission: {
      ["*"]: "deny", read: "allow", glob: "allow", grep: "allow", edit, bash: shell, shell, terminal: shell,
      subagent: "deny", toolbox: "deny", web_fetch: "deny", web_search: "deny",
    },
    workspaces: {[cwd]: {enableAllProjectMcpServers: false}},
  }
  if hooked { found["experimental"] = {hooks: true} }
  if provider != GATEWAY {
    let pins = data.pins()
    let go = pins.nativePi.goModels
    let used = [f"{pins.fx.interactiveEffort}", @[f"{go[tier].variant}" for tier in go.keys()]]
    found["providers"] = {[provider]: policy_json.fx_connection(pins.fx, [go["worker"].id], used)?}
  }
  json.decode(json.encode(found)?)?.require(Map[Any])
}

proc admitted(request: Request, max_steps: Int, hooked: Bool) -> Result[Grant, Error] {
  fx_supervision.assert_enabled(checkout()?)?
  return Err(refused("Pinned FX binary/provider unavailable")) when !available(request.target)
  if access.contributor_model(request.target.model) and !access.contributor_allowed(request.directory) {
    return Err(refused("Contributor-model data-use policy forbids this FX worker"))
  }
  let cwd = request.directory.resolve()?.display()
  let home = user_home()?.display()
  return Err(refused("An FX worktree must be beneath the user's home")) when !cwd.starts_with(home + "/")
  Ok(Grant(cwd:, home:, settings: settings(request, cwd, max_steps, hooked)?, environment: environment(platform_target()?.shell, max_steps)?))
}

type Saved = {home: Path, id: Str, max_steps: Int, grant: Grant}

pure decoded_token(token: Str) -> Result[Map[Any], Error] {
  let prefix = f"fx:{data.FX_WORKER_RUNTIME_VERSION}:"
  return Err(refused("Unsupported FX resume token")) when !token.starts_with(prefix)
  let text = token[prefix.count_chars()..].replace("-", with: "+").replace("_", with: "/")
  let padding = "=".repeat((4 - text.byte_len() % 4) % 4)?
  json.decode((text + padding).base64_decode()?.utf8()?)?.require(Map[Any])
}

proc saved(request: Request, token: Str) -> Result[Saved, Error] {
  let mismatch = refused("FX resume identity/worktree/pin mismatch")
  let found = decoded_token(token)?
  let home = records.text(found, "fxHome") ?? ""
  return Err(mismatch) when !home.starts_with(f"{request.logs}/")
  let max_steps = if "maxSteps" in found { records.integer(found, "maxSteps") ?? 0 } else { MAX_STEPS }
  return Err(refused("FX saved configuration changed; refusing to resume")) when max_steps < 1 or max_steps > LARGEST_MAX_STEPS
  let hooked = fp"{home}/hooks.json".exists()?
  let grant = admitted(request, max_steps, hooked)?
  let id = records.text(found, "id") ?? ""
  if records.field(found, "cwd") != grant.cwd or !NATIVE_ID.matches(id) or session_record.fx_target(records.field(found, "selection")) != Ok(request.target) {
    return Err(mismatch)
  }
  let current = records.read(fp"{home}/settings.json") ?? { |_| return Err(refused("FX saved configuration is missing; refusing to resume")) }
  return Err(refused("FX saved configuration changed; refusing to resume")) when json.encode(current)? != json.encode(grant.settings)?
  Ok(Saved(home: fp"{home}", id:, max_steps:, grant:))
}

## Refuses a continuation whose token, worktree, pins or saved private configuration do not match, without any effect.
export proc preflight_resume(request: Request) -> Result[Unit, Error] {
  let _ = saved(request, request.resume ?? "")?
  Ok()
}

proc private_file(location: Path, text: Str) -> Result[Unit, Error] {
  location.write_new(text)?
  location.chmod(0o600)
}

# FX takes its shell from the password database, not SHELL, and falls back to zsh there; the approved hook makes zsh run each command as sh.
proc install_hook(home: Path, logs: Path, variables: Map[Str]) -> Result[Unit, Error] {
  private_file(home / "hooks.json", (checkout()? / "dotfiles/base/.fx/hooks.json").read_text()?)?
  let location = binary()?
  var given = variables
  given["FX_HOME"] = home.display()
  let ran = process.capture(process.command_argv(location, [location.display(), "hook", "trust", "--json"], cwd: logs, env: encoded(given), env_clear: true,
                                                 stdin: b"", timeout: PROBE_LIMIT)) ?? { |failure|
    return Err(FxError.NotApproved(f"FX did not approve the worker's shell hook: {failure.message}"))
  }
  return Ok() when ran.status.ok
  Err(FxError.NotApproved(f"FX did not approve the worker's shell hook: {ran.stderr.decode_lossy().trim()}"))
}

proc fresh(request: Request, home: Path) -> Result[Saved, Error] {
  let hooked = !request.read_only
  let grant = admitted(request, MAX_STEPS, hooked)?
  home.mkdir(parents: false)?
  home.chmod(0o700)?
  private_file(home / "settings.json", json.encode(grant.settings)?)?
  if hooked { install_hook(home, request.logs, grant.environment)? }
  Ok(Saved(home:, id: "", max_steps: MAX_STEPS, grant:))
}

proc supervisor_environment(variables: Map[Str]) -> Result[Map[Bytes], Error] {
  var given = encoded(variables)
  let cache = env.get("SYNC_XSH_CACHE") ?? f"{env.get("XDG_CACHE_HOME") ?? f"{env.get("HOME")?}/.cache"}/usr-xsh"
  given["SYNC_XSH_CACHE"] = bytes.from_text(cache)
  given["XSH_MODULE_PATH"] = bytes.from_text((checkout()? / "tools/policy").display())
  Ok(given)
}

## Starts an FX turn in the background and returns its record.
export proc start(request: Request) -> Result[process_table.Run, Error] {
  let nonce = records.uuid()?
  let output = if let planned = request.planned { planned.output } else { (request.logs / f"{nonce}.fx.json").display() }
  let plan = request.planned ?? admission.Planned(output:, errors: f"{output}.stderr", started_at: records.iso(time.now())?)
  let session = if let token = request.resume { saved(request, token)? } else { fresh(request, request.logs / f"{nonce}.fx-home")? }
  let target = request.target
  let home = session.home.display()
  var variables = session.grant.environment
  variables["FX_HOME"] = home
  variables["TMPDIR"] = request.logs.display()
  var secrets: Map[Any] = {}
  if target.provider == GATEWAY {
    guard let key = access.token_pass_key() else { return Err(refused(access.TOKEN_PASS_MISSING_KEY)) }
    let location = session.home / ".token-pass-key"
    location.write(key, mode: 0o600)?
    secrets["AI_GATEWAY_API_KEY"] = location.display()
  }
  let log = f"{plan.output}.acp.log"
  let job = fp"{plan.output}.job.json"
  var record: Map[Any] = {
    transport: "acp", nonce, cwd: session.grant.cwd, fxHome: home, output: plan.output, errors: plan.errors, prompt: request.prompt,
    selection: {provider: target.provider, model: target.model, effort: target.effort, runtimeVersion: target.runtime},
    executable: binary()?.display(), args: ["acp", "--provider", target.provider ?? "", "--model", target.model, "--effort", target.effort, "--log-file", log],
    acp_log: log, events: f"{plan.output}.events.ndjson", ungated_tools: UNGATED_TOOLS, approve_shell: !request.read_only, mcp_servers: [],
    env: variables, env_files: secrets, wallMs: WALL_MS, deadlineAt: time.now() + WALL_MS, maxSteps: session.max_steps,
    exhaustion: {dir: f"{home}/sessions/v2", retry_after_seconds: WALL_MS / 1000},
  }
  if session.id != "" { record["resume"] = session.id }
  private_file(job, json.encode(record)?)?
  let argv = admission.recording(xsh_program.argv("fx_acp_supervisor.xsh", given: [job.display()])?, request.planned)
  let worker = admission.worker(argv, admission.leaf_of("fx", fp"{plan.output}"), supervisor_environment(session.grant.environment)?)?
  let pid = admission.start(worker, fp"{session.grant.cwd}", request.logs)?
  Ok(process_table.Run(pid:, output: plan.output, errors: plan.errors, started_at: plan.started_at, proc_start: process_table.start_time(pid)))
}

## Asks an FX run that works in DIRECTORY to end; false when its process cannot be proven to be that run.
export proc cancel(ran: process_table.Run, directory: Path) -> Bool {
  process_table.terminate(ran, directory, "supervisor")
}
