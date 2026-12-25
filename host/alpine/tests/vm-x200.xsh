##! Set up an emulated ThinkPad X200 (Core 2 Duo P8600, BIOS, SATA disk) from the public setup command, answering only what a
##! person at its keyboard is asked, then use it. The processor is emulated without KVM, so an instruction that it lacks ends the
##! program that uses it. Every stage leaves a disk that --from can start from. vm-x200.sh documents the options.

use vmlib.vm
use vm_qemu
use guest

error X200Test = Failed(message: Str)

# A disk that is kept, named for what has happened to it.
enum Mode: Str { Server = "server", Desktop = "desktop" }

enum Stage: Str { Installed = "installed", Converted = "converted", Edge = "edge", Provisioned = "provisioned" }

const PASSWORD = "homevmuser"
const DISK = "/dev/sda"
const DISK_SIZE = "40G"
const SSH_PORT = 22200
const MINUTE = 60000
const SETUP = "wget -O - https://17166969.xyz/setup.sh | sh"
const CHECKOUT = "/home/josh/usr"
const UNDER_TEST = "refs/x200/under-test"
const STAGES: List[Stage] = [.Installed, .Converted, .Edge, .Provisioned]
# The last line that the person sees before GitHub needs their account.
const GITHUB_PROMPT = "in your browser... "
# A screen with kernel mode setting and no 3D, in place of the laptop's.
const SCREEN = ["-device", "virtio-gpu-pci"]
# What the person does with the finished laptop. The programs of Alpine and usr's own scripts are on their PATH. The linked Git
# configuration sends github.com over SSH, which needs the account that this person does not have.
const USES = [
  "test -L ~/.config/git/config || test -L ~/.config/git",
  "for tool in rg fd jq python3 uv gh curl git clang shellcheck less; do printf '%s: ' $tool; $tool --version 2>&1 | head -1 | grep . || exit 1; done; tmux -V && ssh -V",
  "printf 'needle\\n' > /tmp/hay && rg needle /tmp/hay && fd -g hay /tmp && echo '{\"a\":1}' | jq -e .a",
  "python3 -c 'import ssl, sqlite3, lzma; print(ssl.OPENSSL_VERSION)' && uv venv -q --clear /tmp/venv && /tmp/venv/bin/python -c 'print(1)'",
  "tmux new-session -d -s x200 'sleep 60' && tmux list-sessions && tmux kill-session -t x200",
  "printf 'int main(void) { return 0; }' > /tmp/one.c && clang -o /tmp/one /tmp/one.c && /tmp/one",
  "rm -rf /tmp/clone && GIT_CONFIG_GLOBAL=/dev/null git clone -q https://github.com/laputa-systems/buildlib /tmp/clone && git -C /tmp/clone fsck",
  "cd /tmp/clone && git commit -q --allow-empty -m 'fix(test): accept a good subject'",
  "cd /tmp/clone && ! git commit -q --allow-empty -m 'Bad subject.'",
  "ssh -o BatchMode=yes -o StrictHostKeyChecking=accept-new git@github.com 2>&1 | grep 'Permission denied (publickey)'",
]
# What a processor that cannot run it must not get, as programs or as their libraries.
const OMITTED = ["bun", "bunx", "opencode", "codex", "claude", "devin", "pi", "omp", "fx", "agy", "node", "libJavaScriptCore*", "libjsc*", "helium", "ghostty-custom"]
# Every file and link of the home and what it holds, without what programs keep for themselves.
const HOME_STATE = "cd && find . -xdev ! -path './.cache/*' ! -path './.local/state/*' ! -path './usr/.git/*' \\( -type f -o -type l \\) -exec stat -c '%n %s %Y %a %N' {} + | sort > /tmp/home"

# REVISION is empty for what is published, or what the guest finds in ~/usr, with its setup.sh.
type Test = {rig: guest.Rig, revision: Str, mode: Mode}
type Options = {from: Stage?, until: Stage?, revision: Str, mode: Mode}
type Answer = {prompt: Str, reply: Str}

proc say(message: Str) -> Result[Unit, Error] {
  eprint f"x200: {message}"
  Ok()
}

pure failed(message: Str) -> Error {
  X200Test.Failed(message)
}

pure stage_named(name: Str) -> Result[Stage, Error] {
  for stage in STAGES { if f"{stage}" == name { return Ok(stage) } }
  Err(failed(f"{name} is not one of {[f"{stage}" for stage in STAGES].join(", ")}"))
}

