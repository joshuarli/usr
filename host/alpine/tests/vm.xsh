##! The Alpine VM journey: install stock Alpine on a blank disk, provision
##! the server and desktop, and prove the graphical session. Checkpoints at
##! installed, server and desktop let later runs resume from an immutable
##! image over a fresh overlay. Headless and disposable.

use vmlib.vm
use guest
use vm_qemu

error VmTest = Failed(message: Str)

const ROOT_PW = "homevmroot"
const USER_PW = "homevmuser"
const DISK_GIB = 32
const GUEST_MEMORY_MIB = 4096
const USAGE = "usage: vm.sh [--from installed|server|desktop] [--fresh]"
# A graphics card and a keyboard, for the desktop's session.
const DESKTOP_DEVICES = ["-device", "virtio-gpu-pci", "-device", "qemu-xhci", "-device", "usb-kbd"]
# Identity material removed before a checkpoint is captured. The journey keeps
# its test passwords, so this is the identity half of disk.xsh's seal step.
const SEAL_IDENTITY = [
  "rm -rf /var/lib/seedrng && rc-service seedrng zap",
  "rm -f /etc/ssh/ssh_host_* /etc/machine-id /var/lib/dbus/machine-id",
]
# Provisioning files and package lists each stage consumes.
const SERVER_FILES = [
  "host/setup.sh",
  "host/alpine/install.sh",
  "host/alpine/verify.sh",
  "host/alpine/provision.sh",
  "host/alpine/provision.xsh",
  "host/alpine/prov_cli.xsh",
  "host/alpine/prov_sys.xsh",
  "host/alpine/prov_tasks.xsh",
  "host/alpine/prov_ctrs.xsh",
  "host/alpine/dag.xsh",
  "host/alpine/tuning.xsh",
  "host/alpine/packages.txt",
  "host/alpine/tools-server.txt",
  "host/alpine/config/clang.cfg",
  "host/alpine/config/power-policy.start",
  "host/alpine/config/profile.sh",
  "host/alpine/config/sudo",
  "host/alpine/config/sysctl.conf",
  "host/alpine/services/ctrs",
  "host/alpine/services/experimental-cgroup",
]
const DESKTOP_FILES = [
  "host/alpine/packages-desktop.txt",
  "host/alpine/build/dwl.sh",
  "host/alpine/build/ghostty.sh",
  "host/alpine/build/helium.sh",
  "host/alpine/config/dwl-relative-tags.patch",
  "host/alpine/config/dwl.h",
  "host/alpine/config/home-session",
  "host/alpine/config/udev.conf",
  "host/alpine/config/volume",
  "host/alpine/services/home-runtime",
]
const SYNC_FILES = ["sync", "bootstrap/xsh-runtime.lock", "bootstrap/xsh-library.lock", "tools/sync"]
const DOTFILE_FILES = ["dotfiles"]
const DRIVER_FILES = ["host/alpine/vm/guest.xsh", "host/alpine/vm/vm_qemu.xsh", "host/alpine/tests/vm.xsh"]

## One timed phase of the journey, recorded when it completes.
export type Phase = {name: Str, seconds: Int}

type Options = {from: Str, fresh: Bool}
type StagePlan = {name: Str, key: Str, inputs: Map[Str]}

proc say(message: Str) -> Result[Unit, Error] {
  print f"vm: {message}"
  Ok()
}

