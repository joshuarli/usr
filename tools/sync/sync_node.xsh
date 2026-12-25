##! Install the managed Node.js runtime and the npm, pnpm and release tools around it, as Python sync's installer does.

use sync_fetch
use sync_inventory
use sync_links
use sync_locked
use sync_ownership
use sync_release

const NODE_MINIMUM = "26.12.0"
const NODEJS_VERSION = "26.14.0"
# Keep the community TUI and core on the same documented compatibility cohort.
const DSH_VERSION = "0.3.0-rc.2"
const DSH_TUI_VERSION = "0.21.3"
const DSH_NODE_MINIMUM = "26.13.1"
const MIRROR_BASE = "https://mirror.17166969.xyz/current"
const UNBOUNDED = 4294967296
const SKILLS = ["core", "webmcp-gen", "modern-web-guidance"]

## The tools this module installs.
export const TOOLS = ["agent-browser", "cf", "dsh", "nodejs", "pnpm"]

## A command Python sync would have crashed on, or a command that failed where Python raises `InstallError`.
export error NodeError = Failed | Crash

type Ran = {code: Int, out: Str, err: Str}
type Release = {tag: Str, tag_type: Str, found: Bool, algorithm: Str, expected: Str}

pure arch_of(site: sync_locked.Site) -> Str {
  site.triple.split("-")[0]
}

proc discard(location: Path) {
  match location.remove(missing_ok: true) {
    Ok(_) => {}
    Err(_) => {}
  }
}

proc search_path(site: sync_locked.Site) -> Result[Str, Error] {
  let inherited = env.get_or("PATH", "")?
  let managed = fp"{site.data}/nodejs/current/bin"
  Ok(if sync_inventory.runnable(fp"{managed}/node") { managed.display() + ":" + inherited } else { inherited })
}

proc which(search: Str, name: Str) -> Path? {
  for directory in search.split(":") {
    let candidate = if directory == "" { Path(name) } else { fp"{directory}/{name}" }
    if sync_inventory.runnable(candidate) { return candidate }
  }
  null
}

proc overlay(search: Str, extra: Map[Str]) -> Map[Bytes] {
  var merged: Map[Bytes] = {}
  for pair in extra {
    merged = merged.set(pair.key, bytes.from_text(pair.value))
  }
  merged.set("PATH", bytes.from_text(search))
}

proc exit_of(status: Status) -> Result[Int, Error] {
  if status.signaled() { Ok(0 - status.signal_number()?) } else { status.exit_code() }
}

proc capture(search: Str, program: Path, argv: List[Str], extra: Map[Str]) -> Result[Ran, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let out = fp"{scratch.host_path()?}/out"
  let err = fp"{scratch.host_path()?}/err"
  let env_map = overlay(search, extra)
  let status = process.run(process.command_argv(sync_locked.ENV_PROGRAM, [sync_locked.ENV_PROGRAM, @sync_locked.scrub_argv(argv)], env: env_map, stdout: out, stderr: err))?
  Ok(Ran(code: exit_of(status)?, out: out.read_text() ?? "", err: err.read_text() ?? ""))
}

proc passthrough(search: Str, program: Path, argv: List[Str]) -> Result[Int, Error] {
  let env_map = overlay(search, {})
  if env.get_or("SYNC_JSON_PROGRESS", "")? != "" {
    return exit_of(process.run(process.command_argv("/bin/sh", sync_locked.stderr_redirect_argv(argv), env: env_map))?)
  }
  exit_of(process.run(process.command_argv(sync_locked.ENV_PROGRAM, [sync_locked.ENV_PROGRAM, @sync_locked.scrub_argv(argv)], env: env_map))?)
}

proc named(search: Str, name: Str, argv: List[Str], extra: Map[Str]) -> Result[Ran, Error] {
  let program = if let found = which(search, name) { found } else { return Err(NodeError.Failed(f"{name}: command not found")) }
  capture(search, program, argv, extra)
}

proc failed_command(argv: List[Str], code: Int) -> Error {
  NodeError.Failed(f"command failed ({code}): {argv.join(separator: " ")}")
}

proc valid_version(version: Str) -> Result[Bool, Error] {
  Ok(regex.compile("^[0-9]+\\.[0-9]+\\.[0-9]+([.-][A-Za-z0-9.-]+)?$")?.matches(version))
}

proc node_meets_minimum(search: Str) -> Result[Bool, Error] {
  return Ok(false) when which(search, "node") == null
  let ran = named(search, "node", ["node", "-p", "process.versions.node"], {})?
  Ok(ran.code == 0 and sync_release.version_at_least(ran.out.trim(), NODE_MINIMUM))
}

proc npm_view(search: Str, spec: Str) -> Result[Str, Error] {
  return Ok("") when which(search, "npm") == null
  let ran = named(search, "npm", ["npm", "view", spec, "version"], {})?
  Ok(if ran.code == 0 { ran.out.trim() } else { "" })
}

## Whether the managed or inherited Node.js meets sync's minimum version.
export proc node_ready(site: sync_locked.Site) -> Result[Bool, Error] {
  node_meets_minimum(search_path(site)?)
}

## The message Python sync gives when Node.js is too old or missing.
export pure node_required() -> Str {
  f"Node.js {NODE_MINIMUM} or newer is required"
}

proc installed(site: sync_locked.Site, name: Str) -> Bool {
  let launcher = fp"{site.dest}/{name}"
  match fs.stat(launcher, follow_symlinks: true) {
    Ok(stat) => stat.kind != "dir"
    Err(_) => false
  }
}

proc unchecked(site: sync_locked.Site, tool: Str, reason: Str) -> Result[sync_locked.Effect, Error] {
  if installed(site, tool) {
    sync_locked.warn(site, f"Warning: keeping installed {tool} ({reason}; will retry next run)")
    return Ok(sync_locked.UNCHANGED)
  }
  Err(sync_locked.skip(site, tool, reason))
}

proc switch_symlink(site: sync_locked.Site, target: Path, link: Path) -> Bool {
  match sync_locked.link_claimed(site, link, target.display()) {
    Ok(_) => true
    Err(_) => false
  }
}

proc make_stage(parent: Path, prefix: Str) -> Result[Path, Error] {
  let suffix = random.bytes(8)?.sha256().hex()[0..8]
  let staged = fp"{parent}/{prefix}{suffix}"
  staged.mkdir()?
  sync_ownership.make_private(staged)?
  Ok(staged)
}

proc link_is(location: Path, target: Path) -> Bool {
  (location.is_symlink() ?? false) and sync_locked.link_text(location) == target.display()
}

proc children_named(location: Path) -> Result[List[Str], Error] {
  Ok([entry.name for entry in fs.children(location)? |> collect()])
}

