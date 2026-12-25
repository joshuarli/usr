##! Set up an emulated ThinkPad X200 (Core 2 Duo P8600, BIOS, SATA disk) from the public setup command, answering only what a
##! person at its keyboard is asked. The processor is emulated without KVM, so an instruction it lacks ends the program that
##! uses it. Every stage leaves a disk that --from can start from.

use vmlib.vm
use guest

error X200Test = Failed(message: Str)

const PASSWORD = "homevmuser"
const DISK = "/dev/sda"
const DISK_SIZE = "40G"
const MINUTE = 60000
const SETUP = "wget -O - https://17166969.xyz/setup.sh | sh"
const CHECKOUT = "/home/josh/usr"
const UNDER_TEST = "refs/x200/under-test"
# What the person can do on the finished laptop. Each runs in a login shell of theirs, with the PATH of an interactive one.
const USES = [
  "command -v ish && test -L ~/.config/git/config",
  "cd ~/usr && sh sync doctor",
  "for tool in rg fd python3 uv gh tmux curl git; do $tool --version >/dev/null 2>&1 || $tool -V || exit 1; done; ssh -V",
  "gh --version && printf 'needle\\n' > /tmp/hay && rg needle /tmp/hay && fd -g hay /tmp",
  "python3 -c 'import ssl, sqlite3, lzma; print(ssl.OPENSSL_VERSION)' && uv venv -q /tmp/venv && /tmp/venv/bin/python -c 'print(1)'",
  "tmux new-session -d -s x200 'sleep 60' && tmux list-sessions && tmux kill-session -t x200",
  "git clone -q https://github.com/laputa-systems/buildlib /tmp/clone && git -C /tmp/clone fsck",
  "cd /tmp/clone && git commit -q --allow-empty -m 'fix(test): accept a good subject'",
  "cd /tmp/clone && ! git commit -q --allow-empty -m 'Bad subject.'",
  "ssh -o BatchMode=yes -o StrictHostKeyChecking=accept-new git@github.com 2>&1 | grep 'Permission denied (publickey)'",
]
# Left out on a processor that cannot run them. usr's own files that carry these names are in the checkout.
const OMITTED = ["bun", "bunx", "opencode", "codex", "claude", "devin", "pi", "omp", "fx", "agy", "node", "libJavaScriptCore*", "libjsc*"]
const STAGES = ["installed", "converted", "edge", "provisioned"]
const USAGE = "usage: vm-x200.sh [--from installed|converted|edge|provisioned] [--until installed|converted|edge|provisioned] [--ref REVISION]"

# REF is empty for what is published. A revision of this repository is what the guest finds in ~/usr, with its setup.sh.
type Test = {rig: guest.Rig, ref: Str, ssh_port: Int}
type Options = {from: Str, until: Str, ref: Str}
type Answer = {prompt: Str, reply: Str}

proc say(message: Str) -> Result[Unit, Error] {
  print f"x200: {message}"
  Ok()
}

pure failed(message: Str) -> Error {
  X200Test.Failed(message)
}

pure options(words: List[Str]) -> Result[Options, Error] {
  var chosen = Options(from: "", until: "", ref: "")
  var index = 0
  while index < words.len() {
    if index + 1 >= words.len() { return Err(failed(USAGE)) }
    let value = words[index + 1]
    let word = words[index]
    if word == "--from" and value in STAGES {
      chosen = {...chosen, from: value}
    } else if word == "--until" and value in STAGES {
      chosen = {...chosen, until: value}
    } else if word == "--ref" {
      chosen = {...chosen, ref: value}
    } else {
      return Err(failed(USAGE))
    }
    index += 2
  }
  Ok(chosen)
}

# What the console says, without the bytes that are not ASCII, so that an offset into it stays right while it grows.
proc heard(rig: guest.Rig) -> Result[Str, Error] {
  let data = fp"{rig.work}/console.log".read_bytes()?
  bytes.from_ints([byte for byte in data if byte < 128])?.utf8()
}

# Answer each prompt that appears after OFFSET, and return the index of the first of ENDS to appear.
proc converse(rig: guest.Rig, offset: Int, answers: List[Answer], ends: List[Str], minutes: Int) -> Result[Int, Error] {
  let deadline = time.monotonic()? + minutes * MINUTE * 1000000
  var at = offset
  while time.monotonic()? < deadline {
    let text = heard(rig)?[at..]
    var next = -1
    var reply = ""
    for answer in answers {
      let parts = text.split(answer.prompt)
      if parts.len() > 1 {
        let end = parts[0].count_chars() + answer.prompt.count_chars()
        if next < 0 or end < next {
          next = end
          reply = answer.reply
        }
      }
    }
    if next >= 0 {
      at += next
      time.sleep(500ms)?
      guest.send(rig, reply)?
      continue
    }
    for i in range(ends.len()) { if ends[i] in text { return Ok(i) } }
    time.sleep(500ms)?
  }
  Err(failed(f"the console never said one of: {ends.join(" | ")}\n{guest.failure_tail(heard(rig)?)}"))
}

