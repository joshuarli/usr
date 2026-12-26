##! The parts of the conversion that run on the installed system: prepare the boot environment before it, and give the swap partition back after it.

use continue_state
use prov_tasks
use xfs_files
use xfs_layout

## Why the conversion was not prepared or not finished.
export error StageError = Refused(message: Str)

const MOUNT = "/run/xfs-recovery"
const LOCK = p"/run/xfs-root.lock"
# Tools of the conversion alone, installed under this name and removed after it. BusyBox has a tar that drops extended attributes, a mkswap that cannot set a UUID and no fsfreeze.
const TOOLS = ".xfs-root"
const TOOL_PACKAGES = ["e2fsprogs", "tar", "util-linux-misc"]
# What the boot environment needs beside mkinitfs's own files and the host's drivers.
const FILES = ["/sbin/fsfreeze", "/sbin/mkfs.xfs", "/sbin/mkfs.ext4", "/etc/mke2fs.conf", "/bin/tar"]
const MODULES = ["kernel/fs/xfs", "kernel/fs/ext4", "kernel/fs/fat", "kernel/fs/nls"]
const GRUB_MODULES = "normal part_gpt ext2 search search_label linux echo test"

pure refused(message: Str) -> Error {
  StageError.Refused(message)
}

# The partitions of physical disks, as sysfs lists them.
proc partitions() -> Result[Map[xfs_layout.Part], Error] {
  var found: Map[xfs_layout.Part] = {}
  for entry in fs.children(p"/sys/class/block")? {
    let number = fp"{entry.path}/partition"
    if !number.exists()? { continue }
    let disk = entry.path.resolve()?.parent()
    let physical = fp"{disk}/device".exists()?
    found[entry.name] = xfs_layout.Part(disk: if physical { disk.name() } else { "" }, number: number.read_text()?.trim().parse_int()?,
                                        kib: fp"{entry.path}/size".read_text()?.trim().parse_int()? / 2)
  }
  Ok(found)
}

proc used_kib() -> Result[Int, Error] {
  let lines = xfs_files.must(["df", "-kP", "/"])?.lines()
  Ok(lines[lines.len() - 1].fields()[2].parse_int()?)
}

proc facts() -> Result[xfs_layout.Facts, Error] {
  Ok(xfs_layout.Facts(mounts: p"/proc/mounts".read_text()?, swaps: p"/proc/swaps".read_text()?, fstab: p"/etc/fstab".read_text()?,
                      arch: system.uname()?.machine, efi: p"/sys/firmware/efi".exists()?, parts: partitions()?, used_kib: used_kib()?))
}

## Hold the lock FILE until this process ends, or refuse: a second run would reclaim the recovery filesystem that the first
## one is filling, and the first would then make the machine start from it.
export proc alone(file: Path) -> Result[FsLock, Error] {
  match fs.lock(file, nonblocking: true) {
    Ok(held) => Ok(held)
    Err(is WouldBlock) => Err(refused("another run is preparing or finishing the conversion; wait for it to end"))
    Err(failure) => Err(failure)
  }
}

# The device of this system's recovery filesystem, or null when there is none. One on another disk is an error.
proc recovery_device() -> Result[Str?, Error] {
  # The findfs of util-linux answers from a cache and still finds the filesystem that mkswap just replaced.
  let found = run.capture --text busybox findfs f"LABEL={xfs_layout.LABEL}"?
  return Ok(null) when !found.status.ok
  let device = found.stdout.trim()
  xfs_layout.own_recovery(p"/proc/mounts".read_text()?, partitions()?, device)?
  Ok(device)
}

proc unmount() -> Result[Unit, Error] {
  if f" {MOUNT} " in p"/proc/mounts".read_text()? { let _ = xfs_files.must(["umount", MOUNT])? }
  Ok()
}

# Turn the recovery filesystem on DEVICE into the swap partition that /etc/fstab names.
proc reclaim(device: Str) -> Result[Unit, Error] {
  unmount()?
  let uuid = xfs_layout.swap_uuid(p"/etc/fstab".read_text()?)?
  let _ = xfs_files.must(["mkswap", "-U", uuid, device])?
  let _ = xfs_files.must(["swapon", device])?
  Ok()
}