proc fetch_failure(failure: Error) -> Str {
  if failure is sync_fetch.FetchError.Offline { return f"<urlopen error {failure.message}>" }
  if failure is sync_fetch.FetchError.Status {
    let code = failure.message.replace("HTTP status ", with: "")
    let phrase = match code {
      "400" => "Bad Request"
      "401" => "Unauthorized"
      "403" => "Forbidden"
      "404" => "Not Found"
      "429" => "Too Many Requests"
      "500" => "Internal Server Error"
      "502" => "Bad Gateway"
      "503" => "Service Unavailable"
      "504" => "Gateway Timeout"
      else => ""
    }
    return f"HTTP Error {code}: {phrase}"
  }
  failure.message
}

proc download(url: Str, dest: Path) -> Bool {
  match sync_fetch.download(url, UNBOUNDED, dest) {
    Ok(_) => true
    Err(_) => false
  }
}

pure node_digest(target: Str) -> Str {
  match target {
    "darwin-arm64" => "ed2461748e9a1e17ade92ec7b2a55c23ec72f09b6ff7eeb00202bd788484a15c"
    "linux-arm64" => "0af6ae087025c25735f571b807d7e9d13b6ad55e5f726e6f904f8afa55257841"
    "linux-arm64-musl" => "670be6eca85943fb8960e036126976e0ffff655ccfed705b388ac221710c3d13"
    "linux-x64" => "ee507b08ec5891df5214f038531a657c3e7ffadf1eb9fd3fafc4fd2f4e841eff"
    else => "ef5f1552b595f6d76856934f92512460cfdd62035384e4677c79f7689ae3c141"
  }
}

pure node_version(target: Str) -> Str {
  if target == "linux-arm64-musl" { "26.13.1" } else { NODEJS_VERSION }
}

proc node_target(site: sync_locked.Site, search: Str) -> Result[Str, Error] {
  let arch = arch_of(site)
  if site.platform == "darwin" and arch == "aarch64" { return Ok("darwin-arm64") }
  if site.platform == "linux" and arch in ["x86_64", "aarch64"] {
    let probe = named(search, "getconf", ["getconf", "GNU_LIBC_VERSION"], {})?
    if probe.code == 0 { return Ok(if arch == "x86_64" { "linux-x64" } else { "linux-arm64" }) }
    return Ok(if arch == "x86_64" { "linux-x64-musl" } else { "linux-arm64-musl" })
  }
  Ok("")
}

## Give every directory below a tree the mode the umask yields, keeping an inherited set-group-ID bit, and every mode-0 file 0644,
## as Python's archive extraction leaves them.
export proc normalize_modes(tree: Path, include_root: Bool) -> Result[Unit, Error] {
  let directories = 511 - fs.umask()?.bit_and(511)
  var directory_paths: List[Path] = []
  var bare_files: List[Path] = []
  for entry in fs.walk(tree, gitignore: false, hidden: true)? {
    if entry.kind == "dir" and (include_root or entry.path != tree) {
      directory_paths = directory_paths.push(entry.path)
    } else if entry.kind == "file" and entry.mode.bit_and(511) == 0 {
      bare_files = bare_files.push(entry.path)
    }
  }
  for location in directory_paths { sync_ownership.set_directory_mode(location, directories)? }
  for location in bare_files { location.chmod(420)? }
  Ok()
}

proc node_release_matches(search: Str, release: Path, version: Str, npm: Str) -> Result[Bool, Error] {
  let found_node = if sync_locked.followed_file(fp"{release}/bin/node") {
    capture(search, fp"{release}/bin/node", [fp"{release}/bin/node".display(), "-p", "process.versions.node"], {})?.out.trim()
  } else { "" }
  let found_npm = if sync_locked.followed_file(fp"{release}/bin/npm") {
    capture(search, fp"{release}/bin/npm", [fp"{release}/bin/npm".display(), "--version"], {})?.out.trim()
  } else { "" }
  Ok(found_node == version and found_npm == npm)
}

