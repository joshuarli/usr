##! Install the Antigravity, Muse, fx, agent-desktop and terminal tools as Python sync's installer does.

use sync_bundles
use sync_fetch
use sync_inventory
use sync_json_text
use sync_locked
use sync_ownership
use sync_release

const MAX_BODY = 4294967296
const MIRROR_BASE = "https://mirror.17166969.xyz/current"
const ANTIGRAVITY_SCRIPT = "abb07a17706483ac90b568548f27cca9e795813465864febc87c434586c729b9"
const MUSE_SCRIPT = "774443377dd816b3bbbc55576c403bb3a39d48d98f4b4f34fe223fe8f446475e"
const GHOSTTY_ASSET = "Ghostty-Custom-aarch64-apple-darwin.dmg"
const GHOSTTY_BUNDLE_ID = "com.joshuarli.ghostty-custom"
const VIEW_ASSET = "View.app.tar.xz"
const VIEW_BUNDLE_ID = "com.view"
const XTTY_ASSET = "XTTY-aarch64-apple-darwin.tar.xz"
const XTTY_BUNDLE_ID = "com.laputa-systems.xtty"
const GHOSTTY_NAMES = ["ghostty", "ghostty-custom"]
const DESKTOP_HELPER = "agent-desktop-macos-helper"

## The tools this module installs.
export const TOOLS = ["antigravity", "agy", "muse", "fx", "agent-desktop", "ghostty", "ghostty-custom", "xtty", "view"]

## A failure Python reports as a specific `OSError` subclass or as a `ValueError`.
export error AppError = Exists | IsDirectory | Value

type Ran = {ok: Bool, out: Str}
type Prior = {path: Path, kind: Str, text: Str}
type Desktop = {managed: Bool, claims: List[sync_ownership.Owned]}
type Release = {tag: Str, expected: Str}
type Merged = {found: List[sync_json_text.Token], changed: Bool}
type Plan = {tag: Str, expected: Str, asset: Str, arch: Str, root: Path, releases: Path, release_dir: Path, current: Path, record: Str}

## Whether this module installs a tool; Ghostty Custom writes `GHOSTTY_APPLICATIONS_DIR` or `/Applications`, as Python does.
export pure supported(_platform: Str, tool: Str) -> Bool {
  tool in TOOLS
}

pure arch_of(site: sync_locked.Site) -> Str {
  site.triple.split("-")[0]
}

