##! Tests for the XFX Code Mode fixture and checks: MCP protocol negotiation, artifact verification, the typed-policy toolbox switch, the seven deterministic checks passing and failing independently, and the four-arm replay on the pinned artifact when XFX_REAL_ARTIFACT is set.

use fx_harness
use policy_data as data
use rig
use xsh_test
use xfx_harness
use xfx_profiles

const CHECK_IDS = ["hook-sees-toolbox", "session-observation", "shell-mcp-filter", "toolbox-bounded-result",
  "toolbox-discovery", "toolbox-permissions", "xsh-cli-composition"]
const CASES = ["mcp-fixture-protocols", "artifact-rejects-wrong-archive", "xfx-bench-options", "toolbox-policy-toggle"]
const REAL_CASES = ["xfx-checks-pass-and-fail", "xfx-bench-four-arm", "xfx-toolbox-policy-toggle"]
const BENCH_ARMS = ["pi-conventional", "pi-hybrid", "xfx-conventional", "xfx-shell-composed"]
const XFX_ALL_PROFILES = ["expert", "gateway", "interactive", "mechanic", "openrouter", "scout", "subscription", "worker"]
const XFX_WRITER_PROFILES = ["mechanic", "worker", "expert", "gateway", "openrouter", "subscription"]
const XFX_DELEGATING_PROFILES = ["mechanic", "worker", "expert"]
const XFX_WRITER_TOOLS = ["read_file", "write_file", "edit_file", "shell"]
const XFX_NATIVE_WRITER_TOOLS = ["read_file", "write_file", "edit_file", "shell", "subagent"]
const XFX_INTERACTIVE_TOOLS = ["read_file", "write_file", "edit_file", "shell", "toolbox", "subagent"]

proc host_triple() -> Result[Str, Error] {
  let kernel = (run.text uname -s).trim()
  let machine = (run.text uname -m).trim()
  match [kernel, machine] {
    ["Darwin", "arm64"] => Ok("aarch64-apple-darwin")
    ["Linux", "x86_64"] => Ok("x86_64-unknown-linux-musl")
    ["Linux", "aarch64"] => Ok("aarch64-unknown-linux-musl")
    ["Linux", "arm64"] => Ok("aarch64-unknown-linux-musl")
    else => Err(xsh_test.TestError.Failed(f"unsupported host: {kernel} {machine}"))
  }
}

proc last_json_line(text: Str) -> Result[Map[Any], Error] {
  var last = ""
  for line in text.lines() {
    if line.trim() != "" {
      last = line.trim()
    }
  }
  Ok(json.decode(last)?.require(Map[Any])?)
}

proc get_any(table: Map[Any], key: Str) -> Any {
  match table.get(key) {
    Ok(value) => value
    Err(_) => null
  }
}

proc as_map(value: Any) -> Map[Any] {
  match value.require(Map[Any]) {
    Ok(table) => table
    Err(_) => {
      let empty: Map[Any] = {}
      empty
    }
  }
}

proc as_list(value: Any) -> List[Any] {
  match value.require(List[Any]) {
    Ok(items) => items
    Err(_) => {
      let empty: List[Any] = []
      empty
    }
  }
}

proc text_of(value: Any) -> Str {
  match value.require(Str) {
    Ok(text) => text
    Err(_) => ""
  }
}

proc int_of(value: Any) -> Int {
  match value.require(Int) {
    Ok(number) => number
    Err(_) => 0
  }
}

proc bool_of(value: Any) -> Bool {
  value == true
}

proc string_list(value: Any) -> List[Str] {
  var texts: List[Str] = []
  for item in as_list(value) {
    texts = texts.push(text_of(item))
  }
  texts
}

proc run_code_mode(root: Str, script: Str, script_args: List[Str], overlay: Map[Str], limit: Duration) -> Result[xsh_test.Run, Error] {
  let triple = host_triple()?
  xsh_test.exec(["/bin/sh", f"{root}/bootstrap/xsh-run", triple, f"{root}/bootstrap/xsh-runtime.lock",
    f"{root}/{script}"] + script_args, Path(root), overlay: overlay, limit: limit)
}

