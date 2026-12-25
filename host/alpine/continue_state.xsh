##! Pure rules for single-invocation Alpine setup and the files and programs that carry it across a restart: the state record, boot menu targets, kexec decisions, service scripts and phase limits.

use prov_sys
use prov_tasks

## Why a state record, boot menu or phase transition was refused.
export error StateError = Invalid(message: Str)

## The recorded continuation between restarts. Never holds a credential.
export type State = {user: Str, mode: Str, skipped: List[Str], checkout: Str, revision: Str, phase: Str, starts: Int}

## What a boot menu entry starts: paths are relative to the installed root.
export type BootTarget = {kernel: Str, initrds: List[Str], options: Str}

type GrubItem = {title: Str, target: BootTarget?, path: List[Int]}
type Open = {kind: Str, title: Str, path: List[Int], kernel: Str, initrds: List[Str], options: Str, depth: Int}
type ExtEntry = {label: Str, menu: Str, kernel: Str, initrds: List[Str], options: Str}

## The phases a restart carries the operator through. The last one only starts the kernel with the options that provisioning configured.
export const PHASES = ["installed", "converted", "edge", "provisioned"]
## Where the state directory lives on the target root.
export const STATE_DIR = "/var/lib/usr-setup"
## The one state file below the state directory.
export const STATE_FILE = "/var/lib/usr-setup/state.json"
## The continuation service name.
export const SERVICE_NAME = "usr-setup"
## The continuation service script.
export const SERVICE = "/etc/init.d/usr-setup"
## The continuation service's default-runlevel link.
export const SERVICE_LINK = "/etc/runlevels/default/usr-setup"
## The temporary shutdown-runlevel service name.
export const KEXEC_SERVICE_NAME = "usr-setup-kexec"
## The temporary shutdown-runlevel service script.
export const KEXEC_SERVICE = "/etc/init.d/usr-setup-kexec"
## The temporary shutdown-runlevel service link.
export const KEXEC_SERVICE_LINK = "/etc/runlevels/shutdown/usr-setup-kexec"
## The marker in /run that arms the shutdown kexec service.
export const KEXEC_MARKER = "/run/usr-setup-kexec"
## The concatenated initrd file in /run that kexec loads.
export const KEXEC_INITRD = "/run/usr-setup-initrd"
## The virtual apk package that holds kexec-tools until finish removes it.
export const KEXEC_APK = ".usr-setup"
## How many starts one phase may take before the service is disabled.
export const MAX_STARTS = 3

const REVISION = rx"^[0-9a-f]{40}$"
const USER_NAME = rx"^[a-z_][a-z0-9_-]*$"

pure invalid(message: Str) -> Error {
  StateError.Invalid(message)
}

pure under(root: Str, path: Str) -> Str {
  if root == "/" or root == "" { path } else { root + path }
}

## Check a state record's fields and the optional steps it names.
export pure validate_state(state: State) -> Result[State, Error] {
  if state.user == "" or state.user == "root" or !USER_NAME.matches(state.user) {
    return Err(invalid(f"state user {state.user} is not a regular login name"))
  }
  if state.mode not in prov_sys.MODES {
    return Err(invalid(f"state mode {state.mode} is not server, desktop or control-plane"))
  }
  for step in state.skipped {
    if step not in prov_tasks.STEPS { return Err(invalid(f"state names unknown optional step {step}")) }
  }
  if state.skipped != prov_tasks.normalize_skips(state.skipped) {
    return Err(invalid("state optional steps are not unique and in offer order"))
  }
  if !state.checkout.starts_with("/") or state.checkout == "/" or "\n" in state.checkout or "'" in state.checkout {
    return Err(invalid(f"state checkout {state.checkout} is not an absolute path"))
  }
  if !REVISION.matches(state.revision) { return Err(invalid(f"state revision {state.revision} is not a full commit id")) }
  if state.phase not in PHASES { return Err(invalid(f"state phase {state.phase} is not one of {PHASES.join(", ")}")) }
  if state.starts < 0 { return Err(invalid(f"state starts {state.starts} is negative")) }
  Ok(state)
}

