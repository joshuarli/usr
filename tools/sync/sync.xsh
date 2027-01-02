##! Dispatch the sync commands the XSH executor supports; every other command fails without falling back to Python.

use check_graph
use sync_auth
use sync_bridges
use sync_doctor
use sync_fleet
use sync_fleet_repos
use sync_harness_tools
use sync_home
use sync_host
use sync_inventory
use sync_links
use sync_locked
use sync_net
use sync_ownership
use sync_pi_tasks
use sync_report
use sync_tools
use sync_stats
use sync_uninstall
use sync_usr_hook
use tool_cache

error DispatchError = Usage | Failed

if args.len() < 3 {
  eprint "usage: sync.xsh ROOT TOOLS_LOCK TRIPLE [COMMAND [ARGS...]]"
  exit 2
}
let root = Path(args[0])
let tools_lock = Path(args[1])
let triple = args[2]
let command = if args.len() > 3 { args[3] } else { "apply" }
let arguments: List[Str] = args[4..]
let platform = if triple.ends_with("-apple-darwin") { "darwin" } else { "linux" }
let arch = triple.split("-")[0]

proc home() -> Result[Path, Error] {
  env.path("HOME")
}

proc link_target() -> Result[Path, Error] {
  env.path("TARGET", fallback: home()?)
}

proc same_home() -> Result[Bool, Error] {
  Ok((link_target()?.resolve() ?? link_target()?.normalize()) == (home()?.resolve() ?? home()?.normalize()))
}

pure lexical(raw: Str) -> Path {
  let root = if raw.starts_with("//") and !raw.starts_with("///") { "//" } else if raw.starts_with("/") { "/" } else { "" }
  Path(root + [part for part in raw.split("/") if part != "" and part != "."].join(separator: "/"))
}

proc ownership_file() -> Result[Path, Error] {
  let custom = env.get_or("DL_OWNED_FILE", "")?
  return Ok(lexical(custom)) when custom != ""
  let state = env.get_or("XDG_STATE_HOME", "")?
  Ok(lexical(f"{if state == "" { f"{home()?}/.local/state" } else { state }}/sync/dl-owned"))
}

proc link_state() -> Result[Path, Error] {
  return ownership_file() when env.get_or("DL_OWNED_FILE", "")? != "" or same_home()?
  Ok(lexical(f"{link_target()?}/.local/state/sync/dl-owned"))
}

proc previous_state() -> Result[Path, Error] {
  Ok(lexical(f"{home()?}/.local/state/sync/dl-owned"))
}

proc settle_state() -> Result[Unit, Error] {
  return Ok() when env.get_or("DL_OWNED_FILE", "")? != ""
  let record = ownership_file()?
  sync_ownership.settle(record, previous_state()?, fp"{record.parent().parent()}/make/dl-owned")
}

proc migration_lines() -> Result[List[sync_report.TaskLine], Error] {
  return Ok([]) when env.get_or("DL_OWNED_FILE", "")? != "" or !same_home()?
  let record = ownership_file()?
  match sync_ownership.migration(record, previous_state()?, fp"{record.parent().parent()}/make/dl-owned") {
    Ok(found) => {
      if let detail = found { return Ok([sync_report.TaskLine(name: "ownership", state: "apply", detail: detail)]) }
      Ok([])
    }
    Err(failure) => Ok([sync_report.TaskLine(name: "ownership", state: "conflict", detail: failure.message)])
  }
}

proc python_class(failure: Error) -> Str {
  return "LinkApplyError" when failure is sync_links.LinkError.Apply
  return "LinkError" when failure is sync_links.LinkError.Invalid
  return "ValueError" when failure is sync_links.LinkError.Policy or failure is sync_links.LinkError.Journal
  return "RuntimeError" when failure is DispatchError.Failed
  "OSError"
}

proc plan_links() -> Result[sync_links.Plan, Error] {
  sync_links.plan(sync_links.discover(root, link_target()?, platform)?, link_state()?)
}

proc observe_links() -> Result[check_graph.Probe, Error] {
  match plan_links() {
    Ok(plan) => {
      let detail = sync_links.lines(plan).join(separator: "; ")
      Ok(check_graph.Probe(current: sync_links.converged(plan), detail: if detail == "" { "links match" } else { detail },
                           conflict: plan.conflicts.len() > 0))
    }
    Err(failure) => Ok(check_graph.Probe(current: false, detail: failure.message, conflict: true))
  }
}

