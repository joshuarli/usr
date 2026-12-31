##! Offline unit tests for the Alpine VM helpers: QMP typing, target and
##! firmware selection, guest argv construction, checkpoint provenance, publication,
##! retention and export, the dependencies a checkpoint key binds, the packages a disk
##! build may have, and what a finished disk may not hold.

use vmlib.vm
use sealed
use store
use vm_qemu
use checkpoint
use journey
use guest
use resolve
use sync_fetch

error VmTestError = Failed

proc expect(condition: Bool, detail: Str) -> Result[Unit, Error] {
  return Err(VmTestError.Failed(detail)) when !condition
  Ok()
}

proc same(label: Str, got: Str, want: Str) -> Result[Unit, Error] {
  expect(got == want, f"{label}: expected [{want}], got [{got}]")?
  Ok()
}

proc filter_accepts(script: Str, sample: Str) -> Result[Bool, Error] {
  let status = process.run(process.command_argv("/bin/sh", ["sh", "-c", script], stdin: bytes.from_text(sample), stdout: p"/dev/null", stderr: p"/dev/null"))?
  Ok(status.exited_with(0))
}

proc tty1_tests() -> Result[Unit, Error] {
  let prompt = vm_qemu.tty_screen_filter(.Prompt)
  expect(!filter_accepts(prompt, "home-session: exiting\n")?, "pre-prompt screen accepted")?
  expect(!filter_accepts(prompt, "josh@homevm ~ $\nOME_DESKTOP=dwl\n")?, "stale prompt before partial input accepted")?
  expect(!filter_accepts(prompt, "josh@homevm ~ $ H\n")?, "partial input accepted")?
  expect(filter_accepts(prompt, "home-session: exited\njosh@homevm ~ $           \n")?, "complete prompt rejected")?
  let probe = vm_qemu.tty_screen_filter(.Probe)
  expect(!filter_accepts(probe, "josh@homevm ~ $ zqvready\n")?, "probe missing its shifted first key accepted")?
  expect(filter_accepts(probe, "josh@homevm ~ $ Hzqvready       \n")?, "complete probe rejected")?
  let command = vm_qemu.tty_screen_filter(.Recovery)
  expect(!filter_accepts(command, "josh@homevm ~ $ OME_DESKTOP=dwl home-session\n")?, "truncated recovery command accepted")?
  expect(filter_accepts(command, "josh@homevm ~ $ HOME_DESKTOP=dwl home-session      \n")?, "complete recovery command rejected")?
  let raw = vm_qemu.tty_mode_filter(true)
  expect(filter_accepts(raw, "-isig -icanon -iexten -echo; min = 0; time = 0;\n")?, "ish raw mode rejected")?
  expect(!filter_accepts(raw, "isig icanon iexten echo; min = 1; time = 0;\n")?, "canonical mode accepted as ish raw mode")?
  expect(!filter_accepts(raw, "-icanon echo;\n")?, "raw mode with echo accepted")?
  let shell = vm_qemu.tty_mode_filter(false)
  expect(filter_accepts(shell, "isig icanon echo;\n")?, "sh canonical echo mode rejected")?
  expect(filter_accepts(shell, "-isig -icanon -echo;\n")?, "sh raw editing mode rejected")?
  expect(!filter_accepts(shell, "-icanon echo;\n")?, "mixed sh mode accepted")?
  let temp = fs.tempdir()?
  defer { temp.close()? }
  let root = temp.host_path()?
  let display = fp"{root}/vcs1"
  let attributes = fp"{root}/vcsa1"
  let row = "josh@homevm ~ $ HOME_DESKTOP=dwl home-session"
  display.write(" ".repeat(80)? + row + " ".repeat(80 - row.count_chars())?)?
  let recovery = vm_qemu.tty_cursor_check(display, attributes, .Recovery)
  attributes.write(bytes.from_ints([2, 80, "josh@homevm ~ $ HOME_DESK".count_chars(), 1])?)?
  expect(!filter_accepts(recovery, "")?, "suggested suffix after cursor accepted as typed")?
  attributes.write(bytes.from_ints([2, 80, row.count_chars(), 1])?)?
  expect(filter_accepts(recovery, "")?, "recovery text before cursor rejected")?
  attributes.write(bytes.from_ints([2, 80, 81, 1])?)?
  expect(!filter_accepts(recovery, "")?, "out-of-bounds cursor accepted")?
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

pure repeated(text: Str, count: Int) -> Str {
  [text for _ in range(count)].join("")
}

pure inputs_of(answers: Str, qemu: Str) -> Map[Str] {
  var values: Map[Str] = {}
  values["answers"] = answers
  values["qemu"] = qemu
  values
}

proc scratch_dir(name: Str) -> Result[Path, Error] {
  let root = fp"{path.absolute(process.script_path()?)?.parent()}/../../..".resolve()?
  let dir = fp"{root}/.work/tmp/{name}"
  let _ = dir.remove()
  dir.mkdir(parents: true)?
  Ok(dir)
}

pure joined(keys: List[Str]) -> Str {
  (keys |> sort).join(",")
}

proc key_tests() -> Result[Unit, Error] {
  let a = repeated("a", 64)
  let b = repeated("b", 64)
  let c = repeated("c", 64)
  let inputs = inputs_of(a, b)
  let key = checkpoint.checkpoint_key("server", "x86_64", .Private, inputs)?
  let same_inputs = inputs_of(a, b)
  same("key is deterministic and order independent", checkpoint.checkpoint_key("server", "x86_64", .Private, same_inputs)?, key)?
  expect(checkpoint.checkpoint_key("desktop", "x86_64", .Private, inputs)? != key, "the stage must be part of the key")?
  expect(checkpoint.checkpoint_key("server", "aarch64", .Private, inputs)? != key, "the architecture must be part of the key")?
  expect(checkpoint.checkpoint_key("server", "x86_64", .Private, inputs_of(c, b))? != key, "a changed input must change the key")?
  expect(checkpoint.checkpoint_key("server", "x86_64", .Private, inputs_of(a, c))? != key, "a changed QEMU input must change the key")?
  var resolution = inputs_of(a, b)
  resolution["resolved"] = a
  let resolved_key = checkpoint.checkpoint_key("server", "x86_64", .Private, resolution)?
  expect(resolved_key != key, "the resolution must be part of the key")?
  resolution["resolved"] = c
  expect(checkpoint.checkpoint_key("server", "x86_64", .Private, resolution)? != resolved_key, "a changed resolution must change the key")?
  var sealed = inputs_of(a, b)
  sealed[checkpoint.SEAL_INPUT] = c
  expect(checkpoint.checkpoint_key("server", "x86_64", .Sealed, sealed)? != checkpoint.checkpoint_key("server", "x86_64", .Private, sealed)?, "the exposure must be part of the key")?
  for bad in [
    checkpoint.checkpoint_key("server", "x86_64", .Private, inputs_of("not-a-digest", b)),
    checkpoint.checkpoint_key("Server", "x86_64", .Private, inputs),
    checkpoint.checkpoint_key("server", "riscv64", .Private, inputs),
    checkpoint.checkpoint_key("server", "x86_64", .Sealed, inputs),
  ] {
    match bad {
      Err(_) => {}
      Ok(accepted) => { return Err(VmTestError.Failed(f"a malformed key input was accepted: {accepted}")) }
    }
  }
  print "ok: checkpoint keys bind stage, architecture, exposure, resolved dependencies and inputs"
  Ok(())
}

const SEALED_SEAL = "5ea15ea15ea15ea15ea15ea15ea15ea15ea15ea15ea15ea15ea15ea15ea15ea1"

proc sample_checkpoint(sha256: Str, head: Str, name: Str, arch: Str, exposure: checkpoint.Exposure) -> Result[checkpoint.Checkpoint, Error] {
  var inputs = inputs_of(repeated("a", 64), repeated("b", 64))
  if exposure == .Sealed { inputs[checkpoint.SEAL_INPUT] = SEALED_SEAL }
  let key = checkpoint.checkpoint_key(name, arch, exposure, inputs)?
  Ok(checkpoint.Checkpoint(name:, image: fp"{sha256}.qcow2", sha256:, head:, arch:, key:, level: "functional", exposure:, inputs:))
}

proc manifest_tests() -> Result[Unit, Error] {
  let scratch = scratch_dir("vm-test-manifest")?
  defer { let _ = scratch.remove() }
  let sha = repeated("c", 64)
  let head = repeated("d", 40)
  let made = sample_checkpoint(sha, head, "desktop", "x86_64", .Private)?
  let file = fp"{scratch}/manifest"
  checkpoint.write_provenance(made, file)?
  let text = file.read_text()?
  let parsed = checkpoint.parse_provenance(text)?
  same("name", parsed.name, "desktop")?
  same("image", parsed.image.display(), f"{sha}.qcow2")?
  same("sha256", parsed.sha256, sha)?
  same("head", parsed.head, head)?
  same("arch", parsed.arch, "x86_64")?
  same("key", parsed.key, made.key)?
  same("level", parsed.level, "functional")?
  same("exposure", checkpoint.exposure_name(parsed.exposure), "private")?
  same("answers input", parsed.inputs.get("answers") ?? "", repeated("a", 64))?
  let sealed = sample_checkpoint(sha, head, "desktop", "x86_64", .Sealed)?
  checkpoint.write_provenance(sealed, file)?
  let sealed_text = file.read_text()?
  expect(checkpoint.parse_provenance(sealed_text)?.exposure == .Sealed, "a sealed manifest must read back as sealed")?
  let bad = [
    text.replace("level=functional", with: "level=byte"),
    text.replace("key=" + made.key, with: "key=" + repeated("e", 64)),
    text.replace("sha256=" + sha, with: "sha256=abc"),
    text.replace("head=" + head, with: "head=deadbeef"),
    text.replace("image=" + sha + ".qcow2", with: "image=image.qcow2"),
    text + "name=desktop\n",
    text + "extra=1\n",
    text.replace("input.answers=" + repeated("a", 64), with: "input.answers=xyz"),
    "name=desktop\n",
    text.replace("exposure=private\n", with: ""),
    text.replace("exposure=private", with: "exposure=public"),
    text.replace("exposure=private", with: "exposure=sealed"),
    sealed_text.replace("exposure=sealed", with: "exposure=private"),
    sealed_text.replace("input.seal=" + SEALED_SEAL + "\n", with: ""),
  ]
  for index in range(bad.len()) {
    match checkpoint.parse_provenance(bad[index]) {
      Err(_) => {}
      Ok(_) => { return Err(VmTestError.Failed(f"malformed manifest case {index} was accepted")) }
    }
  }
  print "ok: checkpoint manifest round-trips and refuses malformed manifests and a changed exposure"
  Ok(())
}

proc refusal_tests() -> Result[Unit, Error] {
  let scratch = scratch_dir("vm-test-checkpoint")?
  defer { let _ = scratch.remove() }
  let content = "checkpoint image bytes"
  let sha = bytes.from_text(content).sha256().hex()
  let made = sample_checkpoint(sha, repeated("d", 40), "server", "x86_64", .Private)?
  let dir = fp"{scratch}/{made.key}"
  dir.mkdir(parents: true)?
  let image = fp"{dir}/{sha}.qcow2"
  image.write(content)?
  checkpoint.write_provenance(made, fp"{dir}/{checkpoint.MANIFEST}")?
  let admitted = checkpoint.checked_checkpoint(dir)?
  same("admitted name", admitted.name, "server")?
  same("admitted key", admitted.key, made.key)?
  image.write(content + "tampered")?
  match checkpoint.checked_checkpoint(dir) {
    Err(_) => {}
    Ok(_) => { return Err(VmTestError.Failed("a checkpoint whose image does not match its manifest was admitted")) }
  }
  print "ok: a tampered checkpoint image is refused"
  Ok(())
}

proc provenance_tests() -> Result[Unit, Error] {
  let scratch = scratch_dir("vm-test-provenance")?
  defer { let _ = scratch.remove() }
  let file = fp"{scratch}/manifest"
  let made = sample_checkpoint(repeated("c", 64), repeated("d", 40), "server", "aarch64", .Private)?
  checkpoint.write_provenance(made, file)?
  let read_back = checkpoint.read_provenance(file)?
  same("name", read_back.name, "server")?
  same("image", read_back.image.display(), made.image.display())?
  same("sha256", read_back.sha256, made.sha256)?
  same("head", read_back.head, made.head)?
  same("arch", read_back.arch, "aarch64")?
  same("key", read_back.key, made.key)?
  same("level", read_back.level, "functional")?
  print "ok: checkpoint provenance round-trips"
  Ok(())
}

# ---- the store: publication, readers, retention, concurrency and export ----

pure stage_inputs(seed: Str, base: Str) -> Map[Str] {
  var values = inputs_of(repeated("a", 64), repeated("b", 64))
  values["usr"] = bytes.from_text(seed).sha256().hex()
  if base != "" { values[checkpoint.BASE_INPUT] = base }
  values
}

proc publish_sample(store: Path, name: Str, inputs: Map[Str], content: Str, replace: Bool = false) -> Result[checkpoint.Checkpoint, Error] {
  let key = checkpoint.checkpoint_key(name, "x86_64", .Private, inputs)?
  let staging = checkpoint.begin(store, key)?
  checkpoint.image_part(staging).write(content)?
  checkpoint.commit(staging, name, "x86_64", .Private, repeated("d", 40), inputs, replace)
}

proc publish_sealed(store: Path, content: Str) -> Result[checkpoint.Checkpoint, Error] {
  var inputs = stage_inputs("sealed", "")
  inputs[checkpoint.SEAL_INPUT] = SEALED_SEAL
  let key = checkpoint.checkpoint_key("server", "x86_64", .Sealed, inputs)?
  let staging = checkpoint.begin(store, key)?
  checkpoint.image_part(staging).write(content)?
  checkpoint.commit(staging, "server", "x86_64", .Sealed, repeated("d", 40), inputs, false)
}

proc mode_of(path: Path) -> Result[Int, Error] {
  Ok(fs.stat(path, follow_symlinks: false)?.mode % 4096)
}

proc names_in(store: Path) -> Result[List[Str], Error] {
  Ok([entry.name for entry in fs.children(store, ordered: true)?])
}

proc publication_tests() -> Result[Unit, Error] {
  let store = scratch_dir("vm-test-publish")?
  defer { let _ = store.remove() }
  let inputs = stage_inputs("one", "")
  let first = publish_sample(store, "server", inputs, "first image")?
  let dir = fp"{store}/{first.key}"
  same("a private checkpoint directory is for its owner alone", f"{mode_of(dir)?}", "448")?
  same("a private image is read only for its owner", f"{mode_of(fp"{dir}/{first.image}")?}", "256")?
  same("a private manifest is read only for its owner", f"{mode_of(fp"{dir}/{checkpoint.MANIFEST}")?}", "256")?
  same("nothing is left staged", names_in(store)?.join(","), first.key)?
  let again = publish_sample(store, "server", inputs, "another image of the same inputs")?
  same("an existing checkpoint is kept", again.sha256, first.sha256)?
  let replaced = publish_sample(store, "server", inputs, "a replacement image", replace: true)?
  expect(replaced.sha256 != first.sha256, "replace must publish the new image")?
  same("the replacement is the checkpoint", checkpoint.checked_checkpoint(dir)?.sha256, replaced.sha256)?
  same("replacing leaves nothing behind", names_in(store)?.join(","), first.key)?
  let held = checkpoint.lease(store, first.key)?
  expect(held != null, "a published checkpoint must be leased")?
  match publish_sample(store, "server", inputs, "no replacement while read", replace: true) {
    Err(checkpoint.CheckpointError.Busy {..}) => {}
    Err(failure) => { return Err(failure) }
    Ok(_) => { return Err(VmTestError.Failed("a checkpoint was replaced while a reader held it")) }
  }
  if let lease = held { checkpoint.release(lease)? }
  same("the held checkpoint survived the refused replacement", checkpoint.checked_checkpoint(dir)?.sha256, replaced.sha256)?
  same("a refused replacement leaves nothing staged", names_in(store)?.join(","), first.key)?
  let wrong = checkpoint.begin(store, repeated("1", 64))?
  checkpoint.image_part(wrong).write("x")?
  match checkpoint.commit(wrong, "server", "x86_64", .Private, repeated("d", 40), inputs, false) {
    Err(_) => {}
    Ok(_) => { return Err(VmTestError.Failed("an image was published under a key that is not its inputs'")) }
  }
  same("a refused publication leaves nothing staged", names_in(store)?.join(","), first.key)?
  let sealed = publish_sealed(store, "sealed image")?
  same("a sealed checkpoint can be read by others", f"{mode_of(fp"{store}/{sealed.key}")?}", "493")?
  print "ok: publication is atomic, keeps what exists, refuses to replace what a reader holds and leaves nothing staged"
  Ok(())
}

proc prune_tests() -> Result[Unit, Error] {
  let store = scratch_dir("vm-test-prune")?
  defer { let _ = store.remove() }
  let installed = publish_sample(store, "installed", stage_inputs("i1", ""), "installed image")?
  let server_one = publish_sample(store, "server", stage_inputs("s1", installed.key), "server image 1")?
  time.sleep(60ms)?
  let server_two = publish_sample(store, "server", stage_inputs("s2", installed.key), "server image 2")?
  time.sleep(60ms)?
  let server_three = publish_sample(store, "server", stage_inputs("s3", installed.key), "server image 3")?
  let desktop_one = publish_sample(store, "desktop", stage_inputs("d1", server_one.key), "desktop image 1")?
  time.sleep(60ms)?
  let desktop_two = publish_sample(store, "desktop", stage_inputs("d2", server_two.key), "desktop image 2")?
  let junk = fp"{store}/{repeated("9", 64)}"
  junk.mkdir(parents: true)?
  fp"{junk}/{checkpoint.MANIFEST}".write("not a manifest")?
  let dead = fp"{store}/.stage-{repeated("8", 64)}-0-0"
  dead.mkdir(parents: true)?
  fp"{store}/.trash-{repeated("7", 64)}-0-0".mkdir(parents: true)?
  let live = checkpoint.begin(store, repeated("6", 64))?
  match checkpoint.prune(store, 0, []) {
    Err(_) => {}
    Ok(_) => { return Err(VmTestError.Failed("a retention below one was accepted")) }
  }
  let pruned = checkpoint.prune(store, 1, [])?
  same("the older server and desktop are removed", joined(pruned.removed), joined([server_one.key, desktop_one.key]))?
  same("the newest of each stage and what they stand on are kept", joined(pruned.kept), joined([installed.key, server_two.key, server_three.key, desktop_two.key]))?
  same("dead staging and trash directories are removed", f"{pruned.stale}", "2")?
  expect(!dead.exists()?, "the staging directory of a dead publisher must be removed")?
  expect(live.dir.exists()?, "the staging directory of a live publisher must stay")?
  expect(junk.exists()?, "a directory that does not read as a checkpoint must be left alone")?
  expect(!fp"{store}/{server_one.key}".exists()?, "a pruned checkpoint must be gone")?
  checkpoint.abandon(live)?
  let newest = publish_sample(store, "server", stage_inputs("s4", installed.key), "server image 4")?
  let reader = checkpoint.lease(store, server_three.key)?
  let during = checkpoint.prune(store, 1, [])?
  same("a checkpoint a reader holds is kept", joined(during.busy), server_three.key)?
  same("the held checkpoint is still whole", checkpoint.checked_checkpoint(fp"{store}/{server_three.key}")?.sha256, server_three.sha256)?
  if let lease = reader { checkpoint.release(lease)? }
  let after = checkpoint.prune(store, 1, [])?
  same("the checkpoint is removed once the reader lets go", joined(after.removed), server_three.key)?
  let referenced = checkpoint.prune(store, 1, [server_two.key])?
  expect(fp"{store}/{server_two.key}".exists()? and referenced.removed.is_empty(), "a checkpoint that is referenced must stay")?
  expect(newest.key in referenced.kept, "the newest server must be kept")?
  print "ok: retention keeps the newest per stage and what they were built on, spares readers and referenced checkpoints, and clears dead directories"
  Ok(())
}

# Child processes: the same test file, started with a command, so that locks and renames are exercised across processes.
proc wait_for_file(file: Path, seconds: Int) -> Result[Unit, Error] {
  for _ in range(seconds * 20) {
    if file.exists()? { return Ok(()) }
    time.sleep(50ms)?
  }
  Err(VmTestError.Failed(f"timed out waiting for {file}"))
}

proc big_image(staging: checkpoint.Staging, seed: Str) -> Result[Unit, Error] {
  let part = checkpoint.image_part(staging)
  run dd if=/dev/zero of=$part bs=1048576 count=16 status=none
  let _ = bytes.write_at(part, 0, bytes.from_text(seed))?
  Ok()
}

proc child_publish(words: List[Str]) -> Result[Int, Error] {
  let store = fp"{words[1]}"
  let seed = words[2]
  let result = fp"{words[3]}"
  let gate = fp"{words[4]}"
  let inputs = stage_inputs("shared", "")
  let key = checkpoint.checkpoint_key("server", "x86_64", .Private, inputs)?
  let staging = checkpoint.begin(store, key)?
  big_image(staging, seed)?
  fp"{result}.ready".write("ready")?
  wait_for_file(gate, 30)?
  let published = checkpoint.commit(staging, "server", "x86_64", .Private, repeated("d", 40), inputs, false)?
  result.write(published.sha256)?
  Ok(0)
}

proc child_prune(words: List[Str]) -> Result[Int, Error] {
  let pruned = checkpoint.prune(fp"{words[1]}", 1, [])?
  print f"busy={pruned.busy.len()} removed={pruned.removed.len()}"
  Ok(0)
}


proc child_argv(words: List[Str]) -> Result[List[Str], Error] {
  let here = path.absolute(process.script_path()?)?.parent()
  Ok(["sh", f"{here}/../vm/module.sh", "run", f"{here}/vm-test.xsh"] + words)
}

proc publishers_tests() -> Result[Unit, Error] {
  let store = scratch_dir("vm-test-publishers")?
  let control = scratch_dir("vm-test-publishers-control")?
  defer { let _ = store.remove() }
  defer { let _ = control.remove() }
  let key = checkpoint.checkpoint_key("server", "x86_64", .Private, stage_inputs("shared", ""))?
  let one = child_argv(["publish", store.display(), "first", f"{control}/first", f"{control}/go"])?
  let two = child_argv(["publish", store.display(), "second", f"{control}/second", f"{control}/go"])?
  let job_one = spawn run @one?
  let job_two = spawn run @two?
  wait_for_file(fp"{control}/first.ready", 60)?
  wait_for_file(fp"{control}/second.ready", 60)?
  expect(!fp"{store}/{key}".exists()?, "a checkpoint must not be visible while two publishers have only staged it")?
  fp"{control}/go".write("go")?
  let status_one = wait job_one
  let status_two = wait job_two
  expect(status_one.success and status_two.success, "both publishers of the same key must succeed")?
  let sha_one = fp"{control}/first".read_text()?
  let sha_two = fp"{control}/second".read_text()?
  same("both publishers report the checkpoint that won", sha_one, sha_two)?
  same("the store holds the winner's image", checkpoint.checked_checkpoint(fp"{store}/{key}")?.sha256, sha_one)?
  same("one checkpoint and nothing staged", names_in(store)?.join(","), key)?
  print "ok: two processes publishing the same key leave one whole checkpoint and both adopt it"
  Ok(())
}

proc reader_tests() -> Result[Unit, Error] {
  let store = scratch_dir("vm-test-reader")?
  let control = scratch_dir("vm-test-reader-control")?
  defer { let _ = store.remove() }
  defer { let _ = control.remove() }
  let key = checkpoint.checkpoint_key("server", "x86_64", .Private, stage_inputs("shared", ""))?
  let argv = child_argv(["publish", store.display(), "only", f"{control}/only", f"{control}/go"])?
  let job = spawn run @argv?
  wait_for_file(fp"{control}/only.ready", 60)?
  expect(checkpoint.lease(store, key)? == null, "a reader must find no checkpoint while it is being published")?
  expect(checkpoint.published_ns(store, key)? == null, "a checkpoint being published must have no age")?
  fp"{control}/go".write("go")?
  var seen = false
  for _ in range(1200) {
    match checkpoint.lease(store, key) {
      Ok(found) => {
        if let held = found {
          checkpoint.release(held)?
          seen = true
          break
        }
      }
      Err(failure) => { return Err(VmTestError.Failed(f"a reader met a partial checkpoint: {failure.message}")) }
    }
    time.sleep(5ms)?
  }
  let status = wait job
  expect(status.success and seen, "the checkpoint must appear whole once published")?
  print "ok: a reader sees no checkpoint or a whole one while another process publishes"
  Ok(())
}

proc other_process_tests() -> Result[Unit, Error] {
  let store = scratch_dir("vm-test-other-process")?
  defer { let _ = store.remove() }
  let older = publish_sample(store, "server", stage_inputs("o1", ""), "older server")?
  time.sleep(60ms)?
  let newer = publish_sample(store, "server", stage_inputs("o2", ""), "newer server")?
  let held = checkpoint.lease(store, older.key)?
  let argv = child_argv(["prune", store.display()])?
  let busy = run.capture --text @argv?
  same("another process prunes nothing a reader holds", busy.stdout.trim(), "busy=1 removed=0")?
  same("the held checkpoint is whole", checkpoint.checked_checkpoint(fp"{store}/{older.key}")?.sha256, older.sha256)?
  if let lease = held { checkpoint.release(lease)? }
  let free = run.capture --text @argv?
  same("another process prunes it once the reader lets go", free.stdout.trim(), "busy=0 removed=1")?
  expect(fp"{store}/{newer.key}".exists()? and !fp"{store}/{older.key}".exists()?, "the newer checkpoint must remain")?
  print "ok: a reader's lock holds against a prune in another process"
  Ok(())
}

proc export_tests() -> Result[Unit, Error] {
  let scratch = scratch_dir("vm-test-export")?
  defer { let _ = scratch.remove() }
  let store = fp"{scratch}/store"
  let target = fp"{scratch}/exported"
  let private = publish_sample(store, "server", stage_inputs("private", ""), "private image")?
  match checkpoint.export_checkpoint(store, private.key, target) {
    Err(checkpoint.CheckpointError.Private {..}) => {}
    Err(failure) => { return Err(failure) }
    Ok(_) => { return Err(VmTestError.Failed("a private checkpoint was exported")) }
  }
  same("a refused export writes nothing", names_in(scratch)?.join(","), "store")?
  let sealed = publish_sealed(store, "sealed image")?
  let exported = checkpoint.export_checkpoint(store, sealed.key, target)?
  same("the exported checkpoint", exported.key, sealed.key)?
  same("the exported image", hash.digest_file(fp"{target}/{sealed.image}", "sha256")?.hex(), sealed.sha256)?
  same("the exported manifest", fp"{target}/{checkpoint.MANIFEST}".read_text()?, fp"{store}/{sealed.key}/{checkpoint.MANIFEST}".read_text()?)?
  same("an export leaves nothing half made", names_in(scratch)?.join(","), "exported,store")?
  match checkpoint.export_checkpoint(store, sealed.key, target) {
    Err(_) => {}
    Ok(_) => { return Err(VmTestError.Failed("an export replaced an existing directory")) }
  }
  match checkpoint.export_checkpoint(store, repeated("5", 64), fp"{scratch}/missing") {
    Err(_) => {}
    Ok(_) => { return Err(VmTestError.Failed("a checkpoint that is not in the store was exported")) }
  }
  let image = fp"{store}/{sealed.key}/{sealed.image}"
  image.chmod(0o644)?
  image.write("tampered")?
  match checkpoint.export_checkpoint(store, sealed.key, fp"{scratch}/tampered") {
    Err(_) => {}
    Ok(_) => { return Err(VmTestError.Failed("a tampered sealed image was exported")) }
  }
  expect(!fp"{scratch}/tampered".exists()?, "a refused export must write nothing")?
  print "ok: export refuses a private checkpoint, a tampered image and an existing target, and copies a sealed one whole"
  Ok(())
}

pure artifact(url: Str, sha256: Str, size: Int, etag: Str = "", status: Int = 0) -> resolve.Artifact {
  resolve.Artifact(url:, sha256:, size:, etag:, status:)
}

proc resolve_tests() -> Result[Unit, Error] {
  let scratch = scratch_dir("vm-test-resolve")?
  defer { let _ = scratch.remove() }
  let package = bytes.from_text("package\n")
  let feed = bytes.from_text("<feed/>\n")
  let package_sha = package.sha256().hex()
  let feed_sha = feed.sha256().hex()
  let package_url = f"{guest.MIRROR}/edge/main/x86_64/a-1.0-r0.apk"
  let feed_url = "https://github.com/joshuarli/ghostty/releases.atom"
  let probed_url = "https://github.com/joshuarli/ghostty/releases/latest"
  let refused_url = "https://github.com/joshuarli/ghostty/releases/download/none/SHA256SUMS"
  let manifest = resolve.Manifest(schema: resolve.SCHEMA, arch: "x86_64", basis: repeated("b", 64), artifacts: [
    artifact(package_url, package_sha, package.len()),
    artifact(feed_url, feed_sha, feed.len(), etag: "\"v1\""),
    artifact(probed_url, "", 0, etag: "\"v2\""),
    artifact(refused_url, "", 0, status: 404),
  ])
  same("a package is staged in the Alpine repository", resolve.staged_path(manifest.artifacts[0]), "alpine/edge/main/x86_64/a-1.0-r0.apk")?
  same("anything else is staged by digest", resolve.staged_path(manifest.artifacts[1]), f"blobs/{feed_sha}")?
  same("an artifact without a body is not staged", resolve.staged_path(manifest.artifacts[2]), "")?
  let map = resolve.offline_map(manifest, scratch.display())
  expect(map.keys().len() == 4, f"the offline map lists every artifact: {map.keys().join(" ")}")?
  # The map replays each answer through sync_fetch, which refuses any URL the map lacks.
  fp"{scratch}/alpine/edge/main/x86_64".mkdir(parents: true)?
  fp"{scratch}/alpine/edge/main/x86_64/a-1.0-r0.apk".write(package)?
  fp"{scratch}/blobs".mkdir(parents: true)?
  fp"{scratch}/blobs/{feed_sha}".write(feed)?
  let map_file = fp"{scratch}/{resolve.OFFLINE_MAP}"
  map_file.write(json.encode(map)?)?
  env ({SYNC_XSH_OFFLINE_URLS: map_file.display()}) {
    let got = sync_fetch.get(feed_url, 1048576)?
    expect(got.body == feed and got.etag == "\"v1\"", f"the staged feed was not served: {got.etag}")?
    let probed = sync_fetch.probe(probed_url)?
    same("a probe replays its ETag", probed.etag, "\"v2\"")?
    let into = fp"{scratch}/download"
    sync_fetch.download(package_url, 1048576, into)?
    expect(into.read_bytes()? == package, "the staged package was not served")?
    match sync_fetch.get(refused_url, 1048576) {
      Ok(_) => { return Err(VmTestError.Failed("a URL the origin refused was served")) }
      Err(_) => {}
    }
    match sync_fetch.get("https://github.com/joshuarli/ghostty/releases.atom?unstaged", 1048576) {
      Ok(_) => { return Err(VmTestError.Failed("an unstaged URL was served")) }
      Err(failure) => expect("has no" in failure.message, f"an unstaged URL must be named: {failure.message}")?
    }
  }?
  same("apk's plan", resolve.planned("(1/3) Installing musl (1.2.5-r10)\n(2/3) Installing busybox (1.37.0-r20)\nExecuting busybox-1.37.0-r20.post-install\n(3/3) Installing a-b (2-r0)\nOK: 3 MiB in 3 packages\n").join(" "), "musl-1.2.5-r10 busybox-1.37.0-r20 a-b-2-r0")?
  same("a package list", resolve.list_words("# head\ncurl\n\n  jq  \n# tail\n").join(" "), "curl jq")?
  let cas = fp"{scratch}/store"
  fp"{cas}/blobs".mkdir(parents: true)?
  fp"{cas}/manifests".mkdir(parents: true)?
  fp"{cas}/blobs/{package_sha}".write(package)?
  fp"{cas}/blobs/{feed_sha}".write(feed)?
  let text = json.encode(manifest)? + "\n"
  let digest = bytes.from_text(text).sha256().hex()
  let named = fp"{cas}/manifests/x86_64-{digest}.json"
  named.write(text)?
  same("a whole manifest loads", resolve.load(cas, named)?.digest, digest)?
  same("the newest manifest of the basis", (resolve.newest(cas, "x86_64", repeated("b", 64))?)?.digest ?? "", digest)?
  expect(resolve.newest(cas, "x86_64", repeated("c", 64))? == null, "a manifest of another basis was taken")?
  let misnamed = fp"{cas}/manifests/x86_64-{repeated("0", 64)}.json"
  misnamed.write(text)?
  match resolve.load(cas, misnamed) {
    Ok(_) => { return Err(VmTestError.Failed("a manifest that does not match its name was loaded")) }
    Err(_) => {}
  }
  misnamed.remove()?
  let stale = fp"{cas}/blobs/{repeated("e", 64)}"
  stale.write("stale")?
  let fresh = fp"{cas}/blobs/{repeated("f", 64)}"
  fresh.write("fresh")?
  run touch -t 200001010000 $stale fp"{cas}/blobs/{package_sha}" fp"{cas}/blobs/{feed_sha}"
  let older = json.encode(resolve.Manifest(schema: resolve.SCHEMA, arch: "x86_64", basis: repeated("b", 64), artifacts: [artifact(package_url, package_sha, package.len())]))? + "\n"
  let older_digest = bytes.from_text(older).sha256().hex()
  fp"{cas}/manifests/x86_64-{older_digest}.json".write(older)?
  run touch -t 200101010000 fp"{cas}/manifests/x86_64-{older_digest}.json"
  let pruned = resolve.prune(cas, 1, [])?
  expect(pruned.manifests == 1 and pruned.removed_manifests == 1 and pruned.removed_blobs == 1, f"prune kept {pruned.manifests}, removed {pruned.removed_manifests} manifests and {pruned.removed_blobs} bodies")?
  expect(named.exists()? and !stale.exists()? and fresh.exists()? and fp"{cas}/blobs/{feed_sha}".exists()?, "prune must keep the newest manifest, its bodies and recent bodies, and remove the rest")?
  fp"{cas}/blobs/{feed_sha}".remove()?
  match resolve.load(cas, named) {
    Ok(_) => { return Err(VmTestError.Failed("a manifest whose body is missing was loaded")) }
    Err(_) => {}
  }
  expect(resolve.newest(cas, "x86_64", repeated("b", 64))? == null, "a manifest whose body is missing was taken")?
  print "ok: a resolution is staged by digest, replayed offline, refuses what it lacks, and is pruned by age"
  Ok(())
}

pure request_text(request: journey.Request) -> Str {
  match request {
    journey.Run(start) => {
      match start {
        journey.Fresh => "run fresh"
        journey.Newest => "run newest"
        journey.From(stage) => f"run from {journey.stage_name(stage)}"
      }
    }
    journey.Resolve => "resolve"
    journey.Prune(keep) => f"prune {keep ?? 0}"
    journey.Export(handoff) => f"export {handoff.checkpoint} {handoff.directory}"
  }
}

proc asked_tests() -> Result[Unit, Error] {
  for row in [
    {words: [], ci: false, want: "run newest"},
    {words: ["--fresh"], ci: false, want: "run fresh"},
    {words: ["--from", "server"], ci: false, want: "run from server"},
    {words: ["prune"], ci: false, want: "prune 0"},
    {words: ["prune", "--keep", "3"], ci: false, want: "prune 3"},
    {words: ["export", "abc", "dir"], ci: false, want: "export abc dir"},
    {words: ["resolve"], ci: true, want: "resolve"},
    {words: [], ci: true, want: "run fresh"},
    {words: ["--fresh"], ci: true, want: "run fresh"},
    {words: ["prune"], ci: true, want: "prune 0"},
  ] {
    same(f"asked for {row.words.join(" ")}", request_text(journey.parse_options(row.words, row.ci)?), row.want)?
  }
  for row in [
    {words: ["--from", "server"], ci: true},
    {words: ["--from", "desktop", "--fresh"], ci: true},
    {words: ["--from", "later"], ci: false},
    {words: ["--from"], ci: false},
    {words: ["--fresh", "--from", "server"], ci: false},
    {words: ["--fresh", "--fresh"], ci: false},
    {words: ["--keep", "2"], ci: false},
    {words: ["prune", "--keep", "0"], ci: false},
    {words: ["prune", "--keep"], ci: false},
    {words: ["prune", "2"], ci: false},
    {words: ["export", "abc"], ci: false},
    {words: ["resolve", "now"], ci: false},
  ] {
    match journey.parse_options(row.words, row.ci) {
      Err(journey.JourneyError.Usage {..}) => {}
      Err(failure) => { return Err(failure) }
      Ok(request) => { return Err(VmTestError.Failed(f"{row.words.join(" ")} was accepted as {request_text(request)}")) }
    }
  }
  print "ok: the command line is typed, and CI can only ask for the fresh install and provisioning"
  Ok(())
}

proc workflow_tests() -> Result[Unit, Error] {
  let root = fp"{path.absolute(process.script_path()?)?.parent()}/../../..".resolve()?
  let text = fp"{root}/{journey.WORKFLOW}".read_text()?
  let reachable = [journey.arch_packages("x86_64"), journey.arch_packages("aarch64")]
  for watched in journey.watched_paths() {
    let listed = run.capture --text git -C $root ls-files -- $watched?
    expect(listed.stdout.trim() != "" or watched in reachable, f"{watched} is an input of the journey and is not tracked")?
    let pattern = if fp"{root}/{watched}".is_dir() ?? false { f"{watched}/**" } else { watched }
    expect(f"- \"{pattern}\"" in text, f"the CI workflow does not run the journey when {pattern} changes")?
  }
  expect("sh host/alpine/tests/vm.sh --fresh" in text, "CI must run the fresh install and provisioning")?
  for forbidden in ["--from", "actions/cache", "VM_CHECKPOINT_STORE", "continue-on-error"] {
    expect(forbidden not in text, f"the CI workflow must not use {forbidden}: a cached or tolerated journey cannot stand in for the fresh one")?
  }
  expect("schedule:" in text, "the fresh journey must also run when only the upstream packages change")?
  print "ok: CI runs the fresh journey whenever one of its inputs changes, and never from a checkpoint"
  Ok(())
}

proc list_tests() -> Result[Unit, Error] {
  let one = repeated("1", 64)
  let two = repeated("2", 64)
  let old = store.parse(f"edge/main/b-1.apk {one}\nedge/main/a.apk {one}\n")?
  same("a list is written in order", store.render(old), f"edge/main/a.apk {one}\nedge/main/b-1.apk {one}\n")?
  let new = store.parse(f"edge/main/a.apk {two}\nedge/main/b-2.apk {one}\n")?
  same("difference", store.difference(old, new).join("\n"), "- edge/main/b-1.apk\n+ edge/main/b-2.apk\n+ edge/main/a.apk (new content)")?
  for bad in [f"../a {one}", f"edge/../a {one}", f"/etc/passwd {one}", f"edge//a {one}", f"a b {one}", "a 123", f"a {one}\na {two}"] {
    match store.parse(bad) {
      Err(_) => {}
      Ok(_) => { return Err(VmTestError.Failed(f"accepted the list {bad}")) }
    }
  }
  let root = fp"{path.absolute(process.script_path()?)?.parent()}/../../..".resolve()?
  for arch in ["x86_64", "aarch64"] {
    let pin = store.tool_pins(root, arch, ["mold"])?[0]
    expect(pin.url.starts_with("https://github.com/joshuarli/mold/releases/download/") and pin.name.ends_with(f"-{arch}-linux-musl.tar.xz"), f"mold for {arch}: {pin.url}")?
  }
  Ok()
}

type Answer = {text: Str, refused: Str}

# MIRROR is the address to download unlisted files from, or empty text for none.
proc asked(scratch: Path, request: Str, mirror: Str = "") -> Result[Answer, Error] {
  let vm_dir = fp"{path.absolute(process.script_path()?)?.parent()}/../vm".resolve()?
  let refused = fp"{scratch}/refused"
  refused.write("")?
  let input = fp"{scratch}/request"
  input.write(request)?
  let more = if mirror == "" { [] } else { [mirror] }
  let search = f"{scratch}/bin:{env.get("PATH") ?? ""}"
  let out = run.capture --text env f"PATH={search}" sh fp"{vm_dir}/module.sh" run fp"{vm_dir}/serve.xsh" fp"{scratch}/list" fp"{scratch}/store" $refused @more < $input > fp"{scratch}/answer" ?
  expect(out.status.ok, f"serve.xsh failed: {out.stderr}")?
  Ok(Answer(text: fp"{scratch}/answer".read_text()?, refused: refused.read_text()?))
}

proc serve_tests() -> Result[Unit, Error] {
  let scratch = fp"{path.absolute(p".work/tmp")?}/vm-test-serve"
  fp"{scratch}/store".mkdir(parents: true)?
  defer { let _ = scratch.remove() }
  let content = repeated("package", 400000)
  let sha256 = bytes.from_text(content).sha256().hex()
  fp"{scratch}/store/{sha256}".write(content)?
  fp"{scratch}/list".write(f"edge/main/a+b.apk {sha256}\nedge/main/damaged.apk {repeated("1", 64)}\n")?
  fp"{scratch}/store/{repeated("1", 64)}".write("other bytes")?
  for target in ["/alpine/edge/main/a+b.apk", "/alpine/edge/main/a%2Bb.apk"] {
    let got = asked(scratch, f"GET {target} HTTP/1.1\r\nHost: x\r\n\r\n")?
    expect(got.text == f"HTTP/1.1 200 OK\r\nContent-Length: {content.byte_len()}\r\nConnection: close\r\n\r\n{content}", f"{target} was not sent whole")?
    same("nothing refused", got.refused, "")?
  }
  let damaged = repeated("1", 64)
  for refusal in [
    {target: "/alpine/edge/main/other.apk", reason: "not in the lock"},
    {target: "/alpine/../list", reason: "not a path on the mirror"},
    {target: "/alpine/%2e%2e/list", reason: "not a path on the mirror"},
    {target: "/list", reason: "not a path on the mirror"},
    {target: "/alpine/edge/main/damaged.apk", reason: f"{scratch}/store/{damaged} does not match its name"},
  ] {
    let got = asked(scratch, f"GET {refusal.target} HTTP/1.1\r\n\r\n")?
    expect(got.text.starts_with("HTTP/1.1 404 "), f"{refusal.target} was answered with {got.text}")?
    same("a refused request is recorded", got.refused, f"GET {refusal.target} HTTP/1.1: {refusal.reason}\n")?
  }
  Ok()
}

# A stand-in for curl adds the content it is given to its output file, whatever the address.
proc download_tests() -> Result[Unit, Error] {
  let scratch = fp"{path.absolute(p".work/tmp")?}/vm-test-download"
  fp"{scratch}/store".mkdir(parents: true)?
  fp"{scratch}/bin".mkdir(parents: true)?
  defer { let _ = scratch.remove() }
  let sha256 = bytes.from_text("package").sha256().hex()
  fp"{scratch}/list".write("")?
  fp"{scratch}/store/{sha256}".write("other bytes")?
  let curl = fp"{scratch}/bin/curl"
  # The connection breaks once, in the middle of the file, and what follows waits for the guest to have the beginning.
  curl.write(f"#!/bin/sh\nwhile [ \"$1\" != -o ]; do shift; done\n[ -s \"$2\" ] && {{ printf age >>\"$2\"; exit; }}\nprintf pack >>\"$2\"\nfor _ in 1 2 3 4 5 6 7 8 9 10; do grep -q pack {scratch}/answer && exit 18; sleep 1; done\n")?
  curl.chmod(0o755)?
  let got = asked(scratch, "GET /alpine/edge/main/new.apk HTTP/1.1\r\n\r\n", mirror: "https://mirror.invalid/alpine")?
  same("a file is sent while it is downloaded", got.text, "HTTP/1.1 200 OK\r\nConnection: close\r\n\r\npackage")?
  same("the download is listed", fp"{scratch}/list".read_text()?, f"edge/main/new.apk {sha256}\n")?
  same("the damaged stored file is replaced", fp"{scratch}/store/{sha256}".read_text()?, "package")?
  same("nothing refused", got.refused, "")?
  curl.write("#!/bin/sh\nwhile [ \"$1\" != -o ]; do shift; done\nprintf package >>\"$2\"\n")?
  let asked_size = asked(scratch, "HEAD /alpine/edge/main/size.apk HTTP/1.1\r\n\r\n", mirror: "https://mirror.invalid/alpine")?
  same("only the size is sent for HEAD", asked_size.text, "HTTP/1.1 200 OK\r\nContent-Length: 7\r\nConnection: close\r\n\r\n")?
  curl.write("#!/bin/sh\nwhile [ \"$1\" != -o ]; do shift; done\n[ -s \"$2\" ] || printf pack >>\"$2\"\necho 'broken' >&2\nexit 18\n")?
  let cut = asked(scratch, "GET /alpine/edge/main/cut.apk HTTP/1.1\r\n\r\n", mirror: "https://mirror.invalid/alpine")?
  same("nothing follows what a guest already has", cut.text, "HTTP/1.1 200 OK\r\nConnection: close\r\n\r\npack")?
  same("a cut download is recorded", cut.refused, "GET /alpine/edge/main/cut.apk HTTP/1.1: https://mirror.invalid/alpine/edge/main/cut.apk: broken\n")?
  curl.write("#!/bin/sh\necho 'no such file' >&2\nexit 22\n")?
  let failed = asked(scratch, "GET /alpine/edge/main/gone.apk HTTP/1.1\r\n\r\n", mirror: "https://mirror.invalid/alpine")?
  same("a failed download is recorded", failed.refused, "GET /alpine/edge/main/gone.apk HTTP/1.1: https://mirror.invalid/alpine/edge/main/gone.apk: no such file\n")?
  Ok()
}

proc put(root: Path, name: Str, text: Str) -> Result[Unit, Error] {
  let file = fp"{root}/{name}"
  file.parent().mkdir(parents: true)?
  file.write(text)
}

# What a build leaves behind, and what `findings` calls it.
const LEFT_BEHIND: Map[Str] = {
  "etc/ssh/ssh_host_ed25519_key": "SSH host key",
  "etc/ssh/ssh_host_ed25519_key.pub": "SSH host key",
  "etc/machine-id": "machine ID",
  "var/lib/seedrng/seed.credit": "random seed",
  "var/lib/tailscale/tailscaled.state": "enrollment",
  "var/lib/tailscale/files/one/two": "enrollment",
  "var/lib/dhcpcd/eth0.lease": "DHCP lease",
  "var/lib/chrony/chrony.drift": "clock drift",
  "var/log/messages": "log",
  "var/log/chrony/measurements.log": "log",
  "root/.ash_history": "shell history",
  "home/josh/.python_history": "shell history",
  "etc/shadow-": "old account file",
  "var/cache/apk/APKINDEX.0123.tar.gz": "package cache",
  "boot/efi/NvVars": "firmware variables",
  "root/install.log": "build-time file",
  "etc/fstab.old": "build-time file",
  "var/tmp/unpacked": "build-time file",
}
const KEPT: Map[Str] = {
  "etc/ssh/sshd_config": "Port 22\n",
  "etc/passwd": "root:x:0:0:root:/root:/bin/sh\njosh:x:1000:1000::/home/josh:/bin/sh\n",
  "home/josh/.profile": "",
  "etc/group": "root:x:0:root\nwheel::10:josh\nlocked:!:11:\n",
  "usr/bin/ssh-keygen": "-----BEGIN OPENSSH PRIVATE KEY-----\n\u{0}-----BEGIN RSA PRIVATE KEY-----",
  "usr/share/doc/keys": "a key starts with -----BEGIN PRIVATE KEY----- and ends\n",
}

proc seal_tests() -> Result[Unit, Error] {
  let root = fp"{path.absolute(p".work/tmp")?}/vm-test-seal"
  let _ = root.remove()
  defer { let _ = root.remove() }
  for {key: name, value: text} in KEPT { put(root, name, text)? }
  put(root, "etc/shadow", "root:$6$salt$hash:20000:0:::::\nbin:!::0:::::\nlocked:!$6$salt$hash:20000::::::\njosh::20000:0:99999:7:::\n")?
  for {key: name, value: _} in LEFT_BEHIND { put(root, name, "left behind")? }
  let expected = [f"{what} {name}" for {key: name, value: what} in LEFT_BEHIND]
                 + [f"password of {name} in etc/shadow" for name in ["root", "locked", "josh"]]
  same("everything left behind is found", (sealed.findings(root)? |> sort).join("\n"), (expected |> sort).join("\n"))?
  sealed.erase(root)?
  same("nothing is left after sealing", sealed.findings(root)?.join("\n"), "")?
  same("no account keeps a password", fp"{root}/etc/shadow".read_text()?, "root:*:20000:0:::::\nbin:!::0:::::\nlocked:*:20000::::::\njosh:*:20000:0:99999:7:::\n")?
  for {key: name, value: text} in KEPT { same(f"{name} is kept", fp"{root}/{name}".read_text()?, text)? }
  expect(fp"{root}/var/log/chrony".exists()?, "a directory of logs must be kept")?
  Ok()
}

type Link = {at: Str, target: Str}

proc link_tests() -> Result[Unit, Error] {
  let scratch = fp"{path.absolute(p".work/tmp")?}/vm-test-links"
  let _ = scratch.remove()
  defer { let _ = scratch.remove() }
  let root = fp"{scratch}/root"
  let outside = fp"{scratch}/outside"
  let hash = "josh:$6$salt$hash:20000:0:::::\n"
  for link in [
    Link(at: "var/log", target: "/nonexistent/log"),
    Link(at: "etc/ssh", target: outside.display()),
    Link(at: "var/lib", target: "../srv/lib"),
    Link(at: "home/josh", target: outside.display()),
    Link(at: "root/.ash_history", target: "/nonexistent/history"),
    Link(at: "etc/shadow", target: f"{outside}/shadow"),
    Link(at: "etc/gshadow", target: "/nonexistent/gshadow"),
  ] {
    let _ = scratch.remove()
    for name in ["etc/passwd", "etc/shadow", "srv/lib/seedrng/seed.credit"] { put(root, name, "")? }
    for name in ["ssh_host_ed25519_key", ".ash_history", "shadow"] { put(outside, name, hash)? }
    let place = fp"{root}/{link.at}"
    place.parent().mkdir(parents: true)?
    let _ = place.remove()
    fs.symlink(Path(link.target), place)?
    let refusal = f"{link.at} is a symbolic link"
    match sealed.findings(root) {
      Err(failure) => expect(refusal in failure.message, f"{link.at}: {failure.message}")?
      Ok(found) => { return Err(VmTestError.Failed(f"passed over the link {link.at}, found [{found.join(", ")}]")) }
    }
    let erased = sealed.erase(root)
    for name in ["ssh_host_ed25519_key", ".ash_history", "shadow"] { same(f"{name} outside the root, with the link {link.at}", fp"{outside}/{name}".read_text()?, hash)? }
    # erase does not read the file of group passwords.
    if link.at == "etc/gshadow" { continue }
    match erased {
      Err(failure) => expect(refusal in failure.message, f"{link.at}: {failure.message}")?
      Ok(_) => { return Err(VmTestError.Failed(f"erase passed over the link {link.at}")) }
    }
  }
  Ok()
}

proc group_password_tests() -> Result[Unit, Error] {
  let root = fp"{path.absolute(p".work/tmp")?}/vm-test-groups"
  let _ = root.remove()
  defer { let _ = root.remove() }
  for name in ["etc/passwd", "etc/shadow"] { put(root, name, "")? }
  put(root, "etc/group", "root:x:0:root\nnone::10:josh\nold:$6$salt$hash:11:\n")?
  put(root, "etc/gshadow", "root:*::root\nnone:::josh\nnew:$6$salt$hash::\n")?
  same("group passwords are found", sealed.findings(root)?.join("\n"), "password of old in etc/group\npassword of new in etc/gshadow")?
  Ok()
}

# Not a key, but the same shape.
pure key_text(label: Str, line_break: Str = "\n", next: Str = "") -> Str {
  f"-----BEGIN {label}PRIVATE KEY-----{line_break}{next}{repeated("b3BlbnNz", 8)}{line_break}"
}

proc private_key_tests() -> Result[Unit, Error] {
  let root = fp"{path.absolute(p".work/tmp")?}/vm-test-keys"
  let _ = root.remove()
  defer { let _ = root.remove() }
  for name in ["etc/passwd", "etc/shadow"] { put(root, name, "")? }
  for text in [
    key_text("OPENSSH "), key_text(""), key_text("RSA "), key_text("EC "), key_text("ENCRYPTED "), key_text("", line_break: "\r\n"),
    key_text("RSA ", next: "Proc-Type: 4,ENCRYPTED\n"),
    json.encode({private_key: key_text("")})?,
    json.encode({credential: json.encode({private_key: key_text("")})?})?,
    json.encode({private_key: key_text("", next: "MII/")})?.replace("/", with: "\\/"),
  ] {
    put(root, "srv/key", text)?
    same(f"a private key is found: {text}", sealed.findings(root)?.join("\n"), "private key srv/key")?
  }
  Ok()
}

type Partition = {first: Int, last: Int, kind: Bytes}
type AllocationGroup = {number: Int, first: Int, slots: List[Int]}

# Types of partitions, as the table holds them.
const EFI_SYSTEM = b"\x28\x73\x2a\xc1\x1f\xf8\xd2\x11\xba\x4b\x00\xa0\xc9\x3e\xc9\x3b"
const SWAP = b"\x6d\xfd\x57\x06\xab\xa4\xc4\x43\x84\xe5\x09\x33\xc8\x4b\x4f\x4f"
const LINUX_DATA = b"\xaf\x3d\xc6\x0f\x83\x84\x72\x47\x8e\x79\x3d\x69\xd8\x47\x7d\xe4"

# An empty disk of 64 MiB with a boot, a swap and a root partition, which start at 1, 2 and 8 MiB. The root partition has
# two XFS allocation groups of 5000 blocks, each with two free blocks set aside; the list of the second one wraps around.
proc partitioned_disk(disk: Path) -> Result[Unit, Error] {
  let _ = disk.remove()
  bytes.resize(disk, 67108864, true)?
  var entries = b""
  for partition in [
    Partition(first: 2048, last: 4095, kind: EFI_SYSTEM), Partition(first: 4096, last: 16383, kind: SWAP), Partition(first: 16384, last: 129023, kind: LINUX_DATA),
  ] {
    entries = bytes.concat([entries, partition.kind, bytes.from_text(repeated("u", 16)), bytes.pack_le(partition.first, 8)?, bytes.pack_le(partition.last, 8)?, bytes.zero(80)?])
  }
  let header = bytes.concat([b"EFI PART", bytes.zero(24)?, bytes.pack_le(131071, 8)?, bytes.zero(32)?, bytes.pack_le(2, 8)?, bytes.pack_le(128, 4)?, bytes.pack_le(128, 4)?, bytes.zero(4)?])
  let _ = bytes.write_at(disk, 512, header)?
  let _ = bytes.write_at(disk, 1024, entries)?
  let _ = bytes.write_at(disk, 67108864 - 512, header)?
  let _ = bytes.write_at(disk, 2097152 + 4086, b"SWAPSPACE2")?
  let super = bytes.concat([b"XFSB", bytes.pack_be(4096, 4)?, bytes.zero(76)?, bytes.pack_be(5000, 4)?, bytes.pack_be(2, 4)?, bytes.zero(10)?, bytes.pack_be(512, 2)?])
  let _ = bytes.write_at(disk, 8388608, super)?
  for group in [AllocationGroup(number: 0, first: 4, slots: [4, 5]), AllocationGroup(number: 1, first: 118, slots: [118, 0])] {
    let base = 8388608 + group.number * 5000 * 4096
    let _ = bytes.write_at(disk, base + 512, bytes.concat([b"XAGF", bytes.zero(36)?, bytes.pack_be(group.first, 4)?, bytes.zero(4)?, bytes.pack_be(2, 4)?]))?
    let _ = bytes.write_at(disk, base + 1536, b"XAFL")?
    for i in range(2) { let _ = bytes.write_at(disk, base + 1536 + 36 + group.slots[i] * 4, bytes.pack_be(100 + i, 4)?)? }
  }
  Ok()
}

pure described(found: List[sealed.Found]) -> Str {
  [f"{one.what} at {one.at}" for one in found |> sort-by { |each| each.at }].join("\n")
}

proc raw_disk_tests() -> Result[Unit, Error] {
  let scratch = fp"{path.absolute(p".work/tmp")?}/vm-test-raw"
  scratch.mkdir(parents: true)?
  defer { let _ = scratch.remove() }
  let disk = fp"{scratch}/disk.raw"
  partitioned_disk(disk)?
  let canaries = [sealed.Canary(what: "canary log line", text: "a text that no program contains")]
  same("an empty disk", described(sealed.scan(disk, canaries)?), "")?
  # The disk is read 4 MiB at a time from the start of each run of data.
  let root = 8388608
  let data = root + 4194304
  let boundary = data + 4194304
  let _ = bytes.write_at(disk, data, bytes.zero(4194304 + 4096)?)?
  let _ = bytes.write_at(disk, boundary - 20, bytes.from_text(key_text("OPENSSH ")))?
  let _ = bytes.write_at(disk, boundary + 2048, bytes.from_text(canaries[0].text))?
  let kept = f"private key at {boundary - 20}\ncanary log line at {boundary + 2048}"
  same("deleted files are found", described(sealed.scan(disk, canaries)?), kept)?
  # Behind the first table, in swap, in each block that is set aside, between the last partition and the second table.
  let before = [20480, 2097152 + 8192, root + 100 * 4096, root + 101 * 4096]
  let after = [root + 5100 * 4096, root + 5101 * 4096, 66060288]
  for at in before + after { let _ = bytes.write_at(disk, at, b"rest")? }
  let unused = "data in space that nothing uses at"
  same("data in unused space is found", described(sealed.scan(disk, canaries)?),
       ([f"{unused} {at}" for at in before] + [kept] + [f"{unused} {at}" for at in after]).join("\n"))?
  sealed.clear_unused(disk)?
  same("only unused space is cleared", described(sealed.scan(disk, canaries)?), kept)?
  expect(bytes.read_at(disk, 2097152 + 4086, 10)? == b"SWAPSPACE2", "swap must stay swap")?
  expect(bytes.read_at(disk, 67108864 - 512, 8)? == b"EFI PART", "the second partition table must stay")?
  Ok()
}

proc refused(disk: Path, reason: Str) -> Result[Unit, Error] {
  let before = disk.read_bytes()?.sha256().hex()
  let scanned = sealed.scan(disk, [])
  let cleared = sealed.clear_unused(disk)
  for failure in [match scanned { Err(failure) => failure.message, Ok(_) => "" }, match cleared { Err(failure) => failure.message, Ok(_) => "" }] {
    expect(reason in failure, f"expected [{reason}], got [{failure}]")?
  }
  same("a refused disk is not changed", disk.read_bytes()?.sha256().hex(), before)
}

proc partition_kind_tests() -> Result[Unit, Error] {
  let scratch = fp"{path.absolute(p".work/tmp")?}/vm-test-kinds"
  scratch.mkdir(parents: true)?
  defer { let _ = scratch.remove() }
  let disk = fp"{scratch}/disk.raw"
  partitioned_disk(disk)?
  let _ = bytes.write_at(disk, 2097152 + 4086, bytes.zero(10)?)?
  refused(disk, "a swap partition without swap at byte 2097152")?
  # The second partition becomes one for data that was swap before.
  partitioned_disk(disk)?
  let _ = bytes.write_at(disk, 1024 + 128, LINUX_DATA)?
  let _ = bytes.write_at(disk, 2097152 + 8192, b"data")?
  refused(disk, "neither swap, the EFI system partition nor XFS at byte 2097152")?
  Ok()
}

# disk.sh in a checkout of its own. It stops for want of a lock, or of QEMU.
proc checkout_tests() -> Result[Unit, Error] {
  let here = fp"{path.absolute(process.script_path()?)?.parent()}/../../..".resolve()?
  let scratch = fp"{path.absolute(p".work/tmp")?}/vm-test-checkout"
  let _ = scratch.remove()
  let checkout = fp"{scratch}/usr"
  fp"{checkout}/host/alpine".mkdir(parents: true)?
  fp"{checkout}/.work/tmp".mkdir(parents: true)?
  defer { let _ = scratch.remove() }
  for name in ["bootstrap", "host/alpine/vm", "host/alpine/launcher_pins.xsh", "host/alpine/disk.sh", ".work/tmp/vm-module"] { run cp -R fp"{here}/{name}" fp"{checkout}/{name}" }
  run git -C $checkout init -q
  run git -C $checkout add bootstrap host
  run git -C $checkout -c user.name=test -c user.email=test -c commit.gpgsign=false commit -q --no-verify -m test
  let argv = ["build", "--lock", f"{scratch}/none", "--store", f"{scratch}/store", "--out", f"{scratch}/out", "--work", f"{scratch}/work"]
  let built = run.capture --text sh fp"{checkout}/host/alpine/disk.sh" @argv?
  let output = built.stdout + built.stderr
  expect(!built.status.ok and "commit changes first" not in output, f"a checkout with only .work was refused: {output}")?
  expect(f"the logs are in {scratch}/work/disk." in output, f"--work was not used: {output}")?
  fp"{checkout}/host/new".write("")?
  let changed = run.capture --text sh fp"{checkout}/host/alpine/disk.sh" @argv?
  expect("commit changes first" in changed.stdout + changed.stderr, "a changed checkout must be refused")?
  Ok()
}

proc main() -> Result[Int, Error] {
  if args.len() > 0 and args[0] == "publish" { return child_publish(args) }
  if args.len() > 0 and args[0] == "prune" { return child_prune(args) }
  var failed: List[Str] = []
  let names = ["tty1 readiness", "qcode", "type steps", "targets and firmware", "argv", "vars store", "keys", "manifests", "checkpoint refusal", "provenance", "publication", "retention", "concurrent publishers", "reader during publication", "reader across processes", "export", "resolution", "command line", "CI workflow", "package lists", "package server", "package downloads", "sealing", "links", "group passwords", "private keys", "raw disk", "kinds of partitions", "checkout"]
  let outcomes = [tty1_tests(), qcode_tests(), type_steps_tests(), target_and_firmware_tests(), argv_tests(), vars_store_tests(), key_tests(), manifest_tests(), refusal_tests(), provenance_tests(), publication_tests(), prune_tests(), publishers_tests(), reader_tests(), other_process_tests(), export_tests(), resolve_tests(), asked_tests(), workflow_tests(), list_tests(), serve_tests(), download_tests(), seal_tests(), link_tests(), group_password_tests(), private_key_tests(), raw_disk_tests(), partition_kind_tests(), checkout_tests()]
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
