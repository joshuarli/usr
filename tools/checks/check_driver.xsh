##! The `sync check` driver: plans checks from changed paths, runs the suite and the planned checks concurrently, and renders and verifies the checks table in docs/development.md.
##!
##! Functions take the repository root they work in. The registry lives in `check_registry`.

use check_registry as reg

## The failures the driver reports: a command line it does not accept, a docs file it cannot update, and a host it cannot plan on.
export error CheckError = Usage | Docs | Setup

const DOC = "docs/development.md"
const BEGIN = "<!-- checks:begin -->"
const END = "<!-- checks:end -->"
const TAIL = 4000
const SUITE_USAGE = "usage: sync check [--plan|--changed|--full] [--json] [--base REV]... [--shard K/N]"
const DOCS_USAGE = "usage: sync check docs [--check]"
const BUILDLIB_TYPES = ".work/buildlib"
const RUNTIME_PROBE = "tools/sync/test_runtime_driver.xsh"
const NS_PER_MS = 1000000

## A path that differs from the base, and whether it is gone from the working tree.
export type Change = {path: Str, deleted: Bool = false}

enum Letter { Renamed, Copied, Deleted, Other }

## Facts about the machine: its operating system, which of the commands the checks need are on PATH, and the two probes that cost enough to run only when a check needs them.
export type Host = {platform: reg.Platform, commands: List[Str], xsh_unavailable: proc() -> Str, has_actions_lock: proc() -> Bool}

type Reason = {path: Str, pattern: Str}
type Hit = {change: Change, pattern: Str}

## A check selected for the changed paths: the command, why it was selected and, when it cannot run here, why not.
export type Planned = {check: reg.Check, argv: List[Str], reasons: List[Reason], skip: Str?}

## The planned checks, the changed paths no check covers, and the paths whose staged and working-tree content differ.
export type Plan = {checks: List[Planned], unmapped: List[Str], index_differs: List[Str] = []}

## Reads the first line of a changed file, relative to the working directory, to tell a shell script from another file.
export type FirstLine = proc(location: Str) -> Str

## Where the driver writes: whole lines for standard output and for standard error.
export type Sink = {out: proc(text: Str) -> Result[Unit, Error], err: proc(text: Str) -> Result[Unit, Error]}

type Known = {xsh: Str?, lock: Bool?}
type Verdict = {skip: Str?, known: Known}
type Globs = Map[Regex]

pure exit_code(status: Status) -> Result[Int, Error] {
  if status.signaled() { Ok(0 - status.signal_number()?) } else { Ok(status.exit_code()?) }
}

pure platform_name(platform: reg.Platform) -> Str {
  if platform == .Darwin { "darwin" } else if platform == .Linux { "linux" } else { "any" }
}

pure chomped(text: Str) -> Str {
  if text.ends_with("\n") { text[0..text.byte_len() - 1] } else { text }
}

## Writes text, a whole line or lines, to standard output.
export proc to_stdout(text: Str) -> Result[Unit, Error] {
  print (chomped(text))
  Ok()
}

## Writes text, a whole line or lines, to standard error.
export proc to_stderr(text: Str) -> Result[Unit, Error] {
  eprint (chomped(text))
  Ok()
}

## The sink that writes to the process's standard output and standard error.
export pure terminal() -> Sink {
  Sink(out: to_stdout, err: to_stderr)
}

pure hundredths(ms: Int) -> Str {
  let rounded = (ms + 5) / 10
  f"{rounded / 100}.{rounded % 100:02}"
}

pure whole_seconds(ms: Int) -> Str {
  f"{(ms + 500) / 1000}"
}

pure has_glob(pattern: Str) -> Bool {
  "*" in pattern or "?" in pattern or "[" in pattern
}

pure escaped(letter: Str) -> Str {
  if letter in ".+()|^$&{}~#-\\" { "\\" + letter } else { letter }
}

pure class_end(pattern: Str, start: Int) -> Int {
  let size = pattern.byte_len()
  var at = start + 1
  at += 1 when at < size and pattern[at..at + 1] == "!"
  at += 1 when at < size and pattern[at..at + 1] == "]"
  while at < size and pattern[at..at + 1] != "]" { at += 1 }
  at
}

pure glob_source(pattern: Str) -> Str {
  let size = pattern.byte_len()
  var out = "(?s)^"
  var at = 0
  while at < size {
    let letter = pattern[at..at + 1]
    if letter == "*" {
      out += ".*"
      at += 1
    } else if letter == "?" {
      out += "."
      at += 1
    } else if letter == "[" {
      let close = class_end(pattern, at)
      if close >= size {
        out += "\\["
        at += 1
      } else {
        let inside = pattern[at + 1..close].replace("\\", with: "\\\\")
        out += if inside.starts_with("!") { "[^" + inside[1..inside.byte_len()] + "]" } else if inside.starts_with("^") { "[\\" + inside + "]" } else { "[" + inside + "]" }
        at = close + 1
      }
    } else {
      out += escaped(letter)
      at += 1
    }
  }
  out + "$"
}

proc compile_globs(registry: List[reg.Check]) -> Result[Globs, Error] {
  var found: Globs = {}
  for check in registry {
    for pattern in check.covers {
      found = found.set(pattern, regex.compile(glob_source(pattern))?) when has_glob(pattern) and !(pattern in found)
    }
  }
  Ok(found)
}

pure glob_matches(globs: Globs, pattern: Str, text: Str) -> Bool {
  match globs.get(pattern) {
    Ok(found) => found.matches(text)
    Err(_) => false
  }
}

pure last_segment(location: Str) -> Str {
  let parts = location.split("/")
  parts[parts.len() - 1]
}

