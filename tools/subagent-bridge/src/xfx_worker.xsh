##! Starts, continues and stops the bridge's opt-in XFX workers, which run the pinned `xfx acp` artifact under `fx_acp_supervisor.xsh` through a trusted-side loopback provider proxy or subscription broker.

use fx_supervision
use host_admission as admission
use json_record as records
use policy_data as data
use process_table
use provider_access as access
use session_record
use xfx_profiles
use xsh_program

## Refused: XFX may not run this work in this tree.
export error XfxError = Refused(message: Str)
## One XFX turn. RESUME is the token `xfx_run.xsh` gave for the session to continue. A read-only worker gets no shell.
export type Request = {directory: Path, logs: Path, prompt: Str, target: session_record.Target, read_only: Bool, resume: Str?, planned: admission.Planned?}

type SubscriptionCheck = {account: Str, host_id: Str, entitlement: Str}
type Grant = {cwd: Str, home: Str, port: Int, settings: Map[Any], environment: Map[Str], subscription: SubscriptionCheck?}
type Proxy = {pid: Int, proc_start: Str?, port: Int, leaf: Str, key_file: Str?}

## The wall time of an XFX run, which FX workers have too.
export const WALL_MS = 14400000
## The model steps of an XFX run, about four hours at 14 seconds each.
export const MAX_STEPS = 1000
const LARGEST_MAX_STEPS = 2000
const PROBE_LIMIT = 5s
const STATUS_TIMEOUT = 10s
const PORT_WAIT_MS = 20000
const PROVIDER = "opencode-go"
const SUBSCRIPTION = "subscription"

const NATIVE_ID = rx"^[a-zA-Z0-9_-]{1,128}$"
const DIGEST = rx"^[0-9a-f]{64}$"
const LAUNCHER_PREFIX = "exec '"
const LAUNCHER_SUFFIX = "' \"$@\""

let source = module.path() ?? p"xfx_worker.xsh"

pure refused(message: Str) -> Error {
  XfxError.Refused(message)
}

proc checkout() -> Result[Path, Error] {
  path.absolute(source.parent() / "../../..")
}

proc user_home() -> Result[Path, Error] {
  fp"{env.get("HOME")?}".resolve()
}

proc launcher() -> Result[Path, Error] {
  Ok(fp"{user_home()?.display()}/.local/bin/xfx")
}

proc payload_directory() -> Result[Path, Error] {
  let cache = env.get_or("XDG_DATA_HOME", "") ?? ""
  let base = if cache != "" { fp"{cache}" } else { fp"{user_home()?.display()}/.local/share" }
  Ok(base / "buildlib/cache/xfx")
}

# The pinned asset digest of this host's XFX archive from tools/sync/xfx.pin.json.
proc pinned_digest() -> Result[Str, Error] {
  let pin_path = fp"{checkout()?}/tools/sync/xfx.pin.json"
  let text = match pin_path.read_text() {
    Ok(found) => found
    Err(_) => { return Err(refused("Pinned XFX release unavailable: tools/sync/xfx.pin.json cannot be read")) }
  }
  let decoded = match json.decode(text) {
    Ok(value) => value
    Err(_) => { return Err(refused("Pinned XFX release unavailable: the pin is malformed")) }
  }
  let fields = match decoded.require(Map[Any]) {
    Ok(found) => found
    Err(_) => { return Err(refused("Pinned XFX release unavailable: the pin is malformed")) }
  }
  if records.field(fields, "schema") != 1 or records.field(fields, "repository") != "laputa-systems/xfx" {
    return Err(refused("Pinned XFX release unavailable: the pin has an unsupported schema or repository"))
  }
  let host = system.uname()?
  let machine = if host.machine in ["arm64", "aarch64"] { "arm64" } else { "x64" }
  let target = f"{host.sysname.lower()}-{machine}"
  guard let assets = records.object(records.field(fields, "assets")) else { return Err(refused("Pinned XFX release unavailable: the pin names no assets")) }
  guard let asset = records.object(records.field(assets, target)) else { return Err(refused(f"No XFX worker is pinned for {target}")) }
  let digest = records.text(asset, "sha256") ?? ""
  let size = records.integer(asset, "size") ?? 0
  if !DIGEST.matches(digest) or size <= 0 {
    return Err(refused("Pinned XFX release unavailable: the pin's asset digest or size is invalid"))
  }
  Ok(digest)
}

