##! Install and select the tools sync pins in tools.lock.json, as Python sync's installer does.

use sync_inventory
use sync_ownership
use tool_cache
use tool_install

const COMMAND_TOOLS = ["fd", "rg", "ast-grep", "bun", "jaq", "mold"]
const GIT_COMMANDS = ["git", "git-shell", "git-upload-archive", "git-upload-pack", "git-receive-pack"]
const GLUON_COMMANDS = ["meson", "ninja", "gluon-build"]
const FLAT_GIT_HELPERS = ["git-submodule", "git-submodule--helper", "git-sh-setup", "git-sh-i18n", "git-sh-i18n--envsubst"]
const FLAT_GIT_EXCLUDE_TEMPLATE = "# git ls-files --others --exclude-from=.git/info/exclude\n# Lines that start with '#' are comments."
const PYTHON_SMOKE = "import sqlite3, ssl, subprocess; subprocess.run([\"/bin/sh\", \"-c\", \":\"], check=True)"

## A locked install sync refuses, with the reason Python sync reports.
export error InstallError = Skip

## Where sync installs, selects and records tools for one home.
export type Site = {home: Path, dest: Path, state: Path, cache: Path, data: Path, lock: Path, ownership: Path, triple: Str, platform: Str,
                    verbose: Bool, color: Bool, progress_stderr: Bool}

## How sync selects one locked tool.
export type Activation = {tool: Str, lock_tool: Str, state: Str, launchers: List[Str], program: Str, home: Path?}

## What sync finds for one locked tool without network access: `current`, `usable` or `missing`.
export type Observation = {state: Str, detail: Str, record: Str, bindir: Path?}

## What one install changed and claimed.
export type Effect = {claims: List[sync_ownership.Owned], removed: List[Path], changed: Bool}

type Bins = {bindir: Path, record: Str, claims: List[sync_ownership.Owned]}

## The tools this module installs.
export const TOOLS = ["ast-grep", "bun", "fd", "git", "gluon", "jaq", "mold", "python3", "rg"]

## Resolve sync's install locations from the environment.
export proc site(home: Path, lock: Path, triple: Str, ownership: Path) -> Result[Site, Error] {
  let data = env.path("XDG_DATA_HOME", fallback: fp"{home}/.local/share")?
  let state_home = env.path("XDG_STATE_HOME", fallback: fp"{home}/.local/state")?
  let custom_lock = env.get_or("USR_BUILDLIB_LOCK", "")?
  let verbose = env.get_or("SYNC_VERBOSE", "")?.lower() in ["1", "true", "yes", "on"]
  let setting = env.get_or("DL_COLOR", "auto")?
  let color = setting in ["1", "true", "yes", "always"] or (setting == "auto" and env.get("NO_COLOR") is Err(_) and unix.isatty(1))
  let progress_stderr = env.get_or("SYNC_JSON_PROGRESS", "")? != ""
  Ok(Site(home: home, dest: fp"{home}/.local/bin", state: fp"{state_home}/dl", cache: fp"{data}/buildlib/cache", data: data,
          lock: if custom_lock == "" { lock } else { Path(custom_lock) }, ownership: ownership, triple: triple,
          platform: if triple.ends_with("-apple-darwin") { "darwin" } else { "linux" }, verbose: verbose, color: color,
          progress_stderr: progress_stderr))
}

## Provisioning secrets no sync child process may inherit, whatever the caller exported.
export const SECRET_ENV_VARS = ["TS_AUTHKEY", "GH_TOKEN"]

## Absolute so a scrubbed spawn never depends on the child PATH carrying an env program.
export const ENV_PROGRAM = "/usr/bin/env"

## The `env -u` prefix dropping SECRET_ENV_VARS, for use as `process.command_argv(ENV_PROGRAM, [ENV_PROGRAM, @scrub_argv(argv)], ...)`.
export pure scrub_argv(argv: List[Str]) -> List[Str] {
  ["-u", "TS_AUTHKEY", "-u", "GH_TOKEN", @argv]
}

## The `/bin/sh` argv that dups stdout onto stderr and execs the scrubbed `argv`; opening `/dev/stderr` is denied on Linux when `/proc/self/fd/2` cannot be reopened, as with an sshd-owned pipe.
export pure stderr_redirect_argv(argv: List[Str]) -> List[Str] {
  ["sh", "-c", "exec 1>&2; exec \"$@\"", "sh", ENV_PROGRAM, ENV_PROGRAM] + scrub_argv(argv)
}

