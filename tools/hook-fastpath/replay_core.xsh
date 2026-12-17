##! Check, journey, bench and harness engine for the hook-fastpath replay.

use replay_common as rc
use replay_cases as rcases

const STALE_COMPONENTS = ["disk", "guard", "mail"]
const NATIVE_VARIANTS = ["native", "missing-binary"]
const HOOKC_REVISION = "07c7fc3f5470f5fb64ce4912ba4d57f8f92da812"
const HOOKC_CASES = ["guard/ordinary", "guard/wrapped-shell"]
const COMPARE_CASES = ["disk/healthy", "standards/no-match", "standards/announced-repeat", "standards/first-match", "mail/unconfigured", "mail/empty", "guard/ordinary", "guard/wrapped-shell", "guard/mcp-tool-name"]
const HOOKC_CONFIG = "[guard]\nevent = \"PreToolUse\"\ntools = [\"exec\"]\nfield = \"command\"\ncontains = [\"pi-subagent-bridge\", \"'\", '\"', '\\\\']\n"

## One benchmark arm summary.
export type ArmSummary = {arm: Str, kind: Str, samples: Int, wall_ms_p50: Float, wall_ms_p95: Float, wall_ms_p99: Float, cpu_ms_p50: Float, input_bytes: Int, hub_requests_per_call: Float?}

## One unavailable benchmark arm.
export type Unavailable = {arm: Str, kind: Str, unavailable: Str}

## A benchmark arm row represented in reports.
export type ArmRow = {arm: Str, kind: Str, unavailable: Str? = null, samples: Int? = null, wall_ms_p50: Float? = null, wall_ms_p95: Float? = null, wall_ms_p99: Float? = null, cpu_ms_p50: Float? = null, input_bytes: Int? = null, hub_requests_per_call: Float? = null}

## One apportionment line.
export type Part = {part: Str, ms_p50: Float}

## Benchmark host metadata.
export type Host = {machine: Str, system: Str, release: Str, libc: Str, cpus: Int?, python: Str, load_end: List[Float]}

## Perf gate status before and after a run.
export type PerfGate = {before: Int?, after: Int?}

## Compare-mode gate result.
export type GateResult = {judged: Bool, regressions: List[Str], hookc: List[Str], mix_ms_p50: Any, reductions: Any}

## The benchmark report.
export type BenchReport = {revision: Str, seed: Int, rounds: Int, per_round: Int, host: Host, perf_gate: PerfGate, arms: List[ArmRow], apportionment: List[Part], process_count: Str, hub_cpu: Str, mode: Str, comparator: Any, lanes: List[BenchLaneRun], gate: GateResult?, schema: Int}

## One benchmark arm descriptor.
export type Arm = {name: Str, kind: Str, argv_kind: Str, fixed_argv: List[Str], case_data: rcases.Case, has_case: Bool, fresh_session: Bool, variant: Str}

## One failed replay check item.
export type Failure = {case: Str, reason: Str}

## One emitted hook run in the emulated journey.
export type HookRun = {harness: Str, step: Int, tool: Str, event: Str, component: Str, emitted: Bool, wall_ms: Float}

## The replay check report.
export type CheckReport = {
  cases: Int,
  failures: List[Failure],
  inventory: List[rc.HarnessHooks],
  journey: List[HookRun],
  elapsed_s: Float,
  journey_dispatch: Str,
  mode: Str,
  variants: List[Str],
  schema: Int,
}

type Step = {tool: Str, tool_input: Map[Str], failed: Bool, components: List[Str]}

## One lane throughput row.
export type BenchLaneRun = {arm: Str, lanes: Int, completed: Int, seconds: Float, calls_per_s: Float, wall_ms_p50: Float, wall_ms_p95: Float, wall_ms_p99: Float}

proc round_to(value: Float, places: Int) -> Result[Float, Error] {
  var factor = 1.0
  for _index in range(places) {
    factor *= 10.0
  }
  match (value * factor).round() {
    Ok(rounded) => Ok(rounded.float() / factor)
    Err(error) => Err(error)
  }
}

proc fixed(value: Float, places: Int) -> Str {
  value.format(places)
}

proc list_contains(items: List[Str], needle: Str) -> Bool {
  for item in items {
    if item == needle {
      return true
    }
  }
  false
}

proc find_case(name: Str) -> Result[rcases.Case, Error] {
  find_in(rcases.cases(), name)
}

proc find_in(items: List[rcases.Case], name: Str) -> Result[rcases.Case, Error] {
  for item in items {
    if item.name == name {
      return Ok(item)
    }
  }
  Err(rc.invalid("unknown case: " + name))
}

proc selected_cases(components: List[Str]) -> List[rcases.Case] {
  var out: List[rcases.Case] = []
  for item in rcases.cases() {
    if !components.is_empty() {
      if list_contains(components, item.component) {
        out = out.push(item)
      }
    } else if !item.native_only {
      out = out.push(item)
    }
  }
  out
}

proc failure_name(case_name: Str, variant: Str, sliced: Bool) -> Str {
  if sliced {
    case_name + " [" + variant + "]"
  } else {
    case_name
  }
}

proc steps_for(harness: Str) -> List[Step] {
  if harness == "claude" {
    [Step(tool: "Bash", tool_input: {command: "printf journey"}, failed: false, components: ["disk", "mail"]),
     Step(tool: "Edit", tool_input: {file_path: "journey.py"}, failed: false, components: ["disk", "standards", "mail"]),
     Step(tool: "Bash", tool_input: {command: "exit 3"}, failed: true, components: ["disk"])]
  } else {
    [Step(tool: "Bash", tool_input: {command: "printf journey"}, failed: false, components: ["disk", "mail"]),
     Step(tool: "apply_patch", tool_input: {command: "*** Begin Patch\n*** Add File: journey.py\n+x = 1\n*** End Patch\n"}, failed: false, components: ["disk", "standards", "mail"]),
     Step(tool: "Bash", tool_input: {command: "exit 3"}, failed: true, components: ["disk", "mail"])]
  }
}

proc failure_event(harness: Str) -> Str {
  if harness == "claude" {
    "PostToolUseFailure"
  } else {
    "PostToolUse"
  }
}

proc step_input_text(step: Step) -> Str {
  let command = match step.tool_input.get("command") {
    Ok(value) => value.require(Str) ?? ""
    Err(_) => ""
  }
  command
}

proc run_tool(world: rc.World, step: Step) -> Result[Map[Any], Error] {
  if step.tool == "Bash" {
    let command = match step.tool_input.get("command") {
      Ok(value) => value
      Err(_) => ""
    }
    let result = rc.execute_outcome(rc.shell_argv(command), b"", world.env, world.repo)?
    let stdout = match result.stdout.utf8() {
      Ok(text) => text
      Err(_) => ""
    }
    var response: Map[Any] = {}
    response = response.set("exit_code", result.exit_code)
    response = response.set("stdout", stdout)
    Ok(response)
  } else {
    let _ = rc.world_write(world, "journey.py", "x = 1\n")?
    var response: Map[Any] = {}
    response = response.set("success", true)
    Ok(response)
  }
}

proc expected_tool_response(step: Step) -> Map[Any] {
  var expected: Map[Any] = {}
  if step.failed {
    expected = expected.set("exit_code", 3)
    expected = expected.set("stdout", "")
  } else if step.tool == "Bash" {
    expected = expected.set("exit_code", 0)
    expected = expected.set("stdout", "journey")
  } else {
    expected = expected.set("success", true)
  }
  expected
}