proc install_nodejs(site: sync_locked.Site) -> Result[sync_locked.Effect, Error] {
  let search = search_path(site)?
  let target = node_target(site, search)?
  if target == "" {
    return Err(sync_locked.skip(site, "nodejs", f"no Node.js {NODEJS_VERSION} build for {site.platform}/{arch_of(site)}"))
  }
  let version = node_version(target)
  let asset = f"node-v{version}-{target}.tar.xz"
  let url = f"{MIRROR_BASE}/{asset}"
  let digest = node_digest(target)
  let root = fp"{site.data}/nodejs"
  if root.is_symlink() ?? false {
    return Err(sync_locked.skip(site, "nodejs", f"{root} is a symlink"))
  }
  var managed = false
  var healed = false
  var previous_release = ""
  var previous_node = ""
  var previous_npm = ""
  var claims: List[sync_ownership.Owned] = []
  let current_path = fp"{root}/current"
  let current_target = sync_locked.link_text(current_path)
  if current_target != "" {
    let root_text = root.normalize().display()
    let joined = if current_target.starts_with("/") { Path(current_target) } else { fp"{root_text}/{current_target}" }
    let resolved = joined.normalize().display()
    if resolved != root_text and !resolved.starts_with(root_text + "/") {
      return Err(sync_locked.skip(site, "nodejs", f"{root}/current points outside its install directory"))
    }
    let release_candidate = Path(resolved).basename()
    let previous_dir = fp"{root}/{release_candidate}"
    let parts = regex.compile(f"^([0-9]+\\.[0-9]+\\.[0-9]+)-npm([0-9]+\\.[0-9]+\\.[0-9]+)-{target}$")?.captures(release_candidate)
    if Path(resolved).parent().display() == root_text and parts.len() > 2 and !(previous_dir.is_symlink() ?? false) and sync_locked.followed_dir(previous_dir) {
      previous_node = parts[1]
      previous_npm = parts[2]
      previous_release = release_candidate
      managed = true
      if current_target != previous_dir.display() {
        sync_locked.warn(site, f"Warning: healing Node.js current link to {previous_dir}")
        if !switch_symlink(site, previous_dir, current_path) {
          return Err(sync_locked.skip(site, "nodejs", f"could not switch {root}/current"))
        }
        claims = claims.push(sync_locked.owned("F", current_path))
      }
    } else {
      sync_locked.warn(site, f"Warning: replacing stale Node.js current link {current_target} after a managed release validates")
      managed = true
      healed = true
    }
  } else if sync_locked.lexists(root) {
    if (root.is_symlink() ?? false) or !sync_locked.followed_dir(root) or (fs.children(root)? |> collect()).len() > 0 {
      return Err(sync_locked.skip(site, "nodejs", f"{root} already exists outside dl management"))
    }
  }
  let commands = ["node", "npm", "npx"]
  for command in commands {
    let launcher = fp"{site.dest}/{command}"
    if sync_locked.lexists(launcher) {
      let actual = sync_locked.link_text(launcher)
      if actual != fp"{root}/current/bin/{command}".display() or (!managed and !healed) {
        return Err(sync_locked.skip(site, "nodejs", f"{launcher} already exists outside dl management"))
      }
    }
  }
  var installed_node = ""
  if managed and previous_release != "" {
    let current_bin = fp"{root}/current/bin"
    let npm_ran = capture(current_bin.display() + ":" + search, fp"{current_bin}/npm", [fp"{current_bin}/npm".display(), "--version"], {})?
    let node_ran = capture(search, fp"{current_bin}/node", [fp"{current_bin}/node".display(), "-p", "process.versions.node"], {})?
    let installed_npm = npm_ran.out.trim()
    installed_node = node_ran.out.trim()
    if valid_version(installed_npm)? and installed_node == previous_node and installed_npm == previous_npm and installed_node == version {
      claims = claims.push(sync_locked.owned("F", current_path))
      claims = claims.push(sync_locked.owned("D", fp"{root}/{previous_release}"))
      var relinked = false
      for command in commands {
        let launcher = fp"{site.dest}/{command}"
        if !sync_locked.lexists(launcher) {
          sync_locked.link_claimed(site, launcher, fp"{root}/current/bin/{command}".display())?
          relinked = true
        }
        claims = claims.push(sync_locked.owned("F", launcher))
      }
      let swept = sync_locked.retain(root, f"^[0-9]+\\.[0-9]+\\.[0-9]+-npm[0-9]+\\.[0-9]+\\.[0-9]+-{target}$", [previous_release], 0) ?? []
      sync_locked.current(site, f"nodejs is current ({version}, npm {installed_npm} bundled)")
      return Ok(sync_locked.Effect(claims: claims, removed: swept, changed: relinked or swept.len() > 0))
    }
  }
  claims = claims + sync_locked.claim_dirs(site, root)?
  root.mkdir(parents: true)?
  let staged = make_stage(root, ".nodejs.")?
  defer { discard(staged) }
  if managed and installed_node == version {
    match fs.copy_tree(fp"{root}/current".resolve()?, staged, overwrite: true, follow_symlinks: false) {
      Ok(_) => {}
      Err(_) => { return Err(sync_locked.skip(site, "nodejs", "could not stage the existing Node.js installation")) }
    }
  } else {
    sync_locked.fetching(site, f"Downloading Node.js {version} ({target}) ...")
    let scratch = fs.tempdir()?
    defer { scratch.close()? }
    let archive_path = fp"{scratch.host_path()?}/{asset}"
    if !download(url, archive_path) {
      return Err(sync_locked.skip(site, "nodejs", f"{asset} download failed"))
    }
    if hash.sha256(archive_path)?.hex() != digest {
      return Err(sync_locked.skip(site, "nodejs", f"{asset} checksum mismatch"))
    }
    match archive.extract(archive_path, staged, .Tar, compression: .Xz, collision: .Replace, links: .Contained, special: .Refuse) {
      Ok(_) => {}
      Err(_) => { return Err(sync_locked.skip(site, "nodejs", f"{asset} could not be extracted")) }
    }
    normalize_modes(staged, false)?
  }
  if !sync_locked.followed_file(fp"{staged}/bin/node") or !sync_locked.followed_file(fp"{staged}/bin/npm") {
    return Err(sync_locked.skip(site, "nodejs", "Node.js archive is missing node or npm"))
  }
  let staged_search = fp"{staged}/bin".display() + ":" + search
  let started = capture(search, fp"{staged}/bin/node", [fp"{staged}/bin/node".display(), "--version"], {})?
  if started.code != 0 {
    let lines = started.err.trim().lines()
    let suffix = if lines.len() > 0 { ": " + lines[lines.len() - 1] } else { "" }
    let atomic = if "libatomic" in started.err { "; install libatomic1" } else { "" }
    return Err(sync_locked.skip(site, "nodejs", "Node.js does not start" + suffix + atomic))
  }
  let latest = capture(staged_search, fp"{staged}/bin/npm", [fp"{staged}/bin/npm".display(), "--version"], {})?.out.trim()
  if !valid_version(latest)? {
    return Err(sync_locked.skip(site, "nodejs", "Node.js archive does not contain a working bundled npm"))
  }
  let staged_node = capture(search, fp"{staged}/bin/node", [fp"{staged}/bin/node".display(), "-p", "process.versions.node"], {})?.out.trim()
  let staged_npm = capture(staged_search, fp"{staged}/bin/npm", [fp"{staged}/bin/npm".display(), "--version"], {})?.out.trim()
  if staged_node != version or staged_npm != latest {
    return Err(sync_locked.skip(site, "nodejs", "staged Node.js or npm version does not match the requested version"))
  }
  let release_name = f"{version}-npm{latest}-{target}"
  let release_dir = fp"{root}/{release_name}"
  if sync_locked.lexists(release_dir) {
    let matches = node_release_matches(search, release_dir, version, latest)?
    if (release_dir.is_symlink() ?? false) or !sync_locked.followed_dir(release_dir) or !matches {
      return Err(sync_locked.skip(site, "nodejs", f"{release_dir} already exists without a matching Node.js install"))
    }
    staged.remove()?
  } else {
    staged.rename(to: release_dir)?
  }
  claims = claims.push(sync_locked.owned("D", release_dir))
  if !switch_symlink(site, release_dir, current_path) {
    return Err(sync_locked.skip(site, "nodejs", f"could not switch {root}/current"))
  }
  claims = claims.push(sync_locked.owned("F", current_path))
  for command in commands {
    sync_locked.link_claimed(site, fp"{site.dest}/{command}", fp"{root}/current/bin/{command}".display())?
    claims = claims.push(sync_locked.owned("F", fp"{site.dest}/{command}"))
  }
  var removed: List[Path] = []
  if previous_release != "" and previous_release != release_name {
    let previous_dir = fp"{root}/{previous_release}"
    discard(previous_dir)
    removed = removed.push(previous_dir)
  }
  removed = removed + (sync_locked.retain(root, f"^[0-9]+\\.[0-9]+\\.[0-9]+-npm[0-9]+\\.[0-9]+\\.[0-9]+-{target}$", [release_name], 0) ?? [])
  sync_locked.ok(site, f"Installed {site.dest}/node ({version}, npm {latest})")
  Ok(sync_locked.Effect(claims: claims, removed: removed, changed: true))
}

proc inherit(search: Str, name: Str, argv: List[Str]) -> Result[Int, Error] {
  let program = if let found = which(search, name) { found } else { return Err(NodeError.Failed(f"{name}: command not found")) }
  passthrough(search, program, argv)
}