proc test_mcp_fixture_protocols(root: Str) -> Result[Unit, Error] {
  let scratch = fs.tempdir()?
  defer { let _ = scratch.close() }
  let base = scratch.host_path()?
  let ws = base / "ws"
  ws.mkdir(parents: true)?
  let log = base / "log.jsonl"
  var overlay: Map[Str] = {}
  overlay["FX_FIXTURE_MCP_LOG"] = log.display()
  overlay["FX_FIXTURE_WORKSPACE"] = ws.display()
  let input = "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{}}\n" +
    "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2025-11-25\"}}\n"
  let actual = xsh_test.exec(["/bin/sh", f"{root}/bootstrap/xsh-run", host_triple()?,
    f"{root}/bootstrap/xsh-runtime.lock", f"{root}/tools/code-mode/bench/fx_mcp_fixture.xsh"], Path(root),
    overlay: overlay, input: input, limit: 30s)?
  xsh_test.same_int("fixture exit: " + actual.err, actual.code, 0)?
  let lines = [line for line in actual.out.lines() if line.trim() != ""]
  xsh_test.same_int("response count", lines.len(), 2)?
  let first = as_map(get_any(as_map(json.decode(lines[0])?), "result"))
  let second = as_map(get_any(as_map(json.decode(lines[1])?), "result"))
  xsh_test.same("legacy protocol", text_of(get_any(first, "protocolVersion")), "2025-03-26")?
  xsh_test.same("xfx protocol", text_of(get_any(second, "protocolVersion")), "2025-11-25")?
  xsh_test.same("server name", text_of(get_any(as_map(get_any(first, "serverInfo")), "name")), "code-mode-fixture")?
  xsh_test.same("instructions", text_of(get_any(first, "instructions")), "Filter tool data in the shell before returning to the model.")?
  Ok()
}

proc test_artifact_rejects_wrong_archive(root: Str) -> Result[Unit, Error] {
  let scratch = fs.tempdir()?
  defer { let _ = scratch.close() }
  let base = scratch.host_path()?
  let fake = base / "xfx-darwin-arm64.tar.xz"
  fake.write("not the pinned archive\n")?
  let rejected = xfx_harness.extract_artifact(fake.display(), base / "dest")
  match rejected {
    Ok(_) => return Err(xsh_test.TestError.Failed("a wrong archive was accepted"))
    Err(failure) => { xsh_test.has("d", failure.message, "does not match pin") }
  }
  let missing = xfx_harness.extract_artifact(f"{base}/missing.tar.xz", base / "dest")
  match missing {
    Ok(_) => return Err(xsh_test.TestError.Failed("a missing archive was accepted"))
    Err(failure) => { xsh_test.has("missing", failure.message, "missing") }
  }
  let fake_binary = base / "xfx"
  xsh_test.write_exec(fake_binary, "#!/bin/sh\necho 0.0.20\n")?
  let refused = xfx_harness.create_harness(fake_binary.display(), base)
  match refused {
    Ok(_) => return Err(xsh_test.TestError.Failed("a wrong XFX version was accepted"))
    Err(failure) => { xsh_test.has("version", failure.message, "expected 0.0.21") }
  }
  let _ = root
  Ok()
}

proc test_xfx_bench_options(root: Str) -> Result[Unit, Error] {
  let scratch = fs.tempdir()?
  defer { let _ = scratch.close() }
  let base = scratch.host_path()?
  let fake_runtime = base / "pi-runtime"
  fp"{fake_runtime}/node_modules/@earendil-works/pi-coding-agent/dist".mkdir(parents: true)?
  fp"{fake_runtime}/node_modules/@earendil-works/pi-coding-agent/dist/index.js".write("")?
  let full_modules = f"{root}/dotfiles:{root}/tools/sync:{root}/tools/pi:{root}/tools/code-mode/bench:{root}/tools/code-mode/src"
  let overlay: Map[Str] = {XSH_MODULE_PATH: full_modules}
  let help = run_code_mode(root, "tools/code-mode/bench/xfx_bench.xsh", ["--help"], overlay, 30s)?
  xsh_test.same_int("help exit", help.code, 0)?
  xsh_test.has("help", help.out, "usage: xfx_bench.xsh")
  let cases = [
    {label: "unknown option", args: ["--bogus"], expected: "unknown option"},
    {label: "reps not a multiple", args: [f"{base}/missing-xfx", "--reps", "3"], expected: "multiple of the arm count"},
    {label: "missing binary", args: [f"{base}/missing-xfx", "--pi-runtime", fake_runtime.display(), "--reps", "4"], expected: "XFX binary is missing"},
    {label: "unknown workload", args: [f"{base}/missing-xfx", "--pi-runtime", fake_runtime.display(), "--reps", "4", "--only", "nope"], expected: "unknown workload nope"},
  ]
  for item in cases {
    let ran = run_code_mode(root, "tools/code-mode/bench/xfx_bench.xsh", item.args, overlay, 30s)?
    xsh_test.same_int(item.label + " exit: " + ran.err, ran.code, 2)?
    xsh_test.has(item.label, ran.err, item.expected)
  }
  Ok()
}