# The `/bin/sh` program behind `stderr_tee_argv`: stderr is copied to a file as it passes through to the caller's stderr, and the command's exit status goes to a second file because a pipeline reports only its last member's.
const STDERR_TEE_SCRIPT = r"""err=$1; rc=$2; merge=$3; shift 3
if [ "$merge" = 1 ]; then exec 1>&2; fi
exec 3>&1
( "$@" 2>&1 >&3 3>&-; echo $? > "$rc" ) | tee "$err" >&2
code=$(cat "$rc" 2>/dev/null) || code=1
exit "${code:-1}"
"""

## The `/bin/sh` argv that runs the scrubbed `argv` with stderr still reaching the caller's stderr but also saved to `errors`, and the exit status saved to `status`; `merge_stdout` sends stdout to stderr as `stderr_redirect_argv` does. The status file lets the caller read the tail of what the command said when it fails.
export pure stderr_tee_argv(argv: List[Str], merge_stdout: Bool, errors: Str, status: Str) -> List[Str] {
  ["sh", "-c", STDERR_TEE_SCRIPT, "sh", errors, status, if merge_stdout { "1" } else { "0" }, ENV_PROGRAM] + scrub_argv(argv)
}

proc paint(site: Site, code: Str, text: Str) -> Str {
  if site.color { f"\u{1b}[{code}m{text}\u{1b}[0m" } else { text }
}

# XSH buffers parallel worker output until the stage finishes, even after flush_stdout. Every line a worker reports goes through here, so the lines keep the order they were reported in.
proc report(line: Str, to_stderr: Bool) {
  let script = if to_stderr { "printf '%s\\n' \"\x241\" >&2" } else { "printf '%s\\n' \"\x241\"" }
  if let Ok(status) = process.run(process.command_argv("/bin/sh", ["sh", "-c", script, "sh", line])) {
    return when status.exited_with(0)
  }
  if to_stderr { eprint $line } else { print $line }
}

proc progress(site: Site, line: Str) {
  report(line, site.progress_stderr)
}

## Copy a command's saved output to stderr, in order with the lines already reported.
export proc replay(output: Path) -> Result[Unit, Error] {
  if let Ok(status) = process.run(process.command_argv("/bin/sh", ["sh", "-c", "cat \"\x241\" >&2", "sh", output.display()])) {
    return Ok() when status.exited_with(0)
  }
  io.write_stderr_bytes(output.read_bytes()?)?
  Ok()
}

## Print a verbose success line.
export proc ok(site: Site, message: Str) {
  if site.verbose {
    let line = paint(site, "32", f"✓ {message}")
    progress(site, line)
  }
}

## Print a verbose up-to-date line.
export proc current(site: Site, message: Str) {
  if site.verbose { note(site, message) }
}

## Print a dimmed informational line.
export proc note(site: Site, message: Str) {
  let line = paint(site, "2", f"· {message}")
  progress(site, line)
}

## Print a download progress line.
export proc fetching(site: Site, message: Str) {
  let line = paint(site, "34", f"↓ {message}")
  progress(site, line)
}

## Print a warning to stderr.
export proc warn(site: Site, message: Str) {
  report(paint(site, "33", f"! {message}"), true)
}

## Report a refused install and return its error.
export proc skip(site: Site, tool: Str, reason: Str) -> Error {
  report(paint(site, "31", f"✗ Skipping {tool}: {reason}"), true)
  InstallError.Skip(reason)
}

proc home_dir(site: Site, variable: Str, name: Str) -> Result[Path, Error] {
  env.path(variable, fallback: fp"{site.data}/{name}")
}

## How sync selects a locked tool, or null for a tool it installs another way.
export proc activation(site: Site, tool: Str) -> Result[Activation?, Error] {
  if tool in COMMAND_TOOLS {
    return Ok(Activation(tool: tool, lock_tool: tool, state: tool, launchers: [tool], program: "", home: null))
  }
  match tool {
    "python3" => Ok(Activation(tool: tool, lock_tool: "cpython", state: "python3", launchers: ["python3", "python3.15"],
                               program: "python3.15", home: null))
    "git" => Ok(Activation(tool: tool, lock_tool: "git", state: "git", launchers: GIT_COMMANDS, program: "",
                           home: home_dir(site, "GIT_HOME", "git")?))
    "gluon" => Ok(Activation(tool: tool, lock_tool: "gluon", state: "gluon", launchers: GLUON_COMMANDS, program: "",
                             home: home_dir(site, "GLUON_HOME", "gluon")?))
    else => Ok(null)
  }
}

pure payload(bindir: Path) -> Path {
  if bindir.basename() == "bin" { bindir.parent() } else { bindir }
}

