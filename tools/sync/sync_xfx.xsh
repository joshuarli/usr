##! Read the pinned XFX release, install it into the managed cache with a launcher and
##! receipt, observe it read-only, and retire only its owned artifacts.
##!
##! The pin is tools/sync/xfx.pin.json: repository laputa-systems/xfx, a release-<40 hex
##! commit> prerelease tag, and one xfx-<target>.tar.xz archive per target with its size and
##! SHA-256. Opt-in only: reachable solely through an explicit `sh sync tools xfx` while the
##! xfx switch is on; never a default tool.

use check_graph
use sync_locked
use sync_ownership
use tool_install

const REPOSITORY = "laputa-systems/xfx"
## The version the pinned XFX launcher must print for `xfx --version`.
export const VERSION = "0.0.21"
const TARGETS = ["darwin-arm64", "linux-arm64", "linux-x64"]
const PAYLOAD_NAMES = ["bin", "modules", "src", "xfx", "xsht-config.ini"]
# Optional top-level trees a release may ship beside the payload: the packaged XD module (xd/) and its XD delegation adapter (integrations/).
const ALLOWED_PAYLOAD_NAMES = ["bin", "integrations", "modules", "src", "xd", "xfx", "xsht-config.ini"]

## One pinned release archive.
export type Asset = {name: Str, size: Int, sha256: Str}
## A well-formed XFX release pin.
export type Pin = {schema: Int, repository: Str, tag: Str, assets: Map[Asset]}
## A pin, no pin, or why the pin cannot be trusted.
export type PinRead = {pin: Pin?, problem: Str}
type VersionRead = {version: Str, problem: Str}

## The pin location sync reads.
export proc pin_path(root: Path) -> Result[Path, Error] {
  let custom = env.get_or("XFX_PIN", "")?
  Ok(if custom == "" { fp"{root}/tools/sync/xfx.pin.json" } else { Path(custom) })
}

proc problem(value: Any) -> Result[Str, Error] {
  let object = match value.require(Map[Any]) {
    Ok(found) => found
    Err(_) => { return Ok("the pin needs exactly schema, repository, tag and assets") }
  }
  return Ok("the pin needs exactly schema, repository, tag and assets") when object.keys().to_set() != ["assets", "repository", "schema", "tag"].to_set()
  return Ok("unsupported schema") when (object.get("schema")?.require(Int) ?? 0) != 1
  return Ok(f"repository must be {REPOSITORY}") when (object.get("repository")?.require(Str) ?? "") != REPOSITORY
  let tag = object.get("tag")?.require(Str) ?? ""
  return Ok("tag must be a release-<40 hex commit> prerelease") when !regex.compile("^release-[0-9a-f]{40}$")?.matches(tag)
  let assets = match object.get("assets")?.require(Map[Any]) {
    Ok(found) => found
    Err(_) => { return Ok("assets must be a non-empty object") }
  }
  return Ok("assets must be a non-empty object") when assets.len() == 0
  return Ok("assets must pin exactly darwin-arm64, linux-arm64 and linux-x64") when assets.keys().to_set() != TARGETS.to_set()
  let digest = regex.compile("^[0-9a-f]{64}$")?
  for pair in assets {
    let target = pair.key
    let asset = match pair.value.require(Map[Any]) {
      Ok(found) => found
      Err(_) => { return Ok(f"{target}: each asset needs exactly a name, size and sha256") }
    }
    return Ok(f"{target}: each asset needs exactly a name, size and sha256") when asset.keys().to_set() != ["name", "sha256", "size"].to_set()
    let name = f"xfx-{target}.tar.xz"
    return Ok(f"{target}: name must be {name}") when (asset.get("name")?.require(Str) ?? "") != name
    return Ok(f"{target}: size must be a positive integer") when (asset.get("size")?.require(Int) ?? 0) <= 0
    return Ok(f"{target}: sha256 must be 64 lowercase hex digits") when !digest.matches(asset.get("sha256")?.require(Str) ?? "")
  }
  Ok("")
}

