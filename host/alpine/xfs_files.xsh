##! What the prepared and the running conversion share: running a tool, and changing the files that a machine starts from.

## A tool that failed, or a file that is not what it must be.
export error FilesError = Failed(message: Str)

## Tell the operator what happens next.
export proc say(message: Str) -> Result[Unit, Error] {
  print f"xfs-root: {message}"
  Ok()
}

## Run a tool and return what it printed; a nonzero exit is an error that carries its output.
export proc must(argv: List[Str]) -> Result[Str, Error] {
  let done = run.capture --text env @argv?
  if !done.status.ok { return Err(FilesError.Failed(f"{argv.join(" ")}: {done.stderr.trim()} {done.stdout.trim()}")) }
  Ok(done.stdout)
}

## Replace TARGET on a boot partition. FAT has no atomic replacement, so the new file is complete and on the disk before the old one goes.
export proc replace(source: Path, target: Path) -> Result[Unit, Error] {
  let staged = fp"{target}.new"
  let _ = must(["cp", source.display(), staged.display()])?
  let _ = must(["sync"])?
  staged.rename(to: target, overwrite: true)?
  let _ = must(["sync"])?
  Ok()
}

## Put the boot files kept below KEPT back in their places below BOOT.
export proc put_back(kept: Path, boot: Path) -> Result[Unit, Error] {
  for entry in fs.walk(kept, gitignore: false, hidden: true)? {
    if entry.kind == "file" { replace(entry.path, fp"{boot}/{entry.path.relative_to(kept)?}")? }
  }
  Ok()
}