# The sync-managed launcher must select exactly the pinned payload directory and version.
proc installed_runtime() -> Result[Str, Error] {
  let digest = pinned_digest()?
  let location = launcher()?
  let text = match location.read_text() {
    Ok(found) => found
    Err(_) => { return Err(refused("Pinned XFX runtime unavailable: run sh sync tools xfx")) }
  }
  let lines = text.split("\n")
  if lines.len() != 3 or lines[0] != "#!/bin/sh" or lines[2] != "" { return Err(refused("Pinned XFX runtime unavailable: the launcher is not sync-managed")) }
  let line = lines[1]
  if !line.starts_with(LAUNCHER_PREFIX) or !line.ends_with(LAUNCHER_SUFFIX) { return Err(refused("Pinned XFX runtime unavailable: the launcher is not sync-managed")) }
  let program = line.byte_slice(LAUNCHER_PREFIX.byte_len(), length: line.byte_len() - LAUNCHER_PREFIX.byte_len() - LAUNCHER_SUFFIX.byte_len())
  let directory = if program.ends_with("/xfx") { program.byte_slice(0, length: program.byte_len() - 4) } else { "" }
  if directory == "" { return Err(refused("Pinned XFX runtime unavailable: the launcher is not sync-managed")) }
  let expected = f"{payload_directory()?.display()}/{digest}"
  if directory != expected { return Err(refused("Pinned XFX runtime unavailable: the installed payload does not match the pin; run sh sync tools xfx")) }
  for name in ["xfx", "bin/xsh", "xsht-config.ini", "src/main.xsh"] {
    match fs.stat(fp"{directory}/{name}", follow_symlinks: false) {
      Ok(stat) => { if stat.kind != "file" { return Err(refused("Pinned XFX runtime unavailable: the payload is incomplete")) } }
      Err(_) => { return Err(refused("Pinned XFX runtime unavailable: the payload is incomplete")) }
    }
  }
  let running = process.capture(process.command_argv(location.display(), [location.display(), "--version"],
                                                     env: {PATH: "/usr/bin:/bin:/usr/sbin:/sbin", HOME: user_home()?.display()},
                                                     env_clear: true, stdin: b"", timeout: PROBE_LIMIT)) ?? { |_| return Err(refused("Pinned XFX runtime unavailable: the launcher cannot run")) }
  if !running.status.ok { return Err(refused("Pinned XFX runtime unavailable: the launcher cannot run")) }
  let printed = (running.stdout.utf8() ?? "").trim()
  if !regex.compile("^[0-9]+\\.[0-9]+\\.[0-9]+$")?.matches(printed) { return Err(refused("Pinned XFX runtime unavailable: the launcher printed no version")) }
  Ok(printed)
}

proc subscription_enabled() -> Result[Bool, Error] {
  let switches = data.parse_switches((checkout()? / "harnesses.json").read_text()?)?
  Ok(data.on(switches, .XfxSubscription))
}

proc checked(target: session_record.Target) -> Result[Bool, Error] {
  match fx_supervision.assert_enabled(checkout()?, "xfx") {
    Ok(_) => ()
    Err(_) => { return Ok(false) }
  }
  let runtime = target.runtime ?? ""
  let provider = target.provider ?? ""
  if data.banned(target.model, data.BANNED_MODELS) or runtime != data.XFX_WORKER_RUNTIME_VERSION { return Ok(false) }
  if provider == SUBSCRIPTION {
    if target.model != data.XFX_SUBSCRIPTION_MODEL or target.effort != f"{data.XFX_SUBSCRIPTION_EFFORT}" { return Ok(false) }
    if !(subscription_enabled() ?? { |_| return Ok(false) }) { return Ok(false) }
  } else if provider != PROVIDER {
    return Ok(false)
  }
  match installed_runtime() {
    Ok(version) => Ok(version == runtime),
    Err(_) => Ok(false),
  }
}

## Whether XFX can run the target now: the switches allow it, its provider credential or subscription status resolves and the installed launcher selects the pinned runtime.
export proc available(target: session_record.Target) -> Bool {
  let usable = checked(target) ?? { |_| false }
  if !usable { return false }
  if (target.provider ?? "") == SUBSCRIPTION {
    match subscription_recheck() {
      Ok(_) => { return true }
      Err(_) => { return false }
    }
  }
  access.opencode_key() != null
}

proc boolean_of(fields: Map[Any], name: Str) -> Bool? {
  let value = records.field(fields, name)
  if value is Bool { return value == true }
  null
}

