##! Preserve sync's ownership formats for the bare fd installation.

## One verified ownership claim.
export type Claim = {kind: Str, fingerprint: Str}
type Manifest = {schema: Int, entries: Map[Claim]}
error OwnershipError = Invalid
const RECORD_KINDS = ["F", "D", "E", "K", "S"]

proc octal(mode: Int) -> Str {
  let digits = "01234567".split("")
  var n = mode.bit_and(4095)
  var text = digits[n % 8]
  while n >= 8 {
    n = n / 8
    text = digits[n % 8] + text
  }
  text
}

const RUNTIME_CACHE = "__pycache__"

# Every header and file body of one fingerprint, in the order the spool wrote them, hashed by one
# digest_stream call: no scratch spool of the payload. A read failure partway fails the stream
# and no digest is produced.
stream fingerprint_chunks(item: Path, label: Str, sparse: Bool, prune: Bool) -> Stream[Bytes] {
  let stat = fs.stat(item, follow_symlinks: false)?
  let mode = octal(stat.mode)
  var line = ""
  if stat.kind == "symlink" {
    line = f"L {label} {mode} {item.readlink()?}\n"
  } else if stat.kind == "dir" {
    line = f"D {label} {mode}\n"
  } else if stat.kind == "file" {
    line = f"F {label} {mode} {stat.size}\n"
  } else {
    let failed: Result[Unit, OwnershipError] = Err(OwnershipError.Invalid(f"unverifiable special file: {item}"))
    failed?
  }
  yield bytes.from_text(line)
  if stat.kind == "dir" {
    for child in fs.children(item, ordered: true)? {
      if prune and child.name == RUNTIME_CACHE and entry_kind(child.path)? == "dir" { continue }
      yield @fingerprint_chunks(child.path, f"{label}/{child.name}", sparse, prune)
    }
  } else if stat.kind == "file" and !sparse {
    let root = fs.open_root(item.parent())?
    yield @root.read_chunks(Path(item.name).require(RelPath)?)?
  }
}

## Fingerprint one symlink exactly as Python sync's ownership manifest does.
export proc link_fingerprint(item: Path) -> Result[Str, Error] {
  let stat = fs.stat(item, follow_symlinks: false)?
  return Err(OwnershipError.Invalid(f"not a symlink: {item}")) when stat.kind != "symlink"
  Ok(bytes.from_text(f"L . {octal(stat.mode)} {item.readlink()?}\n").sha256().hex())
}

# Whether the tree holds Python source or a venv marker, outside runtime caches. Only such
# trees may leave __pycache__ out of a directory proof: an interpreter writes those caches into
# its own release trees, and drift inside any other tree's __pycache__ must stay visible.
proc tree_has_python(item: Path) -> Result[Bool, Error] {
  if entry_kind(item)? != "dir" { return Ok(false) }
  for child in fs.children(item, ordered: true)? {
    if child.name == "python" or child.name.starts_with("python3") { return Ok(true) }
    let kind = entry_kind(child.path)?
    if kind == "file" and (child.name.ends_with(".py") or child.name == "pyvenv.cfg") { return Ok(true) }
    if kind == "dir" and child.name != RUNTIME_CACHE and tree_has_python(child.path)? { return Ok(true) }
  }
  Ok(false)
}

## Fingerprint a path as Python sync's manifest does, or null when it is missing or not of the claimed kind. A directory claim over a
## Python tree leaves out the `__pycache__` directories running an interpreter writes into it, so that use does not change the proof.
export proc fingerprint(item: Path, kind: Str) -> Result[Str?, Error] {
  fingerprint_tree(item, kind, kind == "D")
}

## The fingerprint of a path with every entry counted, as proofs recorded before `fingerprint` left runtime caches out hold it.
export proc exact_fingerprint(item: Path, kind: Str) -> Result[Str?, Error] {
  fingerprint_tree(item, kind, false)
}

