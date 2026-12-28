##! The provisioner's preflight, plan, apply and verify commands and their command line.

use dag
use prov_sys
use prov_tasks
use sync_report
use tuning

## Where the host's files and the checkout live; tests point every field at a scratch tree.
export type Host = {root: Str, usr: Str, here: Str, euid: Int, min_uid: Int, reflink: Bool, owner_uid: Int, owner_gid: Int, pause: Duration}

## What a command asks the process to do: exit with the code after writing the message to standard error.
export type Exit = {code: Int, message: Str}

type Parsed = {command: Str, mode: Str, all: Bool}

const STATES = ["failed", "blocked", "applied", "current", "tolerated", "login", "conflict", "apply", "check", "warn"]
const ORIGINS = [prov_sys.USR_URL, prov_sys.USR_URL + ".git", "git@github.com:joshuarli/usr", "git@github.com:joshuarli/usr.git"]
const COMMANDS = ["apply", "plan", "verify"]

pure refuse(message: Str) -> Result[Unit, Error] {
  Err(prov_sys.ProvisionError.Refusal(message))
}

## The host the provisioner is running on.
export proc real_host() -> Result[Host, Error] {
  let script = path.absolute(process.script_path()?)?
  let here = script.parent()
  Ok(Host(root: "", usr: here.parent().parent().display(), here: here.display(), euid: unix.id()?.euid, min_uid: 1000, reflink: true,
          owner_uid: 0, owner_gid: 0, pause: 1s))
}

proc os_release(root: Str) -> Result[Map[Str], Error] {
  let text = prov_sys.text_or_empty(Path(root + "/etc/os-release"))?
  var values: Map[Str] = {}
  for line in text.lines() {
    let parts = line.split("=", maxsplit: 1)
    if parts.len() == 2 { values[parts[0]] = strip_quotes(parts[1].trim()) }
  }
  Ok(values)
}

pure strip_quotes(value: Str) -> Str {
  var text = value
  while text.starts_with("\"") { text = text[1..] }
  while text.ends_with("\"") { text = text[0..text.count_chars() - 1] }
  text
}

## Why the repositories are not the supported edge pair, or an empty string when they are.
export pure repository_refusal(repositories: Str) -> Str {
  let repos = [line.split("#")[0].trim() for line in repositories.lines() if line.split("#")[0].trim() != ""]
  if repos.is_empty() { return "/etc/apk/repositories is empty; run setup-apkrepos" }
  if [repo for repo in repos if !rx"/edge/(main|community)/*$".matches(repo)].len() > 0 {
    return "only edge main and community repositories are supported; this provisioner targets edge, so convert stable installs first (see README)"
  }
  if [repo for repo in repos if rx"/edge/community/*$".matches(repo)].is_empty() {
    return "enable the edge community repository in /etc/apk/repositories"
  }
  ""
}

## The login account a name refers to, refusing system accounts and homes the account does not own.
export proc resolve_user(host: Host, name: Str) -> Result[prov_sys.Account, Error] {
  if name == "root" { refuse("USER_NAME must be a regular user, not root")? }
  var entry: List[Str] = []
  for line in prov_sys.text_or_empty(Path(host.root + "/etc/passwd"))?.lines() {
    let fields = line.split(":")
    if fields.len() >= 6 and fields[0] == name { entry = fields }
  }
  if entry.is_empty() { refuse(f"user {name} does not exist; create it with setup-user or adduser")? }
  let uid = entry[2].parse_int()?
  if uid < host.min_uid { refuse(f"user {name} has uid {uid}; a regular login (uid >= 1000) is required")? }
  let home = Path(entry[5])
  if !prov_sys.is_dir(home)? or fs.stat(home, follow_symlinks: true)?.uid != uid {
    refuse(f"home directory {home} of {name} is missing or not owned by {name}")?
  }
  Ok(prov_sys.Account(name: name, uid: uid, gid: entry[3].parse_int()?, home: home))
}

## The message a filesystem that cannot share file extents is refused with.
export pure reflink_refusal(home: Path, reason: Str) -> Str {
  f"the filesystem holding {home} cannot share file extents ({reason}); reinstall Alpine with an XFS root: ROOTFS=xfs MKFS_OPTS_ROOT='-m reflink=1' (see README)"
}

