##! Code Mode qualification checks: read-only facts, the offline test groups, the agent-mail and todo pilots, the real interactive startup and the Pi runtime gate. Exit status 0 passed, 1 failed, 2 usage, 3 blocked on an environment or owner gate; a blocked check is never reported as passed.

use admission
use toggle

const GATED = 3
const PI_TIMEOUT = 300
const FX_TIMEOUT = 300
const TOOLS_TIMEOUT = 600
const USAGE = """    sh tools/code-mode/probe inventory           # read-only facts as JSON
    sh tools/code-mode/probe check --toggle      # toggle and launch-path behavior
    sh tools/code-mode/probe check --claude      # offline startup classification
    sh tools/code-mode/probe check --claude --native  # real interactive startup, no prompt sent
    sh tools/code-mode/probe check --tools       # agent-mail MCP and todo CLI pilots, loopback only
    sh tools/code-mode/probe check --pi          # Pi codemode in the installed runtime, loopback provider
    sh tools/code-mode/probe check --fx          # FX 0.0.21 native composition, pinned binary and loopback provider
    sh tools/code-mode/probe check --all         # every offline check except --pi and --fx, which need installed runtimes"""
const KNOWN_FLAGS = ["--toggle", "--claude", "--native", "--tools", "--pi", "--fx", "--all"]
const PI_CHECKS = [["codemode", "pi_codemode.xsh"], ["mail", "test_pi_mail.mjs"], ["subagents", "test_pi_subagents.mjs"], ["bench", "pi_bench_checks.xsh"]]
const MAIL_TEST = ["python3", "-m", "unittest", "discover", "-s", "tools/mail"]
const BRIDGE_TEST = ["sh", "tools/sync/run-xsh.sh", "test_xsh_bridges"]

## The outcome of one command bounded in time: its exit code (negative for a signal) and output.
export type Bounded = {code: Int, stdout: Str, stderr: Str}

## An exit status and the JSON report that goes with it.
export type Outcome = {status: Int, report: Any}

type Verdict = {ok: Bool, detail: Str}

type Launcher = {name: Str, route: Str, verdict: Str}

type FxAsset = {asset: Str, sha256: Str, binary_sha256: Str}
type FxRelease = {version: Str, tag: Str, source_revision: Str, targets: Map[FxAsset]}

const LAUNCHERS = [
  Launcher(name: "claude", route: "interactive native CLI through the harness shim", verdict: "supported surface"),
  Launcher(name: "claude-api", route: "print mode (claude -p) with an API key", verdict: "unsupported: Code Mode is interactive-only"),
  Launcher(name: "claude-ds", route: "DeepSeek through ANTHROPIC_BASE_URL", verdict: "unsupported: gateway or proxy"),
]

pure last_line(text: Str) -> Str {
  let lines = [line for line in text.trim().lines()]
  if lines.len() == 0 { "" } else { lines[lines.len() - 1] }
}

pure tail_chars(text: Str, count: Int) -> Str {
  let total = text.count_chars()
  if total <= count { text } else { text[total - count..] }
}

proc home() -> Result[Str, Error] {
  Ok(env.get("HOME")?)
}

proc scratch_overlay(root: Path) -> Result[Map[Str], Error] {
  var overlay: Map[Str] = {}
  let given = env.get("TMPDIR") ?? ""
  overlay["TMPDIR"] = if given == "" { fp"{root}/.work/tmp".display() } else { given }
  fp"{overlay["TMPDIR"]}".mkdir(parents: true)?
  Ok(overlay)
}

pure bytes_overlay(overlay: Map[Str]) -> Map[Bytes] {
  {key: bytes.from_text(value) for {key, value} in overlay}
}

## Runs argv in its own process group with overlay added to the environment. After seconds it gets SIGTERM, so a test can clean up, and SIGKILL 15 s later; null means it timed out.
export proc bounded(argv: List[Str], overlay: Map[Str], seconds: Int, cwd: Path = p".") -> Result[Bounded?, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let base = scratch.host_path()?
  let out = fp"{base}/stdout"
  let err = fp"{base}/stderr"
  let command = process.command_argv(argv[0], argv, cwd: cwd, env: bytes_overlay(overlay), stdin: p"/dev/null", stdout: out, stderr: err)
  let child = spawn command?
  let first = process.wait_timeout([child], time.seconds(seconds))?
  guard let finished = first else {
    let _ = process.kill_group(child.pid, "TERM")
    let second = process.wait_timeout([child], 15s)?
    if second == null {
      let _ = process.kill_group(child.pid, "KILL")
      let _ = process.wait_timeout([child], 15s)?
    }
    return Ok(null)
  }
  let code = if finished.status.signaled() { 0 - finished.status.signal_number()? } else { finished.status.exit_code()? }
  Ok(Bounded(code: code, stdout: out.read_text()?, stderr: err.read_text()?))
}

