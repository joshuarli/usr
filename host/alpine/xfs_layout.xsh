##! What a stock Alpine install must look like before its ext4 root may become XFS, and the edits that make its configuration name XFS.

## Why a root filesystem is not converted.
export error LayoutError = Refused(message: Str)

## One partition as sysfs describes it. DISK is empty for a device that is not a partition of a physical disk.
export type Part = {disk: Str, number: Int, kib: Int}

## What the running system says about itself. PARTS is keyed by device name, without /dev/.
export type Facts = {mounts: Str, swaps: Str, fstab: Str, arch: Str, efi: Bool, parts: Map[Part], used_kib: Int}

## What the conversion needs to know of a convertible install. ROOT and BOOT are partition numbers on the one disk. The boot partition is the EFI system partition, or /boot on a BIOS machine.
export type Layout = {efi: Bool, arch: Str, root: Int, boot: Int, root_uuid: Str}

## GRUB's name for an EFI platform, and the firmware's for its architecture in the file names of boot loaders.
export type EfiNames = {file: Str, platform: Str}

type Mount = {source: Str, target: Str, fs: Str}

## The label of the filesystem that holds the recovery copy, in the place of the swap partition.
export const LABEL = "xfs-recovery"
# The kernel, the boot environment, the ext3 journal and tar's headers, beside the files of the root.
const STAGING_KIB = 262144
# XFS refuses less than 300 MiB, and its log and metadata take space that ext4 did not.
const XFS_KIB = 1048576
# setup-fstab copies these from the installer's mount. An option of ext4 alone could keep an XFS root from being mounted.
const MOUNT_OPTIONS = ["rw", "relatime", "noatime", "defaults"]
# The lines of the boot configuration that name the root's filesystem.
const ROOT_SETTINGS = ["GRUB_CMDLINE_LINUX_DEFAULT=", "default_kernel_opts=", "modules=", "features="]
const UUID = rx"^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$"

pure refused(message: Str) -> Error {
  LayoutError.Refused(message)
}

pure mounted(text: Str) -> List[Mount] {
  var found: List[Mount] = []
  for line in text.lines() {
    let fields = line.fields()
    if fields.len() >= 3 and fields[0].starts_with("/dev/") { found += [Mount(source: fields[0], target: fields[1], fs: fields[2])] }
  }
  found
}

## The type of the root filesystem in the text of /proc/mounts, or nothing.
export pure root_filesystem(mounts: Str) -> Str {
  for mount in mounted(mounts) { if mount.target == "/" { return mount.fs } }
  ""
}

# The fields of the one fstab line that has WANTED in COLUMN.
pure fstab_entry(fstab: Str, column: Int, wanted: Str) -> Result[List[Str], Error] {
  var found: List[List[Str]] = []
  for line in fstab.lines() {
    let fields = line.fields()
    if fields.len() >= 4 and !fields[0].starts_with("#") and fields[column] == wanted { found += [fields] }
  }
  if found.len() != 1 { return Err(refused(f"/etc/fstab has {found.len()} entries for {wanted}, not one")) }
  Ok(found[0])
}

pure uuid_of(entry: List[Str]) -> Result[Str, Error] {
  let uuid = entry[0].replace("UUID=", with: "")
  if !entry[0].starts_with("UUID=") or !UUID.matches(uuid) { return Err(refused(f"/etc/fstab names {entry[0]}, not a filesystem UUID")) }
  Ok(uuid)
}

pure part_of(parts: Map[Part], source: Str) -> Result[Part, Error] {
  guard let part = parts.get(source.replace("/dev/", with: "")) else { return Err(refused(f"{source} is not a partition")) }
  if part.disk == "" { return Err(refused(f"{source} is not a partition of a physical disk")) }
  Ok(part)
}