## Why a root filesystem other than XFS is refused: reflink-enabled XFS is the
## provisioning invariant, so a non-XFS root is rejected before any change.
export pure rootfs_refusal(rootfs: Str) -> Str {
  if rootfs == "xfs" { "" } else { f"root filesystem is {rootfs}, not xfs; on a fresh ext4 install host/setup.sh can convert it; otherwise reinstall Alpine with an XFS root: ROOTFS=xfs MKFS_OPTS_ROOT='-m reflink=1' (see README)" }
}

## The filesystem type mounted at /, or "" when /proc/mounts has no root entry.
export pure root_filesystem(mounts: Str) -> Str {
  for line in mounts.lines() {
    let fields = line.fields()
    if fields.len() > 2 and fields[1] == "/" { return fields[2] }
  }
  ""
}

pure strerror_of(message: Str) -> Str {
  let tail = message.split(": ")
  let text = tail[tail.len() - 1]
  let cut = text.find(" (os error")
  if let at = cut { text.byte_slice(0, length: at) } else { text }
}

## Refuse a directory whose filesystem cannot clone a file's extents,
## leaving nothing behind. The refusal names the directory, so the same
## probe covers the root filesystem and the user's home.
export proc ensure_reflink(dir: Path) -> Result[Unit, Error] {
  let scratch = fs.tempdir_in(dir)?
  defer { let _ = scratch.close() }
  let probe_dir = scratch.host_path()?
  let source = fp"{probe_dir}/source"
  let clone = fp"{probe_dir}/clone"
  source.write("reflink probe\n")?
  match fs.copy_file(source, clone, reflink: "always") {
    Ok(_) => Ok()
    Err(failure) => refuse(reflink_refusal(dir, strerror_of(failure.message)))
  }
}

## The account that logs in to a host of this mode, refusing one whose password field would keep it out or let anyone in.
export proc login_account(host: Host, name: Str, mode: Str) -> Result[prov_sys.Account, Error] {
  let account = resolve_user(host, name)?
  var password = ""
  for line in prov_sys.text_or_empty(Path(host.root + "/etc/shadow"))?.lines() {
    let fields = line.split(":")
    if fields.len() >= 2 and fields[0] == name { password = fields[1] }
  }
  if mode == "control-plane" {
    let disable = f"turn the password off with: echo '{name}:*' | chpasswd -e"
    if password == "" { refuse(f"user {name} has an empty password; {disable}")? }
    # OpenSSH without PAM refuses every login, by key too, to an account whose password field starts with "!".
    if password.starts_with("!") { refuse(f"user {name} is locked, so sshd refuses its keys too; {disable}")? }
  } else if !password.starts_with("$") { refuse(f"user {name} has no usable password; set one with: passwd {name}")? }
  Ok(account)
}

pure valid_mode(mode: Str) -> Result[Str, Error] {
  if mode not in prov_sys.MODES { refuse(f"INSTALL_MODE must be server, desktop or control-plane, not {mode}")? }
  Ok(mode)
}