proc matching_chain(registrations: List[rc.Registration], event_name: Str, tool: Str) -> Result[List[rc.Registration], Error] {
  var chain: List[rc.Registration] = []
  for registration in registrations {
    if registration.event != event_name {
      continue
    }
    var matches = true
    if let matcher = registration.matcher {
      let compiled = regex.compile(matcher)?
      matches = compiled.matches(tool)
    }
    if matches {
      chain = chain.push(registration)
    }
  }
  Ok(chain)
}

proc chain_components(chain: List[rc.Registration]) -> List[Str] {
  var out: List[Str] = []
  for registration in chain {
    out = out.push(registration.component)
  }
  out
}

## Runs the emulated Claude and Codex hook lifecycle and returns its hook records.
export proc journey(root: Path, hub: rc.Hub, native: Path?) -> Result[List[HookRun], Error] {
  let world = rc.new_world(root / "journey", hub, native)?
  rc.enroll(world, null)?
  for harness in ["claude", "codex"] {
    rc.world_mail(world, "sender", ["send", "fixture/journey-" + harness, "journey mail"])?
  }
  let low = rcases.disk_low(world)?
  var disk_notices = 0
  var records: List[HookRun] = []
  for harness in ["claude", "codex"] {
    let registrations = rc.subprocess_hooks(harness)?
    let steps = steps_for(harness)
    for index in range(steps.len()) {
      rc.check_interrupted()?
      let step = steps[index]
      let response = run_tool(world, step)?
      let expected = expected_tool_response(step)
      if response != expected {
        return Err(rc.invalid(f"{harness} step {index}: tool result"))
      }
      let name = if step.failed { failure_event(harness) } else { "PostToolUse" }
      let chain = matching_chain(registrations, name, step.tool)?
      let found_components = chain_components(chain)
      if found_components != step.components {
        let found_text = found_components.join(separator: ",")
        let expected_text = step.components.join(separator: ",")
        return Err(rc.invalid(f"{harness} step {index}: hook chain {found_text}, expected {expected_text}"))
      }
      var payload_map: Map[Any] = {}
      payload_map = payload_map.set("hook_event_name", name)
      payload_map = payload_map.set("session_id", "journey-" + harness)
      payload_map = payload_map.set("cwd", world.repo.display())
      payload_map = payload_map.set("tool_name", step.tool)
      payload_map = payload_map.set("tool_input", step.tool_input)
      payload_map = payload_map.set("tool_response", response)
      let payload = bytes.from_text(json.encode(payload_map)?)
      let env_map = world.env.set("AGENT_MAIL_SESSION", "journey-" + harness)
      for registration in chain {
        rc.check_interrupted()?
        let result = rc.execute_outcome(rc.shell_argv(registration.command), payload, env_map, world.repo)?
        if result.exit_code != 0 or !result.stderr.is_empty() {
          return Err(rc.invalid(f"{harness} step {index} {registration.component}: exit {result.exit_code}"))
        }
        if registration.component == "disk" {
          if low and disk_notices == 0 {
            rcases.check_output_rule(rcases.context_rule(name, [rcases.DISK_NEEDLE], rcases.DISK_PREFIX), result.stdout)?
            disk_notices += 1
          } else {
            rcases.check_output_rule(rcases.silent_rule(), result.stdout)?
          }
        } else if registration.component == "standards" {
          rcases.check_output_rule(rcases.standards_rule(name, ["python"]), result.stdout)?
        } else if registration.component == "mail" {
          if index == 0 {
            rcases.check_output_rule(rcases.context_rule(name, ["]: journey mail"]), result.stdout)?
          } else {
            rcases.check_output_rule(rcases.silent_rule(), result.stdout)?
          }
        }
        let emitted = !result.stdout.trim().is_empty()
        let wall_ms = round_to(result.wall * 1000.0, 3)?
        records = records.push(HookRun(harness: harness, step: index, tool: step.tool, event: name, component: registration.component, emitted: emitted, wall_ms: wall_ms))
      }
    }
  }
  Ok(records)
}

proc covered_components() -> List[Str] {
  var covered: List[Str] = []
  for item in rcases.cases() {
    if !(item.component in covered) {
      covered = covered.push(item.component)
    }
  }
  covered
}

## Runs the conformance check for reference mode or selected component slices.
export proc run_check(mutate: rcases.Mutation? = null, components: List[Str] = [], binary: Path? = null) -> Result[CheckReport, Error] {
  let started = time.monotonic()?
  var failures: List[Failure] = []
  let sliced = !components.is_empty()
  let selected = selected_cases(components)
  let variants = if sliced { NATIVE_VARIANTS } else { ["reference"] }
  var rows: List[rc.HarnessHooks] = []
  var inventory_failed = false
  match rc.inventory() {
    Ok(found) => { rows = found }
    Err(error) => {
      failures = failures.push(Failure(case: "inventory", reason: error.message))
      inventory_failed = true
    }
  }
  if !inventory_failed {
    match rc.codex_trust_drift() {
      Ok(drift) => {
        if !drift.is_empty() {
          failures = failures.push(Failure(case: "inventory", reason: "Codex hook trust is stale (run replay.xsh codex-trust --write): " + drift.join(separator: "; ")))
          inventory_failed = true
        }
      }
      Err(error) => {
        failures = failures.push(Failure(case: "inventory", reason: error.message))
        inventory_failed = true
      }
    }
  }
  if !inventory_failed {
    for component in components {
      match rc.cut_over(component) {
        Ok(_) => {}
        Err(error) => {
          failures = failures.push(Failure(case: "inventory", reason: error.message))
          inventory_failed = true
          break
        }
      }
    }
  }
  let covered = covered_components()
  for row in rows {
    for registration in row.registrations {
      if registration.component != "session" and !(registration.component in covered) {
        failures = failures.push(Failure(case: "inventory", reason: f"no cases for {registration.component} ({row.harness} {registration.event})"))
      }
    }
  }
  var records: List[HookRun] = []
  var runs = 0
  let native: Path? = if sliced {
    if binary != null { binary } else { rc.build_native(true)? }
  } else {
    null
  }
  let work = rc.work_path()
  if !(work.exists()?) {
    work.mkdir(parents: true)?
  }
  let scratch = fs.tempdir_in(work)?
  defer { let _ = scratch.close() }
  let root = scratch.host_path()?
  let hub = rc.start_mail_hub(root)?
  defer { rc.stop_mail_hub(hub) }
  for item in selected {
    for variant in variants {
      rc.check_interrupted()?
      runs += 1
      match rcases.run_case(item, root, hub, mutate, variant, native) {
        Ok(_) => {}
        Err(error) => {
          if rc.is_interrupted(error) { return Err(error) }
          failures = failures.push(Failure(case: failure_name(item.name, variant, sliced), reason: error.message))
        }
      }
      rc.check_interrupted()?
    }
  }
  for component in components {
    rc.check_interrupted()?
    var probe: rcases.Case? = null
    for item in selected {
      if item.component == component and !item.fallback {
        probe = item
        break
      }
    }
    if let target = probe {
      rc.check_interrupted()?
      runs += 1
      match rcases.run_case(target, root, hub, mutate, "corrupt-binary", null) {
        Ok(_) => {}
        Err(error) => {
          failures = failures.push(Failure(case: f"{target.name} [corrupt-binary]", reason: error.message))
        }
      }
      if component in STALE_COMPONENTS {
        runs += 1
        match rcases.run_case(target, root, hub, mutate, "stale-reference", native) {
          Ok(_) => {}
          Err(error) => {
            failures = failures.push(Failure(case: f"{target.name} [stale-reference]", reason: error.message))
          }
        }
      }
    }
  }
  if mutate == null {
    match journey(root, hub, native) {
      Ok(found) => { records = found }
      Err(error) => { failures = failures.push(Failure(case: "journey", reason: error.message)) }
    }
  }
  let mode = if sliced { "slice:" + components.join(separator: ",") } else { "reference" }
  var all_variants: List[Str] = []
  for variant in variants { all_variants = all_variants.push(variant) }
  if sliced {
    all_variants = all_variants.push("corrupt-binary")
    all_variants = all_variants.push("stale-reference")
  }
  let elapsed = round_to((time.monotonic()? - started).float() / 1000000000.0, 3)?
  Ok(CheckReport(cases: runs, failures: failures, inventory: rows, journey: records, elapsed_s: elapsed,
                 journey_dispatch: "emulated", mode: mode, variants: all_variants, schema: 2))
}

