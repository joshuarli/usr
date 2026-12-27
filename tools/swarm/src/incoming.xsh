##! What an agent's commits may hold before they reach a repository of this machine.
##!
##! Git here has already checked the objects one by one. This checks what they add up to: how much they are, and what a
##! checkout of any of them would make. Trees are compared level by level with the tree before them, so that a tree which
##! repeats itself is counted as often as a checkout would write it, and counting ends at a limit.

use environment
use host_git
use text

## A bundle that claims more objects is refused before Git unpacks it. Every later list is as long as this at most.
export const MOST_OBJECTS = 100000
# As much as a whole bundle may have in compressed form.
const OBJECT_BYTES = 67108864
# The new directory lists and commits together. All of them are read into memory here, and Git prints several times as much.
const LISTS_BYTES = 16777216
# What the added and changed files would take if each commit was checked out after the one before.
const TOTAL_BYTES = 536870912
# An agent's work on one task has far fewer. It bounds how often the checks below repeat.
const MOST_COMMITS = 1000
# Files and directories that the commits add or change, each counted once for each commit and place.
const MOST_CHANGES = 100000
# The longest path that macOS allows.
const PATH_BYTES = 1024

type Commit = {tree: Str, before: Str}
type Claim = {kind: Str, size: Int}
type Change = {name: Str, mode: Str, id: Str, before: Str}
# A directory of one commit whose content differs from what was there before.
type Place = {location: Str, tree: Str, before: Str}

const DIRECTORY = "040000"
const LINK = "120000"
const NOTHING = "000000"
const FILES = ["100644", "100755"]
# They choose programs of this machine's settings for the files beside them, or tell one where to connect.
const SETTINGS = [".gitattributes", ".lfsconfig"]
# Letters and marks that macOS joins with the letter before them. What they give is the same name as the joined letter,
# and XSH has no Unicode normalization to compare the two.
const PIECES = rx"[\x{300}-\x{36f}\x{1100}-\x{11ff}\x{3099}\x{309a}]"

pure refused(why: Str) -> Error {
  environment.EnvironmentError.Refused(why)
}

pure pair(tree: Str, before: Str) -> Str { f"{before} {tree}" }

# The commits that base does not have, parents first, each with the tree that it is compared with: that of its first
# parent if it is one of them and so was checked before, and base's otherwise.
proc commits_after(quarantine: host_git.Repository, base: Str, head: Str) -> Result[List[Commit], Error] {
  let start = host_git.said(quarantine, ["rev-parse", f"{base}^{{tree}}"])?.trim()
  let listed = host_git.said(quarantine, ["rev-list", "--topo-order", "--reverse", f"--max-count={MOST_COMMITS + 1}", "--no-commit-header", "--format=%H %T %P", f"{base}..{head}"])?.lines()
  if listed.len() > MOST_COMMITS { return Err(refused(f"it has more than {MOST_COMMITS} commits")) }
  var trees: Map[Str] = {}
  var commits: List[Commit] = []
  for line in listed {
    let fields = line.fields()
    if fields.len() < 2 { return Err(refused("Git listed its commits in an unknown form")) }
    let parent = fields.get(2) ?? ""
    commits += [Commit(tree: fields[1], before: trees.get(parent) ?? start)]
    trees[fields[0]] = fields[1]
  }
  Ok(commits)
}

# What each of these objects claims to be, which Git reads without unpacking it.
proc claims(quarantine: host_git.Repository, ids: List[Str]) -> Result[List[Claim], Error] {
  var found: List[Claim] = []
  for line in host_git.answered(quarantine, ["cat-file", "--batch-check=%(objecttype) %(objectsize)"], [f"{id}\n" for id in ids].join(""))?.lines() {
    let fields = line.fields()
    if fields[-1] == "missing" { return Err(refused(f"the object {fields[0]} is missing")) }
    found += [Claim(kind: fields[0], size: fields[1].parse_int_decimal()?)]
  }
  if found.len() != ids.len() { return Err(refused("Git did not answer for each of its objects")) }
  Ok(found)
}

proc check_objects(quarantine: host_git.Repository, base: Str, head: Str) -> Result[Unit, Error] {
  let ids = host_git.said(quarantine, ["rev-list", "--objects", "--no-object-names", f"{base}..{head}"])?.lines()
  if ids.len() > MOST_OBJECTS { return Err(refused(f"it has more than {MOST_OBJECTS} objects")) }
  var lists = 0
  for claim in claims(quarantine, ids)? {
    if claim.size > OBJECT_BYTES { return Err(refused(f"it has an object of {claim.size} bytes, more than {OBJECT_BYTES}")) }
    if claim.kind != "blob" { lists += claim.size }
    if lists > LISTS_BYTES { return Err(refused(f"its directory lists and commits have more than {LISTS_BYTES} bytes")) }
  }
  Ok()
}

