##! Tests for the XSH FX fixture and checks: literal fixture protocol expectations and the eight loopback checks passing and failing independently.

use rig
use xsh_test

type FxAsset = {binary_sha256: Str}
type FxRelease = {version: Str, targets: Map[FxAsset]}

const INPUT = """{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}
{"jsonrpc":"2.0","method":"notifications/initialized"}
{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{}}
{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"echo","arguments":{"text":"hello world"}}}
{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"data","arguments":{"rows":3,"pad":2}}}
{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"touch","arguments":{"path":"marker.txt"}}}
{"jsonrpc":"2.0","id":6,"method":"tools/call","params":{"name":"nope","arguments":{}}}
{"jsonrpc":"2.0","id":7,"method":"bogus","params":{}}
{"jsonrpc":"2.0","id":8,"method":"tools/call","params":{"name":"files","arguments":{"root":"."}}}
"""
const DATA_RESULT = r"""{"items":[{"id":1,"keep":true,"label":"row-1","payload":"pp"},{"id":2,"keep":false,"label":"row-2","payload":"pp"},{"id":3,"keep":false,"label":"row-3","payload":"pp"}],"total":3}"""
const FILES_RESULT = r"""[{"path":"a.txt","text":"alpha\n"},{"path":"marker.txt","text":"touched\n"},{"path":"sub/b.txt","text":"beta\n"}]"""
const CHECK_IDS = ["cancellation-nested-tree", "nested-permission-direct", "nested-permission-toolbox-hidden",
  "scout-no-shell", "session-resume-composed", "shell-mcp-filter", "toolbox-discovery", "xsh-cli-composition"]
const OFFERED = ["edit_file", "read_file", "shell", "toolbox", "web_fetch", "write_file"]
const PROFILE_TOOLS = ["toolbox", "read_file", "grep_files", "glob_files", "subagent"]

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

proc host_target() -> Result[Str, Error] {
  let kernel = (run.text uname -s).trim()
  let machine = (run.text uname -m).trim()
  match [kernel, machine] {
    ["Darwin", "arm64"] => Ok("darwin-arm64")
    ["Linux", "x86_64"] => Ok("linux-x64")
    ["Linux", "aarch64"] => Ok("linux-arm64")
    ["Linux", "arm64"] => Ok("linux-arm64")
    else => Err(xsh_test.TestError.Failed(f"unsupported host: {kernel} {machine}"))
  }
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
  match value.require(Bool) {
    Ok(flag) => flag
    Err(_) => false
  }
}

proc string_list(value: Any) -> List[Str] {
  var texts: List[Str] = []
  for item in as_list(value) {
    texts = texts.push(text_of(item))
  }
  texts
}

proc check_list(label: Str, actual: Any, wanted: List[Str]) -> Result[Unit, Error] {
  xsh_test.same(label, string_list(actual).join(","), wanted.join(","))
}

proc response_content(response: Map[Any]) -> Map[Any] {
  let result = as_map(get_any(response, "result"))
  let content = as_list(get_any(result, "content"))
  if content.len() == 0 {
    return {}
  }
  as_map(content[0])
}

proc fixture_input(base: Path, ws: Path) -> Result[Unit, Error] {
  let _ = base
  (ws / "sub").mkdir(parents: true)?
  (ws / ".git").mkdir(parents: true)?
  (ws / "a.txt").write("alpha\n")?
  (ws / "sub/b.txt").write("beta\n")?
  (ws / ".git/x").write("ignored\n")?
  Ok(())
}

