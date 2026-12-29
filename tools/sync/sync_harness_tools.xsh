##! Install the claude, codex, devin and opencode harnesses and update installs they identify to the latest release.

use sync_fetch
use sync_inventory
use sync_locked
use sync_net
use sync_ownership
use sync_release
use sync_release_tools

const MIRROR_BASE = "https://mirror.17166969.xyz/current"
const DEVIN_BASE = "https://static.devin.ai/cli"
const MAX_BODY = 4294967296
const PORTABLE_OPENCODE_URL = "https://github.com/joshuarli/opencode-build/releases/download/portable-78cdbfde126412d4b856cebdadbb5edba9495f21/opencode-linux-x64-musl-portable.tar.gz"
const PORTABLE_OPENCODE_SHA256 = "9d08812f27f48fee1f8120965b538320b2b138b78446feeafb1d394b0a1fbe57"
const PORTABLE_OPENCODE_VERSION = "2.6.7"
const CLAUDE_RELEASES = "https://downloads.claude.ai/claude-code-releases"
const CLAUDE_INSTALL_SHA256 = "23ad6997c294396990bdfefcfffdbbb15b7b58818f1abae3236f988112afbf27"
const VERSION_CORE = "[0-9]{1,9}\\.[0-9]{1,9}\\.[0-9]{1,9}"

## The tools this module installs.
export const TOOLS = ["claude", "codex", "devin", "opencode"]

## A failure Python sync reports as an uncaught exception of the named class, carrying its full `Class: text` message.
export error HarnessError = Crash

type Captured = {code: Int, out: Str, err: Str}
type GithubRelease = {version: Str, assets: List[Any]}

pure opencode_shim() -> Str {
  f"#!/bin/sh\nexec \"${{HOME}}/.opencode/bin/opencode\" \"$@\""
}

pure codex_target(platform: Str, arch: Str) -> Str {
  match f"{platform}/{arch}" {
    "darwin/aarch64" => "aarch64-apple-darwin"
    "linux/x86_64" => "x86_64-unknown-linux-musl"
    "linux/aarch64" => "aarch64-unknown-linux-musl"
    else => ""
  }
}

pure opencode_target(platform: Str, arch: Str) -> Str {
  match f"{platform}/{arch}" {
    "darwin/aarch64" => "darwin-arm64"
    "linux/x86_64" => "linux-x64"
    "linux/aarch64" => "linux-arm64"
    else => ""
  }
}

pure arch_of(site: sync_locked.Site) -> Str {
  site.triple.split("-")[0]
}

pure path_parts(text: Str) -> List[Str] {
  [part for part in text.split("/") if part != "" and part != "."]
}

pure normal(text: Str) -> Str {
  let body = path_parts(text).join(separator: "/")
  if text.starts_with("/") { "/" + body } else { body }
}

pure parent_of(text: Str) -> Str {
  let parts = path_parts(text)
  let body = if parts.len() > 0 { parts[0..parts.len() - 1].join(separator: "/") } else { "" }
  if text.starts_with("/") { "/" + body } else { body }
}

proc kind_of(location: Path) -> Str {
  match fs.stat(location, follow_symlinks: true) {
    Ok(stat) => stat.kind
    Err(_) => ""
  }
}

proc is_link(location: Path) -> Bool {
  location.is_symlink() ?? false
}

proc is_dir(location: Path) -> Bool {
  kind_of(location) == "dir"
}

proc is_file(location: Path) -> Bool {
  kind_of(location) == "file"
}

proc installed(site: sync_locked.Site, name: Str) -> Bool {
  let kind = kind_of(fp"{site.dest}/{name}")
  kind != "" and kind != "dir"
}