## Read the pin; a missing file means no release is pinned.
export proc read_pin(location: Path) -> Result[PinRead, Error] {
  let text = match location.read_text() {
    Ok(found) => found
    Err(failure) => {
      return Ok(PinRead(pin: null, problem: "")) when failure.errno == 2
      return Ok(PinRead(pin: null, problem: f"cannot read {location}: {failure.message}"))
    }
  }
  let value = match json.decode(text) {
    Ok(found) => found
    Err(failure) => { return Ok(PinRead(pin: null, problem: f"{location} is not JSON: {failure.message}")) }
  }
  let found = problem(value)?
  return Ok(PinRead(pin: null, problem: f"{location}: {found}")) when found != ""
  Ok(PinRead(pin: value.require(Pin)?, problem: ""))
}

pure target_of(triple: Str) -> Str {
  match triple {
    "aarch64-apple-darwin" => "darwin-arm64"
    "aarch64-unknown-linux-musl" => "linux-arm64"
    "x86_64-unknown-linux-musl" => "linux-x64"
    else => ""
  }
}

proc asset_for(site: sync_locked.Site, pin: Pin) -> Asset? {
  let target = target_of(site.triple)
  if target == "" { return null }
  match pin.assets.get(target) {
    Ok(found) => found
    Err(_) => null
  }
}

pure payload(site: sync_locked.Site, record: Str) -> Path {
  fp"{site.cache}/xfx/{record}"
}

pure shell_quote(text: Str) -> Str {
  "'" + text.replace("'", with: "'\"'\"'") + "'"
}

pure launcher_text(directory: Path) -> Str {
  f"#!/bin/sh\nexec {shell_quote(f"{directory}/xfx")} \"$@\"\n"
}

proc launcher_target(site: sync_locked.Site, launcher: Path) -> Str {
  if launcher.is_symlink() ?? false { return "" }
  let text = launcher.read_text() ?? ""
  let lines = text.split("\n")
  if lines.len() != 3 or lines[0] != "#!/bin/sh" or lines[2] != "" { return "" }
  let line = lines[1]
  let prefix = "exec '"
  let suffix = "' \"$@\""
  if !line.starts_with(prefix) or !line.ends_with(suffix) or line.byte_len() <= prefix.byte_len() + suffix.byte_len() { return "" }
  let quoted = line.byte_slice(prefix.byte_len(), length: line.byte_len() - prefix.byte_len() - suffix.byte_len())
  let program = quoted.replace("'\"'\"'", with: "'")
  if !program.ends_with("/xfx") or program.replace("'", with: "'\"'\"'") != quoted { return "" }
  let directory = program.byte_slice(0, length: program.byte_len() - 4)
  let prefix_dir = f"{site.cache}/xfx/"
  if !directory.starts_with(prefix_dir) { return "" }
  let record = directory[prefix_dir.byte_len()..directory.byte_len()]
  if !regex.compile("^[0-9a-f]{64}$")?.matches(record) { return "" }
  if text != launcher_text(Path(directory)) { return "" }
  directory
}

proc owns_launcher(site: sync_locked.Site, launcher: Path) -> Bool {
  launcher_target(site, launcher) != ""
}

proc inspect_version(site: sync_locked.Site, program: Path) -> Result[VersionRead, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let out = fp"{scratch.host_path()?}/stdout"
  let status = match process.run(process.command_argv(program.display(), [program.display(), "--version"],
                                                      env: {PATH: "/usr/bin:/bin:/usr/sbin:/sbin", HOME: site.home.display()},
                                                      stdin: p"/dev/null", stdout: out, stderr: p"/dev/null", timeout: 10s)) {
    Ok(found) => found
    Err(failure) => { return Ok(VersionRead(version: "", problem: f"cannot run {program}: {failure.message}")) }
  }
  if !status.exited_with(0) {
    let code = if status.signaled() { 0 - status.signal_number()? } else { status.exit_code()? }
    return Ok(VersionRead(version: "", problem: f"{program} --version exited {code}"))
  }
  let printed = out.read_text()?
  if regex.compile("^[0-9]+\\.[0-9]+\\.[0-9]+\n$")?.matches(printed) {
    return Ok(VersionRead(version: printed.trim(), problem: ""))
  }
  let shown = if printed.count_chars() > 60 { printed[0..60] } else { printed }
  let encoded = json.encode(shown)?
  Ok(VersionRead(version: "", problem: f"{program} --version printed {encoded}"))
}