# Write TEXT to a file that the kernel or a tool will read by name.
proc put(target: Str, text: Str) -> Result[Unit, Error] {
  Path(target).parent().mkdir(parents: true)?
  Path(target).write(text)?
  Ok()
}

# Build the boot environment on the mounted recovery filesystem.
proc build(here: Path, plan: xfs_layout.Layout, release: Str, flavor: Str) -> Result[Unit, Error] {
  put(f"{MOUNT}/plan.json", json.encode(plan)?)?
  for name in ["xfs_files.xsh", "xfs_layout.xsh", "xfs-convert.xsh"] { fp"{here}/{name}".copy(to: fp"{MOUNT}/{name}")? }
  let _ = xfs_files.must(["install", "-m", "755", p"/proc/self/exe".resolve()?.display(), f"{MOUNT}/xsh"])?
  fp"/boot/vmlinuz-{flavor}".copy(to: fp"{MOUNT}/vmlinuz")?
  let features = xfs_layout.features(p"/etc/mkinitfs/mkinitfs.conf".read_text()?)?
  put(f"{MOUNT}/features/convert.files", FILES.join("\n") + "\n")?
  put(f"{MOUNT}/features/convert.modules", MODULES.join("\n") + "\n")?
  let _ = xfs_files.must(["mkinitfs", "-q", "-i", f"{here}/xfs-init", "-P", f"{MOUNT}/features", "-F", f"{features} convert", "-o", f"{MOUNT}/initramfs", release])?
  Ok()
}

# Keep each of the boot files NAMES, below BOOT, on the recovery filesystem.
proc keep(boot: Str, names: List[Str]) -> Result[Unit, Error] {
  for name in names {
    let kept = fp"{MOUNT}/boot/{name}"
    kept.parent().mkdir(parents: true)?
    fp"{boot}/{name}".copy(to: kept)?
  }
  Ok()
}

# Build a GRUB that reads nothing but the recovery filesystem, and return the boot files it is to replace.
proc prepare_efi(plan: xfs_layout.Layout, options: Str) -> Result[Map[Path], Error] {
  let loaders = xfs_layout.efi_loaders(plan.arch)
  keep("/boot/efi", loaders)?
  let start = f"linux /vmlinuz {options}"
  put(f"{MOUNT}/grub.cfg", [
    f"search --no-floppy --label --set=root {xfs_layout.LABEL}",
    "set timeout=3",
    "menuentry \"Convert the root filesystem to XFS\" {", start, "initrd /initramfs", "}",
    "menuentry \"Put the ext4 root filesystem back\" {", f"{start} xfsroot=restore", "initrd /initramfs", "}",
  ].join("\n") + "\n")?
  let platform = xfs_layout.efi_names(plan.arch).platform
  let loader = fp"{MOUNT}/loader.efi"
  let _ = xfs_files.must(["grub-mkstandalone", "-O", platform, "-o", loader.display(), f"--install-modules={GRUB_MODULES}", f"--modules={GRUB_MODULES}",
                          "--locales=", "--fonts=", "--themes=", f"boot/grub/grub.cfg={MOUNT}/grub.cfg"])?
  var changes: Map[Path] = {}
  for name in loaders { changes[f"/boot/efi/{name}"] = loader }
  Ok(changes)
}

# /boot is a partition of its own on a BIOS machine, so extlinux can start the environment from there.
proc prepare_bios(options: Str) -> Result[Map[Path], Error] {
  keep("/boot", ["extlinux.conf"] + [entry.name for entry in fs.children(p"/boot")? if entry.name.starts_with("initramfs-")])?
  let directory = fp"/boot/{xfs_layout.LABEL}"
  directory.mkdir(parents: true)?
  # update-extlinux makes a menu entry of every file below /boot that is called vmlinuz*.
  fp"{MOUNT}/vmlinuz".copy(to: fp"{directory}/kernel", overwrite: true)?
  fp"{MOUNT}/initramfs".copy(to: fp"{directory}/initramfs", overwrite: true)?
  let start = f"  LINUX /{xfs_layout.LABEL}/kernel\n  INITRD /{xfs_layout.LABEL}/initramfs\n  APPEND {options}"
  put(f"{MOUNT}/extlinux.conf", f"PROMPT 0\nTIMEOUT 30\nDEFAULT convert\nLABEL convert\n{start}\nLABEL restore\n{start} xfsroot=restore\n")?
  Ok({"/boot/extlinux.conf": fp"{MOUNT}/extlinux.conf"})
}