proc subscription_status() -> Result[Map[Any], Error] {
  let location = launcher()?
  var variables: Map[Str] = {HOME: user_home()?.display(), PATH: "/usr/bin:/bin:/usr/sbin:/sbin"}
  let state_home = env.get_or("XFX_STATE_HOME", "") ?? ""
  if state_home != "" { variables["XFX_STATE_HOME"] = state_home }
  let ran = process.capture(process.command_argv(location.display(), [location.display(), "subscription", "status", "--json"],
                                                  env: encoded(variables), env_clear: true, stdin: b"", timeout: STATUS_TIMEOUT)) ??
    { |_| return Err(refused("XFX subscription status is unavailable")) }
  if !ran.status.ok { return Err(refused("XFX subscription status is unavailable")) }
  let decoded = match json.decode(ran.stdout.utf8() ?? "") {
    Ok(value) => value
    Err(_) => { return Err(refused("XFX subscription status has an invalid shape")) }
  }
  guard let fields = records.object(decoded) else { return Err(refused("XFX subscription status has an invalid shape")) }
  Ok(fields)
}

proc subscription_recheck() -> Result[SubscriptionCheck, Error] {
  let fields = subscription_status()?
  guard let configured = boolean_of(fields, "configured") else { return Err(refused("XFX subscription status has an invalid shape")) }
  guard let plan_usage = boolean_of(fields, "plan_usage") else { return Err(refused("XFX subscription status has an invalid shape")) }
  guard let entitlement = records.object(records.field(fields, "entitlement")) else { return Err(refused("XFX subscription status has an invalid shape")) }
  guard let cached = boolean_of(entitlement, "cached") else { return Err(refused("XFX subscription status has an invalid shape")) }
  guard let expired = boolean_of(entitlement, "expired") else { return Err(refused("XFX subscription status has an invalid shape")) }
  let raw_host = records.field(fields, "host_id")
  if raw_host != null and !(raw_host is Str) { return Err(refused("XFX subscription status has an invalid shape")) }
  let raw_account = records.field(fields, "account")
  if raw_account != null and !(raw_account is Map[Any]) { return Err(refused("XFX subscription status has an invalid shape")) }
  let account = records.object(raw_account) ?? {}
  let raw_subject = records.field(account, "subject")
  if raw_subject != null and !(raw_subject is Str) { return Err(refused("XFX subscription status has an invalid shape")) }
  if !configured { return Err(refused("XFX subscription is not configured")) }
  if !plan_usage { return Err(refused("XFX subscription plan usage is not granted")) }
  let host_id = records.text(fields, "host_id") ?? ""
  if host_id == "" { return Err(refused("XFX subscription account is unknown")) }
  let account_subject = records.text(account, "subject") ?? ""
  if account_subject == "" { return Err(refused("XFX subscription account is unknown")) }
  if cached and expired { return Err(refused("XFX subscription entitlement is expired")) }
  var outcome = "unknown"
  if cached {
    let model_count = records.integer(entitlement, "model_count")
    guard let count = model_count else { return Err(refused("XFX subscription status has an invalid shape")) }
    if count < 0 { return Err(refused("XFX subscription status has an invalid shape")) }
    if count == 0 { return Err(refused("XFX subscription entitlement lists no models")) }
    outcome = "cached"
  }
  Ok(SubscriptionCheck(account: account_subject, host_id:, entitlement: outcome))
}

pure step_limit(target: session_record.Target) -> Int {
  if (target.provider ?? "") == SUBSCRIPTION { data.XFX_SUBSCRIPTION_BUDGETS.maxAgentSteps } else { MAX_STEPS }
}

pure target_wall_ms(target: session_record.Target) -> Int {
  if (target.provider ?? "") == SUBSCRIPTION { data.XFX_SUBSCRIPTION_BUDGETS.wallMs } else { WALL_MS }
}

pure budgets() -> Map[Any] {
  let limits = data.XFX_SUBSCRIPTION_BUDGETS
  {maxAgentSteps: limits.maxAgentSteps, wallMs: limits.wallMs, maxToolCalls: limits.maxToolCalls, maxOutputTokens: limits.maxOutputTokens,
   maxAttempts: limits.maxAttempts, maxContinuations: limits.maxContinuations}
}

pure subscription_pin(check: SubscriptionCheck, target: session_record.Target) -> Map[Any] {
  {provider: target.provider ?? SUBSCRIPTION, model: target.model, effort: target.effort, account: check.account,
   host_id: check.host_id, entitlement: check.entitlement}
}