proc fingerprint_tree(item: Path, kind: Str, prune: Bool) -> Result[Str?, Error] {
  let stat = match fs.stat(item, follow_symlinks: false) {
    Ok(found) => found
    Err(failure) => {
      return Ok(null) when failure.errno == 2
      return Err(failure)
    }
  }
  return Ok(null) when kind == "D" and stat.kind != "dir"
  return Ok(null) when kind != "D" and stat.kind == "dir"
  let pruned = prune and stat.kind == "dir" and tree_has_python(item)?
  Ok((hash.digest_stream(fingerprint_chunks(item, ".", kind == "S", pruned), "sha256")?).hex())
}

## Create the writer lease owner-only, as Python sync does, or narrow an existing one in place so a holder's lock keeps its inode.
export proc private_lease(lease: Path) -> Result[Unit, Error] {
  match fs.stat(lease, follow_symlinks: false) {
    Ok(stat) => {
      return Err(OwnershipError.Invalid(f"not a regular ownership lease: {lease}")) when stat.kind != "file"
      return Ok() when stat.mode.bit_and(511) == 384
    }
    Err(failure) => { return Err(failure) when failure.errno != 2 }
  }
  lease.write(b"", mode: 384)
}

## Give a directory the permission bits `mode` names, keeping a set-group-ID bit it already has: Linux sets that bit on a
## directory made under a set-group-ID parent (Alpine's adduser makes homes 2755), and sync leaves it alone, as Python's
## `mkdir(mode=...)` does, where a chmod to `mode` alone would clear it. Neither the stat nor the chmod follows a final
## symlink, and anything but a directory is refused.
export proc set_directory_mode(directory: Path, mode: Int) -> Result[Unit, Error] {
  let stat = fs.stat(directory, follow_symlinks: false)?
  return Err(OwnershipError.Invalid(f"not a directory to set a mode on: {directory}")) when stat.kind != "dir"
  let inherited = if fs.setgid(stat.mode) { 1024 } else { 0 }
  directory.chmod(mode.bit_or(inherited), follow_symlinks: false)
}

## Restrict a directory just created to its owner, 0700, keeping an inherited set-group-ID bit (`set_directory_mode`).
export proc make_private(directory: Path) -> Result[Unit, Error] {
  set_directory_mode(directory, 448)
}

## The verified fingerprint manifest beside an ownership record.
export proc manifest_path(ownership: Path) -> Path {
  Path(ownership.display() + ".verified.json")
}

## The pending link journal directory beside an ownership record.
export proc journal_path(ownership: Path) -> Path {
  Path(ownership.display() + ".pending-links")
}

proc entry_kind(location: Path) -> Result[Str, Error] {
  match fs.stat(location, follow_symlinks: false) {
    Ok(found) => Ok(found.kind)
    Err(failure) => {
      return Ok("missing") when failure.errno == 2 or failure.errno == 20
      Err(failure)
    }
  }
}

proc present(ownership: Path) -> Result[Bool, Error] {
  for location in [ownership, manifest_path(ownership), journal_path(ownership)] {
    return Ok(true) when entry_kind(location)? != "missing"
  }
  Ok(false)
}

proc same_directory(first: Path, second: Path) -> Result[Bool, Error] {
  var identities: List[Str] = []
  for location in [first, second] {
    match fs.stat(location, follow_symlinks: true) {
      Ok(found) => { identities = identities.push(f"{found.dev}:{found.ino}") }
      Err(failure) => {
        return Ok(false) when failure.errno == 2 or failure.errno == 20
        return Err(failure)
      }
    }
  }
  Ok(identities[0] == identities[1])
}

proc adoptable(record: Path, legacy: Path) -> Result[Bool, Error] {
  return Ok(false) when entry_kind(record)? != "missing"
  let found = entry_kind(legacy)?
  return Err(OwnershipError.Invalid(f"symlinked legacy ownership record: {legacy}")) when found == "symlink"
  Ok(found == "file")
}

proc writer_lease(record: Path) -> Result[FsLock, Error] {
  record.parent().mkdir(parents: true)?
  let lease = Path(record.display() + ".lock")
  return Err(OwnershipError.Invalid(f"symlinked ownership lease: {lease}")) when lease.is_symlink() ?? false
  private_lease(lease)?
  fs.lock(lease)
}

proc folding(record: Path, previous: Path) -> Result[Bool, Error] {
  Ok(present(previous)? and !same_directory(previous.parent(), record.parent())?)
}