## Serializes a check or bench report as pretty JSON.
export proc document(report: Any) -> Result[Str, Error] {
  json.encode(report, pretty: true)
}

proc is_zero(value: Int?) -> Bool {
  if let number = value { number == 0 } else { false }
}

proc opt_int_text(value: Int?) -> Str {
  if let number = value { f"{number}" } else { "None" }
}

proc fixed3(value: Float) -> Str {
  fixed(value, 3)
}

proc any_get(table: Map[Any], key: Str) -> Any {
  match table.get(key) {
    Ok(value) => value
    Err(_) => null
  }
}

proc sorted_floats(values: List[Float]) -> List[Float] {
  var out: List[Float] = []
  for value in values {
    var inserted = false
    var next: List[Float] = []
    for existing in out {
      if !inserted and value < existing {
        next = next.push(value)
        inserted = true
      }
      next = next.push(existing)
    }
    if !inserted { next = next.push(value) }
    out = next
  }
  out
}

proc median_of(values: List[Float]) -> Result[Float, Error] {
  if values.is_empty() { return Err(rc.invalid("median of no samples")) }
  let ordered = sorted_floats(values)
  let middle = ordered.len() / 2
  if ordered.len() % 2 == 1 {
    Ok(ordered[middle])
  } else {
    Ok((ordered[middle - 1] + ordered[middle]) / 2.0)
  }
}

proc quantile_of(values: List[Float], q: Float) -> Result[Float, Error] {
  if values.is_empty() { return Err(rc.invalid("quantile of no samples")) }
  let ordered = sorted_floats(values)
  let n = ordered.len()
  let ceil_raw = (q * n.float()).ceil()?
  var index = ceil_raw - 1
  if index < 0 { index = 0 }
  if index >= n { index = n - 1 }
  Ok(ordered[index])
}

proc perf_gate(flags: List[Str]) -> Result[Int?, Error] {
  match process.which("perf-gate-ready") {
    Ok(gate) => {
      var argv = [gate.display()]
      for flag in flags { argv = argv.push(flag) }
      let cmd = process.command_argv(gate.display(), argv, stdin: p"/dev/null", stdout: p"/dev/null", stderr: p"/dev/null", timeout: 60s)
      let status = process.run(cmd)?
      Ok(status.exit_code() ?? -1)
    }
    Err(_) => Ok(null)
  }
}

proc capture_inherited(argv: List[Str], timeout_secs: Int) -> Result[rc.Outcome, Error] {
  let work = rc.work_path()
  work.mkdir(parents: true)?
  let pid = process.current_pid() ?? 0
  let mono = time.monotonic()??0
  let out = work / f".cap-{pid}-{mono}.out"
  let err = work / f".cap-{pid}-{mono}.err"
  let cmd = process.command_argv(argv[0], argv, stdin: p"/dev/null", stdout: out, stderr: err, timeout: time.millis(timeout_secs * 1000))
  let measured = time.measure(cmd)
  let out_bytes = match out.read_bytes() { Ok(data) => data, Err(_) => b"" }
  let err_bytes = match err.read_bytes() { Ok(data) => data, Err(_) => b"" }
  let _ = out.remove()
  let _ = err.remove()
  match measured {
    Ok(record) => {
      let code = if record.status.signaled() { 0 - (record.status.signal_number() ?? 0) } else { record.status.exit_code() ?? -1 }
      Ok(rc.Outcome(exit_code: code, stdout: out_bytes, stderr: err_bytes, wall: record.wall_ns.float() / 1000000000.0, cpu: (record.user_ns + record.system_ns).float() / 1000000000.0))
    }
    Err(error) => Err(error)
  }
}

proc revision() -> Result[Str, Error] {
  let head = capture_inherited(["git", "-C", rc.root_path().display(), "rev-parse", "HEAD"], 30)?
  let dirty_run = capture_inherited(["git", "-C", rc.root_path().display(), "status", "--porcelain", "--untracked-files=no"], 30)?
  let head_text = match head.stdout.utf8() { Ok(text) => text.trim(), Err(_) => "" }
  let dirty_text = match dirty_run.stdout.utf8() { Ok(text) => text.trim(), Err(_) => "" }
  Ok(head_text + if dirty_text.is_empty() { "" } else { "+dirty" })
}

proc load_end_values() -> List[Float] {
  let uname = match system.uname() { Ok(value) => value, Err(_) => { return [] } }
  var values: List[Float] = []
  if uname.sysname == "Darwin" {
    match capture_inherited(["sysctl", "-n", "vm.loadavg"], 10) {
      Ok(out) => {
        let text = out.stdout.utf8() ?? ""
        let clean = text.trim().replace("{", with: "").replace("}", with: "")
        for word in clean.words() {
          match word.parse_float() {
            Ok(value) => { values = values.push(round_to(value, 2)?) }
            Err(_) => {}
          }
        }
      }
      Err(_) => {}
    }
  } else {
    match p"/proc/loadavg".read_text() {
      Ok(text) => {
        let words = text.trim().words()
        for index in range(3) {
          if index < words.len() {
            match words[index].parse_float() {
              Ok(value) => { values = values.push(round_to(value, 2)?) }
              Err(_) => {}
            }
          }
        }
      }
      Err(_) => {}
    }
  }
  values
}

proc runtime_version() -> Str {
  match rc.xsh_exe() {
    Ok(exe) => {
      match capture_inherited([exe.display(), "--version"], 10) {
        Ok(out) => {
          let text = out.stdout.utf8() ?? ""
          let words = text.trim().words()
          if words.len() >= 2 { words[0] + " " + words[1] } else { text.trim() }
        }
        Err(_) => "xsh"
      }
    }
    Err(_) => "xsh"
  }
}

proc host_info() -> Result[Host, Error] {
  let uname = system.uname()?
  let cpus = cpu.count()
  Ok(Host(machine: uname.machine, system: uname.sysname, release: uname.release, libc: "system", cpus: cpus, python: runtime_version(), load_end: load_end_values()))
}

proc dummy_case(name: Str) -> rcases.Case {
  rcases.Case(name: name, component: "floor", event: "", output: rcases.Rule(kind: "silent"))
}

proc fixed_arm(name: Str, kind: Str, argv: List[Str]) -> Arm {
  Arm(name: name, kind: kind, argv_kind: "fixed", fixed_argv: argv, case_data: dummy_case(name), has_case: false, fresh_session: false, variant: "")
}

proc case_arm(name: Str, kind: Str, case: rcases.Case, variant: Str, fresh: Bool = false) -> Arm {
  Arm(name: name, kind: kind, argv_kind: "case", fixed_argv: [], case_data: case, has_case: true, fresh_session: fresh, variant: variant)
}

