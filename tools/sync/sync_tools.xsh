##! Reconcile sync's tool inventory as a dependency graph without starting the Python executor.

use check_graph
use sync_app_tools
use sync_archive_tools
use sync_bundles
use sync_fetch
use sync_harness_tools
use sync_inventory
use sync_links
use sync_locked
use sync_node
use sync_ownership
use sync_pi
use sync_release_tools
use sync_report
use sync_usr_hook

## A tools request the XSH executor refuses.
export error ToolsError = Unsupported | Invalid

proc fetch_release(url: Str, size: Int, dest: Path) -> Result[Unit, Error] {
  sync_fetch.download(url, size + 1, dest)
}

## The in-process lease that serializes ownership merges while the run holds the writer lease.
export pure claims_lease(ownership: Path, pid: Int) -> Path {
  Path(f"{ownership.display()}.{pid}.claims")
}

proc drop_stale_claims(ownership: Path) -> Result[Unit, Error] {
  let prefix = ownership.basename() + "."
  let digits = regex.compile("^[0-9]+$")?
  for child in fs.children(ownership.parent())? {
    let name = child.name
    if !name.starts_with(prefix) or !name.ends_with(".claims") or name.count_chars() <= prefix.count_chars() + 7 { continue }
    if digits.matches(name[prefix.count_chars()..name.count_chars() - 7]) and fs.stat(child.path, follow_symlinks: false)?.kind == "file" {
      child.path.remove()?
    }
  }
  Ok()
}

## Observe one tool as Python sync's `installed` probe does.
export proc probe(site: sync_locked.Site, root: Path, tool: Str) -> Result[check_graph.Probe, Error] {
  site.dest.mkdir(parents: true)?
  site.state.mkdir(parents: true)?
  if tool == "usr-hook" {
    let observed = sync_usr_hook.observe(site, root)?
    return Ok(check_graph.Probe(current: observed.state == "current", detail: observed.detail, conflict: false))
  }
  let selected = sync_locked.activation(site, tool)?
  if let found = selected {
    let observed = sync_locked.observe(site, found)?
    return Ok(check_graph.Probe(current: observed.state == "current", detail: observed.detail, conflict: false))
  }
  let missing = [name for name in sync_inventory.executables(tool) if !sync_inventory.runnable(fp"{site.dest}/{name}")]
  if tool == "ctrs" and missing.len() == 0 {
    let absent = sync_archive_tools.absent_ctrs_parts(site)?
    return Ok(check_graph.Probe(current: false, detail: "missing " + absent.join(separator: ", "), conflict: false)) when absent.len() > 0
  }
  if tool == "agent-desktop" and site.platform == "darwin" and missing.len() == 0 {
    if let problem = sync_app_tools.bundle_problem(fp"{site.dest}/agent-desktop")? {
      return Ok(check_graph.Probe(current: false, detail: problem, conflict: false))
    }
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

## Install one tool and merge its claims under the in-process claims lease.
export proc apply(site: sync_locked.Site, root: Path, ownership: Path, tool: Str) -> Result[Unit, Error] {
  let installed = if tool == "usr-hook" {
    sync_usr_hook.install(site, root, ownership, fetch_release)
  } else if tool in sync_bundles.TOOLS {
    sync_bundles.install(site, tool, ownership)
  } else if tool in sync_harness_tools.TOOLS {
    sync_harness_tools.install(site, tool)
  } else if tool == "pi" {
    sync_pi.install(site, root)
  } else if sync_release_tools.supported(site.platform, tool) {
    sync_release_tools.install(site, ownership, tool)
  } else if tool in sync_node.TOOLS {
    sync_node.install(site, root, tool)
  } else if sync_archive_tools.supported(site.platform, tool) {
    sync_archive_tools.install(site, root, tool)
  } else if sync_app_tools.supported(site.platform, tool) {
    sync_app_tools.install(site, root, tool)
  } else {
    sync_locked.install(site, tool, fetch_release)
  }
  let effect = match installed {
    Ok(found) => found
    Err(failure) => { return Err(ToolsError.Invalid(python_message(tool, failure))) }
  }
  if effect.changed {
    let lease = fs.lock(claims_lease(ownership, process.current_pid()?))?
    defer { fs.unlock(lease)? }
    sync_ownership.merge(ownership, effect.claims, effect.removed)?
  }
  Ok()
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
  return true when tool == "usr-hook"
  return true when tool in sync_locked.TOOLS or tool in sync_bundles.TOOLS or tool in sync_node.TOOLS
  return true when tool in sync_harness_tools.TOOLS
  return true when tool == "pi"
  sync_release_tools.supported(platform, tool) or sync_archive_tools.supported(platform, tool) or sync_app_tools.supported(platform, tool)
}

## Reconcile the named tools, or the platform defaults, and print the report; returns the exit status.
export proc tools(root: Path, triple: Str, ownership: Path, arguments: List[Str], observe: check_graph.Observe,
                  install: check_graph.Apply) -> Result[Int, Error] {
  let names = [name for name in arguments if name not in ["--json", "--show-all"]]
  let home = env.path("HOME")?
  let platform = if triple.ends_with("-apple-darwin") { "darwin" } else { "linux" }
  let switches = sync_links.read_switches(root)?
  let chosen = if names.len() > 0 { names } else {
    sync_inventory.default_tools(sync_inventory.host(platform, triple.split("-")[0], home)?, fp"{root}/host/alpine/tools-server.txt", switches)?
  }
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
  execute("tools", arguments, ownership, ownership, graph, tasks, [])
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
  ownership.parent().mkdir(parents: true)?
  drop_stale_claims(ownership)?
  let claims = claims_lease(ownership, process.current_pid()?)
  return Err(ToolsError.Invalid(f"symlinked claims lease: {claims}")) when claims.is_symlink() ?? false
  claims.write("")?
  defer { claims.remove()? }
  let outcomes = check_graph.reconcile(graph, tasks, count)?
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
