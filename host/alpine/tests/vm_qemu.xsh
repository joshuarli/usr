##! Alpine guest argv, checkpoint provenance, typing and screenshots on top of
##! Buildlib's shared vm module. Headless, native-accelerated where available.

use vmlib.vm

## A fresh, zero-filled UEFI variable store: 64 MiB for aarch64 virt and the
## template size for x86_64 q35, so no stale boot entries override `-boot
## order`. The template is never written.
export proc prepare_vars_store(firmware: vm.Firmware, work: Path) -> Result[Path, Error] {
  let dest = fp"{work}/vars.fd"
  let count = if "x86_64" in firmware.code.display() {
    firmware.vars.metadata()?.size / 1024
  } else {
    65536
  }
  let out = "of=" + dest.display()
  let blocks = f"count={count}"
  let made = run.capture --text dd if=/dev/zero $out bs=1024 $blocks status=none?
  if !made.status.ok { return Err(vm.VmError.HostUnsupported("could not synthesize the UEFI vars store")) }
  dest
}

## The full QEMU argv for one boot: install disk, share drive, serial console
## socket and log, QMP socket, headless display. Extra drives go last.
export proc qemu_command_argv(
  config: vm.QemuConfig,
  firmware: vm.Firmware,
  vars_store: Path,
  disk: Path,
  share: Path,
  serial_socket: Path,
  console_log: Path,
  qmp_socket: Path,
  extra: List[Str] = [],
) -> Result[List[Str], Error] {
  let target = config.target
  let cpu = if target.arch == "x86_64" and !("+invtsc" in target.cpu) { f"{target.cpu},+invtsc" } else { target.cpu }
  let serial = vm.console_argv(serial_socket, console_log)?
  [
    config.qemu.display(),
    "-M", target.machine,
    @target.machine_args,
    "-cpu", cpu,
    "-m", "4096",
    "-smp", "4",
    "-drive", f"if=pflash,format=raw,unit=0,readonly=on,file={vm.qemu_option_value(firmware.code.display())}",
    "-drive", f"if=pflash,format=raw,unit=1,file={vm.qemu_option_value(vars_store.display())}",
    "-drive", f"file={disk},if=virtio",
    "-drive", f"file=fat:ro:{share},format=raw,if=virtio,readonly=on",
    "-nic", "user,model=virtio-net-pci",
    "-device", "virtio-gpu-pci",
    "-device", "qemu-xhci",
    "-device", "usb-kbd",
    "-display", "none",
    @serial,
    "-qmp", f"unix:{vm.qemu_option_value(qmp_socket.display())},server=on,wait=off",
  ].extend(extra)
}

## The disk image that backs one journey run, plus the provenance that
## binds it to the checkpoint that produced it.
export type Checkpoint = {name: Str, image: Path, sha256: Str, head: Str, arch: Str}

## Write the checkpoint provenance next to the image: name, SHA-256 of the
## image, the git HEAD it was built from, and the architecture.
export proc write_provenance(checkpoint: Checkpoint, file: Path) -> Result[Unit, Error] {
  file.write(f"""name={checkpoint.name}
sha256={checkpoint.sha256}
head={checkpoint.head}
arch={checkpoint.arch}
""")?
  Ok()
}

## Read checkpoint provenance written by write_provenance.
export proc read_provenance(file: Path) -> Result[Checkpoint, Error] {
  var values: Map[Str] = {}
  for line in file.read_text()?.lines() {
    let parts = line.split("=", maxsplit: 1)
    if parts.len() == 2 { values[parts[0]] = parts[1] }
  }
  Ok(Checkpoint(
    name: values.get("name") ?? "",
    image: fp"{values.get("image") ?? ""}",
    sha256: values.get("sha256") ?? "",
    head: values.get("head") ?? "",
    arch: values.get("arch") ?? "",
  ))
}

## QMP key code for one character of typed text; `shift` for uppercase.
export pure qcode_of(ch: Str) -> Result[Str, Error] {
  match ch {
    "a" => Ok("a"), "b" => Ok("b"), "c" => Ok("c"), "d" => Ok("d"), "e" => Ok("e"),
    "f" => Ok("f"), "g" => Ok("g"), "h" => Ok("h"), "i" => Ok("i"), "j" => Ok("j"),
    "k" => Ok("k"), "l" => Ok("l"), "m" => Ok("m"), "n" => Ok("n"), "o" => Ok("o"),
    "p" => Ok("p"), "q" => Ok("q"), "r" => Ok("r"), "s" => Ok("s"), "t" => Ok("t"),
    "u" => Ok("u"), "v" => Ok("v"), "w" => Ok("w"), "x" => Ok("x"), "y" => Ok("y"),
    "z" => Ok("z"), "1" => Ok("1"), "2" => Ok("2"), "3" => Ok("3"), "4" => Ok("4"),
    "5" => Ok("5"), "6" => Ok("6"), "7" => Ok("7"), "8" => Ok("8"), "9" => Ok("9"),
    "0" => Ok("0"), "-" => Ok("minus"), "=" => Ok("equal"), "[" => Ok("bracket_left"),
    "]" => Ok("bracket_right"), "\\" => Ok("backslash"), ";" => Ok("semicolon"),
    "'" => Ok("apostrophe"), "," => Ok("comma"), "." => Ok("dot"), "/" => Ok("slash"),
    " " => Ok("spc"), "\t" => Ok("tab"), "\n" => Ok("ret"),
    else => Err(vm.QmpError.Protocol(f"no qcode for character {ch}")),
  }
}

pure lower_of(ch: Str) -> Str {
  match ch {
    "A" => "a", "B" => "b", "C" => "c", "D" => "d", "E" => "e", "F" => "f",
    "G" => "g", "H" => "h", "I" => "i", "J" => "j", "K" => "k", "L" => "l",
    "M" => "m", "N" => "n", "O" => "o", "P" => "p", "Q" => "q", "R" => "r",
    "S" => "s", "T" => "t", "U" => "u", "V" => "v", "W" => "w", "X" => "x",
    "Y" => "y", "Z" => "z", else => "",
  }
}

## Steps to type one string on the guest keyboard with QMP send-key, holding
## shift for capitals. input-send-event needs a bound guest input device and
## silently drops keys on some guests.
export proc type_steps(text: Str) -> Result[List[vm.QmpStep], Error] {
  var steps: List[vm.QmpStep] = []
  for index in range(text.count_chars()) {
    let ch = text[index..index + 1]
    let lower = lower_of(ch)
    let shifted = lower != ""
    let code = qcode_of(if shifted { lower } else { ch })?
    let keys = if shifted { [{type: "qcode", data: "shift"}, {type: "qcode", data: code}] } else { [{type: "qcode", data: code}] }
    steps += [.QmpExecute("send-key", json.encode({keys: keys})?, vm.QmpMutation)]
    steps += [.QmpDelay(120)]
  }
  Ok(steps)
}

## Capture a guest screenshot through QMP.
export proc screendump(socket: Path, output: Path, timeout_ms: Int = 30000) -> Result[Unit, Error] {
  vm.qmp_run(socket, [.QmpExecute("screendump", json.encode({filename: output.display()})?, vm.QmpReadOnly)], timeout_ms)
}
