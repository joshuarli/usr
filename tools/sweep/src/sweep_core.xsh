##! Discovery and removal of stale project caches, Git garbage collection and package-cache pruning under the home directory.

## Raised when a signal asks the sweep to stop; the message is the signal name.
export error Stop = Interrupted

## A refusal or failure that is reported against one path or step and does not stop the sweep.
export error Sweep = Failed

## What a run needs to know about the user, the clock and the options. The root is the directory
## the scan is limited to; it is the home directory unless the user named another directory.
export type Settings = {home: Path, root: Path, device: Int, uid: Int, now_ms: Int, cutoff_ms: Int, dry_run: Bool, jobs: Int, darwin: Bool}

## A project cache or a staged deletion found by the sweep root scan.
export type Candidate = {path: Path, dev: Int, ino: Int, ctime_ns: Int, mtime_ns: Int, uid: Int, origin: Path?}

## The candidates and Git repository markers a home scan found.
export type Scan = {caches: List[Candidate], markers: List[Path]}

type Cache = {name: Str, stem: Str}
type Out = {code: Int, out: Bytes, err: Str}
type Verdict = {candidate: Candidate?, failed: Bool}
type Repository = {root: Path, common: Path, gitdir: Path}
type Enclosure = {repository: Path?, work_tree: Bool}
type Probe = {dir: Path, found: Enclosure}
type Nesting = {target: Path, subject: Path, tree: Path}
type Span = {start: Int, end: Int}
type Running = {repository: Repository, err: Path}
type Keyed = {key: Str, repository: Repository}
type MergedRef = {oid: Str, upstream_track: Str?}
type BranchPlan = {candidates: List[Str], expected: Map[Str]}
type BranchOutcome = {repository: Repository, eligible: List[Str], deleted: List[Str], reason: Str}

let CACHES = [
  Cache(name: "node_modules", stem: "node_modules"), Cache(name: ".mypy_cache", stem: "mypy_cache"),
  Cache(name: ".pytest_cache", stem: "pytest_cache"), Cache(name: ".ruff_cache", stem: "ruff_cache"),
  Cache(name: ".zig-cache", stem: "zig-cache"), Cache(name: "zig-cache", stem: "legacy-zig-cache"),
  Cache(name: ".parcel-cache", stem: "parcel-cache"), Cache(name: "target", stem: "cargo-target"),
]
let PRIVACY = ["Desktop", "Documents", "Downloads", "Movies", "Music", "Pictures"]
let LOCKFILES = ["package-lock.json", "npm-shrinkwrap.json", "pnpm-lock.yaml", "yarn.lock", "bun.lock", "bun.lockb"]
const HEX_DIGIT = "[0-9a-f]"
let HEX16 = rx"^[0-9a-f]{16}$"
let GO_COMMANDS = ["go", "compile", "link", "cgo", "asm"]
let LSOF_PATHS = ["/usr/sbin/lsof", "/usr/bin/lsof", "/sbin/lsof", "/bin/lsof"]
const HEX_DIGITS = "0123456789abcdef"
let ESCAPED_BYTE = rx"^x[0-9a-f]{2}"
let ESCAPED_CONTROLS: Map[Str] = {n: "\n", t: "\t", r: "\r", b: "\u{8}", f: "\u{c}"}
const GO_README = "This directory holds cached build artifacts from the Go build system."
const OPERATION_FILES = ["MERGE_HEAD", "CHERRY_PICK_HEAD", "REVERT_HEAD", "BISECT_LOG", "REBASE_HEAD",
                         "AUTO_MERGE", "rebase-merge", "rebase-apply", "sequencer"]
const DELETE_BATCH = 1024
const REF_FORMAT = "--format=%(refname)%00%(objectname)%00%(upstream)%00%(upstream:track,nobracket)"
const NEVER = 9223372036854775807
const NANOS = 1000000
let BRANCH_NAME = rx"^[A-Za-z0-9_][A-Za-z0-9._/-]*$"
let OID = rx"^[0-9a-f]{40}$|^[0-9a-f]{64}$"

pure stem_of(name: Str) -> Str? {
  for cache in CACHES {
    return cache.stem when cache.name == name
  }
  null
}

pure name_of(stem: Str) -> Str? {
  for cache in CACHES {
    return cache.name when cache.stem == stem
  }
  null
}

pure staged_stem(name: Str) -> Str? {
  for cache in CACHES {
    let prefix = f".{cache.stem}-sweep-"
    if name.starts_with(prefix) and HEX16.matches(name.byte_slice(prefix.byte_len())) { return cache.stem }
  }
  null
}

pure lesser(left: Int, right: Int) -> Int {
  if left < right { left } else { right }
}

pure same_path(left: Path, right: Path) -> Bool {
  left.normalize().display() == right.normalize().display()
}

pure strictly_inside(base: Path, target: Path) -> Bool {
  target.normalize().starts_with(base.normalize()) and !same_path(base, target)
}

## True when the target is the home directory or a path below it.
export pure inside_home(home: Path, target: Path) -> Bool {
  target.normalize().starts_with(home.normalize())
}

pure scratch_path(home: Path, target: Path) -> Bool {
  ".work" in [part.display() for part in target.relative_to(home).components()]
}

proc lstat_kind(target: Path, follow: Bool) -> Result[Str?, Error] {
  match fs.stat(target, follow_symlinks: follow) {
    Ok(info) => Ok(info.kind)
    Err(is NotFound) => Ok(null)
    Err(failure) => Err(failure)
  }
}

proc is_file(target: Path) -> Bool {
  match lstat_kind(target, true) {
    Ok(kind) => kind == "file"
    Err(_) => false
  }
}

proc is_dir(target: Path) -> Bool {
  match lstat_kind(target, true) {
    Ok(kind) => kind == "dir"
    Err(_) => false
  }
}

proc soft_resolve(target: Path) -> Path {
  match target.resolve() {
    Ok(found) => found
    Err(_) => target.normalize()
  }
}

## Polls for a stop request; returns Err(Stop.Interrupted) once a captured signal is pending.
export proc check_interrupt() -> Result[Unit, Error] {
  match unix.take_signals() {
    Ok(pending) => {
      if pending.len() > 0 { return Err(Stop.Interrupted(pending[0])) }
      Ok()
    }
    Err(_) => Ok()
  }
}