proc regular(location: Path) -> Bool {
  match fs.stat(location, follow_symlinks: false) {
    Ok(stat) => stat.kind == "file"
    Err(_) => false
  }
}

proc payload_valid(site: sync_locked.Site, record: Str) -> Bool {
  let directory = payload(site, record)
  if (directory.is_symlink() ?? false) or !sync_locked.followed_dir(directory) { return false }
  let names = [entry.name for entry in fs.children(directory)? |> collect()] |> sort
  if [name for name in names if name not in ALLOWED_PAYLOAD_NAMES] != [] { return false }
  for name in PAYLOAD_NAMES { if name not in names { return false } }
  for name in ["bin", "modules", "src"] {
    let child = fp"{directory}/{name}"
    if (child.is_symlink() ?? false) or !sync_locked.followed_dir(child) { return false }
  }
  for name in ["xfx", "bin/xsh", "xsht-config.ini", "src/main.xsh"] {
    if !regular(fp"{directory}/{name}") { return false }
  }
  true
}

## Observe XFX without network access; an installed launcher that cannot run is never current.
export proc observe(site: sync_locked.Site, root: Path) -> Result[sync_locked.Observation, Error] {
  let launcher = fp"{site.dest}/xfx"
  let read = read_pin(pin_path(root)?)?
  let present = sync_locked.lexists(launcher)
  var version = ""
  if present {
    if !owns_launcher(site, launcher) {
      return Ok(sync_locked.Observation(state: "missing", detail: f"{launcher} is not a sync-managed xfx launcher", record: "", bindir: null))
    }
    let running = inspect_version(site, launcher)?
    if running.problem != "" {
      return Ok(sync_locked.Observation(state: "missing", detail: f"installed xfx cannot run ({running.problem}); run sh sync tools xfx to repair it",
                                        record: "", bindir: null))
    }
    version = running.version
  }
  let kept = if present { "usable" } else { "missing" }
  if read.problem != "" {
    return Ok(sync_locked.Observation(state: kept, detail: f"invalid xfx pin: {read.problem}", record: "", bindir: null))
  }
  let pin = if let found = read.pin { found } else {
    if present or sync_locked.state_text(site, "xfx") != "" {
      return Ok(sync_locked.Observation(state: kept, detail: "an xfx release is installed but none is pinned; sh sync tools xfx removes it",
                                        record: "", bindir: null))
    }
    return Ok(sync_locked.Observation(state: "current", detail: "no xfx release is pinned", record: "", bindir: null))
  }
  let asset = if let found = asset_for(site, pin) { found } else {
    return Ok(sync_locked.Observation(state: kept, detail: f"the xfx pin has no asset for {site.triple}", record: "", bindir: null))
  }
  let record = asset.sha256
  let directory = payload(site, record)
  let short = record[0..12]
  if sync_locked.state_text(site, "xfx") == record and payload_valid(site, record) and launcher_target(site, launcher) == directory.display() and version == VERSION {
    return Ok(sync_locked.Observation(state: "current", detail: f"xfx {VERSION} is current", record: record, bindir: directory))
  }
  let detail = if version == "" { "missing xfx" } else { f"keeps the installed xfx {version}; the pinned {short} is not selected yet" }
  Ok(sync_locked.Observation(state: kept, detail: detail, record: record, bindir: null))
}

## The local read-only probe for plan, doctor and tools.
export proc probe(site: sync_locked.Site, root: Path) -> Result[check_graph.Probe, Error] {
  let launcher = fp"{site.dest}/xfx"
  if sync_locked.lexists(launcher) and !owns_launcher(site, launcher) {
    return Ok(check_graph.Probe(current: false, detail: f"{launcher} is not a sync-managed xfx launcher; refusing to replace", conflict: true))
  }
  let observed = observe(site, root)?
  Ok(check_graph.Probe(current: observed.state == "current", detail: observed.detail, conflict: false))
}

proc refused(reason: Str) -> Error {
  sync_locked.InstallError.Skip(reason)
}

