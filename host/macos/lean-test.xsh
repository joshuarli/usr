##! Behavior tests for macos lean: the service and preference policy, its sudo worker protocol, the label index and the command line. Every host command is a fake executable first on PATH in a scratch directory that records each call; nothing here runs the real launchctl, defaults, pmset, networksetup, mdutil, tmutil, log, sudo, killall, kill, rm or sw_vers. Run through host/macos/test.sh.

use lean
use plist

error TestError = Failed

type Lab = {root: Path, scratch: Path}
type Sandbox = {dir: Path, bin: Path, data: Path, calls: Path, events: Path, out: Path, err: Path, fixtures: Path, cache: Path, variables: Map[Str], root: Path}
type Rule = {args: List[Str], status: Int, stdout: Str, stderr: Str}

const FAKED = ["launchctl", "defaults", "pmset", "networksetup", "mdutil", "tmutil", "log", "killall", "kill", "rm", "sw_vers", "sudo", "pgrep"]
const EMPTY_PLIST = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">\n<plist version=\"1.0\">\n<dict/>\n</plist>\n"

proc fail(message: Str) -> Result[Unit, Error] {
  Err(TestError.Failed(message))
}

proc expect(label: Str, ok: Bool) -> Result[Unit, Error] {
  if !ok { return fail(f"{label}: assertion failed") }
  Ok()
}

proc expect_str(label: Str, got: Str, want: Str) -> Result[Unit, Error] {
  if got != want { return fail(f"{label}: expected {want}, got {got}") }
  Ok()
}

proc expect_int(label: Str, got: Int, want: Int) -> Result[Unit, Error] {
  if got != want { return fail(f"{label}: expected {want}, got {got}") }
  Ok()
}

proc expect_lines(label: Str, got: List[Str], want: List[Str]) -> Result[Unit, Error] {
  if got != want { return fail(f"{label}: expected {want.join(" | ")}, got {got.join(" | ")}") }
  Ok()
}

proc shq(text: Str) -> Str {
  "'" + text.replace("'", with: "'\\''") + "'"
}

proc rule_pattern(args: List[Str]) -> Str {
  [if item == "*" { "*" } else { shq(item) } for item in args].join("\" \"")
}

proc fake(sb: Sandbox, name: Str, rules: List[Rule], fallback: Rule) -> Result[Unit, Error] {
  var text = "#!/bin/sh\n{ printf '%s' \"$FAKE_ELEVATED\"; printf '\\t%s' " + shq(name) + " \"$@\"; printf '\\n'; } >> " + shq(sb.calls.display()) + "\ncase \"$*\" in\n"
  var index = 0
  for rule in rules + [fallback] {
    index += 1
    let pattern = if rule.args.is_empty() { "*" } else { rule_pattern(rule.args) }
    var body = ""
    if rule.stdout != "" {
      let location = fp"{sb.data}/{name}.{index}.out"
      location.write(rule.stdout)?
      body += f"cat {shq(location.display())}; "
    }
    if rule.stderr != "" {
      let location = fp"{sb.data}/{name}.{index}.err"
      location.write(rule.stderr)?
      body += f"cat {shq(location.display())} >&2; "
    }
    text += f"{pattern}) {body}exit {rule.status} ;;\n"
  }
  text += "esac\n"
  let script = fp"{sb.bin}/{name}"
  script.write(text, 0o755)?
  Ok()
}

proc ok_rule() -> Rule {
  Rule(args: [], status: 0, stdout: "", stderr: "")
}

proc answer(args: List[Str], status: Int, stdout: Str, stderr: Str) -> Rule {
  Rule(args: args, status: status, stdout: stdout, stderr: stderr)
}

proc fake_all(sb: Sandbox, name: Str, rules: List[Rule]) -> Result[Unit, Error] {
  fake(sb, name, rules, ok_rule())
}

proc fake_failing(sb: Sandbox, name: Str, rules: List[Rule]) -> Result[Unit, Error] {
  fake(sb, name, rules, answer([], 7, "", "permission denied"))
}

proc install_sudo(sb: Sandbox) -> Result[Unit, Error] {
  let text = "#!/bin/sh\nprintf 'start\\n' >> " + shq(sb.events.display()) + "\nFAKE_ELEVATED=1 \"$@\"\nrc=$?\nprintf 'stop %s\\n' \"$rc\" >> " + shq(sb.events.display()) + "\n[ -z \"$FAKE_SUDO_FAIL\" ] || exit 1\nexit \"$rc\"\n"
  fp"{sb.bin}/sudo".write(text, 0o755)
}

proc sandbox(lab: Lab, name: Str) -> Result[Sandbox, Error] {
  let dir = fp"{lab.scratch}/{name}"
  dir.remove()?
  dir.mkdir(parents: true)?
  let bin = fp"{dir}/bin"
  let data = fp"{dir}/data"
  let fixtures = fp"{dir}/fixtures"
  let cache = fp"{dir}/cache"
  for made in [bin, data, fixtures, cache] { made.mkdir()? }
  let original = env.get_or("PATH", "")?
  let variables: Map[Str] = {PATH: f"{bin}:{original}", USR_ROOT: lab.root.display(), TMPDIR: dir.display(), FAKE_ELEVATED: "0", FAKE_SUDO_FAIL: ""}
  let sb = Sandbox(dir: dir, bin: bin, data: data, calls: fp"{dir}/calls.log", events: fp"{dir}/events.log", out: fp"{dir}/out.txt", err: fp"{dir}/err.txt", fixtures: fixtures, cache: cache, variables: variables, root: lab.root)
  for faked in FAKED {
    fake_all(sb, faked, [])?
  }
  install_sudo(sb)?
  sb.calls.write("")?
  sb.events.write("")?
  Ok(sb)
}

proc verify_path(sb: Sandbox) -> Result[Unit, Error] {
  for faked in FAKED {
    continue when faked == "sudo"
    sb.calls.write("")?
    let probe = [faked, "--fake-self-check"]
    let _ = run.capture --text @probe
    let rows = call_lines(sb)?
    expect_lines(f"fake {faked} is first on PATH", rows, [f"user {faked} --fake-self-check"])?
  }
  let _ = run.capture --text sudo true
  expect_lines("fake sudo is first on PATH", events(sb)?, ["start", "stop 0"])?
  sb.calls.write("")?
  sb.events.write("")?
  Ok()
}

proc call_lines(sb: Sandbox) -> Result[List[Str], Error] {
  let text = sb.calls.read_text()?
  var rows: List[Str] = []
  for line in text.lines() {
    let fields = line.split("\t")
    let who = if fields[0] == "1" { "root" } else { "user" }
    rows = rows.push(who + " " + fields[1..].join(" "))
  }
  Ok(rows)
}

proc events(sb: Sandbox) -> Result[List[Str], Error] {
  Ok(sb.events.read_text()?.lines())
}

proc output_lines(sb: Sandbox) -> Result[List[Str], Error] {
  if sb.out.exists()? { Ok(sb.out.read_text()?.lines()) } else { Ok([]) }
}

proc error_text(sb: Sandbox) -> Result[Str, Error] {
  if sb.err.exists()? { sb.err.read_text() } else { Ok("") }
}

proc capture_host(sb: Sandbox, worker: lean.Worker?) -> lean.Host {
  lean.Host(worker: worker, out: lean.Capture(sb.out), err: lean.Capture(sb.err))
}

proc root_host(sb: Sandbox) -> Result[lean.Host, Error] {
  let worker = lean.start_worker(sb.root)?
  Ok(capture_host(sb, worker))
}

proc stop(host: lean.Host) -> Result[Unit, Error] {
  if let worker = host.worker { lean.stop_worker(worker) } else { Ok() }
}

proc state(mode: lean.Mode) -> lean.State {
  lean.new_state(mode, 501, "27.0", "Golden Gate", "27")
}

proc with_labels(base: lean.State, real: List[Str]) -> lean.State {
  {...base, real_labels: real.to_set()}
}

proc command_failure(label: Str, failure: Error, code: Int, stderr: Str) -> Result[Unit, Error] {
  match failure {
    lean.LeanError.CommandFailed {argv: _, returncode: got, stderr: text} => {
      expect_int(f"{label} status", got, code)?
      expect_str(f"{label} stderr", text, stderr)
    }
    else => fail(f"{label}: expected a command failure, got {lean.describe(failure)}")
  }
}

