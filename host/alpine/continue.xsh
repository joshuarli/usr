##! continue.xsh check | prepare-boot | next PHASE [ROOT] | resume | finish: carry a single setup invocation across restarts.

use continue_state
use prov_cli
use prov_sys
use prov_tasks
use xfs_stage

## Why a continuation command could not do what was asked.
error ContinueError = Failed(message: Str)

proc failed(message: Str) -> Error {
  ContinueError.Failed(message)
}

pure under(root: Str, path: Str) -> Str {
  if root == "/" or root == "" { path } else { root + path }
}

proc mount_points_below(root: Str) -> Result[List[Str], Error] {
  if root == "/" or root == "" { return Ok([]) }
  var points: List[Str] = []
  for line in prov_sys.text_or_empty(p"/proc/mounts")?.lines() {
    let fields = line.fields()
    if fields.len() >= 2 and (fields[1] == root or fields[1].starts_with(root + "/")) { points += [fields[1]] }
  }
  var ordered: List[Str] = []
  var remaining = points
  while !remaining.is_empty() {
    var deepest = remaining[0]
    for point in remaining {
      if point.count_chars() > deepest.count_chars() { deepest = point }
    }
    ordered += [deepest]
    remaining = [point for point in remaining if point != deepest]
  }
  Ok(ordered)
}

proc unmount_below(root: Str) -> Result[Unit, Error] {
  for point in mount_points_below(root)? {
    let _ = run.capture --text umount f"{point}"?
  }
  Ok(())
}

proc warning_credentials() -> Result[Unit, Error] {
  if env.get_or("SETUP_CREDENTIALS_NOTED", "")? == "1" { return Ok(()) }
  let given = continue_state.credential_warnings(env.get_or("TS_AUTHKEY", "")? != "", env.get_or("GH_TOKEN", "")? != "")
  for message in given { print f"setup: {message}" }
  Ok(())
}

proc arm_kexec(root: Str) -> Bool {
  match continue_state.boot_menu_target(root) {
    Ok(target) => continue_state.arm_kexec(target, root)
    Err(failure) => {
      eprint f"setup: kexec was not loaded: {failure.message}"
      false
    }
  }
}

proc reboot_machine(root: Str) -> Result[Unit, Error] {
  let _ = run.capture --text sync?
  if arm_kexec(root) { print "setup: restarting into the loaded kernel" }
  unmount_below(root)?
  let _ = run.capture --text sync?
  print "setup: machine is ready to restart"
  continue_state.restart()
}

proc revision_of(root: Str, checkout: Str) -> Result[Str, Error] {
  let given = env.get_or("SETUP_REVISION", "")?
  if given != "" { return Ok(given) }
  let repository = under(root, checkout)
  let found = run.capture --text git -c f"safe.directory={repository}" -C f"{repository}" rev-parse HEAD?
  if !found.status.ok { return Err(failed(f"cannot read the revision of {repository}")) }
  Ok(found.stdout.trim())
}

proc record_boundary(phase: Str, root: Str) -> Result[Unit, Error] {
  if phase not in continue_state.PHASES { return Err(failed(f"usage: continue.sh next PHASE [ROOT], with PHASE one of {continue_state.PHASES.join(", ")}, not {phase}")) }
  let user = env.get_or("USER_NAME", "josh")?
  let mode = env.get_or("INSTALL_MODE", "server")?
  let skip_given = env.get_or("SETUP_SKIP", "")?
  let unknown = prov_tasks.unknown_step(skip_given)
  if unknown != "" { return Err(failed(f"unknown optional step {unknown}")) }
  let skipped = prov_tasks.normalize_skips(skip_given.replace(",", with: " ").fields())
  let checkout = env.get_or("SETUP_CHECKOUT", "")?
  if checkout == "" { return Err(failed("SETUP_CHECKOUT is required to continue")) }
  let revision = revision_of(root, checkout)?
  let state_path = Path(under(root, continue_state.STATE_FILE))
  let previous = if state_path.exists()? { continue_state.read_state(state_path, 0)? } else { null }
  let state = continue_state.next_state(phase, previous, user, mode, skipped, checkout, revision)?
  continue_state.write_state(root, state)?
  continue_state.install_service(root, checkout)?
  print f"setup: recorded the {phase} boundary; restarting"
  warning_credentials()?
  reboot_machine(root)
}

proc finish_all() -> Result[Unit, Error] {
  continue_state.remove_continuation_files("/")?
  continue_state.remove_state("/")?
  for line in prov_sys.text_or_empty(p"/etc/apk/world")?.lines() {
    if line.starts_with(continue_state.KEXEC_APK) {
      let _ = run.capture --text apk del --quiet --interactive=no f"{continue_state.KEXEC_APK}"?
      break
    }
  }
  print "setup: provisioning is complete; the continuation state and services are removed"
  Ok(())
}

proc fail_resume(started: continue_state.State, message: Str) -> Result[Unit, Error] {
  if started.starts >= continue_state.MAX_STARTS {
    continue_state.disable_service("/")?
    return Err(failed(f"{message}\n{continue_state.limit_message(started)}"))
  }
  eprint f"setup: phase {started.phase} will be tried again at the next start ({started.starts} of {continue_state.MAX_STARTS})"
  Err(failed(message))
}

