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

## Put everything written to the filesystem of DIRECTORY in its final place. Boot loaders read ext4 and XFS without replaying the
## log, so what sync leaves only there does not exist for them; freezing empties the log. FAT has none and cannot be frozen.
export proc write_back(directory: Path) -> Result[Unit, Error] {
  let _ = must(["sync"])?
  if must(["stat", "-f", "-c", "%T", directory.display()])?.trim() == "msdos" { return Ok() }
  # Nothing may come between the two, and the second runs whatever the first did.
  let _ = must(["sh", "-c", "fsfreeze -f \"$1\"; fsfreeze -u \"$1\"", "sh", directory.display()])?
  Ok()
}

## Replace TARGET on a boot partition. The new file is complete in its place before the old one goes.
export proc replace(source: Path, target: Path) -> Result[Unit, Error] {
  let staged = fp"{target}.new"
  let _ = must(["cp", source.display(), staged.display()])?
  write_back(target.parent())?
  staged.rename(to: target, overwrite: true)?
  write_back(target.parent())
}

## Put the boot files kept below KEPT back in their places below BOOT. The menu of extlinux goes last: it starts the others.
export proc put_back(kept: Path, boot: Path) -> Result[Unit, Error] {
  let files = [f"{entry.path.relative_to(kept)?}" for entry in fs.walk(kept, gitignore: false, hidden: true)? if entry.kind == "file"]
  let menu = "extlinux.conf"
  for name in [name for name in files if name != menu] + [name for name in files if name == menu] {
    replace(fp"{kept}/{name}", fp"{boot}/{name}")?
  }
  Ok()
}