proc must_fail(label: Str, outcome: Result[Unit, Error], code: Int, stderr: Str) -> Result[Unit, Error] {
  match outcome {
    Ok(_) => fail(f"{label}: expected the command to fail")
    Err(failure) => command_failure(label, failure, code, stderr)
  }
}

proc must_fail_state(label: Str, outcome: Result[lean.State, Error], code: Int, stderr: Str) -> Result[Unit, Error] {
  match outcome {
    Ok(_) => fail(f"{label}: expected the command to fail")
    Err(failure) => command_failure(label, failure, code, stderr)
  }
}

proc must_fail_flag(label: Str, outcome: Result[Bool, Error], code: Int, stderr: Str) -> Result[Unit, Error] {
  match outcome {
    Ok(_) => fail(f"{label}: expected the command to fail")
    Err(failure) => command_failure(label, failure, code, stderr)
  }
}

proc must_fail_done(label: Str, outcome: Result[lean.Completed, Error], code: Int, stderr: Str) -> Result[Unit, Error] {
  match outcome {
    Ok(_) => fail(f"{label}: expected the command to fail")
    Err(failure) => command_failure(label, failure, code, stderr)
  }
}

proc must_fail_list(label: Str, outcome: Result[List[Str], Error], code: Int, stderr: Str) -> Result[Unit, Error] {
  match outcome {
    Ok(_) => fail(f"{label}: expected the command to fail")
    Err(failure) => command_failure(label, failure, code, stderr)
  }
}

proc whole_plan(sb: Sandbox) -> lean.Plan {
  lean.Plan(sections: [], preserve: [], launchd_dirs: [], cache_dir: sb.cache.display(), log: ["log"])
}

proc label_plist(label: Str) -> Str {
  f"<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">\n<plist version=\"1.0\">\n<dict>\n\t<key>Label</key>\n\t<string>{label}</string>\n</dict>\n</plist>\n"
}

proc keys_plist(keys: List[Str]) -> Str {
  let body = [f"<key>{key}</key><true/>" for key in keys].join("")
  f"<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<plist version=\"1.0\"><dict>{body}</dict></plist>\n"
}

proc fixture_labels(sb: Sandbox, directory: Str, labels: List[Str]) -> Result[Str, Error] {
  let where = fp"{sb.fixtures}/{directory}"
  where.mkdir(parents: true)?
  for label in labels { fp"{where}/{label}.plist".write(label_plist(label))? }
  Ok(where.display())
}

proc scenario_managed_preferences(lab: Lab) -> Result[Unit, Error] {
  for bundle in lean.USER_DEFAULTS {
    let reverted = [f"{entry.domain}|{entry.key}" for entry in lean.USER_DEFAULTS_REVERT.get(bundle.title)?] |> sort()
    let managed = [f"{spec.domain}|{spec.key}" for spec in bundle.specs] |> sort()
    expect_lines(f"{bundle.title} is reverted", managed, reverted)?
    expect(f"{bundle.title} has a preview", bundle.title in lean.USER_DEFAULTS_PREVIEW)?
    expect(f"{bundle.title} has a completion line", bundle.title in lean.USER_DEFAULTS_DONE)?
    expect(f"{bundle.title} has a restored line", bundle.title in lean.USER_DEFAULTS_RESTORED)?
  }
  Ok()
}

proc mutation_outcome(host: lean.Host, plan: lean.Plan, which: Str, st: lean.State) -> Result[Unit, Error] {
  if which == "spotlight" { return lean.apply_spotlight_tmutil(host, st) }
  if which == "pmset" { return lean.apply_pmset(host, st) }
  if which == "ipv6" { return lean.apply_ipv6(host, st) }
  lean.apply_logging(host, plan, st)
}

proc scenario_mutations_abort(lab: Lab) -> Result[Unit, Error] {
  let sb = sandbox(lab, "mutations-abort")?
  fake_failing(sb, "networksetup", [answer(["-listallnetworkservices"], 0, "header\nWi-Fi\n", "")])?
  for faked in ["mdutil", "tmutil", "pmset", "rm", "log"] { fake_failing(sb, faked, [])? }
  let plan = whole_plan(sb)
  let cases = [
    ["spotlight", "Indexing disabled", "Spotlight indexing re-enabled"],
    ["pmset", "Power Nap, TCP keepalive", "pmset battery defaults restored"],
    ["ipv6", "IPv6 disabled", "IPv6 restored"],
    ["logging", "Unified logging disabled", "Unified logging restored"],
  ]
  env (sb.variables) {
    verify_path(sb)?
    let host = root_host(sb)?
    for entry in cases {
      for mode in [lean.Apply, lean.Revert] {
        let applying = mode == lean.Apply
        let success = if applying { entry[1] } else { entry[2] }
        let step = f"mutation {entry[0]} {if applying { "apply" } else { "revert" }}"
        sb.out.write("")?
        must_fail(f"{step} aborts before success", mutation_outcome(host, plan, entry[0], state(mode)), 7, "permission denied")?
        for line in output_lines(sb)? { expect(f"{step}: success line absent", success not in line)? }
      }
    }
    stop(host)?
    Ok()
  }?
  Ok()
}

proc scenario_missing_executable(lab: Lab) -> Result[Unit, Error] {
  let sb = sandbox(lab, "missing-executable")?
  env (sb.variables) {
    verify_path(sb)?
    let host = root_host(sb)?
    let elevated_run = lean.elevated(host, ["lean-missing-f5-tool", "-a", "-i", "off"])
    match elevated_run {
      Ok(_) => fail("a missing elevated executable did not fail")?
      Err(failure) => expect("elevated missing executable is typed", failure is lean.LeanError.MissingExecutable)?
    }
    let local_run = lean.command(capture_host(sb, null), ["lean-missing-f5-tool"])
    match local_run {
      Ok(_) => fail("a missing local executable did not fail")?
      Err(failure) => expect("local missing executable is typed", failure is lean.LeanError.MissingExecutable)?
    }
    stop(host)?
    Ok()
  }?
  Ok()
}

proc scenario_failed_mutations_not_applied(lab: Lab) -> Result[Unit, Error] {
  let sb = sandbox(lab, "failed-mutations")?
  for faked in ["launchctl", "defaults"] { fake_failing(sb, faked, [])? }
  env (sb.variables) {
    verify_path(sb)?
    let host = root_host(sb)?
    for mode in [lean.Apply, lean.Revert] {
      for domain in ["user", "system"] {
        let step = f"failed {if mode == lean.Apply { "apply" } else { "revert" }} {domain} mutation counts nothing as applied"
        let before = with_labels(state(mode), ["com.apple.example"])
        if domain == "user" {
          must_fail_state(step, lean.disable_user(host, before, "com.apple.example"), 7, "permission denied")?
        } else {
          let queued = lean.disable_system(host, before, "com.apple.example")?
          must_fail_state(step, lean.flush_system(host, queued), 7, "permission denied")?
        }
        expect_int(f"{step} n_applied", before.n_applied, 0)?
        expect(f"{step} disabled_user", before.disabled_user.is_empty())?
        expect(f"{step} disabled_system", before.disabled_system.is_empty())?
      }
    }
    must_fail_flag("mdns preference write", lean.ensure_default(host, lean.MDNS_DEFAULT), 7, "permission denied")?
    must_fail("defaults delete", lean.defaults_delete(host, "example", "key", lean.Plain), 7, "permission denied")?
    stop(host)?
    Ok()
  }?
  Ok()
}

proc scenario_failed_discovery(lab: Lab) -> Result[Unit, Error] {
  let sb = sandbox(lab, "failed-discovery")?
  fake_failing(sb, "networksetup", [])?
  env (sb.variables) {
    verify_path(sb)?
    must_fail_list("service discovery", lean.list_network_services(capture_host(sb, null)), 7, "permission denied")?
    Ok()
  }?
  Ok()
}

proc scenario_delete_absent_key(lab: Lab) -> Result[Unit, Error] {
  let sb = sandbox(lab, "delete-absent")?
  fake_all(sb, "defaults", [answer(["export", "example", "-"], 0, EMPTY_PLIST, "")])?
  env (sb.variables) {
    verify_path(sb)?
    let host = root_host(sb)?
    lean.defaults_delete(host, "example", "MissingKey", lean.Root)?
    stop(host)?
    Ok()
  }?
  expect_lines("calls", call_lines(sb)?, ["root defaults export example -"])
}