## True when path is selected by pattern: a directory prefix ending in a slash, a glob matched against the whole path (or, without a slash, the file name), or an exact path.
export pure matches(globs: Globs, pattern: Str, location: Str) -> Bool {
  if pattern.ends_with("/") { return location.starts_with(pattern) }
  if has_glob(pattern) {
    return glob_matches(globs, pattern, location) or (!("/" in pattern) and glob_matches(globs, pattern, last_segment(location)))
  }
  location == pattern
}

## The command as the docs table and skip messages show it: a placeholder for the file, the scratch directory it needs and the directory it runs in.
export pure render_argv(check: reg.Check, argv: List[Str]) -> Str {
  let text = [if word == "{file}" { "FILE" } else { word } for word in argv].join(separator: " ")
  if check.cwd != "." {
    let scratch = if check.tmpdir { "export TMPDIR=\"$PWD/.work/tmp\"; " } else { "" }
    return f"({scratch}cd {check.cwd} && {text})"
  }
  if check.tmpdir { "TMPDIR=\"$PWD/.work/tmp\" " + text } else { text }
}

proc unmet(check: reg.Check, host: Host, known: Known) -> Result[Verdict, Error] {
  if check.platform != .Everywhere and check.platform != host.platform {
    return Ok(Verdict(skip: f"requires {platform_name(check.platform)}", known: known))
  }
  let missing = [command for command in check.needs if !(command in host.commands)]
  if !missing.is_empty() {
    return Ok(Verdict(skip: f"requires {missing.join(separator: ", ")} on PATH", known: known))
  }
  var current = known
  if check.id == "actions-lock" {
    let present = current.lock ?? host.has_actions_lock()
    current = Known(xsh: current.xsh, lock: present)
    if !present { return Ok(Verdict(skip: "requires gh actions-lock; run sh sync tools gh", known: current)) }
  }
  if check.slow {
    return Ok(Verdict(skip: f"slow; run `{render_argv(check, check.argv)}` before merging", known: current))
  }
  if check.xsh {
    let reason = current.xsh ?? host.xsh_unavailable()
    current = Known(xsh: reason, lock: current.lock)
    if reason != "" { return Ok(Verdict(skip: f"requires the pinned XSH runtime: {reason}", known: current)) }
  }
  Ok(Verdict(skip: null, known: current))
}

## Whether a changed file is a POSIX sh script for the generic shellcheck: a .sh-shaped path or a #!/bin/sh head, except bash, zsh and ksh scripts, which carry their own dialect checks.
export proc sh_dialect_file(location: Str, first_line: FirstLine) -> Bool {
  let head = first_line(location)
  let other_dialect = head.starts_with("#!/usr/bin/env bash") or head.starts_with("#!/bin/bash")
    or head.starts_with("#!/usr/bin/env zsh") or head.starts_with("#!/bin/zsh")
    or head.starts_with("#!/usr/bin/env ksh") or head.starts_with("#!/bin/ksh")
  !other_dialect and (location.ends_with(".sh") or head.starts_with("#!/bin/sh"))
}

proc first_hits(changes: List[Change], check: reg.Check, globs: Globs, first_line: FirstLine) -> List[Hit] {
  var hits: List[Hit] = []
  for change in changes {
    for pattern in check.covers {
      hits = hits.push(Hit(change: change, pattern: pattern)) when matches(globs, pattern, change.path)
    }
  }
  if !check.per_file { return hits }
  [hit for hit in hits if !hit.change.deleted and (!check.sh_shebang or sh_dialect_file(hit.change.path, first_line))]
}

## Selects the checks that cover the changes: each with the command to run, the changed paths and patterns that selected it, and the reason it cannot run on host. A per-file check expands to one command for each changed file. Paths no check covers, apart from the linters, are unmapped.
export proc plan(changes: List[Change], host: Host, first_line: FirstLine, registry: List[reg.Check], index_differs: List[Str] = []) -> Result[Plan, Error] {
  let globs = compile_globs(registry)?
  var planned: List[Planned] = []
  var covered: Map[Bool] = {}
  var known = Known(xsh: null, lock: null)
  for check in registry {
    let hits = first_hits(changes, check, globs, first_line)
    continue when hits.is_empty()
    if !check.lint {
      for hit in hits { covered = covered.set(hit.change.path, true) }
    }
    let verdict = unmet(check, host, known)?
    known = verdict.known
    if check.per_file {
      for hit in hits {
        let argv = [if word == "{file}" { hit.change.path } else { word } for word in check.argv]
        planned = planned.push(Planned(check: check, argv: argv, reasons: [Reason(path: hit.change.path, pattern: hit.pattern)], skip: verdict.skip))
      }
    } else {
      var seen: Map[Bool] = {}
      var reasons: List[Reason] = []
      for hit in hits {
        let key = f"{hit.change.path}\0{hit.pattern}"
        continue when key in seen
        seen = seen.set(key, true)
        reasons = reasons.push(Reason(path: hit.change.path, pattern: hit.pattern))
      }
      planned = planned.push(Planned(check: check, argv: check.argv, reasons: reasons, skip: verdict.skip))
    }
  }
  var listed: Map[Bool] = {}
  for change in changes { listed = listed.set(change.path, true) }
  let unmapped = [name for name in listed.keys() if !(name in covered)]
  Ok(Plan(checks: planned, unmapped: unmapped, index_differs: index_differs))
}

proc git(root: Path, arguments: List[Str]) -> Result[Bytes, Error] {
  let found = cd (root) { run.bytes git -c core.fsmonitor=false @arguments }?
  Ok(found)
}

proc git_text(root: Path, arguments: List[Str]) -> Result[Str, Error] {
  let found = cd (root) { run.text git -c core.fsmonitor=false @arguments }?
  Ok(found)
}

