##! The branch that an agent works on inside an environment, and the way its commits reach a repository of this machine.

use environment
use host_git
use incoming
use text

## What an environment holds beyond the commit it started from.
export type Work = {head: Str, commits: Int, changed: List[Str], uncommitted: List[Str]}

# It is read into memory here, and what it holds has limits of its own.
const BUNDLE = environment.Bounds(seconds: 120, bytes: 67108864)
# For all of a fetch. 1,000 commits with ten changes each took 4 seconds.
const FETCH_SECONDS = 300
# More than the names of one branch and one commit need.
const HEADER_BYTES = 65536
const NAME_LIST_BYTES = 1048576

const CLEAN = r"""head=$(git rev-parse --verify "HEAD^{commit}") || exit
changes=$(git status --porcelain) || exit
[ -z "$changes" ] || { echo "its workspace has changes that are not committed" >&2; exit 1; }
printf '%s' "$head"
"""
# An agent needs an author to commit. It is not the name of anybody on this machine.
const BEGIN = r"""head=$(git rev-parse HEAD) || exit
[ "$head" = "$2" ] || { echo "its commit is not $2" >&2; exit 1; }
git switch --quiet --create "$1" || exit
git config user.name >/dev/null || git config user.name "$3" || exit
git config user.email >/dev/null || git config user.email "$3@swarm.invalid"
"""
# No file name is empty, so an empty item separates the two lists.
const SURVEY = r"""head=$(git rev-parse --verify "refs/heads/$2^{commit}") || exit
commits=$(git rev-list --count "$1..$head") || exit
printf '%s\0%s\0' "$head" "$commits"
git diff --name-only -z --no-renames "$1" "$head" || exit
printf '\0'
git status --porcelain -z --no-renames --untracked-files=all
"""

pure is_commit(word: Str) -> Bool {
  match regex.compile("^([0-9a-f]{40}|[0-9a-f]{64})$") {
    Ok(form) => form.matches(word)
    Err(_) => false
  }
}

proc inside(target: environment.Environment, source: Str, words: List[Str], what: Str) -> Result[Bytes, Error] {
  let reply = environment.inside(target, ["/bin/sh", "-c", source, "sh"] + words, bytes.from_text(""), environment.Bounds(seconds: environment.SHORT.seconds, bytes: NAME_LIST_BYTES))?
  environment.whole(reply, f"{target.name}: {what}")
}

pure commit(word: Str, target: environment.Environment) -> Result[Str, Error] {
  if is_commit(word) { Ok(word) } else { Err(environment.EnvironmentError.Failed(f"{target.name}: Git named no commit")) }
}

## The commit that an environment is at. Fails if its workspace is not a Git repository without uncommitted changes.
export proc clean_commit(target: environment.Environment) -> Result[Str, Error] {
  commit(text.decoded(inside(target, CLEAN, [], "cannot start from this workspace")?), target)
}

## Start a branch at a commit that the environment must be at.
export proc begin(target: environment.Environment, branch: Str, base: Str) -> Result[Unit, Error] {
  let _ = inside(target, BEGIN, [branch, base, target.name], "cannot start a branch")?
  Ok()
}

## What was done on the branch since its first commit, and what was left uncommitted.
export proc survey(target: environment.Environment, branch: Str, base: Str) -> Result[Work, Error] {
  let items = environment.separated(inside(target, SURVEY, [base, branch], "cannot read its results")?)
  if items.len() < 3 { return Err(environment.EnvironmentError.Failed(f"{target.name}: its results are incomplete")) }
  var changed: List[Str] = []
  var uncommitted: List[Str] = []
  var committed = true
  for item in items[2..] {
    if item == "" {
      committed = false
    } else if committed {
      changed += [item]
    } else {
      # Two letters, a space and the name.
      let parts = rx"^[ A-Z?!]{2} ([\s\S]+)$".captures(item)
      if parts.len() != 2 { return Err(environment.EnvironmentError.Failed(f"{target.name}: its results have an unknown form")) }
      uncommitted += [parts[1]]
    }
  }
  Ok(Work(head: commit(items[0], target)?, commits: items[1].parse_uint()?, changed:, uncommitted:))
}

