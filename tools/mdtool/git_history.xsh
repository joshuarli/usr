##! Read a bounded, immutable Git tree for the links baseline. Never materialize it.

use source

error HistoryError = Invalid(message: Str)
const OID = rx"^(?:[0-9a-f]{40}|[0-9a-f]{64})$"
const MAX_BYTES = 2 * 1024 * 1024

type Blob = {oid: Str, size: Int}

## Historical tree paths and blob addresses, read lazily by blob ID.
export type Tree = {base: Path, names: List[Str], blobs: Map[Blob]}

proc git(base: Path, argv: List[Str]) -> Result[Str, Error] {
  let result = run.capture --text git --no-lazy-fetch -c core.fsmonitor=false -C $base @argv
  if !result.status.ok { return Err(HistoryError.Invalid(result.stderr.trim())) }
  Ok(result.stdout)
}

## Resolve an exact tree and list entries; object IDs never become Git options.
export proc open(base: Path, revision: Str) -> Result[Tree, Error] {
  let oid = git(base, ["rev-parse", "--verify", "--end-of-options", revision + "^{tree}"])?.trim()
  if !OID.matches(oid) { return Err(HistoryError.Invalid("invalid Git tree object ID")) }
  let items = git(base, ["ls-tree", "-r", "-l", "-z", "--full-tree", oid])?.split("\0")
  var blobs: Map[Blob] = {}
  for item in items {
    if item == "" { continue }
    let fields = item.split("\t")
    if fields.len() < 2 { return Err(HistoryError.Invalid("malformed Git tree entry")) }
    let key = fields[1..].join("\t")
    let entry = Path(key).require(RelPath)?
    let header = fields[0].fields()
    if header.len() != 4 or header[1] != "blob" { continue }
    if !OID.matches(header[2]) { return Err(HistoryError.Invalid("invalid Git blob object ID")) }
    let size = json.decode(header[3])?.require(Int)?
    if size < 0 { return Err(HistoryError.Invalid("negative Git blob size")) }
    blobs = blobs.set(entry.display(), Blob(oid: header[2], size: size))
  }
  Ok(Tree(base:, names: blobs.keys() |> sort(), blobs:))
}

## Every path some commit in the local history deleted. A merge counts what it removed from either parent,
## so a shallow pull-request checkout still sees the deletions the request makes.
export proc deleted(base: Path) -> Result[Map[Bool], Error] {
  var gone: Map[Bool] = {}
  let born = run.capture --text git -C $base rev-parse --verify --quiet HEAD
  if !born.status.ok { return Ok(gone) }
  for name in git(base, ["log", "-m", "--no-renames", "--diff-filter=D", "--name-only", "--format=", "-z"])?.split("\0") {
    if name.trim() != "" { gone = gone.set(name, true) }
  }
  Ok(gone)
}

## Read an old blob only after checking its size in the immutable tree.
export proc blob_text(snapshot: Tree, entry: RelPath) -> Result[Str?, Error] {
  let blob = snapshot.blobs.get(entry.display()) ?? { |_error| return Ok(null) }
  if blob.size > MAX_BYTES { return Ok(null) }
  let found = git(snapshot.base, ["cat-file", "blob", blob.oid])?
  if found.byte_len() != blob.size { return Err(HistoryError.Invalid("Git blob size changed while reading")) }
  let limit = if blob.size < 8192 { blob.size } else { 8192 }
  if "\0" in found.byte_slice(0, length: limit) { return Ok(null) }
  Ok(found)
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
  if let data = found { return Ok(data.utf8()?) }
  Ok(null)
}