proc reconcile_links(progress_to_stderr: Bool) -> Result[Unit, Error] {
  let first = plan_links()?
  apply_links(first, progress_to_stderr)?
  # A plan leaves out the links an interrupted run was changing; once those are recovered, plan them like any other.
  if first.pending.len() > 0 { apply_links(plan_links()?, progress_to_stderr)? }
  Ok()
}

proc apply_links(plan: sync_links.Plan, progress_to_stderr: Bool) -> Result[Unit, Error] {
  let state = link_state()?
  if plan.conflicts.len() > 0 {
    return Err(sync_links.LinkError.Apply("link conflicts: " + plan.conflicts.join(separator: "; ")))
  }
  for line in sync_links.apply(plan, state)? {
    if progress_to_stderr { eprint $line } else { print $line }
  }
  Ok()
}

proc execute_links(progress_to_stderr: Bool) -> Result[check_graph.Outcome, Error] {
  let before = observe_links()?
  return Ok(check_graph.Outcome(name: "links", state: "failed", detail: before.detail)) when before.conflict
  return Ok(check_graph.Outcome(name: "links", state: "current", detail: before.detail)) when before.current
  match reconcile_links(progress_to_stderr) {
    Ok(_) => {}
    Err(failure) => { return Ok(check_graph.Outcome(name: "links", state: "failed", detail: f"{python_class(failure)}: {failure.message}")) }
  }
  let after = observe_links()?
  if after.conflict or !after.current {
    return Ok(check_graph.Outcome(name: "links", state: "failed", detail: if after.detail != "" { after.detail } else { "postcondition not satisfied" }))
  }
  Ok(check_graph.Outcome(name: "links", state: "applied", detail: after.detail))
}

proc links() -> Result[Int, Error] {
  for location in [home()?, link_target()?] {
    return Err(DispatchError.Usage("HOME and TARGET must be absolute paths")) when !location.starts_with(p"/")
  }
  let jobs = env.get_or("SYNC_JOBS", "1")?.parse_int()?
  return Err(DispatchError.Usage("jobs must be positive")) when jobs < 1
  let tolerated = [part.trim() for part in (env.get_or("SYNC_TOLERATE", "")?).split(",") if part.trim() != ""]
  if same_home()? { settle_state()? }
  let state = link_state()?
  state.parent().mkdir(parents: true)?
  let lease_path = Path(state.display() + ".lock")
  return Err(DispatchError.Usage(f"symlinked ownership lease: {lease_path}")) when lease_path.is_symlink() ?? false
  sync_ownership.private_lease(lease_path)?
  let lease = fs.lock(lease_path)?
  defer { fs.unlock(lease)? }
  sync_ownership.discard_abandoned(state)?
  let outcomes = [execute_links("--json" in arguments)?]
  var lines: List[sync_report.TaskLine] = []
  var hard = 0
  for outcome in outcomes {
    let soft = outcome.name in tolerated and outcome.state in ["failed", "blocked"]
    if !soft and outcome.state in ["failed", "blocked"] { hard += 1 }
    lines = lines.push(sync_report.TaskLine(name: outcome.name, state: if soft { "tolerated" } else { outcome.state }, detail: outcome.detail))
  }
  let host = sync_report.host()?
  if "--json" in arguments {
    sync_report.render_json("links", host, lines)?
  } else {
    sync_report.render("links", host, lines, "--show-all" in arguments)?
  }
  Ok(if hard > 0 { 1 } else { 0 })
}

proc launchers() -> Result[Int, Error] {
  for tool in arguments {
    let names = if tool == "usr-hook" {
      if sync_usr_hook.read_pin(sync_usr_hook.pin_path(root)?)?.pin != null { ["usr-hook"] } else { [] }
    } else {
      sync_inventory.executables(tool)
    }
    let line = ([tool] + names).join(separator: " ")
    print $line
  }
  Ok(0)
}

# The default tools of this host with an x86-64-v3 CPU.
proc standard_tools() -> Result[List[Str], Error] {
  let host = sync_inventory.host(platform, arch, home()?)?
  sync_inventory.default_tools(host, fp"{root}/host/alpine/tools-server.txt", sync_links.read_switches(root)?)
}

