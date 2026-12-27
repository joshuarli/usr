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

# How much of a failing step's stderr its error message carries: the last lines, at most this many characters.
const TAIL_LINES = 2
const TAIL_CHARS = 400

# A command's exit status and the last lines it wrote to stderr, joined into one line and bounded; empty when it wrote none.
type Ran = {code: Int, tail: Str}

pure stderr_tail(text: Str) -> Str {
  let lines = [line.trim() for line in text.replace("\r", with: "\n").split("\n") if line.trim() != ""]
  let joined = (if lines.len() > TAIL_LINES { lines[lines.len() - TAIL_LINES..lines.len()] } else { lines }).join(separator: "; ")
  let size = joined.count_chars()
  if size > TAIL_CHARS { "..." + joined[size - TAIL_CHARS..size] } else { joined }
}

proc program_of(argv: List[Str]) -> Result[Path, Error] {
  return Ok(Path(argv[0])) when argv[0].starts_with("/")
  if let found = on_path(argv[0])? { Ok(found) } else {
    Err(HostError.Failed(f"FileNotFoundError: [Errno 2] No such file or directory: '{argv[0]}'"))
  }
}

# The TMPDIR a step runs with: the caller's, else the checkout's scratch directory.
proc step_tmpdir(context: Context) -> Result[Str, Error] {
  let scratch = env.get_or("TMPDIR", "")?
  if scratch == "" {
    let directory = fp"{context.root}/.work/tmp"
    directory.mkdir(parents: true)?
    Ok(directory.display())
  } else {
    Ok(scratch)
  }
}

proc exit_of(status: Status) -> Result[Int, Error] {
  if status.signaled() { Ok(0 - status.signal_number()?) } else { status.exit_code() }
}

# Run a probe with its output discarded and return its exit status.
proc quiet_status(context: Context, argv: List[Str]) -> Result[Int, Error] {
  let _ = program_of(argv)?
  let variables = {HOME: context.home.display(), TMPDIR: step_tmpdir(context)?}
  let plan = process.command_argv(sync_locked.ENV_PROGRAM, [sync_locked.ENV_PROGRAM, @sync_locked.scrub_argv(argv)], cwd: context.root, env: variables, stdout: p"/dev/null", stderr: p"/dev/null")
  exit_of(process.run(plan)?)
}

# Run a setup step, which still reaches the caller's stderr as it runs, and return its status with the tail of its stderr.
proc command(context: Context, argv: List[Str]) -> Result[Ran, Error] {
  let _ = program_of(argv)?
  let variables = {HOME: context.home.display(), TMPDIR: step_tmpdir(context)?}
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let errors = fp"{scratch.host_path()?}/err"
  let status = fp"{scratch.host_path()?}/status"
  let plan = process.command_argv("/bin/sh", sync_locked.stderr_tee_argv(argv, context.progress_stderr, errors.display(), status.display()), cwd: context.root, env: variables)
  let code = exit_of(process.run(plan)?)?
  Ok(Ran(code: code, tail: stderr_tail(errors.read_text() ?? "")))
}

# Fail with the step's status, followed by the last lines it wrote to stderr, which sync otherwise drops.
proc required(ran: Ran, what: Str) -> Result[Unit, Error] {
  if ran.code != 0 {
    let detail = if ran.tail == "" { "" } else { f": {ran.tail}" }
    return Err(HostError.Failed(f"RuntimeError: {what} failed with status {ran.code}{detail}"))
  }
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
  let code = quiet_status(context, [found.display(), "bundle", "check", f"--file={context.root.display()}/host/macos/Brewfile"])?
  Ok(check_graph.Probe(current: code == 0, detail: if code == 0 { "Brewfile packages installed" } else { "Brewfile packages missing" },
                       conflict: false))
}

## Install the Homebrew bundle through `host/macos/setup-macos`.
export proc mac_packages_apply(context: Context) -> Result[Unit, Error] {
  required(command(context, ["sh", fp"{context.root}/host/macos/setup-macos".display(), "brew", "packages"])?, "Homebrew setup")
}

