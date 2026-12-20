##! The Alpine VM journey: install stock Alpine on a blank disk, provision
##! the server and desktop, and prove the graphical session. Headless and
##! disposable; every run starts from a fresh qcow2 and ends powering off.

use vmlib.vm
use vm_qemu

error VmTest = Failed(message: Str)

type Rig = {here: Path, work: Path, arch: Str, config: vm.QemuConfig, firmware: vm.Firmware,
             head: Str, start: Int, marks: List[Str]}

const ROOT_PW = "homevmroot"
const USER_PW = "homevmuser"
const ISO_MIRROR = "https://dl-cdn.alpinelinux.org/alpine/v3.24/releases"
const DISK_GIB = 32

## One timed phase of the journey, recorded when it completes.
export type Phase = {name: Str, seconds: Int}

proc say(message: Str) -> Result[Unit, Error] {
  print f"vm: {message}"
  Ok()
}

proc fail(message: Str) -> Error {
  VmTest.Failed(message)
}

proc record(rig: Rig, name: Str, marks: List[Str], started: Int) -> Result[List[Str], Error] {
  let seconds = (time.monotonic()? - started) / 1000000000
  print f"vm: phase {name}: {seconds}s"
  Ok(marks + [f"{name} {seconds}"])
}

pure valid_width(rest: Bytes) -> Int {
  for width in [4, 3, 2, 1] {
    if width <= rest.len() {
      match rest.slice(0, length: width).utf8() {
        Ok(_) => { return width }
        Err(_) => {}
      }
    }
  }
  0
}

## Replace each byte that is not part of valid UTF-8 with the replacement
## character: the guest console carries escape sequences, not UTF-8 text.
export pure lossy_text(data: Bytes) -> Str {
  match data.utf8() {
    Ok(text) => text
    Err(_) => {
      var out = ""
      var index = 0
      while index < data.len() {
        let rest = data.slice(index, length: 4)
        let size = valid_width(rest)
        if size == 0 {
          out = out + "�"
          index += 1
        } else {
          out = out + (rest.slice(0, length: size).utf8() ?? "")
          index += size
        }
      }
      out
    }
  }
}

# The guest console, read once per poll: one bounded read, no subprocess.
proc console_text(rig: Rig) -> Result[Str, Error] {
  let file = fp"{rig.work}/console.log"
  if !file.exists()? { return Ok("") }
  Ok(lossy_text(file.read_bytes()?))
}

# Wait until PATTERN appears in the console after OFFSET chars, or the
# deadline passes. Polls the file directly; the serial chardev appends it.
proc wait_for(rig: Rig, offset: Int, pattern: Str, timeout_ms: Int) -> Result[Int, Error] {
  let deadline = time.monotonic()? + timeout_ms * 1000000
  while time.monotonic()? < deadline {
    let text = console_text(rig)?
    if text.count_chars() > offset and pattern in text[offset..] { return Ok(text.count_chars()) }
    time.sleep(100ms)?
  }
  Err(fail(f"timed out waiting for: {pattern}"))
}

# Send one line to the guest through the serial console socket.
proc send(rig: Rig, line: Str) -> Result[Unit, Error] {
  vm.console_send(fp"{rig.work}/serial.sock", line + "\r")?
  Ok()
}

# The last 4000 characters of a failed guest command's console output.
proc failure_tail(text: Str) -> Str {
  let tail = text.trim()
  if tail.count_chars() > 4000 { tail[tail.count_chars() - 4000..] } else { tail }
}

# Run a guest command and require exit 0, echoing the command first.
proc must(rig: Rig, command: Str, timeout_ms: Int = 300000) -> Result[Unit, Error] {
  print f"vm: + {command}"
  let reply = vm.console_run(fp"{rig.work}/serial.sock", command, time.monotonic()? + timeout_ms * 1000000)?
  if reply.status != 0 {
    return Err(fail(f"exit {reply.status}: {command}\n{failure_tail(reply.text)}"))
  }
  Ok()
}