proc tool_list() -> Result[List[Str], Error] {
  let tools = standard_tools()?
  Ok(if sync_net.portable()? { sync_inventory.portable(tools) } else { tools })
}

proc left_out() -> Result[List[sync_report.TaskLine], Error] {
  if sync_net.portable()? { Ok(sync_inventory.left_out(standard_tools()?)) } else { Ok([]) }
}

proc list() -> Result[Int, Error] {
  for location in [home()?, link_target()?] {
    return Err(DispatchError.Failed("HOME and TARGET must be absolute paths")) when !location.starts_with(p"/")
  }
  if arguments == ["--inventory"] { return inventory_report() }
  return Err(DispatchError.Failed("sync list accepts only --inventory")) when arguments.len() > 0
  for tool in tool_list()? {
    print $tool
  }
  Ok(0)
}

pure provider_label(source: sync_inventory.ProviderSource) -> Str {
  match source {
    sync_inventory.LocalBin => "local_bin"
    sync_inventory.Bundled => "bundled"
    sync_inventory.Alternate => "alternate"
  }
}

pure proof_label(proof: sync_inventory.LauncherProof) -> Str {
  match proof {
    sync_inventory.Unproven => "unproven"
    sync_inventory.Drift => "drift"
    sync_inventory.FileMatch => "file_match"
    sync_inventory.LinkMatch => "link_match"
  }
}

proc inventory_report() -> Result[Int, Error] {
  let switches = sync_links.read_switches(root)?
  let server_tools = fp"{root}/host/alpine/tools-server.txt"
  var profiles: List[sync_inventory.ProfileInventory] = []
  for pair in sync_inventory.DESKTOP_HOSTS {
    for musl in (if pair[0] == "linux" { [false, true] } else { [false] }) {
      for rustup in [false, true] {
        let host = sync_inventory.Host(platform: pair[0], arch: pair[1], profile: "", rustup: rustup, musl: musl)
        profiles = profiles.push(sync_inventory.profile_inventory(host, server_tools, switches)?)
      }
    }
  }
  let current = sync_inventory.host(platform, arch, home()?)?
  let profile = if current.profile in ["", "server", "control-plane", "laputa"] { current.profile } else { "other" }
  let report_host = sync_inventory.Host(platform: current.platform, arch: current.arch, profile: profile, rustup: current.rustup, musl: current.musl)
  let selected = tool_list()?
  let declared = sync_inventory.declared(selected)
  var names: Set[Str] = ["fd", "rg", "gh", "jaq", "jq", "loc", "fz", "rawzip", "defuddle", "tree", "curl", "ast-grep", "less"].to_set()
  for modeled in profiles {
    for executable in modeled.executables {
      for name in executable.names { names = names.add(name) }
    }
  }
  for tool in declared {
    for name in sync_inventory.executables(tool) { names = names.add(name) }
  }
  var launchers: List[sync_inventory.DotfileLauncher] = []
  let platforms = [host[0] for host in sync_inventory.DESKTOP_HOSTS].to_set().to_list() |> sort
  for system_name in platforms {
    launchers += sync_inventory.dotfile_launchers(root, link_target()?, system_name)?
  }
  for launcher in launchers { names = names.add(launcher.name) }
  let aliases = sync_inventory.ish_aliases(root)?
  for item in aliases {
    if let word = item.bare_word { names = names.add(word) }
  }
  let entries = tool_cache.validated_entries(tools_lock)?
  let locked = collect {
    for tool in (entries.keys() |> sort) {
      let programs = tool_cache.program_names(tool)?
      for program in programs { names = names.add(program) }
      yield {tool: tool, programs: programs, release: entries.get(tool)?}
    }
  }
  let observed = sync_inventory.observations(names.to_list() |> sort, home()?, env.get_or("PATH", "")?, ownership_file()?)?
  let observations = [{name: row.name, local_bin: row.local_bin, alternate: row.alternate, bundled: row.bundled,
                       providers: [{source: provider_label(item.source), bytes: item.bytes, sha256: item.sha256,
                                    launcher_proof: proof_label(item.launcher_proof), elf_linkage: item.elf_linkage} for item in row.providers]} for row in observed]
  print (json.encode({schema: 1, command: "list --inventory", profiles: profiles, current: report_host, selected: selected |> sort,
                      observations: observations, dotfile_launchers: launchers, alpine_alternatives: sync_inventory.ALPINE_TOOLS,
                      locked_tools: locked, lock_override: env.get_or("USR_BUILDLIB_LOCK", "")? != "",
                      package_manifests: sync_inventory.package_manifests(root)?, ish_aliases: aliases,
                      coverage: ["false means not observed, not absent", "profile selections assume a non-portable CPU",
                                 "local_bin presence does not establish ownership", "launchers and prerequisites are sync declarations, not a complete runtime dependency closure",
                                 "bundled observations cover only the active Codex rg", "PATH observations omit empty entries",
                                 "ish bare words include builtins, shell resolution and nested commands are unverified",
                                 "installed host packages, Laputa profiles, private workflows and other bundles are unverified"]})?)
  Ok(0)
}

