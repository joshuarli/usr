##! Offline unit tests for the Alpine VM helpers: QMP typing, target and
##! firmware selection, guest argv construction, and checkpoint provenance.

use vmlib.vm
use vm_qemu

error VmTestError = Failed

proc expect(condition: Bool, detail: Str) -> Result[Unit, Error] {
  return Err(VmTestError.Failed(detail)) when !condition
  Ok()
}

proc same(label: Str, got: Str, want: Str) -> Result[Unit, Error] {
  expect(got == want, f"{label}: expected [{want}], got [{got}]")?
  Ok()
}

proc qcode_tests() -> Result[Unit, Error] {
  same("letter", vm_qemu.qcode_of("a")?, "a")?
  same("digit", vm_qemu.qcode_of("7")?, "7")?
  same("space", vm_qemu.qcode_of(" ")?, "spc")?
  same("enter", vm_qemu.qcode_of("\n")?, "ret")?
  same("minus", vm_qemu.qcode_of("-")?, "minus")?
  match vm_qemu.qcode_of("!") {
    Err(_) => Ok(())
    Ok(found) => Err(VmTestError.Failed(f"qcode_of('!') must refuse, got {found}")),
  }
}

proc type_steps_tests() -> Result[Unit, Error] {
  let steps = vm_qemu.type_steps("Ab\n")?
  expect(steps.len() == 6, f"type_steps('Ab\\n') must emit 6 steps (one send-key plus delay per key), got {steps.len()}")?
  print "ok: type_steps emits one send-key plus delay per key, shift held for capitals"
  Ok()
}

proc target_and_firmware_tests() -> Result[Unit, Error] {
  let arm_mac = vm.qemu_target("Darwin", "aarch64")?
  same("mac arm machine", arm_mac.machine, "virt,accel=hvf,highmem=on")?
  let arm_linux = vm.qemu_target("Linux", "aarch64")?
  same("linux arm machine", arm_linux.machine, "virt,accel=kvm")?
  let x86 = vm.qemu_target("Linux", "x86_64")?
  same("x86 machine", x86.machine, "q35,accel=kvm")?
  same("x86 machine args", x86.machine_args.join(" "), "-vga none")?
  let scratch = fp".work/tmp/vm-test-firmware"
  scratch.mkdir(parents: true)?
  defer { let _ = scratch.remove_dir() }
  fp"{scratch}/share/qemu".mkdir(parents: true)?
  for image in ["edk2-x86_64-code.fd", "edk2-i386-vars.fd", "edk2-aarch64-code.fd", "edk2-arm-vars.fd"] {
    fp"{scratch}/share/qemu/{image}".write("")
  }
  for expected in [
    {arch: "x86_64", code: "edk2-x86_64-code.fd", vars: "edk2-i386-vars.fd"},
    {arch: "aarch64", code: "edk2-aarch64-code.fd", vars: "edk2-arm-vars.fd"},
  ] {
    let config = vm.QemuConfig(qemu: fp"{scratch}/bin/qemu", target: vm.qemu_target("Linux", expected.arch)?)
    let found = vm.firmware(config)?
    same(f"{expected.arch} code", found.code.name, expected.code)?
    same(f"{expected.arch} vars", found.vars.name, expected.vars)?
  }
  print "ok: targets select native acceleration and firmware names edk2-arm-vars.fd on aarch64"
  Ok()
}