## Check every precondition and describe the host, changing nothing. SKIPPED names the optional steps this run declines.
export proc preflight(host: Host, mode: Str, user_name: Str, skipped: List[Str] = [], preparing_edge_boot: Bool = false) -> Result[prov_sys.Context, Error] {
  let _ = valid_mode(mode)?
  let root = host.root
  if host.euid != 0 { refuse("run as root, for example: doas sh usr/host/alpine/install.sh")? }
  if (os_release(root)?.get("ID") ?? "") != "alpine" { refuse("this provisioner supports only Alpine Linux")? }
  let repositories = if preparing_edge_boot { "/etc/apk/repositories.setup-edge" } else { "/etc/apk/repositories" }
  let refusal = repository_refusal(prov_sys.text_or_empty(Path(root + repositories))?)
  if refusal != "" { refuse(refusal)? }
  let scout = prov_sys.Context(mode: mode, user: prov_sys.Account(name: user_name, uid: 0, gid: 0, home: Path(root + "/")),
                               arch: "", cpu: tuning.parse_cpuinfo("", ""), authkey: "", root: root, usr: host.usr, here: host.here,
                               owner_uid: host.owner_uid, owner_gid: host.owner_gid, pause: host.pause, skipped: skipped)
  let arch = prov_sys.checked(scout, ["apk", "--print-arch"])?.stdout.trim()
  if arch not in ["x86_64", "aarch64"] { refuse(f"architecture {arch} is not supported")? }
  let rootfs = root_filesystem(prov_sys.text_or_empty(Path(root + "/proc/mounts"))?)
  let xfs_refusal = rootfs_refusal(rootfs)
  if xfs_refusal != "" { refuse(xfs_refusal)? }
  let shallow = prov_sys.capture(scout, ["git", "-c", f"safe.directory={host.usr}", "-C", host.usr, "rev-parse", "--is-shallow-repository"])?
  if shallow.stdout.trim() != "false" {
    refuse("this checkout is shallow; home recognizes its installed files from full history: git fetch --unshallow")?
  }
  let account = login_account(host, user_name, mode)?
  if host.reflink {
    ensure_reflink(Path(root + "/"))?
    ensure_reflink(account.home)?
  }
  let c = prov_sys.Context(mode: mode, user: account, arch: arch, cpu: tuning.parse_cpuinfo(arch, prov_sys.text_or_empty(Path(root + "/proc/cpuinfo"))?),
                           authkey: env.get_or("TS_AUTHKEY", "")?, root: root, usr: host.usr, here: host.here,
                           owner_uid: host.owner_uid, owner_gid: host.owner_gid, pause: host.pause, skipped: skipped)
  if mode == "server" and prov_sys.list_file(c, "tools-server.txt")?.is_empty() {
    refuse("tools-server.txt is missing or empty; the server tool profile cannot be selected")?
  }
  if !prov_sys.is_file(fp"{host.usr}/sync")? or !prov_sys.is_file(fp"{host.usr}/tools/sync/sync.xsh")? {
    refuse(f"{host.usr} is not the usr checkout; clone {prov_sys.USR_URL} and run usr/host/alpine/install.sh from it")?
  }
  let origin = prov_sys.as_user_capture(c, f"git -C '{host.usr}' remote get-url origin")?
  if origin.code != 0 { refuse(f"{host.usr} is not a git checkout")? }
  if origin.stdout.trim() not in ORIGINS {
    refuse(f"{host.usr} is a checkout of {origin.stdout.trim()}, not {prov_sys.USR_URL}")?
  }
  if mode == "desktop" {
    if prov_sys.succeeds(c, ["apk", "info", "-e", "linux-lts"])? {
      refuse("linux-lts is installed; this desktop runs linux-stable: apk add linux-stable && apk del linux-lts, then reboot")?
    }
    for line in prov_sys.text_or_empty(Path(root + "/etc/inittab"))?.lines() {
      let fields = line.split(":")
      if fields.len() > 2 and fields[0] == "tty0" and fields[2] == "respawn" {
        refuse("a getty on tty0 shares the tty1 console with the desktop login; comment out the tty0 line in /etc/inittab and run: kill -HUP 1")?
      }
    }
  }
  Ok(c)
}

## Why the running kernel lacks the boot configuration, or an empty string when it matches.
export proc reboot_needed(c: prov_sys.Context) -> Result[Str, Error] {
  let missing = tuning.cmdline_missing(prov_sys.text_or_empty(prov_sys.at(c, "/proc/cmdline"))?, prov_tasks.kernel_options(c)?)
  if !missing.is_empty() { return Ok("the running kernel was booted without " + missing.join(" ")) }
  let clock = prov_sys.text_or_empty(prov_sys.at(c, "/sys/devices/system/clocksource/clocksource0/current_clocksource"))?.trim()
  if tuning.stable_tsc(c.cpu) and !c.cpu.hypervisor and clock != "tsc" { return Ok(f"the kernel clocksource is {clock}, not tsc") }
  Ok("")
}

## One reported line per task.
export pure line_of(name: Str, state: Str, detail: Str) -> sync_report.TaskLine {
  sync_report.TaskLine(name: name, state: state, detail: detail)
}