pure letter_of(status: Str) -> Letter {
  let first = status[0..1]
  if first == "R" { .Renamed } else if first == "C" { .Copied } else if first == "D" { .Deleted } else { .Other }
}

## Parses the NUL-separated output of git diff --name-status -z and a NUL-separated list of untracked paths into changes. A rename contributes its old path as deleted and its new path; a copy contributes only the new path.
export pure parse_name_status(listing: Str, untracked: Str) -> List[Change] {
  let fields = listing.split("\0")
  var result: List[Change] = []
  var at = 0
  while at < fields.len() and fields[at] != "" {
    let letter = letter_of(fields[at])
    if letter == .Renamed or letter == .Copied {
      result = result.push(Change(path: fields[at + 1], deleted: true)) when letter == .Renamed
      result = result.push(Change(path: fields[at + 2]))
      at += 3
    } else {
      result = result.push(Change(path: fields[at + 1], deleted: letter == .Deleted))
      at += 2
    }
  }
  for name in untracked.split("\0") {
    result = result.push(Change(path: name)) when name != ""
  }
  result
}

proc named(root: Path, arguments: List[Str]) -> Result[Map[Bool], Error] {
  var found: Map[Bool] = {}
  for change in parse_name_status(git_text(root, arguments)?, "") { found = found.set(change.path, true) }
  Ok(found)
}

## The paths that differ in the index or working tree, untracked, or since the commits listed base names, sorted, with whether each is gone from the working tree. With several bases, a path counts only if it differs from listed one.
export proc changed(root: Path, bases: List[Str]) -> Result[List[Change], Error] {
  var paths: Map[Bool] = {}
  for source in [named(root, ["diff", "--cached", "-M", "--name-status", "-z", "HEAD"])?, named(root, ["diff", "-M", "--name-status", "-z"])?] {
    for name in source.keys() { paths = paths.set(name, true) }
  }
  var shared: Map[Bool] = {}
  var first = true
  for base in bases {
    let committed = named(root, ["diff", "-M", "--name-status", "-z", base, "HEAD"])?
    shared = if first { committed } else { {name: true for name in shared.keys() if name in committed} }
    first = false
  }
  for name in shared.keys() { paths = paths.set(name, true) }
  for change in parse_name_status("", git_text(root, ["ls-files", "--others", "--exclude-standard", "-z"])?) { paths = paths.set(change.path, true) }
  var result: List[Change] = []
  for name in paths.keys() {
    let here = fp"{root}/{name}"
    let present = here.exists()? or (here.is_symlink() ?? false)
    result = result.push(Change(path: name, deleted: !present))
  }
  Ok(result)
}

## The paths whose working-tree content differs from the index, sorted.
export proc index_differs(root: Path) -> Result[List[Str], Error] {
  let listed = git_text(root, ["diff", "--no-renames", "--name-only", "-z"])?
  Ok([name for name in listed.split("\0") if name != ""] |> sort() |> collect())
}

## The first line of a file under the working directory, or "" when it cannot be read.
export proc first_line_of(location: Str) -> Str {
  let found = Path(location)
  let head = match bytes.read_at(found, 0, 256) {
    Ok(data) => data
    Err(_) => found.read_bytes() ?? bytes.from_text("")
  }
  let lines = head.lines()
  if lines.is_empty() { "" } else { lines[0].utf8() ?? "" }
}

proc runtime_triple() -> Result[Str, Error] {
  let machine = system.uname()?
  let host = f"{machine.sysname} {machine.machine}"
  if host == "Darwin arm64" { return Ok("aarch64-apple-darwin") }
  if host == "Linux x86_64" { return Ok("x86_64-unknown-linux-musl") }
  if host == "Linux aarch64" or host == "Linux arm64" { return Ok("aarch64-unknown-linux-musl") }
  Err(CheckError.Setup(f"no pinned XSH runtime for {host}"))
}

# Path.executable does not follow symlinks (laputa-systems/xsh#236), and an override such as /bin/sh is often one.
proc runnable(program: Path) -> Bool {
  match program.resolve() {
    Ok(target) => target.executable() ?? false
    Err(_) => false
  }
}

proc obtain_runtime() -> Result[Unit, Error] {
  let program = env.get("SYNC_LINKS_XSH") ?? ""
  let modules = env.get("SYNC_LINKS_XSH_BUILDLIB") ?? ""
  if program != "" or modules != "" {
    let usable = program.starts_with("/") and modules.starts_with("/") and runnable(Path(program)) and (fp"{modules}/install.xsh".is_file() ?? false)
    return Ok() when usable
    return Err(CheckError.Setup("set SYNC_LINKS_XSH to an absolute xsh executable and SYNC_LINKS_XSH_BUILDLIB to a buildlib XSH module directory, or neither"))
  }
  let triple = runtime_triple()?
  let here = Path(".").resolve()?
  let bootstrap = fp"{here}/bootstrap"
  let ran = env ({XSH_PREPARED_CACHE: "off"}) {
    run.capture --text --timeout=600s sh $bootstrap/xsh-library-run $triple $bootstrap/xsh-runtime.lock $bootstrap/xsh-library.lock $here/$RUNTIME_PROBE
  }?
  let lines = ran.stdout.lines()
  if !ran.status.ok or lines.len() != 2 {
    let notes = ran.stderr.trim().lines()
    let last = if notes.is_empty() { "exit failed" } else { notes[notes.len() - 1] }
    return Err(CheckError.Setup(f"cannot obtain the pinned XSH runtime: {last}"))
  }
  Ok()
}

