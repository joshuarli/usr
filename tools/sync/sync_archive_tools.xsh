##! Install the archive-bundle tools sync fetches from GitHub, as Python sync's installer does.

use sync_fetch
use sync_inventory
use sync_locked
use sync_ownership
use sync_release
use sync_release_tools

const MAX_BODY = 4294967296
const MAX_TEXT = 16777216
const SSH_COMMANDS = ["ssh", "ssh-keygen", "ssh-agent", "ssh-add", "sftp", "scp"]
const OXISH_COMMANDS = ["oxish-server", "oxish-session"]
const BCTL_COMMANDS = ["bctl"]
const BCTL_REPOSITORY = "joshuarli/bctl"
const BUILD_REPOSITORY = "laputa-systems/ssh-build"
const BUILD_RELEASE_CANDIDATES = 5
const BUILD_PIN = "build.pin.json"
const CTRS_REPOSITORY = "joshuarli/ctrs"
const CTRS_GUEST_FILES = ["Image", "initramfs.cpio", "data.img"]
const PLAYER_REPOSITORY = "joshuarli/play"
const FFMPEG_REPOSITORY = "laputa-systems/ffmpeg-build"
const FFMPEG_COMMANDS = ["ffmpeg", "ffprobe"]
const FFMPEG_LIBRARIES = ["libavcodec", "libavdevice", "libavfilter", "libavformat", "libavutil", "libswresample", "libswscale"]
const FFMPEG_BUNDLED = ["libva", "libva-drm"]
const FFMPEG_MANIFEST = "share/ffmpeg-build/manifest.json"
const MAX_EXTRACTED_BYTES = 1073741824

## The tools this module installs.
export const TOOLS = ["ssh", "oxish", "bctl", "ctrs", "ffmpeg", "player"]

## Whether this module installs a tool.
export pure supported(platform: Str, tool: Str) -> Bool {
  tool in TOOLS
}

type Own = {ok: Bool, claims: List[sync_ownership.Owned]}
type Release = {tag: Str, asset: Str, version: Str, base: Str, sums: Str}
type Ran = {code: Int, stdout: Str, stderr: Str}
type Asset = {archive: Str, sha256: Str}
type Member = {name: Str, kind: Str, size: Int, link: Str}

error RuntimeArchiveError = Invalid

error FfmpegUnavailable = Missing
type Needed = {name: Str, asset: Asset}
type Spec = {tool: Str, home: Path, commands: List[Str], state_name: Str, in_bin: Bool, asset: Str, url: Str, sums_url: Str, release_dir: Path,
             ok_message: Str, install_message: Str, release: Release, product: Str, triple: Str, image_zip: Str, image: Str, top: Str}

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

proc which(site: sync_locked.Site, name: Str) -> Result[Bool, Error] {
  Ok(on_path(path_env(site)?, name) != null)
}

proc exit_code(status: Status) -> Result[Int, Error] {
  if status.signaled() { Ok(0 - status.signal_number()?) } else { status.exit_code() }
}

proc run_program(site: sync_locked.Site, argv: List[Str], capture: Bool) -> Result[Ran, Error] {
  let search = path_env(site)?
  let located = if "/" in argv[0] { (if sync_inventory.runnable(Path(argv[0])) { Path(argv[0]) } else { null }) } else { on_path(search, argv[0]) }
  let program = if let found = located { found } else {
    return Err(sync_release_tools.ReleaseError.Missing(f"[Errno 2] No such file or directory: '{argv[0]}'"))
  }
  if !capture {
    let status = process.run(process.command_argv(program.display(), argv, env: {PATH: search}))?
    return Ok(Ran(code: exit_code(status)?, stdout: "", stderr: ""))
  }
  let scratch = fs.tempdir()?
  defer { let _ = scratch.close() }
  let out = fp"{scratch.host_path()?}/stdout"
  let err = fp"{scratch.host_path()?}/stderr"
  let status = process.run(process.command_argv(program.display(), argv, env: {PATH: search}, stdout: out, stderr: err))?
  Ok(Ran(code: exit_code(status)?, stdout: out.read_text() ?? "", stderr: err.read_text() ?? ""))
}

proc home_of(site: sync_locked.Site, variable: Str, name: Str) -> Result[Path, Error] {
  let configured = env.get_or(variable, "")?
  Ok(if configured == "" { fp"{site.data}/{name}" } else { Path(configured) })
}

proc is_real_dir(location: Path) -> Bool {
  (location.is_dir() ?? false) and !(location.is_symlink() ?? false)
}

proc can_execute(location: Path) -> Bool {
  match fs.stat(location, follow_symlinks: true) {
    Ok(stat) => stat.kind == "file" and (fs.access(location, execute: true) ?? false)
    Err(_) => false
  }
}

pure release_target(home: Str, commands: List[Str], target: Str, in_bin: Bool) -> Own {
  let prefix = f"{home}/releases/"
  let none = Own(ok: false, claims: [])
  return none when !target.starts_with(prefix)
  let rest = target[prefix.count_chars()..]
  return none when !("/" in rest)
  let parts = rest.split("/", maxsplit: 1)
  let name = parts[0]
  return none when name in ["", ".", ".."]
  var command = parts[1]
  if in_bin {
    return none when !command.starts_with("bin/")
    command = command[4..]
  }
  return none when command not in commands
  Own(ok: true, claims: [sync_locked.owned("D", fp"{home}/releases/{name}")])
}

proc current_target(home: Path, commands: List[Str], target: Str, in_bin: Bool) -> Own {
  let prefix = if in_bin { f"{home}/current/bin/" } else { f"{home}/current/" }
  let none = Own(ok: false, claims: [])
  return none when !target.starts_with(prefix)
  let command = target[prefix.count_chars()..]
  return none when command not in commands
  let current = fp"{home}/current"
  return none when !(current.is_symlink() ?? false)
  let pointed = (current.readlink() ?? p"").display()
  let pointed_target = if in_bin { f"{pointed}/bin/{command}" } else { f"{pointed}/{command}" }
  let inner = release_target(home.display(), commands, pointed_target, in_bin)
  Own(ok: inner.ok and (Path(pointed).is_dir() ?? false), claims: inner.claims)
}

proc same_tree(expected: Path, actual: Path) -> Bool {
  let left_names = match fs.children(expected) {
    Ok(entries) => [entry.name for entry in entries |> collect()] |> sort
    Err(_) => { return false }
  }
  let right_names = match fs.children(actual) {
    Ok(entries) => [entry.name for entry in entries |> collect()] |> sort
    Err(_) => { return false }
  }
  return false when left_names != right_names
  for name in left_names {
    let left = fp"{expected}/{name}"
    let right = fp"{actual}/{name}"
    let left_stat = match fs.stat(left, follow_symlinks: false) {
      Ok(found) => found
      Err(_) => { return false }
    }
    let right_stat = match fs.stat(right, follow_symlinks: false) {
      Ok(found) => found
      Err(_) => { return false }
    }
    if left_stat.kind == "symlink" {
      return false when right_stat.kind != "symlink" or sync_locked.link_text(left) != sync_locked.link_text(right)
    } else if right_stat.kind == "symlink" or left_stat.mode.bit_and(4095) != right_stat.mode.bit_and(4095) {
      return false
    } else if left_stat.kind == "dir" {
      return false when right_stat.kind != "dir" or !same_tree(left, right)
    } else {
      return false when left_stat.kind != "file" or right_stat.kind != "file"
      let left_bytes = match left.read_bytes() {
        Ok(found) => found
        Err(_) => { return false }
      }
      let right_bytes = match right.read_bytes() {
        Ok(found) => found
        Err(_) => { return false }
      }
      return false when left_bytes.sha256().hex() != right_bytes.sha256().hex()
    }
  }
  true
}

proc ensure_bundle_link(site: sync_locked.Site, spec: Spec, command: Str) -> Result[List[sync_ownership.Owned], Error] {
  let link = fp"{site.dest}/{command}"
  let want = if spec.in_bin { fp"{spec.home}/current/bin/{command}" } else { fp"{spec.home}/current/{command}" }
  var claims: List[sync_ownership.Owned] = []
  if link.is_symlink() ?? false {
    let have = sync_locked.link_text(link)
    if have != want.display() {
      let by_release = release_target(spec.home.display(), spec.commands, have, spec.in_bin)
      claims = claims + by_release.claims
      if !by_release.ok {
        let by_current = current_target(spec.home, spec.commands, have, spec.in_bin)
        claims = claims + by_current.claims
        return Err(sync_locked.skip(site, spec.tool, f"{link} is not a dl-managed symlink")) when !by_current.ok
      }
    }
  } else if link.exists() ?? false {
    return Err(sync_locked.skip(site, spec.tool, f"{link} is not a dl-managed symlink"))
  }
  sync_locked.link_claimed(site, link, want.display())?
  Ok(claims + [sync_locked.owned("F", link)])
}

proc gh_fetch(site: sync_locked.Site, tag: Str, name: Str, directory: Path) -> Result[Path?, Error] {
  let fetched = run_program(site, ["gh", "release", "download", tag, "-R", BCTL_REPOSITORY, "-p", name, "-D", directory.display()], true)?
  let source = fp"{directory}/{name}"
  let regular = match fs.stat(source, follow_symlinks: false) {
    Ok(stat) => stat.kind == "file"
    Err(_) => false
  }
  if fetched.code != 0 or !regular { return Ok(null) }
  Ok(source)
}

proc gh_download(site: sync_locked.Site, tag: Str, name: Str) -> Result[Bytes?, Error] {
  let scratch = fs.tempdir()?
  defer { let _ = scratch.close() }
  let source = if let found = gh_fetch(site, tag, name, scratch.host_path()?)? { found } else { return Ok(null) }
  Ok(source.read_bytes()?)
}

proc fetch_asset(site: sync_locked.Site, spec: Spec, name: Str) -> Result[Bytes?, Error] {
  if spec.tool == "bctl" { return gh_download(site, spec.release.tag, name) }
  match sync_fetch.get(name, MAX_BODY) {
    Ok(response) => Ok(response.body)
    Err(_) => Ok(null)
  }
}

proc fetch_archive(site: sync_locked.Site, spec: Spec, directory: Path) -> Result[Path?, Error] {
  if spec.tool == "bctl" { return gh_fetch(site, spec.release.tag, spec.url, directory) }
  let archive_path = fp"{directory}/{spec.asset}"
  match sync_fetch.download(spec.url, MAX_BODY, archive_path) {
    Ok(_) => Ok(archive_path)
    Err(_) => Ok(null)
  }
}

proc is_zip(archive_path: Path) -> Result[Bool, Error] {
  let scratch = fs.tempdir()?
  defer { let _ = scratch.close() }
  let prefix = fp"{scratch.host_path()?}/prefix"
  let _ = bytes.copy_file(archive_path, prefix, length: 4, create: true)?
  Ok(prefix.read_bytes()?.starts_with(bytes.from_ints([80, 75, 3, 4])?))
}

proc settle_directories(directory: Path, mode: Int) -> Result[Unit, Error] {
  let entries = fs.children(directory)? |> collect()
  for entry in entries {
    if fs.stat(entry.path, follow_symlinks: false)?.kind == "dir" {
      sync_ownership.set_directory_mode(entry.path, mode)?
      settle_directories(entry.path, mode)?
    }
  }
  Ok()
}

proc extract_bundle(site: sync_locked.Site, spec: Spec, archive_path: Path, staged: Path) -> Result[Unit, Error] {
  let tarball = spec.asset.ends_with(".tar.xz")
  let extracted = if tarball {
    archive.extract(archive_path, staged, .Tar, compression: .Auto, collision: .Replace, links: .Contained, special: .Refuse)
  } else {
    archive.extract(archive_path, staged, .Zip, collision: .Replace, links: .Contained, special: .Refuse)
  }
  match extracted {
    Ok(_) => settle_directories(staged, 511 - fs.umask()?.bit_and(511))
    Err(failure) => {
      let unreadable = failure is ArchiveError.Corrupt or failure is ArchiveError.Truncated
      let bad = "member name is absolute" in failure.message or "member name contains `..`" in failure.message
      if unreadable or bad {
        return Err(sync_locked.skip(site, spec.tool, f"{spec.asset} contains an invalid path"))
      }
      Err(sync_locked.skip(site, spec.tool, f"{spec.asset} could not be extracted"))
    }
  }
}

proc validate_plain(staged: Path, commands: List[Str], in_bin: Bool) -> Bool {
  for command in commands {
    let program = if in_bin { fp"{staged}/bin/{command}" } else { fp"{staged}/{command}" }
    if !can_execute(program) { return false }
  }
  true
}

proc bundle(site: sync_locked.Site, spec: Spec) -> Result[sync_locked.Effect, Error] {
  let home = spec.home
  let commands = spec.commands
  var claims: List[sync_ownership.Owned] = []
  for command in commands {
    let existing = fp"{site.dest}/{command}"
    if sync_locked.lexists(existing) {
      let target = sync_locked.link_text(existing)
      let by_release = release_target(home.display(), commands, target, spec.in_bin)
      claims = claims + by_release.claims
      if !by_release.ok {
        let by_current = current_target(home, commands, target, spec.in_bin)
        claims = claims + by_current.claims
        return Err(sync_locked.skip(site, spec.tool, f"{existing} is not a dl-managed symlink")) when !by_current.ok
      }
    }
  }
  let releases = fp"{home}/releases"
  if (releases.is_symlink() ?? false) or (sync_locked.lexists(releases) and !(releases.is_dir() ?? false)) {
    return Err(sync_locked.skip(site, spec.tool, f"{releases} is not a directory"))
  }
  let current = fp"{home}/current"
  if sync_locked.lexists(current) and !(current.is_symlink() ?? false) {
    return Err(sync_locked.skip(site, spec.tool, f"{current} is not a dl-managed symlink"))
  }
  let record = if spec.tool == "bctl" { f"{spec.release.tag}/{spec.asset}" } else { sync_fetch.asset_id(spec.url) }
  return unchecked(site, spec.tool, f"{spec.asset} is unavailable") when record == ""
  if sync_locked.state_text(site, spec.state_name) == record {
    claims = claims + [sync_locked.owned("F", fp"{site.state}/{spec.state_name}")]
    if current.is_symlink() ?? false {
      let pointed = sync_locked.link_text(current)
      var current_ok = Path(pointed).is_dir() ?? false
      let launcher_dir = if spec.in_bin { f"{home}/current/bin" } else { f"{home}/current" }
      for command in commands {
        if sync_locked.link_text(fp"{site.dest}/{command}") != f"{launcher_dir}/{command}" {
          current_ok = false
        } else {
          claims = claims + [sync_locked.owned("F", fp"{site.dest}/{command}")]
        }
      }
      let first = if spec.in_bin { f"{pointed}/bin/{commands[0]}" } else { f"{pointed}/{commands[0]}" }
      if current_ok {
        let inner = release_target(home.display(), commands, first, spec.in_bin)
        claims = claims + inner.claims
        if inner.ok and (Path(pointed).is_dir() ?? false) {
          sync_locked.current(site, spec.ok_message)
          return Ok(sync_locked.Effect(claims: claims, removed: [], changed: false))
        }
      }
    }
  }
  if spec.product != "" and spec.tool != "bctl" {
    let release = spec.release
    sync_release.check_release_manifest(site, spec.tool, release.base, release.tag, spec.product, spec.triple, release.version, spec.asset, release.sums)?
  }
  claims = claims + sync_locked.claim_dirs(site, releases)?
  releases.mkdir(parents: true)?
  sync_locked.fetching(site, f"Downloading {spec.asset} ...")
  let scratch = fs.tempdir()?
  defer { let _ = scratch.close() }
  let archive_path = if let found = fetch_archive(site, spec, scratch.host_path()?)? { found } else {
    return Err(sync_locked.skip(site, spec.tool, f"{spec.asset} download failed"))
  }
  let sums = if let found = fetch_asset(site, spec, spec.sums_url)? { found } else {
    return Err(sync_locked.skip(site, spec.tool, "SHA256SUMS download failed"))
  }
  let expected = sync_release.sums_for(sums.utf8() ?? "", spec.asset)
  if expected.count_chars() != 64 or hash.sha256(archive_path)?.hex() != expected {
    return Err(sync_locked.skip(site, spec.tool, f"{spec.asset} checksum mismatch"))
  }
  let stage = fs.tempdir_in(releases)?
  defer { let _ = stage.close() }
  let staged = stage.host_path()?
  extract_bundle(site, spec, archive_path, staged)?
  if !validated(site, spec, staged)? {
    return Err(sync_locked.skip(site, spec.tool, f"{spec.asset} is missing the {spec.tool} bundle"))
  }
  if sync_locked.lexists(spec.release_dir) {
    if (spec.release_dir.is_symlink() ?? false) or !(spec.release_dir.is_dir() ?? false) or !same_tree(staged, spec.release_dir) {
      return Err(sync_locked.skip(site, spec.tool, f"{spec.release_dir} already exists"))
    }
  } else {
    staged.rename(to: spec.release_dir, overwrite: false)?
  }
  claims = claims + [sync_locked.owned("D", spec.release_dir)]
  match sync_locked.link_claimed(site, current, spec.release_dir.display()) {
    Ok(_) => {}
    Err(_) => { return Err(sync_locked.skip(site, spec.tool, f"could not switch {current}")) }
  }
  claims = claims + [sync_locked.owned("F", current)]
  for command in commands {
    claims = claims + ensure_bundle_link(site, spec, command)?
  }
  claims = claims + [sync_locked.write_state(site, spec.state_name, record)?]
  sync_locked.ok(site, spec.install_message)
  Ok(sync_locked.Effect(claims: claims, removed: [], changed: true))
}

