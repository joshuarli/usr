##! Install the single-binary release tools sync fetches from GitHub, as Python sync's installer does.

use sync_fetch
use sync_inventory
use sync_locked
use sync_ownership
use sync_release

const MAX_BODY = 4294967296
const LLVM_COV_VERSION = "0.9.2"
const LLVM_COV_REPOSITORY = "taiki-e/cargo-llvm-cov"
const PREK_VERSION = "0.6.1"
const PREK_REPOSITORY = "j178/prek"
const APP_TOOLS = ["mactop", "view"]
const STATIC_TOOLS = ["ish", "rage", "slsk", "shuck"]
const MUSL_TOOLS = ["e", "fz", "fastermod", "tm", "srv", "diff-pretty", "vault", "syncthing", "stuff", "gh"]
const PRERELEASE_PLATFORMS = [["darwin", "aarch64"], ["linux", "x86_64"], ["linux", "aarch64"]]
const MUTANTS_PLATFORMS = [["darwin", "aarch64"], ["linux", "x86_64"], ["linux", "aarch64"]]

## A command the release installer ran or tried to run that failed as Python's `run` reports it.
export error ReleaseError = Command | Missing

## The tools this module installs on every platform.
export const TOOLS = ["e", "fz", "fastermod", "tm", "srv", "diff-pretty", "vault", "rage", "stuff", "ish", "gh", "syncthing", "slsk", "bylaws", "shuck",
                      "cargo-mutants", "gdrive", "img", "lz", "cargo-llvm-cov", "prek", "zzz"]

## Whether this module installs a tool on a platform; `mactop` and `view` also install an application on darwin.
export pure supported(_platform: Str, tool: Str) -> Bool {
  tool in TOOLS or tool in APP_TOOLS
}

const PLIST_HEAD = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">\n<plist version=\"1.0\">\n<dict>\n"
const MACTOP_INFO = PLIST_HEAD + "\t<key>CFBundleName</key><string>mactop</string>\n\t<key>CFBundleDisplayName</key><string>mactop</string>\n\t<key>CFBundleIdentifier</key><string>com.mactop</string>\n\t<key>CFBundleExecutable</key><string>mactop</string>\n\t<key>CFBundlePackageType</key><string>APPL</string>\n\t<key>CFBundleVersion</key><string>0.1.0</string>\n\t<key>CFBundleShortVersionString</key><string>0.1.0</string>\n\t<key>LSUIElement</key><true/>\n\t<key>NSHighResolutionCapable</key><true/>\n\t<key>NSSupportsAutomaticGraphicsSwitching</key><true/>\n</dict>\n</plist>\n"
const VIEW_INFO = PLIST_HEAD + "\t<key>CFBundleName</key><string>View</string>\n\t<key>CFBundleDisplayName</key><string>View</string>\n\t<key>CFBundleIdentifier</key><string>com.view</string>\n\t<key>CFBundleExecutable</key><string>view</string>\n\t<key>CFBundlePackageType</key><string>APPL</string>\n\t<key>CFBundleVersion</key><string>0.1.0</string>\n\t<key>CFBundleShortVersionString</key><string>0.1.0</string>\n\t<key>LSMinimumSystemVersion</key><string>27.0</string>\n\t<key>NSPrincipalClass</key><string>NSApplication</string>\n\t<key>NSHighResolutionCapable</key><true/>\n\t<key>NSQuitAlwaysKeepsWindows</key><false/>\n\t<key>NSSupportsAutomaticTermination</key><false/>\n\t<key>NSSupportsSuddenTermination</key><false/>\n</dict>\n</plist>\n"

pure arch_of(site: sync_locked.Site) -> Str {
  site.triple.split("-")[0]
}

proc installed(site: sync_locked.Site, name: Str) -> Bool {
  match fs.stat(fp"{site.dest}/{name}", follow_symlinks: true) {
    Ok(stat) => stat.kind != "dir"
    Err(_) => false
  }
}

proc path_env(site: sync_locked.Site) -> Result[Str, Error] {
  let inherited = env.get_or("PATH", "")?
  let managed = fp"{site.data}/nodejs/current/bin"
  Ok(if sync_inventory.runnable(fp"{managed}/node") { managed.display() + ":" + inherited } else { inherited })
}

proc on_path(search: Str, name: Str) -> Path? {
  for directory in search.split(":") {
    if directory == "" { continue }
    let candidate = fp"{directory}/{name}"
    if sync_inventory.runnable(candidate) { return candidate }
  }
  null
}

