##! Process, file, service and managed-file helpers for the Alpine provisioner.

use sync_net
use tuning

## A failure the provisioner reports as an error.
export error ProvisionError = Runtime | Missing | Refusal

## The configured login account.
export type Account = {name: Str, uid: Int, gid: Int, home: Path}

## Everything a task needs to know about the host it provisions; root prefixes every system path and the owner is the identity managed files are chowned to. SKIPPED names the optional steps this run declines.
export type Context = {mode: Str, user: Account, arch: Str, cpu: tuning.Cpu, authkey: Str, root: Str, usr: Str, here: Str, owner_uid: Int, owner_gid: Int, pause: Duration, skipped: List[Str]}

## One observation of a task: whether it holds, why not, and whether the cause is a conflict that needs the operator.
export type Probe = {current: Bool, detail: Str, conflict: Bool}

## A finished child process.
export type Ran = {code: Int, stdout: Str, stderr: Str}

## A root-owned file whose content comes from a source file in this checkout, or from rendered text when the source is empty.
export type Managed = {path: Path, mode: Int, source: Str, rendered: Str}

## The repository the provisioner expects the usr checkout to come from.
export const USR_URL = "https://github.com/joshuarli/usr"
## The install modes.
export const MODES = ["server", "desktop", "control-plane"]
const NO_ENV: Map[Str] = {}
const REV = rx"^[0-9a-f]{40}$"

## A probe that holds when current.
export pure verdict(current: Bool, detail: Str) -> Probe {
  Probe(current: current, detail: detail, conflict: false)
}

## A probe that is not current and cannot be resolved by changing anything.
export pure clash(detail: Str) -> Probe {
  Probe(current: false, detail: detail, conflict: true)
}

## The Python-style name of a failure, as shown in a failed check.
export pure label(failure: Error) -> Str {
  if failure is ProvisionError.Runtime { "RuntimeError" } else if failure is ProvisionError.Missing { "FileNotFoundError" } else { "Error" }
}

## A failed check naming the failure kind and message.
export pure failed_check(failure: Error) -> Probe {
  verdict(false, f"{label(failure)}: {failure.message}")
}

## A RuntimeError result.
export pure runtime(message: Str) -> Result[Unit, Error] {
  Err(ProvisionError.Runtime(message))
}

## A system path below the context root.
export pure at(c: Context, location: Str) -> Path {
  Path(c.root + location)
}

## The mode as octal digits.
export pure octal(value: Int) -> Str {
  if value == 0 { return "0" }
  var digits = ""
  var rest = value
  while rest > 0 {
    digits = f"{rest % 8}" + digits
    rest = rest / 8
  }
  digits
}

pure absent(failure: Error) -> Bool {
  failure is NotFound or "(os error 20)" in failure.message
}

## The kind of what lives at a path ("missing" when nothing does), following a final symlink only when asked.
export proc kind_at(location: Path, follow: Bool) -> Result[Str, Error] {
  match fs.stat(location, follow_symlinks: follow) {
    Ok(found) => Ok(found.kind)
    Err(failure) => if absent(failure) { Ok("missing") } else { Err(failure) }
  }
}

## Whether anything, including a dangling symlink, lives at a path.
export proc present(location: Path) -> Result[Bool, Error] {
  Ok(kind_at(location, false)? != "missing")
}

## Whether a path is a regular file after following symlinks.
export proc is_file(location: Path) -> Result[Bool, Error] {
  Ok(kind_at(location, true)? == "file")
}

## Whether a path is a regular file and not a symlink.
export proc is_plain_file(location: Path) -> Result[Bool, Error] {
  Ok(kind_at(location, false)? == "file")
}

## Whether a path is a directory after following symlinks.
export proc is_dir(location: Path) -> Result[Bool, Error] {
  Ok(kind_at(location, true)? == "dir")
}

## A file's text, or null when it or a parent directory is missing.
export proc read_text(location: Path) -> Result[Str?, Error] {
  if kind_at(location, true)? == "missing" { return Ok(null) }
  Ok(location.read_text()?)
}

## A file's text, empty when it is missing.
export proc text_or_empty(location: Path) -> Result[Str, Error] {
  Ok(read_text(location)? ?? "")
}

## The uid, gid and permission bits of a file after following symlinks.
export type Owned = {uid: Int, gid: Int, mode: Int}

## The owner and permission bits of a file.
export proc owned_by(location: Path) -> Result[Owned, Error] {
  let found = fs.stat(location, follow_symlinks: true)?
  Ok(Owned(uid: found.uid, gid: found.gid, mode: found.mode % 4096))
}

## Whether a path is owned by the managed-file owner with exactly this mode.
export proc root_owned(c: Context, location: Path, mode: Int) -> Result[Bool, Error] {
  let found = owned_by(location)?
  Ok(found.uid == c.owner_uid and found.gid == c.owner_gid and found.mode == mode)
}