## Fold the record earlier syncs kept at `previous` into `record` under both writer leases, then adopt the pre-sync `legacy` record when none exists; disagreeing proofs or pending links are refused before any change.
export proc settle(record: Path, previous: Path, legacy: Path) -> Result[Unit, Error] {
  let fold_previous = folding(record, previous)?
  return Ok() when !fold_previous and !adoptable(record, legacy)?
  let lease = writer_lease(record)?
  defer { fs.unlock(lease)? }
  if fold_previous { fold(record, previous)? }
  if adoptable(record, legacy)? { legacy.rename(to: record, overwrite: false)? }
  Ok()
}

## What `settle` would change, without changing anything: a line naming the record the next mutating run folds or adopts, or null; returns the error `settle` would return for state it refuses.
export proc migration(record: Path, previous: Path, legacy: Path) -> Result[Str?, Error] {
  if folding(record, previous)? {
    let _ = compared(record, previous)?
    return Ok(f"{previous} is not folded into {record}; run apply to migrate")
  }
  return Ok(f"{legacy} is not adopted as {record}; run apply to migrate") when adoptable(record, legacy)?
  Ok(null)
}

proc checked(location: Path, wanted: Str) -> Result[Unit, Error] {
  let found = entry_kind(location)?
  return Err(OwnershipError.Invalid(f"refusing symlinked ownership state: {location}")) when found == "symlink"
  return Err(OwnershipError.Invalid(f"invalid ownership state: {location}")) when found != "missing" and found != wanted
  Ok()
}

proc pending(directory: Path) -> Result[Map[Bytes], Error] {
  var found: Map[Bytes] = {}
  let kind = entry_kind(directory)?
  return Ok(found) when kind == "missing"
  return Err(OwnershipError.Invalid(f"invalid ownership state: {directory}")) when kind != "dir"
  for child in fs.children(directory, ordered: true)? {
    return Err(OwnershipError.Invalid(f"invalid ownership state: {child.path}")) when entry_kind(child.path)? != "file"
    found = found.set(child.name, child.path.read_bytes()?)
  }
  Ok(found)
}

proc record_lines(location: Path) -> Result[List[Bytes], Error] {
  var found: List[Bytes] = []
  let kind = entry_kind(location)?
  return Ok(found) when kind == "missing"
  return Err(OwnershipError.Invalid(f"invalid ownership state: {location}")) when kind != "file"
  let data = location.read_bytes()?
  let size = data.len()
  var start = 0
  var index = 0
  while index < size {
    if data.byte_at(index) == 10 {
      if index > start { found = found.push(data.slice(start, index - start)) }
      start = index + 1
    }
    index += 1
  }
  if size > start { found = found.push(data.slice(start, size - start)) }
  Ok(found)
}

proc settle_write(dest: Path, data: Bytes, mode: Int) -> Result[Unit, Error] {
  let root = fs.open_root(dest.parent())?
  defer { root.close()? }
  root.write_atomic(Path(dest.name()).require(RelPath)?, data, mode: mode, replace: "regular_or_absent")
}

type Compared = {old_proofs: Map[Claim], proofs: Map[Claim], old_pending: Map[Bytes], journal: Map[Bytes]}

proc compared(record: Path, previous: Path) -> Result[Compared, Error] {
  for pair in [[previous, record], [manifest_path(previous), manifest_path(record)]] {
    for location in pair { checked(location, "file")? }
  }
  for location in [journal_path(previous), journal_path(record)] { checked(location, "dir")? }
  let old_proofs = load(previous)?
  let proofs = load(record)?
  let old_pending = pending(journal_path(previous))?
  let journal = pending(journal_path(record))?
  var disputed: List[Str] = []
  for key in old_proofs.keys() |> sort {
    if key in proofs.keys() {
      let mine = proofs.get(key)?
      let theirs = old_proofs.get(key)?
      if mine.kind != theirs.kind or mine.fingerprint != theirs.fingerprint { disputed = disputed.push(key) }
    }
  }
  for name in old_pending.keys() |> sort {
    if name in journal.keys() and journal.get(name)? != old_pending.get(name)? {
      disputed = disputed.push(fp"{journal_path(previous)}/{name}".display())
    }
  }
  if disputed.len() > 0 {
    return Err(OwnershipError.Invalid(f"ownership records conflict: {previous} and {record} disagree on {disputed.join(separator: ", ")}; reconcile them by hand or set DL_OWNED_FILE to one record"))
  }
  Ok(Compared(old_proofs: old_proofs, proofs: proofs, old_pending: old_pending, journal: journal))
}