proc npm_tool(site: sync_locked.Site, tool: Str, root: Path, package: Str, bin_name: Str, extra: List[Str],
              progress: Str, no_release: Str) -> Result[sync_locked.Effect, Error] {
  let search = search_path(site)?
  if which(search, "npm") == null { return unchecked(site, tool, "npm is required") }
  if !node_meets_minimum(search)? { return unchecked(site, tool, f"Node.js {NODE_MINIMUM} or newer is required") }
  let version = npm_view(search, f"{package}@latest")?
  if !valid_version(version)? { return unchecked(site, tool, if no_release != "" { no_release } else { "no npm release found" }) }
  let launcher = fp"{site.dest}/{bin_name}"
  let state = fp"{site.state}/{tool}"
  let binary_path = fp"{root}/bin/{bin_name}"
  if sync_locked.lexists(launcher) {
    if sync_locked.link_text(launcher) != binary_path.display() or !sync_locked.followed_file(state) {
      return Err(sync_locked.skip(site, tool, f"{launcher} already exists outside dl management"))
    }
  }
  if sync_locked.lexists(root) {
    if (root.is_symlink() ?? false) or !sync_locked.followed_dir(root) or !sync_locked.followed_file(state) {
      return Err(sync_locked.skip(site, tool, f"{root} already exists without dl install records"))
    }
  }
  if sync_locked.state_text(site, tool) == version and sync_inventory.runnable(binary_path) and link_is(launcher, binary_path) {
    sync_locked.current(site, f"{tool} is current ({version})")
    return Ok(sync_locked.Effect(claims: [sync_locked.owned("D", root), sync_locked.owned("F", launcher), sync_locked.owned("F", state)],
                                 removed: [], changed: false))
  }
  var claims = sync_locked.claim_dirs(site, root.parent())?
  root.parent().mkdir(parents: true)?
  var prefix = root
  var staged: Path? = null
  if !sync_locked.followed_dir(root) {
    let made = make_stage(root.parent(), f"{root.basename()}.")?
    staged = made
    prefix = made
  }
  defer {
    if let leftover = staged { discard(leftover) }
  }
  sync_locked.fetching(site, if progress != "" { progress } else { f"Installing {tool} ({version}) ..." })
  let argv = ["npm", "install", "--global"] + extra + ["--prefix", prefix.display(), f"{package}@{version}"]
  let installed_code = inherit(search, "npm", argv)?
  if installed_code != 0 { return unchecked(site, tool, "npm install failed") }
  let produced = fp"{prefix}/bin/{bin_name}"
  if !sync_inventory.runnable(produced) {
    return Err(sync_locked.skip(site, tool, f"npm did not install {produced}"))
  }
  if let found = staged {
    if sync_locked.lexists(root) {
      return Err(sync_locked.skip(site, tool, f"{root} appeared during install"))
    }
    found.rename(to: root)?
    staged = null
  }
  claims = claims.push(sync_locked.owned("D", root))
  sync_locked.link_claimed(site, launcher, binary_path.display())?
  claims = claims.push(sync_locked.owned("F", launcher))
  claims = claims.push(sync_locked.write_state(site, tool, version)?)
  if tool == "cf" {
    sync_locked.ok(site, f"Installed {site.dest}/cf ({version})")
  } else {
    sync_locked.ok(site, f"Installed {site.dest}/{bin_name} ({version})")
  }
  Ok(sync_locked.Effect(claims: claims, removed: [], changed: true))
}

## The name Python gives the type of a decoded JSON value.
export proc python_type(value: Any) -> Str {
  if value.require(Bool) is Ok(_) { return "bool" }
  if value.require(Int) is Ok(_) { return "int" }
  if value.require(Float) is Ok(_) { return "float" }
  if value.require(List[Any]) is Ok(_) { return "list" }
  if value.require(Map[Any]) is Ok(_) { return "dict" }
  if value.require(Str) is Ok(_) { return "str" }
  "NoneType"
}

proc python_falsy(value: Any) -> Bool {
  match value.require(Bool) {
    Ok(flag) => { return !flag }
    Err(_) => {}
  }
  match value.require(Int) {
    Ok(number) => { return number == 0 }
    Err(_) => {}
  }
  match value.require(Float) {
    Ok(number) => { return number == 0.0 }
    Err(_) => {}
  }
  match value.require(List[Any]) {
    Ok(items) => { return items.len() == 0 }
    Err(_) => {}
  }
  match value.require(Map[Any]) {
    Ok(fields) => { return fields.len() == 0 }
    Err(_) => {}
  }
  match value.require(Str) {
    Ok(text_value) => { return text_value == "" }
    Err(_) => {}
  }
  true
}

proc release_assets(release: Map[Any]) -> Result[List[Any]?, Error] {
  let assets = match release.get("assets") {
    Ok(value) => value
    Err(_) => { return Ok(null) }
  }
  match assets.require(List[Any]) {
    Ok(items) => { return Ok(items) }
    Err(_) => {}
  }
  if python_falsy(assets) { return Ok([]) }
  Ok(null)
}

proc release_of(text: Str, asset: Str, strict_tag: Bool) -> Result[Release?, Error] {
  let decoded = match json.decode(text) {
    Ok(value) => value
    Err(_) => { return Ok(null) }
  }
  let release = match decoded.require(Map[Any]) {
    Ok(found) => found
    Err(_) => { return Ok(null) }
  }
  let tag_value = match release.get("tag_name") {
    Ok(value) => value
    Err(_) => { return Ok(null) }
  }
  var tag = ""
  var tag_type = ""
  match tag_value.require(Str) {
    Ok(text_value) => { tag = text_value }
    Err(_) => {
      return Ok(null) when strict_tag
      tag_type = python_type(tag_value)
    }
  }
  if strict_tag and !regex.compile("^v[0-9]+\\.[0-9]+\\.[0-9]+$")?.matches(tag) { return Ok(null) }
  let assets = if let found = release_assets(release)? { found } else { return Ok(null) }
  for item in assets {
    let entry = match item.require(Map[Any]) {
      Ok(found) => found
      Err(_) => { return Ok(null) }
    }
    let name = match entry.get("name") {
      Ok(value) => value
      Err(_) => { return Ok(null) }
    }
    if (name.require(Str) ?? "") != asset { continue }
    var digest = ""
    match entry.get("digest") {
      Ok(value) => {
        match value.require(Str) {
          Ok(found) => { digest = found }
          Err(_) => {
            if !python_falsy(value) {
              return Ok(null) when strict_tag
              return Err(NodeError.Crash(f"AttributeError: '{python_type(value)}' object has no attribute 'partition'"))
            }
          }
        }
      }
      Err(_) => {}
    }
    let parts = digest.split(":", maxsplit: 1)
    return Ok(Release(tag: tag, tag_type: tag_type, found: true, algorithm: parts[0], expected: if parts.len() > 1 { parts[1] } else { "" }))
  }
  Ok(Release(tag: tag, tag_type: tag_type, found: false, algorithm: "", expected: ""))
}

pure pnpm_asset(site: sync_locked.Site) -> Str {
  match f"{site.platform}/{arch_of(site)}" {
    "darwin/aarch64" => "pnpm-darwin-arm64.tar.gz"
    "linux/x86_64" => "pnpm-linux-x64-musl.tar.gz"
    "linux/aarch64" => "pnpm-linux-arm64-musl.tar.gz"
    else => ""
  }
}

proc remove_npm_pnpm(site: sync_locked.Site) -> Result[List[Path], Error] {
  let root = fp"{site.data}/pnpm-npm"
  if (root.is_symlink() ?? false) or !sync_locked.followed_dir(root) or !sync_locked.followed_dir(fp"{root}/lib/node_modules/pnpm") { return Ok([]) }
  if [name for name in children_named(root)? if name not in ["bin", "lib", "etc"]].len() > 0 {
    sync_locked.warn(site, f"Warning: leaving {root}; it holds files the npm install did not create")
    return Ok([])
  }
  root.remove()?
  sync_locked.ok(site, f"Removed the previous npm install at {root}")
  Ok([root])
}

