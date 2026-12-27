##! Suspend a real Alpine kernel by closing an ACPI lid, three times, and see that zzz did it each time and that a lid that is
##! open again does nothing. QEMU emulates S3, and the table in lid.asl adds the lid.

use vmlib.vm
use vm_qemu
use guest

error LidTest = Failed(message: Str)

const PASSWORD = "homevmroot"
const CLOSE = "cat /sys/bus/acpi/devices/USRL0001:00/status"
const OPEN = "cat /sys/bus/acpi/devices/USRL0002:00/status"
# The clock wakes the machine this many seconds after it starts to suspend.
const SLEEP = 8
# zzz runs these around the suspend. The time since the start includes the time asleep.
const SUSPENDED = "#!/bin/sh\ncut -d. -f1 /proc/uptime > /run/asleep\necho 0 > /sys/class/rtc/rtc0/wakealarm\necho +8 > /sys/class/rtc/rtc0/wakealarm\n"
const RESUMED = "#!/bin/sh\necho $(($(cut -d. -f1 /proc/uptime) - $(cat /run/asleep))) >> /run/slept\n"

proc say(message: Str) -> Result[Unit, Error] {
  print f"lid-vm: {message}"
  Ok()
}

proc command(argv: List[Str]) -> Result[Unit, Error] {
  let done = run.capture --text @argv?
  if !done.status.ok { return Err(LidTest.Failed(f"{argv.join(" ")}: {done.stdout}{done.stderr}")) }
  Ok()
}

proc install(rig: guest.Rig) -> Result[Unit, Error] {
  let iso = guest.ensure_iso(rig)?
  command(["qemu-img", "create", "-q", "-f", "qcow2", f"{rig.work}/disk.qcow2", "8G"])?
  let stable = f"{guest.MIRROR}/v3.24"
  guest.install(rig, iso, installer: f"ROOTFS=ext4 APKREPOSOPTS='{stable}/main {stable}/community' DISKOPTS='-m sys -k lts /dev/vda' ERASE_DISKS=/dev/vda setup-alpine -f /media/share/answers")
}

proc journey(rig: guest.Rig) -> Result[Unit, Error] {
  let running = guest.boot(rig)?
  defer { let _ = vm.stop(running) }
  guest.login(rig)?
  guest.mount_share(rig)?
  guest.must(rig, "install -D -m 755 /media/share/zzz /usr/local/sbin/zzz && install -D -m 755 /media/share/lid-close /etc/acpi/LID/00000080 && install -D -m 755 /media/share/suspended /etc/zzz.d/suspend/log && install -D -m 755 /media/share/resumed /etc/zzz.d/resume/log && umount /media/share")?
  guest.must(rig, "rc-update add acpid default; rc-service acpid restart && rc-service acpid status")?
  guest.must(rig, "grep open /proc/acpi/button/lid/LID/state && grep '\\[deep\\]' /sys/power/mem_sleep && : > /run/slept")?
  for count in [1, 2, 3] {
    say(f"closing the lid, time {count}")?
    guest.send(rig, CLOSE)?
    time.sleep(time.millis(SLEEP * 1000 + 3000))?
    guest.must(rig, f"cat /run/slept; [ $(wc -l < /run/slept) = {count} ]", 60000)?
    guest.must(rig, f"[ $(tail -n 1 /run/slept) -ge {SLEEP - 2} ] && [ $(cat /sys/power/suspend_stats/success) = {count} ] && [ $(cat /sys/power/suspend_stats/fail) = 0 ]")?
    guest.must(rig, f"{OPEN} && sleep 2 && [ $(wc -l < /run/slept) = {count} ]")?
  }
  say("a lid that is open again before the handler looks")?
  guest.must(rig, "sh /etc/acpi/LID/00000080 && [ $(wc -l < /run/slept) = 3 ]")?
  guest.must(rig, "! dmesg | grep 'hibernation: hibernation entry'")?
  guest.poweroff(rig, running)
}

proc main() -> Result[Unit, Error] {
  let here = path.absolute(process.script_path()?)?.parent()
  let work = fp"{here}/../../../.work/lid-vm"
  fp"{work}/share".mkdir(parents: true)?
  let host = vm.host_target()?
  if host.arch != "x86_64" { return Err(LidTest.Failed("only an x86_64 guest can suspend to memory")) }
  # After the first resume of a q35 machine its BIOS leaves the ACPI registers unmapped, and it cannot suspend again.
  let config = vm.qemu_config({...host, machine: host.machine.replace("q35", with: "pc")})?
  command(["iasl", "-p", f"{work}/lid", f"{here}/lid.asl"])?
  fp"{here}/../vm/answers".copy(to: fp"{work}/share/answers", overwrite: true)?
  fp"{here}/../config/lid-close".copy(to: fp"{work}/share/lid-close", overwrite: true)?
  fp"{env.get("HOME")?}/.local/bin/zzz".copy(to: fp"{work}/share/zzz", overwrite: true)?
  fp"{work}/share/suspended".write(SUSPENDED)?
  fp"{work}/share/resumed".write(RESUMED)?
  let rig = guest.Rig(work:, arch: "x86_64", config:, firmware: null, mirror: "", root_password: PASSWORD, user_password: PASSWORD, nic: guest.NIC,
                      devices: ["-global", "PIIX4_PM.disable_s3=0", "-acpitable", f"file={work}/lid.aml"])
  install(rig)?
  journey(rig)?
  say("PASS")
}

match main() {
  Ok(_) => exit 0
  Err(failure) => {
    eprint f"lid-vm: {failure.message}"
    exit 1
  }
}