proc scenario_delete_failure(lab: Lab) -> Result[Unit, Error] {
  let sb = sandbox(lab, "delete-failure")?
  fake_all(sb, "defaults", [answer(["export", "example", "-"], 0, keys_plist(["ExistingKey"]), ""), answer(["delete", "example", "ExistingKey"], 1, "", "permission denied")])?
  env (sb.variables) {
    verify_path(sb)?
    must_fail("delete failure", lean.defaults_delete(capture_host(sb, null), "example", "ExistingKey", lean.Plain), 1, "permission denied")?
    Ok()
  }?
  expect_lines("calls", call_lines(sb)?, ["user defaults export example -", "user defaults delete example ExistingKey"])
}

proc scenario_probes_return_status(lab: Lab) -> Result[Unit, Error] {
  let sb = sandbox(lab, "probes")?
  for faked in ["defaults", "sw_vers"] { fake_failing(sb, faked, [])? }
  env (sb.variables) {
    verify_path(sb)?
    let host = root_host(sb)?
    let current = lean.defaults_read(host, lean.MDNS_DEFAULT)?
    expect("unreadable default is absent", current == null)?
    expect_str("sw_vers", lean.sw_vers(host, "buildVersion")?, "unknown")?
    expect_int("probe status", lean.probe(host, ["sh", "-c", "exit 7"])?.returncode, 7)?
    stop(host)?
    Ok()
  }?
  Ok()
}

proc scenario_performance_attempts_all(lab: Lab) -> Result[Unit, Error] {
  let sb = sandbox(lab, "performance")?
  var rules: List[Rule] = []
  var first = true
  for spec in lean.PERFORMANCE_DEFAULTS {
    let value = if first { "stale" } else { spec.expected }
    first = false
    rules = rules.push(answer(["read", spec.domain, spec.key], 0, value + "\n", ""))
  }
  fake_all(sb, "defaults", rules)?
  env (sb.variables) {
    verify_path(sb)?
    lean.apply_performance_defaults(capture_host(sb, null), state(lean.Apply))?
    Ok()
  }?
  let rows = call_lines(sb)?
  expect_int("every preference is read", [row for row in rows if row.starts_with("user defaults read")].len(), lean.PERFORMANCE_DEFAULTS.len())?
  expect_int("one preference is written", [row for row in rows if row.starts_with("user defaults write")].len(), 1)?
  expect_int("Dock restarted once", [row for row in rows if row == "user killall Dock"].len(), 1)
}

proc scenario_cli_failure_stops_worker(lab: Lab) -> Result[Unit, Error] {
  let sb = sandbox(lab, "cli-failure")?
  fake_all(sb, "sw_vers", [answer(["-productVersion"], 0, "27.0\n", ""), answer(["-buildVersion"], 0, "build\n", "")])?
  fake_failing(sb, "mdutil", [])?
  let status = env (sb.variables) {
    verify_path(sb)?
    lean.main_with(capture_host(sb, null), whole_plan(sb), [])?
  }?
  expect_int("status", status, 1)?
  let errors = error_text(sb)?
  expect("stderr names the command", "mdutil" in errors)?
  expect("stderr carries the command's own message", "permission denied" in errors)?
  for line in output_lines(sb)? { expect("no summary after a failure", !line.starts_with("Changed:"))? }
  expect_lines("worker events", events(sb)?, ["start", "stop 0"])
}

proc scenario_verification_failure(lab: Lab) -> Result[Unit, Error] {
  let sb = sandbox(lab, "verification-failure")?
  let agents = fixture_labels(sb, "agents", ["com.apple.example"])?
  fake_all(sb, "sw_vers", [answer(["-productVersion"], 0, "15.0\n", ""), answer(["-buildVersion"], 0, "build\n", "")])?
  fake_all(sb, "launchctl", [answer(["print", "*"], 1, "", "")])?
  let check = lean.PreserveCheck(label: "com.apple.example", desc: "Example", domain: lean.Gui, optional: false)
  let plan = lean.Plan(sections: [], preserve: [lean.PreserveSection(title: "Preserved", checks: [check])], launchd_dirs: [agents], cache_dir: sb.cache.display(), log: ["log"])
  let status = env (sb.variables) {
    verify_path(sb)?
    lean.main_with(capture_host(sb, null), plan, [])?
  }?
  expect_int("status", status, 1)?
  let printed = output_lines(sb)?
  expect("failed verification is reported", "  FAIL Example — not loaded (com.apple.example)" in printed)?
  expect("warning counts the failure", "WARNING: 1 preserved service(s) not loaded." in printed)?
  expect_str("stderr", error_text(sb)?, "")
}


proc scenario_apply_user_services(lab: Lab) -> Result[Unit, Error] {
  let sb = sandbox(lab, "apply-user")?
  let child = spawn run sleep 20 ?
  let pid = child.pid
  fake_all(sb, "launchctl", [
    answer(["print", "gui/501/com.apple.live"], 0, f"state = running\n\tpid = {pid}\n", ""),
    answer(["print", "gui/501/com.apple.live.too"], 113, "", "Could not find service"),
  ])?
  var st = with_labels(state(lean.Apply), ["com.apple.live", "com.apple.live.too", "com.apple.done", "com.apple.done.too"])
  st = {...st, disabled_user: ["com.apple.done", "com.apple.done.too"].to_set()}
  env (sb.variables) {
    verify_path(sb)?
    let host = capture_host(sb, null)
    for label in ["com.apple.gone", "com.apple.done", "com.apple.live", "com.apple.gone.too", "com.apple.done.too", "com.apple.live.too"] {
      st = lean.disable_user(host, st, label)?
    }
    Ok()
  }?
  expect_lines("calls", call_lines(sb)?, [
    "user launchctl disable gui/501/com.apple.live",
    "user launchctl print gui/501/com.apple.live",
    "user launchctl disable gui/501/com.apple.live.too",
    "user launchctl print gui/501/com.apple.live.too",
  ])?
  let ended = wait child?
  expect("the listed process was sent SIGTERM", ended.signaled() and ended.signal_number()? == 15)?
  expect_int("applied", st.n_applied, 2)?
  expect_int("unchanged", st.n_unchanged, 2)?
  expect_int("skipped", st.n_skipped, 2)?
  expect("both disabled", "com.apple.live" in st.disabled_user and "com.apple.live.too" in st.disabled_user)?
  expect_lines("output", output_lines(sb)?, [
    "  STALE com.apple.gone (skipped)",
    "  = com.apple.done (already disabled)",
    "  - com.apple.live",
    "  STALE com.apple.gone.too (skipped)",
    "  = com.apple.done.too (already disabled)",
    "  - com.apple.live.too",
  ])
}

proc scenario_no_process_kills_nothing(lab: Lab) -> Result[Unit, Error] {
  let sb = sandbox(lab, "no-process")?
  let child = spawn run sleep 20 ?
  let pid = child.pid
  fake_all(sb, "launchctl", [answer(["print", "gui/501/com.apple.idle"], 113, "", "Could not find service")])?
  let st = with_labels(state(lean.Apply), ["com.apple.idle"])
  let after = env (sb.variables) {
    verify_path(sb)?
    lean.disable_user(capture_host(sb, null), st, "com.apple.idle")?
  }?
  let alive = run.capture --text /bin/kill -0 $pid
  let sent = process.kill(pid, "TERM")
  let ended = wait child?
  expect("the unrelated process survived until the test stopped it", alive.status.ok and ended.signaled())?
  expect_int("applied", after.n_applied, 1)
}

proc scenario_revert_enables_stale(lab: Lab) -> Result[Unit, Error] {
  let sb = sandbox(lab, "revert-stale")?
  let st = with_labels(state(lean.Revert), ["com.apple.user"])
  let after = env (sb.variables) {
    verify_path(sb)?
    let host = root_host(sb)?
    var next = lean.disable_user(host, st, "com.apple.user")?
    next = lean.disable_user(host, next, "com.apple.gone")?
    next = lean.disable_system(host, next, "com.apple.gone.system")?
    next = lean.flush_system(host, next)?
    stop(host)?
    next
  }?
  expect_lines("calls", call_lines(sb)?, [
    "user launchctl enable gui/501/com.apple.user",
    "user launchctl enable gui/501/com.apple.gone",
    "root launchctl enable system/com.apple.gone.system",
  ])?
  expect_int("applied", after.n_applied, 3)
}

