##! Install the archive-bundle tools sync fetches from GitHub, as Python sync's installer does.

use sync_fetch
use sync_inventory
use sync_locked
use sync_ownership
use sync_release
use sync_release_tools

const MAX_BODY = 4294967296
const SSH_COMMANDS = ["ssh", "ssh-keygen", "ssh-agent", "ssh-add", "sftp", "scp"]
const OXISH_COMMANDS = ["oxish-server", "oxish-session"]
const BCTL_COMMANDS = ["bctl"]
const BCTL_REPOSITORY = "joshuarli/bctl"
const BUILD_REPOSITORY = "laputa-systems/ssh-build"
const BUILD_RELEASE_CANDIDATES = 5

## The tools this module installs.
export const TOOLS = ["ssh", "oxish", "bctl"]

## Whether this module installs a tool.
export pure supported(platform: Str, tool: Str) -> Bool {
  tool in TOOLS
}

type Own = {ok: Bool, claims: List[sync_ownership.Owned]}
type Release = {tag: Str, asset: Str, version: Str, base: Str, sums: Str}
type Ran = {code: Int, stdout: Str}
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
    return Ok(Ran(code: exit_code(status)?, stdout: ""))
  }
  let scratch = fs.tempdir()?
  defer { let _ = scratch.close() }
  let out = fp"{scratch.host_path()?}/stdout"
  let err = fp"{scratch.host_path()?}/stderr"
  let status = process.run(process.command_argv(program.display(), argv, env: {PATH: search}, stdout: out, stderr: err))?
  Ok(Ran(code: exit_code(status)?, stdout: out.read_text() ?? ""))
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
  sync_locked.link_symlink(link, want.display())?
  Ok(claims + [sync_locked.owned("F", link)])
}

proc gh_download(site: sync_locked.Site, tag: Str, name: Str) -> Result[Bytes?, Error] {
  let scratch = fs.tempdir()?
  defer { let _ = scratch.close() }
  let directory = scratch.host_path()?
  let fetched = run_program(site, ["gh", "release", "download", tag, "-R", BCTL_REPOSITORY, "-p", name, "-D", directory.display()], true)?
  let source = fp"{directory}/{name}"
  let regular = match fs.stat(source, follow_symlinks: false) {
    Ok(stat) => stat.kind == "file"
    Err(_) => false
  }
  if fetched.code != 0 or !regular { return Ok(null) }
  Ok(source.read_bytes()?)
}

proc fetch_asset(site: sync_locked.Site, spec: Spec, name: Str) -> Result[Bytes?, Error] {
  if spec.tool == "bctl" { return gh_download(site, spec.release.tag, name) }
  match sync_fetch.get(name, MAX_BODY) {
    Ok(response) => Ok(response.body)
    Err(_) => Ok(null)
  }
}

proc settle_directories(directory: Path, mode: Int) -> Result[Unit, Error] {
  let entries = fs.children(directory)? |> collect()
  for entry in entries {
    if fs.stat(entry.path, follow_symlinks: false)?.kind == "dir" {
      entry.path.chmod(mode)?
      settle_directories(entry.path, mode)?
    }
  }
  Ok()
}