proc fold(record: Path, previous: Path) -> Result[Unit, Error] {
  return Err(OwnershipError.Invalid(f"refusing to fold {previous} into itself as {record}")) when same_directory(record.parent(), previous.parent())?
  let lease = writer_lease(previous)?
  defer { fs.unlock(lease)? }
  let both = compared(record, previous)?
  let old_proofs = both.old_proofs
  let proofs = both.proofs
  let old_pending = both.old_pending
  let journal = both.journal
  if entry_kind(manifest_path(previous))? == "file" {
    var merged = proofs
    for key in old_proofs.keys() { merged = merged.set(key, old_proofs.get(key)?) }
    if merged.len() != proofs.len() or entry_kind(manifest_path(record))? == "missing" {
      settle_write(manifest_path(record), bytes.from_text(json.encode(Manifest(schema: 1, entries: merged))? + "\n"), 384)?
    }
    manifest_path(previous).unlink()?
  }
  if entry_kind(journal_path(previous))? == "dir" {
    if old_pending.len() > 0 and entry_kind(journal_path(record))? == "missing" {
      journal_path(record).mkdir()?
      make_private(journal_path(record))?
    }
    for name in old_pending.keys() |> sort {
      if name not in journal.keys() { settle_write(fp"{journal_path(record)}/{name}", old_pending.get(name)?, 384)? }
      fp"{journal_path(previous)}/{name}".unlink()?
    }
    journal_path(previous).remove_dir()?
  }
  if entry_kind(previous)? == "file" {
    let lines = record_lines(record)?
    var known = lines.to_set()
    var added: List[Bytes] = []
    for line in record_lines(previous)? {
      if line not in known {
        known = known.add(line)
        added = added.push(line)
      }
    }
    let kept = entry_kind(record)? == "file"
    if added.len() > 0 or !kept {
      let newline = bytes.from_text("\n")
      var chunks: List[Bytes] = []
      for line in lines + added { chunks = chunks + [line, newline] }
      let mode = (fs.stat(if kept { record } else { previous })?).mode.bit_and(4095)
      settle_write(record, bytes.concat(chunks), mode)?
    }
    previous.unlink()?
  }
  Ok()
}

## Read the existing manifest before mutating the installation.
export proc load(ownership: Path) -> Result[Map[Claim], Error] {
  let file = manifest_path(ownership)
  if (file.is_symlink() ?? false) or (ownership.is_symlink() ?? false) {
    return Err(OwnershipError.Invalid("symlinked sync ownership record"))
  }
  if ownership.exists()? and !ownership.is_file()? {
    return Err(OwnershipError.Invalid(f"invalid sync ownership record: {ownership}"))
  }
  if !file.exists()? {
    return Ok({})
  }
  if !file.is_file()? {
    return Err(OwnershipError.Invalid(f"invalid ownership manifest: {file}"))
  }
  let raw = json.read(file)?
  let manifest = raw.require(Manifest)?
  if manifest.schema != 1 {
    return Err(OwnershipError.Invalid(f"unrecognized ownership manifest: {file}"))
  }
  for pair in (raw.require(Map[Any])?).get("entries")?.require(Map[Map[Any]])? {
    if pair.value.keys() != ["fingerprint", "kind"] {
      return Err(OwnershipError.Invalid(f"invalid ownership manifest: {file}"))
    }
  }
  Ok(manifest.entries)
}

proc recorded_lines(ownership: Path) -> Result[List[Str], Error] {
  return Ok([]) when !(ownership.is_file() ?? false)
  Ok(ownership.read_text()?.lines())
}