proc terminate(handles: List[ProcessHandle], name: Str) -> Result[Unit, Error] {
  var waiting = handles
  for handle in handles {
    match process.kill_group(handle.pid, name) {
      Ok(_) => {}
      Err(_) => {}
    }
  }
  var deadline = time.now() + 3000
  var killed = false
  while waiting.len() > 0 {
    match process.wait_timeout(waiting, 20ms)? {
      null => {}
      else => { waiting = waiting[1..] }
    }
    if time.now() >= deadline {
      if killed { return Ok() }
      for handle in waiting {
        match process.kill_group(handle.pid, "KILL") {
          Ok(_) => {}
          Err(_) => {}
        }
      }
      killed = true
      deadline = time.now() + 1000
    }
  }
  Ok()
}

proc exec(argv: List[Str], cwd: Path, stdin: Bytes, overlay: Map[Bytes], watch: Bool) -> Result[Out, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let dir = scratch.host_path()?
  let out = fp"{dir}/out"
  let err = fp"{dir}/err"
  let child = spawn process.command_argv(argv[0], argv, cwd: cwd, env: overlay, stdin: stdin, stdout: out, stderr: err)?
  var code: Int? = null
  while code == null {
    let found = process.wait_timeout([child], 50ms)?
    if found != null {
      code = found.status.shell_code()?
      continue
    }
    if watch {
      match check_interrupt() {
        Ok(_) => {}
        Err(failure) => {
          terminate([child], failure.message)?
          return Err(failure)
        }
      }
    }
  }
  let notes = err.read_text() ?? ""
  if watch and notes != "" { io.write_stderr(notes)? }
  Ok(Out(code: code ?? 1, out: out.read_bytes()?, err: notes))
}

proc git_argv(project: Path, args: List[Str]) -> Result[List[Str], Error] {
  var prefix: List[Str] = []
  for entry in env.list()? {
    if entry.name.starts_with("GIT_") { prefix += ["-u", entry.name] }
  }
  let launcher = if prefix.len() > 0 { ["env"] + prefix } else { [] }
  Ok(launcher + ["git", "-c", "core.fsmonitor=false", "-C", project.display()] + args)
}

proc git(project: Path, home: Path, args: List[Str]) -> Result[Out, Error] {
  exec(git_argv(project, args)?, home, bytes.from_text(""), {}, false)
}

proc git_watch(project: Path, home: Path, args: List[Str]) -> Result[Out, Error] {
  exec(git_argv(project, args)?, home, bytes.from_text(""), {}, true)
}

proc untracked(target: Path, home: Path) -> Result[Bool, Error] {
  let tracked = git(target.parent(), home, ["ls-files", "-z", "--", target.name()])?
  Ok(tracked.code == 0 and tracked.out.len() == 0)
}

proc regenerable(target: Path, home: Path) -> Result[Bool, Error] {
  let project = target.parent()
  let name = target.name()
  if name == "node_modules" {
    if !is_file(fp"{project}/package.json") { return Ok(false) }
    let locks = [file for file in LOCKFILES if is_file(fp"{project}/{file}")]
    if locks.len() == 0 { return Ok(false) }
  }
  if name == "zig-cache" and !is_file(fp"{project}/build.zig") { return Ok(false) }
  if name == "target" and !is_file(fp"{project}/Cargo.toml") { return Ok(false) }
  let ignored = git(project, home, ["check-ignore", "-q", "--", f"{name}/"])?
  if ignored.code != 0 { return Ok(false) }
  untracked(target, home)
}

proc receipt_for(target: Path) -> Path {
  fp"{target.parent()}/{target.name()}.pending"
}

proc staged_origin(target: Path, uid: Int, dev: Int, ino: Int, owner: Int) -> Result[Path?, Error] {
  guard let stem = staged_stem(target.name()) else { return Ok(null) }
  if uid != owner { return Ok(null) }
  let receipt = receipt_for(target)
  let marker = match fs.stat(receipt) {
    Ok(info) => info
    Err(_) => { return Ok(null) }
  }
  if marker.kind != "file" or marker.uid != owner { return Ok(null) }
  let text = match receipt.read_text() {
    Ok(found) => found
    Err(_) => { return Ok(null) }
  }
  if text != f"{dev}:{ino}\n" { return Ok(null) }
  guard let origin = name_of(stem) else { return Ok(null) }
  Ok(fp"{target.parent()}/{origin}")
}

## Finds project caches, staged deletions and Git repository markers below the sweep root,
## including the root itself when it is a project cache or a staged deletion.
export proc scan_root(settings: Settings) -> Result[Scan, Error] {
  var names = [".git", "HEAD"]
  var skip = [".*", "/Library"]
  var keep = [".work"]
  for cache in CACHES {
    names += [cache.name, f".{cache.stem}-sweep-{HEX_DIGIT.repeat(16)?}"]
    keep += [f".{cache.stem}-sweep-*"]
  }
  if settings.darwin {
    for name in PRIVACY { skip += [f"/{name}"] }
  }
  let found = match fs.discover(settings.root, names, skip:, keep:) {
    Ok(rows) => rows
    Err(failure) => {
      check_interrupt()?
      return Err(Sweep.Failed(f"could not scan {settings.root}: {failure.message}"))
    }
  }
  var caches: List[Candidate] = []
  var markers: List[Path] = []
  match fs.stat(settings.root) {
    Ok(info) => {
      if info.dev == settings.device and info.kind == "dir" {
        let origin = staged_origin(settings.root, info.uid, info.dev, info.ino, settings.uid)?
        if stem_of(settings.root.name()) != null or origin != null {
          caches += [Candidate(path: settings.root.normalize(), dev: info.dev, ino: info.ino, ctime_ns: info.ctime_ns, mtime_ns: info.mtime_ns, uid: info.uid, origin: origin)]
        }
      }
    }
    Err(is NotFound) => {}
    Err(failure) => { return Err(failure) }
  }
  for row in found {
    if row.error != null { continue }
    let target = row.path.normalize()
    let info = match fs.stat(target) {
      Ok(found_info) => found_info
      Err(is NotFound) => { continue }
      Err(failure) => { return Err(failure) }
    }
    if info.dev != settings.device { continue }
    if target.name() == ".git" or target.name() == "HEAD" {
      markers += [target]
      continue
    }
    if info.kind != "dir" { continue }
    let origin = staged_origin(target, info.uid, info.dev, info.ino, settings.uid)?
    if stem_of(target.name()) != null or origin != null {
      caches += [Candidate(path: target, dev: info.dev, ino: info.ino, ctime_ns: info.ctime_ns, mtime_ns: info.mtime_ns, uid: info.uid, origin: origin)]
    }
  }
  Ok(Scan(caches: caches, markers: markers))
}