proc validated(site: sync_locked.Site, spec: Spec, staged: Path) -> Result[Bool, Error] {
  if spec.tool == "bctl" { return validate_bctl(site, spec, staged) }
  Ok(validate_plain(staged, spec.commands, spec.in_bin))
}

proc validate_bctl(site: sync_locked.Site, spec: Spec, staged: Path) -> Result[Bool, Error] {
  let bundle_dir = fp"{staged}/{spec.top}"
  let names = [entry.name for entry in fs.children(staged)? |> collect()] |> sort
  if names != [spec.top] or !(bundle_dir.is_dir() ?? false) or (bundle_dir.is_symlink() ?? false) { return Ok(false) }
  let inner = fs.children(bundle_dir)? |> collect()
  for entry in inner {
    entry.path.rename(to: fp"{staged}/{entry.name}", overwrite: true)?
  }
  bundle_dir.remove_dir()?
  let bctl = fp"{staged}/bin/bctl"
  if !can_execute(bctl) { return Ok(false) }
  let zip_path = fp"{staged.parent()}/.{spec.image_zip}"
  defer { let _ = zip_path.remove(missing_ok: true) }
  sync_locked.fetching(site, f"Downloading {spec.image_zip} ...")
  let image_scratch = fs.tempdir()?
  defer { let _ = image_scratch.close() }
  let image_zip = if let found = gh_fetch(site, spec.release.tag, spec.image_zip, image_scratch.host_path()?)? { found } else {
    sync_locked.warn(site, f"{spec.image_zip} download failed; keeping the installed release")
    return Ok(false)
  }
  let _ = fs.copy_file(image_zip, zip_path, reflink: "never", overwrite: true)?
  for argv in [[bctl.display(), "image", "pull", spec.image, "--archive", zip_path.display()], [bctl.display(), "doctor"]] {
    if run_program(site, argv, false)?.code != 0 {
      sync_locked.warn(site, f"bctl {argv[1]} failed for {spec.release.tag}; keeping the installed release")
      return Ok(false)
    }
  }
  Ok(true)
}

proc pinned_build_release(site: sync_locked.Site, tool: Str, held: sync_locked.PinnedRelease, repository: Str, product: Str, triple: Str) -> Result[Release?, Error] {
  return Err(sync_locked.skip(site, tool, f"{BUILD_PIN} pins {tool} to {held.repository}, not {repository}")) when held.repository != repository
  let wanted = match held.assets.get(triple) {
    Ok(found) => found
    Err(_) => { return Err(sync_locked.skip(site, tool, f"{BUILD_PIN} pins no {triple} asset for {tool}")) }
  }
  let base = f"https://github.com/{repository}/releases/download/{held.tag}"
  let found = if let listing = sync_release.release_listing(base, product, triple, "")? { listing } else { return Ok(null) }
  if found.asset != wanted.name or found.sha256 != wanted.sha256 {
    return Err(sync_locked.skip(site, tool, f"pinned {tool} release {held.tag} lists {found.asset} with sha256 {found.sha256}, not the pinned {wanted.name} with sha256 {wanted.sha256}"))
  }
  Ok(Release(tag: held.tag, asset: found.asset, version: found.version, base: base, sums: found.sums))
}

proc build_release(site: sync_locked.Site, tool: Str, repository: Str, product: Str, triple: Str) -> Result[Release?, Error] {
  if let held = sync_locked.pinned_release(site, tool)? { return pinned_build_release(site, tool, held, repository, product, triple) }
  let tags = sync_release.release_tags(f"https://github.com/{repository}/releases.atom", "release-", "")?
  var examined = 0
  for tag in tags {
    if examined >= BUILD_RELEASE_CANDIDATES { break }
    examined += 1
    let base = f"https://github.com/{repository}/releases/download/{tag}"
    if let found = sync_release.release_listing(base, product, triple, "")? {
      return Ok(Release(tag: tag, asset: found.asset, version: found.version, base: base, sums: found.sums))
    }
  }
  Ok(null)
}

pure build_triple(platform: Str, arch: Str) -> Str {
  match f"{platform}/{arch}" {
    "darwin/aarch64" => "aarch64-apple-darwin"
    "linux/x86_64" => "x86_64-unknown-linux-musl"
    "linux/aarch64" => "aarch64-unknown-linux-musl"
    else => ""
  }
}

proc install_build_tool(site: sync_locked.Site, tool: Str) -> Result[sync_locked.Effect, Error] {
  let triple = build_triple(site.platform, arch_of(site))
  return Err(sync_locked.skip(site, tool, f"no ssh-build release for {site.platform}/{arch_of(site)}")) when triple == ""
  let found = if let release = build_release(site, tool, BUILD_REPOSITORY, tool, triple)? { release } else {
    return unchecked(site, tool, "no release found")
  }
  let home = if tool == "ssh" { home_of(site, "SSH_HOME", "ssh")? } else { home_of(site, "OXISH_HOME", "oxish")? }
  let launcher = if tool == "ssh" { "ssh" } else { "oxish-server" }
  let installed_effect = bundle(site, Spec(tool: tool, home: home, commands: if tool == "ssh" { SSH_COMMANDS } else { OXISH_COMMANDS },
                    state_name: if tool == "ssh" { "ssh" } else { "oxish-server" }, in_bin: tool != "ssh", asset: found.asset,
                    url: f"{found.base}/{found.asset}", sums_url: f"{found.base}/SHA256SUMS",
                    release_dir: fp"{home}/releases/{found.tag}-{triple}", ok_message: f"{tool} is current ({found.tag})",
                    install_message: f"Installed {site.dest}/{launcher}", release: found, product: tool, triple: triple,
                    image_zip: "", image: "", top: ""))?
  let selected = Path(sync_locked.link_text(fp"{home}/current")).basename()
  let discarded = sync_locked.retain(fp"{home}/releases", "^release-[0-9a-f]{40}-[a-z0-9_-]+$", [selected], 1) ?? []
  Ok(sync_locked.Effect(claims: installed_effect.claims, removed: installed_effect.removed + discarded,
                        changed: installed_effect.changed or discarded.len() > 0))
}

# A bctl release choice and the SHA256SUMS-TRIPLE it was chosen by.
type BctlPick = {choice: sync_release.Choice, sums: Bytes?}

# The newest of the latest ten bctl releases that has this platform's SHA256SUMS-TRIPLE; bctl publishes one per triple, so a release still missing this host's is incomplete. `choice.tag` is empty when none qualifies.
proc bctl_latest_tag(site: sync_locked.Site, triple: Str) -> Result[BctlPick, Error] {
  let listed = run_program(site, ["gh", "release", "list", "-R", BCTL_REPOSITORY, "--exclude-drafts", "--exclude-pre-releases",
                                  "--limit", "50", "--json", "tagName", "--jq", ".[].tagName"], true)?
  var examined: List[Str] = []
  return Ok(BctlPick(choice: sync_release.Choice(tag: "", examined: examined), sums: null)) when listed.code != 0
  let sums_name = f"SHA256SUMS-{triple}"
  for tag in listed.stdout.words() {
    if !tag.starts_with("release-") { continue }
    if examined.len() >= sync_release.RELEASE_CANDIDATES { break }
    examined = examined.push(tag)
    let sums = gh_download(site, tag, sums_name)?
    if sums != null {
      if examined.len() > 1 { sync_release.report_fallback(site, "bctl", sums_name, examined[0], tag, "not published") }
      return Ok(BctlPick(choice: sync_release.Choice(tag: tag, examined: examined), sums: sums))
    }
  }
  Ok(BctlPick(choice: sync_release.Choice(tag: "", examined: examined), sums: null))
}

proc running_arguments() -> List[Str] {
  var found: List[Str] = []
  if p"/proc".is_dir() ?? false {
    let entries = match fs.children(p"/proc") {
      Ok(stream_entries) => stream_entries |> collect()
      Err(_) => []
    }
    for entry in entries {
      if entry.name.count_chars() == 0 or [part for part in entry.name.split("") if part not in "0123456789".split("")].len() > 0 { continue }
      match fp"/proc/{entry.name}/cmdline".read_bytes() {
        Ok(raw) => {
          for part in (raw.utf8() ?? "").split("\u{0}") {
            if part != "" { found = found.push(part) }
          }
        }
        Err(_) => {}
      }
    }
    return found
  }
  let scratch = match fs.tempdir() {
    Ok(made) => made
    Err(_) => { return [] }
  }
  defer { let _ = scratch.close() }
  let out = fp"{scratch.host_path() ?? p"/"}/ps"
  match process.run(process.command_argv("ps", ["ps", "-axo", "command="], stdout: out)) {
    Ok(status) => { return if status.exited_with(0) { (out.read_text() ?? "").words() } else { [] } }
    Err(_) => { return [] }
  }
}

proc prune_bctl(site: sync_locked.Site, home: Path) -> Result[sync_locked.Effect, Error] {
  let releases = fp"{home}/releases"
  let current = fp"{home}/current"
  let idle = sync_locked.Effect(claims: [], removed: [], changed: false)
  if !(releases.is_dir() ?? false) or (releases.is_symlink() ?? false) { return Ok(idle) }
  let keep = if current.is_symlink() ?? false { (current.readlink() ?? p"").basename() } else { "" }
  let running = running_arguments()
  var claims: List[sync_ownership.Owned] = []
  var removed: List[Path] = []
  let names = [entry.name for entry in fs.children(releases)? |> collect()] |> sort
  for name in names {
    let entry = fp"{releases}/{name}"
    if (entry.is_symlink() ?? false) or !(entry.is_dir() ?? false) { continue }
    if name == keep {
      claims = claims + [sync_locked.owned("D", entry)]
    } else if name.starts_with("release-") and runs_from(entry, running) {
      claims = claims + [sync_locked.owned("D", entry)]
      sync_locked.current(site, f"keeping {name}: a running bctl process uses it")
    } else if name.starts_with(".bctl.") or name.starts_with("release-") {
      let _ = entry.remove()
      removed = removed.push(entry)
    }
  }
  Ok(sync_locked.Effect(claims: claims, removed: removed, changed: removed.len() > 0))
}

proc runs_from(release: Path, arguments: List[Str]) -> Bool {
  let direct = release.display() + "/"
  let resolved = (release.resolve() ?? release).display() + "/"
  [argument for argument in arguments if argument.starts_with(direct) or argument.starts_with(resolved)].len() > 0
}

proc install_bctl(site: sync_locked.Site) -> Result[sync_locked.Effect, Error] {
  let triple = match f"{site.platform}/{arch_of(site)}" {
    "darwin/aarch64" => "aarch64-apple-darwin"
    "linux/x86_64" => "x86_64-unknown-linux-musl"
    else => ""
  }
  return Err(sync_locked.skip(site, "bctl", f"no bctl release for {site.platform}/{arch_of(site)}")) when triple == ""
  return unchecked(site, "bctl", f"{BCTL_REPOSITORY} is private and gh is not installed") when !which(site, "gh")?
  var pinned_tag = ""
  var pinned_name = ""
  var pinned_sha = ""
  if let held = sync_locked.pinned_release(site, "bctl")? {
    if held.repository != BCTL_REPOSITORY {
      return Err(sync_locked.skip(site, "bctl", f"build.pin.json pins bctl to {held.repository}, not {BCTL_REPOSITORY}"))
    }
    let wanted = match held.assets.get(triple) {
      Ok(found) => found
      Err(_) => { return Err(sync_locked.skip(site, "bctl", f"build.pin.json pins no {triple} asset for bctl")) }
    }
    pinned_tag = held.tag
    pinned_name = wanted.name
    pinned_sha = wanted.sha256
  }
  var tag = pinned_tag
  let sums_name = f"SHA256SUMS-{triple}"
  var sums_body: Bytes? = null
  if tag == "" {
    let pick = bctl_latest_tag(site, triple)?
    return unchecked(site, "bctl", "no release found; is gh authenticated?") when pick.choice.examined.len() == 0
    return unchecked(site, "bctl", sync_release.unavailable(site, f"SHA256SUMS-{triple}", pick.choice)) when pick.choice.tag == ""
    tag = pick.choice.tag
    sums_body = pick.sums
  } else {
    sums_body = gh_download(site, tag, sums_name)?
  }
  let sums = if let found = sums_body { found.utf8() ?? "" } else { "" }
  let archive_pattern = regex.compile(f"^bctl-[0-9A-Za-z._-]+-{triple}\\.tar\\.xz$")?
  let image_pattern = regex.compile(f"^[0-9a-z-]+-{triple}\\.zip$")?
  var archives: List[Str] = []
  var images: List[Str] = []
  for line in sums.lines() {
    let fields = line.words()
    if fields.len() != 2 { continue }
    if archive_pattern.matches(fields[1]) { archives = archives.push(fields[1]) }
    if image_pattern.matches(fields[1]) { images = images.push(fields[1]) }
  }
  return unchecked(site, "bctl", f"{tag} has no {triple} archive and image") when archives.len() != 1 or images.len() != 1
  if pinned_sha != "" and (archives[0] != pinned_name or sync_release.sums_for(sums, archives[0]) != pinned_sha) {
    return Err(sync_locked.skip(site, "bctl", f"pinned bctl release {tag} lists {archives[0]} with a digest other than the pinned {pinned_name}"))
  }
  let asset = archives[0]
  let image_zip = images[0]
  let home = fp"{site.data}/bctl"
  let release = Release(tag: tag, asset: asset, version: "", base: "", sums: sums)
  let installed_effect = bundle(site, Spec(tool: "bctl", home: home, commands: BCTL_COMMANDS, state_name: "bctl", in_bin: true, asset: asset,
                                           url: asset, sums_url: sums_name, release_dir: fp"{home}/releases/{tag}-{triple}",
                                           ok_message: f"bctl is current ({tag})", install_message: f"Installed {site.dest}/bctl ({tag})",
                                           release: release, product: "", triple: triple, image_zip: image_zip,
                                           image: image_zip[0..image_zip.count_chars() - triple.count_chars() - 5],
                                           top: asset[0..asset.count_chars() - 7]))?
  let pruned = prune_bctl(site, home)?
  Ok(sync_locked.Effect(claims: installed_effect.claims + pruned.claims, removed: installed_effect.removed + pruned.removed,
                        changed: installed_effect.changed or pruned.changed))
}