proc disk_import_arm() -> Arm {
  let code = "import runpy, sys; sys.argv = [sys.argv[1]]; runpy.run_path(sys.argv[0], run_name='hook_fastpath_import')"
  let path = (rc.root_path() / "dotfiles/base/.local/bin/agent-disk-pressure").display()
  Arm(name: "disk/import-only", kind: "profile", argv_kind: "import_disk", fixed_argv: [], case_data: dummy_case("disk/import-only"), has_case: false, fresh_session: false, variant: "")
}

proc true_path() -> Str {
  match process.which("true") {
    Ok(found) => found.display()
    Err(_) => "/usr/bin/true"
  }
}

## Builds the reference benchmark arms.
export proc bench_arms() -> Result[List[Arm], Error] {
  let all = rcases.cases()
  let healthy_base = find_in(all, "disk/healthy")?
  let healthy = {...healthy_base, available: null}
  let exe = rc.xsh_exe()?
  let guard_script = Path(rc.guard_launcher().display() + ".xsh")
  var out: List[Arm] = []
  out = out.push(fixed_arm("floor/exec-true", "floor", [true_path()]))
  out = out.push(fixed_arm("floor/sh-c-true", "floor", rc.shell_argv("true")))
  out = out.push(fixed_arm("floor/python-I-S", "floor", ["python3", "-I", "-S", "-c", "pass"]))
  out = out.push(fixed_arm("floor/python", "floor", ["python3", "-c", "pass"]))
  out = out.push(case_arm("disk/healthy-production", "reference", healthy, "reference"))
  out = out.push(disk_import_arm())
  out = out.push(case_arm("standards/no-match", "reference", find_in(all, "standards/no-match")?, "reference"))
  out = out.push(case_arm("standards/announced-repeat", "reference", find_in(all, "standards/announced-repeat")?, "reference"))
  out = out.push(case_arm("standards/first-match", "reference", find_in(all, "standards/first-match")?, "reference", true))
  out = out.push(case_arm("mail/unconfigured", "reference", find_in(all, "mail/unconfigured")?, "reference"))
  out = out.push(case_arm("mail/empty", "reference", find_in(all, "mail/empty")?, "reference"))
  let direct_case = find_in(all, "mail/unconfigured")?
  out = out.push(Arm(name: "mail/unconfigured-direct-python", kind: "profile", argv_kind: "launcher_direct", fixed_argv: [], case_data: direct_case, has_case: true, fresh_session: false, variant: ""))
  out = out.push(Arm(name: "mail/import-only", kind: "profile", argv_kind: "launcher_help", fixed_argv: [], case_data: dummy_case("mail/import-only"), has_case: false, fresh_session: false, variant: ""))
  out = out.push(fixed_arm("mail/session-lookup-ps", "floor", ["ps", "-axo", "pid=,ppid=,lstart=,comm="]))
  out = out.push(case_arm("guard/ordinary", "reference", find_in(all, "guard/ordinary")?, "reference"))
  out = out.push(case_arm("guard/wrapped-shell", "reference", find_in(all, "guard/wrapped-shell")?, "reference"))
  out = out.push(Arm(name: "guard/import-only", kind: "profile", argv_kind: "xsh_guard_parse", fixed_argv: [exe.display(), guard_script.display()], case_data: dummy_case("guard/import-only"), has_case: false, fresh_session: false, variant: ""))
  out = out.push(case_arm("shellrule/allow", "native", find_in(all, "shellrule/ordinary")?, "native"))
  out = out.push(case_arm("shellrule/deny", "native", find_in(all, "shellrule/grep")?, "native"))
  Ok(out)
}
proc hookc_command(hookc: Str) -> Str {
  "\"" + hookc + "\" guard -- " + rc.reference_command("guard", "PreToolUse")
}

## Builds comparison arms for reference, native and optional hookc.
export proc compare_arms(hookc: Str?) -> Result[List[Arm], Error] {
  let all = rcases.cases()
  var out: List[Arm] = []
  out = out.push(fixed_arm("floor/exec-true", "floor", [true_path()]))
  out = out.push(fixed_arm("floor/sh-c-true", "floor", rc.shell_argv("true")))
  for name in COMPARE_CASES {
    var item = find_in(all, name)?
    if item.component == "disk" {
      item = {...item, available: null}
    }
    let fresh = name == "standards/first-match"
    out = out.push(case_arm("reference:" + name, "reference", item, "reference", fresh))
    out = out.push(case_arm("native:" + name, "native", item, "native", fresh))
    if name in HOOKC_CASES {
      if let binary = hookc {
        out = out.push(Arm(name: "hookc:" + name, kind: "hookc", argv_kind: "fixed", fixed_argv: rc.shell_argv(hookc_command(binary)), case_data: item, has_case: true, fresh_session: fresh, variant: ""))
      }
    }
  }
  Ok(out)
}
proc arm_argv(arm: Arm, world: rc.World) -> Result[List[Str], Error] {
  if arm.argv_kind == "fixed" {
    return Ok(arm.fixed_argv)
  }
  if arm.argv_kind == "case" {
    let item = arm.case_data
    var command = if arm.variant == "native" {
      rc.production_command(item.component, item.event)?
    } else {
      rc.reference_command(item.component, item.event)
    }
    if item.available != null {
      command = rc.counters_command(command)?
    }
    return Ok(rc.shell_argv(command))
  }
  if arm.argv_kind == "import_disk" {
    let code = "import runpy, sys; sys.argv = [sys.argv[1]]; runpy.run_path(sys.argv[0], run_name='hook_fastpath_import')"
    let path = (rc.root_path() / "dotfiles/base/.local/bin/agent-disk-pressure").display()
    return Ok(["python3", "-I", "-S", "-c", code, path])
  }
  if arm.argv_kind == "launcher_direct" {
    let launcher = (world.home / ".local/bin/agent-mail").display()
    return Ok([launcher, "hook", arm.case_data.event])
  }
  if arm.argv_kind == "launcher_help" {
    let launcher = (world.home / ".local/bin/agent-mail").display()
    return Ok([launcher, "--help"])
  }
  if arm.argv_kind == "xsh_guard_parse" {
    return Ok(arm.fixed_argv)
  }
  Err(rc.invalid("unknown arm argv kind: " + arm.argv_kind))
}

proc summarize(arm: Arm, walls: List[Float], cpus: List[Float], input_bytes: Int, requests: Int?) -> Result[ArmSummary, Error] {
  var ms: List[Float] = []
  for wall in walls { ms = ms.push(wall * 1000.0) }
  var cpu_ms: List[Float] = []
  for value in cpus { cpu_ms = cpu_ms.push(value * 1000.0) }
  let p50 = round_to(median_of(ms)?, 3)?
  let p95 = round_to(quantile_of(ms, 0.95)?, 3)?
  let p99 = round_to(quantile_of(ms, 0.99)?, 3)?
  let cpu_p50 = round_to(median_of(cpu_ms)?, 3)?
  let reqs: Float? = if let total = requests {
    round_to(total.float() / ms.len().float(), 3)?
  } else {
    null
  }
  Ok(ArmSummary(arm: arm.name, kind: arm.kind, samples: ms.len(), wall_ms_p50: p50, wall_ms_p95: p95, wall_ms_p99: p99, cpu_ms_p50: cpu_p50, input_bytes: input_bytes, hub_requests_per_call: reqs))
}

proc arm_name_in(list: List[Arm], name: Str) -> Bool {
  for arm in list {
    if arm.name == name { return true }
  }
  false
}

