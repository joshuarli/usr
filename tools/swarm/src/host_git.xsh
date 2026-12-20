##! Git on this machine, for repositories that hold what an agent made.
##!
##! It gets none of the caller's variables, such as GIT_DIR, except HOME, which a repository's own settings can mention as
##! ~. Only the search for hooks reads the settings of the user and the system. Git works within limits, because a small
##! pack can claim objects of any size.

use environment
use text

## A repository, a directory for what Git is asked, and the monotonic time at which all work for one purpose has to be done.
export type Repository = {place: Path, scratch: Path, deadline: Int}

# Git refuses to allocate more than this at once, on every system. It allocates an object as a whole, by the size that
# the object claims, so this has to exceed the largest one that is allowed.
const LARGEST_ALLOCATION = "128m"
# For Git as a whole, where the system can limit that. macOS cannot.
const MEMORY_KIB = "4194304"
# Of what it prints, all of which is read into memory here. The lists of 16 MiB of directories take less.
const OUTPUT_BYTES = 67108864
const COMPLAINT_BYTES = 2000

const WITHIN_LIMITS = r"""ulimit -v "$1" 2>/dev/null
bytes=$2 kept=$3
shift 3
{ git "$@"; echo "$?" >"$kept/ended"; } | head -c "$bytes" >"$kept/printed"
exit "$(cat "$kept/ended")"
"""
const SETTINGS = ["-c", "fetch.fsckObjects=true", "-c", "pack.threads=1", "-c", "core.deltaBaseCacheLimit=16m", "-c", "gc.auto=0", "-c", "maintenance.auto=false"]

# Without the settings of the user and the system, and the variables that name those settings.
const NO_SETTINGS = ["GIT_CONFIG_NOSYSTEM=1", "GIT_CONFIG_GLOBAL=/dev/null"]
const NAMES_OF_SETTINGS = ["XDG_CONFIG_HOME", "GIT_CONFIG_GLOBAL", "GIT_CONFIG_SYSTEM", "GIT_CONFIG_NOSYSTEM"]

type Ended = {code: Int, output: Bytes, errors: Str}

proc captured(repository: Repository, variables: List[Str], words: List[Str], input: Path, milliseconds: Int) -> Result[Ended, Error] {
  let out = run.capture --bytes --timeout=time.millis(milliseconds) /usr/bin/env -i @variables /bin/sh -c $WITHIN_LIMITS git $MEMORY_KIB f"{OUTPUT_BYTES + 1}" $repository.scratch -C $repository.place @SETTINGS @words < $input
  let complaint = text.decoded(out.stderr.slice(0, COMPLAINT_BYTES)).trim()
  let output = fp"{repository.scratch}/printed".read_bytes()?
  if output.len() > OUTPUT_BYTES { return Err(environment.EnvironmentError.Refused(f"Git printed more than {OUTPUT_BYTES} bytes about it")) }
  Ok(Ended(code: out.status.exit_code() ?? 1, output:, errors: complaint))
}

proc run_git(repository: Repository, settings: List[Str], words: List[Str], input: Path) -> Result[Ended, Error] {
  let variables = [f"PATH={env.get("PATH")?}", f"TMPDIR={repository.scratch.display()}", "LC_ALL=C", f"HOME={env.get("HOME")?}", "GIT_TERMINAL_PROMPT=0", f"GIT_ALLOC_LIMIT={LARGEST_ALLOCATION}"] + settings
  let late = environment.EnvironmentError.Refused("the time for all of its checks is over")
  let left = (repository.deadline - time.monotonic()?) / 1000000
  if left < 1 { return Err(late) }
  match captured(repository, variables, words, input, left) {
    Err(ProcessError.Timeout {..}) => Err(late)
    outcome => outcome
  }
}

pure checked(ended: Ended) -> Result[Bytes, Error] {
  if ended.code == 0 { Ok(ended.output) } else { Err(environment.EnvironmentError.Refused(f"Git: {if ended.errors == "" { f"exit status {ended.code}" } else { ended.errors }}")) }
}

pure as_text(output: Bytes) -> Result[Str, Error] {
  match output.utf8() {
    Ok(found) => Ok(found)
    Err(_) => Err(environment.EnvironmentError.Refused("it has a name that is not UTF-8"))
  }
}

## What Git printed when it was given lines to read, as text. Fails if Git did.
export proc answered(repository: Repository, words: List[Str], lines: Str) -> Result[Str, Error] {
  let asked = fp"{repository.scratch}/asked"
  asked.write(lines)?
  as_text(checked(run_git(repository, NO_SETTINGS, words, asked)?)?)
}

## What Git printed without reading anything, as text.
export proc said(repository: Repository, words: List[Str]) -> Result[Str, Error] {
  answered(repository, words, "")
}

## Whether a command of Git that answers with its exit status said yes.
export proc agrees(repository: Repository, words: List[Str]) -> Result[Bool, Error] {
  let ended = run_git(repository, NO_SETTINGS, words, p"/dev/null")?
  if ended.code == 1 { return Ok(false) }
  let _ = checked(ended)?
  Ok(true)
}

# A path without links, as far as it exists.
proc real(location: Path) -> Path {
  if let Ok(found) = location.resolve() { return found }
  if location.parent() == location { return location }
  fp"{real(location.parent())}/{location.name()}"
}

## Where the owner's core.hooksPath lies in the repository's working trees, relative to their top. It is read with the
## owner's settings, which Git will use at a checkout. Reading them runs nothing.
export proc hook_places(repository: Repository) -> Result[List[Str], Error] {
  let settings = [f"{name}={env.get(name) ?? ""}" for name in NAMES_OF_SETTINGS if env.get(name) is Ok(_)]
  let ended = run_git(repository, settings, ["config", "-z", "--get-all", "--path", "core.hooksPath"], p"/dev/null")?
  # It says with 1 that there is none.
  if ended.code == 1 { return Ok([]) }
  let values = as_text(checked(ended)?)?.split("\0")[..-1]
  let trees = [line.split(" ", 1)[1] for line in said(repository, ["worktree", "list", "--porcelain", "-z"])?.split("\0") if line.starts_with("worktree ")]
  var places: List[Str] = []
  for tree in trees {
    for value in values {
      let named = if value.starts_with("/") { Path(value) } else { fp"{tree}/{value}" }
      for {top, found} in [{top: Path(tree).normalize(), found: named.normalize()}, {top: real(Path(tree)), found: real(named)}] {
        if let Ok(place) = found.strip_prefix(top) { places += [if place.display() == "." { "" } else { place.display() }] }
      }
    }
  }
  Ok(places)
}