proc scenario_preview_modes(lab: Lab) -> Result[Unit, Error] {
  for mode in [lean.DryRun, lean.Audit] {
    let auditing = mode == lean.Audit
    let name = if auditing { "audit" } else { "dry-run" }
    let sb = sandbox(lab, f"preview-{name}")?
    let after = env (sb.variables) {
      verify_path(sb)?
      let host = capture_host(sb, null)
      var next = with_labels(state(mode), ["com.apple.user"])
      next = lean.disable_user(host, next, "com.apple.user")?
      next = lean.disable_user(host, next, "com.apple.gone.user")?
      next = lean.disable_system(host, next, "com.apple.user")?
      next = lean.disable_system(host, next, "com.apple.gone")?
      lean.flush_system(host, next)?
    }?
    expect_lines(f"{name} calls", call_lines(sb)?, [])?
    expect_int(f"{name} pending", after.pending_system.len(), 0)?
    let stale = if auditing { "STALE {}" } else { "STALE {} (not on Golden Gate 27.0 — would skip)" }
    expect_lines(f"{name} output", output_lines(sb)?, [
      "  com.apple.user",
      "  " + stale.replace("{}", with: "com.apple.gone.user"),
      "  com.apple.user",
      "  " + stale.replace("{}", with: "com.apple.gone"),
    ])?
    let wanted: Set[Str] = if auditing { ["com.apple.user", "com.apple.gone.user", "com.apple.gone"].to_set() } else { [].to_set() }
    expect(f"{name} audit targets", after.audit_targets == wanted)?
  }
  Ok()
}

proc scenario_system_batch(lab: Lab) -> Result[Unit, Error] {
  let sb = sandbox(lab, "system-batch")?
  fake_all(sb, "launchctl", [
    answer(["print", "system/com.apple.a"], 0, "pid = 11\n", ""),
    answer(["print", "system/com.apple.b"], 0, "pid = 12\n", ""),
    answer(["print", "system/com.apple.c"], 0, "pid = 13\n", ""),
    answer(["print", "system/com.apple.idle"], 113, "", "Could not find service"),
    answer(["print", "system/com.apple.d"], 0, "pid = 14\n", ""),
  ])?
  fake_all(sb, "kill", [
    answer(["-9", "12"], 1, "", "kill: 12: No such process"),
    answer(["-9", "13"], 1, "", "kill: 13: Operation not permitted"),
    answer(["-9", "14"], 1, "", "kill: 14: Operation not permitted"),
  ])?
  var st = with_labels(state(lean.Apply), ["com.apple.a", "com.apple.b", "com.apple.c", "com.apple.d", "com.apple.idle", "com.apple.done", "com.apple.done.too"])
  st = {...st, disabled_system: ["com.apple.done", "com.apple.done.too"].to_set()}
  let labels = ["com.apple.idle", "com.apple.c", "com.apple.a", "com.apple.d", "com.apple.b"]
  let after = env (sb.variables) {
    verify_path(sb)?
    let host = root_host(sb)?
    for label in ["com.apple.idle", "com.apple.c", "com.apple.a", "com.apple.d", "com.apple.b", "com.apple.done", "com.apple.gone", "com.apple.gone.too", "com.apple.done.too"] {
      st = lean.disable_system(host, st, label)?
    }
    expect_lines("disable_system only queues", call_lines(sb)?, [])?
    let flushed = lean.flush_system(host, st)?
    stop(host)?
    flushed
  }?
  expect_lines("calls", call_lines(sb)?, [f"root launchctl disable system/{label}" for label in labels] + [
    "root launchctl print system/com.apple.idle",
    "root launchctl print system/com.apple.c",
    "root kill -9 13",
    "root launchctl print system/com.apple.a",
    "root kill -9 11",
    "root launchctl print system/com.apple.d",
    "root kill -9 14",
    "root launchctl print system/com.apple.b",
    "root kill -9 12",
  ])?
  expect_int("applied", after.n_applied, 5)?
  expect_int("unchanged", after.n_unchanged, 2)?
  expect_int("skipped", after.n_skipped, 2)?
  expect_int("kill denied", after.n_kill_denied, 2)?
  expect_int("pending", after.pending_system.len(), 0)?
  for label in labels { expect(f"{label} disabled", label in after.disabled_system)? }
  expect("denied kill is reported", "  ! macOS refused to stop PID 13 for com.apple.c; launchd is disabled, but the process remains running" in output_lines(sb)?)
}

proc scenario_unexpected_kill_failure(lab: Lab) -> Result[Unit, Error] {
  let sb = sandbox(lab, "kill-failure")?
  fake_all(sb, "launchctl", [answer(["print", "system/com.apple.a"], 0, "pid = 11\n", "")])?
  fake_all(sb, "kill", [answer(["-9", "11"], 2, "", "kill: invalid argument")])?
  let st = with_labels(state(lean.Apply), ["com.apple.a"])
  env (sb.variables) {
    verify_path(sb)?
    let host = root_host(sb)?
    let queued = lean.disable_system(host, st, "com.apple.a")?
    must_fail_state("unexpected kill failure", lean.flush_system(host, queued), 2, "kill: invalid argument")?
    expect_int("denied kills", queued.n_kill_denied, 0)?
    stop(host)?
    Ok()
  }?
  Ok()
}

proc scenario_preserved_services(lab: Lab) -> Result[Unit, Error] {
  let agent = lean.PreserveCheck(label: "com.apple.user", desc: "User agent", domain: lean.Gui, optional: false)
  let daemon = lean.PreserveCheck(label: "com.apple.system", desc: "System daemon", domain: lean.Daemon, optional: false)
  let absent = lean.PreserveCheck(label: "com.vendor.absent", desc: "Vendor agent", domain: lean.Gui, optional: true)
  let missing = lean.PreserveCheck(label: "com.apple.missing", desc: "Missing daemon", domain: lean.Daemon, optional: false)
  for mode in [lean.Apply, lean.Revert] {
    let applying = mode == lean.Apply
    let name = if applying { "apply" } else { "revert" }
    let sb = sandbox(lab, f"preserved-{name}")?
    let failing = if applying { "system/com.apple.system" } else { "gui/501/com.apple.user" }
    fake_all(sb, "launchctl", [
      answer(["print", failing], 113, "", "not found"),
      answer(["print", "system/com.apple.missing"], 113, "", "not found"),
    ])?
    let after = env (sb.variables) {
      verify_path(sb)?
      let host = root_host(sb)?
      var next = with_labels(state(mode), ["com.apple.user", "com.apple.system", "com.apple.missing"])
      for check in [agent, daemon, absent, missing] {
        next = lean.ensure_service(host, next, check)?
      }
      stop(host)?
      next
    }?
    let enables = if applying { ["user launchctl enable gui/501/com.apple.user", "root launchctl enable system/com.apple.system", "root launchctl enable system/com.apple.missing"] } else { [] }
    let wanted = enables + [
      "user launchctl print gui/501/com.apple.user",
      "root launchctl print system/com.apple.system",
      "root launchctl print system/com.apple.missing",
    ]
    let got_sorted = call_lines(sb)? |> sort()
    let want_sorted = wanted |> sort()
    expect_lines(f"{name} calls", got_sorted, want_sorted)?
    expect_int(f"{name} verify failures", after.verify_fail, 2)?
    let first = if applying { ["  OK  User agent", "  FAIL System daemon — not loaded (com.apple.system)"] } else { ["  FAIL User agent — not loaded (com.apple.user)", "  OK  System daemon"] }
    expect_lines(f"{name} output", output_lines(sb)?, first + ["  --  Vendor agent not installed (com.vendor.absent)", "  FAIL Missing daemon — not loaded (com.apple.missing)"])?
  }
  Ok()
}

proc scenario_audit_preserve_checks(lab: Lab) -> Result[Unit, Error] {
  let sb = sandbox(lab, "audit-preserve")?
  let after = env (sb.variables) {
    verify_path(sb)?
    let host = capture_host(sb, null)
    var next = with_labels(state(lean.Audit), ["com.apple.user"])
    next = lean.ensure_service(host, next, lean.PreserveCheck(label: "com.apple.user", desc: "User", domain: lean.Gui, optional: false))?
    lean.ensure_service(host, next, lean.PreserveCheck(label: "com.apple.old", desc: "Old", domain: lean.Daemon, optional: false))?
  }?
  expect_lines("calls", call_lines(sb)?, [])?
  expect("audit preserve set", after.audit_preserve == ["com.apple.user", "com.apple.old"].to_set())?
  expect("stale preserve check is flagged", "  STALE  Old (com.apple.old) — preserve check can never pass" in output_lines(sb)?)
}

