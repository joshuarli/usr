##! Convert real ext4 installs to XFS in QEMU: with the power cut at each phase, with a step that fails, and into a provisioned
##! host. The installs are of the stable release, which setup.sh then switches to edge. Needs the network. VM_ARCH selects the guest's architecture; VM_FIRMWARE=bios starts x86_64 without UEFI.

use vmlib.vm
use guest
use vm_qemu

error XfsTest = Failed(message: Str)

const PASSWORD = "homevmroot"
const DISK = "16G"
const CHECKOUT = "/home/josh/usr"
# The share is unmounted before a conversion, which refuses every disk but the root's.
const PLAN = "/opt/xfs-root-guest.sh"
# The console says these when the conversion reaches the phase in which the power goes.
const CUTS = ["copying the ext4 root", "formatting the root as xfs", "restoring the files", "making the system start from XFS", "replacing the boot files"]

type Test = {rig: guest.Rig, slow: Int}

proc say(message: Str) -> Result[Unit, Error] {
  print f"xfs-vm: {message}"
  Ok()
}

proc qemu_img(argv: List[Str]) -> Result[Unit, Error] {
  let done = run.capture --text qemu-img @argv?
  if !done.status.ok { return Err(XfsTest.Failed(f"qemu-img {argv[0]}: {done.stderr.trim()}")) }
  Ok()
}

proc must(test: Test, command: Str) -> Result[Unit, Error] {
  guest.must(test.rig, command, 300000 * test.slow)
}

proc enter(test: Test) -> Result[vm.Guest, Error] {
  let running = guest.boot(test.rig, [], 1200000 * test.slow)?
  errdefer { let _ = vm.stop(running) }
  guest.login(test.rig)?
  Ok(running)
}

# Start the installed system NAME on a disk of its own.
proc disk_from(test: Test, base: Str) -> Result[Unit, Error] {
  let _ = fp"{test.rig.work}/disk.qcow2".remove()
  vm.overlay(fp"{test.rig.work}/{base}", fp"{test.rig.work}/disk.qcow2")?
  let _ = vm_qemu.prepare_vars_store(test.rig.firmware, test.rig.work)?
  Ok()
}

pure setup(variables: Str) -> Str {
  f"cd {CHECKOUT} && SETUP_SKIP='' SETUP_KEXEC=no USER_NAME=josh INSTALL_MODE=control-plane {variables} sh host/setup.sh > /root/setup.log 2>&1"
}

proc install(test: Test) -> Result[Unit, Error] {
  let rig = test.rig
  let iso = guest.ensure_iso(rig)?
  qemu_img(["create", "-q", "-f", "qcow2", f"{rig.work}/disk.qcow2", DISK])?
  let _ = vm_qemu.prepare_vars_store(rig.firmware, rig.work)?
  let stable = f"{guest.MIRROR}/v3.24"
  # An installed x86 kernel puts /dev/console, where the conversion reports, on a screen that this guest does not have.
  let console = if rig.arch == "x86_64" { "KERNELOPTS=console=ttyS0,115200 " } else { "" }
  guest.install(rig, iso, installer: f"{console}ROOTFS=ext4 APKREPOSOPTS='{stable}/main {stable}/community' DISKOPTS='-m sys -k lts /dev/vda' ERASE_DISKS=/dev/vda setup-alpine -f /media/share/answers",
                timeout_ms: 900000 * test.slow)?
  let running = enter(test)?
  errdefer { let _ = vm.stop(running) }
  guest.mount_share(rig)?
  must(test, "cp /media/share/usr.bundle /media/share/xfs-root-guest.sh /opt && umount /media/share")?
  must(test, "grep -q ' / ext4 ' /proc/mounts && blkid && cat /etc/fstab /proc/swaps")?
  must(test, f"printf '%s\\n' {stable}/main {stable}/community > /etc/apk/repositories")?
  must(test, f"apk add -q git && su josh -c 'git clone -q -o bundle /opt/usr.bundle {CHECKOUT} && cd {CHECKOUT} && git remote add origin https://github.com/joshuarli/usr && git checkout -q -b journey && git config branch.journey.remote bundle && git config branch.journey.merge HEAD'")?
  must(test, "echo 'josh:*' | chpasswd -e")?
  must(test, f"sh {PLAN} plant")?
  guest.poweroff(rig, running)?
  fp"{rig.work}/disk.qcow2".rename(to: fp"{rig.work}/installed.qcow2", overwrite: true)?
  Ok()
}

