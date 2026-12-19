##! Seed a linked worktree with the ignored paths its source allowlists.

const INCLUDE_FILE = ".worktreeinclude"
const COPY_DIRECTIVE = "# worktree-copy-fallback:"
const TEMP_PREFIX = ".worktree-prepare-"
const SKIP_EXAMPLES = 3
const EEXIST = 17

## Failed carries a reason for standard error. Interrupted names the signal that stopped the run.
export error PrepareError = Failed | Unsupported | Exists | Changed | Special | Interrupted(signal: Str)

## Whether bytes are copied when the file system cannot clone them.
export enum Fallback { Never, Always }

enum Method { Cloned, Copied }
enum Kind { Missing, Dir, File, Link, Other }

# Why an entry was left alone; rendered once, for the report.
enum Skip { Unsafe, Metadata, Special, Exists, Unavailable, Tracked(Str), NotDirectory(Str), Inside(Str), Contains(Str) }

type Entry = Map[Str]
type Worktree = {root: Path, entry: Entry, entries: List[Entry]}
type Source = {source: Path, destination: Path, worktrees: List[Entry]}
type Verdict = {place: Bool, skip: Skip?}
## The identity, size and times of a file at one moment.
export type Identity = {dev: Int, ino: Int, size: Int, mtime_ns: Int, ctime_ns: Int}
type Placed = {method: Method, size: Int}
type Stat = {atime_ns: Int, birth_ns: Int?, blksize: Int, blocks_512: Int, ctime_ns: Int, dev: Int, gid: Int, ino: Int, kind: Str,
             mode: Int, mtime_ns: Int, nlink: Int, rdev: Int, size: Int, uid: Int}

## The progress and outcome of one run; a step returns the next record rather than changing this one.
export type Report = {cloned_files: Int, cloned_bytes: Int, copied_files: Int, copied_bytes: Int, skipped: Int,
                      failed: Int, reasons: Map[Int], order: List[Str]}
type Filtered = {kept: List[Str], report: Report}

# A directory walk: the report plus the files it placed so far.
type Walk = {report: Report, cloned_files: Int, cloned_bytes: Int, copied_files: Int, copied_bytes: Int}

pure new_report() -> Report {
  Report(cloned_files: 0, cloned_bytes: 0, copied_files: 0, copied_bytes: 0, skipped: 0, failed: 0, reasons: {}, order: [])
}

pure new_walk(report: Report) -> Walk {
  Walk(report: report, cloned_files: 0, cloned_bytes: 0, copied_files: 0, copied_bytes: 0)
}

pure skip_text(reason: Skip) -> Str {
  match reason {
    Unsafe => "unsafe path from git"
    Metadata => "repository metadata"
    Special => "not a regular file, directory or symlink"
    Exists => "destination exists"
    Unavailable => "copy-on-write is unavailable (pass --copy-fallback always to copy)"
    Tracked(name) => f"{name} is tracked"
    NotDirectory(name) => f"{name} is not a directory"
    Inside(name) => f"inside registered worktree {name}"
    Contains(name) => f"contains registered worktree {name}"
  }
}

proc skip(report: Report, entry: Str, reason: Skip) -> Report {
  let text = skip_text(reason)
  let seen = report.reasons.get(text) ?? 0
  var reasons = report.reasons
  reasons[text] = seen + 1
  var order = report.order
  if seen == 0 { order += [text] }
  if seen < SKIP_EXAMPLES { eprint f"worktree-prepare: skipped {entry}: {text}" }
  Report(cloned_files: report.cloned_files, cloned_bytes: report.cloned_bytes, copied_files: report.copied_files,
         copied_bytes: report.copied_bytes, skipped: report.skipped + 1, failed: report.failed, reasons: reasons, order: order)
}

proc fail(report: Report, entry: Str, reason: Str) -> Report {
  eprint f"worktree-prepare: failed {entry}: {reason}"
  Report(cloned_files: report.cloned_files, cloned_bytes: report.cloned_bytes, copied_files: report.copied_files,
         copied_bytes: report.copied_bytes, skipped: report.skipped, failed: report.failed + 1, reasons: report.reasons,
         order: report.order)
}

