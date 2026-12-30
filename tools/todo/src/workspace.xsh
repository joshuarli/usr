##! Locate selected backlogs and discover local Git checkouts.

use backlog

## Test the target kind, following the final symlink.
export proc is_kind(location: Path, kind: Str) -> Bool {
  match fs.stat(location, follow_symlinks: true) {
    Ok(info) => info.kind == kind
    Err(_) => false
  }
}

## Test whether a directory is the root of a Git checkout or worktree.
export proc has_git(directory: Path) -> Bool {
  fs.stat(fp"{directory}/.git", follow_symlinks: true) is Ok(_)
}

## Find the nearest file with the selected name, if one exists.
export proc nearest(name: Str) -> Result[Path?, Error] {
  return Err(backlog.TodoError.Invalid(f"{name}: --file takes a file name, not a path")) when name == "" or name in [".", ".."] or name.split("/").len() != 1
  var directory = fs.cwd()?
  while true {
    let candidate = fp"{directory}/{name}"
    if is_kind(candidate, "file") { return Ok(candidate) }
    let parent = directory.dirname()
    if parent == directory or has_git(directory) { return Ok(null) }
    directory = parent
  }
  Ok(null)
}

## Require a file with the selected name in this directory or an ancestor.
export proc locate(name: Str) -> Result[Path, Error] {
  let candidate = nearest(name)?
  if let found = candidate { return Ok(found) }
  Err(backlog.TodoError.Invalid(f"{name} not found in this directory or its parents"))
}

proc workspace_root() -> Result[Path, Error] {
  let home = env.get("HOME")?
  let root = env.get_or("TODO_REPOS_ROOT", "")?
  let source = if root == "" { "REPOMOD_ROOT" } else { "TODO_REPOS_ROOT" }
  let configured = if root == "" { env.get_or("REPOMOD_ROOT", home + "/repos")? } else { root }
  let name = if configured == "~" or configured.starts_with("~/") { home + configured.byte_slice(1) } else { configured }
  return Err(backlog.TodoError.Invalid(f"{source} must be an absolute directory")) when !name.starts_with("/")
  Ok(Path(name))
}

## List checkout-root backlog names in path order.
export proc backlogs(directory: Path) -> Result[List[Path], Error] {
  let names = [candidate.display() for candidate in directory.glob("TODO*.md")?] |> sort()
  Ok([Path(name) for name in names])
}

## Find a checkout whose origin matches the requested repository.
export proc checkout(owner: Str, repository: Str) -> Result[Path?, Error] {
  let root = workspace_root()?
  let separators = regex.compile("[/:]")?
  for candidate in [fp"{root}/{owner}/{repository}", fp"{root}/{repository}"] {
    if !has_git(candidate) { continue }
    let result = run.capture --text git -C $candidate config --get remote.origin.url
    var url = result.stdout.trim()
    if url.ends_with("/") { url = url.byte_slice(0, url.byte_len() - 1) }
    if url.ends_with(".git") { url = url.byte_slice(0, url.byte_len() - 4) }
    let parts = separators.replace(url, with: "/").split("/")
    if parts.len() > 1 and parts[parts.len() - 2].lower() == owner.lower() and parts[parts.len() - 1].lower() == repository.lower() {
      return Ok(candidate)
    }
  }
  Ok(null)
}

# Checkouts live at REPO or OWNER/REPO. Deeper trees are data, and walking them can take minutes.
proc discover(directory: Path, visited: List[Path]) -> Result[List[Path], Error] {
  let canonical = directory.resolve()?
  return Ok([]) when canonical in visited
  return Ok([canonical]) when has_git(canonical)
  return Ok([]) when visited.len() == 2
  let children = [entry for entry in fs.children(canonical, ordered: true)? if !entry.name.starts_with(".")]
  var repositories: List[Path] = []
  for child in children {
    if is_kind(child.path, "dir") and (!child.path.is_symlink()? or has_git(child.path)) {
      repositories = repositories + discover(child.path, visited + [canonical])?
    }
  }
  Ok(repositories)
}

## List the workspace checkouts and this tool's own checkout, each once.
export proc repositories(tool_root: Path) -> Result[List[Path], Error] {
  let root = workspace_root()?
  let found = if fs.stat(root, follow_symlinks: true) is Ok(_) { discover(root, [])? } else { [] }
  let own = tool_root.resolve()?
  Ok(if own in found { found } else { found + [own] })
}

proc show_candidates(tool_root: Path) -> Result[List[Path], Error] {
  var unique: List[Str] = []
  for directory in repositories(tool_root)? {
    for candidate in backlogs(directory)? {
      if !is_kind(candidate, "file") { continue }
      let canonical = candidate.resolve()?.display()
      if !(canonical in unique) { unique = unique + [canonical] }
    }
  }
  let sorted = unique |> sort()
  Ok([Path(name) for name in sorted])
}

type Match = {location: Path, ticket: backlog.Ticket}

proc selected(location: Path, id: Str) -> Result[Match?, Error] {
  let ticket = backlog.lookup(location, backlog.read(location)?, id)?
  if let found = ticket { return Ok(Match(location: location, ticket: found)) }
  Ok(null)
}

## Test whether the nearest Markdown backlog holds the ticket.
export proc has_ticket(id: Str) -> Result[Bool, Error] {
  return Ok(false) unless backlog.valid_id(id)?
  if let location = nearest("TODO.md")? { return Ok(selected(location, id)? != null) }
  Ok(false)
}

## A full record and the Git root that owns it.
export type Shown = {root: Path, ticket: backlog.Ticket}

## Find and validate the requested record, returning its Git root when available.
export proc show(id: Str, filename: Str?, tool_root: Path) -> Result[Shown, Error] {
  return Err(backlog.TodoError.Invalid(f"{id}: invalid ticket ID")) when !backlog.valid_id(id)?
  var found: Match? = null
  if let name = filename {
    found = selected(locate(name)?, id)?
  } else {
    if let location = nearest("TODO.md")? {
      found = selected(location, id)?
    }
    if found == null {
      let matches: List[Match] = collect {
        for candidate in show_candidates(tool_root)? {
          if let entry = selected(candidate, id)? { yield entry }
        }
      }
      if matches.len() > 1 {
        let names = [entry.location.display() for entry in matches].join(separator: ", ")
        return Err(backlog.TodoError.Invalid(f"{id}: ambiguous ticket ID: {names}"))
      }
      if !matches.is_empty() { found = matches[0] }
    }
  }
  if let entry = found {
    let directory = entry.location.dirname()
    let git = run.capture --text git -C $directory rev-parse --show-toplevel
    let root = if git.status.exited_with(0) { Path(git.stdout.trim()) } else { directory }
    return Ok(Shown(root: root.resolve()?, ticket: entry.ticket))
  }
  Err(backlog.TodoError.Invalid(f"{id}: ticket not found"))
}
