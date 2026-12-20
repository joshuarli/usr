##! The Alpine VM journey: install stock Alpine on a blank disk, provision
##! the server and desktop, and prove the graphical session. Headless and
##! disposable; every run starts from a fresh qcow2 and ends powering off.

use vmlib.vm
use guest
use vm_qemu

error VmTest = Failed(message: Str)

const ROOT_PW = "homevmroot"
const USER_PW = "homevmuser"
const DISK_GIB = 32
# A graphics card and a keyboard, for the desktop's session.
const DESKTOP_DEVICES = ["-device", "virtio-gpu-pci", "-device", "qemu-xhci", "-device", "usb-kbd"]

## One timed phase of the journey, recorded when it completes.
export type Phase = {name: Str, seconds: Int}

proc say(message: Str) -> Result[Unit, Error] {
  print f"vm: {message}"
  Ok()
}

proc fail(message: Str) -> Error {
  VmTest.Failed(message)
}

proc record(name: Str, marks: List[Str], started: Int) -> Result[List[Str], Error] {
  let seconds = (time.monotonic()? - started) / 1000000000
  print f"vm: phase {name}: {seconds}s"
  Ok(marks + [f"{name} {seconds}"])
}

var running: vm.Guest? = null

proc stop_running() [process, error] -> Result[Unit, Error] {
  if let current = running {
    running = null
    return vm.stop(current)
  }
  Ok()
}

proc boot(rig: guest.Rig) -> Result[Unit, Error] {
  running = guest.boot(rig)?
  Ok()
}

proc poweroff(rig: guest.Rig) -> Result[Unit, Error] {
  if let current = running {
    guest.poweroff(rig, current)?
    running = null
    return Ok(())
  }
  Err(fail("vm is not running"))
}

