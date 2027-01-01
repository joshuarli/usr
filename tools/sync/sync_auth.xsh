##! Advisory, read-only login probes for the installed harness CLIs.

use sync_inventory
use sync_net
use sync_report

const HARNESSES = ["agy", "claude", "codex", "devin", "fx", "muse", "opencode", "pi", "xfx"]
const MAX_JSON_BYTES = 1000000

type Answer = {current: Bool, detail: Str}
type Ran = {code: Int, stdout: Str, stderr: Str}

pure answer(current: Bool, detail: Str) -> Answer {
  Answer(current: current, detail: detail)
}

proc object_of(text: Str) -> Map[Any]? {
  let value = match json.decode(text) {
    Ok(found) => found
    Err(_) => { return null }
  }
  match value.require(Map[Any]) {
    Ok(found) => found
    Err(_) => null
  }
}

proc read_object(location: Path) -> Map[Any]? {
  let stat = match fs.stat(location, follow_symlinks: true) {
    Ok(found) => found
    Err(_) => { return null }
  }
  return null when stat.kind != "file" or stat.size > MAX_JSON_BYTES
  match location.read_text() {
    Ok(text) => object_of(text)
    Err(_) => null
  }
}

proc text_field(object: Map[Any], name: Str) -> Str? {
  match object.get(name) {
    Ok(value) => match value.require(Str) {
      Ok(text) => text
      Err(_) => null
    }
    Err(_) => null
  }
}

proc bool_field(object: Map[Any], name: Str) -> Bool? {
  match object.get(name) {
    Ok(value) => match value.require(Bool) {
      Ok(flag) => flag
      Err(_) => null
    }
    Err(_) => null
  }
}

proc nonempty_field(object: Map[Any], name: Str) -> Bool {
  let value = match object.get(name) {
    Ok(found) => found
    Err(_) => { return false }
  }
  match value.require(Map[Any]) {
    Ok(found) => { return found.len() > 0 }
    Err(_) => {}
  }
  match value.require(List[Any]) {
    Ok(found) => found.len() > 0
    Err(_) => false
  }
}

proc launch(home: Path, binary: Path, arguments: List[Str], limit: Duration) -> Ran? {
  let scratch = match fs.tempdir() {
    Ok(found) => found
    Err(_) => { return null }
  }
  defer { let _ = scratch.close() }
  let directory = match scratch.host_path() {
    Ok(found) => found
    Err(_) => { return null }
  }
  let out = fp"{directory}/stdout"
  let err = fp"{directory}/stderr"
  let argv = [binary.display()] + arguments
  let plan = process.command_argv(binary.display(), argv, env: {HOME: home.display()}, stdin: p"/dev/null", stdout: out,
                                  stderr: err, timeout: limit)
  let status = match process.run(plan) {
    Ok(found) => found
    Err(_) => { return null }
  }
  return null when !status.exited()
  let stdout = match out.read_text() {
    Ok(found) => found
    Err(_) => { return null }
  }
  let stderr = match err.read_text() {
    Ok(found) => found
    Err(_) => { return null }
  }
  Ran(code: status.exit_code() ?? 1, stdout: stdout, stderr: stderr)
}

pure lowered(found: Ran) -> Str {
  (found.stdout + "\n" + found.stderr).lower()
}

pure signed_out(found: Ran?, hint: Str) -> Answer {
  let result = if let value = found { value } else { return answer(false, f"could not check — {hint}") }
  return answer(true, "signed in") when result.code == 0
  return answer(false, f"not signed in — {hint}") when "not logged in" in lowered(result)
  answer(false, f"could not check — {hint}")
}

proc base_dir(variable: Str, fallback: Path) -> Path {
  let custom = env.get_or(variable, "") ?? ""
  if custom == "" { fallback } else { Path(custom) }
}

proc claude(home: Path) -> Answer {
  let found = launch(home, fp"{home}/.local/bin/claude", ["auth", "status"], 6s)
  if let result = found {
    if let data = object_of(result.stdout) {
      if let flag = bool_field(data, "loggedIn") {
        return answer(flag, if flag { "signed in" } else { "not signed in — claude auth login" })
      }
    }
    return answer(true, "signed in") when result.code == 0
  }
  answer(false, "could not check — claude auth status")
}