## The JSON text of a state record, with no extra fields.
export pure state_text(state: State) -> Result[Str, Error] {
  let _ = validate_state(state)?
  Ok(json.encode(state)?)
}

## Parse and validate a state record, refusing malformed or extra fields.
export pure parse_state(text: Str) -> Result[State, Error] {
  let decoded = match json.decode(text) {
    Ok(found) => found
    Err(_) => { return Err(invalid("state file is not valid JSON")) }
  }
  let state = match decoded.require_exact(State) {
    Ok(found) => found
    Err(failure) => { return Err(invalid(f"state file is malformed: {failure.message}")) }
  }
  validate_state(state)
}

pure writable_by_others(mode: Int) -> Bool {
  let group = (mode / 8) % 8
  let other = mode % 8
  group in [2, 3, 6, 7] or other in [2, 3, 6, 7]
}

## Read a state record from a root-owned 0700 directory, refusing a file that is not a plain root-owned file writable by others.
export proc read_state(location: Path, expected_uid: Int) -> Result[State, Error] {
  let directory = location.parent()
  let dir_stat = match fs.stat(directory, follow_symlinks: false) {
    Ok(found) => found
    Err(_) => { return Err(invalid(f"state directory {directory} is missing")) }
  }
  if dir_stat.kind != "dir" { return Err(invalid(f"{directory} is not a directory")) }
  if dir_stat.uid != expected_uid { return Err(invalid(f"{directory} is not owned by root")) }
  if dir_stat.mode % 4096 != 0o700 { return Err(invalid(f"{directory} is not mode 0700")) }
  let found = match fs.stat(location, follow_symlinks: false) {
    Ok(exists) => exists
    Err(_) => { return Err(invalid(f"state file {location} is missing")) }
  }
  if found.kind != "file" { return Err(invalid(f"{location} is not a regular file")) }
  if found.uid != expected_uid { return Err(invalid(f"{location} is not owned by root")) }
  if writable_by_others(found.mode % 4096) { return Err(invalid(f"{location} is writable by others")) }
  parse_state(location.read_text()?)
}

## Write the state record atomically and synced into a root-owned 0700 directory.
export proc write_state(root: Str, state: State) -> Result[Unit, Error] {
  let text = state_text(state)? + "\n"
  let directory = Path(under(root, STATE_DIR))
  let file = Path(under(root, STATE_FILE))
  let me = unix.id()?.euid
  if directory.exists()? {
    let found = match fs.stat(directory, follow_symlinks: false) {
      Ok(stat) => stat
      Err(failure) => { return Err(invalid(f"{directory}: {failure.message}")) }
    }
    if found.kind != "dir" { return Err(invalid(f"{directory} is not a directory")) }
    if found.uid != me { return Err(invalid(f"{directory} is not owned by root")) }
  } else {
    directory.mkdir(parents: true)?
  }
  directory.chmod(0o700)?
  let staged = fs.temp_sibling(file)?
  errdefer { let _ = staged.remove() }
  staged.write(text, 0o600)?
  fs.fsync(staged)?
  staged.rename(to: file, overwrite: true)?
  fs.fsync(directory)?
  Ok(())
}

## The state a new phase records: the same boundary twice is an error and each phase starts its count over.
export pure next_state(phase: Str, previous: State?, user: Str, mode: Str, skipped: List[Str], checkout: Str, revision: Str) -> Result[State, Error] {
  if phase not in PHASES { return Err(invalid(f"phase {phase} is not one of {PHASES.join(", ")}")) }
  if let prior = previous {
    if prior.phase == phase { return Err(invalid(f"the {phase} boundary already ran; refusing to restart into it again")) }
  }
  let state = State(user: user, mode: mode, skipped: prov_tasks.normalize_skips(skipped), checkout: checkout, revision: revision, phase: phase, starts: 0)
  validate_state(state)
}

## The state after resume counts this start.
export pure started(state: State) -> State {
  State(user: state.user, mode: state.mode, skipped: state.skipped, checkout: state.checkout, revision: state.revision, phase: state.phase, starts: state.starts + 1)
}

## Whether the setup.sh run that resume began has asked for another restart. The machine is then on its way down, and the new phase waits for the next start.
export pure restart_pending(began: State, now: State) -> Bool {
  now.phase != began.phase
}

