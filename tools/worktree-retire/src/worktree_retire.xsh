##! Remove a lane worktree under .work/wt only when its work is safely integrated.

## Raised when a worktree is kept; the message is the reason printed on standard error.
export error Retire = Kept

type Run = {code: Int, out: Str, err: Str}
type Entry = Map[Str]
type Lane = {primary: Path, entry: Entry}
type Proof = {ref: Str, oid: Str}
type Submodule = {checkout: Path, common: Path}
type Submodules = {found: List[Submodule], ignored: List[Str]}
# https://bford.info/cachedir/: a directory whose CACHEDIR.TAG starts with this holds only regenerable data.
const CACHE_SIGNATURE = "Signature: 8a477f597d28d172789f06886806bc55"
type Gitdirs = {gitdir: Path, common: Path}
type Verdict = {kind: Str?, into: Str, rev: Str}

pure keep(message: Str) -> Retire {
  Retire.Kept(message)
}

pure same_path(left: Path, right: Path) -> Bool {
  left.normalize().display() == right.normalize().display()
}

pure under(lane_path: Path, base: Path) -> Bool {
  lane_path.normalize().starts_with(base.normalize())
}

proc stat_kind(lane_path: Path, follow: Bool) -> Result[Str?, Error] {
  match fs.stat(lane_path, follow_symlinks: follow) {
    Ok(info) => Ok(info.kind)
    Err(is NotFound) => Ok(null)
    Err(failure) => Err(failure)
  }
}

proc followed_dir(lane_path: Path) -> Bool {
  match stat_kind(lane_path, true) {
    Ok(kind) => kind == "dir"
    Err(_) => false
  }
}

proc followed_exists(lane_path: Path) -> Bool {
  match stat_kind(lane_path, true) {
    Ok(kind) => kind != null
    Err(_) => false
  }
}

proc git_in(cwd: Path, args: List[Str]) -> Result[Run, Error] {
  let argv = ["--no-replace-objects", "-C", cwd.display()] + args
  let found = env ({GIT_OPTIONAL_LOCKS: "0"}) { run.capture --text git @argv }?
  Ok(Run(code: found.status.shell_code()?, out: found.stdout, err: found.stderr))
}

proc git_out(cwd: Path, args: List[Str]) -> Result[Str, Error] {
  let result = git_in(cwd, args)?
  if result.code != 0 { return Err(keep(f"git {args.join(" ")} failed: {result.err.trim()}")) }
  Ok(result.out)
}

proc git_feed(cwd: Path, args: List[Str], input: Str) -> Result[Run, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let temp = scratch.host_path()?
  let out = fp"{temp}/stdout"
  let err = fp"{temp}/stderr"
  let argv = ["git", "--no-replace-objects", "-C", cwd.display()] + args
  let overlay: Map[Bytes] = {GIT_OPTIONAL_LOCKS: bytes.from_text("0")}
  let status = process.run(process.command_argv("git", argv, env: overlay, stdin: bytes.from_text(input), stdout: out, stderr: err))?
  Ok(Run(code: status.shell_code()?, out: out.read_text()?, err: err.read_text()?))
}

pure chomp(text: Str) -> Str {
  if text.ends_with("\n") { text[0..text.byte_len() - 1] } else { text }
}

pure drop_prefix(text: Str, prefix: Str) -> Str {
  if text.starts_with(prefix) { text.byte_slice(prefix.byte_len()) } else { text }
}

proc soft_resolve(lane_path: Path) -> Path {
  match lane_path.resolve() {
    Ok(found) => found
    Err(_) => lane_path.normalize()
  }
}