pure with_walk(report: Report, walk: Walk) -> Report {
  Report(cloned_files: report.cloned_files + walk.cloned_files, cloned_bytes: report.cloned_bytes + walk.cloned_bytes,
         copied_files: report.copied_files + walk.copied_files, copied_bytes: report.copied_bytes + walk.copied_bytes,
         skipped: report.skipped, failed: report.failed, reasons: report.reasons, order: report.order)
}

pure tally(walk: Walk, placed: Placed) -> Walk {
  match placed.method {
    Copied => Walk(report: walk.report, cloned_files: walk.cloned_files, cloned_bytes: walk.cloned_bytes,
                   copied_files: walk.copied_files + 1, copied_bytes: walk.copied_bytes + placed.size)
    Cloned => Walk(report: walk.report, cloned_files: walk.cloned_files + 1, cloned_bytes: walk.cloned_bytes + placed.size,
                   copied_files: walk.copied_files, copied_bytes: walk.copied_bytes)
  }
}

pure skipping(walk: Walk, report: Report) -> Walk {
  Walk(report: report, cloned_files: walk.cloned_files, cloned_bytes: walk.cloned_bytes,
       copied_files: walk.copied_files, copied_bytes: walk.copied_bytes)
}

proc summary(report: Report) {
  eprint f"worktree-prepare: cloned {report.cloned_files} files ({report.cloned_bytes} bytes), copied {report.copied_files} files ({report.copied_bytes} bytes), skipped {report.skipped}, failed {report.failed}"
  for reason in report.order {
    let count = report.reasons.get(reason) ?? 0
    if count > SKIP_EXAMPLES { eprint f"worktree-prepare: skipped {count} entries: {reason}" }
  }
}

# Git

proc git(cwd: Path, args: List[Str]) -> Result[Bytes, Error] {
  let argv = ["-c", "core.quotepath=false", "-C", cwd.display()] + args
  let found = env ({GIT_OPTIONAL_LOCKS: "0"}) { run.capture --bytes git @argv }?
  if !found.status.ok {
    return Err(PrepareError.Failed(f"git {args.join(" ")} failed: {found.stderr.decode_lossy().trim()}"))
  }
  Ok(found.stdout)
}

proc git_text(cwd: Path, args: List[Str]) -> Result[Str, Error] {
  Ok(git(cwd, args)?.decode_lossy().trim())
}

# The names in a NUL-separated git listing, sorted and unique. A name that is not UTF-8 cannot be
# a Path here and is dropped.
pure names(listing: Bytes) -> List[Str] {
  var found: List[Str] = []
  for record in listing.split(bytes.from_text("\0")) {
    if record.len() == 0 { continue }
    match record.utf8() {
      Ok(name) => { found += [name] }
      Err(_) => {}
    }
  }
  var unique: List[Str] = []
  for name in found |> sort() {
    if unique.len() == 0 or unique[unique.len() - 1] != name { unique += [name] }
  }
  unique
}

proc worktree_entries(root: Path) -> Result[List[Entry], Error] {
  let listing = git(root, ["worktree", "list", "--porcelain", "-z"])?.decode_lossy()
  var entries: List[Entry] = []
  for block in listing.split("\0\0") {
    if block == "" { continue }
    var entry: Entry = {}
    for field in block.split("\0") {
      if field == "" { continue }
      let space = field.find(" ")
      if space == null {
        entry[field] = ""
      } else {
        let at = space ?? 0
        entry[field.byte_slice(0, at)] = field.byte_slice(at + 1)
      }
    }
    entries += [entry]
  }
  Ok(entries)
}

# Whether two paths name one file; when either cannot be read, whether they are the same text.
proc same_file(left: Path, right: Path) -> Bool {
  match fs.stat(left, follow_symlinks: true) {
    Ok(a) => match fs.stat(right, follow_symlinks: true) {
      Ok(b) => a.dev == b.dev and a.ino == b.ino
      Err(_) => left.display() == right.display()
    }
    Err(_) => left.display() == right.display()
  }
}

proc resolved(path: Path) -> Path {
  match path.resolve() {
    Ok(found) => found
    Err(_) => path.normalize()
  }
}

pure parse_kind(text: Str) -> Kind {
  match text {
    "dir" => Dir
    "file" => File
    "symlink" => Link
    else => Other
  }
}

