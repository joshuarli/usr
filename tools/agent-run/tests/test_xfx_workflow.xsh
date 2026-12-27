##! Operator workflow fixture: a qwen4-layout FX_HOME and a harness-independent helper run through the pinned XFX archive's `xfx ask` against a scripted loopback provider with codex, pi and fx denied.

use fx_harness
use xfx_harness
use xsh_test

const QWEN4_MODEL = "Muse-Glimmer-1.5-30B-oQ4e"

proc shell_quote(text: Str) -> Str {
  "'" + text.replace("'", with: r"""'\''""") + "'"
}

proc bool_of(value: Any) -> Bool {
  value == true
}

proc text_list(value: Any) -> List[Str] {
  var items: List[Str] = []
  if let Ok(found) = value.require(List[Any]) {
    for item in found {
      if let Ok(text) = item.require(Str) {
        items = items.push(text)
      }
    }
  }
  items
}

proc offered_tool_names(body: Map[Any]) -> List[Str] {
  var names: List[Str] = []
  if let Ok(found) = (body.get("tools") ?? null).require(List[Any]) {
    for tool in found {
      if let Ok(entry) = tool.require(Map[Any]) {
        if let Ok(function_map) = (entry.get("function") ?? null).require(Map[Any]) {
          if let Ok(name) = (function_map.get("name") ?? null).require(Str) {
            names = names.push(name)
          }
        }
      }
    }
  }
  names
}

proc exit_code_zero(outcome: xfx_harness.Outcome) -> Bool {
  if let exit = outcome.exit {
    return exit.code == 0
  }
  false
}

proc qwen4_settings(port: Int) -> Map[Any] {
  var metadata: Map[Any] = {
    context_window: 131072,
    max_output_tokens: 16384,
    supports_tool_use: true,
    supports_vision: false,
    output_limit_field: "max_tokens",
    request: {temperature: 1.0, top_p: 0.95, top_k: 20, chat_template_kwargs: {enable_thinking: true, preserve_thinking: true, reasoning_effort: "low"}},
    reasoning_efforts: {
      low: {chat_template_kwargs: {enable_thinking: true, preserve_thinking: true, reasoning_effort: "low"}},
      high: {chat_template_kwargs: {enable_thinking: true, preserve_thinking: true, reasoning_effort: "high"}},
    },
  }
  var model_metadata: Map[Any] = {}
  model_metadata[QWEN4_MODEL] = metadata
  var provider: Map[Any] = {
    protocol: "openai-chat-completions",
    base_url: f"http://127.0.0.1:{port}/v1",
    auth: {type: "none"},
    timeouts: {connect_ms: 5000, first_response_ms: 900000, stall_ms: 900000},
    model_metadata: model_metadata,
  }
  var providers: Map[Any] = {}
  providers["omlx"] = provider
  var models: Map[Any] = {}
  models["omlx"] = QWEN4_MODEL
  models["neutrino"] = "neutrino-2"
  var tools: List[Any] = ["read_file", "write_file", "edit_file", "shell"]
  var permission: Map[Any] = {}
  permission["read"] = "allow"
  permission["edit"] = "allow"
  permission["shell"] = "allow"
  permission["*"] = "deny"
  {
    provider: "omlx",
    models: models,
    effort: "low",
    permission_mode: "full-access",
    yolo_acknowledged: true,
    auto_upgrade: false,
    session_titles: false,
    cache_warming: false,
    auto_compact_percent: 80,
    max_agent_steps: 0,
    context: true,
    providers: providers,
    tools: tools,
    permission: permission,
  }
}

proc write_qwen4_agents(fx_home: Path) -> Result[Unit, Error] {
  let profiles = [
    {name: "scout", effort: "low", description: "Read-only investigation of the current repository",
      tools: ["read_file", "glob_files", "grep_files"]},
    {name: "mechanic", effort: "low", description: "Scoped edits and shell",
      tools: ["read_file", "glob_files", "grep_files", "shell", "edit_file", "write_file"]},
    {name: "worker", effort: "high", description: "High-effort implementation and debugging across multiple files",
      tools: ["read_file", "glob_files", "grep_files", "shell", "edit_file", "write_file"]},
  ]
  for item in profiles {
    let directory = fx_home / f"agents/{item.name}"
    directory.mkdir(parents: true)?
    let profile: Map[Any] = {
      description: item.description,
      effort: item.effort,
      permission_mode: "full-access",
      tools: item.tools,
      prompt: "append",
    }
    (directory / "profile.json").write(json.encode(profile)? + "\n")?
    (directory / "prompt.md").write(f"{item.name} profile prompt.\n")?
  }
  (fx_home / "AGENTS.md").write("Use the scout agent for read-only investigation and worker for multi-file fixes.\n")?
  Ok(())
}