## The plan: one line per task in dependency order.
export proc plan_lines(c: prov_sys.Context, tasks: List[dag.Task]) -> Result[List[sync_report.TaskLine], Error] {
  let inspected = prov_tasks.inspect(c, tasks)?
  Ok([line_of(item.task.name, if item.probe.conflict { "conflict" } else if item.probe.current { "current" } else { "apply" }, item.probe.detail) for item in inspected])
}

proc render(title: Str, lines: List[sync_report.TaskLine], show_all: Bool) -> Result[Bool, Error] {
  let color = sync_report.color_output()?
  print (sync_report.paint(f"home {title}", "1", color))
  for row in sync_report.rows(lines, show_all, color) { print $row }
  let tally = sync_report.counts(lines, STATES)
  let healthy = sync_report.healthy(tally, "apply")
  let mark = if healthy { sync_report.paint("✓", "32", color) } else { sync_report.paint("✗", "31", color) }
  print f"  {mark} {sync_report.summary(tally, color)}"
  Ok(healthy)
}

## Probe every task, stop on any conflict, then apply the graph in dependency order; the exit code.
export proc apply_with(c: prov_sys.Context, tasks: List[dag.Task], show_all: Bool) -> Result[Int, Error] {
  let planned = plan_lines(c, tasks)?
  if [line for line in planned if line.state == "conflict"].len() > 0 {
    let _ = render("plan", planned, show_all)?
    eprint "home: resolve each conflict, then rerun; nothing was changed"
    return Ok(1)
  }
  let results = [line_of(item.name, item.state, item.detail) for item in prov_tasks.run_graph(c, tasks, 1)?]
  # OpenRC compares whole seconds, so its dependency cache misses a service installed in the second
  # the cache was written. The next boot would then leave that service out.
  if [line for line in results if line.state == "applied"].len() > 0 { let _ = prov_sys.checked(c, ["rc-update", "-u"])? }
  if !render("apply", results + prov_tasks.left_out(c)?, show_all)? { return Ok(1) }
  let reason = reboot_needed(c)?
  if reason != "" { print f"home: {reason}; reboot to apply the boot configuration" }
  if c.mode != "desktop" {
    print f"home: provisioned {c.mode} for {c.user.name}. Run: doas sh usr/host/alpine/verify.sh {c.mode}"
  } else {
    print f"home: provisioned desktop. Log out, then log in as {c.user.name} on tty1. Run: doas sh usr/host/alpine/verify.sh"
  }
  let skipped_here = skipped_summary(c)
  if skipped_here != "" { print f"home: {skipped_here}" }
  let reminder = if "tailscale" in [t.name for t in tasks] { prov_tasks.tailscale_reminder(c)? } else { "" }
  if reminder != "" { print f"home: {reminder}" }
  Ok(0)
}

## The final report line naming the skipped optional steps and how to add them later, or an empty string.
export pure skipped_summary(c: prov_sys.Context) -> Str {
  let declined = [step for step in prov_tasks.steps_for_mode(c.mode) if step in c.skipped]
  if declined.is_empty() { "" } else { f"skipped optional steps: {declined.join(" ")}; add them later by rerunning setup.sh and answering y for them" }
}

## Verify every task's postcondition and the runtime checks; the exit code.
export proc verify_with(c: prov_sys.Context, tasks: List[dag.Task], show_all: Bool) -> Result[Int, Error] {
  dag.validate(tasks)?
  var lines = prov_tasks.left_out(c)?
  for t in dag.order(tasks) {
    let found = prov_tasks.verify_guarded(c, t)
    lines += [line_of(t.name, if found.conflict { "conflict" } else if found.current { "current" } else { "failed" }, found.detail)]
  }
  for check in prov_tasks.checks(c)? {
    if !prov_tasks.capability_available(c, check.capability)? {
      lines += [line_of(check.label, "skipped", f"requires {check.capability}")]
      continue
    }
    match prov_tasks.run_check(c, check) {
      Ok(passed) => { lines += [line_of(check.label, if passed { "current" } else { "failed" }, "")] }
      Err(failure) => { lines += [line_of(f"{check.label}: {prov_sys.label(failure)}: {failure.message}", "failed", "")] }
    }
  }
  let reason = reboot_needed(c)?
  if reason != "" { lines += [line_of("reboot", "failed", f"{reason}; reboot to apply the boot configuration")] }
  let healthy = render(f"verify {c.mode}", lines, show_all)?
  let skipped_here = skipped_summary(c)
  if skipped_here != "" { print f"home: {skipped_here}" }
  Ok(if healthy { 0 } else { 1 })
}

