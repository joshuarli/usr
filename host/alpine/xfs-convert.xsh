##! Runs in the boot environment, where no filesystem of the installed system is in use: turn the ext4 root into XFS, or put it back.
##!
##! Until the boot files change at the very end, every start of the machine comes back here. The file "formatting" on the
##! recovery filesystem says whether the root may still be read (absent) or only the recovery copy may (present), so a
##! start after an interruption at any point repeats the work from a complete source.

use xfs_files
use xfs_layout

error ConvertError = Failed(message: Str)

type Disk = {plan: xfs_layout.Layout, root: Str, boot: Str}

const RECOVERY = "/recovery"
const COPY = "/recovery/root.tar"
const FORMATTING = "/recovery/formatting"
const FAILED = "/recovery/failed"
const OLD = "/old"
const NEW = "/new"
const REPLACING = "replacing the boot files"
const TAR = ["--numeric-owner", "--xattrs", "--xattrs-include=*", "--acls"]

proc in_new(argv: List[Str]) -> Result[Str, Error] {
  xfs_files.must(["chroot", NEW, @argv])
}

# The device of partition NUMBER on the disk that holds the partition BESIDE.
proc partition(beside: Str, number: Int) -> Result[Str, Error] {
  let disk = fp"/sys/class/block/{beside}".resolve()?.parent()
  for entry in fs.children(disk)? {
    if entry.kind != "dir" { continue }
    let numbered = fp"{entry.path}/partition"
    if numbered.exists()? and numbered.read_text()?.trim() == f"{number}" { return Ok(f"/dev/{entry.name}") }
  }
  Err(ConvertError.Failed(f"{disk.name()} has no partition {number}"))
}

# Put everything written so far on the disk, and make the next read come from there.
proc settle() -> Result[Unit, Error] {
  let _ = xfs_files.must(["sync"])?
  let _ = xfs_files.must(["sh", "-c", "echo 3 > /proc/sys/vm/drop_caches"])?
  Ok()
}

proc copy_digest() -> Result[Str, Error] {
  Ok(hash.digest_file(Path(COPY), "sha256")?.hex())
}

# Copy the untouched ext4 root, prove the copy against it, and record that from now on only the copy counts.
proc pack(root: Str) -> Result[Unit, Error] {
  xfs_files.say("copying the ext4 root")?
  let _ = xfs_files.must(["mount", "-t", "ext4", "-o", "ro", root, OLD])?
  defer { let _ = xfs_files.must(["umount", OLD]) }
  let _ = xfs_files.must(["tar", "--create", @TAR, "--sparse", "--one-file-system", "--exclude=./lost+found", "-C", OLD, "-f", COPY, "."])?
  settle()?
  xfs_files.say("checking the copy")?
  let _ = xfs_files.must(["tar", "--compare", @TAR, "-C", OLD, "-f", COPY])?
  Path(FORMATTING).write_atomic(copy_digest()? + "\n")?
  fs.fsync(Path(RECOVERY))?
  Ok()
}

# Make the root a KIND filesystem with MKFS, and fill it from the recovery copy.
proc unpack(root: Str, kind: Str, mkfs: List[Str]) -> Result[Unit, Error] {
  if copy_digest()? != Path(FORMATTING).read_text()?.trim() { return Err(ConvertError.Failed("the recovery copy is damaged")) }
  xfs_files.say(f"formatting the root as {kind}")?
  let _ = xfs_files.must([@mkfs, root])?
  let _ = xfs_files.must(["mount", "-t", kind, root, NEW])?
  xfs_files.say("restoring the files")?
  let _ = xfs_files.must(["tar", "--extract", @TAR, "--preserve-permissions", "--same-owner", "-C", NEW, "-f", COPY])?
  settle()?
  let _ = xfs_files.must(["tar", "--compare", @TAR, "-C", NEW, "-f", COPY])?
  Ok()
}

proc release() -> Result[Unit, Error] {
  let text = p"/proc/mounts".read_text()?
  let held = [line.fields()[1] for line in text.lines() if line.fields()[1] == NEW or line.fields()[1].starts_with(NEW + "/")]
  for index in range(held.len()) { let _ = xfs_files.must(["umount", held[held.len() - 1 - index]])? }
  Ok()
}

proc boot_mount(disk: Disk) -> Result[Str, Error] {
  let target = if disk.plan.efi { f"{NEW}/boot/efi" } else { f"{NEW}/boot" }
  let _ = xfs_files.must(["mount", "-t", if disk.plan.efi { "vfat" } else { "ext4" }, disk.boot, target])?
  Ok(target)
}

proc configure(name: Str) -> Result[Unit, Error] {
  let file = fp"{NEW}{name}"
  file.write_atomic(xfs_layout.xfs_settings(file.read_text()?, name)?)?
  Ok()
}

proc starts_root(menu: Str, uuid: Str) -> Result[Unit, Error] {
  if f"root=UUID={uuid}" not in menu or "rootfstype=xfs" not in menu { return Err(ConvertError.Failed("the new boot menu does not start the XFS root")) }
  Ok()
}