# Undo an earlier preparation or a conversion that failed: the boot files first, because the changed ones need the recovery filesystem. Returns why it failed, or nothing.
proc undo(device: Str) -> Result[Str, Error] {
  unmount()?
  Path(MOUNT).mkdir(parents: true)?
  let _ = xfs_files.must(["mount", "-t", "ext4", device, MOUNT])?
  let failed = fp"{MOUNT}/failed"
  let reason = if failed.exists()? { failed.read_text()?.trim() } else { "" }
  if fp"{MOUNT}/armed".exists()? {
    xfs_files.put_back(fp"{MOUNT}/boot", if p"/sys/firmware/efi".exists()? { p"/boot/efi" } else { p"/boot" })?
  }
  let _ = xfs_files.must(["rm", "-rf", f"/boot/{xfs_layout.LABEL}"])?
  reclaim(device)?
  Ok(reason)
}

proc continuation_state() -> Result[continue_state.State, Error] {
  let user = env.get_or("USER_NAME", "josh")?
  let mode = env.get_or("INSTALL_MODE", "server")?
  let skip_given = env.get_or("SETUP_SKIP", "")?
  let unknown = prov_tasks.unknown_step(skip_given)
  if unknown != "" { return Err(refused(f"unknown optional step {unknown}")) }
  let skipped = prov_tasks.normalize_skips(skip_given.replace(",", with: " ").fields())
  let checkout = env.get_or("SETUP_CHECKOUT", "")?
  if checkout == "" { return Err(refused("SETUP_CHECKOUT is required to continue")) }
  var revision = env.get_or("SETUP_REVISION", "")?
  if revision == "" {
    let found = run.capture --text git -c f"safe.directory={checkout}" -C f"{checkout}" rev-parse HEAD?
    if !found.status.ok { return Err(refused(f"cannot read the revision of {checkout}")) }
    revision = found.stdout.trim()
  }
  let state_path = Path(continue_state.STATE_FILE)
  let previous = if state_path.exists()? { continue_state.read_state(state_path, 0)? } else { null }
  continue_state.next_state("converted", previous, user, mode, skipped, checkout, revision)
}

proc record_conversion(state: continue_state.State) -> Result[Unit, Error] {
  continue_state.write_state("/", state)?
  continue_state.install_service("/", state.checkout)
}

## The reason the last conversion put the ext4 root back, reclaiming the swap partition; null when there is no recovery filesystem.
export proc last_failure() -> Result[Str?, Error] {
  let _ = alone(LOCK)?
  if let left = recovery_device()? {
    let reason = undo(left)?
    if reason != "" { return Ok(reason) }
    return Ok(null)
  }
  Ok(null)
}