proc targets(activation: Activation, bindir: Path) -> Map[Str] {
  var wants: Map[Str] = {}
  for name in activation.launchers {
    let want = if let home = activation.home {
      if bindir.basename() == "bin" { fp"{home}/current/bin/{name}" } else { fp"{home}/current/{name}" }
    } else {
      fp"{bindir}/{if activation.program == "" { name } else { activation.program }}"
    }
    wants = wants.set(name, want.display())
  }
  wants
}

## Whether a path exists without following a final symlink.
export proc lexists(location: Path) -> Bool {
  fs.stat(location, follow_symlinks: false) is Ok(_)
}

## A symlink's target text, or empty for anything else.
export proc link_text(location: Path) -> Str {
  if location.is_symlink() ?? false { (location.readlink() ?? p"").display() } else { "" }
}

## A tool's state record without trailing newlines, or empty when unreadable.
export proc state_text(site: Site, name: Str) -> Str {
  var text = fp"{site.state}/{name}".read_text() ?? ""
  while text.ends_with("\n") {
    text = text[0..text.count_chars() - 1]
  }
  text
}

proc pinned_digest(site: Site, tool: Str) -> Result[Str, Error] {
  let document = json.read(site.lock)?.require(Map[Any])?
  let entry = document.get("tools")?.require(Map[Any])?.get(tool)?.require(Map[Any])?
  entry.get("assets")?.require(Map[Any])?.get(site.triple)?.require(Map[Any])?.get("sha256")?.require(Str)
}

proc abbreviated(record: Str) -> Str {
  bytes.from_text(record).slice(0, 12).utf8() ?? record
}

## Observe a locked tool exactly as Python sync's observe_locked does.
export proc observe(site: Site, activation: Activation) -> Result[Observation, Error] {
  let runnable = [name for name in activation.launchers if sync_inventory.runnable(fp"{site.dest}/{name}")].len() == activation.launchers.len()
  let kept = if runnable { "usable" } else { "missing" }
  let record = pinned_digest(site, activation.lock_tool) ?? ""
  if record == "" {
    return Ok(Observation(state: kept, detail: f"tools.lock.json has no {activation.lock_tool} asset for {site.triple}", record: "", bindir: null))
  }
  let bindir: Path? = match tool_cache.cached_directory(site.lock, activation.lock_tool, site.cache, site.triple) {
    Ok(found) => found
    Err(failure) => {
      if !(failure is tool_cache.CacheError.Unavailable) {
        return Ok(Observation(state: kept, detail: f"invalid tools.lock.json: {failure.message}", record: record, bindir: null))
      }
      null
    }
  }
  if let found = bindir {
    let wants = targets(activation, found)
    let linked = [name for name in activation.launchers if link_text(fp"{site.dest}/{name}") == (wants.get(name) ?? "")].len() == activation.launchers.len()
    let selected = if let home = activation.home { link_text(fp"{home}/current") == payload(found).display() } else { true }
    if state_text(site, activation.state) == record and linked and selected {
      return Ok(Observation(state: "current", detail: f"{activation.tool} {abbreviated(record)} is current", record: record, bindir: found))
    }
  }
  let missing = [name for name in activation.launchers if !sync_inventory.runnable(fp"{site.dest}/{name}")]
  let detail = if runnable { f"keeps the installed {activation.tool}; the locked {abbreviated(record)} is not selected yet" } else { "missing " + missing.join(separator: ", ") }
  Ok(Observation(state: kept, detail: detail, record: record, bindir: bindir))
}

proc bins(site: Site, activation: Activation, fetch: tool_install.Fetch) -> Result[Bins?, Error] {
  let record = pinned_digest(site, activation.lock_tool) ?? ""
  if record == "" {
    return Err(skip(site, activation.tool, f"tools.lock.json has no {activation.lock_tool} asset for {site.triple}"))
  }
  let cache_claims = claim_dirs(site, fp"{site.cache}/{activation.lock_tool}")?
  match tool_install.install(site.lock, activation.lock_tool, site.cache, site.triple, fetch) {
    Ok(bindir) => Ok(Bins(bindir: bindir, record: record, claims: cache_claims))
    Err(failure) => {
      if observe(site, activation)?.state != "missing" {
        warn(site, f"Warning: keeping installed {activation.lock_tool} ({failure.message}; will retry next run)")
        return Ok(null)
      }
      Err(skip(site, activation.lock_tool, f"buildlib install failed: {failure.message}"))
    }
  }
}