# The kind of the entry itself; a symlink is not followed, a missing path is Missing.
proc kind_at(path: Path) -> Result[Kind, Error] {
  match fs.stat(path, follow_symlinks: false) {
    Ok(found) => Ok(parse_kind(found.kind))
    Err(is NotFound) => Ok(Missing)
    Err(failure) => {
      if failure.errno == 20 { return Ok(Missing) }
      Err(failure)
    }
  }
}

proc resolve_worktree(path: Path, role: Str) -> Result[Worktree, Error] {
  let root = match path.resolve() {
    Ok(found) => found
    Err(failure) => { return Err(PrepareError.Failed(f"{role} {path.display()}: {failure.message}")) }
  }
  if kind_at(root)? != Dir { return Err(PrepareError.Failed(f"{role} {path.display()} is not a directory")) }
  let top = git_text(root, ["rev-parse", "--show-toplevel"])?
  if resolved(Path(top)).display() != root.display() {
    return Err(PrepareError.Failed(f"{role} {path.display()} is not a worktree root"))
  }
  let entries = worktree_entries(root)?
  for entry in entries {
    let name = entry.get("worktree") ?? ""
    if name == "" { continue }
    match Path(name).resolve() {
      Ok(found) => {
        if found.display() == root.display() {
          if "bare" in entry { return Err(PrepareError.Failed(f"{role} {path.display()} is a bare repository")) }
          return Ok(Worktree(root: root, entry: entry, entries: entries))
        }
      }
      Err(_) => {}
    }
  }
  Err(PrepareError.Failed(f"{role} {path.display()} is not a registered worktree"))
}

proc common_dir(root: Path) -> Result[Path, Error] {
  Ok(resolved(Path(git_text(root, ["rev-parse", "--path-format=absolute", "--git-common-dir"])?)))
}

proc find_source(destination: Path, source: Path?) -> Result[Source, Error] {
  let target = resolve_worktree(destination, "destination")?
  if "locked" in target.entry { return Err(PrepareError.Failed(f"destination {target.root.display()} is locked")) }
  if "prunable" in target.entry { return Err(PrepareError.Failed(f"destination {target.root.display()} is prunable")) }
  var primary: Path? = null
  for entry in target.entries {
    if (entry.get("worktree") ?? "") != "" and "bare" not in entry {
      primary = Path(entry.get("worktree") ?? "")
      break
    }
  }
  guard let first = primary else { return Err(PrepareError.Failed("repository has no primary checkout")) }
  if same_file(target.root, resolved(first)) {
    return Err(PrepareError.Failed(f"destination {target.root.display()} is the primary checkout, not a linked worktree"))
  }
  let given = match source {
    null => {
      match git(fs.cwd()?, ["rev-parse", "--show-toplevel"]) {
        Ok(top) => Path(top.decode_lossy().trim())
        Err(_) => { return Err(PrepareError.Failed("pass --source with the worktree to copy ignored state from")) }
      }
    }
    else => source ?? p"."
  }
  let origin = resolve_worktree(given, "source")?
  if same_file(origin.root, target.root) {
    return Err(PrepareError.Failed(f"source and destination are the same worktree: {origin.root.display()}"))
  }
  if common_dir(origin.root)?.display() != common_dir(target.root)?.display() {
    return Err(PrepareError.Failed(f"source {origin.root.display()} and destination {target.root.display()} are in different repositories"))
  }
  Ok(Source(source: origin.root, destination: target.root, worktrees: target.entries))
}

# The untracked files that the policy file lists.
proc ls_policy(root: Path) -> Result[List[Str], Error] {
  Ok(names(git(root, ["ls-files", "-z", "--others", "--ignored", f"--exclude-from={INCLUDE_FILE}"])?))
}