proc worktree_entries(cwd: Path) -> Result[List[Entry], Error] {
  let listing = git_out(cwd, ["worktree", "list", "--porcelain", "-z"])?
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

proc registered_lane(lane_path: Path, caller: Path) -> Result[Lane, Error] {
  if under(caller, lane_path) { return Err(keep(f"refusing {lane_path}: current directory is inside the worktree")) }
  let entries = worktree_entries(lane_path)?
  if entries.len() == 0 or "bare" in entries[0] { return Err(keep(f"refusing {lane_path}: repository has no primary checkout")) }
  let primary = soft_resolve(Path(entries[0].get("worktree") ?? ""))
  if same_path(lane_path, primary) { return Err(keep(f"refusing {lane_path}: primary checkout")) }
  let common = Path(chomp(git_out(lane_path, ["rev-parse", "--path-format=absolute", "--git-common-dir"])?))
  if !same_path(soft_resolve(common), fp"{primary}/.git") {
    return Err(keep(f"refusing {lane_path}: Git common directory is outside the primary checkout's .git"))
  }
  if !same_path(lane_path.parent(), fp"{primary}/.work/wt") {
    return Err(keep(f"refusing {lane_path}: lane worktrees live directly under {primary}/.work/wt/"))
  }
  let top = chomp(git_out(lane_path, ["rev-parse", "--show-toplevel"])?)
  if !same_path(Path(top), lane_path) { return Err(keep(f"refusing {lane_path}: expected the Git worktree root")) }
  for entry in entries[1..] {
    if (entry.get("worktree") ?? "") == lane_path.display() and "prunable" not in entry and "HEAD" in entry {
      return Ok(Lane(primary: primary, entry: entry))
    }
  }
  Err(keep(f"refusing {lane_path}: expected a registered lane worktree root"))
}

proc native_only() -> Bool {
  let parent = env.get("USR_NATIVE_PARENT") ?? ""
  let devin = env.get("DEVIN_SESSION_ID") ?? ""
  let flag = env.get("USR_DEVIN_NATIVE") ?? ""
  let agent = env.get("AI_AGENT") ?? ""
  parent != "" or flag == "1" or devin != "" or DEVIN_AGENT.matches(agent)
}

const DEVIN_AGENT = rx"^devin_.+_agent$"

proc lease_session(lease: Path) -> Str? {
  let text = match fp"{lease}/owner.json".read_text() {
    Ok(found) => found
    Err(_) => { return null }
  }
  let decoded = match json.decode(text) {
    Ok(found) => found
    Err(_) => { return null }
  }
  let table = match decoded.require(Map[Any]) {
    Ok(found) => found
    Err(_) => { return null }
  }
  let candidate = match (table.get("session_id") ?? null).require(Str) {
    Ok(found) => found
    Err(_) => { return null }
  }
  if candidate.starts_with("usrw_") and candidate.byte_len() == 41 { candidate } else { null }
}

proc reported_state(output: Str) -> Str? {
  let decoded = match json.decode(output) {
    Ok(found) => found
    Err(_) => { return null }
  }
  let table = match decoded.require(Map[Any]) {
    Ok(found) => found
    Err(_) => { return null }
  }
  let raw = if "execution_state" in table { table.get("execution_state") ?? null } else { table.get("state") ?? null }
  match raw.require(Str) {
    Ok(text) => if text != "" { text } else { null }
    Err(_) => null
  }
}

proc check_bridge_lease(primary: Path, lane_path: Path) -> Result[Unit, Error] {
  let state = fp"{primary}/.work/worker-bridge"
  let digest = bytes.from_text(lane_path.display()).sha256().hex()
  let lease = fp"{state}/.active-worktree-{digest}"
  guard let state_kind = stat_kind(state, false)? else { return Ok() }
  if state_kind != "dir" { return Err(keep(f"kept {lane_path}: cannot verify bridge leases at {state}")) }
  guard let _ = stat_kind(lease, false)? else { return Ok() }
  guard let session = lease_session(lease) else {
    return Err(keep(f"kept {lane_path}: active or unknown bridge lease at {lease}"))
  }
  let head = f"kept {lane_path}: active bridge lease at {lease} for session {session}"
  if native_only() {
    return Err(keep(f"{head}; native-only session cannot inspect it; inspect and settle the lease from an authorized bridge-capable session before retrying"))
  }
  let bridge = match process.which("subagent-bridge") {
    Ok(found) => found
    Err(_) => { return Err(keep(f"{head}; bridge unavailable (subagent-bridge not on PATH)")) }
  }
  let inspected = env ({GIT_OPTIONAL_LOCKS: "0"}) {
    run.capture --text --timeout=30s $bridge inspect $primary $session
  }
  let finished = match inspected {
    Ok(found) => found
    Err(failure) => { return Err(keep(f"{head}; bridge unavailable ({failure.message})")) }
  }
  let reported = reported_state(finished.stdout)
  if stat_kind(lease, false)? == null { return Ok() }
  let code = finished.status.shell_code()?
  if code != 0 and reported == null {
    let detail = if finished.stderr.trim() != "" { finished.stderr.trim() } else { f"exit {code}" }
    return Err(keep(f"{head}; bridge unavailable ({detail})"))
  }
  guard let state_name = reported else { return Err(keep(f"{head} (state unknown)")) }
  Err(keep(f"{head} (state {state_name})"))
}

proc gitlinks(cwd: Path) -> Result[List[List[Str]], Error] {
  let listing = git_out(cwd, ["ls-files", "-s", "-z"])?
  var found: List[List[Str]] = []
  for block in listing.split("\0") {
    if block == "" { continue }
    let tab = block.find("\t")
    guard let at = tab else { continue }
    let meta = block.byte_slice(0, at).split(" ", 2)
    if meta.len() != 3 { continue }
    if meta[0] == "160000" { found += [[meta[1], block.byte_slice(at + 1)]] }
  }
  Ok(found)
}

proc submodule_gitdirs(sub: Path) -> Result[Gitdirs?, Error] {
  let probe = git_in(sub, ["rev-parse", "--path-format=absolute", "--git-dir", "--git-common-dir"])?
  if probe.code != 0 { return Ok(null) }
  let lines = probe.out.lines()
  if lines.len() != 2 or lines[0] == "" or lines[1] == "" { return Ok(null) }
  Ok(Gitdirs(gitdir: Path(lines[0]), common: Path(lines[1])))
}

proc submodule_survives(common: Path, head: Str) -> Result[Bool, Error] {
  let refs = git_in(common, ["for-each-ref", f"--contains={head}", "--format=%(refname)", "refs/heads", "refs/tags", "refs/remotes"])?
  if refs.code != 0 { return Err(keep(f"could not verify submodule refs: {refs.err.trim()}")) }
  Ok(refs.out.trim() != "")
}

# The contract makes a checkout's own .work/ disposable, unless it holds further worktrees.
proc review_needed(lane_path: Path, ignored: List[Str]) -> Result[List[Str], Error] {
  let nested = fp"{lane_path}/.work/wt"
  if followed_dir(nested) and !fs.children(nested)?.collect().is_empty() { return Ok(ignored) }
  Ok([name for name in ignored if name != ".work/"])
}

proc tagged_cache(directory: Path) -> Bool {
  let tag = fp"{directory}/CACHEDIR.TAG"
  match stat_kind(tag, false) {
    Ok(kind) => {
      if kind != "file" { return false }
      match tag.read_text() {
        Ok(text) => text.starts_with(CACHE_SIGNATURE)
        Err(_) => false
      }
    }
    Err(_) => false
  }
}

# .work/ stays listed even when tagged: review_needed decides, because it can hold worktrees.
proc ignored_paths(cwd: Path) -> Result[List[Str], Error] {
  let listing = git_out(cwd, ["status", "--porcelain", "--ignored=matching", "--untracked-files=all"])?
  let ignored = [line.byte_slice(3) for line in listing.lines() if line.starts_with("!! ")]
  Ok([name for name in ignored if name == ".work/" or !name.ends_with("/") or !tagged_cache(fp"{cwd}/{name}")])
}

proc collect_submodule_worktrees(lane_path: Path) -> Result[Submodules, Error] {
  var collected: List[Submodule] = []
  var notices: List[Str] = []
  for link in gitlinks(lane_path)? {
    let rel = link[1]
    let sub = fp"{lane_path}/{rel}"
    if !followed_exists(fp"{sub}/.git") { continue }
    guard let dirs = submodule_gitdirs(sub)? else { continue }
    if same_path(soft_resolve(dirs.gitdir), soft_resolve(dirs.common)) {
      return Err(keep(f"kept {lane_path}: submodule {rel} has its own standalone repository at {dirs.gitdir}; removing the lane could destroy that repository"))
    }
    if followed_dir(fp"{dirs.gitdir}/modules") {
      return Err(keep(f"kept {lane_path}: submodule {rel} contains nested modules at {dirs.gitdir}/modules; removing the lane could destroy that repository"))
    }
    let resolved = soft_resolve(sub)
    var matched: Entry? = null
    for entry in worktree_entries(dirs.common)? {
      if "prunable" in entry or "HEAD" not in entry { continue }
      if same_path(soft_resolve(Path(entry.get("worktree") ?? "")), resolved) {
        matched = entry
        break
      }
    }
    guard let match_entry = matched else {
      return Err(keep(f"kept {lane_path}: submodule {rel} worktree at {sub} is not a registered linked worktree"))
    }
    if "locked" in match_entry { return Err(keep(f"kept {lane_path}: submodule {rel} worktree is locked")) }
    if git_out(sub, ["status", "--porcelain", "--untracked-files=all"])?.trim() != "" {
      return Err(keep(f"kept {lane_path}: submodule {rel} has uncommitted or untracked files"))
    }
    let ignored = ignored_paths(sub)?
    if ignored.len() > 0 {
      notices += [f"kept {lane_path}: submodule {rel} has ignored files, pass --discard-ignored: " + ignored.join(", ")]
    }
    for nested in gitlinks(sub)? {
      if submodule_gitdirs(fp"{sub}/{nested[1]}")? != null {
        return Err(keep(f"kept {lane_path}: submodule {rel} contains nested submodule {nested[1]}; refusing"))
      }
    }
    let head = match_entry.get("HEAD") ?? ""
    let branch = match_entry.get("branch") ?? ""
    if branch == "" and !submodule_survives(dirs.common, head)? {
      return Err(keep(f"kept {lane_path}: submodule {rel} detached HEAD {head[0..12]} has no surviving branch, tag or remote-tracking ref"))
    }
    collected += [Submodule(checkout: resolved, common: dirs.common)]
  }
  Ok(Submodules(found: collected, ignored: notices))
}

proc is_ancestor(cwd: Path, before: Str, after: Str) -> Result[Bool, Error] {
  let result = git_in(cwd, ["merge-base", "--is-ancestor", before, after])?
  if result.code != 0 and result.code != 1 { return Err(keep(f"could not verify commit ancestry: {result.err.trim()}")) }
  Ok(result.code == 0)
}

proc surviving_ref(primary: Path, revision: Str, branch: Str) -> Result[Proof?, Error] {
  let refs = git_out(primary, ["for-each-ref", f"--contains={revision}", "--format=%(refname) %(objectname) %(symref)",
                              "refs/heads", "refs/tags", "refs/remotes"])?
  for line in refs.split("\n") {
    if line == "" { continue }
    let parts = line.split(" ", 2)
    if parts[0] != branch and parts[2] == "" { return Ok(Proof(ref: parts[0], oid: parts[1])) }
  }
  Ok(null)
}

proc survives_removal(primary: Path, lane_path: Path, revision: Str, branch: Str) -> Result[Bool, Error] {
  if surviving_ref(primary, revision, branch)? != null { return Ok(true) }
  for entry in worktree_entries(primary)? {
    let where = entry.get("worktree") ?? ""
    if where == lane_path.display() or "prunable" in entry or "HEAD" not in entry or "detached" not in entry { continue }
    if followed_dir(Path(where)) and is_ancestor(primary, revision, entry.get("HEAD") ?? "")? { return Ok(true) }
  }
  Ok(false)
}

proc tree_changes(cwd: Path, base: Str, revision: Str) -> Result[Map[Str], Error] {
  let listing = git_out(cwd, ["diff-tree", "-r", "--raw", "--no-abbrev", "--no-renames", "--no-commit-id",
                          "--ignore-submodules=none", "-z", base, revision, "--"])?
  let fields = listing.split("\0")
  let count = fields.len() - 1
  if count % 2 != 0 { return Err(keep("zip() argument 2 is longer than argument 1")) }
  var changes: Map[Str] = {}
  for index in range(count / 2) {
    changes[fields[index * 2 + 1]] = fields[index * 2]
  }
  Ok(changes)
}

proc path_list(output: Str) -> List[Str] {
  let fields = output.split("\0")
  fields[0..fields.len() - 1]
}

proc overwritten_after_pick(lane_path: Path, base: Str, head: Str, into: Str) -> Result[Bool, Error] {
  let lane_paths = path_list(git_out(lane_path, ["diff", "--name-only", "--no-renames", "-z", base, head, "--"])?)
  var picked: List[Str] = []
  var later: List[Str] = []
  let log = git_out(lane_path, ["log", "--right-only", "--cherry-mark", "--no-merges", "--format=%m %H", f"{head}...{into}"])?
  for line in log.lines() {
    let parts = line.split(" ", 1)
    if parts.len() != 2 { continue }
    if parts[0] == "=" { picked += [parts[1]] } else if parts[0] == ">" { later += [parts[1]] }
  }
  for commit in later {
    let touched = path_list(git_out(lane_path, ["diff-tree", "-r", "--root", "--no-commit-id", "--name-only", "--no-renames", "-z", commit])?)
    var shared = false
    for name in touched {
      if name in lane_paths { shared = true }
    }
    if !shared { continue }
    for pick in picked {
      if is_ancestor(lane_path, pick, commit)? { return Ok(true) }
    }
  }
  Ok(false)
}

proc integrated(lane_path: Path, head: Str, into: Str) -> Result[Str?, Error] {
  if is_ancestor(lane_path, head, into)? { return Ok("ancestor") }
  if git_out(lane_path, ["rev-list", "--merges", f"{into}..{head}"])?.trim() != "" { return Ok(null) }
  let bases = git_in(lane_path, ["merge-base", "--all", head, into])?
  if bases.code == 1 { return Ok(null) }
  if bases.code != 0 { return Err(keep(f"could not find a shared base: {bases.err.trim()}")) }
  if bases.out.lines().len() != 1 { return Ok(null) }
  let base = bases.out.trim()
  let lane_changes = tree_changes(lane_path, base, head)?
  let dest_changes = tree_changes(lane_path, base, into)?
  var covered = lane_changes.len() > 0
  for {key: name, value: change} in lane_changes {
    if name not in dest_changes or (dest_changes.get(name) ?? "") != change { covered = false }
  }
  if covered { return Ok("patch-equivalent") }
  let cherry = git_out(lane_path, ["cherry", into, head])?.lines()
  var all_equal = cherry.len() > 0
  for line in cherry {
    if !line.starts_with("- ") { all_equal = false }
  }
  if all_equal and !overwritten_after_pick(lane_path, base, head, into)? { return Ok("equal-patch") }
  Ok(null)
}

proc delete_branch(primary: Path, lane_path: Path, branch: Str, head: Str, into: Str, dry_run: Bool) -> Result[Str, Error] {
  let name = drop_prefix(branch, "refs/heads/")
  let kept = if dry_run { "would keep" } else { "kept" }
  for entry in worktree_entries(primary)? {
    if (entry.get("branch") ?? "") == branch and (entry.get("worktree") ?? "") != lane_path.display() {
      return Ok(f"{kept} branch {name} (checked out in another worktree)")
    }
  }
  guard let proof = surviving_ref(primary, into, branch)? else { return Ok(f"{kept} branch {name} (no surviving integration ref)") }
  if dry_run { return Ok(f"would delete branch {name}") }
  let script = f"option no-deref\nverify {proof.ref} {proof.oid}\noption no-deref\ndelete {branch} {head}\n"
  let result = git_feed(primary, ["update-ref", "--stdin"], script)?
  if result.code != 0 { return Ok(f"kept branch {name} (could not delete it: {result.err.trim()})") }
  Ok(f"deleted branch {name}")
}

pure octal(mode: Int) -> Str {
  f"{mode / 64 % 8}{mode / 8 % 8}{mode % 8}"
}

proc blocked_paths(root: Path, euid: Int) -> Result[List[Str], Error] {
  if euid == 0 { return Ok([]) }
  var blocked: List[Str] = []
  var pending = [root]
  while pending.len() > 0 {
    let current = pending[pending.len() - 1]
    pending = pending[0..pending.len() - 1]
    let info = match fs.stat(current, follow_symlinks: false) {
      Ok(found) => found
      Err(failure) => {
        blocked += [f"{current} ({failure.message})"]
        continue
      }
    }
    if info.uid != euid { blocked += [f"{current} (owned by uid {info.uid})"] }
    if info.kind != "dir" { continue }
    let owner_rwx = info.mode / 64 % 8 == 7
    if info.uid == euid and !owner_rwx { blocked += [f"{current} (mode {octal(info.mode % 512)} lacks owner rwx)"] }
    match fs.children(current) {
      Ok(rows) => {
        for row in rows { pending += [row.path] }
      }
      Err(failure) => {
        if info.uid == euid and owner_rwx { blocked += [f"{current} ({failure.message})"] }
      }
    }
  }
  Ok(blocked |> sort())
}

const SHELL_SAFE = rx"^[A-Za-z0-9@%+=:,./-]+$"

pure shell_quote(text: Str) -> Str {
  if text == "" { return "''" }
  if SHELL_SAFE.matches(text) { return text }
  "'" + text.replace("'", with: "'\"'\"'") + "'"
}

proc unremovable_message(lane_path: Path, blocked: List[Str], euid: Int) -> Result[Str, Error] {
  let shown = blocked[0..if blocked.len() > 10 { 10 } else { blocked.len() }].join(", ")
  let more = if blocked.len() > 10 { f" and {blocked.len() - 10} more" } else { "" }
  let target = shell_quote(lane_path.display())
  let gid = user.current()?.gid
  Ok(f"kept {lane_path}: {blocked.len()} path(s) cannot be deleted by uid {euid}, so nothing was removed: {shown}{more}. Make them removable, then rerun: chmod -R u+rwX {target} for read-only paths; for paths owned by another uid (such as root-owned container output) docker run --rm -v {target}:/fix alpine chown -R {euid}:{gid} /fix")
}

proc leftover_gitdir(lane_path: Path) -> Result[Path?, Error] {
  let gitfile = fp"{lane_path}/.git"
  guard let kind = stat_kind(gitfile, false)? else { return Ok(null) }
  if kind != "file" { return Ok(null) }
  let text = match gitfile.read_text() {
    Ok(found) => found
    Err(_) => { return Ok(null) }
  }
  if !text.starts_with("gitdir: ") or text.split("\n").len() > 2 { return Ok(null) }
  let target = text.byte_slice(8).trim()
  if target.starts_with("/") { Ok(Path(target).normalize()) } else { Ok(fp"{lane_path}/{target}".normalize()) }
}

proc half_removed_primary(lane_path: Path) -> Result[Path?, Error] {
  let primary = lane_path.parent().parent().parent()
  if lane_path.parent().name() != "wt" or lane_path.parent().parent().name() != ".work" or !followed_dir(fp"{primary}/.git") { return Ok(null) }
  guard let gitdir = leftover_gitdir(lane_path)? else { return Ok(null) }
  let resolved = soft_resolve(primary)
  if !same_path(gitdir.parent(), fp"{resolved}/.git/worktrees") or followed_exists(gitdir) { return Ok(null) }
  let entries = worktree_entries(primary)?
  if entries.len() == 0 or "bare" in entries[0] { return Ok(null) }
  if !same_path(soft_resolve(Path(entries[0].get("worktree") ?? "")), resolved) { return Ok(null) }
  for entry in entries {
    if same_path(soft_resolve(Path(entry.get("worktree") ?? "")), lane_path) { return Ok(null) }
  }
  Ok(primary)
}

proc finish_half_removed(lane_path: Path, dry_run: Bool, euid: Int) -> Result[List[Str], Error] {
  var stale: List[Str] = []
  for row in fs.walk(lane_path, gitignore: false, hidden: true)? {
    if row.name != ".git" or row.kind == "dir" or same_path(row.path.parent(), lane_path) { continue }
    if row.kind == "symlink" and followed_dir(row.path) { continue }
    let nested = leftover_gitdir(row.path.parent())?
    guard let registered = nested else {
      stale += [row.path.parent().display()]
      continue
    }
    if followed_exists(registered) { stale += [row.path.parent().display()] }
  }
  if stale.len() > 0 {
    return Err(keep(f"kept {lane_path}: registration is gone but nested worktree {stale[0]} is still registered or unreadable; retire it first"))
  }
  let blocked = blocked_paths(lane_path, euid)?
  if blocked.len() > 0 { return Err(keep(unremovable_message(lane_path, blocked, euid)?)) }
  let note = "its branch was not examined and is kept"
  if dry_run { return Ok([f"would finish removing {lane_path} (registration already gone; {note})"]) }
  lane_path.remove()?
  Ok([f"finished removing {lane_path} (registration already gone; {note})"])
}

## Retires one lane worktree, or describes what a dry run would do; returns the report lines or a Kept error.
export proc retire_lane(request: Str, into: Str?, discard_ignored: Bool, dry_run: Bool, caller: Path, euid: Int) -> Result[List[Str], Error] {
  let lane_path = Path(request).resolve()?
  let absolute = if request.starts_with("/") { Path(request).normalize() } else { fp"{fs.cwd()?}/{request}".normalize() }
  if absolute.display() != lane_path.display() { return Err(keep(f"refusing {request}: use the canonical lane worktree path {lane_path}")) }
  if under(caller, lane_path) { return Err(keep(f"refusing {lane_path}: current directory is inside the worktree")) }
  if half_removed_primary(lane_path)? != null { return finish_half_removed(lane_path, dry_run, euid) }
  let lane = registered_lane(lane_path, caller)?
  let primary = lane.primary
  let entry = lane.entry
  if "locked" in entry { return Err(keep(f"kept {lane_path}: worktree is locked")) }
  let submodules = collect_submodule_worktrees(lane_path)?
  if git_out(lane_path, ["status", "--porcelain", "--untracked-files=all"])?.trim() != "" {
    return Err(keep(f"kept {lane_path}: uncommitted or untracked files"))
  }
  let ignored = review_needed(lane_path, ignored_paths(lane_path)?)?
  let head = entry.get("HEAD") ?? ""
  let branch = entry.get("branch") ?? ""
  let detached_keep = f"kept {lane_path}: detached HEAD {head[0..12]} has no surviving branch, tag or remote-tracking ref"
  let orphaned_detached = branch == "" and surviving_ref(primary, head, branch)? == null
  if into == null and orphaned_detached { return Err(keep(detached_keep)) }
  var into_rev = ""
  var verdict: Str? = null
  var detail = ""
  match into {
    null => {
      if branch.starts_with("refs/heads/worktree-") {
        let name = drop_prefix(branch, "refs/heads/")
        into_rev = git_in(primary, ["rev-parse", "--verify", f"{name}@{{upstream}}^{{commit}}"])?.out.trim()
        if into_rev == "" { into_rev = git_in(primary, ["rev-parse", "--verify", "HEAD^{commit}"])?.out.trim() }
      }
      if into_rev != "" and is_ancestor(primary, head, into_rev)? { verdict = "ancestor" }
    }
    target => {
      let revision = target ?? ""
      let common = git_in(caller, ["rev-parse", "--path-format=absolute", "--git-common-dir"])?
      var into_base = primary
      if common.code == 0 and same_path(soft_resolve(Path(chomp(common.out))), fp"{primary}/.git") { into_base = caller }
      let into_ref = git_in(into_base, ["rev-parse", "--symbolic-full-name", "--verify", "--end-of-options", revision])?
      if branch != "" and into_ref.code == 0 and into_ref.out.trim() == branch {
        return Err(keep(f"refusing {lane_path}: {revision} names the worktree's own branch"))
      }
      into_rev = git_out(into_base, ["rev-parse", "--verify", "--end-of-options", f"{revision}^{{commit}}"])?.trim()
      verdict = integrated(lane_path, head, into_rev)?
      guard let kind = verdict else { return Err(keep(f"kept {lane_path}: {head[0..12]} is not integrated into {revision}")) }
      if orphaned_detached and surviving_ref(primary, into_rev, branch)? == null {
        return Err(keep(detached_keep))
      }
      if !survives_removal(primary, lane_path, into_rev, branch)? {
        return Err(keep(f"kept {lane_path}: integration revision {revision} has no surviving ref or checkout"))
      }
      detail = f" ({kind} of {revision})"
    }
  }
  if submodules.ignored.len() > 0 and !discard_ignored { return Err(keep(submodules.ignored[0])) }
  if ignored.len() > 0 and !discard_ignored {
    return Err(keep(f"kept {lane_path}: review ignored files, then pass --discard-ignored: " + ignored.join(", ")))
  }
  check_bridge_lease(primary, lane_path)?
  let blocked = blocked_paths(lane_path, euid)?
  if blocked.len() > 0 { return Err(keep(unremovable_message(lane_path, blocked, euid)?)) }
  var lines: List[Str] = []
  if dry_run {
    for sub in submodules.found { lines += [f"would remove {sub.checkout} (submodule worktree)"] }
    lines += [f"would remove {lane_path}{detail}"]
  } else {
    for sub in submodules.found {
      let _ = git_out(sub.common, ["worktree", "remove", sub.checkout.display()])?
      sub.checkout.mkdir()?
    }
    let _ = git_out(primary, ["worktree", "remove", lane_path.display()])?
    for sub in submodules.found { lines += [f"removed {sub.checkout} (submodule worktree)"] }
    lines += [f"removed {lane_path}{detail}"]
  }
  if branch != "" and (into != null or branch.starts_with("refs/heads/worktree-")) {
    let name = drop_prefix(branch, "refs/heads/")
    if verdict == "ancestor" {
      lines += [delete_branch(primary, lane_path, branch, head, into_rev, dry_run)?]
    } else if into != null {
      lines += [f"{if dry_run { "would keep" } else { "kept" }} branch {name} (not an ancestor of {into ?? ""})"]
    } else {
      lines += [f"kept unmerged branch {name}"]
    }
  }
  Ok(lines)
}

## Reads the worktree path from the Claude Code hook payload on standard input.
export proc hook_worktree() -> Result[Str, Error] {
  let decoded = json.decode(io.stdin_text()?)?
  let table = match decoded.require(Map[Any]) {
    Ok(found) => found
    Err(_) => { return Err(keep("worktree-remove: expected an absolute worktree_path in the hook payload")) }
  }
  let given = match (table.get("worktree_path") ?? null).require(Str) {
    Ok(found) => found
    Err(_) => { return Err(keep("worktree-remove: expected an absolute worktree_path in the hook payload")) }
  }
  if !given.starts_with("/") or "\0" in given { return Err(keep("worktree-remove: expected an absolute worktree_path in the hook payload")) }
  Ok(given)
}
