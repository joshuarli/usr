##! Sync's host package and kache tasks for the XSH executor; each runs the same setup scripts and checks as Python sync.

use check_graph
use sync_inventory
use sync_locked
use sync_ownership
use sync_release

const KACHE_FEED = "https://github.com/joshuarli/kache/releases.atom"

## A host or kache task failure, carrying Python sync's `Class: message` detail.
export error HostError = Failed

## Where a task runs: the usr checkout, the target home, and the sync ownership record. `progress_stderr` sends setup-script progress to stderr so `--json` stdout stays a single JSON document.
export type Context = {root: Path, home: Path, ownership: Path, platform: Str, progress_stderr: Bool}

proc on_path(name: Str) -> Result[Path?, Error] {
  for directory in env.get_or("PATH", "")?.split(":") {
    if directory == "" { continue }
    let candidate = fp"{directory}/{name}"
    return Ok(candidate) when sync_inventory.runnable(candidate)
  }
  Ok(null)
}

proc command(context: Context, argv: List[Str], capture: Bool) -> Result[Int, Error] {
  let program = if argv[0].starts_with("/") { Path(argv[0]) } else {
    if let found = on_path(argv[0])? { found } else {
      return Err(HostError.Failed(f"FileNotFoundError: [Errno 2] No such file or directory: '{argv[0]}'"))
    }
  }
  let scratch = env.get_or("TMPDIR", "")?
  let variables = {HOME: context.home.display(), TMPDIR: if scratch == "" { fp"{context.root}/.work/tmp".display() } else { scratch }}
  let plan = if capture {
    process.command_argv(sync_locked.ENV_PROGRAM, [sync_locked.ENV_PROGRAM, @sync_locked.scrub_argv(argv)], cwd: context.root, env: variables, stdout: p"/dev/null", stderr: p"/dev/null")
  } else if context.progress_stderr {
    process.command_argv(sync_locked.ENV_PROGRAM, [sync_locked.ENV_PROGRAM, @sync_locked.scrub_argv(argv)], cwd: context.root, env: variables, stdout: p"/dev/stderr")
  } else {
    process.command_argv(sync_locked.ENV_PROGRAM, [sync_locked.ENV_PROGRAM, @sync_locked.scrub_argv(argv)], cwd: context.root, env: variables)
  }
  let status = process.run(plan)?
  Ok(if status.signaled() { 0 - status.signal_number()? } else { status.exit_code()? })
}

proc required(code: Int, what: Str) -> Result[Unit, Error] {
  return Err(HostError.Failed(f"RuntimeError: {what} failed with status {code}")) when code != 0
  Ok()
}

proc regular(location: Path) -> Bool {
  match fs.stat(location, follow_symlinks: true) {
    Ok(found) => found.kind == "file"
    Err(_) => false
  }
}

## Whether the Homebrew bundle in `host/macos/Brewfile` is installed.
export proc mac_packages_status(context: Context) -> Result[check_graph.Probe, Error] {
  var brew: Path? = null
  for location in ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"] {
    let candidate = sync_inventory.host_path(location)?
    if brew == null and regular(candidate) { brew = candidate }
  }
  if brew == null { brew = on_path("brew")? }
  let found = if let value = brew { value } else { return Ok(check_graph.Probe(current: false, detail: "Homebrew absent", conflict: false)) }
  let code = command(context, [found.display(), "bundle", "check", f"--file={context.root.display()}/host/macos/Brewfile"], true)?
  Ok(check_graph.Probe(current: code == 0, detail: if code == 0 { "Brewfile packages installed" } else { "Brewfile packages missing" },
                       conflict: false))
}

## Install the Homebrew bundle through `host/macos/setup-macos`.
export proc mac_packages_apply(context: Context) -> Result[Unit, Error] {
  required(command(context, ["sh", fp"{context.root}/host/macos/setup-macos".display(), "brew", "packages"], false)?, "Homebrew setup")
}

