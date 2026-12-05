##! Reconcile named locked bare tools without starting the Python executor.

use sync_ownership
use tool_cache
use tool_install

error SyncError = Invalid

type Task = {name: Str, state: Str, detail: Str}
const BARE_TOOLS = ["ast-grep", "fd", "jaq", "rg"]

proc fetch_release(url: Str, size: Int) -> Result[Bytes, Error] {
  let response: NetResponse = net.request({url: url, method: "GET", max_body_bytes: size + 1, fail_status: true})?
  let {body} = response
  Ok(body)
}

proc selected(launcher: Path, program: Path, state: Path, digest: Str) -> Bool {
  (launcher.is_symlink() ?? false) and (launcher.readlink() ?? Path(".")) == program and
    (state.read_text() ?? "").split("\n")[0] == digest
}

proc reconcile(tool: Str, lock: Path, home: Path, cache: Path, state: Path, ownership: Path, legacy: Path?, triple: Str) -> Result[Str, Error] {
  let {sha256} = tool_cache.installation_asset(lock, tool, triple)?
  let launcher = fp"{home}/.local/bin/{tool}"
  let detail = f"{tool} {bytes.from_text(sha256).slice(0, 12).utf8()?} is current"
  ownership.parent().mkdir(parents: true)?
  let lease_path = Path(ownership.display() + ".lock")
  if lease_path.is_symlink() ?? false {
    return Err(SyncError.Invalid(f"symlinked ownership lease: {lease_path}"))
  }
  let lease = fs.lock(lease_path)?
  defer { fs.unlock(lease)? }
  if let old = legacy {
    if !ownership.exists()? and !(ownership.is_symlink() ?? false) and (old.is_file() ?? false) {
      if old.is_symlink() ?? false {
        return Err(SyncError.Invalid(f"symlinked legacy ownership record: {old}"))
      }
      old.rename(to: ownership, overwrite: false)?
    }
  }
  if (state.is_symlink() ?? false) or (state.exists()? and !state.is_file()?) {
    return Err(SyncError.Invalid(f"invalid {tool} state path: {state}"))
  }
  match tool_cache.cached_directory(lock, tool, cache, triple) {
    Ok(directory) => {
      if selected(launcher, fp"{directory}/{tool}", state, sha256) {
        return Ok(detail)
      }
    }
    Err(_) => {}
  }
  let entries = sync_ownership.load(ownership)?
  if launcher.is_dir() ?? false {
    if !(launcher.is_symlink() ?? false) {
      return Err(SyncError.Invalid(f"{tool} launcher is a directory: {launcher}"))
    }
  }
  let _ = tool_install.install(lock, tool, cache, triple, fetch_release)?
  # The installer fast path permits a partial directory. Never activate one.
  let payload = tool_cache.cached_directory(lock, tool, cache, triple)?
  launcher.parent().mkdir(parents: true)?
  state.parent().mkdir(parents: true)?
  let stage = fs.tempdir_in(launcher.parent())?
  defer { stage.close()? }
  let link = fp"{stage.host_path()?}/launcher"
  link.symlink(to: fp"{payload}/{tool}")?
  link.rename(to: launcher, overwrite: true)?
  state.write_atomic(sha256 + "\n")?
  sync_ownership.capture(ownership, entries, payload, launcher, state)?
  Ok(detail)
}

proc sync() -> Result[Int, Error] {
  var names: List[Str] = []
  var index = 2
  while index < args.len() {
    let name = args[index]
    index += 1
    if name not in ["--json", "--show-all"] {
      if name not in BARE_TOOLS {
        return Err(SyncError.Invalid(f"tool {name} is not supported by the XSH executor"))
      }
      names = names.push(name)
    }
  }
  if names.len() == 0 {
    return Err(SyncError.Invalid(f"select a supported locked tool explicitly: {BARE_TOOLS.join(separator: ", ")}"))
  }
  let home = env.path("HOME")?
  let target = env.path("TARGET", fallback: home)?
  if !home.display().starts_with("/") or target != home {
    return Err(SyncError.Invalid("sync tools needs absolute HOME and TARGET equal to HOME"))
  }
  let data = env.path("XDG_DATA_HOME", fallback: fp"{home}/.local/share")?
  let state_root = env.path("XDG_STATE_HOME", fallback: fp"{home}/.local/state")?
  let custom_ownership = env.get_or("DL_OWNED_FILE", "")?
  let ownership = if custom_ownership == "" { fp"{state_root}/sync/dl-owned" } else { Path(custom_ownership) }
  let legacy: Path? = if custom_ownership == "" { fp"{state_root}/make/dl-owned" } else { null }
  let triple = args[1]
  let tolerated_names = [part.trim() for part in (env.get_or("SYNC_TOLERATE", "")?).split(",")]
  var tasks: List[Task] = []
  for tool in BARE_TOOLS {
    if tool in names {
      let name = f"tool:{tool}"
      let task = match reconcile(tool, Path(args[0]), home, fp"{data}/buildlib/cache", fp"{state_root}/dl/{tool}", ownership, legacy, triple) {
        Ok(detail) => Task(name: name, state: "applied", detail: detail),
        Err(error) => Task(name: name, state: if name in tolerated_names { "tolerated" } else { "failed" }, detail: error.message),
      }
      tasks = tasks.push(task)
    }
  }
  let applied = [task for task in tasks if task.state == "applied"].len()
  let failed = [task for task in tasks if task.state == "failed"].len()
  let tolerated = tasks.len() - applied - failed
  let host = system.hostname()?
  if "--json" in args {
    print (json.encode({schema: 1, command: "tools", host: host, tasks: tasks, counts: {
      failed: failed, blocked: 0, applied: applied, current: 0, tolerated: tolerated, login: 0,
    }})?)
  } else {
    print f"sync tools  {host}"
    for task in tasks {
      if task.state != "applied" or "--show-all" in args {
        print f"  {task.state}  {task.name}  {task.detail}"
      }
    }
    let mark = if failed == 0 { "✓" } else { "✗" }
    var parts: List[Str] = []
    if failed > 0 { parts = parts.push(f"{failed} failed") }
    if applied > 0 { parts = parts.push(f"{applied} applied") }
    if tolerated > 0 { parts = parts.push(f"{tolerated} tolerated") }
    print f"  {mark} {parts.join(separator: " · ")}"
  }
  Ok(if failed == 0 { 0 } else { 1 })
}

match sync() {
  Ok(status) => { exit status }
  Err(error) => {
    eprint f"sync: {error.message}"
    exit 1
  }
}