proc environment(shell: Str, max_steps: Int) -> Result[Map[Str], Error] {
  let search = access.worker_environment()?["PATH"].utf8()?
  if search.split(":") |> any { |part| !part.starts_with("/") } { return Err(refused("XFX PATH entries must be absolute")) }
  Ok({
    HOME: user_home()?.display(), PATH: search, SHELL: shell, FX_MAX_AGENT_STEPS: f"{max_steps}", USR_SCOPED_WORKER: "1",
    GIT_EDITOR: ":", GIT_SEQUENCE_EDITOR: ":", GIT_MERGE_AUTOEDIT: "no",
  })
}

pure encoded(variables: Map[Str]) -> Map[Bytes] {
  {name: bytes.from_text(value) for {key: name, value} in variables}
}

proc port_file(plan: admission.Planned) -> Str {
  f"{plan.output}.proxy.port"
}

proc parent_file(plan: admission.Planned) -> Str {
  f"{plan.output}.supervisor.pid"
}

proc wait_port(location: Path) -> Result[Int, Error] {
  let deadline = time.monotonic()? + PORT_WAIT_MS * 1000000
  loop {
    let text = location.read_text() ?? ""
    if text != "" {
      let port = text.trim().parse_int() ?? 0
      if port > 0 { return Ok(port) }
    }
    if time.monotonic()? >= deadline { return Err(refused("The XFX provider proxy did not start")) }
    time.sleep(time.millis(20))
  }
}

proc generated_profile(tier: Str) -> Result[Map[Any], Error] {
  let location = checkout()? / f"dotfiles/base/.fx/profiles/{tier}/settings.json"
  let text = match location.read_text() {
    Ok(found) => found
    Err(_) => { return Err(refused(f"Generated XFX profile unavailable: {location}")) }
  }
  let decoded = match json.decode(text) {
    Ok(found) => found
    Err(_) => { return Err(refused(f"Generated XFX profile is not JSON: {location}")) }
  }
  guard let found = records.object(decoded) else { return Err(refused(f"Generated XFX profile is not an object: {location}")) }
  Ok(found)
}

proc subscription_settings(request: Request, cwd: Str, max_steps: Int, port: Int) -> Result[Map[Any], Error] {
  let target = request.target
  if target.model != data.XFX_SUBSCRIPTION_MODEL or target.effort != f"{data.XFX_SUBSCRIPTION_EFFORT}" {
    return Err(refused("Unsupported XFX subscription model or effort"))
  }
  var found = generated_profile(SUBSCRIPTION)?
  if (records.text(found, "provider") ?? "") != SUBSCRIPTION { return Err(refused("Generated XFX subscription profile provider mismatch")) }
  if (records.text(found, "effort") ?? "") != target.effort { return Err(refused("Generated XFX subscription profile effort mismatch")) }
  guard let models = records.object(records.field(found, "models")) else { return Err(refused("Generated XFX subscription profile has no models")) }
  if (records.text(models, SUBSCRIPTION) ?? "") != target.model { return Err(refused("Generated XFX subscription profile model mismatch")) }
  guard let providers = records.object(records.field(found, "providers")) else { return Err(refused("Generated XFX subscription profile has no providers")) }
  guard let connection = records.object(records.field(providers, SUBSCRIPTION)) else { return Err(refused("Generated XFX subscription profile has no connection")) }
  if (records.text(connection, "protocol") ?? "") != f"{data.XFX_SUBSCRIPTION_PROTOCOL}" {
    return Err(refused("Generated XFX subscription profile protocol mismatch"))
  }
  guard let auth = records.object(records.field(connection, "auth")) else { return Err(refused("Generated XFX subscription profile has no broker auth")) }
  if (records.text(auth, "type") ?? "") != "broker" { return Err(refused("Generated XFX subscription profile must use broker auth")) }
  if request.read_only {
    let scout = generated_profile("scout")?
    let tools = records.field(scout, "tools")
    let permissions = records.object(records.field(scout, "permission"))
    guard let read_only_permissions = permissions else { return Err(refused("Generated XFX scout profile has no permission map")) }
    found["tools"] = tools
    found["permission"] = read_only_permissions
  }
  var updated = connection
  updated["base_url"] = f"http://127.0.0.1:{port}/v1"
  var updated_providers = providers
  updated_providers[SUBSCRIPTION] = updated
  found["providers"] = updated_providers
  found["auto_upgrade"] = false
  found["max_agent_steps"] = max_steps
  found["workspaces"] = {[cwd]: {enableAllProjectMcpServers: false}}
  json.decode(json.encode(found)?)?.require(Map[Any])
}

