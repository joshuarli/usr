##! The process and FX ACP supervisors against recorded outcomes: receipts, native identity, error logs and event logs.
##!
##! FX_SUPERVISORS_RECORD=FILE writes what this checkout does to FILE instead of comparing; review the difference before you commit it.

use xsh_test

type Side = {root: Path, job: Path, output: Path, errors: Path, native: Path, events: Path, acp_log: Path, home: Path}
type Expected = {code: Int = 0, cancel: Bool = false}

const PROCESS = "process_supervisor.xsh"
const ACP = "fx_acp_supervisor.xsh"
const PROCESS_CASES = ["process-exit", "process-deadline", "process-cancel", "process-spawn", "process-secret", "process-supervision", "process-oversized", "process-exhausted"]
const ACP_CASES = [
  "acp-end-turn", "acp-max-tokens", "acp-max-turn", "acp-refusal", "acp-refused-step", "acp-unknown-stop", "acp-no-stop", "acp-stream-conflict", "acp-permission",
  "acp-policy", "acp-wrong-pin", "acp-crash", "acp-wrong-agent", "acp-session-error", "acp-bad-session", "acp-malformed", "acp-supervision", "acp-quota-refused",
  "acp-quota-kept", "acp-quota-error", "acp-quota-auxiliary", "acp-deadline", "acp-cancel", "acp-spawn", "acp-secret",
]
const WATCHER = "a-baselined-quota-failure-is-not-a-new-one"
const DETACHED = "a-detached-descendant-is-ended"
const OUTPUT_LIMIT = 1048576
const QUOTA_RECORD = r"""{"v":1,"seq":2,"ts":1798200000000,"kind":"item","turn":1,"type":"model_call","data":{"outcome":"failed","failure":"quota_exhausted","retry_after_s":600}}"""
const PIDS = rx"(\x22(?:child|supervisor)_pid\x22: ?)[1-9][0-9]*"
const STAMPS = rx"(\x22at\x22: ?)[0-9]+"
const WATCH_PROBE = r"""use fx_supervision as fx

let root = fp"{args[0]}"
let log = root / "session/log.jsonl"
let quota = "{\"v\":1,\"seq\":SEQ,\"ts\":STAMP,\"type\":\"model_call\",\"data\":{\"outcome\":\"failed\",\"failure\":\"quota_exhausted\",\"retry_after_s\":60}}\n"
let retry_line = "{\"v\":1,\"seq\":SEQ,\"ts\":STAMP,\"type\":\"model_call\",\"data\":{\"outcome\":\"failed\",\"failure\":\"rate_limited\",\"retry_after_s\":600}}\n"
let completed_line = "{\"v\":1,\"seq\":SEQ,\"ts\":STAMP,\"type\":\"model_call\",\"data\":{\"outcome\":\"completed\"}}\n"
log.parent().mkdir(parents: true)?
log.write(quota.replace("SEQ", with: "1").replace("STAMP", with: "1798000000000"))?
var watch = fx.exhaustion_watcher(fx.ExhaustionWatch(dir: root.display(), retry_after_seconds: 5))?
log.write(log.read_text()? + completed_line.replace("SEQ", with: "2").replace("STAMP", with: "1798100000000"))?
let running = fx.exhaustion_hit(watch)?
log.write(log.read_text()? + retry_line.replace("SEQ", with: "3").replace("STAMP", with: "1798100001000"))?
let single = fx.exhaustion_hit(running.watcher)?
let ended = fx.exhaustion_ended(single.watcher)?
log.write(log.read_text()? + completed_line.replace("SEQ", with: "4").replace("STAMP", with: "1798100002000"))?
let recovered = fx.exhaustion_hit(ended.watcher)?
log.write(log.read_text()? + retry_line.replace("SEQ", with: "5").replace("STAMP", with: "1798200000000"))?
let first = fx.exhaustion_hit(recovered.watcher)?
log.write(log.read_text()? + retry_line.replace("SEQ", with: "6").replace("STAMP", with: "1798200299999"))?
let almost = fx.exhaustion_hit(first.watcher)?
log.write(log.read_text()? + retry_line.replace("SEQ", with: "7").replace("STAMP", with: "1798200300000"))?
let confirmed = fx.exhaustion_hit(almost.watcher)?
log.write(log.read_text()? + quota.replace("SEQ", with: "8").replace("STAMP", with: "1798300000000"))?
let later = fx.exhaustion_hit(confirmed.watcher)?
print (json.encode([running.spent, single.spent, ended.spent, recovered.spent, first.spent, almost.spent, confirmed.spent, later.spent])?)
"""

