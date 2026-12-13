##! The Git plumbing every experiment operation runs through.

use value

## Run git in root with optional NAME=VALUE environment words and stdin; stdout as bytes.
export proc raw(root: Path, args: List[Str], variables: List[Str] = [], input: Bytes = b"") -> Result[Bytes, Error] {
  let ran = run.capture --bytes env @variables git -C $root @args < $input
  if !ran.status.success {
    let message = ran.stderr.utf8() ?? ""
    return Err(value.failure(if message.trim() == "" { "git " + args.join(separator: " ") + " failed" } else { message.trim() }))
  }
  Ok(ran.stdout)
}

## Run git in root; stdout as stripped text.
export proc git(root: Path, args: List[Str], variables: List[Str] = [], input: Bytes = b"") -> Result[Str, Error] {
  Ok(raw(root, args, variables, input)?.utf8()?.trim())
}

## Run git in root; stripped stdout, or null when git fails.
export proc optional(root: Path, args: List[Str]) -> Str? {
  match raw(root, args) {
    Ok(data) => match data.utf8() {
      Ok(text) => text.trim()
      Err(_) => null
    }
    Err(_) => null
  }
}

## Whether ancestor is an ancestor of, or equal to, descendant.
export proc is_ancestor(root: Path, ancestor: Str, descendant: Str) -> Result[Bool, Error] {
  let ran = run.capture --bytes git -C $root merge-base --is-ancestor $ancestor $descendant
  match ran.status.exit_code() {
    Ok(0) => Ok(true)
    Ok(1) => Ok(false)
    else => Err(value.failure(
      if (ran.stderr.utf8() ?? "").trim() == "" { "git merge-base --is-ancestor failed" } else { (ran.stderr.utf8() ?? "").trim() }))
  }
}

## The resolved top level of the repository containing cwd.
export proc repo_root(cwd: Path) -> Result[Path, Error] {
  match git(cwd, ["rev-parse", "--show-toplevel"]) {
    Ok(found) => match Path(found).resolve() {
      Ok(resolved) => Ok(resolved)
      Err(error) => Err(value.failure(f"not a Git repository: {cwd.display()}: {error.message}"))
    }
    Err(error) => Err(value.failure(f"not a Git repository: {cwd.display()}: {error.message}"))
  }
}

## The resolved common Git directory, shared by every worktree of the repository.
export proc common_dir(root: Path) -> Result[Path, Error] {
  match Path(git(root, ["rev-parse", "--path-format=absolute", "--git-common-dir"])?).resolve() {
    Ok(resolved) => Ok(resolved)
    Err(error) => Err(value.failure(error.message))
  }
}

## The commit HEAD names in root.
export proc head(root: Path) -> Result[Str, Error] {
  git(root, ["rev-parse", "HEAD"])
}
