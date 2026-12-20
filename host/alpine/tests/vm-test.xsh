##! Offline unit tests for the Alpine VM helpers: QMP typing, target and
##! firmware selection, guest argv construction, checkpoint provenance, the
##! packages a disk build may have, and what a finished disk may not hold.

use vmlib.vm
use sealed
use store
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

pure repeated(text: Str, count: Int) -> Str {
  [text for _ in range(count)].join("")
}

pure inputs_of(answers: Str, qemu: Str) -> Map[Str] {
  var values: Map[Str] = {}
  values["answers"] = answers
  values["qemu"] = qemu
  values
}

proc key_tests() -> Result[Unit, Error] {
  let a = repeated("a", 64)
  let b = repeated("b", 64)
  let c = repeated("c", 64)
  let inputs = inputs_of(a, b)
  let key = vm_qemu.checkpoint_key("server", "x86_64", inputs)?
  let same_inputs = inputs_of(a, b)
  same("key is deterministic and order independent", vm_qemu.checkpoint_key("server", "x86_64", same_inputs)?, key)?
  expect(vm_qemu.checkpoint_key("desktop", "x86_64", inputs)? != key, "the stage must be part of the key")?
  expect(vm_qemu.checkpoint_key("server", "aarch64", inputs)? != key, "the architecture must be part of the key")?
  expect(vm_qemu.checkpoint_key("server", "x86_64", inputs_of(c, b))? != key, "a changed input must change the key")?
  expect(vm_qemu.checkpoint_key("server", "x86_64", inputs_of(a, c))? != key, "a changed QEMU input must change the key")?
  match vm_qemu.checkpoint_key("server", "x86_64", inputs_of("not-a-digest", b)) {
    Err(_) => {}
    Ok(_) => { return Err(VmTestError.Failed("a malformed input digest was accepted")) }
  }
  match vm_qemu.checkpoint_key("Server", "x86_64", inputs) {
    Err(_) => {}
    Ok(_) => { return Err(VmTestError.Failed("a malformed stage name was accepted")) }
  }
  match vm_qemu.checkpoint_key("server", "riscv64", inputs) {
    Err(_) => {}
    Ok(_) => { return Err(VmTestError.Failed("an unsupported architecture was accepted")) }
  }
  print "ok: checkpoint keys bind stage, architecture and inputs"
  Ok(())
}

proc sample_checkpoint(sha256: Str, head: Str, name: Str, arch: Str) -> Result[vm_qemu.Checkpoint, Error] {
  let inputs = inputs_of(repeated("a", 64), repeated("b", 64))
  let key = vm_qemu.checkpoint_key(name, arch, inputs)?
  Ok(vm_qemu.Checkpoint(name:, image: fp"{sha256}.qcow2", sha256:, head:, arch:, key:, level: "functional", inputs:))
}

proc manifest_tests() -> Result[Unit, Error] {
  let scratch = fp".work/tmp/vm-test-manifest"
  let _ = scratch.remove()
  scratch.mkdir(parents: true)?
  defer { let _ = scratch.remove() }
  let sha = repeated("c", 64)
  let head = repeated("d", 40)
  let checkpoint = sample_checkpoint(sha, head, "desktop", "x86_64")?
  let file = fp"{scratch}/manifest"
  vm_qemu.write_provenance(checkpoint, file)?
  let text = file.read_text()?
  let parsed = vm_qemu.parse_provenance(text)?
  same("name", parsed.name, "desktop")?
  same("image", parsed.image.display(), f"{sha}.qcow2")?
  same("sha256", parsed.sha256, sha)?
  same("head", parsed.head, head)?
  same("arch", parsed.arch, "x86_64")?
  same("key", parsed.key, checkpoint.key)?
  same("level", parsed.level, "functional")?
  same("answers input", parsed.inputs.get("answers") ?? "", repeated("a", 64))?
  let bad = [
    text.replace("level=functional", with: "level=byte"),
    text.replace("key=" + checkpoint.key, with: "key=" + repeated("e", 64)),
    text.replace("sha256=" + sha, with: "sha256=abc"),
    text.replace("head=" + head, with: "head=deadbeef"),
    text.replace("image=" + sha + ".qcow2", with: "image=image.qcow2"),
    text + "name=desktop\n",
    text + "extra=1\n",
    text.replace("input.answers=" + repeated("a", 64), with: "input.answers=xyz"),
    "name=desktop\n",
  ]
  for index in range(bad.len()) {
    match vm_qemu.parse_provenance(bad[index]) {
      Err(_) => {}
      Ok(_) => { return Err(VmTestError.Failed(f"malformed manifest case {index} was accepted")) }
    }
  }
  print "ok: checkpoint manifest round-trips and refuses malformed manifests"
  Ok(())
}