## Make a path owned by the managed-file owner.
export proc chown_root(c: Context, location: Path) -> Result[Unit, Error] {
  fs.set_owner(location, c.owner_uid, c.owner_gid)?
  Ok()
}

## Replace a file atomically with the content, owned by the managed-file owner and holding mode.
export proc write_atomic(c: Context, dest: Path, content: Bytes, mode: Int) -> Result[Unit, Error] {
  dest.parent().mkdir(parents: true)?
  let staged = fs.temp_sibling(dest)?
  errdefer { let _ = staged.remove() }
  staged.write(content, 0o600)?
  chown_root(c, staged)?
  staged.chmod(mode)?
  fs.fsync(staged)?
  staged.rename(to: dest, overwrite: true)?
  fs.fsync(dest.parent())?
  Ok()
}

## Run a program with the secret variables removed, in the provisioner directory, with no standard input.
export proc launch(c: Context, argv: List[Str], overlay: Map[Str]) -> Result[Ran, Error] {
  if !("/" in argv[0]) and process.which(argv[0]) is Err(_) {
    return Err(ProvisionError.Missing(f"[Errno 2] No such file or directory: '{argv[0]}'"))
  }
  let out = cd (Path(c.here)) { env (overlay) { run.capture --text env -u TS_AUTHKEY @argv < /dev/null }? }?
  Ok(Ran(code: out.status.shell_code()?, stdout: out.stdout, stderr: out.stderr))
}

## Run a program and return its status and output whatever the exit code.
export proc capture(c: Context, argv: List[Str]) -> Result[Ran, Error] {
  launch(c, argv, NO_ENV)
}

pure tail_of(out: Ran) -> Str {
  let lines = (out.stderr + out.stdout).trim().lines()
  let tail = if lines.len() > 12 { lines[lines.len() - 12..] } else { lines }
  if tail.is_empty() { "" } else { ": " + tail.join(" | ") }
}

## Run a program with extra environment and fail unless it exits zero.
export proc checked_with(c: Context, argv: List[Str], overlay: Map[Str]) -> Result[Ran, Error] {
  let out = launch(c, argv, overlay)?
  if out.code != 0 { return Err(ProvisionError.Runtime(f"{argv[0]} exited {out.code}" + tail_of(out))) }
  Ok(out)
}

## Run a program and fail unless it exits zero.
export proc checked(c: Context, argv: List[Str]) -> Result[Ran, Error] {
  checked_with(c, argv, NO_ENV)
}

## Whether a program exits zero.
export proc succeeds(c: Context, argv: List[Str]) -> Result[Bool, Error] {
  Ok(capture(c, argv)?.code == 0)
}

## Run a program with the terminal attached; whether it exits zero.
export proc interactive(c: Context, argv: List[Str]) -> Result[Bool, Error] {
  if !("/" in argv[0]) and process.which(argv[0]) is Err(_) {
    return Err(ProvisionError.Missing(f"[Errno 2] No such file or directory: '{argv[0]}'"))
  }
  let wrapped = ["env", "-u", "TS_AUTHKEY"] + argv
  let status = process.run(process.command_argv("env", wrapped, cwd: Path(c.here)))?
  Ok(status.shell_code()? == 0)
}

pure user_argv(c: Context, script: Str) -> List[Str] {
  ["su", "-s", "/bin/sh", c.user.name, "-c", f"cd ~ && {script}"]
}

## Run a shell script as the configured user and fail unless it exits zero.
export proc as_user(c: Context, script: Str) -> Result[Ran, Error] {
  checked(c, user_argv(c, script))
}

## Run a shell script as the configured user and return its status and output.
export proc as_user_capture(c: Context, script: Str) -> Result[Ran, Error] {
  capture(c, user_argv(c, script))
}

## Whether a shell script run as the configured user exits zero.
export proc user_ok(c: Context, script: Str) -> Result[Bool, Error] {
  Ok(as_user_capture(c, script)?.code == 0)
}

## Whether a service is in a runlevel.
export proc in_runlevel(c: Context, service: Str, level: Str) -> Result[Bool, Error] {
  let shown = capture(c, ["rc-update", "show", level])?.stdout
  Ok([line for line in shown.lines() if (line.fields().get(0) ?? "") == service].len() > 0)
}

## Whether a service is enabled in any runlevel.
export proc in_any_runlevel(c: Context, service: Str) -> Result[Bool, Error] {
  let shown = capture(c, ["rc-update", "show"])?.stdout
  Ok([line for line in shown.lines() if (line.fields().get(0) ?? "") == service].len() > 0)
}

## Whether a service is running.
export proc service_started(c: Context, service: Str) -> Result[Bool, Error] {
  succeeds(c, ["rc-service", service, "status"])
}

