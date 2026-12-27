##! Build a bootable disk of an Alpine host in the control-plane or the server mode, from packages that a lock lists.

use vmlib.vm
use guest
use checkpoint
use sealed
use store
use vm_qemu

error DiskError = Failed(message: Str)

enum Mode { ControlPlane, Server }

# Without OUT a new lock is made. WORK is where the directory for the guest's disk, logs and sockets is made.
type Request = {mode: Mode, lock: Path, store: Path, out: Path?, finish: Path?, work: Path?}
# COMMAND puts a random text, which the guest reads from FILE in the share, where a machine would keep its own.
type Plant = {what: Str, file: Str, command: Str}

const USAGE = "usage: disk.sh build --lock FILE --store DIRECTORY --out DIRECTORY [--mode control-plane|server] [--finish SCRIPT] [--work DIRECTORY]\n       disk.sh lock --lock FILE --store DIRECTORY [--mode control-plane|server] [--finish SCRIPT] [--work DIRECTORY]"
# What a server disk leaves out: a key of its own at GitHub, the container engine, and sync's tools except these.
const SERVER_SKIPS = "github containers tools"
const SERVER_TOOLS = ["mold", "jaq", "rg", "fd"]
const LAUNCHER = "smolrunners-launcher"
const DISK_SIZE = "8G"
const USER = "josh"
# Known only while the disk is being built: sealing turns both passwords off.
const PASSWORD = "unsealed"
const MIRROR_IN_GUEST = "http://10.0.2.100/alpine"
const CHECKOUT = "/home/josh/usr"
# Sealing must remove these like everything else of their kind. The log line is written twice, since one could lie
# across two blocks that are not neighbours.
const PLANTS = [
  Plant(what: "canary SSH host key", file: "canary-key", command: "cat /media/share/canary-key > /etc/ssh/ssh_host_canary_key"),
  Plant(what: "canary log line", file: "canary-log", command: "logger < /media/share/canary-log && logger < /media/share/canary-log"),
  Plant(what: "canary random seed", file: "canary-seed", command: "cat /media/share/canary-seed > /var/lib/seedrng/seed.canary"),
  Plant(what: "canary password", file: "canary-password", command: "echo \"root:$(cat /media/share/canary-password)\" | chpasswd -e"),
]
# The disk as the system that seals it sees it, with the partitions that setup-alpine makes.
const BOOT_PARTITION = "/dev/sda1"
const ROOT_PARTITION = "/dev/sda3"

proc say(message: Str) -> Result[Unit, Error] {
  let _ = unix.write_fd(2, bytes.from_text(f"disk: {message}\n"))?
  Ok()
}

pure failed(message: Str) -> Error {
  DiskError.Failed(message)
}

proc qemu_img(argv: List[Str]) -> Result[Unit, Error] {
  let done = run.capture --text qemu-img @argv?
  if !done.status.ok { return Err(failed(f"qemu-img {argv[0]} failed: {done.stderr.trim()}")) }
  Ok()
}

pure mode_name(mode: Mode) -> Str {
  match mode {
    ControlPlane => "control-plane"
    Server => "server"
  }
}

pure mode_of(name: Str) -> Result[Mode, Error] {
  match name {
    "control-plane" => Ok(.ControlPlane)
    "server" => Ok(.Server)
    else => Err(failed(USAGE))
  }
}

pure requested(words: List[Str]) -> Result[Request, Error] {
  var given: Map[Str] = {}
  if words.len() % 2 == 0 or words[0] not in ["build", "lock"] { return Err(failed(USAGE)) }
  for i in range(words.len() / 2) {
    let name = words[i * 2 + 1]
    if name not in ["--mode", "--lock", "--store", "--out", "--finish", "--work"] or name in given { return Err(failed(USAGE)) }
    given[name] = words[i * 2 + 2]
  }
  if "--lock" not in given or "--store" not in given or "--out" in given != (words[0] == "build") { return Err(failed(USAGE)) }
  Ok(Request(mode: mode_of(given.get("--mode") ?? "control-plane")?,
             lock: fp"{given.get("--lock")?}", store: fp"{given.get("--store")?}",
             out: if "--out" in given { fp"{given.get("--out")?}" } else { null },
             finish: if "--finish" in given { fp"{given.get("--finish")?}" } else { null },
             work: if "--work" in given { fp"{given.get("--work")?}" } else { null }))
}