proc command(site: sync_locked.Site, argv: List[Str], check: Bool) -> Result[Unit, Error] {
  let search = path_env(site)?
  let program = if let found = on_path(search, argv[0]) { found } else {
    return Err(ReleaseError.Missing(f"[Errno 2] No such file or directory: '{argv[0]}'"))
  }
  let status = process.run(process.command_argv(program.display(), argv, env: {PATH: search}))?
  if check and !status.exited_with(0) {
    let code = if status.signaled() { 0 - status.signal_number()? } else { status.exit_code()? }
    return Err(ReleaseError.Command(f"command failed ({code}): {argv.join(separator: " ")}"))
  }
  Ok()
}

proc current_claims(site: sync_locked.Site, name: Str) -> List[sync_ownership.Owned] {
  [sync_locked.owned("F", fp"{site.dest}/{name}"), sync_locked.owned("F", fp"{site.state}/{name}")]
}

proc is_current(site: sync_locked.Site, name: Str, record: Str) -> Bool {
  installed(site, name) and sync_locked.state_text(site, name) == record
}

proc unchecked(site: sync_locked.Site, tool: Str, reason: Str) -> Result[sync_locked.Effect, Error] {
  if installed(site, tool) {
    sync_locked.warn(site, f"Warning: keeping installed {tool} ({reason}; will retry next run)")
    return Ok(sync_locked.UNCHANGED)
  }
  Err(sync_locked.skip(site, tool, reason))
}

proc download(url: Str) -> Bytes? {
  match sync_fetch.get(url, MAX_BODY) {
    Ok(response) => response.body
    Err(_) => null
  }
}

proc download_file(url: Str, dest: Path) -> Bool {
  match sync_fetch.download(url, MAX_BODY, dest) {
    Ok(_) => true
    Err(_) => false
  }
}

proc available_archive(base: Str, stem: Str, legacy: Str) -> Str {
  for name in [f"{stem}.tar.xz", f"{stem}.{legacy}"] {
    if sync_fetch.asset_id(f"{base}/{name}") != "" { return name }
  }
  ""
}

proc member_bytes(archive_path: Path, zip: Bool, member: Str) -> Result[Bytes?, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let tree = fp"{scratch.host_path()?}/tree"
  tree.mkdir()?
  let extracted = if zip {
    archive.extract(archive_path, tree, .Zip, members: [Path(member)], collision: .Replace, links: .Contained, special: .Refuse)
  } else {
    archive.extract(archive_path, tree, .Tar, compression: .Auto, members: [Path(member)], collision: .Replace, links: .Contained, special: .Refuse)
  }
  match extracted {
    Ok(_) => {}
    Err(_) => { return Ok(null) }
  }
  let found = fp"{tree}/{member}"
  let regular = match fs.stat(found, follow_symlinks: false) {
    Ok(stat) => stat.kind == "file"
    Err(_) => false
  }
  return Ok(null) when !regular
  Ok(found.read_bytes()?)
}

proc stage(site: sync_locked.Site, name: Str, body: Bytes) -> Result[Path, Error] {
  let staged = fs.temp_sibling(fp"{site.dest}/{name}")?
  staged.write(body, mode: 384)?
  Ok(staged)
}

proc stage_file(site: sync_locked.Site, name: Str, source: Path) -> Result[Path, Error] {
  let staged = fs.temp_sibling(fp"{site.dest}/{name}")?
  let _ = fs.copy_file(source, staged, reflink: "never", mode: 384, overwrite: true)?
  Ok(staged)
}

proc install_binary(site: sync_locked.Site, name: Str, staged: Path, record: Str) -> Result[sync_locked.Effect, Error] {
  if site.platform == "darwin" {
    command(site, ["xattr", "-d", "com.apple.quarantine", staged.display()], false)?
    command(site, ["codesign", "-fs", "-", staged.display()], true)?
  }
  staged.chmod(457)?
  let launcher = fp"{site.dest}/{name}"
  staged.rename(to: launcher, overwrite: true)?
  sync_ownership.discard_temporaries(site.dest, name)?
  let recorded = sync_locked.write_state(site, name, record)?
  sync_locked.ok(site, f"Installed {launcher}")
  Ok(sync_locked.Effect(claims: [sync_locked.owned("F", launcher), recorded], removed: [], changed: true))
}