pure python_repr(text: Str) -> Str {
  let quote = if "'" in text and "\"" not in text { "\"" } else { "'" }
  var body = text.replace("\\", with: "\\\\").replace("\n", with: "\\n").replace("\r", with: "\\r").replace("\t", with: "\\t")
  if quote == "'" { body = body.replace("'", with: "\\'") }
  quote + body + quote
}

proc repr_of(value: Any) -> Str {
  match value.require(Str) {
    Ok(text) => python_repr(text)
    Err(_) => {
      let encoded = json.encode(value) ?? ""
      if encoded == "null" { "None" } else if encoded == "true" { "True" } else if encoded == "false" { "False" } else { encoded }
    }
  }
}

proc asset_problem(value: Any, forms: List[Str]) -> Result[Str, Error] {
  let entry = match value.require(Map[Any]) {
    Ok(found) => found
    Err(_) => { return Ok("each asset needs exactly an archive and a sha256") }
  }
  return Ok("each asset needs exactly an archive and a sha256") when entry.keys().to_set() != ["archive", "sha256"].to_set()
  let named = entry.get("archive")?
  let file_name = match named.require(Str) {
    Ok(found) => found
    Err(_) => { return Ok(f"asset name {repr_of(named)} is not a plain release file name") }
  }
  if file_name == "" or "/" in file_name or file_name.starts_with(".") {
    return Ok(f"asset name {python_repr(file_name)} is not a plain release file name")
  }
  return Ok(f"asset {file_name} is not a {forms.join(separator: " or ")} archive") when [form for form in forms if file_name.ends_with(form)].len() == 0
  let digest = entry.get("sha256")?.require(Str) ?? ""
  return Ok(f"asset {file_name} has no SHA256SUMS sha256") when !regex.compile("^[0-9a-f]{64}$")?.matches(digest)
  Ok("")
}

proc pin_problem(value: Any) -> Result[Str, Error] {
  let shape = "the pin needs exactly schema, repo, tag, release_url, targets and guest"
  let pin = match value.require(Map[Any]) {
    Ok(found) => found
    Err(_) => { return Ok(shape) }
  }
  return Ok(shape) when pin.keys().to_set() != ["schema", "repo", "tag", "release_url", "targets", "guest"].to_set()
  return Ok("unsupported schema") when (pin.get("schema")?.require(Int) ?? 0) != 1
  return Ok(f"repo must be {CTRS_REPOSITORY}") when (pin.get("repo")?.require(Str) ?? "") != CTRS_REPOSITORY
  let tag = pin.get("tag")?.require(Str) ?? ""
  return Ok("tag must be a release-<commit> prerelease") when !regex.compile("^release-[0-9a-f]{40}$")?.matches(tag)
  let url = pin.get("release_url")?.require(Str) ?? ""
  return Ok("release_url must be an http(s) URL ending in /") when !regex.compile("^https?://")?.matches(url) or !url.ends_with("/")
  let targets = match pin.get("targets")?.require(Map[Any]) {
    Ok(found) => found
    Err(_) => { return Ok("targets must be a non-empty object") }
  }
  return Ok("targets must be a non-empty object") when targets.len() == 0
  for pair in targets {
    let triple = pair.key
    let bad = f"target {triple} needs a binary and at most an init asset"
    let entry = match pair.value.require(Map[Any]) {
      Ok(found) => found
      Err(_) => { return Ok(bad) }
    }
    return Ok(bad) when "binary" not in entry or [key for key in entry.keys() if key not in ["binary", "init"]].len() > 0
    for part in entry {
      let found = asset_problem(part.value, [".tar.xz", ".zip"])?
      return Ok(f"target {triple} {part.key}: {found}") when found != ""
    }
  }
  let guest = asset_problem(pin.get("guest")?, [".tar.xz", ".tar.gz"])?
  Ok(if guest != "" { "guest: " + guest } else { "" })
}

proc asset_of(value: Any) -> Result[Asset, Error] {
  let entry = value.require(Map[Any])?
  Ok(Asset(archive: entry.get("archive")?.require(Str)?, sha256: entry.get("sha256")?.require(Str)?))
}

proc ctrs_triple(platform: Str, arch: Str) -> Str {
  match f"{platform}/{arch}" {
    "darwin/aarch64" => "aarch64-apple-darwin"
    "linux/x86_64" => "x86_64-unknown-linux-musl"
    "linux/aarch64" => "aarch64-unknown-linux-musl"
    else => ""
  }
}

proc guest_path(data: Path) -> Result[Path, Error] {
  let configured = env.get_or("CTRS_GUEST_DIR", "")?
  Ok(if configured == "" { fp"{data}/ctrs/guest" } else { Path(configured) })
}

proc guest_directory(site: sync_locked.Site) -> Result[Path, Error] {
  guest_path(site.data)
}

proc ctrs_current(site: sync_locked.Site, needed: List[Needed], record: Str) -> Result[Bool, Error] {
  return Ok(false) when sync_locked.state_text(site, "ctrs") != record
  let client = fp"{site.dest}/ctrs-client"
  return Ok(false) when !(client.is_symlink() ?? false) or sync_locked.link_text(client) != "ctrs"
  for item in needed {
    return Ok(false) when !can_execute(fp"{site.dest}/{item.name}")
  }
  if site.platform == "darwin" {
    let guest = guest_directory(site)?
    for name in CTRS_GUEST_FILES {
      let location = fp"{guest}/{name}"
      return Ok(false) when (location.is_symlink() ?? false) or !sync_locked.followed_file(location)
    }
  }
  Ok(true)
}

proc ctrs_claims(site: sync_locked.Site, needed: List[Needed]) -> Result[List[sync_ownership.Owned], Error] {
  var claims = [sync_locked.owned("F", fp"{site.dest}/ctrs"), sync_locked.owned("F", fp"{site.dest}/ctrs-client"),
                sync_locked.owned("F", fp"{site.state}/ctrs")]
  if [item for item in needed if item.name == "ctrs-init"].len() > 0 { claims = claims.push(sync_locked.owned("F", fp"{site.dest}/ctrs-init")) }
  if site.platform == "darwin" {
    let guest = guest_directory(site)?
    for name in CTRS_GUEST_FILES {
      claims = claims.push(sync_locked.owned(if name == "data.img" { "S" } else { "F" }, fp"{guest}/{name}"))
    }
  }
  Ok(claims)
}