## What resume does after counting the start and observing the root filesystem.
export pure resume_route(state: State, rootfs: Str) -> Str {
  if state.phase == "provisioned" { return "done" }
  if state.phase == "converted" and rootfs != "xfs" { "failed-conversion" } else if state.starts > MAX_STARTS { "limit" } else { "run" }
}

## The message that ends a conversion which put the ext4 root back, naming the reason xfs-root.sh reports.
export pure failed_conversion_message(reason: Str) -> Str {
  if reason == "" {
    "the last conversion put the ext4 root back; the service is removed; run setup.sh by hand to try again"
  } else {
    f"the last conversion put the ext4 root back: {reason}\nThe swap partition is restored; the service is removed; run setup.sh by hand to try again"
  }
}

## The message after the last allowed start, saying how to go on by hand.
export pure limit_message(state: State) -> Str {
  f"phase {state.phase} reached {state.starts} starts; the service is disabled and the state is kept in {STATE_DIR}. Fix the failure, then run setup.sh by hand after removing {STATE_DIR} and {SERVICE}"
}

## Whether kexec may be tried: SETUP_KEXEC not "no", the kernel supports it and kexec_load_disabled is 0.
export pure kexec_allowed(disabled: Str?, setup_kexec: Str) -> Bool {
  setup_kexec != "no" and disabled == "0"
}

## Whether a kexec load that exited with CODE gave a kernel to start on reboot.
export pure kexec_load_succeeded(code: Int) -> Bool {
  code == 0
}

## The kexec command that loads KERNEL, every initrd concatenated in order and the exact command line.
export pure kexec_command(target: BootTarget, root: Str, combined: Str, kexec_bin: Str) -> List[Str] {
  var argv = [kexec_bin, "-l", under(root, target.kernel)]
  if combined != "" { argv += [f"--initrd={combined}"] }
  if target.options != "" { argv += [f"--command-line={target.options}"] }
  argv
}

## The conversion's kexec target: the boot environment xfs_stage builds on the recovery filesystem.
export pure conversion_target(mount: Str, options: Str) -> BootTarget {
  BootTarget(kernel: f"{mount}/vmlinuz", initrds: [f"{mount}/initramfs"], options: options)
}

## The one-time messages when a credential was given but the next start cannot have it.
export pure credential_warnings(ts_given: Bool, gh_given: Bool) -> List[Str] {
  var messages: List[Str] = []
  if ts_given { messages += ["TS_AUTHKEY cannot survive the restart; the Tailscale device login appears on the console instead"] }
  if gh_given { messages += ["GH_TOKEN cannot survive the restart; the GitHub device login appears on the console instead"] }
  messages
}

## The POSIX sh OpenRC one-shot that runs resume in the foreground on the console with a controlling terminal. It drops OpenRC's own variables, which would make the services that setup starts skip what they need.
export pure service_text(checkout: Str) -> Str {
  f"""#!/sbin/openrc-run
description="Complete the recorded Alpine setup"

depend() {{
    after net sshd
}}

start() {{
    set -- env -i HOME=/root TERM="${{TERM:-linux}}" PATH="$PATH" sh '{checkout}/host/alpine/continue.sh' resume
    if command -v cttyhack >/dev/null 2>&1; then
        cttyhack "$@" </dev/console >/dev/console 2>&1
    else
        setsid -c "$@" </dev/console >/dev/console 2>&1
    fi
    return 0
}}
"""
}

## The temporary shutdown-runlevel service that runs kexec -e only when MARKER exists; if it returns, the reboot goes on.
export pure kexec_service_text(marker: Str = KEXEC_MARKER) -> Str {
  f"""#!/sbin/openrc-run
description="Start the kernel this restart loaded"

depend() {{
    after *
}}

start() {{
    if [ -e {marker} ]; then
        kexec -e || :
    fi
    return 0
}}
"""
}

## Install the resume service into ROOT and enable it in the default runlevel.
export proc install_service(root: Str, checkout: Str) -> Result[Unit, Error] {
  let service = Path(under(root, SERVICE))
  service.parent().mkdir(parents: true)?
  service.write(service_text(checkout), 0o755)?
  let links = Path(under(root, "/etc/runlevels/default"))
  links.mkdir(parents: true)?
  let link = links / SERVICE_NAME
  let _ = link.remove()
  link.symlink(to: Path(SERVICE))?
  Ok(())
}

