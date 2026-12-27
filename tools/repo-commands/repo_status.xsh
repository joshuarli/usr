##! Gather the mechanical evidence the status skill reports — branch and upstream state, dirty paths, worktrees with their cherry classification, unmerged branches, submodule state, and .work size — as one JSON object, so the skill spends its judgment on outcome and gaps (USR-185).

use footer
use stdlib.git

error StatusError = Usage | Command

type Ran = {code: Int, out: Str, err: Str}

const USAGE = """
usage: repo-status [PATH]

Prints one JSON object of read-only git and filesystem evidence for the
repository at PATH (default: the current repository).
"""

proc run_capture(argv: List[Str]) -> Result[Ran, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let out = fp"{scratch.host_path()?}/out"
  let err = fp"{scratch.host_path()?}/err"
  let status = process.run(process.command_argv(argv[0], argv, stdout: out, stderr: err))?
  Ok(Ran(code: status.exit_code() ?? 1, out: out.read_text() ?? "", err: err.read_text() ?? ""))
}

proc git_ran(repo: Path, args: List[Str]) -> Result[Ran, Error] {
  run_capture(["git", "-C", repo.display()] + args)
}

proc git_text(repo: Path, args: List[Str]) -> Str {
  match git_ran(repo, args) {
    Ok(ran) => if ran.code == 0 { ran.out.trim() } else { "" }
    Err(_) => ""
  }
}

proc default_base(repo: Path, upstream: Str, branch: Str) -> Str {
  for name in [git_text(repo, ["symbolic-ref", "--short", "refs/remotes/origin/HEAD"]), "origin/main", "origin/master", "main", "master", upstream, branch] {
    return name when name != "" and git_text(repo, ["rev-parse", "--verify", "--quiet", name + "^{commit}"]) != ""
  }
  ""
}

proc branches(repo: Path, args: List[Str]) -> List[Str] {
  lines_of(git_text(repo, ["for-each-ref", "--format=%(refname:short)"] + args))
}

proc lines_of(text: Str) -> List[Str] {
  [line for line in text.split("\n") if line.trim() != ""]
}

proc dir_size(location: Path) -> Int {
  var total = 0
  if !(location.is_dir() ?? false) { return 0 }
  match fs.children(location) {
    Ok(entries) => {
      for entry in entries {
        if entry.path.is_dir() ?? false {
          total += dir_size(entry.path)
        } else {
          match fs.stat(entry.path, follow_symlinks: false) {
            Ok(stat) => { total += stat.size }
            Err(_) => {}
          }
        }
      }
    }
    Err(_) => {}
  }
  total
}

proc worktree_rows(repo: Path, base: Str) -> Result[List[Map[Any]], Error] {
  var classified: List[Map[Any]] = []
  for tree in git.worktrees(repo)? {
    let head = tree.head ?? ""
    let row: Map[Any] = {path: tree.path.display(), head: head, branch: tree.branch ?? "", detached: tree.detached}
    var unique = 0
    if head != "" and base != "" {
      let cherry = git_text(repo, ["cherry", base, head])
      unique = [line for line in lines_of(cherry) if line.starts_with("+")].len()
    }
    classified = classified.push(row.set("unique_commits", unique))
  }
  Ok(classified)
}

proc dispatch(argv: List[Str]) -> Result[Int, Error] {
  if argv == ["-h"] or argv == ["--help"] {
    footer.help(USAGE)
    return Ok(0)
  }
  if argv.len() > 1 { return Err(StatusError.Usage(USAGE)) }
  let target = if argv.len() == 1 { Path(argv[0]) } else { Path(".") }
  let root_text = git_text(target, ["rev-parse", "--show-toplevel"])
  if root_text == "" {
    return Err(StatusError.Command(f"not a git repository: {target.display()}"))
  }
  let repo = Path(root_text)
  let branch = git_text(repo, ["branch", "--show-current"])
  let head = git_text(repo, ["rev-parse", "--short", "HEAD"])
  let upstream = git_text(repo, ["rev-parse", "--abbrev-ref", "--symbolic-full-name", "@{upstream}"])
  var ahead = 0
  var behind = 0
  if upstream != "" {
    let counts = git_text(repo, ["rev-list", "--left-right", "--count", "HEAD...@{upstream}"]).words()
    if counts.len() == 2 {
      ahead = counts[0].parse_int() ?? 0
      behind = counts[1].parse_int() ?? 0
    }
  }
  # The first line of the status can start with a space, so it is not trimmed.
  let status = git_ran(repo, ["-c", "core.quotePath=false", "status", "--short"])?
  if status.code != 0 { return Err(StatusError.Command(f"git status failed in {repo.display()}: {status.err.trim()}")) }
  let dirty = lines_of(status.out)
  let base = default_base(repo, upstream, branch)
  let worktrees = worktree_rows(repo, base)?
  let unmerged = if base == "" { [] } else { branches(repo, [f"--no-merged={base}", "refs/heads"]) }
  let parked = branches(repo, ["refs/heads/parked"])
  let submodules = lines_of(git_text(repo, ["submodule", "status"]))
  let work_dir = fp"{repo}/.work"
  print json.encode({
    repo: repo.display(),
    branch: branch,
    head: head,
    upstream: upstream,
    ahead: ahead,
    behind: behind,
    dirty: dirty,
    base: base,
    worktrees: worktrees,
    unmerged_branches: unmerged,
    parked_branches: parked,
    submodules: submodules,
    work_bytes: dir_size(work_dir),
  })?
  Ok(0)
}

match dispatch(args) {
  Ok(code) => exit code
  Err(failure) => {
    eprint f"repo-status: {failure.message}"
    exit 2 when failure is StatusError.Usage
    exit 1
  }
}