proc validate_one(settings: Settings, candidate: Candidate) -> Result[Candidate?, Error] {
  let age_exempt = scratch_path(settings.home, candidate.path)
  let newest = if candidate.mtime_ns > candidate.ctime_ns { candidate.mtime_ns } else { candidate.ctime_ns }
  let cutoff_ns = settings.cutoff_ms * NANOS
  if candidate.origin == null and !age_exempt and newest >= cutoff_ns { return Ok(null) }
  if !regenerable(candidate.origin ?? candidate.path, settings.home)? { return Ok(null) }
  if candidate.origin != null and !untracked(candidate.path, settings.home)? { return Ok(null) }
  let horizon = if candidate.origin != null or age_exempt { NEVER } else { cutoff_ns }
  if fs.stat(candidate.path)?.dev != candidate.dev { return Ok(null) }
  let stale = fs.tree_is_stale(candidate.path, before_ns: horizon, uid: settings.uid, without: [".git"])?
  if stale { Ok(candidate) } else { Ok(null) }
}

proc validate(settings: Settings, candidate: Candidate) -> Verdict {
  match validate_one(settings, candidate) {
    Ok(found) => Verdict(candidate: found, failed: false)
    Err(is NotFound) => Verdict(candidate: null, failed: false)
    Err(failure) => {
      eprint f"Skip {candidate.path}: {failure.message}"
      Verdict(candidate: null, failed: true)
    }
  }
}


proc lsof_command() -> Result[Path, Error] {
  match process.which("lsof") {
    Ok(found) => { return Ok(found) }
    Err(_) => {}
  }
  for candidate in LSOF_PATHS {
    let usable = fs.access(Path(candidate), execute: true) ?? false
    if usable { return Ok(Path(candidate)) }
  }
  Err(Sweep.Failed("lsof unavailable"))
}

# lsof writes a backslash as \\, a few controls as \n and the like, and a byte that the locale cannot show as \xc3.
proc opened_name(shown: Str) -> Result[Str, Error] {
  if "\\" not in shown { return Ok(shown) }
  let pieces = shown.split("\\")
  var parts = [bytes.from_text(pieces[0])]
  var index = 1
  while index < pieces.len() {
    let piece = pieces[index]
    index += 1
    if piece == "" {
      parts += [bytes.from_text("\\" + (if index < pieces.len() { pieces[index] } else { "" }))]
      index += 1
    } else if ESCAPED_BYTE.matches(piece) {
      let high = HEX_DIGITS.find(piece.byte_slice(1, 1)) ?? 0
      let low = HEX_DIGITS.find(piece.byte_slice(2, 1)) ?? 0
      parts += [bytes.from_ints([high * 16 + low])?, bytes.from_text(piece.byte_slice(3))]
    } else if piece.byte_slice(0, 1) in ESCAPED_CONTROLS {
      parts += [bytes.from_text(ESCAPED_CONTROLS[piece.byte_slice(0, 1)] + piece.byte_slice(1))]
    } else {
      parts += [bytes.from_text("\\" + piece)]
    }
  }
  Ok(bytes.concat(parts).decode_lossy())
}

proc active_directories(settings: Settings) -> Result[Map[Bool], Error] {
  let command = lsof_command()?
  let found = exec([command.display(), "-n", "-P", "-a", "-u", f"{settings.uid}", "-F0n"], settings.home, bytes.from_text(""), {}, true)?
  if found.code != 0 { return Err(Sweep.Failed("lsof could not check for open files")) }
  var active: Map[Bool] = {}
  for field in found.out.utf8()?.split("\0") {
    # Each line of fields ends with a newline after its last NUL, so a name can follow one.
    let line = if field.starts_with("\n") { field.byte_slice(1) } else { field }
    if !line.starts_with("n/") { continue }
    let opened = Path(opened_name(line.byte_slice(1))?)
    if !strictly_inside(settings.home, opened) { continue }
    var cursor = opened
    while cursor.display() not in active {
      active[cursor.display()] = true
      cursor = cursor.parent()
    }
  }
  Ok(active)
}

proc staging_token(target: Path) -> Result[Str, Error] {
  let seed = f"{process.current_pid()?}:{time.now()}:{target}"
  Ok(bytes.from_text(seed).sha256().hex()[0..16])
}

proc write_receipt(receipt: Path, dev: Int, ino: Int) -> Result[Unit, Error] {
  let temporary = fs.temp_sibling(receipt)?
  temporary.write(f"{dev}:{ino}\n")?
  temporary.chmod(0o600)?
  match fs.rename_noreplace(temporary, receipt) {
    Ok(_) => Ok()
    Err(failure) => {
      temporary.remove()?
      Err(failure)
    }
  }
}

proc changed_since_scan(settings: Settings, candidate: Candidate, current: FsStat) -> Result[Bool, Error] {
  let target = candidate.path
  if current.dev != candidate.dev or current.ino != candidate.ino or current.ctime_ns != candidate.ctime_ns { return Ok(true) }
  if !same_path(target.parent().resolve()?, target.parent()) { return Ok(true) }
  if !regenerable(candidate.origin ?? target, settings.home)? { return Ok(true) }
  if candidate.origin == null { return Ok(false) }
  let again = staged_origin(target, current.uid, current.dev, current.ino, settings.uid)?
  if again == null or !same_path(again ?? target, candidate.origin ?? target) { return Ok(true) }
  Ok(!untracked(target, settings.home)?)
}