proc code_sign(site: sync_locked.Site, search: Str, binary: Path) -> Result[Unit, Error] {
  return Ok() when site.platform != "darwin"
  let cleared = inherit(search, "xattr", ["xattr", "-d", "com.apple.quarantine", binary.display()])?
  let argv = ["codesign", "-fs", "-", binary.display()]
  let signed = inherit(search, "codesign", argv)?
  if signed != 0 { return Err(failed_command(argv, signed)) }
  Ok()
}

proc install_pnpm(site: sync_locked.Site) -> Result[sync_locked.Effect, Error] {
  let asset = pnpm_asset(site)
  if asset == "" {
    return Err(sync_locked.skip(site, "pnpm", f"no standalone pnpm binary for {site.platform}/{arch_of(site)}"))
  }
  let search = search_path(site)?
  let metadata = match env.get("USR_PNPM_RELEASE_METADATA") {
    Ok(supplied) => supplied
    Err(_) => {
      let feed = match sync_fetch.get("https://github.com/pnpm/pnpm/releases.atom", 16777216) {
        Ok(response) => response.body.utf8() ?? ""
        Err(failure) => { return unchecked(site, "pnpm", f"cannot fetch pnpm release metadata: {fetch_failure(failure)}") }
      }
      let found = sync_release.newest_stable(feed)?
      if found == "" { return unchecked(site, "pnpm", "cannot fetch pnpm release metadata: no stable release in the Atom feed") }
      match sync_fetch.get(f"https://api.github.com/repos/pnpm/pnpm/releases/tags/{found}", 16777216) {
        Ok(response) => response.body.utf8() ?? ""
        Err(failure) => { return unchecked(site, "pnpm", f"cannot fetch pnpm release metadata: {fetch_failure(failure)}") }
      }
    }
  }
  let release = if let found = release_of(metadata, asset, true)? { found } else {
    return unchecked(site, "pnpm", "invalid pnpm release metadata")
  }
  let tag = release.tag
  if !release.found { return unchecked(site, "pnpm", f"no {asset} in pnpm {tag}") }
  if release.algorithm != "sha256" or !regex.compile("^[0-9a-f]{64}$")?.matches(release.expected) {
    return unchecked(site, "pnpm", f"the latest pnpm release has no usable SHA-256 for {asset}")
  }
  let expected = release.expected
  let version = tag[1..]
  let record = f"{tag}:{expected}"
  let launcher = fp"{site.dest}/pnpm"
  let root = fp"{site.data}/pnpm-native"
  let releases = fp"{root}/releases"
  let release_dir = fp"{releases}/{tag}-{expected[0..12]}"
  let binary = fp"{release_dir}/pnpm"
  let link = fp"{root}/bin/pnpm"
  let state = fp"{site.state}/pnpm"
  if sync_locked.state_text(site, "pnpm") == record and link_is(launcher, link) and link_is(link, binary) and sync_locked.followed_file(binary) {
    let removed = remove_npm_pnpm(site)?
    sync_locked.current(site, f"pnpm is current ({version})")
    return Ok(sync_locked.Effect(claims: [sync_locked.owned("D", root), sync_locked.owned("F", launcher), sync_locked.owned("F", state)],
                                 removed: removed, changed: false))
  }
  if sync_locked.lexists(launcher) {
    let have = sync_locked.link_text(launcher)
    if !(launcher.is_symlink() ?? false) or have not in [link.display(), fp"{site.data}/pnpm-npm/bin/pnpm".display()] {
      return Err(sync_locked.skip(site, "pnpm", f"{launcher} already exists outside dl management"))
    }
  }
  if (root.is_symlink() ?? false) or ((root.exists() ?? false) and (!sync_locked.followed_dir(root) or !sync_locked.followed_file(state))) {
    return Err(sync_locked.skip(site, "pnpm", f"{root} already exists without dl install records"))
  }
  if (releases.is_symlink() ?? false) or ((releases.exists() ?? false) and !sync_locked.followed_dir(releases)) {
    return Err(sync_locked.skip(site, "pnpm", f"{releases} is not a directory"))
  }
  if sync_locked.lexists(release_dir) {
    return Err(sync_locked.skip(site, "pnpm", f"{release_dir} already exists; refusing to overwrite it"))
  }
  var claims = sync_locked.claim_dirs(site, site.data)?
  site.data.mkdir(parents: true)?
  let staged = make_stage(site.data, ".pnpm.")?
  defer { discard(staged) }
  let archive_path = fp"{staged}/archive"
  sync_locked.fetching(site, f"Downloading pnpm {version} ({asset}) ...")
  let url = f"https://github.com/pnpm/pnpm/releases/download/{tag}/{asset}"
  if !download(url, archive_path) {
    return Err(sync_locked.skip(site, "pnpm", f"{asset} download failed"))
  }
  if hash.sha256(archive_path)?.hex() != expected {
    return Err(sync_locked.skip(site, "pnpm", f"{asset} checksum mismatch"))
  }
  let unpacked = fp"{staged}/payload"
  match archive.extract(archive_path, unpacked, .Tar, compression: .Gzip, collision: .Replace, links: .Contained, special: .Refuse) {
    Ok(_) => {}
    Err(_) => { return Err(sync_locked.skip(site, "pnpm", f"{asset} could not be extracted")) }
  }
  normalize_modes(unpacked, true)?
  archive_path.remove()?
  let staged_binary = fp"{unpacked}/pnpm"
  if !sync_locked.followed_file(staged_binary) {
    return Err(sync_locked.skip(site, "pnpm", f"{asset} does not contain a pnpm binary"))
  }
  code_sign(site, search, staged_binary)?
  staged_binary.chmod(493)?
  let probe = capture(search, staged_binary, [staged_binary.display(), "--version"], {})?
  if probe.code != 0 or probe.out.trim() != version {
    return Err(sync_locked.skip(site, "pnpm", f"{asset} does not report version {version}"))
  }
  root.mkdir(parents: true)?
  releases.mkdir(parents: true)?
  unpacked.rename(to: release_dir)?
  claims = claims.push(sync_locked.owned("D", root))
  link.parent().mkdir(parents: true)?
  sync_locked.link_claimed(site, link, binary.display())?
  claims = claims.push(sync_locked.owned("F", link))
  sync_locked.link_claimed(site, launcher, link.display())?
  claims = claims.push(sync_locked.owned("F", launcher))
  claims = claims.push(sync_locked.write_state(site, "pnpm", record)?)
  let removed = remove_npm_pnpm(site)?
  let discarded = sync_locked.retain(releases, "^v[0-9]+\\.[0-9]+\\.[0-9]+-[0-9a-f]{12}$", [release_dir.basename()], 1) ?? []
  sync_locked.ok(site, f"Installed pnpm {version} ({tag})")
  Ok(sync_locked.Effect(claims: claims, removed: removed + discarded, changed: true))
}

type Member = {raw: Str, directory: Bool, file: Bool, size: Int}