## Whether sync recorded `kind` for `location` and, if it proved the object, the object still matches; a record without a proof is a path-only record from before the manifest and still qualifies.
export proc owns(ownership: Path, kind: Str, location: Path) -> Result[Bool, Error] {
  var recorded = false
  for line in recorded_lines(ownership)? {
    let parts = line.split("\t", maxsplit: 1)
    if parts.len() == 2 and parts[0] == kind and parts[1] != "" and Path(parts[1]).display() == location.display() { recorded = true }
  }
  return Ok(false) when !recorded
  let proofs = match load(ownership) {
    Ok(found) => found
    Err(_) => { return Ok(false) }
  }
  let proof = match proofs.get(location.display()) {
    Ok(found) => found
    Err(_) => { return Ok(true) }
  }
  let identity = match fingerprint(location, kind) {
    Ok(found) => found
    Err(_) => { return Ok(false) }
  }
  Ok(identity != null and proof.kind == kind and proof.fingerprint == identity)
}

## Whether sync recorded a claim line for `kind` at `location`, regardless of any proof.
export proc recorded(ownership: Path, kind: Str, location: Path) -> Result[Bool, Error] {
  for line in recorded_lines(ownership)? {
    let parts = line.split("\t", maxsplit: 1)
    if parts.len() == 2 and parts[0] == kind and parts[1] != "" and Path(parts[1]).display() == location.display() { return Ok(true) }
  }
  Ok(false)
}

# Replace an ownership record. Its bytes reach the disk before its name does, so a power cut leaves the old record or the new
# one, never an empty file; the name does before the install activates what the record claims.
proc publish(dest: Path, value: Str, mode: Int) -> Result[Unit, Error] {
  let file = fs.temp_sibling(dest)?
  defer { let _ = file.remove() }
  file.write(value, mode: mode)?
  fs.fsync(file, durability: .Barrier)?
  file.rename(to: dest, overwrite: true)?
  fs.fsync(dest.parent(), durability: .Barrier)
}

## Whether `entry` is a writer's temporary for a sibling named `name`: `.NAME.` and eight `[a-z0-9_]` from Python's mkstemp, six alphanumerics and `.tmp` from temp_sibling, or `tmp.PID.NANOS` from a rooted atomic write.
export proc is_temporary(name: Str, entry: Str) -> Result[Bool, Error] {
  let prefix = f".{name}."
  return Ok(false) when !entry.starts_with(prefix)
  let suffix = regex.compile("^([a-z0-9_]{8}|[A-Za-z0-9]{6}\\.tmp|tmp\\.[0-9]+\\.[0-9]+)$")?
  Ok(suffix.matches(entry.byte_slice(prefix.byte_len())))
}

## Remove what a killed run staged for `directory/name` through `fs.temp_sibling`: regular files and links named `.NAME.`, six alphanumerics and `.tmp`. The caller holds the writer lease.
export proc discard_staged(directory: Path, name: Str) -> Result[Unit, Error] {
  let prefix = f".{name}."
  let suffix = regex.compile("^[A-Za-z0-9]{6}\\.tmp$")?
  for entry in entry_names(directory)? {
    if entry.starts_with(prefix) and suffix.matches(entry.byte_slice(prefix.byte_len())) and entry_kind(fp"{directory}/{entry}")? != "dir" {
      fp"{directory}/{entry}".remove(missing_ok: true)?
    }
  }
  Ok()
}

## Replace a settings or credential file in one rename. Its text is staged owner-only beside it, under a name the next call for the same file removes, so a killed run leaves no lasting copy.
export proc replace_private(dest: Path, value: Str, mode: Int) -> Result[Unit, Error] {
  discard_staged(dest.parent(), dest.name())?
  let staged = fs.temp_sibling(dest)?
  defer { let _ = staged.remove(missing_ok: true) }
  staged.write(value, mode: 384)?
  staged.chmod(mode)?
  fs.fsync(staged)?
  staged.rename(to: dest, overwrite: true)
}

## Remove temporaries a killed writer left for `directory/name`; the caller holds the writer lease.
export proc discard_temporaries(directory: Path, name: Str) -> Result[Unit, Error] {
  return Ok() when !(directory.is_dir() ?? false) or (directory.is_symlink() ?? false)
  for entry in entry_names(directory)? {
    if is_temporary(name, entry)? { fp"{directory}/{entry}".remove()? }
  }
  Ok()
}