proc ctrs_binary_payload(archive_path: Path, member: Str, zipped: Bool) -> Result[Bytes?, Error] {
  let scratch = fs.tempdir()?
  defer { let _ = scratch.close() }
  let tree = fp"{scratch.host_path()?}/tree"
  tree.mkdir()?
  let extracted = if zipped {
    archive.extract(archive_path, tree, .Zip, members: [Path(member)], collision: .Replace, links: .Contained, special: .Refuse)
  } else {
    archive.extract(archive_path, tree, .Tar, compression: .Xz, members: [Path(member)], collision: .Replace, links: .Refuse, special: .Refuse)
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

proc ctrs_binary_problem(site: sync_locked.Site, staged: Path) -> Result[Str, Error] {
  return Ok("") when site.platform != "darwin"
  return Ok("codesign is required to verify the signed release binary") when !which(site, "codesign")?
  if run_program(site, ["codesign", "--verify", "--strict", staged.display()], true)?.code != 0 {
    return Ok("the release binary's signature does not verify")
  }
  let entitlements = run_program(site, ["codesign", "-d", "--entitlements", ":-", staged.display()], true)?
  if entitlements.code != 0 or "com.apple.security.virtualization" not in entitlements.stdout {
    return Ok("the release binary lacks the com.apple.security.virtualization entitlement")
  }
  Ok("")
}

proc extract_ctrs_guest(site: sync_locked.Site, tarball: Path, staging: Path) -> Result[Bool, Error] {
  return Ok(false) when !which(site, "tar")?
  let flag = if tarball.display().ends_with(".tar.xz") { "-xJf" } else { "-xzf" }
  let argv = ["tar", flag, tarball.display(), "-C", staging.display()] + CTRS_GUEST_FILES
  return Ok(false) when run_program(site, argv, false)?.code != 0
  for name in CTRS_GUEST_FILES {
    let location = fp"{staging}/{name}"
    let regular = match fs.stat(location, follow_symlinks: false) {
      Ok(stat) => stat.kind == "file"
      Err(_) => false
    }
    return Ok(false) when !regular
  }
  Ok(true)
}

proc install_ctrs(site: sync_locked.Site, root: Path) -> Result[sync_locked.Effect, Error] {
  let configured = env.get_or("USR_CTRS_RELEASE_PIN", "")?
  let location = if configured == "" { fp"{root}/tools/sync/ctrs.pin.json" } else { Path(configured) }
  return Err(sync_locked.skip(site, "ctrs", "USR_CTRS_RELEASE_PIN must be an absolute path")) when !location.starts_with(p"/")
  let value = match json.read(location) {
    Ok(found) => found
    Err(_) => { return Err(sync_locked.skip(site, "ctrs", f"cannot read the ctrs release pin {location}")) }
  }
  let problem = pin_problem(value)?
  return Err(sync_locked.skip(site, "ctrs", f"{location}: {problem}")) when problem != ""
  let pin = value.require(Map[Any])?
  let tag = pin.get("tag")?.require(Str)?
  let targets = pin.get("targets")?.require(Map[Any])?
  let triple = ctrs_triple(site.platform, arch_of(site))
  if triple == "" or triple not in targets {
    return Err(sync_locked.skip(site, "ctrs", f"{tag} publishes no ctrs release for {site.platform}/{arch_of(site)}"))
  }
  let entry = targets.get(triple)?.require(Map[Any])?
  var needed = [Needed(name: "ctrs", asset: asset_of(entry.get("binary")?)?)]
  var understood = true
  if site.platform == "linux" {
    if "init" in entry and (entry.get("init")?.require(Map[Any]) ?? {}).len() > 0 {
      needed = needed.push(Needed(name: "ctrs-init", asset: asset_of(entry.get("init")?)?))
    } else {
      understood = false
    }
  }
  return Err(sync_locked.skip(site, "ctrs", f"{tag} pins no {triple} engine or agent asset")) when !understood
  let guest = if site.platform == "darwin" { [asset_of(pin.get("guest")?)?] } else { [] }
  let assets = [item.asset for item in needed] + guest
  let record = f"{tag}:{triple}:" + [f"{item.archive}={item.sha256}" for item in assets].join(separator: ",")
  if ctrs_current(site, needed, record)? {
    sync_locked.current(site, f"ctrs is current ({tag})")
    return Ok(sync_locked.Effect(claims: ctrs_claims(site, needed)?, removed: [], changed: false))
  }
  var base = pin.get("release_url")?.require(Str)?
  while base.ends_with("/") { base = base[0..base.count_chars() - 1] }
  let sums = sync_release.fetch_text(f"{base}/SHA256SUMS")
  return Err(sync_locked.skip(site, "ctrs", f"cannot download {base}/SHA256SUMS")) when sums == ""
  for item in assets {
    if sync_release.sums_for(sums, item.archive) != item.sha256 {
      return Err(sync_locked.skip(site, "ctrs", f"{tag}/SHA256SUMS does not list {item.archive} with the pinned digest"))
    }
  }
  let scratch = fs.tempdir()?
  defer { let _ = scratch.close() }
  var archives: Map[Path] = {}
  for item in assets {
    sync_locked.fetching(site, f"Downloading {item.archive} ...")
    let downloaded = fp"{scratch.host_path()?}/{item.archive}"
    match sync_fetch.download(f"{base}/{item.archive}", MAX_BODY, downloaded) {
      Ok(_) => {}
      Err(_) => { return Err(sync_locked.skip(site, "ctrs", f"{item.archive} download failed")) }
    }
    if hash.sha256(downloaded)?.hex() != item.sha256 {
      return Err(sync_locked.skip(site, "ctrs", f"{item.archive} does not match the digest in the ctrs release pin"))
    }
    archives = archives.set(item.archive, downloaded)
  }
  var payloads: Map[Bytes] = {}
  for item in needed {
    let zipped = item.asset.archive.ends_with(".zip")
    let suffix_size = if zipped { 4 } else { 7 }
    let member = item.asset.archive[0..item.asset.archive.count_chars() - suffix_size]
    let payload = if let found = ctrs_binary_payload(archives.get(item.asset.archive)?, member, zipped)? { found } else {
      return Err(sync_locked.skip(site, "ctrs", f"{item.asset.archive} does not contain {member}"))
    }
    payloads = payloads.set(item.name, payload)
  }
  var claims: List[sync_ownership.Owned] = []
  var staging: Path? = null
  var guest_home = p"/"
  if site.platform == "darwin" {
    guest_home = guest_directory(site)?
    claims = claims + sync_locked.claim_dirs(site, guest_home)?
    guest_home.mkdir(parents: true)?
    let stage = fs.tempdir_in(guest_home.parent())?
    defer { let _ = stage.close() }
    staging = stage.host_path()?
    if !extract_ctrs_guest(site, archives.get(guest[0].archive)?, stage.host_path()?)? {
      return Err(sync_locked.skip(site, "ctrs", f"{guest[0].archive} does not hold {CTRS_GUEST_FILES.join(separator: ", ")}"))
    }
    return finish_ctrs(site, tag, record, needed, payloads, stage.host_path()?, guest_home, claims)
  }
  finish_ctrs(site, tag, record, needed, payloads, null, guest_home, claims)
}

proc finish_ctrs(site: sync_locked.Site, tag: Str, record: Str, needed: List[Needed], payloads: Map[Bytes], staging: Path?,
                 guest_home: Path, before: List[sync_ownership.Owned]) -> Result[sync_locked.Effect, Error] {
  var claims = before
  for item in needed {
    let staged = fs.temp_sibling(fp"{site.dest}/{item.name}")?
    staged.write(payloads.get(item.name)?, mode: 384)?
    staged.chmod(493)?
    let problem = ctrs_binary_problem(site, staged)?
    if problem != "" {
      staged.unlink()?
      return Err(sync_locked.skip(site, "ctrs", problem))
    }
    staged.rename(to: fp"{site.dest}/{item.name}", overwrite: true)?
    claims = claims.push(sync_locked.owned("F", fp"{site.dest}/{item.name}"))
  }
  let client = fp"{site.dest}/ctrs-client"
  sync_locked.link_claimed(site, client, "ctrs")?
  claims = claims.push(sync_locked.owned("F", client))
  if let stage_dir = staging {
    for name in CTRS_GUEST_FILES {
      fp"{stage_dir}/{name}".rename(to: fp"{guest_home}/{name}", overwrite: true)?
      claims = claims.push(sync_locked.owned(if name == "data.img" { "S" } else { "F" }, fp"{guest_home}/{name}"))
    }
  }
  claims = claims.push(sync_locked.write_state(site, "ctrs", record)?)
  sync_locked.ok(site, f"Installed {site.dest}/ctrs ({tag})")
  Ok(sync_locked.Effect(claims: claims, removed: [], changed: true))
}

## Remove staged ctrs guest extractions a killed installer left beside the guest directory; the caller holds the writer lease.
export proc discard_stale_staging(home: Path) -> Result[List[Path], Error] {
  let data = env.path("XDG_DATA_HOME", fallback: fp"{home}/.local/share")?
  let parent = guest_path(data)?.parent()
  return Ok([]) when (parent.is_symlink() ?? false) or !sync_locked.followed_dir(parent)
  let shape = regex.compile("^\\.tmp[A-Za-z0-9_]{4,}$")?
  var removed: List[Path] = []
  let entries = fs.children(parent)? |> collect()
  for entry in entries {
    if !shape.matches(entry.name) { continue }
    let kind = match fs.stat(entry.path, follow_symlinks: false) {
      Ok(found) => found.kind
      Err(_) => ""
    }
    if kind != "dir" { continue }
    entry.path.remove()?
    removed = removed.push(entry.path)
  }
  Ok(removed)
}

## The launchers and guest files Python sync's probe also requires of a ctrs install, or empty when all are present.
export proc absent_ctrs_parts(site: sync_locked.Site) -> Result[List[Str], Error] {
  var absent: List[Str] = []
  if site.platform == "linux" and !can_execute(fp"{site.dest}/ctrs-init") { absent = absent.push("ctrs-init") }
  if site.platform == "darwin" and env.get("CTRS_GUEST_DIR") is Err(_) {
    for name in CTRS_GUEST_FILES {
      if !sync_locked.followed_file(fp"{site.data}/ctrs/guest/{name}") { absent = absent.push(name) }
    }
  }
  Ok(absent)
}

proc invalid(message: Str) -> Error {
  RuntimeArchiveError.Invalid(message)
}

proc is_invalid(failure: Error) -> Bool {
  failure is RuntimeArchiveError.Invalid
}

pure hex_digits(value: Int) -> Str {
  let digits = "0123456789abcdef".split("")
  var n = value
  var text = digits[n % 16]
  while n >= 16 {
    n = n / 16
    text = digits[n % 16] + text
  }
  text
}

pure hex_byte(value: Int) -> Str {
  let text = hex_digits(value)
  if text.count_chars() < 2 { "0" + text } else { text }
}

proc size_of(location: Path) -> Result[Int, Error] {
  Ok(fs.stat(location)?.size)
}

proc head_bytes(location: Path, count: Int) -> Result[Bytes, Error] {
  let size = size_of(location)?
  Ok(bytes.read_at(location, 0, if size < count { size } else { count })?)
}

proc ranged(location: Path, offset: Int, length: Int, what: Str) -> Result[Bytes, Error] {
  return Err(invalid(f"{location}: invalid {what} range")) when offset < 0 or length < 0
  match bytes.read_at(location, offset, length) {
    Ok(data) => Ok(data)
    Err(_) => Err(invalid(f"{location}: truncated {what}"))
  }
}

proc c_string(table: Bytes, offset: Int) -> Result[Str, Error] {
  return Err(invalid(f"dynamic string offset {offset} outside strtab")) when offset < 0 or offset >= table.len()
  var end = offset
  while end < table.len() and (table.byte_at(end) ?? 0) != 0 { end += 1 }
  Ok(table.slice(offset, end - offset).utf8() ?? "")
}

proc elf_soname(location: Path) -> Result[Str?, Error] {
  let raw = head_bytes(location, 64)?
  let magic = bytes.from_ints([127, 69, 76, 70])?
  return Err(invalid(f"{location}: not an ELF file")) when raw.len() < 64 or !raw.starts_with(magic)
  let elf_class = raw.byte_at(4) ?? 0
  return Err(invalid(f"{location}: only 64-bit ELF is supported (class {elf_class})")) when elf_class != 2
  return Err(invalid(f"{location}: only little-endian ELF is supported")) when (raw.byte_at(5) ?? 0) != 1
  let version = raw.byte_at(6) ?? 0
  return Err(invalid(f"{location}: bad ELF version {version}")) when version != 1
  let table_offset = bytes.unpack_le(raw, 8, 32)?
  let entry_size = bytes.unpack_le(raw, 2, 54)?
  let count = bytes.unpack_le(raw, 2, 56)?
  return Err(invalid(f"{location}: unexpected program header size {entry_size}")) when count != 0 and entry_size != 56
  let table = if count != 0 { ranged(location, table_offset, count * 56, "program headers")? } else { bytes.zero(0)? }
  var loads: List[List[Int]] = []
  var dynamic: List[Int] = []
  var index = 0
  while index < count {
    let at = index * 56
    let kind = bytes.unpack_le(table, 4, at)?
    let offset = bytes.unpack_le(table, 8, at + 8)?
    let vaddr = bytes.unpack_le(table, 8, at + 16)?
    let filesz = bytes.unpack_le(table, 8, at + 32)?
    if kind == 1 { loads = loads.push([offset, vaddr, filesz]) }
    if kind == 2 and dynamic.len() == 0 { dynamic = [offset, filesz] }
    index += 1
  }
  var tags: List[Int] = []
  var values: List[Int] = []
  if dynamic.len() > 0 {
    let blob = ranged(location, dynamic[0], dynamic[1], "dynamic section")?
    var at = 0
    while at + 16 <= blob.len() {
      let tag = bytes.unpack_le(blob, 8, at)?
      tags = tags.push(tag)
      values = values.push(bytes.unpack_le(blob, 8, at + 8)?)
      if tag == 0 { break }
      at += 16
    }
  }
  var strtab = 0
  var strsz = 0
  var soname_at = -1
  var seen_strtab = false
  var seen_strsz = false
  var position = 0
  while position < tags.len() {
    if tags[position] == 5 and !seen_strtab {
      strtab = values[position]
      seen_strtab = true
    }
    if tags[position] == 10 and !seen_strsz {
      strsz = values[position]
      seen_strsz = true
    }
    if tags[position] == 14 and soname_at < 0 { soname_at = position }
    position += 1
  }
  var strings = bytes.zero(0)?
  if strtab != 0 and strsz != 0 {
    var mapped = -1
    for load in loads {
      if mapped < 0 and load[1] <= strtab and strtab + strsz <= load[1] + load[2] { mapped = load[0] + (strtab - load[1]) }
    }
    return Err(invalid(f"{location}: STRTAB 0x{hex_digits(strtab)} is not mapped by any LOAD segment")) when mapped < 0
    strings = ranged(location, mapped, strsz, "string table")?
  }
  return Ok(null) when soname_at < 0
  Ok(c_string(strings, values[soname_at])?)
}

pure big_endian_magic(magic: List[Int]) -> Bool {
  magic == [254, 237, 250, 206] or magic == [254, 237, 250, 207]
}

proc macho_dylib_id(location: Path) -> Result[Str?, Error] {
  let first = head_bytes(location, 4)?
  let magic = [first.byte_at(index) ?? 0 for index in [0, 1, 2, 3] if index < first.len()]
  let spelled = [hex_byte(value) for value in magic].join(separator: "")
  if magic in [[202, 254, 186, 190], [190, 186, 254, 202], [202, 254, 186, 191], [191, 186, 254, 202]] {
    return Err(invalid(f"{location}: fat/universal Mach-O is not supported; build outputs are thin images"))
  }
  let wide = magic in [[207, 250, 237, 254], [254, 237, 250, 207]]
  let narrow = magic in [[206, 250, 237, 254], [254, 237, 250, 206]]
  return Err(invalid(f"{location}: not a Mach-O file (magic {spelled})")) when !wide and !narrow
  let big = big_endian_magic(magic)
  let header_size = if wide { 32 } else { 28 }
  let raw = head_bytes(location, header_size)?
  return Err(invalid(f"{location}: truncated Mach-O header")) when raw.len() < header_size
  let count = if big { bytes.unpack_be(raw, 4, 16)? } else { bytes.unpack_le(raw, 4, 16)? }
  let total = if big { bytes.unpack_be(raw, 4, 20)? } else { bytes.unpack_le(raw, 4, 20)? }
  let blob = match bytes.read_at(location, header_size, total) {
    Ok(data) => data
    Err(_) => { return Err(invalid(f"{location}: truncated load commands")) }
  }
  var offset = 0
  var found_at = -1
  var found_size = 0
  var index = 0
  while index < count {
    return Err(invalid(f"{location}: load command {index} runs past the header")) when offset + 8 > blob.len()
    let cmd = if big { bytes.unpack_be(blob, 4, offset)? } else { bytes.unpack_le(blob, 4, offset)? }
    let size = if big { bytes.unpack_be(blob, 4, offset + 4)? } else { bytes.unpack_le(blob, 4, offset + 4)? }
    return Err(invalid(f"{location}: malformed load command size {size}")) when size < 8 or offset + size > blob.len()
    if cmd == 13 and found_at < 0 {
      found_at = offset
      found_size = size
    }
    offset += size
    index += 1
  }
  return Ok(null) when found_at < 0
  let payload = blob.slice(found_at + 8, found_size - 8)
  return Err(invalid(f"{location}: load command 0xd is too short for its fields")) when payload.len() < 4
  let string_offset = if big { bytes.unpack_be(payload, 4, 0)? } else { bytes.unpack_le(payload, 4, 0)? }
  let rebased = string_offset - 8
  return Err(invalid(f"load command string offset {string_offset} is outside the command")) when rebased < 0 or rebased >= payload.len()
  var end = rebased
  while end < payload.len() and (payload.byte_at(end) ?? 0) != 0 { end += 1 }
  Ok(payload.slice(rebased, end - rebased).utf8() ?? "")
}

proc library_identity(location: Path, platform: Str) -> Result[Str, Error] {
  let key = if platform == "darwin" { "install_name" } else { "soname" }
  let found = match if platform == "darwin" { macho_dylib_id(location) } else { elf_soname(location) } {
    Ok(identity) => identity
    Err(failure) => {
      return Err(invalid(f"{location.basename()}: {failure.message}")) when is_invalid(failure)
      return Err(failure)
    }
  }
  if let identity = found { return Ok(identity) }
  Err(invalid(f"{location.basename()} declares no {key}"))
}

proc regular_file(root: Path, relative: Str) -> Result[Path, Error] {
  let location = fp"{root}/{relative}"
  return Err(invalid(f"{relative} is missing or not a regular file")) when (location.is_symlink() ?? false) or !(location.is_file() ?? false)
  Ok(location)
}

pure list_repr(items: List[Str]) -> Str {
  "[" + [python_repr(item) for item in items].join(separator: ", ") + "]"
}

pure link_names(library: Str, major: Str, platform: Str) -> List[Str] {
  if platform == "darwin" { [f"{library}.{major}.dylib", f"{library}.dylib"] } else { [f"{library}.so.{major}", f"{library}.so"] }
}

proc manifest_of(root: Path) -> Result[Any, Error] {
  let location = regular_file(root, FFMPEG_MANIFEST)?
  match json.decode(location.read_text() ?? "") {
    Ok(found) => Ok(found)
    Err(_) => Err(invalid(f"{FFMPEG_MANIFEST} is not valid JSON"))
  }
}

proc check_manifest_entry(root: Path, library: Str, entry: Map[Any], platform: Str) -> Result[Path, Error] {
  let key = if platform == "darwin" { "install_name" } else { "soname" }
  let digest_pattern = regex.compile("^[0-9a-f]{64}$")?
  let file_value = entry.get("file")?
  let identity_value = entry.get(key)?
  let sha_value = entry.get("sha256")?
  let file = file_value.require(Str) ?? ""
  let pattern = if platform == "darwin" { f"^lib/{library}\\.([0-9]+)(\\.[0-9]+)*\\.dylib$" } else { f"^lib/{library}\\.so\\.([0-9]+)(\\.[0-9]+)*$" }
  let selected = regex.compile(pattern)?
  if file_value.require(Str) is Err(_) or !selected.matches(file) {
    return Err(invalid(f"{library}: {repr_of(file_value)} is not a versioned library file in lib/"))
  }
  let major = selected.captures(file)[1]
  let wanted_identity = if platform == "darwin" { f"@rpath/{library}.{major}.dylib" } else { f"{library}.so.{major}" }
  if (identity_value.require(Str) ?? "\u{0}") != wanted_identity {
    return Err(invalid(f"{library}: manifest {key} {repr_of(identity_value)} does not match its major version"))
  }
  let wanted_links = [f"lib/{name}" for name in link_names(library, major, platform)] |> sort
  let listed = match entry.get("links")?.require(List[Any]) {
    Ok(found) => [item.require(Str) ?? json.encode(item) ?? "" for item in found] |> sort
    Err(_) => []
  }
  if entry.get("links")?.require(List[Any]) is Err(_) or listed != wanted_links {
    return Err(invalid(f"{library}: manifest links must be {list_repr(wanted_links)}"))
  }
  if sha_value.require(Str) is Err(_) or !digest_pattern.matches(sha_value.require(Str) ?? "") {
    return Err(invalid(f"{library}: manifest sha256 is malformed"))
  }
  let location = regular_file(root, file)?
  let actual = library_identity(location, platform)?
  if actual != (identity_value.require(Str) ?? "") {
    return Err(invalid(f"{library}: library reports {key} {python_repr(actual)}, expected {repr_of(identity_value)}"))
  }
  if location.read_bytes()?.sha256().hex() != (sha_value.require(Str) ?? "") {
    return Err(invalid(f"{library}: sha256 does not match the manifest"))
  }
  for link in wanted_links {
    let link_path = fp"{root}/{link}"
    let resolved = link_path.resolve() ?? link_path
    let same = (link_path.is_symlink() ?? false) and sync_locked.link_text(link_path) == fp"{file}".basename() and
               fs.stat(resolved, follow_symlinks: true)?.ino == fs.stat(location, follow_symlinks: true)?.ino
    return Err(invalid(f"{library}: {link} is not a symlink to {fp"{file}".basename()}")) when !same
  }
  Ok(location)
}

proc check_bundled_entry(root: Path, library: Str, entry: Map[Any], platform: Str) -> Result[Path, Error] {
  let key = "soname"
  let file_value = entry.get("file")?
  let identity_value = entry.get(key)?
  let sha_value = entry.get("sha256")?
  let file = file_value.require(Str) ?? ""
  let selected = regex.compile(f"^lib/({library}\\.so\\.[0-9]+)$")?
  let identity = identity_value.require(Str) ?? "\u{0}"
  if file_value.require(Str) is Err(_) or !selected.matches(file) or identity != selected.captures(file)[1] {
    return Err(invalid(f"{library}: {repr_of(file_value)} must be lib/<{key}> with {key} {repr_of(identity_value)}"))
  }
  let links = entry.get("links")?.require(List[Any]) ?? [json.decode("0")?]
  return Err(invalid(f"{library}: a bundled library has no links")) when links.len() != 0
  if sha_value.require(Str) is Err(_) or !regex.compile("^[0-9a-f]{64}$")?.matches(sha_value.require(Str) ?? "") {
    return Err(invalid(f"{library}: manifest sha256 is malformed"))
  }
  let location = regular_file(root, file)?
  let actual = library_identity(location, platform)?
  if actual != identity {
    return Err(invalid(f"{library}: library reports {key} {python_repr(actual)}, expected {repr_of(identity_value)}"))
  }
  return Err(invalid(f"{library}: sha256 does not match the manifest")) when location.read_bytes()?.sha256().hex() != (sha_value.require(Str) ?? "")
  Ok(location)
}

proc verified_libraries(root: Path, platform: Str) -> Result[List[Path], Error] {
  let manifest = manifest_of(root)?
  let object = match manifest.require(Map[Any]) {
    Ok(found) => found
    Err(_) => { return Err(invalid(f"{FFMPEG_MANIFEST} libraries must be an object")) }
  }
  let libraries = match object.get("libraries") {
    Ok(found) => match found.require(Map[Any]) {
      Ok(entries) => entries
      Err(_) => { return Err(invalid(f"{FFMPEG_MANIFEST} libraries must be an object")) }
    }
    Err(_) => { return Err(invalid(f"{FFMPEG_MANIFEST} libraries must be an object")) }
  }
  let names = libraries.keys().to_set()
  let carries_bundled = platform == "linux" and [name for name in FFMPEG_BUNDLED if name in names].len() > 0
  let bundled = if carries_bundled { FFMPEG_BUNDLED } else { [] }
  if names != (FFMPEG_LIBRARIES + bundled).to_set() {
    let also = if platform == "linux" { ", optionally with both libva and libva-drm" } else { "" }
    return Err(invalid(f"{FFMPEG_MANIFEST} libraries must be exactly {FFMPEG_LIBRARIES.join(separator: ", ")}{also}"))
  }
  let key = if platform == "darwin" { "install_name" } else { "soname" }
  var files: List[Path] = []
  for library in FFMPEG_LIBRARIES + bundled {
    let shape = f"{library}: manifest entry must have file, links, {key}, and sha256"
    let entry = match libraries.get(library)?.require(Map[Any]) {
      Ok(found) => found
      Err(_) => { return Err(invalid(shape)) }
    }
    return Err(invalid(shape)) when entry.keys().to_set() != ["file", "links", key, "sha256"].to_set()
    files = files.push(if library in FFMPEG_LIBRARIES { check_manifest_entry(root, library, entry, platform)? } else { check_bundled_entry(root, library, entry, platform)? })
  }
  Ok(files)
}

proc verified_programs(root: Path) -> Result[List[Path], Error] {
  var programs: List[Path] = []
  for name in FFMPEG_COMMANDS {
    let location = regular_file(root, f"bin/{name}")?
    return Err(invalid(f"bin/{name} is not executable")) when !(fs.access(location, execute: true) ?? false)
    programs = programs.push(location)
  }
  Ok(programs)
}

proc runtime_problem(site: sync_locked.Site, release: Path) -> Result[Str, Error] {
  return Ok(f"{release} is not a release directory") when (release.is_symlink() ?? false) or !(release.is_dir() ?? false)
  let libraries = match verified_libraries(release, site.platform) {
    Ok(found) => found
    Err(failure) => { return Ok(failure.message) }
  }
  let programs = match verified_programs(release) {
    Ok(found) => found
    Err(failure) => { return Ok(failure.message) }
  }
  if site.platform == "darwin" {
    for checked in programs + libraries {
      if run_program(site, ["codesign", "--verify", "--strict", checked.display()], true)?.code != 0 {
        return Ok(f"code signature check failed for {checked.relative_to(release)}")
      }
    }
  }
  for program in programs {
    let result = run_program(site, [program.display(), "-version"], true)?
    if result.code != 0 {
      let output = result.stderr + result.stdout
      let lines = output.trim().lines()
      let detail = if lines.len() > 0 { lines[0] } else { f"exit status {result.code}" }
      let hint = if site.platform == "linux" and "libva" in output { "; ffmpeg needs the system libva and libva-drm (Alpine: apk add libva)" } else { "" }
      return Ok(f"{program.basename()} does not run: {detail}{hint}")
    }
  }
  Ok("")
}

pure normalized_member(name: Str) -> Str? {
  return null when name.starts_with("/") or "\u{0}" in name
  let parts = [part for part in name.split("/") if part not in ["", "."]]
  return null when parts.len() == 0 or ".." in parts
  parts.join(separator: "/")
}

pure escapes_root(name: Str, link: Str) -> Bool {
  let directory = name.split("/")[0..name.split("/").len() - 1]
  var stack: List[Str] = []
  for part in directory + link.split("/") {
    if part in ["", "."] { continue }
    if part == ".." {
      if stack.len() > 0 and stack[stack.len() - 1] != ".." { stack = stack[0..stack.len() - 1] } else { stack = stack.push("..") }
    } else {
      stack = stack.push(part)
    }
  }
  stack.len() > 0 and stack[0] == ".."
}

proc runtime_members(archive_path: Path, zipped: Bool, label: Str) -> Result[List[Member], Error] {
  let entries = if zipped { archive.list(archive_path, .Zip)? |> collect() } else { archive.list(archive_path, .Tar, compression: .Auto)? |> collect() }
  var members: List[Member] = []
  for entry in entries {
    let raw = entry.path.display()
    let name = if let found = normalized_member(raw) { found } else {
      return Err(invalid(f"unsafe archive member path: {python_repr(raw)}"))
    }
    let link = (entry.link_name ?? p"").display()
    if entry.kind == .File {
      members = members.push(Member(name: name, kind: "file", size: entry.size ?? 0, link: ""))
    } else if entry.kind == .Directory {
      members = members.push(Member(name: name, kind: "directory", size: 0, link: ""))
    } else if entry.kind == .Symlink {
      if link == "" or link.starts_with("/") or "\u{0}" in link { return Err(invalid(f"unsafe archive link target: {python_repr(link)}")) }
      return Err(invalid(f"archive link escapes the root: {python_repr(link)}")) when escapes_root(name, link)
      members = members.push(Member(name: name, kind: "symlink", size: 0, link: link))
    } else if entry.kind == .Hardlink {
      members = members.push(Member(name: name, kind: "hardlink", size: 0, link: normalized_member(link) ?? ""))
    } else {
      let code = if zipped {
        if entry.kind == .Fifo { "'0o10000'" } else if entry.kind == .CharDevice { "'0o20000'" } else { "'0o60000'" }
      } else {
        if entry.kind == .Fifo { "b'6'" } else if entry.kind == .CharDevice { "b'3'" } else { "b'4'" }
      }
      return Err(invalid(f"{label}: unsupported member type {code} in {python_repr(raw)}"))
    }
  }
  Ok(members)
}

proc plan_members(members: List[Member], top: Str) -> Result[Unit, Error] {
  var by_name: Map[Member] = {}
  var order: List[Str] = []
  var total = 0
  for member in members {
    return Err(invalid(f"member {python_repr(member.name)} is outside {top}/")) when member.name.split("/")[0] != top
    return Err(invalid(f"duplicate member {python_repr(member.name)}")) when member.name in by_name
    if member.kind == "hardlink" {
      return Err(invalid(f"member {python_repr(member.name)} is neither a file, a directory, nor a symlink"))
    }
    total += member.size
    by_name = by_name.set(member.name, member)
    order = order.push(member.name)
  }
  return Err(invalid("archive expands beyond the size limit")) when total > MAX_EXTRACTED_BYTES
  var top_is_not_directory = false
  if top in by_name { top_is_not_directory = by_name.get(top)?.kind != "directory" }
  return Err(invalid(f"archive has no {top}/ directory")) when order.len() == 0 or top_is_not_directory
  for name in order {
    let parts = name.split("/")
    var depth = 1
    while depth < parts.len() {
      let ancestor_name = parts[0..depth].join(separator: "/")
      if ancestor_name in by_name {
        let ancestor = by_name.get(ancestor_name)?
        if ancestor.kind != "directory" {
          return Err(invalid(f"member {python_repr(name)} lies below non-directory {python_repr(ancestor.name)}"))
        }
      }
      depth += 1
    }
  }
  for name in order {
    let member = by_name.get(name)?
    if member.kind != "symlink" { continue }
    let relative = if name.count_chars() > top.count_chars() { name[top.count_chars() + 1..] } else { "" }
    let parts = relative.split("/")
    return Err(invalid(f"symlink {python_repr(name)} is not directly in lib/")) when parts.len() != 2 or parts[0] != "lib"
    var seen: List[Str] = [name]
    var current = member
    while current.kind == "symlink" {
      let target = current.link
      if target in [".", ".."] or "/" in target {
        return Err(invalid(f"symlink {python_repr(current.name)} target {python_repr(target)} is not a sibling filename"))
      }
      let resolved = f"{top}/lib/{target}"
      return Err(invalid(f"symlink {python_repr(name)} is cyclic")) when resolved in seen
      seen = seen.push(resolved)
      return Err(invalid(f"symlink {python_repr(current.name)} is dangling")) when resolved not in by_name
      current = by_name.get(resolved)?
    }
    return Err(invalid(f"symlink {python_repr(name)} does not resolve to a regular file")) when current.kind != "file"
  }
  Ok()
}

proc check_identity(root: Path, triple: Str, version: Str, commit: Str, asset: Str) -> Result[Unit, Error] {
  let manifest = manifest_of(root)?
  expect_field(manifest, ["profile"], "runtime")?
  expect_field(manifest, ["target"], triple)?
  expect_field(manifest, ["sources", "ffmpeg", "version"], version)?
  expect_field(manifest, ["producer", "commit"], commit)?
  expect_field(manifest, ["release", "archive"], asset)
}

proc expect_field(manifest: Any, keys: List[Str], expected: Str) -> Result[Unit, Error] {
  let found = lookup_repr(manifest, keys)
  if found != python_repr(expected) {
    return Err(invalid(f"{FFMPEG_MANIFEST} {keys.join(separator: ".")} is {found}, expected {python_repr(expected)}"))
  }
  Ok()
}

proc lookup_repr(root: Any, keys: List[Str]) -> Str {
  var current = root
  var missing = false
  for key in keys {
    if missing { continue }
    match current.require(Map[Any]) {
      Ok(object) => {
        match object.get(key) {
          Ok(next) => { current = next }
          Err(_) => { missing = true }
        }
      }
      Err(_) => { missing = true }
    }
  }
  if missing { "None" } else { repr_of(current) }
}

proc extract_runtime(archive_path: Path, top: Str, staged: Path, releases: Path) -> Result[Unit, Error] {
  let scratch = fs.tempdir_in(releases)?
  defer { let _ = scratch.close() }
  let tree = scratch.host_path()?
  let named = tree.basename()
  let label = if named.starts_with(".") { named[1..] } else { named }
  let zipped = is_zip(archive_path)?
  let extracted = if zipped {
    archive.extract(archive_path, tree, .Zip, collision: .Replace, links: .Verbatim, special: .Refuse)
  } else {
    archive.extract(archive_path, tree, .Tar, compression: .Auto, collision: .Replace, links: .Verbatim, special: .Refuse)
  }
  match extracted {
    Ok(_) => {}
    Err(failure) => {
      if failure is ArchiveError.Corrupt or failure is ArchiveError.Truncated {
        return Err(invalid(f"{label}: not a readable {if zipped { "zip" } else { "tar" }} archive: {failure.message}"))
      }
      plan_members(runtime_members(archive_path, zipped, label)?, top)?
      return Err(invalid(f"cannot extract: {failure.message}"))
    }
  }
  plan_members(runtime_members(archive_path, zipped, label)?, top)?
  settle_directories(tree, 511 - fs.umask()?.bit_and(511))?
  let root = fp"{tree}/{top}"
  return Err(invalid(f"archive has no {top}/ directory")) when !(root.is_dir() ?? false)
  let children = fs.children(root)? |> collect()
  for child in children {
    child.path.rename(to: fp"{staged}/{child.name}", overwrite: true)?
  }
  Ok()
}

type Resolved = {asset: Str, url: Str, expected: Str, top: Str}

pure regex_escaped(text: Str) -> Str {
  var escaped = ""
  for part in text.split("") {
    escaped += if part in ["\\", ".", "+", "*", "?", "(", ")", "[", "]", "{", "}", "^", "$", "|"] { "\\" + part } else { part }
  }
  escaped
}

proc runtime_asset(site: sync_locked.Site, tool: Str, tag: Str, triple: Str, upstream: Str) -> Result[Resolved, Error] {
  let base = f"https://github.com/{FFMPEG_REPOSITORY}/releases/download/{tag}"
  let missing = f"the {triple} runtime archive is not listed in {tag}"
  if regex.compile("^release-[0-9a-f]{40}$")?.matches(tag) {
    let found = if let listing = sync_release.release_listing(base, "ffmpeg-runtime", triple, upstream)? { listing } else {
      return Err(FfmpegUnavailable.Missing(missing))
    }
    sync_release.check_release_manifest(site, tool, base, tag, "ffmpeg-runtime", triple, found.version, found.asset, found.sums)?
    return Err(FfmpegUnavailable.Missing(missing)) when found.sha256.count_chars() != 64
    var top = found.asset
    if top.ends_with(".tar.xz") { top = top[0..top.count_chars() - 7] }
    if top.ends_with(".zip") { top = top[0..top.count_chars() - 4] }
    return Ok(Resolved(asset: found.asset, url: f"{base}/{found.asset}", expected: found.sha256, top: top))
  }
  let sums = match sync_fetch.get(f"{base}/SHA256SUMS", MAX_TEXT) {
    Ok(response) => response.body.utf8() ?? ""
    Err(_) => { return Err(FfmpegUnavailable.Missing(f"SHA256SUMS is unavailable in {tag}")) }
  }
  let suffix = f"-{triple}-runtime.tar.gz"
  var listed: List[List[Str]] = []
  for line in sums.lines() {
    let fields = line.words()
    if fields.len() == 2 and fields[0].count_chars() == 64 and fields[1].starts_with("ffmpeg-") and fields[1].ends_with(suffix) {
      listed = listed.push(fields)
    }
  }
  return Err(FfmpegUnavailable.Missing(missing)) when listed.len() != 1
  let expected = listed[0][0]
  let asset = listed[0][1]
  let name = if upstream != "" { regex_escaped(upstream) } else { ".*" }
  let shaped = regex.compile(f"^ffmpeg-{name}\\+{regex_escaped(tag)}-{regex_escaped(triple)}-runtime\\.tar\\.gz$")?
  let clean = regex.compile("^[A-Za-z0-9._+-]*$")?
  return Err(FfmpegUnavailable.Missing(missing)) when !shaped.matches(asset) or !clean.matches(asset)
  Ok(Resolved(asset: asset, url: f"{base}/{asset.replace("+", with: "%2B")}", expected: expected, top: asset[0..asset.count_chars() - 7]))
}

proc replace_directory(site: sync_locked.Site, tool: Str, staged: Path, target: Path) -> Result[Unit, Error] {
  var old: Path? = null
  if sync_locked.lexists(target) {
    let aside = fp"{target.parent()}/.{tool}-old.{process.current_pid()?}"
    let _ = aside.remove(missing_ok: true)
    match target.rename(to: aside, overwrite: false) {
      Ok(_) => { old = aside }
      Err(_) => { return Err(sync_locked.skip(site, tool, f"could not replace {target}")) }
    }
  }
  match staged.rename(to: target, overwrite: false) {
    Ok(_) => {}
    Err(_) => {
      if let aside = old { aside.rename(to: target, overwrite: true)? }
      return Err(sync_locked.skip(site, tool, f"could not install {target}"))
    }
  }
  if let aside = old { let _ = aside.remove(missing_ok: true) }
  Ok()
}

type Runtime = {directory: Path, claims: List[sync_ownership.Owned], changed: Bool, created: Bool = false}

proc install_ffmpeg_release(site: sync_locked.Site, home: Path, tool: Str, tag: Str, triple: Str, upstream: Str) -> Result[Runtime, Error] {
  let releases = fp"{home}/releases"
  if (releases.is_symlink() ?? false) or (sync_locked.lexists(releases) and !(releases.is_dir() ?? false)) {
    return Err(sync_locked.skip(site, tool, f"{releases} is not a directory"))
  }
  let release_dir = fp"{releases}/{tag}-{triple}-runtime"
  let exists = sync_locked.lexists(release_dir)
  if exists and runtime_problem(site, release_dir)? == "" {
    return Ok(Runtime(directory: release_dir, claims: [], changed: false))
  }
  if (release_dir.is_symlink() ?? false) or (exists and !(release_dir.is_dir() ?? false)) {
    return Err(sync_locked.skip(site, tool, f"{release_dir} is not a release directory"))
  }
  let resolved = runtime_asset(site, tool, tag, triple, upstream)?
  let claims = sync_locked.claim_dirs(site, releases)?
  releases.mkdir(parents: true)?
  sync_locked.fetching(site, f"Downloading {resolved.asset} ...")
  let staged = fs.temp_sibling(fp"{releases}/ffmpeg")?
  defer { let _ = staged.remove() }
  staged.mkdir()?
  let downloads = fs.tempdir()?
  defer { let _ = downloads.close() }
  let archive_path = fp"{downloads.host_path()?}/{resolved.asset}"
  match sync_fetch.download(resolved.url, MAX_BODY, archive_path) {
    Ok(_) => {}
    Err(_) => { return Err(sync_locked.skip(site, tool, f"{resolved.asset} download failed")) }
  }
  return Err(sync_locked.skip(site, tool, f"{resolved.asset} checksum mismatch")) when hash.sha256(archive_path)?.hex() != resolved.expected
  match extract_runtime(archive_path, resolved.top, staged, releases) {
    Ok(_) => {}
    Err(failure) => {
      return Err(sync_locked.skip(site, tool, f"{resolved.asset}: {failure.message}")) when is_invalid(failure)
      return Err(failure)
    }
  }
  if regex.compile("^release-[0-9a-f]{40}$")?.matches(tag) {
    let version = resolved.top[15..resolved.top.count_chars() - triple.count_chars() - 1]
    match check_identity(staged, triple, version, tag[8..], resolved.asset) {
      Ok(_) => {}
      Err(failure) => {
        return Err(sync_locked.skip(site, tool, f"{resolved.asset}: {failure.message}")) when is_invalid(failure)
        return Err(failure)
      }
    }
  }
  sync_ownership.set_directory_mode(staged, 493)?
  let problem = runtime_problem(site, staged)?
  return Err(sync_locked.skip(site, tool, f"{resolved.asset}: {problem}")) when problem != ""
  sync_locked.intend(site, [sync_locked.owned("D", release_dir)])?
  replace_directory(site, tool, staged, release_dir)?
  Ok(Runtime(directory: release_dir, claims: claims + [sync_locked.owned("D", release_dir)], changed: true, created: true))
}

proc ffmpeg_pinned_tags(site: sync_locked.Site, pin: Path) -> Result[List[Str], Error] {
  let tags = if pin.is_file() ?? false { pin.read_text()?.words() } else { [] }
  let shape = regex.compile("^([0-9]{8}(-r[0-9]+)?|release-[0-9a-f]{40})$")?
  for tag in tags {
    return Err(sync_locked.skip(site, "ffmpeg", f"{pin} does not name a release")) when !shape.matches(tag)
  }
  Ok(tags)
}

proc prune_ffmpeg_releases(site: sync_locked.Site, home: Path, triple: Str) -> Result[sync_locked.Effect, Error] {
  let releases = fp"{home}/releases"
  let idle = sync_locked.Effect(claims: [], removed: [], changed: false)
  if !(releases.is_dir() ?? false) or (releases.is_symlink() ?? false) { return Ok(idle) }
  var keep: List[Str] = []
  var claims: List[sync_ownership.Owned] = []
  let current = fp"{home}/current"
  if current.is_symlink() ?? false { keep = keep.push((current.readlink() ?? p"").basename()) }
  let pins = fp"{home}/pins"
  if pins.is_dir() ?? false {
    let pin_entries = fs.children(pins)? |> collect()
    for pin in pin_entries {
      for tag in ffmpeg_pinned_tags(site, pin.path)? {
        keep = keep.push(f"{tag}-{triple}-runtime")
      }
      claims = claims + [sync_locked.owned("F", pin.path)]
    }
  }
  let retired = regex.compile(f"^([0-9]{{8}}(-r[0-9]+)?|release-[0-9a-f]{{40}})-{regex_escaped(triple)}(-runtime)?$")?
  var removed: List[Path] = []
  let names = [entry.name for entry in fs.children(releases)? |> collect()] |> sort
  for name in names {
    let entry = fp"{releases}/{name}"
    if (entry.is_symlink() ?? false) or !(entry.is_dir() ?? false) { continue }
    if name in keep {
      claims = claims + [sync_locked.owned("D", entry)]
    } else if name.starts_with(".ffmpeg.") or retired.matches(name) {
      let _ = entry.remove()
      removed = removed.push(entry)
    }
  }
  Ok(sync_locked.Effect(claims: claims, removed: removed, changed: removed.len() > 0))
}

proc ffmpeg_spec(site: sync_locked.Site, home: Path) -> Spec {
  Spec(tool: "ffmpeg", home: home, commands: FFMPEG_COMMANDS, state_name: "ffmpeg", in_bin: true, asset: "", url: "", sums_url: "", release_dir: home,
       ok_message: "", install_message: "", release: Release(tag: "", asset: "", version: "", base: "", sums: ""), product: "", triple: "",
       image_zip: "", image: "", top: "")
}

proc activate_ffmpeg_release(site: sync_locked.Site, home: Path, release_dir: Path, tag: Str) -> Result[sync_locked.Effect, Error] {
  let current = fp"{home}/current"
  let pointed = sync_locked.link_text(current)
  var linked = true
  for command in FFMPEG_COMMANDS {
    let launcher = fp"{site.dest}/{command}"
    if !(launcher.is_symlink() ?? false) or sync_locked.link_text(launcher) != fp"{home}/current/bin/{command}".display() or !(sync_locked.followed_file(launcher) or sync_locked.followed_dir(launcher)) {
      linked = false
    }
  }
  if pointed == release_dir.display() and linked and sync_locked.state_text(site, "ffmpeg") == tag {
    let claims = [sync_locked.owned("F", fp"{site.dest}/{command}") for command in FFMPEG_COMMANDS] +
                 [sync_locked.owned("D", release_dir), sync_locked.owned("F", current), sync_locked.owned("F", fp"{site.state}/ffmpeg")]
    sync_locked.current(site, f"ffmpeg is current ({tag})")
    return Ok(sync_locked.Effect(claims: claims, removed: [], changed: false))
  }
  if pointed != release_dir.display() {
    match sync_locked.link_claimed(site, current, release_dir.display()) {
      Ok(_) => {}
      Err(_) => { return Err(sync_locked.skip(site, "ffmpeg", f"could not switch {current}")) }
    }
  }
  var claims = [sync_locked.owned("D", release_dir), sync_locked.owned("F", current)]
  claims = claims.push(sync_locked.write_state(site, "ffmpeg", tag)?)
  for command in FFMPEG_COMMANDS {
    claims = claims + ensure_bundle_link(site, ffmpeg_spec(site, home), command)?
  }
  sync_locked.ok(site, f"Installed {site.dest}/ffmpeg and {site.dest}/ffprobe ({tag})")
  Ok(sync_locked.Effect(claims: claims, removed: [], changed: true))
}

proc install_ffmpeg(site: sync_locked.Site) -> Result[sync_locked.Effect, Error] {
  let triple = build_triple(site.platform, arch_of(site))
  return Err(sync_locked.skip(site, "ffmpeg", f"no ffmpeg-build release for {site.platform}/{arch_of(site)}")) when triple == ""
  let found = if let release = build_release(site, "ffmpeg", FFMPEG_REPOSITORY, "ffmpeg-runtime", triple)? { release } else {
    return unchecked(site, "ffmpeg", "no release found")
  }
  let home = home_of(site, "FFMPEG_HOME", "ffmpeg")?
  var claims: List[sync_ownership.Owned] = []
  for command in FFMPEG_COMMANDS {
    let existing = fp"{site.dest}/{command}"
    if sync_locked.lexists(existing) {
      let target = sync_locked.link_text(existing)
      let by_release = release_target(home.display(), FFMPEG_COMMANDS, target, true)
      claims = claims + by_release.claims
      if !by_release.ok {
        let by_current = current_target(home, FFMPEG_COMMANDS, target, true)
        claims = claims + by_current.claims
        if !by_current.ok and target != fp"{home}/current/bin/{command}".display() {
          return Err(sync_locked.skip(site, "ffmpeg", f"{existing} is not a dl-managed symlink"))
        }
      }
    }
  }
  let current = fp"{home}/current"
  if sync_locked.lexists(current) and !(current.is_symlink() ?? false) {
    return Err(sync_locked.skip(site, "ffmpeg", f"{current} is not a dl-managed symlink"))
  }
  let installed_release = match install_ffmpeg_release(site, home, "ffmpeg", found.tag, triple, "") {
    Ok(runtime) => runtime
    Err(failure) => {
      return unchecked(site, "ffmpeg", failure.message) when failure is FfmpegUnavailable.Missing
      return Err(failure)
    }
  }
  let activated = activate_ffmpeg_release(site, home, installed_release.directory, found.tag)?
  let pruned = prune_ffmpeg_releases(site, home, triple)?
  Ok(sync_locked.Effect(claims: claims + installed_release.claims + activated.claims + pruned.claims, removed: activated.removed + pruned.removed,
                        changed: installed_release.changed or activated.changed or pruned.changed))
}

proc host_is_musl(site: sync_locked.Site) -> Result[Bool, Error] {
  return Ok(true) when sync_inventory.host_path("/etc/alpine-release")?.exists() ?? false
  return Ok(false) when !which(site, "ldd")?
  let ran = run_program(site, ["ldd", "--version"], true)?
  Ok("musl" in (ran.stdout + ran.stderr).lower())
}

proc write_ffmpeg_pin(site: sync_locked.Site, home: Path, tool: Str, tags: List[Str]) -> Result[sync_locked.Effect, Error] {
  let pins = fp"{home}/pins"
  if (pins.is_symlink() ?? false) or (sync_locked.lexists(pins) and !(pins.is_dir() ?? false)) {
    return Err(sync_locked.skip(site, tool, f"{pins} is not a directory"))
  }
  let pin = fp"{pins}/{tool}"
  var claims: List[sync_ownership.Owned] = []
  var changed = false
  if ffmpeg_pinned_tags(site, pin)? != tags {
    claims = sync_locked.claim_dirs(site, pins)?
    pins.mkdir(parents: true)?
    var text = ""
    for tag in tags { text += tag + "\n" }
    sync_locked.intend(site, [sync_locked.owned("F", pin)])?
    pin.write_atomic(text)?
    pin.chmod(384)?
    changed = true
  }
  Ok(sync_locked.Effect(claims: claims + [sync_locked.owned("F", pin)], removed: [], changed: changed))
}

proc ensure_ffmpeg_runtime(site: sync_locked.Site, home: Path, tool: Str, tag: Str, upstream: Str) -> Result[Runtime, Error] {
  let shaped = regex.compile("^(?:[0-9]{8}(?:-r[0-9]+)?|release-[0-9a-f]{40})$")?
  return Err(sync_locked.skip(site, tool, f"{python_repr(tag)} is not an ffmpeg-build release tag")) when !shaped.matches(tag)
  let triple = build_triple(site.platform, arch_of(site))
  let installed_release = match install_ffmpeg_release(site, home, tool, tag, triple, upstream) {
    Ok(runtime) => runtime
    Err(failure) => {
      return Err(sync_locked.skip(site, tool, failure.message)) when failure is FfmpegUnavailable.Missing
      return Err(failure)
    }
  }
  let previous = ffmpeg_pinned_tags(site, fp"{home}/pins/{tool}")?
  var kept: List[Str] = []
  for old in previous {
    if old != tag { kept = kept.push(old) }
  }
  let pinned = write_ffmpeg_pin(site, home, tool, kept + [tag])?
  Ok(Runtime(directory: installed_release.directory, claims: installed_release.claims + pinned.claims + [sync_locked.owned("D", installed_release.directory)],
             changed: installed_release.changed or pinned.changed, created: installed_release.created))
}

proc release_previous_ffmpeg_runtimes(site: sync_locked.Site, home: Path, tool: Str, tag: Str) -> Result[sync_locked.Effect, Error] {
  let pinned = write_ffmpeg_pin(site, home, tool, [tag])?
  let pruned = prune_ffmpeg_releases(site, home, build_triple(site.platform, arch_of(site)))?
  Ok(sync_locked.Effect(claims: pinned.claims + pruned.claims, removed: pruned.removed, changed: pinned.changed or pruned.changed))
}

proc player_runtime_pin(site: sync_locked.Site, declared: Str) -> Result[List[Str], Error] {
  let text = declared.trim()
  let parts = text.split("+")
  let upstream = regex.compile("^[0-9]+(?:\\.[0-9]+)*$")?
  let tag = regex.compile("^(?:[0-9]{8}(?:-r[0-9]+)?|release-[0-9a-f]{40})$")?
  if parts.len() != 2 or !upstream.matches(parts[0]) or !tag.matches(parts[1]) {
    return Err(sync_locked.skip(site, "player", "the release does not declare its FFmpeg runtime as <ffmpeg>+release-<commit>"))
  }
  Ok(parts)
}

proc player_vendored_runtime(site: sync_locked.Site, declared: Str) -> Result[Str, Error] {
  let text = declared.trim()
  let pattern = regex.compile("^[0-9]+(?:\\.[0-9]+)*\\+vendored-[0-9a-f]{40}$")?
  if !pattern.matches(text) {
    return Err(sync_locked.skip(site, "player", "the release does not declare its FFmpeg runtime as <ffmpeg>+vendored-<commit>"))
  }
  Ok(text)
}

proc player_declares_vendored(site: sync_locked.Site, declared: Str) -> Result[Bool, Error] {
  let pattern = regex.compile("^[0-9]+(?:\\.[0-9]+)*\\+vendored-[0-9a-f]{40}$")?
  Ok(pattern.matches(declared.trim()))
}

proc pinned_player_runtime(site: sync_locked.Site, home: Path) -> Result[Path?, Error] {
  let tags = ffmpeg_pinned_tags(site, fp"{home}/pins/player")?
  return Ok(null) when tags.len() != 1
  let release = fp"{home}/releases/{tags[0]}-{build_triple(site.platform, arch_of(site))}-runtime"
  if runtime_problem(site, release)? != "" { return Ok(null) }
  Ok(release)
}

proc player_smoke(site: sync_locked.Site, executable: Path) -> Result[Unit, Error] {
  let result = run_program(site, [executable.display(), "--version"], true)?
  if result.code != 0 {
    let lines = (result.stderr + result.stdout).trim().lines()
    let detail = if lines.len() > 0 { lines[0] } else { f"{result.code}" }
    return Err(sync_locked.skip(site, "player", f"the release does not run: {detail}"))
  }
  Ok()
}

pure plist_text(text: Str) -> Str {
  text.replace("&lt;", with: "<").replace("&gt;", with: ">").replace("&quot;", with: "\"").replace("&apos;", with: "'").replace("&amp;", with: "&")
}

proc plist_runtime(text: Str) -> Result[Str, Error] {
  let tokens = regex.compile("(?s)<!--.*?-->|<\\?.*?\\?>|<!\\[CDATA\\[.*?\\]\\]>|<![^>]*>|<[^>]+>|[^<]+")?
  var stack: List[Str] = []
  var key = ""
  var buffer = ""
  var found = ""
  var capture = false
  var rooted = false
  for item in tokens.find(text) {
    let token = item.text
    let size = token.count_chars()
    if token.starts_with("<![CDATA[") {
      buffer += token[9..size - 3]
    } else if token.starts_with("<!--") or token.starts_with("<?") or token.starts_with("<!") {
      continue
    } else if token.starts_with("</") {
      let name = token[2..size - 1].trim()
      return Err(invalid("Info.plist is malformed")) when stack.len() == 0 or stack[stack.len() - 1] != name
      if stack.len() == 3 and name == "key" { key = plist_text(buffer) }
      if stack.len() == 3 and capture and name == "string" {
        found = plist_text(buffer)
        capture = false
      }
      stack = stack[0..stack.len() - 1]
      buffer = ""
    } else if token.starts_with("<") {
      let closed = token.ends_with("/>")
      let inner = token[1..size - (if closed { 2 } else { 1 })].trim()
      let words = inner.words()
      return Err(invalid("Info.plist is malformed")) when words.len() == 0
      let name = words[0]
      if stack.len() == 0 { rooted = true }
      if stack.len() == 2 and name != "key" and key == "PlayerFFmpegRuntime" {
        found = ""
        capture = name == "string"
      }
      if !closed { stack = stack.push(name) }
      buffer = ""
    } else {
      buffer += token
    }
  }
  return Err(invalid("Info.plist is malformed")) when stack.len() != 0 or !rooted
  Ok(found)
}

proc bplist_extent(raw: Bytes, at: Int, info: Int) -> Result[List[Int], Error] {
  return Ok([info, at + 1]) when info != 15
  let marker = bytes.unpack_be(raw, 1, at + 1)?
  return Err(invalid("Info.plist is malformed")) when marker.bit_and(240) != 16 or marker.bit_and(15) > 3
  let width = [1, 2, 4, 8][marker.bit_and(15)]
  Ok([bytes.unpack_be(raw, width, at + 2)?, at + 2 + width])
}

proc bplist_string(raw: Bytes, table: Int, offset_size: Int, index: Int) -> Result[Str, Error] {
  let at = bytes.unpack_be(raw, offset_size, table + index * offset_size)?
  let marker = bytes.unpack_be(raw, 1, at)?
  let kind = marker.bit_and(240)
  return Ok("") when kind != 80 and kind != 96
  let extent = bplist_extent(raw, at, marker.bit_and(15))?
  if kind == 80 { return Ok(raw.slice(extent[1], extent[0]).utf8() ?? "") }
  var units: List[Int] = []
  var position = 0
  while position < extent[0] {
    let unit = bytes.unpack_be(raw, 2, extent[1] + position * 2)?
    return Ok("") when unit > 127
    units = units.push(unit)
    position += 1
  }
  Ok(bytes.from_ints(units)?.utf8() ?? "")
}

proc bplist_runtime(raw: Bytes) -> Result[Str, Error] {
  let size = raw.len()
  return Err(invalid("Info.plist is malformed")) when size < 40
  let offset_size = bytes.unpack_be(raw, 1, size - 26)?
  let ref_size = bytes.unpack_be(raw, 1, size - 25)?
  let top = bytes.unpack_be(raw, 8, size - 16)?
  let table = bytes.unpack_be(raw, 8, size - 8)?
  let at = bytes.unpack_be(raw, offset_size, table + top * offset_size)?
  let marker = bytes.unpack_be(raw, 1, at)?
  return Err(invalid("Info.plist is malformed")) when marker.bit_and(240) != 208
  let extent = bplist_extent(raw, at, marker.bit_and(15))?
  var found = ""
  var index = 0
  while index < extent[0] {
    let key = bplist_string(raw, table, offset_size, bytes.unpack_be(raw, ref_size, extent[1] + index * ref_size)?)?
    if key == "PlayerFFmpegRuntime" {
      found = bplist_string(raw, table, offset_size, bytes.unpack_be(raw, ref_size, extent[1] + (extent[0] + index) * ref_size)?)?
    }
    index += 1
  }
  Ok(found)
}

proc player_declared_runtime(site: sync_locked.Site, app: Path) -> Result[Str, Error] {
  let location = fp"{app}/Contents/Info.plist"
  let raw = match location.read_bytes() {
    Ok(found) => found
    Err(_) => { return Err(sync_locked.skip(site, "player", "Info.plist is unreadable")) }
  }
  let parsed = if raw.starts_with(bytes.from_text("bplist00")) { bplist_runtime(raw) } else { plist_runtime(raw.utf8() ?? "") }
  match parsed {
    Ok(found) => Ok(found)
    Err(_) => Err(sync_locked.skip(site, "player", "Info.plist is unreadable"))
  }
}

proc extract_player_app(site: sync_locked.Site, archive_path: Path, staged: Path) -> Result[Unit, Error] {
  let zipped = is_zip(archive_path)?
  let extracted = if zipped {
    archive.extract(archive_path, staged, .Zip, collision: .Replace, links: .Contained, special: .Refuse)
  } else {
    archive.extract(archive_path, staged, .Tar, compression: .Auto, collision: .Replace, links: .Contained, special: .Refuse)
  }
  match extracted {
    Ok(_) => settle_directories(staged, 511 - fs.umask()?.bit_and(511))
    Err(_) => Err(sync_locked.skip(site, "player", "release archive is invalid"))
  }
}

proc player_applications(site: sync_locked.Site) -> Result[Path, Error] {
  let configured = env.get_or("PLAYER_APPLICATIONS_DIR", "")?
  Ok(if configured == "" { fp"{site.home}/Applications" } else { Path(configured) })
}

proc rollback_player_runtime(site: sync_locked.Site, runtime: Runtime) -> Result[Unit, Error] {
  return Ok() when !runtime.created
  match runtime.directory.remove() {
    Ok(_) => {}
    Err(failure) => {
      sync_locked.warn(site, f"Warning: could not remove {runtime.directory}: {failure.message}")
      return Ok()
    }
  }
  var cleared: List[Path] = [runtime.directory]
  for item in runtime.claims {
    if item.kind != "E" or !runtime.directory.starts_with(item.path) or item.path == runtime.directory { continue }
    match item.path.remove_dir() {
      Ok(_) => { cleared = cleared.push(item.path) }
      Err(_) => {}
    }
  }
  sync_ownership.clear_intents(site.ownership, cleared)?
  Ok()
}

proc restore_player_pin(site: sync_locked.Site, home: Path, before: List[Str], existed: Bool, pins_existed: Bool) -> Result[Unit, Error] {
  let pin = fp"{home}/pins/player"
  if before.len() > 0 or existed {
    let _ = write_ffmpeg_pin(site, home, "player", before)?
    return Ok()
  }
  match pin.remove(missing_ok: true) {
    Ok(_) => {}
    Err(failure) => {
      sync_locked.warn(site, f"Warning: could not remove {pin}: {failure.message}")
      return Ok()
    }
  }
  let pins = fp"{home}/pins"
  var cleared: List[Path] = [pin]
  if !pins_existed {
    match pins.remove_dir() {
      Ok(_) => { cleared = cleared.push(pins) }
      Err(_) => {}
    }
  }
  sync_ownership.clear_intents(site.ownership, cleared)?
  Ok()
}

proc clear_legacy_player_runtime(site: sync_locked.Site, home: Path) -> Result[sync_locked.Effect, Error] {
  let pin = fp"{home}/pins/player"
  let pins = fp"{home}/pins"
  var cleared: List[Path] = []
  if sync_locked.followed_file(pin) or (pin.is_symlink() ?? false) {
    match pin.remove() {
      Ok(_) => { cleared = cleared.push(pin) }
      Err(failure) => { sync_locked.warn(site, f"Warning: could not remove {pin}: {failure.message}") }
    }
  }
  if sync_locked.followed_dir(pins) and !(pins.is_symlink() ?? false) {
    match pins.remove_dir() {
      Ok(_) => { cleared = cleared.push(pins) }
      Err(_) => {}
    }
  }
  let pruned = prune_ffmpeg_releases(site, home, build_triple(site.platform, arch_of(site)))?
  sync_ownership.clear_intents(site.ownership, cleared)?
  Ok(sync_locked.Effect(claims: pruned.claims, removed: pruned.removed + cleared, changed: pruned.changed or cleared.len() > 0))
}

proc activate_player_app(site: sync_locked.Site, apps: Path, app_path: Path, app: Path) -> Result[Unit, Error] {
  var previous: Path? = null
  if sync_locked.followed_dir(app_path) {
    let aside = fp"{apps}/.player-previous.{process.current_pid()?}"
    let _ = aside.remove(missing_ok: true)
    match app_path.rename(to: aside, overwrite: false) {
      Ok(_) => { previous = aside }
      Err(_) => { return Err(sync_locked.skip(site, "player", "cannot move previous application")) }
    }
  }
  match app.rename(to: app_path, overwrite: false) {
    Ok(_) => {}
    Err(_) => {
      if let aside = previous { aside.rename(to: app_path, overwrite: true)? }
      return Err(sync_locked.skip(site, "player", "cannot install application"))
    }
  }
  if let aside = previous { let _ = aside.remove(missing_ok: true) }
  Ok()
}

proc install_player_app(site: sync_locked.Site, archive_path: Path, tag: Str, record: Str) -> Result[sync_locked.Effect, Error] {
  let apps = player_applications(site)?
  let app_path = fp"{apps}/Player.app"
  let launcher = fp"{site.dest}/player"
  let executable_path = fp"{app_path}/Contents/MacOS/player"
  let launcher_target = sync_locked.link_text(launcher)
  var claims = sync_locked.claim_dirs(site, apps)?
  apps.mkdir(parents: true)?
  let stage = fs.tempdir_in(apps)?
  defer { let _ = stage.close() }
  let staged = stage.host_path()?
  extract_player_app(site, archive_path, staged)?
  let app = fp"{staged}/Player.app"
  let executable = fp"{app}/Contents/MacOS/player"
  return Err(sync_locked.skip(site, "player", "release archive is invalid")) when !sync_locked.followed_file(executable)
  if run_program(site, ["codesign", "--verify", "--deep", "--strict", app.display()], false)?.code != 0 {
    return Err(sync_locked.skip(site, "player", "signature verification failed"))
  }
  let _ = run_program(site, ["xattr", "-dr", "com.apple.quarantine", app.display()], false)?
  let declared = player_declared_runtime(site, app)?
  if player_declares_vendored(site, declared)? {
    let _ = player_vendored_runtime(site, declared)?
    player_smoke(site, executable)?
    activate_player_app(site, apps, app_path, app)?
    if launcher_target != executable_path.display() {
      sync_locked.link_claimed(site, launcher, executable_path.display())?
    }
    claims = claims + [sync_locked.owned("D", app_path), sync_locked.owned("F", launcher)]
    claims = claims.push(sync_locked.write_state(site, "player", record)?)
    let legacy_home = home_of(site, "FFMPEG_HOME", "ffmpeg")?
    let legacy = clear_legacy_player_runtime(site, legacy_home)?
    sync_locked.ok(site, f"Installed {app_path} ({tag})")
    return Ok(sync_locked.Effect(claims: claims + legacy.claims, removed: legacy.removed, changed: true))
  }
  let pin = player_runtime_pin(site, declared)?
  let home = home_of(site, "FFMPEG_HOME", "ffmpeg")?
  let runtime = ensure_ffmpeg_runtime(site, home, "player", pin[1], pin[0])?
  var completed = false
  defer { if !completed { let _ = rollback_player_runtime(site, runtime) } }
  if run_program(site, ["install_name_tool", "-add_rpath", f"{runtime.directory}/lib", executable.display()], false)?.code != 0 {
    return Err(sync_locked.skip(site, "player", "could not add the FFmpeg runtime to the app's library path"))
  }
  let signed = run_program(site, ["codesign", "--force", "--deep", "--sign", "-", app.display()], false)?.code == 0
  if !signed or run_program(site, ["codesign", "--verify", "--deep", "--strict", app.display()], false)?.code != 0 {
    return Err(sync_locked.skip(site, "player", "signing the app with the FFmpeg runtime path failed"))
  }
  player_smoke(site, executable)?
  activate_player_app(site, apps, app_path, app)?
  if launcher_target != executable_path.display() {
    sync_locked.link_claimed(site, launcher, executable_path.display())?
  }
  claims = claims + runtime.claims + [sync_locked.owned("D", app_path), sync_locked.owned("F", launcher)]
  claims = claims.push(sync_locked.write_state(site, "player", record)?)
  let released = release_previous_ffmpeg_runtimes(site, home, "player", pin[1])?
  sync_locked.ok(site, f"Installed {app_path} ({tag})")
  completed = true
  Ok(sync_locked.Effect(claims: claims + released.claims, removed: released.removed, changed: true))
}

type PlayerFiles = {binary: Bytes, readme: Bytes}

proc player_tarball_files(site: sync_locked.Site, asset: Str, archive_path: Path) -> Result[PlayerFiles, Error] {
  let unusable = f"{asset} must contain exactly one player binary and one README"
  let entries = match archive.list(archive_path, .Tar, compression: .Auto) {
    Ok(listing) => listing |> collect()
    Err(_) => { return Err(sync_locked.skip(site, "player", unusable)) }
  }
  var binaries = 0
  var readmes = 0
  for entry in entries {
    let name = entry.path.display()
    if name == "player" { binaries += 1 }
    if name == "README" { readmes += 1 }
  }
  return Err(sync_locked.skip(site, "player", unusable)) when binaries != 1 or readmes != 1
  let scratch = fs.tempdir()?
  defer { let _ = scratch.close() }
  let tree = scratch.host_path()?
  match archive.extract(archive_path, tree, .Tar, compression: .Auto, members: ["player", "README"], collision: .Replace, links: .Refuse, special: .Refuse) {
    Ok(_) => {}
    Err(_) => { return Err(sync_locked.skip(site, "player", f"{asset} could not extract player")) }
  }
  let binary = match fp"{tree}/player".read_bytes() {
    Ok(found) => found
    Err(_) => { return Err(sync_locked.skip(site, "player", f"{asset} could not extract player")) }
  }
  let readme = match fp"{tree}/README".read_bytes() {
    Ok(found) => found
    Err(_) => { return Err(sync_locked.skip(site, "player", f"{asset} could not extract player")) }
  }
  return Err(sync_locked.skip(site, "player", f"{asset} could not extract player")) when binary.len() == 0
  Ok(PlayerFiles(binary: binary, readme: readme))
}

proc player_tarball_is_vendored(site: sync_locked.Site, asset: Str, archive_path: Path) -> Result[Bool, Error] {
  let entries = match archive.list(archive_path, .Tar, compression: .Auto) {
    Ok(listing) => listing |> collect()
    Err(_) => { return Err(sync_locked.skip(site, "player", f"{asset} must contain exactly one player binary and one README")) }
  }
  for entry in entries {
    if entry.path.display() == "bin/player" { return Ok(true) }
  }
  Ok(false)
}

proc player_vendored_tarball_entries(site: sync_locked.Site, asset: Str, archive_path: Path) -> Result[Unit, Error] {
  let unusable = f"{asset} must contain bin/player, README, lib and licenses"
  let entries = match archive.list(archive_path, .Tar, compression: .Auto) {
    Ok(listing) => listing |> collect()
    Err(_) => { return Err(sync_locked.skip(site, "player", unusable)) }
  }
  var binaries = 0
  var readmes = 0
  var libraries = 0
  var licenses = 0
  var fontconfig = false
  var unexpected = false
  for entry in entries {
    let raw = entry.path.display()
    let name = if raw.ends_with("/") { raw[0..raw.count_chars() - 1] } else { raw }
    if name == "README" { readmes += 1 } else if name == "bin/player" { binaries += 1 } else if name == "bin" { continue } else if name == "lib" or name.starts_with("lib/") {
      libraries += 1
      if name.starts_with("lib/librust_fontconfig.so") { fontconfig = true }
    } else if name == "licenses" or name.starts_with("licenses/") { licenses += 1 } else { unexpected = true }
  }
  return Err(sync_locked.skip(site, "player", unusable)) when binaries != 1 or readmes != 1 or libraries == 0 or licenses == 0 or unexpected
  return Err(sync_locked.skip(site, "player", f"{asset} does not bundle librust_fontconfig.so")) when !fontconfig
  Ok()
}

proc install_player_vendored_tarball(site: sync_locked.Site, archive_path: Path, asset: Str, tag: Str, record: Str, digest: Str) -> Result[sync_locked.Effect, Error] {
  let launcher = fp"{site.dest}/player"
  player_vendored_tarball_entries(site, asset, archive_path)?
  let player_home = home_of(site, "PLAYER_HOME", "player")?
  let releases = fp"{player_home}/releases"
  if (releases.is_symlink() ?? false) or (sync_locked.lexists(releases) and !sync_locked.followed_dir(releases)) {
    return Err(sync_locked.skip(site, "player", f"{releases} is not a directory"))
  }
  var claims = sync_locked.claim_dirs(site, releases)?
  releases.mkdir(parents: true)?
  let release_dir = fp"{releases}/{tag}-{digest[0..12]}"
  let stage = fs.tempdir_in(releases)?
  defer { let _ = stage.close() }
  let staged = stage.host_path()?
  match archive.extract(archive_path, staged, .Tar, compression: .Auto, collision: .Replace, links: .Contained, special: .Refuse) {
    Ok(_) => {}
    Err(_) => { return Err(sync_locked.skip(site, "player", f"{asset} could not extract player")) }
  }
  fp"{staged}/bin/player".chmod(493)?
  sync_ownership.set_directory_mode(staged, 493)?
  settle_directories(staged, 493)?
  let readme = match fp"{staged}/README".read_bytes() {
    Ok(found) => found.utf8() ?? ""
    Err(_) => { return Err(sync_locked.skip(site, "player", f"{asset} could not extract player")) }
  }
  let declaration = regex.compile("^FFmpeg runtime: [^\\s]+$")?
  let declared_lines = [line for line in readme.split("\n") if declaration.matches(line)]
  return Err(sync_locked.skip(site, "player", f"{asset} README must declare exactly one FFmpeg runtime")) when declared_lines.len() != 1
  let _ = player_vendored_runtime(site, declared_lines[0][16..])?
  player_smoke(site, fp"{staged}/bin/player")?
  replace_directory(site, "player", staged, release_dir)?
  let current_link = fp"{player_home}/current"
  match sync_locked.link_claimed(site, current_link, release_dir.display()) {
    Ok(_) => {}
    Err(_) => { return Err(sync_locked.skip(site, "player", f"could not switch {current_link}")) }
  }
  sync_locked.link_claimed(site, launcher, f"{current_link}/bin/player")?
  claims = claims + [sync_locked.owned("D", release_dir), sync_locked.owned("F", current_link), sync_locked.owned("F", launcher)]
  claims = claims.push(sync_locked.write_state(site, "player", record)?)
  var removed: List[Path] = []
  let names = [entry.name for entry in fs.children(releases)? |> collect()] |> sort
  for name in names {
    let entry = fp"{releases}/{name}"
    if entry != release_dir and sync_locked.followed_dir(entry) and !(entry.is_symlink() ?? false) {
      let _ = entry.remove()
      removed = removed.push(entry)
    }
  }
  let legacy_home = home_of(site, "FFMPEG_HOME", "ffmpeg")?
  let legacy = clear_legacy_player_runtime(site, legacy_home)?
  sync_locked.ok(site, f"Installed {launcher} ({tag})")
  Ok(sync_locked.Effect(claims: claims + legacy.claims, removed: removed + legacy.removed, changed: true))
}

proc install_player_tarball(site: sync_locked.Site, archive_path: Path, asset: Str, tag: Str, record: Str, digest: Str) -> Result[sync_locked.Effect, Error] {
  if player_tarball_is_vendored(site, asset, archive_path)? {
    return install_player_vendored_tarball(site, archive_path, asset, tag, record, digest)
  }
  let launcher = fp"{site.dest}/player"
  let files = player_tarball_files(site, asset, archive_path)?
  let declaration = regex.compile("^FFmpeg runtime: [^\\s]+$")?
  let declared_lines = [line for line in (files.readme.utf8() ?? "").split("\n") if declaration.matches(line)]
  return Err(sync_locked.skip(site, "player", f"{asset} README must declare exactly one FFmpeg runtime")) when declared_lines.len() != 1
  let pin = player_runtime_pin(site, declared_lines[0][16..])?
  let home = home_of(site, "FFMPEG_HOME", "ffmpeg")?
  let runtime = ensure_ffmpeg_runtime(site, home, "player", pin[1], pin[0])?
  var completed = false
  defer { if !completed { let _ = rollback_player_runtime(site, runtime) } }
  let player_home = home_of(site, "PLAYER_HOME", "player")?
  let releases = fp"{player_home}/releases"
  if (releases.is_symlink() ?? false) or (sync_locked.lexists(releases) and !sync_locked.followed_dir(releases)) {
    return Err(sync_locked.skip(site, "player", f"{releases} is not a directory"))
  }
  var claims = sync_locked.claim_dirs(site, releases)?
  releases.mkdir(parents: true)?
  let release_dir = fp"{releases}/{tag}-{digest[0..12]}"
  let stage = fs.tempdir_in(releases)?
  defer { let _ = stage.close() }
  let staged = stage.host_path()?
  fp"{staged}/bin".mkdir()?
  fp"{staged}/bin/player".write_atomic(files.binary)?
  fp"{staged}/bin/player".chmod(493)?
  fp"{staged}/lib".symlink(to: fp"{runtime.directory}/lib")?
  sync_ownership.set_directory_mode(staged, 493)?
  player_smoke(site, fp"{staged}/bin/player")?
  replace_directory(site, "player", staged, release_dir)?
  let current_link = fp"{player_home}/current"
  match sync_locked.link_claimed(site, current_link, release_dir.display()) {
    Ok(_) => {}
    Err(_) => { return Err(sync_locked.skip(site, "player", f"could not switch {current_link}")) }
  }
  sync_locked.link_claimed(site, launcher, f"{current_link}/bin/player")?
  claims = claims + runtime.claims + [sync_locked.owned("D", release_dir), sync_locked.owned("F", current_link), sync_locked.owned("F", launcher)]
  claims = claims.push(sync_locked.write_state(site, "player", record)?)
  var removed: List[Path] = []
  let names = [entry.name for entry in fs.children(releases)? |> collect()] |> sort
  for name in names {
    let entry = fp"{releases}/{name}"
    if entry != release_dir and sync_locked.followed_dir(entry) and !(entry.is_symlink() ?? false) {
      let _ = entry.remove()
      removed = removed.push(entry)
    }
  }
  let released = release_previous_ffmpeg_runtimes(site, home, "player", pin[1])?
  sync_locked.ok(site, f"Installed {launcher} ({tag})")
  completed = true
  Ok(sync_locked.Effect(claims: claims + released.claims, removed: removed + released.removed, changed: true))
}

proc install_player(site: sync_locked.Site) -> Result[sync_locked.Effect, Error] {
  let arch = arch_of(site)
  let darwin = site.platform == "darwin"
  let supported_host = (darwin and arch == "aarch64") or (!darwin and arch == "x86_64")
  return Err(sync_locked.skip(site, "player", f"no Player release for {site.platform}/{arch}")) when !supported_host
  if !darwin and !host_is_musl(site)? {
    return Err(sync_locked.skip(site, "player", "Player is musl-only and this host's userland is glibc"))
  }
  let stem = if darwin { "Player-aarch64-apple-darwin" } else { "player-x86_64-linux-musl" }
  let legacy = if darwin { "zip" } else { "tar.gz" }
  let triple = if darwin { "aarch64-apple-darwin" } else { "x86_64-unknown-linux-musl" }
  var pinned_tag = ""
  var pinned_name = ""
  var pinned_sha = ""
  if let held = sync_locked.pinned_release(site, "player")? {
    if held.repository != PLAYER_REPOSITORY {
      return Err(sync_locked.skip(site, "player", f"build.pin.json pins player to {held.repository}, not {PLAYER_REPOSITORY}"))
    }
    let wanted = match held.assets.get(triple) {
      Ok(found) => found
      Err(_) => { return Err(sync_locked.skip(site, "player", f"build.pin.json pins no {triple} asset for player")) }
    }
    pinned_tag = held.tag
    pinned_name = wanted.name
    pinned_sha = wanted.sha256
  }
  var tag = pinned_tag
  if tag == "" {
    let choice = sync_release.newest_complete(site, "player", PLAYER_REPOSITORY, "", [f"{stem}.tar.xz", f"{stem}.{legacy}"])?
    return unchecked(site, "player", "no release found") when choice.examined.len() == 0
    return unchecked(site, "player", sync_release.unavailable(site, f"{stem} archive", choice)) when choice.tag == ""
    tag = choice.tag
  }
  if !regex.compile("^[A-Za-z0-9][A-Za-z0-9._-]*$")?.matches(tag) {
    return Err(sync_locked.skip(site, "player", f"{python_repr(tag)} is not a usable release tag"))
  }
  let base = f"https://github.com/{PLAYER_REPOSITORY}/releases/download/{tag}"
  var asset = ""
  for name in [f"{stem}.tar.xz", f"{stem}.{legacy}"] {
    if asset == "" and sync_fetch.asset_id(f"{base}/{name}") != "" { asset = name }
  }
  let record_id = if asset != "" { sync_fetch.asset_id(f"{base}/{asset}") } else { "" }
  if record_id == "" {
    return unchecked(site, "player", f"{stem} archive is unavailable in {tag}; pinned release {tag}: {sync_release.holds(base)}") when pinned_tag != ""
    return unchecked(site, "player", f"{stem} archive is unavailable in {tag}")
  }
  let record = f"{tag}:{record_id}"
  let launcher = fp"{site.dest}/player"
  let launcher_target = sync_locked.link_text(launcher)
  let home = home_of(site, "FFMPEG_HOME", "ffmpeg")?
  let runtime = pinned_player_runtime(site, home)?
  let player_home = home_of(site, "PLAYER_HOME", "player")?
  let current_link = fp"{player_home}/current"
  let pins = sync_locked.owned("F", fp"{home}/pins/player")
  let record_claim = sync_locked.owned("F", fp"{site.state}/player")
  if darwin {
    let apps = player_applications(site)?
    let app_path = fp"{apps}/Player.app"
    let executable = fp"{app_path}/Contents/MacOS/player"
    if let found = runtime {
      if sync_locked.state_text(site, "player") == record and sync_locked.followed_dir(app_path) and !(app_path.is_symlink() ?? false) and
         sync_locked.followed_file(executable) and (fs.access(executable, execute: true) ?? false) {
        var changed = false
        if launcher_target != executable.display() {
          sync_locked.link_claimed(site, launcher, executable.display())?
          changed = true
        }
        sync_locked.current(site, f"player is current ({tag})")
        return Ok(sync_locked.Effect(claims: [sync_locked.owned("D", app_path), sync_locked.owned("D", found), pins, sync_locked.owned("F", launcher), record_claim],
                                     removed: [], changed: changed))
      }
    }
    if runtime == null and sync_locked.state_text(site, "player") == record and sync_locked.followed_dir(app_path) and !(app_path.is_symlink() ?? false) and
       sync_locked.followed_file(executable) and (fs.access(executable, execute: true) ?? false) {
      let declared = match player_declared_runtime(site, app_path) { Ok(found) => found, Err(_) => "" }
      if player_declares_vendored(site, declared)? {
        var changed = false
        if launcher_target != executable.display() {
          sync_locked.link_claimed(site, launcher, executable.display())?
          changed = true
        }
        sync_locked.current(site, f"player is current ({tag})")
        return Ok(sync_locked.Effect(claims: [sync_locked.owned("D", app_path), sync_locked.owned("F", launcher), record_claim], removed: [], changed: changed))
      }
    }
    if (app_path.is_symlink() ?? false) or (sync_locked.lexists(app_path) and !sync_locked.followed_file(fp"{site.state}/player")) {
      return Err(sync_locked.skip(site, "player", f"existing {app_path} is not managed by dl"))
    }
    if sync_locked.lexists(launcher) and launcher_target != executable.display() {
      return Err(sync_locked.skip(site, "player", f"existing {launcher} is not managed by dl"))
    }
  } else {
    if sync_locked.lexists(current_link) and !(current_link.is_symlink() ?? false) {
      return Err(sync_locked.skip(site, "player", f"{current_link} is not a dl-managed symlink"))
    }
    let lib = fp"{current_link}/lib"
    if let found = runtime {
      if sync_locked.state_text(site, "player") == record and (lib.is_symlink() ?? false) and sync_locked.link_text(lib) == fp"{found}/lib".display() and
         launcher_target == f"{current_link}/bin/player" and (fs.access(launcher, execute: true) ?? false) {
        sync_locked.current(site, f"player is current ({tag})")
        return Ok(sync_locked.Effect(claims: [sync_locked.owned("D", found), sync_locked.owned("D", current_link.resolve() ?? current_link),
                                              sync_locked.owned("F", current_link), pins, sync_locked.owned("F", launcher), record_claim],
                                     removed: [], changed: false))
      }
    }
    if runtime == null and sync_locked.state_text(site, "player") == record and (current_link.is_symlink() ?? false) and
       launcher_target == f"{current_link}/bin/player" and (fs.access(launcher, execute: true) ?? false) {
      let current_target = sync_locked.link_text(current_link)
      let current_lib = fp"{current_target}/lib"
      if current_target != "" and sync_locked.followed_dir(current_lib) and !(current_lib.is_symlink() ?? false) and sync_locked.followed_file(fp"{current_target}/bin/player") {
        sync_locked.current(site, f"player is current ({tag})")
        return Ok(sync_locked.Effect(claims: [sync_locked.owned("D", current_link.resolve() ?? current_link), sync_locked.owned("F", current_link),
                                              sync_locked.owned("F", launcher), record_claim], removed: [], changed: false))
      }
    }
    let managed_file = sync_locked.followed_file(launcher) and !(launcher.is_symlink() ?? false) and sync_locked.followed_file(fp"{site.state}/player")
    if sync_locked.lexists(launcher) and !managed_file and launcher_target != f"{current_link}/bin/player" {
      return Err(sync_locked.skip(site, "player", f"existing {launcher} is not managed by dl"))
    }
  }
  sync_locked.fetching(site, f"Downloading {asset} ...")
  let downloads = fs.tempdir()?
  defer { let _ = downloads.close() }
  let archive_path = fp"{downloads.host_path()?}/{asset}"
  match sync_fetch.download(f"{base}/{asset}", MAX_BODY, archive_path) {
    Ok(_) => {}
    Err(_) => { return Err(sync_locked.skip(site, "player", f"{asset} download failed")) }
  }
  let sums = match sync_fetch.get(f"{base}/SHA256SUMS", MAX_TEXT) {
    Ok(response) => response.body.utf8() ?? ""
    Err(_) => { return Err(sync_locked.skip(site, "player", "SHA256SUMS download failed")) }
  }
  let expected = sync_release.sums_for(sums, asset)
  if pinned_sha != "" and (asset != pinned_name or expected != pinned_sha) {
    return Err(sync_locked.skip(site, "player", f"pinned player release {tag} lists {asset} with a digest other than the pinned {pinned_name}"))
  }
  if expected.count_chars() != 64 or hash.sha256(archive_path)?.hex() != expected {
    return Err(sync_locked.skip(site, "player", f"{asset} checksum mismatch"))
  }
  let before = ffmpeg_pinned_tags(site, fp"{home}/pins/player")?
  let had_pin = sync_locked.lexists(fp"{home}/pins/player")
  let had_pins = sync_locked.lexists(fp"{home}/pins")
  let installed_player = if darwin { install_player_app(site, archive_path, tag, record) } else { install_player_tarball(site, archive_path, asset, tag, record, expected) }
  match installed_player {
    Ok(effect) => Ok(effect)
    Err(failure) => {
      let _ = restore_player_pin(site, home, before, had_pin, had_pins)?
      Err(failure)
    }
  }
}

## Install one archive-bundle tool; the caller merges the effect's claims under the writer lease when it changed.
export proc install(site: sync_locked.Site, root: Path, tool: Str) -> Result[sync_locked.Effect, Error] {
  site.dest.mkdir(parents: true)?
  site.state.mkdir(parents: true)?
  match tool {
    "ssh" => install_build_tool(site, "ssh")
    "oxish" => install_build_tool(site, "oxish")
    "bctl" => install_bctl(site)
    "ctrs" => install_ctrs(site, root)
    "ffmpeg" => install_ffmpeg(site)
    "player" => install_player(site)
    else => Err(sync_locked.skip(site, tool, "not an archive-bundle tool"))
  }
}