proc download(pin: Pin, asset: Asset, fetch: tool_install.Fetch, dest: Path) -> Result[Unit, Error] {
  let url = f"https://github.com/{REPOSITORY}/releases/download/{pin.tag}/{asset.name}"
  let reason = match fetch(url, asset.size, dest) {
    Ok(_) => {
      let size = fs.stat(dest)?.size
      let digest = hash.sha256(dest)?.hex()
      if size > asset.size {
        f"{asset.name}: {url} served more than the pinned {asset.size} bytes"
      } else if size != asset.size {
        f"{asset.name}: {url} served {size} bytes, pinned {asset.size}"
      } else if digest != asset.sha256 {
        f"{asset.name}: {url} served sha256 {digest}, pinned {asset.sha256}"
      } else {
        return Ok()
      }
    }
    Err(failure) => f"{asset.name}: {url}: {failure.message}"
  }
  Err(refused(f"download failed: {asset.name}: no URL served the pinned bytes: {reason}"))
}

proc stage(site: sync_locked.Site, pin: Pin, asset: Asset, fetch: tool_install.Fetch) -> Result[Path, Error] {
  let cache = fp"{site.cache}/xfx"
  cache.mkdir(parents: true)?
  let temporary = fs.tempdir_in(cache)?
  defer { temporary.close()? }
  let staging = temporary.host_path()?
  let archive_path = fp"{staging}/{asset.name}"
  sync_locked.fetching(site, f"Downloading {asset.name} ({pin.tag}) ...")
  download(pin, asset, fetch, archive_path)?
  let names = match archive.list(archive_path, .Tar, compression: .Xz) {
    Ok(entries) => [entry.path.display() for entry in entries |> collect()] |> sort
    Err(_) => { return Err(refused(f"{asset.name} is not a readable xz tar archive")) }
  }
  for name in names {
    let parts = name.split("/")
    if name.starts_with("/") or ".." in parts or parts[0] not in ALLOWED_PAYLOAD_NAMES {
      return Err(refused(f"{asset.name} contains an unexpected entry {name}"))
    }
  }
  for required in ["bin/xsh", "xfx", "xsht-config.ini", "src/main.xsh"] {
    if required not in names {
      return Err(refused(f"{asset.name} is not an XFX archive: missing {required}"))
    }
  }
  if [name for name in names if name.starts_with("modules/")].len() == 0 {
    return Err(refused(f"{asset.name} is not an XFX archive: missing modules"))
  }
  let tree = fp"{staging}/tree"
  tree.mkdir()?
  match archive.extract(archive_path, tree, .Tar, compression: .Xz, collision: .Replace, links: .Refuse, special: .Refuse) {
    Ok(_) => {}
    Err(_) => { return Err(refused(f"{asset.name} could not be extracted")) }
  }
  var found_top: List[Str] = []
  var source_files = 0
  var module_files = 0
  for entry in fs.walk(tree, gitignore: false, hidden: true, stat: true)? {
    let relative = f"{entry.path.relative_to(tree)}"
    if relative == "." { continue }
    if entry.kind != "file" and entry.kind != "dir" {
      return Err(refused(f"{asset.name} contains a {entry.kind}: {relative}"))
    }
    let parts = relative.split("/")
    if parts[0] not in found_top { found_top = found_top.push(parts[0]) }
    if entry.kind == "file" {
      if parts[0] == "src" { source_files += 1 }
      if parts[0] == "modules" { module_files += 1 }
    }
  }
  if [name for name in found_top if name not in ALLOWED_PAYLOAD_NAMES] != [] or [name for name in PAYLOAD_NAMES if name not in found_top] != [] {
    return Err(refused(f"{asset.name} must hold bin, modules, src, xfx and xsht-config.ini at its root, with only xd and integrations beside them"))
  }
  if "xd" in found_top and "xd/xd.xsh" not in names {
    return Err(refused(f"{asset.name} ships xd without xd/xd.xsh"))
  }
  for file in ["xfx", "bin/xsh", "xsht-config.ini", "src/main.xsh"] {
    if !regular(fp"{tree}/{file}") {
      return Err(refused(f"{asset.name} does not hold a regular file {file}"))
    }
  }
  if source_files == 0 or module_files == 0 {
    return Err(refused(f"{asset.name} holds no src or modules files"))
  }
  fp"{tree}/bin/xsh".chmod(493)?
  fp"{tree}/xfx".chmod(493)?
  let smoke = inspect_version(site, fp"{tree}/xfx")?
  if smoke.problem != "" {
    return Err(refused(f"the XFX launcher does not run: {smoke.problem}"))
  }
  if smoke.version != VERSION {
    return Err(refused(f"the XFX launcher printed {smoke.version}, pinned {VERSION}"))
  }
  let final = payload(site, asset.sha256)
  if sync_locked.lexists(final) {
    if !payload_valid(site, asset.sha256) {
      return Err(refused(f"{final} exists but is not an XFX payload; remove it by hand"))
    }
    final.remove()?
  }
  tree.rename(to: final, overwrite: false)?
  Ok(final)
}