pure fail(message: Str) -> Error {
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
  check_memory()?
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

pure parse_options(words: List[Str]) -> Result[Options, Error] {
  var from = ""
  var fresh = false
  var index = 0
  while index < words.len() {
    let word = words[index]
    if word == "--from" {
      if from != "" or index + 1 >= words.len() { return Err(fail(USAGE)) }
      let stage = words[index + 1]
      if stage != "installed" and stage != "server" and stage != "desktop" {
        return Err(fail(f"--from must be installed, server or desktop, not {stage}\n{USAGE}"))
      }
      from = stage
      index += 2
    } else if word == "--fresh" {
      if fresh { return Err(fail(USAGE)) }
      fresh = true
      index += 1
    } else {
      return Err(fail(f"unknown argument: {word}\n{USAGE}"))
    }
  }
  if fresh and from != "" { return Err(fail(f"--fresh and --from cannot be combined\n{USAGE}")) }
  Ok(Options(from:, fresh:))
}

proc sha_file(path: Path) -> Result[Str, Error] {
  Ok(hash.digest_file(path, "sha256")?.hex())
}

# One digest over the named files and directory trees, in path order.
proc tree_digest(root: Path, paths: List[Str]) -> Result[Str, Error] {
  let listed = run.capture --text git -C $root ls-files -- @paths?
  if !listed.status.ok { return Err(fail(f"git ls-files failed: {listed.stderr.trim()}")) }
  var lines: List[Str] = []
  for rel in listed.stdout.lines() {
    if rel == "" { continue }
    lines += [f"{rel} {hash.digest_file(fp"{root}/{rel}", "sha256")?.hex()}\n"]
  }
  Ok(bytes.from_text((lines |> sort).join("")).sha256().hex())
}

proc check_memory() -> Result[Unit, Error] {
  let meminfo = fp"/proc/meminfo"
  if !meminfo.exists()? { return Ok(()) }
  var total = 0
  var available = 0
  for line in meminfo.read_text()?.lines() {
    let fields = line.split(":")
    if fields.len() == 2 {
      let label = fields[0]
      let value = fields[1].trim().split(" ")[0]
      if label == "MemTotal" { total = value.parse_int()? }
      if label == "MemAvailable" { available = value.parse_int()? }
    }
  }
  if total <= 0 or available <= 0 { return Ok(()) }
  let guest_kib = GUEST_MEMORY_MIB * 1024
  say(f"memory: {available / 1024} MiB available of {total / 1024} MiB; guest needs {GUEST_MEMORY_MIB} MiB")?
  if (available - guest_kib) * 4 <= total {
    return Err(fail(f"host MemAvailable would fall below 25% of MemTotal with the guest added: {available / 1024} MiB available, {total / 1024} MiB total, {GUEST_MEMORY_MIB} MiB guest"))
  }
  Ok(())
}

proc capture_text(rig: guest.Rig, command: Str, timeout_ms: Int = 300000) -> Result[Str, Error] {
  print f"vm: + {command}"
  let reply = vm.console_run(fp"{rig.work}/serial.sock", command, time.monotonic()? + timeout_ms * 1000000)?
  if reply.status != 0 {
    return Err(fail(f"exit {reply.status}: {command}\n{guest.failure_tail(reply.text)}"))
  }
  Ok(reply.text)
}

proc seal_identity(rig: guest.Rig) -> Result[Unit, Error] {
  for command in SEAL_IDENTITY { guest.must(rig, command)? }
  Ok(())
}

# Remove the checkpoint's shared identity and give this boot fresh values.
proc fresh_identity(rig: guest.Rig, stage: Str) -> Result[Unit, Error] {
  guest.must(rig, "if [ ! -s /etc/machine-id ]; then dd if=/dev/urandom status=none bs=16 count=1 | md5sum | cut -d' ' -f1 > /etc/machine-id; fi")?
  guest.must(rig, "if command -v ssh-keygen >/dev/null 2>&1 && ! ls /etc/ssh/ssh_host_*_key >/dev/null 2>&1; then mkdir -p /etc/ssh && ssh-keygen -A >/dev/null; fi")?
  let command = "printf 'machine-id %s\\n' \"$(cat /etc/machine-id 2>/dev/null)\"; for f in /etc/ssh/ssh_host_*_key.pub; do [ -f \"$f\" ] && ssh-keygen -lf \"$f\" 2>/dev/null | awk '{print \"ssh-host-key \" $2}'; done; printf 'seed %s\\n' \"$(cat /var/lib/seedrng/* 2>/dev/null | sha256sum | cut -d' ' -f1)\""
  let reply = capture_text(rig, command)?
  var found: List[Str] = []
  for line in reply.lines() {
    let trimmed = line.trim()
    if trimmed.starts_with("machine-id ") or trimmed.starts_with("ssh-host-key ") or trimmed.starts_with("seed ") {
      found += [trimmed]
    }
  }
  say(f"identity {stage}: {found.join(" | ")}")?
  Ok(())
}

proc find_checkpoint(store: Path, plan: StagePlan, arch: Str) -> Result[vm_qemu.Checkpoint?, Error] {
  let dir = fp"{store}/{plan.key}"
  if !dir.exists()? { return Ok(null) }
  let checkpoint = vm_qemu.checked_checkpoint(dir)?
  if checkpoint.name != plan.name or checkpoint.arch != arch or checkpoint.key != plan.key {
    return Err(fail(f"checkpoint {dir} does not match {plan.name} for {arch}"))
  }
  Ok(checkpoint)
}

proc admitted(store: Path, plan: StagePlan, arch: Str) -> Result[vm_qemu.Checkpoint, Error] {
  if let checkpoint = find_checkpoint(store, plan, arch)? { return Ok(checkpoint) }
  Err(fail(f"no checkpoint for {plan.name} in {store}"))
}

proc publish_checkpoint(rig: guest.Rig, store: Path, plan: StagePlan, head: Str, replace: Bool) -> Result[vm_qemu.Checkpoint, Error] {
  let final = fp"{store}/{plan.key}"
  if final.exists()? {
    let found = vm_qemu.checked_checkpoint(final)?
    if found.name != plan.name or found.arch != rig.arch or found.key != plan.key {
      return Err(fail(f"checkpoint {final} does not match {plan.name} for {rig.arch}"))
    }
    if !replace {
      say(f"checkpoint {plan.name} already published: {final}")?
      return Ok(found)
    }
  }
  store.mkdir(parents: true)?
  let staging = fp"{store}/.stage-{plan.key}-{process.current_pid()?}"
  let _ = staging.remove()
  staging.mkdir(parents: true)?
  defer { let _ = staging.remove() }
  let part = fp"{staging}/image.part"
  let converted = run.capture --text qemu-img convert -O qcow2 fp"{rig.work}/disk.qcow2" $part?
  if !converted.status.ok { return Err(fail(f"qemu-img convert failed: {converted.stderr.trim()}")) }
  let sha = hash.digest_file(part, "sha256")?.hex()
  let image = fp"{sha}.qcow2"
  part.rename(to: fp"{staging}/{image}")?
  let checkpoint = vm_qemu.Checkpoint(name: plan.name, image: image, sha256: sha, head: head, arch: rig.arch, key: plan.key, level: vm_qemu.CHECKPOINT_LEVEL, inputs: plan.inputs)
  vm_qemu.write_provenance(checkpoint, fp"{staging}/{vm_qemu.MANIFEST}")?
  fp"{staging}/{image}".chmod(0o444)?
  fp"{staging}/{vm_qemu.MANIFEST}".chmod(0o444)?
  if replace and final.exists()? { let _ = final.remove()? }
  staging.rename(to: final, overwrite: false)?
  let size = fs.stat(fp"{final}/{image}", follow_symlinks: false)?.size
  say(f"checkpoint {plan.name}: {final} ({size} bytes)")?
  Ok(checkpoint)
}

proc prepare_fresh_disk(rig: guest.Rig) -> Result[Unit, Error] {
  let base = fp"{rig.work}/base.qcow2"
  let disk = fp"{rig.work}/disk.qcow2"
  let _ = base.remove()
  let _ = disk.remove()
  let _ = fp"{rig.work}/vars.fd".remove()
  let created = run.capture --text qemu-img create -q -f qcow2 $base f"{DISK_GIB}G"?
  if !created.status.ok { return Err(fail(f"qemu-img create failed: {created.stderr.trim()}")) }
  vm.overlay(base, disk)?
  let _ = vm_qemu.prepare_vars_store(rig.firmware, rig.work)?
  Ok(())
}

proc begin_from(rig: guest.Rig, store: Path, checkpoint: vm_qemu.Checkpoint) -> Result[Unit, Error] {
  let backing = fp"{store}/{checkpoint.key}/{checkpoint.image}"
  say(f"overlay over {checkpoint.name} checkpoint {checkpoint.key}")?
  let _ = fp"{rig.work}/base.qcow2".remove()
  let _ = fp"{rig.work}/disk.qcow2".remove()
  let _ = fp"{rig.work}/vars.fd".remove()
  vm.overlay(backing, fp"{rig.work}/disk.qcow2")?
  let _ = vm_qemu.prepare_vars_store(rig.firmware, rig.work)?
  Ok(())
}

proc install_stage(rig: guest.Rig, iso: Path, store: Path, plan: StagePlan, head: Str, replace: Bool, marks: List[Str]) -> Result[List[Str], Error] {
  let started = time.monotonic()?
  check_memory()?
  guest.install(rig, iso)?
  boot(rig)?
  guest.login(rig)?
  seal_identity(rig)?
  poweroff(rig)?
  let _ = publish_checkpoint(rig, store, plan, head, replace)?
  record("install", marks, started)
}

proc server_stage(rig: guest.Rig, store: Path, plan: StagePlan, head: Str, replace: Bool, marks: List[Str]) -> Result[List[Str], Error] {
  let started = time.monotonic()?
  boot(rig)?
  guest.login(rig)?
  fresh_identity(rig, "server")?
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
      guest.must(rig, "INSTALL_MODE=server USER_NAME=josh sh /home/josh/usr/host/alpine/verify.sh server", 120000)?
      guest.must(rig, "mkdir -p /media/share && mount -t vfat -o ro /dev/vdb1 /media/share")?
    }
  }
  seal_identity(rig)?
  poweroff(rig)?
  let _ = publish_checkpoint(rig, store, plan, head, replace)?
  record("server", marks, started)
}

