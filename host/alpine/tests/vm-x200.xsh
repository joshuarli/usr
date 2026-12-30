##! Set up an emulated ThinkPad X200 (Core 2 Duo P8600, BIOS, SATA disk) from the public setup command, answering only what a
##! person at its keyboard is asked, then use it. The processor is emulated without KVM, so an instruction that it lacks ends the
##! program that uses it. Every stage leaves a disk that --from can start from. vm-x200.sh documents the options.

use vmlib.vm
use vm_qemu
use guest

error X200Test = Failed(message: Str)

enum Mode: Str { Server = "server", Desktop = "desktop" }

# A disk that is kept, named for what has happened to it.
enum Stage: Str { Installed = "installed", Provisioned = "provisioned" }

const PASSWORD = "homevmuser"
const DISK = "/dev/sda"
const DISK_SIZE = "40G"
const SSH_PORT = 22200
const MINUTE = 60000
const FETCH_SETUP = "wget -O - https://17166969.xyz/setup.sh"
const CHECKOUT = "/home/josh/usr"
const UNDER_TEST = "refs/x200/under-test"
const STAGES: List[Stage] = [.Installed, .Provisioned]
const COMPLETE = "setup: provisioning is complete"
# What setup says when it stops after one of its own restarts.
const STOPPED = ["will be tried again at the next start", "the continuation service is disabled"]
# A screen with kernel mode setting and no 3D, in place of the laptop's.
const SCREEN = ["-device", "virtio-gpu-pci"]
# What the person does with the finished laptop. The programs of Alpine and usr's own scripts are on their PATH. They have no
# GitHub account, so github.com is read over HTTPS.
const USES = [
  "test -L ~/.config/git/config || test -L ~/.config/git",
  "for tool in rg fd jq python3 uv gh curl git clang shellcheck less; do printf '%s: ' $tool; $tool --version 2>&1 | head -1 | grep . || exit 1; done; tmux -V && ssh -V",
  "printf 'needle\\n' > /tmp/hay && rg needle /tmp/hay && fd -g hay /tmp && echo '{\"a\":1}' | jq -e .a",
  "python3 -c 'import ssl, sqlite3, lzma; print(ssl.OPENSSL_VERSION)' && uv venv -q --clear /tmp/venv && /tmp/venv/bin/python -c 'print(1)'",
  "tmux new-session -d -s x200 'sleep 60' && tmux list-sessions && tmux kill-session -t x200",
  "printf 'int main(void) { return 0; }' > /tmp/one.c && clang -o /tmp/one /tmp/one.c && /tmp/one",
  "rm -rf /tmp/clone && git clone -q https://github.com/laputa-systems/buildlib /tmp/clone && git -C /tmp/clone fsck",
  "cd /tmp/clone && git commit -q --allow-empty -m 'fix(test): accept a good subject'",
  "cd /tmp/clone && ! git commit -q --allow-empty -m 'Bad subject.'",
  "ssh -o BatchMode=yes -o StrictHostKeyChecking=accept-new git@github.com 2>&1 | grep 'Permission denied (publickey)'",
]
# What a processor that cannot run it must not get, as programs or as their libraries.
const OMITTED = ["bun", "bunx", "claude", "devin", "pi", "omp", "fx", "xfx", "agy", "node", "libJavaScriptCore*", "libjsc*", "helium", "ghostty-custom"]
const JOURNEY = "https://raw.githubusercontent.com/joshuarli/opencode-build/03660063fd6b3cece820fa01d9eff05002de56c8/journey.ts"
const JOURNEY_SHA256 = "c159bc7e086d73b4fd29056af1870e0825b39f7882f57e3953d22de83f47f6be"
# Every file and link of the home and what it holds, without what programs keep for themselves.
const HOME_STATE = "cd && find . -xdev ! -path './.cache/*' ! -path './.local/state/*' ! -path './.local/share/opencode/log/*' ! -path './.codex/tmp/arg0-linux/codex-arg0*/*' ! -path './usr/.git/*' \\( -type f -o -type l \\) -exec stat -c '%n %s %Y %a %N' {} + | sort > /tmp/home"

