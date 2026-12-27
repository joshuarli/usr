##! Git reads that decide whether a lane stayed on its branch and inside its writable paths.

use json_record as records

## A Git command that could not run or exited unsuccessfully; status is null when it never exited.
export error GitError = Failed(message: Str, status: Int?)

## Where a lane's HEAD stands against its base revision, and why it left the lane if it did.
export type LaneHead = {head: Str, commits_since_base: Int, drift: Str?}

## A directory in which no worker may run.
export error LaneError = Refused
## A worktree that may hold a worker, and the directory of its repository's records.
export type Lane = {worktree: Str, state_directory: Path}

const READ_LIMIT = 10s
const SCAN_LIMIT = 60s
const ALREADY_EXISTS = 17

# Optional locks stay off so that a check never refreshes the index of the lane it reads.
proc output(cwd: Path, argv: List[Str], limit: Duration) -> Result[Bytes, Error] {
  let ran = env ({GIT_OPTIONAL_LOCKS: "0"}) { try run.capture --bytes --timeout=limit git -C $cwd @argv }?
  let result = match ran {
    Ok(value) => value
    Err(ProcessError.Timeout {..}) => { return Err(GitError.Failed(message: "spawnSync git ETIMEDOUT", status: null)) }
    Err(is NotFound) => { return Err(GitError.Failed(message: "spawnSync git ENOENT", status: null)) }
    Err(failure) => { return Err(failure) }
  }
  return Ok(result.stdout) when result.status.ok
  let command = ["git", "-C", cwd.display(), @argv].join(" ")
  let detail = result.stderr.decode_lossy()
  Err(GitError.Failed(message: f"Command failed: {command}{if detail == "" { "" } else { "\n" + detail }}",
                      status: if result.status.exited() { result.status.exit_code()? } else { null }))
}

## Runs one short Git read and returns its trimmed output.
export proc read(cwd: Path, argv: List[Str]) -> Result[Str, Error] {
  Ok(output(cwd, argv, READ_LIMIT)?.decode_lossy().trim())
}

# Reads a question that Git answers with its exit status: null means exit 1.
proc ask(cwd: Path, argv: List[Str]) -> Result[Str?, Error] {
  match read(cwd, argv) {
    Ok(text) => Ok(text)
    Err(GitError.Failed {status: 1}) => Ok(null)
    Err(failure) => Err(failure)
  }
}

## The branch HEAD is on, or null when it is detached.
export proc current_branch(cwd: Path) -> Result[Str?, Error] {
  ask(cwd, ["symbolic-ref", "--quiet", "--short", "HEAD"])
}

## Every path that differs from the base revision, untracked files included, sorted. The whole worktree counts, also when cwd is a
## directory inside it.
export proc changes(cwd: Path, base: Str) -> Result[List[Str], Error] {
  let changed = output(cwd, ["diff", "--no-renames", "--name-only", "-z", base, "--"], SCAN_LIMIT)?.decode_lossy()
  let untracked = output(cwd, ["ls-files", "--others", "--exclude-standard", "--full-name", "-z", "--", ":/"], SCAN_LIMIT)?.decode_lossy()
  Ok([name for name in changed.split("\0") + untracked.split("\0") if name != ""] |> sort() |> unique-by .)
}

## The paths that no writable path owns; a writable path owns itself and everything beneath it.
export pure outside(paths: List[Str], writable: List[Str]) -> List[Str] {
  paths |> where { |name|
    !(writable |> any { |owned| name == owned or name.starts_with(if owned.ends_with("/") { owned } else { owned + "/" }) })
  }
}

## The commit a worktree is on.
export proc head_of(cwd: Path) -> Result[Str, Error] {
  read(cwd, ["rev-parse", "HEAD"])
}

## Compares a writer's HEAD with its base revision and admitted branch.
export proc lane_head(cwd: Path, head: Str, base: Str, lane_branch: Str?) -> Result[LaneHead, Error] {
  return Ok(LaneHead(head:, commits_since_base: 0, drift: null)) when head == base
  let commits_since_base = read(cwd, ["rev-list", "--count", f"{base}..{head}"])?.parse_int()?
  let drift = if lane_branch == null or lane_branch == "" {
    "no admitted branch; HEAD must equal base"
  } else if current_branch(cwd)? != lane_branch {
    f"current branch differs from admitted branch {lane_branch}"
  } else if ask(cwd, ["merge-base", "--is-ancestor", base, head])? == null {
    "base revision is not an ancestor of HEAD"
  } else if read(cwd, ["rev-list", "--merges", f"{base}..{head}"])? != "" {
    "merge commit since base"
  } else {
    null
  }
  Ok(LaneHead(head:, commits_since_base:, drift:))
}

## Checks that CWD is the root of a linked worktree directly under <repo>/.work/wt, the only place a worker runs. The parent owns the
## worktree, so nothing here creates, cleans or removes one.
export proc worker_lane(cwd: Str) -> Result[Lane, Error] {
  return Err(LaneError.Refused("cwd must be nonempty and at most 4096 characters")) when cwd.trim() == "" or records.units(cwd) > 4096
  let input = path.absolute(fp"{cwd}")?.normalize()
  let missing = LaneError.Refused(f"not a Git worktree: {input}")
  let real = input.resolve() ?? { |_| return Err(missing) }
  let answers = read(real, ["rev-parse", "--path-format=absolute", "--show-toplevel", "--git-common-dir", "--git-dir"]) ?? { |_| return Err(missing) }
  let places = [fp"{line}".resolve()? for line in answers.split("\n")]
  return Err(missing) when places.len() != 3
  let common = places[1]
  return Err(LaneError.Refused("cwd must be the worktree root, not a subdirectory")) when real != places[0]
  return Err(LaneError.Refused("Refusing the primary worktree")) when common == places[2]
  if real.parent() != common.parent() / ".work" / "wt" {
    return Err(LaneError.Refused("Worker worktrees must be immediate children of <repo>/.work/wt/"))
  }
  Ok(Lane(worktree: real.display(), state_directory: common.parent() / ".work" / "worker-bridge"))
}

## The directory that holds this repository's lane and session records.
export proc state_directory(cwd: Path) -> Result[Path, Error] {
  let common = read(cwd, ["rev-parse", "--path-format=absolute", "--git-common-dir"])?
  Ok(fp"{common}".parent() / ".work" / "worker-bridge")
}

## The same directory, created when it is missing; a repository that does not ignore it is refused.
export proc writable_state_directory(cwd: Path) -> Result[Path, Error] {
  let directory = state_directory(cwd)?
  let checkout = directory.parent().parent()
  let _ = read(checkout, ["check-ignore", "-q", ".work/worker-bridge/state"])?
  make_private(checkout, p".work/worker-bridge")?
  Ok(directory)
}

## Creates a private directory and its missing parents below base.
## FsRoot.mkdir fails when another process creates one of the directories first (XSH-690), so each such failure is one directory fewer to make.
export proc make_private(base: Path, relative: Path) -> Result[Unit, Error] {
  with root = fs.open_root(base)? {
    for _ in relative.display().split("/") {
      match root.mkdir(relative.require()?, mode: 0o700, parents: true) {
        Ok(_) => { return Ok() }
        Err(failure) => { return Err(failure) when failure.errno != ALREADY_EXISTS }
      }
    }
    root.mkdir(relative.require()?, mode: 0o700, parents: true)
  }
}