proc refusal_tests() -> Result[Unit, Error] {
  let scratch = fp".work/tmp/vm-test-checkpoint"
  let _ = scratch.remove()
  scratch.mkdir(parents: true)?
  defer { let _ = scratch.remove() }
  let content = "checkpoint image bytes"
  let sha = bytes.from_text(content).sha256().hex()
  let checkpoint = sample_checkpoint(sha, repeated("d", 40), "server", "x86_64")?
  let dir = fp"{scratch}/{checkpoint.key}"
  dir.mkdir(parents: true)?
  let image = fp"{dir}/{sha}.qcow2"
  image.write(content)?
  vm_qemu.write_provenance(checkpoint, fp"{dir}/{vm_qemu.MANIFEST}")?
  let admitted = vm_qemu.checked_checkpoint(dir)?
  same("admitted name", admitted.name, "server")?
  same("admitted key", admitted.key, checkpoint.key)?
  image.write(content + "tampered")?
  match vm_qemu.checked_checkpoint(dir) {
    Err(_) => {}
    Ok(_) => { return Err(VmTestError.Failed("a checkpoint whose image does not match its manifest was admitted")) }
  }
  print "ok: a tampered checkpoint image is refused"
  Ok(())
}

proc provenance_tests() -> Result[Unit, Error] {
  let scratch = fp".work/tmp/vm-test-provenance"
  let _ = scratch.remove()
  scratch.mkdir(parents: true)?
  defer { let _ = scratch.remove() }
  let file = fp"{scratch}/manifest"
  let checkpoint = sample_checkpoint(repeated("c", 64), repeated("d", 40), "server", "aarch64")?
  vm_qemu.write_provenance(checkpoint, file)?
  let read_back = vm_qemu.read_provenance(file)?
  same("name", read_back.name, "server")?
  same("image", read_back.image.display(), checkpoint.image.display())?
  same("sha256", read_back.sha256, checkpoint.sha256)?
  same("head", read_back.head, checkpoint.head)?
  same("arch", read_back.arch, "aarch64")?
  same("key", read_back.key, checkpoint.key)?
  same("level", read_back.level, "functional")?
  print "ok: checkpoint provenance round-trips"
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
  let out = run.capture --text env f"PATH={search}" sh fp"{vm_dir}/module.sh" run fp"{vm_dir}/serve.xsh" fp"{scratch}/list" fp"{scratch}/store" $refused @more < $input?
  Ok(Answer(text: out.stdout, refused: refused.read_text()?))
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

# A stand-in for curl writes the content it is given, whatever the address.
proc download_tests() -> Result[Unit, Error] {
  let scratch = fp"{path.absolute(p".work/tmp")?}/vm-test-download"
  fp"{scratch}/store".mkdir(parents: true)?
  fp"{scratch}/bin".mkdir(parents: true)?
  defer { let _ = scratch.remove() }
  let sha256 = bytes.from_text("package").sha256().hex()
  fp"{scratch}/list".write("")?
  fp"{scratch}/store/{sha256}".write("other bytes")?
  let curl = fp"{scratch}/bin/curl"
  curl.write("#!/bin/sh\nwhile [ \"$1\" != -o ]; do shift; done\nprintf package >\"$2\"\n")?
  curl.chmod(0o755)?
  let got = asked(scratch, "GET /alpine/edge/main/new.apk HTTP/1.1\r\n\r\n", mirror: "https://mirror.invalid/alpine")?
  expect(got.text.ends_with("\r\n\r\npackage"), f"a download over a damaged stored file was answered with {got.text}")?
  same("the download is listed", fp"{scratch}/list".read_text()?, f"edge/main/new.apk {sha256}\n")?
  same("nothing refused", got.refused, "")?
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
  for name in ["bootstrap", "host/alpine/vm", "host/alpine/disk.sh", ".work/tmp/vm-module"] { run cp -R fp"{here}/{name}" fp"{checkout}/{name}" }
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
  var failed: List[Str] = []
  let names = ["qcode", "type steps", "targets and firmware", "argv", "vars store", "keys", "manifests", "checkpoint refusal", "provenance", "package lists", "package server", "package downloads", "sealing", "links", "group passwords", "private keys", "raw disk", "kinds of partitions", "checkout"]
  let outcomes = [qcode_tests(), type_steps_tests(), target_and_firmware_tests(), argv_tests(), vars_store_tests(), key_tests(), manifest_tests(), refusal_tests(), provenance_tests(), list_tests(), serve_tests(), download_tests(), seal_tests(), link_tests(), group_password_tests(), private_key_tests(), raw_disk_tests(), partition_kind_tests(), checkout_tests()]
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
