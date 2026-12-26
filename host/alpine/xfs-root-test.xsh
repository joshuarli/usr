##! What the conversion to XFS accepts, refuses and edits, without a machine.

use xfs_layout
use xfs_stage

error TestError = Failed(message: Str)

const ROOT_ID = "0a1b2c3d-1111-2222-3333-444455556666"
const SWAP_ID = "0a1b2c3d-7777-8888-9999-aaaabbbbcccc"
const FSTAB = """UUID=0a1b2c3d-1111-2222-3333-444455556666	/	ext4	rw,relatime 0 1
UUID=ABCD-1234	/boot/efi	vfat	rw,relatime 0 2
UUID=0a1b2c3d-7777-8888-9999-aaaabbbbcccc	none	swap	defaults	0 0
/dev/cdrom	/media/cdrom	iso9660	noauto,ro 0 0
tmpfs	/tmp	tmpfs	nosuid,nodev	0	0
"""
const MOUNTS = """sysfs /sys sysfs rw 0 0
/dev/nvme0n1p3 / ext4 rw,relatime 0 0
/dev/nvme0n1p1 /boot/efi vfat rw 0 0
tmpfs /run tmpfs rw 0 0
"""
const SWAPS = """Filename				Type		Size		Used		Priority
/dev/nvme0n1p2                          partition	4194300		0		-2
"""

proc expect(condition: Bool, detail: Str) -> Result[Unit, Error] {
  if !condition { return Err(TestError.Failed(detail)) }
  Ok()
}

pure stock() -> xfs_layout.Facts {
  xfs_layout.Facts(mounts: MOUNTS, swaps: SWAPS, fstab: FSTAB, arch: "aarch64", efi: true, used_kib: 1000000, parts: {
    nvme0n1p1: xfs_layout.Part(disk: "nvme0n1", number: 1, kib: 524288),
    nvme0n1p2: xfs_layout.Part(disk: "nvme0n1", number: 2, kib: 4194304),
    nvme0n1p3: xfs_layout.Part(disk: "nvme0n1", number: 3, kib: 16777216),
    sdb1: xfs_layout.Part(disk: "sdb", number: 1, kib: 16777216),
    "dm-0": xfs_layout.Part(disk: "", number: 1, kib: 16777216),
  })
}

proc refuses(facts: xfs_layout.Facts, reason: Str) -> Result[Unit, Error] {
  match xfs_layout.layout(facts) {
    Ok(_) => Err(TestError.Failed(f"accepted a system that should be refused with: {reason}"))
    Err(failure) => expect(reason in failure.message, f"expected [{reason}], got [{failure.message}]")
  }
}

proc accepts_stock_installs() -> Result[Unit, Error] {
  let uefi = xfs_layout.layout(stock())?
  expect(uefi.boot == 1 and uefi.root == 3, "the partitions of a UEFI install")?
  expect(uefi.root_uuid == ROOT_ID and xfs_layout.swap_uuid(FSTAB)? == SWAP_ID, "the UUIDs of a UEFI install")?
  let bios = xfs_layout.layout({...stock(), arch: "x86_64", efi: false, mounts: MOUNTS.replace("/boot/efi vfat", with: "/boot ext4")})?
  expect(!bios.efi and bios.boot == 1, "a BIOS install with its /boot partition")
}