# The menu that extlinux is to use, in the directory of the boot environment: update-extlinux by itself moves the one in use away first.
proc new_menu(uuid: Str) -> Result[Path, Error] {
  let settings = fp"{NEW}/etc/update-extlinux.conf"
  let text = settings.read_text()?
  settings.write(text + "\noverwrite=0\n")?
  let _ = in_new(["update-extlinux"])?
  settings.write_atomic(text)?
  let menu = fp"{NEW}/boot/{xfs_layout.LABEL}/extlinux.conf"
  fp"{NEW}/boot/extlinux.conf.new".rename(to: menu, overwrite: true)?
  starts_root(menu.read_text()?, uuid)?
  Ok(menu)
}

# Make the restored system start from XFS. The last step replaces what the machine starts.
proc commit(disk: Disk) -> Result[Unit, Error] {
  xfs_files.say("making the system start from XFS")?
  let fstab = fp"{NEW}/etc/fstab"
  fstab.write_atomic(xfs_layout.xfs_fstab(fstab.read_text()?)?)?
  configure("/etc/mkinitfs/mkinitfs.conf")?
  configure(if disk.plan.efi { "/etc/default/grub" } else { "/etc/update-extlinux.conf" })?
  let boot = boot_mount(disk)?
  for name in ["dev", "proc", "sys"] { let _ = xfs_files.must(["mount", "--bind", f"/{name}", f"{NEW}/{name}"])? }
  for flavor in fs.children(fp"{NEW}/usr/share/kernel")? {
    let release = fp"{flavor.path}/kernel.release".read_text()?.trim()
    let _ = in_new(["mkinitfs", "-o", f"/boot/initramfs-{flavor.name}", release])?
  }
  if !disk.plan.efi {
    let menu = new_menu(disk.plan.root_uuid)?
    xfs_files.say(REPLACING)?
    xfs_files.replace(menu, fp"{boot}/extlinux.conf")?
    let _ = xfs_files.must(["rm", "-r", f"{boot}/{xfs_layout.LABEL}"])?
    return release()
  }
  let names = xfs_layout.efi_names(disk.plan.arch)
  let id = xfs_layout.LABEL
  let _ = in_new(["grub-install", f"--target={names.platform}", "--efi-directory=/boot/efi", f"--bootloader-id={id}", "--boot-directory=/boot", "--no-nvram"])?
  let _ = in_new(["grub-mkconfig", "-o", "/boot/grub/grub.cfg"])?
  let menu = fp"{NEW}/boot/grub/grub.cfg".read_text()?
  starts_root(menu, disk.plan.root_uuid)?
  xfs_files.write_back(Path(NEW))?
  let built = fp"{boot}/EFI/{id}"
  let loader = p"/run/xfs-grub.efi"
  let _ = xfs_files.must(["cp", f"{built}/grub{names.file}.efi", loader.display()])?
  # Once either firmware path starts XFS, recovery may never run again.
  let _ = xfs_files.must(["rm", "-r", built.display()])?
  xfs_files.write_back(Path(boot))?
  xfs_files.say(REPLACING)?
  for target in xfs_layout.efi_loaders(disk.plan.arch) { xfs_files.replace(loader, fp"{boot}/{target}")? }
  release()
}

proc convert(disk: Disk) -> Result[Unit, Error] {
  if !Path(FORMATTING).exists()? { pack(disk.root)? }
  unpack(disk.root, "xfs", ["mkfs.xfs", "-q", "-f", "-m", f"reflink=1,uuid={disk.plan.root_uuid}"])?
  commit(disk)
}

# Put back the ext4 root, unless it was never touched, and then the boot files it was started with.
proc restore(disk: Disk) -> Result[Unit, Error] {
  release()?
  if Path(FORMATTING).exists()? {
    unpack(disk.root, "ext4", ["mkfs.ext4", "-q", "-F", "-U", disk.plan.root_uuid])?
  } else {
    let _ = xfs_files.must(["mount", "-t", "ext4", disk.root, NEW])?
  }
  let boot = boot_mount(disk)?
  xfs_files.write_back(Path(NEW))?
  xfs_files.put_back(fp"{RECOVERY}/boot", Path(boot))?
  let _ = xfs_files.must(["rm", "-rf", f"{boot}/{xfs_layout.LABEL}"])?
  release()?
  xfs_files.say("the ext4 root is back as it was")
}

proc main() -> Result[Unit, Error] {
  let recovery = args[1]
  let plan = json.read(fp"{RECOVERY}/plan.json")?.require(xfs_layout.Layout)?
  let disk = Disk(plan: plan, root: partition(recovery, plan.root)?, boot: partition(recovery, plan.boot)?)
  if args[0] == "restore" { Path(FAILED).write_atomic("the operator chose to put ext4 back\n")? }
  if !Path(FAILED).exists()? {
    match convert(disk) {
      Ok(_) => return xfs_files.say("the root is XFS; starting it")
      Err(failure) => {
        xfs_files.say(f"failed: {failure.message}")?
        Path(FAILED).write_atomic(failure.message + "\n")?
      }
    }
  }
  fs.fsync(Path(RECOVERY))?
  restore(disk)
}

match main() {
  Ok(_) => exit 0
  Err(failure) => {
    eprint f"xfs-root: {failure.message}"
    exit 1
  }
}