proc settled(argv: List[Str], overlay: Map[Str], seconds: Int, cwd: Path) -> Result[Bounded, Error] {
  let ran = bounded(argv, overlay, seconds, cwd: cwd)?
  Ok(ran ?? Bounded(code: 124, stdout: "", stderr: f"exceeded {seconds} s"))
}

pure report_line(ran: Bounded) -> Str {
  last_line(if ran.stderr.trim() != "" { ran.stderr } else { ran.stdout })
}

proc group_check(root: Path, name: Str) -> Result[Verdict, Error] {
  let overlay = scratch_overlay(root)?
  let ran = settled(["sh", f"{root}/tools/code-mode/tests/test.sh", name], overlay, TOOLS_TIMEOUT, root)?
  Ok(Verdict(ok: ran.code == 0, detail: last_line(if ran.code != 0 and ran.stderr.trim() != "" { ran.stderr } else { ran.stdout })))
}

proc check_tools(root: Path) -> Result[Verdict, Error] {
  let overlay = scratch_overlay(root)?
  let mail = settled(MAIL_TEST, overlay, TOOLS_TIMEOUT, root)?
  let registration = settled(BRIDGE_TEST, overlay, TOOLS_TIMEOUT, root)?
  let todo = group_check(root, "tools")?
  let registration_detail = report_line(registration)
  let registration_ok = registration.code == 0 and registration_detail.ends_with(" cases passed")
  let shown = if registration_detail == "" { "no result" } else { registration_detail }
  Ok(Verdict(ok: mail.code == 0 and registration_ok and todo.ok, detail: f"agent-mail MCP {last_line(mail.stderr)}; registration {shown}; todo journey {todo.detail}"))
}

proc pi_check_argv(root: Path, script: Str, node: Path, runtime: Path) -> Result[List[Str], Error] {
  let file = f"{root}/tools/code-mode/{script}"
  return Ok([node.display(), file, runtime.display()]) when script.ends_with(".mjs")
  guard let target = fx_target()? else { return Err(admission.ProbeError.Stuck("no XSH runtime for this host")) }
  Ok(["sh", f"{root}/bootstrap/xsh-run", xsh_triple(target), f"{root}/bootstrap/xsh-runtime.lock", file, runtime.display(), root.display()])
}

proc check_pi(root: Path) -> Result[Outcome, Error] {
  let given = env.get("USR_PI_RUNTIME_DIR") ?? ""
  let runtime = if given == "" { fp"{home()?}/.local/share/pi-runtime/current" } else { Path(given) }
  let located = process.which("node")
  let installed = fp"{runtime}/node_modules/@earendil-works/pi-codemode".is_dir() ?? false
  if !installed {
    return Ok(Outcome(status: GATED, report: {gate: f"no Pi runtime with pi-codemode at {runtime}; run sh sync tools pi or set USR_PI_RUNTIME_DIR"}))
  }
  let node = match located {
    Ok(found) => found
    Err(_) => { return Ok(Outcome(status: GATED, report: {gate: "node is not on PATH"})) }
  }
  var overlay = scratch_overlay(root)?
  overlay["XSH_MODULE_PATH"] = f"{root}/dotfiles:{root}/tools/sync:{root}/tools/pi:{root}/tools/code-mode/bench"
  var reports: Map[Any] = {}
  for check in PI_CHECKS {
    let script = check[1]
    let ran = bounded(pi_check_argv(root, script, node, runtime)?, overlay, PI_TIMEOUT)?
    guard let result = ran else {
      return Ok(Outcome(status: 1, report: {runtime: runtime.display(), check: check[0], detail: f"{script} exceeded {PI_TIMEOUT} s"}))
    }
    let lines = result.stdout.trim().lines()
    if result.code != 0 or lines.len() == 0 {
      return Ok(Outcome(status: 1, report: {runtime: runtime.display(), check: check[0], detail: tail_chars((result.stdout + result.stderr).trim(), 4000)}))
    }
    let last = lines[lines.len() - 1]
    match json.decode(last) {
      Ok(value) => { reports[check[0]] = value }
      Err(_) => {
        return Ok(Outcome(status: 1, report: {runtime: runtime.display(), check: check[0], detail: f"unparseable report: {last[0..400]}"}))
      }
    }
  }
  reports["runtime"] = runtime.display()
  Ok(Outcome(status: 0, report: reports))
}

proc fx_target() -> Result[Str?, Error] {
  let kernel = (run.text uname -s).trim()
  let machine = (run.text uname -m).trim()
  match [kernel, machine] {
    ["Darwin", "arm64"] => Ok("darwin-arm64")
    ["Linux", "x86_64"] => Ok("linux-x64")
    ["Linux", "aarch64"] => Ok("linux-arm64")
    else => Ok(null)
  }
}