## Remove launcher staging a killed writer left in `directory` as `.<name>.<random>.tmp`; the caller holds the writer lease.
export proc discard_stale_stages(directory: Path) -> Result[List[Path], Error] {
  return Ok([]) when !(directory.is_dir() ?? false) or (directory.is_symlink() ?? false)
  let shape = regex.compile("^\\.[A-Za-z0-9_.-]+\\.[A-Za-z0-9_]{4,}\\.tmp$")?
  var removed: List[Path] = []
  let entries = fs.children(directory)? |> collect()
  for entry in entries {
    if !shape.matches(entry.name) { continue }
    let stat = fs.stat(entry.path, follow_symlinks: false)?
    if stat.kind == "dir" { continue }
    entry.path.remove()?
    removed = removed.push(entry.path)
  }
  Ok(removed)
}

proc stage_owner_gone(name: Str, host: Str) -> Bool {
  let owner = regex.compile("^\\.buildlib-stage-([0-9a-f]{64})-([1-9][0-9]{0,9})-[0-9a-f]{32}$")?.captures(name) ?? []
  if owner.len() != 3 or owner[1] != host { return false }
  let process_id = match owner[2].parse_int() {
    Ok(value) => value
    Err(_) => 0
  }
  if process_id < 1 or process_id > 2147483647 { return false }
  match process.kill(process_id, signal: "0") {
    Err(failure) => failure.errno == 3
    Ok(_) => false
  }
}

## Remove buildlib cache staging left by a killed install for this host with a dead owner pid; the caller holds the writer lease.
export proc discard_stale_cache_stages(cache: Path) -> Result[List[Path], Error] {
  return Ok([]) when (cache.is_symlink() ?? false) or !followed_dir(cache)
  let host = hash.sha256(bytes.from_text(system.hostname()?)).hex()
  let uid = unix.id()?.euid
  var removed: List[Path] = []
  let tools = fs.children(cache)? |> collect()
  for tool_entry in tools {
    let tool_kind = match fs.stat(tool_entry.path, follow_symlinks: false) {
      Ok(found) => found.kind
      Err(_) => ""
    }
    if tool_kind != "dir" { continue }
    let entries = match fs.children(tool_entry.path) {
      Ok(found) => found |> collect()
      Err(_) => []
    }
    for entry in entries {
      if !stage_owner_gone(entry.name, host) { continue }
      let info = fs.stat(entry.path, follow_symlinks: false)
      let kind = match info { Ok(found) => found.kind, Err(_) => "" }
      let mode = match info { Ok(found) => found.mode.bit_and(0o777), Err(_) => 0 }
      let owner = match info { Ok(found) => found.uid, Err(_) => 0 }
      if kind != "dir" or mode != 0o700 or owner != uid { continue }
      entry.path.remove()?
      removed = removed.push(entry.path)
    }
  }
  Ok(removed)
}

## One cached locked tool sync has selected in its state record.
export type InstalledTool = {tool: Str, lock_tool: Str}

## What buildlib's manifest checker reported for one cache entry.
export enum ToolCheckStatus { Verified, Repaired, Unverifiable, Failed }

## One parsed line of buildlib's manifest checker output.
export type ToolCheckLine = {tool: Str, status: ToolCheckStatus, detail: Str}

## The output of one buildlib manifest check or repair child.
export type CachedCheck = {code: Int, lines: List[ToolCheckLine], err: Str}

proc tool_check_status(token: Str) -> Result[ToolCheckStatus, Error] {
  match token {
    "verified" => Ok(.Verified)
    "repaired" => Ok(.Repaired)
    "unverifiable" => Ok(.Unverifiable)
    "failed" => Ok(.Failed)
    else => Err(tool_cache.CacheError.Invalid(f"unexpected buildlib check status: {token}"))
  }
}

## Convert one line of buildlib's manifest checker output into a typed result, refusing unrecognized text.
export proc parse_tool_check_line(line: Str) -> Result[ToolCheckLine, Error] {
  let found = regex.compile("^([A-Za-z0-9][A-Za-z0-9_.-]*) (verified|repaired|unverifiable|failed) (.+)$")?.captures(line) ?? []
  if found.len() != 4 {
    return Err(tool_cache.CacheError.Invalid(f"unexpected buildlib check output: {line}"))
  }
  Ok(ToolCheckLine(tool: found[1], status: tool_check_status(found[2])?, detail: found[3]))
}