proc retirable(location: Path) -> Result[Bool, Error] {
  if (location.is_symlink() ?? false) or !sync_locked.followed_dir(location) { return Ok(false) }
  let names = [entry.name for entry in fs.children(location)? |> collect()] |> sort
  if [name for name in names if name not in ALLOWED_PAYLOAD_NAMES] != [] { return Ok(false) }
  for name in PAYLOAD_NAMES { if name not in names { return Ok(false) } }
  for name in ["bin", "modules", "src"] {
    match fs.stat(fp"{location}/{name}", follow_symlinks: false) {
      Ok(stat) => if stat.kind != "dir" { return Ok(false) }
      Err(_) => return Ok(false)
    }
  }
  for name in ["xfx", "xsht-config.ini", "bin/xsh", "src/main.xsh"] {
    if !regular(fp"{location}/{name}") { return Ok(false) }
  }
  Ok(true)
}

proc retire_payload(location: Path, proofs: Map[sync_ownership.Claim], active: Path) -> Result[Bool, Error] {
  return Ok(false) when !retirable(location)?
  let claimed = match proofs.get(location.display()) {
    Ok(found) => found
    Err(_) => null
  }
  if let proof = claimed {
    let identity = sync_ownership.fingerprint(location, "D")?
    return Ok(false) when proof.kind != "D" or identity != proof.fingerprint
  } else if location != active {
    return Ok(false)
  }
  location.remove()?
  Ok(true)
}

proc retire_payloads(site: sync_locked.Site, ownership: Path, cache: Path, active: Path) -> Result[List[Path], Error] {
  let proofs = match sync_ownership.load(ownership) {
    Ok(found) => found
    Err(failure) => {
      sync_locked.warn(site, f"Warning: keeping xfx cache; cannot read ownership: {failure.message}")
      return Ok([])
    }
  }
  let digest = regex.compile("^[0-9a-f]{64}$")?
  var removed: List[Path] = []
  for entry in fs.children(cache, ordered: true)? {
    let location = entry.path
    if !digest.matches(entry.name) or (location.is_symlink() ?? false) or !sync_locked.followed_dir(location) { continue }
    match retire_payload(location, proofs, active) {
      Ok(true) => { removed = removed.push(location) }
      Ok(false) => {}
      Err(failure) => { sync_locked.warn(site, f"Warning: cannot retire {location}: {failure.message}") }
    }
  }
  if (fs.children(cache)? |> collect()).len() == 0 { cache.remove_dir()? }
  Ok(removed)
}

proc retire(site: sync_locked.Site, ownership: Path) -> Result[sync_locked.Effect, Error] {
  let launcher = fp"{site.dest}/xfx"
  let state = fp"{site.state}/xfx"
  let cache = fp"{site.cache}/xfx"
  var removed: List[Path] = []
  var active = payload(site, "")
  if sync_locked.lexists(launcher) {
    let target = launcher_target(site, launcher)
    return Ok(sync_locked.UNCHANGED) when target == ""
    launcher.remove()?
    removed = removed.push(launcher)
    sync_locked.ok(site, f"Removed {launcher}")
    active = Path(target)
  } else {
    let record = sync_locked.state_text(site, "xfx")
    if record != "" { active = payload(site, record) }
  }
  if sync_locked.lexists(state) {
    let owned = match sync_ownership.owns(ownership, "F", state) {
      Ok(found) => found
      Err(failure) => {
        sync_locked.warn(site, f"Warning: keeping the xfx record {state}; cannot read ownership: {failure.message}")
        false
      }
    }
    if owned {
      state.remove()?
      removed = removed.push(state)
      sync_locked.ok(site, f"Removed the xfx record {state}")
    } else if !regular(state) {
      sync_locked.warn(site, f"Warning: keeping {state}; it is not a regular file")
    } else {
      sync_locked.warn(site, f"Warning: keeping {state}; it is not a sync-managed record")
    }
  }
  for stale in [launcher, state] {
    if !sync_locked.lexists(stale) and (sync_ownership.recorded(ownership, "F", stale) ?? false) {
      removed = removed.push(stale)
    }
  }
  if sync_locked.followed_dir(cache) and !(cache.is_symlink() ?? false) {
    removed = removed + retire_payloads(site, ownership, cache, active)?
  }
  return Ok(sync_locked.UNCHANGED) when removed.len() == 0
  Ok(sync_locked.Effect(claims: [], removed: removed, changed: true))
}