## Remove the resume service and its default-runlevel link from ROOT.
export proc disable_service(root: Str) -> Result[Unit, Error] {
  let _ = Path(under(root, SERVICE_LINK)).remove()
  Ok(())
}

## Install the shutdown kexec service under ROOT and write the marker that arms it.
export proc install_kexec_service(root: Str, marker: Str = KEXEC_MARKER) -> Result[Unit, Error] {
  let service = Path(under(root, KEXEC_SERVICE))
  service.parent().mkdir(parents: true)?
  service.write(kexec_service_text(marker), 0o755)?
  let links = Path(under(root, "/etc/runlevels/shutdown"))
  links.mkdir(parents: true)?
  let link = links / KEXEC_SERVICE_NAME
  let _ = link.remove()
  link.symlink(to: Path(KEXEC_SERVICE))?
  let armed = Path(under(root, marker))
  armed.parent().mkdir(parents: true)?
  armed.write("")
  Ok(())
}

## Remove the services, their runlevel links, the marker and the concatenated initrd from ROOT.
export proc remove_continuation_files(root: Str) -> Result[Unit, Error] {
  for location in [SERVICE_LINK, KEXEC_SERVICE_LINK, SERVICE, KEXEC_SERVICE, KEXEC_MARKER, KEXEC_INITRD] {
    let _ = Path(under(root, location)).remove()
  }
  Ok(())
}

## Remove the state directory and everything in it from ROOT.
export proc remove_state(root: Str) -> Result[Unit, Error] {
  let _ = run.capture --text rm -rf f"{under(root, STATE_DIR)}"?
  Ok(())
}

pure unquote(word: Str) -> Str {
  let trimmed = word.trim()
  let size = trimmed.count_chars()
  if size >= 2 {
    let first = trimmed[0..1]
    let last = trimmed[size - 1..size]
    if (first == "'" and last == "'") or (first == "\"" and last == "\"") {
      return trimmed[1..size - 1]
    }
  }
  trimmed
}

pure logical_lines(text: Str) -> List[Str] {
  var out: List[Str] = []
  var current = ""
  for raw in text.lines() {
    var line = raw.trim()
    if current != "" { line = current + " " + line; current = "" }
    if line.ends_with("\\") {
      current = line[0..line.count_chars() - 1]
      continue
    }
    out += [line]
  }
  if current != "" { out += [current] }
  out
}

pure brace_delta(line: Str) -> Int {
  var delta = 0
  var quote = ""
  var escaped = false
  for i in range(line.count_chars()) {
    let ch = line[i..i + 1]
    if escaped {
      escaped = false
      continue
    }
    if ch == "\\" {
      escaped = true
      continue
    }
    if quote != "" {
      if ch == quote { quote = "" }
      continue
    }
    if ch == "'" or ch == "\"" {
      quote = ch
      continue
    }
    if ch == "{" { delta += 1 } else if ch == "}" { delta -= 1 }
  }
  delta
}

pure quoted_title(line: Str) -> Str {
  var start = -1
  var quote = ""
  for i in range(line.count_chars()) {
    let ch = line[i..i + 1]
    if start < 0 {
      if ch == "'" or ch == "\"" {
        start = i + 1
        quote = ch
      }
    } else if ch == quote {
      return line[start..i]
    }
  }
  ""
}

pure first_word(raw: Str) -> Str {
  let text = raw.trim()
  var i = 0
  while i < text.count_chars() {
    let ch = text[i..i + 1]
    if ch == " " or ch == "\t" { break }
    i += 1
  }
  text[0..i]
}

pure after_first_word(raw: Str) -> Str {
  let text = raw.trim()
  var i = 0
  while i < text.count_chars() {
    let ch = text[i..i + 1]
    if ch == " " or ch == "\t" { break }
    i += 1
  }
  text[i..].trim()
}