## Removes one stale cache through a staged, receipted deletion that a later run can finish.
export proc remove_tree(settings: Settings, candidate: Candidate, remover: proc(target: Path) -> Result[Unit, Error]) -> Result[Unit, Error] {
  let target = candidate.path
  let current = fs.stat(target)?
  if changed_since_scan(settings, candidate, current)? { return Err(Sweep.Failed("directory changed during scan")) }
  let staged = if candidate.origin != null {
    target
  } else {
    let stem = stem_of(target.name()) ?? ""
    fp"{target.parent()}/.{stem}-sweep-{staging_token(target)?}"
  }
  let receipt = receipt_for(staged)
  if candidate.origin == null {
    staged.mkdir()?
    staged.chmod(0o700)?
    match write_receipt(receipt, current.dev, current.ino) {
      Ok(_) => {}
      Err(failure) => {
        staged.remove_dir()?
        return Err(failure)
      }
    }
    match target.rename(to: staged, overwrite: true) {
      Ok(_) => {}
      Err(failure) => {
        staged.remove_dir()?
        receipt.remove()?
        return Err(failure)
      }
    }
  }
  match remover(staged) {
    Ok(_) => {}
    Err(failure) => { return Err(Sweep.Failed(f"deletion incomplete at {staged}: {failure.message}")) }
  }
  match receipt.remove() {
    Ok(_) => Ok()
    Err(failure) => Err(Sweep.Failed(f"deletion incomplete at {staged}: {failure.message}"))
  }
}

## Deletes a staged tree; the production remover that tests replace.
export proc plain_remove(target: Path) -> Result[Unit, Error] {
  target.remove()
}

proc apply(settings: Settings, candidate: Candidate, remover: proc(target: Path) -> Result[Unit, Error]) -> Bool {
  if settings.dry_run {
    print f"Would remove {candidate.path}"
    return false
  }
  match remove_tree(settings, candidate, remover) {
    Ok(_) => {
      print f"Removed {candidate.path}"
      false
    }
    Err(failure) => {
      eprint f"Skip {candidate.path}: {failure.message}"
      true
    }
  }
}

proc sweep_projects(settings: Settings, candidates: List[Candidate], remover: proc(target: Path) -> Result[Unit, Error]) -> Result[Bool, Error] {
  var failed = false
  var eligible: List[Candidate] = []
  var start = 0
  while start < candidates.len() {
    let batch = candidates[start..lesser(start + settings.jobs, candidates.len())]
    let verdicts = batch |> par-map(jobs: settings.jobs) { |item| validate(settings, item) }
    for verdict in verdicts {
      failed = failed or verdict.failed
      if verdict.candidate != null { eligible += [verdict.candidate ?? batch[0]] }
    }
    check_interrupt()?
    start += settings.jobs
  }
  if eligible.len() == 0 { return Ok(failed) }
  start = 0
  while start < eligible.len() {
    let active = match active_directories(settings) {
      Ok(found) => found
      Err(failure) => {
        if stopped(failure) { return Err(failure) }
        eprint f"Skip project directories: {failure.message}"
        return Ok(true)
      }
    }
    var runnable: List[Candidate] = []
    for item in eligible[start..lesser(start + settings.jobs, eligible.len())] {
      if item.path.parent().display() in active {
        print f"Skip active project: {item.path}"
      } else {
        runnable += [item]
      }
    }
    let results = runnable |> par-map(jobs: settings.jobs) { |item| apply(settings, item, remover) }
    for result in results { failed = failed or result }
    check_interrupt()?
    start += settings.jobs
  }
  Ok(failed)
}


## True when the failure is a stop request from a signal.
export pure stopped(failure: Error) -> Bool {
  match failure {
    Stop.Interrupted {..} => true
    else => false
  }
}

proc git_path(result: Out) -> Path {
  let text = result.out.utf8() ?? ""
  let line = if text.ends_with("\n") { text.byte_slice(0, text.byte_len() - 1) } else { text }
  soft_resolve(Path(line))
}

proc owned_home_path(settings: Settings, target: Path) -> Bool {
  if !inside_home(settings.home, target) { return false }
  match fs.stat(target, follow_symlinks: true) {
    Ok(info) => info.dev == settings.device and info.uid == settings.uid
    Err(_) => false
  }
}

proc git_facts(root: Path, home: Path, questions: List[Str]) -> Result[List[Str]?, Error] {
  let result = git(root, home, ["rev-parse", "--path-format=absolute"] + questions)?
  if result.code != 0 { return Ok(null) }
  let text = result.out.utf8()?
  let answers = (if text.ends_with("\n") { text.byte_slice(0, text.byte_len() - 1) } else { text }).split("\n")
  Ok(if answers.len() == questions.len() { answers } else { null })
}

proc repository_for_marker(settings: Settings, marker: Path) -> Result[Repository?, Error] {
  var root = marker.parent()
  let bare = marker.name() == "HEAD"
  if bare and (!is_file(marker) or !is_dir(fp"{root}/objects") or !is_dir(fp"{root}/refs")) { return Ok(null) }
  let shape = if bare { "--is-bare-repository" } else { "--show-toplevel" }
  guard let facts = git_facts(root, settings.home, ["--git-common-dir", "--git-dir", shape])? else { return Ok(null) }
  let common = soft_resolve(Path(facts[0]))
  let gitdir = soft_resolve(Path(facts[1]))
  if bare {
    if facts[2] != "true" { return Ok(null) }
    root = root.resolve()?
    if !same_path(common, root) { return Ok(null) }
  } else {
    root = soft_resolve(Path(facts[2]))
  }
  if !owned_home_path(settings, root) or !owned_home_path(settings, common) or !owned_home_path(settings, gitdir) { return Ok(null) }
  Ok(Repository(root: root, common: common, gitdir: gitdir))
}

proc inspect_marker(settings: Settings, marker: Path) -> Repository? {
  match repository_for_marker(settings, marker) {
    Ok(found) => found
    Err(_) => null
  }
}

proc probe(settings: Settings, dir: Path) -> Result[Probe, Error] {
  let top = git(dir, settings.home, ["rev-parse", "--path-format=absolute", "--show-toplevel"])?
  if top.code == 0 { return Ok(Probe(dir: dir, found: Enclosure(repository: git_path(top), work_tree: true))) }
  let located = git(dir, settings.home, ["rev-parse", "--path-format=absolute", "--git-dir"])?
  Ok(Probe(dir: dir, found: Enclosure(repository: if located.code == 0 { git_path(located) } else { null }, work_tree: false)))
}