# Run a guest command and return its exit code.
proc run_code(rig: Rig, command: Str, timeout_ms: Int = 300000) -> Result[Int, Error] {
  let reply = vm.console_run(fp"{rig.work}/serial.sock", command, time.monotonic()? + timeout_ms * 1000000)?
  Ok(reply.status)
}

# The guest started by boot(), held until poweroff tears it down.
var running: vm.Guest? = null

proc stop_running() [process, error] -> Result[Unit, Error] {
  if let current = running {
    running = null
    vm.stop(current)?
  }
  Ok()
}

# Boot the guest and wait for the login prompt.
proc boot(rig: Rig, extra: List[Str]) -> Result[Unit, Error] {
  let vars = fp"{rig.work}/vars.fd"
  let serial_socket = fp"{rig.work}/serial.sock"
  let qmp_socket = fp"{rig.work}/qmp.sock"
  let console_log = fp"{rig.work}/console.log"
  let argv = vm_qemu.qemu_command_argv(rig.config, rig.firmware, vars, fp"{rig.work}/disk.qcow2",
                                       fp"{rig.work}/share", serial_socket, console_log, qmp_socket, extra)?
  let _ = serial_socket.remove()
  let _ = qmp_socket.remove()
  let guest = vm.start(rig.config.qemu, argv, console_log, fp"{rig.work}/qemu.log")?
  running = guest
  let started = time.monotonic()?
  match vm.watch(guest, "login:", [], started, started + 180000000000) {
    Ok(_) => Ok(()),
    Err(vm.VmError.Deadline {phase: _}) => Err(fail("timed out waiting for: login:")),
    Err(vm.VmError.Exited {..}) => Err(fail(f"QEMU exited before login: {vm.qemu_log_text(console_log, fp"{rig.work}/qemu.log")?.trim()}")),
    Err(failure) => Err(failure),
  }
}

# Wait for one of the outcomes, returning its index, or -1 on deadline.
proc wait_outcome(rig: Rig, offset: Int, outcomes: List[Str], timeout_ms: Int) -> Result[Int, Error] {
  let deadline = time.monotonic()? + timeout_ms * 1000000
  while time.monotonic()? < deadline {
    let tail = console_text(rig)?[offset..]
    for i in range(outcomes.len()) {
      if outcomes[i] in tail { return Ok(i) }
    }
    time.sleep(100ms)?
  }
  Ok(-1)
}

proc login(rig: Rig) -> Result[Unit, Error] {
  for _ in range(3) {
    let offset = console_text(rig)?.count_chars()
    send(rig, "root")?
    let first = wait_outcome(rig, offset, ["Password:", "~#", "# "], 30000)?
    if first == 0 {
      send(rig, ROOT_PW)?
      let second = wait_outcome(rig, offset, ["Login incorrect", "~#", "# "], 30000)?
      if second == 0 { continue }
      if second < 0 { return Err(fail("login timed out after the password")) }
    } else if first < 0 {
      return Err(fail("login timed out waiting for a prompt"))
    }
    time.sleep(1s)?
    send(rig, "stty -echo; echo QUIET$?")?
    let _ = wait_for(rig, offset, "QUIET0", 30000)?
    let ready_offset = console_text(rig)?.count_chars()
    send(rig, "PS1='VM# '; dmesg -n 1")?
    let _ = wait_for(rig, ready_offset, "VM# ", 30000)?
    return Ok(())
  }
  Err(fail("login failed after three attempts"))
}

proc poweroff(rig: Rig) -> Result[Unit, Error] {
  send(rig, "poweroff")?
  if let guest = running {
    match vm.wait_exit(guest, time.monotonic()? + 120000000000) {
      Ok(_) => {}
      Err(vm.VmError.Deadline {phase: _}) => return Err(fail("vm did not power off")),
      Err(failure) => return Err(failure),
    }
    vm.stop(guest)?
    running = null
  } else {
    return Err(fail("vm is not running"))
  }
  Ok(())
}

