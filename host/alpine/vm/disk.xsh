##! Build a bootable disk of an Alpine host in the control-plane mode, from packages that a lock lists.

use vmlib.vm
use guest
use store
use vm_qemu

error DiskError = Failed(message: Str)

# Without OUT a new lock is made. WORK is where the directory for the guest's disk, logs and sockets is made.
type Request = {lock: Path, store: Path, out: Path?, finish: Path?, work: Path?}
type Seed = {name: Str, url: Str, sha256: Str}

const USAGE = "usage: disk.sh build --lock FILE --store DIRECTORY --out DIRECTORY [--finish SCRIPT] [--work DIRECTORY]\n       disk.sh lock --lock FILE --store DIRECTORY [--finish SCRIPT] [--work DIRECTORY]"
const DISK_SIZE = "8G"
const USER = "josh"
# Known only while the disk is being built: seal() turns both passwords off.
const PASSWORD = "unsealed"
const MIRROR_IN_GUEST = "http://10.0.2.100/alpine"
const CHECKOUT = "/home/josh/usr"
const SEAL = [
  "rc-service tailscale stop; rm -rf /var/lib/tailscale /var/cache/tailscale",
  "rm -rf /var/lib/seedrng && rc-service seedrng zap",
  "rm -f /etc/ssh/ssh_host_* /etc/machine-id /var/lib/dbus/machine-id",
  "rm -rf /var/cache/apk/* /root/install.log /root/.ash_history /home/josh/.ash_history && find /var/log -type f -delete",
  "echo 'root:*' | chpasswd -e",
  "rm -f /etc/passwd- /etc/shadow- /etc/group- /etc/gshadow-",
  "! awk -F: '$2 !~ /^[!*]/' /etc/shadow | grep .",
]

proc say(message: Str) -> Result[Unit, Error] {
  let _ = unix.write_fd(2, bytes.from_text(f"disk: {message}\n"))?
  Ok()
}

pure failed(message: Str) -> Error {
  DiskError.Failed(message)
}

pure requested(words: List[Str]) -> Result[Request, Error] {
  var given: Map[Str] = {}
  if words.len() % 2 == 0 or words[0] not in ["build", "lock"] { return Err(failed(USAGE)) }
  for i in range(words.len() / 2) {
    let name = words[i * 2 + 1]
    if name not in ["--lock", "--store", "--out", "--finish", "--work"] or name in given { return Err(failed(USAGE)) }
    given[name] = words[i * 2 + 2]
  }
  if "--lock" not in given or "--store" not in given or "--out" in given != (words[0] == "build") { return Err(failed(USAGE)) }
  Ok(Request(lock: fp"{given.get("--lock")?}", store: fp"{given.get("--store")?}",
             out: if "--out" in given { fp"{given.get("--out")?}" } else { null },
             finish: if "--finish" in given { fp"{given.get("--finish")?}" } else { null },
             work: if "--work" in given { fp"{given.get("--work")?}" } else { null }))
}

# What the checkout pins and would download from GitHub, which the guest cannot reach.
proc seeds(root: Path, arch: Str) -> Result[List[Seed], Error] {
  var found: List[Seed] = []
  for pin in [
    {name: "xsh", lock: "xsh-runtime.lock", row: f"{arch}-unknown-linux-musl"},
    {name: "library.zip", lock: "xsh-library.lock", row: "archive"},
  ] {
    for line in fp"{root}/bootstrap/{pin.lock}".read_text()?.lines() {
      let fields = line.split(" ")
      if fields[0] == pin.row { found += [Seed(name: pin.name, url: fields[1], sha256: fields[3])] }
    }
  }
  if found.len() != 2 { return Err(failed(f"the locks in bootstrap do not each pin one file for {arch}")) }
  Ok(found)
}

# Everything the guest will be given is in the store, or is put there when a new lock is being made.
proc gather(request: Request, live: Bool, list: Path, iso_path: Str, pinned: List[Seed]) -> Result[Path, Error] {
  if live {
    let iso = store.fetch(request.store, f"{guest.MIRROR}/{iso_path}")?
    list.write(f"{iso_path} {iso}\n")?
    for seed in pinned {
      match store.checked(request.store, seed.sha256) {
        Ok(_) => {}
        Err(_) => {
          let _ = store.fetch(request.store, seed.url)?
          let _ = store.checked(request.store, seed.sha256)?
        }
      }
    }
    return Ok(fp"{request.store}/{iso}")
  }
  let entries = store.parse(request.lock.read_text()?)?
  for sha256 in entries.values() + [seed.sha256 for seed in pinned] { let _ = store.checked(request.store, sha256)? }
  if iso_path not in entries { return Err(failed(f"{request.lock} does not list {iso_path}; make a new lock")) }
  request.lock.copy(to: list)?
  Ok(fp"{request.store}/{entries.get(iso_path)?}")
}

proc share(root: Path, here: Path, work: Path, request: Request, pinned: List[Seed]) -> Result[Unit, Error] {
  let share = fp"{work}/share"
  share.mkdir(parents: true)?
  let bundle = run.capture --text git -C $root bundle create -q fp"{share}/usr.bundle" "HEAD"?
  if !bundle.status.ok { return Err(failed(f"git bundle create failed: {bundle.stderr.trim()}")) }
  fp"{root}/host/setup.sh".copy(to: fp"{share}/setup.sh")?
  for seed in pinned { fp"{request.store}/{seed.sha256}".copy(to: fp"{share}/{seed.name}")? }
  if let finish = request.finish { finish.copy(to: fp"{share}/finish")? }
  var answers = fp"{here}/answers".read_text()?
  for change in [["HOSTNAMEOPTS=homevm", "HOSTNAMEOPTS=alpine"], ["SSHDOPTS=none", "SSHDOPTS=openssh"], ["NTPOPTS=none", "NTPOPTS=chrony"]] {
    if change[0] not in answers { return Err(failed(f"vm/answers has no {change[0]}")) }
    answers = answers.replace(change[0], with: change[1])
  }
  fp"{share}/answers".write(answers)?
  Ok()
}