pure beyond(found: Enclosure) -> Path? {
  guard let inner = found.repository else { return null }
  inner.parent()
}

pure spans(total: Int, size: Int) -> List[Span] {
  [Span(start: index * size, end: lesser((index + 1) * size, total)) for index in range((total + size - 1) / size)]
}

proc enclosures(settings: Settings, repositories: List[Repository]) -> Result[Map[Enclosure], Error] {
  var known: Map[Enclosure] = {}
  for repository in repositories {
    if !same_path(repository.common, repository.root) { known[repository.root.display()] = Enclosure(repository: repository.root, work_tree: true) }
  }
  var frontier = [target.parent() for repository in repositories for target in [repository.common, repository.gitdir]]
  var visited: Map[Bool] = {}
  while frontier.len() > 0 {
    var fresh: List[Path] = []
    var unknown: List[Path] = []
    for dir in frontier {
      let key = dir.display()
      if key in visited or dir.parent().display() == key { continue }
      visited[key] = true
      fresh += [dir]
      if key not in known { unknown += [dir] }
    }
    for span in spans(unknown.len(), settings.jobs * 8) {
      let found = unknown[span.start..span.end] |> par-map(jobs: settings.jobs) { |dir| probe(settings, dir) }
      for answer in found {
        match answer {
          Ok(row) => { known[row.dir.display()] = row.found }
          Err(_) => {}
        }
      }
      check_interrupt()?
    }
    frontier = []
    for dir in fresh {
      if dir.display() not in known { continue }
      guard let next = beyond(known[dir.display()]) else { continue }
      frontier += [next]
    }
  }
  Ok(known)
}

pure question(nesting: Nesting) -> Str {
  f"{nesting.tree}\0{nesting.subject}"
}

pure nestings(known: Map[Enclosure], target: Path) -> List[Nesting]? {
  var found: List[Nesting] = []
  var seen: Map[Bool] = {}
  var start: Path? = target.parent()
  while start != null {
    let dir = start ?? p"/"
    let key = dir.display()
    if key in seen or dir.parent().display() == key { return found }
    if key not in known { return null }
    seen[key] = true
    let enclosure = known[key]
    let tree = enclosure.repository ?? target
    if enclosure.work_tree and strictly_inside(tree, target) {
      let own = fp"{tree}/.git"
      let parts = [part.display() for part in target.relative_to(tree).components()]
      let subject = if ".git" in parts { own } else { target }
      if !same_path(target, own) { found += [Nesting(target: target, subject: subject, tree: tree)] }
    }
    start = beyond(enclosure)
  }
  found
}

proc tracked(settings: Settings, nesting: Nesting) -> Bool {
  let relative = nesting.subject.relative_to(nesting.tree)
  match git(nesting.tree, settings.home, ["ls-files", "-z", "--stage", "--", f":(literal){relative}"]) {
    Ok(staged) => {
      if staged.code != 0 { return true }
      match staged.out.utf8() {
        Ok(text) => {
          for entry in text.split("\0") {
            if entry != "" and entry.split(" ", 1)[0] != "160000" { return true }
          }
          false
        }
        Err(_) => true
      }
    }
    Err(_) => true
  }
}

proc tracked_targets(settings: Settings, repositories: List[Repository]) -> Result[Map[Bool], Error] {
  let known = enclosures(settings, repositories)?
  var found: Map[Bool] = {}
  var claims: List[Nesting] = []
  var asked: Map[Bool] = {}
  for repository in repositories {
    for target in [repository.common, repository.gitdir] {
      if target.display() in asked { continue }
      asked[target.display()] = true
      let nested = nestings(known, target)
      if nested == null { found[target.display()] = true }
      claims += nested ?? []
    }
  }
  var queries: Map[Nesting] = {}
  for claim in claims { queries[question(claim)] = claim }
  let unique = [value for {key: _, value: value} in queries]
  var answers: Map[Bool] = {}
  for span in spans(unique.len(), settings.jobs * 8) {
    let batch = unique[span.start..span.end]
    let results = batch |> par-map(jobs: settings.jobs) { |nesting| tracked(settings, nesting) }
    for index in range(batch.len()) { answers[question(batch[index])] = results[index] }
    check_interrupt()?
  }
  for claim in claims {
    if answers[question(claim)] { found[claim.target.display()] = true }
  }
  Ok(found)
}

# git is asked only when the config text could set gc.auto, so that the git calls of a sweep do not
# grow with every repository.
proc opted_out(settings: Settings, repository: Repository) -> Result[Bool, Error] {
  let text = (fp"{repository.common}/config".read_text() ?? "auto").lower()
  if "auto" not in text and "include" not in text { return Ok(false) }
  let found = git(repository.root, settings.home, ["config", "--local", "--includes", "--type=int", "--get", "gc.auto"])?
  Ok(found.code == 0 and found.out.utf8()?.trim() == "0")
}

proc finish_collection(finished: Running, code: Int) -> Bool {
  let notes = finished.err.read_text() ?? ""
  if notes != "" { eprint $notes }
  if code != 0 {
    eprint f"Skip {finished.repository.root}: git gc failed"
    return true
  }
  print f"Ran git gc in {finished.repository.root}"
  false
}

proc collect_repositories(settings: Settings, ordered: List[Repository], scratch: Path) -> Result[Bool, Error] {
  var failed = false
  var next = 0
  var handles: List[ProcessHandle] = []
  var running: List[Running] = []
  while next < ordered.len() or handles.len() > 0 {
    while next < ordered.len() and handles.len() < settings.jobs {
      let repository = ordered[next]
      let err = fp"{scratch}/gc-{next}.err"
      next += 1
      let argv = git_argv(repository.root, ["gc", "--quiet"])?
      let started = try { spawn process.command_argv(argv[0], argv, cwd: settings.home, stdout: p"/dev/null", stderr: err)? }
      match started {
        Ok(child) => {
          handles += [child]
          running += [Running(repository: repository, err: err)]
        }
        Err(failure) => {
          eprint f"Skip {repository.root}: {failure.message}"
          failed = true
        }
      }
    }
    if handles.len() == 0 { continue }
    match check_interrupt() {
      Ok(_) => {}
      Err(failure) => {
        terminate(handles, failure.message)?
        return Err(failure)
      }
    }
    let found = process.wait_timeout(handles, 20ms)?
    guard let done = found else { continue }
    let finished = running[done.index]
    handles = [handles[position] for position in range(handles.len()) if position != done.index]
    running = [running[position] for position in range(running.len()) if position != done.index]
    failed = finish_collection(finished, done.status.shell_code()?) or failed
  }
  Ok(failed)
}

