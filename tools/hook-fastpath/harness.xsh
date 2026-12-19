##! Actual harness protocol check: an installed harness CLI, a scripted loopback model, production hooks.

use replay_common as rc

const MAIL_TEXT = "harness mail"
const LATE_MAIL = "late harness mail"

error HarnessError = Failed(message: Str)

## One completed native harness run.
export type HarnessRun = {harness: Str, version: Str, variant: Str, model_requests: Int, python_starts: Int, seconds: Float}

type FixtureServer = {port: Int, requests_path: Path, handle: ProcessHandle, log: Path, dir: Path}

proc round_to(value: Float, places: Int) -> Result[Float, Error] {
  var factor = 1.0
  for _index in range(places) { factor *= 10.0 }
  match (value * factor).round() {
    Ok(rounded) => Ok(rounded.float() / factor)
    Err(error) => Err(error)
  }
}

proc fail(message: Str) -> Error {
  HarnessError.Failed(message)
}

proc any_get(table: Map[Any], key: Str) -> Any {
  match table.get(key) {
    Ok(value) => value
    Err(_) => null
  }
}

proc string_field(table: Map[Any], key: Str) -> Result[Str, Error] {
  match any_get(table, key).require(Str) {
    Ok(text) => Ok(text)
    Err(_) => Err(fail(f"{key} is not a string"))
  }
}

proc count_text(text: Str, needle: Str) -> Int {
  var total = 0
  var start = 0
  loop {
    let found = text.find(needle, start)
    if found == null { break }
    let at = found ?? 0
    total += 1
    start = at + needle.count_chars()
  }
  total
}

proc tail_text(data: Bytes, limit: Int) -> Str {
  let text = match data.utf8() {
    Ok(value) => value
    Err(_) => ""
  }
  if text.byte_len() <= limit { return text }
  text[text.count_chars() - limit..]
}

proc which_in(directory: Path, name: Str) -> Path? {
  let candidate = directory / name
  match fs.stat(candidate) {
    Ok(info) => {
      if info.kind == "dir" or info.mode.bit_and(0o111) == 0 {
        null
      } else {
        candidate
      }
    }
    Err(_) => null
  }
}

proc real_home() -> Result[Str, Error] {
  Ok(env.get_or("HOME", "")?)
}

proc env_document(env_map: Map[Str]) -> Result[Str, Error] {
  var table: Map[Any] = {}
  for key in env_map.keys() {
    table = table.set(key, env_map[key])
  }
  json.encode(table)
}

proc start_fixture_server(world: rc.World, mode: Str, target: Str, session: Str, mail_path: Str, env_map: Map[Str]) -> Result[FixtureServer, Error] {
  let exe = rc.xsh_exe()?
  let directory = world.root / ("fixture-" + mode)
  directory.mkdir(parents: true)?
  let ready = directory / "port"
  let requests_path = directory / "requests"
  let env_path = directory / "env.json"
  let log = directory / "server.log"
  env_path.write(env_document(env_map)?)?
  let argv = [exe.display(), rc.fixture_server_path().display(), mode, ready.display(), requests_path.display(), target, env_path.display(), session, mail_path]
  let handle = spawn process.command_argv(exe.display(), argv, stdin: p"/dev/null", stdout: log, stderr: log)?
  if !rc.wait_for_file(ready, 5000) {
    let _ = handle.cancel("TERM", kill_after: 1s)
    let detail = match log.read_text() { Ok(text) => text, Err(_) => "" }
    return Err(fail("fixture server did not start: " + detail))
  }
  let port = ready.read_text()?.trim().parse_int()?
  Ok(FixtureServer(port: port, requests_path: requests_path, handle: handle, log: log, dir: directory))
}

proc stop_fixture_server(server: FixtureServer) -> Unit {
  let _ = server.handle.cancel("TERM", kill_after: 2s)
}

proc read_requests(server: FixtureServer) -> Result[List[Map[Any]], Error] {
  let text = match server.requests_path.read_text() {
    Ok(value) => value
    Err(_) => ""
  }
  var out: List[Map[Any]] = []
  for line in text.lines() {
    if line.trim().is_empty() { continue }
    let decoded = json.decode(line)?
    out = out.push(rc.as_object(decoded, "model request")?)
  }
  Ok(out)
}