proc ask_mode() -> Result[Str, Error] {
  let tty = match unix.open_fd(p"/dev/tty", write: true) {
    Ok(found) => found
    Err(_) => { return Err(prov_sys.ProvisionError.Refusal("no terminal for the install type prompt; set INSTALL_MODE=server or INSTALL_MODE=desktop")) }
  }
  let input = unix.open_fd(p"/dev/tty", nonblock: false)?
  defer {
    let _ = unix.close_fd(input)
    let _ = unix.close_fd(tty)
  }
  while true {
    let _ = unix.write_fd(tty, bytes.from_text("home: install type, server or desktop: "))?
    var answer = ""
    var finished = false
    while !finished {
      let chunk = unix.read_fd(input, 1)?
      if chunk.is_empty() { refuse("no install type chosen; set INSTALL_MODE=server or INSTALL_MODE=desktop")? }
      let letter = chunk.utf8() ?? ""
      if letter == "\n" { finished = true } else { answer += letter }
    }
    let choice = if answer.trim() == "s" { "server" } else if answer.trim() == "d" { "desktop" } else { answer.trim() }
    if choice in prov_sys.MODES { return Ok(choice) }
    let _ = unix.write_fd(tty, bytes.from_text("home: answer server or desktop\n"))?
  }
  Ok("")
}

## The install mode: the given one when valid, otherwise asked for on the terminal.
export proc choose_mode(given: Str) -> Result[Str, Error] {
  if given != "" { return valid_mode(given) }
  ask_mode()
}

proc terminal_available() -> Result[Bool, Error] {
  match unix.open_fd(p"/dev/tty", write: true) {
    Ok(fd) => {
      let _ = unix.close_fd(fd)
      Ok(true)
    }
    Err(_) => Ok(false),
  }
}

proc read_tty_line(input: Int) -> Result[Str, Error] {
  var answer = ""
  var finished = false
  while !finished {
    let chunk = unix.read_fd(input, 1)?
    if chunk.is_empty() { refuse("no answer on the terminal")? }
    let letter = chunk.utf8() ?? ""
    if letter == "\n" { finished = true } else { answer += letter }
  }
  Ok(answer)
}

proc ask_step(tty: Int, input: Int, step: Str, default_yes: Bool) -> Result[Bool, Error] {
  let hint = if default_yes { "[Y/n]" } else { "[y/N]" }
  while true {
    let _ = unix.write_fd(tty, bytes.from_text(f"home: {step}: {prov_tasks.step_description(step)} {hint}: "))?
    let answer = read_tty_line(input)?.trim()
    if answer == "" { return Ok(default_yes) }
    if answer in ["y", "Y", "yes", "YES"] { return Ok(true) }
    if answer in ["n", "N", "no", "NO"] { return Ok(false) }
    let _ = unix.write_fd(tty, bytes.from_text("home: answer y or n\n"))?
  }
  Ok(true)
}

## The optional steps this command declines: SETUP_SKIP when set, the recorded answer as the default, asked for on a terminal when APPLY is true.
export proc resolve_skips(host: Host, mode: Str, asking: Bool) -> Result[List[Str], Error] {
  let recorded = prov_tasks.recorded_skips(prov_sys.text_or_empty(Path(host.root + "/etc/home/skip"))?)
  match env.get("SETUP_SKIP") {
    Ok(given) => {
      let unknown = prov_tasks.unknown_step(given)
      if unknown != "" { refuse(f"unknown optional step {unknown}; SETUP_SKIP chooses from: {prov_tasks.STEPS.join(" ")}")? }
      return Ok(prov_tasks.normalize_skips(given.replace(",", with: " ").fields()))
    }
    Err(_) => {}
  }
  if !asking or !(terminal_available()?) { return Ok(prov_tasks.normalize_skips(recorded)) }
  let tty = match unix.open_fd(p"/dev/tty", write: true) {
    Ok(found) => found
    Err(_) => { return Ok(prov_tasks.normalize_skips(recorded)) }
  }
  let input = unix.open_fd(p"/dev/tty", nonblock: false)?
  defer {
    let _ = unix.close_fd(input)
    let _ = unix.close_fd(tty)
  }
  var skipped: List[Str] = []
  for step in prov_tasks.steps_for_mode(mode) {
    if !(ask_step(tty, input, step, step not in recorded)?) { skipped += [step] }
  }
  Ok(prov_tasks.normalize_skips(skipped))
}