pure branch_name_ok(name: Str) -> Bool {
  BRANCH_NAME.matches(name) and !name.ends_with(".lock") and !name.ends_with(".") and
    !name.ends_with("/") and "//" not in name and ".." not in name and "@{" not in name
}

proc exists_literal(target: Path) -> Bool {
  match lstat_kind(target, false) {
    Ok(kind) => kind != null
    Err(_) => true
  }
}

proc operation_pending(common: Path) -> Bool {
  for name in OPERATION_FILES {
    if exists_literal(fp"{common}/{name}") { return true }
  }
  let linked = fp"{common}/worktrees"
  if !is_dir(linked) { return false }
  match fs.children(linked) {
    Ok(rows) => {
      for row in rows {
        for name in OPERATION_FILES {
          if exists_literal(fp"{linked}/{row.name}/{name}") { return true }
        }
      }
      false
    }
    Err(_) => true
  }
}

proc read_oid(location: Path) -> Str? {
  let text = match location.read_text() {
    Ok(found) => found.trim()
    Err(_) => { return null }
  }
  let oid = text.split(" ", 1)[0].trim()
  if OID.matches(oid) { return oid }
  null
}

# Starts no process, so a repository with only its default branch adds no git call to a sweep.
proc has_other_branches(common: Path, packed: Str, local: Str) -> Bool {
  match fs.children(fp"{common}/refs/heads") {
    Ok(rows) => {
      for row in rows {
        if f"refs/heads/{row.name}" != local { return true }
      }
    }
    Err(_) => { return true }
  }
  if " refs/heads/" not in packed { return false }
  for line in packed.lines() {
    if " refs/heads/" in line and !line.ends_with(f" {local}") { return true }
  }
  false
}

proc ref_oid(common: Path, packed: Str, refname: Str) -> Str? {
  if let found = read_oid(fp"{common}/{refname}") { return found }
  for line in packed.lines() {
    if line.starts_with("#") or line.starts_with("^") { continue }
    let fields = line.split(" ", 1)
    if fields.len() == 2 and fields[1].trim() == refname {
      let oid = fields[0].trim()
      if OID.matches(oid) { return oid }
    }
  }
  null
}

proc remote_default(common: Path, remote: Str) -> Str? {
  let text = match fp"{common}/refs/remotes/{remote}/HEAD".read_text() {
    Ok(found) => found.trim()
    Err(_) => { return null }
  }
  let prefix = f"ref: refs/remotes/{remote}/"
  if !text.starts_with(prefix) { return null }
  let name = text.byte_slice(prefix.byte_len())
  if branch_name_ok(name) { return name }
  null
}

# upstream_track is null without a configured upstream, "" when both tips match, "gone" when the upstream ref is missing.
pure merged_refs(output: Str) -> Map[MergedRef] {
  var found: Map[MergedRef] = {}
  for row in output.split("\n") {
    let fields = row.split("\0")
    if fields.len() == 4 and fields[0].starts_with("refs/heads/") and OID.matches(fields[1]) {
      found[fields[0]] = MergedRef(oid: fields[1], upstream_track: if fields[2] == "" { null } else { fields[3] })
    }
  }
  found
}

# git branch -d requires a branch to be merged into its upstream, or into HEAD when it has no existing upstream.
pure deletable(ref: MergedRef, in_head: Bool) -> Bool {
  let track = ref.upstream_track ?? "gone"
  if track == "gone" { in_head } else { !track.starts_with("ahead") }
}

proc ref_names(result: Out) -> Map[Bool] {
  var found: Map[Bool] = {}
  for line in (result.out.utf8() ?? "").lines() {
    if line.starts_with("refs/heads/") { found[line.trim()] = true }
  }
  found
}

proc worktree_branches(result: Out) -> Map[Bool] {
  var found: Map[Bool] = {}
  for line in (result.out.utf8() ?? "").lines() {
    if line.starts_with("branch ") { found[line.byte_slice("branch ".byte_len())] = true }
  }
  found
}

proc plan_branches(settings: Settings, repository: Repository) -> Result[BranchPlan?, Error] {
  guard let main = remote_default(repository.common, "origin") else { return Ok(null) }
  let local = "refs/heads/" + main
  let tracking = "refs/remotes/origin/" + main
  let packed = fp"{repository.common}/packed-refs".read_text() ?? ""
  if !has_other_branches(repository.common, packed, local) { return Ok(null) }
  if exists_literal(fp"{repository.common}/shallow") or operation_pending(repository.common) { return Ok(null) }
  guard let oid = ref_oid(repository.common, packed, local) else { return Ok(null) }
  if ref_oid(repository.common, packed, tracking) != oid { return Ok(null) }
  let merged = git_watch(repository.root, settings.home,
                         ["for-each-ref", REF_FORMAT, f"--merged={oid}", "refs/heads"])?
  if merged.code != 0 { return Err(Sweep.Failed("could not enumerate merged local branches")) }
  let reachable = merged_refs(merged.out.utf8()?)
  if reachable.keys().len() <= 1 { return Ok(null) }
  let worktrees = git_watch(repository.root, settings.home, ["worktree", "list", "--porcelain"])?
  if worktrees.code != 0 { return Err(Sweep.Failed("could not inspect worktrees")) }
  let checked_out = worktree_branches(worktrees)
  let idle = [refname for refname in reachable.keys() if refname != local and refname not in checked_out]
  if idle.len() == 0 { return Ok(null) }
  let head = git_watch(repository.root, settings.home, ["for-each-ref", "--format=%(refname)", "--merged=HEAD", "refs/heads"])?
  if head.code != 0 { return Err(Sweep.Failed("could not enumerate branches merged into HEAD")) }
  let in_head = ref_names(head)
  var candidates: List[Str] = []
  var expected: Map[Str] = {}
  for refname in idle |> sort-by . {
    let found = reachable.get(refname)?
    if !deletable(found, refname in in_head) { continue }
    candidates += [refname.byte_slice("refs/heads/".byte_len())]
    expected[refname] = found.oid
  }
  Ok(BranchPlan(candidates: candidates, expected: expected))
}