proc provisioning(rig: guest.Rig, marks: List[Str]) -> Result[List[Str], Error] {
  let started = time.monotonic()?
  boot(rig)?
  guest.login(rig)?
  guest.must(rig, "awk '$2 == \"/\" && $3 == \"xfs\" { found = 1 } END { exit !found }' /proc/mounts")?
  guest.must(rig, "layout=$(blkid) && printf '%s\\n' \"$layout\" && case \"$layout\" in *'TYPE=\"ext4\"'*) false ;; esac")?
  guest.mount_share(rig)?
  guest.must(rig, "apk add -q git curl", 600000)?
  guest.must(rig, "su josh -c 'cd ~ && git clone -q /media/share/usr.bundle usr && git -C usr remote set-url origin https://github.com/joshuarli/usr'")?
  guest.must(rig, "cp /etc/apk/world /root/world.before")?
  if guest.run_code(rig, "INSTALL_MODE=desktop USER_NAME=josh sh /home/josh/usr/host/alpine/install.sh > /root/nopass.log 2>&1")? == 0 {
    return Err(fail("install accepted a user without a password"))
  }
  guest.must(rig, "grep -q 'josh has no usable password' /root/nopass.log && cmp /etc/apk/world /root/world.before")?
  guest.must(rig, "echo 'josh:" + USER_PW + "' | chpasswd")?
  guest.must(rig, "cd /home/josh/usr && INSTALL_MODE=server USER_NAME=josh sh host/setup.sh > /root/server.log 2>&1 || { cat /root/server.log; false; }", 1800000)?
  if rig.arch != "x86_64" {
    guest.must(rig, "INSTALL_MODE=server USER_NAME=josh sh /home/josh/usr/host/alpine/verify.sh server", 120000)?
  }
  guest.must(rig, "apk info -e tailscale")?
  guest.must(rig, "rc-update show default | grep -qw tailscale")?
  guest.must(rig, "rc-service tailscale status")?
  guest.must(rig, "test -S /run/tailscale/tailscaled.sock")?
  guest.must(rig, "grep -qx tun /etc/modules")?
  guest.must(rig, "test -c /dev/net/tun")?
  guest.must(rig, "grep -q \"provisioned server for josh\" /root/server.log")?
  guest.must(rig, "! apk info -e seatd && ! apk info -e wlroots0.20 && ! command -v dwl && ! command -v ghostty-custom")?
  guest.must(rig, "test ! -e /usr/local/bin/home-session && test ! -e /etc/init.d/home-runtime && cmp /home/josh/usr/host/alpine/config/profile.sh /etc/profile.d/home-session.sh")?
  guest.must(rig, "cmp /home/josh/usr/host/alpine/config/sudo /usr/local/bin/sudo")?
  guest.must(rig, "su -s /bin/sh josh -c '/usr/local/bin/sudo -n /bin/true'")?
  guest.must(rig, "cp /etc/apk/world /root/world.server")?
  guest.must(rig, "! find /home/josh/usr -user root | grep .")?
  guest.must(rig, "find /etc/sysctl.d/90-home.conf /etc/modules /etc/default/grub /boot /etc/profile.d/home-session.sh /etc/doas.d /etc/clang*/ -type f 2>/dev/null | sort | xargs sha256sum > /root/server.sums")?
  guest.must(rig, "INSTALL_MODE=server USER_NAME=josh sh /home/josh/usr/host/alpine/install.sh > /root/server-rerun.log 2>&1 || { cat /root/server-rerun.log; false; }", 600000)?
  guest.must(rig, "! grep -E '^home: (added|regenerated|generated)' /root/server-rerun.log && sha256sum -c -s /root/server.sums && cmp /etc/apk/world /root/world.server")?
  guest.must(rig, "sh /home/josh/usr/host/alpine/provision.sh plan server > /root/plan-server.log; cat /root/plan-server.log; ! grep -E '^  (apply|conflict) ' /root/plan-server.log | grep -v -E ' (apk-index|tailscale) '", 300000)?
  guest.must(rig, "cmp /home/josh/usr/host/alpine/config/sysctl.conf /etc/sysctl.d/90-home.conf")?
  guest.must(rig, "test \"$(cat /proc/sys/net/ipv4/tcp_congestion_control)\" = bbr && test \"$(cat /proc/sys/vm/swappiness)\" = 10 && test \"$(cat /proc/sys/net/core/rmem_max)\" = 7500000 && test \"$(cat /proc/sys/kernel/pid_max)\" = 4194304")?
  guest.must(rig, "grep -qx tcp_bbr /etc/modules && rc-update show boot | grep -qw sysctl")?
  if rig.arch == "x86_64" {
    guest.must(rig, "apk info -e amd-ucode && apk info -e intel-ucode && grep -q amd-ucode.img /boot/grub/grub.cfg && grep -q intel-ucode.img /boot/grub/grub.cfg")?
    if guest.run_code(rig, "grep -q constant_tsc /proc/cpuinfo && grep -q nonstop_tsc /proc/cpuinfo")? == 0 {
      guest.must(rig, "grep -q \"tsc=nowatchdog\" /etc/default/grub && grep -q \"tsc=nowatchdog\" /boot/grub/grub.cfg")?
      if guest.run_code(rig, "INSTALL_MODE=server USER_NAME=josh sh /home/josh/usr/host/alpine/verify.sh server > /root/preboot.log 2>&1")? == 0 {
        return Err(fail("verify accepted a kernel booted without tsc=nowatchdog"))
      }
      guest.must(rig, "grep -q 'booted without tsc=nowatchdog' /root/preboot.log")?
      guest.must(rig, "cp /etc/default/grub /root/grub.good && sed -i 's/^GRUB_CMDLINE_LINUX_DEFAULT=\"/GRUB_CMDLINE_LINUX_DEFAULT=\"clocksource=hpet /' /etc/default/grub")?
      if guest.run_code(rig, "INSTALL_MODE=server USER_NAME=josh sh /home/josh/usr/host/alpine/install.sh > /root/clock.log 2>&1")? == 0 {
        return Err(fail("install accepted a non-TSC clocksource option"))
      }
      guest.must(rig, "grep -q 'clocksource=hpet selects another clocksource' /root/clock.log && cmp /etc/apk/world /root/world.server")?
      guest.must(rig, "cp /root/grub.good /etc/default/grub")?
      say("rebooting into the server boot configuration")?
      poweroff(rig)?
      boot(rig)?
      guest.login(rig)?
      guest.must(rig, "grep -qw tsc=nowatchdog /proc/cmdline")?
      guest.must(rig, "test \"$(cat /proc/sys/net/ipv4/tcp_congestion_control)\" = bbr && test \"$(cat /proc/sys/net/core/default_qdisc)\" = fq")?
      guest.must(rig, "INSTALL_MODE=server USER_NAME=josh sh /home/josh/usr/host/alpine/verify.sh server", 120000)?
      guest.mount_share(rig)?
    } else {
      say("TCG guest lacks constant/nonstop TSC; skipping the TSC boot assertions")?
    }
  }
  guest.must(rig, "grep -q '^tty0::respawn' /etc/inittab || echo 'tty0::respawn:/sbin/getty 38400 tty0' >> /etc/inittab")?
  if guest.run_code(rig, "INSTALL_MODE=desktop USER_NAME=josh sh /home/josh/usr/host/alpine/install.sh > /root/tty0.log 2>&1")? == 0 {
    return Err(fail("install accepted a tty0 getty that shares tty1"))
  }
  guest.must(rig, "grep -q 'getty on tty0 shares the tty1 console' /root/tty0.log && cmp /etc/apk/world /root/world.server")?
  guest.must(rig, "sed -i 's/^tty0::/#tty0::/' /etc/inittab && kill -HUP 1")?
  guest.must(rig, "echo 'export WLR_RENDERER=pixman' > /etc/profile.d/00-vm-renderer.sh")?
  guest.must(rig, "find /boot /etc/network /etc/fstab /etc/inittab /etc/doas.conf /etc/doas.d /etc/apk/repositories /etc/hostname /etc/modules -type f 2>/dev/null | sort | xargs sha256sum > /root/baseline")?
  guest.must(rig, "echo 'echo unmanaged' > /etc/profile.d/home-session.sh")?
  if guest.run_code(rig, "INSTALL_MODE=desktop USER_NAME=josh sh /home/josh/usr/host/alpine/install.sh > /root/conflict.log 2>&1")? == 0 {
    return Err(fail("install accepted an unmanaged conflicting file"))
  }
  guest.must(rig, "grep -q 'home-session.sh exists and was not installed by home' /root/conflict.log || { cat /root/conflict.log; false; }")?
  guest.must(rig, "grep -qx 'echo unmanaged' /etc/profile.d/home-session.sh && cmp /etc/apk/world /root/world.server")?
  guest.must(rig, "rm /etc/profile.d/home-session.sh")?
  let managed = "/usr/local/bin/dwl /usr/local/bin/ghostty-custom /usr/local/share/home/ghostty-custom.tag /usr/local/bin/home-session /usr/local/bin/sudo /etc/init.d/home-runtime /etc/conf.d/home-runtime /etc/profile.d/home-session.sh /etc/clang*/clang.cfg /etc/clang*/clang++.cfg"
  let install_cmd = "INSTALL_MODE=desktop USER_NAME=josh sh /home/josh/usr/host/alpine/install.sh > /root/install.log 2>&1 || { cat /root/install.log; false; }"
  var desktop_ok = false
  for attempt in range(2) {
    print f"vm: + {install_cmd}"
    let reply = vm.console_run(fp"{rig.work}/serial.sock", install_cmd, time.monotonic()? + 2400000 * 1000000)?
    if reply.status == 0 {
      desktop_ok = true
      break
    }
    let shown = guest.failure_tail(reply.text)
    if attempt == 0 {
      say("desktop install attempt failed (transient network?); retrying")?
      print $shown
    } else {
      return Err(fail(f"desktop install failed twice\n{shown}"))
    }
  }
  if !desktop_ok { return Err(fail("desktop install failed twice")) }
  verify_desktop(rig)?
  guest.must(rig, f"stat -c '%n %Y %a' {managed} > /root/mtimes && cp /etc/apk/world /root/world.first")?
  guest.must(rig, "INSTALL_MODE=desktop USER_NAME=josh sh /home/josh/usr/host/alpine/install.sh > /root/rerun.log 2>&1 || { cat /root/rerun.log; false; }", 1200000)?
  guest.must(rig, "! grep -E '^home: (added|regenerated|generated)' /root/rerun.log")?
  guest.must(rig, "sh /home/josh/usr/host/alpine/provision.sh plan desktop > /root/plan.log; cat /root/plan.log; ! grep -E '^  (apply|conflict) ' /root/plan.log | grep -v -E ' (apk-index|tailscale) '", 600000)?
  guest.must(rig, f"stat -c '%n %Y %a' {managed} | cmp - /root/mtimes && cmp /etc/apk/world /root/world.first")?
  guest.must(rig, "sha256sum -c -s /root/baseline")?
  poweroff(rig)?
  record("provisioning", marks, started)
}