proc install_raw_release(site: sync_locked.Site, prog: Str, install_name: Str, owner: Str, repo: Str, tag: Str,
                         asset: Str) -> Result[sync_locked.Effect, Error] {
  let base = f"https://github.com/{owner}/{repo}/releases/download/{tag}"
  let url = f"{base}/{asset}"
  let record = sync_fetch.asset_id(url)
  return unchecked(site, prog, f"{asset} is not available in {tag}") when record == ""
  if is_current(site, install_name, record) {
    sync_locked.current(site, f"{install_name} is current ({tag})")
    return Ok(sync_locked.Effect(claims: current_claims(site, install_name), removed: [], changed: false))
  }
  sync_locked.fetching(site, f"Downloading {asset} ...")
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let binary = fp"{scratch.host_path()?}/{asset}"
  if !download_file(url, binary) {
    return Err(sync_locked.skip(site, prog, f"{asset} is not available in {tag}"))
  }
  let sums = if let found = download(f"{base}/SHA256SUMS") { found } else {
    return Err(sync_locked.skip(site, prog, "SHA256SUMS download failed"))
  }
  let expected = sync_release.sums_for(sums.utf8() ?? "", asset)
  return Err(sync_locked.skip(site, prog, f"{asset} is not listed in SHA256SUMS")) when expected.count_chars() != 64
  return Err(sync_locked.skip(site, prog, f"{asset} checksum mismatch")) when hash.sha256(binary)?.hex() != expected
  install_binary(site, install_name, stage_file(site, install_name, binary)?, record)
}

proc owner_of(prog: Str) -> Str {
  if prog in ["e", "fz", "fastermod", "tm", "srv", "diff-pretty", "vault", "rage", "stuff"] { return "laputa-systems" }
  if prog in ["ish", "mactop", "view", "gh", "syncthing", "slsk", "bylaws", "shuck"] { return "joshuarli" }
  ""
}

proc artifact_target(site: sync_locked.Site, prog: Str) -> Result[Str, Error] {
  let arch = arch_of(site)
  if site.platform == "linux" and prog in STATIC_TOOLS { return Ok(f"{arch}-unknown-linux-musl-static") }
  if site.platform == "linux" and prog in MUSL_TOOLS { return Ok(f"{arch}-unknown-linux-musl") }
  return Err(sync_locked.skip(site, prog, "no linux musl release is published")) when site.platform == "linux"
  Ok(f"{arch}-apple-darwin")
}

## Install a release binary by its latest GitHub tag, as Python's `install_release` does.
export proc install_release(site: sync_locked.Site, prog: Str) -> Result[sync_locked.Effect, Error] {
  let owner = owner_of(prog)
  return Err(sync_locked.skip(site, prog, "unknown tool")) when owner == ""
  let repo = if prog == "bylaws" { "swift-bylaws" } else if prog == "shuck" { "shck" } else { prog }
  let install_name = if prog == "shuck" { "shellcheck" } else { prog }
  let prefix = if prog in ["vault", "syncthing", "shuck"] { "release-" } else { "" }
  let target = artifact_target(site, prog)?
  let asset_base = f"{prog}-{target}"
  var candidates = [asset_base]
  if prog != "stuff" and site.platform == "linux" and target.ends_with("musl") and prog not in ["ish", "slsk", "shuck"] {
    candidates = candidates.push(asset_base + "-static")
  }
  var names: List[Str] = []
  for candidate in candidates {
    names = if prog == "stuff" { names.push(candidate) } else { names.push(f"{candidate}.tar.xz").push(f"{candidate}.zip") }
  }
  let choice = sync_release.newest_complete(site, prog, f"{owner}/{repo}", prefix, names)?
  return unchecked(site, prog, "no release found") when choice.examined.len() == 0
  return unchecked(site, prog, sync_release.unavailable(site, f"{asset_base} archive", choice)) when choice.tag == ""
  let tag = choice.tag
  return install_raw_release(site, prog, install_name, owner, repo, tag, asset_base) when prog == "stuff"
  var asset = ""
  var file = ""
  var record = ""
  for candidate in candidates {
    for extension in ["tar.xz", "zip"] {
      let name = f"{candidate}.{extension}"
      let identifier = sync_fetch.asset_id(f"https://github.com/{owner}/{repo}/releases/download/{tag}/{name}")
      if identifier != "" {
        asset = candidate
        file = name
        record = identifier
        break
      }
    }
    if asset != "" { break }
  }
  return unchecked(site, prog, sync_release.unavailable(site, f"{asset_base} archive", choice)) when asset == ""
  let inner = if prog == "bylaws" { prog } else { asset }
  if is_current(site, install_name, record) {
    sync_locked.current(site, f"{install_name} is current ({tag})")
    return Ok(sync_locked.Effect(claims: current_claims(site, install_name), removed: [], changed: false))
  }
  sync_locked.fetching(site, f"Downloading {file} ...")
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let archive_path = fp"{scratch.host_path()?}/{file}"
  if !download_file(f"https://github.com/{owner}/{repo}/releases/download/{tag}/{file}", archive_path) {
    return Err(sync_locked.skip(site, prog, f"{file} is not available in {tag}"))
  }
  let member = if let found = member_bytes(archive_path, !file.ends_with(".tar.xz"), inner)? { found } else {
    return Err(sync_locked.skip(site, prog, f"{file} does not contain {inner}"))
  }
  let effect = install_binary(site, install_name, stage(site, install_name, member)?, record)?
  return Ok(effect) when prog != "rage"
  let keygen = fp"{site.dest}/rage-keygen"
  if sync_locked.lexists(keygen) { keygen.unlink()? }
  keygen.symlink(to: p"rage")?
  Ok(sync_locked.Effect(claims: effect.claims.push(sync_locked.owned("F", keygen)), removed: [], changed: true))
}