proc settings(request: Request, cwd: Str, max_steps: Int, port: Int) -> Result[Map[Any], Error] {
  let provider = request.target.provider ?? PROVIDER
  if provider == SUBSCRIPTION { return subscription_settings(request, cwd, max_steps, port) }
  let tier = if request.read_only { "scout" } else { "worker" }
  var found = generated_profile(tier)?
  if (records.text(found, "provider") ?? "") != provider { return Err(refused(f"Generated XFX profile provider mismatch: {provider}")) }
  guard let models = records.object(records.field(found, "models")) else { return Err(refused("Generated XFX profile has no models")) }
  if (records.text(models, provider) ?? "") != request.target.model { return Err(refused("Generated XFX profile model mismatch")) }
  guard let providers = records.object(records.field(found, "providers")) else { return Err(refused("Generated XFX profile has no providers")) }
  guard let connection = records.object(records.field(providers, provider)) else { return Err(refused(f"Generated XFX profile has no connection for {provider}")) }
  var updated = connection
  updated["base_url"] = f"http://127.0.0.1:{port}/v1"
  var updated_providers = providers
  updated_providers[provider] = updated
  found["providers"] = updated_providers
  found["auto_upgrade"] = false
  found["max_agent_steps"] = max_steps
  found["workspaces"] = {[cwd]: {enableAllProjectMcpServers: false}}
  json.decode(json.encode(found)?)?.require(Map[Any])
}

proc profile_files(home: Path) -> Result[Unit, Error] {
  private_replace(home / "hooks.json", xfx_profiles.hooks_json()?)?
  private_replace(home / "hooks-trust.json", xfx_profiles.hooks_trust(home)?)?
  private_replace(home / "mcp.json", xfx_profiles.mcp_json()?)?
  let source = checkout()? / "dotfiles/base/.agents/instructions"
  let entries = match fs.children(source) {
    Ok(found) => found
    Err(_) => { return Err(refused(f"The XFX instructions directory is unavailable: {source}")) }
  }
  for entry in entries {
    if entry.kind != "file" { continue }
    let text = match entry.path.read_text() {
      Ok(found) => found
      Err(_) => { return Err(refused(f"Unreadable XFX instruction: {entry.name}")) }
    }
    let target = fp"{home}/.agents/instructions/{entry.name}"
    target.parent().mkdir(parents: true)?
    private_replace(target, text)?
  }
  Ok()
}

proc admitted(request: Request, max_steps: Int, port: Int) -> Result[Grant, Error] {
  match fx_supervision.assert_enabled(checkout()?, "xfx") {
    Ok(_) => ()
    Err(failure) => { return Err(failure) }
  }
  let provider = request.target.provider ?? ""
  var subscription: SubscriptionCheck? = null
  if provider == SUBSCRIPTION {
    match subscription_enabled() {
      Ok(enabled) => {
        if !enabled { return Err(refused("XFX subscription route is disabled in harnesses.json")) }
      }
      Err(failure) => { return Err(failure) }
    }
    if request.target.model != data.XFX_SUBSCRIPTION_MODEL or request.target.effort != f"{data.XFX_SUBSCRIPTION_EFFORT}" {
      return Err(refused("Unsupported XFX subscription model or effort"))
    }
    if (request.target.runtime ?? "") != data.XFX_WORKER_RUNTIME_VERSION {
      return Err(refused("Pinned XFX runtime/provider unavailable"))
    }
    match installed_runtime() {
      Ok(version) => {
        if version != (request.target.runtime ?? "") { return Err(refused("Pinned XFX runtime/provider unavailable")) }
      }
      Err(_) => { return Err(refused("Pinned XFX runtime/provider unavailable")) }
    }
    let check = subscription_recheck()?
    subscription = check
  } else if provider != PROVIDER or !available(request.target) {
    return Err(refused("Pinned XFX runtime/provider unavailable"))
  }
  if access.contributor_model(request.target.model) and !access.contributor_allowed(request.directory) {
    return Err(refused("Contributor-model data-use policy forbids this XFX worker"))
  }
  let cwd = request.directory.resolve()?.display()
  let home = user_home()?.display()
  if !cwd.starts_with(home + "/") { return Err(refused("An XFX worktree must be beneath the user's home")) }
  Ok(Grant(cwd:, home:, port:, settings: settings(request, cwd, max_steps, port)?, environment: environment("/bin/sh", max_steps)?, subscription:))
}

type Saved = {home: Path, id: Str, max_steps: Int, grant: Grant}

pure decoded_token(token: Str) -> Result[Map[Any], Error] {
  let prefix = f"xfx:{data.XFX_WORKER_RUNTIME_VERSION}:"
  if !token.starts_with(prefix) { return Err(refused("Unsupported XFX resume token")) }
  let text = token[prefix.count_chars()..].replace("-", with: "+").replace("_", with: "/")
  let padding = "=".repeat((4 - text.byte_len() % 4) % 4)?
  match json.decode((text + padding).base64_decode()?.utf8()?)?.require(Map[Any]) {
    Ok(found) => Ok(found)
    Err(_) => Err(refused("Unsupported XFX resume token"))
  }
}

