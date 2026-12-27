##! Inspect the home and report configuration problems.

use sync_bridges
use sync_capabilities
use sync_host
use sync_inventory
use sync_locked
use sync_net
use sync_ownership
use sync_uninstall

const BRIDGE = "subagent-bridge"
const BRIDGE_TABLE = "^\\[mcp_servers.subagent-bridge\\]"
const MAIL_TABLE = "^\\[mcp_servers.agent-mail\\]"
const UNBOUND_DIRECTORIES = ["/usr/local/sbin", "/usr/local/bin", "/usr/sbin", "/usr/bin", "/sbin", "/bin"]

## What doctor inspects: the checkout, the link target, the ownership record, the host platform, the harness switches, and the helper environments sync already builds.
export type Context = {root: Path, target: Path, owned: Path, platform: Str, triple: Str, switches: Map[Bool], worker: sync_bridges.WorkerEnv,
                       mail: sync_bridges.MailEnv, opencode: sync_bridges.OpencodeEnv}

# River rewrites config.toml itself, so sync checks these keys instead of owning the file; the text is also the patch that restores them.
const RIVER_PATCH = "{\"defaultModel\":\"river/deepseek-ai/DeepSeek-V4.1-Flash-1214\",\"defaultEffort\":\"max\",\"review\":{\"model\":\"river/deepseek-ai/DeepSeek-V4.1-Flash-1214\"},\"worktrees\":{\"location\":\"managed\"},\"models\":{\"river/deepseek-ai/DeepSeek-V4.1-Flash-1214\":{\"contextWindows\":[1000000,200000]}}}"
const RIVER_CLI = "'/Applications/River Pilot.app/Contents/MacOS/river-pilot' cli"

type Log = {out: List[Str], err: List[Str], issues: Int, shown: Int}

type Ran = {code: Int, out: Str, err: Str}

pure say(log: Log, text: Str) -> Log {
  Log(out: log.out.push(text), err: log.err, issues: log.issues, shown: log.shown)
}

pure ok(log: Log, text: Str) -> Log {
  say(log, f"ok: {text}")
}

pure warn(log: Log, text: Str) -> Log {
  say(log, f"warn: {text}")
}

pure problem(log: Log, text: Str) -> Log {
  Log(out: log.out.push(f"problem: {text}"), err: log.err, issues: log.issues + 1, shown: log.shown)
}

pure relay(log: Log, text: Str) -> Log {
  Log(out: log.out, err: log.err + text.lines(), issues: log.issues, shown: log.shown)
}

pure dump(log: Log, text: Str) -> Log {
  Log(out: log.out + text.lines(), err: log.err, issues: log.issues, shown: log.shown)
}

proc show(log: Log, quiet: Bool) -> Log {
  if !quiet {
    for line in log.out[log.shown..] {
      print $line
    }
  }
  Log(out: log.out, err: log.err, issues: log.issues, shown: log.out.len())
}

proc enabled(ctx: Context, name: Str) -> Bool {
  ctx.switches.get(name) ?? false
}

proc is_file(location: Path) -> Bool {
  match fs.stat(location, follow_symlinks: true) {
    Ok(stat) => stat.kind == "file"
    Err(_) => false
  }
}

proc is_dir(location: Path) -> Bool {
  match fs.stat(location, follow_symlinks: true) {
    Ok(stat) => stat.kind == "dir"
    Err(_) => false
  }
}

proc present(location: Path) -> Bool {
  match fs.stat(location, follow_symlinks: true) {
    Ok(_) => true
    Err(_) => false
  }
}

proc executable(location: Path) -> Bool {
  fs.access(location, execute: true, follow_symlinks: true) ?? false
}

proc readable(location: Path) -> Bool {
  fs.access(location, read: true, follow_symlinks: true) ?? false
}

pure variables(extra: Map[Str]) -> Map[Bytes] {
  var merged: Map[Bytes] = {}
  for pair in extra {
    merged = merged.set(pair.key, bytes.from_text(pair.value))
  }
  merged
}