proc scenario_disabled_lists(lab: Lab) -> Result[Unit, Error] {
  let sb = sandbox(lab, "disabled-lists")?
  let listing = "\tdisabled services = {\n\t\t\"com.apple.a\" => disabled\n\t\t\"com.apple.b\" => enabled\n\t}\n"
  fake_all(sb, "launchctl", [
    answer(["print-disabled", "gui/501"], 0, listing, ""),
    answer(["print-disabled", "system"], 0, "\"com.apple.s\" => true\n\"com.apple.t\" => false\n", ""),
  ])?
  let applied = env (sb.variables) {
    verify_path(sb)?
    let host = root_host(sb)?
    let loaded = lean.load_disabled_state(host, state(lean.Apply))?
    for mode in [lean.DryRun, lean.Audit, lean.Revert] {
      let untouched = lean.load_disabled_state(host, state(mode))?
      expect(f"{mode == lean.Revert} reads nothing", untouched.disabled_user.is_empty() and untouched.disabled_system.is_empty())?
    }
    stop(host)?
    loaded
  }?
  expect_lines("calls", call_lines(sb)?, ["user launchctl print-disabled gui/501", "root launchctl print-disabled system"])?
  expect("disabled user list", applied.disabled_user == ["com.apple.a"].to_set())?
  expect("disabled system list", applied.disabled_system == ["com.apple.s"].to_set())
}

proc scenario_audit_findings(lab: Lab) -> Result[Unit, Error] {
  let real = ["com.apple.kept", "com.apple.SiriAgent", "com.apple.Telemetry.x", "com.apple.preserved", "com.apple.finder", "com.apple.siri.target"].to_set()
  let targets = ["com.apple.kept", "com.apple.siri.target", "com.apple.old.target"].to_set()
  let preserve = ["com.apple.preserved", "com.apple.old.preserve"].to_set()
  let found = lean.audit_findings(real, targets, preserve)
  expect_lines("stale targets", found.stale_targets, ["com.apple.old.target"])?
  expect_lines("stale preserve", found.stale_preserve, ["com.apple.old.preserve"])?
  expect_lines("candidates", found.candidates, ["com.apple.SiriAgent", "com.apple.Telemetry.x"])
}

proc scenario_ipv6_services(lab: Lab) -> Result[Unit, Error] {
  let listing = "An asterisk (*) denotes that a network service is disabled.\nWi-Fi\n* Thunderbolt Bridge\n\nTailscale\nCorp VPN (IKEv2)\n"
  for mode in [lean.Apply, lean.Revert] {
    let applying = mode == lean.Apply
    let name = if applying { "apply" } else { "revert" }
    let flag = if applying { "-setv6off" } else { "-setv6automatic" }
    let sb = sandbox(lab, f"ipv6-{name}")?
    fake_all(sb, "networksetup", [answer(["-listallnetworkservices"], 0, listing, "")])?
    env (sb.variables) {
      verify_path(sb)?
      let host = root_host(sb)?
      lean.apply_ipv6(host, state(mode))?
      stop(host)?
      Ok()
    }?
    expect_lines(f"{name} calls", call_lines(sb)?[1..], [f"root networksetup {flag} Wi-Fi", f"root networksetup {flag} Thunderbolt Bridge"])?
  }
  Ok()
}


proc scenario_defaults_written_when_differ(lab: Lab) -> Result[Unit, Error] {
  let sb = sandbox(lab, "defaults-differ")?
  let user_spec = lean.DefaultSpec(domain: "com.example", key: "Enabled", expected: "0", kind: lean.Flag, value: "false", system: false)
  let system_spec = lean.DefaultSpec(domain: "/Library/Preferences/x.plist", key: "Active", expected: "1", kind: lean.Flag, value: "YES", system: true)
  fake_all(sb, "defaults", [
    answer(["read", "com.example", "Enabled"], 0, "0\n", ""),
    answer(["read", "/Library/Preferences/x.plist", "Active"], 0, "0\n", ""),
  ])?
  env (sb.variables) {
    verify_path(sb)?
    let host = root_host(sb)?
    expect("matching preference is left alone", !lean.ensure_default(host, user_spec)?)?
    expect("differing preference is written", lean.ensure_default(host, system_spec)?)?
    stop(host)?
    Ok()
  }?
  expect_lines("calls", call_lines(sb)?, [
    "user defaults read com.example Enabled",
    "root defaults read /Library/Preferences/x.plist Active",
    "root defaults write /Library/Preferences/x.plist Active -bool YES",
  ])
}

proc scenario_unreadable_default(lab: Lab) -> Result[Unit, Error] {
  let sb = sandbox(lab, "unreadable-default")?
  let spec = lean.DefaultSpec(domain: "com.example", key: "Enabled", expected: "0", kind: lean.Flag, value: "false", system: false)
  fake_all(sb, "defaults", [answer(["read", "com.example", "Enabled"], 1, "", "does not exist")])?
  env (sb.variables) {
    verify_path(sb)?
    let host = capture_host(sb, null)
    expect("unreadable default is unset", lean.defaults_read(host, spec)? == null)?
    expect("unset default is written", lean.ensure_default(host, spec)?)?
    Ok()
  }?
  let rows = call_lines(sb)?
  expect_str("last call", rows[rows.len() - 1], "user defaults write com.example Enabled -bool false")
}

proc scenario_mdns_restart(lab: Lab) -> Result[Unit, Error] {
  for current in ["0", "1"] {
    let restarted = current == "0"
    let sb = sandbox(lab, f"mdns-{current}")?
    fake_all(sb, "defaults", [
      answer(["read", lean.MDNS_DEFAULT.domain, lean.MDNS_DEFAULT.key], 0, current, ""),
      answer(["read", lean.CAPTIVE_DEFAULT.domain, lean.CAPTIVE_DEFAULT.key], 0, "0", ""),
    ])?
    env (sb.variables) {
      verify_path(sb)?
      let host = root_host(sb)?
      lean.apply_mdns_captive(host, state(lean.Apply))?
      stop(host)?
      Ok()
    }?
    let rows = call_lines(sb)?
    expect(f"mDNSResponder restart for {current}", "root killall mDNSResponder" in rows == restarted)?
    for row in rows { expect(f"captive preference untouched for {current}", !row.starts_with(f"root defaults write {lean.CAPTIVE_DEFAULT.domain}"))? }
  }
  Ok()
}

proc scenario_mdns_captive_revert(lab: Lab) -> Result[Unit, Error] {
  let sb = sandbox(lab, "mdns-revert")?
  let exported = keys_plist(["NoMulticastAdvertisements", "Active"])
  fake_all(sb, "defaults", [
    answer(["export", lean.MDNS_DEFAULT.domain, "-"], 0, exported, ""),
    answer(["export", lean.CAPTIVE_DEFAULT.domain, "-"], 0, exported, ""),
  ])?
  env (sb.variables) {
    verify_path(sb)?
    let host = root_host(sb)?
    lean.apply_mdns_captive(host, state(lean.Revert))?
    stop(host)?
    Ok()
  }?
  expect_lines("calls", [row for row in call_lines(sb)? if !row.starts_with("root defaults export")], [
    f"root defaults delete {lean.MDNS_DEFAULT.domain} NoMulticastAdvertisements",
    "root killall mDNSResponder",
    f"root defaults delete {lean.CAPTIVE_DEFAULT.domain} Active",
  ])
}

proc scenario_pmset_symmetry(lab: Lab) -> Result[Unit, Error] {
  let applied = [f"{lean.power_flag(row.scope)} {row.key}" for row in lean.PMSET_APPLY] |> sort()
  let reverted = [f"{lean.power_flag(row.scope)} {row.key}" for row in lean.PMSET_REVERT] |> sort()
  expect_lines("revert resets every setting apply changes", applied, reverted)?
  for mode in [lean.Apply, lean.Revert] {
    let applying = mode == lean.Apply
    let name = if applying { "apply" } else { "revert" }
    let sb = sandbox(lab, f"pmset-{name}")?
    env (sb.variables) {
      verify_path(sb)?
      let host = root_host(sb)?
      lean.apply_pmset(host, state(mode))?
      stop(host)?
      Ok()
    }?
    let table = if applying { lean.PMSET_APPLY } else { lean.PMSET_REVERT }
    let wanted = [f"root pmset {lean.power_flag(row.scope)} {row.key} {row.value}" for row in table] + (if applying { ["root rm -f /private/var/vm/sleepimage"] } else { [] })
    expect_lines(f"{name} calls", call_lines(sb)?, wanted)?
  }
  Ok()
}