proc xsh_triple(target: Str) -> Str {
  match target {
    "darwin-arm64" => "aarch64-apple-darwin"
    "linux-x64" => "x86_64-unknown-linux-musl"
    "linux-arm64" => "aarch64-unknown-linux-musl"
    else => ""
  }
}

proc check_fx(root: Path) -> Result[Outcome, Error] {
  let target_option = fx_target()?
  guard let target = target_option else {
    return Ok(Outcome(status: GATED, report: {gate: "no pinned FX artifact for this host"}))
  }
  let triple = xsh_triple(target)
  if triple == "" {
    return Ok(Outcome(status: GATED, report: {gate: f"no XSH runtime target for {target}"}))
  }
  let release = json.decode(fp"{root}/tools/subagent-bridge/experiment/fx/pin.json".read_text()?)?.require(FxRelease)?
  let pin = match release.targets.get(target) {
    Ok(value) => value
    Err(_) => { return Ok(Outcome(status: GATED, report: {gate: f"no pinned FX {release.version} artifact for {target}"})) }
  }
  let override = env.get("USR_FX_BINARY") ?? ""
  let candidates: List[Str] = if override != "" {
    [override]
  } else {
    [fp"{home()?}/.local/bin/fx".display(), fp"{root}/.work/tmp/fx-spike/{target}/installed-home/.local/bin/fx".display()]
  }
  var chosen: Str? = null
  var checked: List[Str] = []
  for candidate in candidates {
    let path = Path(candidate)
    if path.exists() ?? false {
      let digest = hash.sha256(path)?.hex()
      if digest == pin.binary_sha256 {
        chosen = path.resolve()?.display()
      } else {
        checked = checked.push(f"{candidate} sha256={digest}")
      }
    } else {
      checked = checked.push(f"{candidate} missing")
    }
  }
  guard let binary = chosen else {
    let gate = if override != "" {
      f"USR_FX_BINARY does not match pinned FX {release.version} binary sha256 {pin.binary_sha256}: {checked.join("; ")}"
    } else {
      f"no pinned FX {release.version} binary for {target} matched sha256 {pin.binary_sha256} ({checked.join("; ")}); run: TMPDIR=\"$PWD/.work/tmp\" node tools/subagent-bridge/experiment/fx/spike.mjs --setup"
    }
    return Ok(Outcome(status: GATED, report: {gate: gate, version: release.version, tag: release.tag, target: target, expected_sha256: pin.binary_sha256}))
  }
  var overlay = scratch_overlay(root)?
  let inherited = env.get("XSH_MODULE_PATH") ?? ""
  let bench = f"{root}/tools/code-mode/bench"
  overlay["XSH_MODULE_PATH"] = if inherited == "" { bench } else { inherited + ":" + bench }
  let ran = bounded(["sh", f"{root}/bootstrap/xsh-run", triple, f"{root}/bootstrap/xsh-runtime.lock",
    f"{root}/tools/code-mode/fx_checks.xsh", binary, root.display()], overlay, FX_TIMEOUT, cwd: root)?
  guard let result = ran else {
    return Ok(Outcome(status: 1, report: {check: "fx", binary: binary, detail: f"fx_checks.xsh exceeded {FX_TIMEOUT} s"}))
  }
  let lines = result.stdout.trim().lines()
  if lines.len() > 0 {
    let last = lines[lines.len() - 1]
    match json.decode(last) {
      Ok(value) => { return Ok(Outcome(status: if result.code == 0 { 0 } else { 1 }, report: value)) }
      Err(_) => {}
    }
  }
  Ok(Outcome(status: 1, report: {check: "fx", binary: binary, exit: result.code,
    detail: tail_chars((result.stdout + result.stderr).trim(), 4000)}))
}

proc check_native(root: Path) -> Result[Outcome, Error] {
  let shim = fp"{home()?}/.local/lib/harness-shims/claude"
  if !(fs.access(shim, execute: true) ?? false) {
    return Ok(Outcome(status: GATED, report: {gate: f"{shim} is not installed"}))
  }
  var overlay: Map[Str] = {}
  overlay[toggle.VARIABLE] = "1"
  overlay["TERM"] = "xterm-256color"
  let argv = admission.scrubbed([shim.display()])?
  let probed = admission.probe(argv, root, overlay)?
  let result = probed.admission
  var report: Map[Any] = {}
  report["state"] = admission.label(result.state)
  report["detail"] = result.detail
  report["seconds"] = result.seconds
  if result.state == .On { return Ok(Outcome(status: 0, report: report)) }
  if result.state == .NeedsConfirmation {
    report["gate"] = "owner: start `CLAUDE_CODE_EXPERIMENTAL_CODE_MODE=1 claude` once in a terminal and choose 'Yes, turn on Code Mode', then rerun this check"
    return Ok(Outcome(status: GATED, report: report))
  }
  if result.state == .Restart or result.state == .Declined {
    report["gate"] = "owner: start Claude again with Code Mode requested"
    return Ok(Outcome(status: GATED, report: report))
  }
  Ok(Outcome(status: 1, report: report))
}

