##! Single-invocation Alpine provisioning in QEMU: from the ISO and from a stable ext4 install, with kexec denied on the stock kernel and permitted after one boot with kexec_load_disabled=0, a power cut during provisioning, a control plane that skips tailscale, a server without its optional steps and a cold boot checking every continuation file is gone.

use vmlib.vm
use guest
use vm_qemu

## Why the continuation journey did not finish.
error ContinueVm = Failed(message: Str)

const PASSWORD = "homevmroot"
const DISK = "16G"
const COMPLETE = "setup: provisioning is complete; the continuation state and services are removed"
const PROVISIONING = "home: installing control-plane"
const SETUP = r"""cd /home/josh/usr && CONVERT_ROOT=$(awk '$2 == "/" { print $1 }' /proc/mounts) INSTALL_MODE=server USER_NAME=josh SETUP_SKIP='tailscale github containers tools' sh host/setup.sh > /root/setup.log 2>&1"""
const KEXEC_LOADED = "restarting into the loaded conversion kernel"

type Test = {rig: guest.Rig, slow: Int, assets: Path}
type Watched = {found: Str, boots: List[Int]}

proc say(message: Str) -> Result[Unit, Error] {
  print f"continue-vm: {message}"
  Ok(())
}

proc fail(message: Str) -> Error {
  ContinueVm.Failed(message)
}

proc must(test: Test, rig: guest.Rig, command: Str, timeout_ms: Int = 300000) -> Result[Unit, Error] {
  guest.must(rig, command, timeout_ms * test.slow)
}

proc seconds_since(base: Int) -> Result[Int, Error] {
  Ok((time.monotonic()? - base) / 1000000000)
}

proc reset_disk(test: Test) -> Result[Unit, Error] {
  let rig = test.rig
  for name in ["disk.qcow2", "vars.fd", "console.log", "serial.sock", "qmp.sock", "qemu.log"] {
    let _ = fp"{rig.work}/{name}".remove()
  }
  let made = run.capture --text qemu-img create -q -f qcow2 fp"{rig.work}/disk.qcow2" f"{DISK}"?
  if !made.status.ok { return Err(fail(f"qemu-img create: {made.stderr.trim()}")) }
  let _ = vm_qemu.prepare_vars_store(rig.firmware, rig.work)?
  Ok(())
}

proc watch(rig: guest.Rig, offset: Int, markers: List[Str], timeout_ms: Int) -> Result[Watched, Error] {
  let base = time.monotonic()?
  let deadline = base + timeout_ms * 1000000
  var boots: List[Int] = []
  var seen = 0
  while time.monotonic()? < deadline {
    let text = guest.console_text(rig)?
    if text.count_chars() > offset {
      let tail = text[offset..]
      let count = tail.split("Linux version").len() - 1
      while seen < count {
        boots += [(time.monotonic()? - base) / 1000000000]
        seen += 1
      }
      for marker in markers {
        if marker in tail {
          return Ok(Watched(found: marker, boots: boots))
        }
      }
    }
    time.sleep(200ms)?
  }
  Err(fail(f"timed out waiting for {markers.join(" or ")}"))
}

proc show_transitions(label: Str, boots: List[Int]) -> Result[Unit, Error] {
  if boots.is_empty() {
    say(f"{label}: no kernel transitions observed")?
    return Ok(())
  }
  var parts: List[Str] = []
  var previous = 0
  for time_at in boots {
    parts += [f"{time_at - previous}s"]
    previous = time_at
  }
  say(f"{label}: kernel transitions: {parts.join(", ")}")?
  Ok(())
}

proc login_after(rig: guest.Rig, offset: Int, timeout_ms: Int) -> Result[Unit, Error] {
  let _ = guest.wait_for(rig, offset, "login:", timeout_ms)?
  guest.login(rig)
}

proc check_guest(test: Test, rig: guest.Rig, command: Str, timeout_ms: Int = 300000) -> Result[Unit, Error] {
  guest.mount_share(rig)?
  must(test, rig, f"sh /media/share/continue-vm-guest.sh {command}", timeout_ms)
}

# An installed x86 kernel puts /dev/console on a screen that these guests do not have; arm64 finds its serial port itself.
pure serial_console(rig: guest.Rig) -> Str {
  if rig.arch == "x86_64" { "KERNELOPTS=console=ttyS0,115200 " } else { "" }
}