proc devin(home: Path) -> Answer {
  var data_home = base_dir("XDG_DATA_HOME", fp"{home}/.local/share")
  if !data_home.starts_with(p"/") { data_home = fp"{home}/.local/share" }
  let present = match fs.stat(fp"{data_home}/devin/credentials.toml", follow_symlinks: true) {
    Ok(stat) => stat.kind == "file"
    Err(_) => false
  }
  if present { answer(true, "signed in") } else { answer(false, "not signed in — devin auth login") }
}

proc pi(home: Path) -> Answer {
  var agent = base_dir("PI_CODING_AGENT_DIR", fp"{home}/.pi/agent")
  if !agent.starts_with(p"/") { agent = fp"{home}/.pi/agent" }
  if let data = read_object(fp"{agent}/auth.json") {
    return answer(true, "signed in") when data.len() > 0
  }
  answer(false, "not configured — run `sh sync` to seed Pi from the opencode login")
}

proc muse(home: Path) -> Answer {
  return answer(true, "signed in") when (env.get_or("META_API_KEY", "") ?? "").trim() != ""
  for base in [base_dir("XDG_CONFIG_HOME", fp"{home}/.config"), base_dir("XDG_DATA_HOME", fp"{home}/.local/share")] {
    if !base.starts_with(p"/") { continue }
    if let data = read_object(fp"{base}/muse/auth.json") {
      return answer(true, "signed in") when nonempty_field(data, "providers")
    }
  }
  answer(false, "not signed in — muse login")
}

proc opencode(home: Path) -> Answer {
  let result = if let found = launch(home, fp"{home}/.local/bin/opencode", ["auth", "list"], 6s) { found } else {
    return answer(false, "could not check — opencode auth list")
  }
  let out = lowered(result)
  return answer(false, "no credentials — opencode auth login") when "no authenticated integrations" in out
  return answer(true, "signed in") when "stored" in out
  answer(false, "could not check — opencode auth list")
}

proc agy(home: Path) -> Answer {
  let found = launch(home, fp"{home}/.local/bin/agy", ["models"], 8s)
  if let result = found {
    return answer(true, "signed in") when result.code == 0
    return answer(false, "not signed in — run `agy` to sign in") when "sign in" in lowered(result)
  }
  answer(false, "could not check — agy models")
}

proc fx(home: Path) -> Answer {
  if let result = launch(home, fp"{home}/.local/bin/fx", ["status", "--json"], 6s) {
    if let data = object_of(result.stdout) {
      if let text = text_field(data, "auth") {
        return answer(true, f"signed in ({text.trim()})") when text.trim() != "" and text.lower() != "missing"
      }
      return answer(false, "not signed in — fx login")
    }
  }
  answer(false, "could not check — fx status --json")
}

proc xfx_subscription(home: Path) -> Answer {
  let result = if let found = launch(home, fp"{home}/.local/bin/xfx", ["subscription", "status", "--json"], 6s) { found } else {
    return answer(false, "could not check — xfx subscription status --json")
  }
  return answer(false, "could not check — xfx subscription status --json") when result.code != 0
  let data = if let found = object_of(result.stdout) { found } else {
    return answer(false, "could not check — xfx subscription status --json")
  }
  let configured = if let found = bool_field(data, "configured") { found } else {
    return answer(false, "could not check — xfx subscription status --json")
  }
  return answer(true, "signed in — subscription configured") when configured
  answer(false, "not signed in — xfx subscription login")
}

proc xfx_stencil(home: Path) -> Answer {
  let result = if let found = launch(home, fp"{home}/.local/bin/xfx", ["stencil", "status", "--json"], 6s) { found } else {
    return answer(false, "could not check — xfx stencil status --json")
  }
  return answer(false, "could not check — xfx stencil status --json") when result.code != 0
  let data = if let found = object_of(result.stdout) { found } else {
    return answer(false, "could not check — xfx stencil status --json")
  }
  let configured = if let found = bool_field(data, "configured") { found } else {
    return answer(false, "could not check — xfx stencil status --json")
  }
  return answer(true, "signed in — stencil configured") when configured
  answer(false, "not signed in — xfx stencil login")
}