# The install boot: pipe the public bootstrap itself from the share drive,
# exactly as `wget -O - ... | sh` would, with INSTALL_DISK set. The
# confirmation prompt and setup-alpine's password prompts are answered
# from the console.
proc install(rig: Rig, marks: List[Str]) -> Result[List[Str], Error] {
  let started = time.monotonic()?
  boot(rig, ["-drive", f"file={rig.work}/alpine-virt-3.24.3-{rig.arch}.iso,if=virtio,media=cdrom,readonly=on", "-boot", "order=d"])?
  login(rig)?
  must(rig, "mkdir -p /media/share && mount -t vfat -o ro /dev/vdb1 /media/share")?
  let offset = console_text(rig)?.count_chars()
  send(rig, "cat /media/share/setup.sh | INSTALL_DISK=/dev/vda SETUP_ALPINE_FILE=/media/share/answers sh; echo SETUP=$?:")?
  var answered = 0
  var confirmed = false
  var key_answered = false
  let deadline = time.monotonic()? + 900000000000
  while time.monotonic()? < deadline {
    let tail = console_text(rig)?[offset..]
    if "SETUP=0:" in tail { poweroff(rig)?; return record(rig, "install", marks, started) }
    if "SETUP=" in tail { return Err(fail("setup.sh install failed")) }
    if "Install Alpine to /dev/vda" in tail and !confirmed {
      send(rig, "y")?
      confirmed = true
    }
    let prompts = tail.split("New password:").len() + tail.split("Retype password:").len() - 2
    if prompts > answered {
      answered = prompts
      time.sleep(300ms)?
      send(rig, if answered <= 2 { ROOT_PW } else { USER_PW })?
    }
    if !key_answered and "ssh key or URL" in tail {
      send(rig, "none")?
      key_answered = true
    }
    time.sleep(200ms)?
  }
  Err(fail("setup.sh install timed out"))
}