## Why the pinned XSH runtime and its buildlib modules cannot be obtained, or "" when they can.
export proc xsh_unavailable() -> Str {
  match obtain_runtime() {
    Ok(_) => ""
    Err(failure) => failure.message
  }
}

## True when gh has the actions-lock extension.
export proc actions_lock_available() -> Bool {
  let probe = process.command_argv("gh", ["gh", "actions-lock", "--version"], stdin: p"/dev/null", stdout: p"/dev/null", stderr: p"/dev/null", timeout: 5s)
  match process.run(probe) {
    Ok(status) => status.ok
    Err(_) => false
  }
}

## What this machine offers the checks in registry: its operating system and which of the commands they need are on PATH.
export proc host_facts(registry: List[reg.Check]) -> Result[Host, Error] {
  let machine = system.uname()?
  let platform: reg.Platform = if machine.sysname == "Darwin" { .Darwin } else if machine.sysname == "Linux" { .Linux } else { .Everywhere }
  var wanted: Map[Bool] = {}
  for check in registry { for command in check.needs { wanted = wanted.set(command, true) } }
  let present = [command for command in wanted.keys() if process.which(command) is Ok(_)]
  Ok(Host(platform: platform, commands: present, xsh_unavailable: xsh_unavailable, has_actions_lock: actions_lock_available))
}

## The result of one check command: when it ran, how it ended and the end of its output.
export type Ran = {id: Str, argv: List[Str], cwd: Str, head: Str, tree_fingerprint: Str, started_at: Str, finished_at: Str, exit_code: Int, output_tail: Str}

type Slot = {position: Int, check: reg.Check, argv: List[Str], handle: ProcessHandle, output: Path, started: Int, head: Str, tree: Str, wall: Int}
type Outcome = {id: Str, code: Int, ms: Int}

pure readable(data: Bytes) -> Str {
  match data.utf8() {
    Ok(text) => text
    Err(_) => data.strings(min_len: 1).join(separator: "\n") + "\n"
  }
}

pure tail_text(data: Bytes) -> Str {
  let size = data.len()
  var offset = if size > TAIL { size - TAIL } else { 0 }
  for _ in range(4) {
    match data.slice(offset).utf8() {
      Ok(text) => return text
      Err(_) => offset += 1
    }
  }
  readable(data.slice(size - TAIL))
}

proc framed(data: Bytes) -> Result[Bytes, Error] {
  Ok(bytes.concat([bytes.pack_be(data.len(), 8)?, data]))
}

## A digest of the checkout's state: HEAD, the status, the staged and unstaged diffs, and the path and content of listed untracked file that is not ignored. It changes when a check could see different files, even when the index and working tree are restored to the same bytes in a different split.
export proc fingerprint(root: Path) -> Result[Str, Error] {
  var parts: List[Bytes] = []
  for arguments in [["rev-parse", "HEAD"], ["status", "--porcelain=v1", "-z"], ["diff", "HEAD", "--binary"], ["diff", "--cached", "--binary"]] {
    parts = parts.push(framed(git(root, arguments)?)?)
  }
  let listing = git_text(root, ["ls-files", "--others", "--exclude-standard", "-z"])?
  let names = [name for name in listing.split("\0") if name != ""] |> sort() |> collect()
  for name in names {
    let here = fp"{root}/{name}"
    parts = parts.push(framed(bytes.from_text(name))?)
    if here.is_symlink()? {
      parts = parts.push(framed(bytes.from_text(f"link {here.readlink()?.display()}"))?)
    } else if here.is_file()? {
      parts = parts.push(framed(bytes.from_text(f"file {hash.sha256(here)?.hex()}"))?)
    } else {
      parts = parts.push(framed(bytes.from_text("other"))?)
    }
  }
  Ok(bytes.concat(parts).sha256().hex())
}

proc scratch_directory(root: Path, check: reg.Check) -> Result[Map[Bytes], Error] {
  var overlay: Map[Bytes] = {}
  if check.tmpdir {
    let configured = env.get("TMPDIR") ?? ""
    let wanted = if configured == "" { fp"{root}/.work/tmp" } else { Path(configured) }
    wanted.mkdir(parents: true)?
    overlay = overlay.set("TMPDIR", bytes.from_text(wanted.resolve()?.display()))
  }
  Ok(overlay)
}

proc start(root: Path, check: reg.Check, argv: List[Str], output: Path) -> Result[ProcessHandle, Error] {
  output.write("")?
  # Checks are shell pipelines written for the default SIGPIPE action: an ignored SIGPIPE, which
  # children inherit, makes `tr` or `yes` report "Broken pipe" instead of exiting quietly.
  process.set_signal_action("PIPE", "default")?
  let overlay = scratch_directory(root, check)?
  let command = process.command_argv(argv[0], argv, cwd: fp"{root}/{check.cwd}", env: overlay, stdin: p"/dev/null", stdout: output, stderr: output,
                                     stdout_append: true, stderr_append: true, same_group: true)
  let child = spawn command?
  Ok(child)
}

pure without(running: List[Slot], index: Int) -> List[Slot] {
  [running[at] for at in range(running.len()) if at != index]
}

proc stopped(running: List[Slot]) -> Unit {
  for slot in running { let _ = slot.handle.cancel() }
}

proc iso(ms: Int) -> Str {
  time.format(ms * NS_PER_MS, "%Y-%m-%dT%H:%M:%SZ", utc: true) ?? "1970-01-01T00:00:00Z"
}

proc finish(slot: Slot, status: Status) -> Result[Ran, Error] {
  let data = slot.output.read_bytes()?
  Ok(Ran(id: slot.check.id, argv: slot.argv, cwd: slot.check.cwd, head: slot.head, tree_fingerprint: slot.tree, started_at: iso(slot.wall),
         finished_at: iso(time.now()), exit_code: exit_code(status)?, output_tail: tail_text(data)))
}

