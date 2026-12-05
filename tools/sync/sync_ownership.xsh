##! Preserve sync's ownership formats for the bare fd installation.

## One verified ownership claim.
export type Claim = {kind: Str, fingerprint: Str}
type Manifest = {schema: Int, entries: Map[Claim]}
error OwnershipError = Invalid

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

proc fingerprint_input(item: Path, label: Str, spool: Path, header: Path, offset: Int) -> Result[Int, Error] {
  let stat = fs.stat(item, follow_symlinks: false)?
  let mode = octal(stat.mode)
  let line = if item.is_symlink()? {
    f"L {label} {mode} {item.readlink()?}\n"
  } else if item.is_dir()? {
    f"D {label} {mode}\n"
  } else if item.is_file()? {
    f"F {label} {mode} {stat.size}\n"
  } else {
    return Err(OwnershipError.Invalid(f"unverifiable special file: {item}"))
  }
  header.write(line)?
  let copied = bytes.copy_file(header, spool, dest_offset: offset, truncate: false)?
  var end = offset + copied.bytes
  if item.is_symlink()? { return Ok(end) }
  if item.is_dir()? {
    for child in fs.children(item, ordered: true)? {
      end = fingerprint_input(child.path, f"{label}/{child.name}", spool, header, end)?
    }
  } else {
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

proc fingerprint(item: Path, scratch: Path) -> Result[Str, Error] {
  let spool = fp"{scratch}/fingerprint"
  spool.write("")?
  let _ = fingerprint_input(item, ".", spool, fp"{scratch}/header", 0)?
  Ok((hash.sha256(spool)?).hex())
}

proc manifest_path(ownership: Path) -> Path {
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

proc publish(dest: Path, value: Str, mode: Int) -> Result[Unit, Error] {
  let stage = fs.tempdir_in(dest.parent())?
  defer { stage.close()? }
  let file = fp"{stage.host_path()?}/record"
  file.write(value)?
  file.chmod(mode)?
  file.rename(to: dest, overwrite: true)
}

## Merge only the files or directory actually installed, under the caller's writer lease.
export proc capture(ownership: Path, entries: Map[Claim], payload: Path, launcher: Path, state: Path) -> Result[Unit, Error] {
  var manifest = entries
  var records = if ownership.exists()? { ownership.read_text()? } else { "" }
  let stage = fs.tempdir_in(ownership.parent())?
  defer { stage.close()? }
  let scratch = stage.host_path()?
  for item in [{kind: "D", path: payload}, {kind: "F", path: launcher}, {kind: "F", path: state}] {
    let name = item.path.display()
    if "\n" in name or "\r" in name {
      return Err(OwnershipError.Invalid("sync ownership paths cannot contain a line break"))
    }
    let line = f"{item.kind}\t{name}"
    if line not in records.split("\n") {
      if records != "" and !records.ends_with("\n") { records += "\n" }
      records += line + "\n"
    }
    let identity = fingerprint(item.path, scratch)?
    manifest = manifest.set(name, Claim(kind: item.kind, fingerprint: identity))
  }
  let mode = if ownership.exists()? { (fs.stat(ownership)?).mode.bit_and(4095) } else { 420 }
  publish(manifest_path(ownership), json.encode(Manifest(schema: 1, entries: manifest))? + "\n", 384)?
  publish(ownership, records, mode)
}
