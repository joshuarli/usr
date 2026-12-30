##! The reference hooks pass the replay check, and the check rejects broken hooks.
##! Run on macOS arm64: sh bootstrap/xsh-run aarch64-apple-darwin bootstrap/xsh-runtime.lock tools/hook-fastpath/test_replay.xsh
##! Run on Linux x86_64: sh bootstrap/xsh-run x86_64-unknown-linux-musl bootstrap/xsh-runtime.lock tools/hook-fastpath/test_replay.xsh

use replay_common as rc
use replay_cases as rcases
use replay_core as core

error TestError = Failed(message: Str)

proc fail(message: Str) -> Error {
  TestError.Failed(message)
}

proc failure_names(report: core.CheckReport) -> List[Str] {
  var out: List[Str] = []
  for failure in report.failures {
    out = out.push(failure.case)
  }
  out
}

proc summary_of(row: core.ArmRow) -> core.ArmSummary {
  core.ArmSummary(arm: row.arm, kind: row.kind, samples: row.samples ?? 0,
                  wall_ms_p50: row.wall_ms_p50 ?? 0.0, wall_ms_p95: row.wall_ms_p95 ?? 0.0,
                  wall_ms_p99: row.wall_ms_p99 ?? 0.0, cpu_ms_p50: row.cpu_ms_p50 ?? 0.0,
                  input_bytes: row.input_bytes ?? 0, hub_requests_per_call: row.hub_requests_per_call)
}

proc reference_hooks_conform() -> Result[Unit, Error] {
  let work = rc.work_path()
  if !work.exists()? {
    work.mkdir(parents: true)?
  }
  let scratch = fs.tempdir_in(work)?
  defer { let _ = scratch.close() }
  let root = scratch.host_path()?
  let exe = rc.xsh_exe()?
  let script = rc.root_path() / "tools/hook-fastpath/replay.xsh"
  let stdout = root / "stdout"
  let stderr = root / "stderr"
  let cmd = process.command_argv(exe.display(), [exe.display(), script.display(), "check", "--reference"],
                                 stdin: p"/dev/null", stdout: stdout, stderr: stderr, timeout: 300s)
  let status = process.run(cmd)?
  let code = status.exit_code() ?? 1
  if code != 0 {
    let detail = match stderr.read_text() {
      Ok(text) => text
      Err(_) => ""
    }
    return Err(fail(f"replay.xsh check --reference exited {code}: {detail}"))
  }
  Ok()
}

proc wrong_decision_fails_allow_cases() -> Result[Unit, Error] {
  let block = "{\"decision\": \"block\", \"reason\": \"" + rc.GUARD_REASON + "\"}"
  let mutation = rcases.Mutation(component: "guard", mode: "replace", text: "printf '%s' '" + block + "'")
  let report = core.run_check(mutate: mutation)?
  var allowed: List[Str] = []
  for item in rcases.cases() {
    if item.component == "guard" and item.output.kind == "silent" {
      allowed = allowed.push(item.name)
    }
  }
  if allowed.len() <= 10 {
    return Err(fail(f"expected more than 10 guard allow cases, found {allowed.len()}"))
  }
  let wanted = allowed |> sort()
  let found = failure_names(report) |> sort()
  if found != wanted {
    return Err(fail(f"failed cases {json.encode(found)?} != allow cases {json.encode(wanted)?}"))
  }
  Ok()
}

proc missing_notice_claim_fails() -> Result[Unit, Error] {
  let mutation = rcases.Mutation(component: "disk", mode: "append",
    text: "; status=$?; rm -f \"$XDG_STATE_HOME\"/usr-disk-pressure/*/notice.json; exit $status")
  let report = core.run_check(mutate: mutation)?
  let failed = failure_names(report)
  for name in ["disk/low-first", "disk/low-claimed", "disk/low-claim-expired"] {
    if !(name in failed) {
      return Err(fail(f"{name} did not fail without its notice claim"))
    }
  }
  if "disk/healthy" in failed {
    return Err(fail("disk/healthy failed without its notice claim"))
  }
  Ok()
}