pure usage_error(prefix: Str, message: Str) -> Exit {
  Exit(code: 2, message: f"{prefix}\n{message}")
}

proc parse(argv: List[Str]) -> Result[Parsed, Exit] {
  let top = "usage: provision [-h] {apply,plan,verify} ..."
  if argv.is_empty() { return Err(usage_error(top, "provision: error: the following arguments are required: command")) }
  let command = argv[0]
  if command in ["-h", "--help"] { return Err(Exit(code: 0, message: top)) }
  if command not in COMMANDS {
    return Err(usage_error(top, f"provision: error: argument command: invalid choice: '{command}' (choose from 'apply', 'plan', 'verify')"))
  }
  let sub = f"usage: provision {command} [-h] [--all] [{{server,desktop,control-plane}}]"
  var mode = ""
  var all = false
  var extra: List[Str] = []
  for word in argv[1..] {
    if word in ["-h", "--help"] { return Err(Exit(code: 0, message: sub)) }
    if word == "--all" { all = true } else if word in prov_sys.MODES and mode == "" { mode = word } else { extra += [word] }
  }
  if !extra.is_empty() {
    let first = extra[0]
    if !first.starts_with("-") and mode == "" {
      return Err(usage_error(sub, f"provision {command}: error: argument mode: invalid choice: '{first}' (choose from 'server', 'desktop', 'control-plane')"))
    }
    return Err(usage_error(top, "provision: error: unrecognized arguments: " + extra.join(" ")))
  }
  Ok(Parsed(command: command, mode: mode, all: all))
}

proc dispatch(host: Host, parsed: Parsed) -> Result[Int, Error] {
  let account_name = if env.get_or("USER_NAME", "")? == "" { "josh" } else { env.get_or("USER_NAME", "")? }
  let installed = prov_sys.text_or_empty(Path(host.root + "/etc/home/install-mode"))?.trim()
  if parsed.command == "apply" {
    let mode = choose_mode(if parsed.mode != "" { parsed.mode } else { env.get_or("INSTALL_MODE", "")? })?
    print f"home: installing {mode}"
    let skipped = resolve_skips(host, mode, true)?
    let c = preflight(host, mode, account_name, skipped)?
    return apply_with(c, prov_tasks.graph(c)?, parsed.all)
  }
  let mode = if parsed.mode != "" { parsed.mode } else if installed != "" { installed } else { "desktop" }
  let skipped = resolve_skips(host, mode, false)?
  let c = preflight(host, mode, account_name, skipped)?
  if parsed.command == "verify" { return verify_with(c, prov_tasks.graph(c)?, parsed.all) }
  let lines = plan_lines(c, prov_tasks.graph(c)?)? + prov_tasks.left_out(c)?
  Ok(if render(f"plan {mode}", lines, true)? { 0 } else { 1 })
}

## Run one command line against a host: the exit code and what to tell the operator on standard error.
export proc entry(argv: List[Str], host: Host) -> Result[Exit, Error] {
  let parsed = match parse(argv) {
    Ok(found) => found
    Err(stop) => { return Ok(stop) }
  }
  match dispatch(host, parsed) {
    Ok(code) => Ok(Exit(code: code, message: ""))
    Err(failure) => {
      if failure is prov_sys.ProvisionError.Refusal { return Ok(Exit(code: 1, message: f"home: {failure.message}")) }
      Err(failure)
    }
  }
}