proc entry_names(directory: Path) -> Result[List[Str], Error] {
  let listed = fs.open_root(directory)?.children(Path(".").require(RelPath)?)?
  return Err(OwnershipError.Invalid(f"cannot list {directory}: {listed.error_kind ?? listed.state}")) when !listed.enumeration_succeeded
  Ok([child.name() for child in listed.children])
}

## Remove what a killed writer left beside the ownership records: their temporaries, a dead run's claims lease and the link journal's unpublished entries; the caller has just taken the writer lease.
export proc discard_abandoned(ownership: Path) -> Result[Unit, Error] {
  let directory = ownership.parent()
  for record in [ownership.name(), manifest_path(ownership).name()] {
    discard_temporaries(directory, record)?
  }
  let python = regex.compile("^\\.(dl-owned|sync-owned|sync-ownership)-[a-z0-9_]{8}$")?
  for entry in entry_names(directory)? {
    if python.matches(entry) { fp"{directory}/{entry}".remove()? }
  }
  drop_stale_claims(ownership)?
  let journal = journal_path(ownership)
  if (journal.is_dir() ?? false) and !(journal.is_symlink() ?? false) {
    for entry in entry_names(journal)? {
      if entry.starts_with(".") { fp"{journal}/{entry}".remove()? }
    }
  }
  Ok()
}

## Remove the regular `NAME.<pid>.claims` leases killed XSH runs left beside `ownership`; the caller holds the writer lease, so no live run owns one.
export proc drop_stale_claims(ownership: Path) -> Result[Unit, Error] {
  let directory = ownership.parent()
  let lease = regex.compile("^\\.[0-9]+\\.claims$")?
  let base = ownership.name()
  for entry in entry_names(directory)? {
    let location = fp"{directory}/{entry}"
    if entry.starts_with(base) and lease.matches(entry.byte_slice(base.byte_len())) and fs.stat(location, follow_symlinks: false)?.kind == "file" {
      location.remove()?
    }
  }
  Ok()
}

## One path a successful install claims, with its ownership record kind.
export type Owned = {kind: Str, path: Path}

pure record_line(kind: Str, location: Path) -> Str {
  f"{kind}\t{location.display()}"
}

## The lease that serializes the ownership merges of one run's concurrent tasks while the run holds the writer lease.
export pure claims_lease(ownership: Path, pid: Int) -> Path {
  Path(f"{ownership.display()}.{pid}.claims")
}

proc valid_claims(claimed: List[Owned]) -> Result[List[Owned], Error] {
  let valid = [item for item in claimed if item.kind in RECORD_KINDS]
  for item in valid {
    let name = item.path.display()
    if "\n" in name or "\r" in name {
      return Err(OwnershipError.Invalid("sync ownership paths cannot contain a line break"))
    }
  }
  Ok(valid)
}

## Record paths an install is about to create or activate, without proving them, so a run killed or failed part way leaves them recorded; the caller holds the writer lease and the claims lease. A file, directory, kache or structure claim with no proof gets an intent proof with an empty fingerprint, which no object matches: only the install's own successful merge replaces it, and `sync prove` and uninstall leave it alone.
export proc intend(ownership: Path, claimed: List[Owned]) -> Result[Unit, Error] {
  let valid = valid_claims(claimed)?
  var manifest = load(ownership)?
  var added = false
  for item in valid {
    if item.kind in ["F", "D", "K", "S"] and item.path.display() not in manifest.keys() {
      manifest = manifest.set(item.path.display(), Claim(kind: item.kind, fingerprint: ""))
      added = true
    }
  }
  if added {
    publish(manifest_path(ownership), json.encode(Manifest(schema: 1, entries: manifest))? + "\n", 384)?
  }
  let _ = record_lines_added(ownership, valid, set.empty())?
  Ok()
}

## Whether a proof is an install intent: recorded before its install activated the path, so nothing has shown the path is sync's.
export pure intended(claim: Claim) -> Bool {
  claim.fingerprint == ""
}