## The locked tools whose state record names the pinned release, as buildlib cache entries to verify.
export proc installed_locked(site: Site) -> Result[List[InstalledTool], Error] {
  var found: List[InstalledTool] = []
  var seen: Map[Bool] = {}
  for tool in TOOLS {
    guard let selected = activation(site, tool)? else { continue }
    if selected.lock_tool in seen { continue }
    let record = pinned_digest(site, selected.lock_tool) ?? ""
    if record == "" { continue }
    if state_text(site, selected.state) == record {
      seen = seen.set(selected.lock_tool, true)
      found = found.push(InstalledTool(tool: tool, lock_tool: selected.lock_tool))
    }
  }
  Ok(found)
}

## Run buildlib's manifest verify or repair for tools in the sync process runtime.
export proc run_tool_check(root: Path, site: Site, action: Str, tools: List[Str]) -> Result[CachedCheck, Error] {
  let script = fp"{root}/tools/sync/sync_tool_check.xsh"
  if !followed_file(script) {
    return Err(tool_cache.CacheError.Invalid(f"missing {script}"))
  }
  let exe = applet.current_exe()?
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let out = fp"{scratch.host_path()?}/out"
  let errfile = fp"{scratch.host_path()?}/err"
  let argv = [exe.display(), script.display(), action, site.lock.display(), site.cache.display(), site.triple] + tools
  let status = process.run(process.command_argv(exe.display(), argv, stdin: p"/dev/null", stdout: out, stderr: errfile))?
  let code = if status.signaled() { 0 - status.signal_number()? } else { status.exit_code() ?? 1 }
  var lines: List[ToolCheckLine] = []
  for line in (out.read_text() ?? "").lines() {
    let trimmed = line.trim()
    if trimmed != "" { lines = lines.push(parse_tool_check_line(trimmed)?) }
  }
  Ok(CachedCheck(code: code, lines: lines, err: (errfile.read_text() ?? "").trim()))
}

## Replace a path with a symlink in one rename.
export proc link_symlink(link: Path, target: Str) -> Result[Unit, Error] {
  sync_ownership.discard_temporaries(link.parent(), link.name())?
  let staged = fs.temp_sibling(link)?
  defer { let _ = staged.remove() }
  staged.symlink(to: Path(target))?
  staged.rename(to: link, overwrite: true)
}

## Record a tool's selected release and claim the record.
export proc write_state(site: Site, name: Str, value: Str) -> Result[sync_ownership.Owned, Error] {
  let location = fp"{site.state}/{name}"
  intend(site, [owned("F", location)])?
  location.write_atomic(value + "\n", durability: .Barrier)?
  fs.fsync(site.state, durability: .Barrier)?
  Ok(sync_ownership.Owned(kind: "F", path: location))
}

## A claim of one path.
export pure owned(kind: Str, location: Path) -> sync_ownership.Owned {
  sync_ownership.Owned(kind: kind, path: location)
}

## One pinned release asset in build.pin.json.
export type PinnedAsset = {name: Str, sha256: Str}
## One pinned release in build.pin.json: its repository, exact tag, and assets by install triple.
export type PinnedRelease = {repository: Str, tag: Str, assets: Map[PinnedAsset]}
type BuildPin = {schema: Int, tools: Map[PinnedRelease]}

## The build.pin.json entry pinning `tool`, beside the tools lock file, or null when the file or entry is absent.
export proc pinned_release(site: Site, tool: Str) -> Result[PinnedRelease?, Error] {
  let location = fp"{site.lock.parent()}/build.pin.json"
  let text = match location.read_text() {
    Ok(found) => found
    Err(failure) => {
      return Ok(null) when failure.errno == 2
      return Err(skip(site, tool, f"cannot read {location}: {failure.message}"))
    }
  }
  let invalid = f"{location} is not valid: it needs schema 1 and a tools map of repository, tag and assets"
  let decoded = match json.decode(text) {
    Ok(found) => found
    Err(_) => { return Err(skip(site, tool, invalid)) }
  }
  let pin = match decoded.require(BuildPin) {
    Ok(found) => found
    Err(_) => { return Err(skip(site, tool, invalid)) }
  }
  return Err(skip(site, tool, invalid)) when pin.schema != 1
  match pin.tools.get(tool) {
    Ok(found) => Ok(found)
    Err(_) => Ok(null)
  }
}

## Whether a path names a directory after following symlinks, as Python's `Path.is_dir` does.
export proc followed_dir(location: Path) -> Bool {
  match fs.stat(location, follow_symlinks: true) {
    Ok(stat) => stat.kind == "dir"
    Err(_) => false
  }
}

## Whether a path is a regular file after following symlinks.
export proc followed_file(location: Path) -> Bool {
  match fs.stat(location, follow_symlinks: true) {
    Ok(stat) => stat.kind == "file"
    Err(_) => false
  }
}