proc check_evidence(report: Map[Any]) -> Result[Unit, Error] {
  xsh_test.same("mode", text_of(get_any(report, "mode")), "deterministic-loopback")?
  xsh_test.expect(!bool_of(get_any(report, "live")), "live must be false")?
  xsh_test.expect(bool_of(get_any(report, "ok")), "report ok")?
  let summary = as_map(get_any(report, "summary"))
  xsh_test.same_int("summary total", int_of(get_any(summary, "total")), 7)?
  xsh_test.same_int("summary passed", int_of(get_any(summary, "passed")), 7)?
  xsh_test.same_int("summary failed", as_list(get_any(summary, "failed")).len(), 0)?
  let checks = as_map(get_any(report, "checks"))
  let ids = [text_of(key) for {key, value: _} in checks] |> sort()
  xsh_test.same("check ids", ids.join(","), CHECK_IDS.join(","))?
  for id in CHECK_IDS {
    let entry = as_map(get_any(checks, id))
    xsh_test.expect(bool_of(get_any(entry, "ok")), f"{id}: expected ok")?
  }
  let discovery = as_map(get_any(checks, "toolbox-discovery"))
  xsh_test.expect(bool_of(get_any(discovery, "toolboxMenuHasFixtureServer")), "menu lists fixture")?
  xsh_test.same("discovery run result", text_of(get_any(discovery, "runResult")), "toolbox-ok")?
  xsh_test.same_int("discovery requests", int_of(get_any(discovery, "requests")), 5)?
  let filter = as_map(get_any(checks, "shell-mcp-filter"))
  xsh_test.same_int("raw bytes", int_of(get_any(filter, "rawMcpResultBytes")), 6118)?
  xsh_test.same("filtered output", text_of(get_any(filter, "filteredOutput")), "{\"total\":40,\"kept\":6}")?
  xsh_test.same("filter calls", string_list(get_any(filter, "serverCallNames")).join(","), "data")?
  let compose = as_map(get_any(checks, "xsh-cli-composition"))
  xsh_test.same("compose output", text_of(get_any(compose, "output")), "{\"exit_code\":0,\"total\":50,\"kept\":8}")?
  xsh_test.expect(bool_of(get_any(compose, "xshCli")), "capture CLI invoked")?
  let permissions = as_map(get_any(checks, "toolbox-permissions"))
  xsh_test.same_int("denied touch calls", int_of(get_any(permissions, "serverTouchCalls")), 0)?
  xsh_test.expect(!bool_of(get_any(permissions, "markerCreated")), "no marker created")?
  xsh_test.same("denied statuses", string_list(get_any(permissions, "toolCallStatuses")).join(","), "error,error,error")?
  let bounded = as_map(get_any(checks, "toolbox-bounded-result"))
  xsh_test.expect(int_of(get_any(bounded, "rawMcpResultBytes")) > 30000, "large MCP result recorded")?
  xsh_test.same_int("bounded toolbox message", int_of(get_any(bounded, "toolMessageBytes")), 24576)?
  xsh_test.expect(int_of(get_any(bounded, "receiptResultBytes")) <= 24576, "receipt result bounded")?
  let hooks = as_map(get_any(checks, "hook-sees-toolbox"))
  xsh_test.same_int("hook events", int_of(get_any(hooks, "hookEvents")), 2)?
  xsh_test.same("hook names", string_list(get_any(hooks, "hookToolNames")).join(","), "toolbox,toolbox")?
  xsh_test.same("hook queries", string_list(get_any(hooks, "hookQueries")).join(","), "echo,blocked")?
  xsh_test.same("hook statuses", string_list(get_any(hooks, "toolCallStatuses")).join(","), "success,error")?
  let observation = as_map(get_any(checks, "session-observation"))
  xsh_test.same("observe schema", text_of(get_any(observation, "observeSchema")), "session.observe/v1")?
  xsh_test.same("observe producer", text_of(get_any(as_map(get_any(observation, "observeProducer")), "harness")), "xfx")?
  xsh_test.expect("toolbox" in string_list(get_any(observation, "observeToolNames")), "observed toolbox calls")?
  xsh_test.same("observe result", text_of(get_any(observation, "observeResult")), "toolbox-ok")?
  xsh_test.expect("toolbox" in string_list(get_any(observation, "consumerToolNames")), "session-inspect toolbox calls")?
  xsh_test.expect(bool_of(get_any(observation, "consumerResult")), "session-inspect toolbox result")?
  Ok()
}