## Runs one check command to the end with the check's scratch directory and working directory, and records HEAD, the tree fingerprint before it started, when it ran, its exit code and the end of its merged output. A command that cannot start exits 127.
export proc execute(root: Path, check: reg.Check, argv: List[Str]) -> Result[Ran, Error] {
  let head = git_text(root, ["rev-parse", "HEAD"])?.trim()
  let tree = fingerprint(root)?
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let output = fp"{scratch.host_path()?}/output"
  let wall = time.now()
  match start(root, check, argv, output) {
    Ok(handle) => {
      let done = process.wait_any([handle])?
      finish(Slot(position: 0, check: check, argv: argv, handle: handle, output: output, started: 0, head: head, tree: tree, wall: wall), done.status)
    }
    Err(failure) => Ok(Ran(id: check.id, argv: argv, cwd: check.cwd, head: head, tree_fingerprint: tree, started_at: iso(wall), finished_at: iso(time.now()),
                           exit_code: 127, output_tail: failure.message))
  }
}

## The number of checks to run at once: raw, the value of SYNC_CHECK_JOBS, when it is set, otherwise one per CPU.
export proc suite_jobs(raw: Str, cpus: Int) -> Result[Int, Error] {
  return Ok(if cpus > 1 { cpus } else { 1 }) when raw == ""
  let digits = regex.compile("^[0-9]+$")?
  let parsed = if digits.matches(raw) { raw.parse_int() ?? 0 } else { 0 }
  return Err(CheckError.Usage(f"SYNC_CHECK_JOBS must be a positive integer: {raw}")) when parsed < 1
  Ok(parsed)
}

## The checks by identifier, or an error naming the first of ids that is not registered.
export proc by_id(registry: List[reg.Check], ids: List[Str]) -> Result[List[reg.Check], Error] {
  var known: Map[reg.Check] = {}
  for check in registry { known = known.set(check.id, check) }
  var found: List[reg.Check] = []
  for id in ids {
    match known.get(id) {
      Ok(check) => found = found.push(check)
      Err(_) => return Err(CheckError.Setup(f"no check is registered as {id}"))
    }
  }
  Ok(found)
}

## Runs the checks to the end, up to jobs at a time, even after one fails. A check that needs the pinned XSH runtime, gh actions-lock or a command that is not on PATH is skipped when host cannot provide it. Each check's merged output is printed under an == ID heading when that check finishes, so concurrent checks do not interleave; a summary of exit codes and durations follows in the order of selected. Returns 1 when any check failed.
export proc run_suite(root: Path, selected: List[reg.Check], host: Host, jobs: Int, sink: Sink) -> Result[Int, Error] {
  var runnable: List[reg.Check] = []
  var known = Known(xsh: null, lock: null)
  for check in selected {
    if check.xsh or check.id == "actions-lock" or !check.needs.is_empty() {
      let verdict = unmet(check, host, known)?
      known = verdict.known
      if verdict.skip != null {
        sink.out(f"skipped {check.id}: {verdict.skip ?? ""}\n")?
        continue
      }
    }
    runnable = runnable.push(check)
  }
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let work = scratch.host_path()?
  var outcomes = [Outcome(id: check.id, code: 0, ms: 0) for check in runnable]
  var running: List[Slot] = []
  defer { stopped(running) }
  var next = 0
  while next < runnable.len() or !running.is_empty() {
    while next < runnable.len() and running.len() < jobs {
      let check = runnable[next]
      let output = fp"{work}/{next}"
      match start(root, check, check.argv, output) {
        Ok(handle) => {
          running = running.push(Slot(position: next, check: check, argv: check.argv, handle: handle, output: output, started: time.monotonic()?, head: "", tree: "", wall: 0))
        }
        Err(failure) => {
          outcomes[next] = Outcome(id: check.id, code: 127, ms: 0)
          sink.out(f"== {check.id}\n{failure.message}\n")?
          sink.err(f"check failed: {check.id}: {render_argv(check, check.argv)}\n")?
        }
      }
      next += 1
    }
    continue when running.is_empty()
    let done = process.wait_any([slot.handle for slot in running])?
    let slot = running[done.index]
    running = without(running, done.index)
    let code = exit_code(done.status)?
    let text = readable(slot.output.read_bytes()?)
    if !text.is_empty() { sink.out(f"== {slot.check.id}\n" + (if text.ends_with("\n") { text } else { text + "\n" }))? }
    if code != 0 { sink.err(f"check failed: {slot.check.id}: {render_argv(slot.check, slot.check.argv)}\n")? }
    outcomes[slot.position] = Outcome(id: slot.check.id, code: code, ms: (time.monotonic()? - slot.started) / NS_PER_MS)
  }
  sink.err("suite summary:\n")?
  for outcome in outcomes { sink.err(f"  {outcome.id}: exit {outcome.code} ({hundredths(outcome.ms)}s)\n")? }
  let failed = [outcome.id for outcome in outcomes if outcome.code != 0]
  if !failed.is_empty() { sink.err(f"suite failed: {failed.join(separator: ", ")}\n")? }
  Ok(if failed.is_empty() { 0 } else { 1 })
}

proc buildlib_wheel() -> Result[Str, Error] {
  let ran = run.capture --text sh bootstrap/buildlib-run -- -P -s -c "import buildlib, sys; sys.stdout.write(buildlib.__file__)"
  if !ran.status.ok { return Err(CheckError.Setup("cannot locate the buildlib wheel: buildlib-run failed")) }
  Ok(ran.stdout.trim())
}