proc skill_listing(bundle: Path) -> Result[List[Member], Error] {
  let entries = archive.list(bundle, .Tar, compression: .Gzip)?
  Ok([Member(raw: entry.path.display(), directory: entry.kind == .Directory, file: entry.kind == .File, size: entry.size ?? 0) for entry in entries |> collect()])
}

proc skills_valid(site: sync_locked.Site, bundle: Path, staged: Path) -> Result[Bool, Error] {
  var selected: List[Path] = []
  var targets: List[Path] = []
  var count = 0
  var total = 0
  let listing = match try { skill_listing(bundle)? } {
    Ok(entries) => entries
    Err(_) => { return Ok(false) }
  }
  for entry in listing {
    let raw = entry.raw
    let name = if raw.ends_with("/") { raw[0..raw.count_chars() - 1] } else { raw }
    let parts = name.split("/")
    if name.starts_with("/") or ".." in parts { return Ok(false) }
    if parts.len() < 3 or parts[0] != "package" or parts[1] not in ["skill-data", "skills"] { continue }
    if entry.directory { continue }
    let size = entry.size
    if !entry.file or parts.len() < 4 or size > 2097152 { return Ok(false) }
    count += 1
    total += size
    if count > 500 or total > 16777216 { return Ok(false) }
    selected = selected.push(Path(name))
    targets = targets.push(fp"{staged}/{name[8..]}")
  }
  if selected.len() > 0 {
    let scratch = fs.tempdir()?
    defer { scratch.close()? }
    let tree = fp"{scratch.host_path()?}/tree"
    match archive.extract(bundle, tree, .Tar, compression: .Gzip, members: selected, collision: .Replace, links: .Contained, special: .Refuse) {
      Ok(_) => {}
      Err(_) => { return Ok(false) }
    }
    var index = 0
    while index < selected.len() {
      let source = fp"{tree}/{selected[index]}"
      targets[index].parent().mkdir(parents: true)?
      targets[index].write(source.read_bytes()?)?
      index += 1
    }
  }
  Ok([name for name in SKILLS if sync_locked.followed_file(fp"{staged}/skill-data/{name}/SKILL.md")].len() == SKILLS.len())
}

proc skill_digest(text: Str, version: Str, url: Str) -> Result[Bytes?, Error] {
  let decoded = match json.decode(text) {
    Ok(value) => value
    Err(_) => { return Ok(null) }
  }
  let metadata = match decoded.require(Map[Any]) {
    Ok(found) => found
    Err(_) => { return Ok(null) }
  }
  let dist = match metadata.get("dist") {
    Ok(value) => match value.require(Map[Any]) {
      Ok(found) => found
      Err(_) => { return Ok(null) }
    }
    Err(_) => { return Ok(null) }
  }
  let integrity = match dist.get("integrity") {
    Ok(value) => value.require(Str) ?? ""
    Err(_) => { return Ok(null) }
  }
  let published = match metadata.get("version") {
    Ok(value) => value.require(Str) ?? ""
    Err(_) => { return Ok(null) }
  }
  let tarball = match dist.get("tarball") {
    Ok(value) => value.require(Str) ?? ""
    Err(_) => { return Ok(null) }
  }
  return Ok(null) when published != version or tarball != url
  return Ok(null) when !regex.compile("^sha512-[A-Za-z0-9+/]+={0,2}$")?.matches(integrity)
  let payload = integrity[7..]
  return Ok(null) when payload.count_chars() % 4 != 0
  let decoded_digest = match payload.base64_decode() {
    Ok(found) => found
    Err(_) => { return Ok(null) }
  }
  return Ok(null) when decoded_digest.len() != 64
  Ok(decoded_digest)
}

proc remove_npm_agent_browser(site: sync_locked.Site) -> Result[Unit, Error] {
  let root = fp"{site.data}/agent-browser"
  if (root.is_symlink() ?? false) or !sync_locked.followed_dir(root) or !sync_locked.followed_dir(fp"{root}/lib/node_modules") { return Ok() }
  if [name for name in children_named(root)? if name not in ["bin", "lib", "etc"]].len() > 0 {
    sync_locked.warn(site, f"Warning: leaving {root}; it holds files the npm install did not create")
    return Ok()
  }
  root.remove()?
  sync_locked.ok(site, f"Removed the previous npm install at {root}")
  Ok()
}

pure agent_browser_asset(site: sync_locked.Site) -> Str {
  match f"{site.platform}/{arch_of(site)}" {
    "darwin/aarch64" => "agent-browser-darwin-arm64"
    "linux/x86_64" => "agent-browser-linux-musl-x64"
    "linux/aarch64" => "agent-browser-linux-musl-arm64"
    else => ""
  }
}

proc skills_ready(current: Path) -> Bool {
  [name for name in SKILLS if sync_locked.followed_file(fp"{current}/skill-data/{name}/SKILL.md")].len() == SKILLS.len()
}