proc test_xfx_checks_pass_and_fail(root: Str) -> Result[Unit, Error] {
  let artifact_path = env.get("XFX_REAL_ARTIFACT") ?? ""
  xsh_test.expect(artifact_path != "", "XFX_REAL_ARTIFACT is not set")?
  let scratch = fs.tempdir()?
  defer { let _ = scratch.close() }
  let base = scratch.host_path()?
  let artifact = xfx_harness.extract_artifact(artifact_path, base / "xfx-artifact")?
  let overlay: Map[Str] = {XSH_MODULE_PATH: f"{root}/tools/code-mode/bench"}
  let passed = run_code_mode(root, "tools/code-mode/xfx_checks.xsh", [artifact.binary, root], overlay, 180s)?
  xsh_test.same_int("passing exit: " + passed.err, passed.code, 0)?
  let report = last_json_line(passed.out)?
  check_evidence(report)?
  let broken = base / "broken-root"
  broken.mkdir(parents: true)?
  let failed = run_code_mode(root, "tools/code-mode/xfx_checks.xsh", [artifact.binary, broken.display()], overlay, 180s)?
  xsh_test.same_int("failing exit", failed.code, 1)?
  let failed_report = last_json_line(failed.out)?
  xsh_test.expect(!bool_of(get_any(failed_report, "ok")), "failing report ok must be false")?
  let summary = as_map(get_any(failed_report, "summary"))
  xsh_test.same_int("failing passed", int_of(get_any(summary, "passed")), 5)?
  xsh_test.same_int("failing total", int_of(get_any(summary, "total")), 7)?
  let failed_ids = string_list(get_any(summary, "failed"))
  xsh_test.same("failing ids", failed_ids.join(","), "xsh-cli-composition,session-observation")?
  let checks = as_map(get_any(failed_report, "checks"))
  let ids = [text_of(key) for {key, value: _} in checks] |> sort()
  xsh_test.same("failing keeps all checks", ids.join(","), CHECK_IDS.join(","))?
  for id in failed_ids {
    xsh_test.expect(!bool_of(get_any(as_map(get_any(checks, id)), "ok")), f"{id}: expected failure")?
  }
  Ok()
}