## `E` claims for a directory and each missing ancestor, as Python's `own_missing_dirs` records them.
export proc missing_dirs(location: Path) -> List[sync_ownership.Owned] {
  var claims: List[sync_ownership.Owned] = []
  var cursor = location
  while !(match fs.stat(cursor, follow_symlinks: true) { Ok(stat) => stat.kind == "dir", Err(_) => false }) {
    claims = claims.push(owned("E", cursor))
    if cursor.parent() == cursor { break }
    cursor = cursor.parent()
  }
  claims
}

pure padded(value: Int) -> Str {
  var text = f"{value}"
  while text.count_chars() < 20 { text = "0" + text }
  text
}

## Remove the installed generations under `directory` that are neither named in `keep` nor among the `previous` most recently modified
## of the rest; only directories whose names match `shape` count, so staging directories and foreign files stay. Returns what it removed.
export proc retain(directory: Path, shape: Str, keep: List[Str], previous: Int) -> Result[List[Path], Error] {
  return Ok([]) when (directory.is_symlink() ?? false) or !followed_dir(directory)
  let pattern = regex.compile(shape)?
  var ranked: List[Str] = []
  let entries = fs.children(directory)? |> collect()
  for entry in entries {
    if pattern.matches(entry.name) and entry.name not in keep {
      let stat = fs.stat(entry.path, follow_symlinks: false)?
      if stat.kind == "dir" { ranked = ranked.push(f"{padded(stat.mtime_ns)}\t{entry.name}") }
    }
  }
  ranked = ranked |> sort
  var removed: List[Path] = []
  var index = 0
  while index + previous < ranked.len() {
    let location = fp"{directory}/{ranked[index].split("\t")[1]}"
    match location.remove() {
      Ok(_) => { removed = removed.push(location) }
      Err(_) => {}
    }
    index += 1
  }
  Ok(removed)
}

## Record paths an install is about to create or activate before it does, under the claims lease, so a killed or failed run leaves them recorded as unproven intents. A file that already exists and that no proof or older record shows is sync's is left unrecorded, because only a successful install may claim a path it did not create.
export proc intend(site: Site, claims: List[sync_ownership.Owned]) -> Result[Unit, Error] {
  return Ok() when claims.len() == 0
  let lease = fs.lock(sync_ownership.claims_lease(site.ownership, process.current_pid()?))?
  defer { fs.unlock(lease)? }
  var recordable: List[sync_ownership.Owned] = []
  for item in claims {
    if item.kind == "F" and lexists(item.path) and !sync_ownership.owns(site.ownership, "F", item.path)? { continue }
    recordable = recordable.push(item)
  }
  sync_ownership.intend(site.ownership, recordable)
}

## `missing_dirs` for a location about to be created, recorded as intents first.
export proc claim_dirs(site: Site, location: Path) -> Result[List[sync_ownership.Owned], Error] {
  let claims = missing_dirs(location)
  intend(site, claims)?
  Ok(claims)
}

## Replace a path with a symlink, recording the file intent first so a killed run leaves the launcher claimed.
export proc link_claimed(site: Site, link: Path, target: Str, kind: Str = "F") -> Result[Unit, Error] {
  intend(site, [owned(kind, link)])?
  link_symlink(link, target)
}

## Before an install replaces `launcher`, move a command that sync did not install to `NAME.before-sync` beside it, or to `NAME.before-sync-2` and so on when that name is taken, and say so. A launcher that sync owns, that links into sync's tool cache or that already holds the bytes of `replacement` stays, as after a run killed before it recorded the launcher.
export proc set_aside(site: Site, launcher: Path, replacement: Path? = null) -> Result[Unit, Error] {
  let kind = match fs.stat(launcher, follow_symlinks: false) { Ok(stat) => stat.kind, Err(_) => "" }
  return Ok() when kind not in ["file", "symlink"] or sync_ownership.owns(site.ownership, "F", launcher)?
  return Ok() when link_text(launcher).starts_with(site.cache.display() + "/")
  if let staged = replacement {
    return Ok() when kind == "file" and hash.sha256(launcher)? == hash.sha256(staged)?
  }
  var number = 1
  while true {
    let aside = fp"{launcher}.before-sync{if number == 1 { "" } else { f"-{number}" }}"
    match launcher.rename(to: aside, overwrite: false) {
      Ok(_) => {
        warn(site, f"Moved {launcher}, which sync did not install, to {aside.name()}")
        return Ok()
      }
      Err(failure) => { return Err(failure) when !lexists(aside) }
    }
    number += 1
  }
  Ok()
}

## An install that changed nothing.
export const UNCHANGED = Effect(claims: [], removed: [], changed: false)