proc tool_site() -> Result[sync_locked.Site, Error] {
  sync_locked.site(home()?, tools_lock, triple, ownership_file()?)
}

proc observe_tool(name: Str) -> Result[check_graph.Probe, Error] {
  return sync_pi_tasks.auth_status(home()?) when name == "pi-auth"
  let site = tool_site()?
  let tool = name[5..]
  let probe = sync_tools.probe(site, root, tool)?
  if probe.current and command in ["plan", "doctor"] and tool in ["claude", "codex", "opencode"] {
    let query_latest = command == "plan" and env.get_or("SYNC_XSH_DOCTOR_LINK_PLAN", "")? != "1"
    return Ok(check_graph.Probe(current: probe.current, conflict: probe.conflict,
                                detail: sync_harness_tools.version_detail(site, tool, query_latest)))
  }
  Ok(probe)
}

proc install_tool(name: Str) -> Result[Unit, Error] {
  return sync_pi_tasks.auth_apply(home()?) when name == "pi-auth"
  sync_tools.apply(tool_site()?, root, ownership_file()?, name[5..])
}

proc tools() -> Result[Int, Error] {
  for location in [home()?, link_target()?] {
    return Err(DispatchError.Failed("HOME and TARGET must be absolute paths")) when !location.starts_with(p"/")
  }
  return Err(DispatchError.Failed("tools cannot mutate host tools with TARGET different from HOME; use sync links")) when !same_home()?
  settle_state()?
  sync_tools.tools(root, triple, ownership_file()?, arguments, observe_tool, install_tool)
}

proc host_context() -> Result[sync_host.Context, Error] {
  Ok(sync_host.Context(root: root, home: home()?, ownership: ownership_file()?, platform: platform, progress_stderr: "--json" in arguments))
}

proc opencode_env() -> Result[sync_bridges.OpencodeEnv, Error] {
  Ok(sync_bridges.OpencodeEnv(root: root.display(), home: home()?.display(), config_home: env.get_or("XDG_CONFIG_HOME", "")?,
                              state_home: env.get_or("XDG_STATE_HOME", "")?, session: env.get_or("OPENCODE", "")? != "",
                              path: env.get_or("PATH", "/bin:/usr/bin")?))
}

proc mail_env() -> Result[sync_bridges.MailEnv, Error] {
  let switches = sync_links.read_switches(root)?
  Ok(sync_bridges.MailEnv(home: home()?.display(), data_home: env.get_or("XDG_DATA_HOME", "")?, config_home: env.get_or("XDG_CONFIG_HOME", "")?,
                          claude: switches.get("claude")?, pi: switches.get("pi")?, xfx: switches.get("xfx")?))
}

proc worker_env() -> Result[sync_bridges.WorkerEnv, Error] {
  let switches = sync_links.read_switches(root)?
  Ok(sync_bridges.WorkerEnv(root: root.display(), home: home()?.display(), state_home: env.get_or("XDG_STATE_HOME", "")?,
                            data_home: env.get_or("XDG_DATA_HOME", "")?, path: env.get_or("PATH", "/bin:/usr/bin")?,
                            enabled: switches.get("subagent-bridge")?))
}

proc claude_core() -> Result[Bool, Error] {
  Ok(!sync_links.read_switches(root)?.get("pi")?)
}

proc bridge_label() -> Result[Str, Error] {
  Ok(if worker_env()?.enabled { "bridge registered" } else { "bridge absent (disabled)" })
}