proc unbound_validator() -> Result[Path?, Error] {
  for directory in ["/usr/sbin", "/sbin", "/usr/local/sbin"] {
    let candidate = sync_inventory.host_path(f"{directory}/unbound-checkconf")?
    return Ok(candidate) when sync_inventory.runnable(candidate)
  }
  on_path("unbound-checkconf")
}

## Whether this Linux host runs Alpine.
export proc is_alpine() -> Result[Bool, Error] {
  Ok(sync_inventory.os_id()? == "alpine")
}

# The names in `host/laputa/required.txt` that no directory on PATH holds.
proc missing_commands(context: Context) -> Result[List[Str], Error] {
  let names = fp"{context.root}/host/laputa/required.txt".read_text()?.words()
  return Err(HostError.Failed("host/laputa/required.txt is empty")) when names.is_empty()
  var missing: List[Str] = []
  for name in names {
    if on_path(name)? == null { missing = missing.push(name) }
  }
  Ok(missing)
}

# Clone a file in the home: Git worktrees share unchanged files that way.
proc shares_extents(home: Path) -> Result[Unit, Error] {
  let scratch = fs.tempdir_in(home)?
  defer { let _ = scratch.close() }
  let source = fp"{scratch.host_path()?}/source"
  source.write("reflink probe\n")?
  let _ = fs.copy_file(source, fp"{scratch.host_path()?}/clone", reflink: "always")?
  Ok()
}

## Whether the running Laputa generation carries the commands usr needs and the home can share file extents. Sync can change neither, so a miss is a conflict, which stops a run before it changes anything.
export proc laputa_status(context: Context) -> Result[check_graph.Probe, Error] {
  let missing = missing_commands(context)?
  if missing.len() > 0 {
    return Ok(check_graph.Probe(current: false, detail: f"this Laputa generation lacks {missing.join(", ")}; add the packages to its profile and activate the new generation", conflict: true))
  }
  match shares_extents(context.home) {
    Ok(_) => Ok(check_graph.Probe(current: true, detail: "the generation carries the required commands", conflict: false))
    Err(failure) => Ok(check_graph.Probe(current: false, detail: f"{context.home} cannot share file extents: {failure.message}", conflict: true))
  }
}

## Laputa's packages come from its generation, so there is nothing for sync to install.
export proc laputa_apply() -> Result[Unit, Error] {
  Err(HostError.Failed("sync does not install packages on Laputa"))
}

## Whether the Alpine host's Unbound configuration validates.
export proc alpine_status(context: Context) -> Result[check_graph.Probe, Error] {
  let file = sync_inventory.host_path("/etc/unbound/unbound.conf")?
  let validator = unbound_validator()?
  let found = if let value = validator { value } else { return Ok(check_graph.Probe(current: false, detail: "Alpine Unbound not configured", conflict: false)) }
  return Ok(check_graph.Probe(current: false, detail: "Alpine Unbound not configured", conflict: false)) when !regular(file)
  let code = quiet_status(context, [found.display(), file.display()])?
  Ok(check_graph.Probe(current: code == 0, detail: if code == 0 { "Unbound config valid" } else { "Unbound config invalid" }, conflict: false))
}