proc installed(site: sync_locked.Site, name: Str) -> Bool {
  match fs.stat(fp"{site.dest}/{name}", follow_symlinks: true) {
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

proc is_current(site: sync_locked.Site, name: Str, record: Str) -> Bool {
  installed(site, name) and sync_locked.state_text(site, name) == record
}

proc current_claims(site: sync_locked.Site, name: Str) -> List[sync_ownership.Owned] {
  [sync_locked.owned("F", fp"{site.dest}/{name}"), sync_locked.owned("F", fp"{site.state}/{name}")]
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

proc search_path(site: sync_locked.Site) -> Result[Str, Error] {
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

proc spawn_failure(program: Path) -> Error {
  let quoted = program.display()
  if !sync_locked.lexists(program) { return sync_bundles.BundleError.Missing(f"[Errno 2] No such file or directory: '{quoted}'") }
  if !sync_inventory.runnable(program) { return sync_bundles.BundleError.Denied(f"[Errno 13] Permission denied: '{quoted}'") }
  let head = match program.read_bytes() {
    Ok(found) => found.slice(0, 2).utf8() ?? ""
    Err(_) => ""
  }
  if head == "#!" { return sync_bundles.BundleError.Missing(f"[Errno 2] No such file or directory: '{quoted}'") }
  sync_bundles.BundleError.Format(f"[Errno 8] Exec format error: '{quoted}'")
}

proc launch(site: sync_locked.Site, argv: List[Str], extra: Map[Bytes], capture: Bool) -> Result[Ran, Error] {
  let search = search_path(site)?
  let named = argv[0]
  let program = if named.find("/") != null { Path(named) } else if let found = on_path(search, named) { found } else {
    return Err(sync_bundles.BundleError.Missing(f"[Errno 2] No such file or directory: '{named}'"))
  }
  let overrides = extra.set("PATH", bytes.from_text(search))
  if !capture {
    let status = if site.progress_stderr {
      process.run(process.command_argv("/bin/sh", sync_locked.stderr_redirect_argv(argv), env: overrides))?
    } else {
      process.run(process.command_argv(sync_locked.ENV_PROGRAM, [sync_locked.ENV_PROGRAM, @sync_locked.scrub_argv(argv)], env: overrides))?
    }
    return Err(spawn_failure(program)) when !status.exited() and !status.signaled()
    return Ok(Ran(ok: status.exited_with(0), out: ""))
  }
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let out = fp"{scratch.host_path()?}/stdout"
  let err = fp"{scratch.host_path()?}/stderr"
  let status = process.run(process.command_argv(sync_locked.ENV_PROGRAM, [sync_locked.ENV_PROGRAM, @sync_locked.scrub_argv(argv)], env: overrides, stdout: out, stderr: err))?
  return Err(spawn_failure(program)) when !status.exited() and !status.signaled()
  Ok(Ran(ok: status.exited_with(0), out: out.read_text() ?? ""))
}

proc member_bytes(archive_path: Path, member: Str) -> Result[Bytes?, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let tree = fp"{scratch.host_path()?}/tree"
  tree.mkdir()?
  let extracted = archive.extract(archive_path, tree, .Tar, compression: .Auto, members: [Path(member)], collision: .Replace,
                                  links: .Contained, special: .Refuse)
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

proc archive_names(file: Path, files_only: Bool) -> Result[List[Str], Error] {
  let found: Result[List[Str], Error] = try {
    let entries = archive.list(file, .Tar, compression: .Auto)? |> collect()
    let names: List[Str] = [trim_slashes(entry.path.display()) for entry in entries if entry.kind == .File or !files_only]
    names
  }
  found
}

pure trim_slashes(name: Str) -> Str {
  var text = name
  while text.ends_with("/") {
    text = text[0..text.count_chars() - 1]
  }
  text
}

proc mirror_script(site: sync_locked.Site, tool: Str, artifact: Str, digest: Str, scratch: Path) -> Result[Path, Error] {
  let archive_path = fp"{scratch}/{artifact}.tar.xz"
  if !download_file(f"{MIRROR_BASE}/{artifact}.tar.xz", archive_path) {
    return Err(sync_locked.skip(site, tool, "the mirror installer is unavailable"))
  }
  return Err(sync_locked.skip(site, tool, "the mirror installer checksum mismatch")) when hash.sha256(archive_path)?.hex() != digest
  let member = if let found = member_bytes(archive_path, "install.sh")? { found } else {
    return Err(sync_locked.skip(site, tool, "the mirror installer archive is missing install.sh"))
  }
  let script = fp"{scratch}/install.sh"
  script.write(member, mode: 384)?
  Ok(script)
}

proc file_type(site: sync_locked.Site, location: Path) -> Result[Str, Error] {
  if on_path(search_path(site)?, "file") == null { return Ok("") }
  let ran = launch(site, ["file", "-b", location.display()], {}, true)?
  Ok(if ran.ok { ran.out.trim() } else { "" })
}

proc legacy_binary(site: sync_locked.Site, name: Str) -> Result[Bool, Error] {
  let launcher = fp"{site.dest}/{name}"
  if (launcher.is_symlink() ?? false) or !sync_locked.followed_file(launcher) or !sync_locked.followed_file(fp"{site.state}/{name}") {
    return Ok(false)
  }
  let kind = file_type(site, launcher)?
  Ok(kind.starts_with("Mach-O ") or kind.starts_with("ELF "))
}

# Google's official musl-labelled CLI feed is separate from the GitHub
# release assets. Do not fall back to the dynamically linked glibc build.
proc install_antigravity_musl(site: sync_locked.Site) -> Result[sync_locked.Effect, Error] {
  let tool = "antigravity"
  let arch = arch_of(site)
  let platform = if arch == "x86_64" { "linux_amd64_musl" } else if arch == "aarch64" { "linux_arm64_musl" } else { "" }
  return Err(sync_locked.skip(site, tool, "no musl CLI for this architecture")) when platform == ""
  let endpoint = f"https://antigravity-cli-auto-updater-974169037036.us-central1.run.app/manifests/{platform}.json"
  let response = match sync_fetch.get(endpoint, 65536) {
    Ok(found) => found
    Err(_) => { return Err(sync_locked.skip(site, tool, "official musl manifest is unavailable")) }
  }
  let manifest = json.decode(response.body.utf8() ?? "")?.require(Map[Any])?
  let url = manifest.get("url")?.require(Str)?
  let expected = manifest.get("sha512")?.require(Str)?
  let file_arch = if arch == "x86_64" { "x64" } else { "arm64" }
  let prefix = "https://storage.googleapis.com/antigravity-public/antigravity-cli/"
  if !url.starts_with(prefix) or !url.ends_with(f"/cli_linux_{file_arch}_musl.tar.gz") or url.find("-musl/") == null {
    return Err(sync_locked.skip(site, tool, "manifest does not identify an official musl archive"))
  }
  return Err(sync_locked.skip(site, tool, "invalid musl archive SHA512")) when !regex.compile("^[0-9a-f]{128}$")?.matches(expected)
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let base = scratch.host_path()?
  let packed = fp"{base}/agy.tar.gz"
  sync_locked.fetching(site, f"Downloading Antigravity CLI ({platform}) ...")
  return Err(sync_locked.skip(site, tool, "musl archive download failed")) when !download_file(url, packed)
  return Err(sync_locked.skip(site, tool, "musl archive checksum mismatch")) when hash.digest_file(packed, "sha512")?.hex() != expected
  let names = archive_names(packed, false) ?? []
  let candidates = [name for name in names if name in ["antigravity", "./antigravity", "agy", "./agy"]]
  return Err(sync_locked.skip(site, tool, "musl archive must contain exactly one CLI binary")) when candidates.len() != 1
  let member = if let found = member_bytes(packed, candidates[0])? { found } else {
    return Err(sync_locked.skip(site, tool, "could not extract musl CLI"))
  }
  return Err(sync_locked.skip(site, tool, "musl CLI is not ELF")) when member.len() < 4 or member.slice(0, 4).hex() != "7f454c46"
  let destination = fp"{site.dest}/agy"
  return Err(sync_locked.skip(site, tool, f"{destination} already exists")) when sync_locked.lexists(destination)
  let staged = fs.temp_sibling(destination)?
  defer { if sync_locked.lexists(staged) { staged.unlink()? } }
  staged.write(member, mode: 0o755)?
  let search = search_path(site)?
  let reader = if on_path(search, "readelf") != null { "readelf" } else if on_path(search, "llvm-readelf") != null { "llvm-readelf" } else { "" }
  if reader != "" {
    let inspected = launch(site, [reader, "-l", "-d", staged.display()], {LC_ALL: bytes.from_text("C")}, true)?
    if !inspected.ok or inspected.out.find("INTERP") != null or inspected.out.find("(NEEDED)") != null {
      return Err(sync_locked.skip(site, tool, "musl CLI has external dynamic dependencies or invalid ELF"))
    }
  }
  let private_home = fp"{base}/home"
  private_home.mkdir()?
  let version = launch(site, [staged.display(), "--version"], {HOME: bytes.from_text(private_home.display())}, true)?
  return Err(sync_locked.skip(site, tool, "musl CLI failed its version smoke test")) when !version.ok
  let claim = sync_locked.owned("F", destination)
  sync_locked.intend(site, [claim])?
  staged.rename(to: destination, overwrite: false)?
  sync_locked.ok(site, f"Installed Antigravity CLI ({destination})")
  Ok(sync_locked.Effect(claims: [claim], removed: [], changed: true))
}

proc install_antigravity(site: sync_locked.Site) -> Result[sync_locked.Effect, Error] {
  if installed(site, "agy") {
    sync_locked.current(site, "agy is installed")
    return Ok(sync_locked.UNCHANGED)
  }
  if site.platform == "linux" and sync_inventory.host(site.platform, arch_of(site), site.home)?.musl {
    return install_antigravity_musl(site)
  }
  sync_locked.fetching(site, "Installing Antigravity CLI ...")
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let base = scratch.host_path()?
  let script = mirror_script(site, "antigravity", "antigravity-install", ANTIGRAVITY_SCRIPT, base)?
  let agy_home = fp"{base}/home"
  agy_home.mkdir()?
  let ran = launch(site, ["bash", script.display(), "--dir", site.dest.display()], {HOME: bytes.from_text(agy_home.display())}, false)?
  agy_home.remove()?
  script.unlink()?
  if !ran.ok { return Err(sync_locked.skip(site, "antigravity", "official installer failed")) }
  if !installed(site, "agy") {
    return Err(sync_locked.skip(site, "antigravity", f"official installer did not install {site.dest}/agy"))
  }
  let setup = launch(site, [fp"{site.dest}/agy".display(), "install", "--dir", site.dest.display(), "--skip-aliases", "--skip-path"], {}, false)?
  if !setup.ok { return Err(sync_locked.skip(site, "antigravity", "official setup failed")) }
  sync_locked.ok(site, f"Installed Antigravity CLI ({site.dest}/agy)")
  Ok(sync_locked.Effect(claims: [sync_locked.owned("F", fp"{site.dest}/agy")], removed: [], changed: true))
}

proc install_muse(site: sync_locked.Site) -> Result[sync_locked.Effect, Error] {
  let launcher = fp"{site.dest}/muse"
  let present = installed(site, "muse")
  let legacy = if present { legacy_binary(site, "muse")? } else { false }
  if present and !legacy {
    if sync_locked.followed_file(launcher) and !(launcher.is_symlink() ?? false) and sync_locked.followed_file(fp"{site.state}/muse")
       and on_path(search_path(site)?, "file") == null {
      sync_locked.warn(site, "Warning: file is required to identify the existing Muse launcher; keeping it")
    }
    sync_locked.current(site, "muse is installed")
    return Ok(sync_locked.UNCHANGED)
  }
  sync_locked.fetching(site, "Installing Muse Code launcher ...")
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let script = mirror_script(site, "muse", "muse-install", MUSE_SCRIPT, scratch.host_path()?)?
  let ran = launch(site, ["bash", script.display()], {MUSE_INSTALL_DIR: bytes.from_text(site.dest.display()), MUSE_NO_MODIFY_PATH: bytes.from_text("1")}, false)?
  script.unlink()?
  if !ran.ok { return Err(sync_locked.skip(site, "muse", "official installer failed")) }
  if !installed(site, "muse") {
    return Err(sync_locked.skip(site, "muse", f"official installer did not install {site.dest}/muse"))
  }
  let record = fp"{site.state}/muse"
  if sync_locked.lexists(record) { record.unlink()? }
  var claims = [sync_locked.owned("F", launcher)]
  let version_file = fp"{site.dest}/.muse-version"
  let version = match version_file.read_text() {
    Ok(found) => found.trim(),
    Err(_) => ""
  }
  if regex.compile("^[0-9]+\\.[0-9]+\\.[0-9]+-R[0-9]+(\\.[0-9]+)?$")?.matches(version) {
    let payload = fp"{site.dest}/muse-bin-{version}"
    if sync_locked.followed_file(payload) { claims = claims.push(sync_locked.owned("F", payload)) }
  }
  for sidecar in [version_file, fp"{site.dest}/.muse-release-info.json"] {
    if sync_locked.followed_file(sidecar) { claims = claims.push(sync_locked.owned("F", sidecar)) }
  }
  sync_locked.ok(site, f"Installed Muse Code launcher ({site.dest}/muse)")
  Ok(sync_locked.Effect(claims: claims, removed: [], changed: true))
}

const FX_VERSION = "0.0.21"

pure fx_platform(platform: Str, arch: Str) -> Str {
  match f"{platform}/{arch}" {
    "darwin/aarch64" => "aarch64-apple-darwin"
    "linux/aarch64" => "aarch64-unknown-linux-musl"
    "linux/x86_64" => "x86_64-unknown-linux-musl"
    else => ""
  }
}

proc fx_binary(site: sync_locked.Site) -> Result[sync_locked.Effect, Error] {
  let arch = arch_of(site)
  let target = fx_platform(site.platform, arch)
  if target == "" { return Err(sync_locked.skip(site, "fx", f"no upstream binary for {site.platform}/{arch}")) }
  let fx = fp"{site.dest}/fx"
  if sync_locked.lexists(fx) {
    if (fx.is_symlink() ?? false) or !sync_locked.followed_file(fx) or !sync_locked.followed_file(fp"{site.state}/fx") {
      return Err(sync_locked.skip(site, "fx", f"{fx} already exists outside dl management"))
    }
  }
  let asset = f"fx-{FX_VERSION}-{target}.tar.xz"
  var pinned_tag = ""
  var pinned_sha = ""
  if let held = sync_locked.pinned_release(site, "fx")? {
    if held.repository != "laputa-systems/fx" {
      return Err(sync_locked.skip(site, "fx", f"build.pin.json pins fx to {held.repository}, not laputa-systems/fx"))
    }
    let wanted = match held.assets.get(site.triple) {
      Ok(found) => found
      Err(_) => { return Err(sync_locked.skip(site, "fx", f"build.pin.json pins no {site.triple} asset for fx")) }
    }
    if wanted.name != asset {
      return Err(sync_locked.skip(site, "fx", f"pinned fx release {held.tag} lists {wanted.name}, not {asset}"))
    }
    pinned_tag = held.tag
    pinned_sha = wanted.sha256
  }
  var tag = pinned_tag
  if tag == "" {
    let choice = sync_release.newest_complete(site, "fx", "laputa-systems/fx", "release-", [asset])?
    return unchecked(site, "fx", "no release found") when choice.examined.len() == 0
    return unchecked(site, "fx", sync_release.unavailable(site, asset, choice)) when choice.tag == ""
    tag = choice.tag
  }
  let base = f"https://github.com/laputa-systems/fx/releases/download/{tag}"
  var expected = pinned_sha
  if expected == "" {
    let sums = if let found = download(f"{base}/SHA256SUMS") { found } else {
      return unchecked(site, "fx", "SHA256SUMS download failed")
    }
    expected = sync_release.sums_for(sums.utf8() ?? "", asset)
  }
  if expected.count_chars() != 64 or !regex.compile("^[0-9a-fA-F]*$")?.matches(expected) {
    return unchecked(site, "fx", f"{asset} checksum is invalid")
  }
  let record = f"{tag}:{expected}"
  if is_current(site, "fx", record) {
    sync_locked.current(site, f"fx is current ({tag})")
    return Ok(sync_locked.Effect(claims: current_claims(site, "fx"), removed: [], changed: false))
  }
  sync_locked.fetching(site, f"Downloading fx {tag} ({target}) ...")
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let archive_path = fp"{scratch.host_path()?}/{asset}"
  if !download_file(f"{base}/{asset}", archive_path) {
    let held = if pinned_tag != "" { f"; pinned release {tag}: {sync_release.holds(base)}" } else { "" }
    return Err(sync_locked.skip(site, "fx", f"{asset} download failed{held}"))
  }
  return Err(sync_locked.skip(site, "fx", f"{asset} checksum mismatch")) when hash.sha256(archive_path)?.hex() != expected
  let names = archive_names(archive_path, false) ?? []
  let stem = asset[0..asset.count_chars() - 7]
  let member_name = f"{stem}/bin/fx"
  if [name for name in names if name == member_name].len() != 1 {
    return Err(sync_locked.skip(site, "fx", f"{asset} does not contain exactly one fx binary"))
  }
  let member = if let found = member_bytes(archive_path, member_name)? { found } else {
    return Err(sync_locked.skip(site, "fx", f"{asset} could not extract fx"))
  }
  return Err(sync_locked.skip(site, "fx", f"{asset} could not extract fx")) when member.len() == 0
  let staged = fs.temp_sibling(fx)?
  staged.write(member, mode: 384)?
  if site.platform == "darwin" {
    let verified = launch(site, ["codesign", "--verify", "--strict", staged.display()], {}, false)?
    if !verified.ok {
      staged.unlink()?
      return Err(sync_locked.skip(site, "fx", f"{asset} signature verification failed"))
    }
  }
  staged.chmod(457)?
  sync_locked.intend(site, [sync_locked.owned("F", fx)])?
  staged.rename(to: fx, overwrite: true)?
  let recorded = sync_locked.write_state(site, "fx", record)?
  sync_locked.ok(site, f"Installed {fx} ({tag})")
  Ok(sync_locked.Effect(claims: [sync_locked.owned("F", fx), recorded], removed: [], changed: true))
}

pure same_tokens(left: List[sync_json_text.Token], right: List[sync_json_text.Token]) -> Bool {
  if left.len() != right.len() { return false }
  var index = 0
  while index < left.len() {
    if left[index].kind != right[index].kind or left[index].text != right[index].text { return false }
    index += 1
  }
  true
}

const RETIRED_FX_CONTRIBUTOR = "meta/muse-spark-1.3-contributor"

proc merge_settings(found: List[sync_json_text.Token], desired: List[sync_json_text.Token]) -> Result[Merged, Error] {
  var merged = found
  var changed = false
  for member in sync_json_text.members(desired, 0) {
    let value = desired[member.value..member.end]
    let existing = sync_json_text.lookup(merged, 0, member.key)
    let nested = if let at = existing { merged[at].kind == "{" and desired[member.value].kind == "{" } else { false }
    if nested {
      let at = existing ?? 0
      for inner in sync_json_text.members(desired, member.value) {
        let inner_value = desired[inner.value..inner.end]
        let held = sync_json_text.lookup(merged, at, inner.key)
        if let place = held {
          if !same_tokens(merged[place..sync_json_text.value_end(merged, place)], inner_value) { changed = true }
        } else {
          changed = true
        }
        merged = sync_json_text.set_member(merged, at, inner.key, inner_value)
      }
    } else {
      if let at = existing {
        if !same_tokens(merged[at..sync_json_text.value_end(merged, at)], value) { changed = true }
      } else {
        changed = true
      }
      merged = sync_json_text.set_member(merged, 0, member.key, value)
    }
  }
  if let review = sync_json_text.lookup(merged, 0, "review_model") {
    if merged[review].kind == "str" and merged[review].text == RETIRED_FX_CONTRIBUTOR {
      merged = sync_json_text.remove_member(merged, 0, "review_model")
      changed = true
    }
  }
  if let models = sync_json_text.lookup(merged, 0, "models") {
    if merged[models].kind == "{" {
      if let gateway = sync_json_text.lookup(merged, models, "gateway") {
        if merged[gateway].kind == "str" and merged[gateway].text == RETIRED_FX_CONTRIBUTOR {
          merged = sync_json_text.remove_member(merged, models, "gateway")
          changed = true
        }
      }
    }
  }
  Ok(Merged(found: merged, changed: changed))
}

proc fx_settings(site: sync_locked.Site, root: Path) -> Result[Bool, Error] {
  let desired = sync_json_text.tokens(fp"{root}/tools/sync/fx-settings.json".read_text()?)?
  let folder = fp"{site.home}/.fx"
  let settings_file = fp"{folder}/settings.json"
  if !(folder.is_dir() ?? false) {
    return Err(AppError.Exists(f"[Errno 17] File exists: '{folder}'")) when sync_locked.lexists(folder)
    folder.mkdir()?
    sync_ownership.make_private(folder)?
  }
  var text = "{}"
  if settings_file.is_symlink() ?? false {
    settings_file.unlink()?
  } else if sync_locked.followed_file(settings_file) {
    let raw = settings_file.read_text()?
    if raw != "" { text = raw }
  }
  let found = match sync_json_text.tokens(text) {
    Ok(parsed) => parsed
    Err(_) => {
      sync_locked.warn(site, f"Warning: {settings_file} is not valid JSON; fx settings left unchanged")
      return Ok(false)
    }
  }
  return Err(AppError.Value(f"{settings_file} does not hold a JSON object")) when found[0].kind != "{"
  let merged = merge_settings(found, desired)?
  if sync_locked.followed_file(settings_file) and !merged.changed { return Ok(false) }
  let staged = fp"{folder}/.settings.json.{process.current_pid()?}"
  staged.write(sync_json_text.render(merged.found, true)? + "\n", mode: 384)?
  match staged.rename(to: settings_file, overwrite: true) {
    Ok(_) => {}
    Err(failure) => {
      return Err(AppError.IsDirectory(f"[Errno 21] Is a directory: '{staged}' -> '{settings_file}'")) when failure.errno == 21
      return Err(failure)
    }
  }
  sync_locked.ok(site, f"Wrote {settings_file}")
  Ok(true)
}

proc install_fx(site: sync_locked.Site, root: Path) -> Result[sync_locked.Effect, Error] {
  let binary = fx_binary(site)
  let wrote = if sync_locked.followed_file(fp"{site.dest}/fx") { fx_settings(site, root)? } else { false }
  let effect = binary?
  Ok(sync_locked.Effect(claims: effect.claims, removed: [], changed: effect.changed or wrote))
}

proc leave_staged(root: Path, staged: Path, tool: Str) -> Result[Unit, Error] {
  let suffix = staged.basename().replace(".tmp", with: "")
  staged.rename(to: fp"{root}/.{tool}.{suffix}", overwrite: false)
}

type AppSpec = {repository: Str, bundle: Str, binary: Str, asset: Str, expected_id: Str, tar: Bool, env: Str}

pure app_spec(tool: Str) -> AppSpec? {
  match tool {
    "view" => AppSpec(repository: "joshuarli/view", bundle: "View.app", binary: "view", asset: VIEW_ASSET, expected_id: VIEW_BUNDLE_ID, tar: true, env: "SYNC_APPLICATIONS_DIR")
    "xtty" => AppSpec(repository: "laputa-systems/xtty", bundle: "XTTY.app", binary: "xtty", asset: XTTY_ASSET, expected_id: XTTY_BUNDLE_ID, tar: true, env: "SYNC_APPLICATIONS_DIR")
    "ghostty-custom" => AppSpec(repository: "joshuarli/ghostty", bundle: "Ghostty Custom.app", binary: "ghostty", asset: GHOSTTY_ASSET, expected_id: GHOSTTY_BUNDLE_ID, tar: false, env: "GHOSTTY_APPLICATIONS_DIR")
    else => null
  }
}

proc detach_and_remove(site: sync_locked.Site, mountpoint: Path) -> Result[Unit, Error] {
  let _ = launch(site, ["hdiutil", "detach", mountpoint.display()], {}, false)?
  match mountpoint.remove(missing_ok: true) {
    Ok(_) => {}
    Err(_) => {}
  }
  Ok()
}

proc copy_application(site: sync_locked.Site, image: Path, mountpoint: Path, staged_app: Path, binary: Str) -> Result[Str, Error> {
  let attached = launch(site, ["hdiutil", "attach", "-nobrowse", "-mountpoint", mountpoint.display(), image.display()], {}, true)?
  return Ok("release image is invalid") when !attached.ok
  let copied = launch(site, ["ditto", fp"{mountpoint}/{staged_app.basename()}".display(), staged_app.display()], {}, false)?
  if !copied.ok or !sync_locked.followed_file(fp"{staged_app}/Contents/MacOS/{binary}") { return Ok("release archive is invalid") }
  Ok("")
}

proc extract_application(site: sync_locked.Site, archive_path: Path, staged: Path, spec: AppSpec) -> Result[Str, Error> {
  match archive.extract(archive_path, staged, .Tar, compression: .Auto, collision: .Replace, links: .Contained, special: .Refuse) {
    Ok(_) => {}
    Err(failure) => {
      let unreadable = failure is ArchiveError.Corrupt or failure is ArchiveError.Truncated
      let bad = "member name is absolute" in failure.message or "member name contains `..`" in failure.message
      if unreadable or bad { return Ok(f"{spec.asset} contains an invalid path") }
      return Ok(f"{spec.asset} could not be extracted")
    }
  }
  let staged_app = fp"{staged}/{spec.bundle}"
  if !sync_locked.followed_dir(staged_app) or (staged_app.is_symlink() ?? false) or !sync_locked.followed_file(fp"{staged_app}/Contents/MacOS/{spec.binary}") {
    return Ok("release archive is invalid")
  }
  Ok("")
}

proc install_terminal(site: sync_locked.Site, tool: Str) -> Result[sync_locked.Effect, Error> {
  let spec = if let found = app_spec(tool) { found } else { return Err(sync_locked.skip(site, tool, "not an application tool")) }
  var asset = spec.asset
  var tar = spec.tar
  if site.platform != "darwin" { return Err(sync_locked.skip(site, tool, "macOS only")) }
  if arch_of(site) != "aarch64" { return Err(sync_locked.skip(site, tool, "only aarch64 prereleases are published")) }
  var pinned_tag = ""
  var pinned_sha = ""
  if let held = sync_locked.pinned_release(site, tool)? {
    if held.repository != spec.repository {
      return Err(sync_locked.skip(site, tool, f"build.pin.json pins {tool} to {held.repository}, not {spec.repository}"))
    }
    let wanted = match held.assets.get(site.triple) {
      Ok(found) => found
      Err(_) => { return Err(sync_locked.skip(site, tool, f"build.pin.json pins no {site.triple} asset for {tool}")) }
    }
    if wanted.name == spec.asset {
      pinned_tag = held.tag
      pinned_sha = wanted.sha256
    } else if tool == "xtty" and wanted.name.ends_with(".dmg") {
      # The pinned XTTY release still ships a disk image until a tar.xz release is published.
      pinned_tag = held.tag
      pinned_sha = wanted.sha256
      asset = wanted.name
      tar = false
    } else {
      return Err(sync_locked.skip(site, tool, f"pinned {tool} release {held.tag} lists {wanted.name}, not {asset}"))
    }
  }
  var tag = pinned_tag
  if tag == "" {
    let choice = sync_release.newest_complete(site, tool, spec.repository, "release-", [asset])?
    return unchecked(site, tool, "no prerelease found") when choice.examined.len() == 0
    return unchecked(site, tool, sync_release.unavailable(site, asset, choice)) when choice.tag == ""
    tag = choice.tag
  }
  let base = f"https://github.com/{spec.repository}/releases/download/{tag}"
  let url = f"{base}/{asset}"
  let record = sync_release.asset_record(url)?
  if record == "" {
    return unchecked(site, tool, f"{asset} is not available in {tag}; pinned release {tag}: {sync_release.holds(base)}") when pinned_tag != ""
    return unchecked(site, tool, f"{asset} is not available in {tag}")
  }
  let configured = env.get_or(spec.env, "")?
  let apps = Path(if configured == "" { "/Applications" } else { configured })
  let app = fp"{apps}/{spec.bundle}"
  let executable = fp"{app}/Contents/MacOS/{spec.binary}"
  let installed_id = sync_locked.state_text(site, tool)
  let launcher = fp"{site.dest}/{tool}"
  let launcher_target = sync_locked.link_text(launcher)
  let linked = launcher_target == executable.display()
  if (app.is_dir() ?? false) and !(app.is_symlink() ?? false) and installed_id == record and sync_inventory.runnable(executable) and linked {
    sync_locked.current(site, f"{tool} is current ({tag})")
    return Ok(sync_locked.Effect(claims: [sync_locked.owned("D", app), sync_locked.owned("F", launcher), sync_locked.owned("F", fp"{site.state}/{tool}")],
                                 removed: [], changed: false))
  }
  if (app.is_symlink() ?? false) or ((app.exists() ?? false) and installed_id == "") {
    return Err(sync_locked.skip(site, tool, f"existing {app} is not managed by dl"))
  }
  if sync_locked.lexists(launcher) and !linked {
    # A pre-bundle-migration View install left a regular file at the launcher while the
    # owned bundle still sits in /Applications; replace it with the symlink.
    let legacy = tool == "view" and !(launcher.is_symlink() ?? false) and sync_locked.followed_file(launcher)
    if !legacy {
      return Err(sync_locked.skip(site, tool, f"existing {launcher} is not managed by dl"))
    }
  }
  sync_locked.fetching(site, f"Downloading {asset} ({tag}) ...")
  let temporary = env.get_or("TMPDIR", "")?
  let scratch = fs.tempdir_in(Path(if temporary == "" { "/tmp" } else { temporary }))?
  let archive_path = fp"{scratch.host_path()?}/{asset}"
  if !download_file(url, archive_path) { return Err(sync_locked.skip(site, tool, "download failed")) }
  var expected = pinned_sha
  if expected == "" {
    let sums = if let found = download(f"{base}/SHA256SUMS") { found } else {
      return Err(sync_locked.skip(site, tool, "SHA256SUMS download failed"))
    }
    expected = sync_release.sums_for(sums.utf8() ?? "", asset)
  }
  if expected.count_chars() != 64 or hash.sha256(archive_path)?.hex() != expected { return Err(sync_locked.skip(site, tool, "checksum mismatch")) }
  var claims = sync_locked.claim_dirs(site, apps)?
  apps.mkdir(parents: true)?
  let holder = fs.tempdir_in(apps)?
  let staged = holder.host_path()?
  let staged_app = fp"{staged}/{spec.bundle}"
  if tar {
    let problem = extract_application(site, archive_path, staged, spec)?
    if problem != "" {
      leave_staged(apps, staged, tool)?
      return Err(sync_locked.skip(site, tool, problem))
    }
    let _ = launch(site, ["xattr", "-dr", "com.apple.quarantine", staged_app.display()], {}, false)
  } else {
    let mountpoint = fp"{scratch.host_path()?}/mount"
    mountpoint.mkdir()?
    let copied = copy_application(site, archive_path, mountpoint, staged_app, spec.binary)
    detach_and_remove(site, mountpoint)?
    let problem = match copied {
      Ok(found) => found
      Err(failure) => {
        leave_staged(apps, staged, tool)?
        return Err(failure)
      }
    }
    if problem != "" {
      leave_staged(apps, staged, tool)?
      return Err(sync_locked.skip(site, tool, problem))
    }
  }
  archive_path.unlink()?
  let identified = launch(site, ["plutil", "-extract", "CFBundleIdentifier", "raw", "-o", "-", fp"{staged_app}/Contents/Info.plist".display()], {}, true)
  let bundle_id = match identified {
    Ok(ran) => ran.out.trim()
    Err(failure) => {
      leave_staged(apps, staged, tool)?
      return Err(failure)
    }
  }
  if bundle_id != spec.expected_id {
    leave_staged(apps, staged, tool)?
    return Err(sync_locked.skip(site, tool, f"bundle id {if bundle_id == "" { "unknown" } else { bundle_id }} does not match {spec.expected_id}"))
  }
  var previous: Path? = null
  if app.is_dir() ?? false {
    let reserved = fs.tempdir_in(apps)?
    let name = reserved.host_path()?
    reserved.close()?
    match app.rename(to: name, overwrite: false) {
      Ok(_) => { previous = name }
      Err(_) => {
        leave_staged(apps, staged, tool)?
        return Err(sync_locked.skip(site, tool, "cannot move previous application"))
      }
    }
  }
  match staged_app.rename(to: app, overwrite: false) {
    Ok(_) => {}
    Err(_) => {
      if let held = previous { held.rename(to: app, overwrite: false)? }
      leave_staged(apps, staged, tool)?
      return Err(sync_locked.skip(site, tool, "cannot install application"))
    }
  }
  match staged.remove(missing_ok: true) {
    Ok(_) => {}
    Err(_) => {}
  }
  if let held = previous {
    match held.remove(missing_ok: true) {
      Ok(_) => {}
      Err(_) => {}
    }
  }
  if !linked { sync_locked.link_claimed(site, launcher, executable.display())? }
  let recorded = sync_locked.write_state(site, tool, record)?
  sync_locked.ok(site, f"Installed {app} ({tag})")
  claims = claims + [sync_locked.owned("D", app), sync_locked.owned("F", launcher), recorded]
  Ok(sync_locked.Effect(claims: claims, removed: [], changed: true))
}

pure strerror(errno: Int) -> Str {
  match errno {
    2 => "No such file or directory"
    13 => "Permission denied"
    17 => "File exists"
    20 => "Not a directory"
    21 => "Is a directory"
    else => "Unknown error"
  }
}

pure os_text(failure: Error, location: Path) -> Str {
  let code = failure.errno ?? 0
  f"[Errno {code}] {strerror(code)}: '{location}'"
}

proc directory_problem(directory: Path) -> Result[Str?, Error] {
  let resolved = match directory.resolve() {
    Ok(found) => found
    Err(failure) => { return Ok(f"cannot inspect helper directory: {os_text(failure, directory)}") }
  }
  let euid = unix.id()?.euid
  var cursor = resolved
  while true {
    let stat = match fs.stat(cursor, follow_symlinks: true) {
      Ok(found) => found
      Err(failure) => { return Ok(f"cannot inspect helper directory: {os_text(failure, cursor)}") }
    }
    if stat.kind != "dir" or (stat.uid != 0 and stat.uid != euid) or (stat.mode.bit_and(18) != 0 and stat.mode.bit_and(512) == 0) {
      return Ok(f"{cursor} must be root/user-owned and not group/world-writable (except sticky directories)")
    }
    if cursor.parent() == cursor { break }
    cursor = cursor.parent()
  }
  Ok(null)
}

## The reason an installed agent-desktop CLI and its helper are not a trustworthy bundle, or null.
export proc bundle_problem(binary: Path) -> Result[Str?, Error] {
  let resolved = match binary.resolve() {
    Ok(found) => found
    Err(failure) => { return Ok(f"cannot inspect agent-desktop bundle: {os_text(failure, binary)}") }
  }
  if !sync_inventory.runnable(resolved) { return Ok(f"{resolved} is not an executable CLI") }
  let helper = fp"{resolved.parent()}/{DESKTOP_HELPER}"
  let info = match fs.stat(helper, follow_symlinks: false) {
    Ok(found) => found
    Err(failure) => { return Ok(f"cannot inspect agent-desktop bundle: {os_text(failure, helper)}") }
  }
  if info.kind != "file" or info.uid != unix.id()?.euid or info.nlink != 1 or info.mode.bit_and(18) != 0 or info.mode.bit_and(73) == 0 {
    return Ok(f"{helper} must be an owner-matched executable regular file with one link and no group/world writes")
  }
  directory_problem(helper.parent())
}

proc desktop_record(site: sync_locked.Site) -> Result[Desktop, Error] {
  let none = Desktop(managed: false, claims: [])
  let record = sync_locked.state_text(site, "agent-desktop")
  return Ok(none) when !regex.compile("^v[0-9]+\\.[0-9]+\\.[0-9]+:[0-9a-f]{64}$")?.matches(record)
  let parts = record.split(":")
  let root = fp"{site.data}/agent-desktop-native"
  let release = fp"{root}/releases/{parts[0]}-{parts[1][0..12]}"
  let current = fp"{root}/current"
  let launcher = fp"{site.dest}/agent-desktop"
  for item in [root, fp"{root}/releases", release, fp"{release}/bin", fp"{release}/bin/agent-desktop"] {
    return Ok(none) when item.is_symlink() ?? false
  }
  return Ok(none) when !(current.is_symlink() ?? false) or sync_locked.link_text(current) != release.display()
  return Ok(none) when !(launcher.is_symlink() ?? false) or sync_locked.link_text(launcher) != fp"{current}/bin/agent-desktop".display()
  if let _ = bundle_problem(fp"{release}/bin/agent-desktop")? { return Ok(none) }
  Ok(Desktop(managed: true, claims: [sync_locked.owned("D", release), sync_locked.owned("F", launcher), sync_locked.owned("F", current),
                                     sync_locked.owned("F", fp"{site.state}/agent-desktop")]))
}

proc mac_version(site: sync_locked.Site) -> Str {
  match launch(site, ["sw_vers", "-productVersion"], {}, true) {
    Ok(ran) => if ran.ok { ran.out.trim() } else { "" }
    Err(_) => ""
  }
}

proc listed_asset(document: Map[Any], wanted: Str) -> Result[Str?, Error] {
  let assets = document.get("assets")?.require(List[Any])?
  for item in assets {
    let entry = item.require(Map[Any])?
    let name = entry.get("name")?
    let matched = match name.require(Str) {
      Ok(text) => text == wanted
      Err(_) => false
    }
    if !matched { continue }
    return Ok(entry.get("digest")?.require(Str) ?? "")
  }
  Err(sync_locked.InstallError.Skip("no matching asset"))
}

proc desktop_release(site: sync_locked.Site, arch: Str) -> Result[Release?, Error] {
  var pinned_tag = ""
  var pinned_sha = ""
  if let held = sync_locked.pinned_release(site, "agent-desktop")? {
    if held.repository != "vercel-labs/agent-desktop" {
      return Err(sync_locked.skip(site, "agent-desktop", f"build.pin.json pins agent-desktop to {held.repository}, not vercel-labs/agent-desktop"))
    }
    let wanted = match held.assets.get(site.triple) {
      Ok(found) => found
      Err(_) => { return Err(sync_locked.skip(site, "agent-desktop", f"build.pin.json pins no {site.triple} asset for agent-desktop")) }
    }
    pinned_tag = held.tag
    pinned_sha = wanted.sha256
  }
  let chosen = if pinned_tag != "" { pinned_tag } else {
    sync_release.newest_stable(sync_release.read_text("https://github.com/vercel-labs/agent-desktop/releases.atom")?)?
  }
  return Ok(null) when chosen == ""
  let decoded = match json.decode(sync_release.read_text(f"https://api.github.com/repos/vercel-labs/agent-desktop/releases/tags/{chosen}")?) {
    Ok(found) => found
    Err(_) => { return Ok(null) }
  }
  let document = match decoded.require(Map[Any]) {
    Ok(found) => found
    Err(_) => { return Ok(null) }
  }
  let tag = match document.get("tag_name") {
    Ok(found) => found.require(Str) ?? ""
    Err(_) => ""
  }
  return Ok(null) when !regex.compile("^v[0-9]+\\.[0-9]+\\.[0-9]+$")?.matches(tag)
  let digest = match listed_asset(document, f"agent-desktop-{tag}-{arch}-apple-darwin.tar.gz") {
    Ok(found) => found ?? ""
    Err(_) => { return Ok(null) }
  }
  let at = if let found = digest.find(":") { found } else { return Ok(null) }
  let expected = digest[at + 1..digest.count_chars()]
  return Ok(null) when digest[0..at] != "sha256" or !regex.compile("^[0-9a-f]{64}$")?.matches(expected)
  if pinned_sha != "" and expected != pinned_sha {
    return Err(sync_locked.skip(site, "agent-desktop", f"pinned agent-desktop release {tag} lists a digest other than the pinned asset"))
  }
  Ok(Release(tag: tag, expected: expected))
}

proc prepare_directory(site: sync_locked.Site, directory: Path) -> Result[Unit, Error] {
  var missing: List[Path] = []
  for claim in sync_locked.claim_dirs(site, directory)? {
    missing = missing.push(claim.path)
  }
  var position = missing.len()
  while position > 0 {
    position -= 1
    missing[position].mkdir()?
    sync_ownership.make_private(missing[position])?
  }
  if let problem = directory_problem(directory)? {
    return Err(sync_locked.skip(site, "agent-desktop", problem))
  }
  Ok()
}

pure failure_text(failure: Error, location: Path) -> Str {
  if failure.errno == null { failure.message } else { os_text(failure, location) }
}

proc remember(location: Path) -> Prior {
  if location.is_symlink() ?? false { return Prior(path: location, kind: "link", text: sync_locked.link_text(location)) }
  if sync_locked.lexists(location) { return Prior(path: location, kind: "file", text: location.read_text() ?? "") }
  Prior(path: location, kind: "none", text: "")
}

proc restore(prior: Prior) -> Result[Unit, Error] {
  if prior.kind == "none" {
    if sync_locked.lexists(prior.path) { prior.path.unlink()? }
    return Ok()
  }
  if prior.kind == "link" { return sync_locked.link_symlink(prior.path, prior.text) }
  prior.path.write_atomic(prior.text)
}

proc switch_links(site: sync_locked.Site, plan: Plan, launcher: Path) -> Result[Unit, Error] {
  match sync_locked.link_claimed(site, plan.current, plan.release_dir.display()) {
    Ok(_) => {}
    Err(_) => { return Err(AppError.Value(f"could not switch {plan.current}")) }
  }
  sync_locked.link_claimed(site, launcher, fp"{plan.current}/bin/agent-desktop".display())?
  let _ = sync_locked.write_state(site, "agent-desktop", plan.record)?
  Ok()
}

proc stage_beside(location: Path) -> Result[FsRoot, Error] {
  match fs.open_root(location.parent()) {
    Ok(parent) => parent.tempdir(prefix: ".agent-desktop-activate.")
    Err(failure) => Err(failure)
  }
}

proc activate_desktop(site: sync_locked.Site, plan: Plan) -> Result[Unit, Error] {
  let launcher = fp"{site.dest}/agent-desktop"
  let state_file = fp"{site.state}/agent-desktop"
  var priors: List[Prior] = []
  var stages: List[FsRoot] = []
  for location in [plan.current, launcher, state_file] {
    match stage_beside(location) {
      Ok(stage) => { stages = stages.push(stage) }
      Err(failure) => {
        let named = fp"{location.parent()}/.agent-desktop-activate.stage"
        return Err(sync_locked.skip(site, "agent-desktop", f"activation failed; previous install restored: {failure_text(failure, named)}"))
      }
    }
    priors = priors.push(remember(location))
  }
  match switch_links(site, plan, launcher) {
    Ok(_) => { return Ok() }
    Err(failure) => {
      var problems: List[Str] = []
      var position = priors.len()
      while position > 0 {
        position -= 1
        match restore(priors[position]) {
          Ok(_) => {}
          Err(second) => { problems = problems.push(f"{priors[position].path}: {second.message}") }
        }
      }
      if problems.len() > 0 {
        return Err(sync_bundles.BundleError.Command("agent-desktop rollback failed: " + problems.join(separator: "; ")))
      }
      return Err(sync_locked.skip(site, "agent-desktop", f"activation failed; previous install restored: {failure_text(failure, plan.current)}"))
    }
  }
}

proc reply_data(ran: Ran) -> Map[Any]? {
  if !ran.ok { return null }
  let decoded = match json.decode(ran.out) {
    Ok(found) => found
    Err(_) => { return null }
  }
  let document = match decoded.require(Map[Any]) {
    Ok(found) => found
    Err(_) => { return null }
  }
  let flag = match document.get("ok") {
    Ok(found) => json.encode(found) ?? ""
    Err(_) => ""
  }
  if flag != "true" { return null }
  match document.get("data") {
    Ok(found) => match found.require(Map[Any]) {
      Ok(data) => data
      Err(_) => null
    }
    Err(_) => null
  }
}

proc reply_text(data: Map[Any], key: Str) -> Str? {
  match data.get(key) {
    Ok(found) => match found.require(Str) {
      Ok(text) => text
      Err(_) => null
    }
    Err(_) => null
  }
}

proc build_desktop(site: sync_locked.Site, plan: Plan) -> Result[Unit, Error] {
  let tool = "agent-desktop"
  let holder = fs.tempdir_in(site.data)?
  let staged = holder.host_path()?
  let archive_path = fp"{staged}/archive.tar.gz"
  sync_locked.fetching(site, f"Downloading agent-desktop {plan.tag} ({plan.asset}) ...")
  if !download_file(f"https://github.com/vercel-labs/agent-desktop/releases/download/{plan.tag}/{plan.asset}", archive_path) {
    return Err(sync_locked.skip(site, tool, f"{plan.asset} download failed"))
  }
  return Err(sync_locked.skip(site, tool, f"{plan.asset} checksum mismatch")) when hash.sha256(archive_path)?.hex() != plan.expected
  let members = archive_names(archive_path, false) ?? []
  let regular = archive_names(archive_path, true) ?? []
  if members.len() != 2 or regular.len() != 2 or "agent-desktop" not in members or DESKTOP_HELPER not in members {
    return Err(sync_locked.skip(site, tool, f"{plan.asset} must contain the CLI and a regular macOS helper"))
  }
  let payload = fp"{staged}/payload"
  let bin = fp"{payload}/bin"
  payload.mkdir()?
  sync_ownership.make_private(payload)?
  bin.mkdir()?
  sync_ownership.make_private(bin)?
  match archive.extract(archive_path, bin, .Tar, compression: .Auto, collision: .Replace, links: .Contained, special: .Refuse) {
    Ok(_) => {}
    Err(_) => { return Err(sync_locked.skip(site, tool, f"{plan.asset} could not be extracted")) }
  }
  for name in ["agent-desktop", DESKTOP_HELPER] {
    fp"{bin}/{name}".chmod(493)?
  }
  let binary = fp"{bin}/agent-desktop"
  if let problem = bundle_problem(binary)? { return Err(sync_locked.skip(site, tool, problem)) }
  let version = plan.tag[1..plan.tag.count_chars()]
  let reported = reply_data(launch(site, [binary.display(), "version"], {}, true)?)
  let valid = if let data = reported {
    reply_text(data, "version") == version and reply_text(data, "os") == "macos" and reply_text(data, "target") == plan.arch
  } else {
    false
  }
  if !valid { return Err(sync_locked.skip(site, tool, f"{plan.asset} does not report version {version} for macos/{plan.arch}")) }
  for skill in [["desktop", "agent-desktop"], ["platform", "agent-desktop-macos"]] {
    let answered = reply_data(launch(site, [binary.display(), "skills", "get", skill[0]], {}, true)?)
    let loaded = if let data = answered {
      let content = reply_text(data, "content") ?? ""
      reply_text(data, "skill") == skill[1] and content.find(f"name: {skill[1]}\n") != null
    } else {
      false
    }
    if !loaded { return Err(sync_locked.skip(site, tool, f"{plan.tag} does not load its built-in {skill[0]} skill")) }
  }
  prepare_directory(site, plan.releases)?
  payload.rename(to: plan.release_dir, overwrite: false)?
  let installed_binary = fp"{plan.release_dir}/bin/agent-desktop"
  if let problem = bundle_problem(installed_binary)? { return Err(sync_locked.skip(site, tool, problem)) }
  activate_desktop(site, plan)
}

proc discard_desktop(plan: Plan, created: List[Path]) {
  if (plan.release_dir.is_dir() ?? false) and !((plan.current.is_symlink() ?? false) and sync_locked.link_text(plan.current) == plan.release_dir.display()) {
    match plan.release_dir.remove() {
      Ok(_) => {}
      Err(_) => {}
    }
  }
  for location in created {
    match location.remove_dir() {
      Ok(_) => {}
      Err(_) => {}
    }
  }
}

proc install_desktop(site: sync_locked.Site) -> Result[sync_locked.Effect, Error] {
  let tool = "agent-desktop"
  let arch = arch_of(site)
  if site.platform != "darwin" or arch != "aarch64" {
    return Err(sync_locked.skip(site, tool, f"desktop installation supports macOS 27+ arm64, not {site.platform}/{arch}"))
  }
  if !sync_release.version_at_least(mac_version(site), "27.0") { return Err(sync_locked.skip(site, tool, "macOS 27 or newer is required")) }
  let root = fp"{site.data}/agent-desktop-native"
  let launcher = fp"{site.dest}/agent-desktop"
  let current = fp"{root}/current"
  let state_file = fp"{site.state}/agent-desktop"
  if (state_file.is_symlink() ?? false) or ((state_file.exists() ?? false) and !sync_locked.followed_file(state_file)) {
    return Err(sync_locked.skip(site, tool, f"{state_file} is not a regular install record"))
  }
  if sync_locked.lexists(launcher) {
    if !sync_locked.followed_file(state_file) or !(launcher.is_symlink() ?? false) or sync_locked.link_text(launcher) != fp"{current}/bin/agent-desktop".display() {
      return Err(sync_locked.skip(site, tool, f"{launcher} already exists outside dl management"))
    }
  }
  if (root.is_symlink() ?? false) or ((root.exists() ?? false) and (!(root.is_dir() ?? false) or !sync_locked.followed_file(state_file))) {
    return Err(sync_locked.skip(site, tool, f"{root} already exists outside dl management"))
  }
  if (current.exists() ?? false) and !(current.is_symlink() ?? false) {
    return Err(sync_locked.skip(site, tool, f"{current} is not a managed link"))
  }
  let managed = desktop_record(site)?
  let found = if let release = desktop_release(site, arch)? { release } else {
    return unchecked(site, tool, "no stable macOS release with a usable SHA-256 digest")
  }
  let tag = found.tag
  if !sync_release.version_at_least(tag[1..tag.count_chars()], "1.3.1") {
    return unchecked(site, tool, f"latest release {tag} is older than the required v1.3.1")
  }
  let record = f"{tag}:{found.expected}"
  if managed.managed and sync_locked.state_text(site, tool) == record {
    sync_locked.current(site, f"agent-desktop is current ({tag}, with macOS helper)")
    return Ok(sync_locked.Effect(claims: managed.claims, removed: [], changed: false))
  }
  let releases = fp"{root}/releases"
  let release_dir = fp"{releases}/{tag}-{found.expected[0..12]}"
  if (releases.is_symlink() ?? false) or ((releases.exists() ?? false) and !(releases.is_dir() ?? false)) {
    return Err(sync_locked.skip(site, tool, f"{releases} is not a directory"))
  }
  if sync_locked.lexists(release_dir) {
    return Err(sync_locked.skip(site, tool, f"{release_dir} already exists but is not a complete current install; move it aside and rerun 'sh sync tools agent-desktop'"))
  }
  let data_claims = sync_locked.claim_dirs(site, site.data)?
  prepare_directory(site, site.data)?
  let tree_claims = sync_locked.claim_dirs(site, releases)?
  var created: List[Path] = []
  for claim in tree_claims {
    if claim.path == releases or claim.path == root { created = created.push(claim.path) }
  }
  let plan = Plan(tag: tag, expected: found.expected, asset: f"agent-desktop-{tag}-{arch}-apple-darwin.tar.gz", arch: arch, root: root,
                  releases: releases, release_dir: release_dir, current: current, record: record)
  match build_desktop(site, plan) {
    Ok(_) => {}
    Err(failure) => {
      discard_desktop(plan, created)
      return Err(failure)
    }
  }
  let recorded = desktop_record(site)?
  let discarded = sync_locked.retain(releases, "^v[0-9]+\\.[0-9]+\\.[0-9]+-[0-9a-f]{12}$", [release_dir.basename()], 1) ?? []
  sync_locked.ok(site, f"Installed agent-desktop {tag} with macOS helper")
  sync_locked.warn(site, "Warning: grant Accessibility and Screen Recording to the launching app in System Settings: run agent-desktop permissions --guide")
  Ok(sync_locked.Effect(claims: data_claims + tree_claims + recorded.claims, removed: discarded, changed: true))
}

## Install one tool; the caller merges the effect's claims under the writer lease when it changed.
export proc install(site: sync_locked.Site, root: Path, tool: Str) -> Result[sync_locked.Effect, Error] {
  site.dest.mkdir(parents: true)?
  site.state.mkdir(parents: true)?
  if tool == "antigravity" or tool == "agy" { return install_antigravity(site) }
  if tool == "muse" { return install_muse(site) }
  if tool == "fx" { return install_fx(site, root) }
  if tool == "agent-desktop" { return install_desktop(site) }
  if tool == "view" or tool == "xtty" { return install_terminal(site, tool) }
  if tool in GHOSTTY_NAMES { return install_terminal(site, "ghostty-custom") }
  Err(sync_locked.skip(site, tool, "not an application tool"))
}