proc provisioning(rig: Rig, marks: List[Str]) -> Result[List[Str], Error] {
  let started = time.monotonic()?
  boot(rig, [])?
  login(rig)?
  must(rig, "awk '$2 == \"/\" && $3 == \"xfs\" { found = 1 } END { exit !found }' /proc/mounts")?
  must(rig, "layout=$(blkid) && printf '%s\\n' \"$layout\" && case \"$layout\" in *'TYPE=\"ext4\"'*) false ;; esac")?
  must(rig, "mkdir -p /media/share && mount -t vfat -o ro /dev/vdb1 /media/share")?
  must(rig, "apk add -q git curl", 600000)?
  must(rig, "su josh -c 'cd ~ && git clone -q /media/share/usr.bundle usr && git -C usr remote set-url origin https://github.com/joshuarli/usr'")?
  must(rig, "cp /etc/apk/world /root/world.before")?
  if run_code(rig, "INSTALL_MODE=desktop USER_NAME=josh sh /home/josh/usr/host/alpine/install.sh > /root/nopass.log 2>&1")? == 0 {
    return Err(fail("install accepted a user without a password"))
  }
  must(rig, "grep -q 'josh has no usable password' /root/nopass.log && cmp /etc/apk/world /root/world.before")?
  must(rig, "echo 'josh:" + USER_PW + "' | chpasswd")?
  must(rig, "cd /home/josh/usr && INSTALL_MODE=server USER_NAME=josh sh host/setup.sh > /root/server.log 2>&1 || { cat /root/server.log; false; }", 1800000)?
  if rig.arch != "x86_64" {
    must(rig, "INSTALL_MODE=server USER_NAME=josh sh /home/josh/usr/host/alpine/verify.sh server", 120000)?
  }
  must(rig, "apk info -e tailscale")?
  must(rig, "rc-update show default | grep -qw tailscale")?
  must(rig, "rc-service tailscale status")?
  must(rig, "test -S /run/tailscale/tailscaled.sock")?
  must(rig, "grep -qx tun /etc/modules")?
  must(rig, "test -c /dev/net/tun")?
  must(rig, "grep -q \"provisioned server for josh\" /root/server.log")?
  must(rig, "! apk info -e seatd && ! apk info -e wlroots0.20 && ! command -v dwl && ! command -v ghostty-custom")?
  must(rig, "test ! -e /usr/local/bin/home-session && test ! -e /etc/init.d/home-runtime && cmp /home/josh/usr/host/alpine/config/profile.sh /etc/profile.d/home-session.sh")?
  must(rig, "cmp /home/josh/usr/host/alpine/config/sudo /usr/local/bin/sudo")?
  must(rig, "su -s /bin/sh josh -c '/usr/local/bin/sudo -n /bin/true'")?
  must(rig, "cp /etc/apk/world /root/world.server")?
  must(rig, "! find /home/josh/usr -user root | grep .")?
  must(rig, "find /etc/sysctl.d/90-home.conf /etc/modules /etc/default/grub /boot /etc/profile.d/home-session.sh /etc/doas.d /etc/clang*/ -type f 2>/dev/null | sort | xargs sha256sum > /root/server.sums")?
  must(rig, "INSTALL_MODE=server USER_NAME=josh sh /home/josh/usr/host/alpine/install.sh > /root/server-rerun.log 2>&1 || { cat /root/server-rerun.log; false; }", 600000)?
  must(rig, "! grep -E '^home: (added|regenerated|generated)' /root/server-rerun.log && sha256sum -c -s /root/server.sums && cmp /etc/apk/world /root/world.server")?
  must(rig, "sh /home/josh/usr/host/alpine/provision.sh plan server > /root/plan-server.log; cat /root/plan-server.log; ! grep -E '^  (apply|conflict) ' /root/plan-server.log | grep -v -E ' (apk-index|tailscale) '", 300000)?
  must(rig, "cmp /home/josh/usr/host/alpine/config/sysctl.conf /etc/sysctl.d/90-home.conf")?
  must(rig, "test \"$(cat /proc/sys/net/ipv4/tcp_congestion_control)\" = bbr && test \"$(cat /proc/sys/vm/swappiness)\" = 10 && test \"$(cat /proc/sys/net/core/rmem_max)\" = 7500000 && test \"$(cat /proc/sys/kernel/pid_max)\" = 4194304")?
  must(rig, "grep -qx tcp_bbr /etc/modules && rc-update show boot | grep -qw sysctl")?
  if rig.arch == "x86_64" {
    must(rig, "apk info -e amd-ucode && apk info -e intel-ucode && grep -q amd-ucode.img /boot/grub/grub.cfg && grep -q intel-ucode.img /boot/grub/grub.cfg")?
    if run_code(rig, "grep -q constant_tsc /proc/cpuinfo && grep -q nonstop_tsc /proc/cpuinfo")? == 0 {
      must(rig, "grep -q \"tsc=nowatchdog\" /etc/default/grub && grep -q \"tsc=nowatchdog\" /boot/grub/grub.cfg")?
      if run_code(rig, "INSTALL_MODE=server USER_NAME=josh sh /home/josh/usr/host/alpine/verify.sh server > /root/preboot.log 2>&1")? == 0 {
        return Err(fail("verify accepted a kernel booted without tsc=nowatchdog"))
      }
      must(rig, "grep -q 'booted without tsc=nowatchdog' /root/preboot.log")?
      must(rig, "cp /etc/default/grub /root/grub.good && sed -i 's/^GRUB_CMDLINE_LINUX_DEFAULT=\"/GRUB_CMDLINE_LINUX_DEFAULT=\"clocksource=hpet /' /etc/default/grub")?
      if run_code(rig, "INSTALL_MODE=server USER_NAME=josh sh /home/josh/usr/host/alpine/install.sh > /root/clock.log 2>&1")? == 0 {
        return Err(fail("install accepted a non-TSC clocksource option"))
      }
      must(rig, "grep -q 'clocksource=hpet selects another clocksource' /root/clock.log && cmp /etc/apk/world /root/world.server")?
      must(rig, "cp /root/grub.good /etc/default/grub")?
      say("rebooting into the server boot configuration")?
      poweroff(rig)?
      boot(rig, [])?
      login(rig)?
      must(rig, "grep -qw tsc=nowatchdog /proc/cmdline")?
      must(rig, "test \"$(cat /proc/sys/net/ipv4/tcp_congestion_control)\" = bbr && test \"$(cat /proc/sys/net/core/default_qdisc)\" = fq")?
      must(rig, "INSTALL_MODE=server USER_NAME=josh sh /home/josh/usr/host/alpine/verify.sh server", 120000)?
      must(rig, "mkdir -p /media/share && mount -t vfat -o ro /dev/vdb1 /media/share")?
    } else {
      say("TCG guest lacks constant/nonstop TSC; skipping the TSC boot assertions")?
    }
  }
  must(rig, "grep -q '^tty0::respawn' /etc/inittab || echo 'tty0::respawn:/sbin/getty 38400 tty0' >> /etc/inittab")?
  if run_code(rig, "INSTALL_MODE=desktop USER_NAME=josh sh /home/josh/usr/host/alpine/install.sh > /root/tty0.log 2>&1")? == 0 {
    return Err(fail("install accepted a tty0 getty that shares tty1"))
  }
  must(rig, "grep -q 'getty on tty0 shares the tty1 console' /root/tty0.log && cmp /etc/apk/world /root/world.server")?
  must(rig, "sed -i 's/^tty0::/#tty0::/' /etc/inittab && kill -HUP 1")?
  must(rig, "echo 'export WLR_RENDERER=pixman' > /etc/profile.d/00-vm-renderer.sh")?
  must(rig, "find /boot /etc/network /etc/fstab /etc/inittab /etc/doas.conf /etc/doas.d /etc/apk/repositories /etc/hostname /etc/modules -type f 2>/dev/null | sort | xargs sha256sum > /root/baseline")?
  must(rig, "echo 'echo unmanaged' > /etc/profile.d/home-session.sh")?
  if run_code(rig, "INSTALL_MODE=desktop USER_NAME=josh sh /home/josh/usr/host/alpine/install.sh > /root/conflict.log 2>&1")? == 0 {
    return Err(fail("install accepted an unmanaged conflicting file"))
  }
  must(rig, "grep -q 'home-session.sh exists and was not installed by home' /root/conflict.log || { cat /root/conflict.log; false; }")?
  must(rig, "grep -qx 'echo unmanaged' /etc/profile.d/home-session.sh && cmp /etc/apk/world /root/world.server")?
  must(rig, "rm /etc/profile.d/home-session.sh")?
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
    let shown = failure_tail(reply.text)
    if attempt == 0 {
      say("desktop install attempt failed (transient network?); retrying")?
      print $shown
    } else {
      return Err(fail(f"desktop install failed twice\n{shown}"))
    }
  }
  if !desktop_ok { return Err(fail("desktop install failed twice")) }
  verify_desktop(rig)?
  must(rig, f"stat -c '%n %Y %a' {managed} > /root/mtimes && cp /etc/apk/world /root/world.first")?
  must(rig, "INSTALL_MODE=desktop USER_NAME=josh sh /home/josh/usr/host/alpine/install.sh > /root/rerun.log 2>&1 || { cat /root/rerun.log; false; }", 1200000)?
  must(rig, "! grep -E '^home: (added|regenerated|generated)' /root/rerun.log")?
  must(rig, "sh /home/josh/usr/host/alpine/provision.sh plan desktop > /root/plan.log; cat /root/plan.log; ! grep -E '^  (apply|conflict) ' /root/plan.log | grep -v -E ' (apk-index|tailscale) '", 600000)?
  must(rig, f"stat -c '%n %Y %a' {managed} | cmp - /root/mtimes && cmp /etc/apk/world /root/world.first")?
  must(rig, "sha256sum -c -s /root/baseline")?
  poweroff(rig)?
  record(rig, "provisioning", marks, started)
}

