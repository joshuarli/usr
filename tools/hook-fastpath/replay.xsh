##! Replay production hook events against the reference hooks.
##!
##! check: offline conformance of every per-tool-call subprocess hook registered by an
##! enabled harness, judged on exit status, output, stderr, state files and hub requests,
##! plus an emulated Claude/Codex tool lifecycle through the real hook chain.
##! bench: validated timings of the same hooks beside spawn, shell, interpreter and
##! import floors.

use replay_common as rc
use replay_cases as rcases
use replay_core as core
use harness as hx
use real_disk

proc usage() -> Str {
  "usage: replay.xsh {codex-trust,check,bench} ...\n"
}

proc cmd_codex_trust(write: Bool) -> Result[Int, Error] {
  if write {
    let changed = rc.write_codex_trust()?
    eprint f"rewrote {changed} trusted_hash lines"
  }
  let drift = rc.codex_trust_drift()?
  for line in drift {
    print $line
  }
  Ok(if drift.is_empty() { 0 } else { 1 })
}

proc cmd_check_help() -> Str {
  "usage: replay.xsh check (--reference | --slice COMPONENT... | --all | --harness claude|codex | --real-disk) [--native] [--native-binary PATH] [--disk-candidate PATH]\n"
}

proc parse_native_binary(args: List[Str], start: Int) -> Result[Path?, Error] {
  var found: Path? = null
  var index = start
  while index < args.len() {
    if args[index] == "--native-binary" {
      if index + 1 >= args.len() {
        return Err(rc.invalid("--native-binary needs a path"))
      }
      found = Path(args[index + 1])
      index += 2
    } else {
      index += 1
    }
  }
  Ok(found)
}

proc help_text() -> Str {
  "usage: replay.xsh [-h] {codex-trust,check,bench} ...\n\ncommands:\n  codex-trust  list Codex hook trust drift; --write re-trusts the checked-in hook definitions\n  check        offline conformance of the reference hooks; exit 1 on any mismatch\n               --slice disk --disk-candidate PATH also tests a controlled disk candidate\n               --real-disk compares production XSH and optionally --disk-candidate PATH on real counters\n  bench        validated timings; JSON on stdout, table on stderr\n\nExamples:\n  replay.xsh check --reference\n  replay.xsh check --slice disk --disk-candidate /path/to/candidate\n  replay.xsh check --real-disk\n  replay.xsh bench --reference --rounds 5 --per-round 40\n\nCtrl-C stops the run, removes its scratch home and hub, and exits by SIGINT (130 in a shell).\nNothing is saved; rerun from the start.\n"
}

