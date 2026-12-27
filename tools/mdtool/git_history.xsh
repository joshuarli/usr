##! Read a bounded, immutable Git tree for the links baseline. Never materialize it.

use source
use stdlib.git

error HistoryError = Invalid(message: Str)
const MAX_BYTES = 2 * 1024 * 1024

type Blob = {oid: Str, size: Int, regular: Bool}

## Historical tree paths and blob addresses, read lazily by blob ID.
export type Tree = {base: Path, names: List[Str], blobs: Map[Blob]}

## List the files of a commit's tree with their sizes.
export proc open(base: Path, revision: Str) -> Result[Tree, Error] {
  let listed = git.tree(base, git.commit_id(base, revision)?)?
  if !listed.undecodable.is_empty() { return Err(HistoryError.Invalid("a Git tree path is not UTF-8")) }
  let files = [entry for entry in listed.entries if entry.kind != .Gitlink]
  let sizes = git.blob_sizes(base, [entry.object_id for entry in files])?
  var blobs: Map[Blob] = {}
  for entry in files {
    guard let size = sizes.get(entry.object_id) else { return Err(HistoryError.Invalid(f"missing Git blob {entry.object_id}")) }
    blobs = blobs.set(entry.path, Blob(oid: entry.object_id, size: size, regular: entry.kind == .Blob))
  }
  Ok(Tree(base:, names: blobs.keys() |> sort(), blobs:))
}

## Every path some commit in the local history deleted. A merge counts what it removed from either parent,
## so a shallow pull-request checkout still sees the deletions the request makes.
export proc deleted(base: Path) -> Result[Map[Bool], Error] {
  var gone: Map[Bool] = {}
  if git.commit_id(base, "HEAD") is Err(_) { return Ok(gone) }
  for name in git.text(base, ["log", "-m", "--no-renames", "--diff-filter=D", "--name-only", "--format=", "-z"])?.split("\0") {
    if name.trim() != "" { gone = gone.set(name, true) }
  }
  Ok(gone)
}

## Read an old blob only after checking its size in the immutable tree; one
## that isn't UTF-8 text is null.
export proc blob_text(snapshot: Tree, entry: RelPath) -> Result[Str?, Error] {
  let blob = snapshot.blobs.get(entry.display()) ?? { |_error| return Ok(null) }
  if blob.size > MAX_BYTES { return Ok(null) }
  let found = git.read_blobs(snapshot.base, [blob.oid])?.get(blob.oid)?.utf8() ?? { |_error| return Ok(null) }
  let limit = if blob.size < 8192 { blob.size } else { 8192 }
  if "\0" in found.byte_slice(0, length: limit) { return Ok(null) }
  Ok(found)
}

## Read a historical regular file without treating a symlink blob as content.
export proc regular_blob_text(snapshot: Tree, entry: RelPath) -> Result[Str?, Error] {
  let blob = snapshot.blobs.get(entry.display()) ?? { |_error| return Ok(null) }
  return Ok(null) unless blob.regular
  blob_text(snapshot, entry)
}

## Old-tree destinations take precedence; the legacy command checks live
## destinations for paths absent from that old tree.
export proc kind(snapshot: Tree, root: FsRoot, base: Path, entry: RelPath) -> Result[Str, Error] {
  let key = entry.display()
  let current = source.kind(root, base, entry)
  if key in snapshot.blobs { return Ok(if (current ?? "") == "dir" { "dir" } else { "file" }) }
  current
}

## When an old fragment target has no readable object, keep the live fallback.
export proc target_text(snapshot: Tree, root: FsRoot, base: Path, entry: RelPath) -> Result[Str?, Error] {
  if let previous = blob_text(snapshot, entry)? { return Ok(previous) }
  let found = source.read(root, base, entry)?
  if let data = found { return Ok(data.utf8() ?? null) }
  Ok(null)
}