proc is_current(site: sync_locked.Site, name: Str, record: Str) -> Bool {
  installed(site, name) and sync_locked.state_text(site, name) == record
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

proc missing_program(name: Str) -> Error {
  sync_release_tools.ReleaseError.Missing(f"[Errno 2] No such file or directory: '{name}'")
}

proc capture(search: Str, program: Path, argv: List[Str]) -> Result[Captured, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let out = fp"{scratch.host_path()?}/stdout"
  let err = fp"{scratch.host_path()?}/stderr"
  let status = process.run(process.command_argv(sync_locked.ENV_PROGRAM, [sync_locked.ENV_PROGRAM, @sync_locked.scrub_argv(argv)], env: {PATH: search}, stdout: out, stderr: err))?
  let code = if status.signaled() { 0 - status.signal_number()? } else { status.exit_code()? }
  Ok(Captured(code: code, out: out.read_text() ?? "", err: err.read_text() ?? ""))
}

proc run_checked(site: sync_locked.Site, argv: List[Str], check: Bool) -> Result[Unit, Error] {
  let search = path_env(site)?
  let program = if let found = on_path(search, argv[0]) { found } else { return Err(missing_program(argv[0])) }
  let status = process.run(process.command_argv(sync_locked.ENV_PROGRAM, [sync_locked.ENV_PROGRAM, @sync_locked.scrub_argv(argv)], env: {PATH: search}))?
  if check and !status.exited_with(0) {
    let code = if status.signaled() { 0 - status.signal_number()? } else { status.exit_code()? }
    return Err(sync_release_tools.ReleaseError.Command(f"command failed ({code}): {argv.join(separator: " ")}"))
  }
  Ok()
}

proc file_type(site: sync_locked.Site, location: Path) -> Result[Str, Error] {
  let search = path_env(site)?
  let program = if let found = on_path(search, "file") { found } else { return Ok("") }
  let ran = capture(search, program, ["file", "-b", location.display()])?
  Ok(if ran.code == 0 { ran.out.trim() } else { "" })
}

proc legacy_binary(site: sync_locked.Site, name: Str) -> Result[Bool, Error] {
  let launcher = fp"{site.dest}/{name}"
  if is_link(launcher) or !is_file(launcher) or !is_file(fp"{site.state}/{name}") { return Ok(false) }
  let described = file_type(site, launcher)?
  Ok(described.starts_with("Mach-O ") or described.starts_with("ELF "))
}

proc warn_unidentified(site: sync_locked.Site, tool: Str, label: Str) -> Result[Unit, Error] {
  let launcher = fp"{site.dest}/{tool}"
  if is_file(launcher) and !is_link(launcher) and is_file(fp"{site.state}/{tool}") and on_path(path_env(site)?, "file") == null {
    sync_locked.warn(site, f"Warning: file is required to identify the existing {label} launcher; keeping it")
  }
  Ok()
}

proc fetch_body(url: Str) -> Bytes? {
  match sync_fetch.get(url, MAX_BODY) {
    Ok(response) => response.body
    Err(_) => null
  }
}

proc fetch_file(url: Str, dest: Path) -> Bool {
  match sync_fetch.download(url, MAX_BODY, dest) {
    Ok(_) => true
    Err(_) => false
  }
}

proc release_document(text: Str, version: Str) -> GithubRelease? {
  let parsed: Result[GithubRelease?, Error] = try {
    let release = json.decode(text)?.require(Map[Any])?
    let assets = release.get("assets")?.require(List[Any])?
    GithubRelease(version: version, assets: assets)
  }
  parsed ?? null
}

# The API's latest release, which GitHub never makes a prerelease or a draft.
proc api_latest_release(repo: Str, prefix: Str) -> Result[GithubRelease?, Error] {
  let text = sync_release.read_text(f"https://api.github.com/repos/{repo}/releases/latest")?
  let named: Result[Str, Error] = try { json.decode(text)?.require(Map[Any])?.get("tag_name")?.require(Str)? }
  let tag = named ?? ""
  if !regex.compile(f"^{prefix}{VERSION_CORE}$")?.matches(tag) { return Ok(null) }
  Ok(release_document(text, tag[prefix.count_chars()..]))
}

proc github_release(tool: Str) -> Result[GithubRelease?, Error] {
  let repo = if tool == "codex" { "openai/codex" } else { "anomalyco/opencode" }
  let prefix = if tool == "codex" { "rust-v" } else { "v" }
  # Discover the newest release from the Atom feed, then read that
  # release's document by tag. The unauthenticated releases/latest
  # endpoint exhausts the shared API rate limit on fresh hosts.
  for tag in sync_release.release_tags(f"https://github.com/{repo}/releases.atom", prefix, "")? {
    if !regex.compile(f"^{prefix}{VERSION_CORE}$")?.matches(tag) { continue }
    let text = sync_release.read_text(f"https://api.github.com/repos/{repo}/releases/tags/{tag}")?
    if let found = release_document(text, tag[prefix.count_chars()..]) { return Ok(found) }
  }
  # The feed lists only the newest ten releases; a run of prereleases can fill it
  # with no stable tag, so only then ask the API which release is latest.
  api_latest_release(repo, prefix)
}

proc latest_release(site: sync_locked.Site, tool: Str) -> Result[GithubRelease, Error] {
  if let release = github_release(tool)? { return Ok(release) }
  Err(sync_locked.skip(site, tool, "could not resolve the latest GitHub release"))
}

proc release_digest(site: sync_locked.Site, tool: Str, release: GithubRelease, asset: Str) -> Result[Str, Error] {
  for item in release.assets {
    let entry = match item.require(Map[Any]) {
      Ok(found) => found
      Err(_) => { continue }
    }
    let name = match entry.get("name") {
      Ok(value) => value.require(Str) ?? ""
      Err(_) => ""
    }
    if name != asset { continue }
    let digest = match entry.get("digest") {
      Ok(value) => value.require(Str) ?? ""
      Err(_) => ""
    }
    if regex.compile("^sha256:[0-9a-f]{64}$")?.matches(digest) { return Ok(digest[7..]) }
    return Err(sync_locked.skip(site, tool, f"the latest release has no usable SHA-256 for {asset}"))
  }
  Err(sync_locked.skip(site, tool, f"no {asset} in the latest release"))
}

proc installed_version(site: sync_locked.Site, binary: Path, prefix: Str) -> Result[Str, Error] {
  return Ok("") when !sync_inventory.runnable(binary)
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let out = fp"{scratch.host_path()?}/version"
  let status = process.run(process.command_argv(binary.display(), [binary.display(), "--version"],
                                               env: {PATH: path_env(site)?}, stdin: p"/dev/null",
                                               stdout: out, stderr: p"/dev/null", timeout: 5s))
  let ran = match status {
    Ok(found) => found
    Err(_) => { return Ok("") }
  }
  return Ok("") when !ran.exited_with(0)
  let line = (out.read_text() ?? "").trim()
  if !regex.compile(f"^{prefix}{VERSION_CORE}(-[A-Za-z0-9.-]+)?$")?.matches(line) { return Ok("") }
  Ok(line[prefix.count_chars()..])
}

proc current_version(installed: Str, latest: Str) -> Bool {
  if installed == "" { return false }
  let have = installed.split("-")[0].split(".")
  let want = latest.split(".")
  for i in [0, 1, 2] {
    let left = have[i].parse_int() ?? 0
    let right = want[i].parse_int() ?? 0
    if left != right { return left > right }
  }
  "-" not in installed
}

pure portable_opencode_record() -> Str {
  f"opencode-{PORTABLE_OPENCODE_VERSION}-portable-{PORTABLE_OPENCODE_SHA256}"
}

proc portable_current(binary: Path, previous: Str) -> Bool {
  previous == portable_opencode_record() and !is_link(binary) and sync_inventory.runnable(binary)
}

## The launcher alone survives removal of the managed OpenCode binary.
export proc portable_opencode_needs_install(site: sync_locked.Site) -> Result[Bool, Error] {
  return Ok(false) when !opencode_managed(site)?
  Ok(!portable_current(fp"{opencode_home(site)?}/bin/opencode", sync_locked.state_text(site, "opencode")))
}

proc recorded_version(site: sync_locked.Site, tool: Str) -> Result[Str, Error] {
  let record = sync_locked.state_text(site, tool)
  let arch = arch_of(site)
  let target = if tool == "codex" { codex_target(site.platform, arch) } else { opencode_target(site.platform, arch) }
  let prefix = tool + "-"
  if target == "" or !record.starts_with(prefix) { return Ok("") }
  let suffix = if tool == "opencode" and record.ends_with(f"-{target}-musl") { f"-{target}-musl" } else { f"-{target}" }
  if !record.ends_with(suffix) or record.count_chars() <= prefix.count_chars() + suffix.count_chars() { return Ok("") }
  let version = record[prefix.count_chars()..record.count_chars() - suffix.count_chars()]
  Ok(if regex.compile(f"^{VERSION_CORE}(-[A-Za-z0-9.-]+)?$")?.matches(version) { version } else { "" })
}

proc claude_native_version(site: sync_locked.Site) -> Result[Str, Error] {
  let launcher = fp"{site.dest}/claude"
  return Ok("") when !is_link(launcher)
  var target = sync_locked.link_text(launcher)
  if target != "" and !target.starts_with("/") { target = f"{site.dest}/{target}" }
  let prefix = f"{site.data}/claude/versions/"
  let resolved = normal(target)
  return Ok("") when "/../" in f"{resolved}/" or !resolved.starts_with(prefix)
  let version = resolved[prefix.count_chars()..]
  Ok(if regex.compile(f"^{VERSION_CORE}$")?.matches(version) { version } else { "" })
}

proc claude_latest() -> Result[Str, Error] {
  let text = sync_release.fetch_text(f"{CLAUDE_RELEASES}/latest").trim()
  Ok(if regex.compile(f"^{VERSION_CORE}$")?.matches(text) { text } else { "" })
}

# The newest release's version, or empty when it is not known.
proc github_version(tool: Str) -> Str {
  match github_release(tool) {
    Ok(found) => if let release = found { release.version } else { "" }
    Err(_) => ""
  }
}

## Report the version of a runnable Claude Code, Codex or OpenCode launcher. Release lookup failures are informational.
export proc version_detail(site: sync_locked.Site, tool: Str, query_latest: Bool) -> Str {
  if tool == "opencode" and (sync_net.portable() ?? false) {
    if opencode_managed(site) ?? false { return f"installed {PORTABLE_OPENCODE_VERSION} (portable)" }
    let have = installed_version(site, fp"{site.dest}/opencode", "opencode v") ?? ""
    return if have == "" { "installed (version unknown)" } else { f"installed {have}, portable pin {PORTABLE_OPENCODE_VERSION}" }
  }
  let have = if tool == "claude" { claude_native_version(site) ?? "" } else {
    let recorded = recorded_version(site, tool) ?? ""
    let prefix = if tool == "codex" { "codex-cli " } else { "" }
    if recorded != "" { recorded } else { installed_version(site, fp"{site.dest}/{tool}", prefix) ?? "" }
  }
  let detail = if have == "" { "installed (version unknown)" } else { f"installed {have}" }
  if !query_latest { return detail }
  let latest = if tool == "claude" { claude_latest() ?? "" } else { github_version(tool) }
  if latest == "" { return f"{detail}, latest release unknown" }
  if have == "" { return f"{detail}, latest {latest}" }
  if current_version(have, latest) { return f"{detail} (current)" }
  f"{detail}, latest {latest} (update available)"
}

pure trim_slashes(name: Str) -> Str {
  var text = name
  while text.ends_with("/") {
    text = text[0..text.count_chars() - 1]
  }
  text
}

proc archive_names(file: Path) -> Result[List[Str], Error] {
  let found: Result[List[Str], Error] = try {
    let entries = archive.list(file, .Tar, compression: .Auto)?
    let names: List[Str] = [trim_slashes(entry.path.display()) for entry in entries |> collect()]
    names
  }
  found
}

proc is_zip(file: Path) -> Bool {
  let found: Result[Bool, Error] = try {
    let scratch = fs.tempdir()?
    defer { let _ = scratch.close() }
    let prefix = fp"{scratch.host_path()?}/prefix"
    let _ = bytes.copy_file(file, prefix, length: 4, create: true)?
    prefix.read_bytes()?.starts_with(bytes.from_ints([80, 75, 3, 4])?)
  }
  found ?? false
}

proc tar_member(file: Path, member: Str) -> Result[Bytes?, Error] {
  let names = match archive_names(file) {
    Ok(found) => found
    Err(_) => { return Ok(null) }
  }
  return Ok(null) when member not in names
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let tree = fp"{scratch.host_path()?}/tree"
  tree.mkdir()?
  match archive.extract(file, tree, .Tar, compression: .Auto, members: [Path(member)], collision: .Replace, links: .Contained, special: .Refuse) {
    Ok(_) => {}
    Err(_) => { return Ok(null) }
  }
  let found = fp"{tree}/{member}"
  return Ok(null) when !(sync_locked.followed_file(found) and !is_link(found))
  Ok(found.read_bytes()?)
}

proc opencode_member(file: Path, zipped: Bool) -> Result[Bytes?, Error] {
  if !zipped { return tar_member(file, "opencode") }
  let entries = match archive.list(file, .Zip) {
    Ok(found) => found
    Err(_) => { return Ok(null) }
  }
  if [item for item in entries |> collect() if item.path.display() == "opencode"].len() != 1 { return Ok(null) }
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let tree = scratch.host_path()?
  match archive.extract(file, tree, .Zip, members: [p"opencode"], collision: .Refuse, links: .Refuse, special: .Refuse) {
    Ok(_) => {}
    Err(_) => { return Ok(null) }
  }
  let binary = fp"{tree}/opencode"
  if !is_file(binary) { return Ok(null) }
  Ok(binary.read_bytes()?)
}

proc normalize_modes(root: Path) -> Result[Unit, Error] {
  for child in fs.children(root, ordered: true)? {
    if fs.stat(child.path, follow_symlinks: false)?.kind == "dir" {
      sync_ownership.set_directory_mode(child.path, 493)?
      normalize_modes(child.path)?
    }
  }
  Ok()
}

proc extract_tree(file: Path, staged: Path) -> Result[Bool, Error] {
  let extracted = if is_zip(file) {
    archive.extract(file, staged, .Zip, collision: .Replace, links: .Contained, special: .Refuse)
  } else {
    archive.extract(file, staged, .Tar, compression: .Auto, collision: .Replace, links: .Contained, special: .Refuse)
  }
  match extracted {
    Ok(_) => {}
    Err(_) => { return Ok(false) }
  }
  normalize_modes(staged)?
  Ok(true)
}

proc leave_staged(prefix: Str, root: Path, staged: Path) -> Result[Unit, Error] {
  let suffix = staged.basename().replace(".tmp", with: "")
  staged.rename(to: fp"{root}/.{prefix}.{suffix}", overwrite: false)
}

proc mirror_script(site: sync_locked.Site, tool: Str, artifact: Str, expected: Str, scratch: Path) -> Result[Path, Error] {
  let archive_path = fp"{scratch}/{artifact}.tar.xz"
  if !fetch_file(f"{MIRROR_BASE}/{artifact}.tar.xz", archive_path) {
    return Err(sync_locked.skip(site, tool, "the mirror installer is unavailable"))
  }
  return Err(sync_locked.skip(site, tool, "the mirror installer checksum mismatch")) when hash.sha256(archive_path)?.hex() != expected
  let member = if let found = tar_member(archive_path, "install.sh")? { found } else {
    return Err(sync_locked.skip(site, tool, "the mirror installer archive is missing install.sh"))
  }
  let script = fp"{scratch}/{tool}.install"
  script.write(member, mode: 384)?
  Ok(script)
}

proc claude_legacy(site: sync_locked.Site) -> Result[Bool, Error] {
  if !is_file(fp"{site.state}/claude") { return Ok(false) }
  let launcher = fp"{site.dest}/claude"
  if is_file(launcher) and !is_link(launcher) { return legacy_binary(site, "claude") }
  if !is_link(launcher) { return Ok(false) }
  Ok(sync_locked.link_text(launcher).starts_with(f"{site.data}/claude/versions/") and kind_of(launcher) != "")
}

proc install_claude(site: sync_locked.Site) -> Result[sync_locked.Effect, Error] {
  var upgrade = ""
  if installed(site, "claude") and !claude_legacy(site)? {
    let have = claude_native_version(site)?
    let latest = if have == "" { "" } else { claude_latest()? }
    if have == "" or latest == "" or current_version(have, latest) {
      warn_unidentified(site, "claude", "Claude")?
      sync_locked.current(site, if latest == "" { "claude is installed" } else { f"claude is current ({have})" })
      return Ok(sync_locked.UNCHANGED)
    }
    upgrade = f"Updating Claude Code {have} to {latest} with the native installer ..."
  }
  sync_locked.fetching(site, if upgrade == "" { "Installing Claude Code with the native installer ..." } else { upgrade })
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let script = mirror_script(site, "claude", "claude-install", CLAUDE_INSTALL_SHA256, scratch.host_path()?)?
  let output = fp"{scratch.host_path()?}/dl.claude"
  output.write("")?
  let search = f"{site.dest}:" + path_env(site)?
  let bash = if let found = on_path(search, "bash") { found } else { return Err(missing_program("bash")) }
  let installer = process.command_argv(bash.display(), ["bash", script.display(), "latest"], env: {PATH: search},
                                                stdin: p"/dev/null", timeout: 600s,
                                                stdout: output, stderr: output, stdout_append: true, stderr_append: true)
  let status = match process.run(installer) {
    Ok(done) => done
    Err(failure) => {
      sync_locked.replay(output)?
      return Err(failure)
    }
  }
  if !status.exited_with(0) {
    sync_locked.replay(output)?
    return Err(sync_locked.skip(site, "claude", "official installer failed"))
  }
  if !installed(site, "claude") {
    return Err(sync_locked.skip(site, "claude", f"official installer did not install {site.dest}/claude"))
  }
  let state = fp"{site.state}/claude"
  if sync_locked.lexists(state) { state.unlink()? }
  sync_locked.ok(site, f"Installed Claude Code ({site.dest}/claude)")
  let launcher = fp"{site.dest}/claude"
  var claims = [sync_locked.owned("F", launcher)]
  var target = sync_locked.link_text(launcher)
  if target != "" and !target.starts_with("/") { target = f"{site.dest}/{target}" }
  if target != "" and "/../" not in f"/{target}/" {
    if target.starts_with(f"{site.home}/.claude/") or target.starts_with(f"{site.data}/claude/versions/") {
      claims = claims.push(sync_locked.owned("F", Path(normal(target))))
    }
  }
  Ok(sync_locked.Effect(claims: claims, removed: [], changed: true))
}

proc codex_home(site: sync_locked.Site) -> Result[Path, Error] {
  let custom = env.get_or("CODEX_HOME", "")?
  Ok(if custom == "" { fp"{site.home}/.codex" } else { Path(custom) })
}

proc codex_legacy(site: sync_locked.Site) -> Bool {
  let launcher = fp"{site.dest}/codex"
  if !is_link(launcher) or !is_file(fp"{site.state}/codex") { return false }
  sync_locked.link_text(launcher) == fp"{site.data}/codex/current/bin/codex".display() and kind_of(launcher) != ""
}

proc install_codex(site: sync_locked.Site) -> Result[sync_locked.Effect, Error] {
  let arch = arch_of(site)
  let launcher = fp"{site.dest}/codex"
  if is_dir(launcher) and !is_link(launcher) {
    return Err(sync_locked.skip(site, "codex", f"{launcher} is a directory"))
  }
  let root = fp"{codex_home(site)?}/packages/standalone"
  let releases = fp"{root}/releases"
  let target = codex_target(site.platform, arch)
  let launcher_target = if is_link(launcher) { sync_locked.link_text(launcher) } else { "" }
  let release_prefix = releases.display() + "/"
  let slot = if launcher_target.starts_with(release_prefix) and launcher_target.ends_with("/bin/codex") {
    launcher_target[release_prefix.count_chars()..launcher_target.count_chars() - 10]
  } else { "" }
  let direct = target != "" and regex.compile(f"^{VERSION_CORE}(-[A-Za-z0-9.-]+)?-{target}$")?.matches(slot)
  let upstream = launcher_target in [fp"{root}/current/bin/codex".display(), fp"{root}/current/codex".display()]
  let legacy = codex_legacy(site)
  let previous = sync_locked.state_text(site, "codex")
  let present = installed(site, "codex")
  let reported = if present and (direct or upstream or legacy) { installed_version(site, launcher, "codex-cli ")? } else { "" }
  var have = reported
  if present {
    if have == "" and direct and previous == f"codex-{slot}" {
      have = slot[0..slot.count_chars() - target.count_chars() - 1]
    }
    if have == "" and !legacy {
      sync_locked.current(site, "codex is installed")
      return Ok(sync_locked.UNCHANGED)
    }
  }
  return Err(sync_locked.skip(site, "codex", f"no upstream binary for {site.platform}/{arch}")) when target == ""
  if is_link(releases) or (kind_of(releases) != "" and !is_dir(releases)) {
    return Err(sync_locked.skip(site, "codex", f"{releases} is not a directory"))
  }
  let latest = match github_release("codex") {
    Ok(found) => found
    Err(failure) => {
      return Err(failure) when reported == "" or !(failure is sync_release.LookupError.Unreached)
      sync_locked.warn(site, f"Warning: keeping installed codex ({failure.message}; will retry next run)")
      return Ok(sync_locked.UNCHANGED)
    }
  }
  let release = if let found = latest { found } else {
    let reason = "could not resolve the latest GitHub release"
    return Err(sync_locked.skip(site, "codex", reason)) when reported == ""
    sync_locked.warn(site, f"Warning: keeping installed codex ({reason}; will retry next run)")
    return Ok(sync_locked.UNCHANGED)
  }
  if current_version(have, release.version) {
    sync_locked.current(site, f"codex is current ({have})")
    let record = f"codex-{have}-{target}"
    if previous != record {
      return Ok(sync_locked.Effect(claims: [sync_locked.write_state(site, "codex", record)?], removed: [], changed: true))
    }
    return Ok(sync_locked.UNCHANGED)
  }
  let version = release.version
  let record = f"codex-{version}-{target}"
  let release_dir = fp"{releases}/{version}-{target}"
  if sync_locked.lexists(release_dir) {
    return Err(sync_locked.skip(site, "codex", f"{release_dir} already exists"))
  }
  let host = fp"{site.dest}/codex-code-mode-host"
  if site.platform == "darwin" and sync_locked.lexists(host) {
    let expected = if upstream { fp"{root}/current/bin/codex-code-mode-host".display() } else {
      if direct { fp"{releases}/{slot}/bin/codex-code-mode-host".display() } else {
        if legacy { fp"{site.data}/codex/current/bin/codex-code-mode-host".display() } else { "" }
      }
    }
    if !(expected != "" and is_link(host) and sync_locked.link_text(host) == expected) {
      return Err(sync_locked.skip(site, "codex", f"{host} already exists"))
    }
  }
  let asset = f"codex-package-{target}.tar.gz"
  let digest = release_digest(site, "codex", release, asset)?
  let url = f"https://github.com/openai/codex/releases/download/rust-v{version}/{asset}"
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let file = fp"{scratch.host_path()?}/{asset}"
  if !fetch_file(url, file) {
    return Err(sync_locked.skip(site, "codex", f"{asset} download failed"))
  }
  return Err(sync_locked.skip(site, "codex", f"{asset} checksum mismatch")) when hash.sha256(file)?.hex() != digest
  let names = match archive_names(file) {
    Ok(found) => found
    Err(_) => { return Err(sync_locked.skip(site, "codex", f"{asset} contains an invalid path")) }
  }
  return Err(sync_locked.skip(site, "codex", f"{asset} contains an invalid path")) when sync_release.archive_paths_bad(names)
  var claims = sync_locked.claim_dirs(site, releases)?
  releases.mkdir(parents: true)?
  let holder = fs.tempdir_in(releases)?
  let staged = holder.host_path()?
  if !extract_tree(file, staged)? {
    leave_staged("codex", releases, staged)?
    return Err(sync_locked.skip(site, "codex", f"{asset} could not be extracted"))
  }
  let required = [fp"{staged}/codex-package.json", fp"{staged}/bin/codex", fp"{staged}/bin/codex-code-mode-host", fp"{staged}/codex-path/rg"]
  if [item for item in required if !is_file(item)].len() > 0 {
    leave_staged("codex", releases, staged)?
    return Err(sync_locked.skip(site, "codex", f"{asset} is missing required package files"))
  }
  staged.rename(to: release_dir, overwrite: false)?
  claims = claims.push(sync_locked.owned("D", release_dir))
  sync_locked.link_claimed(site, launcher, fp"{release_dir}/bin/codex".display())?
  claims = claims.push(sync_locked.owned("F", launcher))
  if site.platform == "darwin" {
    sync_locked.link_claimed(site, host, fp"{release_dir}/bin/codex-code-mode-host".display())?
    claims = claims.push(sync_locked.owned("F", host))
  }
  claims = claims.push(sync_locked.write_state(site, "codex", record)?)
  let discarded = sync_locked.retain(releases, f"^{VERSION_CORE}(-[A-Za-z0-9.-]+)?-{target}$", [release_dir.basename()], 1) ?? []
  sync_locked.ok(site, f"Installed {launcher}")
  Ok(sync_locked.Effect(claims: claims, removed: discarded, changed: true))
}

pure json_class(encoded: Str) -> Str {
  let first = encoded.split("")[0]
  if first == "[" { return "list" }
  if first == "{" { return "dict" }
  if first == "\"" { return "str" }
  if first == "t" or first == "f" { return "bool" }
  if first == "n" { return "NoneType" }
  if "." in encoded or "e" in encoded or "E" in encoded { "float" } else { "int" }
}

proc devin_current(launcher: Path, versions: Path, version_dir: Path) -> Bool {
  if !is_link(launcher) or sync_locked.link_text(launcher) != fp"{versions}/current/bin/devin".display() { return false }
  let current = fp"{versions}/current"
  if !is_link(current) { return false }
  let pointed = sync_locked.link_text(current)
  let resolved = if pointed.starts_with("/") { pointed } else { f"{versions}/{pointed}" }
  normal(resolved) == normal(version_dir.display()) and is_file(fp"{version_dir}/bin/devin")
}

proc real_path(location: Path) -> Str {
  match location.resolve() {
    Ok(found) => found.display()
    Err(_) => {
      var cursor = location
      var hops = 0
      while is_link(cursor) and hops < 40 {
        hops += 1
        let text = sync_locked.link_text(cursor)
        cursor = if text.starts_with("/") { Path(text) } else { fp"{cursor.parent()}/{text}" }
      }
      let parent = cursor.parent().resolve() ?? cursor.parent()
      fp"{parent}/{cursor.basename()}".display()
    }
  }
}

type Manifest = {version: Str, url: Str, sha256: Str}

proc read_manifest(site: sync_locked.Site, target: Str) -> Result[Manifest, Error] {
  let body = if let found = fetch_body(f"{DEVIN_BASE}/current/manifest.json") { found } else {
    return Err(sync_locked.skip(site, "devin", "release manifest download failed"))
  }
  let decoded = match json.decode(body.utf8() ?? "") {
    Ok(found) => found
    Err(_) => { return Err(sync_locked.skip(site, "devin", "release manifest download failed")) }
  }
  let document = match decoded.require(Map[Any]) {
    Ok(found) => found
    Err(_) => { return Err(sync_locked.skip(site, "devin", f"release manifest has no {target} entry")) }
  }
  let version = match document.get("version") {
    Ok(found) => found.require(Str) ?? ""
    Err(_) => ""
  }
  var platforms: Map[Any] = {}
  if "platforms" in document {
    let listed = document.get("platforms")?
    let encoded = json.encode(listed)?
    if !encoded.starts_with("{") {
      return Err(HarnessError.Crash(f"AttributeError: '{json_class(encoded)}' object has no attribute 'get'"))
    }
    platforms = listed.require(Map[Any])?
  }
  let entry = if target in platforms { platforms.get(target)?.require(Map[Any]) ?? {} } else { {} }
  let url = match entry.get("url") {
    Ok(found) => found.require(Str) ?? ""
    Err(_) => ""
  }
  if version == "" or url == "" { return Err(sync_locked.skip(site, "devin", f"release manifest has no {target} entry")) }
  var digest = ""
  if "sha256" in entry {
    let value = entry.get("sha256")?
    let class = json_class(json.encode(value)?)
    if class in ["int", "float", "bool", "NoneType"] {
      return Err(HarnessError.Crash(f"TypeError: object of type '{class}' has no len()"))
    }
    digest = value.require(Str) ?? ""
  }
  if digest.count_chars() != 64 { return Err(sync_locked.skip(site, "devin", f"release manifest has no {target} entry")) }
  Ok(Manifest(version: version, url: url, sha256: digest))
}

proc install_devin(site: sync_locked.Site) -> Result[sync_locked.Effect, Error] {
  let arch = arch_of(site)
  let target = match f"{site.platform}/{arch}" {
    "darwin/aarch64" => "aarch64-apple-darwin"
    "linux/x86_64" => "x86_64-unknown-linux"
    "linux/aarch64" => "aarch64-unknown-linux"
    else => ""
  }
  if target == "" {
    return Err(sync_locked.skip(site, "devin", if site.platform == "darwin" { "macOS is supported on Apple Silicon (arm64) only" } else { f"no upstream binary for {site.platform}/{arch}" }))
  }
  let manifest = read_manifest(site, target)?
  let version = manifest.version
  let versions = fp"{site.data}/devin/cli/_versions"
  let current = fp"{versions}/current"
  let version_dir = fp"{versions}/{version}"
  let record = f"devin-{version}-{target}"
  let launcher = fp"{site.dest}/devin"
  if kind_of(launcher) != "" and !is_link(launcher) { return Err(sync_locked.skip(site, "devin", f"{launcher} is not a dl-managed symlink")) }
  if is_current(site, "devin", record) and devin_current(launcher, versions, version_dir) {
    sync_locked.current(site, f"devin is current ({version})")
    return Ok(sync_locked.UNCHANGED)
  }
  if is_link(launcher) and sync_locked.link_text(launcher) != fp"{current}/bin/devin".display() {
    if !normal(real_path(launcher)).starts_with(normal(versions.display()) + "/") { return Err(sync_locked.skip(site, "devin", f"{launcher} is not a dl-managed symlink")) }
  }
  if is_link(versions) or (kind_of(versions) != "" and !is_dir(versions)) {
    return Err(sync_locked.skip(site, "devin", f"{versions} is not a directory"))
  }
  if is_link(current) {
    let pointed = sync_locked.link_text(current)
    let resolved = if pointed.starts_with("/") { pointed } else { f"{versions}/{pointed}" }
    if parent_of(normal(resolved)) != normal(versions.display()) {
      return Err(sync_locked.skip(site, "devin", f"{current} points outside the versions directory"))
    }
  }
  var claims: List[sync_ownership.Owned] = []
  if sync_locked.lexists(version_dir) {
    if is_link(version_dir) or !is_file(fp"{version_dir}/bin/devin") {
      return Err(sync_locked.skip(site, "devin", f"{version_dir} already exists"))
    }
  } else {
    sync_locked.fetching(site, f"Downloading devin {version} ...")
    let scratch = fs.tempdir()?
    defer { scratch.close()? }
    let file = fp"{scratch.host_path()?}/archive"
    if !fetch_file(manifest.url, file) {
      return Err(sync_locked.skip(site, "devin", "release download failed"))
    }
    return Err(sync_locked.skip(site, "devin", "release checksum mismatch")) when hash.sha256(file)?.hex() != manifest.sha256
    claims = sync_locked.claim_dirs(site, versions)?
    versions.mkdir(parents: true)?
    let holder = fs.tempdir_in(versions)?
    let staged = holder.host_path()?
    if !extract_tree(file, staged)? or !is_file(fp"{staged}/bin/devin") {
      staged.remove()?
      return Err(sync_locked.skip(site, "devin", "release archive could not be extracted"))
    }
    staged.rename(to: version_dir, overwrite: true)?
  }
  claims = claims.push(sync_locked.owned("D", version_dir))
  let distribution = fp"{version_dir}/distribution"
  distribution.write("curl-bash\n")?
  claims = claims.push(sync_locked.owned("F", distribution))
  match sync_locked.link_claimed(site, current, version_dir.display(), "S") {
    Ok(_) => {}
    Err(_) => { return Err(sync_locked.skip(site, "devin", f"could not switch {current}")) }
  }
  claims = claims.push(sync_locked.owned("S", current))
  sync_locked.link_claimed(site, launcher, fp"{current}/bin/devin".display())?
  claims = claims.push(sync_locked.owned("F", launcher))
  claims = claims.push(sync_locked.write_state(site, "devin", record)?)
  sync_locked.ok(site, f"Installed {launcher}")
  Ok(sync_locked.Effect(claims: claims, removed: [], changed: true))
}

proc opencode_home(site: sync_locked.Site) -> Result[Path, Error] {
  let custom = env.get_or("OPENCODE_HOME", "")?
  Ok(if custom == "" { fp"{site.home}/.opencode" } else { Path(custom) })
}

pure utf8_problem(body: Bytes) -> Str {
  var index = 0
  let size = body.len()
  while index < size {
    let lead = body.byte_at(index) ?? 0
    if lead < 128 {
      index += 1
      continue
    }
    let wanted = if lead >= 194 and lead <= 223 { 1 } else if lead >= 224 and lead <= 239 { 2 } else if lead >= 240 and lead <= 244 { 3 } else { 0 }
    if wanted == 0 {
      return f"'utf-8' codec can't decode byte 0x{hex2(lead)} in position {index}: invalid start byte"
    }
    var length = 1
    while length <= wanted {
      if index + length >= size {
        let span = if length == 1 { f"byte 0x{hex2(lead)} in position {index}" } else { f"bytes in position {index}-{index + length - 1}" }
        return f"'utf-8' codec can't decode {span}: unexpected end of data"
      }
      let next = body.byte_at(index + length) ?? 0
      let low = if length == 1 and lead == 224 { 160 } else if length == 1 and lead == 240 { 144 } else { 128 }
      let high = if length == 1 and lead == 237 { 159 } else if length == 1 and lead == 244 { 143 } else { 191 }
      if next < low or next > high {
        let span = if length == 1 { f"byte 0x{hex2(lead)} in position {index}" } else { f"bytes in position {index}-{index + length - 1}" }
        return f"'utf-8' codec can't decode {span}: invalid continuation byte"
      }
      length += 1
    }
    index += wanted + 1
  }
  ""
}

pure hex2(value: Int) -> Str {
  let digits = "0123456789abcdef".split("")
  digits[value / 16 % 16] + digits[value % 16]
}

proc read_launcher_text(location: Path) -> Result[Str?, Error] {
  let body = match location.read_bytes() {
    Ok(found) => found
    Err(_) => { return Ok(null) }
  }
  match body.utf8() {
    Ok(text) => Ok(text)
    Err(_) => Err(HarnessError.Crash(f"UnicodeDecodeError: {utf8_problem(body)}"))
  }
}

pure strip_newlines(text: Str) -> Str {
  var out = text
  while out.ends_with("\n") {
    out = out[0..out.count_chars() - 1]
  }
  out
}

proc opencode_managed(site: sync_locked.Site) -> Result[Bool, Error] {
  let launcher = fp"{site.dest}/opencode"
  if is_link(launcher) { return Ok(sync_locked.link_text(launcher) == fp"{opencode_home(site)?}/bin/opencode".display()) }
  if !is_file(launcher) or !sync_inventory.runnable(launcher) { return Ok(false) }
  let text = if let found = read_launcher_text(launcher)? { found } else { return Ok(false) }
  Ok(strip_newlines(text) == opencode_shim())
}

proc opencode_legacy(site: sync_locked.Site) -> Result[Bool, Error] {
  let launcher = fp"{site.dest}/opencode"
  if !is_file(launcher) or is_link(launcher) or !is_file(fp"{site.state}/opencode") { return Ok(false) }
  legacy_binary(site, "opencode")
}

proc write_opencode_shim(target: Path) -> Result[Unit, Error] {
  let staged = fs.temp_sibling(target)?
  staged.write(opencode_shim() + "\n", mode: 493)?
  staged.chmod(493)?
  if is_dir(target) and !is_link(target) {
    let middle = staged.basename().replace(f".{target.basename()}.", with: "").replace(".tmp", with: "")
    let kept = fp"{target.parent()}/.opencode-shim.{middle}"
    staged.rename(to: kept, overwrite: false)?
    return Err(HarnessError.Crash(f"IsADirectoryError: [Errno 21] Is a directory: '{kept}' -> '{target}'"))
  }
  staged.rename(to: target, overwrite: true)
}

type Retired = {claims: List[sync_ownership.Owned], removed: List[Path]}

proc retire_opencode_alias(site: sync_locked.Site) -> Result[Retired, Error] {
  let old_state = fp"{site.state}/opencode2"
  if !is_file(old_state) { return Ok(Retired(claims: [], removed: [])) }
  let record = old_state.read_text()?.trim()
  var claims: List[sync_ownership.Owned] = []
  if record.starts_with("opencode2-") {
    claims = claims.push(sync_locked.write_state(site, "opencode", "opencode-" + record[10..record.count_chars()])?)
  }
  old_state.unlink()?
  var removed = [old_state]
  for launcher in [fp"{site.dest}/opencode2", fp"{opencode_home(site)?}/bin/opencode2"] {
    if is_file(launcher) and !is_link(launcher) {
      if let text = read_launcher_text(launcher) ?? null {
        if strip_newlines(text) == opencode_shim() {
          launcher.unlink()?
          removed = removed.push(launcher)
        }
      }
    }
  }
  Ok(Retired(claims: claims, removed: removed))
}

proc musl_host(site: sync_locked.Site) -> Result[Bool, Error] {
  return Ok(false) when site.platform != "linux"
  return Ok(true) when sync_inventory.host_path("/etc/alpine-release")?.exists() ?? false
  let search = path_env(site)?
  let program = if let found = on_path(search, "ldd") { found } else { return Ok(false) }
  let ran = capture(search, program, ["ldd", "--version"])?
  Ok("musl" in (ran.out + ran.err).lower())
}

proc install_opencode(site: sync_locked.Site) -> Result[sync_locked.Effect, Error] {
  let retired = retire_opencode_alias(site)?
  let legacy = opencode_legacy(site)?
  let managed = !legacy and opencode_managed(site)?
  if installed(site, "opencode") and !legacy and !managed {
    warn_unidentified(site, "opencode", "OpenCode")?
    sync_locked.current(site, "opencode is installed")
    return Ok(sync_locked.UNCHANGED)
  }
  let arch = arch_of(site)
  var target = opencode_target(site.platform, arch)
  return Err(sync_locked.skip(site, "opencode", f"no upstream binary for {site.platform}/{arch}")) when target == ""
  if musl_host(site)? { target = target + "-musl" }
  let portable = sync_net.portable()?
  if portable and target != "linux-x64-musl" {
    return Err(sync_locked.skip(site, "opencode", "portable OpenCode requires x86-64 musl Linux"))
  }
  let bin_dir = fp"{opencode_home(site)?}/bin"
  let binary = fp"{bin_dir}/opencode"
  let launcher = fp"{site.dest}/opencode"
  let previous = sync_locked.state_text(site, "opencode")
  if portable and managed and portable_current(binary, previous) {
    sync_locked.current(site, "opencode is current")
    return Ok(sync_locked.Effect(claims: retired.claims, removed: retired.removed, changed: retired.claims.len() > 0 or retired.removed.len() > 0))
  }
  var have = if legacy { installed_version(site, launcher, "")? } else { "" }
  if sync_locked.lexists(binary) {
    if !legacy and (managed or !sync_locked.lexists(launcher)) and !is_link(binary) and is_file(binary) {
      have = installed_version(site, binary, if portable { "opencode v" } else { "" })?
      let suffix = "-" + target
      if have == "" and managed and regex.compile(f"^opencode-{VERSION_CORE}{suffix}$")?.matches(previous) {
        have = previous[9..previous.count_chars() - suffix.count_chars()]
      }
    }
    if is_link(binary) or !is_file(binary) or (have == "" and !(managed and previous != "")) {
      return Err(sync_locked.skip(site, "opencode", f"{binary} already exists"))
    }
  }
  let release = if portable { null } else { latest_release(site, "opencode")? }
  let version = if let upstream = release { upstream.version } else { PORTABLE_OPENCODE_VERSION }
  if !portable and current_version(have, version) {
    sync_locked.current(site, "opencode is current")
    let record = f"opencode-{have}-{target}"
    if legacy {
      if previous != record {
        return Ok(sync_locked.Effect(claims: retired.claims.push(sync_locked.write_state(site, "opencode", record)?),
                                     removed: retired.removed, changed: true))
      }
      return Ok(sync_locked.UNCHANGED)
    }
    write_opencode_shim(launcher)?
    if previous != record or !managed {
      let claims = [sync_locked.owned("F", launcher), sync_locked.owned("F", binary), sync_locked.write_state(site, "opencode", record)?]
      return Ok(sync_locked.Effect(claims: retired.claims + claims, removed: retired.removed, changed: true))
    }
    return Ok(sync_locked.UNCHANGED)
  }
  let record = if portable { portable_opencode_record() } else { f"opencode-{version}-{target}" }
  let zipped = site.platform == "darwin"
  let extension = if zipped { "zip" } else { "tar.gz" }
  let asset = f"opencode-{target}.{extension}"
  let digest = if let upstream = release { release_digest(site, "opencode", upstream, asset)? } else { PORTABLE_OPENCODE_SHA256 }
  let url = if portable { PORTABLE_OPENCODE_URL } else { f"https://github.com/anomalyco/opencode/releases/download/v{version}/{asset}" }
  sync_locked.fetching(site, "Downloading opencode ...")
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let file = fp"{scratch.host_path()?}/{asset}"
  if !fetch_file(url, file) {
    return Err(sync_locked.skip(site, "opencode", "download failed"))
  }
  return Err(sync_locked.skip(site, "opencode", "checksum mismatch")) when hash.sha256(file)?.hex() != digest
  let member = opencode_member(file, zipped)?
  let content = if let found = member { found } else { bytes.from_text("") }
  if content.len() == 0 {
    return Err(sync_locked.skip(site, "opencode", f"{asset} is missing the opencode binary"))
  }
  var claims = sync_locked.claim_dirs(site, bin_dir)?
  bin_dir.mkdir(parents: true)?
  let staged = fs.temp_sibling(binary)?
  staged.write(content, mode: 384)?
  if site.platform == "darwin" {
    run_checked(site, ["xattr", "-d", "com.apple.quarantine", staged.display()], false)?
    run_checked(site, ["codesign", "-fs", "-", staged.display()], true)?
  }
  staged.chmod(457)?
  staged.rename(to: binary, overwrite: true)?
  claims = claims.push(sync_locked.owned("F", binary))
  write_opencode_shim(launcher)?
  claims = claims.push(sync_locked.owned("F", launcher))
  claims = claims.push(sync_locked.write_state(site, "opencode", record)?)
  sync_locked.ok(site, f"Installed {launcher}")
  Ok(sync_locked.Effect(claims: retired.claims + claims, removed: retired.removed, changed: true))
}

## Install claude, codex, devin or opencode; the caller merges the effect's claims under the writer lease when it changed.
export proc install(site: sync_locked.Site, tool: Str) -> Result[sync_locked.Effect, Error] {
  site.dest.mkdir(parents: true)?
  site.state.mkdir(parents: true)?
  match tool {
    "claude" => install_claude(site)
    "codex" => install_codex(site)
    "devin" => install_devin(site)
    "opencode" => install_opencode(site)
    else => Err(sync_locked.skip(site, tool, "not a harness tool"))
  }
}
