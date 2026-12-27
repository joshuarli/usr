##! The frozen evaluation contract: hashing it at a revision, comparing two, and materializing it into a worktree.

use definition
use stdlib.git
use value

## One contract file: its repository path, Git mode and content digest.
export type Entry = {path: Str, mode: Str, sha256: Str}

## The contract at a revision: its digest, manifest and the content of every file.
export type Contract = {revision: Str, digest: Str, manifest: List[Entry], contents: Map[Bytes]}

pure mode_of(entry: git.TreeEntry) -> Str {
  match entry.kind {
    git.Gitlink => "160000"
    git.Symlink => "120000"
    git.Blob => if entry.executable { "100755" } else { "100644" }
  }
}

## Hash the contract paths of a definition at a revision.
export proc at_revision(root: Path, revision: Str, spec: definition.Definition) -> Result[Contract, Error] {
  var manifest: List[Entry] = []
  var contents: Map[Bytes] = {}
  let tree = git.tree(root, revision)?
  for relative in spec.paths {
    for name in tree.undecodable {
      if definition.is_inside(name.decode_lossy(), relative) { return Err(value.failure(f"contract path {relative} holds a name that is not UTF-8")) }
    }
    let entries = [item for item in tree.entries if item.path == relative or definition.is_inside(item.path, relative)]
    if entries.is_empty() { return Err(value.failure(f"contract path {relative} is missing at revision {revision}")) }
    for item in entries {
      let content = if item.kind == .Gitlink {
        bytes.from_text("commit:" + item.object_id)
      } else {
        git.read_blobs(root, [item.object_id])?.get(item.object_id)?
      }
      manifest = manifest + [Entry(path: item.path, mode: mode_of(item), sha256: content.sha256().hex())]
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