## The layout of a stock single-disk install with an ext4 root, or the reason why this system is not one.
export pure layout(facts: Facts) -> Result[Layout, Error] {
  if facts.arch not in ["x86_64", "aarch64"] { return Err(refused(f"{facts.arch} is not supported")) }
  if facts.arch == "aarch64" and !facts.efi { return Err(refused("an aarch64 system must have started from UEFI")) }
  let boot_target = if facts.efi { "/boot/efi" } else { "/boot" }
  let boot_fs = if facts.efi { "vfat" } else { "ext4" }
  var root_source = ""
  var boot_source = ""
  for mount in mounted(facts.mounts) {
    if mount.target == "/" and root_source == "" {
      if mount.fs != "ext4" { return Err(refused(f"the root filesystem is {mount.fs}, not ext4")) }
      root_source = mount.source
    } else if mount.target == boot_target and boot_source == "" {
      if mount.fs != boot_fs { return Err(refused(f"{boot_target} is {mount.fs}, not {boot_fs}")) }
      boot_source = mount.source
    } else {
      return Err(refused(f"{mount.source} is mounted at {mount.target}; only / and {boot_target} may be on a disk"))
    }
  }
  if root_source == "" { return Err(refused("no partition is mounted at /")) }
  if boot_source == "" { return Err(refused(f"no partition is mounted at {boot_target}")) }
  let swaps = [line.fields() for line in facts.swaps.lines() if line.starts_with("/")]
  if swaps.len() != 1 { return Err(refused(f"{swaps.len()} swap areas are active; the recovery copy needs exactly one, a partition")) }
  let root = part_of(facts.parts, root_source)?
  let boot = part_of(facts.parts, boot_source)?
  let swap = part_of(facts.parts, swaps[0][0])?
  if boot.disk != root.disk or swap.disk != root.disk { return Err(refused("the root, boot and swap partitions are not on one disk")) }
  let root_entry = fstab_entry(facts.fstab, 1, "/")?
  if root_entry[2] != "ext4" { return Err(refused(f"/etc/fstab gives the root the type {root_entry[2]}")) }
  for option in root_entry[3].split(",") {
    if option not in MOUNT_OPTIONS { return Err(refused(f"/etc/fstab mounts the root with {option}, which is not a stock option")) }
  }
  let staging = facts.used_kib + facts.used_kib / 20 + STAGING_KIB
  if swap.kib < staging {
    return Err(refused(f"the swap partition has {swap.kib / 1024} MiB and the recovery copy needs {staging / 1024} MiB"))
  }
  let converted = facts.used_kib + facts.used_kib / 10 + XFS_KIB
  if root.kib < converted { return Err(refused(f"the root partition has {root.kib / 1024} MiB and XFS needs {converted / 1024} MiB")) }
  # The swap partition gets this UUID back after the conversion.
  let _ = swap_uuid(facts.fstab)?
  Ok(Layout(efi: facts.efi, arch: facts.arch, root: root.number, boot: boot.number, root_uuid: uuid_of(root_entry)?))
}

## Refuse the recovery filesystem on DEVICE unless it is on the disk of the running root. On another disk it can be all that
## is left of another system: a conversion that stopped after it formatted the root keeps the files nowhere else.
export pure own_recovery(mounts: Str, parts: Map[Part], device: Str) -> Result[Unit, Error] {
  let found = part_of(parts, device)?
  for mount in mounted(mounts) {
    if mount.target == "/" and part_of(parts, mount.source)?.disk == found.disk { return Ok() }
  }
  Err(refused(f"the recovery filesystem on {device} is on another disk than the root, and may hold the only copy of another system; detach that disk, then run this again"))
}

## The UUID that /etc/fstab gives the swap partition.
export pure swap_uuid(fstab: Str) -> Result[Str, Error] {
  uuid_of(fstab_entry(fstab, 2, "swap")?)
}

## FSTAB with an XFS root; every other line is unchanged.
export pure xfs_fstab(fstab: Str) -> Result[Str, Error] {
  let entry = fstab_entry(fstab, 1, "/")?
  if entry[2] != "ext4" { return Err(refused(f"/etc/fstab gives the root the type {entry[2]}")) }
  var lines: List[Str] = []
  for line in fstab.lines() {
    lines += [if line.fields() == entry { f"{entry[0]}\t/\txfs\t{entry[3]}\t0 1" } else { line }]
  }
  Ok(lines.join("\n") + "\n")
}

## A boot configuration file with its settings for the root's filesystem changed from ext4 to XFS.
export pure xfs_settings(text: Str, name: Str) -> Result[Str, Error] {
  var changed = false
  var lines: List[Str] = []
  for line in text.lines() {
    var names_root = false
    for setting in ROOT_SETTINGS { if line.starts_with(setting) { names_root = true } }
    if names_root and "ext4" in line {
      lines += [line.replace("ext4", with: "xfs")]
      changed = true
    } else {
      lines += [line]
    }
  }
  if !changed { return Err(refused(f"{name} does not name ext4 where a stock install does")) }
  Ok(lines.join("\n") + "\n")
}

## The features that mkinitfs.conf selects.
export pure features(text: Str) -> Result[Str, Error] {
  for line in text.lines() {
    if line.starts_with("features=\"") and line.ends_with("\"") { return Ok(line.replace("features=", with: "").replace("\"", with: "")) }
  }
  Err(refused("/etc/mkinitfs/mkinitfs.conf selects no features"))
}

## The options of the running kernel that the boot environment needs too: where its console is.
export pure console_options(cmdline: Str) -> Str {
  [word for word in cmdline.fields() if word.starts_with("console=") or word == "nomodeset"].join(" ")
}

## The names of the EFI platform of ARCH.
export pure efi_names(arch: Str) -> EfiNames {
  if arch == "aarch64" { EfiNames(file: "aa64", platform: "arm64-efi") } else { EfiNames(file: "x64", platform: "x86_64-efi") }
}

## The boot loaders the firmware may start, below the EFI system partition: Alpine's, and the fallback it is copied to.
export pure efi_loaders(arch: Str) -> List[Str] {
  let name = efi_names(arch).file
  [f"EFI/alpine/grub{name}.efi", f"EFI/boot/boot{name}.efi"]
}