## Drop intent proofs and ledger lines for the given paths, leaving proved claims untouched, so
## an intent no install will finish (its tool left the plan, or its path is gone) stops warning
## in doctor and blocking nothing: the path becomes unrecorded, as if sync had never intended it.
export proc clear_intents(ownership: Path, locations: List[Path]) -> Result[Unit, Error] {
  if locations.len() == 0 { return Ok() }
  let names = [location.display() for location in locations].to_set()
  var manifest = load(ownership)?
  var changed = false
  for name in names {
    match manifest.get(name) {
      Ok(claim) => if intended(claim) {
        manifest = manifest.remove(name)
        changed = true
      }
      Err(_) => {}
    }
  }
  if changed {
    publish(manifest_path(ownership), json.encode(Manifest(schema: 1, entries: manifest))? + "\n", 384)?
  }
  let _ = record_lines_added(ownership, [], names)?
  Ok()
}

proc lacks_proof(proofs: Map[Claim], key: Str) -> Bool {
  match proofs.get(key) {
    Ok(found) => intended(found)
    Err(_) => true
  }
}

## The claims that are recorded but have no proof, for a current install whose claims a killed run never proved; a claim sync never recorded is left out, so a tool sync did not install is never adopted.
export proc unproven(ownership: Path, claimed: List[Owned]) -> Result[List[Owned], Error] {
  var recorded: Set[Str] = set.empty()
  for line in recorded_lines(ownership)? { recorded = recorded.add(line) }
  let proofs = load(ownership)?
  Ok([item for item in claimed if item.kind in ["F", "D", "K", "S"] and record_line(item.kind, item.path) in recorded and lacks_proof(proofs, item.path.display())])
}

## Persist an install's claims and drop superseded paths, then prove the claimed objects; the caller holds the writer lease.
export proc merge(ownership: Path, claimed: List[Owned], removed: List[Path]) -> Result[Unit, Error] {
  let valid = valid_claims(claimed)?
  let dropped = [item.display() for item in removed].to_set()
  let existing = record_lines_added(ownership, valid, dropped)?
  let wanted = [record_line(item.kind, item.path) for item in valid].to_set()
  var manifest = load(ownership)?
  var proved = false
  var pruned = false
  for key in manifest.keys() {
    if key in dropped {
      manifest = manifest.remove(key)
      pruned = true
    }
  }
  let recorded = [line for line in wanted.to_list() if line not in existing or line.split("\t", maxsplit: 1)[1] not in dropped]
  for line in recorded |> sort {
    let parts = line.split("\t", maxsplit: 1)
    if parts[0] in ["F", "D", "K", "S"] {
      if let identity = fingerprint(Path(parts[1]), parts[0])? {
        manifest = manifest.set(Path(parts[1]).display(), Claim(kind: parts[0], fingerprint: identity))
        proved = true
      }
    }
  }
  if proved or pruned {
    publish(manifest_path(ownership), json.encode(Manifest(schema: 1, entries: manifest))? + "\n", 384)?
  }
  Ok()
}

proc record_lines_added(ownership: Path, valid: List[Owned], dropped: Set[Str]) -> Result[Set[Str], Error] {
  var existing: Set[Str] = set.empty()
  var kept: List[Str] = []
  var changed = false
  for line in recorded_lines(ownership)? {
    let parts = line.split("\t", maxsplit: 1)
    if parts.len() == 2 and parts[0] in RECORD_KINDS and parts[1] != "" {
      existing = existing.add(record_line(parts[0], Path(parts[1])))
      if Path(parts[1]).display() in dropped {
        changed = true
        continue
      }
    }
    kept = kept.push(line)
  }
  let wanted = [record_line(item.kind, item.path) for item in valid].to_set()
  let additions = [line for line in wanted.to_list() if line not in existing] |> sort
  if additions.len() > 0 { changed = true }
  if changed {
    ownership.parent().mkdir(parents: true)?
    let mode = if ownership.exists()? { (fs.stat(ownership)?).mode.bit_and(4095) } else { 420 }
    publish(ownership, [line + "\n" for line in (kept + additions) |> sort].join(separator: ""), mode)?
  }
  Ok(existing)
}