# Without the root's exact name nothing changes, and with it the next start is prepared.
proc prepare(test: Test) -> Result[Unit, Error] {
  must(test, "cat /etc/apk/world /proc/swaps > /root/untouched")?
  for wrong in ["", "CONVERT_ROOT=/dev/vda"] {
    if guest.run_code(test.rig, f"cd {CHECKOUT} && SETUP_SKIP='' USER_NAME=josh INSTALL_MODE=control-plane {wrong} sh host/setup.sh > /root/refused.log 2>&1")? == 0 { return Err(XfsTest.Failed("setup.sh went on without the name of the root")) }
    must(test, "cat /root/refused.log; grep -q CONVERT_ROOT= /root/refused.log || grep -q 'is not the root device' /root/refused.log")?
    must(test, "cat /etc/apk/world /proc/swaps | cmp - /root/untouched")?
  }
  must(test, f"sh {PLAN} boot > /srv/boot.before")?
  convert_command(test)
}

proc fake_reboot(test: Test) -> Result[Unit, Error] {
  must(test, "if [ ! -d /usr/local/bin ]; then mkdir -p /usr/local/bin; touch /run/fake-reboot-created; fi; printf '#!/bin/sh\\nexit 0\\n' > /usr/local/bin/reboot && chmod +x /usr/local/bin/reboot")?
  Ok(())
}

proc clear_fake_reboot(test: Test) -> Result[Unit, Error] {
  must(test, "rm -f /usr/local/bin/reboot; if [ -e /run/fake-reboot-created ]; then rmdir /usr/local/bin 2>/dev/null || true; rm -f /run/fake-reboot-created; fi")?
  Ok(())
}

proc drop_continuation(test: Test) -> Result[Unit, Error] {
  must(test, "rm -rf /etc/init.d/usr-setup /etc/runlevels/default/usr-setup /etc/init.d/usr-setup-kexec /etc/runlevels/shutdown/usr-setup-kexec /run/usr-setup-kexec /run/usr-setup-initrd /var/lib/usr-setup")?
  Ok(())
}

proc convert_command(test: Test) -> Result[Unit, Error] {
  fake_reboot(test)?
  must(test, setup("CONVERT_ROOT=$(awk '$2 == \"/\" { print $1 }' /proc/mounts)") + " || { cat /root/setup.log; false; }")?
  clear_fake_reboot(test)?
  must(test, "cat /root/setup.log; ! grep -q partition /proc/swaps")?
  drop_continuation(test)?
  must(test, f"rm -rf /root/setup.log; sh {PLAN} list > /srv/list.before; wc -l /srv/list.before; sync")?
  # A comparison of two lists that both lack the attributes would prove nothing.
  must(test, "for name in user.note trusted.note security.capability system.posix_acl_access system.posix_acl_default; do grep -aq \"^$name=\" /srv/list.before || exit 1; done")
}

proc is_as_before(test: Test) -> Result[Unit, Error] {
  must(test, f"sh {PLAN} list > /srv/list.after; diff /srv/list.before /srv/list.after | head -40; cmp /srv/list.before /srv/list.after")
}

proc is_xfs(test: Test) -> Result[Unit, Error] {
  must(test, "grep -q ' / xfs ' /proc/mounts && ! blkid | grep -v 'LABEL=\"xfs-recovery\"' | grep vda3 | grep ext")?
  must(test, "cp --reflink=always /srv/planted/capable /srv/clone && rm /srv/clone")?
  is_as_before(test)
}

