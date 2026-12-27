##! Read the usr-hook release pin and install, observe and retire its release as Python sync's installer does.

use sync_locked
use sync_ownership
use sync_inventory
use tool_install

const REPOSITORY = "joshuarli/usr"
const NOTICES = "THIRD-PARTY-NOTICES.txt"
const TRIPLES = ["aarch64-apple-darwin", "aarch64-unknown-linux-musl", "x86_64-unknown-linux-musl"]

## One pinned release asset.
export type Asset = {name: Str, size: Int, sha256: Str}
## A well-formed usr-hook release pin.
export type Pin = {schema: Int, repository: Str, tag: Str, assets: Map[Asset]}
## A pin, no pin, or why the pin cannot be trusted.
export type PinRead = {pin: Pin?, problem: Str}

## The pin location sync reads.
export proc pin_path(root: Path) -> Result[Path, Error] {
  let custom = env.get_or("USR_HOOK_PIN", "")?
  Ok(if custom == "" { fp"{root}/tools/sync/usr-hook.pin.json" } else { Path(custom) })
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
  return Ok("tag must be a usr-hook-release-<40 hex commit> prerelease") when !regex.compile("^usr-hook-release-[0-9a-f]{40}$")?.matches(tag)
  let assets = match object.get("assets")?.require(Map[Any]) {
    Ok(found) => found
    Err(_) => { return Ok("assets must be a non-empty object") }
  }
  return Ok("assets must be a non-empty object") when assets.len() == 0
  let digest = regex.compile("^[0-9a-f]{64}$")?
  for pair in assets {
    let triple = pair.key
    return Ok(f"unsupported target {triple}") when triple not in TRIPLES
    let asset = match pair.value.require(Map[Any]) {
      Ok(found) => found
      Err(_) => { return Ok(f"{triple}: each asset needs exactly a name, size and sha256") }
    }
    return Ok(f"{triple}: each asset needs exactly a name, size and sha256") when asset.keys().to_set() != ["name", "sha256", "size"].to_set()
    let name = f"usr-hook-{triple}.tar.xz"
    return Ok(f"{triple}: name must be {name}") when (asset.get("name")?.require(Str) ?? "") != name
    return Ok(f"{triple}: size must be a positive integer") when (asset.get("size")?.require(Int) ?? 0) <= 0
    return Ok(f"{triple}: sha256 must be 64 lowercase hex digits") when !digest.matches(asset.get("sha256")?.require(Str) ?? "")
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

pure python_repr(text: Str) -> Str {
  let quote = if "'" in text and "\"" not in text { "\"" } else { "'" }
  var body = text.replace("\\", with: "\\\\").replace("\n", with: "\\n").replace("\r", with: "\\r").replace("\t", with: "\\t")
  if quote == "'" { body = body.replace("'", with: "\\'") }
  quote + body + quote
}

proc path_env(site: sync_locked.Site) -> Result[Str, Error] {
  let inherited = env.get_or("PATH", "")?
  let managed = fp"{site.data}/nodejs/current/bin"
  Ok(if sync_inventory.runnable(fp"{managed}/node") { managed.display() + ":" + inherited } else { inherited })
}

## Why a usr-hook binary cannot be trusted to run, or empty when `--version` answers as a release does.
export proc problem_running(site: sync_locked.Site, program: Path) -> Result[Str, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let out = fp"{scratch.host_path()?}/stdout"
  let status = match process.run(process.command_argv(program.display(), [program.display(), "--version"],
                                                      env: {PATH: path_env(site)?, HOME: site.home.display()},
                                                      stdin: p"/dev/null", stdout: out, stderr: p"/dev/null", timeout: 10s)) {
    Ok(found) => found
    Err(failure) => { return Ok(f"cannot run {program}: {failure.message}") }
  }
  if !status.exited_with(0) {
    let code = if status.signaled() { 0 - status.signal_number()? } else { status.exit_code()? }
    return Ok(f"{program} --version exited {code}")
  }
  let printed = out.read_text()?
  return Ok("") when regex.compile("^usr-hook \\S+\n$")?.matches(printed) and printed.lines().len() == 1
  let shown = python_repr(if printed.count_chars() > 60 { printed[0..60] } else { printed })
  Ok(f"{program} --version printed {shown}")
}

pure payload(site: sync_locked.Site, record: Str) -> Path {
  fp"{site.cache}/usr-hook/{record}"
}

proc owns_launcher(site: sync_locked.Site, launcher: Path) -> Result[Bool, Error] {
  let text = sync_locked.link_text(launcher)
  return Ok(false) when text == ""
  let record = Path(text).parent().basename()
  Ok(regex.compile("^[0-9a-f]{64}$")?.matches(record) and text == fp"{payload(site, record)}/usr-hook".display())
}

proc asset_for(site: sync_locked.Site, pin: Pin) -> Asset? {
  match pin.assets.get(site.triple) {
    Ok(found) => found
    Err(_) => null
  }
}

## Observe usr-hook without network access; a binary that cannot run is never current.
export proc observe(site: sync_locked.Site, root: Path) -> Result[sync_locked.Observation, Error] {
  let launcher = fp"{site.dest}/usr-hook"
  let read = read_pin(pin_path(root)?)?
  let present = sync_locked.lexists(launcher)
  if present {
    if !owns_launcher(site, launcher)? {
      return Ok(sync_locked.Observation(state: "missing", detail: f"{launcher} is not a sync-managed symlink", record: "", bindir: null))
    }
    let broken = problem_running(site, launcher)?
    if broken != "" {
      return Ok(sync_locked.Observation(state: "missing",
                                        detail: f"installed usr-hook cannot run ({broken}); hooks fail until it is repaired or removed",
                                        record: "", bindir: null))
    }
  }
  let kept = if present { "usable" } else { "missing" }
  if read.problem != "" {
    return Ok(sync_locked.Observation(state: kept, detail: f"invalid usr-hook pin: {read.problem}", record: "", bindir: null))
  }
  let pin = if let found = read.pin { found } else {
    if present or sync_locked.state_text(site, "usr-hook") != "" {
      return Ok(sync_locked.Observation(state: kept, detail: "a usr-hook release is installed but none is pinned; sync apply removes it",
                                        record: "", bindir: null))
    }
    return Ok(sync_locked.Observation(state: "current", detail: "no usr-hook release is pinned; hooks run the Python reference",
                                      record: "", bindir: null))
  }
  let asset = if let found = asset_for(site, pin) { found } else {
    return Ok(sync_locked.Observation(state: kept, detail: f"the usr-hook pin has no asset for {site.triple}", record: "", bindir: null))
  }
  let record = asset.sha256
  let target = fp"{payload(site, record)}/usr-hook"
  let short = record[0..12]
  if sync_locked.state_text(site, "usr-hook") == record and sync_locked.followed_file(target) and sync_locked.link_text(launcher) == target.display() {
    return Ok(sync_locked.Observation(state: "current", detail: f"usr-hook {short} is current", record: record, bindir: target.parent()))
  }
  let detail = if present { f"keeps the installed usr-hook; the pinned {short} is not selected yet" } else { "missing usr-hook" }
  Ok(sync_locked.Observation(state: kept, detail: detail, record: record, bindir: null))
}

proc retirable(location: Path) -> Result[Bool, Error] {
  let names = [entry.name for entry in fs.children(location)? |> collect() if entry.name != NOTICES]
  return Ok(false) when names != ["usr-hook"]
  let program = fp"{location}/usr-hook"
  let notices = fp"{location}/{NOTICES}"
  if (program.is_symlink() ?? false) or !(match fs.stat(program, follow_symlinks: false) { Ok(stat) => stat.kind == "file", Err(_) => false }) {
    return Ok(false)
  }
  Ok(!(notices.is_symlink() ?? false) and (!sync_locked.lexists(notices) or sync_locked.followed_file(notices)))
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
  fp"{location}/usr-hook".remove()?
  if sync_locked.lexists(fp"{location}/{NOTICES}") { fp"{location}/{NOTICES}".remove()? }
  location.remove_dir()?
  Ok(true)
}

proc retire_payloads(site: sync_locked.Site, ownership: Path, cache: Path, active: Path) -> Result[List[Path], Error] {
  let proofs = match sync_ownership.load(ownership) {
    Ok(found) => found
    Err(failure) => {
      sync_locked.warn(site, f"Warning: keeping usr-hook cache; cannot read ownership: {failure.message}")
      return Ok([])
    }
  }
  let digest = regex.compile("^[0-9a-f]{64}$")?
  var removed: List[Path] = []
  for entry in fs.children(cache, ordered: true)? {
    let location = entry.path
    if !digest.matches(entry.name) or (location.is_symlink() ?? false) or !(location.is_dir() ?? false) { continue }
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
  let launcher = fp"{site.dest}/usr-hook"
  let state = fp"{site.state}/usr-hook"
  let cache = fp"{site.cache}/usr-hook"
  var removed: List[Path] = []
  let active = if sync_locked.lexists(launcher) {
    return Ok(sync_locked.UNCHANGED) when !owns_launcher(site, launcher)?
    let selected = Path(sync_locked.link_text(launcher)).parent()
    launcher.remove()?
    removed = removed.push(launcher)
    sync_locked.ok(site, f"Removed {launcher}")
    selected
  } else {
    let record = sync_locked.state_text(site, "usr-hook")
    return Ok(sync_locked.UNCHANGED) when record == ""
    sync_locked.ok(site, f"Removed the usr-hook record {state}")
    payload(site, record)
  }
  if sync_locked.lexists(state) { state.remove()? }
  removed = removed.push(state)
  if (cache.is_dir() ?? false) and !(cache.is_symlink() ?? false) {
    removed = removed + retire_payloads(site, ownership, cache, active)?
  }
  Ok(sync_locked.Effect(claims: [], removed: removed, changed: true))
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
  Err(sync_locked.InstallError.Skip(f"download failed: {asset.name}: no URL served the pinned bytes: {reason}"))
}

proc refused(reason: Str) -> Error {
  sync_locked.InstallError.Skip(reason)
}

proc regular(location: Path) -> Bool {
  match fs.stat(location, follow_symlinks: false) {
    Ok(stat) => stat.kind == "file"
    Err(_) => false
  }
}

proc stage(site: sync_locked.Site, pin: Pin, asset: Asset, fetch: tool_install.Fetch) -> Result[Path, Error] {
  let cache = fp"{site.cache}/usr-hook"
  cache.mkdir(parents: true)?
  let temporary = fs.tempdir_in(cache)?
  defer { temporary.close()? }
  let staging = temporary.host_path()?
  let archive_path = fp"{staging}/{asset.name}"
  sync_locked.fetching(site, f"Downloading {asset.name} ({pin.tag}) ...")
  download(pin, asset, fetch, archive_path)?
  let member = asset.name[0..asset.name.count_chars() - 7]
  let names = match archive.list(archive_path, .Tar, compression: .Xz) {
    Ok(entries) => [entry.path.display() for entry in entries |> collect()] |> sort
    Err(_) => []
  }
  let expected = [member, NOTICES] |> sort
  if names != expected {
    return Err(refused(f"{asset.name} must contain exactly {member} and {NOTICES}"))
  }
  let tree = fp"{staging}/tree"
  tree.mkdir()?
  match archive.extract(archive_path, tree, .Tar, compression: .Xz, collision: .Replace, links: .Contained, special: .Refuse) {
    Ok(_) => {}
    Err(_) => { return Err(refused(f"{asset.name} could not be extracted")) }
  }
  if !regular(fp"{tree}/{member}") {
    return Err(refused(f"{asset.name} does not hold a regular file {member}"))
  }
  if !regular(fp"{tree}/{NOTICES}") {
    return Err(refused(f"{asset.name} does not hold a regular file {NOTICES}"))
  }
  let program = fp"{tree}/usr-hook"
  fp"{tree}/{member}".rename(to: program, overwrite: true)?
  program.chmod(493)?
  let problem = problem_running(site, program)?
  if problem != "" {
    return Err(refused(f"the release binary does not run: {problem}"))
  }
  let final = payload(site, asset.sha256)
  if sync_locked.lexists(final) { final.remove()? }
  tree.rename(to: final, overwrite: false)?
  Ok(final)
}

## Install, keep or retire the pinned usr-hook release; the caller merges the effect's claims when it changed.
export proc install(site: sync_locked.Site, root: Path, ownership: Path, fetch: tool_install.Fetch) -> Result[sync_locked.Effect, Error] {
  site.dest.mkdir(parents: true)?
  site.state.mkdir(parents: true)?
  let read = read_pin(pin_path(root)?)?
  return Err(sync_locked.skip(site, "usr-hook", read.problem)) when read.problem != ""
  let launcher = fp"{site.dest}/usr-hook"
  if sync_locked.lexists(launcher) and !owns_launcher(site, launcher)? {
    return Err(sync_locked.skip(site, "usr-hook", f"{launcher} is not a sync-managed symlink"))
  }
  let pin = if let found = read.pin { found } else {
    let effect = retire(site, ownership)?
    sync_locked.note(site, "Skipping usr-hook: no release is pinned in tools/sync/usr-hook.pin.json; hooks run the Python reference")
    return Ok(effect)
  }
  let asset = if let found = asset_for(site, pin) { found } else {
    return Err(sync_locked.skip(site, "usr-hook", f"{pin.tag} pins no asset for {site.triple}"))
  }
  let observed = observe(site, root)?
  var selected = payload(site, asset.sha256)
  let record = fp"{site.state}/usr-hook"
  let cache_claims = sync_locked.claim_dirs(site, fp"{site.cache}/usr-hook")?
  if observed.state == "current" {
    sync_locked.current(site, f"usr-hook is current ({pin.tag})")
    return Ok(sync_locked.Effect(claims: cache_claims + [sync_locked.owned("D", selected), sync_locked.owned("F", launcher), sync_locked.owned("F", record)],
                                 removed: [], changed: false))
  }
  if !sync_locked.followed_file(fp"{selected}/usr-hook") or problem_running(site, fp"{selected}/usr-hook")? != "" {
    selected = match stage(site, pin, asset, fetch) {
      Ok(found) => found
      Err(failure) => {
        return Err(failure) when !(failure is sync_locked.InstallError.Skip)
        if observed.state == "usable" {
          sync_locked.warn(site, f"Warning: keeping installed usr-hook ({failure.message}; will retry next run)")
          return Ok(sync_locked.UNCHANGED)
        }
        return Err(sync_locked.skip(site, "usr-hook", failure.message))
      }
    }
  }
  sync_locked.link_claimed(site, launcher, fp"{selected}/usr-hook".display())?
  let recorded = sync_locked.write_state(site, "usr-hook", asset.sha256)?
  sync_locked.ok(site, f"Installed {launcher} ({pin.tag})")
  Ok(sync_locked.Effect(claims: cache_claims + [sync_locked.owned("F", launcher), recorded, sync_locked.owned("D", selected)], removed: [],
                        changed: true))
}
