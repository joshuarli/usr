##! Dispatch the sync commands the XSH executor supports; every other command fails without falling back to Python.

use check_graph
use sync_links
use sync_ownership
use sync_report
use sync_tools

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

proc home() -> Result[Path, Error] {
  env.path("HOME")
}

proc link_target() -> Result[Path, Error] {
  env.path("TARGET", fallback: home()?)
}

proc link_state() -> Result[Path, Error] {
  let custom = env.get_or("DL_OWNED_FILE", "")?
  Ok(if custom == "" { fp"{link_target()?}/.local/state/sync/dl-owned" } else { Path(custom) })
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

proc reconcile_links() -> Result[Unit, Error] {
  let state = link_state()?
  let migration = process.run(process.command_argv("sh", ["sh", fp"{root}/dotfiles/migrate-pinact.sh", link_target()?, state], cwd: root))?
  if !migration.exited_with(0) {
    return Err(DispatchError.Failed(f"pinact migration failed with status {migration.shell_code()?}"))
  }
  let plan = plan_links()?
  if plan.conflicts.len() > 0 {
    return Err(sync_links.LinkError.Apply("link conflicts: " + plan.conflicts.join(separator: "; ")))
  }
  for line in sync_links.apply(plan, state)? {
    print $line
  }
  Ok()
}

proc execute_links() -> Result[check_graph.Outcome, Error] {
  let before = observe_links()?
  return Ok(check_graph.Outcome(name: "links", state: "failed", detail: before.detail)) when before.conflict
  return Ok(check_graph.Outcome(name: "links", state: "current", detail: before.detail)) when before.current
  match reconcile_links() {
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
  let state = link_state()?
  state.parent().mkdir(parents: true)?
  let lease_path = Path(state.display() + ".lock")
  return Err(DispatchError.Usage(f"symlinked ownership lease: {lease_path}")) when lease_path.is_symlink() ?? false
  let lease = fs.lock(lease_path)?
  defer { fs.unlock(lease)? }
  let outcomes = [execute_links()?]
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

proc adopt_legacy_state() -> Result[Unit, Error] {
  if env.get_or("DL_OWNED_FILE", "")? != "" { return Ok() }
  let state_root = env.path("XDG_STATE_HOME", fallback: fp"{home()?}/.local/state")?
  sync_ownership.adopt_legacy(fp"{state_root}/sync/dl-owned", fp"{state_root}/make/dl-owned")
}

proc dispatch() -> Result[Int, Error] {
  if "--all" in arguments or command == "--all" {
    return Err(DispatchError.Usage("the XSH executor does not support --all"))
  }
  match command {
    "tools" => {
      adopt_legacy_state()?
      sync_tools.tools(tools_lock, triple, arguments)
    }
    "links" => {
      adopt_legacy_state()?
      links()
    }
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
    exit if failure is DispatchError.Usage { 2 } else { 1 }
  }
}