pure same_tip(current: Map[MergedRef], plan: BranchPlan, refname: Str) -> Bool {
  match current.get(refname) {
    Ok(found) => found.oid == (plan.expected.get(refname) ?? "")
    Err(_) => false
  }
}

proc consolidate_one(settings: Settings, repository: Repository) -> Result[BranchOutcome, Error] {
  let plan = match plan_branches(settings, repository) {
    Ok(found) => found
    Err(failure) => {
      if stopped(failure) { return Err(failure) }
      return Ok(BranchOutcome(repository: repository, eligible: [], deleted: [], reason: failure.message))
    }
  }
  guard let chosen = plan else {
    return Ok(BranchOutcome(repository: repository, eligible: [], deleted: [], reason: ""))
  }
  if settings.dry_run {
    return Ok(BranchOutcome(repository: repository, eligible: chosen.candidates, deleted: [], reason: ""))
  }
  var deleted: List[Str] = []
  var reason = ""
  var start = 0
  while start < chosen.candidates.len() {
    let batch = chosen.candidates[start..lesser(start + DELETE_BATCH, chosen.candidates.len())]
    let current_refs = git_watch(repository.root, settings.home,
                                 ["for-each-ref", REF_FORMAT] +
                                 [f"refs/heads/{branch}" for branch in batch])?
    if current_refs.code != 0 {
      reason = "could not recheck local branch tips"
      break
    }
    let current = merged_refs(current_refs.out.utf8()?)
    let safe = [branch for branch in batch if same_tip(current, chosen, f"refs/heads/{branch}")]
    if safe.len() > 0 {
      let result = git_watch(repository.root, settings.home, ["branch", "-d", "--"] + safe)?
      if result.code != 0 {
        reason = "git branch -d refused one or more local branches"
        let after = git_watch(repository.root, settings.home, ["for-each-ref", "--format=%(refname)", "refs/heads"])?
        if after.code == 0 {
          let remaining = ref_names(after)
          for branch in safe {
            if f"refs/heads/{branch}" not in remaining { deleted += [branch] }
          }
        }
        break
      }
      deleted += safe
    }
    start += DELETE_BATCH
  }
  Ok(BranchOutcome(repository: repository, eligible: chosen.candidates, deleted: deleted, reason: reason))
}

proc consolidate_branches(settings: Settings, ordered: List[Repository]) -> Result[Bool, Error] {
  if ordered.len() == 0 { return Ok(false) }
  var failed = false
  for span in spans(ordered.len(), settings.jobs * 4) {
    let batch = ordered[span.start..span.end]
    let outcomes = batch |> par-map(jobs: settings.jobs) { |repository| consolidate_one(settings, repository) }
    for outcome in outcomes {
      let row = match outcome {
        Ok(found) => found
        Err(failure) => { return Err(failure) }
      }
      if row.reason != "" {
        eprint f"Skip {row.repository.root}: {row.reason}"
        failed = true
      }
      if settings.dry_run {
        for branch in row.eligible {
          print f"Would delete merged local branch refs/heads/{branch} in {row.repository.root}"
        }
      } else {
        for branch in row.deleted {
          print f"Deleted merged local branch refs/heads/{branch} in {row.repository.root}"
        }
      }
    }
    check_interrupt()?
  }
  Ok(failed)
}

proc sweep_git_repositories(settings: Settings, markers: List[Path], scratch: Path) -> Result[Bool, Error] {
  if markers.len() == 0 { return Ok(false) }
  match process.which("git") {
    Ok(_) => {}
    Err(_) => {
      eprint "Skip Git repositories: git unavailable"
      return Ok(false)
    }
  }
  var inspected: List[Repository] = []
  for span in spans(markers.len(), settings.jobs * 8) {
    let found = markers[span.start..span.end] |> par-map(jobs: settings.jobs) { |marker| inspect_marker(settings, marker) }
    for row in found {
      guard let repository = row else { continue }
      inspected += [repository]
    }
    check_interrupt()?
  }
  let nested = tracked_targets(settings, inspected)?
  let validated = [row for row in inspected if row.common.display() not in nested and row.gitdir.display() not in nested]
  var chosen: Map[Repository] = {}
  for repository in validated {
    let key = repository.common.display()
    if key not in chosen {
      chosen[key] = repository
      continue
    }
    let existing = chosen.get(key) ?? repository
    if scratch_path(settings.home, existing.root) and !scratch_path(settings.home, repository.root) { chosen[key] = repository }
  }
  var keyed: List[Keyed] = []
  for {key, value} in chosen {
    if opted_out(settings, value)? {
      print f"Skip {value.root}: gc.auto=0 in its config"
      continue
    }
    keyed += [Keyed(key: value.root.display(), repository: value)]
  }
  let ordered = [row.repository for row in keyed |> sort-by .key]
  let consolidation_failed = consolidate_branches(settings, ordered)?
  if settings.dry_run {
    for repository in ordered { print f"Would run git gc in {repository.root}" }
    return Ok(consolidation_failed)
  }
  let gc_failed = collect_repositories(settings, ordered, scratch)?
  Ok(gc_failed or consolidation_failed)
}


proc clean_package_cache(settings: Settings, argv: List[Str]) -> Result[Int, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let dir = scratch.host_path()?
  let out = fp"{dir}/out"
  let err = fp"{dir}/err"
  let child = spawn process.command_argv(argv[0], argv, cwd: settings.home, stdout: out, stderr: err)?
  var code: Int? = null
  while code == null {
    let found = process.wait_timeout([child], 50ms)?
    if found != null {
      code = found.status.shell_code()?
      continue
    }
    match check_interrupt() {
      Ok(_) => {}
      Err(failure) => {
        terminate([child], failure.message)?
        return Err(failure)
      }
    }
  }
  let shown = out.read_text() ?? ""
  if shown != "" { io.write_stdout(shown)? }
  let notes = err.read_text() ?? ""
  if notes != "" { io.write_stderr(notes)? }
  Ok(code ?? 1)
}