# How many objects a bundle claims to have: the number that follows its header, an empty line and the word PACK. 0 if there is none.
pure claimed_objects(bundle: Bytes) -> Int {
  let size = if bundle.len() < HEADER_BYTES { bundle.len() } else { HEADER_BYTES }
  if size < 14 { return 0 }
  for at in range(size - 13) {
    if bundle.slice(at, 2) == b"\n\n" {
      return if bundle.slice(at + 2, 4) == b"PACK" { bytes.unpack_be(bundle.slice(at + 10, 4), 4) ?? 0 } else { 0 }
    }
  }
  0
}

# Make a repository beside the bundle that can read the objects of another one, and has the bundle's branch.
proc quarantined(bundle: Path, base: Str, reference: Str, repository: host_git.Repository) -> Result[host_git.Repository, Error] {
  let quarantine = host_git.Repository(place: fp"{repository.scratch}/quarantine.git", scratch: repository.scratch, deadline: repository.deadline)
  let objects = host_git.said(repository, ["rev-parse", "--path-format=absolute", "--git-path", "objects"])?.trim()
  let _ = host_git.said(repository, ["init", "--quiet", "--bare", "--template=", f"--object-format={if base.byte_len() == 64 { "sha256" } else { "sha1" }}", quarantine.place.display()])?
  fp"{quarantine.place}/objects/info".mkdir(parents: true)?
  fp"{quarantine.place}/objects/info/alternates".write(f"{objects}\n")?
  let _ = host_git.said(quarantine, ["update-ref", "refs/heads/base", base])?
  # Kept as the pack it came in, so that what it claims is never written out.
  let _ = host_git.said(quarantine, ["-c", "fetch.unpackLimit=1", "fetch", "--quiet", "--no-tags", bundle.display(), f"{reference}:{reference}"])?
  Ok(quarantine)
}

## Bring the commits of an environment's branch into a repository of this machine, as the same branch, and return its
## last commit. They arrive as a Git bundle, and are checked in a repository of their own first.
export proc fetch(target: environment.Environment, branch: Str, base: Str, into: Path) -> Result[Str, Error] {
  tempdir scratch {
    let repository = host_git.Repository(place: into, scratch: scratch.resolve()?, deadline: time.monotonic()? + FETCH_SECONDS * 1000000000)
    if !(host_git.agrees(repository, ["cat-file", "-e", f"{base}^{{commit}}"]) is Ok(true)) {
      return Err(environment.EnvironmentError.Refused(f"{into.display()} does not have {base}, the commit that {target.name} started from"))
    }
    let reference = f"refs/heads/{branch}"
    let made = environment.inside_to(target, ["git", "bundle", "create", "--quiet", "-", reference, f"^{base}"], bytes.from_text(""), BUNDLE, scratch)?
    let content = environment.whole(made, f"{target.name}: cannot bundle {branch}")?
    let claimed = claimed_objects(content)
    if claimed < 1 or claimed > incoming.MOST_OBJECTS { return Err(environment.EnvironmentError.Refused(f"{target.name}: the bundle has {claimed} objects, not between 1 and {incoming.MOST_OBJECTS}")) }
    let bundle = fp"{repository.scratch}/output"
    let heads = host_git.said(repository, ["bundle", "list-heads", bundle.display()])?.lines()
    let named = if heads.len() == 1 { heads[0].split(" ", 1) } else { [] }
    if named.len() != 2 or named[1] != reference or !is_commit(named[0]) { return Err(environment.EnvironmentError.Refused(f"the bundle from {target.name} does not hold {branch} alone")) }
    let head = named[0]
    if head == base { return Err(environment.EnvironmentError.Refused(f"{branch} has no commit of its own: the bundle from {target.name} names the one it started from")) }
    let trees = host_git.working_trees(repository)?
    let hooks = host_git.hook_places(repository, trees)?
    let quarantine = quarantined(bundle, base, reference, repository)?
    if host_git.said(quarantine, ["rev-parse", reference])?.trim() != head { return Err(environment.EnvironmentError.Refused(f"the bundle from {target.name} does not hold the commit that it names")) }
    match incoming.check(quarantine, base, head, trees, hooks) {
      Ok(_) => {}
      Err(failure) => { return Err(environment.EnvironmentError.Refused(f"{branch} is refused: {failure.message}")) }
    }
    let _ = host_git.said(repository, ["fetch", "--quiet", "--no-tags", "--no-write-fetch-head", "--no-recurse-submodules", quarantine.place.display(), f"{reference}:{reference}"])?
    head
  }
}