## Provision the Alpine host through `host/setup-linux`.
export proc alpine_apply(context: Context) -> Result[Unit, Error] {
  required(command(context, ["sh", fp"{context.root}/host/setup-linux".display()])?, "Alpine host setup")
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

# The release setup-kache would install, as `setup-kache --print-release` reports it: the newest one that has archives for this platform, which can be older than the feed's newest. Null when it cannot say.
proc resolved_tag(context: Context) -> Result[Str?, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let out = fp"{scratch.host_path()?}/out"
  let argv = ["sh", fp"{context.root}/dotfiles/base/.local/bin/setup-kache".display(), "--print-release"]
  let plan = process.command_argv(sync_locked.ENV_PROGRAM, [sync_locked.ENV_PROGRAM, @sync_locked.scrub_argv(argv)], cwd: context.root, env: {HOME: context.home.display(), TMPDIR: step_tmpdir(context)?}, stdout: out, stderr: p"/dev/null")
  return Ok(null) when exit_of(process.run(plan)?)? != 0
  let tag = (out.read_text() ?? "").trim()
  Ok(if tag == "" { null } else { tag })
}

# The release the host should be on: the pinned `KACHE_VERSION`, else the newest release-* in the feed unless that one lacks this platform's archives and setup-kache would install an older one; the feed's newest when setup-kache cannot say.
proc wanted_tag(context: Context, installed: Str) -> Result[Str, Error] {
  let pinned = env.get_or("KACHE_VERSION", "")?
  return Ok(pinned) when pinned != ""
  let tags = match sync_release.release_tags(KACHE_FEED, "release-", "") {
    Ok(found) => found
    Err(failure) => { return if failure is sync_release.LookupError.Unreached { Ok("") } else { Err(failure) } }
  }
  return Ok("") when tags.len() == 0
  return Ok(tags[0]) when tags[0] == installed
  Ok(resolved_tag(context)? ?? tags[0])
}

# Whether kache's running daemon is another program than the installed one, which setup-kache restarts once no build uses it. Its status gives the times of both files.
proc daemon_outdated(context: Context, binary: Path) -> Result[Bool, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let out = fp"{scratch.host_path()?}/out"
  let argv = [binary.display(), "daemon", "status", "--json"]
  let plan = process.command_argv(sync_locked.ENV_PROGRAM, [sync_locked.ENV_PROGRAM, @sync_locked.scrub_argv(argv)], cwd: context.root, env: {HOME: context.home.display(), TMPDIR: step_tmpdir(context)?}, stdout: out, stderr: p"/dev/null")
  return Ok(false) when exit_of(process.run(plan)?)? != 0
  let status = match json.decode(out.read_text() ?? "") {
    Ok(found) => found.require(Map[Any]) ?? {}
    Err(_) => { return Ok(false) }
  }
  let installed = (status.get("epoch") ?? null).require(Int) ?? 0
  let running = (status.get("daemon_epoch") ?? null).require(Int) ?? 0
  Ok(installed != 0 and running != 0 and installed != running)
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
  let wanted = wanted_tag(context, installed)?
  return Ok(check_graph.Probe(current: false, detail: f"kache {installed} is behind {wanted}", conflict: false)) when wanted != "" and wanted != installed
  return Ok(check_graph.Probe(current: false, detail: "kache still runs the daemon of an earlier install", conflict: false)) when daemon_outdated(context, binary)?
  Ok(check_graph.Probe(current: true, detail: "kache installed", conflict: false))
}

proc recorded(ownership: Path, binary: Path) -> Result[Bool, Error] {
  return Ok(false) when !regular(ownership)
  Ok([line for line in ownership.read_text()?.lines() if line == f"K\t{binary.display()}"].len() > 0)
}

## Run `setup-kache uninstall --purge` and return its exit status.
export proc kache_uninstall(context: Context) -> Result[Int, Error] {
  let ran = command(context, ["sh", fp"{context.root}/dotfiles/base/.local/bin/setup-kache".display(), "uninstall", "--purge"])?
  Ok(ran.code)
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
  required(command(context, ["sh", fp"{context.root}/dotfiles/base/.local/bin/setup-kache".display(), "--nightly", "default"])?, "kache setup")
  if !regular(binary) or (binary.is_symlink() ?? false) or !sync_inventory.runnable(binary) {
    return Err(HostError.Failed(f"RuntimeError: kache setup did not install a regular executable: {binary}"))
  }
  sync_ownership.merge(context.ownership, created + [sync_ownership.Owned(kind: "K", path: binary)], [])
}