proc scenario_user_preferences_restored(lab: Lab) -> Result[Unit, Error] {
  let sb = sandbox(lab, "user-preferences")?
  fake_all(sb, "defaults", [
    answer(["export", "com.apple.commerce", "-"], 0, keys_plist(["AutoUpdate"]), ""),
    answer(["export", "*", "-"], 0, EMPTY_PLIST, ""),
  ])?
  env (sb.variables) {
    verify_path(sb)?
    lean.apply_user_defaults(capture_host(sb, null), state(lean.Revert))?
    Ok()
  }?
  let rows = call_lines(sb)?
  expect("commands ran", !rows.is_empty())?
  expect_lines("nothing ran as root", [row for row in rows if row.starts_with("root")], [])?
  expect("the present key is deleted in the user domain", "user defaults delete com.apple.commerce AutoUpdate" in rows)?
  expect_int("only that key is deleted", [row for row in rows if row.starts_with("user defaults delete")].len(), 1)
}

proc scenario_local_commands(lab: Lab) -> Result[Unit, Error] {
  let host = lean.terminal_host()
  let done = lean.probe(host, ["sh", "-c", "printf out; printf err >&2; exit 3"])?
  expect_int("status", done.returncode, 3)?
  expect_str("stdout", done.stdout, "out")?
  expect_str("stderr", done.stderr, "err")?
  let missing = lean.probe(host, ["/nonexistent/f5-tool"])?
  expect_int("missing status", missing.returncode, 127)?
  expect_str("missing stdout", missing.stdout, "")?
  must_fail_done("failing command", lean.command(host, ["sh", "-c", "exit 4"]), 4, "")?
  let killed = lean.probe(host, ["sh", "-c", "kill -9 $$"])?
  expect_int("signal status", killed.returncode, -9)
}

proc unique_sorted(rows: List[Str]) -> List[Str] {
  rows.to_set().to_list() |> sort()
}

proc scenario_worker_protocol(lab: Lab) -> Result[Unit, Error] {
  let sb = sandbox(lab, "worker-protocol")?
  let host = env (sb.variables) {
    verify_path(sb)?
    let host = root_host(sb)?
    let done = lean.elevated_probe(host, ["sh", "-c", "printf out; printf err >&2; exit 3"])?
    expect_int("status", done.returncode, 3)?
    expect_str("stdout", done.stdout, "out")?
    expect_str("stderr", done.stderr, "err")?
    must_fail_done("check failure", lean.elevated(host, ["sh", "-c", "exit 4"]), 4, "")?
    let missing = lean.elevated_probe(host, ["/nonexistent/f5-tool"])?
    expect_int("missing status", missing.returncode, 127)?
    expect_str("missing stdout", missing.stdout, "")?
    expect("missing stderr names the tool", "/nonexistent/f5-tool" in missing.stderr)?
    match lean.elevated(host, ["/nonexistent/f5-tool"]) {
      Ok(_) => fail("a missing executable did not fail")?
      Err(failure) => expect("missing executable is typed", failure is lean.LeanError.MissingExecutable)?
    }
    expect_str("ok", lean.elevated(host, ["sh", "-c", "printf ok"])?.stdout, "ok")?
    let consumed = lean.elevated(host, ["sh", "-c", "cat; printf done"])?
    expect_str("children never read the request pipe", consumed.stdout, "done")?
    let large = lean.elevated(host, ["sh", "-c", "i=0; while [ $i -lt 20000 ]; do printf 'line %s\\n' $i; i=$((i+1)); done"])?
    expect_int("a large answer arrives whole", large.stdout.lines().len(), 20000)?
    stop(host)?
    host
  }?
  expect_lines("worker events", events(sb)?, ["start", "stop 0"])?
  let after = lean.Host(worker: null, out: host.out, err: host.err)
  match lean.elevated(after, ["true"]) {
    Ok(_) => fail("a stopped worker ran a command")
    Err(failure) => expect("a stopped worker is not running", failure is lean.LeanError.WorkerNotRunning)
  }
}

proc scenario_worker_exit_status(lab: Lab) -> Result[Unit, Error] {
  let sb = sandbox(lab, "worker-exit")?
  env (sb.variables) {
    verify_path(sb)?
  }?
  let outcome = env (sb.variables.set("FAKE_SUDO_FAIL", "1")) {
    let host = root_host(sb)?
    stop(host)
  }?
  match outcome {
    Ok(_) => fail("a failing worker exit was not reported")
    Err(failure) => expect_str("worker exit", lean.describe(failure), "sudo worker exited with status 1")
  }
}

proc scenario_worker_death(lab: Lab) -> Result[Unit, Error] {
  let sb = sandbox(lab, "worker-death")?
  fp"{sb.bin}/sudo".write("#!/bin/sh\nexit 1\n", 0o755)?
  let outcome = env (sb.variables) {
    let host = root_host(sb)?
    let answered = lean.elevated(host, ["true"])
    let stopped = stop(host)
    match answered {
      Ok(_) => fail("a dead worker answered")?
      Err(failure) => expect_str("dead worker", lean.describe(failure), "sudo worker exited before returning a command result")?
    }
    stopped
  }?
  match outcome {
    Ok(_) => fail("a dead worker's exit status was not reported")
    Err(failure) => expect_str("dead worker status", lean.describe(failure), "sudo worker exited with status 1")
  }
}

const JOURNEY_SECTIONS = [
  lean.DisableSection(title: "User", domain: lean.Gui, labels: ["com.apple.user.target"]),
  lean.DisableSection(title: "System", domain: lean.Daemon, labels: ["com.apple.system.target"]),
]

proc journey_plan(sb: Sandbox) -> Result[lean.Plan, Error] {
  let agents = fixture_labels(sb, "agents", ["com.apple.user.target", "com.apple.kept"])?
  let daemons = fixture_labels(sb, "daemons", ["com.apple.system.target"])?
  let kept = lean.PreserveCheck(label: "com.apple.kept", desc: "Kept", domain: lean.Daemon, optional: false)
  Ok(lean.Plan(sections: JOURNEY_SECTIONS, preserve: [lean.PreserveSection(title: "Preserved", checks: [kept])], launchd_dirs: [agents, daemons], cache_dir: sb.cache.display(), log: ["log"]))
}

proc journey_fakes(sb: Sandbox) -> Result[Unit, Error] {
  fake_all(sb, "sw_vers", [answer(["-productVersion"], 0, "27.1\n", ""), answer(["-buildVersion"], 0, "27A1\n", "")])?
  fake_all(sb, "networksetup", [answer(["-listallnetworkservices"], 0, "header\nWi-Fi\n", "")])?
  fake_all(sb, "defaults", [answer(["export", "*", "-"], 0, EMPTY_PLIST, "")])
}

proc scenario_preview_journeys(lab: Lab) -> Result[Unit, Error] {
  for flag in ["--audit", "--dry-run"] {
    let banner = if flag == "--audit" { "AUDIT (Golden Gate 27.1" } else { "DRY RUN (Golden Gate 27.1" }
    let sb = sandbox(lab, f"journey{flag}")?
    journey_fakes(sb)?
    let plan = journey_plan(sb)?
    let status = env (sb.variables) {
      verify_path(sb)?
      lean.main_with(capture_host(sb, null), plan, [flag])?
    }?
    expect_int(f"{flag} status", status, 0)?
    expect_str(f"{flag} stderr", error_text(sb)?, "")?
    expect_lines(f"{flag} workers", events(sb)?, [])?
    expect_lines(f"{flag} calls", unique_sorted(call_lines(sb)?), ["user networksetup -listallnetworkservices", "user sw_vers -buildVersion", "user sw_vers -productVersion"])?
    expect(f"{flag} banner", banner in output_lines(sb)?[0])?
  }
  Ok()
}

proc scenario_apply_journey(lab: Lab) -> Result[Unit, Error] {
  let sb = sandbox(lab, "journey-apply")?
  journey_fakes(sb)?
  let plan = journey_plan(sb)?
  let status = env (sb.variables) {
    verify_path(sb)?
    lean.main_with(capture_host(sb, null), plan, [])?
  }?
  expect_int("status", status, 0)?
  expect_str("stderr", error_text(sb)?, "")?
  expect_lines("worker events", events(sb)?, ["start", "stop 0"])?
  let rows = call_lines(sb)?
  let uid = unix.id()?.uid
  for wanted in [
    f"user launchctl print-disabled gui/{uid}",
    "root launchctl print-disabled system",
    f"user launchctl disable gui/{uid}/com.apple.user.target",
    "root launchctl disable system/com.apple.system.target",
    "root mdutil -a -i off",
    "root tmutil disable",
    "root networksetup -setv6off Wi-Fi",
    "root launchctl enable system/com.apple.kept",
  ] { expect(f"apply ran: {wanted}", wanted in rows)? }
  let printed = output_lines(sb)?
  expect("preserved services verified", "All preserved services verified OK." in printed)?
  expect_str("banner", printed[0], "macOS Lean — Golden Gate 27.1")?
  expect_str("uid line", printed[1], f"User UID: {uid}")
}