proc codex_config(path: Str, port: Int) -> Result[Str, Error] {
  let table = rc.read_table(rc.CODEX_CONFIG)?
  let raw_hooks = any_get(table, "hooks")
  let hooks = rc.as_object(raw_hooks, "codex hooks")?
  var lines: List[Str] = [
    "model = \"gpt-6.2-sol\"",
    "model_provider = \"loopback\"",
    "approval_policy = \"never\"",
    "sandbox_mode = \"danger-full-access\"",
    "",
    "[model_providers.loopback]",
    "name = \"loopback\"",
    f"base_url = \"http://127.0.0.1:{port}/v1\"",
    "wire_api = \"responses\"",
    "env_key = \"LOOPBACK_KEY\"",
    "request_max_retries = 0",
    "stream_max_retries = 0",
    "",
  ]
  var trust: List[Str] = []
  let order = rc.hook_event_order("codex")?
  for event in order {
    if !(event in hooks) { continue }
    let groups_raw = match hooks[event].require(List[Any]) {
      Ok(items) => items
      Err(_) => { return Err(fail("codex hooks group is not a list")) }
    }
    var kept = 0
    for group_any in groups_raw {
      let group = rc.as_object(group_any, "codex hook group")?
      if !("hooks" in group) { continue }
      let entries_raw = match group["hooks"].require(List[Any]) {
        Ok(items) => items
        Err(_) => { return Err(fail("codex hook entries are not a list")) }
      }
      var filtered: List[Map[Any]] = []
      for entry_any in entries_raw {
        let hook = rc.as_object(entry_any, "codex hook")?
        let command = string_field(hook, "command")?
        if rc.classify(command, event)? != "session" {
          filtered = filtered.push(hook)
        }
      }
      if filtered.is_empty() { continue }
      lines = lines.push(f"[[hooks.{event}]]")
      if "matcher" in group {
        lines = lines.push("matcher = " + (json.encode(group["matcher"]) ?? "null"))
      }
      for index in range(filtered.len()) {
        var hook = filtered[index]
        let command = string_field(hook, "command")?
        if rc.classify(command, event)? == "disk" {
          hook = hook.set("command", rc.counters_command(command)?)
        }
        lines = lines.push(f"[[hooks.{event}.hooks]]")
        for key in hook.keys() {
          lines = lines.push(key + " = " + (json.encode(any_get(hook, key)) ?? "null"))
        }
        let digest = rc.codex_trust_hash(event, group, hook)?
        trust = trust.push(f"[hooks.state.\"{path}:{rc.snake(event)}:{kept}:{index}\"]\ntrusted_hash = \"sha256:{digest}\"")
      }
      kept += 1
      lines = lines.push("")
    }
  }
  Ok((lines + trust).join(separator: "\n") + "\n")
}

proc tool_call_hooks(settings: Map[Any]) -> Result[Map[Any], Error] {
  let raw_hooks = any_get(settings, "hooks")
  let hooks = rc.as_object(raw_hooks, "claude hooks")?
  var kept_events: Map[Any] = {}
  for event in hooks.keys() {
    let groups_raw = match hooks[event].require(List[Any]) {
      Ok(items) => items
      Err(_) => { return Err(fail("claude hooks group is not a list")) }
    }
    var groups_out: List[Any] = []
    for group_any in groups_raw {
      let group = rc.as_object(group_any, "claude hook group")?
      let entries_raw = match group["hooks"].require(List[Any]) {
        Ok(items) => items
        Err(_) => { return Err(fail("claude hook entries are not a list")) }
      }
      var hooks_out: List[Any] = []
      for entry_any in entries_raw {
        let hook = rc.as_object(entry_any, "claude hook")?
        let command = string_field(hook, "command")?
        let component = rc.classify(command, event)?
        if component == "session" { continue }
        var updated = hook
        if component == "disk" {
          updated = updated.set("command", rc.counters_command(command)?)
        }
        hooks_out = hooks_out.push(updated)
      }
      if !hooks_out.is_empty() {
        groups_out = groups_out.push(group.set("hooks", hooks_out))
      }
    }
    if !groups_out.is_empty() {
      kept_events = kept_events.set(event, groups_out)
    }
  }
  Ok(kept_events)
}

proc text_of(request: Map[Any]) -> Str {
  json.encode(any_get(request, "messages")) ?? ""
}

proc input_text(request: Map[Any]) -> Str {
  json.encode(any_get(request, "input")) ?? ""
}