proc summary_from_row(row: ArmRow) -> ArmSummary {
  ArmSummary(arm: row.arm, kind: row.kind, samples: row.samples ?? 0, wall_ms_p50: row.wall_ms_p50 ?? 0.0,
             wall_ms_p95: row.wall_ms_p95 ?? 0.0, wall_ms_p99: row.wall_ms_p99 ?? 0.0,
             cpu_ms_p50: row.cpu_ms_p50 ?? 0.0, input_bytes: row.input_bytes ?? 0,
             hub_requests_per_call: row.hub_requests_per_call)
}

proc summary_row(summary: ArmSummary) -> ArmRow {
  ArmRow(arm: summary.arm, kind: summary.kind, samples: summary.samples, wall_ms_p50: summary.wall_ms_p50,
         wall_ms_p95: summary.wall_ms_p95, wall_ms_p99: summary.wall_ms_p99, cpu_ms_p50: summary.cpu_ms_p50,
         input_bytes: summary.input_bytes, hub_requests_per_call: summary.hub_requests_per_call)
}

proc regression_message(arm_name: Str, label: Str, base: Float, cand: Float, ratio: Float, floor: Float) -> Str? {
  let allowed_a = base * ratio
  let allowed = if allowed_a > floor { allowed_a } else { floor }
  if cand - base > allowed {
    f"{arm_name}: {label} {fixed(base, 3)} -> {fixed(cand, 3)} ms"
  } else {
    null
  }
}

## Computes the regression-gate messages between a baseline and candidate.
export proc regressions(baseline: ArmSummary, candidate: ArmSummary) -> List[Str] {
  var out: List[Str] = []
  for label in ["p50", "p95", "p99"] {
    let base = if label == "p50" { baseline.wall_ms_p50 } else if label == "p95" { baseline.wall_ms_p95 } else { baseline.wall_ms_p99 }
    let cand = if label == "p50" { candidate.wall_ms_p50 } else if label == "p95" { candidate.wall_ms_p95 } else { candidate.wall_ms_p99 }
    let ratio = if label == "p99" { 0.10 } else { 0.05 }
    let floor = if label == "p99" { 0.0 } else { 1.0 }
    if let message = regression_message(candidate.arm, label, base, cand, ratio, floor) {
      out = out.push(message)
    }
  }
  out
}

proc apportion(rows: List[ArmSummary]) -> Result[List[Part], Error] {
  var p50: Map[Float] = {}
  for row in rows { p50 = p50.set(row.arm, row.wall_ms_p50) }
  let specs = [
    ["process spawn", "floor/exec-true", ""],
    ["hook shell wrapper", "floor/sh-c-true", "floor/exec-true"],
    ["python startup (-I -S)", "floor/python-I-S", "floor/exec-true"],
    ["python site import (guard runs without -I -S)", "floor/python", "floor/python-I-S"],
    ["disk module import", "disk/import-only", "floor/python-I-S"],
    ["disk hook body", "disk/healthy-production", "disk/import-only"],
    ["mail sh launcher", "mail/unconfigured", "mail/unconfigured-direct-python"],
    ["mail module import", "mail/import-only", "floor/python-I-S"],
    ["mail enrolled body (config, lock, hub round trip)", "mail/empty", "mail/unconfigured"],
    ["mail session lookup when AGENT_MAIL_SESSION is unset", "mail/session-lookup-ps", ""],
    ["guard module import", "guard/import-only", "floor/python"],
    ["guard body", "guard/wrapped-shell", "guard/import-only"],
    ["shellrule hook over the shell wrapper, allowed call (usr-hook exec, parse)", "shellrule/allow", "floor/sh-c-true"],
    ["shellrule hook over the shell wrapper, denied call", "shellrule/deny", "floor/sh-c-true"],
  ]
  var found: List[Part] = []
  for spec in specs {
    let part_name = spec[0]
    let arm_name = spec[1]
    let base_name = spec[2]
    if arm_name in p50 and (base_name == "" or base_name in p50) {
      let base = if base_name == "" { 0.0 } else { p50[base_name] }
      let delta = round_to(p50[arm_name] - base, 3)?
      found = found.push(Part(part: part_name, ms_p50: delta))
    }
  }
  var out: List[Part] = []
  for part in found {
    var inserted = false
    var next: List[Part] = []
    for existing in out {
      if !inserted and part.ms_p50 > existing.ms_p50 {
        next = next.push(part)
        inserted = true
      }
      next = next.push(existing)
    }
    if !inserted { next = next.push(part) }
    out = next
  }
  Ok(out)
}

proc comparator_info(hookc: Str?) -> Result[Any, Error] {
  if let binary = hookc {
    let version_run = capture_inherited([binary, "--version"], 30)?
    let version = match version_run.stdout.utf8() { Ok(text) => text.trim(), Err(_) => "" }
    let digest = rc.sha256_bytes(Path(binary).read_bytes()?)
    var data: Map[Any] = {}
    data = data.set("version", version)
    data = data.set("source", "laputa-systems/hookc@" + HOOKC_REVISION)
    data = data.set("sha256", digest)
    data = data.set("config", HOOKC_CONFIG)
    return Ok(data)
  }
  Ok(null)
}