proc test_xfx_bench_four_arm(root: Str) -> Result[Unit, Error] {
  let artifact_path = env.get("XFX_REAL_ARTIFACT") ?? ""
  xsh_test.expect(artifact_path != "", "XFX_REAL_ARTIFACT is not set")?
  let home = env.get("HOME") ?? ""
  let runtime_text = if (env.get("USR_PI_RUNTIME_DIR") ?? "") != "" {
    env.get("USR_PI_RUNTIME_DIR") ?? ""
  } else {
    f"{home}/.local/share/pi-runtime/current"
  }
  let runtime = fp"{runtime_text}"
  let sdk = fp"{runtime}/node_modules/@earendil-works/pi-coding-agent/dist/index.js"
  if !(sdk.exists() ?? false) {
    print "SKIP xfx-bench-four-arm: Pi runtime is required"
    return Ok(())
  }
  let scratch = fs.tempdir()?
  defer { let _ = scratch.close() }
  let base = scratch.host_path()?
  let artifact = xfx_harness.extract_artifact(artifact_path, base / "xfx-artifact")?
  let overlay: Map[Str] = {XSH_MODULE_PATH: f"{root}/dotfiles:{root}/tools/sync:{root}/tools/pi:{root}/tools/code-mode/bench:{root}/tools/code-mode/src"}
  let ran = run_code_mode(root, "tools/code-mode/bench/xfx_bench.xsh",
    [artifact.binary, "--pi-runtime", runtime.display(), "--reps", "4", "--only", "control", "--raw"], overlay, 300s)?
  xsh_test.same_int("bench exit: " + ran.err, ran.code, 0)?
  let report = last_json_line(ran.out)?
  xsh_test.expect(bool_of(get_any(report, "ok")), "bench report ok")?
  xsh_test.same("benchmark", text_of(get_any(report, "benchmark")), "xfx-code-mode-four-arm-replay")?
  xsh_test.same_int("reps", int_of(get_any(report, "reps")), 4)?
  xsh_test.same_int("trials", int_of(get_any(report, "trials")), 16)?
  xsh_test.expect(!bool_of(get_any(as_map(get_any(report, "live")), "ran")), "live must not run")?
  let arms = as_map(get_any(report, "arms"))
  let arm_names = [text_of(key) for {key, value: _} in arms] |> sort()
  xsh_test.same("arms", arm_names.join(","), (BENCH_ARMS |> sort()).join(","))?
  let all_cells = as_map(get_any(report, "cells"))
  let control_cells = as_map(get_any(all_cells, "control"))
  for arm in BENCH_ARMS {
    let cell = as_map(get_any(control_cells, arm))
    xsh_test.same_int(arm + " trials", int_of(get_any(cell, "n")), 4)?
  }
  let raw = as_list(get_any(report, "raw"))
  xsh_test.same_int("raw trials", raw.len(), 16)?
  var counts: Map[Any] = {}
  for trial in raw {
    let entry = as_map(trial)
    let trial_arm = text_of(get_any(entry, "arm"))
    xsh_test.expect(bool_of(get_any(entry, "valid")), f"invalid trial: {trial_arm}")?
    let arm = text_of(get_any(entry, "arm"))
    counts[arm] = int_of(get_any(counts, arm)) + 1
  }
  for arm in BENCH_ARMS {
    xsh_test.same_int(arm + " raw count", int_of(get_any(counts, arm)), 4)?
  }
  Ok()
}

proc xfx_pins() -> Result[data.Pins, Error] {
  let switches = [data.SwitchState(id: id, on: true) for id in data.SWITCHES]
  Ok(data.policy_for(switches, data.ROUTE_IDS).pins)
}

proc rendered_settings(pins: data.Pins, name: Str) -> Result[Map[Any], Error] {
  Ok(json.decode(xfx_profiles.settings(pins, name)?)?.require(Map[Any])?)
}

proc without_toolbox(document: Map[Any]) -> Result[Map[Any], Error] {
  var tools: List[Any] = []
  for tool in string_list(get_any(document, "tools")) {
    if tool != "toolbox" {
      tools = tools.push(tool)
    }
  }
  let denied = json.set(document, ["permission", "toolbox"], "deny")?.require(Map[Any])?
  Ok(json.set(denied, ["tools"], tools)?.require(Map[Any])?)
}