proc launch(program: Str, argv: List[Str], extra: Map[Str], scratch: Path, name: Str, merged: Bool) -> Result[Ran, Error] {
  let out = fp"{scratch}/{name}"
  let err = if merged { out } else { fp"{scratch}/{name}-errors" }
  let plan = process.command_argv(program, argv, env: variables(extra), stdout: out, stderr: err, stdout_append: true, stderr_append: true)
  let status = process.run(plan)?
  Ok(Ran(code: status.shell_code()?, out: out.read_text()?, err: if merged { "" } else { err.read_text()? }))
}

proc sync_command(ctx: Context, arguments: List[Str], extra: Map[Str], scratch: Path, name: Str, merged: Bool) -> Result[Ran, Error] {
  launch("sh", ["sh", fp"{ctx.root}/sync".display()] + arguments, extra, scratch, name, merged)
}

pure complete_lines(text: Str) -> List[Str] {
  let lines = text.lines()
  if text.ends_with("\n") or lines.len() == 0 { lines } else { lines[0..lines.len() - 1] }
}

pure without_newlines(text: Str) -> Str {
  var rest = text
  while rest.ends_with("\n") {
    rest = rest[0..rest.count_chars() - 1]
  }
  rest
}

pure leading_tabs(text: Str) -> Str {
  var rest = text
  while rest.starts_with("\t") {
    rest = rest[1..]
  }
  rest
}

pure trailing_tabs(text: Str) -> Str {
  var rest = text
  while rest.ends_with("\t") {
    rest = rest[0..rest.count_chars() - 1]
  }
  rest
}

proc links_section(ctx: Context, log: Log, scratch: Path) -> Result[Log, Error] {
  var next = say(log, "links:")
  let plan = sync_command(ctx, ["plan"], {TARGET: ctx.target.display(), TMPDIR: scratch.display(), SYNC_XSH_DOCTOR_LINK_PLAN: "1"},
                          scratch, "plan", true)?
  let lines = plan.out.lines()
  let missing = [line for line in lines if line.starts_with("LINK:")].len()
  let conflicts = [line for line in lines if line.starts_with("CONFLICT:")].len()
  let prunes = [line for line in lines if line.starts_with("PRUNE:")].len()
  if missing == 0 and conflicts == 0 and prunes == 0 and plan.code == 0 {
    return Ok(ok(next, "all declared layer links match"))
  }
  if missing > 0 or conflicts > 0 or prunes > 0 {
    next = problem(next, f"{missing} missing, {conflicts} conflicting, {prunes} obsolete layer links")
    for line in lines {
      if line.starts_with("LINK:") or line.starts_with("CONFLICT:") or line.starts_with("PRUNE:") { next = say(next, line) }
    }
  }
  if plan.code != 0 and conflicts == 0 {
    next = dump(problem(next, f"sync plan failed ({plan.code})"), plan.out)
  }
  Ok(next)
}

proc recorded_present(kind: Str, recorded: Str) -> Bool {
  return true when kind not in ["F", "D", "K"]
  return false when recorded == ""
  match kind {
    "F" => present(Path(recorded))
    "D" => is_dir(Path(recorded))
    else => executable(Path(recorded))
  }
}

proc owned_section(ctx: Context, log: Log) -> Result[Log, Error] {
  var next = say(log, "owned paths:")
  if !is_file(ctx.owned) { return Ok(ok(next, "no ownership record (fresh installation)")) }
  var missing = 0
  for line in complete_lines(ctx.owned.read_text()?) {
    let parts = leading_tabs(line).split("\t", maxsplit: 1)
    let kind = parts[0]
    let recorded = if parts.len() > 1 { trailing_tabs(leading_tabs(parts[1])) } else { "" }
    if recorded_present(kind, recorded) { continue }
    next = say(next, f"missing: {recorded}")
    missing += 1
  }
  next = if missing == 0 { ok(next, "recorded files and installations exist") } else { problem(next, f"{missing} recorded paths are missing or broken") }
  proofs_row(ctx, next)
}