proc helper_probe(outcome: Result[Unit, Error], good: Str, bad: Str) -> check_graph.Probe {
  match outcome {
    Ok(_) => check_graph.Probe(current: true, detail: good, conflict: false)
    Err(failure) => check_graph.Probe(current: false, detail: if failure.message.trim() != "" { failure.message.trim() } else { bad }, conflict: false)
  }
}

proc helper_apply(outcome: Result[Unit, Error], what: Str) -> Result[Unit, Error] {
  match outcome {
    Ok(_) => Ok()
    Err(failure) => {
      eprint $failure.message
      Err(DispatchError.Failed(f"RuntimeError: {what} failed with status 1"))
    }
  }
}

proc with_claims(name: Str) -> Result[Unit, Error] {
  let lease = fs.lock(sync_tools.claims_lease(ownership_file()?, process.current_pid()?))?
  defer { fs.unlock(lease)? }
  if name == "links" {
    match reconcile_links("--json" in arguments) {
      Ok(_) => Ok()
      Err(failure) => Err(DispatchError.Failed(f"{python_class(failure)}: {failure.message}"))
    }
  } else {
    sync_host.kache_apply(host_context()?)
  }
}

proc observe_home(name: Str) -> Result[check_graph.Probe, Error] {
  return observe_links() when name == "links"
  return observe_tool(name) when name.starts_with("tool:") or name == "pi-auth"
  match name {
    "host:laputa" => sync_host.laputa_status(host_context()?)
    "host:mac-packages" => sync_host.mac_packages_status(host_context()?)
    "pi-extensions" => sync_pi_tasks.extensions_status(root)
    "claude-mcp" => Ok(helper_probe(sync_bridges.claude_run(worker_env()?, "check", claude_core()?), bridge_label()?, "bridge configuration stale"))
    "pi-mcp" => Ok(helper_probe(sync_bridges.pi_run(worker_env()?, "check", false), bridge_label()?, "bridge configuration stale"))
    "opencode-mcp" => Ok(helper_probe(sync_bridges.opencode_verify_absent(opencode_env()?), "bridge absent", "bridge registered"))
    "mail-mcp" => Ok(helper_probe(sync_bridges.mail_check(mail_env()?), "agent-mail registered", "agent-mail missing"))
    "kache" => sync_host.kache_status(host_context()?)
    else => Err(DispatchError.Usage(f"the XSH executor does not support {name}"))
  }
}

proc apply_home(name: Str) -> Result[Unit, Error] {
  return with_claims(name) when name == "links" or name == "kache"
  return install_tool(name) when name.starts_with("tool:") or name == "pi-auth"
  match name {
    "host:laputa" => sync_host.laputa_apply()
    "host:mac-packages" => sync_host.mac_packages_apply(host_context()?)
    "pi-extensions" => sync_pi_tasks.extensions_apply(root)
    "claude-mcp" => helper_apply(sync_bridges.claude_run(worker_env()?, "install", claude_core()?), "Claude MCP registration")
    "pi-mcp" => helper_apply(sync_bridges.pi_run(worker_env()?, "install", false), "Pi MCP registration")
    "opencode-mcp" => helper_apply(sync_bridges.opencode_remove(opencode_env()?), "OpenCode MCP removal")
    "mail-mcp" => helper_apply(sync_bridges.mail_install(mail_env()?), "agent-mail MCP registration")
    else => Err(DispatchError.Usage(f"the XSH executor does not support {name}"))
  }
}

proc appliable(name: Str) -> Bool {
  !name.starts_with("tool:") or sync_tools.supported(platform, name[5..])
}

proc auth_lines() -> List[sync_report.TaskLine] {
  let switches = match sync_links.read_switches(root) {
    Ok(found) => found
    Err(failure) => { return [sync_report.TaskLine(name: "auth:error", state: "login", detail: f"could not check — {python_class(failure)}: {failure.message}")] }
  }
  match sync_auth.login_lines(home()?, switches) {
    Ok(found) => found
    Err(failure) => [sync_report.TaskLine(name: "auth:error", state: "login", detail: f"could not check — OSError: {failure.message}")]
  }
}

