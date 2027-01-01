##! Reconcile sync's tool inventory as a dependency graph without starting the Python executor.

use check_graph
use sync_app_tools
use sync_archive_tools
use sync_bundles
use sync_fetch
use sync_grok
use sync_harness_tools
use sync_inventory
use sync_links
use sync_locked
use sync_net
use sync_node
use sync_ownership
use sync_pi
use sync_release
use sync_release_tools
use sync_report
use sync_uninstall
use sync_stats_menu_bar
use sync_usr_hook
use sync_xfx

## A tools request the XSH executor refuses.
export error ToolsError = Unsupported | Invalid

proc fetch_release(url: Str, size: Int, dest: Path) -> Result[Unit, Error] {
  sync_fetch.download(url, size + 1, dest)
}

## The in-process lease that serializes ownership merges while the run holds the writer lease.
export pure claims_lease(ownership: Path, pid: Int) -> Path {
  sync_ownership.claims_lease(ownership, pid)
}

## Observe one tool as Python sync's `installed` probe does.
export proc probe(site: sync_locked.Site, root: Path, tool: Str) -> Result[check_graph.Probe, Error] {
  if tool == "grok" { return sync_grok.probe(site, root) }
  if tool == "usr-hook" {
    let observed = sync_usr_hook.observe(site, root)?
    return Ok(check_graph.Probe(current: observed.state == "current", detail: observed.detail, conflict: false))
  }
  if tool == "xfx" { return sync_xfx.probe(site, root) }
  let selected = sync_locked.activation(site, tool)?
  if let found = selected {
    let observed = sync_locked.observe(site, found)?
    return Ok(check_graph.Probe(current: observed.state == "current", detail: observed.detail, conflict: false))
  }
  let missing = [name for name in sync_inventory.executables(tool) if !sync_inventory.runnable(fp"{site.dest}/{name}")]
  if tool == "opencode" and sync_net.portable()? and sync_harness_tools.portable_opencode_needs_install(site)? {
    return Ok(check_graph.Probe(current: false, detail: "portable OpenCode needs installation", conflict: false))
  }
  if tool == "ish" and sync_release_tools.portable_ish_needs_install(site)? {
    return Ok(check_graph.Probe(current: false, detail: "portable ish needs installation", conflict: false))
  }
  if tool == "ctrs" and missing.len() == 0 {
    let absent = sync_archive_tools.absent_ctrs_parts(site)?
    return Ok(check_graph.Probe(current: false, detail: "missing " + absent.join(separator: ", "), conflict: false)) when absent.len() > 0
  }
  if tool == "agent-desktop" and site.platform == "darwin" and missing.len() == 0 {
    if let problem = sync_app_tools.bundle_problem(fp"{site.dest}/agent-desktop")? {
      return Ok(check_graph.Probe(current: false, detail: problem, conflict: false))
    }
  }
  if tool == "stats-menu-bar" {
    let observed = sync_stats_menu_bar.observe(site)?
    return Ok(check_graph.Probe(current: observed.state == "current", detail: observed.detail, conflict: false))
  }
  Ok(check_graph.Probe(current: missing.len() == 0, detail: if missing.len() == 0 { "installed" } else { "missing " + missing.join(separator: ", ") },
                       conflict: false))
}

proc python_message(tool: Str, failure: Error) -> Str {
  return f"InstallError: {failure.message}" when failure is sync_node.NodeError.Failed
  return failure.message when failure is sync_node.NodeError.Crash
  return f"RuntimeError: install {tool} skipped: {failure.message}" when failure is sync_locked.InstallError.Skip
  return f"InstallError: {failure.message}" when failure is sync_release_tools.ReleaseError.Command
  return f"FileNotFoundError: {failure.message}" when failure is sync_release_tools.ReleaseError.Missing
  return failure.message when failure is sync_harness_tools.HarnessError.Crash
  return f"FileExistsError: {failure.message}" when failure is sync_app_tools.AppError.Exists
  return f"IsADirectoryError: {failure.message}" when failure is sync_app_tools.AppError.IsDirectory
  return f"ValueError: {failure.message}" when failure is sync_app_tools.AppError.Value
  return f"InstallError: {failure.message}" when failure is sync_bundles.BundleError.Command
  return f"FileNotFoundError: {failure.message}" when failure is sync_bundles.BundleError.Missing
  return f"PermissionError: {failure.message}" when failure is sync_bundles.BundleError.Denied
  return f"OSError: {failure.message}" when failure is sync_bundles.BundleError.Format
  let kind = if failure.errno == 2 { "FileNotFoundError" } else if failure.errno != 0 { "OSError" } else { "RuntimeError" }
  f"{kind}: {failure.message}"
}