proc applications() -> Result[Path, Error] {
  let configured = env.get_or("SYNC_APPLICATIONS_DIR", "")?
  Ok(Path(if configured == "" { "/Applications" } else { configured }))
}

pure app_name(tool: Str) -> Str {
  if tool == "mactop" { "mactop.app" } else { "View.app" }
}

proc is_real_dir(location: Path) -> Bool {
  match fs.stat(location, follow_symlinks: false) {
    Ok(stat) => stat.kind == "dir"
    Err(_) => false
  }
}

pure mactop_agent(site: sync_locked.Site) -> Str {
  let program = fp"{site.dest}/mactop"
  f"<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\"\n  \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">\n<plist version=\"1.0\">\n<dict>\n  <key>Label</key><string>com.mactop</string>\n  <key>ProgramArguments</key><array>\n    <string>{program}</string>\n  </array>\n  <key>RunAtLoad</key><true/>\n</dict>\n</plist>\n"
}

pure agent_path(site: sync_locked.Site) -> Path {
  fp"{site.home}/Library/LaunchAgents/com.mactop.plist"
}

proc require_managed(site: sync_locked.Site, ownership: Path, tool: Str, location: Path, kind: Str) -> Result[Unit, Error] {
  let stat = match fs.stat(location, follow_symlinks: false) {
    Ok(found) => found
    Err(failure) => {
      return Ok() when failure.errno == 2
      return Err(failure)
    }
  }
  if stat.kind != (if kind == "D" { "dir" } else { "file" }) or !sync_ownership.owns(ownership, kind, location)? {
    return Err(sync_locked.skip(site, tool, f"existing {location} is not managed by sync"))
  }
  Ok()
}

proc require_app_slots(site: sync_locked.Site, ownership: Path, tool: Str) -> Result[Unit, Error] {
  require_managed(site, ownership, tool, fp"{applications()?}/{app_name(tool)}", "D")?
  if tool == "mactop" { require_managed(site, ownership, tool, agent_path(site), "F")? }
  Ok()
}

proc app_stale(site: sync_locked.Site, tool: Str, app: Path) -> Bool {
  let installed = match hash.sha256(fp"{site.dest}/{tool}") {
    Ok(found) => found.hex()
    Err(_) => { return true }
  }
  let bundled = match hash.sha256(fp"{app}/Contents/MacOS/{tool}") {
    Ok(found) => found.hex()
    Err(_) => { return true }
  }
  installed != bundled
}

proc suffix() -> Result[Str, Error] {
  Ok(random.bytes(8)?.sha256().hex()[0..8])
}

proc replace_agent(site: sync_locked.Site, agent: Path) -> Result[Unit, Error] {
  let stage = fs.tempdir_in(agent.parent())?
  defer { stage.close()? }
  let file = fp"{stage.host_path()?}/agent"
  file.write(mactop_agent(site))?
  fs.fsync(file)?
  file.rename(to: agent, overwrite: true)
}