proc test_toolbox_policy_toggle(root: Str) -> Result[Unit, Error] {
  let pins = xfx_pins()?
  let interactive = rendered_settings(pins, "interactive")?
  let interactive_tools = string_list(get_any(interactive, "tools"))
  xsh_test.same("interactive tools", interactive_tools.join(","), XFX_INTERACTIVE_TOOLS.join(","))?
  xsh_test.expect("toolbox" in interactive_tools, "interactive profile omits toolbox")?
  xsh_test.same("interactive toolbox permission", text_of(get_any(as_map(get_any(interactive, "permission")), "toolbox")), "allow")?
  xsh_test.same("interactive subagent permission", text_of(get_any(as_map(get_any(interactive, "permission")), "subagent")), "allow")?
  xsh_test.expect(get_any(interactive, "subagent") is Map[Any], "interactive subagent pin")?
  xsh_test.expect(bool_of(get_any(interactive, "interactive")), "interactive flag")?
  for name in XFX_WRITER_PROFILES {
    let document = rendered_settings(pins, name)?
    let tools = string_list(get_any(document, "tools"))
    let delegating = name in XFX_DELEGATING_PROFILES
    let expected_tools = if delegating { XFX_NATIVE_WRITER_TOOLS } else { XFX_WRITER_TOOLS }
    xsh_test.same(name + " tools", tools.join(","), expected_tools.join(","))?
    xsh_test.expect(!("toolbox" in tools), name + " lists toolbox")?
    xsh_test.same(name + " toolbox permission", text_of(get_any(as_map(get_any(document, "permission")), "toolbox")), "deny")?
    xsh_test.same(name + " subagent permission", text_of(get_any(as_map(get_any(document, "permission")), "subagent")), if delegating { "allow" } else { "deny" })?
    xsh_test.expect((get_any(document, "subagent") is Map[Any]) == delegating, name + " subagent pin")?
  }
  let scout = rendered_settings(pins, "scout")?
  let scout_tools = string_list(get_any(scout, "tools"))
  xsh_test.same("scout tools", scout_tools.join(","), "read_file")?
  xsh_test.expect(!("toolbox" in scout_tools) and !("subagent" in scout_tools), "scout lists toolbox or subagent")?
  let scout_permission = as_map(get_any(scout, "permission"))
  xsh_test.same("scout toolbox permission", text_of(get_any(scout_permission, "toolbox")), "deny")?
  xsh_test.same("scout subagent permission", text_of(get_any(scout_permission, "subagent")), "deny")?
  let generated = json.decode(fp"{root}/tools/policy/policy.generated.json".read_text()?)?.require(Map[Any])?
  let generated_profiles = as_map(get_any(as_map(get_any(generated, "xfx")), "profiles"))
  for name in XFX_ALL_PROFILES {
    let rendered = xfx_profiles.settings(pins, name)?
    let document = json.decode(rendered)?.require(Map[Any])?
    let tools = string_list(get_any(document, "tools"))
    xsh_test.same(name + " checked-in settings", fp"{root}/dotfiles/base/.fx/profiles/{name}/settings.json".read_text()?, rendered)?
    let projected = string_list(get_any(as_map(get_any(generated_profiles, name)), "tools"))
    xsh_test.same(name + " generated tools", projected.join(","), tools.join(","))?
  }
  Ok(())
}

proc offered_tool_names(body: Map[Any]) -> List[Str] {
  var names: List[Str] = []
  for tool in as_list(get_any(body, "tools")) {
    let entry = as_map(tool)
    match get_any(entry, "function").require(Map[Any]) {
      Ok(function_map) => {
        let name = get_any(function_map, "name")
        if name is Str {
          names = names.push(text_of(name))
        } else {
          names = names.push(text_of(get_any(entry, "name")))
        }
      }
      Err(_) => { names = names.push(text_of(get_any(entry, "name"))) }
    }
  }
  names |> sort()
}

proc next_done(ctx: xfx_harness.NextContext) -> Result[fx_harness.Step?, Error] {
  let _ = ctx
  Ok(fx_harness.text_step("DONE"))
}

proc exit_code_zero(outcome: xfx_harness.Outcome) -> Bool {
  if let exit = outcome.exit {
    return exit.code == 0
  }
  false
}

proc xfx_status(binary: Str, home: Path, base: Path) -> Result[Map[Any], Error] {
  let ran = xsh_test.exec([binary, "status", "--json"], base, overlay: {FX_HOME: home.display()}, limit: 30s)?
  xsh_test.same_int("xfx status --json: " + ran.err, ran.code, 0)?
  Ok(json.decode(ran.out.trim())?.require(Map[Any])?)
}