# The settings that must stay identical across a resumed turn; the loopback proxy port changes every launch.
pure core(settings: Map[Any]) -> Str {
  let text = json.encode(settings)?
  let base = "http://127.0.0.1:"
  var result = ""
  var rest = text
  loop {
    guard let at = rest.find(base) else { result += rest; break }
    result += rest[..at] + base + "PORT/v1"
    rest = rest[at + base.byte_len()..]
    let slash = rest.find("/v1")
    if slash == null { result = ""; break }
    rest = rest[slash..]
  }
  result
}

proc saved(request: Request, token: Str, port: Int) -> Result[Saved, Error] {
  let mismatch = refused("XFX resume identity/worktree/pin mismatch")
  let found = decoded_token(token)?
  let home_text = records.text(found, "fxHome") ?? ""
  if !home_text.starts_with(f"{request.logs}/") { return Err(mismatch) }
  let max_steps = if "maxSteps" in found { records.integer(found, "maxSteps") ?? 0 } else { MAX_STEPS }
  if max_steps < 1 or max_steps > LARGEST_MAX_STEPS { return Err(refused("XFX saved configuration changed; refusing to resume")) }
  if (request.target.provider ?? "") == SUBSCRIPTION and max_steps != step_limit(request.target) {
    return Err(refused("XFX saved configuration changed; refusing to resume"))
  }
  let grant = admitted(request, max_steps, port)?
  let id = records.text(found, "id") ?? ""
  if records.field(found, "cwd") != grant.cwd or !NATIVE_ID.matches(id) or session_record.xfx_target(records.field(found, "selection")) != Ok(request.target) {
    return Err(mismatch)
  }
  if (request.target.provider ?? "") == SUBSCRIPTION {
    guard let pinned = records.object(records.field(found, "subscription")) else { return Err(mismatch) }
    guard let current = grant.subscription else { return Err(mismatch) }
    if (records.text(pinned, "account") ?? "") != current.account or (records.text(pinned, "host_id") ?? "") != current.host_id {
      return Err(refused("XFX subscription account changed; refusing to resume"))
    }
  }
  let current = records.read(fp"{home_text}/settings.json") ?? { |_| return Err(refused("XFX saved configuration is missing; refusing to resume")) }
  let current_map = records.object(current) ?? {}
  if core(current_map) != core(grant.settings) { return Err(refused("XFX saved configuration changed; refusing to resume")) }
  Ok(Saved(home: fp"{home_text}", id:, max_steps:, grant:))
}

## Refuses a continuation whose token, worktree, pins or saved private configuration do not match, without any effect.
export proc preflight_resume(request: Request) -> Result[Unit, Error] {
  let _ = saved(request, request.resume ?? "", 1)?
  Ok()
}

proc private_file(location: Path, text: Str) -> Result[Unit, Error] {
  location.write_new(text)?
  location.chmod(0o600)
}

proc private_replace(location: Path, text: Str) -> Result[Unit, Error] {
  let temporary = fp"{location}.tmp"
  temporary.write(text, mode: 0o600)?
  temporary.rename(to: location, overwrite: true)?
  Ok()
}

proc stop_proxy(proxy: Proxy, directory: Path) {
  let ran = process_table.Run(pid: proxy.pid, output: "", errors: "", started_at: "", proc_start: proxy.proc_start)
  let _ = process_table.terminate(ran, directory, "proxy")
  let _ = admission.release_leaf(proxy.leaf)
  if let key_file = proxy.key_file {
    let _ = fp"{key_file}".remove()
    let _ = fp"{key_file}".parent().remove()
  }
}

proc free_port() -> Result[Int, Error] {
  let listener = net.listen("127.0.0.1", 0)?
  let port = listener.port
  listener.close()?
  Ok(port)
}

proc key_file_state(location: Str) -> Str {
  match fs.stat(fp"{location}", follow_symlinks: false) {
    Ok(info) => {
      if info.kind != "file" { "missing" } else if info.mode.bit_and(0o077) != 0 { "shared" } else if info.size > 0 and info.size <= 4096 { "ready" } else { "missing" }
    }
    Err(_) => "missing"
  }
}