proc start_agent(site: sync_locked.Site, agent: Path, domain: Str) -> Result[Unit, Error] {
  command(site, ["launchctl", "bootout", domain, agent.display()], false)?
  command(site, ["launchctl", "bootstrap", domain, agent.display()], true)?
  command(site, ["launchctl", "kickstart", "-k", f"{domain}/com.mactop"], true)
}

pure reason(failure: Error) -> Str {
  let parts = failure.message.split(": ")
  parts[parts.len() - 1]
}

proc put_back(app: Path, aside: Path) -> List[Str] {
  return [f"cannot restore {app} from {aside}: File exists (os error 17)"] when sync_locked.lexists(app)
  match aside.rename(to: app, overwrite: false) {
    Ok(_) => []
    Err(failure) => [f"cannot restore {app} from {aside}: {reason(failure)}"]
  }
}

proc restore_app(app: Path, aside: Path, had: Bool) -> List[Str] {
  match app.remove(missing_ok: true) {
    Ok(_) => {}
    Err(failure) => {
      return [f"cannot remove {app}: {reason(failure)}{if had { f"; previous bundle is at {aside}" } else { "" }}"]
    }
  }
  if had { put_back(app, aside) } else { [] }
}

proc restore_agent(site: sync_locked.Site, agent: Path, backup: Path, had: Bool, domain: Str, launching: Bool) -> List[Str] {
  var failures: List[Str] = []
  if had {
    match backup.rename(to: agent, overwrite: true) {
      Ok(_) => {}
      Err(failure) => { failures = failures.push(f"cannot restore {agent}: {reason(failure)}") }
    }
  } else {
    match agent.remove(missing_ok: true) {
      Ok(_) => {}
      Err(failure) => { failures = failures.push(f"cannot remove {agent}: {reason(failure)}") }
    }
  }
  return failures when !launching
  match command(site, ["launchctl", "bootout", f"{domain}/com.mactop"], false) {
    Ok(_) => {}
    Err(failure) => { failures = failures.push(failure.message) }
  }
  if had and failures.len() == 0 {
    match command(site, ["launchctl", "bootstrap", domain, agent.display()], true) {
      Ok(_) => {}
      Err(failure) => { failures = failures.push(failure.message) }
    }
  }
  failures
}

proc annotate(site: sync_locked.Site, failure: Error, rollback: List[Str]) -> Error {
  return failure when rollback.len() == 0
  if failure is ReleaseError.Command {
    return ReleaseError.Command(f"{failure.message}; rollback failed: {rollback.join(separator: "; ")}")
  }
  for line in rollback { sync_locked.warn(site, f"Warning: rollback failed: {line}") }
  failure
}

proc prepare_agent(site: sync_locked.Site, agent: Path, backup: Path, had: Bool) -> Result[Unit, Error] {
  agent.parent().mkdir(parents: true)?
  if had { fs.link(agent, backup, follow_symlinks: false)? }
  Ok()
}

proc load_agent(site: sync_locked.Site, app: Path, aside: Path, had_app: Bool) -> Result[List[sync_ownership.Owned], Error] {
  let agent = agent_path(site)
  var claims = sync_locked.claim_dirs(site, agent.parent())?
  let backup = fp"{agent.parent()}/.com.mactop.plist.previous.{suffix()?}"
  let had = sync_locked.lexists(agent)
  match prepare_agent(site, agent, backup, had) {
    Ok(_) => {}
    Err(failure) => {
      let _ = backup.remove(missing_ok: true)
      return Err(annotate(site, failure, restore_app(app, aside, had_app)))
    }
  }
  let domain = f"gui/{unix.id()?.uid}"
  match replace_agent(site, agent) {
    Ok(_) => {}
    Err(failure) => {
      let _ = backup.remove(missing_ok: true)
      return Err(annotate(site, failure, restore_app(app, aside, had_app)))
    }
  }
  match fs.fsync(agent.parent()) {
    Ok(_) => {}
    Err(failure) => {
      let rollback = restore_app(app, aside, had_app) + restore_agent(site, agent, backup, had, domain, false)
      return Err(annotate(site, failure, rollback))
    }
  }
  claims = claims.push(sync_locked.owned("F", agent))
  match start_agent(site, agent, domain) {
    Ok(_) => {}
    Err(failure) => {
      let rollback = restore_app(app, aside, had_app) + restore_agent(site, agent, backup, had, domain, true)
      return Err(annotate(site, failure, rollback))
    }
  }
  let _ = backup.remove(missing_ok: true)
  sync_locked.ok(site, f"Loaded {agent}")
  Ok(claims)
}