proc test_xfx_toolbox_policy_toggle(root: Str) -> Result[Unit, Error] {
  let _ = root
  let artifact_path = env.get("XFX_REAL_ARTIFACT") ?? ""
  xsh_test.expect(artifact_path != "", "XFX_REAL_ARTIFACT is not set")?
  let pins = xfx_pins()?
  let interactive = rendered_settings(pins, "interactive")?
  let toggled = without_toolbox(interactive)?
  let worker = rendered_settings(pins, "worker")?
  let scout = rendered_settings(pins, "scout")?
  let scratch = fs.tempdir()?
  defer { let _ = scratch.close() }
  let base = scratch.host_path()?
  let artifact = xfx_harness.extract_artifact(artifact_path, base / "xfx-artifact")?
  let profiles = [
    {label: "interactive", document: interactive, has_toolbox: true},
    {label: "interactive-off", document: toggled, has_toolbox: false},
    {label: "worker", document: worker, has_toolbox: false},
    {label: "scout", document: scout, has_toolbox: false},
  ]
  for item in profiles {
    let home = base / f"home-{item.label}"
    home.mkdir(parents: true)?
    (home / "settings.json").write(json.encode(item.document, pretty: true)? + "\n")?
    let status = xfx_status(artifact.binary, home, base)?
    let status_tools = string_list(get_any(status, "tools"))
    let permission = as_map(get_any(status, "permission"))
    xsh_test.expect(bool_of(get_any(status, "present")), item.label + " status present")?
    xsh_test.expect(bool_of(get_any(status, "permission_ok")), item.label + " status permission_ok")?
    xsh_test.same(item.label + " status tools", status_tools.join(","), string_list(get_any(item.document, "tools")).join(","))?
    # Pinned XFX cli/diagnostics.xsh KNOWN_TOOLS lacks subagent although config.identity.TOOLS accepts it; runtime tool offering is checked below.
    if !("subagent" in status_tools) {
      xsh_test.expect(bool_of(get_any(status, "valid")), item.label + " status valid")?
      xsh_test.expect(bool_of(get_any(status, "tools_valid")), item.label + " status tools_valid")?
    }
    xsh_test.expect(("toolbox" in status_tools) == item.has_toolbox, item.label + " status toolbox presence")?
    xsh_test.same(item.label + " status toolbox permission", text_of(get_any(permission, "toolbox")),
      if item.has_toolbox { "allow" } else { "deny" })?
  }
  fx_harness.listen_signals()?
  let harness = xfx_harness.create_harness(artifact.binary, base)?
  defer { let _ = xfx_harness.close_harness(harness) }
  for item in [
    {label: "interactive", document: interactive, has_toolbox: true},
    {label: "interactive-off", document: toggled, has_toolbox: false},
  ] {
    let extra: Map[Any] = {tools: get_any(item.document, "tools"), permission: get_any(item.document, "permission")}
    let outcome = xfx_harness.run_session(harness, prompt: "Reply DONE.", next: next_done, settings: extra,
      use_mcp: false, timeout_ms: 30000)?
    xsh_test.expect(exit_code_zero(outcome), item.label + " session failed: " + outcome.stderr.trim())?
    xsh_test.expect(outcome.providerErrors.len() == 0, item.label + " provider errors")?
    xsh_test.same_int(item.label + " requests", outcome.requests.len(), 1)?
    let offered = offered_tool_names(as_map(outcome.requests[0]))
    xsh_test.same(item.label + " offered tools", offered.join(","),
      (string_list(get_any(item.document, "tools")) |> sort()).join(","))?
    xsh_test.expect(("toolbox" in offered) == item.has_toolbox, item.label + " offered toolbox")?
  }
  Ok(())
}

proc run_case(name: Str, root: Str) -> Result[Unit, Error] {
  match name {
    "mcp-fixture-protocols" => test_mcp_fixture_protocols(root)
    "artifact-rejects-wrong-archive" => test_artifact_rejects_wrong_archive(root)
    "xfx-bench-options" => test_xfx_bench_options(root)
    "toolbox-policy-toggle" => test_toolbox_policy_toggle(root)
    "xfx-checks-pass-and-fail" => test_xfx_checks_pass_and_fail(root)
    "xfx-bench-four-arm" => test_xfx_bench_four_arm(root)
    "xfx-toolbox-policy-toggle" => test_xfx_toolbox_policy_toggle(root)
    else => Err(xsh_test.TestError.Failed(f"unknown case: {name}"))
  }
}

let root = args[0]
let default_cases = if (env.get("XFX_REAL_ARTIFACT") ?? "") != "" { CASES + REAL_CASES } else { CASES }
let selected = if args.len() > 1 { args[1..] } else { default_cases }
var failures = 0
for name in selected {
  if !rig.run_named(name, run_case(name, root)) { failures += 1 }
}
exit rig.finish(failures, selected.len())
