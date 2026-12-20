##! What an agent's commits may hold before they reach a repository of this machine.
##!
##! Git here has already checked the objects one by one. This checks what they add up to: how much they are, and where a
##! checkout of any of them would lead. Trees are compared level by level with the tree before them, so that a tree which
##! repeats itself is counted as often as a checkout would write it, and counting ends at a limit.

use environment
use host_git
use text

## A bundle that claims more objects is refused before Git unpacks it. Every later list is as long as this at most.
export const MOST_OBJECTS = 100000
# As much as a whole bundle may have in compressed form.
const OBJECT_BYTES = 67108864
# What the commits may take on this machine's disk when all of them are checked out one after another.
const TOTAL_BYTES = 536870912
# An agent's work on one task has far fewer. It bounds how often the checks below repeat.
const MOST_COMMITS = 1000
# Files and directories that the commits add or change, each counted once for each commit and place.
const MOST_CHANGES = 100000
# Deeper trees do not fit into the length of a path that macOS allows.
const MOST_LEVELS = 64
# Links that the commits add or change, each counted once for each commit that holds it.
const MOST_LINKS = 10000
# The longest path that macOS allows.
const TARGET_BYTES = 1024
# How much of a list of paths fits into one command line everywhere.
const ARGUMENT_BYTES = 65536

type Commit = {tree: Str, before: Str}
type Change = {name: Str, mode: Str, id: Str, before: Str}
# A directory of one commit whose content differs from what was there before.
type Place = {location: Str, tree: Str, before: Str}
type Entry = {mode: Str, id: Str}

const DIRECTORY = "040000"
const LINK = "120000"
const NOTHING = "000000"
const FILES = ["100644", "100755"]

pure refused(why: Str) -> Error {
  environment.EnvironmentError.Refused(why)
}

pure pair(tree: Str, before: Str) -> Str { f"{before} {tree}" }

pure inside_of(location: Str, name: Str) -> Str {
  if location == "" { name } else { f"{location}/{name}" }
}

# A name as a file system that ignores case and invisible characters sees it.
pure folded(name: Str) -> Str {
  rx"[\x{200c}-\x{200f}\x{202a}-\x{202e}\x{206a}-\x{206f}\x{feff}]".replace(name, with: "").lower().replace("\u{17f}", with: "s")
}

# Git takes a directory for a repository when it holds HEAD and either these two directories or a file that names another place for them.
pure is_repository(names: List[Str]) -> Bool {
  let seen = [folded(name) for name in names]
  "head" in seen and ("commondir" in seen or ("objects" in seen and "refs" in seen))
}
const REPOSITORY_NAMES = ["head", "commondir", "objects", "refs"]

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