proc provision(rig: guest.Rig) -> Result[Unit, Error] {
  let locks = f"{CHECKOUT}/bootstrap/xsh-runtime.lock {CHECKOUT}/bootstrap/xsh-library.lock"
  let seed = f"SYNC_XSH_ASSET=/media/share/xsh SYNC_XSH_LIBRARY_ASSET=/media/share/library.zip sh {CHECKOUT}/bootstrap/xsh-library-run {rig.arch}-unknown-linux-musl {locks} --startup"
  let running = guest.boot(rig)?
  errdefer { let _ = vm.stop(running) }
  guest.login(rig)?
  guest.mount_share(rig)?
  for command in [
    f"echo '{USER}:*' | chpasswd -e",
    "apk add -q git",
    f"su {USER} -c 'git clone -q /media/share/usr.bundle {CHECKOUT} && git -C {CHECKOUT} remote set-url origin https://github.com/joshuarli/usr'",
    f"{seed} && cd {CHECKOUT} && su {USER} -c '{seed}'",
    # Without a terminal, Tailscale is left logged out instead of waiting for someone to authorize it.
    f"INSTALL_MODE=control-plane USER_NAME={USER} sh {CHECKOUT}/host/alpine/install.sh > /root/install.log 2>&1 || {{ cat /root/install.log; false; }}",
  ] { guest.must(rig, command, 1800000)? }
  guest.poweroff(rig, running)
}

# Start the disk on firmware that has never seen it, as another machine would.
proc prove_and_seal(rig: guest.Rig, finish: Bool) -> Result[Unit, Error] {
  let _ = vm_qemu.prepare_vars_store(rig.firmware, rig.work)?
  let running = guest.boot(rig)?
  errdefer { let _ = vm.stop(running) }
  guest.login(rig)?
  guest.must(rig, f"USER_NAME={USER} sh {CHECKOUT}/host/alpine/verify.sh control-plane", 600000)?
  if finish {
    guest.mount_share(rig)?
    guest.must(rig, "sh /media/share/finish", 1800000)?
    guest.must(rig, "umount /media/share")?
  }
  guest.must(rig, f"printf '{guest.MIRROR}/edge/main\\n{guest.MIRROR}/edge/community\\n' > /etc/apk/repositories")?
  for command in SEAL { guest.must(rig, command)? }
  guest.poweroff(rig, running)
}

proc write_lock(request: Request, list: Path, old: Map[Str]) -> Result[Unit, Error] {
  let new = store.parse(list.read_text()?)?
  request.lock.write_atomic(store.render(new))?
  let changes = store.difference(old, new)
  for change in changes { print $change }
  say(f"{request.lock}: {new.keys().len()} files, {changes.len()} changes")
}

# The manifest describes the copies that the guest was given: the caller's files may have changed since.
proc write_disk(request: Request, out: Path, work: Path, arch: Str, revision: Str) -> Result[Unit, Error] {
  let part = fp"{out}/.part-{process.current_pid()?}"
  defer { let _ = part.remove() }
  let converted = run.capture --text qemu-img convert -O qcow2 fp"{work}/disk.qcow2" $part?
  if !converted.status.ok { return Err(failed(f"qemu-img convert failed: {converted.stderr.trim()}")) }
  let text = json.encode({
    arch: arch,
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
  let pinned = seeds(root, arch)?
  let iso = gather(request, live, list, guest.iso_path(arch), pinned)?
  share(root, here, work, request, pinned)?
  let made = run.capture --text qemu-img create -q -f qcow2 fp"{work}/disk.qcow2" $DISK_SIZE?
  if !made.status.ok { return Err(failed(f"qemu-img create failed: {made.stderr.trim()}")) }
  let _ = vm_qemu.prepare_vars_store(firmware, work)?
  let serve = quoted([fp"{here}/module.sh".display(), "run", fp"{here}/serve.xsh".display(), list.display(), request.store.display(), refused.display()]
                     + (if live { [guest.MIRROR] } else { [] }))?
  # restrict=on leaves the guest one address to reach, and QEMU answers there with serve.xsh.
  let rig = guest.Rig(work:, arch:, config:, firmware:, mirror: MIRROR_IN_GUEST, root_password: PASSWORD, user_password: PASSWORD,
                      nic: f"user,model=virtio-net-pci,restrict=on,guestfwd=tcp:10.0.2.100:80-cmd:sh {vm.qemu_option_value(serve)}", devices: [])
  say("installing Alpine")?
  guest.install(rig, iso)?
  say("provisioning control-plane")?
  provision(rig)?
  say("starting the disk on new firmware")?
  prove_and_seal(rig, request.finish != null)?
  let refusals = refused.read_text()?.lines()
  if !refusals.is_empty() { return Err(failed(f"the guest did not get every file it asked for:\n{refusals.join("\n")}")) }
  if let out = request.out { write_disk(request, out, work, arch, revision)? } else { write_lock(request, list, old)? }
  work.remove()
}

match main() {
  Ok(_) => exit 0
  Err(failure) => {
    eprint f"disk: {failure.message}"
    exit 1
  }
}