proc start_broker(request: Request, plan: admission.Planned, home: Path, target: session_record.Target) -> Result[Proxy, Error] {
  let directory = fp"{plan.output}.broker"
  directory.mkdir(parents: false)?
  directory.chmod(0o700)
  let key_file = f"{directory.display()}/key"
  let port = free_port()?
  let location = launcher()?
  let argv: List[Str] = [location.display(), "subscription", "broker", "--key-file", key_file, "--port", f"{port}"]
  var variables = environment("/bin/sh", step_limit(target))?
  let state_home = env.get_or("XFX_STATE_HOME", "") ?? ""
  if state_home != "" { variables["XFX_STATE_HOME"] = state_home }
  let leaf = admission.leaf_of("xfx-broker", fp"{plan.output}")
  let worker = admission.worker(argv, leaf, supervisor_environment(variables)?)?
  let out = fp"{plan.output}.broker.out"
  let err = fp"{plan.output}.broker.err"
  let pid = match admission.start(worker, request.logs, request.logs, out, err) {
    Ok(found) => found
    Err(failure) => {
      let _ = fp"{key_file}".remove()
      let _ = directory.remove()
      let _ = out.remove()
      let _ = err.remove()
      let _ = admission.release_leaf(leaf)
      return Err(failure)
    }
  }
  let deadline = time.monotonic()? + PORT_WAIT_MS * 1000000
  loop {
    let state = key_file_state(f"{key_file}")
    if state == "shared" {
      let _ = process.kill(pid, "KILL")
      let _ = admission.release_leaf(leaf)
      let _ = fp"{key_file}".remove()
      let _ = directory.remove()
      let _ = out.remove()
      let _ = err.remove()
      return Err(refused("XFX subscription broker key file is not private"))
    }
    let banner = ("xfx subscription broker listening on 127.0.0.1:" + f"{port}") in (out.read_text() ?? "")
    if state == "ready" and banner {
      return Ok(Proxy(pid:, proc_start: process_table.start_time(pid), port:, leaf:, key_file:))
    }
    if !process_table.exists(pid) or time.monotonic()? >= deadline {
      let _ = process.kill(pid, "KILL")
      let _ = admission.release_leaf(leaf)
      let _ = fp"{key_file}".remove()
      let _ = directory.remove()
      let _ = out.remove()
      let _ = err.remove()
      return Err(refused("XFX subscription broker did not start"))
    }
    time.sleep(time.millis(20))
  }
}

proc start_proxy(request: Request, plan: admission.Planned, home: Path, model: Str) -> Result[Proxy, Error] {
  let port_path = fp"{port_file(plan)}"
  let auth_path = fp"{plan.output}.proxy.auth.json"
  let words: List[Str] = [@data.pins().fx.authCommand]
  let upstream = f"{data.pins().fx.baseUrl}/chat/completions"
  let argv = xsh_program.argv("xfx_provider_proxy.xsh", ["--port-file", port_path.display(), "--upstream", upstream, "--model", model,
                                                          "--auth-file", auth_path.display(), "--parent-file", parent_file(plan)])?
  var variables = environment("/bin/sh", MAX_STEPS)?
  variables["FX_HOME"] = home.display()
  let session_override = env.get_or("FX_OPENCODE_SESSION", "") ?? ""
  if session_override != "" { variables["FX_OPENCODE_SESSION"] = session_override }
  let leaf = admission.leaf_of("xfx-proxy", fp"{plan.output}")
  let worker = admission.worker(argv, leaf, supervisor_environment(variables)?)?
  private_file(auth_path, json.encode(words)?)?
  let pid = match admission.start(worker, request.logs, request.logs, fp"{plan.output}.proxy.out", fp"{plan.output}.proxy.err") {
    Ok(found) => found
    Err(failure) => { let _ = auth_path.remove(); let _ = admission.release_leaf(leaf); return Err(failure) }
  }
  let port = match wait_port(port_path) {
    Ok(found) => found
    Err(failure) => {
      let _ = process.kill(pid, "KILL")
      let _ = admission.release_leaf(leaf)
      let _ = auth_path.remove()
      let _ = port_path.remove()
      let _ = fp"{plan.output}.proxy.out".remove()
      let _ = fp"{plan.output}.proxy.err".remove()
      return Err(failure)
    }
  }
  Ok(Proxy(pid:, proc_start: process_table.start_time(pid), port:, leaf:, key_file: null))
}

proc supervisor_environment(variables: Map[Str]) -> Result[Map[Bytes], Error] {
  var given = encoded(variables)
  let cache = env.get("SYNC_XSH_CACHE") ?? f"{env.get("XDG_CACHE_HOME") ?? f"{env.get("HOME")?}/.cache"}/usr-xsh"
  given["SYNC_XSH_CACHE"] = bytes.from_text(cache)
  given["XSH_MODULE_PATH"] = bytes.from_text((checkout()? / "tools/policy").display())
  Ok(given)
}