proc proofs_row(ctx: Context, log: Log) -> Result[Log, Error] {
  let inventory = sync_uninstall.records(ctx.owned)?
  let manifest = match sync_ownership.load(ctx.owned) {
    Ok(found) => found
    Err(failure) => { return Ok(warn(log, f"uninstall cannot read the ownership proofs: {failure.message}")) }
  }
  let findings = match sync_uninstall.audit(inventory, manifest, sync_uninstall.releases_cache(env.path("HOME")?)?) {
    Ok(found) => found
    Err(failure) => { return Ok(warn(log, f"uninstall cannot check the ownership proofs: {failure.message}")) }
  }
  let drifted = [found for found in findings if found.state == "drifted"]
  let unverified = [found for found in findings if found.state == "unverified"]
  let intents = [found for found in findings if found.state == "intent"]
  let counts = f"{drifted.len()} drifted, {unverified.len()} unverified"
  return Ok(ok(log, f"uninstall would remove every recorded path ({counts})")) when findings.len() == 0
  let refused = drifted.len() + unverified.len()
  var next = if refused > 0 {
    warn(log, f"uninstall would refuse {refused} recorded paths ({counts})")
  } else {
    warn(log, f"uninstall would leave {intents.len()} unproven install intents in place ({counts})")
  }
  for found in findings {
    next = say(next, f"{found.state}: {found.item.path.display()}")
  }
  if unverified.len() > 0 {
    next = say(next, f"sh sync prove records the missing proofs for the {unverified.len()} unverified paths")
  }
  if drifted.len() > 0 {
    next = say(next, f"sh sync prove --drifted would also accept the {drifted.len()} drifted paths listed above as sync's own whatever changed in them, and uninstall would then delete them; use it only for paths you know sync installed")
  }
  if intents.len() > 0 {
    next = say(next, "run sh sync tools to finish the interrupted install; until then uninstall leaves the intent in place")
  }
  Ok(next)
}

proc alpine_programs_section(ctx: Context, log: Log) -> Result[Log, Error] {
  let host = sync_inventory.host(ctx.platform, ctx.triple.split("-")[0], ctx.target)?
  let tools = sync_inventory.default_tools(host, fp"{ctx.root}/host/alpine/tools-server.txt", ctx.switches)?
  let absent = [program for program in sync_inventory.alpine_programs(tools) if !(process.which(program[0]) is Ok(_))]
  if absent.len() == 0 { return Ok(ok(log, "the programs Alpine provides for this CPU are installed")) }
  let packages = [program[1] for program in absent].join(separator: " ")
  Ok(problem(log, f"programs Alpine provides for this CPU are missing: apk add {packages}"))
}

proc tools_section(ctx: Context, log: Log, scratch: Path) -> Result[Log, Error] {
  var next = say(log, "default tools:")
  if sync_net.portable()? { next = alpine_programs_section(ctx, next)? }
  let listed = sync_command(ctx, ["list"], {}, scratch, "tools", false)?
  if listed.code != 0 {
    return Ok(dump(problem(next, "could not read sync default tools"), listed.err))
  }
  let launchers = sync_command(ctx, ["launchers"] + listed.out.words(), {}, scratch, "launchers", false)?
  next = relay(next, launchers.err)
  if launchers.code != 0 { next = problem(next, "could not read sync tool launchers") }
  var missing = 0
  for line in complete_lines(launchers.out) {
    let words = line.words()
    if words.len() == 0 { continue }
    for launcher in words[1..] {
      if !executable(fp"{ctx.target}/.local/bin/{launcher}") {
        next = say(next, f"missing: {words[0]} (~/.local/bin/{launcher})")
        missing += 1
      }
    }
  }
  Ok(if missing == 0 { ok(next, "default tool launchers exist") } else { problem(next, f"{missing} default tool launchers are missing") })
}