proc install_app(site: sync_locked.Site, ownership: Path, tool: Str) -> Result[List[sync_ownership.Owned], Error] {
  let apps = applications()?
  let app = fp"{apps}/{app_name(tool)}"
  require_app_slots(site, ownership, tool)?
  sync_locked.fetching(site, f"Installing {app} ...")
  let holder = fs.tempdir_in(apps)?
  let reserved = holder.host_path()?
  let name = reserved.basename().replace(".tmp", with: "")
  let staged = fp"{apps}/.{tool}.{name}"
  reserved.rename(to: staged, overwrite: false)?
  defer { let _ = staged.remove(missing_ok: true) }
  fp"{staged}/Contents".mkdir()?
  fp"{staged}/Contents/MacOS".mkdir()?
  let source = fp"{site.dest}/{tool}"
  let permissions = fs.stat(source, follow_symlinks: true)?.mode.bit_and(4095)
  let executable = fp"{staged}/Contents/MacOS/{tool}"
  let _ = fs.copy_file(source, executable, reflink: "never", mode: permissions, overwrite: true)?
  executable.chmod(permissions)?
  let info = fp"{staged}/Contents/Info.plist"
  info.write(if tool == "mactop" { MACTOP_INFO } else { VIEW_INFO })?
  command(site, ["codesign", "--force", "--sign", "-", staged.display()], true)?
  command(site, ["xattr", "-dr", "com.apple.quarantine", staged.display()], false)?
  require_app_slots(site, ownership, tool)?
  let aside = fp"{apps}/.{tool}-previous.{name}"
  let had = is_real_dir(app)
  if had { app.rename(to: aside, overwrite: false)? }
  match staged.rename(to: app, overwrite: false) {
    Ok(_) => {}
    Err(failure) => {
      var rollback: List[Str] = []
      if had { rollback = put_back(app, aside) }
      return Err(annotate(site, failure, rollback))
    }
  }
  sync_locked.ok(site, f"Installed {app}")
  var claims = [sync_locked.owned("D", app)]
  if tool == "mactop" { claims = claims + load_agent(site, app, aside, had)? }
  if had { let _ = aside.remove(missing_ok: true) }
  Ok(claims)
}

proc install_with_app(site: sync_locked.Site, ownership: Path, tool: Str) -> Result[sync_locked.Effect, Error] {
  if site.platform == "darwin" { require_app_slots(site, ownership, tool)? }
  let effect = install_release(site, tool)?
  return Ok(effect) when site.platform != "darwin" or fs.stat(fp"{site.dest}/{tool}", follow_symlinks: true) is Err(_)
  let app = fp"{applications()?}/{app_name(tool)}"
  return Ok(effect) when !effect.changed and sync_locked.followed_dir(app) and !app_stale(site, tool, app)
  let claims = install_app(site, ownership, tool)?
  Ok(sync_locked.Effect(claims: effect.claims + claims, removed: effect.removed, changed: true))
}