proc test_mcp_fixture_protocol(root: Str) -> Result[Unit, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let base = scratch.host_path()?
  let ws = base / "ws"
  ws.mkdir(parents: true)?
  let _ = fixture_input(base, ws)?
  let log = base / "log.jsonl"
  let triple = host_triple()?
  var overlay: Map[Str] = {}
  overlay["FX_FIXTURE_MCP_LOG"] = log.display()
  overlay["FX_FIXTURE_WORKSPACE"] = ws.display()
  let ran = xsh_test.exec(["/bin/sh", f"{root}/bootstrap/xsh-run", triple, f"{root}/bootstrap/xsh-runtime.lock",
    f"{root}/tools/code-mode/bench/fx_mcp_fixture.xsh"], Path(root), overlay: overlay, input: INPUT, limit: 30s)?
  xsh_test.same_int("fixture exit: " + ran.err, ran.code, 0)?
  xsh_test.same("fixture stderr", ran.err, "")
  let lines = [line for line in ran.out.lines() if line.trim() != ""]
  xsh_test.same_int("response count", lines.len(), 8)?
  var responses: List[Map[Any]] = []
  for line in lines {
    responses = responses.push(json.decode(line)?.require(Map[Any])?)
  }
  let init = as_map(get_any(responses[0], "result"))
  xsh_test.same("protocol version", text_of(get_any(init, "protocolVersion")), "2025-03-26")?
  xsh_test.same("server name", text_of(get_any(as_map(get_any(init, "serverInfo")), "name")), "code-mode-fixture")?
  xsh_test.same("instructions", text_of(get_any(init, "instructions")), "Filter tool data in the shell before returning to the model.")?

  let listed = as_map(get_any(responses[1], "result"))
  var tool_names: List[Str] = []
  for entry in as_list(get_any(listed, "tools")) {
    tool_names = tool_names.push(text_of(get_any(as_map(entry), "name")))
  }
  xsh_test.same("tool names", tool_names.join(","), "echo,touch,data,files")?

  xsh_test.same("echo result", text_of(get_any(response_content(responses[2]), "text")), "hello world")?
  xsh_test.same("data result", text_of(get_any(response_content(responses[3]), "text")), DATA_RESULT)?
  xsh_test.same("touch result", text_of(get_any(response_content(responses[4]), "text")), "TOUCHED")?
  xsh_test.same("touch marker", (ws / "marker.txt").read_text()?, "touched\n")?

  let unknown_tool = as_map(get_any(responses[5], "error"))
  xsh_test.same_int("unknown tool code", int_of(get_any(unknown_tool, "code")), -32603)?
  xsh_test.same("unknown tool message", text_of(get_any(unknown_tool, "message")), "unknown tool nope")?

  let unknown_method = as_map(get_any(responses[6], "error"))
  xsh_test.same_int("unknown method code", int_of(get_any(unknown_method, "code")), -32601)?
  xsh_test.same("unknown method message", text_of(get_any(unknown_method, "message")), "Method not found")?

  xsh_test.same("files result", text_of(get_any(response_content(responses[7]), "text")), FILES_RESULT)?

  let log_lines = [line for line in log.read_text()?.lines() if line.trim() != ""]
  xsh_test.same_int("log count", log_lines.len(), 5)?
  var log_names: List[Str] = []
  var log_bytes: List[Str] = []
  var log_errors: List[Str] = []
  for line in log_lines {
    let entry = json.decode(line)?.require(Map[Any])?
    log_names = log_names.push(text_of(get_any(entry, "name")))
    log_bytes = log_bytes.push(f"{int_of(get_any(entry, "result_bytes"))}")
    log_errors = log_errors.push(text_of(get_any(entry, "error")))
  }
  xsh_test.same("log names", log_names.join(","), "echo,data,touch,nope,files")?
  xsh_test.same("log bytes", log_bytes.join(","), "11,179,7,0,113")?
  xsh_test.same("log error", log_errors.join(","), ",,,unknown tool nope,")?

  let malformed = xsh_test.exec(["/bin/sh", f"{root}/bootstrap/xsh-run", triple, f"{root}/bootstrap/xsh-runtime.lock",
    f"{root}/tools/code-mode/bench/fx_mcp_fixture.xsh"], Path(root), overlay: overlay, input: "{bad\n", limit: 30s)?
  xsh_test.same_int("malformed exit", malformed.code, 1)?
  xsh_test.expect(malformed.err.starts_with("fx_mcp_fixture:"), f"malformed stderr: {malformed.err}")?
  Ok()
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

proc pinned_binary(root: Str) -> Result[Str?, Error] {
  let pin_path = fp"{root}/tools/subagent-bridge/experiment/fx/pin.json"
  let release = json.decode(pin_path.read_text()?)?.require(FxRelease)?
  let target = host_target()?
  let pin = match release.targets.get(target) {
    Ok(asset) => asset
    Err(_) => { return Ok(null) }
  }
  let home = env.get("HOME") ?? ""
  let override = env.get("USR_FX_BINARY") ?? ""
  let candidate = if override != "" { override } else { f"{home}/.local/bin/fx" }
  let location = path.absolute(Path(candidate))?
  if !(location.exists() ?? false) {
    return Ok(null)
  }
  let digest = hash.sha256(location)?.hex()
  if digest != pin.binary_sha256 {
    return Ok(null)
  }
  Ok(location.display())
}

proc run_fx_checks(root: Str, binary: Str, work_root: Str) -> Result[xsh_test.Run, Error] {
  let triple = host_triple()?
  var overlay: Map[Str] = {}
  overlay["XSH_MODULE_PATH"] = f"{root}/tools/code-mode/bench"
  xsh_test.exec(["/bin/sh", f"{root}/bootstrap/xsh-run", triple, f"{root}/bootstrap/xsh-runtime.lock",
    f"{root}/tools/code-mode/fx_checks.xsh", binary, work_root], Path(root), overlay: overlay, limit: 120s)
}

proc check_evidence(report: Map[Any]) -> Result[Unit, Error] {
  xsh_test.same("mode", text_of(get_any(report, "mode")), "deterministic-loopback")?
  xsh_test.expect(!bool_of(get_any(report, "live")), "live must be false")?
  xsh_test.expect(bool_of(get_any(report, "ok")), "report ok")?
  let summary = as_map(get_any(report, "summary"))
  xsh_test.same_int("summary total", int_of(get_any(summary, "total")), 8)?
  xsh_test.same_int("summary passed", int_of(get_any(summary, "passed")), 8)?
  xsh_test.same_int("summary failed", as_list(get_any(summary, "failed")).len(), 0)?
  let checks = as_map(get_any(report, "checks"))
  var ids = [text_of(key) for {key, value: _} in checks] |> sort()
  xsh_test.same("check ids", ids.join(","), CHECK_IDS.join(","))?
  for id in CHECK_IDS {
    let entry = as_map(get_any(checks, id))
    xsh_test.expect(bool_of(get_any(entry, "ok")), f"{id}: expected ok")?
  }

  let toolbox = as_map(get_any(checks, "toolbox-discovery"))
  check_list("toolbox offered", get_any(toolbox, "offered"), OFFERED)?
  xsh_test.same_int("initial declarations", int_of(get_any(toolbox, "initialDeclBytes")), if host_target()? == "darwin-arm64" { 6211 } else { 6172 })?
  xsh_test.expect(int_of(get_any(toolbox, "systemPromptBytes")) > int_of(get_any(toolbox, "toolboxMenuBytes")), "the system prompt holds more than the toolbox menu")?
  xsh_test.same_int("toolbox menu", int_of(get_any(toolbox, "toolboxMenuBytes")), 489)?
  xsh_test.expect(bool_of(get_any(toolbox, "toolboxMenuHasFixtureServer")), "menu names fixture")?
  xsh_test.same_int("initial MCP tools", as_list(get_any(toolbox, "mcpToolsInInitialDeclarations")).len(), 0)?
  xsh_test.same_int("search bytes", int_of(get_any(toolbox, "searchResultBytes")), 308)?
  xsh_test.same_int("open bytes", int_of(get_any(toolbox, "openResultBytes")), 851)?
  xsh_test.same_int("run bytes", int_of(get_any(toolbox, "runResultBytes")), 121)?
  xsh_test.same_int("discovery bytes", int_of(get_any(toolbox, "discoveryPayloadBytes")), 1280)?
  xsh_test.same_int("toolbox requests", int_of(get_any(toolbox, "requests")), 4)?
  let statuses = as_list(get_any(toolbox, "toolCallStatuses"))
  xsh_test.same_int("toolbox statuses", statuses.len(), 3)?
  for item in statuses {
    xsh_test.same("toolbox status", text_of(get_any(as_map(item), "status")), "success")?
  }

  let shell_filter = as_map(get_any(checks, "shell-mcp-filter"))
  xsh_test.same_int("raw MCP bytes", int_of(get_any(shell_filter, "rawMcpResultBytes")), 7646)?
  xsh_test.same_int("output delta bytes", int_of(get_any(shell_filter, "outputDeltaBytes")), 120)?
  xsh_test.same("filtered output", text_of(get_any(shell_filter, "filteredOutput")), "{\"total\":50,\"kept\":8}")?
  xsh_test.same("filter final", text_of(get_any(shell_filter, "finalOutput")), "{\"total\":50,\"kept\":8}")?
  xsh_test.same("filter shell status", text_of(get_any(shell_filter, "shellStatus")), "success")?
  xsh_test.same_int("filter requests", int_of(get_any(shell_filter, "requests")), 2)?
  check_list("filter calls", get_any(shell_filter, "serverCallNames"), ["data"])?
  xsh_test.expect(int_of(get_any(shell_filter, "toolResultBytes")) * 5 < 7646, "filtered result is small")?

  let compose = as_map(get_any(checks, "xsh-cli-composition"))
  xsh_test.same("compose output", text_of(get_any(compose, "output")), "{\"exit_code\":0,\"total\":50,\"kept\":8}")?
  xsh_test.same("compose final", text_of(get_any(compose, "finalOutput")), "{\"exit_code\":0,\"total\":50,\"kept\":8}")?
  xsh_test.same("compose status", text_of(get_any(compose, "shellStatus")), "success")?
  xsh_test.same_int("compose requests", int_of(get_any(compose, "requests")), 2)?
  xsh_test.expect(bool_of(get_any(compose, "xshCli")), "capture CLI invoked")?
  xsh_test.expect(int_of(get_any(compose, "toolResultBytes")) < 600, "compose result is small")?

  for variant in ["nested-permission-direct", "nested-permission-toolbox-hidden"] {
    let nested = as_map(get_any(checks, variant))
    let hidden = variant == "nested-permission-toolbox-hidden"
    xsh_test.same("variant", text_of(get_any(nested, "variant")), if hidden { "toolbox-hidden" } else { "direct-denied" })?
    check_list("nested offered", get_any(nested, "offered"), OFFERED)?
    xsh_test.expect(!bool_of(get_any(nested, "deniedToolOffered")), "denied tool not offered")?
    xsh_test.same_int("nested touch calls", int_of(get_any(nested, "serverTouchCalls")), 0)?
    xsh_test.expect(!bool_of(get_any(nested, "markerCreated")), "no marker created")?
    xsh_test.same_int("nested requests", int_of(get_any(nested, "requests")), 3)?
    xsh_test.same("nested final", text_of(get_any(nested, "finalOutput")), "DONE")?
    let nested_statuses = as_list(get_any(nested, "toolCallStatuses"))
    xsh_test.same_int("nested statuses", nested_statuses.len(), 2)?
    for item in nested_statuses {
      xsh_test.same("nested status", text_of(get_any(as_map(item), "status")), "error")?
    }
    let first = text_of(get_any(nested, "firstResult"))
    let shell_result = text_of(get_any(nested, "shellResult"))
    if hidden {
      xsh_test.expect("No tool named" in first and "mcp_fixture_touch" in first, "hidden variant result")?
      let limits = as_map(get_any(nested, "contextLimits"))
      xsh_test.same_int("hidden limit", int_of(get_any(limits, "mcp_selected_schema_bytes")), 1)?
    } else {
      xsh_test.expect("tool_permission_denied" in first, "direct denial result")?
      xsh_test.expect(get_any(nested, "contextLimits") == null, "direct has no context limit")?
    }
    xsh_test.expect("mcp_fixture_touch" in shell_result and "did not run" in shell_result, "shell refusal")?
  }

  let scout = as_map(get_any(checks, "scout-no-shell"))
  check_list("profile tools", get_any(scout, "profileTools"), PROFILE_TOOLS)?
  xsh_test.same_int("profile MCP servers", as_list(get_any(scout, "profileMcpServers")).len(), 0)?
  xsh_test.same_int("parent requests", int_of(get_any(scout, "parentRequests")), 3)?
  xsh_test.same_int("child requests", int_of(get_any(scout, "childRequests")), 2)?
  check_list("child offered", get_any(scout, "childOffered"), ["read_file", "toolbox"])?
  xsh_test.expect(!bool_of(get_any(scout, "shellOfferedToScout")), "scout not offered shell")?
  xsh_test.expect(!bool_of(get_any(scout, "mcpToolOfferedToScout")), "scout not offered MCP")?
  xsh_test.same_int("child result count", int_of(get_any(scout, "childResultCount")), 2)?
  check_list("child results", get_any(scout, "childResults"), ["Not executed", "Not executed"])?
  xsh_test.expect(!bool_of(get_any(scout, "childShellMarker")), "no child shell marker")?
  xsh_test.same_int("scout MCP calls", int_of(get_any(scout, "serverMcpCalls")), 0)?
  xsh_test.expect(bool_of(get_any(scout, "parentSawReport")), "parent saw scout report")?
  xsh_test.same("scout final", text_of(get_any(scout, "finalOutput")), "PARENT_DONE SCOUT_OK")?

  let cancel = as_map(get_any(checks, "cancellation-nested-tree"))
  xsh_test.same("cancel command", text_of(get_any(cancel, "command")), "\"/bin/sh\" slow_tree.sh | cat")?
  xsh_test.same("cancel signal", text_of(get_any(cancel, "signal")), "SIGINT sent to FX pid only")?
  let cancel_exit = as_map(get_any(cancel, "exit"))
  xsh_test.same("cancel exit signal", text_of(get_any(cancel_exit, "signal")), "SIGINT")?
  xsh_test.expect(!bool_of(get_any(cancel, "timedOut")), "not timed out")?
  let pids = as_map(get_any(cancel, "recordedPids"))
  xsh_test.expect(int_of(get_any(pids, "root")) > 0 and int_of(get_any(pids, "child")) > 0 and
    int_of(get_any(pids, "grandchild")) > 0, "recorded pids")?
  xsh_test.expect(int_of(get_any(cancel, "treeSnapshotCount")) >= 3, "tree snapshot")?
  xsh_test.same_int("cancel survivors", as_list(get_any(cancel, "survivors")).len(), 0)?
  xsh_test.expect(!bool_of(get_any(cancel, "lateWrite")), "no late write")?
  xsh_test.same_int("cancel requests", int_of(get_any(cancel, "requests")), 1)?
  xsh_test.expect(get_any(cancel, "finalOutput") == null, "no final output after cancel")?

  let resume = as_map(get_any(checks, "session-resume-composed"))
  let first_id = text_of(get_any(resume, "firstSessionId"))
  xsh_test.expect(first_id != "", "first session id")?
  xsh_test.same("resumed session id", text_of(get_any(resume, "resumedSessionId")), first_id)?
  xsh_test.same("first final", text_of(get_any(resume, "firstFinalOutput")), "{\"total\":50,\"kept\":8}")?
  xsh_test.same("second final", text_of(get_any(resume, "secondFinalOutput")), "resume-ok")?
  xsh_test.same_int("resume requests", int_of(get_any(resume, "secondRequests")), 2)?
  xsh_test.expect(bool_of(get_any(resume, "historyHasPriorPrompt")), "history has prior prompt")?
  xsh_test.expect(bool_of(get_any(resume, "historyHasComposedResult")), "history has composed result")?
  check_list("resume call names", get_any(resume, "serverCallNames"), ["data", "echo"])?
  xsh_test.same_int("first exit", int_of(get_any(as_map(get_any(resume, "firstExit")), "code")), 0)?
  xsh_test.same_int("second exit", int_of(get_any(as_map(get_any(resume, "secondExit")), "code")), 0)?
  Ok()
}

proc test_fx_checks_pass_and_fail(root: Str) -> Result[Unit, Error] {
  guard let binary_option = pinned_binary(root)? else {
    return Err(xsh_test.TestError.Failed("pinned FX binary is missing or does not match tools/subagent-bridge/experiment/fx/pin.json; install it with `sh sync tools fx` or point USR_FX_BINARY at it"))
  }
  let binary = binary_option
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let base = scratch.host_path()?
  let passed = run_fx_checks(root, binary, root)?
  xsh_test.same_int("passing exit: " + passed.err, passed.code, 0)?
  let report = last_json_line(passed.out)?
  check_evidence(report)?

  let broken = base / "broken-root"
  broken.mkdir(parents: true)?
  let failed = run_fx_checks(root, binary, broken.display())?
  xsh_test.same_int("failing exit", failed.code, 1)?
  let failed_report = last_json_line(failed.out)?
  xsh_test.expect(!bool_of(get_any(failed_report, "ok")), "failing report ok must be false")?
  let summary = as_map(get_any(failed_report, "summary"))
  xsh_test.same_int("failing passed", int_of(get_any(summary, "passed")), 6)?
  xsh_test.same_int("failing total", int_of(get_any(summary, "total")), 8)?
  let failed_ids = string_list(get_any(summary, "failed"))
  xsh_test.same("failing ids", failed_ids.join(","), "xsh-cli-composition,scout-no-shell")?
  let checks = as_map(get_any(failed_report, "checks"))
  let ids = [text_of(key) for {key, value: _} in checks] |> sort()
  xsh_test.same("failing keeps all checks", ids.join(","), CHECK_IDS.join(","))?
  for id in failed_ids {
    xsh_test.expect(!bool_of(get_any(as_map(get_any(checks, id)), "ok")), f"{id}: expected failure")?
  }
  Ok()
}

proc run_case(name: Str, root: Str) -> Result[Unit, Error] {
  match name {
    "mcp-fixture-protocol" => test_mcp_fixture_protocol(root)
    "fx-checks-pass-and-fail" => test_fx_checks_pass_and_fail(root)
    else => Err(xsh_test.TestError.Failed(f"unknown case: {name}"))
  }
}

const CASES = ["mcp-fixture-protocol", "fx-checks-pass-and-fail"]

let root = args[0]
let selected = if args.len() > 1 { args[1..] } else { CASES }
var failures = 0
for name in selected {
  if !rig.run_named(name, run_case(name, root)) { failures += 1 }
}
exit rig.finish(failures, selected.len())