# The program with which agent-admit limits a server's jobs. Its release is private, so it is not downloaded.
proc launcher(request: Request, root: Path, arch: Str) -> Result[store.Pin?, Error] {
  if request.mode == .ControlPlane { return Ok(null) }
  let pin = store.launcher_pin(root)?
  if pin.target != f"{arch}-unknown-linux-musl" {
    say(f"no {LAUNCHER} is pinned for {arch}: jobs on this disk run without a budget")?
    return Ok(null)
  }
  match store.checked(request.store, pin.sha256) {
    Ok(_) => Ok(store.Pin(name: LAUNCHER, url: "", size: 0, sha256: pin.sha256))
    Err(failure) => Err(failed(f"{failure.message}; copy {LAUNCHER} of {pin.tag} there under that name, for example from /usr/local/bin of a host that has it"))
  }
}

# Everything the guest will be given is put in the store before it starts, except what only a new lock can name.
proc gather(request: Request, live: Bool, list: Path, iso_path: Str, pinned: List[store.Pin]) -> Result[Path, Error] {
  for seed in pinned { let _ = store.ensure(request.store, seed.sha256, seed.url)? }
  if live {
    let iso = store.fetch(request.store, f"{guest.MIRROR}/{iso_path}")?
    list.write(f"{iso_path} {iso}\n")?
    return Ok(fp"{request.store}/{iso}")
  }
  let entries = store.parse(request.lock.read_text()?)?
  for {key: path, value: sha256} in entries { let _ = store.ensure(request.store, sha256, f"{guest.MIRROR}/{path}")? }
  if iso_path not in entries { return Err(failed(f"{request.lock} does not list {iso_path}; make a new lock")) }
  request.lock.copy(to: list)?
  Ok(fp"{request.store}/{entries.get(iso_path)?}")
}

proc share(root: Path, here: Path, work: Path, request: Request, pinned: List[store.Pin]) -> Result[Unit, Error] {
  let share = fp"{work}/share"
  share.mkdir(parents: true)?
  let bundle = run.capture --text git -C $root bundle create -q fp"{share}/usr.bundle" "HEAD"?
  if !bundle.status.ok { return Err(failed(f"git bundle create failed: {bundle.stderr.trim()}")) }
  fp"{root}/host/setup.sh".copy(to: fp"{share}/setup.sh")?
  for seed in pinned { fp"{request.store}/{seed.sha256}".copy(to: fp"{share}/{seed.name}")? }
  # Where sync finds these files when it asks for their addresses.
  fp"{share}/tools.json".write(json.encode({[seed.url]: {path: f"/media/share/{seed.name}"} for seed in pinned})?)?
  if let finish = request.finish { finish.copy(to: fp"{share}/finish")? }
  for name in ["seal.xsh", "sealed.xsh"] { fp"{here}/{name}".copy(to: fp"{share}/{name}")? }
  var answers = fp"{here}/answers".read_text()?
  for change in [["HOSTNAMEOPTS=homevm", "HOSTNAMEOPTS=alpine"], ["SSHDOPTS=none", "SSHDOPTS=openssh"], ["NTPOPTS=none", "NTPOPTS=chrony"]] {
    if change[0] not in answers { return Err(failed(f"vm/answers has no {change[0]}")) }
    answers = answers.replace(change[0], with: change[1])
  }
  fp"{share}/answers".write(answers)?
  Ok()
}