proc fresh(request: Request, home: Path, port: Int) -> Result[Saved, Error] {
  let max_steps = step_limit(request.target)
  let grant = admitted(request, max_steps, port)?
  private_file(home / "settings.json", json.encode(grant.settings)?)?
  profile_files(home)?
  Ok(Saved(home:, id: "", max_steps:, grant:))
}

## Starts an XFX turn in the background and returns its record.
export proc start(request: Request) -> Result[process_table.Run, Error] {
  let nonce = records.uuid()?
  let output = if let planned = request.planned { planned.output } else { (request.logs / f"{nonce}.xfx.json").display() }
  let plan = request.planned ?? admission.Planned(output:, errors: f"{output}.stderr", started_at: records.iso(time.now())?)
  let resumed = request.resume != null
  let subscription_provider = (request.target.provider ?? "") == SUBSCRIPTION
  var home = fp"{request.logs}/{nonce}.xfx-home"
  if let token = request.resume {
    home = saved(request, token, 0)?.home
  } else {
    let _ = admitted(request, step_limit(request.target), 0)?
    if !subscription_provider {
      home.mkdir(parents: false)?
      home.chmod(0o700)
    }
  }
  let proxy = if subscription_provider {
    start_broker(request, plan, home, request.target)?
  } else {
    start_proxy(request, plan, home, request.target.model)?
  }
  errdefer {
    stop_proxy(proxy, request.logs)
    if !resumed { let _ = home.remove() }
  }
  if !resumed and subscription_provider {
    home.mkdir(parents: false)?
    home.chmod(0o700)
  }
  let session = if resumed {
    let found = saved(request, request.resume ?? "", proxy.port)?
    private_replace(home / "settings.json", json.encode(found.grant.settings)?)?
    profile_files(home)?
    found
  } else {
    fresh(request, home, proxy.port)?
  }
  let target = request.target
  let log = f"{plan.output}.acp.log"
  let job = fp"{plan.output}.job.json"
  var variables = session.grant.environment
  variables["FX_HOME"] = home.display()
  variables["TMPDIR"] = request.logs.display()
  let wall_ms = target_wall_ms(target)
  var env_files: Map[Any] = {}
  if let key_file = proxy.key_file { env_files["XFX_BROKER_KEY"] = key_file }
  var record: Map[Any] = {
    transport: "acp", executor: "xfx", nonce, cwd: session.grant.cwd, fxHome: home.display(), output: plan.output, errors: plan.errors, prompt: request.prompt,
    selection: {provider: target.provider, model: target.model, effort: target.effort, runtimeVersion: target.runtime},
    executable: launcher()?.display(), args: ["acp", "--provider", target.provider ?? "", "--model", target.model, "--effort", target.effort, "--log-file", log],
    acp_log: log, events: f"{plan.output}.events.ndjson", ungated_tools: [], approve_shell: !request.read_only, mcp_servers: [],
    env: variables, env_files: env_files, wallMs: wall_ms, deadlineAt: time.now() + wall_ms, maxSteps: session.max_steps,
    exhaustion: {dir: f"{home.display()}/sessions/v2", retry_after_seconds: wall_ms / 1000},
    proxy: {pid: proxy.pid, proc_start: proxy.proc_start, port: proxy.port, leaf: proxy.leaf},
    parent_pid_file: parent_file(plan),
  }
  if let check = session.grant.subscription {
    record["subscription"] = subscription_pin(check, target)
    record["budgets"] = budgets()
  }
  if session.id != "" { record["resume"] = session.id }
  private_file(job, json.encode(record)?)?
  let argv = admission.recording(xsh_program.argv("fx_acp_supervisor.xsh", given: [job.display()])?, request.planned)
  let worker = admission.worker(argv, admission.leaf_of("xfx", fp"{plan.output}"), supervisor_environment(session.grant.environment)?)?
  let pid = admission.start(worker, fp"{session.grant.cwd}", request.logs)?
  Ok(process_table.Run(pid:, output: plan.output, errors: plan.errors, started_at: plan.started_at, proc_start: process_table.start_time(pid)))
}

## Asks an XFX run that works in DIRECTORY to end; false when its process cannot be proven to be that run.
export proc cancel(ran: process_table.Run, directory: Path) -> Bool {
  process_table.terminate(ran, directory, "supervisor")
}