## Run desktop verify.sh and require every failure to be a documented
## hardware-gated check (player shared libraries or VA-API H.264 decode),
## which need a real Intel GPU; all other failures fail the journey, and
## each hardware skip is printed.
proc verify_desktop(rig: Rig) -> Result[Unit, Error] {
  let status = run_code(rig, "USER_NAME=josh sh /home/josh/usr/host/alpine/verify.sh > /root/verify-desktop.log 2>&1", 600000)?
  must(rig, "! grep -E '^  (failed|conflict) ' /root/verify-desktop.log | grep -vE 'player shared libraries resolve|VA-API H.264 decode available to user' | grep -q . || { cat /root/verify-desktop.log; false; }")?
  let hardware_failure = "grep -E '^  (failed|conflict) ' /root/verify-desktop.log | grep -qE 'player shared libraries resolve|VA-API H.264 decode available to user'"
  if run_code(rig, "grep -E '^  (failed|conflict) ' /root/verify-desktop.log | grep -q 'player shared libraries resolve'")? == 0 {
    say("skipping hardware-only verify.sh check: player shared libraries resolve")?
  }
  if run_code(rig, "grep -E '^  (failed|conflict) ' /root/verify-desktop.log | grep -q 'VA-API H.264 decode available to user'")? == 0 {
    say("skipping hardware-only verify.sh check: VA-API H.264 decode available to user")?
  }
  if status != 0 and run_code(rig, hardware_failure)? != 0 {
    must(rig, "tail -40 /root/verify-desktop.log; false")?
  }
  Ok()
}