proc xfx(home: Path) -> Answer {
  let result = if let found = launch(home, fp"{home}/.local/bin/xfx", ["status", "--json"], 6s) { found } else {
    return answer(false, "could not check — xfx status --json")
  }
  return answer(false, "could not check — xfx status --json") when result.code != 0
  let data = if let found = object_of(result.stdout) { found } else {
    return answer(false, "could not check — xfx status --json")
  }
  let valid = if let found = bool_field(data, "valid") { found } else {
    return answer(false, "could not check — xfx status --json")
  }
  let present = if let found = bool_field(data, "present") { found } else {
    return answer(false, "could not check — xfx status --json")
  }
  let connection = if let found = bool_field(data, "connection_ok") { found } else {
    return answer(false, "could not check — xfx status --json")
  }
  let provider = if let found = text_field(data, "provider") { found } else {
    return answer(false, "could not check — xfx status --json")
  }
  return answer(false, "not configured — configure providers in ~/.fx/settings.json") when !present
  return answer(false, "configuration invalid — xfx status reports connection_ok false; run xfx doctor") when !valid and !connection
  return answer(false, "configuration invalid — run xfx doctor") when !valid
  return xfx_subscription(home) when provider == "subscription"
  return xfx_stencil(home) when provider == "stencil"
  answer(true, "configured — valid XFX profile")
}

type Request = {name: Str, home: Path, portable: Bool}

proc probe(request: Request) -> sync_report.TaskLine {
  # Even standalone auth list in OpenCode 2.6.7 starts a server and writes its database.
  if request.portable and request.name == "opencode" {
    return sync_report.TaskLine(name: "auth:opencode", state: "skipped", detail: "optional login — check with opencode auth list --standalone")
  }
  let home = request.home
  let found = match request.name {
    "agy" => agy(home)
    "claude" => claude(home)
    "codex" => signed_out(launch(home, fp"{home}/.local/bin/codex", ["login", "status"], 6s), "codex login")
    "devin" => devin(home)
    "fx" => fx(home)
    "muse" => muse(home)
    "opencode" => opencode(home)
    "xfx" => xfx(home)
    else => pi(home)
  }
  sync_report.TaskLine(name: f"auth:{request.name}", state: if found.current { "current" } else { "login" }, detail: found.detail)
}

## One advisory line per enabled, installed harness, probed in parallel; probes never fail the run.
export proc login_lines(home: Path, switches: Map[Bool]) -> Result[List[sync_report.TaskLine], Error] {
  var pending: List[Request] = []
  let portable = sync_net.portable()?
  for name in HARNESSES {
    continue when portable and name not in sync_inventory.PORTABLE_TOOLS
    if sync_inventory.tool_enabled(name, switches)? and sync_inventory.runnable(fp"{home}/.local/bin/{name}") {
      pending = pending.push(Request(name: name, home: home, portable: portable))
    }
  }
  return Ok([]) when pending.len() == 0
  Ok(pending |> par-map(jobs: pending.len()) { |request| probe(request) } |> collect())
}

proc granted(data: Map[Any], name: Str) -> Bool? {
  let grant = match data.get(name) {
    Ok(found) => match found.require(Map[Any]) {
      Ok(object) => object
      Err(_) => { return null }
    }
    Err(_) => { return null }
  }
  let state = match grant.get("state") {
    Ok(found) => found
    Err(_) => { return null }
  }
  match state.require(Str) {
    Ok(text) => text == "granted"
    Err(_) => false
  }
}

## The doctor's agent-desktop permission warning on macOS, or none when both grants are present or the tool is absent.
export proc desktop_warnings(home: Path, platform: Str) -> List[sync_report.TaskLine] {
  let binary = fp"{home}/.local/bin/agent-desktop"
  return [] when platform != "darwin" or !sync_inventory.runnable(binary)
  let unreadable = [sync_report.TaskLine(name: "desktop:permissions", state: "warn", detail: "cannot read permissions; run agent-desktop permissions")]
  let ran = if let found = launch(home, binary, ["permissions"], 10s) { found } else { return unreadable }
  let object = if let found = object_of(ran.stdout) { found } else { return unreadable }
  let data = match object.get("data") {
    Ok(found) => match found.require(Map[Any]) {
      Ok(found_map) => found_map
      Err(_) => { return unreadable }
    }
    Err(_) => { return unreadable }
  }
  var missing: List[Str] = []
  for name in ["accessibility", "screen_recording"] {
    let ok = if let found = granted(data, name) { found } else { return unreadable }
    if !ok { missing = missing.push(name.replace("_", with: " ")) }
  }
  return [] when missing.len() == 0
  [sync_report.TaskLine(name: "desktop:permissions", state: "warn", detail: f"{missing.join(separator: ", ")} not granted — run agent-desktop permissions --guide")]
}