proc run_cli(argv: List[Str]) -> Result[Int, Error] {
  if argv.is_empty() {
    eprint (help_text())
    return Ok(2)
  }
  if argv[0] == "-h" or argv[0] == "--help" {
    print (help_text())
    return Ok(0)
  }
  let command = argv[0]
  if command == "codex-trust" {
    var write = false
    for arg in argv[1..] {
      if arg == "--write" {
        write = true
      } else {
        return Err(rc.invalid("unknown codex-trust option: " + arg))
      }
    }
    return cmd_codex_trust(write)
  }
  if command == "check" {
    var reference = false
    var all = false
    var native = false
    var harness: Str? = null
    var components: List[Str] = []
    var shell_requested = false
    var native_binary: Path? = null
    var disk_candidate: Path? = null
    var real_disk_requested = false
    var index = 1
    while index < argv.len() {
      let arg = argv[index]
      if arg == "-h" or arg == "--help" {
        print (cmd_check_help())
        return Ok(0)
      } else if arg == "--real-disk" {
        real_disk_requested = true
        index += 1
      } else if arg == "--reference" {
        reference = true
        index += 1
      } else if arg == "--all" {
        all = true
        index += 1
      } else if arg == "--slice" {
        if index + 1 >= argv.len() {
          return Err(rc.invalid("--slice needs a component"))
        }
        let value = argv[index + 1]
        if !(value in rc.SLICE_COMPONENTS) {
          return Err(rc.invalid("invalid choice: " + value))
        }
        if value == "shell" {
          shell_requested = true
        } else {
          components = components.push(value)
        }
        index += 2
      } else if arg == "--harness" {
        if index + 1 >= argv.len() {
          return Err(rc.invalid("--harness needs claude or codex"))
        }
        let value = argv[index + 1]
        if value != "claude" and value != "codex" {
          return Err(rc.invalid("invalid choice: " + value))
        }
        harness = value
        index += 2
      } else if arg == "--native" {
        native = true
        index += 1
      } else if arg == "--native-binary" {
        if index + 1 >= argv.len() {
          return Err(rc.invalid("--native-binary needs a path"))
        }
        native_binary = Path(argv[index + 1])
        index += 2
      } else if arg == "--disk-candidate" {
        if index + 1 >= argv.len() { return Err(rc.invalid("--disk-candidate needs a path")) }
        if disk_candidate != null or argv[index + 1] == "" or argv[index + 1].starts_with("--") {
          return Err(rc.invalid("--disk-candidate needs one nonempty path"))
        }
        disk_candidate = path.absolute(Path(argv[index + 1]))?
        index += 2
      } else if arg.starts_with("--disk-candidate=") {
        let value = arg[17..]
        if disk_candidate != null or value == "" { return Err(rc.invalid("--disk-candidate needs one nonempty path")) }
        disk_candidate = path.absolute(Path(value))?
        index += 1
      } else {
        return Err(rc.invalid("unrecognized argument: " + arg))
      }
    }
    if real_disk_requested {
      if reference or all or native or harness != null or !components.is_empty() or shell_requested {
        return Err(rc.invalid("--real-disk accepts only --native-binary and --disk-candidate"))
      }
      let binary = if native_binary != null { path.absolute(native_binary ?? p"")? } else { rc.build_native(false)? }
      let work = rc.work_path()
      if !work.exists()? { work.mkdir(parents: true)? }
      let scratch = fs.tempdir_in(work)?
      defer { scratch.close()? }
      let command = rc.production_command("disk", "PostToolUse")?
      match real_disk.check(scratch.host_path()?, binary, command, compiled: disk_candidate) {
        Ok(_) => {}
        Err(error) => {
          if rc.is_interrupted(error) { return Err(error) }
          eprint f"real disk: {error.message}"
          return Ok(1)
        }
      }
      if disk_candidate == null {
        print "real disk: incumbent and production XSH agree"
      } else {
        print "real disk: incumbent, production XSH and compiled candidate agree"
      }
      return Ok(0)
    }
    if harness != null {
      if reference or all or !components.is_empty() or shell_requested or disk_candidate != null {
        return Err(rc.invalid("check accepts one target"))
      }
      let name = harness ?? "claude"
      let status = harness_run(name, native)?
      return Ok(status)
    }
    if native {
      return Err(rc.invalid("--native needs --harness"))
    }
    if disk_candidate != null and (components != ["disk"] or reference or all or shell_requested) {
      return Err(rc.invalid("--disk-candidate requires --slice disk alone"))
    }
    let targets = if all { 1 } else if reference { 1 } else if !components.is_empty() or shell_requested { 1 } else { 0 }
    if targets == 0 {
      return Err(rc.invalid("check needs --reference, --slice, --all or --harness"))
    }
    if reference and (all or !components.is_empty() or shell_requested) {
      return Err(rc.invalid("check accepts one target"))
    }
    if all and (!components.is_empty() or shell_requested) {
      return Err(rc.invalid("check accepts one target"))
    }
    if all {
      components = rc.COMPONENTS
    }
    var shell_status = 0
    if shell_requested {
      shell_status = shell_check()?
      if components.is_empty() and !all {
        return Ok(shell_status)
      }
    }
    let binary = if native_binary != null {
      let p = native_binary ?? p""
      match path.absolute(p) {
        Ok(full) => full
        Err(_) => p
      }
    } else {
      null
    }
    let checked = match core.run_check(null, components, binary, disk_candidate) {
      Ok(report) => report
      Err(error) => {
        if rc.is_interrupted(error) { return Err(error) }
        eprint f"check: {error.message}"
        return Ok(1)
      }
    }
    print (core.document(checked)?)
    for failure in checked.failures {
      eprint f"FAIL {failure.case}: {failure.reason}"
    }
    eprint f"{checked.mode}: {checked.cases} runs, {checked.failures.len()} failures, {checked.elapsed_s} s"
    let status = if checked.failures.is_empty() and shell_status == 0 { 0 } else { 1 }
    return Ok(status)
  }
  if command == "bench" {
    return bench_main(argv[1..])
  }
  Err(rc.invalid("unknown command: " + command))
}