## Unpacks the wheel into .work/buildlib-wheels under root, named by its SHA-256, unless that copy exists, and points root/.work/buildlib at it, because ty cannot read inside a wheel. Returns the unpacked directory.
export proc unpack_wheel(wheel: Path, root: Path) -> Result[Path, Error] {
  let store = fp"{root}/.work/buildlib-wheels"
  let unpacked = fp"{store}/{hash.sha256(wheel)?.hex()}"
  store.mkdir(parents: true)?
  if !(unpacked.is_dir() ?? false) {
    let staging = fp"{store}/.unpack.{process.current_pid()?}"
    let _ = run.capture --text rm -rf $staging
    archive.extract(wheel, staging, .Zip)?
    let placed = staging.rename(to: unpacked)
    let _ = run.capture --text rm -rf $staging
    if placed is Err(_) and !(unpacked.is_dir() ?? false) { return Err(CheckError.Setup(f"cannot place the unpacked wheel at {unpacked.display()}")) }
  }
  let link = fp"{root}/{BUILDLIB_TYPES}"
  if !((link.is_symlink() ?? false) and link.readlink()? == unpacked) {
    let staged = fp"{store}/.link.{process.current_pid()?}"
    staged.remove(missing_ok: true)?
    staged.symlink(to: unpacked)?
    staged.rename(to: link, overwrite: true)?
  }
  Ok(unpacked)
}

## Points ty at the unpacked buildlib wheel, when buildlib runs from a wheel rather than a source directory.
export proc unpack_buildlib(root: Path) -> Result[Unit, Error] {
  let source = Path(buildlib_wheel()?)
  let wheel = source.dirname().dirname()
  if wheel.ext() == "whl" { let _ = unpack_wheel(wheel, root)? }
  Ok()
}

type Finished = {id: Str, argv: List[Str], cwd: Str = ".", skipped: Str? = null, reused: Bool = false, head: Str = "", tree_fingerprint: Str = "", started_at: Str = "", finished_at: Str = "", exit_code: Int = 0, output_tail: Str = ""}

pure record_of(ran: Ran) -> Finished {
  Finished(id: ran.id, argv: ran.argv, cwd: ran.cwd, head: ran.head, tree_fingerprint: ran.tree_fingerprint, started_at: ran.started_at, finished_at: ran.finished_at,
         exit_code: ran.exit_code, output_tail: ran.output_tail)
}

pure progress_of(record: Finished, ms: Int) -> Str {
  if record.skipped != null { return f"{record.id}: skipped" }
  if record.reused { return f"{record.id}: exit 0 (reused)" }
  f"{record.id}: exit {record.exit_code} ({whole_seconds(ms)}s)"
}

proc passed_marker(root: Path, check: reg.Check, argv: List[Str], tree: Str) -> Result[Path, Error] {
  let identity = bytes.from_text(json.encode({id: check.id, argv: argv, cwd: check.cwd, tree: tree})?).sha256().hex()
  let directory = git_text(root, ["rev-parse", "--git-path", "sync-check-passes"])?.trim()
  Ok(if directory.starts_with("/") { fp"{directory}/{identity}" } else { fp"{root}/{directory}/{identity}" })
}

pure shown(record: Finished) -> Any {
  if record.skipped != null {
    return {id: record.id, argv: record.argv, skipped: record.skipped ?? ""}
  }
  if record.reused {
    return {id: record.id, argv: record.argv, cwd: record.cwd, tree_fingerprint: record.tree_fingerprint, exit_code: 0, reused: true}
  }
  {id: record.id, argv: record.argv, cwd: record.cwd, head: record.head, tree_fingerprint: record.tree_fingerprint, started_at: record.started_at,
   finished_at: record.finished_at, exit_code: record.exit_code, output_tail: record.output_tail}
}

proc plan_in(root: Path, bases: List[Str], registry: List[reg.Check]) -> Result[Plan, Error] {
  let host = host_facts(registry)?
  let changes = changed(root, bases)?
  let differing = index_differs(root)?
  let found = cd (root) { plan(changes, host, first_line_of, registry, differing)? }?
  Ok(found)
}