proc cached_tools_section(ctx: Context, log: Log) -> Result[Log, Error] {
  let site = match sync_locked.site(ctx.target, fp"{ctx.root}/tools/sync/tools.lock.json", ctx.triple, ctx.owned) {
    Ok(found) => found
    Err(failure) => { return Ok(warn(log, f"could not inspect cached tools: {failure.message}")) }
  }
  let installed = match sync_locked.installed_locked(site) {
    Ok(found) => found
    Err(failure) => { return Ok(warn(log, f"could not inspect cached tools: {failure.message}")) }
  }
  return Ok(log) when installed.len() == 0
  var names: List[Str] = []
  var labels: Map[Str] = {}
  for entry in installed {
    names = names.push(entry.lock_tool)
    labels = labels.set(entry.lock_tool, entry.tool)
  }
  let checked = match sync_locked.run_tool_check(ctx.root, site, "verify", names) {
    Ok(found) => found
    Err(failure) => { return Ok(problem(log, f"could not verify cached tool payloads: {failure.message}")) }
  }
  var next = say(log, "cached tools:")
  if checked.err != "" { next = say(next, checked.err) }
  var failures = 0
  var unverifiable = 0
  for line in checked.lines {
    let label = labels.get(line.tool) ?? line.tool
    if line.status == .Failed {
      next = problem(next, f"cached tool payload failed verification: {label}: {line.detail}")
      failures += 1
    } else if line.status == .Unverifiable {
      next = warn(next, f"cached tool payload cannot be verified: {label}: {line.detail}")
      unverifiable += 1
    }
  }
  if checked.code != 0 and failures == 0 and unverifiable == 0 {
    next = problem(next, if checked.err != "" { f"could not verify cached tool payloads: {checked.err}" } else { "cached tool verification failed" })
  }
  if failures == 0 and unverifiable == 0 and checked.code == 0 and checked.err == "" {
    return Ok(ok(next, "cached tool payloads verify"))
  }
  if failures > 0 { next = say(next, "sh sync prove repairs cached tool payloads that fail verification") }
  Ok(next)
}

proc bridge_wanted(ctx: Context, harness: Str) -> Bool {
  !enabled(ctx, BRIDGE) or (enabled(ctx, harness) and executable(fp"{ctx.target}/.local/bin/{harness}"))
}

proc worker_section(ctx: Context, log: Log, label: Str, claude: Bool) -> Result[Log, Error] {
  let core = !enabled(ctx, "pi")
  let outcome = if claude { sync_bridges.claude_run(ctx.worker, "check", core) } else { sync_bridges.pi_run(ctx.worker, "check", core) }
  match outcome {
    Ok(_) => Ok(ok(log, if enabled(ctx, BRIDGE) { f"{label} bridge is configured" } else { f"{label} bridge is disabled and unregistered" }))
    Err(failure) => Ok(dump(problem(log, f"{label} MCP bridge configuration is stale"), failure.message))
  }
}

proc table_present(config: Path, pattern: Str) -> Result[Bool, Error] {
  let table = regex.compile(pattern)?
  Ok([line for line in (config.read_text() ?? "").lines() if table.matches(line)].len() > 0)
}

proc codex_section(ctx: Context, log: Log) -> Result[Log, Error] {
  let config = fp"{ctx.target}/.codex/config.toml"
  return Ok(log) when !enabled(ctx, "codex") or !is_file(config)
  var next = log
  let bridge = table_present(config, BRIDGE_TABLE)?
  if enabled(ctx, BRIDGE) {
    next = if !bridge {
      problem(next, "Codex MCP bridge is missing from config.toml")
    } else if !executable(fp"{ctx.target}/.local/bin/{BRIDGE}") {
      problem(next, f"Codex MCP bridge launcher {BRIDGE} is missing or not executable (~/.local/bin/{BRIDGE})")
    } else {
      ok(next, "Codex bridge is configured")
    }
  } else if bridge {
    next = problem(next, "disabled Codex MCP bridge is still registered")
  } else {
    next = ok(next, "Codex bridge is disabled and unregistered")
  }
  if table_present(config, MAIL_TABLE)? {
    Ok(ok(next, "Codex agent-mail MCP server is configured"))
  } else {
    Ok(problem(next, "Codex agent-mail MCP server is missing from config.toml"))
  }
}

type GrokCli = {auto_update: Bool}
type GrokConfig = {cli: GrokCli, compat: Map[Map[Bool]]}

proc grok_isolated(config: Path) -> Bool {
  guard let found = try { toml.read(config)?.require(GrokConfig)? } else { return false }
  let cells = [value for table in found.compat.values() for value in table.values()]
  !found.cli.auto_update and found.compat.keys() == ["claude", "codex", "cursor"] and true not in cells
}