pure boot_path(path: Str) -> Str {
  var raw = path.trim()
  if raw.starts_with("(") {
    if let at = raw.find(")") { raw = raw[at + 1..] }
  }
  if raw.starts_with("/boot/") { raw } else if raw.starts_with("/") { "/boot" + raw } else { "/boot/" + raw }
}

pure grub_title(line: Str) -> Str {
  let quoted = quoted_title(line)
  if quoted != "" { quoted } else { first_word(after_first_word(line)) }
}

pure begins_with(path: List[Int], prefix: List[Int]) -> Bool {
  if prefix.len() > path.len() { return false }
  for i in range(prefix.len()) {
    if path[i] != prefix[i] { return false }
  }
  true
}

pure replace_last(open: List[Open], item: Open) -> List[Open] {
  open[0..open.len() - 1] + [item]
}

proc resolve_grub(items: List[GrubItem], value: Str) -> Result[BootTarget, Error] {
  let parts = value.split(">")
  var prefix: List[Int] = []
  var found: GrubItem? = null
  for part in parts {
    let step = unquote(part.trim())
    let candidates = [item for item in items if item.path.len() == prefix.len() + 1 and begins_with(item.path, prefix)]
    var chosen: GrubItem? = null
    match step.parse_int() {
      Ok(index) => {
        if index >= 0 and index < candidates.len() { chosen = candidates[index] }
      }
      Err(_) => {
        for item in candidates {
          if item.title == step { chosen = item }
        }
      }
    }
    if let match_item = chosen {
      prefix = match_item.path
      found = match_item
    } else {
      return Err(invalid(f"boot menu default {value} matches no menu entry"))
    }
  }
  if let item = found {
    if let target = item.target { return Ok(target) }
    let descendants = [d for d in items if d.path.len() > item.path.len() and begins_with(d.path, item.path) and d.target != null]
    if !descendants.is_empty() {
      if let target = descendants[0].target { return Ok(target) }
    }
  }
  Err(invalid(f"boot menu default {value} has no kernel"))
}

## Parse a GRUB grub.cfg and return the default entry's kernel, initrds and exact options.
export proc parse_grub_cfg(text: Str) -> Result[BootTarget, Error] {
  var default_value = ""
  var items: List[GrubItem] = []
  var open: List[Open] = []
  var path: List[Int] = []
  var counters: List[Int] = [0]
  for raw in logical_lines(text) {
    let line = raw.trim()
    if line == "" { continue }
    if open.is_empty() {
      if line.starts_with("#") { continue }
      if line.starts_with("set default=") or line.starts_with("set default =") {
        let pieces = line.split("=", maxsplit: 1)
        default_value = unquote(pieces[1])
        continue
      }
      let word = first_word(line)
      if word == "menuentry" or word == "submenu" {
        let title = grub_title(line)
        let idx = counters[counters.len() - 1]
        counters[counters.len() - 1] = idx + 1
        let item_path = path + [idx]
        let delta = brace_delta(line)
        let depth = if delta > 0 { delta } else { 1 }
        if word == "submenu" {
          items += [GrubItem(title: title, target: null, path: item_path)]
          open += [Open(kind: "submenu", title: title, path: item_path, kernel: "", initrds: [], options: "", depth: depth)]
          path = item_path
          counters += [0]
        } else {
          open += [Open(kind: "entry", title: title, path: item_path, kernel: "", initrds: [], options: "", depth: depth)]
        }
      }
      continue
    }
    let top = open[open.len() - 1]
    if top.kind == "submenu" {
      let word = first_word(line)
      if word == "menuentry" or word == "submenu" {
        let title = grub_title(line)
        let idx = counters[counters.len() - 1]
        counters[counters.len() - 1] = idx + 1
        let item_path = path + [idx]
        let delta = brace_delta(line)
        let depth = if delta > 0 { delta } else { 1 }
        if word == "submenu" {
          items += [GrubItem(title: title, target: null, path: item_path)]
          open += [Open(kind: "submenu", title: title, path: item_path, kernel: "", initrds: [], options: "", depth: depth)]
          path = item_path
          counters += [0]
        } else {
          open += [Open(kind: "entry", title: title, path: item_path, kernel: "", initrds: [], options: "", depth: depth)]
        }
        continue
      }
    }
    var updated = Open(kind: top.kind, title: top.title, path: top.path, kernel: top.kernel, initrds: top.initrds, options: top.options,
                       depth: top.depth + brace_delta(line))
    if top.kind == "entry" {
      let word = first_word(line)
      if (word == "linux" or word == "linuxefi") and top.kernel == "" {
        let rest = after_first_word(line)
        if rest != "" {
          updated = Open(kind: top.kind, title: top.title, path: top.path, kernel: boot_path(first_word(rest)), initrds: top.initrds,
                         options: after_first_word(rest), depth: updated.depth)
        }
      } else if word == "initrd" or word == "initrdefi" {
        var images = top.initrds
        for token in after_first_word(line).fields() { images += [boot_path(token)] }
        updated = Open(kind: top.kind, title: top.title, path: top.path, kernel: top.kernel, initrds: images, options: top.options, depth: updated.depth)
      }
    }
    open = replace_last(open, updated)
    if updated.depth <= 0 {
      open = open[0..open.len() - 1]
      if updated.kind == "entry" {
        items += [GrubItem(title: updated.title, target: BootTarget(kernel: updated.kernel, initrds: updated.initrds, options: updated.options), path: updated.path)]
      } else {
        path = path[0..path.len() - 1]
        counters = counters[0..counters.len() - 1]
      }
    }
  }
  if default_value == "" { return Err(invalid("the boot menu has no default entry")) }
  resolve_grub(items, default_value)
}