## Prepare the conversion of this system's root. Nothing on the root changes but the packages that the converted system needs; the next start converts it.
export proc stage(here: Path) -> Result[Unit, Error] {
  let _ = alone(LOCK)?
  # The boot files that undo puts back start an ext4 root.
  let kind = xfs_layout.root_filesystem(p"/proc/mounts".read_text()?)
  if kind != "ext4" { return Err(refused(f"the root filesystem is {kind}, not ext4")) }
  if let left = recovery_device()? {
    let reason = undo(left)?
    if reason != "" { return Err(refused(f"the last conversion put the ext4 root back: {reason}\nThe swap partition is restored; run this again to try again")) }
    # Its label is gone now, so one that is still found is on another disk.
    let _ = recovery_device()?
  }
  let plan = xfs_layout.layout(facts()?)?
  let release = system.uname()?.release
  if !fp"/lib/modules/{release}".is_dir()? { return Err(refused(f"the running kernel {release} is no longer installed; reboot first")) }
  let continuation = continuation_state()?
  let words = release.split("-")
  let flavor = words[words.len() - 1]
  xfs_files.say("installing what the conversion needs")?
  let _ = xfs_files.must(["apk", "add", "--quiet", "--interactive=no", "xfsprogs"])?
  let _ = xfs_files.must(["apk", "add", "--quiet", "--interactive=no", "--virtual", TOOLS, @TOOL_PACKAGES])?
  let swap = [line.fields()[0] for line in p"/proc/swaps".read_text()?.lines() if line.starts_with("/")][0]
  xfs_files.say(f"replacing the swap on {swap} with the recovery filesystem")?
  let _ = xfs_files.must(["swapoff", swap])?
  errdefer { let _ = undo(swap) }
  # GRUB reads every ext3 feature; it lags behind those that mkfs.ext4 turns on.
  let _ = xfs_files.must(["mkfs.ext3", "-q", "-F", "-m", "0", "-L", xfs_layout.LABEL, swap])?
  Path(MOUNT).mkdir(parents: true)?
  let _ = xfs_files.must(["mount", "-t", "ext4", swap, MOUNT])?
  build(here, plan, release, flavor)?
  let options = f"{xfs_layout.console_options(p"/proc/cmdline".read_text()?)} panic=30"
  let changes = if plan.efi { prepare_efi(plan, options)? } else { prepare_bios(options)? }
  put(f"{MOUNT}/armed", "")?
  record_conversion(continuation)?
  xfs_files.write_back(Path(MOUNT))?
  for {key, value} in changes { xfs_files.replace(value, Path(key))? }
  if env.get_or("SETUP_CREDENTIALS_NOTED", "")? != "1" {
    for message in continue_state.credential_warnings(env.get_or("TS_AUTHKEY", "")? != "", env.get_or("GH_TOKEN", "")? != "") {
      xfs_files.say(message)?
    }
  }
  let loaded = continue_state.arm_kexec(continue_state.conversion_target(MOUNT, options), "/")
  unmount()?
  let _ = xfs_files.must(["sync"])?
  if loaded { xfs_files.say("restarting into the loaded conversion kernel")? } else { xfs_files.say("restarting to convert the root to XFS")? }
  continue_state.restart()
}

## Remove the conversion's own files from the boot partitions below ROOT_DIR. A power cut after the conversion replaced the boot files
## and before it removed these leaves them, and the machine then starts from XFS and never comes back to the conversion. An ext4
## root keeps them: its next start may be the conversion.
export proc clear_boot_files(root_dir: Path, filesystem: Str) -> Result[Unit, Error] {
  if filesystem != "xfs" { return Ok() }
  for name in ["boot", "boot/efi/EFI"] {
    let left = fp"{root_dir}/{name}/{xfs_layout.LABEL}"
    if !left.exists()? { continue }
    let _ = xfs_files.must(["rm", "-r", left.display()])?
    let _ = xfs_files.must(["sync"])?
    xfs_files.say(f"removed {left.display()}, which an interrupted conversion left behind")?
  }
  Ok()
}

## Give the swap partition back once the system runs from its XFS root. Does nothing on a system that was not converted.
export proc finish() -> Result[Unit, Error] {
  let _ = alone(LOCK)?
  if let device = recovery_device()? {
    if xfs_layout.root_filesystem(p"/proc/mounts".read_text()?) != "xfs" { return Err(refused("the root is not XFS; the recovery copy is kept")) }
    reclaim(device)?
    xfs_files.say("the root is XFS; the recovery copy is gone and the swap partition is back")?
  }
  clear_boot_files(p"/", xfs_layout.root_filesystem(p"/proc/mounts".read_text()?))?
  if !["" for line in p"/etc/apk/world".read_text()?.lines() if line.starts_with(TOOLS)].is_empty() {
    let _ = xfs_files.must(["apk", "del", "--quiet", "--interactive=no", TOOLS])?
  }
  Ok()
}