proc install_agent_browser(site: sync_locked.Site) -> Result[sync_locked.Effect, Error] {
  let asset = agent_browser_asset(site)
  if asset == "" {
    return Err(sync_locked.skip(site, "agent-browser", f"no upstream binary for {site.platform}/{arch_of(site)}"))
  }
  let search = search_path(site)?
  let launcher = fp"{site.dest}/agent-browser"
  let home = fp"{site.data}/agent-browser-native"
  let current = fp"{home}/current"
  let target = fp"{current}/bin/agent-browser"
  let state_file = fp"{site.state}/agent-browser"
  if sync_locked.lexists(launcher) {
    if !sync_locked.followed_file(state_file) {
      return Err(sync_locked.skip(site, "agent-browser", f"{launcher} already exists outside dl management"))
    }
    if launcher.is_symlink() ?? false {
      if sync_locked.link_text(launcher) not in [target.display(), fp"{site.data}/agent-browser/bin/agent-browser".display()] {
        return Err(sync_locked.skip(site, "agent-browser", f"{launcher} is not a recognized managed link"))
      }
    } else if !sync_locked.followed_file(launcher) {
      return Err(sync_locked.skip(site, "agent-browser", f"{launcher} is not a managed file"))
    }
  }
  if (home.is_symlink() ?? false) or ((home.exists() ?? false) and (!sync_locked.followed_dir(home) or !sync_locked.followed_file(state_file))) {
    return Err(sync_locked.skip(site, "agent-browser", f"{home} already exists outside dl management"))
  }
  if (current.exists() ?? false) and !(current.is_symlink() ?? false) {
    return Err(sync_locked.skip(site, "agent-browser", f"{current} is not a managed link"))
  }
  let missing = f"no {asset} in the latest release"
  var found_release: Release? = null
  for tag in sync_release.release_tags("https://github.com/vercel-labs/agent-browser/releases.atom", "v", "")? {
    if let found = release_of(sync_release.fetch_text(f"https://api.github.com/repos/vercel-labs/agent-browser/releases/tags/{tag}"), asset, false)? {
      found_release = found
      break
    }
  }
  let release = if let found = found_release { found } else {
    return unchecked(site, "agent-browser", missing)
  }
  if !release.found { return unchecked(site, "agent-browser", missing) }
  let tag = release.tag
  let expected = release.expected
  let usable = release.algorithm == "sha256" and regex.compile("^[0-9a-f]{64}$")?.matches(expected)
  if usable and release.tag_type != "" {
    return Err(NodeError.Crash(f"TypeError: expected string or bytes-like object, got '{release.tag_type}'"))
  }
  if !usable or !regex.compile("^v[0-9]+\\.[0-9]+\\.[0-9]+$")?.matches(tag) {
    return unchecked(site, "agent-browser", f"the latest release has no usable SHA-256 for {asset}")
  }
  if !sync_release.version_at_least(tag[1..], "0.43.0") {
    return unchecked(site, "agent-browser", f"latest release {tag} is older than the required v0.43.0")
  }
  let record = f"{tag}:{expected}"
  let releases = fp"{home}/releases"
  let release_dir = fp"{releases}/{tag}-{expected[0..12]}"
  if sync_locked.state_text(site, "agent-browser") == record and link_is(launcher, target) and link_is(current, release_dir)
     and sync_locked.followed_file(fp"{current}/bin/agent-browser") and skills_ready(current) {
    remove_npm_agent_browser(site)?
    sync_locked.current(site, f"agent-browser is current ({tag}, with skills)")
    return Ok(sync_locked.Effect(claims: [sync_locked.owned("F", launcher), sync_locked.owned("F", current), sync_locked.owned("F", state_file),
                                          sync_locked.owned("D", release_dir)], removed: [], changed: false))
  }
  if (releases.is_symlink() ?? false) or ((releases.exists() ?? false) and !sync_locked.followed_dir(releases)) {
    return Err(sync_locked.skip(site, "agent-browser", f"{releases} is not a directory"))
  }
  if sync_locked.lexists(release_dir) {
    return Err(sync_locked.skip(site, "agent-browser", f"{release_dir} already exists; refusing to overwrite it"))
  }
  var claims = sync_locked.claim_dirs(site, releases)?
  releases.mkdir(parents: true)?
  let staged = make_stage(releases, ".agent-browser.")?
  defer { discard(staged) }
  let binary = fp"{staged}/bin/agent-browser"
  binary.parent().mkdir(parents: true)?
  sync_locked.fetching(site, f"Downloading agent-browser {tag} ({asset}) ...")
  let url = f"https://github.com/vercel-labs/agent-browser/releases/download/{tag}/{asset}"
  if !download(url, binary) {
    return Err(sync_locked.skip(site, "agent-browser", f"{asset} download failed"))
  }
  if hash.sha256(binary)?.hex() != expected {
    return Err(sync_locked.skip(site, "agent-browser", f"{asset} checksum mismatch"))
  }
  binary.chmod(493)?
  let reported = capture(search, binary, [binary.display(), "--version"], {})?
  if reported.code != 0 or reported.out.trim() != f"agent-browser {tag[1..]}" {
    return Err(sync_locked.skip(site, "agent-browser", f"{asset} does not report version {tag[1..]}"))
  }
  let npm_version = tag[1..]
  let npm_url = f"https://registry.npmjs.org/agent-browser/-/agent-browser-{npm_version}.tgz"
  let expected_skills = if let found = skill_digest(sync_release.fetch_text(f"https://registry.npmjs.org/agent-browser/{npm_version}"), npm_version, npm_url)? {
    found
  } else {
    return Err(sync_locked.skip(site, "agent-browser", f"no trustworthy skill bundle for {tag}"))
  }
  let bundle = fp"{staged}/.skills.tgz"
  if !download(npm_url, bundle) {
    return Err(sync_locked.skip(site, "agent-browser", f"{tag} skill bundle download failed"))
  }
  if hash.sha512(bundle)?.base64() != expected_skills.base64() {
    return Err(sync_locked.skip(site, "agent-browser", f"{tag} skill bundle checksum mismatch"))
  }
  if !skills_valid(site, bundle, staged)? {
    return Err(sync_locked.skip(site, "agent-browser", f"{tag} skill bundle is invalid"))
  }
  bundle.remove()?
  for name in SKILLS {
    let loaded = capture(search, binary, [binary.display(), "skills", "get", name], {AGENT_BROWSER_SKILLS_DIR: fp"{staged}/skill-data".display()})?
    if loaded.code != 0 or f"name: {name}" not in loaded.out {
      return Err(sync_locked.skip(site, "agent-browser", f"{tag} does not load {name} from its bundle"))
    }
  }
  code_sign(site, search, binary)?
  staged.rename(to: release_dir)?
  claims = claims.push(sync_locked.owned("D", release_dir))
  if !switch_symlink(site, release_dir, current) {
    return Err(sync_locked.skip(site, "agent-browser", f"could not switch {current}"))
  }
  claims = claims.push(sync_locked.owned("F", current))
  sync_locked.link_claimed(site, launcher, target.display())?
  claims = claims.push(sync_locked.owned("F", launcher))
  claims = claims.push(sync_locked.write_state(site, "agent-browser", record)?)
  remove_npm_agent_browser(site)?
  let discarded = sync_locked.retain(releases, "^v[0-9]+\\.[0-9]+\\.[0-9]+-[0-9a-f]{12}$", [release_dir.basename()], 1) ?? []
  sync_locked.ok(site, f"Installed agent-browser {tag} with verified skills")
  Ok(sync_locked.Effect(claims: claims, removed: discarded, changed: true))
}

proc replace_file(temporary: Path, target_file: Path, text: Str, mode: Int) -> Result[Unit, Error] {
  temporary.write(text)?
  temporary.chmod(mode)?
  temporary.rename(to: target_file, overwrite: true)
}

proc repair_dsh_tui_patch(site: sync_locked.Site, root: Path) -> Result[Bool, Error] {
  let target_file = fp"{root}/lib/node_modules/@deepseek-harness-tui/dsh-tui/cordis.patch.yml"
  if !sync_locked.followed_file(target_file) or (target_file.is_symlink() ?? false) {
    return Err(sync_locked.skip(site, "dsh", "dsh-tui patch is missing or is a symlink"))
  }
  let stat = fs.stat(target_file, follow_symlinks: false)?
  let contents = match target_file.read_text() {
    Ok(found) => found
    Err(_) => { return Err(sync_locked.skip(site, "dsh", "cannot repair the dsh-tui compatibility patch")) }
  }
  return Ok(false) when "tool-ralph" not in contents
  let stale_row = "- id: tool-ralph\n  disabled: true\n"
  let pieces = contents.split(stale_row)
  if pieces.len() != 2 { return Err(sync_locked.skip(site, "dsh", "cannot repair the dsh-tui compatibility patch")) }
  let temporary = fp"{target_file.parent()}/.{target_file.basename()}.{process.current_pid()?}.tmp"
  defer { discard(temporary) }
  match replace_file(temporary, target_file, pieces[0] + pieces[1], stat.mode.bit_and(511)) {
    Ok(_) => {}
    Err(_) => { return Err(sync_locked.skip(site, "dsh", "cannot repair the dsh-tui compatibility patch")) }
  }
  sync_locked.ok(site, "Removed dsh-tui's stale tool-ralph patch row")
  Ok(true)
}