# The paths that Git's own ignore rules also select; git check-ignore exits 1 when it selects none.
proc check_ignored(root: Path, paths: List[Str]) -> Result[List[Str], Error] {
  if paths.len() == 0 { return Ok([]) }
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let temp = scratch.host_path()?
  let out = fp"{temp}/stdout"
  let err = fp"{temp}/stderr"
  let argv = ["git", "-c", "core.quotepath=false", "-C", root.display(), "check-ignore", "-z", "--stdin"]
  let overlay: Map[Bytes] = {GIT_OPTIONAL_LOCKS: bytes.from_text("0")}
  let input = bytes.from_text(paths.join("\0") + "\0")
  let status = process.run(process.command_argv("git", argv, env: overlay, stdin: input, stdout: out, stderr: err))?
  let code = status.shell_code()?
  if code != 0 and code != 1 {
    return Err(PrepareError.Failed(f"git check-ignore failed: {err.read_text()?.trim()}"))
  }
  if code == 1 { return Ok([]) }
  Ok(names(out.read_bytes()?))
}

pure trim_slashes(entry: Str) -> Str {
  var text = entry
  while text.ends_with("/") { text = text[0..text.byte_len() - 1] }
  text
}

# The leading directories of an entry, each with its trailing slash.
pure ancestors(entry: Str) -> List[Str] {
  let parts = trim_slashes(entry).split("/")
  var found: List[Str] = []
  var prefix = ""
  for index in range(parts.len() - 1) {
    prefix += parts[index] + "/"
    found += [prefix]
  }
  found
}

# Whether path is parent or lies below it, by whole components.
pure inside(path: Path, parent: Path) -> Bool {
  path.display() == parent.display() or path.starts_with(parent)
}

proc filter_worktrees(entries: List[Str], source: Path, worktrees: List[Entry], report: Report) -> Result[Filtered, Error] {
  var others: List[Path] = []
  for entry in worktrees {
    let name = entry.get("worktree") ?? ""
    if name == "" { continue }
    let path = resolved(Path(name))
    if same_file(path, source) or inside(source, path) { continue }
    others += [path]
  }
  var kept: List[Str] = []
  var state = report
  for entry in entries {
    let relative = trim_slashes(entry)
    let parts = relative.split("/")
    var unsafe = relative == "" or relative.starts_with("/")
    for part in parts {
      if part == "" or part == "." or part == ".." { unsafe = true }
    }
    if unsafe {
      state = skip(state, entry, Unsafe)
      continue
    }
    if ".git" in parts {
      state = skip(state, entry, Metadata)
      continue
    }
    let path = fp"{source}/{relative}"
    let location = resolved(path.parent()) / path.name()
    var reason: Skip? = null
    for other in others {
      if inside(location, other) {
        reason = Inside(other.display())
        break
      }
      if inside(other, location) {
        reason = Contains(other.display())
        break
      }
    }
    match reason {
      null => { kept += [entry] }
      else => { state = skip(state, entry, reason ?? Unsafe) }
    }
  }
  Ok(Filtered(kept: kept, report: state))
}

# Every tracked path of a worktree and each directory above it.
proc tracked_paths(root: Path) -> Result[Map[Bool], Error] {
  var paths: Map[Bool] = {}
  for name in names(git(root, ["ls-files", "-z", "--cached"])?) {
    paths[name] = true
    for parent in ancestors(name) { paths[parent] = true }
  }
  Ok(paths)
}

# Whether an entry may be placed: its leading directories must be directories or absent and
# untracked, and the entry itself must be absent and untracked.
proc decide(entry: Str, tracked: Map[Bool], destination: Path) -> Result[Verdict, Error] {
  for parent in ancestors(entry) {
    let kind = kind_at(fp"{destination}/{trim_slashes(parent)}")?
    let bare = trim_slashes(parent)
    if kind == Missing {
      if parent in tracked { return Ok(Verdict(place: false, skip: Tracked(bare))) }
      continue
    }
    if kind != Dir { return Ok(Verdict(place: false, skip: NotDirectory(bare))) }
  }
  if kind_at(fp"{destination}/{trim_slashes(entry)}")? != Missing { return Ok(Verdict(place: false, skip: Exists)) }
  if entry in tracked { return Ok(Verdict(place: false, skip: Tracked(entry))) }
  Ok(Verdict(place: true, skip: null))
}