proc scenario_revert_journey(lab: Lab) -> Result[Unit, Error] {
  let sb = sandbox(lab, "journey-revert")?
  journey_fakes(sb)?
  let plan = journey_plan(sb)?
  let status = env (sb.variables) {
    verify_path(sb)?
    lean.main_with(capture_host(sb, null), plan, ["--revert"])?
  }?
  expect_int("status", status, 0)?
  expect_str("stderr", error_text(sb)?, "")?
  expect_lines("worker events", events(sb)?, ["start", "stop 0"])?
  let rows = call_lines(sb)?
  let uid = unix.id()?.uid
  for wanted in [
    f"user launchctl enable gui/{uid}/com.apple.user.target",
    "root launchctl enable system/com.apple.system.target",
    "root mdutil -a -i on",
    "root tmutil enable",
  ] { expect(f"revert ran: {wanted}", wanted in rows)? }
  expect("preserved services are not re-enabled by revert", "root launchctl enable system/com.apple.kept" not in rows)?
  expect("two services re-enabled", "Re-enabled 2 service(s). Reboot required." in output_lines(sb)?)
}

proc scenario_worker_stop_failure(lab: Lab) -> Result[Unit, Error] {
  let sb = sandbox(lab, "journey-stop-failure")?
  journey_fakes(sb)?
  let plan = journey_plan(sb)?
  let status = env (sb.variables.set("FAKE_SUDO_FAIL", "1")) {
    lean.main_with(capture_host(sb, null), plan, [])?
  }?
  expect_int("status", status, 1)?
  expect("stderr reports the worker", "Error stopping sudo worker: sudo worker exited with status 1" in error_text(sb)?)
}

proc scenario_host_error_status(lab: Lab) -> Result[Unit, Error] {
  let sb = sandbox(lab, "journey-host-error")?
  journey_fakes(sb)?
  let base = journey_plan(sb)?
  let plan = lean.Plan(sections: base.sections, preserve: base.preserve, launchd_dirs: base.launchd_dirs, cache_dir: base.cache_dir, log: ["lean-missing-log-f5"])
  let status = env (sb.variables) {
    verify_path(sb)?
    lean.main_with(capture_host(sb, null), plan, [])?
  }?
  expect_int("status", status, 1)?
  expect_str("stderr", error_text(sb)?, "Error: [Errno 2] No such file or directory: 'lean-missing-log-f5'\n")?
  expect_lines("worker events", events(sb)?, ["start", "stop 0"])?
  for line in output_lines(sb)? { expect("no reboot advice after a host error", line != "Reboot to finalize.")? }
  Ok()
}


proc parsed_text(parsed: lean.Parsed) -> Str {
  match parsed {
    lean.Chosen(mode) => match mode {
      lean.Apply => "apply"
      lean.DryRun => "dry-run"
      lean.Audit => "audit"
      lean.Revert => "revert"
    }
    lean.Help => "help"
    lean.Refused(message) => f"refused: {message}"
  }
}

proc scenario_argument_parsing(lab: Lab) -> Result[Unit, Error] {
  let table = [
    {argv: [], want: "apply"},
    {argv: ["--dry-run"], want: "dry-run"},
    {argv: ["--dry"], want: "dry-run"},
    {argv: ["--d"], want: "dry-run"},
    {argv: ["--aud"], want: "audit"},
    {argv: ["--a"], want: "audit"},
    {argv: ["--rev"], want: "revert"},
    {argv: ["--r"], want: "revert"},
    {argv: ["--dry-run", "--dry-run"], want: "dry-run"},
    {argv: ["-h"], want: "help"},
    {argv: ["--help"], want: "help"},
    {argv: ["--he"], want: "help"},
    {argv: ["-hx"], want: "help"},
    {argv: ["-hh"], want: "help"},
    {argv: ["-h", "--bogus"], want: "help"},
    {argv: ["--bogus", "-h"], want: "help"},
    {argv: ["--audit", "-h"], want: "help"},
    {argv: ["--dry-run", "--audit"], want: "refused: argument --audit: not allowed with argument --dry-run"},
    {argv: ["--audit", "--revert"], want: "refused: argument --revert: not allowed with argument --audit"},
    {argv: ["--revert", "--audit", "--dry-run"], want: "refused: argument --audit: not allowed with argument --revert"},
    {argv: ["--rever", "--dry-run"], want: "refused: argument --dry-run: not allowed with argument --revert"},
    {argv: ["--dry-run", "--audit", "--bogus"], want: "refused: argument --audit: not allowed with argument --dry-run"},
    {argv: ["--bogus"], want: "refused: unrecognized arguments: --bogus"},
    {argv: ["x"], want: "refused: unrecognized arguments: x"},
    {argv: ["-x"], want: "refused: unrecognized arguments: -x"},
    {argv: ["-xh"], want: "refused: unrecognized arguments: -xh"},
    {argv: ["-"], want: "refused: unrecognized arguments: -"},
    {argv: ["-1"], want: "refused: unrecognized arguments: -1"},
    {argv: ["--dry run"], want: "refused: unrecognized arguments: --dry run"},
    {argv: ["--dry-run", "x", "y"], want: "refused: unrecognized arguments: x y"},
    {argv: ["--", "--dry-run"], want: "refused: unrecognized arguments: -- --dry-run"},
    {argv: ["--dry-run", "--", "--audit"], want: "refused: unrecognized arguments: -- --audit"},
    {argv: ["--dry-run", "--"], want: "refused: unrecognized arguments: --"},
    {argv: ["--dry-run=1"], want: "refused: argument --dry-run: ignored explicit argument '1'"},
    {argv: ["--dr=1"], want: "refused: argument --dry-run: ignored explicit argument '1'"},
    {argv: ["--audit="], want: "refused: argument --audit: ignored explicit argument ''"},
    {argv: ["--dry-run=1", "--audit"], want: "refused: argument --dry-run: ignored explicit argument '1'"},
    {argv: ["--audit", "--dry-run=1"], want: "refused: argument --dry-run: ignored explicit argument '1'"},
    {argv: ["--revert=x", "-h"], want: "refused: argument --revert: ignored explicit argument 'x'"},
    {argv: ["--help=1"], want: "refused: argument -h/--help: ignored explicit argument '1'"},
    {argv: ["--he=1"], want: "refused: argument -h/--help: ignored explicit argument '1'"},
    {argv: ["-h=1"], want: "refused: argument -h/--help: ignored explicit argument '1'"},
    {argv: ["-h="], want: "refused: argument -h/--help: ignored explicit argument ''"},
    {argv: ["--="], want: "refused: ambiguous option: --= could match --help, --dry-run, --audit, --revert"},
    {argv: ["--=x"], want: "refused: ambiguous option: --=x could match --help, --dry-run, --audit, --revert"},
    {argv: ["--dry-run", "--bogus=1", "--revert"], want: "refused: argument --revert: not allowed with argument --dry-run"},
  ]
  for entry in table {
    expect_str(f"parse {entry.argv.join(" ")}", parsed_text(lean.parse_args(entry.argv)), entry.want)?
  }
  Ok()
}

proc scenario_command_line_output(lab: Lab) -> Result[Unit, Error] {
  let sb = sandbox(lab, "command-line")?
  let plan = whole_plan(sb)
  let host = capture_host(sb, null)
  expect_int("help status", lean.main_with(host, plan, ["-h"])?, 0)?
  let help = output_lines(sb)?
  expect_str("usage", help[0], "usage: macos lean [-h] [--dry-run | --audit | --revert]")?
  expect_str("help last line", help[help.len() - 1], "Always run --audit first after an OS upgrade, then --dry-run, then apply.")?
  expect_int("help is not an error", error_text(sb)?.byte_len(), 0)?
  expect_int("usage error status", lean.main_with(host, plan, ["--dry-run", "--audit"])?, 2)?
  expect_str("usage error text", error_text(sb)?, "usage: macos lean [-h] [--dry-run | --audit | --revert]\nmacos lean: error: argument --audit: not allowed with argument --dry-run\n")
}

