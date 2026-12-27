##! The Git questions every experiment operation asks that the library does not answer.

use stdlib.git
use value

## Run git in root; stripped stdout, or null when git fails.
export proc optional(root: Path, args: List[Str]) -> Str? {
  match git.text(root, args) {
    Ok(text) => text.trim()
    Err(_) => null
  }
}

## The resolved top level of the repository containing cwd.
export proc repo_root(cwd: Path) -> Result[Path, Error] {
  match git.text(cwd, ["rev-parse", "--show-toplevel"]) {
    Ok(found) => match Path(found.trim()).resolve() {
      Ok(resolved) => Ok(resolved)
      Err(error) => Err(value.failure(f"not a Git repository: {cwd.display()}: {error.message}"))
    }
    Err(error) => Err(value.failure(f"not a Git repository: {cwd.display()}: {error.message}"))
  }
}

## The resolved common Git directory, shared by every worktree of the repository.
export proc common_dir(root: Path) -> Result[Path, Error] {
  match Path(git.text(root, ["rev-parse", "--path-format=absolute", "--git-common-dir"])?.trim()).resolve() {
    Ok(resolved) => Ok(resolved)
    Err(error) => Err(value.failure(error.message))
  }
}