proc footprint(site: sync_locked.Site, tool: Str) -> Result[List[sync_links.Snapshot], Error] {
  var found: List[sync_links.Snapshot] = []
  for name in sync_inventory.executables(tool) + [tool] {
    found = found.push(sync_links.snapshot(fp"{site.dest}/{name}")?)
    found = found.push(sync_links.snapshot(fp"{site.state}/{name}")?)
  }
  Ok(found)
}

## Install one tool and merge its claims under the in-process claims lease.
export proc apply(site: sync_locked.Site, root: Path, ownership: Path, tool: Str) -> Result[Unit, Error] {
  sync_locked.intend(site, sync_locked.missing_dirs(site.dest) + sync_locked.missing_dirs(site.state))?
  site.dest.mkdir(parents: true)?
  site.state.mkdir(parents: true)?
  let before = footprint(site, tool)?
  let installed = if tool == "usr-hook" {
    sync_usr_hook.install(site, root, ownership, fetch_release)
  } else if tool == "xfx" {
    sync_xfx.install(site, root, ownership, fetch_release)
  } else if tool in sync_bundles.TOOLS {
    sync_bundles.install(site, tool, ownership)
  } else if tool in sync_harness_tools.TOOLS {
    sync_harness_tools.install(site, tool)
  } else if tool == "pi" {
    sync_pi.install(site, root)
  } else if tool == "grok" {
    sync_grok.install(site, root)
  } else if sync_release_tools.supported(site.platform, tool) {
    sync_release_tools.install(site, ownership, tool)
  } else if tool in sync_node.TOOLS {
    sync_node.install(site, root, tool)
  } else if sync_archive_tools.supported(site.platform, tool) {
    sync_archive_tools.install(site, root, tool)
  } else if sync_stats_menu_bar.supported(site.platform, tool) {
    sync_stats_menu_bar.install(site)
  } else if sync_app_tools.supported(site.platform, tool) {
    sync_app_tools.install(site, root, tool)
  } else {
    sync_locked.install(site, tool, fetch_release)
  }
  let effect = match installed {
    Ok(found) => found
    Err(failure) => {
      return Err(ToolsError.Invalid(python_message(tool, failure))) when !(failure is sync_release.LookupError.Unreached)
      # Nobody knows which release is newest, so an installed tool stays. The coding harnesses report a failure instead.
      if tool not in sync_harness_tools.TOOLS and sync_inventory.runnable(fp"{site.dest}/{tool}") {
        sync_locked.warn(site, f"Warning: keeping installed {tool} ({failure.message}; will retry next run)")
        return Ok()
      }
      return Err(ToolsError.Invalid(python_message(tool, sync_locked.skip(site, tool, failure.message))))
    }
  }
  let moved = effect.changed or footprint(site, tool)? != before
  let proving = !effect.changed and effect.claims.len() > 0
  if moved or proving {
    let lease_path = claims_lease(ownership, process.current_pid()?)
    let lease = fs.lock(lease_path)?
    defer { fs.unlock(lease)? }
    if effect.changed {
      sync_ownership.merge(ownership, effect.claims, effect.removed)?
    } else if proving {
      let pending = sync_ownership.unproven(ownership, effect.claims)?
      if pending.len() > 0 { sync_ownership.merge(ownership, pending, [])? }
    }
    if moved { lease_path.write(lease_path.read_text()? + f"tool:{tool}\n")? }
  }
  Ok()
}

proc changed_tasks(claims: Path) -> Result[Set[Str], Error] {
  Ok(set.from([line for line in claims.read_text()?.split("\n") if line != ""]))
}

pure settled(outcome: check_graph.Outcome, changed: Set[Str]) -> check_graph.Outcome {
  if outcome.state == "applied" and outcome.name.starts_with("tool:") and outcome.name not in changed {
    check_graph.Outcome(name: outcome.name, state: "current", detail: outcome.detail)
  } else {
    outcome
  }
}

proc jobs() -> Result[Int, Error] {
  let configured = env.get_or("SYNC_JOBS", "")?
  let count = if configured == "" { cpu.count() } else { configured.parse_int()? }
  return Err(ToolsError.Invalid("jobs must be positive")) when count < 1
  Ok(count)
}

proc soft_names(order: List[Str], needs: Map[List[Str]], outcomes: Map[check_graph.Outcome], tolerated: List[Str]) -> Result[Set[Str], Error] {
  var soft = tolerated.to_set()
  for name in order {
    let outcome = outcomes.get(name)?
    if outcome.state == "blocked" and name not in soft {
      let bad = [need for need in needs.get(name)? if outcomes.get(need)?.state in ["failed", "blocked"]]
      if bad.len() > 0 and [need for need in bad if need not in soft].len() == 0 {
        soft = soft.add(name)
      }
    }
  }
  Ok(soft)
}

