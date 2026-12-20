##! The branch that an agent works on inside an environment, and the way its commits reach a repository of this machine.

use environment

## What an environment holds beyond the commit it started from.
export type Work = {head: Str, commits: Int, changed: List[Str], uncommitted: List[Str]}

type LinkChange = {location: Str, blob: Str}

const BUNDLE = environment.Bounds(seconds: 600, bytes: 67108864)
const GIT_TIMEOUT = 600s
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
  commit(environment.text(inside(target, CLEAN, [], "cannot start from this workspace")?), target)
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
      uncommitted += [item.byte_slice(3)]
    }
  }
  Ok(Work(head: commit(items[0], target)?, commits: items[1].parse_int()?, changed:, uncommitted:))
}

# Git on this machine, for a repository made here. The user's own Git settings do not apply to it.
proc quarantined(repository: Path, words: List[Str]) -> Result[Str, Error] {
  let out = env ({GIT_CONFIG_NOSYSTEM: "1", GIT_CONFIG_GLOBAL: "/dev/null", GIT_TERMINAL_PROMPT: "0"}) {
    run.capture --text --timeout=GIT_TIMEOUT git -C $repository -c fetch.fsckObjects=true -c gc.auto=0 @words
  }?
  if out.status.ok { Ok(out.stdout) } else { Err(environment.EnvironmentError.Refused(f"git {words[0]}: {out.stderr.trim()}")) }
}

## Whether a symbolic link leads out of the repository that holds it, or into its Git directory.
##
## A link is followed through other links, so `..` is accepted only at the start, where the directories above are real.
export pure leads_out(location: Str, destination: Str) -> Bool {
  if destination.starts_with("/") { return true }
  var place = location.split("/")[..-1]
  var descended = false
  for part in destination.split("/") {
    if part in ["", "."] { continue }
    if part == ".." {
      if descended or place.is_empty() { return true }
      place = place[..-1]
    } else {
      descended = true
      place += [part]
    }
  }
  place |> any { |part| part.lower() == ".git" }
}

proc changed_links(quarantine: Path, base: Str, head: Str) -> Result[List[LinkChange], Error] {
  let items = quarantined(quarantine, ["diff", "--raw", "-z", "--no-abbrev", "--no-renames", base, head])?.split("\0")
  var links: List[LinkChange] = []
  var i = 0
  while i + 1 < items.len() {
    let fields = items[i].fields()
    if fields[1] == "120000" { links += [LinkChange(location: items[i + 1], blob: fields[3])] }
    i += 2
  }
  Ok(links)
}

## Bring the commits of an environment's branch into a repository of this machine, as the same branch, and return its
## last commit. They arrive as a Git bundle, and are checked in a repository of their own first.
export proc fetch(target: environment.Environment, branch: Str, base: Str, repository: Path) -> Result[Str, Error] {
  let reference = f"refs/heads/{branch}"
  let start = f"{base}^{{commit}}"
  let refspec = f"{reference}:{reference}"
  let holds_base = run.capture --text git -C $repository cat-file -e $start
  if !holds_base.status.ok { return Err(environment.EnvironmentError.Refused(f"{repository.display()} does not have {base}, the commit that {target.name} started from")) }
  let objects = (run.text git -C $repository rev-parse --path-format=absolute --git-path objects)?.trim()
  tempdir scratch {
    let made = environment.inside_to(target, ["git", "bundle", "create", "--quiet", "-", reference, f"^{base}"], bytes.from_text(""), BUNDLE, scratch)?
    let _ = environment.whole(made, f"{target.name}: cannot bundle {branch}")?
    let bundle = fp"{scratch}/output"
    let quarantine = fp"{scratch}/quarantine.git"
    let _ = quarantined(scratch, ["init", "--quiet", "--bare", "--template=", quarantine.display()])?
    fp"{quarantine}/objects/info".mkdir(parents: true)?
    fp"{quarantine}/objects/info/alternates".write(f"{objects}\n")?
    let _ = quarantined(quarantine, ["update-ref", "refs/heads/base", base])?
    let heads = quarantined(quarantine, ["bundle", "list-heads", bundle.display()])?.lines()
    let named = if heads.len() == 1 { heads[0].split(" ", 1) } else { [] }
    if named.len() != 2 or named[1] != reference or !is_commit(named[0]) { return Err(environment.EnvironmentError.Refused(f"the bundle from {target.name} does not hold {branch} alone")) }
    let head = named[0]
    let _ = quarantined(quarantine, ["fetch", "--quiet", "--no-tags", bundle.display(), refspec])?
    if quarantined(quarantine, ["merge-base", "--is-ancestor", base, head]) is Err(_) { return Err(environment.EnvironmentError.Refused(f"{branch} no longer contains {base}, the commit it started from")) }
    for link in changed_links(quarantine, base, head)? {
      if leads_out(link.location, quarantined(quarantine, ["cat-file", "blob", link.blob])?) {
        return Err(environment.EnvironmentError.Refused(f"{branch} has a symbolic link that leads out of the repository: {json.encode(link.location)?}"))
      }
    }
    run git -C $repository fetch --quiet --no-tags --no-recurse-submodules --no-auto-maintenance --no-write-fetch-head $quarantine $refspec
    head
  }
}
