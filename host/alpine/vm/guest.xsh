##! Drive a disposable Alpine guest over its serial console: install Alpine on a blank disk, log in, run commands, power off.

use vmlib.vm
use vm_qemu

## Why the guest did not do what was asked.
export error GuestError = Failed(message: Str)

## One guest. WORK holds its disk, its logs and the files it can read at /media/share. MIRROR replaces the bootstrap's own package mirror unless it is empty. NIC is QEMU's description of its network card, DEVICES more arguments for QEMU. Without FIRMWARE the machine starts from its BIOS.
export type Rig = {work: Path, arch: Str, config: vm.QemuConfig, firmware: vm.Firmware?, mirror: Str, root_password: Str, user_password: Str, nic: Str, devices: List[Str]}

## Where Alpine's packages and releases come from.
export const MIRROR = "https://dl-cdn.alpinelinux.org/alpine"
## The network card of a guest that only needs to reach the internet.
export const NIC = "user,model=virtio-net-pci"
## The network card of a guest that must reach nothing: it gets an address, and every connection it opens fails.
export const OFFLINE_NIC = "user,model=virtio-net-pci,restrict=on"
const RELEASE = "3.24.3"

pure failed(message: Str) -> Error {
  GuestError.Failed(message)
}

## The installer image, below the mirror's address.
export pure iso_path(arch: Str) -> Str {
  f"v3.24/releases/{arch}/alpine-virt-{RELEASE}-{arch}.iso"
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

## The guest console, read once per poll: one bounded read, no subprocess.
export proc console_text(rig: Rig) -> Result[Str, Error] {
  let file = fp"{rig.work}/console.log"
  if !file.exists()? { return Ok("") }
  Ok(lossy_text(file.read_bytes()?))
}

## Wait until PATTERN appears in the console after OFFSET chars, or the
## deadline passes. Polls the file directly; the serial chardev appends it.
export proc wait_for(rig: Rig, offset: Int, pattern: Str, timeout_ms: Int) -> Result[Int, Error] {
  let deadline = time.monotonic()? + timeout_ms * 1000000
  while time.monotonic()? < deadline {
    let text = console_text(rig)?
    if text.count_chars() > offset and pattern in text[offset..] { return Ok(text.count_chars()) }
    time.sleep(100ms)?
  }
  Err(failed(f"timed out waiting for: {pattern}"))
}

## Send one line to the guest through the serial console socket.
export proc send(rig: Rig, line: Str) -> Result[Unit, Error] {
  vm.console_send(fp"{rig.work}/serial.sock", line + "\r")?
  Ok()
}

## The last 4000 characters of a failed guest command's console output.
export proc failure_tail(text: Str) -> Str {
  let tail = text.trim()
  if tail.count_chars() > 4000 { tail[tail.count_chars() - 4000..] } else { tail }
}

## Run a guest command and require exit 0, echoing the command first.
export proc must(rig: Rig, command: Str, timeout_ms: Int = 300000) -> Result[Unit, Error] {
  print f"vm: + {command}"
  let reply = vm.console_run(fp"{rig.work}/serial.sock", command, time.monotonic()? + timeout_ms * 1000000)?
  if reply.status != 0 {
    return Err(failed(f"exit {reply.status}: {command}\n{failure_tail(reply.text)}"))
  }
  Ok()
}

## Run a guest command and return its exit code.
export proc run_code(rig: Rig, command: Str, timeout_ms: Int = 300000) -> Result[Int, Error] {
  let reply = vm.console_run(fp"{rig.work}/serial.sock", command, time.monotonic()? + timeout_ms * 1000000)?
  Ok(reply.status)
}

## Start the guest, and return at once.
export proc start(rig: Rig, extra: List[Str] = []) -> Result[vm.Guest, Error] {
  let serial_socket = fp"{rig.work}/serial.sock"
  let qmp_socket = fp"{rig.work}/qmp.sock"
  let console_log = fp"{rig.work}/console.log"
  let argv = vm_qemu.qemu_command_argv(rig.config, rig.firmware, fp"{rig.work}/vars.fd", fp"{rig.work}/disk.qcow2",
                                       fp"{rig.work}/share", serial_socket, console_log, qmp_socket, rig.nic, rig.devices + extra)?
  let _ = serial_socket.remove()
  let _ = qmp_socket.remove()
  vm.start(rig.config.qemu, argv, console_log, fp"{rig.work}/qemu.log")
}

## Boot the guest and wait for its login prompt.
export proc boot(rig: Rig, extra: List[Str] = [], timeout_ms: Int = 180000) -> Result[vm.Guest, Error] {
  let console_log = fp"{rig.work}/console.log"
  let guest = start(rig, extra)?
  errdefer { let _ = vm.stop(guest) }
  let started = time.monotonic()?
  match vm.watch(guest, "login:", [], started, started + timeout_ms * 1000000) {
    Ok(_) => Ok(guest),
    Err(vm.VmError.Deadline {phase: _}) => Err(failed("timed out waiting for: login:")),
    Err(vm.VmError.Exited {..}) => Err(failed(f"QEMU exited before login: {vm.qemu_log_text(console_log, fp"{rig.work}/qemu.log")?.trim()}")),
    Err(failure) => Err(failure),
  }
}

## Wait for one of the outcomes, returning its index, or -1 on deadline.
export proc wait_outcome(rig: Rig, offset: Int, outcomes: List[Str], timeout_ms: Int) -> Result[Int, Error] {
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

## Log in as root.
export proc login(rig: Rig) -> Result[Unit, Error] {
  for _ in range(3) {
    let offset = console_text(rig)?.count_chars()
    send(rig, "root")?
    let first = wait_outcome(rig, offset, ["Password:", "~#", "# "], 30000)?
    if first == 0 {
      send(rig, rig.root_password)?
      let second = wait_outcome(rig, offset, ["Login incorrect", "~#", "# "], 30000)?
      if second == 0 { continue }
      if second < 0 { return Err(failed("login timed out after the password")) }
    } else if first < 0 {
      return Err(failed("login timed out waiting for a prompt"))
    }
    time.sleep(1s)?
    send(rig, "stty -echo; echo QUIET$?")?
    let _ = wait_for(rig, offset, "QUIET0", 30000)?
    let ready_offset = console_text(rig)?.count_chars()
    send(rig, "PS1='VM# '; dmesg -n 1")?
    let _ = wait_for(rig, ready_offset, "VM# ", 30000)?
    return Ok(())
  }
  Err(failed("login failed after three attempts"))
}

## Power the guest off from inside and wait until QEMU has ended.
export proc poweroff(rig: Rig, guest: vm.Guest) -> Result[Unit, Error] {
  send(rig, "poweroff")?
  match vm.wait_exit(guest, time.monotonic()? + 120000000000) {
    Ok(_) => {}
    Err(vm.VmError.Deadline {phase: _}) => return Err(failed("vm did not power off")),
    Err(failure) => return Err(failure),
  }
  vm.stop(guest)
}

## Make the share readable at /media/share. It is the second virtio disk, or the first when the install disk is not one.
export proc mount_share(rig: Rig) -> Result[Unit, Error] {
  let disk = if rig.config.target.block_device == "ide-hd" { "vda" } else { "vdb" }
  must(rig, f"mkdir -p /media/share && mount -t vfat -o ro /dev/{disk}1 /media/share")
}

## The install boot: pipe the public bootstrap itself from the share drive,
## exactly as `wget -O - ... | sh` would, with INSTALL_DISK set, on a guest
## booted from the installer image ISO. PREPARE runs first, after the share is mounted. The confirmation prompt and
## setup-alpine's password prompts are answered from the console. INSTALLER replaces the bootstrap.
export proc install(rig: Rig, iso: Path, prepare: List[Str] = [], installer: Str = "", timeout_ms: Int = 900000, restarting: Bool = false) -> Result[Unit, Error] {
  # A BIOS takes a virtio disc for a second hard disk and does not try it.
  let disc = if rig.firmware == null { ["-cdrom", iso.display()] } else { ["-drive", f"file={vm.qemu_option_value(iso.display())},if=virtio,media=cdrom,readonly=on"] }
  let guest = boot(rig, disc + ["-boot", "order=d"], timeout_ms:)?
  errdefer { let _ = vm.stop(guest) }
  login(rig)?
  mount_share(rig)?
  for command in prepare { must(rig, command)? }
  let offset = console_text(rig)?.count_chars()
  let repository = if rig.mirror == "" { MIRROR } else { rig.mirror }
  let command = if installer == "" {
    f"ROOTFS=xfs MKFS_OPTS_ROOT='-m reflink=1' APKREPOSOPTS='{repository}/edge/main {repository}/edge/community' DISKOPTS='-m sys -k stable /dev/vda' ERASE_DISKS=/dev/vda setup-alpine -f /media/share/answers"
  } else { installer }
  send(rig, f"{command}; echo SETUP=$?:")?
  var answered = 0
  var confirmed = false
  var key_answered = false
  let deadline = time.monotonic()? + timeout_ms * 1000000
  while time.monotonic()? < deadline {
    let tail = console_text(rig)?[offset..]
    if "SETUP=0:" in tail { return if restarting { Ok(()) } else { poweroff(rig, guest) } }
    if restarting and "recorded the installed boundary" in tail { return Ok(()) }
    if "SETUP=" in tail { return Err(failed("setup.sh install failed")) }
    if "Install Alpine to /dev/vda" in tail and !confirmed {
      send(rig, "y")?
      confirmed = true
    }
    let prompts = tail.split("New password:").len() + tail.split("Retype password:").len() - 2
    if prompts > answered {
      answered = prompts
      time.sleep(300ms)?
      send(rig, if answered <= 2 { rig.root_password } else { rig.user_password })?
    }
    if !key_answered and "ssh key or URL" in tail {
      send(rig, "none")?
      key_answered = true
    }
    time.sleep(200ms)?
  }
  Err(failed("setup.sh install timed out"))
}

## The install boot whose setup.sh records the installed boundary and restarts itself; returns the still-running guest.
export proc install_restarting(rig: Rig, iso: Path, installer: Str, prepare: List[Str] = [], timeout_ms: Int = 900000) -> Result[vm.Guest, Error] {
  let disc = if rig.firmware == null { ["-cdrom", iso.display()] } else { ["-drive", f"file={vm.qemu_option_value(iso.display())},if=virtio,media=cdrom,readonly=on"] }
  let guest = boot(rig, disc + ["-boot", "once=d,order=c"], timeout_ms)?
  errdefer { let _ = vm.stop(guest) }
  login(rig)?
  mount_share(rig)?
  for command in prepare { must(rig, command)? }
  let offset = console_text(rig)?.count_chars()
  send(rig, f"{installer}; echo SETUP=$?:")?
  var answered = 0
  var confirmed = false
  var key_answered = false
  let deadline = time.monotonic()? + timeout_ms * 1000000
  while time.monotonic()? < deadline {
    let tail = console_text(rig)?[offset..]
    if "recorded the installed boundary" in tail { return Ok(guest) }
    if "SETUP=" in tail { return Err(failed("setup.sh install failed")) }
    if "Install Alpine to /dev/vda" in tail and !confirmed {
      send(rig, "y")?
      confirmed = true
    }
    let prompts = tail.split("New password:").len() + tail.split("Retype password:").len() - 2
    if prompts > answered {
      answered = prompts
      time.sleep(300ms)?
      send(rig, if answered <= 2 { rig.root_password } else { rig.user_password })?
    }
    if !key_answered and "ssh key or URL" in tail {
      send(rig, "none")?
      key_answered = true
    }
    time.sleep(200ms)?
  }
  Err(failed("setup.sh install timed out"))
}

## The installer image in the rig's work directory, downloaded and checksum-verified when it is not there.
export proc ensure_iso(rig: Rig) -> Result[Path, Error] {
  rig.work.mkdir(parents: true)?
  let name = fp"{iso_path(rig.arch)}".name()
  let iso = fp"{rig.work}/{name}"
  if iso.exists()? { return Ok(iso) }
  let address = f"{MIRROR}/{iso_path(rig.arch)}"
  let download = run.capture --text curl -fsS -o fp"{iso.display()}.part" $address?
  if !download.status.ok { return Err(failed("ISO download failed")) }
  let sums = run.capture --text curl -fsS -o fp"{rig.work}/iso.sha256" f"{address}.sha256"?
  if !sums.status.ok { return Err(failed("ISO checksum download failed")) }
  let check = run.capture --text sh -c f"cd '{rig.work}' && sed 's/{name}$/{name}.part/' iso.sha256 | if command -v sha256sum >/dev/null 2>&1; then sha256sum -c -; else shasum -a 256 -c -; fi"?
  if !check.status.ok { return Err(failed("ISO checksum mismatch")) }
  fp"{iso.display()}.part".rename(to: iso)?
  Ok(iso)
}