const BINARY_LABEL_PLIST = [98, 112, 108, 105, 115, 116, 48, 48, 209, 1, 2, 85, 76, 97, 98, 101, 108, 95, 16, 18, 99, 111, 109, 46, 101, 120, 97, 109, 112, 108, 101, 46, 98, 105, 110, 97, 114, 121, 8, 11, 17, 0, 0, 0, 0, 0, 0, 1, 1, 0, 0, 0, 0, 0, 0, 0, 3, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 38]

proc scenario_label_index(lab: Lab) -> Result[Unit, Error] {
  let sb = sandbox(lab, "label-index")?
  let agents = fp"{sb.fixtures}/agents"
  let daemons = fp"{sb.fixtures}/daemons"
  agents.mkdir(parents: true)?
  daemons.mkdir(parents: true)?
  fp"{agents}/xml.plist".write(label_plist("com.example.xml"))?
  fp"{agents}/binary.plist".write(bytes.from_ints(BINARY_LABEL_PLIST)?)?
  fp"{agents}/garbage.plist".write("this is not a property list\n")?
  fp"{agents}/empty.plist".write("")?
  fp"{agents}/nolabel.plist".write(keys_plist(["Other"]))?
  fp"{agents}/integer.plist".write("<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<plist version=\"1.0\"><dict><key>Label</key><integer>5</integer></dict></plist>\n")?
  fp"{agents}/blank.plist".write(label_plist(""))?
  fp"{agents}/folder.plist".mkdir()?
  fp"{agents}/.hidden.plist".write(label_plist("com.example.hidden"))?
  fp"{agents}/notes.txt".write(label_plist("com.example.ignored"))?
  fp"{daemons}/daemon.plist".write(label_plist("com.example.daemon"))?
  expect("fixture is a binary plist", fp"{agents}/binary.plist".read_bytes()?.starts_with(b"bplist00"))?
  let extractor = "#!/bin/sh\n[ \"$1 $2 $3\" = \"-extract Label raw\" ] || exit 64\nlabel=$(sed -n 's|.*<key>Label</key><integer>\\([0-9]*\\)</integer>.*|\\1|p' \"$4\" 2>/dev/null)\n[ -n \"$label\" ] || exit 1\nprintf '%s\\n' \"$label\"\n"
  fp"{sb.bin}/plutil".write(extractor, 493)?
  let host = capture_host(sb, null)
  let dirs = [agents.display(), fp"{sb.fixtures}/missing".display(), daemons.display()]
  let found = env (sb.variables) {
    lean.build_label_index(host, "TEST1", dirs, sb.cache.display())?
  }?
  expect_lines("labels", found.to_list() |> sort(), ["5", "com.example.binary", "com.example.daemon", "com.example.hidden", "com.example.xml"])?
  let cache = fp"{sb.cache}/macos-lean-index-TEST1.txt"
  expect_str("cache is sorted, one label per line", cache.read_text()?, "5\ncom.example.binary\ncom.example.daemon\ncom.example.hidden\ncom.example.xml\n")?
  fp"{agents}/xml.plist".write(label_plist("com.example.changed"))?
  let cached = env (sb.variables) {
    lean.build_label_index(host, "TEST1", dirs, sb.cache.display())?
  }?
  expect("a cached index is reused", cached == found)?
  fp"{sb.bin}/plutil".remove()?
  let bare = env (sb.variables.set("PATH", sb.bin.display())) {
    lean.build_label_index(host, "TEST3", dirs, sb.cache.display())?
  }?
  expect_lines("without plutil an integer label is not indexed", bare.to_list() |> sort(), ["com.example.binary", "com.example.changed", "com.example.daemon", "com.example.hidden"])?
  let empty = env (sb.variables) {
    lean.build_label_index(host, "TEST2", [fp"{sb.fixtures}/missing".display()], sb.cache.display())?
  }?
  expect("no labels, no cache file", empty.is_empty() and !fp"{sb.cache}/macos-lean-index-TEST2.txt".exists()?)
}

proc run_scenario(lab: Lab, name: Str) -> Result[Unit, Error] {
  match name {
    "managed_preferences" => scenario_managed_preferences(lab)
    "mutations_abort" => scenario_mutations_abort(lab)
    "missing_executable" => scenario_missing_executable(lab)
    "failed_mutations_not_applied" => scenario_failed_mutations_not_applied(lab)
    "failed_discovery" => scenario_failed_discovery(lab)
    "delete_absent_key" => scenario_delete_absent_key(lab)
    "delete_failure" => scenario_delete_failure(lab)
    "probes_return_status" => scenario_probes_return_status(lab)
    "performance_attempts_all" => scenario_performance_attempts_all(lab)
    "cli_failure_stops_worker" => scenario_cli_failure_stops_worker(lab)
    "verification_failure" => scenario_verification_failure(lab)
    "apply_user_services" => scenario_apply_user_services(lab)
    "no_process_kills_nothing" => scenario_no_process_kills_nothing(lab)
    "revert_enables_stale" => scenario_revert_enables_stale(lab)
    "preview_modes" => scenario_preview_modes(lab)
    "system_batch" => scenario_system_batch(lab)
    "unexpected_kill_failure" => scenario_unexpected_kill_failure(lab)
    "preserved_services" => scenario_preserved_services(lab)
    "audit_preserve_checks" => scenario_audit_preserve_checks(lab)
    "disabled_lists" => scenario_disabled_lists(lab)
    "audit_findings" => scenario_audit_findings(lab)
    "ipv6_services" => scenario_ipv6_services(lab)
    "defaults_written_when_differ" => scenario_defaults_written_when_differ(lab)
    "unreadable_default" => scenario_unreadable_default(lab)
    "mdns_restart" => scenario_mdns_restart(lab)
    "mdns_captive_revert" => scenario_mdns_captive_revert(lab)
    "pmset_symmetry" => scenario_pmset_symmetry(lab)
    "user_preferences_restored" => scenario_user_preferences_restored(lab)
    "local_commands" => scenario_local_commands(lab)
    "worker_protocol" => scenario_worker_protocol(lab)
    "worker_exit_status" => scenario_worker_exit_status(lab)
    "worker_death" => scenario_worker_death(lab)
    "preview_journeys" => scenario_preview_journeys(lab)
    "apply_journey" => scenario_apply_journey(lab)
    "revert_journey" => scenario_revert_journey(lab)
    "worker_stop_failure" => scenario_worker_stop_failure(lab)
    "host_error_status" => scenario_host_error_status(lab)
    "argument_parsing" => scenario_argument_parsing(lab)
    "command_line_output" => scenario_command_line_output(lab)
    "label_index" => scenario_label_index(lab)
    else => fail(f"unknown scenario {name}")
  }
}

const SCENARIOS = ["managed_preferences", "mutations_abort", "missing_executable", "failed_mutations_not_applied", "failed_discovery", "delete_absent_key", "delete_failure", "probes_return_status", "performance_attempts_all", "cli_failure_stops_worker", "verification_failure", "apply_user_services", "no_process_kills_nothing", "revert_enables_stale", "preview_modes", "system_batch", "unexpected_kill_failure", "preserved_services", "audit_preserve_checks", "disabled_lists", "audit_findings", "ipv6_services", "defaults_written_when_differ", "unreadable_default", "mdns_restart", "mdns_captive_revert", "pmset_symmetry", "user_preferences_restored", "local_commands", "worker_protocol", "worker_exit_status", "worker_death", "preview_journeys", "apply_journey", "revert_journey", "worker_stop_failure", "host_error_status", "argument_parsing", "command_line_output", "label_index"]

proc main_run(root: Path, scratch: Path, only: List[Str]) -> Result[Int, Error] {
  let lab = Lab(root: root, scratch: scratch)
  var failures = 0
  for name in SCENARIOS {
    continue when !only.is_empty() and name not in only
    let outcome = run_scenario(lab, name)
    match outcome {
      Ok(_) => print f"ok: {name}"
      Err(failure) => {
        failures += 1
        eprint f"FAIL: {name}: {lean.describe(failure)} {failure.message}"
      }
    }
  }
  if failures == 0 { print f"all {SCENARIOS.len()} scenarios passed" }
  Ok(if failures == 0 { 0 } else { 1 })
}

match main_run(Path(args[0]), Path(args[1]), args[2..]) {
  Ok(code) => exit code
  Err(failure) => {
    eprint f"FAIL: {failure.message}"
    exit 1
  }
}