# REVISION is empty for what is published, or what the guest finds in ~/usr, with its setup.sh.
type Test = {rig: guest.Rig, revision: Str, mode: Mode}
type Options = {from: Stage?, until: Stage?, revision: Str, mode: Mode, live: Bool}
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
  var chosen = Options(from: null, until: null, revision: "", mode: .Server, live: false)
  var index = 0
  while index < words.len() {
    if words[index] == "--live" {
      chosen = {...chosen, live: true}
      index += 1
      continue
    }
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
  if chosen.live and (chosen.from != null or chosen.until == .Installed or chosen.revision != "") {
    return Err(failed("--live starts from the published installer and a blank disk; only --until provisioned is available"))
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

# Type COMMAND and say whether it ended well.
proc type_command(rig: guest.Rig, command: Str, minutes: Int, answers: List[Answer] = []) -> Result[Bool, Error] {
  let started = time.monotonic()?
  let offset = said(rig)?
  guest.send(rig, f"{command}; echo EN\"\"DED=$?.")?
  let good = converse(rig, offset, answers + [doas()], ["ENDED=0.", "ENDED="], minutes)? == 0
  say(f"{seconds_since(started)?}s, {if good { "ok" } else { "FAILED" }}: {command}")?
  Ok(good)
}

# The setup command, or the setup.sh of the revision under test when there is one.
pure setup_command(test: Test) -> Str {
  if test.revision == "" { FETCH_SETUP + " | sh" } else { f"cat {CHECKOUT}/host/setup.sh | sh" }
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
  guest.must(rig, f"su josh -c 'cd {CHECKOUT} && git fetch -q bundle && git reset -q --hard bundle/under-test'", 15 * MINUTE)
}

proc blank_disk(rig: guest.Rig) -> Result[Path, Error] {
  let iso = guest.ensure_iso(rig)?
  let _ = run.text qemu-img create -q -f qcow2 fp"{rig.work}/disk.qcow2" $DISK_SIZE?
  Ok(iso)
}

proc live_install(test: Test) -> Result[Unit, Error] {
  let rig = test.rig
  let iso = blank_disk(rig)?
  let installer = f"{FETCH_SETUP} | KERNELOPTS='console=ttyS0,115200 loglevel=7' INSTALL_DISK={DISK} SETUP_ALPINE_FILE=/media/share/answers INSTALL_MODE={test.mode} USER_NAME=josh SETUP_SKIP=github sh"
  let first = guest.install_restarting(rig, iso, installer, prepare: ["setup-interfaces -a -r"], timeout_ms: 60 * MINUTE)?
  vm.stop(first)?
  fp"{rig.work}/console.log".rename(to: fp"{rig.work}/installer.log", overwrite: true)?
  let running = guest.start(rig)?
  errdefer { let _ = vm.stop(running) }
  if converse(rig, 0, [], [COMPLETE] + STOPPED, 240)? != 0 { return Err(failed("live setup stopped before provisioning finished")) }
  let _ = guest.wait_for(rig, 0, "homevm login:", 15 * MINUTE)?
  guest.login(rig)?
  guest.must(rig, f"grep -q ' / xfs ' /proc/mounts && test ! -d /sys/firmware/efi && git -c safe.directory={CHECKOUT} -C {CHECKOUT} rev-parse HEAD")?
  keep(test, running, .Provisioned)
}

proc install(test: Test) -> Result[Unit, Error] {
  let rig = test.rig
  let started = time.monotonic()?
  let iso = blank_disk(rig)?
  let stable = f"{guest.MIRROR}/v3.24"
  # The console of these tests is the serial port, and it must show the kernel's reports of a missing instruction.
  guest.install(rig, iso, installer: f"APKREPOSOPTS='{stable}/main {stable}/community' KERNELOPTS='console=ttyS0,115200 loglevel=7' DISKOPTS='-m sys -k lts {DISK}' ERASE_DISKS={DISK} setup-alpine -f /media/share/answers", timeout_ms: 60 * MINUTE)?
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

# One setup command converts the root, moves to edge and provisions, with its own restarts. The person has no Tailscale or
# GitHub account: the wait for the first runs out, and they decline the second.
proc provision(test: Test) -> Result[Unit, Error] {
  let rig = test.rig
  let running = sit_down(test)?
  errdefer { let _ = vm.stop(running) }
  let answers = [
    Answer(prompt: "user name [josh]: ", reply: ""),
    Answer(prompt: "install type, server or desktop [server]: ", reply: f"{test.mode}"),
    Answer(prompt: "upload its public key [Y/n]: ", reply: "n"),
    Answer(prompt: "[Y/n]: ", reply: ""),
    Answer(prompt: "or press Enter to stop: ", reply: f"{DISK}3"),
    doas(),
  ]
  let started = time.monotonic()?
  let offset = said(rig)?
  guest.send(rig, f"{setup_command(test)} || echo EN\"\"DED")?
  if converse(rig, offset, answers, [COMPLETE, "ENDED"] + STOPPED, 240)? != 0 { return Err(failed(f"setup.sh did not finish\n{guest.failure_tail(heard(rig)?)}")) }
  let transcript = heard(rig)?[offset..]
  let before = transcript.split(COMPLETE)[0]
  let restarts = before.split("Linux version").len() - 1
  say(f"{seconds_since(started)?}s and {restarts} restarts from the setup command to a provisioned {test.mode}")?
  if restarts > 3 { return Err(failed("setup restarted again after converting the root and starting edge")) }
  if f"home: provisioned {test.mode}" not in before { return Err(failed("setup.sh completed without provisioning")) }
  if "invalid opcode" in transcript { return Err(failed("a program used an instruction that this processor lacks")) }
  let _ = converse(rig, offset + before.count_chars(), [], ["homevm login:"], 15)?
  let _ = enter_as_josh(rig)?
  # With its messages in a file, setup.sh asks nothing, and the installer asks for the type.
  let mode = Answer(prompt: "home: install type, server or desktop: ", reply: f"{test.mode}")
  if !type_command(rig, f"{setup_command(test)} > /tmp/setup.log 2>&1", 60, answers: [mode])? { return Err(failed("the repeated setup failed")) }
  if !type_command(rig, "cat /tmp/setup.log; grep -q 'Run: doas tailscale up --ssh' /tmp/setup.log && ! grep -E '^home: (added|regenerated|generated)' /tmp/setup.log", 2)? { return Err(failed("the repeated setup changed the system or did not say what is left to do")) }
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

proc wait_for_colour(rig: guest.Rig, rgb: Str) -> Result[Unit, Error] {
  let frame = fp"{rig.work}/application.ppm"
  let stripe = bytes.from_text(rgb.repeat(100)?)
  for _ in range(90) {
    vm_qemu.screendump(fp"{rig.work}/qmp.sock", frame)?
    if frame.read_bytes()?.find(stripe) != null { return Ok() }
    time.sleep(2s)?
  }
  Err(failed(f"missing RGB {bytes.from_text(rgb).hex()} in {frame}"))
}

proc shortcut(socket: Path, keys: List[Str]) -> Result[Unit, Error] {
  let chord = json.encode({keys: [{type: "qcode", data: key} for key in keys]})?
  vm.qmp_run(socket, [.QmpExecute("send-key", chord, vm.QmpMutation)], MINUTE)?
  time.sleep(1s)
}

proc use_browser(rig: guest.Rig) -> Result[Unit, Error] {
  let socket = fp"{rig.work}/qmp.sock"
  guest.must(rig, "echo '<body style=\"background:#416b52\"><input autofocus oninput=\"if(this.value===&quot;x200&quot;)document.body.style.background=&quot;#73416d&quot;\">' >/tmp/page.html")?
  vm.qmp_run(socket, vm_qemu.type_steps("wl-copy x20\n")?, MINUTE)?
  time.sleep(3s)?
  vm.qmp_run(socket, vm_qemu.type_steps("browser --no-first-run --user-data-dir=/tmp/x200-profile /tmp/page.html\n")?, MINUTE)?
  wait_for_colour(rig, "AkR")?
  shortcut(socket, ["ctrl", "v"])?
  vm.qmp_run(socket, vm_qemu.type_steps("0")?, MINUTE)?
  wait_for_colour(rig, "sAm")?
  let renderers = "ps -o pid,comm,args | awk '$2 == \"chromium\" && $4 == \"--type=renderer\" {print $1}'"
  let confined = "awk '/^Seccomp:/ {s=$2} /^NoNewPrivs:/ {n=$2} /^NSpid:/ {ids=NF-1} END {exit !(s==2 && n==1 && ids>1)}'"
  guest.must(rig, f"{renderers} | (seen=0; while read -r pid; do p=/proc/$pid/status; grep -E '^(NSpid|NoNewPrivs|Seccomp|Uid):' \"$p\"; {confined} \"$p\" || exit 1; seen=1; done; test $seen = 1 || {{ echo 'no Chromium renderers'; exit 1; }})")?
  shortcut(socket, ["ctrl", "a"])?
  shortcut(socket, ["ctrl", "c"])?
  shortcut(socket, ["meta_l", "ret"])?
  guest.must(rig, "for i in $(seq 60); do test $(pidof foot | wc -w) -ge 2 && break; sleep 1; done; test $(pidof foot | wc -w) -ge 2", 2 * MINUTE)?
  time.sleep(3s)?
  vm.qmp_run(socket, vm_qemu.type_steps("touch /tmp/from-browser-")?, MINUTE)?
  shortcut(socket, ["ctrl", "shift", "v"])?
  vm.qmp_run(socket, vm_qemu.type_steps("\n")?, MINUTE)?
  guest.must(rig, "for i in $(seq 30); do test -f /tmp/from-browser-x200 && break; sleep 1; done; test -f /tmp/from-browser-x200")?
  say("Chromium rendered the page and exchanged clipboard text with foot in a sandboxed session")
}

proc use_files(rig: guest.Rig) -> Result[Unit, Error] {
  let socket = fp"{rig.work}/qmp.sock"
  shortcut(socket, ["shift", "ret"])?
  guest.must(rig, "for i in $(seq 60); do pidof tinyland-launcher && break; sleep 1; done; pidof tinyland-launcher")?
  vm.qmp_run(socket, vm_qemu.type_steps("files\n")?, MINUTE)?
  guest.must(rig, "for i in $(seq 60); do pidof view && break; sleep 1; done; pidof view")?
  time.sleep(2s)?
  shortcut(socket, ["meta_l", "k"])?
  guest.must(rig, "mkdir /tmp/photos && echo iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAAD0lEQVR4AQEEAPv/AFYydAHeAP3sBZbwAAAAAElFTkSuQmCC | base64 -d >/tmp/photos/frame.png && ! pidof view")?
  guest.must(rig, "chown josh /tmp/photos /tmp/photos/frame.png")?
  vm.qmp_run(socket, vm_qemu.type_steps("view /tmp/photos\n")?, MINUTE)?
  guest.must(rig, "for i in $(seq 60); do pidof view && break; sleep 1; done; pidof view")?
  time.sleep(2s)?
  vm.qmp_run(socket, vm_qemu.type_steps("nphoto.png\n")?, MINUTE)?
  guest.must(rig, "cd /tmp/photos && for i in $(seq 30); do test -f photo.png && break; sleep 1; done; test -f photo.png && test ! -e frame.png")?
  shortcut(socket, ["u"])?
  guest.must(rig, "cd /tmp/photos && for i in $(seq 30); do test -f frame.png && break; sleep 1; done; test -f frame.png && test ! -e photo.png")?
  shortcut(socket, ["ret"])?
  wait_for_colour(rig, "V2t")?
  guest.must(rig, "pidof see")?
  say("the launcher opened Files, rename and undo restored the PNG, and see displayed it")
}

# Log in through tty1 and interact with the seat on nonaccelerated virtio graphics.
proc use_screen(rig: guest.Rig) -> Result[Unit, Error] {
  let started = time.monotonic()?
  type_at(rig, "login:", "josh")?
  type_at(rig, "Password:", PASSWORD)?
  let session = "pidof tinyland && pidof tinyland-bar && pidof foot && test \"$(stat -c %U /run/user/$(id -u josh)/wayland-0)\" = josh"
  guest.must(rig, f"for i in $(seq 180); do {session} && break; sleep 1; done; {session} || {{ cat /run/user/*/tinyland.log; false; }}", 10 * MINUTE)?
  time.sleep(10s)?
  vm.qmp_run(fp"{rig.work}/qmp.sock", vm_qemu.type_steps("touch /tmp/typed-in-foot\n")?, MINUTE)?
  vm_qemu.screendump(fp"{rig.work}/qmp.sock", fp"{rig.work}/desktop.ppm")?
  guest.must(rig, "for i in $(seq 60); do test -e /tmp/typed-in-foot && break; sleep 1; done; test \"$(stat -c %U /tmp/typed-in-foot)\" = josh", 2 * MINUTE)?
  guest.must(rig, "pidof ish")?
  say(f"{seconds_since(started)?}s from the login at the screen to a command in its terminal")?
  use_browser(rig)?
  use_files(rig)
}

proc ish_keys(rig: guest.Rig, keys: Str) -> Result[Unit, Error] {
  let _ = by_ssh(rig, f"tmux send-keys -t ishprobe {keys}")?
  Ok(())
}

proc ish_capture(rig: guest.Rig) -> Result[Str, Error] {
  by_ssh(rig, "tmux capture-pane -p -t ishprobe")
}

proc use_ish_terminal(rig: guest.Rig) -> Result[Unit, Error] {
  let _ = by_ssh(rig, "tmux kill-session -t ishprobe 2>/dev/null; tmux new-session -d -s ishprobe '~/.local/bin/ish' && pidof ish")?
  time.sleep(2s)?
  ish_keys(rig, "-l 'echo ish-pty-marker'")?
  ish_keys(rig, "Enter")?
  time.sleep(1s)?
  if "ish-pty-marker" not in ish_capture(rig)? { return Err(failed("ish on a terminal did not run echo")) }
  ish_keys(rig, "-l 'echo ish-history-marker'")?
  ish_keys(rig, "Enter")?
  time.sleep(1s)?
  ish_keys(rig, "-l 'exit'")?
  ish_keys(rig, "Enter")?
  time.sleep(2s)?
  let _ = by_ssh(rig, "tmux new-session -d -s ishprobe '~/.local/bin/ish' && pidof ish")?
  time.sleep(2s)?
  ish_keys(rig, "-l 'history'")?
  ish_keys(rig, "Enter")?
  time.sleep(1s)?
  if "ish-history-marker" not in ish_capture(rig)? { return Err(failed("ish history did not persist across sessions")) }
  ish_keys(rig, "C-r")?
  ish_keys(rig, "-l 'ish-history-marker'")?
  time.sleep(1s)?
  if "ish-history-marker" not in ish_capture(rig)? { return Err(failed("ish history search found nothing")) }
  ish_keys(rig, "Enter")?
  time.sleep(1s)?
  ish_keys(rig, "-l 'ec'")?
  ish_keys(rig, "Tab")?
  time.sleep(1s)?
  if "echo" not in ish_capture(rig)? { return Err(failed("ish completion did not complete echo")) }
  ish_keys(rig, "C-c")?
  ish_keys(rig, "-l 'alias'")?
  ish_keys(rig, "Enter")?
  time.sleep(1s)?
  if "fd --prune" not in ish_capture(rig)? { return Err(failed("ish aliases from config.ish are missing")) }
  ish_keys(rig, "-l 'cd ~/usr'")?
  ish_keys(rig, "Enter")?
  time.sleep(1s)?
  let arrived = ish_capture(rig)?
  if "main $" not in arrived and "under-test $" not in arrived { return Err(failed("ish prompt does not show the git branch")) }
  ish_keys(rig, "-l 'sleep 30 &'")?
  ish_keys(rig, "Enter")?
  time.sleep(1s)?
  ish_keys(rig, "-l 'jobs'")?
  ish_keys(rig, "Enter")?
  time.sleep(1s)?
  if "sleep" not in ish_capture(rig)? { return Err(failed("ish job control did not list the background sleep")) }
  ish_keys(rig, "-l 'fg'")?
  ish_keys(rig, "Enter")?
  time.sleep(1s)?
  ish_keys(rig, "C-c")?
  time.sleep(1s)?
  let _ = by_ssh(rig, "tmux resize-window -t ishprobe -x 120 -y 35")?
  ish_keys(rig, "-l 'stty size'")?
  ish_keys(rig, "Enter")?
  time.sleep(1s)?
  if !rx"35 120".matches(ish_capture(rig)?) { return Err(failed("ish did not see the terminal resize")) }
  let _ = by_ssh(rig, "tmux kill-session -t ishprobe")?
  say("ish ran a terminal session with history, search, completion, aliases, the git prompt, jobs and a resize")
  Ok(())
}

proc use_portable_closure(rig: guest.Rig) -> Result[Unit, Error] {
  let _ = by_ssh(rig, "ish --version")?
  let piped = by_ssh(rig, "ish -c 'echo abc | tr a-z A-Z > /tmp/ishpipe.out; cat /tmp/ishpipe.out'")?
  if "ABC" not in piped { return Err(failed("ish pipelines and redirection failed")) }
  let gh = by_ssh(rig, "ish -c 'gh --version'")?
  if "gh version" not in gh { return Err(failed("gh does not run from ish")) }
  let _ = by_ssh(rig, "rm -rf /tmp/ishclone && ish -c 'cd /tmp && git clone -q --depth 1 https://github.com/laputa-systems/buildlib ishclone' && test -f /tmp/ishclone/bootstrap/buildlib-xsh")?
  let xsh_version = by_ssh(rig, "xsh --version")?
  if "xsh" not in xsh_version { return Err(failed("xsh is not usable from PATH")) }
  let xsht_version = by_ssh(rig, "xsht --version")?
  if "xsht" not in xsht_version { return Err(failed("xsht is not usable from PATH")) }
  let _ = by_ssh(rig, "printf 'var total = 0\\nfor n in [1, 2, 3] { total += n }\\nprint (total)\\n' > /tmp/arith.xsh && test \"$(xsh /tmp/arith.xsh)\" = 6 && test \"$(xsh /tmp/arith.xsh)\" = 6")?
  let _ = by_ssh(rig, "mkdir -p /tmp/xshtprobe/tests && printf 'test guest_one { |ctx|\\n  assert 1 + 1 == 2\\n}\\n' > /tmp/xshtprobe/tests/guest_test.xsh && cd /tmp/xshtprobe && xsht test")?
  let _ = by_ssh(rig, "rm -rf /tmp/stuffclone && git clone -q --depth 1 https://github.com/laputa-systems/stuff /tmp/stuffclone && cd /tmp/stuffclone && sh fleet/repomod --help")?
  let repomod_run = by_ssh(rig, "cd /tmp/stuffclone && sh fleet/xsht test a_pre_v3_host_runs_the_portable_pin")?
  if "1 passed" not in repomod_run { return Err(failed("repomod portable selection test did not pass")) }
  let pin_run = by_ssh(rig, "cd /tmp/stuffclone && sh fleet/xsht test runtime_pins_match_ci_and_cover_supported_hosts")?
  if "1 passed" not in pin_run { return Err(failed("the portable pin policy test did not pass")) }
  let _ = by_ssh(rig, "cd /tmp/clone && sh bootstrap/buildlib-xsh tools cache-key cpython --lock .github/tools.lock.json >/dev/null")?
  let products = by_ssh(rig, "cd /tmp/clone && sh bootstrap/xsh-products /tmp/products.json && cat /tmp/products.json")?
  if "XSH=" not in products or "XSHT=" not in products { return Err(failed("buildlib did not acquire the portable xsh and xsht pair")) }
  let _ = by_ssh(rig, "XSHT=$(cd /tmp/clone && sh bootstrap/xsh-products /tmp/products.json | sed -n 's/^XSHT=//p') && cd /tmp/clone && \"$XSHT\" test test_launcher_selects_the_portable_runtime_on_a_pre_v3_host")?
  say("the portable closure ran: ish, xsh, xsht, repomod, buildlib selection and builds")
  Ok(())
}

proc use_offline_recovery(rig: guest.Rig) -> Result[Unit, Error] {
  guest.must(rig, "cp /etc/hosts /tmp/hosts.x200bak && echo '127.0.0.1 github.com api.github.com codeload.github.com objects.githubusercontent.com release-assets.githubusercontent.com crates.17166969.xyz 17166969.xyz' >> /etc/hosts")?
  let _ = by_ssh(rig, "rm -f ~/.local/bin/ish")?
  guest.must(rig, "! su -l josh -c 'cd ~/usr && sh sync tools ish' > /tmp/ish-offline.log 2>&1")?
  guest.must(rig, "! test -e /home/josh/.local/bin/ish")?
  guest.must(rig, "cp /tmp/hosts.x200bak /etc/hosts")?
  let _ = by_ssh(rig, "cd ~/usr && sh sync tools ish && ish --version")?
  say("an offline ish download failed without substituting another binary, and sync recovered it afterwards")
  Ok(())
}

const OLD_BASH_HOOK = r"""
case $- in *i*)
	hook=/etc/profile.d/home-session.sh
	[ ! -r "$HOME/.config/sh/config.sh" ] || . "$HOME/.config/sh/config.sh"
	[ ! -x "${EDITOR:-}" ] || EDITOR='vi'
	export EDITOR CARGO_BUILD_RUSTC_WRAPPER=
	if [ "${ENV:-}" != "$hook" ]; then
		export ENV="$hook"
		if [ "$(tty 2>/dev/null)" = /dev/tty1 ] && [ -z "${WAYLAND_DISPLAY:-}" ] && id -Gn 2>/dev/null | tr ' ' '\n' | grep -qx seat; then
			/usr/local/bin/home-session
		fi
	fi
	if [ -z "${BASH_VERSION:-}" ]; then
		[ ! -x /bin/bash ] || exec /bin/bash --rcfile "$hook" -i
	fi
	PS1='\w \$ '
	;;
esac
"""

proc use_migration(rig: guest.Rig) -> Result[Unit, Error] {
  let _ = by_ssh(rig, f"cat > /tmp/old-hook.sh <<'USR_OLD_HOOK'\n{OLD_BASH_HOOK}\nUSR_OLD_HOOK")?
  guest.must(rig, "cp /tmp/old-hook.sh /etc/profile.d/home-session.sh && chmod 644 /etc/profile.d/home-session.sh && grep -q 'exec /bin/bash' /etc/profile.d/home-session.sh")?
  let _ = by_ssh(rig, "cd ~/usr && sh sync")?
  guest.must(rig, "su -l josh -c \"tmux kill-session -t migprobe 2>/dev/null; tmux new-session -d -s migprobe\" && sleep 2 && pidof ish && su -l josh -c 'tmux kill-session -t migprobe'", 2 * MINUTE)?
  say("a host with the old Bash-first hook migrated to ish through an ordinary sync")
  Ok(())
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
  if !type_command(rig, "pidof ish >/dev/null", 1)? { return Err(failed("the login shell did not hand off to ish")) }
  if !type_command(rig, f"mkdir -p ~/.ssh && chmod 700 ~/.ssh && echo '{public}' >> ~/.ssh/authorized_keys && chmod 600 ~/.ssh/authorized_keys", 2)? { return Err(failed("the key for ssh was not accepted")) }
  log_out(rig)?
  guest.login(rig)?
  let _ = by_ssh(rig, f"doas sh ~/usr/host/alpine/verify.sh {test.mode}")?
  if test.mode == .Desktop { use_screen(rig)? }
  for command in USES { let _ = by_ssh(rig, command)? }
  if test.mode == .Desktop {
    let _ = by_ssh(rig, "codex --version && codex exec --help > /dev/null && opencode --version")?
    let _ = by_ssh(rig, "cd ~/usr && state=$HOME/.local/state/dl/opencode && cp $state /tmp/pin && echo opencode-older > $state && sh sync tools opencode && cmp /tmp/pin $state")?
  }
  use_portable_closure(rig)?
  use_ish_terminal(rig)?
  let _ = by_ssh(rig, "cd ~/usr && sh sync")?
  let _ = by_ssh(rig, "cd ~/usr && sh sync doctor")?
  let _ = by_ssh(rig, f"{HOME_STATE}.before")?
  let _ = by_ssh(rig, "cd ~/usr && sh sync")?
  let _ = by_ssh(rig, f"{HOME_STATE}.after && diff /tmp/home.before /tmp/home.after")?
  use_offline_recovery(rig)?
  use_migration(rig)?
  let omitted = if test.mode == .Desktop { OMITTED } else { OMITTED.push("opencode") }
  let names = [f"-name '{name}'" for name in omitted].join(" -o ")
  guest.must(rig, f"! find / -xdev -path {CHECKOUT} -prune -o -type f -size +100k \\( {names} \\) -print | grep .")?
  guest.must(rig, "! find / -xdev -type f \\( -name '*.rlib' -o -name '*.rmeta' \\) | grep . && ! ls -d /home/josh/.rustup/toolchains/* 2>/dev/null | grep .")?
  no_missing_instruction(rig)?
  if test.mode == .Desktop {
    guest.must(rig, "command -v openssl || apk add -q openssl", 10 * MINUTE)?
    let _ = by_ssh(rig, f"mkdir -p ~/usr/.work/tmp && cd ~/usr/.work/tmp && curl -fsSL {JOURNEY} -o journey.ts && echo '{JOURNEY_SHA256}  journey.ts' | sha256sum -c -")?
  }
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
  if test.mode == .Desktop {
    guest.must(away.rig, "su -l josh -c 'cd ~/usr/.work/tmp && mkdir -p .work/tmp && BUN_BE_BUN=1 ~/.local/bin/opencode journey.ts ~/.opencode/bin/opencode'", 30 * MINUTE)?
  }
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
  if asked.live { live_install(test)? } else if asked.from == null { install(test)? }
  var begun = asked.from == null and !asked.live
  for stage in STAGES {
    if stage == asked.from or (asked.live and stage == .Provisioned) { begun = true }
    if !begun { continue }
    if stage == asked.until { return Ok() }
    disk_from(rig, stage)?
    match stage {
      Installed => { provision(test)? }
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