proc policy_fallback(policy: Path) -> Result[Fallback, Error] {
  var found: List[Fallback] = []
  for raw in policy.read_text()?.split("\n") {
    let text = raw.trim()
    if !text.starts_with(COPY_DIRECTIVE) { continue }
    let value = match text.byte_slice(COPY_DIRECTIVE.byte_len()).trim() {
      "always" => Always
      "never" => Never
      else => { return Err(PrepareError.Failed(f"{policy.display()}: expected 'always' or 'never' after '{COPY_DIRECTIVE}'")) }
    }
    if value not in found { found += [value] }
  }
  if found.len() > 1 { return Err(PrepareError.Failed(f"{policy.display()}: conflicting {COPY_DIRECTIVE} directives")) }
  if found.len() == 1 { return Ok(found[0]) }
  Ok(Never)
}

pure temp_name(entry: Str) -> Str {
  TEMP_PREFIX + bytes.from_text(entry).sha256().hex()[0..16]
}

# Filesystem

# Removes a file, symlink or directory tree. A directory is made owner-writable first, so one that
# was given its source's mode is still removable.
proc remove_tree(path: Path) -> Result[Unit, Error] {
  if kind_at(path)? == Dir {
    match path.chmod(fs.stat(path)?.mode.bit_and(0o7777).bit_or(0o700)) {
      Ok(_) => {}
      Err(_) => {}
    }
    for child in fs.children(path)? { remove_tree(child.path)? }
  }
  path.remove()
}

# Creates one directory owner-private from the start, and keeps the set-group-ID bit that mkdir(2)
# gives a directory made inside a set-group-ID parent.
proc private_dir(path: Path) -> Result[Unit, Error] {
  let parent = path.parent()
  let root = fs.open_root(parent)?
  root.mkdir(Path(path.name()).require(RelPath)?, mode: 0o700)?
  if fs.stat(parent)?.mode.bit_and(0o2000) != 0 { path.chmod(0o2700)? }
  Ok()
}

# Creates each missing directory of relative below root, private to the owner; an existing
# directory is kept and anything else in the way is an error.
proc ensure_dirs(root: Path, relative: Str) -> Result[Unit, Error] {
  if relative == "" { return Ok() }
  var current = root
  for part in relative.split("/") {
    current = fp"{current}/{part}"
    let kind = kind_at(current)?
    if kind == Missing {
      match private_dir(current) {
        Ok(_) => {}
        Err(failure) => {
          if kind_at(current)? != Dir { return Err(failure) }
        }
      }
    } else if kind != Dir {
      return Err(PrepareError.Failed(f"{current.display()} is not a directory"))
    }
  }
  Ok()
}

pure identity(found: Stat) -> Identity {
  Identity(dev: found.dev, ino: found.ino, size: found.size, mtime_ns: found.mtime_ns, ctime_ns: found.ctime_ns)
}

# Whether two observations of one path differ in identity, size, or modification or change time.
pure unstable(before: Identity, after: Identity) -> Bool {
  before.dev != after.dev or before.ino != after.ino or before.size != after.size or before.mtime_ns != after.mtime_ns or before.ctime_ns != after.ctime_ns
}

## Observes path now.
export proc observe(path: Path) -> Result[Identity, Error] {
  Ok(identity(fs.stat(path)?))
}

## Fails with Changed when path no longer matches an earlier observation.
export proc stable(before: Identity, path: Path) -> Result[Unit, Error] {
  if unstable(before, observe(path)?) { return Err(PrepareError.Changed("source changed during preparation")) }
  Ok()
}

# Whether an errno from a clone means this file system or volume cannot clone, on this host.
# Linux reports ENOTSUP/EOPNOTSUPP as 95, EINVAL 22, EXDEV 18 and ENOSYS 38; macOS reports ENOTSUP
# as 45, EOPNOTSUPP 102, EINVAL 22, EXDEV 18 and ENOSYS 78.
proc cannot_clone(code: Int?) -> Result[Bool, Error] {
  guard let number = code else { return Ok(false) }
  let known = if system.uname()?.sysname == "Darwin" { [45, 102, 22, 18, 78] } else { [95, 22, 18, 38] }
  Ok(number in known)
}

# Gives destination its source's permission bits and access and modification times.
proc copy_stat(source: Stat, destination: Path) -> Result[Unit, Error] {
  destination.chmod(source.mode.bit_and(0o7777))?
  fs.set_times(destination, atime_ns: source.atime_ns, mtime_ns: source.mtime_ns)
}