proc helper_text() -> Str {
  r"""#!/bin/sh
set -eu
home=${FX_HOME:?}
jaq -r '.provider + " " + .models[.provider]' "$home/settings.json"
"""
}

proc write_deny_binaries(dir: Path, log: Path) -> Result[Unit, Error] {
  for name in ["codex", "pi", "fx"] {
    let text = "#!/bin/sh\n" +
      "echo " + name + " >> " + shell_quote(log.display()) + "\n" +
      "echo '" + name + " is denied in this fixture' >&2\n" +
      "exit 90\n"
    xsh_test.write_exec(dir / name, text)?
  }
  Ok(())
}

proc minimal_path(deny_bin: Path, extra: Path?) -> Result[Str, Error] {
  let jaq_bin = (run.text sh -c "command -v jaq").trim()
  if jaq_bin == "" {
    return Err(xsh_test.TestError.Failed("jaq is not on PATH"))
  }
  var parts: List[Str] = [deny_bin.display()]
  if let directory = extra {
    parts = parts.push(directory.display())
  }
  parts = parts.push(Path(jaq_bin).parent().display())
  for directory in ["/usr/bin", "/bin", "/usr/sbin", "/sbin"] {
    parts = parts.push(directory)
  }
  Ok(parts.join(":"))
}

proc expect_deny_log_empty(log: Path) -> Result[Unit, Error] {
  if log.exists() ?? false {
    xsh_test.same("denied binary invocations", log.read_text()?, "")?
  }
  Ok(())
}

proc expect_deny_lookup(deny_bin: Path, path_value: Str, base: Path) -> Result[Unit, Error] {
  for name in ["codex", "pi", "fx"] {
    let found = xsh_test.exec(["/bin/sh", "-c", f"command -v {name}"], base,
      overlay: {PATH: path_value}, limit: 10s)?
    xsh_test.same_int(name + " lookup exit", found.code, 0)?
    xsh_test.same(name + " lookup path", found.out.trim(), (deny_bin / name).display())?
  }
  Ok(())
}

proc test_qwen4_layout_and_helper(root: Str) -> Result[Unit, Error] {
  let _ = root
  let scratch = fs.tempdir()?
  defer { let _ = scratch.close() }
  let base = scratch.host_path()?
  let fx_home = base / "fx"
  fx_home.mkdir(parents: true)?
  (fx_home / "settings.json").write(json.encode(qwen4_settings(8000))? + "\n")?
  write_qwen4_agents(fx_home)?
  let settings = json.decode((fx_home / "settings.json").read_text()?)?.require(Map[Any])?
  xsh_test.same("provider", settings.get("provider")?.require(Str)?, "omlx")?
  xsh_test.same("effort", settings.get("effort")?.require(Str)?, "low")?
  let models = settings.get("models")?.require(Map[Any])?
  xsh_test.same("model", models.get("omlx")?.require(Str)?, QWEN4_MODEL)?
  xsh_test.same("tools", text_list(settings.get("tools")?).join(","), "read_file,write_file,edit_file,shell")?
  let permission = settings.get("permission")?.require(Map[Any])?
  xsh_test.same("read permission", permission.get("read")?.require(Str)?, "allow")?
  xsh_test.same("shell permission", permission.get("shell")?.require(Str)?, "allow")?
  xsh_test.same("default permission", permission.get("*")?.require(Str)?, "deny")?
  let providers = settings.get("providers")?.require(Map[Any])?
  let omlx = providers.get("omlx")?.require(Map[Any])?
  xsh_test.same("base url", omlx.get("base_url")?.require(Str)?, "http://127.0.0.1:8000/v1")?
  xsh_test.same("auth", omlx.get("auth")?.require(Map[Any])?.get("type")?.require(Str)?, "none")?
  let metadata = omlx.get("model_metadata")?.require(Map[Any])?
  let muse = metadata.get(QWEN4_MODEL)?.require(Map[Any])?
  xsh_test.same("model effort", muse.get("reasoning_efforts")?.require(Map[Any])?.get("high")?.require(Map[Any])?.get("chat_template_kwargs")?.require(Map[Any])?.get("reasoning_effort")?.require(Str)?, "high")?
  let scout = json.decode((fx_home / "agents/scout/profile.json").read_text()?)?.require(Map[Any])?
  xsh_test.same("scout effort", scout.get("effort")?.require(Str)?, "low")?
  let worker = json.decode((fx_home / "agents/worker/profile.json").read_text()?)?.require(Map[Any])?
  xsh_test.same("worker effort", worker.get("effort")?.require(Str)?, "high")?
  xsh_test.expect((fx_home / "agents/mechanic/profile.json").exists() ?? false, "mechanic profile missing")?
  let helper_dir = base / "helpers"
  helper_dir.mkdir(parents: true)?
  let helper = helper_dir / "qwen4-model"
  xsh_test.write_exec(helper, helper_text())?
  let deny_bin = base / "deny-bin"
  deny_bin.mkdir(parents: true)?
  let deny_log = base / "deny.log"
  write_deny_binaries(deny_bin, deny_log)?
  let path_value = minimal_path(deny_bin, helper_dir)?
  expect_deny_lookup(deny_bin, path_value, base)?
  let ran = xsh_test.exec(["/bin/sh", helper.display()], base,
    overlay: {PATH: path_value, FX_HOME: fx_home.display()}, limit: 20s)?
  xsh_test.same_int("helper exit: " + ran.err, ran.code, 0)?
  xsh_test.same("helper output", ran.out.trim(), "omlx " + QWEN4_MODEL)?
  expect_deny_log_empty(deny_log)?
  Ok(())
}