proc provision(rig: guest.Rig, mode: Mode, has_launcher: Bool) -> Result[Unit, Error] {
  let locks = f"{CHECKOUT}/bootstrap/xsh-runtime.lock {CHECKOUT}/bootstrap/xsh-library.lock"
  let seed = f"SYNC_XSH_ASSET=/media/share/xsh SYNC_XSH_LIBRARY_ASSET=/media/share/library.zip sh {CHECKOUT}/bootstrap/xsh-library-run {rig.arch}-unknown-linux-musl {locks} --startup"
  let skips = if mode == .Server { SERVER_SKIPS } else { "" }
  let given = if has_launcher { f"LAUNCHER_FILE=/media/share/{LAUNCHER} " } else { "" }
  # The server mode refuses a user without a usable password. Sealing removes it.
  let password = if mode == .Server { f"echo '{USER}:{PASSWORD}' | chpasswd" } else { f"echo '{USER}:*' | chpasswd -e" }
  let tools = if mode == .Server { [f"su {USER} -c 'cd {CHECKOUT} && SYNC_XSH_OFFLINE_URLS=/media/share/tools.json sh sync tools {SERVER_TOOLS.join(" ")}'"] } else { [] }
  let running = guest.boot(rig)?
  errdefer { let _ = vm.stop(running) }
  guest.login(rig)?
  guest.mount_share(rig)?
  for command in [
    password,
    "apk add -q git",
    f"su {USER} -c 'git clone -q /media/share/usr.bundle {CHECKOUT} && git -C {CHECKOUT} remote set-url origin https://github.com/joshuarli/usr'",
    f"{seed} && cd {CHECKOUT} && su {USER} -c '{seed}'",
    # Without a terminal, Tailscale is left logged out instead of waiting for someone to authorize it.
    f"{given}INSTALL_MODE={mode_name(mode)} USER_NAME={USER} SETUP_SKIP='{skips}' sh {CHECKOUT}/host/alpine/install.sh > /root/install.log 2>&1 || {{ cat /root/install.log; false; }}",
  ] + tools { guest.must(rig, command, 1800000)? }
  guest.poweroff(rig, running)
}

proc canaries(share: Path) -> Result[List[sealed.Canary], Error] {
  let random = unix.open_fd(p"/dev/urandom")?
  defer { let _ = unix.close_fd(random) }
  var made: List[sealed.Canary] = []
  for plant in PLANTS {
    let text = unix.read_fd(random, 32)?.sha256().hex()
    fp"{share}/{plant.file}".write(text + "\n")?
    made += [sealed.Canary(what: plant.what, text:)]
  }
  Ok(made)
}

# Start the disk on firmware that has never seen it, as another machine would, and make the last changes that need it
# to run.
proc prove_and_finish(rig: guest.Rig, mode: Mode, finish: Bool) -> Result[Unit, Error] {
  let _ = vm_qemu.prepare_vars_store(rig.firmware, rig.work)?
  let running = guest.boot(rig)?
  errdefer { let _ = vm.stop(running) }
  guest.login(rig)?
  guest.must(rig, f"USER_NAME={USER} sh {CHECKOUT}/host/alpine/verify.sh {mode_name(mode)}", 600000)?
  guest.mount_share(rig)?
  if finish { guest.must(rig, "sh /media/share/finish", 1800000)? }
  guest.must(rig, f"printf '{guest.MIRROR}/edge/main\\n{guest.MIRROR}/edge/community\\n' > /etc/apk/repositories")?
  for plant in PLANTS { guest.must(rig, plant.command)? }
  guest.must(rig, "umount /media/share && rmdir /media/share")?
  guest.poweroff(rig, running)
}