proc install_command(site: Site, activation: Activation, fetch: tool_install.Fetch) -> Result[Effect, Error] {
  let got = bins(site, activation, fetch)?
  let found = if let value = got { value } else { return Ok(UNCHANGED) }
  let command = activation.launchers[0]
  let target = fp"{found.bindir}/{command}"
  let launcher = fp"{site.dest}/{command}"
  let state = fp"{site.state}/{activation.state}"
  if observe(site, activation)?.state == "current" and followed_file(target) {
    current(site, f"{command} is current")
    return Ok(Effect(claims: found.claims + [owned("D", payload(found.bindir)), owned("F", launcher), owned("F", state)], removed: [], changed: false))
  }
  if !followed_file(target) {
    return Err(skip(site, activation.tool, f"the buildlib payload has no {command}"))
  }
  intend(site, [owned("D", payload(found.bindir)), owned("F", launcher), owned("F", state)])?
  set_aside(site, launcher)?
  link_claimed(site, launcher, target.display())?
  let recorded = write_state(site, activation.state, found.record)?
  ok(site, f"Installed {launcher}")
  Ok(Effect(claims: found.claims + [owned("F", launcher), recorded, owned("D", payload(found.bindir))], removed: [], changed: true))
}

proc install_mold(site: Site, activation: Activation, fetch: tool_install.Fetch) -> Result[Effect, Error] {
  let alias = fp"{site.dest}/{if site.platform == "darwin" { "ld64.mold" } else { "ld.mold" }}"
  if lexists(alias) and link_text(alias) != "mold" and !sync_ownership.owns(site.ownership, "F", alias)? {
    return Err(skip(site, "mold", f"existing {alias} is not managed by sync"))
  }
  let effect = install_command(site, activation, fetch)?
  if !(fp"{site.dest}/mold".is_symlink() ?? false) {
    return Ok(effect)
  }
  let claims = effect.claims.push(owned("F", alias))
  if link_text(alias) == "mold" {
    return Ok(Effect(claims: claims, removed: effect.removed, changed: effect.changed))
  }
  link_claimed(site, alias, "mold")?
  Ok(Effect(claims: claims, removed: effect.removed, changed: true))
}

proc install_python3(site: Site, activation: Activation, fetch: tool_install.Fetch) -> Result[Effect, Error] {
  let got = bins(site, activation, fetch)?
  let found = if let value = got { value } else { return Ok(UNCHANGED) }
  let interpreter = fp"{found.bindir}/python3.15"
  if !followed_file(interpreter) {
    return Err(skip(site, "python3", "the cpython payload has no bin/python3.15"))
  }
  let smoke = process.run(process.command_argv(interpreter.display(), [interpreter.display(), "-c", PYTHON_SMOKE],
                                               stdin: p"/dev/null", stdout: p"/dev/null", stderr: p"/dev/null"))?
  if !smoke.exited_with(0) {
    return Err(skip(site, "python3", "the cpython interpreter failed its sqlite3/ssl/subprocess smoke test (built for a newer OS?)"))
  }
  let launchers = [fp"{site.dest}/python3", fp"{site.dest}/python3.15"]
  if observe(site, activation)?.state == "current" {
    current(site, "python3 is current")
    return Ok(Effect(claims: found.claims + [owned("D", payload(found.bindir))] + [owned("F", item) for item in launchers] +
                     [owned("F", fp"{site.state}/python3")], removed: [], changed: false))
  }
  intend(site, [owned("D", payload(found.bindir))] + [owned("F", item) for item in launchers] + [owned("F", fp"{site.state}/python3")])?
  for item in launchers {
    set_aside(site, item)?
    link_claimed(site, item, interpreter.display())?
  }
  let recorded = write_state(site, "python3", found.record)?
  ok(site, f"Installed {site.dest}/python3")
  Ok(Effect(claims: found.claims + [owned("F", item) for item in launchers] + [recorded, owned("D", payload(found.bindir))],
            removed: [], changed: true))
}