proc grok_section(ctx: Context, log: Log) -> Result[Log, Error] {
  return Ok(log) when !enabled(ctx, "grok")
  let config = fp"{ctx.target}/.grok/config.toml"
  var next = log
  next = if !is_file(config) {
    problem(next, "Grok config.toml is missing; run sync links with the grok switch on")
  } else if !grok_isolated(config) {
    problem(next, "Grok compatibility cells or auto-update opt-out are missing from config.toml; other harnesses' configuration may be discovered")
  } else {
    ok(next, "Grok compatibility cells are off and auto-update is disabled in config.toml")
  }
  if !executable(fp"{ctx.target}/.local/bin/grok") {
    next = problem(next, "Grok launcher is missing or not executable; run sync tools grok")
  }
  Ok(next)
}

pure river_drift(wanted: Map[Any], found: Any, prefix: Str) -> List[Str] {
  collect {
    for key in wanted.keys() {
      let want = wanted[key]
      let have = if found is Map[Any] { found.get(key) ?? null } else { null }
      if want is Map[Any] {
        yield @river_drift(want, have, f"{prefix}{key}.")
      } else if have != want {
        yield prefix + key
      }
    }
  }
}

proc river_section(ctx: Context, log: Log) -> Result[Log, Error] {
  let config = fp"{ctx.target}/.config/river-pilot/config.toml"
  let agent = fp"{ctx.target}/Library/LaunchAgents/ai.river.pilot.daemon.plist"
  return Ok(log) when !is_file(config) and !is_file(agent)
  let found: Any = match toml.read(config) {
    Ok(read) => read
    Err(_) => null
  }
  let drifted = river_drift(json.decode(RIVER_PATCH)?.require(Map[Any])?, found, "")
  let next = if drifted == [] { ok(log, "River Pilot model, effort and worktree settings match") } else {
    problem(log, f"River Pilot config.toml differs in {drifted.join(", ")}; run: {RIVER_CLI} act set_config patch:='{RIVER_PATCH}'")
  }
  let environment = if is_file(agent) { agent.read_text()? } else { "" }
  let tools = f"{ctx.target}/.local/bin"
  let found_path = rx"<key>PATH</key>\s*<string>([^<]*)</string>".captures(environment)
  let directories = if found_path.len() == 2 { found_path[1].split(":") } else { UNBOUND_DIRECTORIES }
  let reachable = if tools in directories { ok(next, "River Pilot daemon PATH has ~/.local/bin") } else {
    problem(next, f"River Pilot daemon PATH lacks {tools}, so its search tool cannot find rg; run: plutil -replace EnvironmentVariables.PATH -string \"{(directories + [tools]).join(":")}\" {agent}, then reload the ai.river.pilot.daemon LaunchAgent")
  }
  Ok(if rx"<key>SHELL</key>\s*<string>/bin/zsh</string>".matches(environment) {
    ok(reachable, "River Pilot daemon runs commands through zsh")
  } else {
    problem(reachable, f"River Pilot daemon has no SHELL=/bin/zsh, so its commands cannot load the login PATH; run: plutil -replace EnvironmentVariables.SHELL -string /bin/zsh {agent}, then reload the ai.river.pilot.daemon LaunchAgent")
  })
}

proc mail_section(ctx: Context, log: Log) -> Result[Log, Error] {
  let any = enabled(ctx, "codex") or enabled(ctx, "claude") or enabled(ctx, "opencode") or enabled(ctx, "pi")
  return Ok(log) when !any
  match sync_bridges.mail_check(ctx.mail) {
    Ok(_) => Ok(ok(log, "agent-mail is registered and Intercom is retired"))
    Err(failure) => Ok(dump(problem(log, "agent-mail is unregistered or the old Intercom installation remains"), failure.message))
  }
}

proc opencode_section(ctx: Context, log: Log) -> Result[Log, Error] {
  return Ok(log) when !bridge_wanted(ctx, "opencode")
  match sync_bridges.opencode_verify_absent(ctx.opencode) {
    Ok(_) => Ok(ok(log, "OpenCode bridge is not registered"))
    Err(failure) => Ok(dump(problem(log, "OpenCode MCP bridge is registered"), failure.message))
  }
}