# What differs between each pair of trees, without what lies below.
proc compared(quarantine: host_git.Repository, pairs: List[Str]) -> Result[Map[List[Change]], Error] {
  var found: Map[List[Change]] = {}
  let answer = host_git.answered(quarantine, ["diff-tree", "--stdin", "--raw", "-z", "--no-abbrev", "--no-renames"], pairs.join("\n") + "\n")?
  var at = ""
  var changes: List[Change] = []
  let items = answer.split("\0")
  var i = 0
  while i + 1 < items.len() {
    # The pair comes on a line of its own before its first difference.
    let parts = items[i].split("\n")
    if parts.len() == 2 {
      if at != "" { found[at] = changes }
      at = parts[0]
      changes = []
    }
    let fields = parts[-1].fields()
    if parts.len() > 2 or fields.len() != 5 or at == "" { return Err(refused("Git compared its trees in an unknown form")) }
    changes += [Change(name: items[i + 1], mode: fields[1], id: fields[3], before: if fields[0] == f":{DIRECTORY}" { fields[2] } else { "" })]
    i += 2
  }
  if at != "" { found[at] = changes }
  Ok(found)
}

# Check all that a directory holds, because the danger lies in what is new together with what was there.
pure check_directory(location: Str, entries: List[Change]) -> Result[Unit, Error] {
  var seen: Map[Str] = {}
  for entry in entries {
    if PIECES.matches(entry.name) { return Err(refused(f"{location}{entry.name} has a letter in pieces, which macOS takes for the whole letter")) }
    let name = text.folded(entry.name)
    if let Ok(other) = seen.get(name) { return Err(refused(f"{location}{entry.name} and {location}{other} are one name on a file system that ignores case")) }
    if name == "head" and entry.mode != DIRECTORY { return Err(refused(f"it changes a directory that has the file {location}{entry.name}, which can make it a Git repository, whose settings can name programs to run")) }
    seen[name] = entry.name
  }
  Ok()
}

# Check one thing that a commit adds or changes. hooks are places in folded form, each with a / at its end.
pure check_change(location: Str, change: Change, hooks: List[Str]) -> Result[Unit, Error] {
  if location.byte_len() > PATH_BYTES { return Err(refused(f"it has a path of more than {PATH_BYTES} bytes")) }
  if change.mode == LINK { return Err(refused(f"it adds or changes the symbolic link {location}")) }
  if change.mode != DIRECTORY and change.mode not in FILES { return Err(refused(f"{location} is neither a file nor a directory, but a submodule or something unknown")) }
  if text.folded(change.name) in SETTINGS { return Err(refused(f"it adds or changes {location}, which chooses programs that Git runs at a checkout")) }
  let seen = text.folded(f"{location}/")
  for hook in hooks {
    if seen.starts_with(hook) { return Err(refused(f"it adds or changes {location}, where the repository finds its hooks")) }
  }
  Ok()
}

proc check_changes(quarantine: host_git.Repository, commits: List[Commit], trees: List[Str], hooks: List[Str]) -> Result[Unit, Error] {
  let empty = host_git.said(quarantine, ["hash-object", "-t", "tree", "--stdin"])?.trim()
  var places = [Place(location: "", tree: commit.tree, before: commit.before) for commit in commits if commit.tree != commit.before]
  var checked: Map[Bool] = {}
  var visited: Map[Bool] = {}
  var files: Map[Int] = {}
  var count = 0
  while !places.is_empty() {
    # Each tree is also compared with the empty one, which lists all of it.
    var pairs: Map[Bool] = {}
    for place in places {
      pairs[pair(place.tree, place.before)] = true
      if place.tree != empty { pairs[pair(place.tree, empty)] = true }
    }
    let differences = compared(quarantine, pairs.keys())?
    var next: List[Place] = []
    for place in places {
      let start = if place.location == "" { "" } else { f"{place.location}/" }
      if place.location not in visited {
        visited[place.location] = true
        for tree in trees {
          if fp"{tree}/{start}HEAD".is_dir() is Ok(false) { return Err(refused(f"it changes a directory where {tree}/{start}HEAD lies, which can make it a Git repository, whose settings can name programs to run")) }
        }
      }
      if place.tree not in checked {
        checked[place.tree] = true
        check_directory(start, differences.get(pair(place.tree, empty)) ?? [])?
      }
      for change in differences.get(pair(place.tree, place.before)) ?? [] {
        if change.mode == NOTHING { continue }
        count += 1
        if count > MOST_CHANGES { return Err(refused(f"it adds or changes more than {MOST_CHANGES} files and directories")) }
        let location = f"{start}{change.name}"
        check_change(location, change, hooks)?
        if change.mode == DIRECTORY {
          next += [Place(location:, tree: change.id, before: if change.before == "" { empty } else { change.before })]
        } else {
          files[change.id] = (files.get(change.id) ?? 0) + 1
        }
      }
    }
    places = next
  }
  let ids = files.keys()
  let found = claims(quarantine, ids)?
  var total = 0
  for i in range(ids.len()) {
    total += files[ids[i]] * found[i].size
    if total > TOTAL_BYTES { return Err(refused(f"its files have more than {TOTAL_BYTES} bytes, each counted at every place and in every commit that adds or changes it")) }
  }
  Ok()
}

## Fail unless each commit from base to head is one that this machine can check out safely. base is trusted. trees are the
## working trees of the repository that gets the commits, and hooks the places in them, in folded form, where it finds
## its hooks.
export proc check(quarantine: host_git.Repository, base: Str, head: Str, trees: List[Str], hooks: List[Str]) -> Result[Unit, Error] {
  if !host_git.agrees(quarantine, ["merge-base", "--is-ancestor", base, head])? { return Err(refused(f"it no longer contains {base}, the commit it started from")) }
  let commits = commits_after(quarantine, base, head)?
  check_objects(quarantine, base, head)?
  check_changes(quarantine, commits, trees, hooks)
}
