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
const LARGEST_ALLOCATION = b"128m"
# For each process of Git, where the system can limit that. macOS cannot.
const MEMORY_BYTES = 4294967296
# Of what it prints, all of which is read into memory here. The lists of 16 MiB of directories take less.
const OUTPUT_BYTES = 67108864
const COMPLAINT_BYTES = 2000
# As many as macOS and Linux follow at most.
const MOST_LINKS = 40

const SETTINGS = ["-c", "fetch.fsckObjects=true", "-c", "pack.threads=1", "-c", "core.deltaBaseCacheLimit=16m", "-c", "gc.auto=0", "-c", "maintenance.auto=false"]

# Without the settings of the user and the system, and the variables that name those settings.
const NO_SETTINGS: Map[Bytes] = {GIT_CONFIG_NOSYSTEM: b"1", GIT_CONFIG_GLOBAL: b"/dev/null"}
const NAMES_OF_SETTINGS = ["XDG_CONFIG_HOME", "GIT_CONFIG_GLOBAL", "GIT_CONFIG_SYSTEM", "GIT_CONFIG_NOSYSTEM"]

type Ended = {code: Int, output: Bytes, errors: Str}

proc captured(repository: Repository, variables: Map[Bytes], words: List[Str], input: Path, milliseconds: Int) -> Result[Ended, Error] {
  let git = process.command_argv("git", ["git", "-C", repository.place.display()] + SETTINGS + words, env: variables, env_clear: true, stdin: input, timeout: time.millis(milliseconds))
  let address_space = if system.uname()?.sysname == "Linux" { MEMORY_BYTES } else { null }
  match process.capture(git, max_output: OUTPUT_BYTES, address_space:) {
    Ok(out) => Ok(Ended(code: out.status.exit_code() ?? 1, output: out.stdout, errors: text.decoded(out.stderr.slice(0, COMPLAINT_BYTES)).trim()))
    Err(ProcessError.CaptureLimit {..}) => Err(environment.EnvironmentError.Refused(f"Git printed more than {OUTPUT_BYTES} bytes about it"))
    Err(failure) => Err(failure)
  }
}

proc run_git(repository: Repository, settings: Map[Bytes], words: List[Str], input: Path) -> Result[Ended, Error] {
  var variables: Map[Bytes] = {PATH: bytes.from_text(env.get("PATH")?), TMPDIR: repository.scratch.bytes(), LC_ALL: b"C", HOME: bytes.from_text(env.get("HOME")?), GIT_TERMINAL_PROMPT: b"0", GIT_ALLOC_LIMIT: LARGEST_ALLOCATION}
  for name in settings.keys() { variables[name] = settings[name] }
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

# What Git, with the owner's settings as at a checkout, says in a directory. These commands run no program.
proc asked_there(repository: Repository, place: Str, words: List[Str]) -> Result[Ended, Error] {
  var settings: Map[Bytes] = {}
  for name in NAMES_OF_SETTINGS { if let Ok(value) = env.get(name) { settings[name] = bytes.from_text(value) } }
  run_git(Repository(place: Path(place), scratch: repository.scratch, deadline: repository.deadline), settings, ["rev-parse"] + words, p"/dev/null")
}

proc line_of(ended: Ended) -> Result[Str, Error] { Ok(as_text(checked(ended)?)?.split("\n")[..-1].join("\n")) }

## The tops of all working trees of a repository. Git lists the repository itself where it does not know the main one.
export proc working_trees(repository: Repository) -> Result[List[Str], Error] {
  let listed = [line.split(" ", 1)[1] for line in said(repository, ["worktree", "list", "--porcelain", "-z"])?.split("\0") if line.starts_with("worktree ")]
  var trees: List[Str] = []
  for place in [repository.place.display()] + listed {
    if !Path(place).exists()? { continue }
    let ended = asked_there(repository, place, ["--show-toplevel"])?
    if ended.code != 0 and "must be run in a work tree" in ended.errors { continue }
    let tree = line_of(ended)?
    if tree not in trees { trees += [tree] }
  }
  Ok(trees)
}

# Each link on the way to a place, and the place without links as far as it exists. Who changes one of them changes what is found.
proc passed(location: Str) -> Result[List[Str], Error] {
  var found: List[Str] = []
  var at: List[Str] = []
  var ahead = location.split("/")
  while !ahead.is_empty() {
    let name = ahead[0]
    ahead = ahead[1..]
    if name in ["", "."] { continue }
    if name == ".." {
      at = at[..-1]
      continue
    }
    let here = f"/{(at + [name]).join("/")}"
    if Path(here).is_symlink() is Ok(true) and found.len() < MOST_LINKS {
      found += [here]
      let target = Path(here).readlink()?.display()
      if target.starts_with("/") { at = [] }
      ahead = target.split("/") + ahead
    } else {
      at += [name]
    }
  }
  Ok(found + [f"/{at.join("/")}"])
}

## Where the hooks of these working trees lie inside of them, relative to their tops, in folded form and each with a /
## at its end. Each tree can have its own core.hooksPath, and a hook can be a link to a file of the working tree.
export proc hook_places(repository: Repository, trees: List[Str]) -> Result[List[Str], Error] {
  var found: List[Str] = []
  for tree in trees {
    let value = line_of(asked_there(repository, tree, ["--git-path", "hooks"])?)?
    let way = passed(if value.starts_with("/") { value } else { f"{tree}/{value}" })?
    found += way
    if Path(way[-1]).is_dir() is Ok(true) {
      for hook in fs.children(Path(way[-1]))? { found += passed(hook.path.display())? }
    }
  }
  var places: List[Str] = []
  for place in [text.folded(f"{place}/") for place in found] {
    for top in [text.folded(f"{tree}/") for tree in trees] {
      if place.starts_with(top) { places += [place.byte_slice(top.byte_len())] }
    }
  }
  Ok(places)
}
