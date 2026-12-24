##! xfs-root.xsh stage|finish: convert the ext4 root of a fresh Alpine install to XFS across a reboot.

use xfs_stage

proc main() -> Result[Unit, Error] {
  if args.len() != 1 or args[0] not in ["stage", "finish"] { return Err(xfs_stage.StageError.Refused("usage: xfs-root.sh stage|finish")) }
  if unix.id()?.euid != 0 { return Err(xfs_stage.StageError.Refused("run as root")) }
  if args[0] == "finish" { return xfs_stage.finish() }
  xfs_stage.stage(path.absolute(process.script_path()?)?.parent())
}

match main() {
  Ok(_) => exit 0
  Err(failure) => {
    eprint f"xfs-root: {failure.message}"
    exit 1
  }
}