## Plans the checks for the changed paths and runs the runnable ones, up to jobs at a time. A check that passed on this exact tree before is not run again. Progress goes to the error sink as each check finishes; the results, in plan order, go to the output sink as text or, with as_json, one JSON document. Returns 1 when any check failed.
export proc run_changed(root: Path, bases: List[Str], as_json: Bool, registry: List[reg.Check], jobs: Int, sink: Sink) -> Result[Int, Error] {
  let result = plan_in(root, bases, registry)?
  let typed = [item for item in result.checks if (item.check.id == "ty" or item.check.id == "ty-config") and item.skip == null]
  if !typed.is_empty() { unpack_buildlib(root)? }
  let tree = fingerprint(root)?
  let total = result.checks.len()
  let runnable = [item for item in result.checks if item.skip == null].len()
  sink.err(f"checks: running {runnable} of {total} checks with {jobs} workers\n")?
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let work = scratch.host_path()?
  var finished = [Finished(id: item.check.id, argv: item.argv) for item in result.checks]
  var running: List[Slot] = []
  defer { stopped(running) }
  var completed = 0
  var next = 0
  while next < total or !running.is_empty() {
    while next < total and running.len() < jobs {
      let position = next
      next += 1
      let item = result.checks[position]
      if item.skip != null {
        finished[position] = Finished(id: item.check.id, argv: item.argv, skipped: item.skip)
        completed += 1
        sink.err(f"checks: [{completed}/{total}] {progress_of(finished[position], 0)}\n")?
        continue
      }
      let marker = passed_marker(root, item.check, item.argv, tree)?
      if marker.exists()? {
        finished[position] = Finished(id: item.check.id, argv: item.argv, cwd: item.check.cwd, reused: true, tree_fingerprint: tree)
        completed += 1
        sink.err(f"checks: [{completed}/{total}] {progress_of(finished[position], 0)}\n")?
        continue
      }
      let head = git_text(root, ["rev-parse", "HEAD"])?.trim()
      let before = fingerprint(root)?
      let output = fp"{work}/{position}"
      let wall = time.now()
      match start(root, item.check, item.argv, output) {
        Ok(handle) => {
          running = running.push(Slot(position: position, check: item.check, argv: item.argv, handle: handle, output: output, started: time.monotonic()?, head: head, tree: before, wall: wall))
        }
        Err(failure) => {
          finished[position] = Finished(id: item.check.id, argv: item.argv, cwd: item.check.cwd, head: head, tree_fingerprint: before, started_at: iso(wall),
                                      finished_at: iso(time.now()), exit_code: 127, output_tail: failure.message)
          completed += 1
          sink.err(f"checks: [{completed}/{total}] {progress_of(finished[position], 0)}\n")?
        }
      }
    }
    continue when running.is_empty()
    let done = process.wait_any([slot.handle for slot in running])?
    let slot = running[done.index]
    running = without(running, done.index)
    let ran = finish(slot, done.status)?
    if ran.exit_code == 0 and ran.tree_fingerprint == tree {
      let marker = passed_marker(root, slot.check, slot.argv, tree)?
      marker.parent().mkdir(parents: true)?
      marker.touch()?
    }
    finished[slot.position] = record_of(ran)
    completed += 1
    sink.err(f"checks: [{completed}/{total}] {progress_of(finished[slot.position], (time.monotonic()? - slot.started) / NS_PER_MS)}\n")?
  }
  if as_json {
    sink.out(json.encode({results: [shown(record) for record in finished], unmapped: result.unmapped}, pretty: true)? + "\n")?
  } else {
    for record in finished {
      if record.skipped != null {
        sink.out(f"skipped {record.id}: {record.skipped ?? ""}\n")?
      } else {
        sink.out(f"{record.id}: exit {record.exit_code}{if record.reused { " (passed on this tree before)" } else { "" }}\n")?
        if record.exit_code != 0 { sink.out(record.output_tail + "\n")? }
      }
    }
    for name in result.unmapped { sink.out(f"unmapped: {name}\n")? }
  }
  Ok(if [record for record in finished if record.exit_code != 0].is_empty() { 0 } else { 1 })
}

type Why = {id: Str, argv: List[Str], cwd: Str, why: List[Reason], runnable: Bool, skip_reason: Str?}

## The plan as a JSON-ready value: each check with its command, reasons and whether it can run here, the unmapped paths and the paths whose index differs.
export pure plan_json(result: Plan) -> Any {
  {checks: [Why(id: item.check.id, argv: item.argv, cwd: item.check.cwd, why: item.reasons, runnable: item.skip == null, skip_reason: item.skip) for item in result.checks],
   unmapped: result.unmapped, index_differs: result.index_differs}
}

## Prints which checks cover the changed paths, why, and which cannot run here, without running them.
export proc show_plan(root: Path, bases: List[Str], as_json: Bool, registry: List[reg.Check], sink: Sink) -> Result[Int, Error] {
  let result = plan_in(root, bases, registry)?
  if as_json {
    sink.out(json.encode(plan_json(result), pretty: true)? + "\n")?
    return Ok(0)
  }
  for item in result.checks {
    let paths = [reason.path for reason in item.reasons] |> sort() |> collect()
    var unique: List[Str] = []
    for name in paths { unique = unique.push(name) when !(name in unique) }
    let first = unique.len() > 3
    let why = unique[0..if first { 3 } else { unique.len() }].join(separator: ", ") + (if first { f", and {unique.len() - 3} more" } else { "" })
    let state = if item.skip != null { f" (skipped: {item.skip ?? ""})" } else { "" }
    sink.out(f"{item.check.id}: {item.argv.join(separator: " ")}{state}\n  because {why}\n")?
  }
  for name in result.unmapped { sink.out(f"unmapped: {name}\n")? }
  for name in result.index_differs { sink.out(f"index differs from working tree: {name}\n")? }
  Ok(0)
}

pure join_words(items: List[Str]) -> Str {
  if items.len() <= 2 { return items.join(separator: " and ") }
  items[0..items.len() - 1].join(separator: ", ") + ", and " + items[items.len() - 1]
}

pure render_check(check: reg.Check) -> Str {
  var text = f"`{render_argv(check, check.argv)}`"
  if check.platform == .Darwin { text = "on macOS " + text }
  if check.platform == .Linux { text = "on Linux " + text }
  if check.per_file { text += " for each changed match" }
  if check.slow { text += " (slow)" }
  if check.note != "" { text += f" ({check.note})" }
  text
}

## The generated checks table: one row for each area, in the order areas first appear in the registry, listing the checks that cover it.
export pure render_table(registry: List[reg.Check]) -> Str {
  var areas: List[reg.Area] = []
  var cells: List[List[Str]] = []
  for check in registry {
    for area in check.areas {
      var at = -1
      for index in range(areas.len()) { at = index when areas[index] == area }
      if at < 0 {
        areas = areas.push(area)
        cells = cells.push([render_check(check)])
      } else {
        cells[at] = cells[at].push(render_check(check))
      }
    }
  }
  var lines = [BEGIN, "| Changed | Run |", "| --- | --- |"]
  for index in range(areas.len()) {
    let note = if areas[index].note != "" { "; " + areas[index].note } else { "" }
    lines = lines.push(f"| {areas[index].label} | {join_words(cells[index])}{note} |")
  }
  lines.push(END).join(separator: "\n")
}

