##! Put small text files on an orphan archive branch through a temporary git index, mirroring their .work paths, without touching the primary checkout (USR-185).

use footer

error BranchError = Usage | Command | Refused

type Ran = {code: Int, out: Str, err: Str}

const USAGE = """
usage: archive-branch BRANCH [--readme TEXT] [--push] FILE...
       archive-branch -h | --version

Creates an orphan commit on BRANCH holding the given files (paths under
.work/ keep that prefix) plus README.md from --readme, then refuses if any
file looks like it holds a credential. With --push, pushes the branch.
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
  "sk-",
  "Bearer ",
  "password=",
  "secret=",
  "token=",
]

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

proc looks_secret(location: Path) -> Result[Bool, Error] {
  let name = location.name().lower()
  for fragment in [".pem", ".key", "credential", "secret", "token", ".env"] {
    if fragment in name { return Ok(true) }
  }
  let text = location.read_bytes()?.utf8() ?? ""
  for pattern in SECRET_PATTERNS {
    if pattern in text { return Ok(true) }
  }
  Ok(false)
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
  var refused: List[Str] = []
  for file in files {
    let location = Path(file)
    if !(location.is_file() ?? false) {
      refused = refused.push(f"{file} (not a regular file)")
    } else if looks_secret(location)? {
      refused = refused.push(f"{file} (looks like it holds a credential)")
    }
  }
  if refused.len() > 0 {
    return Err(BranchError.Refused("refusing to archive: " + refused.join(separator: ", ")))
  }
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let index_file = fp"{scratch.host_path()?}/index"
  var staged = 0
  for file in files {
    let location = Path(file)
    let oid = git_checked(repo, ["hash-object", "-w", "--", location.display()], null)?
    let stored = if location.display().starts_with(".work/") { location.display() } else { location.display() }
    let _ = git_checked(repo, ["update-index", "--add", "--cacheinfo", f"100644,{oid},{stored}"], index_file)?
    staged += 1
  }
  if readme != "" {
    let readme_path = fp"{scratch.host_path()?}/README.md"
    readme_path.write(readme + "\n")?
    let oid = git_checked(repo, ["hash-object", "-w", "--", readme_path.display()], null)?
    let _ = git_checked(repo, ["update-index", "--add", "--cacheinfo", f"100644,{oid},README.md"], index_file)?
    staged += 1
  }
  let tree = git_checked(repo, ["write-tree"], index_file)?
  let commit = git_checked(repo, ["commit-tree", tree, "-m", f"Archive {branch}"], null)?
  let _ = git_checked(repo, ["update-ref", f"refs/heads/{branch}", commit], null)?
  if push {
    let _ = git_checked(repo, ["push", "-u", "origin", branch], null)?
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