proc unbound_validator() -> Result[Path?, Error] {
  if let found = on_path("unbound-checkconf")? { return Ok(found) }
  for directory in ["/usr/sbin", "/sbin", "/usr/local/sbin"] {
    let candidate = sync_inventory.host_path(f"{directory}/unbound-checkconf")?
    return Ok(candidate) when sync_inventory.runnable(candidate)
  }
  Ok(null)
}

## Whether this Linux host runs Alpine.
export proc is_alpine() -> Result[Bool, Error] {
  let file = sync_inventory.host_path("/etc/os-release")?
  let text = match file.read_text() {
    Ok(found) => found
    Err(_) => { return Ok(false) }
  }
  Ok(regular(file) and [line for line in text.lines() if line.trim() == "ID=alpine"].len() > 0)
}

## Whether the Alpine host's Unbound configuration validates.
export proc alpine_status(context: Context) -> Result[check_graph.Probe, Error] {
  let file = sync_inventory.host_path("/etc/unbound/unbound.conf")?
  let validator = unbound_validator()?
  let found = if let value = validator { value } else { return Ok(check_graph.Probe(current: false, detail: "Alpine Unbound not configured", conflict: false)) }
  return Ok(check_graph.Probe(current: false, detail: "Alpine Unbound not configured", conflict: false)) when !regular(file)
  let code = command(context, [found.display(), file.display()], true)?
  Ok(check_graph.Probe(current: code == 0, detail: if code == 0 { "Unbound config valid" } else { "Unbound config invalid" }, conflict: false))
}

## Provision the Alpine host through `host/setup-linux`.
export proc alpine_apply(context: Context) -> Result[Unit, Error] {
  required(command(context, ["sh", fp"{context.root}/host/setup-linux".display()], false)?, "Alpine host setup")
}

## The managed kache binary beneath `CARGO_HOME`, which must lie inside the home.
export proc kache_install_path(context: Context) -> Result[Path, Error] {
  let custom = env.get_or("CARGO_HOME", "")?
  let cargo_home = if custom == "" { fp"{context.home}/.cargo" } else { Path(custom) }
  return Err(HostError.Failed("ValueError: CARGO_HOME must be an absolute path")) when !cargo_home.display().starts_with("/")
  let binary = fp"{cargo_home}/bin/kache"
  return Err(HostError.Failed("ValueError: managed kache must be installed beneath HOME")) when !binary.starts_with(context.home)
  Ok(binary)
}

## Why setup-kache's release record does not vouch for the installed binaries, or null when it does.
export proc kache_record_problem(binary: Path) -> Result[Str?, Error] {
  let text = match fp"{binary.parent()}/.kache-release".read_text() {
    Ok(found) => found
    Err(_) => { return Ok("kache release record missing") }
  }
  let lines = text.lines()
  let tag = regex.compile("^release-[0-9a-f]{40}$")?
  return Ok("kache release record has no release tag") when lines.len() == 0 or !tag.matches(lines[0])
  let entry = regex.compile("^[0-9a-f]{64}  \\S+$")?
  var digests: Map[Str] = {}
  for line in lines[1..] {
    if entry.matches(line) {
      let parts = line.split("  ", maxsplit: 1)
      digests = digests.set(parts[1], parts[0])
    }
  }
  for name in ["kache", "kache-engine"] {
    return Ok(f"kache release record lists no digest for {name}") when name not in digests
    let actual = match fp"{binary.parent()}/{name}".read_bytes() {
      Ok(found) => found.sha256().hex()
      Err(_) => { return Ok(f"{name} is missing") }
    }
    return Ok(f"{name} does not match the kache release record") when actual != (digests.get(name) ?? "")
  }
  Ok(null)
}

proc proved(context: Context, binary: Path) -> Result[Bool, Error] {
  let manifest = match sync_ownership.load(context.ownership) {
    Ok(found) => found
    Err(failure) => { return Err(HostError.Failed(f"ValueError: {failure.message}")) }
  }
  let key = binary.display()
  return Ok(false) when key not in manifest
  let claim = manifest.get(key)?
  let identity = sync_ownership.fingerprint(binary, "K")?
  Ok(claim.kind == "K" and identity != null and claim.fingerprint == (identity ?? ""))
}