## Whether the XSH executor can install a tool on a platform.
export proc supported(platform: Str, tool: Str) -> Bool {
  return true when tool in ["usr-hook", "xfx"]
  return true when tool in sync_locked.TOOLS or tool in sync_bundles.TOOLS or tool in sync_node.TOOLS
  return true when tool in sync_harness_tools.TOOLS
  return true when tool == "pi"
  return true when tool == "grok"
  sync_release_tools.supported(platform, tool) or sync_archive_tools.supported(platform, tool) or sync_app_tools.supported(platform, tool) or sync_stats_menu_bar.supported(platform, tool)
}

## Report what a command leaves out on a CPU older than x86-64-v3, when that is everything it would do; returns 0.
export proc left_out(command: Str, arguments: List[Str], skipped: List[sync_report.TaskLine]) -> Result[Int, Error] {
  let host = sync_report.host()?
  if "--json" in arguments { sync_report.render_json(command, host, skipped)? } else { sync_report.render(command, host, skipped, false)? }
  Ok(0)
}

## Reconcile the named tools, or the platform defaults, and print the report; returns the exit status.
export proc tools(root: Path, triple: Str, ownership: Path, arguments: List[Str], observe: check_graph.Observe,
                  install: check_graph.Apply) -> Result[Int, Error] {
  let names = [name for name in arguments if name not in ["--json", "--show-all"]]
  let home = env.path("HOME")?
  let platform = if triple.ends_with("-apple-darwin") { "darwin" } else { "linux" }
  let switches = sync_links.read_switches(root)?
  let asked = if names.len() > 0 { names } else {
    sync_inventory.default_tools(sync_inventory.host(platform, triple.split("-")[0], home)?, fp"{root}/host/alpine/tools-server.txt", switches)?
  }
  let portable = sync_net.portable()?
  let skipped = if portable { sync_inventory.left_out(asked) } else { [] }
  return Err(ToolsError.Invalid([line.detail for line in skipped].join(separator: "; "))) when names.len() > 0 and skipped.len() > 0
  let chosen = if portable { sync_inventory.portable(asked) } else { asked }
  if names.len() > 0 {
    var disabled: List[Str] = []
    for name in names {
      if !sync_inventory.install_enabled(name, switches)? { disabled = disabled.push(name) }
    }
    return Err(ToolsError.Invalid(f"disabled in harnesses.json: {disabled.join(separator: ", ")}")) when disabled.len() > 0
  }
  let declared = sync_inventory.declared(chosen)
  var needs: Map[List[Str]] = {}
  for tool in declared {
    needs = needs.set(f"tool:{tool}", [f"tool:{need}" for need in sync_inventory.prerequisites(tool)])
  }
  needs = needs.set("pi-auth", ["tool:pi"])
  var goals = [f"tool:{name}" for name in chosen]
  if "pi" in chosen and switches.get("pi")? and switches.get("opencode-go")? and env.get_or("PI_CODING_AGENT_DIR", "")? == "" {
    goals = goals.push("pi-auth")
  }
  let graph = check_graph.prepare([f"tool:{tool}" for tool in declared] + ["pi-auth"], needs, goals)?
  for name in graph.order {
    if name != "pi-auth" and (!name.starts_with("tool:") or !supported(platform, name[5..])) {
      return Err(ToolsError.Unsupported(f"the XSH executor does not support {name}"))
    }
  }
  var tasks: Map[check_graph.Task] = {}
  for name in graph.order {
    tasks = tasks.set(name, check_graph.Task(probe: observe, apply: install, verify: observe, resources: [], reconcile: name != "pi-auth"))
  }
  execute("tools", arguments, ownership, ownership, graph, tasks, skipped)
}