proc github_login_lines() -> Result[List[sync_report.TaskLine], Error] {
  let gh = if sync_net.portable()? { p"/usr/bin/gh" } else { fp"{home()?}/.local/bin/gh" }
  return Ok([]) when !sync_inventory.runnable(gh)
  let ran = try run.capture --text --timeout=8s $gh auth status --hostname github.com
  let detail = if let Ok(found) = ran {
    if found.status.ok { "" } else { "not signed in — gh auth login" }
  } else {
    "could not check — gh auth status"
  }
  Ok(if detail == "" { [] } else { [sync_report.TaskLine(name: "auth:github", state: "login", detail:)] })
}

proc doctor_context() -> Result[sync_doctor.Context, Error] {
  Ok(sync_doctor.Context(root: root, target: link_target()?, owned: link_state()?, platform: platform, triple: triple, switches: sync_links.read_switches(root)?,
                         worker: worker_env()?, mail: mail_env()?, opencode: opencode_env()?))
}

proc home_command() -> Result[Int, Error] {
  for location in [home()?, link_target()?] {
    return Err(DispatchError.Failed("HOME and TARGET must be absolute paths")) when !location.starts_with(p"/")
  }
  if command in ["apply", "bridge"] {
    return Err(DispatchError.Failed(f"{command} cannot mutate host tools with TARGET different from HOME; use sync links")) when !same_home()?
    settle_state()?
  }
  let portable = sync_net.portable()?
  if command == "bridge" and portable { return sync_tools.left_out(command, arguments, left_out()?) }
  let setup = command in ["apply", "plan", "doctor"]
  let switches = sync_links.read_switches(root)?
  let host = sync_inventory.host(platform, arch, home()?)?
  var chosen = if setup { tool_list()? } else { [] }
  let zig_state = fp"{env.path("XDG_STATE_HOME", fallback: fp"{home()?}/.local/state")?}/dl/zig"
  let inspect_zig = !portable and command in ["plan", "doctor"] and ((zig_state.exists() ?? false) or (zig_state.is_symlink() ?? false))
  if inspect_zig { chosen = chosen.push("zig") }
  let xfx_state = fp"{env.path("XDG_STATE_HOME", fallback: fp"{home()?}/.local/state")?}/dl/xfx"
  let xfx_launcher = fp"{home()?}/.local/bin/xfx"
  let inspect_xfx = !portable and command in ["plan", "doctor"] and (sync_locked.lexists(xfx_state) or sync_locked.lexists(xfx_launcher))
  if inspect_xfx { chosen = chosen.push("xfx") }
  let shape = sync_home.shape(platform, switches)?
  let full = sync_home.declare(shape, chosen, setup, false)?
  var goals = if portable {
    ["links"] + [f"tool:{name}" for name in chosen]
  } else if command == "bridge" { sync_home.bridge_goals(switches)? } else { sync_home.default_goals(shape, host.profile, tool_list()?, host.rustup)? }
  if inspect_zig { goals = goals.push("tool:zig") }
  if inspect_xfx { goals = goals.push("tool:xfx") }
  let graph = check_graph.prepare(full.declared, full.needs, goals)?
  for name in graph.order {
    let ready = command in ["plan", "doctor"] or appliable(name)
    return Err(DispatchError.Usage(f"the XSH executor does not support {command} with {name}")) when !ready
  }
  var tasks: Map[check_graph.Task] = {}
  for name in graph.order {
    tasks = tasks.set(name, check_graph.Task(probe: observe_home, apply: apply_home, verify: observe_home,
                                             resources: full.resources.get(name)?, reconcile: name in full.reconcile))
  }
  let as_json = "--json" in arguments
  if command in ["apply", "bridge"] {
    let logins = if command == "apply" { auth_lines() } else { [] }
    return sync_tools.execute(command, arguments, link_state()?, ownership_file()?, graph, tasks, left_out()? + logins)
  }
  let probes = check_graph.inspect(graph, tasks, cpu.count())?
  var lines: List[sync_report.TaskLine] = []
  var failures = 0
  var index = 0
  for name in graph.order {
    let probe = probes[index]
    index += 1
    let state = if probe.conflict { "conflict" } else if !probe.current { "apply" } else if name in full.reconcile { "check" } else { "current" }
    lines = lines.push(sync_report.TaskLine(name: name, state: state, detail: probe.detail))
    if probe.conflict or (command == "doctor" and !probe.current) { failures += 1 }
  }
  for unsettled in migration_lines()? {
    lines = lines.push(unsettled)
    if command == "doctor" or unsettled.state == "conflict" { failures += 1 }
  }
  lines = lines + left_out()? + auth_lines()
  if command == "doctor" { lines = lines + github_login_lines()? + sync_auth.desktop_warnings(home()?, platform) }
  let reported = sync_report.host()?
  if as_json {
    sync_report.render_json(command, reported, lines)?
  } else {
    sync_report.render(command, reported, lines, "--show-all" in arguments)?
  }
  if command == "doctor" { failures += sync_doctor.doctor(doctor_context()?, as_json)? }
  Ok(if failures > 0 { 1 } else { 0 })
}