# The graphical session proof: reboot, log in on tty1, launch windows,
# screenshot, kill dwl and confirm session recovery.
# Type one string on tty1 through QMP, then wait for the next tty1 prompt.
proc type_tty1(rig: Rig, text: Str, prompt: Str) -> Result[Unit, Error] {
  vm.qmp_run(fp"{rig.work}/qmp.sock", vm_qemu.type_steps(text + "\n")?, 30000)?
  must(rig, f"for i in $(seq 90); do tr -s ' ' < /dev/vcs1 | sed 's/ *$//' | grep -q '{prompt}$' && break; sleep 1; done; tr -s ' ' < /dev/vcs1 | sed 's/ *$//' | grep -q '{prompt}$'", 120000)?
  Ok(())
}

proc graphical(rig: Rig, marks: List[Str]) -> Result[List[Str], Error] {
  let started = time.monotonic()?
  boot(rig, [])?
  login(rig)?
  verify_desktop(rig)?
  must(rig, "modprobe usbhid && modprobe hid_generic")?
  must(rig, "for i in $(seq 90); do tr -s ' ' < /dev/vcs1 | sed 's/ *$//' | grep -q 'login:$' && break; sleep 1; done; tr -s ' ' < /dev/vcs1 | sed 's/ *$//' | grep -q 'login:$'", 120000)?
  var logged_in = false
  for _ in range(2) {
    type_tty1(rig, "josh", "Password:")?
    time.sleep(1s)?
    vm.qmp_run(fp"{rig.work}/qmp.sock", vm_qemu.type_steps(USER_PW + "\n")?, 30000)?
    if run_code(rig, "for i in $(seq 30); do pidof dwl >/dev/null && pidof ghostty-custom >/dev/null && pidof ish >/dev/null && break; sleep 1; done; pidof dwl >/dev/null && pidof ghostty-custom >/dev/null && pidof ish >/dev/null")? == 0 {
      logged_in = true
      break
    }
    if run_code(rig, "tr -s ' ' < /dev/vcs1 | sed 's/ *$//' | grep -q 'login:$'")? == 0 {
      continue
    }
    if run_code(rig, "for i in $(seq 60); do pidof dwl >/dev/null && pidof ghostty-custom >/dev/null && pidof ish >/dev/null && break; sleep 1; done; pidof dwl >/dev/null && pidof ghostty-custom >/dev/null && pidof ish >/dev/null")? == 0 {
      logged_in = true
      break
    }
  }
  if !logged_in { return Err(fail("tty1 login did not start dwl")) }
  must(rig, "test \"$(stat -c %U /run/user/$(id -u josh)/wayland-0)\" = josh")?
  for keys in [["meta_l", "ret"], ["ctrl", "ret"], ["shift", "ret"]] {
    vm.qmp_run(fp"{rig.work}/qmp.sock", [.QmpExecute("send-key", json.encode({keys: [{type: "qcode", data: keys[0]}, {type: "qcode", data: keys[1]}]})?, vm.QmpMutation)], 30000)?
    time.sleep(1s)?
  }
  vm_qemu.screendump(fp"{rig.work}/qmp.sock", fp"{rig.work}/desktop.ppm")?
  must(rig, "! pidof Xwayland >/dev/null")?
  must(rig, "kill $(pidof dwl)")?
  must(rig, "for i in $(seq 90); do ! pidof dwl >/dev/null && ps -o user,tty,args | grep -q \"^josh *4,1 */home/josh/[.]local/bin/ish$\" && break; sleep 1; done; ! pidof dwl >/dev/null && ps -o user,tty,args | grep -q \"^josh *4,1 */home/josh/[.]local/bin/ish$\"", 120000)?
  poweroff(rig)?
  record(rig, "graphical", marks, started)
}