proc client_version(client: Path, home: Str, root: Path) -> Result[Str, Error] {
  let result = rc.run_captured([client.display(), "--version"], rc.minimal_env(home), root, root, 60s)?
  let text = match result.stdout.utf8() { Ok(value) => value, Err(_) => "" }
  Ok(text.trim())
}

proc run_codex(native: Path?, root: Path, hub: rc.Hub) -> Result[HarnessRun, Error] {
  let home = real_home()?
  let client_opt = which_in(Path(home) / ".local/bin", "codex")
  if client_opt == null {
    return Err(fail("Codex is not installed at ~/.local/bin/codex"))
  }
  let client = client_opt ?? Path("/nonexistent")
  let version = client_version(client, home, root)?
  let variant = if native != null { "native" } else { "missing-binary" }
  var world = rc.new_world(root / ("harness-codex-" + variant), hub, native)?
  world = rc.count_python(world)?
  let server = start_fixture_server(world, "responses", "", "", "", world.env)?
  defer { stop_fixture_server(server) }
  let codex_home = world.home / ".codex"
  codex_home.mkdir(parents: true)?
  let config_path = codex_home / "config.toml"
  config_path.write(codex_config(config_path.display(), server.port)?)?
  var env_map = world.env
  env_map = env_map.set("CODEX_HOME", codex_home.display())
  env_map = env_map.set("LOOPBACK_KEY", "loopback")
  env_map = env_map.set("SHELL", "/bin/sh")
  env_map = env_map.set("HOOK_FASTPATH_AVAILABLE", f"{rc.LOW}")
  env_map = env_map.set("HOOK_FASTPATH_DISK_REFERENCE", rc.disk_reference())
  let result = rc.execute_outcome([client.display(), "exec", "--skip-git-repo-check", "--dangerously-bypass-approvals-and-sandbox", "run the journey"], b"", env_map, world.repo)?
  if result.exit_code != 0 {
    return Err(fail(f"codex exited {result.exit_code}: {tail_text(result.stderr, 500)}"))
  }
  let requests = read_requests(server)?
  if requests.len() != 3 {
    return Err(fail(f"{requests.len()} model requests, expected 3: {tail_text(result.stdout, 400)}"))
  }
  let patched = match (world.repo / "journey.py").read_text() {
    Ok(text) => text == "x = 1\n"
    Err(_) => false
  }
  if !patched {
    let last = input_text(requests[requests.len() - 1])
    return Err(fail("the apply_patch tool did not run: " + tail_text(bytes.from_text(last), 400)))
  }
  let first = input_text(requests[0])
  let after_bash = input_text(requests[1])
  let after_patch = input_text(requests[2])
  let notice = "System disk pressure: "
  if count_text(first, notice) != 1 or count_text(after_bash, notice) != 1 or count_text(after_patch, notice) != 1 {
    return Err(fail("the SessionStart disk notice did not reach the model exactly once"))
  }
  let standards = "Coding standards now apply to this session's edits: "
  if standards in after_bash or count_text(after_patch, standards) != 1 {
    return Err(fail("the standards notice for apply_patch did not reach the model exactly once"))
  }
  if "`portability`" in after_patch or !("`python`" in after_patch) {
    return Err(fail("the standards notice named the wrong standards"))
  }
  let starts = rc.python_spawns(world)
  if native != null and starts > 0 {
    return Err(fail(f"{starts} python3 starts with usr-hook installed; every hook path should be native"))
  }
  Ok(HarnessRun(harness: "codex", version: version, variant: variant, model_requests: requests.len(), python_starts: starts, seconds: round_to(result.wall, 3)?))
}

