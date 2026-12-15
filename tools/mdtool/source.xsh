##! Bounded reads from the audited checkout, shared by every mdtool command.

## Root-relative input could not be safely attributed to the audited checkout.
export error SourceError = Outside(path: Path)

const MAX_BYTES = 2 * 1024 * 1024

proc inside(canonical: Path, relative: RelPath) -> Result[RelPath, Error] {
  let resolved = fp"{canonical}/{relative}".resolve()?
  let relative = resolved.relative_to(canonical)
  let path = relative.require(RelPath) ?? { |_error| return Err(SourceError.Outside(resolved)) }
  Ok(path)
}

## Report the kind of an existing in-root destination.
export proc kind(root: FsRoot, canonical: Path, relative: RelPath) -> Result[Str, Error] {
  let path = inside(canonical, relative)?
  Ok(root.stat(path, follow_symlinks: false)?.kind)
}

## Resolve an in-root alias, then open the resolved relative path from an already
## held checkout directory without following any further symlinks. Oversize and
## NUL-containing files are skipped; other errors are reported by the caller.
export proc read(root: FsRoot, canonical: Path, relative: RelPath) -> Result[Bytes?, Error] {
  let path = inside(canonical, relative)?
  let info = root.stat(path, follow_symlinks: false)?
  if info.kind == "file" and info.size > MAX_BYTES { return Ok(null) }
  let file = root.read_regular(path, max_bytes: MAX_BYTES)?
  if bytes.from_text("\0") in file.data.slice(0, length: 8192) { return Ok(null) }
  Ok(file.data)
}