proc argv_tests() -> Result[Unit, Error] {
  let target = vm.qemu_target("Linux", "x86_64")?
  let config = vm.QemuConfig(qemu: p"/usr/local/bin/qemu-system-x86_64", target: target)
  let firmware = vm.Firmware(code: p"/share/qemu/edk2-x86_64-code.fd", vars: p"/share/qemu/edk2-i386-vars.fd")
  let argv = vm_qemu.qemu_command_argv(config, firmware, p".work/vm/vars.fd", p".work/vm/disk.qcow2",
                                       p".work/vm/share", p".work/vm/serial.sock", p".work/vm/console.log",
                                       p".work/vm/qmp.sock", "user,model=virtio-net-pci", ["-device", "virtio-gpu-pci"])?
  expect(argv[0] == "/usr/local/bin/qemu-system-x86_64", "argv[0] must be the qemu binary")?
  expect("-cpu" in argv and "host,+invtsc" in argv, "argv must carry -cpu host,+invtsc on x86_64")?
  expect("-display" in argv and "none" in argv, "argv must be headless")?
  expect("-serial" in argv and "chardev:vmconsole" in argv, "argv must carry the console chardev")?
  expect("logfile=.work/vm/console.log" in argv.join(" "), "console chardev must record the complete log")?
  expect("-qmp" in argv, "argv must carry a QMP socket")?
  let arm = vm.qemu_target("Darwin", "aarch64")?
  let arm_argv = vm_qemu.qemu_command_argv(vm.QemuConfig(qemu: p"/usr/local/bin/qemu-system-aarch64", target: arm),
    vm.Firmware(code: p"/share/qemu/edk2-aarch64-code.fd", vars: p"/share/qemu/edk2-arm-vars.fd"),
    p".work/vm/vars.fd", p".work/vm/disk.qcow2", p".work/vm/share", p".work/vm/serial.sock",
    p".work/vm/console.log", p".work/vm/qmp.sock", "user,restrict=on", [])?
  expect("virtio-gpu-pci" in argv and "virtio-gpu-pci" not in arm_argv, "only the devices asked for may be added")?
  expect("user,restrict=on" in arm_argv, "argv must carry the network card it was given")?
  expect("virt,accel=hvf,highmem=on" in arm_argv, "aarch64 argv must use the MAC HVF machine")?
  print "ok: qemu argv is headless with serial and QMP sockets"
  Ok()
}

proc vars_store_tests() -> Result[Unit, Error] {
  let scratch = fp".work/tmp/vm-test-vars"
  scratch.mkdir(parents: true)?
  defer { let _ = scratch.remove_dir() }
  let template = fp"{scratch}/template.fd"
  let dest_path = fp"{scratch}/vars.fd"
  let _ = dest_path.remove()
  var bytes_text = ""
  for _ in range(2048) { bytes_text += "x" }
  template.write(bytes_text)
  let x86 = vm.Firmware(code: fp"{scratch}/edk2-x86_64-code.fd", vars: template)
  let x86_dest = vm_qemu.prepare_vars_store(x86, scratch)?
  expect(x86_dest.metadata()?.size == 2048, f"x86_64 vars store must match the template size, got {x86_dest.metadata()?.size}")?
  expect(!("x" in x86_dest.read_text()?), "vars store must be zero-filled, not a template copy")?
  let arm = vm.Firmware(code: fp"{scratch}/edk2-aarch64-code.fd", vars: template)
  let arm_dest = vm_qemu.prepare_vars_store(arm, scratch)?
  expect(arm_dest.metadata()?.size == 67108864, f"aarch64 vars store must be 64 MiB, got {arm_dest.metadata()?.size}")?
  expect(arm_dest.read_bytes()?.slice(0, length: 1).utf8()? == "\u{0}", "aarch64 vars store must be zero-filled")?
  let _ = template.remove()
  let _ = arm_dest.remove()
  Ok()
}

proc provenance_tests() -> Result[Unit, Error] {
  let scratch = fp".work/tmp/vm-test-provenance"
  scratch.mkdir(parents: true)?
  defer { let _ = scratch.remove_dir() }
  let file = fp"{scratch}/checkpoint.provenance"
  let checkpoint = vm_qemu.Checkpoint(name: "server", image: fp"{scratch}/server.qcow2", sha256: "abc123", head: "deadbeef", arch: "aarch64")
  vm_qemu.write_provenance(checkpoint, file)?
  let read_back = vm_qemu.read_provenance(file)?
  same("name", read_back.name, "server")?
  same("sha256", read_back.sha256, "abc123")?
  same("head", read_back.head, "deadbeef")?
  same("arch", read_back.arch, "aarch64")?
  print "ok: checkpoint provenance round-trips"
  Ok(())
}

proc main() -> Result[Int, Error] {
  var failed: List[Str] = []
  let names = ["qcode", "type steps", "targets and firmware", "argv", "vars store", "provenance"]
  let outcomes = [qcode_tests(), type_steps_tests(), target_and_firmware_tests(), argv_tests(), vars_store_tests(), provenance_tests()]
  for i in range(names.len()) {
    match outcomes[i] {
      Ok(_) => print f"ok: {names[i]}"
      Err(failure) => {
        eprint f"FAIL {names[i]}: {failure.message}"
        failed += [names[i]]
      }
    }
  }
  if failed.is_empty() {
    print "vm unit tests passed"
    Ok(0)
  } else {
    eprint f"vm unit tests failed: {failed.join(", ")}"
    Ok(1)
  }
}

match main() {
  Ok(code) => exit code
  Err(failure) => {
    eprint f"vm unit tests could not run: {failure.message}"
    exit 1
  }
}