proc run_claude(native: Path?, root: Path, hub: rc.Hub) -> Result[HarnessRun, Error] {
  let home = real_home()?
  let client_opt = which_in(Path(home) / ".local/bin", "claude")
  if client_opt == null {
    return Err(fail("Claude Code is not installed at ~/.local/bin/claude"))
  }
  let client = client_opt ?? Path("/nonexistent")
  let version = client_version(client, home, root)?
  let variant = if native != null { "native" } else { "missing-binary" }
  let session = "harness-claude-" + variant
  var world = rc.new_world(root / ("harness-claude-" + variant), hub, native)?
  world = rc.count_python(world)?
  rc.enroll(world, null)?
  rc.world_mail(world, "sender", ["send", "fixture/" + session, MAIL_TEXT])?
  let settings = rc.read_table(rc.HOOK_CONFIGS["claude"])?
  let hooks = tool_call_hooks(settings)?
  let claude_home = world.home / ".claude"
  claude_home.mkdir(parents: true)?
  var settings_doc: Map[Any] = {}
  settings_doc = settings_doc.set("hooks", hooks)
  (claude_home / "settings.json").write(json.encode(settings_doc)?)?
  let target = world.repo / "journey.py"
  var sender_env = rc.minimal_env(world.home.display())
  sender_env = sender_env.set("AGENT_MAIL_SESSION", session)
  let server = start_fixture_server(world, "messages", target.display(), session, rc.mail_launcher().display(), sender_env)?
  defer { stop_fixture_server(server) }
  var env_map = world.env
  env_map = env_map.set("CLAUDE_CONFIG_DIR", claude_home.display())
  env_map = env_map.set("ANTHROPIC_BASE_URL", f"http://127.0.0.1:{server.port}")
  env_map = env_map.set("ANTHROPIC_API_KEY", "sk-ant-loopback")
  env_map = env_map.set("CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC", "1")
  env_map = env_map.set("DISABLE_AUTOUPDATER", "1")
  env_map = env_map.set("DISABLE_TELEMETRY", "1")
  env_map = env_map.set("AGENT_MAIL_SESSION", session)
  env_map = env_map.set("HOOK_FASTPATH_AVAILABLE", f"{rc.LOW}")
  env_map = env_map.set("HOOK_FASTPATH_DISK_REFERENCE", rc.disk_reference())
  let result = rc.execute_outcome([client.display(), "-p", "run the journey", "--allowedTools", "Bash,Write", "--output-format", "json"], b"", env_map, world.repo)?
  if result.exit_code != 0 {
    return Err(fail(f"claude exited {result.exit_code}: {tail_text(result.stderr, 500)}"))
  }
  let output_text = match result.stdout.utf8() { Ok(value) => value, Err(_) => "" }
  let decoded = json.decode(output_text)?
  let output_obj = rc.as_object(decoded, "claude output")?
  if string_field(output_obj, "result")? != "done" {
    return Err(fail("claude did not finish the scripted turn"))
  }
  let written = match target.read_text() {
    Ok(text) => text == "x = 1\n"
    Err(_) => false
  }
  if !written {
    return Err(fail("the Write tool did not run"))
  }
  let requests = read_requests(server)?
  if requests.len() != 3 {
    return Err(fail(f"{requests.len()} model requests, expected 3"))
  }
  let first = text_of(requests[0])
  let after_bash = text_of(requests[1])
  let after_write = text_of(requests[2])
  let notice = "System disk pressure: "
  if count_text(first, notice) != 1 or count_text(after_bash, notice) != 1 or count_text(after_write, notice) != 1 {
    return Err(fail("the SessionStart disk notice did not reach the model exactly once"))
  }
  if !(("]: " + MAIL_TEXT) in first) or LATE_MAIL in first {
    return Err(fail("mail queued before the prompt was not delivered by UserPromptSubmit"))
  }
  if count_text(after_bash, LATE_MAIL) != 1 or count_text(after_write, LATE_MAIL) != 1 {
    return Err(fail("mail that arrived during the turn was not delivered exactly once by PostToolUse"))
  }
  let standards = "Coding standards now apply to this session's edits: "
  if standards in after_bash or count_text(after_write, standards) != 1 or !("`python`" in after_write) {
    return Err(fail("the standards notice for the Write did not reach the model exactly once"))
  }
  let starts = rc.python_spawns(world)
  if native != null and starts > 0 {
    return Err(fail(f"{starts} python3 starts with usr-hook installed; every hook path should be native"))
  }
  Ok(HarnessRun(harness: "claude", version: version, variant: variant, model_requests: requests.len(), python_starts: starts, seconds: round_to(result.wall, 3)?))
}

## Runs the installed harness against the scripted loopback model.
export proc run_harness(name: Str, native: Path?, root: Path, hub: rc.Hub) -> Result[HarnessRun, Error] {
  if name == "codex" {
    run_codex(native, root, hub)
  } else if name == "claude" {
    run_claude(native, root, hub)
  } else {
    Err(fail(f"no native protocol fixture for {name}"))
  }
}