## Parse an extlinux.conf and return the default label's kernel, initrds and exact options.
export proc parse_extlinux_conf(text: Str) -> Result[BootTarget, Error] {
  var default_label = ""
  var marked_label = ""
  var entries: List[ExtEntry] = []
  var active = false
  var label = ""
  var menu = ""
  var kernel = ""
  var initrds: List[Str] = []
  var options = ""
  for raw in text.lines() {
    let line = raw.trim()
    if line == "" or line.starts_with("#") { continue }
    let word = first_word(line).upper()
    let rest = after_first_word(line)
    if word == "LABEL" {
      if active { entries += [ExtEntry(label: label, menu: menu, kernel: kernel, initrds: initrds, options: options)] }
      active = true
      label = first_word(rest)
      menu = ""
      kernel = ""
      initrds = []
      options = ""
    } else if word == "MENU" {
      let setting = first_word(rest).upper()
      if setting == "LABEL" { menu = after_first_word(rest).trim() }
      if setting == "DEFAULT" and active { marked_label = label }
    } else if word == "KERNEL" or word == "LINUX" {
      kernel = boot_path(first_word(rest))
    } else if word == "INITRD" {
      for token in rest.replace(",", with: " ").fields() { initrds += [boot_path(token)] }
    } else if word == "APPEND" {
      if options == "" { options = rest } else { options = options + " " + rest }
    } else if word == "DEFAULT" {
      default_label = unquote(rest)
    }
  }
  if active { entries += [ExtEntry(label: label, menu: menu, kernel: kernel, initrds: initrds, options: options)] }
  if default_label.lower().ends_with("menu.c32") {
    # The menu starts on its first entry when none is marked, as after the default kernel was replaced.
    default_label = if marked_label == "" and !entries.is_empty() { entries[0].label } else { marked_label }
  }
  if default_label == "" { return Err(invalid("the boot menu has no default entry")) }
  var chosen: ExtEntry? = null
  for entry in entries {
    if entry.label == default_label or entry.label.lower() == default_label.lower() { chosen = entry }
  }
  if chosen == null {
    for entry in entries {
      if entry.menu == default_label { chosen = entry }
    }
  }
  if let found = chosen {
    if found.kernel == "" { return Err(invalid(f"boot menu default {default_label} has no kernel")) }
    return Ok(BootTarget(kernel: found.kernel, initrds: found.initrds, options: found.options))
  }
  Err(invalid(f"boot menu default {default_label} matches no label"))
}

proc plain_file(location: Path) -> Result[Bool, Error] {
  match fs.stat(location, follow_symlinks: false) {
    Ok(found) => Ok(found.kind == "file")
    Err(_) => Ok(false)
  }
}