proc said(rig: guest.Rig) -> Result[Int, Error] {
  Ok(heard(rig)?.count_chars())
}

# Log in at the login prompt that is on the screen.
proc enter_as_josh(rig: guest.Rig) -> Result[Unit, Error] {
  let offset = said(rig)?
  guest.send(rig, "josh")?
  if converse(rig, offset, [Answer(prompt: "Password:", reply: PASSWORD)], ["$ ", "Login incorrect"], 5)? != 0 { return Err(failed("josh could not log in")) }
  Ok()
}

# Run the public setup command, or the same one with the setup.sh of the revision under test.
proc set_up(test: Test, answers: List[Answer], minutes: Int) -> Result[Unit, Error] {
  let command = if test.ref == "" { SETUP } else { f"cat {CHECKOUT}/host/setup.sh | sh" }
  if type_command(test.rig, command, answers, minutes)? != 0 { return Err(failed(f"setup.sh failed\n{guest.failure_tail(heard(test.rig)?)}")) }
  Ok()
}

# Run COMMAND as the person does, and return its exit status.
proc type_command(rig: guest.Rig, command: Str, answers: List[Answer], minutes: Int) -> Result[Int, Error] {
  let started = time.monotonic()?
  let offset = said(rig)?
  guest.send(rig, f"{command}; echo EN\"\"DED=$?.")?
  let ended = converse(rig, offset, answers + [Answer(prompt: "josh@homevm) password: ", reply: PASSWORD)], ["ENDED=0.", "ENDED=1.", "ENDED="], minutes)?
  say(f"{(time.monotonic()? - started) / 1000000000}s, status {if ended == 2 { "other" } else { f"{ended}" }}: {command}")?
  Ok(ended)
}

proc boot(test: Test) -> Result[vm.Guest, Error] {
  let started = time.monotonic()?
  let running = guest.boot(test.rig, [], 15 * MINUTE)?
  say(f"{(time.monotonic()? - started) / 1000000000}s to the login prompt")?
  Ok(running)
}

proc restart(test: Test, minutes: Int) -> Result[Unit, Error] {
  let started = time.monotonic()?
  let offset = said(test.rig)?
  guest.send(test.rig, "doas reboot")?
  let _ = converse(test.rig, offset, [Answer(prompt: "josh@homevm) password: ", reply: PASSWORD)], ["homevm login:"], minutes)?
  say(f"{(time.monotonic()? - started) / 1000000000}s to restart")?
  guest.login(test.rig)
}

proc image(rig: guest.Rig, stage: Str) -> Path { fp"{rig.work}/{stage}.qcow2" }

proc disk_from(rig: guest.Rig, stage: Str) -> Result[Unit, Error] {
  let _ = fp"{rig.work}/disk.qcow2".remove()
  vm.overlay(image(rig, stage), fp"{rig.work}/disk.qcow2")
}

# Keep the disk of the machine as STAGE, with root logged in on its console.
proc keep(test: Test, running: vm.Guest, stage: Str) -> Result[Unit, Error] {
  no_missing_instruction(test)?
  guest.poweroff(test.rig, running)?
  fp"{test.rig.work}/console.log".copy(to: fp"{test.rig.work}/{stage}.log", overwrite: true)?
  fp"{test.rig.work}/disk.qcow2".rename(to: image(test.rig, stage), overwrite: true)?
  say(f"stage {stage} is complete")
}

proc no_missing_instruction(test: Test) -> Result[Unit, Error] {
  guest.must(test.rig, "! { dmesg; cat /var/log/messages*; } 2>/dev/null | grep -E 'invalid opcode|SIGILL'")
}

proc bundle_revision(root: Path, ref: Str, bundle: Path) -> Result[Unit, Error] {
  let _ = run.text git -C $root update-ref $UNDER_TEST $ref?
  let _ = run.text git -C $root bundle create -q $bundle $UNDER_TEST?
}

