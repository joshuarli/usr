##! Tests for the probe's flag handling, the Pi runtime gate and the bounded test runner.

use probe
use rig
use xsh_test

proc invoke(root: Str, source: Path, words: List[Str], overlay: Map[Str]) -> Result[xsh_test.Run, Error] {
  xsh_test.exec(["sh", f"{root}/tools/code-mode/probe"] + words, source, overlay: overlay, limit: 120s)
}

proc runtime_overlay(runtime: Path) -> Map[Str] {
  xsh_test.single("USR_PI_RUNTIME_DIR", runtime.display())
}

proc test_pi_must_be_the_only_flag(root: Str, source: Path) -> Result[Unit, Error] {
  for flags in [["--pi", "--toggle"], ["--pi", "--all"], ["--pi", "--claude"], ["--fx", "--toggle"], ["--fx", "--all"], ["--fx", "--pi"]] {
    let ran = invoke(root, source, ["check"] + flags, {})?
    xsh_test.same_int(flags.join(" "), ran.code, 2)?
  }
  Ok()
}

proc test_missing_fx_binary_is_gated_not_passed(root: Str, source: Path, base: Path) -> Result[Unit, Error] {
  let missing = fp"{base}/missing-fx"
  let ran = invoke(root, source, ["check", "--fx"], xsh_test.single("USR_FX_BINARY", missing.display()))?
  xsh_test.same_int("exit: " + ran.err, ran.code, 3)?
  let gate: Any = json.decode(ran.out)?.require(Map[Any])?.get("gate") ?? null
  xsh_test.has("gate", gate.require(Str)?, "FX 0.0.20")
}

proc test_wrong_fx_binary_is_gated_not_passed(root: Str, source: Path, base: Path) -> Result[Unit, Error] {
  let wrong = fp"{base}/wrong-fx"
  fp"{wrong}".write("not the pinned fx binary\n")?
  let ran = invoke(root, source, ["check", "--fx"], xsh_test.single("USR_FX_BINARY", wrong.display()))?
  xsh_test.same_int("exit: " + ran.err, ran.code, 3)?
  let gate: Any = json.decode(ran.out)?.require(Map[Any])?.get("gate") ?? null
  xsh_test.has("gate", gate.require(Str)?, "does not match pinned FX 0.0.20")
}

proc test_missing_runtime_is_gated_not_passed(root: Str, source: Path, base: Path) -> Result[Unit, Error] {
  let runtime = fp"{base}/runtime"
  runtime.mkdir(parents: true)?
  let ran = invoke(root, source, ["check", "--pi"], runtime_overlay(runtime))?
  xsh_test.same_int("exit: " + ran.err, ran.code, 3)?
  let gate: Any = json.decode(ran.out)?.require(Map[Any])?.get("gate") ?? null
  xsh_test.has("gate", gate.require(Str)?, "pi-codemode")
}

proc test_runtime_without_the_sdk_fails(root: Str, source: Path, base: Path) -> Result[Unit, Error] {
  if process.which("node") is Err(_) {
    print "SKIP runtime-without-the-sdk-fails: node is required"
    return Ok()
  }
  let runtime = fp"{base}/sdkless"
  fp"{runtime}/node_modules/@earendil-works/pi-codemode".mkdir(parents: true)?
  let ran = invoke(root, source, ["check", "--pi"], runtime_overlay(runtime))?
  xsh_test.same_int("exit: " + ran.out, ran.code, 1)?
  let report = json.decode(ran.out)?.require(Map[Any])?
  let seen: Any = report.get("runtime") ?? null
  xsh_test.same("runtime", seen.require(Str)?, runtime.display())?
  let detail: Any = report.get("detail") ?? null
  xsh_test.has("detail", detail.require(Str)?, "pi-coding-agent")
}

proc test_timeout_lets_the_test_clean_up_before_it_is_killed(base: Path) -> Result[Unit, Error] {
  let marker = fp"{base}/cleaned"
  let script = f"trap 'touch {marker}; exit 0' TERM; sleep 30 & wait"
  let timed_out = probe.bounded(["sh", "-c", script], {}, 1)?
  xsh_test.expect(timed_out == null, "the slow test timed out")?
  xsh_test.expect(marker.exists()?, "the test cleaned up on SIGTERM")?
  let finished = probe.bounded(["sh", "-c", "echo ok"], {}, 10)?
  guard let ran = finished else { return Err(xsh_test.TestError.Failed("the quick test timed out")) }
  xsh_test.same_int("quick exit", ran.code, 0)?
  xsh_test.same("quick output", ran.stdout, "ok\n")
}

proc test_usage_errors_exit_two(root: Str, source: Path) -> Result[Unit, Error] {
  for words in [[], ["check"], ["check", "--bogus"], ["check", "--native"], ["inventory", "x"], ["bogus"]] {
    let ran = invoke(root, source, words, {})?
    xsh_test.same_int(words.join(" "), ran.code, 2)?
    xsh_test.has("usage", ran.err, "probe")?
  }
  Ok()
}

proc test_inventory_reports_the_launchers(root: Str, source: Path) -> Result[Unit, Error] {
  let ran = invoke(root, source, ["inventory"], {})?
  xsh_test.same_int("exit: " + ran.err, ran.code, 0)?
  let facts = json.decode(ran.out)?.require(Map[Any])?
  let launchers: Any = facts.get("launchers") ?? null
  let table = launchers.require(Map[Any])?
  for name in ["claude", "claude-api", "claude-ds"] {
    xsh_test.expect(name in table, f"inventory lists {name}")?
  }
  let mode: Any = facts.get("toggle") ?? null
  xsh_test.expect(mode.require(Str)? in ["on", "off"], "inventory reports the toggle")
}

proc run_case(name: Str, root: Str) -> Result[Unit, Error] {
  let source = Path(root)
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let base = scratch.host_path()?
  match name {
    "pi-must-be-the-only-flag" => test_pi_must_be_the_only_flag(root, source)
    "missing-runtime-is-gated-not-passed" => test_missing_runtime_is_gated_not_passed(root, source, base)
    "runtime-without-the-sdk-fails" => test_runtime_without_the_sdk_fails(root, source, base)
    "missing-fx-binary-is-gated-not-passed" => test_missing_fx_binary_is_gated_not_passed(root, source, base)
    "wrong-fx-binary-is-gated-not-passed" => test_wrong_fx_binary_is_gated_not_passed(root, source, base)
    "timeout-lets-the-test-clean-up-before-it-is-killed" => test_timeout_lets_the_test_clean_up_before_it_is_killed(base)
    "usage-errors-exit-two" => test_usage_errors_exit_two(root, source)
    "inventory-reports-the-launchers" => test_inventory_reports_the_launchers(root, source)
    else => Err(xsh_test.TestError.Failed(f"unknown case: {name}"))
  }
}

const CASES = ["pi-must-be-the-only-flag", "missing-runtime-is-gated-not-passed", "runtime-without-the-sdk-fails",
  "missing-fx-binary-is-gated-not-passed", "wrong-fx-binary-is-gated-not-passed",
  "timeout-lets-the-test-clean-up-before-it-is-killed", "usage-errors-exit-two", "inventory-reports-the-launchers"]

let root = args[0]
let selected = if args.len() > 1 { args[1..] } else { CASES }
var failures = 0
for name in selected {
  if !rig.run_named(name, run_case(name, root)) { failures += 1 }
}
exit rig.finish(failures, selected.len())