## Enable a service in a runlevel and optionally start it, after the services it needs. OpenRC starts those itself, but not
## during a boot: until every service of the runlevel is up, which is when a resumed setup runs, it takes them for started.
export proc ensure_service(c: Context, service: Str, level: Str, start: Bool) -> Result[Unit, Error] {
  if !in_runlevel(c, service, level)? { let _ = checked(c, ["rc-update", "add", service, level])? }
  if start and !service_started(c, service)? {
    for wanted in checked(c, ["rc-service", service, "ineed"])?.stdout.fields() + [service] {
      let _ = checked(c, ["rc-service", "--ifstopped", wanted, "start"])?
    }
  }
  Ok()
}

## Whether a service is enabled in a runlevel and, when wanted, started.
export proc service_probe(c: Context, service: Str, level: Str, start: Bool) -> Result[Probe, Error] {
  if !in_runlevel(c, service, level)? { return Ok(verdict(false, f"{service} is not in the {level} runlevel")) }
  if start and !service_started(c, service)? { return Ok(verdict(false, f"{service} is stopped")) }
  Ok(verdict(true, f"{service} enabled" + (if start { " and started" } else { "" })))
}

## Whether the user belongs to a group, as a listed member or through the primary group.
export proc member(c: Context, named: Str) -> Result[Bool, Error] {
  for line in text_or_empty(at(c, "/etc/group"))?.lines() {
    let fields = line.split(":")
    if fields.len() >= 4 and fields[0] == named {
      return Ok(c.user.name in fields[3].split(",") or fields[2] == f"{c.user.gid}")
    }
  }
  Ok(false)
}

## The non-comment lines of a package or tool list beside the provisioner; empty when the list is missing.
export proc list_file(c: Context, name: Str) -> Result[List[Str], Error] {
  let location = fp"{c.here}/{name}"
  if !is_file(location)? { return Ok([]) }
  var found: List[Str] = []
  for raw in location.read_text()?.lines() {
    let line = raw.split("#")[0].trim()
    if line != "" { found += [line] }
  }
  Ok(found)
}

## The package specs a mode installs on this architecture.
export proc packages(c: Context) -> Result[List[Str], Error] {
  if c.mode == "control-plane" { return list_file(c, "packages-control-plane.txt") }
  let portable = if sync_net.portable()? { list_file(c, "packages-portable.txt")? } else { [] }
  Ok(list_file(c, "packages.txt")? + list_file(c, f"packages-{c.arch}.txt")? + portable)
}

proc committed(c: Context, source: Path, actual: Bytes) -> Result[Bool, Error] {
  let git = ["git", "-c", f"safe.directory={c.usr}", "-C", c.usr]
  let relative = source.relative_to(Path(c.usr)).display()
  let log = capture(c, git + ["log", "--follow", "--format=%H", "--name-only", "--", relative])?.stdout
  var rev = ""
  var pairs: List[Str] = []
  for line in log.lines() {
    if REV.matches(line) {
      rev = line
    } else if line.trim() != "" and rev != "" {
      pairs += [f"{rev}:{line.trim()}"]
    }
  }
  for spec in pairs {
    let shown = run.capture --bytes @git show $spec
    if shown.status.shell_code()? == 0 and shown.stdout == actual { return Ok(true) }
  }
  Ok(false)
}

## The bytes a managed file should hold.
export proc content_of(managed: Managed) -> Result[Bytes, Error] {
  if managed.source != "" { return Ok(Path(managed.source).read_bytes()?) }
  Ok(bytes.from_text(managed.rendered))
}

## What a managed file's current state asks of the provisioner.
export proc managed_probe(c: Context, managed: Managed) -> Result[Probe, Error] {
  let location = managed.path
  if !present(location)? { return Ok(verdict(false, f"{location} is missing")) }
  if !is_plain_file(location)? { return Ok(clash(f"{location} exists and is not a regular file; move it aside")) }
  let actual = location.read_bytes()?
  if actual == content_of(managed)? {
    if !root_owned(c, location, managed.mode)? {
      return Ok(verdict(false, f"{location} needs root ownership and mode {octal(managed.mode)}"))
    }
    return Ok(verdict(true, location.display()))
  }
  let relative = if managed.source != "" { Path(managed.source).relative_to(Path(c.usr)).display() } else { "" }
  if managed.source != "" and committed(c, Path(managed.source), actual)? {
    return Ok(verdict(false, f"{location} is an older version of {relative}"))
  }
  let hint = if managed.source != "" { f"merge it into {relative}" } else { "remove it" }
  Ok(clash(f"{location} exists and was not installed by home; move it aside or {hint}"))
}

## Install a managed file with its content and ownership.
export proc managed_apply(c: Context, managed: Managed) -> Result[Unit, Error] {
  write_atomic(c, managed.path, content_of(managed)?, managed.mode)
}

## The probes in order, stopping at the first one that is not current or conflicts; the details of current ones are joined.
export pure combined(results: List[Probe]) -> Probe {
  var details: List[Str] = []
  for result in results {
    if result.conflict or !result.current { return result }
    if result.detail != "" { details += [result.detail] }
  }
  verdict(true, details.join("; "))
}