# Give the guest the checkout that setup.sh would clone, at the revision under test.
proc plant_checkout(rig: guest.Rig) -> Result[Unit, Error] {
  guest.mount_share(rig)?
  guest.must(rig, "cp /media/share/usr.bundle /opt && umount /media/share && apk add -q git", 15 * MINUTE)?
  guest.must(rig, f"su josh -c 'git init -q -b under-test {CHECKOUT} && cd {CHECKOUT} && git remote add origin https://github.com/joshuarli/usr && git remote add bundle /opt/usr.bundle && git config remote.bundle.fetch +{UNDER_TEST}:refs/remotes/bundle/under-test && git fetch -q bundle && git reset -q --hard bundle/under-test && git config branch.under-test.remote bundle && git config branch.under-test.merge {UNDER_TEST}'")
}

proc install(test: Test) -> Result[Unit, Error] {
  let rig = test.rig
  let started = time.monotonic()?
  let iso = guest.ensure_iso(rig)?
  let made = run.capture --text qemu-img create -q -f qcow2 fp"{rig.work}/disk.qcow2" $DISK_SIZE?
  if !made.status.ok { return Err(failed(made.stderr.trim())) }
  let stable = f"{guest.MIRROR}/v3.24"
  guest.install(rig, iso, installer: f"APKREPOSOPTS='{stable}/main {stable}/community' DISKOPTS='-m sys -k lts {DISK}' ERASE_DISKS={DISK} setup-alpine -f /media/share/answers", timeout_ms: 60 * MINUTE)?
  say(f"{(time.monotonic()? - started) / 1000000000}s to install Alpine")?
  let running = boot(test)?
  errdefer { let _ = vm.stop(running) }
  guest.login(rig)?
  guest.must(rig, "cat /proc/mounts /proc/swaps /etc/fstab /etc/apk/repositories /etc/apk/world; uname -a; nproc; grep -m1 'model name' /proc/cpuinfo")?
  guest.must(rig, "grep -q ' / ext4 ' /proc/mounts && test ! -d /sys/firmware/efi && test \"$(nproc)\" = 2")?
  guest.must(rig, "! grep -qwE 'sse4_2|popcnt|avx|aes|bmi1|movbe' /proc/cpuinfo && grep -qw sse4_1 /proc/cpuinfo")?
  # An installer that reads its answers from a file does not ask for this password.
  guest.must(rig, f"echo 'josh:{PASSWORD}' | chpasswd")?
  if test.ref != "" { plant_checkout(rig)? }
  keep(test, running, "installed")
}

proc convert(test: Test) -> Result[Unit, Error] {
  let running = boot(test)?
  errdefer { let _ = vm.stop(running) }
  enter_as_josh(test.rig)?
  set_up(test, [Answer(prompt: "or press Enter to stop: ", reply: f"{DISK}3")], 60)?
  restart(test, 60)?
  keep(test, running, "converted")
}

proc switch_to_edge(test: Test) -> Result[Unit, Error] {
  let running = boot(test)?
  errdefer { let _ = vm.stop(running) }
  enter_as_josh(test.rig)?
  set_up(test, [], 90)?
  restart(test, 15)?
  keep(test, running, "edge")
}

proc provision(test: Test) -> Result[Unit, Error] {
  let running = boot(test)?
  errdefer { let _ = vm.stop(running) }
  enter_as_josh(test.rig)?
  set_up(test, [Answer(prompt: "home: install type, server or desktop: ", reply: "server")], 240)?
  restart(test, 15)?
  keep(test, running, "provisioned")
}

proc by_ssh(test: Test, command: Str, minutes: Int) -> Result[Str, Error] {
  let key = fp"{test.rig.work}/key"
  let started = time.monotonic()?
  let remote = f"sh -lc {shell_word(f"PATH=$HOME/.local/bin:$PATH; {command}")}"
  let limit = time.millis(minutes * MINUTE)
  let done = run.capture --text --timeout=limit ssh -i $key -p f"{test.ssh_port}" -o IdentitiesOnly=yes -o BatchMode=yes -o LogLevel=ERROR -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null "josh@127.0.0.1" $remote?
  say(f"{(time.monotonic()? - started) / 1000000000}s, {if done.status.ok { "ok" } else { "FAILED" }}: {command}")?
  let output = done.stdout + done.stderr
  if !done.status.ok { return Err(failed(f"{command}\n{guest.failure_tail(output)}")) }
  Ok(output)
}

# Every file and link of the home and what it holds, without what a program writes for itself.
const HOME_STATE = "cd && find . -xdev ! -path './.cache/*' ! -path './.local/state/*' ! -path './usr/.git/*' \\( -type f -o -type l \\) -exec stat -c '%n %s %Y %a %N' {} + | sort | sha256sum"