proc bridge_removal(outcome: Result[Unit, Error], what: Str) -> Result[Unit, Error] {
  match outcome {
    Ok(_) => Ok()
    Err(failure) => {
      eprint $failure.message
      Err(DispatchError.Failed(f"{what} failed with status 1"))
    }
  }
}

proc remove_kache() -> Result[Int, Error] {
  sync_host.kache_uninstall(host_context()?)
}

proc managed_kache() -> Result[Path, Error] {
  match sync_host.kache_install_path(host_context()?) {
    Ok(found) => Ok(found)
    Err(failure) => Err(DispatchError.Failed(failure.message.replace("ValueError: ", with: "")))
  }
}

proc uninstall() -> Result[Int, Error] {
  for location in [home()?, link_target()?] {
    return Err(DispatchError.Failed("HOME and TARGET must be absolute paths")) when !location.starts_with(p"/")
  }
  return Err(DispatchError.Failed("uninstall cannot mutate host tools with TARGET different from HOME; use sync links")) when !same_home()?
  settle_state()?
  let state = ownership_file()?
  state.parent().mkdir(parents: true)?
  let lease_path = Path(state.display() + ".lock")
  return Err(DispatchError.Failed(f"symlinked ownership lease: {lease_path}")) when lease_path.is_symlink() ?? false
  sync_ownership.private_lease(lease_path)?
  let lease = fs.lock(lease_path)?
  defer { fs.unlock(lease)? }
  sync_ownership.discard_abandoned(state)?
  let manifest = sync_ownership.load(state)?
  let inventory = sync_uninstall.records(state)?
  let kache = if [item for item in inventory if item.kind == "K"].len() > 0 { managed_kache()? } else { home()? }
  sync_uninstall.verify(home()?, kache, inventory, manifest)?
  let unfinished = sync_links.unfinished(state)?
  if unfinished.len() > 0 {
    let named = [location.display() for location in unfinished].join(separator: ", ")
    return Err(DispatchError.Failed(f"an interrupted run left links unfinished: {named}; run `sh sync links` first; preserving all files"))
  }
  bridge_removal(sync_bridges.claude_run(worker_env()?, "remove", false), "Claude MCP removal")?
  bridge_removal(sync_bridges.pi_run(worker_env()?, "remove", false), "Pi MCP removal")?
  bridge_removal(sync_bridges.opencode_remove(opencode_env()?), "OpenCode MCP removal")?
  bridge_removal(sync_bridges.mail_remove(mail_env()?), "agent-mail and Intercom removal")?
  let platform = if triple.ends_with("-apple-darwin") { "darwin" } else { "linux" }
  let tools_site = sync_locked.site(home()?, tools_lock, triple, ownership_file()?)?
  for tool in sync_stats.TOOLS {
    if sync_stats.supported(platform, tool) {
      let plist = sync_stats.agent_path(tools_site, tool)
      if [item for item in inventory if item.path == plist].len() > 0 {
        sync_stats.unload(tools_site, tool)?
      }
    }
  }
  sync_uninstall.remove(state, sync_ownership.manifest_path(state), inventory, manifest, sync_uninstall.releases_cache(home()?)?, remove_kache)?
  Ok(0)
}