# Remove only the verified artifacts left by the retired release tool. This runs under
# the writer lease before any parallel installation task. A path-only claim is insufficient.
# An unreadable ownership manifest proves nothing, so the retirement leaves the installation alone.
proc retire_mactop(home: Path, ownership: Path) -> Result[Unit, Error] {
  let site = sync_locked.site(home, ownership, "retired-apple-darwin", ownership)?
  let configured = env.get_or("SYNC_APPLICATIONS_DIR", "")?
  let apps = Path(if configured == "" { "/Applications" } else { configured })
  let agent = fp"{home}/Library/LaunchAgents/com.mactop.plist"
  let candidates = [sync_uninstall.Entry(kind: "F", path: agent),
                    sync_uninstall.Entry(kind: "D", path: fp"{apps}/mactop.app"),
                    sync_uninstall.Entry(kind: "F", path: fp"{site.dest}/mactop"),
                    sync_uninstall.Entry(kind: "F", path: fp"{site.state}/mactop")]
  let manifest = match sync_ownership.load(ownership) {
    Ok(found) => found
    Err(_) => { return Ok(()) }
  }
  var retired: List[sync_uninstall.Entry] = []
  for item in candidates {
    if !sync_ownership.recorded(ownership, item.kind, item.path)? { continue }
    let stat = match fs.stat(item.path, follow_symlinks: false) {
      Ok(found) => found
      Err(failure) => {
        if failure.errno == 2 { continue }
        return Err(failure)
      }
    }
    if stat.kind != (if item.kind == "D" { "dir" } else { "file" }) or item.path.display() not in manifest.keys() or !sync_ownership.owns(ownership, item.kind, item.path)? {
      sync_locked.warn(site, f"Retired mactop: preserving modified or unverified managed path {item.path}; review it before removing the old installation")
      return Ok()
    }
    retired = retired.push(item)
  }
  return Ok() when retired.len() == 0
  if sync_locked.lexists(agent) and !sync_ownership.recorded(ownership, "F", agent)? {
    sync_locked.warn(site, f"Retired mactop: preserving installation beside unmanaged LaunchAgent {agent}")
    return Ok()
  }
  sync_uninstall.screened(home, fp"{home}/.local/bin/kache", retired)?
  for item in retired {
    if !sync_ownership.owns(ownership, item.kind, item.path)? {
      return Err(ToolsError.Invalid(f"Retired mactop path changed during cleanup: {item.path}"))
    }
    if item.path == agent and system.uname()?.sysname == "Darwin" {
      let label = f"gui/{unix.id()?.uid}/com.mactop"
      let running = process.capture(process.command_argv("/bin/launchctl", ["/bin/launchctl", "print", label]))?
      if running.status.ok {
        let stopped = process.capture(process.command_argv("/bin/launchctl", ["/bin/launchctl", "bootout", label]))?
        if !stopped.status.ok {
          return Err(ToolsError.Invalid(f"Cannot unload retired mactop LaunchAgent: {stopped.stderr.decode_lossy().trim()}"))
        }
      }
    }
    item.path.remove()?
    sync_ownership.merge(ownership, [], [item.path])?
    sync_locked.warn(site, f"Removed retired mactop path {item.path}")
  }
  Ok()
}

## Reconcile a selected graph under the writer lease at `writer` and the claims lease beside `ownership`, print the `command` report, and return the exit status.
export proc execute(command: Str, arguments: List[Str], writer: Path, ownership: Path, graph: check_graph.Graph, tasks: Map[check_graph.Task],
                extra: List[sync_report.TaskLine]) -> Result[Int, Error] {
  let count = jobs()?
  let tolerated = [part.trim() for part in (env.get_or("SYNC_TOLERATE", "")?).split(",") if part.trim() != ""]
  writer.parent().mkdir(parents: true)?
  let lease_path = Path(writer.display() + ".lock")
  return Err(ToolsError.Invalid(f"symlinked ownership lease: {lease_path}")) when lease_path.is_symlink() ?? false
  sync_ownership.private_lease(lease_path)?
  let lease = fs.lock(lease_path)?
  defer { fs.unlock(lease)? }
  sync_ownership.discard_abandoned(writer)?
  ownership.parent().mkdir(parents: true)?
  sync_ownership.drop_stale_claims(ownership)?
  let home = env.path("HOME")?
  retire_mactop(home, ownership)?
  let data = env.path("XDG_DATA_HOME", fallback: fp"{home}/.local/share")?
  let _ = sync_locked.discard_stale_stages(fp"{home}/.local/bin")?
  let _ = sync_archive_tools.discard_stale_staging(home)?
  let _ = sync_locked.discard_stale_cache_stages(fp"{data}/buildlib/cache")?
  let claims = claims_lease(ownership, process.current_pid()?)
  return Err(ToolsError.Invalid(f"symlinked claims lease: {claims}")) when claims.is_symlink() ?? false
  claims.write("")?
  defer { claims.remove()? }
  let reconciled = check_graph.reconcile(graph, tasks, count)?
  let changed = changed_tasks(claims)?
  let outcomes = [settled(outcome, changed) for outcome in reconciled]
  var finished: Map[check_graph.Outcome] = {}
  for outcome in outcomes {
    finished = finished.set(outcome.name, outcome)
  }
  let soft = soft_names(graph.order, graph.needs, finished, tolerated)?
  var lines: List[sync_report.TaskLine] = []
  var hard = 0
  for outcome in outcomes {
    let failing = outcome.state in ["failed", "blocked"]
    if failing and outcome.name not in soft { hard += 1 }
    lines = lines.push(sync_report.TaskLine(name: outcome.name, state: if failing and outcome.name in soft { "tolerated" } else { outcome.state },
                                            detail: outcome.detail))
  }
  let host = sync_report.host()?
  if "--json" in arguments {
    sync_report.render_json(command, host, lines + extra)?
  } else {
    sync_report.render(command, host, lines + extra, "--show-all" in arguments)?
  }
  Ok(if hard > 0 { 1 } else { 0 })
}