# What the objects say about their sizes, which Git reads without unpacking them.
proc check_sizes(quarantine: host_git.Repository, base: Str, head: Str) -> Result[Unit, Error] {
  let ids = host_git.said(quarantine, ["rev-list", "--objects", "--no-object-names", f"{base}..{head}"])?
  if ids.count_lines() > MOST_OBJECTS { return Err(refused(f"it has more than {MOST_OBJECTS} objects")) }
  var total = 0
  for line in host_git.answered(quarantine, ["cat-file", "--batch-check=%(objectsize)"], ids)?.lines() {
    let size = match line.parse_int_decimal() {
      Ok(found) => found
      Err(_) => { return Err(refused(f"an object is missing: {line}")) }
    }
    if size > OBJECT_BYTES { return Err(refused(f"it has an object of {size} bytes, more than {OBJECT_BYTES}")) }
    total += size
    if total > TOTAL_BYTES { return Err(refused(f"its objects have more than {TOTAL_BYTES} bytes")) }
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

# Fail if one of these trees, each changed or made by the commits, would be a repository to Git.
proc check_repositories(quarantine: host_git.Repository, trees: Map[Str], suspects: Map[Bool]) -> Result[Unit, Error] {
  let ids = trees.keys()
  let heads = host_git.answered(quarantine, ["cat-file", "--batch-check=%(objecttype)"], [f"{id}:HEAD\n" for id in ids].join(""))?.lines()
  if heads.len() != ids.len() { return Err(refused("Git did not answer for each of its trees")) }
  for i in range(ids.len()) {
    if ids[i] not in suspects and heads[i].ends_with(" missing") { continue }
    if is_repository(host_git.said(quarantine, ["ls-tree", "-z", "--name-only", ids[i]])?.split("\0")) {
      return Err(refused(f"{if trees[ids[i]] == "" { "its top directory" } else { trees[ids[i]] }} has the form of a Git repository, whose settings can name programs to run"))
    }
  }
  Ok()
}

# Check every entry that the commits add or change, and return where links are among them.
proc changed_links(quarantine: host_git.Repository, commits: List[Commit]) -> Result[List[Str], Error] {
  let empty = host_git.said(quarantine, ["hash-object", "-t", "tree", "--stdin"])?.trim()
  var places = [Place(location: "", tree: commit.tree, before: commit.before) for commit in commits if commit.tree != commit.before]
  var links: Map[Bool] = {}
  var count = 0
  var level = 0
  while !places.is_empty() {
    level += 1
    if level > MOST_LEVELS { return Err(refused(f"its directories are more than {MOST_LEVELS} levels deep")) }
    var pairs: Map[Bool] = {}
    var trees: Map[Str] = {}
    for place in places {
      pairs[pair(place.tree, place.before)] = true
      trees[place.tree] = place.location
    }
    let differences = compared(quarantine, pairs.keys())?
    var suspects: Map[Bool] = {}
    var next: List[Place] = []
    for place in places {
      for change in differences.get(pair(place.tree, place.before)) ?? [] {
        if change.mode == NOTHING { continue }
        let location = inside_of(place.location, change.name)
        count += 1
        if count > MOST_CHANGES { return Err(refused(f"it adds or changes more than {MOST_CHANGES} files and directories")) }
        if folded(change.name) in REPOSITORY_NAMES { suspects[place.tree] = true }
        if change.mode == DIRECTORY {
          next += [Place(location:, tree: change.id, before: if change.before == "" { empty } else { change.before })]
        } else if change.mode == LINK {
          links[location] = true
        } else if change.mode not in FILES {
          return Err(refused(f"{location} is neither a file, a directory nor a link, but a submodule or something unknown"))
        }
      }
    }
    check_repositories(quarantine, trees, suspects)?
    places = next
  }
  Ok(links.keys())
}

# What a tree has at these places, without what is missing.
proc entries(quarantine: host_git.Repository, tree: Str, locations: List[Str]) -> Result[Map[Entry], Error] {
  var found: Map[Entry] = {}
  var i = 0
  while i < locations.len() {
    var words: List[Str] = []
    var size = 0
    while i < locations.len() and (words.is_empty() or size + locations[i].byte_len() < ARGUMENT_BYTES) {
      words += [locations[i]]
      size += locations[i].byte_len() + 1
      i += 1
    }
    for item in host_git.said(quarantine, ["--literal-pathspecs", "ls-tree", "-t", "-z", tree, "--"] + words)?.split("\0")[..-1] {
      let parts = item.split("\t", 1)
      let fields = parts[0].fields()
      if parts.len() != 2 or fields.len() != 3 { return Err(refused("Git listed its trees in an unknown form")) }
      found[parts[1]] = Entry(mode: fields[0], id: fields[2])
    }
  }
  Ok(found)
}

## The directories that a link leads through and the file or directory where it ends, or null unless it has the form
## that is allowed: first ".." or "." and then names, without control characters, and inside the repository.
##
## A ".." after a name is refused, because what it means depends on whether that name is a link.
export pure steps(location: Str, target: Bytes) -> List[Str]? {
  let words = match target.utf8() {
    Ok(found) => found
    Err(_) => { return null }
  }
  if words == "" or words.starts_with("/") or rx"[\x00-\x1f\x{7f}-\x{9f}]".matches(words) { return null }
  var place = location.split("/")[..-1]
  var passed: List[Str] = []
  for part in words.split("/") {
    if part == "" { continue }
    if part in [".", ".."] {
      if !passed.is_empty() { return null }
      if part == ".." {
        if place.is_empty() { return null }
        place = place[..-1]
      }
      continue
    }
    place += [part]
    passed += [place.join("/")]
  }
  if passed.is_empty() or passed.len() > MOST_LEVELS { null } else { passed }
}

# Whether a path climbs after a name. Where that leads depends on whether the name is a link.
pure turns_back(target: Bytes) -> Bool {
  var named = false
  for part in text.decoded(target).split("/") {
    if part == ".." and named { return true }
    if part not in ["", ".", ".."] { named = true }
  }
  false
}

# What these links hold, without those that hold more than a path can have.
proc targets_of(quarantine: host_git.Repository, ids: List[Str]) -> Result[Map[Bytes], Error] {
  var short: List[Str] = []
  for line in host_git.answered(quarantine, ["cat-file", "--batch-check=%(objectname) %(objectsize)"], [f"{id}\n" for id in ids].join(""))?.lines() {
    let fields = line.fields()
    if fields.len() == 2 and fields[1].parse_int_decimal()? <= TARGET_BYTES { short += [f"{fields[0]} {fields[1]}"] }
  }
  let held = host_git.printed(quarantine, ["cat-file", "--batch=%(objectname) %(objectsize)"], [f"{line.fields()[0]}\n" for line in short].join(""))?
  var found: Map[Bytes] = {}
  var at = 0
  for line in short {
    let size = line.fields()[1].parse_int_decimal()?
    let start = at + line.byte_len() + 1
    if held.slice(at, line.byte_len()) != bytes.from_text(line) { return Err(refused("Git listed its links in an unknown form")) }
    found[line.fields()[0]] = held.slice(start, size)
    at = start + size + 1
  }
  Ok(found)
}

# The first link that base has, and that a new link could turn out of the repository.
proc turned_by_links(quarantine: host_git.Repository, base: Str) -> Result[Str?, Error] {
  var links: Map[Str] = {}
  for item in host_git.said(quarantine, ["ls-tree", "-r", "-z", base])?.split("\0")[..-1] {
    let parts = item.split("\t", 1)
    if parts[0].starts_with(LINK) { links[parts[1]] = parts[0].fields()[2] }
  }
  let targets = targets_of(quarantine, links.values())?
  for location in links.keys() {
    if turns_back(targets.get(links[location]) ?? bytes.from_text("x/..")) { return Ok(location) }
  }
  Ok(null)
}

# Fail unless every one of these links that a commit holds ends at a file or directory of the same commit, and passes
# through directories only. What base already had at a place is the owner's.
proc check_links(quarantine: host_git.Repository, commits: List[Commit], base: Str, links: List[Str]) -> Result[Unit, Error] {
  if links.is_empty() { return Ok() }
  let owned = entries(quarantine, base, links)?
  var seen: Map[Bool] = {}
  var count = 0
  for commit in commits {
    if commit.tree in seen { continue }
    seen[commit.tree] = true
    let held = entries(quarantine, commit.tree, links)?
    var new: Map[Str] = {}
    var wanted: Map[List[Str]] = {}
    for location in held.keys() {
      let entry = held[location]
      if entry.mode != LINK or (location in owned and owned[location] == entry) { continue }
      count += 1
      if count > MOST_LINKS { return Err(refused(f"it has more than {MOST_LINKS} links to check")) }
      new[location] = entry.id
    }
    let targets = targets_of(quarantine, new.values())?
    for location in new.keys() {
      if new[location] not in targets { return Err(refused(f"the link {location} is longer than {TARGET_BYTES} bytes")) }
      if let passed = steps(location, targets[new[location]]) {
        wanted[location] = passed
      } else {
        return Err(refused(f"the link {location} could lead out of the repository: only a plain relative path to a file or directory in it is allowed"))
      }
    }
    var places: Map[Bool] = {}
    for location in wanted.keys() { for place in wanted[location] { places[place] = true } }
    let there = entries(quarantine, commit.tree, places.keys())?
    for location in wanted.keys() {
      let passed = wanted[location]
      for i in range(passed.len()) {
        let mode = if passed[i] in there { there[passed[i]].mode } else { NOTHING }
        if mode == NOTHING { return Err(refused(f"the link {location} leads to {passed[i]}, which its commit does not have")) }
        if mode == LINK { return Err(refused(f"the link {location} leads through another link, {passed[i]}")) }
        if mode != DIRECTORY and (i + 1 < passed.len() or mode not in FILES) { return Err(refused(f"the link {location} leads through {passed[i]}, which is no directory")) }
      }
    }
  }
  if count > 0 {
    if let turned = turned_by_links(quarantine, base)? { return Err(refused(f"it adds or changes links, and {turned}, which the repository had before, has .. after a name, so that a link could turn it")) }
  }
  Ok()
}

## Fail unless each commit from base to head is one that this machine can check out safely. base is trusted.
export proc check(quarantine: host_git.Repository, base: Str, head: Str) -> Result[Unit, Error] {
  if !host_git.agrees(quarantine, ["merge-base", "--is-ancestor", base, head])? { return Err(refused(f"it no longer contains {base}, the commit it started from")) }
  let commits = commits_after(quarantine, base, head)?
  check_sizes(quarantine, base, head)?
  check_links(quarantine, commits, base, changed_links(quarantine, commits)?)
}