proc repair_cached_tools() -> Result[Unit, Error] {
  let site = sync_locked.site(home()?, tools_lock, triple, ownership_file()?)?
  let installed = sync_locked.installed_locked(site)?
  if installed.len() == 0 { return Ok(()) }
  var names: List[Str] = []
  var labels: Map[Str] = {}
  for entry in installed {
    names = names.push(entry.lock_tool)
    labels = labels.set(entry.lock_tool, entry.tool)
  }
  let verified = sync_locked.run_tool_check(root, site, "verify", names)?
  if verified.code != 0 and verified.lines.len() == 0 {
    let reason = if verified.err != "" { verified.err } else { "verify failed" }
    return Err(DispatchError.Failed(f"could not verify cached tool payloads: {reason}"))
  }
  var failed: List[Str] = []
  for line in verified.lines {
    if line.status == .Failed { failed = failed.push(line.tool) }
  }
  if failed.len() == 0 { return Ok(()) }
  let repaired = sync_locked.run_tool_check(root, site, "repair", failed)?
  if repaired.code != 0 {
    let shown = [f"{line.tool} {line.detail}" for line in repaired.lines]
    let reason = if repaired.err != "" { repaired.err } else if shown.len() > 0 { shown.join(separator: "; ") } else { "repair failed" }
    return Err(DispatchError.Failed(f"repairing cached tools failed: {reason}"))
  }
  for line in repaired.lines {
    let label = labels.get(line.tool) ?? line.tool
    if line.status == .Repaired or line.status == .Verified {
      print f"repaired: {label} {line.detail}"
    }
  }
  Ok(())
}

proc prove() -> Result[Int, Error] {
  for location in [home()?, link_target()?] {
    return Err(DispatchError.Failed("HOME and TARGET must be absolute paths")) when !location.starts_with(p"/")
  }
  return Err(DispatchError.Failed("prove cannot record proofs with TARGET different from HOME")) when !same_home()?
  let unknown = [name for name in arguments if name != "--drifted"]
  return Err(DispatchError.Usage(f"prove does not take {unknown[0]}")) when unknown.len() > 0
  settle_state()?
  let state = ownership_file()?
  state.parent().mkdir(parents: true)?
  let lease_path = Path(state.display() + ".lock")
  return Err(DispatchError.Failed(f"symlinked ownership lease: {lease_path}")) when lease_path.is_symlink() ?? false
  sync_ownership.private_lease(lease_path)?
  let lease = fs.lock(lease_path)?
  defer { fs.unlock(lease)? }
  sync_ownership.discard_abandoned(state)?
  repair_cached_tools()?
  let manifest = sync_ownership.load(state)?
  let inventory = sync_uninstall.records(state)?
  let kache = if [item for item in inventory if item.kind == "K"].len() > 0 { managed_kache()? } else { home()? }
  sync_uninstall.screened(home()?, kache, inventory)?
  let findings = sync_uninstall.audit(inventory, manifest, sync_uninstall.releases_cache(home()?)?)?
  let accepting = "--drifted" in arguments
  let chosen = sync_uninstall.prove(state, findings, accepting)?
  for item in chosen {
    print f"proved: {item.path.display()}"
  }
  let cleared = sync_uninstall.clear_stale_intents(state)?
  for item in cleared {
    print f"cleared stale intent: {item.path.display()}"
  }
  for found in findings {
    if found.item not in chosen and found.item not in cleared { print f"{found.state}: {found.item.path.display()}" }
  }
  Ok(0)
}

proc dispatch() -> Result[Int, Error] {
  if command == "hosts" and arguments.len() > 0 and arguments[0] in sync_fleet_repos.COMMANDS {
    return sync_fleet_repos.run_command(root, arguments[0], arguments[1..])
  }
  return sync_fleet.hosts(root, arguments) when command == "hosts"
  return Err(DispatchError.Failed("--all needs a command; use 'sh sync apply --all' to sync every machine")) when command == "--all"
  if let fleet = sync_fleet.all_machines(arguments, command)? {
    return sync_fleet.hosts(root, fleet)
  }
  match command {
    "tools" => tools()
    "links" => links()
    "launchers" => launchers()
    "list" => list()
    "plan" => home_command()
    "doctor" => home_command()
    "apply" => home_command()
    "bridge" => home_command()
    "uninstall" => uninstall()
    "prove" => prove()
    "layers" => {
      sync_links.layers(root, platform)?
      Ok(0)
    }
    else => Err(DispatchError.Usage(f"the XSH executor does not support {command}"))
  }
}

match dispatch() {
  Ok(status) => { exit status }
  Err(failure) => {
    eprint f"sync: {failure.message}"
    exit if failure is DispatchError.Usage or failure is sync_tools.ToolsError.Unsupported { 2 } else { 1 }
  }
}
