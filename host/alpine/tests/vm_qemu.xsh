##! QEMU targets, argv construction, firmware discovery and disk checkpoints
##! for the Alpine VM journey. Headless, native-accelerated where available.

use vm_qmp

## The host half of a QEMU invocation: machine, accelerator, CPU, block
## device and display. Mirrors the shell supervisor's selection.
export type QemuTarget = {
  arch: Str,
  qemu_name: Str,
  machine: Str,
  accel: Str,
  cpu: Str,
  block_device: Str,
}

## The host executable and target used by a QEMU invocation.
export type QemuConfig = {qemu: Path, target: QemuTarget}

## The VM setup refusal: no target for the host, or missing firmware.
export error VmError = Target(message: Str) | Refusal(message: Str)

## The QEMU target for a host: the guest is the host's architecture, so it
## runs under HVF on macOS and KVM on Linux; TCG only as a fallback.
export pure qemu_target(os: Str, arch: Str) -> Result[QemuTarget, Error> {
  if os == "Darwin" and arch == "aarch64" {
    return {arch, qemu_name: "qemu-system-aarch64", machine: "virt", accel: "-accel hvf", cpu: "host", block_device: "virtio-blk-device"}
  }
  if os == "Linux" and arch == "aarch64" {
    return {arch, qemu_name: "qemu-system-aarch64", machine: "virt", accel: "-accel kvm", cpu: "host", block_device: "virtio-blk-device"}
  }
  if os == "Linux" and arch == "x86_64" {
    return {arch, qemu_name: "qemu-system-x86_64", machine: "q35", accel: "-accel kvm", cpu: "host,+invtsc", block_device: "virtio-blk-pci"}
  }
  if arch == "aarch64" {
    return {arch, qemu_name: "qemu-system-aarch64", machine: "virt", accel: "-accel tcg", cpu: "max", block_device: "virtio-blk-device"}
  }
  if arch == "x86_64" {
    return {arch, qemu_name: "qemu-system-x86_64", machine: "q35", accel: "-accel tcg", cpu: "max,+invtsc", block_device: "virtio-blk-pci"}
  }
  Err(VmError.Target(f"no QEMU target for {os} {arch}"))
}

## The running host's QEMU target.
export proc host_qemu_target() -> Result[QemuTarget, Error> {
  let os = system.uname()?
  let arch = match os.machine {
    "arm64" | "aarch64" => "aarch64",
    "amd64" | "x86_64" => "x86_64",
    other => other,
  }
  qemu_target(os.sysname, arch)
}

## Resolve only the documented host-side QEMU configuration surface.
export proc qemu_config(target: QemuTarget) -> Result[QemuConfig, Error> {
  let raw_qemu = (env.get(f"QEMU_SYSTEM_{target.arch.upper()}") ?? "").trim()
  let qemu = if raw_qemu == "" { process.which(target.qemu_name)? } else { fp"{raw_qemu}" }
  {qemu, target}
}

## UEFI firmware: the code image and the variable store template.
export type QemuFirmware = {code: Path, vars: Path}

## Find the UEFI code image and variable store template for the target.
export proc qemu_firmware(value: QemuConfig) -> Result[QemuFirmware, Error> {
  let share = fp"{value.qemu.parent.parent}/share/qemu"
  let code = if value.target.arch == "aarch64" { fp"{share}/edk2-aarch64-code.fd" } else { fp"{share}/edk2-x86_64-code.fd" }
  if !(code.exists()? and code.is_file()?) {
    return Err(VmError.Refusal(f"QEMU UEFI firmware is missing: {code}"))
  }
  let vars = if value.target.arch == "aarch64" {
    fp"{share}/edk2-aarch64-vars.fd"
  } else {
    fp"{share}/edk2-i386-vars.fd"
  }
  if value.target.arch != "aarch64" and !(vars.exists()? and vars.is_file()?) {
    return Err(VmError.Refusal(f"QEMU UEFI firmware is missing: {vars}"))
  }
  {code, vars}
}

## Copy the variable store template for one run, or synthesize the
## zero-filled aarch64 store. The template is never written by QEMU.
export proc prepare_vars_store(firmware: QemuFirmware, work: Path) -> Result[Path, Error> {
  let dest = fp"{work}/vars.fd"
  if firmware.vars.exists()? {
    firmware.vars.copy(to: dest)?
  } else {
    let out = "of=" + dest.display()
    let made = run.capture --text dd if=/dev/zero $out bs=1048576 count=64 status=none?
    if !made.status.ok { return Err(VmError.Refusal("could not synthesize the UEFI vars store")) }
  }
  dest
}

pure qemu_option_value(text: Str) -> Str {
  text.replace(",", with: ",,")
}

## The firmware flash drives. The variable store opens writable on a fresh
## copy of the template, so the template itself stays unwritten.
export pure firmware_argv(firmware: QemuFirmware) -> List[Str] {
  [
    "-drive", f"if=pflash,format=raw,unit=0,readonly=on,file={qemu_option_value(firmware.code.display())}",
    "-drive", f"if=pflash,format=raw,unit=1,file={qemu_option_value(firmware.vars.display())}",
  ]
}

## The full QEMU argv for one boot: install disk, share drive, serial
## console socket, QMP socket, headless display. Extra drives go last.
export pure qemu_command_argv(
  value: QemuConfig,
  firmware: QemuFirmware,
  vars_store: Path,
  disk: Path,
  share: Path,
  serial_socket: Path,
  qmp_socket: Path,
  extra: List[Str] = [],
) -> List[Str] {
  let target = value.target
  [
    value.qemu.display(),
    "-M", target.machine,
    @target.accel.split(" "),
    "-cpu", target.cpu,
    "-m", "4096",
    "-smp", "4",
    "-drive", f"if=pflash,format=raw,unit=0,readonly=on,file={qemu_option_value(firmware.code.display())}",
    "-drive", f"if=pflash,format=raw,unit=1,file={qemu_option_value(vars_store.display())}",
    "-drive", f"file={disk},if=virtio",
    "-drive", f"file=fat:ro:{share},format=raw,if=virtio,readonly=on",
    "-nic", "user,model=virtio-net-pci",
    "-device", "virtio-gpu-pci",
    "-device", "qemu-xhci",
    "-device", "usb-kbd",
    "-display", "none",
    "-serial", f"unix:{serial_socket},server=on,wait=off",
    "-qmp", f"unix:{qmp_socket},server=on,wait=off",
    "-pidfile", f"{vars_store.parent()}/qemu.pid",
    "-daemonize",
    "-D", f"{vars_store.parent()}/qemu.log",
  ].extend(extra)
}

## The disk image that backs one journey run, plus the provenance that
## binds it to the checkpoint that produced it.
export type Checkpoint = {name: Str, image: Path, sha256: Str, head: Str, arch: Str}

## Write the checkpoint provenance next to the image: name, SHA-256 of the
## image, the git HEAD it was built from, and the architecture.
export proc write_provenance(checkpoint: Checkpoint, file: Path) -> Result[Unit, Error> {
  file.write(f"""name={checkpoint.name}
sha256={checkpoint.sha256}
head={checkpoint.head}
arch={checkpoint.arch}
""")?
  Ok()
}

## Read checkpoint provenance written by write_provenance.
export proc read_provenance(file: Path) -> Result[Checkpoint, Error> {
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

## A disposable writable overlay over an immutable checkpoint: a qcow2
## overlay whose backing file is the checkpoint image.
export pure overlay_argv(overlay: Path, checkpoint: Checkpoint) -> List[Str] {
  ["-drive", f"file={overlay},if=virtio"]
}