proc shell_check() -> Result[Int, Error] {
  let exe = rc.xsh_exe()?
  let script = rc.root_path() / "tools/hook-fastpath/shell.xsh"
  let cmd = process.command_argv(exe.display(), [exe.display(), script.display(), "check"], cwd: rc.root_path(), stdin: p"/dev/stdin", stdout: p"/dev/stdout", stderr: p"/dev/stderr")
  let status = process.run(cmd)?
  Ok(status.exit_code() ?? 1)
}

proc harness_run(name: Str, native: Bool) -> Result[Int, Error] {
  rc.check_interrupted()?
  let binary: Path? = if native { rc.build_native(true)? } else { null }
  let work = rc.work_path()
  work.mkdir(parents: true)?
  let scratch = fs.tempdir_in(work)?
  defer { let _ = scratch.close() }
  let root = scratch.host_path()?
  let hub = rc.start_mail_hub(root)?
  defer { rc.stop_mail_hub(hub) }
  var runs: List[hx.HarnessRun] = []
  var failures: List[Str] = []
  var variants: List[Path?] = [null]
  if native {
    variants = variants.push(binary)
  }
  for variant in variants {
    rc.check_interrupted()?
    let mode_name = if variant != null { "native" } else { "missing-binary" }
    match hx.run_harness(name, variant, root, hub) {
      Ok(found) => { runs = runs.push(found) }
      Err(error) => { failures = failures.push(f"{name} [{mode_name}]: {error.message}") }
    }
  }
  var doc: Map[Any] = {}
  doc = doc.set("mode", "harness:" + name)
  doc = doc.set("dispatch", "native harness")
  doc = doc.set("runs", runs)
  doc = doc.set("failures", failures)
  print (json.encode(doc, pretty: true)?)
  for failure in failures {
    eprint f"FAIL {failure}"
  }
  eprint f"harness:{name}: {runs.len()} runs, {failures.len()} failures"
  Ok(if failures.is_empty() { 0 } else { 1 })
}

proc bench_usage() -> Str {
  "usage: replay.xsh bench (--reference | --compare) [--gate] [--hookc PATH] [--lanes LIST] [--lane-calls N] [--rounds N] [--per-round N] [--seed N] [--only LIST]\n"
}

proc bench_execute(reference: Bool, compare: Bool, hookc_text: Str?, lanes_text: Str, lane_calls: Int, rounds: Int, per_round: Int, seed: Int, only: List[Str]) -> Result[core.BenchReport, Error] {
  let hookc: Str? = if let value = hookc_text {
    match path.absolute(Path(value)) {
      Ok(full) => full.display()
      Err(_) => value
    }
  } else {
    null
  }
  let candidates = if compare { core.compare_arms(hookc)? } else { core.bench_arms()? }
  if !only.is_empty() {
    var known: List[Str] = []
    for arm in candidates { known = known.push(arm.name) }
    for name in only {
      if !(name in known) {
        return Err(rc.invalid("unknown arm: " + name))
      }
    }
  }
  if compare {
    let native = rc.build_native(false)?
    var report = core.run_bench(rounds, per_round, seed, null, only, candidates, native, hookc, "compare")?
    var lane_counts: List[Int] = []
    for token in lanes_text.split(",") {
      if token.is_empty() { continue }
      lane_counts = lane_counts.push(token.parse_int()?)
    }
    if !lane_counts.is_empty() {
      let lanes = core.lane_throughput(candidates, native, lane_counts, lane_calls)?
      report = core.with_lanes(report, lanes)
    }
    let gate_result = core.gate(report)?
    report = core.with_gate(report, gate_result)
    return Ok(report)
  }
  let chosen = if only.is_empty() { candidates } else { [arm for arm in candidates if arm.name in only] }
  var needs_native = false
  for arm in chosen {
    if arm.kind == "native" { needs_native = true }
  }
  let native: Path? = if needs_native { rc.build_native(false)? } else { null }
  core.run_bench(rounds, per_round, seed, null, only, candidates, native, null, "reference")
}