## Install, keep or retire the pinned XFX release; the caller merges the effect's claims when it changed.
export proc install(site: sync_locked.Site, root: Path, ownership: Path, fetch: tool_install.Fetch) -> Result[sync_locked.Effect, Error] {
  site.dest.mkdir(parents: true)?
  site.state.mkdir(parents: true)?
  let read = read_pin(pin_path(root)?)?
  return Err(sync_locked.skip(site, "xfx", read.problem)) when read.problem != ""
  let launcher = fp"{site.dest}/xfx"
  if sync_locked.lexists(launcher) and !owns_launcher(site, launcher) {
    return Err(sync_locked.skip(site, "xfx", f"{launcher} is not a sync-managed xfx launcher"))
  }
  let pin = if let found = read.pin { found } else {
    let effect = retire(site, ownership)?
    sync_locked.note(site, "Skipping xfx: no release is pinned in tools/sync/xfx.pin.json")
    return Ok(effect)
  }
  let asset = if let found = asset_for(site, pin) { found } else {
    return Err(sync_locked.skip(site, "xfx", f"{pin.tag} pins no asset for {site.triple}"))
  }
  let observed = observe(site, root)?
  var selected = payload(site, asset.sha256)
  let state = fp"{site.state}/xfx"
  let cache_claims = sync_locked.claim_dirs(site, fp"{site.cache}/xfx")?
  if observed.state == "current" {
    sync_locked.current(site, f"xfx is current ({pin.tag})")
    return Ok(sync_locked.Effect(claims: cache_claims + [sync_locked.owned("D", selected), sync_locked.owned("F", launcher), sync_locked.owned("F", state)],
                                 removed: [], changed: false))
  }
  var reuse = false
  if payload_valid(site, asset.sha256) {
    let cached = inspect_version(site, fp"{selected}/xfx")?
    if cached.problem == "" and cached.version == VERSION { reuse = true }
  }
  if !reuse {
    selected = match stage(site, pin, asset, fetch) {
      Ok(found) => found
      Err(failure) => {
        return Err(failure) when !(failure is sync_locked.InstallError.Skip)
        if observed.state == "usable" {
          sync_locked.warn(site, f"Warning: keeping installed xfx ({failure.message}; will retry next run)")
          return Ok(sync_locked.UNCHANGED)
        }
        return Err(sync_locked.skip(site, "xfx", failure.message))
      }
    }
  }
  sync_locked.intend(site, [sync_locked.owned("F", launcher)])?
  var backup: Path? = null
  if sync_locked.lexists(launcher) {
    let aside = fs.temp_sibling(launcher)?
    fs.link(launcher, aside, follow_symlinks: false)?
    backup = aside
  }
  let staged = fs.temp_sibling(launcher)?
  staged.write(launcher_text(selected), 0o755)?
  if let Err(failure) = staged.rename(to: launcher, overwrite: true) {
    let _ = staged.remove()
    if let kept = backup { let _ = kept.remove() }
    return Err(failure)
  }
  let recorded = match sync_locked.write_state(site, "xfx", asset.sha256) {
    Ok(found) => found
    Err(failure) => {
      if let kept = backup { let _ = kept.rename(to: launcher, overwrite: true) } else { let _ = launcher.remove(missing_ok: true) }
      return Err(failure)
    }
  }
  if let kept = backup { let _ = kept.remove() }
  sync_ownership.discard_temporaries(site.dest, "xfx")?
  sync_locked.ok(site, f"Installed {launcher} ({pin.tag})")
  Ok(sync_locked.Effect(claims: cache_claims + [sync_locked.owned("D", selected), sync_locked.owned("F", launcher), recorded], removed: [], changed: true))
}