# Run desktop verify.sh and require every failure to be a documented
# hardware-gated check (player shared libraries or VA-API H.264 decode),
# which need a real Intel GPU; all other failures fail the journey, and
# each hardware skip is printed.
proc verify_desktop(rig: guest.Rig) -> Result[Unit, Error] {
  let status = guest.run_code(rig, "USER_NAME=josh sh /home/josh/usr/host/alpine/verify.sh > /root/verify-desktop.log 2>&1", 600000)?
  guest.must(rig, "! grep -E '^  (failed|conflict) ' /root/verify-desktop.log | grep -vE 'player shared libraries resolve|VA-API H.264 decode available to user' | grep -q . || { cat /root/verify-desktop.log; false; }")?
  let hardware_failure = "grep -E '^  (failed|conflict) ' /root/verify-desktop.log | grep -qE 'player shared libraries resolve|VA-API H.264 decode available to user'"
  if guest.run_code(rig, "grep -E '^  (failed|conflict) ' /root/verify-desktop.log | grep -q 'player shared libraries resolve'")? == 0 {
    say("skipping hardware-only verify.sh check: player shared libraries resolve")?
  }
  if guest.run_code(rig, "grep -E '^  (failed|conflict) ' /root/verify-desktop.log | grep -q 'VA-API H.264 decode available to user'")? == 0 {
    say("skipping hardware-only verify.sh check: VA-API H.264 decode available to user")?
  }
  if status != 0 and guest.run_code(rig, hardware_failure)? != 0 {
    guest.must(rig, "tail -40 /root/verify-desktop.log; false")?
  }
  Ok()
}