## Runs the interleaved validated benchmark over the selected arms.
export proc run_bench(rounds: Int, per_round: Int, seed: Int, mutate: rcases.Mutation? = null, only: List[Str] = [], arm_list: List[Arm]? = null, native: Path? = null, hookc: Str? = null, mode: Str = "reference") -> Result[BenchReport, Error] {
  let candidates = if arm_list != null { arm_list ?? [] } else { bench_arms()? }
  var arms: List[Arm] = []
  for arm in candidates {
    if only.is_empty() or arm.name in only {
      arms = arms.push(arm)
    }
  }
  var walls: Map[List[Float]] = {}
  var cpus: Map[List[Float]] = {}
  var requests: Map[Int] = {}
  var inputs: Map[Int] = {}
  for arm in arms {
    walls = walls.set(arm.name, [])
    cpus = cpus.set(arm.name, [])
    requests = requests.set(arm.name, 0)
    inputs = inputs.set(arm.name, 0)
  }
  var unavailable: Map[Str] = {}
  let quiet_before = perf_gate([])?
  let scratch = fs.tempdir_in(rc.work_path())?
  defer { let _ = scratch.close() }
  let root = scratch.host_path()?
  let hub = rc.start_mail_hub(root)?
  defer { rc.stop_mail_hub(hub) }
  var worlds: Map[rc.World] = {}
  for arm in arms {
    rc.check_interrupted()?
    let base_case = arm.case_data
    let bench_name = "bench-" + arm.name.replace(":", with: "-")
    let arm_native: Path? = if arm.kind == "native" { native } else { null }
    let world = rcases.prepare_case_named(base_case, bench_name, root, hub, arm_native, "")?
    if arm.kind == "hookc" {
      let claude_dir = world.home / ".claude"
      if !(claude_dir.exists()?) {
        claude_dir.mkdir(parents: true)?
      }
      (claude_dir / "hookc.toml").write(HOOKC_CONFIG)?
    }
    worlds = worlds.set(arm.name, world)
    if arm.has_case and arm.case_data.component == "disk" and arm.case_data.available == null and rcases.disk_low(world)? {
      unavailable = unavailable.set(arm.name, "host disk is below the 16 GiB threshold")
    }
  }
  var live: List[Arm] = []
  for arm in arms {
    if !(arm.name in unavailable) { live = live.push(arm) }
  }
  var rng_state = seed
  for round_index in range(rounds) {
    var order: List[Int] = []
    for index in range(live.len()) { order = order.push(index) }
    var at = order.len() - 1
    while at > 0 {
      rng_state = (rng_state * 1103515245 + 12345) % 2147483648
      let swap_at = rng_state % (at + 1)
      let held = order[at]
      order[at] = order[swap_at]
      order[swap_at] = held
      at -= 1
    }
    for position in order {
      rc.check_interrupted()?
      let arm = live[position]
      let world = worlds.get(arm.name)?
      let item = arm.case_data
      let env_map = if arm.has_case { rcases.case_environment(item, world)? } else { world.env }
      for sample in range(per_round) {
        rc.check_interrupted()?
        var stdin = if arm.has_case { rcases.case_payload(item, world)? } else { b"" }
        if arm.fresh_session {
          let text = match stdin.utf8() { Ok(value) => value, Err(_) => "{}" }
          let decoded = json.decode(text)?
          var data = rc.as_object(decoded, "payload")?
          data = data.set("session_id", f"bench-{round_index}-{sample}")
          stdin = bytes.from_text(json.encode(data)?)
        }
        var argv = arm_argv(arm, world)?
        if mutate != null and arm.has_case {
          if argv.len() >= 3 and argv[0] == "/bin/sh" and argv[1] == "-c" {
            let changed = rcases.apply_mutation(mutate, item, argv[2])?
            argv = rc.shell_argv(changed)
          }
        }
        let request_before = rc.world_requests(world)
        let result = rc.execute_outcome(argv, stdin, env_map, world.repo)?
        let seen = rc.world_requests(world) - request_before
        requests = requests.set(arm.name, (requests.get(arm.name) ?? 0) + seen)
        if arm.has_case {
          if result.exit_code != item.exit_code or !rcases.check_stderr(item, result.stderr) {
            return Err(rc.invalid(f"{arm.name}: invalid sample: exit {result.exit_code}"))
          }
          match rcases.check_output_rule(item.output, result.stdout) {
            Ok(_) => {}
            Err(error) => { return Err(rc.invalid(f"{arm.name}: invalid sample: {error.message}")) }
          }
        } else if result.exit_code != 0 {
          return Err(rc.invalid(f"{arm.name}: exit {result.exit_code}"))
        }
        inputs = inputs.set(arm.name, stdin.len())
        let held_walls = walls.get(arm.name)? ?? []
        walls = walls.set(arm.name, held_walls.push(result.wall))
        let held_cpus = cpus.get(arm.name)? ?? []
        cpus = cpus.set(arm.name, held_cpus.push(result.cpu))
      }
    }
  }
  rc.check_interrupted()?
  let quiet_after = perf_gate(["-1"])?
  var rows: List[ArmRow] = []
  for arm in arms {
    if arm.name in unavailable {
      rows = rows.push(ArmRow(arm: arm.name, kind: arm.kind, unavailable: unavailable[arm.name] ?? ""))
    } else {
      let mail = arm.has_case and arm.case_data.component == "mail"
      let reqs: Int? = if mail { requests.get(arm.name) ?? 0 } else { null }
      let summary = summarize(arm, walls.get(arm.name) ?? [], cpus.get(arm.name) ?? [], inputs.get(arm.name) ?? 0, reqs)?
      rows = rows.push(summary_row(summary))
    }
  }
  if mode == "compare" and hookc == null {
    rows = rows.push(ArmRow(arm: "hookc", kind: "hookc", unavailable: "no --hookc binary given"))
  }
  let host = host_info()?
  var summaries: List[ArmSummary] = []
  for row in rows {
    if row.unavailable == null {
      summaries = summaries.push(summary_from_row(row))
    }
  }
  let apportioned = apportion(summaries)?
  let rev = revision()?
  let compared = comparator_info(hookc)?
  Ok(BenchReport(revision: rev, seed: seed, rounds: rounds, per_round: per_round, host: host,
                 perf_gate: PerfGate(before: quiet_before, after: quiet_after), arms: rows,
                 apportionment: apportioned, process_count: "not measured",
                 hub_cpu: "excluded: the hub is a separate process", mode: mode, comparator: compared,
                 lanes: [], gate: null, schema: 2))
}

## Computes the compare-mode performance gate.
export proc gate(report: BenchReport) -> Result[GateResult, Error] {
  var by_name: Map[ArmSummary] = {}
  for row in report.arms {
    if row.unavailable == null {
      by_name = by_name.set(row.arm, summary_from_row(row))
    }
  }
  var found: List[Str] = []
  var versus: List[Str] = []
  for name in COMPARE_CASES {
    let ref_name = "reference:" + name
    let native_name = "native:" + name
    if ref_name in by_name and native_name in by_name {
      for entry in regressions(by_name[ref_name], by_name[native_name]) {
        found = found.push(entry)
      }
    }
    let hookc_name = "hookc:" + name
    if hookc_name in by_name and native_name in by_name {
      for entry in regressions(by_name[hookc_name], by_name[native_name]) {
        let parts = entry.split(": ")
        let keep = parts.len() > 1 and !parts[1].starts_with("p99")
        if keep { versus = versus.push(entry) }
      }
    }
  }
  var mix: Map[Any] = {}
  var reductions: Map[Any] = {}
  let tools = ["Bash", "Edit"]
  for tool in tools {
    var chain_names: List[Str] = []
    if tool == "Bash" {
      chain_names = ["disk/healthy", "mail/empty"]
    } else {
      chain_names = ["disk/healthy", "standards/announced-repeat", "mail/empty"]
    }
    var totals: Map[Float] = {}
    var cpu_totals: Map[Float] = {}
    for kind in ["reference", "native"] {
      var complete = true
      var total = 0.0
      var cpu_total = 0.0
      for short_name in chain_names {
        let arm_name = kind + ":" + short_name
        if !(arm_name in by_name) {
          complete = false
        } else {
          total += by_name[arm_name].wall_ms_p50
          cpu_total += by_name[arm_name].cpu_ms_p50
        }
      }
      if complete {
        totals = totals.set(kind, total)
        cpu_totals = cpu_totals.set(kind + "-cpu", cpu_total)
      }
    }
    var mix_entry: Map[Any] = {}
    for key in totals.keys() { mix_entry = mix_entry.set(key, totals[key]) }
    for key in cpu_totals.keys() { mix_entry = mix_entry.set(key, cpu_totals[key]) }
    mix = mix.set(tool, mix_entry)
    if "reference" in totals and "native" in totals {
      let ref_total = totals["reference"]
      let native_total = totals["native"]
      reductions = reductions.set(tool, round_to(1.0 - native_total / ref_total, 3)?)
      let ref_cpu = cpu_totals["reference-cpu"]
      let native_cpu = cpu_totals["native-cpu"]
      reductions = reductions.set(tool + "-cpu", round_to(1.0 - native_cpu / ref_cpu, 3)?)
    }
  }
  Ok(GateResult(judged: is_zero(report.perf_gate.before) and is_zero(report.perf_gate.after), regressions: found, hookc: versus, mix_ms_p50: mix, reductions: reductions))
}

proc row_map(row: ArmRow) -> Map[Any] {
  var out: Map[Any] = {}
  out = out.set("arm", row.arm)
  out = out.set("kind", row.kind)
  if let unavailable = row.unavailable {
    out = out.set("unavailable", unavailable)
    return out
  }
  out = out.set("samples", row.samples ?? 0)
  out = out.set("wall_ms_p50", row.wall_ms_p50 ?? 0.0)
  out = out.set("wall_ms_p95", row.wall_ms_p95 ?? 0.0)
  out = out.set("wall_ms_p99", row.wall_ms_p99 ?? 0.0)
  out = out.set("cpu_ms_p50", row.cpu_ms_p50 ?? 0.0)
  out = out.set("input_bytes", row.input_bytes ?? 0)
  out = out.set("hub_requests_per_call", row.hub_requests_per_call)
  out
}