proc install_sha_prerelease(site: sync_locked.Site, tool: Str, repo: Str, install_name: Str,
                            platforms: List[List[Str]]) -> Result[sync_locked.Effect, Error] {
  let arch = arch_of(site)
  if [pair for pair in platforms if pair[0] == site.platform and pair[1] == arch].len() == 0 {
    return Err(sync_locked.skip(site, tool, f"no release for {site.platform}/{arch}"))
  }
  let asset = if site.platform == "darwin" { f"{tool}-{arch}-apple-darwin" } else { f"{tool}-{arch}-unknown-linux-musl-static" }
  let choice = sync_release.newest_complete(site, tool, repo, "release-", [f"{asset}.tar.xz", f"{asset}.zip"])?
  return unchecked(site, tool, "no valid release-<sha> prerelease found") when choice.examined.len() == 0
  let tag = if choice.tag == "" { choice.examined[0] } else { choice.tag }
  return unchecked(site, tool, "no valid release-<sha> prerelease found") when !regex.compile("^release-[0-9a-f]{40}$")?.matches(tag)
  return unchecked(site, tool, sync_release.unavailable(site, f"{asset} archive", choice)) when choice.tag == ""
  let base = f"https://github.com/{repo}/releases/download/{tag}"
  let archive_asset = available_archive(base, asset, "zip")
  let identifier = if archive_asset != "" { sync_fetch.asset_id(f"{base}/{archive_asset}") } else { "" }
  return unchecked(site, tool, f"{base}/{asset} archive is unreachable") when identifier == ""
  let record = f"{tag}:{identifier}"
  if is_current(site, install_name, record) {
    sync_locked.current(site, f"{install_name} is current ({tag})")
    return Ok(sync_locked.Effect(claims: current_claims(site, install_name), removed: [], changed: false))
  }
  let sums = if let found = download(f"{base}/SHA256SUMS") { found } else {
    return Err(sync_locked.skip(site, tool, "SHA256SUMS download failed"))
  }
  let expected = sync_release.sums_for(sums.utf8() ?? "", archive_asset)
  return Err(sync_locked.skip(site, tool, f"{archive_asset} is not listed in SHA256SUMS")) when expected.count_chars() != 64
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let archive_path = fp"{scratch.host_path()?}/{archive_asset}"
  if !download_file(f"{base}/{archive_asset}", archive_path) {
    return Err(sync_locked.skip(site, tool, f"{archive_asset} download failed"))
  }
  return Err(sync_locked.skip(site, tool, "release checksum mismatch")) when hash.sha256(archive_path)?.hex() != expected
  let member = if let found = member_bytes(archive_path, !archive_asset.ends_with(".tar.xz"), asset)? { found } else {
    return Err(sync_locked.skip(site, tool, f"{archive_asset} does not contain {asset}"))
  }
  install_binary(site, install_name, stage(site, install_name, member)?, record)
}

pure llvm_cov_release(platform: Str, arch: Str) -> List[Str] {
  match f"{platform}/{arch}" {
    "darwin/aarch64" => ["aarch64-apple-darwin", "5cd0bf7da3ccedd8cfbd7bf4eaad9083d3f1d47e6633e0c5fab2aeae3d1b2d2e"]
    "linux/aarch64" => ["aarch64-unknown-linux-musl", "dab1bfd1f25f7fcd3d6fc6abf9d71b40217a7a103e1da88c1a23111960aa4a40"]
    "linux/x86_64" => ["x86_64-unknown-linux-musl", "8d863ab2df1fb53d4f41052b3fa4627ac003d00c46a6388ce037d17472c504ef"]
    else => []
  }
}

pure prek_digest(arch: Str) -> Str {
  match arch {
    "aarch64" => "fd0c04a65fbfa32ad9be76de1ec8c22959dd7f1e2aab36718bfdd21ce5c50cc8"
    "x86_64" => "438cfd5f6d9eb0e9159c62132e45bd988d352858ee60a0dc2d5edb47729d512e"
    else => ""
  }
}

proc install_pinned(site: sync_locked.Site, name: Str, version: Str, release: Str, asset: Str, entry: Str, digest: Str) -> Result[sync_locked.Effect, Error] {
  if is_current(site, name, version) {
    sync_locked.current(site, f"{name} is current ({version})")
    return Ok(sync_locked.Effect(claims: current_claims(site, name), removed: [], changed: false))
  }
  sync_locked.fetching(site, f"Downloading {asset} ...")
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let archive_path = fp"{scratch.host_path()?}/{asset}"
  if !download_file(f"{release}/{asset}", archive_path) {
    return Err(sync_locked.skip(site, name, f"{asset} download failed"))
  }
  return Err(sync_locked.skip(site, name, f"{asset} checksum mismatch")) when hash.sha256(archive_path)?.hex() != digest
  let member = if let found = member_bytes(archive_path, false, entry)? { found } else {
    return Err(sync_locked.skip(site, name, f"{asset} does not contain {entry}"))
  }
  install_binary(site, name, stage(site, name, member)?, version)
}

proc install_cargo_llvm_cov(site: sync_locked.Site) -> Result[sync_locked.Effect, Error] {
  let name = "cargo-llvm-cov"
  let release = llvm_cov_release(site.platform, arch_of(site))
  return Err(sync_locked.skip(site, name, f"no release binary for {site.platform}/{arch_of(site)}")) when release.len() == 0
  install_pinned(site, name, LLVM_COV_VERSION, f"https://github.com/{LLVM_COV_REPOSITORY}/releases/download/v{LLVM_COV_VERSION}",
                 f"{name}-{release[0]}.tar.gz", name, release[1])
}