# Run COMMAND as josh from the root console, for when there is no network.
proc without_network(rig: guest.Rig, command: Str) -> Result[Unit, Error] {
  guest.must(rig, "ip link set eth0 down && ! wget -q -T 5 -O /dev/null https://github.com")?
  let code = guest.run_code(rig, f"su -l -s /bin/sh josh -c {shell_word(command)} > /tmp/offline.log 2>&1", 60 * MINUTE)?
  guest.must(rig, f"cat /tmp/offline.log; ip link set eth0 up; exit_code={code}; test $exit_code = 0")
}

proc check(test: Test) -> Result[Unit, Error] {
  let rig = test.rig
  let key = fp"{rig.work}/key"
  if !key.exists()? { let _ = run.text ssh-keygen -q -t ed25519 -N "" -C x200-test -f $key? }
  let public = fp"{rig.work}/key.pub".read_text()?.trim()
  let running = boot(test)?
  errdefer { let _ = vm.stop(running) }
  enter_as_josh(rig)?
  time.sleep(20s)?
  say(f"the login shell says: {guest.failure_tail(heard(rig)?.split("Welcome to Alpine")[1])}")?
  guest.send(rig, "exit")?
  time.sleep(5s)?
  guest.login(rig)?
  guest.must(rig, f"install -d -m 700 -o josh -g josh /home/josh/.ssh && echo '{public}' >> /home/josh/.ssh/authorized_keys && chown josh:josh /home/josh/.ssh/authorized_keys && chmod 600 /home/josh/.ssh/authorized_keys")?
  for command in USES { print (by_ssh(test, command, 60)?) }
  print (by_ssh(test, "cd ~/usr && sh sync", 120)?)
  let before = by_ssh(test, HOME_STATE, 10)?
  print (by_ssh(test, "cd ~/usr && sh sync", 120)?)
  if by_ssh(test, HOME_STATE, 10)? != before { return Err(failed("a repeated sync changed the home")) }
  without_network(rig, "cd ~/usr && sh sync")?
  let names = [f"-name '{name}'" for name in OMITTED].join(" -o ")
  guest.must(rig, f"! find / -xdev -path /home/josh/usr -prune -o -type f -size +100k \\( {names} \\) -print | grep .")?
  guest.must(rig, "! find / -xdev -path /tmp -prune -o -type f \\( -name '*.o' -o -name '*.rlib' -o -name '*.rmeta' \\) -newer /etc/home/install-mode -print | grep .")?
  no_missing_instruction(test)?
  guest.poweroff(rig, running)
}

pure shell_word(text: Str) -> Str { "'" + text.replace("'", with: "'\\''") + "'" }

proc main() -> Result[Unit, Error] {
  let asked = options(args)?
  if (env.get("CI") ?? "") != "" { return Err(failed("this machine is emulated and too slow for CI")) }
  let here = path.absolute(process.script_path()?)?.parent()
  let root = fp"{here}/../../..".resolve()?
  let work = fp"{root}/.work/x200"
  fp"{work}/share".mkdir(parents: true)?
  let answers = fp"{here}/../vm/answers".read_text()?.replace("SSHDOPTS=none", with: "SSHDOPTS=openssh").replace("NTPOPTS=none", with: "NTPOPTS=chrony")
  fp"{work}/share/answers".write(answers)?
  if asked.ref != "" { bundle_revision(root, asked.ref, fp"{work}/share/usr.bundle")? }
  let native = vm.qemu_target("Linux", "x86_64")?
  let config = vm.qemu_config({...native, machine: "q35,accel=tcg", cpu: "Penryn", block_device: "ide-hd"})?
  let ssh_port = 22200
  let rig = guest.Rig(work:, arch: "x86_64", config:, firmware: null, mirror: "", root_password: PASSWORD, user_password: PASSWORD,
                      nic: f"user,model=e1000e,hostfwd=tcp:127.0.0.1:{ssh_port}-:22", devices: ["-smp", "2"])
  let test = Test(rig:, ref: asked.ref, ssh_port:)
  var begun = asked.from == ""
  if begun { install(test)? }
  for index in range(STAGES.len()) {
    let stage = STAGES[index]
    if stage == asked.from { begun = true }
    if !begun { continue }
    if stage == asked.until { return Ok() }
    disk_from(rig, stage)?
    if stage == "installed" { convert(test)? }
    if stage == "converted" { switch_to_edge(test)? }
    if stage == "edge" { provision(test)? }
    if stage == "provisioned" { check(test)? }
  }
  say("PASS")
}

match main() {
  Ok(_) => exit 0
  Err(failure) => {
    eprint f"x200: {failure.message}"
    exit 1
  }
}