proc inventory(root: Path) -> Result[Any, Error] {
  let text = fp"{root}/{toggle.SETTINGS}".read_text()?
  let top = json.decode(text)?.require(Map[Any])?
  let binary = fp"{home()?}/.local/bin/claude"
  var version: Any = null
  if fs.access(binary, execute: true) ?? false {
    let ran = run.capture --text --timeout=30s $binary --version
    if !ran.status.ok {
      return Err(admission.ProbeError.Stuck(f"{binary} --version exited {ran.status.exit_code()?}: {ran.stderr.trim()}"))
    }
    version = ran.stdout.trim()
  }
  let variables: Any = top.get("env") ?? null
  var env_map: Map[Any] = {}
  match variables.require(Map[Any]) {
    Ok(found) => { env_map = found }
    Err(_) => {}
  }
  let permissions: Any = top.get("permissions") ?? null
  let default_mode: Any = match permissions.require(Map[Any]) {
    Ok(found) => found.get("defaultMode") ?? null
    Err(_) => { null }
  }
  var launchers: Map[Any] = {}
  for launcher in LAUNCHERS {
    var entry: Map[Any] = {}
    entry["route"] = launcher.route
    entry["code_mode"] = launcher.verdict
    launchers[launcher.name] = entry
  }
  var facts: Map[Any] = {}
  facts["claude_version"] = version
  facts["native_binary"] = if binary.exists() ?? false { binary.resolve()?.display() } else { null }
  facts["toggle"] = if toggle.enabled(text)? { "on" } else { "off" }
  facts["model"] = top.get("model") ?? null
  facts["permission_mode"] = default_mode
  facts["telemetry_disabled"] = (env_map.get("DISABLE_TELEMETRY") ?? null) == "1"
  facts["api_key_helper"] = "apiKeyHelper" in top
  facts["launchers"] = launchers
  Ok(facts)
}

pure same_flags(flags: List[Str], wanted: List[Str]) -> Bool {
  let left = flags |> sort()
  let right = wanted |> sort()
  left == right
}

proc usage_failure(message: Str) -> Int {
  eprint $message
  2
}

proc run_checks(flags: List[Str], root: Path) -> Result[Int, Error] {
  if "--pi" in flags {
    let outcome = check_pi(root)?
    print (json.encode(outcome.report)?)
    return Ok(outcome.status)
  }
  if "--fx" in flags {
    let outcome = check_fx(root)?
    print (json.encode(outcome.report)?)
    return Ok(outcome.status)
  }
  if "--native" in flags {
    let outcome = check_native(root)?
    print (json.encode(outcome.report)?)
    return Ok(outcome.status)
  }
  let selected = if "--all" in flags { ["--toggle", "--claude", "--tools"] } else { flags }
  var results: Map[Any] = {}
  var passed = true
  if "--toggle" in selected {
    let verdict = group_check(root, "toggle")?
    results["toggle"] = {ok: verdict.ok, detail: verdict.detail}
    if !verdict.ok { passed = false }
  }
  if "--claude" in selected {
    let verdict = group_check(root, "admission")?
    results["claude"] = {ok: verdict.ok, detail: verdict.detail, native: "run check --claude --native"}
    if !verdict.ok { passed = false }
  }
  if "--tools" in selected {
    let verdict = check_tools(root)?
    results["tools"] = {ok: verdict.ok, detail: verdict.detail}
    if !verdict.ok { passed = false }
  }
  print (json.encode(results, pretty: true)?)
  Ok(if passed { 0 } else { 1 })
}

## Runs the probe command line against the checkout at root and returns its exit status.
export proc run_cli(argv: List[Str], root: Path) -> Result[Int, Error] {
  if argv == ["inventory"] {
    print (json.encode(inventory(root)?, pretty: true)?)
    return Ok(0)
  }
  if argv.len() == 0 or argv[0] != "check" {
    return Ok(usage_failure(USAGE))
  }
  let flags = argv[1..] |> unique-by .
  var unknown = false
  for flag in flags { if flag not in KNOWN_FLAGS { unknown = true } }
  let bad = flags.len() == 0 or unknown or ("--native" in flags and !same_flags(flags, ["--claude", "--native"])) or ("--pi" in flags and !same_flags(flags, ["--pi"])) or ("--fx" in flags and !same_flags(flags, ["--fx"]))
  if bad {
    return Ok(usage_failure("usage: probe check --toggle | --claude [--native] | --tools | --pi | --fx | --all"))
  }
  run_checks(flags, root)
}