proc iso_scenario(test: Test, skip_tailscale: Bool) -> Result[Unit, Error] {
  let rig = test.rig
  reset_disk(test)?
  let iso = guest.ensure_iso(rig)?
  let skip = if skip_tailscale { "tailscale" } else { "" }
  let installer = f"cat /media/share/setup.sh | {serial_console(rig)}INSTALL_DISK=/dev/vda SETUP_ALPINE_FILE=/media/share/answers INSTALL_MODE=control-plane USER_NAME=josh SETUP_SKIP='{skip}' USR_URL=/media/share/usr.bundle ALPINE_MIRROR={guest.MIRROR} sh"
  say("ISO: one setup.sh invocation")?
  let started = time.monotonic()?
  let running = guest.install_restarting(rig, iso, installer, timeout_ms: 900000 * test.slow)?
  vm.stop(running)?
  let _ = fp"{rig.work}/console.log".remove()
  let second = guest.start(rig)?
  let cut_watch = watch(rig, 0, [PROVISIONING], 600000 * test.slow)?
  let cut_at = time.monotonic()?
  let cut_seconds = seconds_since(started)?
  say(f"ISO: power cut during provisioning at {cut_seconds}s")?
  let _ = cut_watch
  vm.stop(second)?
  let _ = fp"{rig.work}/console.log".remove()
  let resumed = guest.start(rig)?
  let watched = watch(rig, 0, [COMPLETE, "SETUP="], 900000 * test.slow)?
  if watched.found != COMPLETE { return Err(fail("the resumed ISO install did not complete")) }
  let ready_seconds = seconds_since(started)?
  let after_cut = seconds_since(cut_at)?
  say(f"ISO: from ISO boot to ready: {ready_seconds}s (power cut at {cut_seconds}s)")?
  say(f"ISO: from the power cut to ready: {after_cut}s")?
  show_transitions("ISO", watched.boots)?
  login_after(rig, 0, 300000 * test.slow)?
  let console = guest.console_text(rig)?
  if "restarting into the loaded kernel" in console { return Err(fail("kexec loaded on the stock ISO kernel")) }
  check_guest(test, rig, "ready control-plane")?
  if skip_tailscale {
    check_guest(test, rig, "skip tailscale")?
  }
  say("ISO: ready host verified; operator actions: 1 setup invocation")?
  guest.poweroff(rig, resumed)?

  say("ISO: cold boot")?
  let _ = fp"{rig.work}/console.log".remove()
  let cold_started = time.monotonic()?
  let cold = guest.boot(rig, [], 300000 * test.slow)?
  let cold_seconds = seconds_since(cold_started)?
  say(f"ISO: cold boot to login: {cold_seconds}s")?
  guest.login(rig)?
  check_guest(test, rig, "ready control-plane")?
  if skip_tailscale { check_guest(test, rig, "skip tailscale")? }
  guest.must(rig, "INSTALL_MODE=control-plane USER_NAME=josh sh /home/josh/usr/host/alpine/verify.sh control-plane", 300000 * test.slow)?
  guest.poweroff(rig, cold)?
  Ok(())
}

proc prepare_stable(test: Test, iso: Path) -> Result[Unit, Error] {
  let rig = test.rig
  reset_disk(test)?
  let stable = f"{guest.MIRROR}/v3.24"
  let installer = f"{serial_console(rig)}ROOTFS=ext4 APKREPOSOPTS='{stable}/main {stable}/community' DISKOPTS='-m sys -k lts /dev/vda' ERASE_DISKS=/dev/vda setup-alpine -f /media/share/answers"
  guest.install(rig, iso, installer: installer, timeout_ms: 900000 * test.slow)?
  let running = guest.boot(rig, [], 300000 * test.slow)?
  errdefer { let _ = vm.stop(running) }
  guest.login(rig)?
  guest.mount_share(rig)?
  must(test, rig, "cp /media/share/usr.bundle /media/share/continue-vm-guest.sh /opt/ && umount /media/share")?
  must(test, rig, "apk add -q git && su josh -c 'git clone -q -o bundle /opt/usr.bundle /home/josh/usr && cd /home/josh/usr && git remote add origin https://github.com/joshuarli/usr && git checkout -q -b journey && git config branch.journey.remote bundle && git config branch.journey.merge HEAD'", 300000)?
  must(test, rig, "test \"$(cat /proc/sys/kernel/kexec_load_disabled)\" = 1")?
  say("stable ext4: stock installed kernel has kexec_load_disabled=1 (denied)")?
  must(test, rig, "sh /opt/continue-vm-guest.sh kexec-menu")?
  guest.poweroff(rig, running)?
  Ok(())
}

