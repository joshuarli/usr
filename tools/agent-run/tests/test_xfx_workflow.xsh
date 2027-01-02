##! Operator workflow fixtures on the pinned XFX archive: a qwen4-layout FX_HOME and a harness-independent helper through `xfx ask`, the native XFX subagent child path (pinned child model/effort, leaf tools, no MCP child server, spawn/resume/list retained sessions, scope-ceiling refusals and subagent settings validation), and ACP profile-home/workspace instructions and skill listings in the request system message through `xfx acp`, all against scripted loopback providers.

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

const SUBAGENT_PARENT_MODEL = "parent-model"
const SUBAGENT_CHILD_MODEL = "child-model"
const SUBAGENT_PARENT_EFFORT = "low"
const SUBAGENT_CHILD_EFFORT = "high"
const SUBAGENT_MAX_STEPS = 6
const SUBAGENT_TIMEOUT_SECONDS = 30
const SUBAGENT_CHILD_ID = rx"^[0-9a-f]{32}$"

proc subagent_host_triple() -> Result[Str, Error] {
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

proc subagent_permission(subagent_rule: Str) -> Map[Any] {
  var permission: Map[Any] = {}
  permission["*"] = "deny"
  permission["read"] = "allow"
  permission["toolbox"] = "allow"
  permission["subagent"] = subagent_rule
  permission
}

proc subagent_ask_permission() -> Map[Any] {
  var permission = subagent_permission("allow")
  permission["shell"] = "ask"
  permission
}

proc subagent_block() -> Map[Any] {
  {
    model: SUBAGENT_CHILD_MODEL,
    effort: SUBAGENT_CHILD_EFFORT,
    max_steps: SUBAGENT_MAX_STEPS,
    timeout_seconds: SUBAGENT_TIMEOUT_SECONDS,
  }
}

proc subagent_settings(port: Int, tools: List[Any], permission: Map[Any], block: Any) -> Map[Any] {
  var provider: Map[Any] = {
    protocol: "openai-chat-completions",
    base_url: f"http://127.0.0.1:{port}/v1",
    auth: {type: "none"},
  }
  var providers: Map[Any] = {}
  providers["omlx"] = provider
  var models: Map[Any] = {}
  models["omlx"] = SUBAGENT_PARENT_MODEL
  {
    provider: "omlx",
    models: models,
    providers: providers,
    effort: SUBAGENT_PARENT_EFFORT,
    tools: tools,
    permission: permission,
    subagent: block,
    auto_upgrade: false,
    cache_warming: false,
    session_titles: false,
    max_agent_steps: 30,
    context: false,
  }
}

proc subagent_parent_tools() -> List[Any] {
  var tools: List[Any] = ["read_file", "toolbox", "subagent"]
  tools
}

proc subagent_parent_builder(port: Int, workspace: Path) -> Result[Map[Any], Error] {
  let _ = workspace
  Ok(subagent_settings(port, subagent_parent_tools(), subagent_permission("allow"), subagent_block()))
}

proc subagent_denied_builder(port: Int, workspace: Path) -> Result[Map[Any], Error] {
  let _ = workspace
  Ok(subagent_settings(port, subagent_parent_tools(), subagent_permission("deny"), subagent_block()))
}

proc subagent_no_tool_builder(port: Int, workspace: Path) -> Result[Map[Any], Error] {
  let _ = workspace
  var tools: List[Any] = ["read_file"]
  Ok(subagent_settings(port, tools, subagent_permission("allow"), subagent_block()))
}

proc subagent_child_ask_builder(port: Int, workspace: Path) -> Result[Map[Any], Error] {
  let _ = workspace
  var tools: List[Any] = ["read_file", "shell", "subagent"]
  Ok(subagent_settings(port, tools, subagent_ask_permission(), subagent_block()))
}

proc subagent_setup(ctx: xfx_harness.SetupContext) -> Result[Unit, Error] {
  let repo = fx_harness.repo_root()?
  let triple = subagent_host_triple()?
  let starts = ctx.dir / "mcp-starts.log"
  let wrapper = ctx.dir / "subagent-mcp-fixture.sh"
  let text = "#!/bin/sh\n" +
    "printf 'start\\n' >> " + shell_quote(starts.display()) + "\n" +
    "exec /bin/sh " + shell_quote(f"{repo}/bootstrap/xsh-run") + " " + shell_quote(triple) + " " +
    shell_quote(f"{repo}/bootstrap/xsh-runtime.lock") + " " +
    shell_quote(f"{repo}/tools/code-mode/bench/fx_mcp_fixture.xsh") + "\n"
  xsh_test.write_exec(wrapper, text)?
  var server: Map[Any] = {command: wrapper.display()}
  var servers: Map[Any] = {}
  servers["subagent_fixture"] = server
  var configuration: Map[Any] = {mcp: servers}
  (ctx.profile / "mcp.json").write(json.encode(configuration)? + "\n")?
  Ok(())
}

proc nonempty_lines(text: Str) -> Int {
  var count = 0
  for line in text.lines() {
    if line.trim() != "" {
      count += 1
    }
  }
  count
}

proc session_ids(profile: Path) -> Result[List[Str], Error] {
  let directory = profile / "sessions/v2"
  if !(directory.exists() ?? false) {
    return Ok([])
  }
  let entries = fs.children(directory, ordered: true)?
  var ids: List[Str] = []
  for entry in entries {
    ids = ids.push(entry.name)
  }
  Ok(ids)
}

proc log_kinds(text: Str) -> Result[List[Str], Error] {
  var kinds: List[Str] = []
  for line in text.lines() {
    if line.trim() == "" {
      continue
    }
    let decoded = json.decode(line)?
    let record = decoded.require(Map[Any])?
    kinds = kinds.push((record.get("kind") ?? null).require(Str)?)
  }
  Ok(kinds)
}

proc last_tool_result(body: Map[Any]) -> Result[Map[Any], Error] {
  let messages = (body.get("messages") ?? null).require(List[Any])?
  if messages.len() == 0 {
    return Err(xsh_test.TestError.Failed("provider request has no messages"))
  }
  let last = messages[messages.len() - 1].require(Map[Any])?
  let role = (last.get("role") ?? null).require(Str)?
  if role != "tool" {
    return Err(xsh_test.TestError.Failed("expected a tool result message, got role " + role))
  }
  let content = (last.get("content") ?? null).require(Str)?
  Ok(json.decode(content)?.require(Map[Any])?)
}

proc message_texts(body: Map[Any]) -> Result[List[Str], Error] {
  var texts: List[Str] = []
  for item in (body.get("messages") ?? null).require(List[Any])? {
    let message = item.require(Map[Any])?
    texts = texts.push((message.get("content") ?? null).require(Str)?)
  }
  Ok(texts)
}

proc request_model(body: Map[Any]) -> Result[Str, Error] {
  Ok(fx_harness.text_or(fx_harness.get_any(body, "model"), ""))
}

proc subagent_next(ctx: xfx_harness.NextContext) -> Result[fx_harness.Step?, Error] {
  let model = request_model(ctx.body)?
  let index = ctx.requests.len()
  if model == SUBAGENT_CHILD_MODEL {
    if index == 2 {
      return Ok(fx_harness.text_step("child reply one"))
    }
    if index == 4 {
      return Ok(fx_harness.text_step("child reply two"))
    }
    return Err(xsh_test.TestError.Failed(f"unexpected child request {index}"))
  }
  if index == 1 {
    return Ok(fx_harness.calls_step([fx_harness.call("subagent", {action: "spawn", prompt: "child task"})]))
  }
  if index == 3 {
    let spawn_result = last_tool_result(ctx.body)?
    let child_id = fx_harness.text_or(spawn_result.get("session") ?? null, "")
    return Ok(fx_harness.calls_step([fx_harness.call("subagent", {action: "resume", session: child_id, prompt: "follow up"})]))
  }
  if index == 5 {
    return Ok(fx_harness.calls_step([fx_harness.call("subagent", {action: "list"})]))
  }
  if index == 6 {
    return Ok(fx_harness.text_step("parent done"))
  }
  Err(xsh_test.TestError.Failed(f"unexpected provider request {index}"))
}

proc subagent_grandchild_next(ctx: xfx_harness.NextContext) -> Result[fx_harness.Step?, Error] {
  let model = request_model(ctx.body)?
  let index = ctx.requests.len()
  if model == SUBAGENT_CHILD_MODEL {
    if index == 2 {
      return Ok(fx_harness.calls_step([fx_harness.call("subagent", {action: "spawn", prompt: "child task"})]))
    }
    return Err(xsh_test.TestError.Failed(f"unexpected child request {index}"))
  }
  if index == 1 {
    return Ok(fx_harness.calls_step([fx_harness.call("subagent", {action: "spawn", prompt: "child task"})]))
  }
  if index == 3 {
    return Ok(fx_harness.text_step("parent saw grandchild refusal"))
  }
  Err(xsh_test.TestError.Failed(f"unexpected provider request {index}"))
}

proc subagent_denied_next(ctx: xfx_harness.NextContext) -> Result[fx_harness.Step?, Error] {
  let index = ctx.requests.len()
  if index == 1 {
    return Ok(fx_harness.calls_step([fx_harness.call("subagent", {action: "spawn", prompt: "child task"})]))
  }
  if index == 2 {
    return Ok(fx_harness.text_step("parent denied subagent"))
  }
  Err(xsh_test.TestError.Failed(f"unexpected provider request {index}"))
}

proc subagent_spawn_only_next(ctx: xfx_harness.NextContext) -> Result[fx_harness.Step?, Error] {
  let index = ctx.requests.len()
  if index == 1 {
    return Ok(fx_harness.calls_step([fx_harness.call("subagent", {action: "spawn", prompt: "child task"})]))
  }
  Err(xsh_test.TestError.Failed(f"unexpected provider request {index}"))
}

proc subagent_child_ask_next(ctx: xfx_harness.NextContext) -> Result[fx_harness.Step?, Error] {
  let model = request_model(ctx.body)?
  let index = ctx.requests.len()
  if model == SUBAGENT_CHILD_MODEL {
    if index == 2 {
      return Ok(fx_harness.calls_step([fx_harness.call("shell", {action: "run", command: "printf blocked > subagent-shell-marker", timeout_ms: 5000})]))
    }
    if index == 3 {
      return Ok(fx_harness.text_step("child survived denied shell"))
    }
    return Err(xsh_test.TestError.Failed(f"unexpected child request {index}"))
  }
  if index == 1 {
    return Ok(fx_harness.calls_step([fx_harness.call("subagent", {action: "spawn", prompt: "child task"})]))
  }
  if index == 4 {
    return Ok(fx_harness.text_step("parent done after ask denial"))
  }
  Err(xsh_test.TestError.Failed(f"unexpected provider request {index}"))
}


proc subagent_tool_results(body: Map[Any], count: Int) -> Result[List[Map[Any]], Error] {
  let rows = (body.get("messages") ?? null).require(List[Any])?
  var out: List[Map[Any]] = []
  for row in rows[rows.len() - count..] {
    let message = row.require(Map[Any])?
    let content = (message.get("content") ?? null).require(Str)?
    out = out.push(json.decode(content)?.require(Map[Any])?)
  }
  Ok(out)
}

proc subagent_requests_for(requests: List[Any], model: Str) -> Result[Int, Error] {
  var count = 0
  for item in requests {
    let body = item.require(Map[Any])?
    if request_model(body)? == model { count += 1 }
  }
  Ok(count)
}

proc subagent_async_next(ctx: xfx_harness.NextContext) -> Result[fx_harness.Step?, Error] {
  let model = request_model(ctx.body)?
  if model == SUBAGENT_CHILD_MODEL {
    for text in message_texts(ctx.body)? {
      if "task A" in text { return Ok(fx_harness.text_step("child A done")) }
      if "task B" in text { return Ok(fx_harness.text_step("child B done")) }
    }
    return Err(xsh_test.TestError.Failed("child prompt not found"))
  }
  let n = subagent_requests_for(ctx.requests, SUBAGENT_PARENT_MODEL)?
  if n == 1 {
    return Ok(fx_harness.calls_step([
      fx_harness.call("subagent", {action: "start", prompt: "task A"}),
      fx_harness.call("subagent", {action: "start", prompt: "task B"}),
    ]))
  }
  if n == 2 {
    let started = subagent_tool_results(ctx.body, 2)?
    let a = started[0]
    let b = started[1]
    let a_status = (a.get("status") ?? null).require(Str)?
    let b_status = (b.get("status") ?? null).require(Str)?
    xsh_test.expect(a_status == "running" or a_status == "queued", f"start A status {a_status}")?
    xsh_test.expect(b_status == "running" or b_status == "queued", f"start B status {b_status}")?
    let child_a = (a.get("session") ?? null).require(Str)?
    let child_b = (b.get("session") ?? null).require(Str)?
    xsh_test.expect(SUBAGENT_CHILD_ID.matches(child_a) and SUBAGENT_CHILD_ID.matches(child_b) and child_a != child_b, "two distinct 32-hex child ids")?
    (ctx.dir / "child-a").write(child_a)?
    (ctx.dir / "child-b").write(child_b)?
    return Ok(fx_harness.calls_step([fx_harness.call("subagent", {action: "wait", session: child_a, timeout_seconds: 60})]))
  }
  if n == 3 {
    let waited = last_tool_result(ctx.body)?
    xsh_test.same("wait A status", waited.get("status")?.require(Str)?, "completed")?
    xsh_test.same("wait A text", waited.get("text")?.require(Str)?, "child A done")?
    xsh_test.expect((waited.get("timed_out") ?? null) == false, "wait A must not time out")?
    let child_b = (ctx.dir / "child-b").read_text()?
    return Ok(fx_harness.calls_step([
      fx_harness.call("subagent", {action: "status", session: child_b}),
      fx_harness.call("subagent", {action: "list"}),
    ]))
  }
  if n == 4 {
    let results = subagent_tool_results(ctx.body, 2)?
    xsh_test.same("status B status", results[0].get("status")?.require(Str)?, "completed")?
    xsh_test.same("status B text", results[0].get("text")?.require(Str)?, "child B done")?
    let children = results[1].get("children")?.require(List[Any])?
    xsh_test.same_int("listed children", children.len(), 2)?
    for item in children {
      let child = item.require(Map[Any])?
      xsh_test.same("listed child state", child.get("status")?.require(Str)?, "completed")?
    }
    return Ok(fx_harness.text_step("parent done"))
  }
  Err(xsh_test.TestError.Failed(f"unexpected parent request {n}"))
}

proc subagent_async_test(root: Str) -> Result[Unit, Error] {
  let _ = root
  let artifact_path = env.get("XFX_REAL_ARTIFACT") ?? ""
  xsh_test.expect(artifact_path != "", "XFX_REAL_ARTIFACT is not set")?
  let scratch = fs.tempdir()?
  defer { let _ = scratch.close() }
  let base = scratch.host_path()?
  let artifact = xfx_harness.extract_artifact(artifact_path, base / "xfx-artifact")?
  let harness = xfx_harness.create_harness(artifact.binary, base)?
  defer { let _ = xfx_harness.close_harness(harness) }
  let outcome = xfx_harness.run_session(harness,
    prompt: "parent task",
    next: subagent_async_next,
    setup: subagent_setup,
    settings_builder: subagent_parent_builder,
    ask_args: ["ask", "--json", "--no-save", "--timeout", "90"],
    use_mcp: false,
    timeout_ms: 90000)?
  xsh_test.expect(!outcome.timedOut, "xfx async subagent session timed out")?
  xsh_test.expect(exit_code_zero(outcome), "xfx async subagent session failed: " + outcome.stderr.trim())?
  xsh_test.same_int("async provider errors: " + (json.encode(outcome.providerErrors) ?? ""), outcome.providerErrors.len(), 0)?
  let receipt = outcome.result.require(Map[Any])?
  xsh_test.same("async receipt output", receipt.get("output")?.require(Str)?, "parent done")?
  let calls = receipt.get("tool_calls")?.require(List[Any])?
  xsh_test.same_int("async tool calls", calls.len(), 5)?
  for item in calls {
    let call = item.require(Map[Any])?
    xsh_test.same("async tool name", call.get("name")?.require(Str)?, "subagent")?
    xsh_test.same("async tool status", call.get("status")?.require(Str)?, "success")?
  }
  let child_a = (outcome.dir / "child-a").read_text()?
  let child_b = (outcome.dir / "child-b").read_text()?
  let sessions = outcome.profile / "sessions/v2"
  for id in [child_a, child_b] {
    let directory = sessions / id
    xsh_test.expect((directory / "child.json").exists() ?? false, f"child {id} record missing")?
    xsh_test.expect((directory / "log.jsonl").exists() ?? false, f"child {id} log missing")?
  }
  let meta = json.decode((sessions / child_a / "child.json").read_text()?)?.require(Map[Any])?
  let parent = meta.get("parent")?.require(Str)?
  xsh_test.expect(SUBAGENT_CHILD_ID.matches(parent), "child parent must be a 32-hex id")?
  xsh_test.same("child A prompt", meta.get("prompt")?.require(Str)?, "task A")?
  let observe_env: Map[Str] = {
    HOME: outcome.home.display(), FX_HOME: outcome.profile.display(), XFX_STATE_HOME: outcome.state.display(),
    PATH: harness.shellPath, TMPDIR: outcome.dir.display(), SHELL: "/bin/sh",
  }
  let observed_run = xfx_harness.run_isolated(base, observe_env, [artifact.binary, "observe", "--json"])?
  xsh_test.same_int("async observe exit: " + observed_run.err, observed_run.code, 0)?
  let observed = json.decode(observed_run.out.trim())?.require(Map[Any])?
  let observed_session = observed.get("session")?.require(Map[Any])?
  let lineage = observed_session.get("lineage")?.require(Map[Any])?
  xsh_test.same("observed child lineage parent", lineage.get("parent_id")?.require(Str)?, parent)?
  xsh_test.same("observed child lineage relation", lineage.get("relation")?.require(Str)?, "subagent")?
  Ok(())
}

proc subagent_admit_next(ctx: xfx_harness.NextContext) -> Result[fx_harness.Step?, Error] {
  let model = request_model(ctx.body)?
  if model == SUBAGENT_CHILD_MODEL {
    let n = subagent_requests_for(ctx.requests, SUBAGENT_CHILD_MODEL)?
    if n == 1 {
      return Ok(fx_harness.calls_step([fx_harness.call("write_file", {path: "src/other.txt", content: "nope\n"})]))
    }
    if n == 2 {
      let denied = last_tool_result(ctx.body)?
      let problem = (denied.get("error") ?? null).require(Map[Any])?
      xsh_test.same("out-of-scope write error type", problem.get("type")?.require(Str)?, "tool_scope_error")?
      xsh_test.same("out-of-scope write reason", problem.get("reason")?.require(Str)?, "out_of_scope")?
      return Ok(fx_harness.calls_step([fx_harness.call("write_file", {path: "src/app.txt", content: "changed\n"})]))
    }
    if n == 3 {
      let rows = (ctx.body.get("messages") ?? null).require(List[Any])?
      let tail = rows[-1].require(Map[Any])?
      let text = (tail.get("content") ?? null).require(Str)?
      xsh_test.expect(text.starts_with("wrote src/app.txt"), "in-scope write result: " + text)?
      return Ok(fx_harness.calls_step([fx_harness.call("write_file", {path: "new-outside.txt", content: "x\n"})]))
    }
    let denied = last_tool_result(ctx.body)?
    let problem = (denied.get("error") ?? null).require(Map[Any])?
    xsh_test.same("new-file write error type", problem.get("type")?.require(Str)?, "tool_scope_error")?
    return Ok(fx_harness.text_step("child done"))
  }
  let n = subagent_requests_for(ctx.requests, SUBAGENT_PARENT_MODEL)?
  if n == 1 {
    return Ok(fx_harness.calls_step([fx_harness.call("subagent", {action: "start", prompt: "edit app", admission: {writable_paths: ["src/app.txt"]}})]))
  }
  if n == 2 {
    let started = last_tool_result(ctx.body)?
    let status = started.get("status")?.require(Str)?
    xsh_test.expect(status == "running" or status == "queued", f"admitted start status {status}")?
    let id = started.get("session")?.require(Str)?
    return Ok(fx_harness.calls_step([fx_harness.call("subagent", {action: "wait", session: id, timeout_seconds: 60})]))
  }
  if n == 3 {
    let waited = last_tool_result(ctx.body)?
    xsh_test.same("admitted child status", waited.get("status")?.require(Str)?, "completed")?
    xsh_test.same("admitted child text", waited.get("text")?.require(Str)?, "child done")?
    return Ok(fx_harness.text_step("parent done"))
  }
  Err(xsh_test.TestError.Failed(f"unexpected parent request {n}"))
}

proc subagent_admit_builder(port: Int, workspace: Path) -> Result[Map[Any], Error] {
  let _ = workspace
  var tools: List[Any] = ["read_file", "write_file", "subagent"]
  var permission: Map[Any] = {"*": "deny", read: "allow", edit: "allow", subagent: "allow"}
  Ok(subagent_settings(port, tools, permission, {model: SUBAGENT_CHILD_MODEL, effort: SUBAGENT_CHILD_EFFORT, max_steps: 8, timeout_seconds: 30}))
}

proc subagent_admit_git(dir: Path, words: List[Str]) -> Result[Str, Error] {
  let ran = try run.capture --text --timeout=60s git -C $dir.display() -c "user.name=fixture" -c "user.email=fixture@example.invalid" @words
  xsh_test.expect(ran.status.ok, "git failed: " + ran.stderr.trim())?
  Ok(ran.stdout.trim())
}

proc subagent_admit_setup(ctx: xfx_harness.SetupContext) -> Result[Unit, Error] {
  let ws = ctx.workspace
  let _ = subagent_admit_git(ws, ["init", "-q", "-b", "main"])?
  (ws / "README.md").write("readme\n")?
  (ws / "src").mkdir(parents: true)?
  (ws / "src" / "app.txt").write("app\n")?
  (ws / "src" / "other.txt").write("other\n")?
  (ws / "outside.txt").write("outside\n")?
  let _ = subagent_admit_git(ws, ["add", "."])?
  let _ = subagent_admit_git(ws, ["commit", "-q", "-m", "init"])?
  Ok(())
}

proc subagent_admit_test(root: Str) -> Result[Unit, Error] {
  let _ = root
  let artifact_path = env.get("XFX_REAL_ARTIFACT") ?? ""
  xsh_test.expect(artifact_path != "", "XFX_REAL_ARTIFACT is not set")?
  let scratch = fs.tempdir()?
  defer { let _ = scratch.close() }
  let base = scratch.host_path()?
  let artifact = xfx_harness.extract_artifact(artifact_path, base / "xfx-artifact")?
  let harness = xfx_harness.create_harness(artifact.binary, base)?
  defer { let _ = xfx_harness.close_harness(harness) }
  let outcome = xfx_harness.run_session(harness,
    prompt: "admit a bounded child",
    next: subagent_admit_next,
    setup: subagent_admit_setup,
    settings_builder: subagent_admit_builder,
    ask_args: ["ask", "--json", "--no-save", "--timeout", "120"],
    use_mcp: false,
    timeout_ms: 120000)?
  xsh_test.expect(!outcome.timedOut, "xfx admission session timed out")?
  xsh_test.expect(exit_code_zero(outcome), "xfx admission session failed: " + outcome.stderr.trim())?
  xsh_test.same_int("admission provider errors: " + (json.encode(outcome.providerErrors) ?? ""), outcome.providerErrors.len(), 0)?
  let receipt = outcome.result.require(Map[Any])?
  xsh_test.same("admission receipt output", receipt.get("output")?.require(Str)?, "parent done")?
  let sessions = outcome.profile / "sessions/v2"
  var children: List[Str] = []
  for entry in fs.children(sessions, ordered: true)? {
    if entry.kind == "dir" { children = children.push(entry.name) }
  }
  xsh_test.same_int("admitted children", children.len(), 1)?
  let child = children[0]
  xsh_test.expect(SUBAGENT_CHILD_ID.matches(child), "admitted child id must be 32 hex")?
  let meta = json.decode((sessions / child / "child.json").read_text()?)?.require(Map[Any])?
  let worktree = meta.get("worktree")?.require(Str)?
  let branch = meta.get("branch")?.require(Str)?
  xsh_test.has("admitted worktree", worktree, ".work/wt/child-")?
  xsh_test.has("admitted branch", branch, "child/")?
  xsh_test.same("in-scope write", fp"{worktree}/src/app.txt".read_text()?, "changed\n")?
  xsh_test.same("out-of-scope file kept", fp"{worktree}/src/other.txt".read_text()?, "other\n")?
  xsh_test.expect(!(fp"{worktree}/new-outside.txt".exists() ?? true), "out-of-scope file was created")?
  xsh_test.same("parent checkout unchanged", (outcome.workspace / "src" / "app.txt").read_text()?, "app\n")?
  Ok(())
}

proc subagent_question_next(ctx: xfx_harness.NextContext) -> Result[fx_harness.Step?, Error] {
  let model = request_model(ctx.body)?
  if model == SUBAGENT_CHILD_MODEL {
    let n = subagent_requests_for(ctx.requests, SUBAGENT_CHILD_MODEL)?
    if n == 1 {
      return Ok(fx_harness.calls_step([fx_harness.call("question", {text: "which file?"})]))
    }
    let texts = message_texts(ctx.body)?
    xsh_test.same("child question answer", texts[-1], "use blue.txt")?
    return Ok(fx_harness.text_step("child answered"))
  }
  let n = subagent_requests_for(ctx.requests, SUBAGENT_PARENT_MODEL)?
  if n == 1 {
    return Ok(fx_harness.calls_step([fx_harness.call("subagent", {action: "start", prompt: "ask parent"})]))
  }
  if n == 2 {
    let started = last_tool_result(ctx.body)?
    let id = started.get("session")?.require(Str)?
    (ctx.dir / "child").write(id)?
    return Ok(fx_harness.calls_step([fx_harness.call("subagent", {action: "wait", session: id, timeout_seconds: 20})]))
  }
  if n == 3 {
    let waited = last_tool_result(ctx.body)?
    xsh_test.same("waiting child state", waited.get("status")?.require(Str)?, "question")?
    xsh_test.expect((waited.get("timed_out") ?? null) == false, "a question wait must not time out")?
    let pending = (waited.get("question") ?? null).require(Map[Any])?
    xsh_test.same("pending question text", pending.get("text")?.require(Str)?, "which file?")?
    xsh_test.expect((pending.get("answered_at") ?? null) == null, "pending question must be unanswered")?
    (ctx.dir / "question").write(pending.get("id")?.require(Str)?)?
    let id = (ctx.dir / "child").read_text()?
    return Ok(fx_harness.calls_step([fx_harness.call("subagent", {action: "steer", session: id, text: "nudge"})]))
  }
  if n == 4 {
    let refused = (last_tool_result(ctx.body)?.get("error") ?? null).require(Str)?
    xsh_test.has("steer refused while a question is pending", refused, "answer it first")?
    let id = (ctx.dir / "child").read_text()?
    let question_id = (ctx.dir / "question").read_text()?
    return Ok(fx_harness.calls_step([fx_harness.call("subagent", {action: "answer", session: id, question: question_id, text: "use blue.txt"})]))
  }
  if n == 5 {
    let answered = last_tool_result(ctx.body)?
    xsh_test.same("answer status", answered.get("status")?.require(Str)?, "running")?
    xsh_test.same("answer question id", answered.get("answered")?.require(Str)?, (ctx.dir / "question").read_text()?)?
    let id = (ctx.dir / "child").read_text()?
    return Ok(fx_harness.calls_step([fx_harness.call("subagent", {action: "wait", session: id, timeout_seconds: 20})]))
  }
  if n == 6 {
    let waited = last_tool_result(ctx.body)?
    xsh_test.same("answered child status", waited.get("status")?.require(Str)?, "completed")?
    xsh_test.same("answered child text", waited.get("text")?.require(Str)?, "child answered")?
    return Ok(fx_harness.text_step("parent done"))
  }
  Err(xsh_test.TestError.Failed(f"unexpected parent request {n}"))
}

proc subagent_question_test(root: Str) -> Result[Unit, Error] {
  let _ = root
  let artifact_path = env.get("XFX_REAL_ARTIFACT") ?? ""
  xsh_test.expect(artifact_path != "", "XFX_REAL_ARTIFACT is not set")?
  let scratch = fs.tempdir()?
  defer { let _ = scratch.close() }
  let base = scratch.host_path()?
  let artifact = xfx_harness.extract_artifact(artifact_path, base / "xfx-artifact")?
  let harness = xfx_harness.create_harness(artifact.binary, base)?
  defer { let _ = xfx_harness.close_harness(harness) }
  let outcome = xfx_harness.run_session(harness,
    prompt: "start an asking child",
    next: subagent_question_next,
    setup: subagent_setup,
    settings_builder: subagent_parent_builder,
    ask_args: ["ask", "--json", "--no-save", "--timeout", "90"],
    use_mcp: false,
    timeout_ms: 90000)?
  xsh_test.expect(!outcome.timedOut, "xfx question session timed out")?
  xsh_test.expect(exit_code_zero(outcome), "xfx question session failed: " + outcome.stderr.trim() + " provider errors: " + (json.encode(outcome.providerErrors) ?? ""))?
  xsh_test.same_int("question provider errors: " + (json.encode(outcome.providerErrors) ?? ""), outcome.providerErrors.len(), 0)?
  xsh_test.same("question receipt output", outcome.result.require(Map[Any])?.get("output")?.require(Str)?, "parent done")?
  Ok(())
}

proc subagent_steer_next(ctx: xfx_harness.NextContext) -> Result[fx_harness.Step?, Error] {
  let model = request_model(ctx.body)?
  if model == SUBAGENT_CHILD_MODEL {
    let n = subagent_requests_for(ctx.requests, SUBAGENT_CHILD_MODEL)?
    let released = ctx.dir / "steer-released"
    if n == 1 {
      if !(released.exists() ?? false) { return Ok(null) }
      return Ok(fx_harness.calls_step([fx_harness.call("read_file", {path: "README.md"})]))
    }
    if n == 2 {
      let found = [text for text in message_texts(ctx.body)? if "focus on tests" in text]
      xsh_test.expect(found.len() == 1, f"steering note delivered once: {found.len()}")?
      return Ok(fx_harness.text_step("child steered"))
    }
    return Err(xsh_test.TestError.Failed(f"unexpected child request {n}"))
  }
  let n = subagent_requests_for(ctx.requests, SUBAGENT_PARENT_MODEL)?
  if n == 1 {
    return Ok(fx_harness.calls_step([fx_harness.call("subagent", {action: "start", prompt: "steer me"})]))
  }
  if n == 2 {
    let started = last_tool_result(ctx.body)?
    let id = started.get("session")?.require(Str)?
    (ctx.dir / "child").write(id)?
    return Ok(fx_harness.calls_step([fx_harness.call("subagent", {action: "steer", session: id, text: "focus on tests"})]))
  }
  if n == 3 {
    let steered = last_tool_result(ctx.body)?
    xsh_test.same("steer status", steered.get("status")?.require(Str)?, "running")?
    xsh_test.expect((steered.get("steered") ?? null) == true, "steer accepted")?
    (ctx.dir / "steer-released").write("1")?
    let id = (ctx.dir / "child").read_text()?
    return Ok(fx_harness.calls_step([fx_harness.call("subagent", {action: "wait", session: id, timeout_seconds: 40})]))
  }
  if n == 4 {
    let waited = last_tool_result(ctx.body)?
    xsh_test.same("steered child status", waited.get("status")?.require(Str)?, "completed")?
    xsh_test.same("steered child text", waited.get("text")?.require(Str)?, "child steered")?
    xsh_test.same_int("steered child steers", waited.get("steers")?.require(Int)?, 1)?
    return Ok(fx_harness.text_step("parent done"))
  }
  Err(xsh_test.TestError.Failed(f"unexpected parent request {n}"))
}

proc subagent_steer_test(root: Str) -> Result[Unit, Error] {
  let _ = root
  let artifact_path = env.get("XFX_REAL_ARTIFACT") ?? ""
  xsh_test.expect(artifact_path != "", "XFX_REAL_ARTIFACT is not set")?
  let scratch = fs.tempdir()?
  defer { let _ = scratch.close() }
  let base = scratch.host_path()?
  let artifact = xfx_harness.extract_artifact(artifact_path, base / "xfx-artifact")?
  let harness = xfx_harness.create_harness(artifact.binary, base)?
  defer { let _ = xfx_harness.close_harness(harness) }
  let outcome = xfx_harness.run_session(harness,
    prompt: "steer a child",
    next: subagent_steer_next,
    setup: subagent_setup,
    settings_builder: subagent_parent_builder,
    ask_args: ["ask", "--json", "--no-save", "--timeout", "90"],
    use_mcp: false,
    timeout_ms: 90000)?
  xsh_test.expect(!outcome.timedOut, "xfx steer session timed out")?
  xsh_test.expect(exit_code_zero(outcome), "xfx steer session failed: " + outcome.stderr.trim() + " provider errors: " + (json.encode(outcome.providerErrors) ?? ""))?
  xsh_test.same_int("steer provider errors: " + (json.encode(outcome.providerErrors) ?? ""), outcome.providerErrors.len(), 0)?
  xsh_test.same("steer receipt output", outcome.result.require(Map[Any])?.get("output")?.require(Str)?, "parent done")?
  Ok(())
}

proc subagent_cancel_next(ctx: xfx_harness.NextContext) -> Result[fx_harness.Step?, Error] {
  let model = request_model(ctx.body)?
  if model == SUBAGENT_CHILD_MODEL {
    return Ok(null)
  }
  let n = subagent_requests_for(ctx.requests, SUBAGENT_PARENT_MODEL)?
  if n == 1 {
    return Ok(fx_harness.calls_step([fx_harness.call("subagent", {action: "start", prompt: "cancel me"})]))
  }
  if n == 2 {
    let started = last_tool_result(ctx.body)?
    let id = started.get("session")?.require(Str)?
    (ctx.dir / "child").write(id)?
    return Ok(fx_harness.calls_step([fx_harness.call("subagent", {action: "cancel", session: id})]))
  }
  if n == 3 {
    let cancelled = last_tool_result(ctx.body)?
    xsh_test.same("cancelled child status", cancelled.get("status")?.require(Str)?, "cancelled")?
    xsh_test.expect((cancelled.get("cancelled") ?? null) == true, "cancel accepted")?
    let id = (ctx.dir / "child").read_text()?
    return Ok(fx_harness.calls_step([fx_harness.call("subagent", {action: "status", session: id})]))
  }
  if n == 4 {
    let checked = last_tool_result(ctx.body)?
    xsh_test.same("status after cancel", checked.get("status")?.require(Str)?, "cancelled")?
    return Ok(fx_harness.text_step("parent done"))
  }
  Err(xsh_test.TestError.Failed(f"unexpected parent request {n}"))
}

proc subagent_cancel_test(root: Str) -> Result[Unit, Error] {
  let _ = root
  let artifact_path = env.get("XFX_REAL_ARTIFACT") ?? ""
  xsh_test.expect(artifact_path != "", "XFX_REAL_ARTIFACT is not set")?
  let scratch = fs.tempdir()?
  defer { let _ = scratch.close() }
  let base = scratch.host_path()?
  let artifact = xfx_harness.extract_artifact(artifact_path, base / "xfx-artifact")?
  let harness = xfx_harness.create_harness(artifact.binary, base)?
  defer { let _ = xfx_harness.close_harness(harness) }
  let outcome = xfx_harness.run_session(harness,
    prompt: "cancel a child",
    next: subagent_cancel_next,
    setup: subagent_setup,
    settings_builder: subagent_parent_builder,
    ask_args: ["ask", "--json", "--no-save", "--timeout", "90"],
    use_mcp: false,
    timeout_ms: 90000)?
  xsh_test.expect(!outcome.timedOut, "xfx cancel session timed out")?
  xsh_test.expect(exit_code_zero(outcome), "xfx cancel session failed: " + outcome.stderr.trim() + " provider errors: " + (json.encode(outcome.providerErrors) ?? ""))?
  xsh_test.same_int("cancel provider errors: " + (json.encode(outcome.providerErrors) ?? ""), outcome.providerErrors.len(), 0)?
  xsh_test.same("cancel receipt output", outcome.result.require(Map[Any])?.get("output")?.require(Str)?, "parent done")?
  Ok(())
}


proc subagent_routes_builder(port: Int, workspace: Path) -> Result[Map[Any], Error] {
  let _ = workspace
  var provider: Map[Any] = {protocol: "openai-chat-completions", base_url: f"http://127.0.0.1:{port}/v1", auth: {type: "none"}}
  var providers: Map[Any] = {}
  providers["omlx"] = provider
  var models: Map[Any] = {}
  models["omlx"] = SUBAGENT_PARENT_MODEL
  var permission: Map[Any] = {"*": "deny", read: "allow", toolbox: "allow", subagent: "allow"}
  var routes: List[Any] = [
    {provider: "omlx", model: "route-a-model", effort: "high"},
    {provider: "omlx", model: "route-b-model", effort: "high"},
  ]
  var block: Map[Any] = {model: SUBAGENT_CHILD_MODEL, effort: SUBAGENT_CHILD_EFFORT, max_steps: 4, timeout_seconds: 30, routes: routes}
  Ok({provider: "omlx", models: models, providers: providers, effort: "low", tools: ["read_file", "toolbox", "subagent"], permission: permission, subagent: block,
      auto_upgrade: false, cache_warming: false, session_titles: false, max_agent_steps: 30, context: false})
}

proc subagent_routes_next(ctx: xfx_harness.NextContext) -> Result[fx_harness.Step?, Error] {
  let model = request_model(ctx.body)?
  if model != SUBAGENT_PARENT_MODEL {
    if model == "route-a-model" {
      return Ok(fx_harness.failure_step("usage limit reached for this route"))
    }
    if model == "route-b-model" {
      return Ok(fx_harness.text_step("child fallback done"))
    }
    return Err(xsh_test.TestError.Failed("unexpected child route model " + model))
  }
  let n = subagent_requests_for(ctx.requests, SUBAGENT_PARENT_MODEL)?
  if n == 1 {
    return Ok(fx_harness.calls_step([fx_harness.call("subagent", {action: "start", prompt: "fall back"})]))
  }
  if n == 2 {
    let started = last_tool_result(ctx.body)?
    let id = started.get("session")?.require(Str)?
    (ctx.dir / "child").write(id)?
    return Ok(fx_harness.calls_step([fx_harness.call("subagent", {action: "wait", session: id, timeout_seconds: 60})]))
  }
  if n == 3 {
    let waited = last_tool_result(ctx.body)?
    xsh_test.same("fallback child status", waited.get("status")?.require(Str)?, "completed")?
    xsh_test.same("fallback child text", waited.get("text")?.require(Str)?, "child fallback done")?
    let route = (waited.get("route") ?? null).require(Map[Any])?
    xsh_test.same("fallback route model", route.get("model")?.require(Str)?, "route-b-model")?
    xsh_test.same("fallback route provider", route.get("provider")?.require(Str)?, "omlx")?
    let tried = waited.get("routes_tried")?.require(List[Any])?
    xsh_test.same_int("fallback routes tried", tried.len(), 2)?
    xsh_test.same("first tried route", tried[0].require(Str)?, "omlx/route-a-model@high")?
    xsh_test.same("second tried route", tried[1].require(Str)?, "omlx/route-b-model@high")?
    let detail = (waited.get("fallback_detail") ?? null).require(Str)?
    xsh_test.has("fallback detail names the refused route", detail, "route-a-model")?
    xsh_test.has("fallback detail keeps the refusal", detail, "usage limit")?
    return Ok(fx_harness.text_step("parent done"))
  }
  Err(xsh_test.TestError.Failed(f"unexpected parent request {n}"))
}

proc subagent_routes_test(root: Str) -> Result[Unit, Error] {
  let _ = root
  let artifact_path = env.get("XFX_REAL_ARTIFACT") ?? ""
  xsh_test.expect(artifact_path != "", "XFX_REAL_ARTIFACT is not set")?
  let scratch = fs.tempdir()?
  defer { let _ = scratch.close() }
  let base = scratch.host_path()?
  let artifact = xfx_harness.extract_artifact(artifact_path, base / "xfx-artifact")?
  let harness = xfx_harness.create_harness(artifact.binary, base)?
  defer { let _ = xfx_harness.close_harness(harness) }
  let outcome = xfx_harness.run_session(harness,
    prompt: "fall back on a refused route",
    next: subagent_routes_next,
    settings_builder: subagent_routes_builder,
    ask_args: ["ask", "--json", "--no-save", "--timeout", "90"],
    use_mcp: false,
    timeout_ms: 90000)?
  xsh_test.expect(!outcome.timedOut, "xfx routes session timed out")?
  xsh_test.expect(exit_code_zero(outcome), "xfx routes session failed: " + outcome.stderr.trim() + " provider errors: " + (json.encode(outcome.providerErrors) ?? ""))?
  xsh_test.same("routes receipt output", outcome.result.require(Map[Any])?.get("output")?.require(Str)?, "parent done")?
  let store_path = outcome.workspace / ".work" / "xfx" / "exhaustion.json"
  xsh_test.expect((store_path.exists() ?? false), "the exhaustion store was not written")?
  let store = json.decode(store_path.read_text()?)?.require(Map[Any])?
  xsh_test.same_int("exhaustion store version", store.get("v")?.require(Int)?, 1)?
  let routes = store.get("routes")?.require(Map[Any])?
  let entry = (routes.get("omlx/route-a-model") ?? null).require(Map[Any])?
  xsh_test.same("refused route reason", entry.get("reason")?.require(Str)?, "usage_limit")?
  let reset_at = entry.get("reset_at")?.require(Int)?
  let recorded_at = entry.get("recorded_at")?.require(Int)?
  xsh_test.expect(reset_at > recorded_at, "the refused route keeps a future cooldown")?
  let source = (entry.get("source") ?? null).require(Str)?
  xsh_test.has("refusal source keeps the provider message", source, "usage limit reached")?
  xsh_test.expect(!("omlx/route-b-model" in routes), "the answering route must not be recorded as exhausted")?
  Ok(())
}


proc subagent_handoff_a_next(ctx: xfx_harness.NextContext) -> Result[fx_harness.Step?, Error> {
  let model = request_model(ctx.body)?
  if model == SUBAGENT_CHILD_MODEL {
    return Ok(fx_harness.text_step("child reply one"))
  }
  let n = subagent_requests_for(ctx.requests, SUBAGENT_PARENT_MODEL)?
  if n == 1 {
    return Ok(fx_harness.calls_step([fx_harness.call("subagent", {action: "start", prompt: "child task"})]))
  }
  if n == 2 {
    let started = last_tool_result(ctx.body)?
    let id = (started.get("session") ?? null).require(Str)?
    (ctx.dir / "handoff-child").write(id)?
    return Ok(fx_harness.calls_step([fx_harness.call("subagent", {action: "wait", session: id, timeout_seconds: 60})]))
  }
  if n == 3 {
    let waited = last_tool_result(ctx.body)?
    xsh_test.same("handoff child first status", waited.get("status")?.require(Str)?, "completed")?
    xsh_test.same("handoff child first text", waited.get("text")?.require(Str)?, "child reply one")?
    return Ok(fx_harness.text_step("parent A done"))
  }
  Err(xsh_test.TestError.Failed(f"unexpected parent A request {n}"))
}

proc subagent_handoff_b_next(ctx: xfx_harness.NextContext) -> Result[fx_harness.Step?, Error] {
  let model = request_model(ctx.body)?
  if model == SUBAGENT_CHILD_MODEL {
    let messages = message_texts(ctx.body)?
    xsh_test.same("handoff child retained history", messages.join("|"), "child task|child reply one|follow up after handoff")?
    return Ok(fx_harness.text_step("child handoff reply"))
  }
  let n = subagent_requests_for(ctx.requests, SUBAGENT_PARENT_MODEL)?
  let id = (ctx.dir / "handoff-child").read_text()?
  if n == 1 {
    return Ok(fx_harness.calls_step([fx_harness.call("subagent", {action: "status", session: id})]))
  }
  if n == 2 {
    let status = last_tool_result(ctx.body)?
    xsh_test.same("handoff status before resume", status.get("status")?.require(Str)?, "completed")?
    xsh_test.same("handoff status text", status.get("text")?.require(Str)?, "child reply one")?
    let owner_a = (ctx.dir / "handoff-owner-a").read_text()?
    xsh_test.expect((status.get("owner") ?? null).require(Str)? == owner_a, "status owner is the first parent")?
    return Ok(fx_harness.calls_step([fx_harness.call("subagent", {action: "resume", session: id, prompt: "follow up after handoff"})]))
  }
  if n == 3 {
    let resumed = last_tool_result(ctx.body)?
    xsh_test.same("handoff resume status", resumed.get("status")?.require(Str)?, "completed")?
    xsh_test.same("handoff resume text", resumed.get("text")?.require(Str)?, "child handoff reply")?
    return Ok(fx_harness.text_step("parent B done"))
  }
  Err(xsh_test.TestError.Failed(f"unexpected parent B request {n}"))
}

proc subagent_handoff_test(root: Str) -> Result[Unit, Error] {
  let _ = root
  let artifact_path = env.get("XFX_REAL_ARTIFACT") ?? ""
  xsh_test.expect(artifact_path != "", "XFX_REAL_ARTIFACT is not set")?
  let scratch = fs.tempdir()?
  defer { let _ = scratch.close() }
  let base = scratch.host_path()?
  let artifact = xfx_harness.extract_artifact(artifact_path, base / "xfx-artifact")?
  let harness = xfx_harness.create_harness(artifact.binary, base)?
  defer { let _ = xfx_harness.close_harness(harness) }
  let first = xfx_harness.run_session(harness,
    prompt: "parent A task",
    next: subagent_handoff_a_next,
    setup: subagent_setup,
    settings_builder: subagent_parent_builder,
    ask_args: ["ask", "--json", "--no-save", "--timeout", "90"],
    use_mcp: false,
    timeout_ms: 90000)?
  xsh_test.expect(!first.timedOut, "handoff parent A timed out")?
  xsh_test.expect(exit_code_zero(first), "handoff parent A failed: " + first.stderr.trim())?
  xsh_test.same("handoff parent A output", first.result.require(Map[Any])?.get("output")?.require(Str)?, "parent A done")?
  let child = (first.dir / "handoff-child").read_text()?
  let child_dir = first.profile / "sessions/v2" / child
  let meta = json.decode((child_dir / "child.json").read_text()?)?.require(Map[Any])?
  let owner_a = meta.get("parent")?.require(Str)?
  (first.dir / "handoff-owner-a").write(owner_a)?
  xsh_test.same("handoff initial owner", meta.get("owner")?.require(Str)?, owner_a)?
  xsh_test.same_int("handoff initial owner_history", meta.get("owner_history")?.require(List[Any])?.len() ?? -1, 0)?
  let second = xfx_harness.run_session(harness,
    prompt: "parent B task",
    next: subagent_handoff_b_next,
    reuse_dir: first.dir,
    settings_builder: subagent_parent_builder,
    ask_args: ["ask", "--json", "--no-save", "--timeout", "90"],
    use_mcp: false,
    timeout_ms: 90000)?
  xsh_test.expect(!second.timedOut, "handoff parent B timed out")?
  xsh_test.expect(exit_code_zero(second), "handoff parent B failed: " + second.stderr.trim() + " provider errors: " + (json.encode(second.providerErrors) ?? ""))?
  xsh_test.same("handoff parent B output", second.result.require(Map[Any])?.get("output")?.require(Str)?, "parent B done")?
  let after = json.decode((child_dir / "child.json").read_text()?)?.require(Map[Any])?
  let owner_b = (after.get("owner") ?? null).require(Str)?
  xsh_test.expect(SUBAGENT_CHILD_ID.matches(owner_b), "the second parent session id is not 32 hex")?
  xsh_test.expect(owner_b != owner_a and owner_b != child, "the second parent must be a different session")?
  xsh_test.same("handoff owner after resume", after.get("owner")?.require(Str)?, owner_b)?
  let history = after.get("owner_history")?.require(List[Any])?
  xsh_test.same_int("handoff owner_history length", history.len(), 1)?
  let change = history[0].require(Map[Any])?
  xsh_test.same("handoff owner_history previous owner", change.get("session")?.require(Str)?, owner_a)?
  xsh_test.expect((change.get("at") ?? null) is Int, "handoff owner_history at must be an Int")?
  Ok(())
}

proc exit_code_of(outcome: xfx_harness.Outcome) -> Int {
  if let exit = outcome.exit {
    if let code = exit.code {
      return code
    }
  }
  -1
}

proc test_subagent_fixture_settings() -> Result[Unit, Error] {
  let settings = subagent_settings(8000, subagent_parent_tools(), subagent_permission("allow"), subagent_block())
  xsh_test.same("provider", settings.get("provider")?.require(Str)?, "omlx")?
  xsh_test.same("parent model", settings.get("models")?.require(Map[Any])?.get("omlx")?.require(Str)?, SUBAGENT_PARENT_MODEL)?
  xsh_test.same("parent effort", settings.get("effort")?.require(Str)?, SUBAGENT_PARENT_EFFORT)?
  xsh_test.same("parent tools", text_list(settings.get("tools")?).join(","), "read_file,toolbox,subagent")?
  let permission = settings.get("permission")?.require(Map[Any])?
  xsh_test.same("subagent permission", permission.get("subagent")?.require(Str)?, "allow")?
  let block = settings.get("subagent")?.require(Map[Any])?
  xsh_test.same("child model", block.get("model")?.require(Str)?, SUBAGENT_CHILD_MODEL)?
  xsh_test.same("child effort", block.get("effort")?.require(Str)?, SUBAGENT_CHILD_EFFORT)?
  xsh_test.same_int("child max_steps", block.get("max_steps")?.require(Int)?, SUBAGENT_MAX_STEPS)?
  xsh_test.same_int("child timeout_seconds", block.get("timeout_seconds")?.require(Int)?, SUBAGENT_TIMEOUT_SECONDS)?
  Ok(())
}

proc test_subagent_child_workflow(root: Str) -> Result[Unit, Error] {
  let _ = root
  let artifact_path = env.get("XFX_REAL_ARTIFACT") ?? ""
  xsh_test.expect(artifact_path != "", "XFX_REAL_ARTIFACT is not set")?
  let scratch = fs.tempdir()?
  defer { let _ = scratch.close() }
  let base = scratch.host_path()?
  let artifact = xfx_harness.extract_artifact(artifact_path, base / "xfx-artifact")?
  let harness = xfx_harness.create_harness(artifact.binary, base)?
  defer { let _ = xfx_harness.close_harness(harness) }
  let outcome = xfx_harness.run_session(harness,
    prompt: "parent task",
    next: subagent_next,
    setup: subagent_setup,
    settings_builder: subagent_parent_builder,
    ask_args: ["ask", "--json", "--no-save", "--timeout", "60"],
    use_mcp: false,
    timeout_ms: 60000)?
  xsh_test.expect(!outcome.timedOut, "xfx subagent session timed out")?
  xsh_test.expect(exit_code_zero(outcome), "xfx subagent session failed: " + outcome.stderr.trim())?
  xsh_test.same_int("provider errors", outcome.providerErrors.len(), 0)?
  let receipt = outcome.result.require(Map[Any])?
  xsh_test.same("receipt output", receipt.get("output")?.require(Str)?, "parent done")?
  xsh_test.same("receipt model", receipt.get("model")?.require(Str)?, SUBAGENT_PARENT_MODEL)?
  let parent_calls = receipt.get("tool_calls")?.require(List[Any])?
  xsh_test.same_int("parent tool call count", parent_calls.len(), 3)?
  for index in range(parent_calls.len()) {
    let call = parent_calls[index].require(Map[Any])?
    xsh_test.same(f"parent tool call {index} name", call.get("name")?.require(Str)?, "subagent")?
    xsh_test.same(f"parent tool call {index} status", call.get("status")?.require(Str)?, "success")?
  }
  xsh_test.same_int("provider requests", outcome.requests.len(), 6)?
  let parent_request_1 = outcome.requests[0].require(Map[Any])?
  let child_request_1 = outcome.requests[1].require(Map[Any])?
  let parent_request_2 = outcome.requests[2].require(Map[Any])?
  let child_request_2 = outcome.requests[3].require(Map[Any])?
  let parent_request_3 = outcome.requests[4].require(Map[Any])?
  let parent_request_4 = outcome.requests[5].require(Map[Any])?
  xsh_test.same("parent request 1 model", request_model(parent_request_1)?, SUBAGENT_PARENT_MODEL)?
  xsh_test.same("parent request 1 effort", parent_request_1.get("reasoning_effort")?.require(Str)?, SUBAGENT_PARENT_EFFORT)?
  xsh_test.same("parent offered tools", (offered_tool_names(parent_request_1) |> sort()).join(","),
    "mcp_subagent_fixture_data,mcp_subagent_fixture_echo,mcp_subagent_fixture_files,mcp_subagent_fixture_touch,read_file,subagent,toolbox")?
  xsh_test.same("child request 1 model", request_model(child_request_1)?, SUBAGENT_CHILD_MODEL)?
  xsh_test.same("child request 1 effort", child_request_1.get("reasoning_effort")?.require(Str)?, SUBAGENT_CHILD_EFFORT)?
  xsh_test.same("child offered tools", offered_tool_names(child_request_1).join(","), "read_file")?
  let child_messages_1 = message_texts(child_request_1)?
  xsh_test.same("child request 1 messages", child_messages_1.join("|"), "child task")?
  let spawn_result = last_tool_result(parent_request_2)?
  let child_id = spawn_result.get("session")?.require(Str)?
  xsh_test.expect(SUBAGENT_CHILD_ID.matches(child_id), "spawn session must be a 32-hex child id")?
  xsh_test.same("spawn status", spawn_result.get("status")?.require(Str)?, "completed")?
  xsh_test.same("spawn text", spawn_result.get("text")?.require(Str)?, "child reply one")?
  let spawn_steps = spawn_result.get("steps") ?? null
  xsh_test.expect(spawn_steps is Int, "spawn steps must be an Int")?
  let spawn_usage = spawn_result.get("usage")?.require(Map[Any])?
  xsh_test.same_int("spawn input tokens", spawn_usage.get("input_tokens")?.require(Int)?, 1)?
  xsh_test.same_int("spawn output tokens", spawn_usage.get("output_tokens")?.require(Int)?, 1)?
  xsh_test.same("child request 2 model", request_model(child_request_2)?, SUBAGENT_CHILD_MODEL)?
  xsh_test.same("child request 2 effort", child_request_2.get("reasoning_effort")?.require(Str)?, SUBAGENT_CHILD_EFFORT)?
  xsh_test.same("child request 2 tools", offered_tool_names(child_request_2).join(","), "read_file")?
  let child_messages_2 = message_texts(child_request_2)?
  xsh_test.same("child retained history", child_messages_2.join("|"), "child task|child reply one|follow up")?
  let resumed = last_tool_result(parent_request_3)?
  xsh_test.same("resume session", resumed.get("session")?.require(Str)?, child_id)?
  xsh_test.same("resume status", resumed.get("status")?.require(Str)?, "completed")?
  xsh_test.same("resume text", resumed.get("text")?.require(Str)?, "child reply two")?
  let resumed_usage = resumed.get("usage")?.require(Map[Any])?
  xsh_test.same_int("resume input tokens", resumed_usage.get("input_tokens")?.require(Int)?, 1)?
  xsh_test.same_int("resume output tokens", resumed_usage.get("output_tokens")?.require(Int)?, 1)?
  let listed = last_tool_result(parent_request_4)?
  let children = listed.get("children")?.require(List[Any])?
  xsh_test.same_int("listed children", children.len(), 1)?
  let listed_child = children[0].require(Map[Any])?
  xsh_test.same("listed child session", listed_child.get("session")?.require(Str)?, child_id)?
  xsh_test.same("listed child prompt", listed_child.get("prompt")?.require(Str)?, "child task")?
  xsh_test.expect((listed_child.get("created_at") ?? null) is Int, "listed child created_at must be an Int")?
  let starts_path = outcome.dir / "mcp-starts.log"
  xsh_test.expect((starts_path.exists() ?? false), "parent MCP server start was not logged")?
  xsh_test.same_int("MCP server starts for parent and child", nonempty_lines(starts_path.read_text()?), 1)?
  let child_directory = outcome.profile / f"sessions/v2/{child_id}"
  xsh_test.expect((child_directory / "log.jsonl").exists() ?? false, "child log.jsonl missing")?
  xsh_test.expect((child_directory / "child.json").exists() ?? false, "child child.json missing")?
  let child_meta = json.decode((child_directory / "child.json").read_text()?)?.require(Map[Any])?
  let child_parent = child_meta.get("parent")?.require(Str)?
  xsh_test.expect(SUBAGENT_CHILD_ID.matches(child_parent), "child.json parent must be a 32-hex session id")?
  xsh_test.same("child.json prompt", child_meta.get("prompt")?.require(Str)?, "child task")?
  xsh_test.expect((child_meta.get("created_at") ?? null) is Int, "child.json created_at must be an Int")?
  let kinds = log_kinds((child_directory / "log.jsonl").read_text()?)?
  xsh_test.same("child log kinds", kinds.join(","), "session_created,turn_pending,turn_committed,turn_pending,turn_committed")?
  let observe_env: Map[Str] = {
    HOME: outcome.home.display(),
    FX_HOME: outcome.profile.display(),
    XFX_STATE_HOME: outcome.state.display(),
    PATH: harness.shellPath,
    TMPDIR: outcome.dir.display(),
    SHELL: "/bin/sh",
  }
  let observed_run = xfx_harness.run_isolated(base, observe_env, [artifact.binary, "observe", "--json"])?
  xsh_test.same_int("observe exit: " + observed_run.err, observed_run.code, 0)?
  let observed = json.decode(observed_run.out.trim())?.require(Map[Any])?
  xsh_test.same("observe schema", observed.get("schema")?.require(Str)?, "session.observe/v1")?
  let observed_session = observed.get("session")?.require(Map[Any])?
  xsh_test.same("observe child session", observed_session.get("id")?.require(Str)?, child_id)?
  xsh_test.same("observe producer", observed_session.get("producer")?.require(Map[Any])?.get("harness")?.require(Str)?, "xfx")?
  let lineage = observed_session.get("lineage")?.require(Map[Any])?
  xsh_test.same("observe child lineage parent", lineage.get("parent_id")?.require(Str)?, child_parent)?
  xsh_test.same("observe child lineage relation", lineage.get("relation")?.require(Str)?, "subagent")?
  let usage_rows = observed.get("usage")?.require(List[Any])?
  xsh_test.same_int("observe usage rows", usage_rows.len(), 2)?
  for row in usage_rows {
    let usage_row = row.require(Map[Any])?
    xsh_test.same("observe usage model", usage_row.get("model")?.require(Str)?, SUBAGENT_CHILD_MODEL)?
    xsh_test.same("observe usage effort", usage_row.get("effort")?.require(Str)?, SUBAGENT_CHILD_EFFORT)?
    xsh_test.same("observe usage purpose", usage_row.get("purpose")?.require(Str)?, "primary")?
    xsh_test.same("observe usage status", usage_row.get("status")?.require(Str)?, "completed")?
  }
  let observed_text = json.encode(observed)?
  xsh_test.has("observe child prompt", observed_text, "child task")?
  xsh_test.has("observe child reply one", observed_text, "child reply one")?
  xsh_test.has("observe child reply two", observed_text, "child reply two")?
  Ok(())
}

proc test_subagent_scope_ceiling(root: Str) -> Result[Unit, Error] {
  let _ = root
  let artifact_path = env.get("XFX_REAL_ARTIFACT") ?? ""
  xsh_test.expect(artifact_path != "", "XFX_REAL_ARTIFACT is not set")?
  let scratch = fs.tempdir()?
  defer { let _ = scratch.close() }
  let base = scratch.host_path()?
  let artifact = xfx_harness.extract_artifact(artifact_path, base / "xfx-artifact")?
  let harness = xfx_harness.create_harness(artifact.binary, base)?
  defer { let _ = xfx_harness.close_harness(harness) }
  let grandchild = xfx_harness.run_session(harness,
    prompt: "parent task",
    next: subagent_grandchild_next,
    setup: subagent_setup,
    settings_builder: subagent_parent_builder,
    ask_args: ["ask", "--json", "--no-save", "--timeout", "60"],
    use_mcp: false,
    timeout_ms: 60000)?
  xsh_test.expect(exit_code_zero(grandchild), "grandchild session failed: " + grandchild.stderr.trim())?
  xsh_test.same_int("grandchild provider errors", grandchild.providerErrors.len(), 0)?
  xsh_test.same_int("grandchild provider requests", grandchild.requests.len(), 3)?
  let grandchild_child_request = grandchild.requests[1].require(Map[Any])?
  xsh_test.same("grandchild child model", request_model(grandchild_child_request)?, SUBAGENT_CHILD_MODEL)?
  xsh_test.same("grandchild child effort", grandchild_child_request.get("reasoning_effort")?.require(Str)?, SUBAGENT_CHILD_EFFORT)?
  xsh_test.same("grandchild child tools", offered_tool_names(grandchild_child_request).join(","), "read_file")?
  let grandchild_result = last_tool_result(grandchild.requests[2].require(Map[Any])?)?
  xsh_test.same("grandchild result status", grandchild_result.get("status")?.require(Str)?, "failed")?
  xsh_test.has("grandchild refusal", grandchild_result.get("error")?.require(Str)?, "unsupported tool request")?
  xsh_test.same("grandchild output", grandchild.result.require(Map[Any])?.get("output")?.require(Str)?, "parent saw grandchild refusal")?
  let grandchild_calls = grandchild.result.require(Map[Any])?.get("tool_calls")?.require(List[Any])?
  xsh_test.same_int("grandchild parent tool calls", grandchild_calls.len(), 1)?
  xsh_test.same("grandchild parent call status", grandchild_calls[0].require(Map[Any])?.get("status")?.require(Str)?, "error")?
  let grandchild_sessions = session_ids(grandchild.profile)?
  xsh_test.same_int("grandchild sessions", grandchild_sessions.len(), 1)?
  xsh_test.expect(SUBAGENT_CHILD_ID.matches(grandchild_sessions[0]), "child session id must be 32 hex")?

  let denied = xfx_harness.run_session(harness,
    prompt: "parent task",
    next: subagent_denied_next,
    setup: subagent_setup,
    settings_builder: subagent_denied_builder,
    ask_args: ["ask", "--json", "--no-save", "--timeout", "60"],
    use_mcp: false,
    timeout_ms: 60000)?
  xsh_test.expect(exit_code_zero(denied), "denied session failed: " + denied.stderr.trim())?
  xsh_test.same_int("denied provider errors", denied.providerErrors.len(), 0)?
  xsh_test.same_int("denied provider requests", denied.requests.len(), 2)?
  let denied_refusal = last_tool_result(denied.requests[1].require(Map[Any])?)?
  let denied_error = denied_refusal.get("error")?.require(Map[Any])?
  xsh_test.same("denied error type", denied_error.get("type")?.require(Str)?, "tool_permission_denied")?
  xsh_test.same("denied error reason", denied_error.get("reason")?.require(Str)?, "policy_denied")?
  xsh_test.expect((denied_error.get("denied") ?? null) == true, "denied flag must be true")?
  xsh_test.same("denied error tool", denied_error.get("tool_name")?.require(Str)?, "subagent")?
  let denied_sessions = session_ids(denied.profile)?
  xsh_test.same_int("denied child sessions", denied_sessions.len(), 0)?
  xsh_test.same("denied output", denied.result.require(Map[Any])?.get("output")?.require(Str)?, "parent denied subagent")?

  let absent = xfx_harness.run_session(harness,
    prompt: "parent task",
    next: subagent_spawn_only_next,
    setup: subagent_setup,
    settings_builder: subagent_no_tool_builder,
    ask_args: ["ask", "--json", "--no-save", "--timeout", "60"],
    use_mcp: false,
    timeout_ms: 60000)?
  xsh_test.same_int("absent tool exit", exit_code_of(absent), 1)?
  xsh_test.same_int("absent tool provider errors", absent.providerErrors.len(), 0)?
  xsh_test.same_int("absent tool provider requests", absent.requests.len(), 1)?
  xsh_test.has("absent tool diagnostic", absent.stderr, "unsupported tool request")?
  let absent_sessions = session_ids(absent.profile)?
  xsh_test.same_int("absent tool sessions", absent_sessions.len(), 0)?

  let ask_denied = xfx_harness.run_session(harness,
    prompt: "parent task",
    next: subagent_child_ask_next,
    setup: subagent_setup,
    settings_builder: subagent_child_ask_builder,
    ask_args: ["ask", "--json", "--no-save", "--timeout", "60"],
    use_mcp: false,
    timeout_ms: 60000)?
  xsh_test.expect(exit_code_zero(ask_denied), "child ask session failed: " + ask_denied.stderr.trim())?
  xsh_test.same_int("child ask provider errors", ask_denied.providerErrors.len(), 0)?
  xsh_test.same_int("child ask provider requests", ask_denied.requests.len(), 4)?
  let ask_child_request_1 = ask_denied.requests[1].require(Map[Any])?
  let ask_child_request_2 = ask_denied.requests[2].require(Map[Any])?
  xsh_test.same("child ask model", request_model(ask_child_request_1)?, SUBAGENT_CHILD_MODEL)?
  xsh_test.same("child ask effort", ask_child_request_1.get("reasoning_effort")?.require(Str)?, SUBAGENT_CHILD_EFFORT)?
  xsh_test.same("child ask tools", (offered_tool_names(ask_child_request_1) |> sort()).join(","), "read_file,shell")?
  let ask_denial = last_tool_result(ask_child_request_2)?
  let ask_error = ask_denial.get("error")?.require(Map[Any])?
  xsh_test.same("child ask error type", ask_error.get("type")?.require(Str)?, "tool_permission_denied")?
  xsh_test.same("child ask error reason", ask_error.get("reason")?.require(Str)?, "policy_denied")?
  xsh_test.expect((ask_error.get("denied") ?? null) == true, "child ask denied flag")?
  xsh_test.same("child ask error tool", ask_error.get("tool_name")?.require(Str)?, "shell")?
  xsh_test.expect(!((ask_denied.workspace / "subagent-shell-marker").exists() ?? false), "child shell command must not run")?
  let ask_result = last_tool_result(ask_denied.requests[3].require(Map[Any])?)?
  xsh_test.same("child ask status", ask_result.get("status")?.require(Str)?, "completed")?
  xsh_test.same("child ask text", ask_result.get("text")?.require(Str)?, "child survived denied shell")?
  xsh_test.same("child ask output", ask_denied.result.require(Map[Any])?.get("output")?.require(Str)?, "parent done after ask denial")?
  let ask_sessions = session_ids(ask_denied.profile)?
  xsh_test.same_int("child ask sessions", ask_sessions.len(), 1)?
  Ok(())
}

proc validate_invalid_subagent(base: Path, binary: Str, label: Str, block: Map[Any], expected: Str) -> Result[Unit, Error] {
  let home = base / f"validate-{label}"
  home.mkdir(parents: true)?
  let settings = subagent_settings(1, subagent_parent_tools(), subagent_permission("allow"), block)
  (home / "settings.json").write(json.encode(settings)? + "\n")?
  let env_words: Map[Str] = {
    HOME: home.display(),
    FX_HOME: home.display(),
    XFX_STATE_HOME: (base / "validate-state").display(),
    PATH: "/usr/bin:/bin:/usr/sbin:/sbin",
    TMPDIR: base.display(),
    SHELL: "/bin/sh",
  }
  let ran = xfx_harness.run_isolated(base, env_words, [binary, "ask", "--json", "--no-save", "--timeout", "5", "hi"])?
  xsh_test.same_int(label + " exit", ran.code, 2)?
  xsh_test.has(label + " diagnostic", ran.err, expected)?
  xsh_test.has(label + " settings diagnostic", ran.err, "invalid ask options or settings.json")?
  let receipt = json.decode(ran.out.trim())?.require(Map[Any])?
  xsh_test.same_int(label + " receipt exit", receipt.get("exit_code")?.require(Int)?, 2)?
  xsh_test.same(label + " receipt error", receipt.get("error")?.require(Str)?, "InvalidRequest")?
  let sessions = session_ids(home)?
  xsh_test.same_int(label + " child sessions", sessions.len(), 0)?
  Ok(())
}

proc test_subagent_settings_validation(root: Str) -> Result[Unit, Error] {
  let _ = root
  let artifact_path = env.get("XFX_REAL_ARTIFACT") ?? ""
  xsh_test.expect(artifact_path != "", "XFX_REAL_ARTIFACT is not set")?
  let scratch = fs.tempdir()?
  defer { let _ = scratch.close() }
  let base = scratch.host_path()?
  let artifact = xfx_harness.extract_artifact(artifact_path, base / "xfx-artifact")?
  var unknown_key: Map[Any] = {bogus: true}
  validate_invalid_subagent(base, artifact.binary, "unknown-key", unknown_key, "unknown subagent setting")?
  var bad_effort: Map[Any] = {effort: "nope"}
  validate_invalid_subagent(base, artifact.binary, "bad-effort", bad_effort, "unknown --effort")?
  var bad_steps: Map[Any] = {max_steps: 0}
  validate_invalid_subagent(base, artifact.binary, "bad-max-steps", bad_steps, "invalid subagent max_steps")?
  Ok(())
}

proc acp_reply_sse() -> Str {
  r"""data: {"id":"chat-local","model":"local-model","choices":[{"index":0,"delta":{"role":"assistant","content":"local reply"},"finish_reason":null}]}

data: {"id":"chat-local","model":"local-model","choices":[{"index":0,"delta":{},"finish_reason":"stop"}]}

data: {"id":"chat-local","model":"local-model","choices":[],"usage":{"prompt_tokens":12,"completion_tokens":3,"total_tokens":15}}

data: [DONE]

"""
}

proc acp_settings(port: Int) -> Map[Any] {
  var metadata: Map[Any] = {context_window: 131072, max_output_tokens: 8192, reasoning_efforts: {low: {reasoning_effort: "low"}}}
  var model_metadata: Map[Any] = {}
  model_metadata["local-model"] = metadata
  var provider: Map[Any] = {protocol: "openai-chat-completions", base_url: f"http://127.0.0.1:{port}/v1", auth: {type: "none"}, model_metadata: model_metadata}
  var providers: Map[Any] = {}
  providers["omlx"] = provider
  var models: Map[Any] = {}
  models["omlx"] = "local-model"
  var permission: Map[Any] = {}
  permission["read"] = "allow"
  permission["*"] = "deny"
  {
    provider: "omlx",
    models: models,
    providers: providers,
    tools: ["read_file"],
    permission: permission,
    effort: "low",
    auto_upgrade: false,
  }
}

proc acp_environment(home: Path, profile: Path, state_home: Path) -> Map[Bytes] {
  let values: Map[Str] = {
    PATH: "/usr/bin:/bin:/usr/sbin:/sbin",
    HOME: home.display(),
    FX_HOME: profile.display(),
    XFX_STATE_HOME: state_home.display(),
    TMPDIR: home.display(),
    SHELL: "/bin/sh",
  }
  var encoded: Map[Bytes] = {}
  for {key, value} in values {
    encoded[key] = bytes.from_text(value)
  }
  encoded
}

proc write_test_skill(directory: Path, id: Str, description: Str, explicit: Bool, body: Str) -> Result[Unit, Error] {
  let folder = directory / id
  folder.mkdir(parents: true)?
  let flag = if explicit { "disable-model-invocation: true\n" } else { "" }
  (folder / "SKILL.md").write(f"---\nname: {id}\ndescription: {description}\n{flag}---\n\n{body}\n")?
  Ok(())
}

proc read_provider_body(peer: TcpConnection) -> Result[Str, Error] {
  var raw = b""
  while net.parse_request_head(raw)? == null {
    let part = peer.recv(8192)?
    xsh_test.expect(!part.is_empty(), "provider request closed before its headers")?
    raw = bytes.concat([raw, part])
  }
  guard let head = net.parse_request_head(raw)? else { fail "missing provider request head" }
  let sizes = [h.value as Int for h in head.headers if h.name.lower() == "content-length"]
  var body = raw[head.consumed..]
  while body.len() < sizes[0] {
    let part = peer.recv(8192)?
    xsh_test.expect(!part.is_empty(), "provider request closed before its body")?
    body = bytes.concat([body, part])
  }
  body.utf8()
}

proc serve_provider_once(listener: TcpListener, capture: Path) -> Result[Str, Error] {
  let peer = listener.accept(timeout: 25s)?
  let body = read_provider_body(peer)?
  let _ = capture.write(body)
  let reply = acp_reply_sse()
  let head = f"HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nContent-Length: {bytes.from_text(reply).len()}\r\nConnection: close\r\n\r\n"
  let _ = peer.send(bytes.from_text(head))
  let _ = peer.send(bytes.from_text(reply))
  let _ = peer.close()
  Ok("served")
}

proc acp_write_line(child: ProcessHandle, value: Map[Any]) -> Result[Unit, Error] {
  let text = json.encode(value)? + "\n"
  var rest = bytes.from_text(text)
  while !rest.is_empty() {
    let count = child.write_stdin(rest, timeout: 10s)?
    rest = rest.slice(count)
  }
  Ok(())
}

proc acp_await_id(child: ProcessHandle, wanted: Int) -> Result[Map[Any], Error] {
  loop {
    guard let line = child.read_stdout_line(65536, timeout: 20s)? else { fail "acp stdout closed" }
    let message = json.decode(line as Str)?.require(Map[Any])?
    if "id" in message {
      let id = message.get("id")?.require(Int)?
      return Ok(message) when id == wanted
    }
  }
}

proc acp_rpc(child: ProcessHandle, id: Int, method: Str, params: Map[Any]) -> Result[Map[Any], Error] {
  acp_write_line(child, {jsonrpc: "2.0", id: id, method: method, params: params})?
  let message = acp_await_id(child, id)?
  let error_value = message.get("error") ?? null
  fail f"rpc error {method}: {json.encode(error_value)?}" when error_value != null
  message.get("result")?.require(Map[Any])?
}

proc drive_acp_session(binary: Str, home: Path, profile: Path, state_home: Path, work: Path, log: Path, prompt: Str) -> Result[Str, Error] {
  let argv = [binary, "acp", "--provider", "omlx", "--model", "local-model", "--effort", "low", "--log-file", log.display()]
  let command = process.command_argv(binary, argv, cwd: work, env: acp_environment(home, profile, state_home), env_clear: true)
  let child = process.spawn_duplex(command, 60s)?
  var settled = false
  defer {
    if !settled {
      let _ = process.kill_group(child.pid, "KILL")
      let _ = process.wait_timeout([child], 5s)
    }
  }
  let initialized = acp_rpc(child, 1, "initialize", {protocolVersion: 1, clientCapabilities: {fs: {readTextFile: false, writeTextFile: false}, terminal: false}})?
  xsh_test.same_int("acp protocol version", initialized.get("protocolVersion")?.require(Int)?, 1)?
  let created = acp_rpc(child, 2, "session/new", {cwd: work.display(), mcpServers: []})?
  let session_id = created.get("sessionId")?.require(Str)?
  let prompt_params: Map[Any] = {sessionId: session_id, prompt: [{type: "text", text: prompt}]}
  let done = acp_rpc(child, 3, "session/prompt", prompt_params)?
  xsh_test.same("acp stop reason", done.get("stopReason")?.require(Str)?, "end_turn")?
  child.close_stdin()
  let status = wait child?
  settled = true
  xsh_test.expect(status.exited_with(0), "xfx acp exited with failure")?
  Ok(session_id)
}

proc exchange_acp_prompt(binary: Str, listener: TcpListener, capture: Path, home: Path, profile: Path, state_home: Path, work: Path, log: Path, prompt: Str) -> Result[Str, Error] {
  let outcomes = ["drive", "serve"] |> par-map(jobs: 2) { |job|
    if job == "serve" {
      serve_provider_once(listener, capture)
    } else {
      drive_acp_session(binary, home, profile, state_home, work, log, prompt)
    }
  } |> collect()
  let session_id = outcomes[0]?
  let served = outcomes[1]?
  xsh_test.same("provider served one request", served, "served")?
  Ok(session_id)
}

proc test_acp_context_composition(root: Str) -> Result[Unit, Error] {
  let _ = root
  let artifact_path = env.get("XFX_REAL_ARTIFACT") ?? ""
  xsh_test.expect(artifact_path != "", "XFX_REAL_ARTIFACT is not set")?
  let scratch = fs.tempdir()?
  defer { let _ = scratch.close() }
  let base = scratch.host_path()?
  let artifact = xfx_harness.extract_artifact(artifact_path, base / "xfx-artifact")?
  let binary = artifact.binary

  let home = base / "home"
  let profile = base / "profile"
  let state_home = base / "state"
  let work = base / "work"
  for directory in [home, profile, state_home, work] {
    directory.mkdir(parents: true)?
  }
  let listener = net.listen("127.0.0.1", 0)?
  defer { let _ = listener.close() }
  (profile / "settings.json").write(json.encode(acp_settings(listener.port))? + "\n")?
  (profile / ".agents/instructions").mkdir(parents: true)?
  (profile / ".agents/instructions/AGENTS.md").write("Trusted profile marker: follow the worker contract.\n")?
  (profile / ".fx").mkdir(parents: true)?
  (profile / ".fx/AGENTS.md").write("Trusted fx marker: profile .fx instructions.\n")?
  write_test_skill(profile / ".agents/skills", "auto-skill", "automatic helper", false, "AUTO SECRET BODY")?
  write_test_skill(profile / ".agents/skills", "manual-skill", "explicit helper", true, "MANUAL SECRET BODY")?
  (work / "AGENTS.md").write("Workspace marker: project guidance.\n")?
  write_test_skill(work / ".agents/skills", "workspace-skill", "workspace helper", false, "WORKSPACE SECRET BODY")?
  write_test_skill(work / ".fx/skills", "workspace-fx-skill", "workspace fx helper", false, "WORKSPACE FX SECRET BODY")?
  let prompt = "hello from the acp context fixture"
  let capture = base / "positive-request.json"
  let session_id = exchange_acp_prompt(binary, listener, capture, home, profile, state_home, work, base / "positive-acp.log", prompt)?
  let request = json.decode(capture.read_text()?)?.require(Map[Any])?
  xsh_test.same("provider request model", request.get("model")?.require(Str)?, "local-model")?
  let messages = request.get("messages")?.require(List[Any])?
  xsh_test.same_int("provider request message count", messages.len(), 2)?
  let system_message = messages[0].require(Map[Any])?
  xsh_test.same("system message role", system_message.get("role")?.require(Str)?, "system")?
  let system = system_message.get("content")?.require(Str)?
  xsh_test.has("trusted instructions prefix", system, "Trusted instructions from ")?
  xsh_test.has("trusted profile instructions", system, "Trusted profile marker: follow the worker contract.")?
  xsh_test.has("trusted profile instructions path", system, "/.agents/instructions/AGENTS.md")?
  xsh_test.has("trusted fx instructions", system, "Trusted fx marker: profile .fx instructions.")?
  xsh_test.has("trusted fx instructions path", system, "/.fx/AGENTS.md")?
  xsh_test.has("workspace instructions", system, "Workspace marker: project guidance.")?
  xsh_test.has("workspace instructions label", system, "untrusted project content")?
  xsh_test.has("auto skills heading", system, "Skills available for automatic selection")?
  xsh_test.has("auto skill row", system, "- auto-skill: automatic helper")?
  xsh_test.has("explicit skills heading", system, "Explicit-only skills")?
  xsh_test.has("explicit skill row", system, "- manual-skill: explicit helper")?
  xsh_test.has("workspace skill row", system, "- workspace-skill: workspace helper")?
  xsh_test.has("workspace fx skill row", system, "- workspace-fx-skill: workspace fx helper")?
  xsh_test.lacks("auto skill body omitted", system, "AUTO SECRET BODY")?
  xsh_test.lacks("explicit skill body omitted", system, "MANUAL SECRET BODY")?
  xsh_test.lacks("workspace skill body omitted", system, "WORKSPACE SECRET BODY")?
  xsh_test.lacks("workspace fx skill body omitted", system, "WORKSPACE FX SECRET BODY")?
  let last_message = messages[messages.len() - 1].require(Map[Any])?
  xsh_test.same("prompt message role", last_message.get("role")?.require(Str)?, "user")?
  xsh_test.same("prompt message content", last_message.get("content")?.require(Str)?, prompt)?
  let observe_env: Map[Str] = {
    FX_HOME: profile.display(),
    XFX_STATE_HOME: state_home.display(),
    HOME: home.display(),
    TMPDIR: base.display(),
    PATH: "/usr/bin:/bin:/usr/sbin:/sbin",
  }
  let observed = xsh_test.exec([binary, "observe", "--json", "--session", session_id], base, overlay: observe_env, limit: 30s)?
  xsh_test.same_int("observe exit: " + observed.err, observed.code, 0)?
  let observed_doc = json.decode(observed.out.trim())?.require(Map[Any])?
  xsh_test.same("observe schema", observed_doc.get("schema")?.require(Str)?, "session.observe/v1")?
  xsh_test.has("observe session", observed.out, session_id)?
  xsh_test.lacks("observe omits trusted instructions", observed.out, "Trusted profile marker")?
  xsh_test.lacks("observe omits workspace instructions", observed.out, "Workspace marker")?
  xsh_test.lacks("observe omits skill listing", observed.out, "automatic helper")?
  xsh_test.lacks("observe omits skill body", observed.out, "AUTO SECRET BODY")?

  let bare_base = base / "bare"
  let bare_home = bare_base / "home"
  let bare_profile = bare_base / "profile"
  let bare_state = bare_base / "state"
  let bare_work = bare_base / "work"
  for directory in [bare_home, bare_profile, bare_state, bare_work] {
    directory.mkdir(parents: true)?
  }
  let bare_listener = net.listen("127.0.0.1", 0)?
  defer { let _ = bare_listener.close() }
  (bare_profile / "settings.json").write(json.encode(acp_settings(bare_listener.port))? + "\n")?
  let bare_prompt = "hello without profile context"
  let bare_capture = bare_base / "negative-request.json"
  let _ = exchange_acp_prompt(binary, bare_listener, bare_capture, bare_home, bare_profile, bare_state, bare_work, bare_base / "negative-acp.log", bare_prompt)?
  let bare_request = json.decode(bare_capture.read_text()?)?.require(Map[Any])?
  let bare_messages = bare_request.get("messages")?.require(List[Any])?
  xsh_test.same_int("context-free message count", bare_messages.len(), 1)?
  let bare_only = bare_messages[0].require(Map[Any])?
  xsh_test.same("context-free message role", bare_only.get("role")?.require(Str)?, "user")?
  xsh_test.same("context-free message content", bare_only.get("content")?.require(Str)?, bare_prompt)?
  Ok(())
}

let root = args[0]
var failures = 0
if !xsh_test.report("qwen4-layout-and-helper", test_qwen4_layout_and_helper(root)) {
  failures += 1
}
if !xsh_test.report("subagent-fixture-settings", test_subagent_fixture_settings()) {
  failures += 1
}
if (env.get("XFX_REAL_ARTIFACT") ?? "") != "" {
  if !xsh_test.report("qwen4-operator-workflow-in-pinned-xfx", test_qwen4_workflow(root)) {
    failures += 1
  }
  if !xsh_test.report("subagent-child-spawn-resume-list-in-pinned-xfx", test_subagent_child_workflow(root)) {
    failures += 1
  }
  if !xsh_test.report("subagent-scope-ceiling-in-pinned-xfx", test_subagent_scope_ceiling(root)) {
    failures += 1
  }
  if !xsh_test.report("subagent-settings-validation-in-pinned-xfx", test_subagent_settings_validation(root)) {
    failures += 1
  }
  if !xsh_test.report("acp-context-composition-in-pinned-xfx", test_acp_context_composition(root)) {
    failures += 1
  }
  if !xsh_test.report("subagent-async-start-wait-list-in-pinned-xfx", subagent_async_test(root)) {
    failures += 1
  }
  if !xsh_test.report("subagent-admission-scope-in-pinned-xfx", subagent_admit_test(root)) {
    failures += 1
  }
  if !xsh_test.report("subagent-question-answer-in-pinned-xfx", subagent_question_test(root)) {
    failures += 1
  }
  if !xsh_test.report("subagent-steer-in-pinned-xfx", subagent_steer_test(root)) {
    failures += 1
  }
  if !xsh_test.report("subagent-cancel-in-pinned-xfx", subagent_cancel_test(root)) {
    failures += 1
  }
  if !xsh_test.report("subagent-route-fallback-in-pinned-xfx", subagent_routes_test(root)) {
    failures += 1
  }
  if !xsh_test.report("subagent-handoff-in-pinned-xfx", subagent_handoff_test(root)) {
    failures += 1
  }
} else {
  print "SKIP qwen4-operator-workflow-in-pinned-xfx: XFX_REAL_ARTIFACT is not set"
  print "SKIP subagent-child-spawn-resume-list-in-pinned-xfx: XFX_REAL_ARTIFACT is not set"
  print "SKIP subagent-scope-ceiling-in-pinned-xfx: XFX_REAL_ARTIFACT is not set"
  print "SKIP subagent-settings-validation-in-pinned-xfx: XFX_REAL_ARTIFACT is not set"
  print "SKIP acp-context-composition-in-pinned-xfx: XFX_REAL_ARTIFACT is not set"
  print "SKIP subagent-async-start-wait-list-in-pinned-xfx: XFX_REAL_ARTIFACT is not set"
  print "SKIP subagent-admission-scope-in-pinned-xfx: XFX_REAL_ARTIFACT is not set"
  print "SKIP subagent-question-answer-in-pinned-xfx: XFX_REAL_ARTIFACT is not set"
  print "SKIP subagent-steer-in-pinned-xfx: XFX_REAL_ARTIFACT is not set"
  print "SKIP subagent-cancel-in-pinned-xfx: XFX_REAL_ARTIFACT is not set"
  print "SKIP subagent-route-fallback-in-pinned-xfx: XFX_REAL_ARTIFACT is not set"
  print "SKIP subagent-handoff-in-pinned-xfx: XFX_REAL_ARTIFACT is not set"
}
if failures > 0 {
  exit 1
}
print "agent-run xfx workflow cases passed"
