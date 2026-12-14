##! Shared fixtures for the Code Mode tests: scratch checkouts and process helpers.

use xsh_test

## Runs git in dir and returns standard output; a failing git fails the test.
export proc git(dir: Path, words: List[Str]) -> Result[Str, Error] {
  let argv = ["-C", dir.display()] + words
  let out = run.text git @argv
  Ok(out)
}

## Runs git in dir, discarding standard output.
export proc git_ok(dir: Path, words: List[Str]) -> Result[Unit, Error] {
  let _ = git(dir, words)?
  Ok()
}

## Runs git in dir with the identity and hook settings the fixtures commit with.
export proc commit_all(dir: Path, message: Str) -> Result[Unit, Error] {
  git_ok(dir, ["add", "."])?
  git_ok(dir, ["-c", "user.name=t", "-c", "user.email=t@example.invalid", "-c", "core.hooksPath=/dev/null", "commit", "-qm", message])?
  Ok()
}

## Copies each relative file from source to dest, creating directories.
export proc copy_files(source: Path, dest: Path, relatives: List[Str]) -> Result[Unit, Error] {
  for relative in relatives {
    let target = fp"{dest}/{relative}"
    target.parent().mkdir(parents: true)?
    fp"{source}/{relative}".copy(to: target)?
  }
  Ok()
}

## Runs one named case and returns whether it passed.
export proc run_named(name: Str, outcome: Result[Unit, Error]) -> Bool {
  xsh_test.report(name, outcome)
}

## Exits the script with the number of failed cases.
export proc finish(failures: Int, total: Int) -> Int {
  if failures > 0 {
    eprint f"{failures} of {total} cases failed"
    return 1
  }
  print f"{total} cases passed"
  0
}