proc stable_scenario(test: Test) -> Result[Unit, Error] {
  let rig = test.rig
  let running = guest.boot(rig, [], 300000 * test.slow)?
  errdefer { let _ = vm.stop(running) }
  guest.login(rig)?
  must(test, rig, "grep -qw kexec_load_disabled=0 /proc/cmdline && test \"$(cat /proc/sys/kernel/kexec_load_disabled)\" = 0")?
  say("stable ext4: started with kexec_load_disabled=0 for this boot")?
  must(test, rig, f"! {{ {SETUP}; }} && grep -q 'user josh has no usable password' /root/setup.log && test ! -e /var/lib/usr-setup && test ! -e /boot/xfs-recovery && grep -q partition /proc/swaps")?
  say("stable ext4: a locked account is refused before anything is converted")?
  must(test, rig, f"echo 'josh:{PASSWORD}' | chpasswd")?
  let offset = guest.console_text(rig)?.count_chars()
  let started = time.monotonic()?
  guest.send(rig, f"{SETUP} || echo CONTINUE-FAILED")?
  let watched = watch(rig, offset, [COMPLETE, "CONTINUE-FAILED"], 1800000 * test.slow)?
  if watched.found != COMPLETE { return Err(fail("the stable ext4 conversion did not complete")) }
  let ready_seconds = seconds_since(started)?
  say(f"stable ext4: from the one setup invocation to ready: {ready_seconds}s")?
  show_transitions("stable ext4", watched.boots)?
  login_after(rig, offset, 300000 * test.slow)?
  must(test, rig, f"grep -q '{KEXEC_LOADED}' /root/setup.log")?
  say("stable ext4: the conversion kernel was loaded with kexec")?
  check_guest(test, rig, "ready server")?
  must(test, rig, "grep -q partition /proc/swaps && ! findfs LABEL=xfs-recovery")?
  say("stable ext4: ready host verified; operator actions: 1 setup invocation")?
  guest.poweroff(rig, running)?
  Ok(())
}

proc target_of(host: Str, arch: Str) -> Result[vm.QemuTarget, Error] {
  if arch == host { return vm.host_target() }
  let native = vm.qemu_target("Linux", arch)?
  Ok({...native, machine: native.machine.replace("accel=kvm", with: "accel=tcg"), cpu: "max"})
}

proc main() -> Result[Unit, Error] {
  let here = path.absolute(process.script_path()?)?.parent()
  let root = fp"{here}/../../..".resolve()?
  if (run.text git -C $root status --porcelain -- ":(exclude).work"?).trim() != "" { return Err(fail("commit changes first; the guest gets HEAD")) }
  let host = vm.host_target()?.arch
  let asked = env.get("VM_ARCH") ?? ""
  let arch = if asked == "" { host } else { asked }
  let bios = (env.get("VM_FIRMWARE") ?? "") == "bios"
  if bios and arch != "x86_64" { return Err(fail("only x86_64 has a BIOS")) }
  let config = vm.qemu_config(target_of(host, arch)?)?
  let work = fp"{root}/.work/continue-{arch}{if bios { "-bios" } else { "" }}"
  work.mkdir(parents: true)?
  let assets = fp"{work}/assets"
  fp"{assets}/share".mkdir(parents: true)?
  let share = fp"{assets}/share"
  let bundle = fp"{share}/usr.bundle"
  let _ = run.text git -C $root bundle create -q $bundle "HEAD"?
  fp"{root}/host/setup.sh".copy(to: fp"{share}/setup.sh", overwrite: true)?
  fp"{here}/continue-vm-guest.sh".copy(to: fp"{share}/continue-vm-guest.sh", overwrite: true)?
  let answers = fp"{here}/../vm/answers".read_text()?.replace("SSHDOPTS=none", with: "SSHDOPTS=openssh").replace("NTPOPTS=none", with: "NTPOPTS=chrony")
  fp"{share}/answers".write(answers)?
  let scenario = fp"{work}/run"
  scenario.mkdir(parents: true)?
  fp"{scenario}/share".mkdir(parents: true)?
  let copied = run.capture --text cp -R fp"{share}/." fp"{scenario}/share/."?
  if !copied.status.ok { return Err(fail(f"copy assets: {copied.stderr.trim()}")) }
  let rig = guest.Rig(work: scenario, arch:, config:, firmware: if bios { null } else { vm.firmware(config)? }, mirror: "", root_password: PASSWORD, user_password: PASSWORD, nic: guest.NIC, devices: [])
  let test = Test(rig:, slow: if arch == host { 1 } else { 6 }, assets:)
  let iso = guest.ensure_iso(guest.Rig(work:, arch:, config:, firmware: rig.firmware, mirror: "", root_password: PASSWORD, user_password: PASSWORD, nic: guest.NIC, devices: []))?
  let scenario_iso = fp"{scenario}/{iso.name()}"
  if !scenario_iso.exists()? {
    fp"{iso}".copy(to: scenario_iso, overwrite: true)?
  }
  iso_scenario(test, true)?
  prepare_stable(test, scenario_iso)?
  stable_scenario(test)?
  say("PASS")?
  Ok(())
}

match main() {
  Ok(_) => exit 0
  Err(failure) => {
    eprint f"continue-vm: {failure.message}"
    exit 1
  }
}