# The graphical session proof: reboot, log in on tty1, launch windows,
# screenshot, kill dwl and confirm session recovery.
# Type one string on tty1 through QMP, then wait for the next tty1 prompt.
proc type_tty1(rig: guest.Rig, text: Str, prompt: Str) -> Result[Unit, Error] {
  vm.qmp_run(fp"{rig.work}/qmp.sock", vm_qemu.type_steps(text + "\n")?, 30000)?
  guest.must(rig, f"for i in $(seq 90); do tr -s ' ' < /dev/vcs1 | sed 's/ *$//' | grep -q '{prompt}$' && break; sleep 1; done; tr -s ' ' < /dev/vcs1 | sed 's/ *$//' | grep -q '{prompt}$'", 120000)?
  Ok(())
}

proc graphical(rig: guest.Rig, marks: List[Str]) -> Result[List[Str], Error] {
  let started = time.monotonic()?
  boot(rig)?
  guest.login(rig)?
  verify_desktop(rig)?
  guest.must(rig, "modprobe usbhid && modprobe hid_generic")?
  guest.must(rig, "for i in $(seq 90); do tr -s ' ' < /dev/vcs1 | sed 's/ *$//' | grep -q 'login:$' && break; sleep 1; done; tr -s ' ' < /dev/vcs1 | sed 's/ *$//' | grep -q 'login:$'", 120000)?
  var logged_in = false
  for _ in range(2) {
    type_tty1(rig, "josh", "Password:")?
    time.sleep(1s)?
    vm.qmp_run(fp"{rig.work}/qmp.sock", vm_qemu.type_steps(USER_PW + "\n")?, 30000)?
    if guest.run_code(rig, "for i in $(seq 30); do pidof dwl >/dev/null && pidof ghostty-custom >/dev/null && pidof ish >/dev/null && break; sleep 1; done; pidof dwl >/dev/null && pidof ghostty-custom >/dev/null && pidof ish >/dev/null")? == 0 {
      logged_in = true
      break
    }
    if guest.run_code(rig, "tr -s ' ' < /dev/vcs1 | sed 's/ *$//' | grep -q 'login:$'")? == 0 {
      continue
    }
    if guest.run_code(rig, "for i in $(seq 60); do pidof dwl >/dev/null && pidof ghostty-custom >/dev/null && pidof ish >/dev/null && break; sleep 1; done; pidof dwl >/dev/null && pidof ghostty-custom >/dev/null && pidof ish >/dev/null")? == 0 {
      logged_in = true
      break
    }
  }
  if !logged_in { return Err(fail("tty1 login did not start dwl")) }
  guest.must(rig, "test \"$(stat -c %U /run/user/$(id -u josh)/wayland-0)\" = josh")?
  for keys in [["meta_l", "ret"], ["ctrl", "ret"], ["shift", "ret"]] {
    vm.qmp_run(fp"{rig.work}/qmp.sock", [.QmpExecute("send-key", json.encode({keys: [{type: "qcode", data: keys[0]}, {type: "qcode", data: keys[1]}]})?, vm.QmpMutation)], 30000)?
    time.sleep(1s)?
  }
  vm_qemu.screendump(fp"{rig.work}/qmp.sock", fp"{rig.work}/desktop.ppm")?
  guest.must(rig, "! pidof Xwayland >/dev/null")?
  guest.must(rig, "kill $(pidof dwl)")?
  guest.must(rig, "for i in $(seq 90); do ! pidof dwl >/dev/null && ps -o user,tty,args | grep -q \"^josh *4,1 */home/josh/[.]local/bin/ish$\" && break; sleep 1; done; ! pidof dwl >/dev/null && ps -o user,tty,args | grep -q \"^josh *4,1 */home/josh/[.]local/bin/ish$\"", 120000)?
  poweroff(rig)?
  record("graphical", marks, started)
}