proc capability_section(ctx: Context, log: Log) -> Result[Log, Error] {
  let policy = fp"{ctx.root}/tools/policy/policy.generated.json"
  return Ok(log) when !is_file(policy)
  match sync_capabilities.unverified(policy, fp"{ctx.root}/harnesses.json") {
    Ok(found) => {
      if found.len() == 0 { return Ok(ok(log, "enabled harness lifecycle capabilities are verified or documented")) }
      var next = log
      for line in found {
        next = warn(next, line)
      }
      Ok(next)
    }
    Err(failure) => Ok(dump(warn(log, "capability inventory could not be read"), f"capabilities: {failure.message}"))
  }
}

proc agent_section(ctx: Context, log: Log) -> Result[Log, Error] {
  var next = say(log, "agent configuration:")
  if sync_net.portable()? {
    if enabled(ctx, "opencode") { next = opencode_section(ctx, next)? }
    return instructions_section(ctx, next)
  }
  if is_file(fp"{ctx.root}/tools/sync/bridge_worker.xsh") and bridge_wanted(ctx, "claude") {
    next = worker_section(ctx, next, "Claude", true)?
  }
  next = codex_section(ctx, next)?
  next = grok_section(ctx, next)?
  next = river_section(ctx, next)?
  next = mail_section(ctx, next)?
  if is_file(fp"{ctx.root}/tools/sync/bridge_worker.xsh") and bridge_wanted(ctx, "pi") {
    next = worker_section(ctx, next, "Pi", false)?
  }
  next = opencode_section(ctx, next)?
  next = capability_section(ctx, next)?
  instructions_section(ctx, next)
}

proc instructions_section(ctx: Context, log: Log) -> Result[Log, Error] {
  var next = log
  let instructions = fp"{ctx.root}/dotfiles/base/.agents/instructions/AGENTS.md"
  next = if is_file(instructions) and !readable(fp"{ctx.target}/.agents/instructions/AGENTS.md") {
    problem(next, "canonical agent instructions are unavailable at ~/.agents/instructions/AGENTS.md")
  } else {
    ok(next, "canonical agent instructions are available or not declared")
  }
  Ok(if is_dir(fp"{ctx.root}/dotfiles/base/.agents/skills") and !is_dir(fp"{ctx.target}/.agents/skills") {
    problem(next, "shared agent skills are unavailable at ~/.agents/skills")
  } else {
    ok(next, "shared agent skills are available or not declared")
  })
}

proc docker_current_context(location: Path) -> Str? {
  return null when !is_file(location)
  let text = match location.read_text() {
    Ok(found) => found
    Err(_) => { return null }
  }
  let value = match json.decode(text) {
    Ok(found) => found
    Err(_) => { return null }
  }
  let object = match value.require(Map[Any]) {
    Ok(found) => found
    Err(_) => { return null }
  }
  match object.get("currentContext") {
    Ok(field) => match field.require(Str) {
      Ok(context) => if context == "" { null } else { context }
      Err(_) => null
    }
    Err(_) => null
  }
}

proc docker_section(ctx: Context, log: Log) -> Result[Log, Error] {
  let context = if let found = docker_current_context(fp"{ctx.target}/.docker/config.json") { found } else { return Ok(log) }
  let endpoint = if ctx.platform == "darwin" { f"unix://{ctx.target}/.local/share/ctrs/run/docker.sock" } else { "unix:///run/ctrs/docker.sock" }
  let quoted = json.encode(context) ?? context
  Ok(warn(log, f"~/.docker/config.json sets currentContext {quoted}: the docker launcher targets ctrs for CLI calls while Docker SDK consumers resolve that context; export DOCKER_HOST={endpoint} to pin both to ctrs"))
}

