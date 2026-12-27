##! Put small text files on an orphan archive branch through a temporary git index, mirroring their .work paths, without touching the primary checkout (USR-185).

use footer

error BranchError = Usage | Command | Refused

type Ran = {code: Int, out: Str, err: Str}
type Entry = {source: Path, stored: Str}

const USAGE = """
usage: archive-branch BRANCH [--readme TEXT] [--push] FILE...
       archive-branch -h | --version

Creates BRANCH with one orphan commit that holds the given files, each at its
path in the repository, plus README.md from --readme. Refuses if BRANCH exists
here or on origin as last fetched, if a file is outside the repository, or if
any file looks like it holds a credential. With --push, pushes the branch.
"""

const SECRET_PATTERNS = [
  "-----BEGIN ",
  "PRIVATE KEY-----",
  "ghp_",
  "github_pat_",
  "AKIA",
  "xoxb-",
  "xoxp-",
  "xoxa-",
  "xoxr-",
  "xoxs-",
  "Bearer ",
  "password=",
  "secret=",
  "token=",
]

# "sk-" also ends plain words, such as task-notes and disk-pressure. So the rest of a token must follow it, and no small
# letter may stand before it, unless that letter belongs to a written escape such as \n or %3d.
const TOKEN_RX = rx"(^|[^a-z]|\\[nrt]|%[0-9A-Fa-f]{2})sk-[A-Za-z0-9_-]{16,}|gh[ousr]_[A-Za-z0-9]{20,}|glpat-[A-Za-z0-9_-]{20,}|npm_[A-Za-z0-9]{30,}|tskey-[A-Za-z0-9-]{16,}|AIza[A-Za-z0-9_-]{35}"

proc run_capture(argv: List[Str], index_file: Path?) -> Result[Ran, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let out = fp"{scratch.host_path()?}/out"
  let err = fp"{scratch.host_path()?}/err"
  let status = if let found = index_file {
    let overlay: Map[Bytes] = {
      PATH: bytes.from_text(env.get("PATH") ?? "/usr/bin:/bin"),
      HOME: bytes.from_text(env.get("HOME") ?? ""),
      GIT_INDEX_FILE: bytes.from_text(found.display()),
    }
    process.run(process.command_argv(argv[0], argv, stdout: out, stderr: err, env: overlay))?
  } else {
    process.run(process.command_argv(argv[0], argv, stdout: out, stderr: err))?
  }
  Ok(Ran(code: status.exit_code() ?? 1, out: out.read_text() ?? "", err: err.read_text() ?? ""))
}

proc git(repo: Path, args: List[Str], index_file: Path?) -> Result[Ran, Error] {
  run_capture(["git", "-C", repo.display()] + args, index_file)
}

proc git_checked(repo: Path, args: List[Str], index_file: Path?) -> Result[Str, Error] {
  let ran = git(repo, args, index_file)?
  if ran.code != 0 {
    return Err(BranchError.Command(f"git {args.join(separator: " ")} failed ({ran.code}): {ran.err.trim()}"))
  }
  Ok(ran.out.trim())
}

# What makes a file look like a credential, in words that don't repeat it, or null.
proc secret_sign(location: Path) -> Result[Str?, Error] {
  let name = location.name().lower()
  for fragment in [".pem", ".key", "credential", "secret", "token", ".env"] {
    if fragment in name { return Ok(f"its name contains \"{fragment}\"") }
  }
  let content = location.read_bytes()?
  for pattern in SECRET_PATTERNS {
    if content.find(bytes.from_text(pattern)) != null { return Ok(f"it contains \"{pattern}\"") }
  }
  if TOKEN_RX.matches(content.decode_lossy()) { return Ok("it contains an access token") }
  Ok(null)
}

# A file and its path in the repository's tree, or null when it is outside. A symlink on the way keeps its name.
proc entry_for(repo: Path, cwd: Path, file: Str) -> Result[Entry?, Error] {
  let source = if file.starts_with("/") { Path(file) } else { fp"{cwd}/{file}" }
  for location in [source.normalize(), fp"{source.parent().resolve()?}/{source.name()}"] {
    if location.starts_with(repo) { return Ok(Entry(source: source, stored: location.relative_to(repo).display())) }
  }
  Ok(null)
}