# The power goes at each phase in turn, and the last start ends in the converted system.
proc interrupted(test: Test) -> Result[Unit, Error] {
  disk_from(test, "installed.qcow2")?
  var running = enter(test)?
  prepare(test)?
  guest.poweroff(test.rig, running)?
  for cut in CUTS {
    say(f"cutting the power at: {cut}")?
    running = guest.start(test.rig)?
    match vm.watch(running, cut, [], time.monotonic()?, time.monotonic()? + 300000000000 * test.slow) {
      Ok(_) => {}
      Err(failure) => {
        let _ = vm.stop(running)
        return Err(failure)
      }
    }
    # The boot files are replaced within a second.
    if cut != CUTS[4] { time.sleep(1s)? }
    vm.stop(running)?
  }
  running = enter(test)?
  is_xfs(test)?
  must(test, f"sh {PLAN} boot > /run/boot; ! sh {CHECKOUT}/host/alpine/xfs-root.sh stage && sh {PLAN} boot | cmp - /run/boot && findfs LABEL=xfs-recovery")?
  say("switching to edge")?
  fake_reboot(test)?
  must(test, setup("INSTALL_MODE=control-plane") + " || { cat /root/setup.log; false; }")?
  clear_fake_reboot(test)?
  guest.poweroff(test.rig, running)?
  running = enter(test)?
  must(test, "uname -r | grep stable && grep -q ' / xfs ' /proc/mounts && apk info -e linux-stable && ! apk info -e linux-lts")?
  # A power cut just before the conversion removes its boot files leaves them; the cut above hits that moment only by chance.
  must(test, "left=/boot; [ ! -d /boot/efi/EFI ] || left=/boot/efi/EFI; mkdir -p $left/xfs-recovery && touch $left/xfs-recovery/left")?
  say("provisioning the converted host, twice")?
  for _ in range(2) {
    must(test, setup("INSTALL_MODE=control-plane") + " || { cat /root/setup.log; false; }")?
    must(test, "grep -q partition /proc/swaps && ! findfs LABEL=xfs-recovery")?
  }
  must(test, "! grep xfs-root /etc/apk/world && command -v mkfs.xfs")?
  must(test, "test ! -e /boot/xfs-recovery && ! ls /boot/efi/EFI 2>/dev/null | grep xfs")?
  guest.poweroff(test.rig, running)?
  running = enter(test)?
  must(test, "grep -q ' / xfs ' /proc/mounts && grep -q partition /proc/swaps")?
  must(test, f"USER_NAME=josh sh {CHECKOUT}/host/alpine/verify.sh control-plane")?
  guest.poweroff(test.rig, running)
}

# Start the machine and choose the second entry of the boot environment's menu.
proc choose_ext4(test: Test) -> Result[vm.Guest, Error] {
  let running = guest.start(test.rig)?
  errdefer { let _ = vm.stop(running) }
  let entry = "Put the ext4 root filesystem back"
  let started = time.monotonic()?
  let _ = vm.watch(running, entry, [], started, started + 120000000000 * test.slow)?
  vm.console_send(fp"{test.rig.work}/serial.sock", "\u{1b}[B")?
  time.sleep(500ms)?
  vm.console_send(fp"{test.rig.work}/serial.sock", "\r")?
  let _ = guest.wait_for(test.rig, 0, "login:", 300000 * test.slow)?
  guest.login(test.rig)?
  Ok(running)
}

# The operator changes their mind at the boot menu, before anything was copied.
proc declined(test: Test) -> Result[Unit, Error] {
  say("putting ext4 back from the boot menu")?
  disk_from(test, "installed.qcow2")?
  var running = enter(test)?
  prepare(test)?
  guest.poweroff(test.rig, running)?
  running = choose_ext4(test)?
  must(test, "grep -q ' / ext4 ' /proc/mounts")?
  is_as_before(test)?
  must(test, f"sh {PLAN} boot | cmp - /srv/boot.before")?
  guest.poweroff(test.rig, running)
}