proc macos_section(ctx: Context, log: Log, scratch: Path, quiet: Bool) -> Result[Log, Error] {
  var next = show(say(log, "macOS packages:"), quiet)
  match process.which("brew") {
    Err(_) => { next = problem(next, "Homebrew is missing") }
    Ok(brew) => {
      let file = f"--file={ctx.root}/host/macos/Brewfile"
      let ran = launch(brew.display(), ["brew", "bundle", "check", file], {HOMEBREW_NO_AUTO_UPDATE: "1", HOMEBREW_NO_ANALYTICS: "1"}, scratch, "brew", true)?
      next = if ran.code == 0 { ok(next, "Brewfile packages are installed") } else { dump(problem(next, "Brewfile packages missing or check failed"), ran.out) }
    }
  }
  next = show(say(next, "macOS shell:"), quiet)
  let selected = match launch("readlink", ["readlink", "/private/var/select/sh"], {}, scratch, "readlink", false) {
    Ok(ran) => {
      next = relay(next, ran.err)
      without_newlines(ran.out)
    }
    Err(_) => ""
  }
  Ok(if selected == "/bin/dash" {
    ok(next, "/bin/sh runs dash")
  } else {
    problem(next, f"/bin/sh runs {selected}, not dash; run: sh host/macos/setup-macos posix-sh")
  })
}

proc unbound_validator(search: Str) -> Path? {
  for directory in search.split(":") {
    let candidate = if directory == "" { p"unbound-checkconf" } else { fp"{directory}/unbound-checkconf" }
    if sync_inventory.runnable(candidate) { return candidate }
  }
  null
}

proc alpine_section(log: Log, scratch: Path, quiet: Bool) -> Result[Log, Error] {
  return Ok(log) when !sync_host.is_alpine()?
  let configuration = sync_inventory.host_path("/etc/unbound/unbound.conf")?
  return Ok(log) when !sync_locked.lexists(configuration.parent())
  let next = show(say(log, "Alpine DNS:"), quiet)
  let directories = [sync_inventory.host_path(directory)?.display() for directory in UNBOUND_DIRECTORIES]
  let search = [@directories, env.get_or("PATH", "")?].join(":")
  let validator = unbound_validator(search)
  if validator == null or !is_file(configuration) { return Ok(problem(next, "Unbound configuration or validator is missing")) }
  let ran = launch((validator ?? p"").display(), ["unbound-checkconf", configuration.display()], {PATH: search}, scratch, "unbound", true)?
  Ok(if ran.code == 0 { ok(next, "Unbound configuration parses") } else { dump(problem(next, "Unbound configuration fails validation"), ran.out) })
}

proc inspect(ctx: Context, scratch: Path, quiet: Bool) -> Result[Log, Error] {
  var log = Log(out: [], err: [], issues: 0, shown: 0)
  log = show(links_section(ctx, log, scratch)?, quiet)
  log = show(owned_section(ctx, log)?, quiet)
  log = show(tools_section(ctx, log, scratch)?, quiet)
  log = show(cached_tools_section(ctx, log)?, quiet)
  log = show(agent_section(ctx, log)?, quiet)
  log = show(docker_section(ctx, log)?, quiet)
  if ctx.platform == "darwin" {
    log = macos_section(ctx, log, scratch, quiet)?
  } else {
    log = alpine_section(log, scratch, quiet)?
  }
  log = show(log, quiet)
  if log.issues == 0 {
    return Ok(show(ok(log, "doctor passed"), quiet))
  }
  Ok(Log(out: log.out, err: log.err.push(f"doctor: {log.issues} issue(s)"), issues: log.issues, shown: log.shown))
}

proc tail(log: Log) {
  let text = (if log.err.len() > 0 { log.err } else { log.out }).join("\n").trim()
  let lines = if text != "" { text.lines() } else { ["exit 1"] }
  for line in lines[if lines.len() > 20 { lines.len() - 20 } else { 0 }..] {
    let clipped = if line.count_chars() > 200 { line[0..200] } else { line }
    eprint $clipped
  }
}

## Print the home configuration findings, or with `quiet`, only the last 20 lines (each clipped to 200 characters) of a failing run; returns 0 when nothing is wrong and 1 otherwise.
export proc doctor(ctx: Context, quiet: Bool) -> Result[Int, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let log = inspect(ctx, scratch.host_path()?, quiet)?
  if log.issues == 0 {
    if !quiet {
      for line in log.err {
        eprint $line
      }
    }
    return Ok(0)
  }
  if quiet {
    tail(log)
  } else {
    for line in log.err {
      eprint $line
    }
  }
  Ok(1)
}