let source = p".".resolve()?
let recorded = source / "tools/subagent-bridge/test/fx-supervisors-expected.json"
let recording = env.get("FX_SUPERVISORS_RECORD") ?? ""
let fixture = source / "tools/subagent-bridge/test/fx-acp-fixture.sh"
let modules = f"{source}/tools/subagent-bridge/src:{source}/tools/policy"
let scratch = fs.tempdir()?
defer { scratch.close()? }
let temp = scratch.host_path()?.resolve()?
let xsh = applet.current_exe()?

proc side(name: Str) -> Result[Side, Error] {
  let root = temp / name
  let home = root / "home"
  home.mkdir(parents: true)?
  let output = root / "out.json"
  Ok(Side(root:, job: root / "job.json", output:, errors: root / "err.log", native: fp"{output}.native.json", events: root / "events.ndjson", acp_log: root / "acp.log", home:))
}

proc process_job(at: Side, executable: Str, argv: List[Str], wall_ms: Int) -> Map[Any] {
  {nonce: "fixture", executable, args: argv, cwd: temp.display(), env: {PATH: "/usr/bin:/bin"}, wallMs: wall_ms, output: at.output.display(), errors: at.errors.display()}
}

proc acp_job(at: Side, mode: Str) -> Map[Any] {
  let quota = mode.starts_with("quota-")
  let home = at.home.display()
  let ran = if mode == "spawn" { "/absent/fx-nope" } else { fixture.display() }
  let argv: List[Str] = if mode == "spawn" { [] } else { [if mode == "secret" { "end-turn" } else { mode }, at.acp_log.display(), home] }
  var job = process_job(at, ran, argv, if quota { 15000 } else { 5000 })
  let provider = if mode.starts_with("gateway-") { "gateway" } else if mode.starts_with("go-") and mode != "go-other" { "opencode-go" } else { "fixture" }
  job["env"] = {PATH: "/usr/bin:/bin", HOME: home, FX_HOME: home, FIXTURE_PROVIDER: provider}
  job["prompt"] = "fixture task"
  job["acp_log"] = at.acp_log.display()
  job["events"] = at.events.display()
  job["fxHome"] = home
  job["selection"] = {provider, model: "fixture-model", effort: "high", runtimeVersion: "0.0.21"}
  job["ungated_tools"] = ["web_fetch"]
  job["approve_shell"] = false
  job["mcp_servers"] = []
  job["exhaustion"] = {dir: f"{home}/sessions/v2", retry_after_seconds: 10}
  job
}

proc started_supervisor(script: Str, at: Side) -> Command {
  let overlay: Map[Bytes] = {XSH_MODULE_PATH: bytes.from_text(modules), TMPDIR: bytes.from_text(temp.display())}
  process.command_argv(xsh, [xsh.display(), f"{source}/tools/subagent-bridge/src/{script}", at.job.display()], env: overlay)
}

proc cancelled(script: Str, at: Side) -> Result[Unit, Error] {
  let child = spawn started_supervisor(script, at)?
  defer { let _ = process.kill(child.pid, "KILL") }
  let deadline = time.monotonic()? + 10000000000
  while !at.native.exists()? {
    xsh_test.expect(process.wait_timeout([child], 20ms)? == null, "the supervisor ended before it published its native identity")?
    xsh_test.expect(time.monotonic()? < deadline, "the supervisor did not publish its native identity")?
  }
  process.kill(child.pid, "TERM")?
  xsh_test.expect(process.wait_timeout([child], 10s)? != null, "the cancelled supervisor did not stop")
}