pure options(words: List[Str]) -> Result[Options, Error] {
  var chosen = Options(from: null, until: null, revision: "", mode: .Server)
  var index = 0
  while index < words.len() {
    if words[index] == "--desktop" {
      chosen = {...chosen, mode: .Desktop}
      index += 1
      continue
    }
    if index + 1 >= words.len() { return Err(failed(f"{words[index]} needs a value")) }
    let value = words[index + 1]
    match words[index] {
      "--from" => { chosen = {...chosen, from: stage_named(value)?} }
      "--until" => { chosen = {...chosen, until: stage_named(value)?} }
      "--revision" => { chosen = {...chosen, revision: value} }
      else => { return Err(failed(f"unknown option {words[index]}")) }
    }
    index += 2
  }
  Ok(chosen)
}

pure shell_word(text: Str) -> Str { "'" + text.replace("'", with: "'\\''") + "'" }

proc seconds_since(started: Int) -> Result[Int, Error] {
  Ok((time.monotonic()? - started) / 1000000000)
}

# What the console says, without the bytes that are not ASCII, so that an offset into it stays right while it grows.
proc heard(rig: guest.Rig) -> Result[Str, Error] {
  let data = fp"{rig.work}/console.log".read_bytes()?
  bytes.from_ints([byte for byte in data if byte < 128])?.utf8()
}