proc setup_work(rig: guest.Rig, here: Path) -> Result[Unit, Error] {
  fp"{rig.work}/share".mkdir(parents: true)?
  let root = fp"{here}/../../..".resolve()?
  let bundle = run.capture --text git -C $root bundle create -q fp"{rig.work}/share/usr.bundle" "HEAD"?
  if !bundle.status.ok { return Err(fail("git bundle create failed")) }
  for stale in ["share/answers", "share/setup.sh", "base.qcow2", "disk.qcow2", "vars.fd", "desktop.ppm", "failure.ppm", "qemu.log", "console.log"] {
    let _ = fp"{rig.work}/{stale}".remove()
  }
  fp"{here}/../vm/answers".copy(to: fp"{rig.work}/share/answers")?
  fp"{root}/host/setup.sh".copy(to: fp"{rig.work}/share/setup.sh")?
  let base = fp"{rig.work}/base.qcow2"
  let created = run.capture --text qemu-img create -q -f qcow2 fp"{rig.work}/base.qcow2" f"{DISK_GIB}G"?
  if !created.status.ok { return Err(fail("qemu-img create failed")) }
  vm.overlay(base, fp"{rig.work}/disk.qcow2")?
  let _ = vm_qemu.prepare_vars_store(rig.firmware, rig.work)?
  Ok(())
}

proc main() -> Result[Int, Error] {
  defer { let _ = stop_running() }
  let here = path.absolute(process.script_path()?)?.parent()
  let arch_env = (env.get("VM_ARCH") ?? "").trim()
  let arch = if arch_env == "" { vm.host_target()?.arch } else { arch_env }
  let target = vm.qemu_target(system.uname()?.sysname, arch)?
  let root = fp"{here}/../../..".resolve()?
  let work = fp"{root}/.work/vm-{arch}"
  let config = vm.qemu_config(target)?
  let firmware = vm.firmware(config)?
  let started = time.monotonic()?
  let rig = guest.Rig(work: work, arch: arch, config: config, firmware: firmware, mirror: guest.MIRROR, root_password: ROOT_PW,
                      user_password: USER_PW, nic: guest.NIC, devices: DESKTOP_DEVICES)
  let status = run.capture --text git -C $root status --porcelain?
  if status.stdout.trim() != "" { return Err(fail("commit changes first; the VM provisions HEAD")) }
  let iso = guest.ensure_iso(rig)?
  setup_work(rig, here)?
  let installing = time.monotonic()?
  guest.install(rig, iso)?
  var marks = record("install", [], installing)?
  marks = provisioning(rig, marks)?
  marks = graphical(rig, marks)?
  say("PASS")?
  let total = (time.monotonic()? - started) / 1000000000
  print f"vm: total {total}s"
  for mark in marks { print f"vm: {mark}" }
  Ok(0)
}

match main() {
  Ok(code) => exit code
  Err(failure) => {
    eprint f"vm: {failure.message}"
    exit 1
  }
}