## Read the default entry of the installed boot menu below ROOT and return its target relative to ROOT.
export proc boot_menu_target(root: Str) -> Result[BootTarget, Error] {
  let grub = Path(under(root, "/boot/grub/grub.cfg"))
  if plain_file(grub)? { return parse_grub_cfg(grub.read_text()?) }
  let extlinux = Path(under(root, "/boot/extlinux.conf"))
  if plain_file(extlinux)? { return parse_extlinux_conf(extlinux.read_text()?) }
  let grub_path = under(root, "/boot/grub/grub.cfg")
  let extlinux_path = under(root, "/boot/extlinux.conf")
  Err(invalid(f"no boot menu at {grub_path} or {extlinux_path}"))
}

## The kexec program when kexec is allowed, installing kexec-tools under APK_NAME when it is missing; null when kexec is denied or unavailable.
export proc kexec_binary(disabled_path: Path, setup_kexec: Str, apk_name: Str) -> Result[Str?, Error] {
  let disabled = if disabled_path.exists()? { disabled_path.read_text()?.trim() } else { null }
  if !kexec_allowed(disabled, setup_kexec) { return Ok(null) }
  for candidate in ["/sbin/kexec", "/usr/sbin/kexec", "/usr/bin/kexec"] {
    if fs.access(Path(candidate), execute: true) ?? false { return Ok(candidate) }
  }
  let _ = run.capture --text apk add --quiet --interactive=no --virtual f"{apk_name}" kexec-tools?
  for candidate in ["/sbin/kexec", "/usr/sbin/kexec", "/usr/bin/kexec"] {
    if fs.access(Path(candidate), execute: true) ?? false { return Ok(candidate) }
  }
  Ok(null)
}

## Try to load TARGET into memory for the next start, returning whether a kexec will run at reboot.
export proc load_kexec(target: BootTarget, root: Str, kexec_bin: Str, disabled_path: Path, setup_kexec: Str, initrd_file: Path) -> Result[Bool, Error] {
  let disabled = if disabled_path.exists()? { disabled_path.read_text()?.trim() } else { null }
  if !kexec_allowed(disabled, setup_kexec) { return Ok(false) }
  if !(plain_file(Path(under(root, target.kernel)))?) { return Ok(false) }
  var combined = ""
  if target.initrds.is_empty() {
    let _ = initrd_file.remove()
  } else {
    var data = b""
    for name in target.initrds {
      let file = Path(under(root, name))
      if !(plain_file(file)?) { return Ok(false) }
      data = bytes.concat([data, file.read_bytes()?])
    }
    initrd_file.parent().mkdir(parents: true)?
    let staged = fs.temp_sibling(initrd_file)?
    staged.write(data, 0o600)?
    fs.fsync(staged)?
    staged.rename(to: initrd_file, overwrite: true)?
    combined = initrd_file.display()
  }
  let argv = kexec_command(target, root, combined, kexec_bin)
  let out = run.capture --text @argv?
  Ok(kexec_load_succeeded(out.status.shell_code()?))
}

proc armed(target: BootTarget, root: Str) -> Result[Bool, Error] {
  let disabled_path = Path("/proc/sys/kernel/kexec_load_disabled")
  let setup_kexec = env.get_or("SETUP_KEXEC", "")?
  guard let binary = kexec_binary(disabled_path, setup_kexec, KEXEC_APK)? else { return Ok(false) }
  let loaded = load_kexec(target, root, binary, disabled_path, setup_kexec, Path(KEXEC_INITRD))?
  if loaded { install_kexec_service("/")? }
  Ok(loaded)
}

## Load TARGET and arm its start at the next reboot, when kexec is allowed. Any failure leaves an ordinary restart, so it is only reported.
export proc arm_kexec(target: BootTarget, root: Str) -> Bool {
  armed(target, root) ?? { |failure|
    eprint f"setup: kexec was not loaded: {failure.message}"
    false
  }
}

## Restart the machine. When that fails, the loaded kernel is disarmed, so that a later poweroff is not a restart.
export proc restart() -> Result[Unit, Error] {
  let done = run.capture --text reboot?
  return Ok() when done.status.ok
  let _ = Path(KEXEC_MARKER).remove()
  Err(invalid("could not restart the machine"))
}