proc bench_main(args: List[Str]) -> Result[Int, Error] {
  var reference = false
  var compare = false
  var gate_flag = false
  var hookc_text: Str? = null
  var lanes_text = "1,4,16,64"
  var lane_calls = 50
  var rounds = 5
  var per_round = 40
  var seed = 1
  var only_text = ""
  var index = 0
  while index < args.len() {
    let word = args[index]
    if word == "-h" or word == "--help" {
      print (bench_usage())
      return Ok(0)
    }
    let equals = word.find("=")
    let eq = equals ?? 0
    let name = if word.starts_with("--") and equals != null { word[0..eq] } else { word }
    let inline: Str? = if word.starts_with("--") and equals != null { word[eq + 1..word.count_chars()] } else { null }
    if name in ["--hookc", "--lanes", "--lane-calls", "--rounds", "--per-round", "--seed", "--only"] {
      var value = ""
      if let given = inline {
        value = given
      } else if index + 1 < args.len() {
        index += 1
        value = args[index]
      } else {
        return Err(rc.invalid(f"argument {name}: expected one argument"))
      }
      if name == "--hookc" {
        hookc_text = value
      } else if name == "--lanes" {
        lanes_text = value
      } else if name == "--only" {
        only_text = value
      } else {
        let number = match value.parse_int() {
          Ok(parsed) => parsed
          Err(_) => { return Err(rc.invalid(f"argument {name}: invalid int value: '{value}'")) }
        }
        if name == "--lane-calls" { lane_calls = number } else if name == "--rounds" { rounds = number } else if name == "--per-round" { per_round = number } else { seed = number }
      }
    } else if name == "--reference" {
      reference = true
    } else if name == "--compare" {
      compare = true
    } else if name == "--gate" {
      gate_flag = true
    } else {
      return Err(rc.invalid("unrecognized arguments: " + word))
    }
    index += 1
  }
  if reference and compare {
    return Err(rc.invalid("argument --compare: not allowed with argument --reference"))
  }
  if !reference and !compare {
    return Err(rc.invalid("one of the arguments --reference --compare is required"))
  }
  if rounds < 1 or per_round < 1 {
    return Err(rc.invalid("--rounds and --per-round must be at least 1"))
  }
  if gate_flag and !compare {
    return Err(rc.invalid("--gate needs --compare"))
  }
  let only = [token for token in only_text.split(",") if token != ""]
  if !only.is_empty() {
    let hookc_pre: Str? = if let value = hookc_text {
      match path.absolute(Path(value)) {
        Ok(full) => full.display()
        Err(_) => value
      }
    } else {
      null
    }
    let candidates_pre = if compare { core.compare_arms(hookc_pre)? } else { core.bench_arms()? }
    var known: List[Str] = []
    for arm in candidates_pre { known = known.push(arm.name) }
    var unknown: List[Str] = []
    for name in only {
      if !(name in known) { unknown = unknown.push(name) }
    }
    if !unknown.is_empty() {
      eprint (bench_usage())
      eprint f"replay.xsh: error: unknown arm: {unknown |> sort() |> join(separator: ", ")}"
      return Ok(2)
    }
  }
  match bench_execute(reference, compare, hookc_text, lanes_text, lane_calls, rounds, per_round, seed, only) {
    Ok(report) => {
      print (core.document_bench(report)?)
      eprint (core.render_bench(report))
      if gate_flag {
        if let judged = report.gate {
          if !judged.regressions.is_empty() or !judged.hookc.is_empty() {
            return Ok(1)
          }
          if !judged.judged {
            eprint "bench: host was busy (perf-gate-ready); timings are observations, not a gate"
            return Ok(2)
          }
        }
      }
      Ok(0)
    }
    Err(error) => {
      if rc.is_interrupted(error) { return Err(error) }
      eprint f"bench: {error.message}"
      Ok(1)
    }
  }
}

proc main(...argv: List[Str]) -> Result[Unit, Error] {
  let _ = rc.catch_interrupt()
  match run_cli(argv) {
    Ok(code) => exit code
    Err(error) => {
      if rc.is_interrupted(error) {
        eprint "replay: interrupted; scratch removed, nothing saved"
        let _ = rc.die_by_signal("INT")
        exit 130
      }
      eprint f"replay: {error.message}"
      exit 2
    }
  }
}