proc install_prek(site: sync_locked.Site) -> Result[sync_locked.Effect, Error] {
  return Err(sync_locked.skip(site, "prek", "host/macos/Brewfile installs it on macOS")) when site.platform != "linux"
  let digest = prek_digest(arch_of(site))
  return Err(sync_locked.skip(site, "prek", f"no release binary for {site.platform}/{arch_of(site)}")) when digest == ""
  let archive_name = f"prek-{arch_of(site)}-unknown-linux-musl"
  install_pinned(site, "prek", PREK_VERSION, f"https://github.com/{PREK_REPOSITORY}/releases/download/v{PREK_VERSION}",
                 f"{archive_name}.tar.gz", f"{archive_name}/prek", digest)
}

proc install_zzz(site: sync_locked.Site) -> Result[sync_locked.Effect, Error] {
  let arch = arch_of(site)
  if site.platform != "linux" or arch not in ["x86_64", "aarch64"] {
    return Err(sync_locked.skip(site, "zzz", "only Linux x86_64 and aarch64 musl static releases are published"))
  }
  let asset = f"zzz-linux-musl-static-{arch}"
  let choice = sync_release.newest_complete(site, "zzz", "laputa-systems/zzz", "release-", [f"{asset}.tar.xz", f"{asset}.zip"])?
  return unchecked(site, "zzz", "no release found") when choice.examined.len() == 0
  return unchecked(site, "zzz", sync_release.unavailable(site, f"{asset} archive", choice)) when choice.tag == ""
  let tag = choice.tag
  let base = f"https://github.com/laputa-systems/zzz/releases/download/{tag}"
  let archive_asset = available_archive(base, asset, "zip")
  return unchecked(site, "zzz", sync_release.unavailable(site, f"{asset} archive", choice)) when archive_asset == ""
  let record = sync_fetch.asset_id(f"{base}/{archive_asset}")
  if is_current(site, "zzz", record) {
    sync_locked.current(site, f"zzz is current ({tag})")
    return Ok(sync_locked.Effect(claims: current_claims(site, "zzz"), removed: [], changed: false))
  }
  let expected = sync_release.sums_for(sync_release.fetch_text(f"{base}/SHA256SUMS"), archive_asset)
  return Err(sync_locked.skip(site, "zzz", f"{archive_asset} is not listed in SHA256SUMS")) when expected.count_chars() != 64
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let archive_path = fp"{scratch.host_path()?}/{archive_asset}"
  if !download_file(f"{base}/{archive_asset}", archive_path) {
    return Err(sync_locked.skip(site, "zzz", f"{archive_asset} download failed"))
  }
  return Err(sync_locked.skip(site, "zzz", "release checksum mismatch")) when hash.sha256(archive_path)?.hex() != expected
  let member = if let found = member_bytes(archive_path, !archive_asset.ends_with(".tar.xz"), asset)? { found } else {
    return Err(sync_locked.skip(site, "zzz", f"{archive_asset} does not contain {asset}"))
  }
  install_binary(site, "zzz", stage(site, "zzz", member)?, record)
}

## Install one release tool; the caller merges the effect's claims under the writer lease when it changed.
export proc install(site: sync_locked.Site, ownership: Path, tool: Str) -> Result[sync_locked.Effect, Error] {
  site.dest.mkdir(parents: true)?
  site.state.mkdir(parents: true)?
  match tool {
    "cargo-mutants" => install_sha_prerelease(site, "cargo-mutants", "laputa-systems/cargo-mutants", "cargo-mutants", MUTANTS_PLATFORMS)
    "gdrive" => install_sha_prerelease(site, "gdrive", "joshuarli/gdrive", "gdrive", PRERELEASE_PLATFORMS)
    "img" => install_sha_prerelease(site, "img", "joshuarli/img", "img", PRERELEASE_PLATFORMS)
    "lz" => install_sha_prerelease(site, "lz", "joshuarli/lz", "less", PRERELEASE_PLATFORMS)
    "cargo-llvm-cov" => install_cargo_llvm_cov(site)
    "prek" => install_prek(site)
    "zzz" => install_zzz(site)
    else => {
      return Err(sync_locked.skip(site, tool, "not a release tool")) when !supported(site.platform, tool)
      if tool in APP_TOOLS { install_with_app(site, ownership, tool) } else { install_release(site, tool) }
    }
  }
}