proc refuses_other_layouts() -> Result[Unit, Error] {
  let good = stock()
  refuses({...good, arch: "riscv64"}, "riscv64 is not supported")?
  refuses({...good, efi: false}, "must have started from UEFI")?
  refuses({...good, mounts: MOUNTS.replace("/ ext4", with: "/ btrfs")}, "btrfs, not ext4")?
  refuses({...good, mounts: MOUNTS.replace("/boot/efi vfat", with: "/boot/efi ext4")}, "/boot/efi is ext4, not vfat")?
  refuses({...good, mounts: MOUNTS.replace("/dev/nvme0n1p1 /boot/efi vfat rw 0 0\n", with: "")}, "no partition is mounted at /boot/efi")?
  refuses({...good, mounts: MOUNTS + "/dev/sdb1 /home ext4 rw 0 0\n"}, "/dev/sdb1 is mounted at /home")?
  refuses({...good, mounts: MOUNTS.replace("/dev/nvme0n1p3 /", with: "/dev/mapper/root /")}, "/dev/mapper/root is not a partition")?
  refuses({...good, mounts: MOUNTS.replace("/dev/nvme0n1p3 /", with: "/dev/dm-0 /")}, "not a partition of a physical disk")?
  refuses({...good, mounts: MOUNTS.replace("/dev/nvme0n1p1", with: "/dev/sdb1")}, "not on one disk")?
  refuses({...good, swaps: "Filename Type Size Used Priority\n"}, "0 swap areas")?
  refuses({...good, swaps: SWAPS + "/swapfile file 1 0 -3\n"}, "2 swap areas")?
  refuses({...good, swaps: SWAPS.replace("/dev/nvme0n1p2", with: "/swapfile")}, "/swapfile is not a partition")?
  refuses({...good, swaps: SWAPS.replace("/dev/nvme0n1p2", with: "/dev/sdb1")}, "not on one disk")?
  refuses({...good, fstab: FSTAB.replace("ext4	rw,relatime", with: "ext4	rw,data=journal")}, "data=journal")?
  refuses({...good, fstab: FSTAB.replace(f"UUID={ROOT_ID}", with: "/dev/nvme0n1p3")}, "not a filesystem UUID")?
  refuses({...good, fstab: FSTAB.replace(f"UUID={SWAP_ID}", with: "/dev/nvme0n1p2")}, "not a filesystem UUID")
}

proc refuses_too_little_room() -> Result[Unit, Error] {
  let good = stock()
  # A copy needs the files, a twentieth for tar and 256 MiB: 4194304 KiB of swap hold at most 3744914 KiB.
  let _ = xfs_layout.layout({...good, used_kib: 3744914})?
  refuses({...good, used_kib: 3744917}, "the recovery copy needs")?
  var parts = good.parts
  parts["nvme0n1p3"] = xfs_layout.Part(disk: "nvme0n1", number: 3, kib: 2148575)
  refuses({...good, parts: parts}, "XFS needs")?
  parts["nvme0n1p3"] = xfs_layout.Part(disk: "nvme0n1", number: 3, kib: 2148576)
  let _ = xfs_layout.layout({...good, parts: parts})?
  Ok()
}

# A disk of another system can hold the only copy of its root, so its recovery filesystem is never taken for this one's.
proc refuses_the_recovery_of_another_system() -> Result[Unit, Error] {
  let good = stock()
  for mounts in [MOUNTS, MOUNTS.replace("/ ext4", with: "/ xfs")] {
    xfs_layout.own_recovery(mounts, good.parts, "/dev/nvme0n1p2")?
    for device in ["/dev/sdb1", "/dev/dm-0"] { expect(xfs_layout.own_recovery(mounts, good.parts, device) is Err(_), f"{device} was taken for this system's recovery")? }
  }
  match xfs_layout.own_recovery(MOUNTS, good.parts, "/dev/sdb1") {
    Ok(_) => Err(TestError.Failed("the recovery on another disk was accepted"))
    Err(failure) => expect("detach that disk" in failure.message, failure.message)
  }
}

proc runs_alone() -> Result[Unit, Error] {
  let scratch = fs.tempdir()?
  defer { let _ = scratch.close() }
  let file = fp"{scratch.host_path()?}/lock"
  let first = xfs_stage.alone(file)?
  match xfs_stage.alone(file) {
    Ok(_) => { return Err(TestError.Failed("two runs held the lock at once")) }
    Err(failure) => expect("another run" in failure.message, failure.message)?
  }
  fs.unlock(first)?
  let _ = xfs_stage.alone(file)?
  Ok()
}