# Ensure the ISO is present and checksum-verified.
proc ensure_iso(rig: Rig) -> Result[Unit, Error] {
  rig.work.mkdir(parents: true)?
  let iso = fp"{rig.work}/alpine-virt-3.24.3-{rig.arch}.iso"
  if iso.exists()? { return Ok(()) }
  let mirror = f"{ISO_MIRROR}/{rig.arch}"
  let download = run.capture --text curl -fsS -o fp"{iso.display()}.part" f"{mirror}/alpine-virt-3.24.3-{rig.arch}.iso"?
  if !download.status.ok { return Err(fail("ISO download failed")) }
  let sums = run.capture --text curl -fsS -o fp"{rig.work}/iso.sha256" f"{mirror}/alpine-virt-3.24.3-{rig.arch}.iso.sha256"?
  if !sums.status.ok { return Err(fail("ISO checksum download failed")) }
  let check = run.capture --text sh -c f"cd '{rig.work}' && sed 's/alpine-virt-3.24.3-{rig.arch}.iso$/alpine-virt-3.24.3-{rig.arch}.iso.part/' iso.sha256 | if command -v sha256sum >/dev/null 2>&1; then sha256sum -c -; else shasum -a 256 -c -; fi"?
  if !check.status.ok { return Err(fail("ISO checksum mismatch")) }
  fp"{iso.display()}.part".rename(to: iso)?
  Ok(())
}

proc setup_work(rig: Rig) -> Result[Unit, Error] {
  fp"{rig.work}/share".mkdir(parents: true)?
  let root = fp"{rig.here}/../../..".resolve()?
  let bundle = run.capture --text git -C $root bundle create -q fp"{rig.work}/share/usr.bundle" "HEAD"?
  if !bundle.status.ok { return Err(fail("git bundle create failed")) }
  for stale in ["share/answers", "share/setup.sh", "base.qcow2", "disk.qcow2", "vars.fd", "desktop.ppm", "failure.ppm", "qemu.log", "console.log"] {
    let _ = fp"{rig.work}/{stale}".remove()
  }
  fp"{rig.here}/answers".copy(to: fp"{rig.work}/share/answers")?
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
  let head_out = run.capture --text git -C $root rev-parse "HEAD"?
  let head = head_out.stdout.trim()
  let rig = Rig(here: here, work: work, arch: arch, config: config, firmware: firmware, head: head, start: time.monotonic()?, marks: [])
  let status = run.capture --text git -C $root status --porcelain?
  if status.stdout.trim() != "" { return Err(fail("commit changes first; the VM provisions HEAD")) }
  ensure_iso(rig)?
  setup_work(rig)?
  var marks = install(rig, rig.marks)?
  marks = provisioning(rig, marks)?
  marks = graphical(rig, marks)?
  say("PASS")?
  let total = (time.monotonic()? - rig.start) / 1000000000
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