proc qwen4_builder(port: Int, workspace: Path) -> Result[Map[Any], Error] {
  let _ = workspace
  Ok(qwen4_settings(port))
}

proc qwen4_setup(ctx: xfx_harness.SetupContext) -> Result[Unit, Error] {
  write_qwen4_agents(ctx.profile)?
  (ctx.workspace / "note.txt").write("glitter\n")?
  Ok(())
}

proc qwen4_next(ctx: xfx_harness.NextContext) -> Result[fx_harness.Step?, Error] {
  if ctx.turn == 0 {
    return Ok(fx_harness.calls_step([fx_harness.call("shell", {action: "run", command: "qwen4-model", timeout_ms: 5000})]))
  }
  if ctx.turn == 1 {
    return Ok(fx_harness.calls_step([fx_harness.call("read_file", {path: "note.txt"})]))
  }
  Ok(fx_harness.text_step("note says glitter"))
}

proc test_qwen4_workflow(root: Str) -> Result[Unit, Error] {
  let _ = root
  let artifact_path = env.get("XFX_REAL_ARTIFACT") ?? ""
  xsh_test.expect(artifact_path != "", "XFX_REAL_ARTIFACT is not set")?
  let scratch = fs.tempdir()?
  defer { let _ = scratch.close() }
  let base = scratch.host_path()?
  let artifact = xfx_harness.extract_artifact(artifact_path, base / "xfx-artifact")?
  let helper_dir = base / "helpers"
  helper_dir.mkdir(parents: true)?
  let helper = helper_dir / "qwen4-model"
  xsh_test.write_exec(helper, helper_text())?
  let deny_bin = base / "deny-bin"
  deny_bin.mkdir(parents: true)?
  let deny_log = base / "deny.log"
  write_deny_binaries(deny_bin, deny_log)?
  fx_harness.listen_signals()?
  let harness = xfx_harness.create_harness(artifact.binary, base)?
  defer { let _ = xfx_harness.close_harness(harness) }
  let path_value = minimal_path(deny_bin, helper_dir)?
  expect_deny_lookup(deny_bin, path_value, base)?
  let outcome = xfx_harness.run_session(harness,
    prompt: "Summarize note.txt and report the configured provider and model.",
    next: qwen4_next,
    setup: qwen4_setup,
    settings_builder: qwen4_builder,
    ask_args: ["ask", "--json", "--no-save", "--timeout", "60"],
    use_mcp: false,
    env_extra: {FX_PROVIDER: "omlx", PATH: path_value},
    timeout_ms: 60000)?
  xsh_test.expect(!outcome.timedOut, "xfx ask timed out")?
  xsh_test.expect(exit_code_zero(outcome), "xfx ask failed: " + outcome.stderr.trim())?
  xsh_test.same_int("provider errors", outcome.providerErrors.len(), 0)?
  let receipt = outcome.result.require(Map[Any])?
  xsh_test.same("receipt output", receipt.get("output")?.require(Str)?, "note says glitter")?
  xsh_test.same("receipt final_output", receipt.get("final_output")?.require(Str)?, "note says glitter")?
  xsh_test.same_int("receipt exit", receipt.get("exit_code")?.require(Int)?, 0)?
  xsh_test.same("receipt model", receipt.get("model")?.require(Str)?, QWEN4_MODEL)?
  let calls = receipt.get("tool_calls")?.require(List[Any])?
  xsh_test.same_int("tool call count", calls.len(), 2)?
  let shell_call = calls[0].require(Map[Any])?
  xsh_test.same("helper tool", shell_call.get("name")?.require(Str)?, "shell")?
  xsh_test.same("helper tool status", shell_call.get("status")?.require(Str)?, "success")?
  let shell_text = shell_call.get("result")?.require(Map[Any])?.get("text")?.require(Str) ?? ""
  let shell_result = json.decode(shell_text)?.require(Map[Any])?
  xsh_test.same_int("helper result exit", shell_result.get("exit_code")?.require(Int)?, 0)?
  xsh_test.same("helper result stderr", shell_result.get("stderr")?.require(Str)?, "")?
  let stdout_text = shell_result.get("stdout")?.require(Str) ?? ""
  xsh_test.same("helper result stdout", stdout_text.trim(), "omlx " + QWEN4_MODEL)?
  let read_call = calls[1].require(Map[Any])?
  xsh_test.same("read tool", read_call.get("name")?.require(Str)?, "read_file")?
  xsh_test.same("read tool status", read_call.get("status")?.require(Str)?, "success")?
  let read_text = read_call.get("result")?.require(Map[Any])?.get("text")?.require(Str) ?? ""
  xsh_test.has("read result", read_text, "glitter")?
  xsh_test.same_int("provider requests", outcome.requests.len(), 3)?
  let first = outcome.requests[0].require(Map[Any])?
  xsh_test.same("request model", first.get("model")?.require(Str)?, QWEN4_MODEL)?
  xsh_test.same("request effort", first.get("reasoning_effort")?.require(Str)?, "low")?
  xsh_test.expect(bool_of(first.get("stream")?), "request stream must be true")?
  xsh_test.same("offered tools", (offered_tool_names(first) |> sort()).join(","), (["read_file", "write_file", "edit_file", "shell"] |> sort()).join(","))?
  let second = outcome.requests[1].require(Map[Any])?
  let second_messages = second.get("messages")?.require(List[Any])?
  let second_last = second_messages[second_messages.len() - 1].require(Map[Any])?
  xsh_test.same("helper message role", second_last.get("role")?.require(Str)?, "tool")?
  xsh_test.has("helper output fed back", second_last.get("content")?.require(Str) ?? "", "omlx " + QWEN4_MODEL)?
  let third = outcome.requests[2].require(Map[Any])?
  let third_messages = third.get("messages")?.require(List[Any])?
  let third_last = third_messages[third_messages.len() - 1].require(Map[Any])?
  xsh_test.same("read message role", third_last.get("role")?.require(Str)?, "tool")?
  xsh_test.has("read output fed back", third_last.get("content")?.require(Str) ?? "", "glitter")?
  let written = json.decode(fp"{outcome.profile}/settings.json".read_text()?)?.require(Map[Any])?
  xsh_test.same("written model", written.get("models")?.require(Map[Any])?.get("omlx")?.require(Str)?, QWEN4_MODEL)?
  xsh_test.expect(fp"{outcome.profile}/agents/scout/profile.json".exists() ?? false, "scout profile missing")?
  let status_env: Map[Str] = {
    FX_HOME: outcome.profile.display(),
    FX_PROVIDER: "omlx",
    PATH: path_value,
    HOME: outcome.home.display(),
    XFX_STATE_HOME: outcome.state.display(),
    TMPDIR: base.display(),
    SHELL: "/bin/sh",
  }
  let status_run = xfx_harness.run_isolated(base, status_env, [artifact.binary, "status", "--json"])?
  xsh_test.same_int("status exit: " + status_run.err, status_run.code, 0)?
  let status = json.decode(status_run.out.trim())?.require(Map[Any])?
  xsh_test.expect(bool_of(status.get("valid")?), "qwen4 settings must be valid")?
  xsh_test.expect(bool_of(status.get("tools_valid")?), "qwen4 tools must be valid")?
  xsh_test.expect(bool_of(status.get("permission_ok")?), "qwen4 permission must be ok")?
  xsh_test.same("status model", status.get("models")?.require(Map[Any])?.get("omlx")?.require(Str)?, QWEN4_MODEL)?
  let standalone = xsh_test.exec(["/bin/sh", helper.display()], base,
    overlay: {PATH: path_value, FX_HOME: outcome.profile.display()}, limit: 20s)?
  xsh_test.same_int("standalone helper exit: " + standalone.err, standalone.code, 0)?
  xsh_test.same("standalone helper output", standalone.out.trim(), "omlx " + QWEN4_MODEL)?
  expect_deny_log_empty(deny_log)?
  Ok(())
}

let root = args[0]
var failures = 0
if !xsh_test.report("qwen4-layout-and-helper", test_qwen4_layout_and_helper(root)) {
  failures += 1
}
if (env.get("XFX_REAL_ARTIFACT") ?? "") != "" {
  if !xsh_test.report("qwen4-operator-workflow-in-pinned-xfx", test_qwen4_workflow(root)) {
    failures += 1
  }
} else {
  print "SKIP qwen4-operator-workflow-in-pinned-xfx: XFX_REAL_ARTIFACT is not set"
}
if failures > 0 {
  exit 1
}
print "agent-run xfx workflow cases passed"