proc extract_bundle(site: sync_locked.Site, spec: Spec, body: Bytes, staged: Path) -> Result[Unit, Error] {
  let tarball = spec.asset.ends_with(".tar.xz")
  let extracted = if tarball {
    archive.extract(body, staged, .Tar, compression: .Auto, collision: .Replace, links: .Contained, special: .Refuse)
  } else {
    archive.extract(body, staged, .Zip, collision: .Replace, links: .Contained, special: .Refuse)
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
  claims = claims + sync_locked.missing_dirs(releases)
  releases.mkdir(parents: true)?
  sync_locked.fetching(site, f"Downloading {spec.asset} ...")
  let body = if let found = fetch_asset(site, spec, spec.url)? { found } else {
    return Err(sync_locked.skip(site, spec.tool, f"{spec.asset} download failed"))
  }
  let sums = if let found = fetch_asset(site, spec, spec.sums_url)? { found } else {
    return Err(sync_locked.skip(site, spec.tool, "SHA256SUMS download failed"))
  }
  let expected = sync_release.sums_for(sums.utf8() ?? "", spec.asset)
  if expected.count_chars() != 64 or body.sha256().hex() != expected {
    return Err(sync_locked.skip(site, spec.tool, f"{spec.asset} checksum mismatch"))
  }
  let stage = fs.tempdir_in(releases)?
  defer { let _ = stage.close() }
  let staged = stage.host_path()?
  extract_bundle(site, spec, body, staged)?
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
  match sync_locked.link_symlink(current, spec.release_dir.display()) {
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
  let image_zip = if let found = gh_download(site, spec.release.tag, spec.image_zip)? { found } else {
    sync_locked.warn(site, f"{spec.image_zip} download failed; keeping the installed release")
    return Ok(false)
  }
  zip_path.write(image_zip)?
  for argv in [[bctl.display(), "image", "pull", spec.image, "--archive", zip_path.display()], [bctl.display(), "doctor"]] {
    if run_program(site, argv, false)?.code != 0 {
      sync_locked.warn(site, f"bctl {argv[1]} failed for {spec.release.tag}; keeping the installed release")
      return Ok(false)
    }
  }
  Ok(true)
}

proc build_release(repository: Str, product: Str, triple: Str) -> Result[Release?, Error] {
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
  let found = if let release = build_release(BUILD_REPOSITORY, tool, triple)? { release } else {
    return unchecked(site, tool, "no release found")
  }
  let home = if tool == "ssh" { home_of(site, "SSH_HOME", "ssh")? } else { home_of(site, "OXISH_HOME", "oxish")? }
  let launcher = if tool == "ssh" { "ssh" } else { "oxish-server" }
  bundle(site, Spec(tool: tool, home: home, commands: if tool == "ssh" { SSH_COMMANDS } else { OXISH_COMMANDS },
                    state_name: if tool == "ssh" { "ssh" } else { "oxish-server" }, in_bin: tool != "ssh", asset: found.asset,
                    url: f"{found.base}/{found.asset}", sums_url: f"{found.base}/SHA256SUMS",
                    release_dir: fp"{home}/releases/{found.tag}-{triple}", ok_message: f"{tool} is current ({found.tag})",
                    install_message: f"Installed {site.dest}/{launcher}", release: found, product: tool, triple: triple,
                    image_zip: "", image: "", top: ""))
}

proc bctl_latest_tag(site: sync_locked.Site) -> Result[Str, Error] {
  let listed = run_program(site, ["gh", "release", "list", "-R", BCTL_REPOSITORY, "--exclude-drafts", "--exclude-pre-releases",
                                  "--limit", "50", "--json", "tagName", "--jq", ".[].tagName"], true)?
  return Ok("") when listed.code != 0
  for tag in listed.stdout.words() {
    if tag.starts_with("release-") { return Ok(tag) }
  }
  Ok("")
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
  let tag = bctl_latest_tag(site)?
  return unchecked(site, "bctl", "no release found; is gh authenticated?") when tag == ""
  let sums_name = f"SHA256SUMS-{triple}"
  let sums_body = gh_download(site, tag, sums_name)?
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

## Install one archive-bundle tool; the caller merges the effect's claims under the writer lease when it changed.
export proc install(site: sync_locked.Site, tool: Str) -> Result[sync_locked.Effect, Error] {
  site.dest.mkdir(parents: true)?
  site.state.mkdir(parents: true)?
  match tool {
    "ssh" => install_build_tool(site, "ssh")
    "oxish" => install_build_tool(site, "oxish")
    "bctl" => install_bctl(site)
    else => Err(sync_locked.skip(site, tool, "not an archive-bundle tool"))
  }
}