proc cache_redirected(settings: Settings, location: Path) -> Result[Bool, Error] {
  if !strictly_inside(settings.home, location) { return Ok(true) }
  if !same_path(location.resolve()?, location) { return Ok(true) }
  Ok(fs.stat(location, follow_symlinks: true)?.dev != settings.device)
}

proc sweep_go_cache(settings: Settings) -> Result[Bool, Error] {
  match process.which("go") {
    Ok(_) => {}
    Err(_) => { return Ok(false) }
  }
  let overlay: Map[Bytes] = {GOTOOLCHAIN: bytes.from_text("local"), GOWORK: bytes.from_text("off"), GOFLAGS: bytes.from_text("")}
  let located = exec(["go", "env", "GOCACHE"], settings.home, bytes.from_text(""), overlay, true)?
  if located.code != 0 {
    eprint "Skip Go build cache: go env GOCACHE failed"
    return Ok(true)
  }
  let text = located.out.utf8()?
  let location = Path(if text.ends_with("\n") { text.byte_slice(0, text.byte_len() - 1) } else { text })
  if !is_dir(location) { return Ok(false) }
  if cache_redirected(settings, location)? {
    print f"Skip redirected cache: {location}"
    return Ok(false)
  }
  let readme = fp"{location}/README"
  if lstat_kind(readme, false)? != "file" { return Ok(false) }
  let head = readme.read_text()?
  if !head.starts_with(GO_README) { return Ok(false) }
  let listing = exec(["ps", "-A", "-o", "uid=,comm="], settings.home, bytes.from_text(""), {}, true)?
  if listing.code != 0 {
    eprint f"Skip {location}: could not check for active Go processes"
    return Ok(true)
  }
  for row in listing.out.utf8()?.split("\n") {
    let fields = row.trim().split(" ", 1)
    if fields.len() != 2 or fields[0] != f"{settings.uid}" { continue }
    let command = Path(fields[1].trim()).name()
    if command in GO_COMMANDS {
      print f"Skip active Go build cache: {location}"
      return Ok(false)
    }
  }
  let horizon = lesser(settings.cutoff_ms, settings.now_ms - (5 * 86400 + 3600) * 1000)
  let found = match fs.discover(location, [f"{HEX_DIGIT.repeat(64)?}-[ad]"]) {
    Ok(rows) => rows
    Err(failure) => {
      check_interrupt()?
      eprint f"Skip {location}: could not scan Go cache entries: {failure.message}"
      return Ok(true)
    }
  }
  var count = 0
  for row in found {
    let entry = row.path
    if row.kind != "file" or !same_path(entry.parent().parent(), location) { continue }
    if entry.parent().name() != entry.name()[0..2] { continue }
    let info = match fs.stat(entry) {
      Ok(found) => found
      Err(is NotFound) => { continue }
      Err(failure) => { return Err(failure) }
    }
    if info.dev != settings.device or info.uid != settings.uid or info.kind != "file" { continue }
    if info.mtime_ns >= horizon * NANOS { continue }
    if !same_path(entry.parent().resolve()?, entry.parent()) { continue }
    if !settings.dry_run { entry.remove()? }
    count += 1
  }
  if count > 0 {
    let action = if settings.dry_run { "Would prune" } else { "Pruned" }
    print f"{action} {count} stale Go build cache entries at {location}"
    io.flush_stdout()?
  }
  Ok(false)
}

proc package_cache(settings: Settings, location: Path, description: Str, command: List[Str]) -> Result[Bool, Error] {
  if !is_dir(location) { return Ok(false) }
  if cache_redirected(settings, location)? {
    print f"Skip redirected cache: {location}"
    return Ok(false)
  }
  match process.which(command[0]) {
    Ok(_) => {}
    Err(_) => {
      print f"Skip {location}: {command[0]} unavailable"
      return Ok(false)
    }
  }
  if settings.dry_run {
    print f"Would run {description} at {location}"
    io.flush_stdout()?
    return Ok(false)
  }
  print f"Cleaning {location}"
  io.flush_stdout()?
  Ok(clean_package_cache(settings, command)? != 0)
}

proc reported(settings: Settings, label: Str, outcome: Result[Bool, Error]) -> Result[Bool, Error] {
  match outcome {
    Ok(failed) => Ok(failed)
    Err(failure) => {
      if stopped(failure) { return Err(failure) }
      eprint f"Skip {label}: {failure.message}"
      Ok(true)
    }
  }
}

## Prunes npm, uv and Go build caches when the sweep root is the home directory; a run scoped
## to another directory leaves the package caches alone. Returns whether any step failed.
export proc sweep_package_caches(settings: Settings) -> Result[Bool, Error] {
  if !same_path(settings.root, settings.home) { return Ok(false) }
  let uv_given = env.get("UV_CACHE_DIR") ?? ""
  let xdg = env.get("XDG_CACHE_HOME") ?? ""
  let uv_cache = if uv_given != "" { Path(uv_given) } else if xdg != "" { fp"{xdg}/uv" } else { fp"{settings.home}/.cache/uv" }
  let npm_cache = fp"{settings.home}/.npm"
  var failed = false
  let npm_path = fp"{npm_cache}/_cacache"
  failed = reported(settings, npm_path.display(), package_cache(settings, npm_path, "npm cache clean",
                    ["npm", "cache", "clean", "--force", "--logs-max=0", "--cache", npm_cache.display()]))? or failed
  failed = reported(settings, uv_cache.display(), package_cache(settings, uv_cache, "uv cache prune",
                    ["uv", "--no-config", "cache", "prune", "--cache-dir", uv_cache.display()]))? or failed
  failed = reported(settings, "Go build cache", sweep_go_cache(settings))? or failed
  Ok(failed)
}

## Scans the sweep root, removes stale project caches and collects garbage in Git repositories.
export proc sweep_root(settings: Settings, remover: proc(target: Path) -> Result[Unit, Error]) -> Result[Bool, Error] {
  let scan = match scan_root(settings) {
    Ok(found) => found
    Err(failure) => {
      if stopped(failure) { return Err(failure) }
      eprint f"Skip root scan: {failure.message}"
      return Ok(true)
    }
  }
  var failed = sweep_projects(settings, scan.caches, remover)?
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  failed = sweep_git_repositories(settings, scan.markers, scratch.host_path()?)? or failed
  Ok(failed)
}
