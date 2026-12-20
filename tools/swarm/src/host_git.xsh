##! Git on this machine, for repositories that hold what an agent made.
##!
##! It gets none of the caller's variables, such as GIT_DIR, and none of the settings of the user or the system. It works
##! within limits, because a small pack can claim objects of any size.

use environment
use text

## A repository, and a directory for what Git is asked.
export type Repository = {place: Path, scratch: Path}

# Git refuses to allocate more than this at once, on every system. It allocates an object as a whole, by the size that
# the object claims, so this has to exceed the largest one that is allowed.
const LARGEST_ALLOCATION = "128m"
# For Git as a whole, where the system can limit that. macOS cannot.
const MEMORY_KIB = "4194304"
const CPU_SECONDS = "120"
const TIMEOUT = 600s
const COMPLAINT_BYTES = 2000

const WITHIN_LIMITS = r"""ulimit -t "$1" || exit
ulimit -v "$2" 2>/dev/null
shift 2
git "$@"
ended=$?
[ "$ended" -ne 152 ] || echo "it needed too much of the processor's time" >&2
exit "$ended"
"""
const SETTINGS = ["-c", "fetch.fsckObjects=true", "-c", "pack.threads=1", "-c", "core.deltaBaseCacheLimit=16m", "-c", "gc.auto=0", "-c", "maintenance.auto=false"]

type Ended = {code: Int, output: Bytes, errors: Str}

proc run_git(repository: Repository, words: List[Str], input: Path) -> Result[Ended, Error] {
  let variables = [f"PATH={env.get("PATH")?}", f"TMPDIR={repository.scratch.display()}", "LC_ALL=C", "GIT_CONFIG_NOSYSTEM=1", "GIT_CONFIG_GLOBAL=/dev/null", "GIT_TERMINAL_PROMPT=0", f"GIT_ALLOC_LIMIT={LARGEST_ALLOCATION}"]
  let out = run.capture --bytes --timeout=TIMEOUT /usr/bin/env -i @variables /bin/sh -c $WITHIN_LIMITS git $CPU_SECONDS $MEMORY_KIB -C $repository.place @SETTINGS @words < $input
  let complaint = text.decoded(out.stderr.slice(0, COMPLAINT_BYTES)).trim()
  Ok(Ended(code: out.status.exit_code() ?? 1, output: out.stdout, errors: complaint))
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

## What Git printed when it was given lines to read. Fails if Git did.
export proc printed(repository: Repository, words: List[Str], lines: Str) -> Result[Bytes, Error] {
  let asked = fp"{repository.scratch}/asked"
  asked.write(lines)?
  checked(run_git(repository, words, asked)?)
}

## The same as text.
export proc answered(repository: Repository, words: List[Str], lines: Str) -> Result[Str, Error] {
  as_text(printed(repository, words, lines)?)
}

## What Git printed without reading anything, as text.
export proc said(repository: Repository, words: List[Str]) -> Result[Str, Error] {
  answered(repository, words, "")
}

## Whether a command of Git that answers with its exit status said yes.
export proc agrees(repository: Repository, words: List[Str]) -> Result[Bool, Error] {
  let ended = run_git(repository, words, p"/dev/null")?
  if ended.code == 1 { return Ok(false) }
  let _ = checked(ended)?
  Ok(true)
}