# Seal the disk, which has been shut down for the last time, and examine it. The installer image mounts it and starts
# nothing from it, so nothing is written behind the seal's back. The disk is raw here because only then does the guest
# give back every free block: qcow2 keeps what is smaller than its clusters. Returns the raw disk.
proc seal(rig: guest.Rig, iso: Path, planted: List[sealed.Canary]) -> Result[Path, Error] {
  let disk = fp"{rig.work}/disk.raw"
  qemu_img(["convert", "-O", "raw", f"{rig.work}/disk.qcow2", disk.display()])?
  # An examination that does not see them now would prove nothing later.
  let before = [found.what for found in sealed.scan(disk, planted)?]
  for what in [canary.what for canary in planted] + [sealed.PRIVATE_KEY] {
    if what not in before { return Err(failed(f"the examination does not find the {what} on the disk that is not sealed yet")) }
  }
  qemu_img(["create", "-q", "-f", "qcow2", f"{rig.work}/disk.qcow2", "1M"])?
  let running = guest.boot({...rig, nic: "none", devices: [
    "-device", "virtio-scsi-pci",
    "-drive", f"file={vm.qemu_option_value(disk.display())},format=raw,discard=unmap,detect-zeroes=unmap,if=none,id=sealed",
    "-device", "scsi-hd,drive=sealed",
    "-drive", f"file={vm.qemu_option_value(iso.display())},if=none,id=iso,media=cdrom,readonly=on",
    "-device", "scsi-cd,drive=iso,bootindex=0",
  ]})?
  errdefer { let _ = vm.stop(running) }
  guest.login(rig)?
  guest.mount_share(rig)?
  for command in [
    "modprobe xfs",
    f"mount -t xfs {ROOT_PARTITION} /mnt && mount -t vfat {BOOT_PARTITION} /mnt/boot/efi",
    "/media/share/xsh /media/share/seal.xsh -- erase /mnt",
    # A file's blocks are certain to be free only after its filesystem is unmounted.
    "umount /mnt/boot/efi /mnt",
    f"mount -t xfs {ROOT_PARTITION} /mnt && mount -t vfat {BOOT_PARTITION} /mnt/boot/efi",
    "fstrim /mnt && fstrim /mnt/boot/efi",
    "umount /mnt/boot/efi /mnt",
    f"mount -t xfs -o ro {ROOT_PARTITION} /mnt && mount -t vfat -o ro {BOOT_PARTITION} /mnt/boot/efi",
    "/media/share/xsh /media/share/seal.xsh -- examine /mnt",
    "umount /mnt/boot/efi /mnt",
  ] { guest.must(rig, command, 600000)? }
  guest.poweroff(rig, running)?
  sealed.clear_unused(disk)?
  let left = sealed.scan(disk, planted)?
  if !left.is_empty() {
    return Err(sealed.SealError.Unsealed(f"the raw disk still holds:\n{[f"{found.what} at byte {found.at}" for found in left].join("\n")}"))
  }
  Ok(disk)
}

# Another machine must still get to a login prompt with the sealed disk. What it writes stays in an overlay.
proc prove_start(rig: guest.Rig, disk: Path) -> Result[Unit, Error] {
  qemu_img(["create", "-q", "-f", "qcow2", "-b", disk.display(), "-F", "raw", f"{rig.work}/disk.qcow2"])?
  let _ = vm_qemu.prepare_vars_store(rig.firmware, rig.work)?
  vm.stop(guest.boot(rig)?)
}

proc write_lock(request: Request, list: Path, old: Map[Str]) -> Result[Unit, Error] {
  let new = store.parse(list.read_text()?)?
  request.lock.write_atomic(store.render(new))?
  let changes = store.difference(old, new)
  for change in changes { print $change }
  say(f"{request.lock}: {new.keys().len()} files, {changes.len()} changes")
}

# The manifest describes the copies that the guest was given: the caller's files may have changed since.
proc write_disk(request: Request, disk: Path, out: Path, work: Path, arch: Str, revision: Str) -> Result[Unit, Error] {
  let part = fp"{out}/.part-{process.current_pid()?}"
  defer { let _ = part.remove() }
  qemu_img(["convert", "-f", "raw", "-O", "qcow2", disk.display(), part.display()])?
  let text = json.encode({
    arch: arch,
    mode: mode_name(request.mode),
    exposure: checkpoint.exposure_name(.Sealed),
    seal_sha256: hash.digest_file(fp"{work}/share/sealed.xsh", "sha256")?.hex(),
    usr: revision,
    lock_sha256: hash.digest_file(fp"{work}/list", "sha256")?.hex(),
    finish_sha256: if request.finish != null { hash.digest_file(fp"{work}/share/finish", "sha256")?.hex() } else { "" },
    disk_sha256: hash.digest_file(part, "sha256")?.hex(),
  })?
  let manifest = fp"{out}/manifest.json"
  let _ = manifest.remove()
  part.rename(to: fp"{out}/disk.qcow2", overwrite: true)?
  manifest.write_atomic(text + "\n")?
  say(f"{out}/disk.qcow2 is ready")
}