proc install_bundle(site: Site, activation: Activation, fetch: tool_install.Fetch, ok_message: Str, install_message: Str) -> Result[Effect, Error] {
  let got = bins(site, activation, fetch)?
  let found = if let value = got { value } else { return Ok(UNCHANGED) }
  let home = activation.home ?? p"/"
  let tool = activation.tool
  if [name for name in activation.launchers if !lexists(fp"{found.bindir}/{name}")].len() > 0 {
    return Err(skip(site, tool, f"the buildlib payload is missing the {tool} bundle"))
  }
  let current_link = fp"{home}/current"
  let wants = targets(activation, found.bindir)
  for name in activation.launchers {
    let launcher = fp"{site.dest}/{name}"
    if lexists(launcher) {
      let have = link_text(launcher)
      if !have.starts_with(current_link.display() + "/") and !have.starts_with(fp"{home}/releases".display() + "/") {
        return Err(skip(site, tool, f"{launcher} is not a dl-managed symlink"))
      }
    }
  }
  let launchers = [owned("F", fp"{site.dest}/{name}") for name in activation.launchers]
  if observe(site, activation)?.state == "current" {
    current(site, ok_message)
    return Ok(Effect(claims: found.claims + [owned("D", payload(found.bindir)), owned("F", current_link),
                     owned("F", fp"{site.state}/{activation.state}")] + launchers, removed: [], changed: false))
  }
  if (home.is_symlink() ?? false) or (lexists(home) and !(home.is_dir() ?? false)) {
    return Err(skip(site, tool, f"{home} is not a directory"))
  }
  var claims = found.claims + claim_dirs(site, home)?
  intend(site, [owned("D", payload(found.bindir)), owned("F", current_link), owned("F", fp"{site.state}/{activation.state}")] + launchers)?
  home.mkdir(parents: true)?
  match link_claimed(site, current_link, payload(found.bindir).display()) {
    Ok(_) => {}
    Err(_) => { return Err(skip(site, tool, f"could not switch {current_link}")) }
  }
  claims = claims.push(owned("F", current_link))
  for name in activation.launchers {
    link_claimed(site, fp"{site.dest}/{name}", wants.get(name)?)?
  }
  claims = claims + launchers
  var removed: List[Path] = []
  let legacy = fp"{home}/releases"
  if (legacy.is_dir() ?? false) and !(legacy.is_symlink() ?? false) {
    match legacy.remove() {
      Ok(_) => { removed = removed.push(legacy) }
      Err(failure) => { warn(site, f"Warning: keeping {legacy}: {failure.message}") }
    }
  }
  claims = claims.push(owned("D", payload(found.bindir)))
  claims = claims.push(write_state(site, activation.state, found.record)?)
  ok(site, install_message)
  Ok(Effect(claims: claims, removed: removed, changed: true))
}

proc retire_flat_git(site: Site, home: Path) -> Result[Unit, Error] {
  for name in FLAT_GIT_HELPERS {
    let launcher = fp"{site.dest}/{name}"
    if link_text(launcher) == fp"{home}/current/{name}".display() and (launcher.is_symlink() ?? false) {
      launcher.remove()?
    }
  }
  let templates = fp"{site.dest.parent()}/share/git-core/templates"
  let exclude = fp"{templates}/info/exclude"
  if followed_file(exclude) and !(exclude.is_symlink() ?? false) {
    var text = exclude.read_text()?
    while text.ends_with("\n") { text = text[0..text.count_chars() - 1] }
    if text == FLAT_GIT_EXCLUDE_TEMPLATE {
      exclude.remove()?
      for directory in [fp"{templates}/info", templates, templates.parent()] {
        match directory.remove_dir() {
          Ok(_) => {}
          Err(_) => { break }
        }
      }
    }
  }
  Ok()
}

## Install one locked tool; the caller merges the effect's claims under the writer lease when it changed.
export proc install(site: Site, tool: Str, fetch: tool_install.Fetch) -> Result[Effect, Error] {
  let found = activation(site, tool)?
  let selected = if let value = found { value } else { return Err(skip(site, tool, "not a locked tool")) }
  let effect = install_selected(site, tool, selected, fetch)?
  let digest = pinned_digest(site, selected.lock_tool) ?? ""
  return Ok(effect) when effect.claims.len() == 0 or digest == ""
  let discarded = retain(fp"{site.cache}/{selected.lock_tool}", "^[0-9a-f]{64}$", [digest], 1) ?? []
  Ok(Effect(claims: effect.claims, removed: effect.removed + discarded, changed: effect.changed or discarded.len() > 0))
}

proc install_selected(site: Site, tool: Str, selected: Activation, fetch: tool_install.Fetch) -> Result[Effect, Error] {
  match tool {
    "mold" => install_mold(site, selected, fetch)
    "python3" => install_python3(site, selected, fetch)
    "git" => {
      let effect = install_bundle(site, selected, fetch, "git is current", f"Installed {site.dest}/git")?
      retire_flat_git(site, selected.home ?? p"/")?
      Ok(effect)
    }
    "gluon" => install_bundle(site, selected, fetch, "gluon is current", "Installed meson, ninja, and gluon-build")
    else => install_command(site, selected, fetch)
  }
}