proc said(rig: guest.Rig) -> Result[Int, Error] {
  Ok(heard(rig)?.count_chars())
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

pure doas() -> Answer { Answer(prompt: "josh@homevm) password: ", reply: PASSWORD) }

# Log in at the login prompt on the console, and return what the system said up to the shell's prompt.
proc enter_as_josh(rig: guest.Rig) -> Result[Str, Error] {
  let offset = said(rig)?
  guest.send(rig, "josh")?
  if converse(rig, offset, [Answer(prompt: "Password:", reply: PASSWORD)], ["$ ", "Login incorrect"], 5)? != 0 { return Err(failed("josh could not log in")) }
  time.sleep(2s)?
  Ok(heard(rig)?[offset..])
}

# Type COMMAND and return its exit status, or 130 when the person broke it off where GitHub needs their account.
proc type_command(rig: guest.Rig, command: Str, answers: List[Answer], minutes: Int) -> Result[Int, Error] {
  let started = time.monotonic()?
  let offset = said(rig)?
  guest.send(rig, f"{command}; echo EN\"\"DED=$?.")?
  let ended = converse(rig, offset, answers + [doas(), Answer(prompt: GITHUB_PROMPT, reply: "\u{3}")], ["ENDED=0.", "^C", "ENDED="], minutes)?
  if ended == 1 {
    let after = said(rig)?
    guest.send(rig, "")?
    let _ = converse(rig, after, [], ["$ "], 2)?
  }
  let status = [0, 130, 1][ended]
  say(f"{seconds_since(started)?}s, status {status}: {command}")?
  Ok(status)
}

# Type the setup command, and the same one with the setup.sh of the revision under test when there is one.
proc set_up(test: Test, answers: List[Answer], minutes: Int, wanted: Int = 0, redirected: Str = "") -> Result[Unit, Error] {
  let command = if test.revision == "" { SETUP } else { f"cat {CHECKOUT}/host/setup.sh | sh" }
  if type_command(test.rig, command + redirected, answers, minutes)? != wanted { return Err(failed(f"setup.sh did not end with {wanted}\n{guest.failure_tail(heard(test.rig)?)}")) }
  if type_command(test.rig, "! doas dmesg | grep 'invalid opcode'", [], 5)? != 0 { return Err(failed("a program used an instruction that this processor lacks")) }
}

proc boot(test: Test) -> Result[vm.Guest, Error] {
  let started = time.monotonic()?
  let running = guest.boot(test.rig, [], 15 * MINUTE)?
  say(f"{seconds_since(started)?}s to the login prompt")?
  Ok(running)
}

# Leave the console to the next person.
proc log_out(rig: guest.Rig) -> Result[Unit, Error] {
  let offset = said(rig)?
  guest.send(rig, "exit")?
  let _ = converse(rig, offset, [], ["homevm login:"], 2)?
  Ok()
}

# Start the machine from a kept disk and log in as josh.
proc sit_down(test: Test) -> Result[vm.Guest, Error] {
  let running = boot(test)?
  errdefer { let _ = vm.stop(running) }
  if test.revision != "" {
    guest.login(test.rig)?
    plant_checkout(test.rig)?
    log_out(test.rig)?
  }
  let _ = enter_as_josh(test.rig)?
  Ok(running)
}

proc restart(rig: guest.Rig, minutes: Int) -> Result[Unit, Error] {
  let started = time.monotonic()?
  let offset = said(rig)?
  guest.send(rig, "doas reboot")?
  let _ = converse(rig, offset, [doas()], ["homevm login:"], minutes)?
  say(f"{seconds_since(started)?}s to restart")
}

pure image(rig: guest.Rig, stage: Stage) -> Path { fp"{rig.work}/{stage}.qcow2" }

proc disk_from(rig: guest.Rig, stage: Stage) -> Result[Unit, Error] {
  let _ = fp"{rig.work}/disk.qcow2".remove()
  vm.overlay(image(rig, stage), fp"{rig.work}/disk.qcow2")
}

# Shut the machine down from root's console and keep its disk as STAGE.
proc keep(test: Test, running: vm.Guest, stage: Stage) -> Result[Unit, Error] {
  no_missing_instruction(test.rig)?
  guest.poweroff(test.rig, running)?
  fp"{test.rig.work}/disk.qcow2".rename(to: image(test.rig, stage), overwrite: true)?
  say(f"stage {stage} is complete")
}

proc no_missing_instruction(rig: guest.Rig) -> Result[Unit, Error] {
  guest.must(rig, "! dmesg | grep 'invalid opcode'")
}

proc bundle_revision(root: Path, revision: Str, bundle: Path) -> Result[Unit, Error] {
  let _ = run.text git -C $root update-ref $UNDER_TEST $revision?
  let _ = run.text git -C $root bundle create -q $bundle $UNDER_TEST?
}

# Give the guest the checkout that setup.sh would clone, at the revision under test, which can have moved since a kept disk was made.
proc plant_checkout(rig: guest.Rig) -> Result[Unit, Error] {
  guest.mount_share(rig)?
  guest.must(rig, "cp /media/share/usr.bundle /opt && umount /media/share && { command -v git || apk add -q git; }", 15 * MINUTE)?
  guest.must(rig, f"test -d {CHECKOUT} || su josh -c 'git init -q -b under-test {CHECKOUT} && cd {CHECKOUT} && git remote add origin https://github.com/joshuarli/usr && git remote add bundle /opt/usr.bundle && git config remote.bundle.fetch +{UNDER_TEST}:refs/remotes/bundle/under-test && git config branch.under-test.remote bundle && git config branch.under-test.merge {UNDER_TEST}'")?
  guest.must(rig, f"su josh -c 'cd {CHECKOUT} && git fetch -q bundle && git reset -q --hard bundle/under-test'")
}

proc install(test: Test) -> Result[Unit, Error] {
  let rig = test.rig
  let started = time.monotonic()?
  let iso = guest.ensure_iso(rig)?
  let made = run.capture --text qemu-img create -q -f qcow2 fp"{rig.work}/disk.qcow2" $DISK_SIZE?
  if !made.status.ok { return Err(failed(made.stderr.trim())) }
  let stable = f"{guest.MIRROR}/v3.24"
  guest.install(rig, iso, installer: f"APKREPOSOPTS='{stable}/main {stable}/community' DISKOPTS='-m sys -k lts {DISK}' ERASE_DISKS={DISK} setup-alpine -f /media/share/answers", timeout_ms: 60 * MINUTE)?
  say(f"{seconds_since(started)?}s to install Alpine")?
  let running = boot(test)?
  errdefer { let _ = vm.stop(running) }
  guest.login(rig)?
  guest.must(rig, "grep -q ' / ext4 ' /proc/mounts && test ! -d /sys/firmware/efi && test \"$(nproc)\" = 2")?
  guest.must(rig, "! grep -qwE 'sse4_2|popcnt|avx|aes|bmi1|movbe' /proc/cpuinfo && grep -qw sse4_1 /proc/cpuinfo")?
  # An installer that reads its answers from a file does not ask for this password.
  guest.must(rig, f"echo 'josh:{PASSWORD}' | chpasswd")?
  keep(test, running, .Installed)
}

proc convert(test: Test) -> Result[Unit, Error] {
  let running = sit_down(test)?
  errdefer { let _ = vm.stop(running) }
  set_up(test, [Answer(prompt: "or press Enter to stop: ", reply: f"{DISK}3")], 60)?
  restart(test.rig, 60)?
  guest.login(test.rig)?
  keep(test, running, .Converted)
}

proc switch_to_edge(test: Test) -> Result[Unit, Error] {
  let running = sit_down(test)?
  errdefer { let _ = vm.stop(running) }
  set_up(test, [], 90)?
  restart(test.rig, 15)?
  guest.login(test.rig)?
  keep(test, running, .Edge)
}

# Without a GitHub account the first run is broken off at its last step. The second, whose messages go to a file, leaves GitHub
# and Tailscale for later, as host/alpine/README.md says.
proc provision(test: Test) -> Result[Unit, Error] {
  let rig = test.rig
  let running = sit_down(test)?
  errdefer { let _ = vm.stop(running) }
  let mode = Answer(prompt: "home: install type, server or desktop: ", reply: f"{test.mode}")
  set_up(test, [mode], 120, wanted: 130)?
  if f"home: provisioned {test.mode}" not in heard(rig)? { return Err(failed("setup.sh was broken off before it had provisioned")) }
  restart(rig, 15)?
  let _ = enter_as_josh(rig)?
  set_up(test, [mode], 60, redirected: " > /tmp/setup.log 2>&1")?
  if type_command(rig, "cat /tmp/setup.log; grep -q 'gh auth login' /tmp/setup.log && grep -q 'Run: doas tailscale up --ssh' /tmp/setup.log && ! grep -E '^home: (added|regenerated|generated)' /tmp/setup.log", [], 2)? != 0 { return Err(failed("the repeated setup changed the system or did not say what is left to do")) }
  log_out(rig)?
  guest.login(rig)?
  keep(test, running, .Provisioned)
}

# Run COMMAND in a login shell of josh's.
proc by_ssh(rig: guest.Rig, command: Str, minutes: Int = 60) -> Result[Str, Error] {
  let key = fp"{rig.work}/key"
  let started = time.monotonic()?
  let remote = f"sh -lc {shell_word(f"PATH=$HOME/.local/bin:$PATH; {command}")}"
  let limit = time.millis(minutes * MINUTE)
  let done = run.capture --text --timeout=limit ssh -i $key -p f"{SSH_PORT}" -o IdentitiesOnly=yes -o BatchMode=yes -o LogLevel=ERROR -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null "josh@127.0.0.1" $remote?
  let output = done.stdout + done.stderr
  say(f"{seconds_since(started)?}s, {if done.status.ok { "ok" } else { "FAILED" }}: {command}")?
  if !done.status.ok { return Err(failed(f"{command}\n{guest.failure_tail(output)}")) }
  eprint f"{output.trim()}"
  Ok(output)
}

# Type TEXT on the laptop's keyboard once PROMPT is the last thing on its first screen.
proc type_at(rig: guest.Rig, prompt: Str, text: Str) -> Result[Unit, Error] {
  let shown = f"tr -s ' ' < /dev/vcs1 | sed 's/ *$//' | grep -q '{prompt}$'"
  guest.must(rig, f"for i in $(seq 120); do {shown} && break; sleep 1; done; {shown}", 5 * MINUTE)?
  vm.qmp_run(fp"{rig.work}/qmp.sock", vm_qemu.type_steps(text + "\n")?, MINUTE)
}

# Log in at the screen, which starts the graphical session, and use its terminal. The screen has no 3D, so wlroots draws in software.
proc use_screen(rig: guest.Rig) -> Result[Unit, Error] {
  let started = time.monotonic()?
  guest.must(rig, "echo 'export WLR_RENDERER=pixman' > /etc/profile.d/00-vm-renderer.sh")?
  type_at(rig, "login:", "josh")?
  type_at(rig, "Password:", PASSWORD)?
  let session = "pidof dwl && pidof foot && test \"$(stat -c %U /run/user/$(id -u josh)/wayland-0)\" = josh"
  guest.must(rig, f"for i in $(seq 180); do {session} && break; sleep 1; done; {session} || {{ cat /run/user/*/dwl.log; false; }}", 10 * MINUTE)?
  time.sleep(10s)?
  vm.qmp_run(fp"{rig.work}/qmp.sock", vm_qemu.type_steps("touch /tmp/typed-in-foot\n")?, MINUTE)?
  vm_qemu.screendump(fp"{rig.work}/qmp.sock", fp"{rig.work}/desktop.ppm")?
  guest.must(rig, "for i in $(seq 60); do test -e /tmp/typed-in-foot && break; sleep 1; done; test \"$(stat -c %U /tmp/typed-in-foot)\" = josh", 2 * MINUTE)?
  say(f"{seconds_since(started)?}s from the login at the screen to a command in its terminal")
}

proc enjoy(test: Test) -> Result[Unit, Error] {
  let rig = test.rig
  let key = fp"{rig.work}/key"
  if !key.exists()? { let _ = run.text ssh-keygen -q -t ed25519 -N "" -C x200-test -f $key? }
  let public = fp"{rig.work}/key.pub".read_text()?.trim()
  let running = boot(test)?
  errdefer { let _ = vm.stop(running) }
  let greeting = enter_as_josh(rig)?
  say(f"the login shell says:\n{greeting}")?
  for trouble in ["not found", "No such file", "rror", "denied", "Illegal"] {
    if trouble in greeting { return Err(failed("the login shell starts with errors")) }
  }
  if type_command(rig, f"mkdir -p ~/.ssh && chmod 700 ~/.ssh && echo '{public}' >> ~/.ssh/authorized_keys && chmod 600 ~/.ssh/authorized_keys", [], 2)? != 0 { return Err(failed("the key for ssh was not accepted")) }
  log_out(rig)?
  guest.login(rig)?
  let _ = by_ssh(rig, f"doas sh ~/usr/host/alpine/verify.sh {test.mode}")?
  if test.mode == .Desktop { use_screen(rig)? }
  for command in USES { let _ = by_ssh(rig, command)? }
  let _ = by_ssh(rig, "cd ~/usr && sh sync")?
  let _ = by_ssh(rig, "cd ~/usr && sh sync doctor")?
  let _ = by_ssh(rig, f"{HOME_STATE}.before")?
  let _ = by_ssh(rig, "cd ~/usr && sh sync")?
  let _ = by_ssh(rig, f"{HOME_STATE}.after && diff /tmp/home.before /tmp/home.after")?
  let names = [f"-name '{name}'" for name in OMITTED].join(" -o ")
  guest.must(rig, f"! find / -xdev -path {CHECKOUT} -prune -o -type f -size +100k \\( {names} \\) -print | grep .")?
  guest.must(rig, "! find / -xdev -type f \\( -name '*.rlib' -o -name '*.rmeta' \\) | grep . && ! ls -d /home/josh/.rustup/toolchains/* 2>/dev/null | grep .")?
  no_missing_instruction(rig)?
  guest.poweroff(rig, running)
}

# Sync on a laptop that was started without a network, so that no answer is left from one.
proc travel(test: Test) -> Result[Unit, Error] {
  let away = {...test, rig: {...test.rig, nic: "none"}}
  let running = boot(away)?
  errdefer { let _ = vm.stop(running) }
  guest.login(away.rig)?
  guest.must(away.rig, "! wget -q -T 5 -O /dev/null https://github.com")?
  let started = time.monotonic()?
  guest.must(away.rig, "su -l josh -c 'cd ~/usr && sh sync' > /tmp/offline.log 2>&1 || { cat /tmp/offline.log; false; }", 60 * MINUTE)?
  say(f"{seconds_since(started)?}s to sync without a network")?
  no_missing_instruction(away.rig)?
  guest.poweroff(away.rig, running)
}

proc main() -> Result[Unit, Error] {
  let asked = options(args[1..])?
  let here = path.absolute(process.script_path()?)?.parent()
  let root = fp"{here}/../../..".resolve()?
  let work = Path(args[0])
  fp"{work}/share".mkdir(parents: true)?
  # A laptop's owner takes the installer's own choices for these two.
  let answers = fp"{here}/../vm/answers".read_text()?.replace("SSHDOPTS=none", with: "SSHDOPTS=openssh").replace("NTPOPTS=none", with: "NTPOPTS=chrony")
  fp"{work}/share/answers".write(answers)?
  if asked.revision != "" { bundle_revision(root, asked.revision, fp"{work}/share/usr.bundle")? }
  let native = vm.qemu_target("Linux", "x86_64")?
  let config = vm.qemu_config({...native, machine: "q35,accel=tcg", cpu: "Penryn", block_device: "ide-hd"})?
  let rig = guest.Rig(work:, arch: "x86_64", config:, firmware: null, mirror: "", root_password: PASSWORD, user_password: PASSWORD,
                      nic: f"user,model=e1000e,hostfwd=tcp:127.0.0.1:{SSH_PORT}-:22", devices: ["-smp", "2"] + (if asked.mode == .Desktop { SCREEN } else { [] }))
  let test = Test(rig:, revision: asked.revision, mode: asked.mode)
  if asked.from == null { install(test)? }
  var begun = asked.from == null
  for stage in STAGES {
    if stage == asked.from { begun = true }
    if !begun { continue }
    if stage == asked.until { return Ok() }
    disk_from(rig, stage)?
    match stage {
      Installed => { convert(test)? }
      Converted => { switch_to_edge(test)? }
      Edge => { provision(test)? }
      Provisioned => {
        enjoy(test)?
        travel(test)?
      }
    }
  }
  Ok()
}

match main() {
  Ok(_) => exit 0
  Err(failure) => {
    eprint f"x200: {failure.message}"
    exit 1
  }
}