# Clones one regular file to a new destination, or copies its bytes when allowed, then proves
# that the source did not change meanwhile.
proc clone_regular_file(source: Path, destination: Path, fallback: Fallback) -> Result[Placed, Error] {
  let before = fs.stat(source)?
  if parse_kind(before.kind) != File { return Err(PrepareError.Special()) }
  let policy = match fallback {
    Always => "auto"
    Never => "always"
  }
  let method = match fs.copy_file(source, destination, reflink: policy, overwrite: false, mode: 0o600) {
    Ok(done) => if done.method == "clone" { Cloned } else { Copied }
    Err(failure) => {
      if cannot_clone(failure.errno)? { return Err(PrepareError.Unsupported(failure.message)) }
      return Err(failure)
    }
  }
  copy_stat(before, destination)?
  stable(identity(before), source)?
  if fs.stat(destination)?.size != before.size { return Err(PrepareError.Failed(f"{destination.display()} has the wrong size")) }
  Ok(Placed(method: method, size: before.size))
}

proc clone_symlink(source: Path, destination: Path) -> Result[Placed, Error] {
  let before = fs.stat(source)?
  let target = source.readlink()?
  destination.symlink(to: target)?
  if source.readlink()?.display() != target.display() { return Err(PrepareError.Changed("source changed during preparation")) }
  stable(identity(before), source)?
  # A link's own times are best effort: not every file system can set them.
  match fs.set_times(destination, atime_ns: before.atime_ns, mtime_ns: before.mtime_ns) {
    Ok(_) => {}
    Err(_) => {}
  }
  Ok(Placed(method: Cloned, size: 0))
}

# Fails with Interrupted once a captured SIGINT or SIGTERM is pending. Without capture none can be.
proc check_interrupt() -> Result[Unit, Error] {
  match unix.take_signals() {
    Ok(pending) => {
      if pending.len() > 0 { return Err(PrepareError.Interrupted(pending[0])) }
      Ok()
    }
    Err(_) => Ok()
  }
}

proc clone_children(source: Path, destination: Path, fallback: Fallback, display: Str, walk: Walk) -> Result[Walk, Error] {
  let before = identity(fs.stat(source)?)
  var state = walk
  var children = [child for child in fs.children(source)?]
  children = children |> sort-by .name
  for child in children {
    check_interrupt()?
    let shown = f"{trim_slashes(display)}/{child.name}"
    let found = match fs.stat(child.path) {
      Ok(info) => info
      Err(is NotFound) => { return Err(PrepareError.Changed(f"{shown} disappeared during preparation")) }
      Err(failure) => { return Err(failure) }
    }
    let target = fp"{destination}/{child.name}"
    if child.name == ".git" {
      state = skipping(state, skip(state.report, shown, Metadata))
      continue
    }
    match parse_kind(found.kind) {
      Dir => {
        private_dir(target)?
        state = clone_children(child.path, target, fallback, shown, state)?
        stable(identity(found), child.path)?
        copy_stat(found, target)?
      }
      File => { state = tally(state, clone_regular_file(child.path, target, fallback)?) }
      Link => { state = tally(state, clone_symlink(child.path, target)?) }
      else => { state = skipping(state, skip(state.report, shown, Special)) }
    }
  }
  stable(before, source)?
  Ok(state)
}

proc clone_tree(source: Path, destination: Path, fallback: Fallback, report: Report, display: Str) -> Result[Report, Error] {
  let before = fs.stat(source)?
  if parse_kind(before.kind) != Dir { return Err(PrepareError.Special()) }
  private_dir(destination)?
  let done = clone_children(source, destination, fallback, display, new_walk(report))?
  stable(identity(before), source)?
  copy_stat(before, destination)?
  Ok(with_walk(done.report, done))
}

# Removes the temporary sibling an interrupted run left for entry, when its parent directories exist.
proc clear_entry_leftover(destination: Path, entry: Str) -> Result[Unit, Error] {
  let parts = trim_slashes(entry).split("/")
  var current = destination
  for index in range(parts.len() - 1) {
    current = fp"{current}/{parts[index]}"
    if kind_at(current)? != Dir { return Ok() }
  }
  remove_tree(fp"{current}/{temp_name(entry)}")
}