proc quoted(words: List[Str]) -> Result[Str, Error] {
  for word in words { if "'" in word { return Err(failed(f"a path may not contain a quote: {word}")) } }
  Ok([f"'{word}'" for word in words].join(" "))
}

proc main() -> Result[Unit, Error] {
  let asked = requested(args)?
  let request = {...asked, lock: path.absolute(asked.lock)?, store: path.absolute(asked.store)?}
  let live = request.out == null
  let old = if live and request.lock.exists()? { store.parse(request.lock.read_text()?)? } else { {} }
  if let out = request.out { out.mkdir(parents: true)? } else { request.lock.parent().mkdir(parents: true)? }
  let here = path.absolute(process.script_path()?)?.parent()
  let root = fp"{here}/../../..".resolve()?
  # module.sh keeps its files in .work.
  if (run.text git -C $root status --porcelain -- ":(exclude).work"?).trim() != "" { return Err(failed("commit changes first; the disk gets HEAD")) }
  let revision = (run.text git -C $root rev-parse "HEAD"?).trim()
  let base = path.absolute(request.work ?? fp"{root}/.work")?
  base.mkdir(parents: true)?
  let work = fp"{(run.text mktemp -d f"{base}/disk.XXXXXX"?).trim()}"
  errdefer { let _ = say(f"the logs are in {work}") }
  let arch = vm.host_target()?.arch
  let config = vm.qemu_config(vm.host_target()?)?
  let firmware = vm.firmware(config)?
  let list = fp"{work}/list"
  let refused = fp"{work}/refused"
  refused.write("")?
  let limits = launcher(request, root, arch)?
  var pinned = store.pins(root, arch)?
  if request.mode == .Server { pinned += store.tool_pins(root, arch, SERVER_TOOLS)? }
  if let pin = limits { pinned += [pin] }
  let iso = gather(request, live, list, guest.iso_path(arch), pinned)?
  share(root, here, work, request, pinned)?
  let planted = canaries(fp"{work}/share")?
  qemu_img(["create", "-q", "-f", "qcow2", f"{work}/disk.qcow2", DISK_SIZE])?
  let _ = vm_qemu.prepare_vars_store(firmware, work)?
  let serve = quoted([fp"{here}/module.sh".display(), "run", fp"{here}/serve.xsh".display(), list.display(), request.store.display(), refused.display()]
                     + (if live { [guest.MIRROR] } else { [] }))?
  # restrict=on leaves the guest one address to reach, and QEMU answers there with serve.xsh.
  let rig = guest.Rig(work:, arch:, config:, firmware:, mirror: MIRROR_IN_GUEST, root_password: PASSWORD, user_password: PASSWORD,
                      nic: f"user,model=virtio-net-pci,restrict=on,guestfwd=tcp:10.0.2.100:80-cmd:sh {vm.qemu_option_value(serve)}", devices: [])
  say("installing Alpine")?
  guest.install(rig, iso)?
  say(f"provisioning {mode_name(request.mode)}")?
  provision(rig, request.mode, limits != null)?
  say("starting the disk on new firmware")?
  prove_and_finish(rig, request.mode, request.finish != null)?
  let refusals = refused.read_text()?.lines()
  if !refusals.is_empty() { return Err(failed(f"the guest did not get every file it asked for:\n{refusals.join("\n")}")) }
  if let out = request.out {
    say("sealing and examining the disk")?
    let disk = seal(rig, iso, planted)?
    say("starting the sealed disk")?
    prove_start(rig, disk)?
    write_disk(request, disk, out, work, arch, revision)?
  } else {
    write_lock(request, list, old)?
  }
  work.remove()
}

match main() {
  Ok(_) => exit 0
  Err(failure) => {
    eprint f"disk: {failure.message}"
    exit 1
  }
}