proc gate_map(result: GateResult) -> Map[Any] {
  var out: Map[Any] = {}
  out = out.set("judged", result.judged)
  out = out.set("regressions", result.regressions)
  out = out.set("hookc", result.hookc)
  out = out.set("mix_ms_p50", result.mix_ms_p50)
  out = out.set("reductions", result.reductions)
  out
}

proc lane_map(lane_run: BenchLaneRun) -> Map[Any] {
  var out: Map[Any] = {}
  out = out.set("arm", lane_run.arm)
  out = out.set("lanes", lane_run.lanes)
  out = out.set("completed", lane_run.completed)
  out = out.set("seconds", lane_run.seconds)
  out = out.set("calls_per_s", lane_run.calls_per_s)
  out = out.set("wall_ms_p50", lane_run.wall_ms_p50)
  out = out.set("wall_ms_p95", lane_run.wall_ms_p95)
  out = out.set("wall_ms_p99", lane_run.wall_ms_p99)
  out
}

## Serializes a benchmark report as pretty JSON.
export proc document_bench(report: BenchReport) -> Result[Str, Error] {
  var arms_json: List[Any] = []
  for row in report.arms { arms_json = arms_json.push(row_map(row)) }
  var parts_json: List[Any] = []
  for part in report.apportionment {
    var item: Map[Any] = {}
    item = item.set("part", part.part)
    item = item.set("ms_p50", part.ms_p50)
    parts_json = parts_json.push(item)
  }
  var lanes_json: List[Any] = []
  for lane in report.lanes { lanes_json = lanes_json.push(lane_map(lane)) }
  var host_map: Map[Any] = {}
  host_map = host_map.set("machine", report.host.machine)
  host_map = host_map.set("system", report.host.system)
  host_map = host_map.set("release", report.host.release)
  host_map = host_map.set("libc", report.host.libc)
  host_map = host_map.set("cpus", report.host.cpus)
  host_map = host_map.set("python", report.host.python)
  host_map = host_map.set("load_end", report.host.load_end)
  var perf_map: Map[Any] = {}
  perf_map = perf_map.set("before", report.perf_gate.before)
  perf_map = perf_map.set("after", report.perf_gate.after)
  perf_map = perf_map.set("quiet", is_zero(report.perf_gate.before) and is_zero(report.perf_gate.after))
  var doc: Map[Any] = {}
  doc = doc.set("revision", report.revision)
  doc = doc.set("seed", report.seed)
  doc = doc.set("rounds", report.rounds)
  doc = doc.set("per_round", report.per_round)
  doc = doc.set("host", host_map)
  doc = doc.set("perf_gate", perf_map)
  doc = doc.set("arms", arms_json)
  doc = doc.set("apportionment", parts_json)
  doc = doc.set("process_count", report.process_count)
  doc = doc.set("hub_cpu", report.hub_cpu)
  doc = doc.set("mode", report.mode)
  doc = doc.set("comparator", report.comparator)
  doc = doc.set("lanes", lanes_json)
  doc = doc.set("gate", if let g = report.gate { gate_map(g) } else { null })
  doc = doc.set("schema", report.schema)
  json.encode(doc, pretty: true)
}

proc status_code(status: Status) -> Int {
  if status.signaled() {
    0 - (status.signal_number() ?? 0)
  } else {
    status.exit_code() ?? -1
  }
}

proc lane_spec_entry(arm_name: Str, world: rc.World, case: rcases.Case, variant: Str, command: Str) -> Result[Map[Any], Error] {
  var entry: Map[Any] = {}
  entry = entry.set("arm", arm_name)
  entry = entry.set("root", world.root.display())
  entry = entry.set("case", case.name)
  entry = entry.set("variant", variant)
  entry = entry.set("command", command)
  entry = entry.set("env", rcases.case_environment(case, world)?)
  Ok(entry)
}

## Worker process entry for lane throughput concurrency.
export proc lane_worker_main(argv: List[Str]) -> Result[Unit, Error] {
  if argv.len() < 4 { return Err(rc.invalid("lane worker arguments")) }
  let spec_path = Path(argv[0])
  let worker_index = argv[1].parse_int()?
  let calls = argv[2].parse_int()?
  let out_path = Path(argv[3])
  let decoded = json.decode(spec_path.read_text()?)?
  let root_vec = rc.as_object(decoded, "lane spec")?
  let raw_chain = any_get(root_vec, "chain")
  let chain_items = match raw_chain.require(List[Any]) {
    Ok(items) => items
    Err(_) => { return Err(rc.invalid("lane spec chain is not a list")) }
  }
  let all_cases = rcases.cases()
  var entries: List[Map[Any]] = []
  for item in chain_items {
    let fields = rc.as_object(item, "lane spec entry")?
    entries = entries.push(fields)
  }
  var wall_lines: List[Str] = []
  for call_index in range(calls) {
    let position = (worker_index + call_index) % entries.len()
    let entry = entries[position]
    let arm_name = (any_get(entry, "arm").require(Str) ?? "")
    let case_name = (any_get(entry, "case").require(Str) ?? "")
    let root_text = (any_get(entry, "root").require(Str) ?? "")
    let command = (any_get(entry, "command").require(Str) ?? "")
    var case: rcases.Case? = null
    for candidate in all_cases {
      if candidate.name == case_name {
        case = candidate
        break
      }
    }
    if case == null { return Err(rc.invalid("unknown lane case: " + case_name)) }
    let item = case ?? rcases.Case(name: case_name, component: "floor", event: "", output: rcases.Rule(kind: "silent"))
    let world_root = Path(root_text)
    let home = world_root / "home"
    var env_map: Map[Str] = {}
    let raw_env = any_get(entry, "env")
    match raw_env.require(Map[Any]) {
      Ok(table) => {
        for key in table.keys() {
          let value = match table[key].require(Str) {
            Ok(text) => text
            Err(_) => ""
          }
          env_map = env_map.set(key, value)
        }
      }
      Err(_) => { return Err(rc.invalid("lane spec env is not an object")) }
    }
    let world = rc.World(root: world_root, home: home, repo: world_root / "repo", hub: null, env: env_map,
                         python_log: world_root / "python-spawns.log", flaky: null)
    let payload = rcases.case_payload(item, world)?
    let result = rc.execute_outcome(rc.shell_argv(command), payload, env_map, world.repo)?
    if result.exit_code != item.exit_code {
      return Err(rc.invalid(f"{arm_name}: invalid lane sample exit {result.exit_code}"))
    }
    rcases.check_output_rule(item.output, result.stdout)?
    wall_lines = wall_lines.push(f"{result.wall}")
  }
  out_path.write(wall_lines.join(separator: "\n") + "\n")?
  Ok()
}