# Builds entry beside its final name; the caller publishes it.
proc stage_entry(origin: Path, temporary: Path, entry: Str, fallback: Fallback, report: Report) -> Result[Report, Error] {
  match kind_at(origin)? {
    File => Ok(with_walk(report, tally(new_walk(report), clone_regular_file(origin, temporary, fallback)?)))
    Link => Ok(with_walk(report, tally(new_walk(report), clone_symlink(origin, temporary)?)))
    Dir => clone_tree(origin, temporary, fallback, report, entry)
    else => Err(PrepareError.Special())
  }
}

# Renames temporary to target unless target appeared meanwhile.
proc publish(temporary: Path, target: Path) -> Result[Unit, Error] {
  match fs.rename_noreplace(temporary, target) {
    Ok(_) => Ok()
    Err(failure) => {
      if failure.errno == EEXIST { return Err(PrepareError.Exists()) }
      Err(failure)
    }
  }
}

# Records what became of one staged entry. Only an interrupt is an error here.
proc settle(entry: Str, before: Report, attempt: Result[Report, Error]) -> Result[Report, Error] {
  match attempt {
    Ok(state) => Ok(state)
    Err(PrepareError.Interrupted {signal: name}) => Err(PrepareError.Interrupted(name))
    Err(PrepareError.Unsupported {..}) => Ok(skip(before, entry, Unavailable))
    Err(PrepareError.Special {..}) => Ok(skip(before, entry, Special))
    Err(failure) => Ok(fail(before, entry, failure.message))
  }
}

# Places one entry atomically through a temporary sibling that is always removed afterwards.
proc place_entry(source: Path, destination: Path, entry: Str, fallback: Fallback, report: Report) -> Result[Report, Error] {
  let relative = trim_slashes(entry)
  let parts = relative.split("/")
  let target = fp"{destination}/{relative}"
  let temporary = fp"{target.parent()}/{temp_name(entry)}"
  let staged = match ensure_dirs(destination, parts[0..parts.len() - 1].join("/")) {
    Ok(_) => stage_entry(fp"{source}/{relative}", temporary, entry, fallback, report)
    Err(failure) => Err(failure)
  }
  let published = match staged {
    Ok(state) => match publish(temporary, target) {
      Ok(_) => Ok(state)
      Err(PrepareError.Exists {..}) => Ok(skip(state, entry, Exists))
      Err(failure) => Err(failure)
    }
    Err(failure) => Err(failure)
  }
  let leftover: Str? = match remove_tree(temporary) {
    Ok(_) => null
    Err(failure) => failure.message
  }
  let settled = settle(entry, report, published)?
  match leftover {
    null => Ok(settled)
    else => Ok(fail(settled, entry, f"could not remove temporary file: {leftover ?? ""}"))
  }
}

## Seeds destination from source. Returns 0 when prepared, entries skipped or not, and 1 when an
## entry failed.
export proc prepare(destination: Path, source: Path?, copy_fallback: Fallback?) -> Result[Int, Error] {
  let found = find_source(destination, source)?
  let policy = fp"{found.source}/{INCLUDE_FILE}"
  let kind = kind_at(policy)?
  if kind == Missing { return Ok(0) }
  if kind != File { return Err(PrepareError.Failed(f"{policy.display()} is not a regular file")) }
  let fallback = match copy_fallback {
    null => policy_fallback(policy)?
    else => copy_fallback ?? Never
  }
  let listed = filter_worktrees(check_ignored(found.source, ls_policy(found.source)?)?, found.source, found.worktrees, new_report())?
  var report = listed.report
  var tracked = tracked_paths(found.source)?
  for {key, value} in tracked_paths(found.destination)? { tracked[key] = value }
  for entry in listed.kept {
    check_interrupt()?
    clear_entry_leftover(found.destination, entry)?
    let verdict = decide(entry, tracked, found.destination)?
    match verdict.skip {
      null => { report = place_entry(found.source, found.destination, entry, fallback, report)? }
      else => { report = skip(report, entry, verdict.skip ?? Exists) }
    }
  }
  summary(report)
  Ok(if report.failed > 0 { 1 } else { 0 })
}