# What a private file holds without what differs between runs: process IDs, times and the scratch path.
proc settled(location: Path, label: Str) -> Result[Str, Error] {
  let info = match fs.stat(location, follow_symlinks: false) {
    Ok(found) => found
    Err(_) => { return Ok("<absent>") }
  }
  return Ok(f"<{info.kind}>") when info.kind != "file"
  xsh_test.same_int(f"the mode of the {label}", info.mode.bit_and(0o777), 0o600)?
  let text = location.read_text()?.replace(temp.display(), with: "<scratch>")
  Ok(STAMPS.replace(PIDS.replace(text, with: r"""${1}0"""), with: r"""${1}0"""))
}

proc bounded(receipt: Str) -> Result[Str, Error] {
  let stdout = json.get(json.decode(receipt)?, ["stdout"], "").require(Str)?
  xsh_test.expect(stdout.byte_len() > 0 and stdout.byte_len() <= OUTPUT_LIMIT, f"the oversized output is outside the bound: {stdout.byte_len()} bytes")?
  Ok(receipt.replace(stdout, with: "<oversized>"))
}

proc observed(script: Str, job: Map[Any], at: Side, given: Expected) -> Result[Map[Str], Error] {
  at.job.write(json.encode(job)?, mode: 0o600)?
  if given.cancel {
    cancelled(script, at)?
  } else {
    let ran = process.capture(started_supervisor(script, at), max_output: 2000000)?
    xsh_test.expect(ran.status.exited() and ran.status.exit_code()? == given.code, f"the supervisor ended wrongly: {ran.stderr.decode_lossy()}")?
  }
  xsh_test.expect(!fp"{at.output}.tmp".exists()?, "a temporary receipt remains")?
  let receipt = settled(at.output, "receipt")?
  Ok({receipt, native: settled(at.native, "native identity")?, errors: settled(at.errors, "error log")?, events: settled(at.events, "event log")?})
}

proc process_case(name: Str) -> Result[Map[Str], Error] {
  let at = side(name)?
  match name {
    "process-exit" => observed(PROCESS, process_job(at, "/bin/sh", ["-c", "printf 'out\\n'; printf 'err\\n' >&2; exit 3"], 5000), at, Expected())
    "process-deadline" => observed(PROCESS, process_job(at, "/bin/sleep", ["30"], 300), at, Expected())
    "process-cancel" => observed(PROCESS, process_job(at, "/bin/sleep", ["30"], 5000), at, Expected(cancel: true))
    "process-spawn" => observed(PROCESS, process_job(at, "/absent/fx-nope", [], 1000), at, Expected())
    "process-secret" => {
      var job = process_job(at, "/bin/sh", ["-c", "exit 0"], 1000)
      job["env_files"] = {SECRET: f"{temp}/absent-secret"}
      observed(PROCESS, job, at, Expected(code: 1))
    }
    "process-supervision" => {
      at.native.mkdir()?
      observed(PROCESS, process_job(at, "/bin/sleep", ["30"], 5000), at, Expected())
    }
    "process-oversized" => {
      let flood = "BEGIN { for (i = 0; i < 11000; i++) printf \"" + "x".repeat(100)? + "\"; fflush(); while (1) {} }"
      var seen = observed(PROCESS, process_job(at, process.which("awk")?.display(), [flood], 3000), at, Expected())?
      seen["receipt"] = bounded(seen["receipt"])?
      Ok(seen)
    }
    "process-exhausted" => {
      let log = at.root / "exhaust/sessions/v2/s1/log.jsonl"
      log.parent().mkdir(parents: true)?
      var job = process_job(at, "/bin/sh", ["-c", f"sleep 1; printf '%s\\n' '{QUOTA_RECORD}' >> '{log}' && exec sleep 30"], 15000)
      job["exhaustion"] = {dir: log.parent().parent().display(), retry_after_seconds: 10}
      observed(PROCESS, job, at, Expected())
    }
    else => Err(xsh_test.TestError.Failed(f"unknown case: {name}"))
  }
}

