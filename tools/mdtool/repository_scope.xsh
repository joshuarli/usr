##! Shared checkout root, inventory and deterministic scope policy.

use repository_inventory
use source

error ScopeError = Invalid(message: Str)
const DOC = rx"(?i)\.(?:md|markdown|mdx|rst)$|(?:^|/)llms(?:-full)?\.txt$"

## The root capability and canonical path used by every audit read.
export type Scope = {
  base: Path,
  root: FsRoot,
  git: Bool,
  names: List[Str],
  sparse: List[Str],
}

## Canonicalize a user-provided repository scope.
export pure normalize(raw: Str) -> Result[Str, Error] {
  var segments: List[Str] = []
  if raw.starts_with("/") { return Err(ScopeError.Invalid(f"scope must be repo-relative and stay inside the root: {raw}")) }
  for component in raw.split("/") {
    if component in [".", ""] { continue }
    if component == ".." {
      if segments.is_empty() {
        return Err(ScopeError.Invalid(f"scope must be repo-relative and stay inside the root: {raw}"))
      }
      segments = segments[..-1]
    } else {
      segments = segments + [component]
    }
  }
  Ok(if segments.is_empty() { "." } else { segments.join("/") })
}

pure includes(file_path: Str, chosen: Str) -> Bool {
  chosen == "." or chosen == file_path or file_path.starts_with(chosen + "/")
}

proc walk(root: FsRoot, directory: RelPath) -> Result[List[Str], Error] {
  let listing = root.children(directory)?
  if !listing.enumeration_succeeded or listing.state != "complete" {
    return Err(ScopeError.Invalid(f"cannot list complete directory: {directory}"))
  }
  var result: List[Str] = []
  for entry in listing.children {
    let kind = root.stat(entry, follow_symlinks: false)?.kind
    if kind == "dir" {
      let name = entry.name()
      if !name.starts_with(".") and name not in ["target", "node_modules"] {
        result = result + walk(root, entry)?
      }
    } else {
      result = result + [entry.display()]
    }
  }
  Ok(result)
}

## Explicit roots stay put; an implicit root inside Git resolves to its top level.
export proc open(home: Str?, untracked: Bool) -> Result[Scope, Error] {
  let cwd = Path(home ?? ".").resolve()?
  let info = fs.stat(cwd)?
  if info.kind != "dir" { return Err(ScopeError.Invalid("root is not a directory")) }
  let git = repository_inventory.is_checkout(cwd)
  let base = if git and home == null { repository_inventory.top_level(cwd)? } else { cwd }
  let root = fs.open_root(base)?
  let inventory = if git { repository_inventory.listing(base, untracked)? } else {
    repository_inventory.Listing(names: walk(root, p".")? |> sort(), sparse: [])
  }
  Ok(Scope(base:, root:, git:, names: inventory.names, sparse: inventory.sparse))
}

## Resolve ordered scope once. Only anchors may include an explicit untracked file
## without widening the project inventory; its ancestors are never inferred.
export proc select(context: Scope, raw: List[Str], anchors: Bool, require_matches: Bool) -> Result[List[Str], Error] {
  var options: List[Str] = []
  for value in raw { options = options + [normalize(value)?] }
  if require_matches {
    for option in options {
      if option != "." and [name for name in context.names if includes(name, option)].is_empty() {
        return Err(ScopeError.Invalid(f"scope matches no files: {option}; use --untracked for new files"))
      }
    }
  }
  var result = [name for name in context.names if name not in context.sparse and
                (if options.is_empty() { DOC.matches(name) } else { ![option for option in options if includes(name, option)].is_empty() })]
  if anchors {
    for option in options {
      if option in result or option in context.sparse { continue }
      let entry = Path(option).require(RelPath)?
      let kind = source.kind(context.root, context.base, entry) ?? ""
      if kind == "file" {
        result = result + [option]
      }
    }
  }
  Ok(result)
}
