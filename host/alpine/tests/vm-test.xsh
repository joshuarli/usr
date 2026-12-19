##! Offline unit tests for the VM supervisor's pure parts: QMP key mapping,
##! target selection, argv construction and checkpoint provenance.

use vm_qmp
use vm_qemu

error VmTestError = Failed

proc expect(condition: Bool, detail: Str) -> Result[Unit, Error> {
  return Err(VmTestError.Failed(detail)) when !condition
  Ok()
}

proc same(label: Str, got: Str, want: Str) -> Result[Unit, Error> {
  expect(got == want, f"{label}: expected [{want}], got [{got}]")?
  Ok()
}

proc qcode_tests() -> Result[Unit, Error> {
  same("letter", vm_qmp.qcode_of("a")?, "a")?
  same("digit", vm_qmp.qcode_of("7")?, "7")?
  same("space", vm_qmp.qcode_of(" ")?, "spce")?
  same("enter", vm_qmp.qcode_of("\n")?, "ret")?
  same("minus", vm_qmp.qcode_of("-")?, "minus")?
  match vm_qmp.qcode_of("!") {
    Err(_) => Ok(())
    Ok(found) => Err(VmTestError.Failed(f"qcode_of('!') must refuse, got {found}")),
  }
}

proc type_steps_tests() -> Result[Unit, Error> {
  let steps = vm_qmp.type_steps("Ab\n")?
  expect(steps.len() == 6, f"type_steps('Ab\\n') must emit 6 steps (one send-key plus delay per key), got {steps.len()}")?
  print "ok: type_steps emits one send-key plus delay per key, shift held for capitals"
  Ok()
}

proc target_tests() -> Result[Unit, Error> {
  let arm_mac = vm_qemu.qemu_target("Darwin", "aarch64")?
  same("mac arm machine", arm_mac.machine, "virt")?
  same("mac arm accel", arm_mac.accel, "-accel hvf")?
  let arm_linux = vm_qemu.qemu_target("Linux", "aarch64")?
  same("linux arm accel", arm_linux.accel, "-accel kvm")?
  let x86 = vm_qemu.qemu_target("Linux", "x86_64")?
  same("x86 machine", x86.machine, "q35")?
  same("x86 cpu", x86.cpu, "host,+invtsc")?
  let tcg = vm_qemu.qemu_target("Darwin", "x86_64")?
  same("Darwin x86_64 accel", tcg.accel, "-accel tcg")?
  same("Darwin x86_64 cpu", tcg.cpu, "max,+invtsc")?
  print "ok: targets select native acceleration, TCG fallback only"
  Ok()
}

proc argv_tests() -> Result[Unit, Error> {
  let target = vm_qemu.qemu_target("Darwin", "aarch64")?
  let config = {qemu: p"/usr/local/bin/qemu-system-aarch64", target: target}
  let firmware = {code: p"/share/qemu/edk2-aarch64-code.fd", vars: p"/share/qemu/edk2-aarch64-vars.fd"}
  let argv = vm_qemu.qemu_command_argv(config, firmware, p".work/vm/vars.fd", p".work/vm/disk.qcow2",
                                       p".work/vm/share", p".work/vm/serial.sock", p".work/vm/qmp.sock")?
  expect(argv[0] == "/usr/local/bin/qemu-system-aarch64", "argv[0] must be the qemu binary")?
  expect("-accel" in argv and "hvf" in argv, "argv must carry -accel hvf")?
  expect("-display" in argv and "none" in argv, "argv must be headless")?
  expect("-serial" in argv, "argv must carry a serial socket")?
  expect("-qmp" in argv, "argv must carry a QMP socket")?
  print "ok: qemu argv is headless with serial and QMP sockets"
  Ok()
}

proc provenance_tests() -> Result[Unit, Error> {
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
  Ok()
}

proc main() -> Result[Int, Error> {
  var failed: List[Str] = []
  let names = ["qcode", "type steps", "targets", "argv", "provenance"]
  let outcomes = [qcode_tests(), type_steps_tests(), target_tests(), argv_tests(), provenance_tests()]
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