proc noop_in_place_of_work_fails_check_and_bench() -> Result[Unit, Error] {
  let mutation = rcases.Mutation(component: "standards", mode: "replace", text: "true")
  let report = core.run_check(mutate: mutation)?
  let failed = failure_names(report)
  for name in ["standards/first-match", "standards/apply-patch", "standards/other-agent"] {
    if !(name in failed) {
      return Err(fail(f"{name} did not fail with a no-op standards hook"))
    }
  }
  match core.run_bench(1, 1, 1, mutate: mutation, only: ["standards/first-match"]) {
    Err(_) => Ok()
    Ok(_) => Err(fail("bench accepted a no-op standards hook"))
  }
}

proc intentional_delay_is_a_regression() -> Result[Unit, Error] {
  let baseline = core.run_bench(1, 5, 1, only: ["guard/ordinary"])?
  let delayed = core.run_bench(1, 5, 1,
    mutate: rcases.Mutation(component: "guard", mode: "prefix", text: "sleep 0.25; "),
    only: ["guard/ordinary"])?
  if baseline.arms.is_empty() or delayed.arms.is_empty() {
    return Err(fail("guard/ordinary bench arm is missing"))
  }
  let baseline_summary = summary_of(baseline.arms[0])
  let delayed_summary = summary_of(delayed.arms[0])
  if core.regressions(baseline_summary, delayed_summary).is_empty() {
    return Err(fail("an intentional 250 ms delay was not a regression"))
  }
  if !core.regressions(baseline_summary, baseline_summary).is_empty() {
    return Err(fail("an arm regressed against itself"))
  }
  Ok()
}

proc shell_rule_fires_and_stays_silent_natively() -> Result[Unit, Error] {
  let report = core.run_check(components: ["shellrule"])?
  if !report.failures.is_empty() {
    return Err(fail(f"shellrule slice failed: {json.encode(report.failures)?}"))
  }
  Ok()
}

proc resource_hook_is_silent_without_a_collector() -> Result[Unit, Error] {
  let report = core.run_check(components: ["resource"])?
  if !report.failures.is_empty() {
    return Err(fail(f"resource slice failed: {json.encode(report.failures)?}"))
  }
  Ok()
}

proc noop_in_place_of_shell_rule_fails_only_denials() -> Result[Unit, Error] {
  let mutation = rcases.Mutation(component: "shellrule", mode: "replace", text: "true")
  let report = core.run_check(mutate: mutation, components: ["shellrule"])?
  var denied: List[Str] = []
  for item in rcases.cases() {
    if item.component == "shellrule" and item.output.kind != "silent" {
      denied = denied.push(item.name + " [native]")
    }
  }
  if denied.len() <= 10 {
    return Err(fail(f"expected more than 10 shellrule denials, found {denied.len()}"))
  }
  var expected: List[Str] = denied
  expected = expected.push("shellrule/grep [corrupt-binary]")
  let wanted = expected |> sort()
  let found = failure_names(report) |> sort()
  if found != wanted {
    return Err(fail(f"failed cases {json.encode(found)?} != denials plus corrupt {json.encode(wanted)?}"))
  }
  Ok()
}

proc prepared_cache_outside_scratch_home() -> Result[Unit, Error] {
  let home = "/tmp/scratch-home"
  let env_map = rc.minimal_env(home)
  let cache = env_map["XSH_PREPARED_CACHE"]
  if cache == home or cache.starts_with(home + "/") {
    return Err(fail(f"XSH_PREPARED_CACHE {cache} is inside the scratch home {home}"))
  }
  Ok()
}