## Measures concurrent lane throughput for the ordinary Bash+Edit mix.
export proc lane_throughput(candidates: List[Arm], native: Path?, lanes: List[Int], calls: Int) -> Result[List[BenchLaneRun], Error] {
  var runs: List[BenchLaneRun] = []
  let scratch = fs.tempdir_in(rc.work_path())?
  defer { let _ = scratch.close() }
  let root = scratch.host_path()?
  let hub = rc.start_mail_hub(root)?
  defer { rc.stop_mail_hub(hub) }
  let exe = rc.xsh_exe()?
  let module_dir = rc.root_path() / "tools/hook-fastpath"
  let worker_path = root / "lane-worker.xsh"
  worker_path.write("use replay_core as core\nmatch core.lane_worker_main(args) {\n  Ok(_) => exit 0\n  Err(error) => { eprint $error.message; exit 1 }\n}\n")?
  for kind in ["reference", "native"] {
    let short_chain = ["disk/healthy", "mail/empty", "disk/healthy", "standards/announced-repeat", "mail/empty"]
    var chain_arms: List[Arm] = []
    for short_name in short_chain {
      let arm_name = kind + ":" + short_name
      for arm in candidates {
        if arm.name == arm_name {
          chain_arms = chain_arms.push(arm)
          break
        }
      }
    }
    if chain_arms.is_empty() { continue }
    var worlds: Map[rc.World] = {}
    var world_roots: Map[Path] = {}
    for arm in chain_arms {
      if arm.name in worlds { continue }
      let item = arm.case_data
      let lane_name = "lanes-" + arm.name.replace(":", with: "-")
      let use_native: Path? = if kind == "native" { native } else { null }
      let world = rcases.prepare_case_named(item, lane_name, root, hub, use_native, "")?
      worlds = worlds.set(arm.name, world)
      world_roots = world_roots.set(arm.name, world.root)
    }
    var chain_spec: List[Any] = []
    for arm in chain_arms {
      let world = worlds.get(arm.name)?
      let item = arm.case_data
      var command = if kind == "native" {
        rc.production_command(item.component, item.event)?
      } else {
        rc.reference_command(item.component, item.event)
      }
      if item.available != null {
        command = rc.counters_command(command)?
      }
      chain_spec = chain_spec.push(lane_spec_entry(arm.name, world, item, kind, command)?)
    }
    let spec_path = root / f"lane-spec-{kind}.json"
    var spec_doc: Map[Any] = {}
    spec_doc = spec_doc.set("chain", chain_spec)
    spec_path.write(json.encode(spec_doc)?)?
    let worker_env: Map[Bytes] = {XSH_MODULE_PATH: bytes.from_text(module_dir.display())}
    for count in lanes {
      rc.check_interrupted()?
      let lane_dir = root / f"lanes-{kind}-{count}"
      lane_dir.mkdir(parents: true)?
      var active: List[ProcessHandle] = []
      var outputs: List[Path] = []
      var errors: List[Path] = []
      for worker_index in range(count) {
        let out_path = lane_dir / f"out-{worker_index}"
        let err_path = lane_dir / f"err-{worker_index}"
        let argv = [exe.display(), worker_path.display(), spec_path.display(), f"{worker_index}", f"{calls}", out_path.display()]
        let plan = process.command_argv(exe.display(), argv, env: worker_env, stdin: p"/dev/null", stdout: p"/dev/null", stderr: err_path, timeout: time.millis(300000))
        let handle = spawn plan?
        active = active.push(handle)
        outputs = outputs.push(out_path)
        errors = errors.push(err_path)
      }
      let began = time.monotonic()?
      while !active.is_empty() {
        let done = process.wait_any(active)?
        let index = done.index
        let code = status_code(done.status)
        let err_path = errors[index]
        if code != 0 {
          for remaining in active { let _ = remaining.cancel("TERM", kill_after: 1s) }
          let detail = match err_path.read_text() { Ok(text) => text.trim(), Err(_) => "" }
          return Err(rc.invalid(f"{kind} x{count}: {detail}"))
        }
        active = active[0..index] + active[index + 1..active.len()]
        errors = errors[0..index] + errors[index + 1..errors.len()]
      }
      let elapsed = (time.monotonic()? - began).float() / 1000000000.0
      var wall_ms: List[Float] = []
      for out_path in outputs {
        let text = out_path.read_text()?
        for line in text.lines() {
          if line.trim().is_empty() { continue }
          wall_ms = wall_ms.push(line.trim().parse_float()? * 1000.0)
        }
      }
      let completed = wall_ms.len()
      let seconds = round_to(elapsed, 3)?
      let rate = round_to(completed.float() / elapsed, 1)?
      let p50 = round_to(median_of(wall_ms)?, 3)?
      let p95 = round_to(quantile_of(wall_ms, 0.95)?, 3)?
      let p99 = round_to(quantile_of(wall_ms, 0.99)?, 3)?
      runs = runs.push(BenchLaneRun(arm: kind, lanes: count, completed: completed, seconds: seconds, calls_per_s: rate, wall_ms_p50: p50, wall_ms_p95: p95, wall_ms_p99: p99))
    }
  }
  Ok(runs)
}

## Replaces lane and gate fields on a bench report.
export proc with_lanes(report: BenchReport, lanes: List[BenchLaneRun]) -> BenchReport {
  {...report, lanes: lanes}
}

## Replaces the gate field on a bench report.
export proc with_gate(report: BenchReport, result: GateResult) -> BenchReport {
  {...report, gate: result}
}

## Builds the benchmark stderr table.
export proc render_bench(report: BenchReport) -> Str {
  var lines: List[Str] = []
  lines = lines.push(pad_right("arm", 40) + " " + pad_left("n", 5) + " " + pad_left("p50 ms", 9) + " " + pad_left("p95 ms", 9) + " " + pad_left("p99 ms", 9) + " " + pad_left("cpu ms", 8))
  for row in report.arms {
    if let unavailable = row.unavailable {
      lines = lines.push(pad_right(row.arm, 40) + " unavailable: " + unavailable)
    } else {
      lines = lines.push(pad_right(row.arm, 40) + " " + pad_left(f"{row.samples ?? 0}", 5) + " " + pad_left(fixed(row.wall_ms_p50 ?? 0.0, 2), 9) + " " + pad_left(fixed(row.wall_ms_p95 ?? 0.0, 2), 9) + " " + pad_left(fixed(row.wall_ms_p99 ?? 0.0, 2), 9) + " " + pad_left(fixed(row.cpu_ms_p50 ?? 0.0, 2), 8))
    }
  }
  lines = lines.push("apportionment (median differences, ms):")
  for part in report.apportionment {
    lines = lines.push("  " + pad_left(fixed(part.ms_p50, 2), 8) + "  " + part.part)
  }
  for lane_run in report.lanes {
    lines = lines.push("lanes " + pad_right(lane_run.arm, 10) + " x" + pad_right(f"{lane_run.lanes}", 3) + " " + pad_left(f"{lane_run.completed}", 6) + " calls " + pad_left(fixed(lane_run.calls_per_s, 1), 8) + "/s p50 " + fixed(lane_run.wall_ms_p50, 2) + " p95 " + fixed(lane_run.wall_ms_p95, 2) + " p99 " + fixed(lane_run.wall_ms_p99, 2) + " ms")
  }
  if let judged = report.gate {
    lines = lines.push("mix p50 ms: " + (json.encode(judged.mix_ms_p50) ?? "") + "; reductions " + (json.encode(judged.reductions) ?? ""))
    for item in judged.regressions { lines = lines.push("REGRESSION " + item) }
    for item in judged.hookc { lines = lines.push("BEHIND HOOKC " + item) }
  }
  let perf = report.perf_gate
  let before_text = opt_int_text(perf.before)
  let after_text = opt_int_text(perf.after)
  lines = lines.push(f"perf-gate-ready before={before_text} after={after_text} quiet={is_zero(perf.before) and is_zero(perf.after)}")
  lines.join(separator: "\n")
}

proc pad_left(text: Str, width: Int) -> Str {
  let missing = width - text.count_chars()
  if missing > 0 { repeat_spaces(missing) + text } else { text }
}

proc pad_right(text: Str, width: Int) -> Str {
  let missing = width - text.count_chars()
  if missing > 0 { text + repeat_spaces(missing) } else { text }
}

proc repeat_spaces(count: Int) -> Str {
  var out = ""
  for _index in range(count) { out = out + " " }
  out
}