proc acp_case(name: Str) -> Result[Map[Str], Error] {
  let at = side(name)?
  let mode = name["acp-".count_chars()..]
  var job = acp_job(at, mode)
  if mode == "supervision" { at.events.mkdir()? }
  if mode == "secret" { job["env_files"] = {SECRET: f"{temp}/absent-secret"} }
  observed(ACP, job, at, Expected(code: if mode == "secret" { 1 } else { 0 }, cancel: mode == "cancel"))
}

proc compared(name: Str, seen: Map[Str], wanted: Any) -> Result[Unit, Error] {
  xsh_test.expect(json.get(wanted, [name], null) != null, f"no recorded outcome for {name}")?
  for part in ["receipt", "native", "errors", "events"] {
    xsh_test.same(f"the {part}", seen[part], json.get(wanted, [name, part], "").require(Str)?)?
  }
  Ok()
}

proc watcher() -> Result[Unit, Error] {
  let probe = temp / "watch.xsh"
  probe.write(WATCH_PROBE)?
  let ran = xsh_test.exec([xsh.display(), probe.display(), (temp / "watched").display()], source, overlay: {XSH_MODULE_PATH: modules})?
  xsh_test.same_int(f"the watcher probe: {ran.err}", ran.code, 0)?
  xsh_test.same("only a persistent long retry or an explicit quota failure exhausts", ran.out.trim(), r"""[null,null,null,null,null,null,{"resets_at":"2026-12-25T12:15:00.000Z"},{"resets_at":"2026-12-26T15:47:40.000Z"}]""")
}

proc detached() -> Result[Unit, Error] {
  let at = side("detached")?
  let seen = observed(ACP, acp_job(at, "detached"), at, Expected())?
  let child = (at.home / "child").read_text()?.trim().parse_int()?
  xsh_test.same("the termination", json.get(json.decode(seen["receipt"])?, ["termination"], "").require(Str)?, "verified")?
  xsh_test.expect(!(process.list()? |> any { |entry| entry.pid == child and !entry.status.starts_with("Z") }), "the detached descendant survived")
}

proc go_expiry() -> Result[Unit, Error] {
  for mode in ["go-denied", "go-text", "go-tools", "go-other", "go-no-http", "go-ended", "gateway-text", "gateway-empty"] {
    let seen = acp_case(f"acp-{mode}")?
    let receipt = json.decode(seen["receipt"])?
    let expired = mode in ["go-ended", "gateway-empty"]
    xsh_test.same(mode, json.get(receipt, ["reason"], "").require(Str)?, if expired { "provider_stop" } else { "refusal" })?
    if expired {
      let expected = if mode == "go-ended" { "opencode-go subscription unavailable" } else { "HTTP 402 insufficient credits" }
      xsh_test.same(mode, json.get(receipt, ["provider_stop"], "").require(Str)?, expected)?
      xsh_test.same(mode, json.get(receipt, ["final_text"], "missing").require(Str)?, "")?
    }
  }
  Ok()
}

let wanted: Any = if recording == "" { json.read(recorded)? } else { null }
var outcomes: Map[Any] = {}
let cases = if args.len() > 0 { args } else { PROCESS_CASES + ACP_CASES + [WATCHER, DETACHED, "go-expiry"] }
var failures = 0
for name in cases {
  let outcome = if name == WATCHER { watcher() } else if name == DETACHED { detached() } else if name == "go-expiry" { go_expiry() } else {
    match if name.starts_with("acp-") { acp_case(name) } else { process_case(name) } {
      Ok(seen) => {
        outcomes[name] = seen
        if recording == "" { compared(name, seen, wanted) } else { Ok() }
      }
      Err(failure) => Err(failure)
    }
  }
  if !xsh_test.report(name, outcome) { failures += 1 }
}
exit 1 when failures > 0
if recording != "" { fp"{recording}".write(json.encode(outcomes, pretty: true)? + "\n")? }
print f"{cases.len()} cases passed"