proc disk_candidate_must_run_and_do_the_work() -> Result[Unit, Error] {
  let work = rc.work_path()
  if !work.exists()? { work.mkdir(parents: true)? }
  let scratch = fs.tempdir_in(work)?
  defer { let _ = scratch.close() }
  let root = scratch.host_path()?
  let hub = rc.start_mail_hub(root)?
  defer { rc.stop_mail_hub(hub) }
  for item in rcases.cases() {
    if item.name == "disk/low-first" {
      let reference = Path(rc.disk_reference())
      let _ = rcases.run_case(item, root / "good", hub, null, "candidate", null, reference)?
      let noop = try { rcases.run_case(item, root / "noop", hub, null, "candidate", null, p"/bin/true")? }
      if noop is Ok(_) { return Err(fail("a silent candidate passed the low-disk case")) }
      let bypass = rcases.Mutation(component: "disk", mode: "replace", text: shlex.quote(reference.display()) + " hook")
      let _ = rcases.run_case(item, root / "bypass-control", hub, bypass, "reference", null)?
      let bypassed = try { rcases.run_case(item, root / "bypass", hub, bypass, "candidate", null, reference)? }
      if bypassed is Ok(_) { return Err(fail("candidate dispatch bypass passed")) }
      return Ok()
    }
  }
  Err(fail("disk/low-first case missing"))
}

proc cargo_probe(script: Path, path_value: Str, root: Path) -> Result[Bool, Error] {
  let exe = rc.xsh_exe()?
  let out = root / "probe.out"
  let err = root / "probe.err"
  let module_dir = rc.root_path() / "tools/hook-fastpath"
  let env_map: Map[Bytes] = {PATH: bytes.from_text(path_value), XSH_MODULE_PATH: bytes.from_text(module_dir.display())}
  let cmd = process.command_argv(exe.display(), [exe.display(), script.display()], env: env_map,
                                 stdin: p"/dev/null", stdout: out, stderr: err, timeout: 60s)
  let status = process.run(cmd)?
  let code = status.exit_code() ?? 1
  if code != 0 {
    let detail = match err.read_text() {
      Ok(text) => text
      Err(_) => ""
    }
    return Err(fail(f"cargo probe exited {code}: {detail}"))
  }
  let text = match out.read_text() {
    Ok(value) => value.trim()
    Err(_) => ""
  }
  if text == "true" { return Ok(true) }
  if text == "false" { return Ok(false) }
  Err(fail("cargo probe printed: " + text))
}

proc cargo_without_toolchain_is_unusable() -> Result[Unit, Error] {
  let work = rc.work_path()
  if !work.exists()? {
    work.mkdir(parents: true)?
  }
  let scratch = fs.tempdir_in(work)?
  defer { let _ = scratch.close() }
  let root = scratch.host_path()?
  let probe = root / "probe.xsh"
  probe.write("use replay_common as rc\nif rc.cargo_usable() { print \"true\" } else { print \"false\" }\n")?
  let bin_dir = root / "bin"
  bin_dir.mkdir()?
  let cargo = bin_dir / "cargo"
  cargo.write("#!/bin/sh\nexit 1\n", mode: 0o755)?
  if cargo_probe(probe, bin_dir.display(), root)? {
    return Err(fail("cargo_usable accepted a cargo that exits 1"))
  }
  cargo.remove()?
  if cargo_probe(probe, bin_dir.display(), root)? {
    return Err(fail("cargo_usable accepted a PATH without cargo"))
  }
  Ok()
}

proc codex_trust_matches_hook_definitions() -> Result[Unit, Error] {
  let drift = rc.codex_trust_drift()?
  if !drift.is_empty() {
    return Err(fail("Codex hook trust drift: " + drift.join(separator: "; ")))
  }
  let hashes = rc.codex_trust_hashes()?
  let found = match hashes.get("stop:0:0") {
    Ok(value) => value
    Err(_) => ""
  }
  if found != "0613278df4aa81125aaf81f2052ee9451e8df1b824ab5478c8012ce2ea744c9f" {
    return Err(fail("unexpected stop:0:0 Codex trust hash: " + found))
  }
  Ok()
}