proc checkout_at_revision(state: continue_state.State) -> Result[Bool, Error] {
  if !Path(state.checkout).is_dir()? { return Ok(false) }
  let found = run.capture --text git -c f"safe.directory={state.checkout}" -C f"{state.checkout}" rev-parse HEAD?
  Ok(found.status.ok and found.stdout.trim() == state.revision)
}

proc run_setup(state: continue_state.State) -> Result[Int, Error] {
  let script = f"{state.checkout}/host/setup.sh"
  let skipped = prov_tasks.skip_text(state.skipped).lines().join(" ")
  let overlay: Map[Str] = {
    USER_NAME: state.user,
    INSTALL_MODE: state.mode,
    SETUP_SKIP: skipped,
    SETUP_CONTINUING: "1",
    SETUP_CONTINUING_PHASE: state.phase,
    SETUP_CHECKOUT: state.checkout,
    SETUP_REVISION: state.revision,
  }
  let ran = cd (Path(state.checkout)) {
    env (overlay) { process.run(process.command_argv("sh", ["sh", script])) }
  }?
  match ran {
    Ok(status) => Ok(status.shell_code()?),
    Err(_) => Err(failed(f"could not run {script}")),
  }
}

# Provisioning can change the kernel's options, and only a restart applies them.
proc restart_reason(state: continue_state.State) -> Result[Str, Error] {
  prov_cli.reboot_needed(prov_cli.preflight(prov_cli.real_host()?, state.mode, state.user, state.skipped)?)
}

proc last_restart(state: continue_state.State, reason: Str) -> Result[Unit, Error] {
  continue_state.write_state("/", continue_state.next_state("provisioned", state, state.user, state.mode, state.skipped, state.checkout, state.revision)?)?
  print f"setup: {reason}; restarting once more to apply the boot configuration"
  reboot_machine("/")
}

proc resume_phase() -> Result[Unit, Error] {
  if unix.id()?.euid != 0 { return Err(failed("run as root")) }
  let state_path = Path(continue_state.STATE_FILE)
  let loaded = match continue_state.read_state(state_path, 0) {
    Ok(found) => found
    Err(failure) => {
      let _ = continue_state.disable_service("/")?
      return Err(failed(f"{failure.message}; the continuation service is disabled"))
    }
  }
  let started = continue_state.started(loaded)
  continue_state.write_state("/", started)?
  let rootfs = prov_cli.root_filesystem(prov_sys.text_or_empty(p"/proc/mounts")?)
  let route = continue_state.resume_route(started, rootfs)
  if route == "done" { return finish_all() }
  if route == "failed-conversion" {
    let reason = match xfs_stage.last_failure() {
      Ok(found) => found ?? ""
      Err(failure) => failure.message
    }
    let message = continue_state.failed_conversion_message(reason)
    finish_all()?
    return Err(failed(message))
  }
  if route == "limit" {
    continue_state.disable_service("/")?
    return Err(failed(continue_state.limit_message(started)))
  }
  if !(checkout_at_revision(started)?) {
    return fail_resume(started, f"the checkout {started.checkout} is not at the recorded revision {started.revision}; not pulling")
  }
  print f"setup: continuing {started.phase} for {started.user} on start {started.starts}"
  match run_setup(started) {
    Ok(code) => {
      if code == 0 {
        if continue_state.restart_pending(started, continue_state.read_state(state_path, 0)?) { return Ok(()) }
        let reason = restart_reason(started)?
        return if reason == "" { finish_all() } else { last_restart(started, reason) }
      }
      return fail_resume(started, f"setup.sh for phase {started.phase} exited {code}")
    }
    Err(failure) => return fail_resume(started, f"setup.sh for phase {started.phase} could not run: {failure.message}")
  }
}

proc main() -> Result[Unit, Error] {
  if args.is_empty() { return Err(failed("usage: continue.sh check | prepare-boot | next PHASE [ROOT] | resume | finish")) }
  match args[0] {
    "check" => {
      let _ = prov_cli.login_account(prov_cli.real_host()?, env.get_or("USER_NAME", "josh")?, env.get_or("INSTALL_MODE", "server")?)?
      Ok()
    }
    "prepare-boot" => {
      if args.len() != 1 { return Err(failed("usage: continue.sh prepare-boot")) }
      let context = prov_cli.preflight(prov_cli.real_host()?, env.get("INSTALL_MODE")?, env.get("USER_NAME")?, preparing_edge_boot: true)?
      prov_tasks.prepare_edge_boot(context)
    }
    "next" => {
      if args.len() < 2 or args.len() > 3 { return Err(failed("usage: continue.sh next PHASE [ROOT]")) }
      let root = if args.len() == 3 { args[2] } else { "/" }
      record_boundary(args[1], root)
    }
    "resume" => {
      if args.len() != 1 { return Err(failed("usage: continue.sh resume")) }
      resume_phase()
    }
    "finish" => {
      if args.len() != 1 { return Err(failed("usage: continue.sh finish")) }
      finish_all()
    }
    else => Err(failed(f"unknown command {args[0]}; usage: continue.sh check | prepare-boot | next PHASE [ROOT] | resume | finish")),
  }
}

match main() {
  Ok(_) => exit 0
  Err(failure) => {
    eprint f"setup: {failure.message}"
    exit 1
  }
}