# A step that fails after the root was formatted ends in the old system, which says why and can try again.
proc failing(test: Test) -> Result[Unit, Error] {
  say("a conversion that fails")?
  disk_from(test, "installed.qcow2")?
  var running = enter(test)?
  prepare(test)?
  must(test, "mv /sbin/mkinitfs /sbin/mkinitfs.away && printf '#!/bin/sh\\necho broken on purpose >&2; exit 1\\n' > /sbin/mkinitfs && chmod +x /sbin/mkinitfs")?
  must(test, f"sh {PLAN} list > /srv/list.before; sync")?
  guest.poweroff(test.rig, running)?
  running = enter(test)?
  must(test, "grep -q ' / ext4 ' /proc/mounts")?
  is_as_before(test)?
  must(test, f"sh {PLAN} boot | cmp - /srv/boot.before")?
  must(test, "mv /sbin/mkinitfs.away /sbin/mkinitfs")?
  if guest.run_code(test.rig, setup("CONVERT_ROOT=$(awk '$2 == \"/\" { print $1 }' /proc/mounts)"), 300000 * test.slow)? == 0 { return Err(XfsTest.Failed("setup.sh did not report the failed conversion")) }
  must(test, "grep -q 'broken on purpose' /root/setup.log && grep -q partition /proc/swaps")?
  convert_command(test)?
  # Asking again before the restart starts over instead of losing the way back.
  convert_command(test)?
  guest.poweroff(test.rig, running)?
  running = enter(test)?
  is_xfs(test)?
  guest.poweroff(test.rig, running)
}

# QEMU's target for ARCH: native, or emulated on a host of the other architecture.
proc target_of(host: Str, arch: Str) -> Result[vm.QemuTarget, Error] {
  if arch == host { return vm.host_target() }
  let native = vm.qemu_target("Linux", arch)?
  Ok({...native, machine: native.machine.replace("accel=kvm", with: "accel=tcg"), cpu: "max"})
}

proc main() -> Result[Unit, Error] {
  let here = path.absolute(process.script_path()?)?.parent()
  let root = fp"{here}/../../..".resolve()?
  if (run.text git -C $root status --porcelain -- ":(exclude).work"?).trim() != "" { return Err(XfsTest.Failed("commit changes first; the guest gets HEAD")) }
  let host = vm.host_target()?.arch
  let asked = env.get("VM_ARCH") ?? ""
  let arch = if asked == "" { host } else { asked }
  let bios = (env.get("VM_FIRMWARE") ?? "") == "bios"
  if bios and arch != "x86_64" { return Err(XfsTest.Failed("only x86_64 has a BIOS")) }
  let config = vm.qemu_config(target_of(host, arch)?)?
  let work = fp"{root}/.work/xfs-{arch}{if bios { "-bios" } else { "" }}"
  fp"{work}/share".mkdir(parents: true)?
  let bundle = fp"{work}/share/usr.bundle"
  let _ = run.text git -C $root bundle create -q $bundle "HEAD"?
  # The control-plane mode expects both services from the installer.
  let answers = fp"{here}/../vm/answers".read_text()?.replace("SSHDOPTS=none", with: "SSHDOPTS=openssh").replace("NTPOPTS=none", with: "NTPOPTS=chrony")
  fp"{work}/share/answers".write(answers)?
  fp"{here}/xfs-root-guest.sh".copy(to: fp"{work}/share/xfs-root-guest.sh", overwrite: true)?
  let rig = guest.Rig(work:, arch:, config:, firmware: if bios { null } else { vm.firmware(config)? }, mirror: "", root_password: PASSWORD, user_password: PASSWORD, nic: guest.NIC, devices: [])
  # An emulated processor of another architecture is many times slower than the host's own.
  let test = Test(rig:, slow: if arch == host { 1 } else { 6 })
  install(test)?
  interrupted(test)?
  if !bios { declined(test)? }
  failing(test)?
  say("PASS")
}

match main() {
  Ok(_) => exit 0
  Err(failure) => {
    eprint f"xfs-vm: {failure.message}"
    exit 1
  }
}