proc unaccounted_hook_command_fails_inventory() -> Result[Unit, Error] {
  match rc.classify("python3 new-hook.py", "PostToolUse") {
    Ok(_) => { return Err(fail("unaccounted command was classified")) }
    Err(_) => {}
  }
  match rc.classify("worktree-create", "PostToolUse") {
    Ok(_) => { return Err(fail("worktree-create on PostToolUse was classified")) }
    Err(_) => {}
  }
  Ok()
}

proc claude_resume_hook_is_in_session_inventory() -> Result[Unit, Error] {
  let command = "\"$HOME/.local/bin/claude-osc7577\""
  match rc.classify(command, "SessionStart") {
    Ok(component) => {
      if component != "session" { return Err(fail("resume hook SessionStart was not session")) }
    }
    Err(error) => { return Err(fail("resume hook SessionStart failed classification: " + error.message)) }
  }
  match rc.classify(command, "SessionEnd") {
    Ok(component) => {
      if component != "session" { return Err(fail("resume hook SessionEnd was not session")) }
    }
    Err(error) => { return Err(fail("resume hook SessionEnd failed classification: " + error.message)) }
  }
  match rc.classify(command, "PostToolUse") {
    Ok(_) => { return Err(fail("resume hook PostToolUse was classified")) }
    Err(_) => {}
  }
  let registrations = rc.subprocess_hooks("claude")?
  var found: List[Str] = []
  for registration in registrations {
    if registration.command == command {
      found = found.push(registration.harness + ":" + registration.event)
    }
  }
  if found != ["claude:SessionStart", "claude:SessionEnd"] {
    return Err(fail("resume hook inventory: " + json.encode(found)?))
  }
  Ok()
}

let _ = rc.catch_interrupt()
var failures: List[Str] = []
var skipped: Int = 0
var ran: Int = 0

proc record(name: Str, outcome: Result[Unit, Error]) -> Unit {
  ran += 1
  match outcome {
    Ok(_) => print f"ok   {name}"
    Err(error) => {
      failures = failures.push(f"{name}: {error.message}")
      eprint f"FAIL {name}: {error.message}"
    }
  }
}

record("reference hooks conform", reference_hooks_conform())
record("wrong decision fails allow cases", wrong_decision_fails_allow_cases())
record("missing notice claim fails", missing_notice_claim_fails())
record("noop in place of work fails check and bench", noop_in_place_of_work_fails_check_and_bench())
record("intentional delay is a regression", intentional_delay_is_a_regression())
if rc.cargo_usable() {
  record("shell rule fires and stays silent natively", shell_rule_fires_and_stays_silent_natively())
  record("noop in place of shell rule fails only denials", noop_in_place_of_shell_rule_fails_only_denials())
  record("resource hook is silent without a collector", resource_hook_is_silent_without_a_collector())
} else {
  skipped += 1
  print "skip shell rule fires and stays silent natively (cargo has no usable toolchain)"
  skipped += 1
  print "skip noop in place of shell rule fails only denials (cargo has no usable toolchain)"
  skipped += 1
  print "skip resource hook is silent without a collector (cargo has no usable toolchain)"
}
record("prepared program cache stays out of the scratch home", prepared_cache_outside_scratch_home())
record("disk candidate must run and do the work", disk_candidate_must_run_and_do_the_work())
record("cargo without a toolchain is unusable", cargo_without_toolchain_is_unusable())
record("codex trust matches hook definitions", codex_trust_matches_hook_definitions())
record("unaccounted hook command fails inventory", unaccounted_hook_command_fails_inventory())
record("claude resume hook is in the session inventory", claude_resume_hook_is_in_session_inventory())

if failures.is_empty() {
  print f"replay check tests passed ({ran} tests, {skipped} skipped)"
  exit 0
}
print f"replay check tests failed ({failures.len()} failures)"
exit 1