# The last step of the conversion removes its boot files, and a power cut can come just before it.
proc clears_only_its_own_boot_files() -> Result[Unit, Error] {
  let scratch = fs.tempdir()?
  defer { let _ = scratch.close() }
  let root = scratch.host_path()?
  let own = ["boot/xfs-recovery/kernel", "boot/efi/EFI/xfs-recovery/grubx64.efi"]
  let others = ["boot/vmlinuz-stable", "boot/efi/EFI/alpine/grubx64.efi", "boot/efi/EFI/boot/bootx64.efi"]
  for name in own + others {
    let file = fp"{root}/{name}"
    file.parent().mkdir(parents: true)?
    file.write(name)?
  }
  xfs_stage.clear_boot_files(root, "ext4")?
  for name in own + others { expect(fp"{root}/{name}".exists()?, f"{name} was removed under an ext4 root")? }
  for _ in range(2) { xfs_stage.clear_boot_files(root, "xfs")? }
  for name in own { expect(!fp"{root}/{name}".parent().exists()?, f"{name} is still there")? }
  for name in others { expect(fp"{root}/{name}".read_text()? == name, f"{name} was changed")? }
  Ok()
}

proc edits_only_the_root() -> Result[Unit, Error] {
  let fstab = xfs_layout.xfs_fstab(FSTAB)?
  expect(fstab == FSTAB.replace("ext4	rw,relatime 0 1", with: "xfs	rw,relatime	0 1"), f"fstab: {fstab}")?
  expect(xfs_layout.xfs_fstab(fstab) is Err(_), "an fstab without an ext4 root")?
  let grub = "GRUB_TIMEOUT=1\n# ext4 stays in a comment\nGRUB_CMDLINE_LINUX_DEFAULT=\"modules=sd-mod,usb-storage,ext4 quiet rootfstype=ext4\"\n"
  expect(xfs_layout.xfs_settings(grub, "grub")? == "GRUB_TIMEOUT=1\n# ext4 stays in a comment\nGRUB_CMDLINE_LINUX_DEFAULT=\"modules=sd-mod,usb-storage,xfs quiet rootfstype=xfs\"\n", "grub")?
  let extlinux = "default_kernel_opts=\"quiet rootfstype=ext4\"\nmodules=sd-mod,usb-storage,ext4\nroot=UUID=x\n"
  expect(xfs_layout.xfs_settings(extlinux, "extlinux")? == extlinux.replace("ext4", with: "xfs"), "extlinux")?
  expect(xfs_layout.xfs_settings("features=\"base\"\n", "mkinitfs.conf") is Err(_), "a file that does not name ext4")?
  expect(xfs_layout.features("features=\"ata base virtio ext4\"\n")? == "ata base virtio ext4", "features")?
  expect(xfs_layout.console_options("BOOT_IMAGE=/x root=UUID=y console=tty0 quiet console=ttyS0,115200") == "console=tty0 console=ttyS0,115200", "console options")
}

proc main() -> Result[Unit, Error] {
  accepts_stock_installs()?
  print "ok: stock installs are accepted"
  refuses_other_layouts()?
  print "ok: other layouts are refused"
  refuses_too_little_room()?
  print "ok: too little room is refused"
  refuses_the_recovery_of_another_system()?
  print "ok: the recovery filesystem of another system is refused"
  runs_alone()?
  print "ok: a second run is refused"
  clears_only_its_own_boot_files()?
  print "ok: only the conversion's own boot files are cleared, and only under an XFS root"
  edits_only_the_root()?
  print "ok: the edits change only the root's filesystem"
  Ok()
}

match main() {
  Ok(_) => exit 0
  Err(failure) => {
    eprint f"xfs-root-test: {failure.message}"
    exit 1
  }
}