proc recorded_tag(binary: Path) -> Str {
  match fp"{binary.parent()}/.kache-release".read_text() {
    Ok(found) => found.lines()[0]
    Err(_) => ""
  }
}

proc wanted_tag() -> Result[Str, Error] {
  let pinned = env.get_or("KACHE_VERSION", "")?
  return Ok(pinned) when pinned != ""
  let tags = sync_release.release_tags(KACHE_FEED, "release-", "")?
  Ok(if tags.len() == 0 { "" } else { tags[0] })
}

## Whether the managed kache install is current, or report a kache installed outside sync.
export proc kache_status(context: Context) -> Result[check_graph.Probe, Error] {
  let custom = env.get_or("KACHE", "")?
  let binary = if custom == "" { kache_install_path(context)? } else { Path(custom) }
  return Ok(check_graph.Probe(current: false, detail: "kache missing", conflict: false)) when !regular(binary)
  if !proved(context, binary)? {
    return Ok(check_graph.Probe(current: sync_inventory.runnable(binary), detail: "kache installed outside sync; left unmanaged", conflict: false))
  }
  let problem = kache_record_problem(binary)?
  return Ok(check_graph.Probe(current: false, detail: problem ?? "", conflict: false)) when problem != null
  let installed = recorded_tag(binary)
  let wanted = wanted_tag()?
  return Ok(check_graph.Probe(current: false, detail: f"kache {installed} is behind {wanted}", conflict: false)) when wanted != "" and wanted != installed
  Ok(check_graph.Probe(current: true, detail: "kache installed", conflict: false))
}

proc recorded(ownership: Path, binary: Path) -> Result[Bool, Error] {
  return Ok(false) when !regular(ownership)
  Ok([line for line in ownership.read_text()?.lines() if line == f"K\t{binary.display()}"].len() > 0)
}

## Run `setup-kache uninstall --purge` and return its exit status.
export proc kache_uninstall(context: Context) -> Result[Int, Error] {
  command(context, ["sh", fp"{context.root}/dotfiles/base/.local/bin/setup-kache".display(), "uninstall", "--purge"], false)
}

## Install kache through setup-kache and record the binary, refusing to adopt one sync did not install; the caller holds the writer and claims leases.
export proc kache_apply(context: Context) -> Result[Unit, Error] {
  if context.platform == "linux" and on_path("rustup")? == null and !sync_inventory.runnable(fp"{context.home}/.cargo/bin/rustup") {
    return Err(HostError.Failed("RuntimeError: rustup is required for kache, and ~/.cargo/config.toml runs cargo through kache; install rustup, then rerun sync"))
  }
  let binary = kache_install_path(context)?
  let custom = env.get_or("KACHE", "")?
  if custom != "" and Path(custom) != binary {
    return Err(HostError.Failed("RuntimeError: KACHE override differs from the managed kache install path"))
  }
  if binary.exists()? or (binary.is_symlink() ?? false) {
    if !recorded(context.ownership, binary)? or !proved(context, binary)? {
      return Err(HostError.Failed(f"RuntimeError: refusing to adopt pre-existing or modified kache: {binary}"))
    }
  }
  let created = sync_locked.missing_dirs(fp"{context.home}/.local/lib/kache")
  sync_ownership.intend(context.ownership, created)?
  required(command(context, ["sh", fp"{context.root}/dotfiles/base/.local/bin/setup-kache".display(), "--nightly", "default"], false)?, "kache setup")
  if !regular(binary) or (binary.is_symlink() ?? false) or !sync_inventory.runnable(binary) {
    return Err(HostError.Failed(f"RuntimeError: kache setup did not install a regular executable: {binary}"))
  }
  sync_ownership.merge(context.ownership, created + [sync_ownership.Owned(kind: "K", path: binary)], [])
}