## text with the region between the table markers replaced by the current table. It needs exactly one of each marker, the end after the beginning.
export proc render_doc(text: Str, registry: List[reg.Check]) -> Result[Str, Error] {
  let start = text.find(BEGIN) ?? -1
  let stop = text.find(END) ?? -1
  if start < 0 or stop < start or text.split(BEGIN).len() != 2 or text.split(END).len() != 2 {
    return Err(CheckError.Docs(f"{DOC} needs exactly one {BEGIN} ... {END} region"))
  }
  Ok(text[0..start] + render_table(registry) + text[stop + END.byte_len()..text.byte_len()])
}

## Rewrites the checks table in docs/development.md under root, or with check_only reports it stale. Returns 1 when it is stale and check_only is set.
export proc docs(root: Path, registry: List[reg.Check], check_only: Bool, sink: Sink) -> Result[Int, Error] {
  let file = fp"{root}/{DOC}"
  let current = file.read_text()?
  let rendered = render_doc(current, registry)?
  return Ok(0) when rendered == current
  if check_only {
    sink.err(f"{DOC} is stale; run sh sync check docs\n")?
    return Ok(1)
  }
  file.write(rendered)?
  Ok(0)
}

type Shard = {index: Int, count: Int}

## Reads a K/N shard, with K from 1 to N.
export proc shard_of(text: Str) -> Result[Shard, Error] {
  let shape = regex.compile("^[1-9][0-9]{0,2}/[1-9][0-9]{0,2}$")?
  return Err(CheckError.Usage(f"--shard must be K/N with K from 1 to N: {text}")) when !shape.matches(text)
  let parts = text.split("/")
  let shard = Shard(index: parts[0].parse_int()?, count: parts[1].parse_int()?)
  return Err(CheckError.Usage(f"--shard must be K/N with K from 1 to N: {text}")) when shard.index > shard.count
  Ok(shard)
}

## The checks of one shard, costliest first. Each check goes to the shard with the least cost so far, so every check is in exactly one shard.
export proc in_shard(checks: List[reg.Check], shard: Shard) -> List[reg.Check] {
  let ordered = checks |> sort-by { |check| 0 - reg.cost(check.id) } |> collect()
  var loads = [0 for _ in range(shard.count)]
  var mine: List[reg.Check] = []
  for check in ordered {
    var least = 0
    for index in range(shard.count) { least = index when loads[index] < loads[least] }
    loads[least] = loads[least] + reg.cost(check.id)
    mine = mine.push(check) when least == shard.index - 1
  }
  mine
}

## The suite and the planned checks that can run on this host, each once. A per-file check is listed once for each file, with that file in its command.
export proc with_suite(suite: List[reg.Check], planned: List[Planned]) -> List[reg.Check] {
  let ids = [check.id for check in suite]
  suite + [{...item.check, argv: item.argv} for item in planned if item.skip == null and !(item.check.id in ids)]
}

enum Mode { Suite, Preview, Changed, Full }

## Runs `sync check` with its command-line words: the suite, a plan, the changed checks, or the docs generator. Returns the exit status.
export proc drive(arguments: List[Str], root: Path, sink: Sink) -> Result[Int, Error] {
  let registry = reg.registry(root)?
  if !arguments.is_empty() and arguments[0] == "docs" {
    let rest = arguments[1..arguments.len()]
    return Err(CheckError.Usage(DOCS_USAGE)) when !rest.is_empty() and rest != ["--check"]
    return docs(root, registry, !rest.is_empty(), sink)
  }
  var mode: Mode = .Suite
  var as_json = false
  var bases: List[Str] = []
  var shard: Shard? = null
  var at = 0
  while at < arguments.len() {
    let word = arguments[at]
    at += 1
    if word == "--plan" and mode == .Suite {
      mode = .Preview
    } else if word == "--changed" and mode == .Suite {
      mode = .Changed
    } else if word == "--full" and mode == .Suite {
      mode = .Full
    } else if word == "--shard" and shard == null and at < arguments.len() {
      shard = shard_of(arguments[at])?
      at += 1
    } else if word == "--json" {
      as_json = true
    } else if word == "--base" and at < arguments.len() {
      bases = bases.push(arguments[at])
      at += 1
    } else {
      return Err(CheckError.Usage(SUITE_USAGE))
    }
  }
  if mode == .Suite or mode == .Full {
    return Err(CheckError.Usage(SUITE_USAGE)) when as_json or (mode == .Suite and !bases.is_empty())
    let jobs = suite_jobs(env.get("SYNC_CHECK_JOBS") ?? "", cpu.count())?
    var selected = by_id(registry, reg.SUITE)?
    if mode == .Full {
      let result = plan_in(root, bases, registry)?
      for item in result.checks {
        sink.out(f"skipped {item.check.id}: {item.skip ?? ""}\n")? when item.skip != null
      }
      for name in result.unmapped { sink.out(f"unmapped: {name}\n")? }
      selected = with_suite(selected, result.checks)
    }
    selected = in_shard(selected, shard ?? Shard(index: 1, count: 1))
    if !([check for check in selected if check.id == "ty" or check.id == "ty-config"].is_empty()) { unpack_buildlib(root)? }
    return run_suite(root, selected, host_facts(registry)?, jobs, sink)
  }
  return Err(CheckError.Usage(SUITE_USAGE)) when shard != null
  if mode == .Preview { return show_plan(root, bases, as_json, registry, sink) }
  let half = cpu.count() / 2
  run_changed(root, bases, as_json, registry, if half > 1 { half } else { 1 }, sink)
}
