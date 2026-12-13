##! The frozen evaluation contract: hashing it at a revision, comparing two, and materializing it into a worktree.

use definition
use gitops
use value

## One contract file: its repository path, Git mode and content digest.
export type Entry = {path: Str, mode: Str, sha256: Str}

## The contract at a revision: its digest, manifest and the content of every file.
export type Contract = {revision: Str, digest: Str, manifest: List[Entry], contents: Map[Bytes]}

type Listed = {mode: Str, kind: Str, object: Str, path: Str}

proc parse_tree(output: Bytes) -> Result[List[Listed], Error] {
  var entries: List[Listed] = []
  for record in output.utf8()?.split("\u{0}") {
    if record == "" { continue }
    let halves = record.split("\t", maxsplit: 1)
    let metadata = halves[0].split(" ", maxsplit: 2)
    entries = entries + [Listed(mode: metadata[0], kind: metadata[1], object: metadata[2], path: halves[1])]
  }
  Ok(entries)
}

## Hash the contract paths of a definition at a revision.
export proc at_revision(root: Path, revision: Str, spec: definition.Definition) -> Result[Contract, Error] {
  var manifest: List[Entry] = []
  var contents: Map[Bytes] = {}
  for relative in spec.paths {
    let listed = parse_tree(gitops.raw(root, ["--literal-pathspecs", "ls-tree", "-r", "-z", "--full-tree", revision, "--", relative])?)?
    let entries = [item for item in listed if item.path == relative or definition.is_inside(item.path, relative)]
    if entries.is_empty() { return Err(value.failure(f"contract path {relative} is missing at revision {revision}")) }
    for item in entries {
      var content = b""
      if item.kind == "blob" {
        content = gitops.raw(root, ["cat-file", "blob", item.object])?
      } else if item.kind == "commit" {
        content = bytes.from_text("commit:" + item.object)
      } else {
        return Err(value.failure(f"unsupported contract entry {item.path} at {revision}"))
      }
      manifest = manifest + [Entry(path: item.path, mode: item.mode, sha256: content.sha256().hex())]
      contents = contents.set(item.path, content)
    }
  }
  let ordered = manifest |> sort-by { |entry| entry.path } |> collect()
  let identity: Any = {definition: spec.raw, inputs: ordered}
  Ok(Contract(revision: revision, digest: value.digest(identity)?, manifest: ordered, contents: contents))
}

## The paths whose mode or content differs between two manifests, sorted.
export pure changed(accepted: List[Entry], candidate: List[Entry]) -> List[Str] {
  var differing: List[Str] = []
  for entry in accepted {
    let match_ = [item for item in candidate if item.path == entry.path and item.mode == entry.mode and item.sha256 == entry.sha256]
    if match_.is_empty() { differing = differing + [entry.path] }
  }
  for entry in candidate {
    let present = [item for item in accepted if item.path == entry.path]
    if present.is_empty() and !(entry.path in differing) { differing = differing + [entry.path] }
  }
  differing |> sort() |> collect()
}

proc kind_of(target: Path) -> Str? {
  match fs.stat(target, follow_symlinks: false) {
    Ok(found) => found.kind
    Err(_) => null
  }
}

proc safe_target(worktree: Path, relative: Str) -> Result[Path, Error] {
  let parts = definition.parts_of(relative)
  var current = worktree
  for part in parts[0..parts.len() - 1] {
    current = fp"{current}/{part}"
    let kind = kind_of(current)
    if kind == "symlink" { return Err(value.failure(f"contract path ancestor is a symlink: {relative}")) }
    if kind != null and kind != "dir" { return Err(value.failure(f"contract path ancestor is not a directory: {relative}")) }
  }
  Ok(fp"{worktree}/{relative}")
}

proc remove_path(target: Path) -> Result[Unit, Error] {
  let kind = kind_of(target)
  if kind != null { target.remove()? }
  Ok()
}

## Replace every contract path in a worktree with the contract's files, modes and symlinks.
export proc materialize(worktree: Path, spec: definition.Definition, frozen: Contract) -> Result[Unit, Error] {
  for relative in spec.paths { remove_path(safe_target(worktree, relative)?)? }
  for entry in frozen.manifest {
    let target = safe_target(worktree, entry.path)?
    let content = frozen.contents.get(entry.path) ?? b""
    if entry.mode == "160000" { return Err(value.failure(f"contract path cannot be a submodule: {entry.path}")) }
    target.parent().mkdir(true)?
    if entry.mode == "120000" {
      target.symlink(to: Path(content.utf8()?))?
    } else {
      let executable = entry.mode == "100755"
      target.write(content, mode: if executable { 493 } else { 420 })?
      target.chmod(if executable { 493 } else { 420 })?
    }
  }
  Ok()
}