proc branch_exists(repo: Path, branch: Str) -> Result[Str?, Error] {
  for refname in [f"refs/heads/{branch}", f"refs/remotes/origin/{branch}"] {
    if git(repo, ["show-ref", "--verify", "--quiet", refname], null)?.code == 0 { return Ok(refname) }
  }
  Ok(null)
}

proc dispatch(argv: List[Str]) -> Result[Int, Error] {
  if argv == ["-h"] or argv == ["--help"] {
    footer.help(USAGE)
    return Ok(0)
  }
  if argv.len() < 2 { return Err(BranchError.Usage(USAGE)) }
  let branch = argv[0]
  var readme = ""
  var push = false
  var files: List[Str] = []
  var index = 1
  while index < argv.len() {
    let arg = argv[index]
    if arg == "--readme" {
      if index + 1 >= argv.len() { return Err(BranchError.Usage("--readme requires text")) }
      readme = argv[index + 1]
      index += 1
    } else if arg == "--push" {
      push = true
    } else if arg.starts_with("--") {
      return Err(BranchError.Usage(f"unknown argument {arg}"))
    } else {
      files = files.push(arg)
    }
    index += 1
  }
  if files.len() == 0 { return Err(BranchError.Usage("at least one file is required")) }
  let root_text = git_checked(Path("."), ["rev-parse", "--show-toplevel"], null)?
  let repo = Path(root_text)
  if git(repo, ["check-ref-format", f"refs/heads/{branch}"], null)?.code != 0 or branch.starts_with("-") {
    return Err(BranchError.Usage(f"not a branch name: {branch}"))
  }
  if let found = branch_exists(repo, branch)? {
    return Err(BranchError.Refused(f"refusing to replace {found}: choose a new branch name"))
  }
  let cwd = fs.cwd()?
  var refused: List[Str] = []
  var entries: List[Entry] = []
  for file in files {
    let location = Path(file)
    if !(location.is_file() ?? false) {
      refused = refused.push(f"{file} (not a regular file)")
      continue
    }
    guard let entry = entry_for(repo, cwd, file)? else {
      refused = refused.push(f"{file} (outside {repo})")
      continue
    }
    if let sign = secret_sign(location)? {
      refused = refused.push(f"{file} (looks like it holds a credential: {sign})")
    } else if entry.stored == "README.md" and readme != "" {
      refused = refused.push(f"{file} (--readme writes README.md)")
    }
    entries = entries.push(entry)
  }
  if refused.len() > 0 {
    return Err(BranchError.Refused("refusing to archive: " + refused.join(separator: ", ")))
  }
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let index_file = fp"{scratch.host_path()?}/index"
  var staged = 0
  for entry in entries {
    let oid = git_checked(repo, ["hash-object", "-w", "--no-filters", "--", entry.source.display()], null)?
    let _ = git_checked(repo, ["update-index", "--add", "--cacheinfo", f"100644,{oid},{entry.stored}"], index_file)?
    staged += 1
  }
  if readme != "" {
    let readme_path = fp"{scratch.host_path()?}/README.md"
    readme_path.write(readme + "\n")?
    let oid = git_checked(repo, ["hash-object", "-w", "--no-filters", "--", readme_path.display()], null)?
    let _ = git_checked(repo, ["update-index", "--add", "--cacheinfo", f"100644,{oid},README.md"], index_file)?
    staged += 1
  }
  let tree = git_checked(repo, ["write-tree"], index_file)?
  let commit = git_checked(repo, ["commit-tree", tree, "-m", f"Archive {branch}"], null)?
  let _ = git_checked(repo, ["update-ref", "--no-deref", f"refs/heads/{branch}", commit, "0".repeat(commit.byte_len())?], null)?
  if push {
    let pushed = git(repo, ["push", "-u", "origin", f"refs/heads/{branch}"], null)?
    if pushed.code != 0 {
      return Err(BranchError.Command(f"archived on the local branch {branch} at {commit}, but git push failed ({pushed.code}): {pushed.err.trim()}"))
    }
  }
  print f"archived {staged} file(s) on {branch} at {commit}"
  Ok(0)
}

match dispatch(args) {
  Ok(code) => exit code
  Err(failure) => {
    eprint f"archive-branch: {failure.message}"
    exit 2 when failure is BranchError.Usage
    exit 1
  }
}
