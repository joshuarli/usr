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

proc fingerprint_input(item: Path, label: Str, sparse: Bool, spool: Path, header: Path, offset: Int) -> Result[Int, Error] {
  let stat = fs.stat(item, follow_symlinks: false)?
  let mode = octal(stat.mode)
  let line = match stat.kind {
    "symlink" => f"L {label} {mode} {item.readlink()?}\n"
    "dir" => f"D {label} {mode}\n"
    "file" => f"F {label} {mode} {stat.size}\n"
    else => { return Err(OwnershipError.Invalid(f"unverifiable special file: {item}")) }
  }
  header.write(line)?
  let copied = bytes.copy_file(header, spool, dest_offset: offset, truncate: false)?
  var end = offset + copied.bytes
  if stat.kind == "dir" {
    for child in fs.children(item, ordered: true)? {
      end = fingerprint_input(child.path, f"{label}/{child.name}", sparse, spool, header, end)?
    }
  } else if stat.kind == "file" and !sparse {
    let body = bytes.copy_file(item, spool, dest_offset: end, truncate: false)?
    end += body.bytes
  }
  Ok(end)
}

## Fingerprint one symlink exactly as Python sync's ownership manifest does.
export proc link_fingerprint(item: Path) -> Result[Str, Error] {
  let stat = fs.stat(item, follow_symlinks: false)?
  return Err(OwnershipError.Invalid(f"not a symlink: {item}")) when stat.kind != "symlink"
  Ok(bytes.from_text(f"L . {octal(stat.mode)} {item.readlink()?}\n").sha256().hex())
}

## Fingerprint a path as Python sync's manifest does, or null when it is missing or not of the claimed kind.
export proc fingerprint(item: Path, kind: Str, scratch: Path) -> Result[Str?, Error] {
  let stat = match fs.stat(item, follow_symlinks: false) {
    Ok(found) => found
    Err(failure) => {
      return Ok(null) when failure.errno == 2
      return Err(failure)
    }
  }
  return Ok(null) when kind == "D" and stat.kind != "dir"
  return Ok(null) when kind != "D" and stat.kind == "dir"
  let spool = fp"{scratch}/fingerprint"
  spool.write("")?
  let _ = fingerprint_input(item, ".", kind == "S", spool, fp"{scratch}/header", 0)?
  Ok((hash.sha256(spool)?).hex())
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

## The verified fingerprint manifest beside an ownership record.
export proc manifest_path(ownership: Path) -> Path {
  Path(ownership.display() + ".verified.json")
}

## Move the pre-sync `make/dl-owned` record into place when no current record exists.
export proc adopt_legacy(ownership: Path, legacy: Path) -> Result[Unit, Error] {
  if ownership.exists()? or (ownership.is_symlink() ?? false) or !(legacy.is_file() ?? false) {
    return Ok()
  }
  return Err(OwnershipError.Invalid(f"symlinked legacy ownership record: {legacy}")) when legacy.is_symlink() ?? false
  ownership.parent().mkdir(parents: true)?
  legacy.rename(to: ownership, overwrite: false)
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

## Whether sync recorded `kind` for `location` and, if it proved the object, the object still matches; a record without a proof is a path-only record from before the manifest and still qualifies.
export proc owns(ownership: Path, kind: Str, location: Path) -> Result[Bool, Error] {
  return Ok(false) when !(ownership.is_file() ?? false)
  var recorded = false
  for line in ownership.read_text()?.lines() {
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
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let identity = match fingerprint(location, kind, scratch.host_path()?) {
    Ok(found) => found
    Err(_) => { return Ok(false) }
  }
  Ok(identity != null and proof.kind == kind and proof.fingerprint == identity)
}

proc publish(dest: Path, value: Str, mode: Int) -> Result[Unit, Error] {
  let stage = fs.tempdir_in(dest.parent())?
  defer { stage.close()? }
  let file = fp"{stage.host_path()?}/record"
  file.write(value)?
  file.chmod(mode)?
  file.rename(to: dest, overwrite: true)
}

## One path a successful install claims, with its ownership record kind.
export type Owned = {kind: Str, path: Path}

pure record_line(kind: Str, location: Path) -> Str {
  f"{kind}\t{location.display()}"
}

## Persist an install's claims and drop superseded paths, then prove the claimed objects; the caller holds the writer lease.
export proc merge(ownership: Path, claimed: List[Owned], removed: List[Path]) -> Result[Unit, Error] {
  let valid = [item for item in claimed if item.kind in RECORD_KINDS]
  for item in valid {
    let name = item.path.display()
    if "\n" in name or "\r" in name {
      return Err(OwnershipError.Invalid("sync ownership paths cannot contain a line break"))
    }
  }
  let dropped = [item.display() for item in removed].to_set()
  let present = ownership.is_file() ?? false
  var existing: Set[Str] = set.empty()
  var kept: List[Str] = []
  var changed = false
  for line in if present { ownership.read_text()?.lines() } else { [] } {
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
    publish(ownership, [line + "\n" for line in kept + additions].join(separator: ""), mode)?
  }
  var manifest = load(ownership)?
  var proved = false
  let stage = fs.tempdir_in(ownership.parent())?
  defer { stage.close()? }
  let scratch = stage.host_path()?
  let recorded = [line for line in wanted.to_list() if line not in existing or line.split("\t", maxsplit: 1)[1] not in dropped]
  for line in recorded |> sort {
    let parts = line.split("\t", maxsplit: 1)
    if parts[0] in ["F", "D", "K", "S"] {
      if let identity = fingerprint(Path(parts[1]), parts[0], scratch)? {
        manifest = manifest.set(Path(parts[1]).display(), Claim(kind: parts[0], fingerprint: identity))
        proved = true
      }
    }
  }
  if proved {
    publish(manifest_path(ownership), json.encode(Manifest(schema: 1, entries: manifest))? + "\n", 384)?
  }
  Ok()
}