proc desktop_stage(rig: guest.Rig, store: Path, plan: StagePlan, head: Str, replace: Bool, marks: List[Str]) -> Result[List[Str], Error] {
  let started = time.monotonic()?
  boot(rig)?
  guest.login(rig)?
  fresh_identity(rig, "desktop")?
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
  var desktop_ok = false
  for attempt in range(2) {
    let log = if attempt == 0 { "/root/install.log" } else { "/root/install-retry.log" }
    let install_cmd = f"INSTALL_MODE=desktop USER_NAME=josh sh /home/josh/usr/host/alpine/install.sh > {log} 2>&1 || {{ cat {log}; false; }}"
    print f"vm: + {install_cmd}"
    let reply = vm.console_run(fp"{rig.work}/serial.sock", install_cmd, time.monotonic()? + 2400000 * 1000000)?
    if reply.status == 0 {
      desktop_ok = true
      if attempt > 0 { say("desktop install recovered on retry; first failure kept in /root/install.log")? }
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
  seal_identity(rig)?
  poweroff(rig)?
  let _ = publish_checkpoint(rig, store, plan, head, replace)?
  record("desktop", marks, started)
}

# Run desktop verify.sh and require exit 0. Hardware checks (VA-API
# decode) are emitted by checks() only when an Intel DRI device is
# present, so a non-Intel guest verifies everything software-side and
# reports the hardware checks as absent rather than failing them.
proc verify_desktop(rig: guest.Rig) -> Result[Unit, Error] {
  guest.must(rig, "USER_NAME=josh sh /home/josh/usr/host/alpine/verify.sh > /root/verify-desktop.log 2>&1 || { cat /root/verify-desktop.log; false; }", 600000)?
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
  fresh_identity(rig, "graphical")?
  verify_desktop(rig)?
  guest.must(rig, "modprobe usbhid && modprobe hid_generic")?
  guest.must(rig, "for i in $(seq 90); do tr -s ' ' < /dev/vcs1 | sed 's/ *$//' | grep -q 'login:$' && break; sleep 1; done; tr -s ' ' < /dev/vcs1 | sed 's/ *$//' | grep -q 'login:$'", 120000)?
  var logged_in = false
  for attempt in range(3) {
    type_tty1(rig, "josh", "Password:")?
    time.sleep(1s)?
    for _ in range(3) {
      vm.qmp_run(fp"{rig.work}/qmp.sock", vm_qemu.type_steps(USER_PW + "\n")?, 30000)?
      time.sleep(2s)?
      if guest.run_code(rig, "pidof dwl >/dev/null")? == 0 { break }
      # Still at the password prompt: the line was not consumed; retype.
      if guest.run_code(rig, "tr -s ' ' < /dev/vcs1 | sed 's/ *$//' | grep -q 'Password:$'")? != 0 { break }
    }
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
  for stale in ["share/answers", "share/setup.sh", "base.qcow2", "disk.qcow2", "vars.fd", "desktop.ppm", "failure.ppm", "qemu.log", "console.log", "serial.sock", "qmp.sock"] {
    let _ = fp"{rig.work}/{stale}".remove()
  }
  fp"{here}/../vm/answers".copy(to: fp"{rig.work}/share/answers")?
  fp"{root}/host/setup.sh".copy(to: fp"{rig.work}/share/setup.sh")?
  Ok(())
}

proc main() -> Result[Int, Error] {
  defer { let _ = stop_running() }
  let options = parse_options(args)?
  let here = path.absolute(process.script_path()?)?.parent()
  let arch_env = (env.get("VM_ARCH") ?? "").trim()
  let arch = if arch_env == "" { vm.host_target()?.arch } else { arch_env }
  let target = vm.qemu_target(system.uname()?.sysname, arch)?
  let root = fp"{here}/../../..".resolve()?
  let work = fp"{root}/.work/vm-{arch}"
  let config = vm.qemu_config(target)?
  let firmware = vm.firmware(config)?
  let started = time.monotonic()?
  let rig = guest.Rig(work: work, arch: arch, config: config, firmware: firmware, mirror: "", root_password: ROOT_PW,
                      user_password: USER_PW, nic: guest.NIC, devices: DESKTOP_DEVICES)
  let status = run.capture --text git -C $root status --porcelain?
  if status.stdout.trim() != "" { return Err(fail("commit changes first; the VM provisions HEAD")) }
  let iso = guest.ensure_iso(rig)?
  setup_work(rig, here)?
  let head = (run.text git -C $root rev-parse "HEAD"?).trim()
  let usr_sha = bytes.from_text(f"{head}\n").sha256().hex()
  let store_env = (env.get("VM_CHECKPOINT_STORE") ?? "").trim()
  let store = if store_env == "" { fp"{root}/.work/tmp/vm-checkpoints" } else { fp"{store_env}" }
  let answers_sha = sha_file(fp"{root}/host/alpine/vm/answers")?
  let driver_sha = tree_digest(root, DRIVER_FILES)?
  let qemu_sha = sha_file(config.qemu)?
  let code_sha = sha_file(firmware.code)?
  let vars_sha = sha_file(firmware.vars)?
  let iso_sha = sha_file(iso)?
  var installed_inputs: Map[Str] = {}
  installed_inputs["answers"] = answers_sha
  installed_inputs["installer"] = sha_file(fp"{root}/host/setup.sh")?
  installed_inputs["driver"] = driver_sha
  installed_inputs["usr"] = usr_sha
  installed_inputs["iso"] = iso_sha
  installed_inputs["qemu"] = qemu_sha
  installed_inputs["firmware.code"] = code_sha
  installed_inputs["firmware.vars"] = vars_sha
  let installed_key = vm_qemu.checkpoint_key("installed", arch, installed_inputs)?
  let installed = StagePlan(name: "installed", key: installed_key, inputs: installed_inputs)
  let sync_sha = tree_digest(root, SYNC_FILES)?
  let dotfiles_sha = tree_digest(root, DOTFILE_FILES)?
  var server_inputs: Map[Str] = {}
  server_inputs["base"] = installed_key
  server_inputs["answers"] = answers_sha
  server_inputs["driver"] = driver_sha
  server_inputs["usr"] = usr_sha
  server_inputs["provision"] = tree_digest(root, SERVER_FILES + [f"host/alpine/packages-{arch}.txt"])?
  server_inputs["sync"] = sync_sha
  server_inputs["dotfiles"] = dotfiles_sha
  server_inputs["qemu"] = qemu_sha
  server_inputs["firmware.code"] = code_sha
  server_inputs["firmware.vars"] = vars_sha
  let server_key = vm_qemu.checkpoint_key("server", arch, server_inputs)?
  let server = StagePlan(name: "server", key: server_key, inputs: server_inputs)
  var desktop_inputs: Map[Str] = {}
  desktop_inputs["base"] = server_key
  desktop_inputs["answers"] = answers_sha
  desktop_inputs["driver"] = driver_sha
  desktop_inputs["usr"] = usr_sha
  desktop_inputs["provision"] = tree_digest(root, SERVER_FILES + DESKTOP_FILES + [f"host/alpine/packages-{arch}.txt"])?
  desktop_inputs["sync"] = sync_sha
  desktop_inputs["dotfiles"] = dotfiles_sha
  desktop_inputs["qemu"] = qemu_sha
  desktop_inputs["firmware.code"] = code_sha
  desktop_inputs["firmware.vars"] = vars_sha
  let desktop_key = vm_qemu.checkpoint_key("desktop", arch, desktop_inputs)?
  let desktop = StagePlan(name: "desktop", key: desktop_key, inputs: desktop_inputs)
  var start = "fresh"
  var selected: vm_qemu.Checkpoint? = null
  if options.fresh {
    start = "fresh"
  } else if options.from != "" {
    start = options.from
    let plan = if options.from == "installed" { installed } else if options.from == "server" { server } else { desktop }
    if let checkpoint = find_checkpoint(store, plan, arch)? {
      selected = checkpoint
    } else {
      return Err(fail(f"no matching {options.from} checkpoint in {store}; run without --from or with --fresh first"))
    }
  } else {
    var best_mtime = -1
    var best_rank = -1
    for plan in [installed, server, desktop] {
      if let checkpoint = find_checkpoint(store, plan, arch)? {
        let rank = if plan.name == "installed" { 0 } else if plan.name == "server" { 1 } else { 2 }
        let mtime = fs.stat(fp"{store}/{plan.key}", follow_symlinks: false)?.mtime_ns
        if mtime > best_mtime or (mtime == best_mtime and rank > best_rank) {
          best_mtime = mtime
          best_rank = rank
          selected = checkpoint
          start = plan.name
        }
      }
    }
  }
  if start != "fresh" {
    if let checkpoint = selected {
      begin_from(rig, store, checkpoint)?
    } else {
      return Err(fail(f"no {start} checkpoint was selected"))
    }
  }
  var marks: List[Str] = []
  if start == "fresh" {
    prepare_fresh_disk(rig)?
    marks = install_stage(rig, iso, store, installed, head, options.fresh, marks)?
    let checkpoint = admitted(store, installed, arch)?
    begin_from(rig, store, checkpoint)?
  }
  if start == "fresh" or start == "installed" {
    marks = server_stage(rig, store, server, head, options.fresh, marks)?
    let checkpoint = admitted(store, server, arch)?
    begin_from(rig, store, checkpoint)?
  }
  if start != "desktop" {
    marks = desktop_stage(rig, store, desktop, head, options.fresh, marks)?
    let checkpoint = admitted(store, desktop, arch)?
    begin_from(rig, store, checkpoint)?
  }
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