proc remove_legacy_dsh(site: sync_locked.Site, search: Str) -> Result[Unit, Error] {
  let package = fp"{site.home}/.local/lib/node_modules/@deepseek-ai/dsh"
  let legacy_bin = fp"{site.home}/.local/bin/dsh"
  return Ok() when !sync_locked.followed_dir(package)
  let keeping = f"Keeping existing dsh launcher at {legacy_bin}; leaving the previous npm package installed"
  if legacy_bin.is_symlink() ?? false {
    if sync_locked.link_text(legacy_bin) not in ["../lib/node_modules/@deepseek-ai/dsh/lib/bin.js", fp"{package}/lib/bin.js".display()] {
      sync_locked.current(site, keeping)
      return Ok()
    }
  } else if legacy_bin.exists() ?? false {
    sync_locked.current(site, keeping)
    return Ok()
  }
  let code = inherit(search, "npm", ["npm", "uninstall", "--global", "--prefix", fp"{site.home}/.local".display(), "@deepseek-ai/dsh"])?
  if code != 0 { return Err(sync_locked.skip(site, "dsh", "could not remove the previous global dsh installation")) }
  Ok()
}

proc install_dsh(site: sync_locked.Site, root: Path) -> Result[sync_locked.Effect, Error] {
  if !sync_links.read_switches(root)?.get("deepseek")? {
    return Err(sync_locked.skip(site, "dsh", "deepseek is disabled in harnesses.json"))
  }
  let search = search_path(site)?
  if which(search, "npm") == null { return unchecked(site, "dsh", "npm is required") }
  if !node_meets_minimum(search)? { return unchecked(site, "dsh", f"Node.js {DSH_NODE_MINIMUM} or newer is required") }
  let node = named(search, "node", ["node", "-p", "process.versions.node"], {})?
  if node.code != 0 or !sync_release.version_at_least(node.out.trim(), DSH_NODE_MINIMUM) { return unchecked(site, "dsh", f"Node.js {DSH_NODE_MINIMUM} or newer is required") }
  let version = DSH_VERSION
  let tui_version = DSH_TUI_VERSION
  if npm_view(search, f"@deepseek-ai/dsh@{version}")? != version { return unchecked(site, "dsh", "no npm release found") }
  if npm_view(search, f"@deepseek-harness-tui/dsh-tui@{tui_version}")? != tui_version { return unchecked(site, "dsh", "no dsh-tui release found") }
  if which(search, "pnpm") == null { return Err(sync_locked.skip(site, "dsh", "pnpm is required by dsh-tui")) }
  let dsh_root = fp"{site.data}/dsh"
  let state = fp"{site.state}/dsh"
  let tui_state = fp"{site.state}/dsh-tui"
  if sync_locked.lexists(dsh_root) and ((dsh_root.is_symlink() ?? false) or !sync_locked.followed_dir(dsh_root) or !sync_locked.followed_file(state) or !sync_locked.followed_file(tui_state)) {
    return Err(sync_locked.skip(site, "dsh", f"{dsh_root} already exists without dl install records"))
  }
  if sync_locked.state_text(site, "dsh") == version and sync_locked.state_text(site, "dsh-tui") == tui_version
     and sync_inventory.runnable(fp"{dsh_root}/bin/dsh") and sync_inventory.runnable(fp"{dsh_root}/bin/dsh-tui") {
    let repaired = repair_dsh_tui_patch(site, dsh_root)?
    remove_legacy_dsh(site, search)?
    sync_locked.current(site, f"dsh and dsh-tui are current ({version}, {tui_version})")
    return Ok(sync_locked.Effect(claims: [sync_locked.owned("D", dsh_root), sync_locked.owned("F", state), sync_locked.owned("F", tui_state)],
                                 removed: [], changed: repaired))
  }
  var claims = sync_locked.claim_dirs(site, dsh_root.parent())?
  dsh_root.parent().mkdir(parents: true)?
  let stage = make_stage(dsh_root.parent(), "dsh.")?
  let payload = fp"{stage}/payload"
  let previous = fp"{stage}/previous"
  var keep_previous = false
  defer {
    if !keep_previous { discard(stage) }
  }
  sync_locked.fetching(site, f"Installing dsh ({version}) and dsh-tui ({tui_version}) ...")
  let code = inherit(search, "npm", ["npm", "install", "--global", "--prefix", payload.display(), f"@deepseek-ai/dsh@{version}",
                                     f"@deepseek-harness-tui/dsh-tui@{tui_version}"])?
  if code != 0 { return Err(sync_locked.skip(site, "dsh", "npm install failed")) }
  if !sync_inventory.runnable(fp"{payload}/bin/dsh") or !sync_inventory.runnable(fp"{payload}/bin/dsh-tui") {
    return Err(sync_locked.skip(site, "dsh", "npm packages did not install the dsh and dsh-tui commands"))
  }
  let _ = repair_dsh_tui_patch(site, payload)?
  # npm must finish before touching the active installation. Keep the previous
  # prefix recoverable if activation or subsequent record writes fail.
  if sync_locked.lexists(dsh_root) {
    if (dsh_root.is_symlink() ?? false) or !sync_locked.followed_dir(dsh_root) or !sync_locked.followed_file(state) or !sync_locked.followed_file(tui_state) {
      return Err(sync_locked.skip(site, "dsh", f"{dsh_root} appeared during install"))
    }
    dsh_root.rename(to: previous)?
    keep_previous = true
  }
  match payload.rename(to: dsh_root) {
    Ok(_) => {}
    Err(failure) => {
      if keep_previous {
        match previous.rename(to: dsh_root) {
          Ok(_) => { keep_previous = false }
          Err(_) => { sync_locked.warn(site, f"Previous dsh installation retained at {previous}") }
        }
      }
      return Err(failure)
    }
  }
  claims = claims.push(sync_locked.owned("D", dsh_root))
  remove_legacy_dsh(site, search)?
  claims = claims.push(sync_locked.write_state(site, "dsh", version)?)
  claims = claims.push(sync_locked.write_state(site, "dsh-tui", tui_version)?)
  keep_previous = false
  sync_locked.ok(site, f"Installed dsh and dsh-tui under {dsh_root}")
  Ok(sync_locked.Effect(claims: claims, removed: [], changed: true))
}

## Install one tool this module owns; the caller merges the effect's claims under the writer lease when it changed.
export proc install(site: sync_locked.Site, root: Path, tool: Str) -> Result[sync_locked.Effect, Error] {
  match tool {
    "nodejs" => install_nodejs(site)
    "pnpm" => install_pnpm(site)
    "cf" => npm_tool(site, "cf", fp"{site.data}/cf", "cf", "cf", ["--ignore-scripts"], "Installing Cloudflare cf ...",
                     "could not resolve the latest cf version")
    "agent-browser" => install_agent_browser(site)
    "dsh" => install_dsh(site, root)
    else => Err(sync_locked.skip(site, tool, "not a node tool"))
  }
}
