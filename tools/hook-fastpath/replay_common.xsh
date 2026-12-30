##! Shared paths, configuration inventory, hook classification, scratch worlds, process execution and mail hub helpers for the hook-fastpath replay.

## A replay check failure.
export error ReplayError = Invalid(message: Str)

## Builds a replay check failure.
export proc invalid(message: Str) -> Error {
  ReplayError.Invalid(message)
}

const INTERRUPT_PREFIX = "__replay_sigint__"

## Queues SIGINT so a run can unwind and remove its scratch home.
export proc catch_interrupt() -> Result[Unit, Error] {
  unix.signal_setup(["INT"])?
  Ok()
}

## Fails with an interrupt marker when SIGINT has arrived.
export proc check_interrupted() -> Result[Unit, Error] {
  let names = unix.take_signals()?
  if names.is_empty() {
    Ok()
  } else {
    Err(invalid(INTERRUPT_PREFIX + names[0]))
  }
}

## Whether an error is the SIGINT interrupt marker.
export pure is_interrupted(error: Error) -> Bool {
  error.message.starts_with(INTERRUPT_PREFIX)
}

## Ends this process by the named signal after flushing output.
export proc die_by_signal(name: Str) -> Result[Unit, Error] {
  let _ = io.flush_stdout()
  let _ = io.flush_stderr()
  process.set_signal_action(name, "default")?
  process.kill(process.current_pid()?, name)?
  time.sleep(200ms)?
  Ok()
}

## One measured command outcome.
export type Outcome = {exit_code: Int, stdout: Bytes, stderr: Bytes, wall: Float, cpu: Float}


## The filesystem block size used by the disk fixture.
export const BLOCK_SIZE = 4096
## The 16 GiB disk pressure threshold.
export const THRESHOLD = 16 * 1073741824
## Disk availability just below the threshold.
export const LOW = THRESHOLD - BLOCK_SIZE
## Disk availability at the threshold.
export const HEALTHY = THRESHOLD
## The exact Devin guard block reason.
export const GUARD_REASON = "Devin sessions delegate only through native run_subagent subagents; subagent-bridge is banned by policy."
## The fixture mail host name.
export const MAIL_HOST = "fixture"
## Per-hook process timeout in seconds.
export const HOOK_TIMEOUT = 30
## The fixture disk reference: it reads the controlled counters from HOOK_FASTPATH_AVAILABLE and takes the place of the installed disk launcher.
export proc disk_reference() -> Str {
  (root_path() / "tools/hook-fastpath/disk-reference").display()
}
## Installed hook links recreated in every scratch home.
export const LINKS: Map[Str] = {".local/bin/agent-disk-pressure": "dotfiles/base/.local/bin/agent-disk-pressure", ".local/bin/standards": "dotfiles/base/.local/bin/standards", ".local/bin/agent-mail": "dotfiles/base/.local/bin/agent-mail", ".config/devin/hooks/subagent-bridge-guard": "dotfiles/base/.config/devin/hooks/subagent-bridge-guard"}
## The reference hook command per component.
export const REFERENCE_COMMANDS: Map[Str] = {disk: "\"$HOME/.local/bin/agent-disk-pressure\" hook", standards: "\"$HOME/.local/bin/standards\" hook", guard: "\"$HOME/.config/devin/hooks/subagent-bridge-guard\"", shellrule: "true", resource: "true"}
## Mail hook events.
export const MAIL_EVENTS = ["PostToolUse", "UserPromptSubmit", "Stop"]
## Hook components in classification order.
export const COMPONENTS = ["disk", "standards", "mail", "guard", "shellrule", "resource"]
## Session hook commands.
export const SESSION_HOOKS = ["worktree-create", "worktree-remove", "\"$HOME/.local/bin/agent-instructions\" claude", "\"$HOME/.local/bin/agent-instructions\" codex", "\"$HOME/.local/bin/codex-campaign-closeout\" hook", "\"$HOME/.local/bin/claude-osc7577\""]
## Hooks that run once per subagent launch, with the event that runs them. They are listed, not replayed.
export const LAUNCH_HOOKS: Map[Str] = {"\"$HOME/.local/bin/subagent-bridge\" claude-agent-guard": "PreToolUse"}
## Events on which session hooks are allowed.
export const SESSION_EVENTS = ["SessionStart", "SessionEnd", "SubagentStart", "WorktreeCreate", "WorktreeRemove", "Stop", "UserPromptSubmit"]
## Harness configuration files with subprocess hooks.
export const HOOK_CONFIGS: Map[Str] = {claude: "dotfiles/base/.claude/settings.json", codex: "dotfiles/base/.codex/config.toml", devin: "dotfiles/base/.config/devin/config.json", "devin-free": "dotfiles/base/.config/devin/config.json", fx: "dotfiles/base/.fx/hooks.json"}
## In-process extension sources per harness.
export const IN_PROCESS: Map[List[Str]] = {pi: ["dotfiles/base/.pi/agent/extensions/git-execution-guard.js", "dotfiles/base/.pi/agent/extensions/shell-rule.js", "dotfiles/base/.pi/agent/extensions/disk-pressure.js", "dotfiles/base/.pi/agent/extensions/agent-mail.js"]}
## Harnesses with no hooks.
export const NO_HOOKS = ["opencode", "opencode-go", "antigravity", "copilot", "fx", "fx-worker", "xfx", "xfx-worker", "pi-codex-api", "xfx-subscription", "grok", "muse", "openrouter", "subagent-bridge", "vercel-token-pass"]
## Codex config path relative to the repository root.
export const CODEX_CONFIG = "dotfiles/base/.codex/config.toml"
## Standards directory relative to the repository root.
export const STANDARDS_RELATIVE = "dotfiles/base/.agents/standards"
## Standards hook manifest relative to the repository root.
export const STANDARDS_MANIFEST = "tools/standards/hook-manifest.json"
## Files copied into a scratch standards checkout.
export const MINI = ["bootstrap/xsh-run", "bootstrap/xsh-runtime.lock", "tools/sync/sync_json_text.xsh", "tools/standards/standards.xsh", "tools/standards/help.xsh", "tools/standards/manifest.xsh", STANDARDS_MANIFEST, "dotfiles/base/.local/bin/standards"]
## Sorted names of all components including the shell slice.
export const SLICE_COMPONENTS = ["disk", "standards", "mail", "guard", "shellrule", "resource", "shell"]

## The repository root inferred from the running script location.
export proc root_path() -> Path {
  match process.script_path() {
    Ok(script) => {
      match path.absolute(script) {
        Ok(full) => full.parent().parent().parent()
        Err(_) => script.parent().parent().parent()
      }
    }
    Err(_) => p"."
  }
}

## The dotfiles base directory.
export proc base_path() -> Path {
  root_path() / "dotfiles/base"
}

## The ignored work directory for replay scratch runs.
export proc work_path() -> Path {
  root_path() / ".work/hook-fastpath"
}

## The installed agent-mail launcher in the checkout.
export proc mail_launcher() -> Path {
  base_path() / ".local/bin/agent-mail"
}

## The devin guard launcher in the checkout.
export proc guard_launcher() -> Path {
  base_path() / ".config/devin/hooks/subagent-bridge-guard"
}

## The native hook crate directory.
export proc native_crate() -> Path {
  root_path() / "tools/usr-hook"
}

## The fixture server entry script.
export proc fixture_server_path() -> Path {
  root_path() / "tools/hook-fastpath/fixture_server.xsh"
}

## The current XSH runtime executable.
export proc xsh_exe() -> Result[Path, Error] {
  applet.current_exe()
}

## Hex SHA-256 of bytes.
export proc sha256_bytes(data: Bytes) -> Str {
  hash.sha256(data).hex()
}

## Hex SHA-256 of UTF-8 text.
export proc sha256_text(text: Str) -> Str {
  sha256_bytes(bytes.from_text(text))
}

## The basename of a path string.
export proc basename(text: Str) -> Str {
  let parts = text.split("/")
  parts[parts.len() - 1]
}

## Repeats text count times.
export proc repeat_text(text: Str, count: Int) -> Str {
  [text for _index in range(count)].join(separator: "")
}

## Replaces the first occurrence of from with to.
export proc replace_first(text: Str, from: Str, to: Str) -> Str {
  let offset = text.find(from)
  if offset == null {
    return text
  }
  let at = offset ?? 0
  text[0..at] + to + text[at + from.count_chars()..]
}

## The Python-style snake_case name of a camel-case event.
export proc snake(event: Str) -> Str {
  var out = ""
  var index = 0
  for char in event {
    let upper = char in "ABCDEFGHIJKLMNOPQRSTUVWXYZ"
    if upper and index > 0 {
      out = out + "_"
    }
    out = out + (if upper { char.lower() } else { char })
    index += 1
  }
  out
}

## Validates that a decoded value is a string-keyed object.
export proc as_object(value: Any, what: Str) -> Result[Map[Any], Error] {
  match value.require(Map[Any]) {
    Ok(table) => Ok(table)
    Err(_) => Err(invalid(f"{what} is not an object"))
  }
}

## Validates a list of objects.
export proc objects(value: Any, what: Str) -> Result[List[Map[Any]], Error] {
  match value.require(List[Any]) {
    Ok(items) => {
      var out: List[Map[Any]] = []
      for item in items {
        out = out.push(as_object(item, what)?)
      }
      Ok(out)
    }
    Err(_) => Err(invalid(f"{what} is not a list"))
  }
}

## Reads one JSON or TOML table relative to the repository root.
export proc read_table(relative: Str) -> Result[Map[Any], Error] {
  let path = root_path() / relative
  if relative.ends_with(".toml") {
    let data = toml.read(path)?
    as_object(data, relative)
  } else {
    let data = json.decode(path.read_text()?)?
    as_object(data, relative)
  }
}

## Keys declared at a nested JSON/TOML path in source order.
export proc declared_keys_at(relative: Str, path: List[Str]) -> Result[List[Str], Error] {
  let text = (root_path() / relative).read_text()?
  if relative.ends_with(".toml") {
    toml.declared_keys(text, path: path)
  } else {
    json.declared_keys(text, path: path)
  }
}

## One configured hook registration.
export type Registration = {harness: Str, event: Str, matcher: Str?, command: Str, component: Str}

## The reference command for a component on an event.
export proc reference_command(component: Str, event: Str) -> Str {
  if component == "mail" {
    f"agent-mail hook {event}"
  } else {
    REFERENCE_COMMANDS[component]
  }
}

## The production command: exec usr-hook when installed, else the reference.
export proc native_command(component: Str, event: Str) -> Str {
  let args = if component == "mail" { f"mail {event}" } else { component }
  f"h=\"$HOME/.local/bin/usr-hook\"; [ -x \"$h\" ] && exec \"$h\" {args}; exec {reference_command(component, event)}"
}

## Classifies one hook command on an event or fails loudly.
export proc classify(command: Str, event: Str) -> Result[Str, Error] {
  for component in COMPONENTS {
    if component == "mail" and !(event in MAIL_EVENTS) {
      continue
    }
    if command == reference_command(component, event) or command == native_command(component, event) {
      return Ok(component)
    }
  }
  if (command in SESSION_HOOKS and event in SESSION_EVENTS) or (LAUNCH_HOOKS.get(command) ?? "") == event {
    return Ok("session")
  }
  Err(invalid(f"unaccounted hook command on {event}: {command}"))
}

## Event names in source order for a harness configuration.
export proc hook_event_order(harness: Str) -> Result[List[Str], Error] {
  let keys = declared_keys_at(HOOK_CONFIGS[harness], ["hooks"])?
  Ok([event for event in keys if event != "state"])
}

## Validates and classifies hook groups.
export proc hook_groups(harness: Str, hooks: Any) -> Result[List[Registration], Error] {
  let table = as_object(hooks, f"{harness} hooks")?
  let order = hook_event_order(harness)?
  var found: List[Registration] = []
  for event in order {
    if !(event in table) {
      continue
    }
    let raw_groups = table[event]
    match raw_groups.require(List[Any]) {
      Ok(groups) => {
        for group_any in groups {
          let fields = as_object(group_any, f"{harness} {event} hook group")?
          var matcher: Str? = null
          if "matcher" in fields {
            let raw_matcher = fields["matcher"]
            if raw_matcher != null {
              match raw_matcher.require(Str) {
                Ok(text) => { matcher = text }
                Err(_) => { return Err(invalid(f"{harness}: malformed hook group on {event}")) }
              }
            }
          }
          if !("hooks" in fields) {
            return Err(invalid(f"{harness}: malformed hook group on {event}"))
          }
          match fields["hooks"].require(List[Any]) {
            Ok(entries) => {
              for entry_any in entries {
                let hook = as_object(entry_any, f"{harness} {event} hook")?
                if !("type" in hook) or !("command" in hook) {
                  return Err(invalid(f"{harness}: unsupported hook on {event}"))
                }
                let hook_type = hook["type"]
                let raw_command = hook["command"]
                let command = match raw_command.require(Str) {
                  Ok(text) => text
                  Err(_) => { return Err(invalid(f"{harness}: unsupported hook on {event}")) }
                }
                let is_command = match hook_type.require(Str) {
                  Ok(text) => text == "command"
                  Err(_) => false
                }
                if !is_command {
                  return Err(invalid(f"{harness}: unsupported hook on {event}"))
                }
                let component = classify(command, event)?
                found = found.push(Registration(harness: harness, event: event, matcher: matcher, command: command, component: component))
              }
            }
            Err(_) => { return Err(invalid(f"{harness}: malformed hook group on {event}")) }
          }
        }
      }
      Err(_) => { return Err(invalid(f"{harness}: hooks.{event} is not a list")) }
    }
  }
  Ok(found)
}

## The registrations of one harness.
export proc subprocess_hooks(harness: Str) -> Result[List[Registration], Error] {
  let table = read_table(HOOK_CONFIGS[harness])?
  if !("hooks" in table) {
    return Err(invalid(f"{harness} hooks is not an object"))
  }
  hook_groups(harness, table["hooks"])
}

## Codex's trust hash for one hook definition.
export proc codex_trust_hash(event: Str, group: Map[Any], hook: Map[Any]) -> Result[Str, Error] {
  var merged: Map[Any] = {}
  merged = merged.set("async", false)
  for key in hook.keys() {
    merged = merged.set(key, hook[key])
  }
  var normalized: Map[Any] = {}
  normalized = normalized.set("event_name", snake(event))
  normalized = normalized.set("hooks", [merged])
  if "matcher" in group {
    normalized = normalized.set("matcher", group["matcher"])
  }
  let encoded = json.encode(normalized)?
  Ok(sha256_text(encoded))
}

## Codex's trust hash for each configured hook, keyed by event:group:hook.
export proc codex_trust_hashes() -> Result[Map[Str], Error] {
  let table = read_table(CODEX_CONFIG)?
  if !("hooks" in table) {
    return Err(invalid("codex hooks is not an object"))
  }
  let hooks = as_object(table["hooks"], "codex hooks")?
  var found: Map[Str] = {}
  for event in hook_event_order("codex")? {
    if !(event in hooks) {
      continue
    }
    match hooks[event].require(List[Any]) {
      Ok(groups_raw) => {
        var g = 0
        for group_any in groups_raw {
          let group = as_object(group_any, f"codex hooks.{event}")?
          if "hooks" in group {
            let entries = objects(group["hooks"], f"codex hooks.{event} group")?
            var i = 0
            for hook in entries {
              let digest = codex_trust_hash(event, group, hook)?
              found = found.set(f"{snake(event)}:{g}:{i}", digest)
              i += 1
            }
          }
          g += 1
        }
      }
      Err(_) => {}
    }
  }
  Ok(found)
}

proc is_hex_hash(text: Str) -> Bool {
  if text.count_chars() != 64 {
    return false
  }
  for char in text {
    if !(char in "0123456789abcdef") {
      return false
    }
  }
  true
}

proc codex_state_key(header: Str) -> Str? {
  let prefix = "[hooks.state.\""
  if !header.starts_with(prefix) or !header.ends_with("\"]") {
    return null
  }
  let inner = header[prefix.count_chars()..header.count_chars() - 2]
  let parts = inner.split(":")
  if parts.len() < 3 {
    return null
  }
  let event = parts[parts.len() - 3]
  if event.is_empty() {
    return null
  }
  for char in event {
    if !(char in "abcdefghijklmnopqrstuvwxyz_") {
      return null
    }
  }
  f"{event}:{parts[parts.len() - 2]}:{parts[parts.len() - 1]}"
}

proc parse_trusted_line(line: Str) -> Str? {
  let prefix = "trusted_hash = \"sha256:"
  if !line.starts_with(prefix) {
    return null
  }
  let rest = line[prefix.count_chars()..]
  if rest.byte_len() < 65 or !rest.ends_with("\"") {
    return null
  }
  let digest = rest[0..rest.count_chars() - 1]
  if !is_hex_hash(digest) {
    return null
  }
  digest
}

proc expected_digest(expected: Map[Str], key: Str) -> Str {
  match expected.get(key) {
    Ok(value) => value
    Err(_) => "missing"
  }
}

## Trusted Codex hooks whose definition changed.
export proc codex_trust_drift() -> Result[List[Str], Error] {
  let expected = codex_trust_hashes()?
  let text = (root_path() / CODEX_CONFIG).read_text()?
  let lines = text.split("\n")
  var drift: List[Str] = []
  var trusted: List[Str] = []
  var index = 0
  while index < lines.len() {
    let header = lines[index]
    if let key = codex_state_key(header) {
      if index + 1 < lines.len() {
        if let digest = parse_trusted_line(lines[index + 1]) {
          trusted = trusted.push(key)
          let definition = expected_digest(expected, key)
          if definition != digest {
            drift = drift.push(f"{key} trusts sha256:{digest[0..12]}, definition is sha256:{definition[0..12]}")
          }
          index += 2
          continue
        }
      }
    }
    index += 1
  }
  for key in expected.keys() {
    if !(key in trusted) {
      drift = drift.push(f"{key} has no trust entry")
    }
  }
  Ok(drift)
}

## Rewrites stale trusted_hash entries in the Codex config and returns the changed line count.
export proc write_codex_trust() -> Result[Int, Error] {
  let expected = codex_trust_hashes()?
  let path = root_path() / CODEX_CONFIG
  let text = path.read_text()?
  let lines = text.split("\n")
  var updated: List[Str] = []
  var index = 0
  var changed = 0
  while index < lines.len() {
    let header = lines[index]
    updated = updated.push(header)
    if let key = codex_state_key(header) {
      if index + 1 < lines.len() {
        if let digest = parse_trusted_line(lines[index + 1]) {
          let replacement = match expected.get(key) {
            Ok(found) => found
            Err(_) => digest
          }
          let line = lines[index + 1]
          let prefix = "trusted_hash = \"sha256:"
          let new_line = prefix + replacement + "\""
          if new_line != line {
            changed += 1
          }
          updated = updated.push(new_line)
          index += 2
          continue
        }
      }
    }
    index += 1
  }
  path.write(updated.join(separator: "\n"))?
  Ok(changed)
}

## Harness hook inventory row.
export type HarnessHooks = {harness: Str, kind: Str, registrations: List[Registration], sources: List[Str]}

## Inventory of every harness switch and its hooks.
export proc inventory() -> Result[List[HarnessHooks], Error] {
  let table = read_table("harnesses.json")?
  let names = [name for name in table.keys() if name != "bridge-route-order"] |> sort()
  var rows: List[HarnessHooks] = []
  for harness in names {
    let enabled = match table[harness].require(Bool) {
      Ok(value) => value
      Err(_) => false
    }
    if !enabled {
      rows = rows.push(HarnessHooks(harness: harness, kind: "disabled", registrations: [], sources: []))
    } else if harness in HOOK_CONFIGS {
      let regs = subprocess_hooks(harness)?
      rows = rows.push(HarnessHooks(harness: harness, kind: "subprocess", registrations: regs, sources: []))
    } else if harness in IN_PROCESS {
      let sources = IN_PROCESS[harness]
      var missing: List[Str] = []
      for path_text in sources {
        let exists = match (root_path() / path_text).exists() {
          Ok(value) => value
          Err(_) => false
        }
        if !exists {
          missing = missing.push(path_text)
        }
      }
      if !missing.is_empty() {
        return Err(invalid(f"{harness}: in-process extension missing: {json.encode(missing) ?? ""}"))
      }
      rows = rows.push(HarnessHooks(harness: harness, kind: "in-process", registrations: [], sources: sources))
    } else if harness in NO_HOOKS {
      rows = rows.push(HarnessHooks(harness: harness, kind: "none", registrations: [], sources: []))
    } else {
      return Err(invalid(f"unaccounted harness switch: {harness}"))
    }
  }
  Ok(rows)
}

## The production command for a component on an event.
export proc production_command(component: Str, event: Str) -> Result[Str, Error] {
  let owner = if component == "guard" { "devin" } else { "claude" }
  for registration in subprocess_hooks(owner)? {
    if registration.component == component and (component != "mail" or registration.event == event) {
      return Ok(registration.command)
    }
  }
  Err(invalid(f"no production registration for {component} on {event}"))
}

## Every registration of a component, each of which must already run the native command.
export proc cut_over(component: Str) -> Result[List[Registration], Error] {
  var found: List[Registration] = []
  for row in inventory()? {
    for registration in row.registrations {
      if registration.component == component {
        found = found.push(registration)
      }
    }
  }
  var stale: List[Str] = []
  for registration in found {
    if registration.command != native_command(component, registration.event) {
      stale = stale.push(f"{registration.harness} {registration.event}")
    }
  }
  if found.is_empty() or !stale.is_empty() {
    let detail = if stale.is_empty() { "no registrations" } else { stale.join(separator: ", ") }
    return Err(invalid(f"{component} is not cut over to usr-hook: {detail}"))
  }
  Ok(found)
}

## Whether cargo reports a usable toolchain.
export proc cargo_usable() -> Bool {
  match process.which("cargo") {
    Ok(cargo) => {
      match fs.tempdir() {
        Ok(scratch) => {
          defer { let _ = scratch.close() }
          match scratch.host_path() {
            Ok(tmp) => {
              let out = tmp / "out"
              let err = tmp / "err"
              let cmd = process.command_argv(cargo, ["cargo", "--version"], stdin: p"/dev/null", stdout: out, stderr: err, timeout: 60s)
              match process.run(cmd) {
                Ok(status) => (status.exit_code() ?? 1) == 0
                Err(_) => false
              }
            }
            Err(_) => false
          }
        }
        Err(_) => false
      }
    }
    Err(_) => false
  }
}

## Release-builds usr-hook and returns the binary path.
export proc build_native(fixture: Bool) -> Result[Path, Error] {
  let work = work_path()
  if !((work.exists()) ?? false) {
    work.mkdir(parents: true)?
  }
  let target = work / (if fixture { "target-fixture" } else { "target" })
  let manifest = native_crate() / "Cargo.toml"
  var argv = ["cargo", "build", "--quiet", "--release", "--locked", "--manifest-path", manifest.display()]
  if fixture {
    argv = argv + ["--features", "fixture"]
  }
  let log = work / f"build-{process.current_pid() ?? 0}.stderr"
  let out = work / f"build-{process.current_pid() ?? 0}.stdout"
  let env_map: Map[Bytes] = {CARGO_TARGET_DIR: bytes.from_text(target.display())}
  let cmd = process.command_argv("cargo", argv, cwd: root_path(), env: env_map, stdin: p"/dev/null", stdout: out, stderr: log, timeout: 600s)
  let result = process.run(cmd)
  let stderr_text = match log.read_text() {
    Ok(text) => text
    Err(_) => ""
  }
  let _ = log.remove()
  let _ = out.remove()
  match result {
    Ok(status) => {
      let code = status.exit_code() ?? 1
      if code != 0 {
        let tail = if stderr_text.byte_len() > 4000 { stderr_text[stderr_text.count_chars() - 4000..] } else { stderr_text }
        return Err(invalid("usr-hook build failed:\n" + tail))
      }
      Ok(target / "release/usr-hook")
    }
    Err(error) => Err(invalid("usr-hook build failed:\n" + error.message))
  }
}

## Rewrites a disk hook command to run the fixture reference with the controlled counters.
export proc counters_command(command: Str) -> Result[Str, Error] {
  let target = "\"$HOME/.local/bin/agent-disk-pressure\""
  if !(target in command) {
    return Err(invalid(f"disk command does not name the installed tool: {command}"))
  }
  Ok(replace_first(command, target, "\"$HOOK_FASTPATH_DISK_REFERENCE\""))
}

## A counting loopback proxy server child.
export type ProxyServer = {port: Int, count_file: Path, handle: ProcessHandle, dir: Path, log: Path}

## A loopback mail hub and its counting proxy.
export type Hub = {enrollment: Bytes, proxy: ProxyServer, process: ProcessHandle, log: Path, state: Path}

## Converts a text environment map to bytes.
export proc env_to_bytes(env: Map[Str]) -> Map[Bytes] {
  {key: bytes.from_text(value) for {key, value} in env}
}

## Reserves and returns an unused loopback TCP port.
export proc free_port() -> Result[Int, Error] {
  let listener = net.listen("127.0.0.1", 0)?
  let port = listener.port
  listener.close()?
  Ok(port)
}

## Waits until a path exists or the timeout elapses.
export proc wait_for_file(path: Path, timeout_ms: Int) -> Bool {
  var waited = 0
  while waited < timeout_ms {
    if path.exists()? {
      return true
    }
    time.sleep(10ms)?
    waited += 10
  }
  path.exists()?
}

## Starts a counting loopback proxy child.
export proc start_proxy(scratch: Path, upstream: Int, script: List[Str]) -> Result[ProxyServer, Error] {
  let exe = xsh_exe()?
  let mono = time.monotonic() ?? 0
  let dir = scratch / f"proxy-{process.current_pid() ?? 0}-{mono}"
  dir.mkdir(parents: true)?
  let ready = dir / "port"
  let count_file = dir / "count"
  let log = dir / "server.log"
  count_file.write("0\n")?
  var argv = [exe.display(), fixture_server_path().display(), "proxy", f"{upstream}", ready.display(), count_file.display()]
  for step in script {
    argv = argv + [step]
  }
  let handle = spawn process.command_argv(exe, argv, stdin: p"/dev/null", stdout: log, stderr: log)?
  if !wait_for_file(ready, 5000) {
    let _ = handle.cancel("TERM", kill_after: 1s)
    let detail = match log.read_text() {
      Ok(text) => text
      Err(_) => ""
    }
    return Err(invalid("proxy did not start: " + detail))
  }
  let port = ready.read_text()?.trim().parse_int()?
  Ok(ProxyServer(port: port, count_file: count_file, handle: handle, dir: dir, log: log))
}

## Stops a proxy child and waits up to its grace period.
export proc stop_proxy(proxy: ProxyServer) -> Unit {
  let _ = proxy.handle.cancel("TERM", kill_after: 2s)
}

## Runs a command with captured output and process timings.
export proc run_captured(argv: List[Str], env: Map[Str], cwd: Path, scratch: Path, timeout: Duration) -> Result[Outcome, Error] {
  let out = scratch / f"cap-{process.current_pid() ?? 0}-{time.monotonic() ?? 0}.out"
  let err = scratch / f"cap-{process.current_pid() ?? 0}-{time.monotonic() ?? 0}.err"
  let cmd = process.command_argv(argv[0], argv, cwd: cwd, env: env_to_bytes(env), env_clear: true, stdin: p"/dev/null", stdout: out, stderr: err, timeout: timeout)
  let measured = time.measure(cmd)
  let out_bytes = match out.read_bytes() {
    Ok(data) => data
    Err(_) => b""
  }
  let err_bytes = match err.read_bytes() {
    Ok(data) => data
    Err(_) => b""
  }
  let _ = out.remove()
  let _ = err.remove()
  match measured {
    Ok(record) => {
      let code = if record.status.signaled() { 0 - (record.status.signal_number() ?? 0) } else { record.status.exit_code() ?? -1 }
      Ok(Outcome(exit_code: code, stdout: out_bytes, stderr: err_bytes, wall: record.wall_ns.float() / 1000000000.0, cpu: (record.user_ns + record.system_ns).float() / 1000000000.0))
    }
    Err(error) => Err(invalid(error.message))
  }
}

## Starts a loopback mail hub and its counting proxy.
export proc start_mail_hub(scratch: Path) -> Result[Hub, Error] {
  let state = scratch / "hub"
  let hub_home = scratch / "hub-home"
  (hub_home / "tmp").mkdir(parents: true)?
  let port = free_port()?
  let env = minimal_env(hub_home.display())
  let mail = mail_launcher().display()
  let enroll = run_captured([mail, "enroll", "--state", state.display(), "--host", MAIL_HOST, "--url", f"http://127.0.0.1:{port}"], env, scratch, scratch, 30s)?
  if enroll.exit_code != 0 {
    let detail = match enroll.stderr.utf8() { Ok(text) => text, Err(_) => "" }
    return Err(invalid("mail hub enroll failed: " + detail))
  }
  let log = scratch / "hub.stderr"
  let exe_handle = spawn process.command_argv(mail, [mail, "hub", "--listen", f"127.0.0.1:{port}", "--state", state.display()], cwd: scratch, env: env_to_bytes(env), env_clear: true, stdin: p"/dev/null", stdout: p"/dev/null", stderr: log)?
  var started = false
  for _ in range(200) {
    match net.connect("127.0.0.1", port, timeout: 100ms) {
      Ok(connection) => {
        let _ = connection.close()
        started = true
        break
      }
      Err(_) => {
        if let finished = process.wait_timeout([exe_handle], 0ms)? {
          let detail = match log.read_text() { Ok(text) => text, Err(_) => "" }
          let _ = finished
          return Err(invalid("mail hub exited: " + detail))
        }
        time.sleep(25ms)?
      }
    }
  }
  if !started {
    let _ = exe_handle.cancel("TERM", kill_after: 2s)
    return Err(invalid("mail hub did not start"))
  }
  let proxy = start_proxy(scratch, port, [])?
  let enrollment_path = state / "enrollments" / (MAIL_HOST + ".json")
  let decoded = json.decode(enrollment_path.read_text()?)?
  var data = as_object(decoded, "enrollment")?
  data = data.set("url", f"http://127.0.0.1:{proxy.port}")
  let bytes = bytes.from_text(json.encode(data)?)
  Ok(Hub(enrollment: bytes, proxy: proxy, process: exe_handle, log: log, state: state))
}

## Stops the hub process and its counting proxy.
export proc stop_mail_hub(hub: Hub) -> Unit {
  stop_proxy(hub.proxy)
  let _ = hub.process.cancel("TERM", kill_after: 5s)
}

## Minimal deterministic environment for a scratch home.
export proc minimal_env(home: Str) -> Map[Str] {
  let root_text = root_path().display()
  let sync_cache = env.get_or("SYNC_XSH_CACHE", root_text + "/.work/tmp/standards-xsh-cache")?
  let prepared = env.get_or("XSH_PREPARED_CACHE", root_text + "/.work/tmp/standards-xsh-prepared")?
  let parent_path = env.get_or("PATH", "/usr/bin:/bin")?
  var table: Map[Str] = {}
  table = table.set("HOME", home)
  table = table.set("SYNC_XSH_CACHE", sync_cache)
  table = table.set("XSH_PREPARED_CACHE", prepared)
  table = table.set("PATH", home + "/.local/bin:" + parent_path)
  table = table.set("XDG_CONFIG_HOME", home + "/.config")
  table = table.set("XDG_STATE_HOME", home + "/.local/state")
  table = table.set("XDG_CACHE_HOME", home + "/.cache")
  table = table.set("TMPDIR", home + "/tmp")
  table = table.set("LC_ALL", "C")
  table
}

## One scratch home with the installed hook links.
export type World = {root: Path, home: Path, repo: Path, hub: Hub?, env: Map[Str], python_log: Path, flaky: ProxyServer?}

## Creates a scratch world with linked hook entry points.
export proc new_world(root: Path, hub: Hub?, native: Path?) -> Result[World, Error] {
  let home = root / "home"
  let repo = root / "repo"
  home.mkdir(parents: true)?
  for relative in LINKS.keys() {
    let target = LINKS[relative]
    let link = home / relative
    let parent = link.parent()
    if !(parent.exists()?) {
      parent.mkdir(parents: true)?
    }
    fs.symlink(root_path() / target, link)?
  }
  (home / "tmp").mkdir(parents: true)?
  (repo / ".git").mkdir(parents: true)?
  let variables = minimal_env(home.display())
  let python_log = root / "python-spawns.log"
  if native != null {
    fs.symlink(native, home / ".local/bin/usr-hook")?
  }
  Ok(World(root: root, home: home, repo: repo, hub: hub, env: variables, python_log: python_log, flaky: null))
}

## Counts starts of a program through a PATH shim in the world.
export proc count_starts(world: World, program: Str) -> Result[World, Error] {
  let is_path = "/" in program
  let real = if is_path { Path(program) } else { process.which(program)? }
  let name = if is_path { basename(program) } else { program }
  let shim = world.root / "shim"
  if !(shim.exists()?) {
    shim.mkdir()?
  }
  let script = "#!/bin/sh\necho x >> " + shlex.quote(world.python_log.display()) + "\nexec " + shlex.quote(real.display()) + " \"$@\"\n"
  (shim / name).write(script, mode: 0o755)?
  var env_map = world.env
  let old_path = match env_map.get("PATH") { Ok(value) => value, Err(_) => "" }
  env_map = env_map.set("PATH", shim.display() + ":" + old_path)
  Ok({...world, env: env_map})
}

## Counts python3 starts through the world's PATH shim.
export proc count_python(world: World) -> Result[World, Error] {
  count_starts(world, "python3")
}

## Number of logged starts of python3.
export proc python_spawns(world: World) -> Int {
  match world.python_log.read_text() {
    Ok(text) => {
      if text.is_empty() { return 0 }
      let lines = text.split("\n")
      if lines[lines.len() - 1].is_empty() { lines.len() - 1 } else { lines.len() }
    }
    Err(_) => 0
  }
}

## Enrolls the world's scratch home on the fixture hub.
export proc enroll(world: World, url: Str?) -> Result[Unit, Error] {
  if let hub = world.hub {
    let directory = world.home / ".config/agent-mail"
    directory.mkdir(parents: true)?
    directory.chmod(0o700)?
    let decoded = json.decode(hub.enrollment.utf8()?)?
    var data = as_object(decoded, "enrollment")?
    if url != null {
      data = data.set("url", url)
    }
    let path = directory / "host.json"
    path.write(json.encode(data)?, mode: 0o600)?
    Ok()
  } else {
    Err(invalid("world has no hub"))
  }
}

## Runs the agent-mail CLI against the world.
export proc world_mail(world: World, session: Str, args: List[Str]) -> Result[Unit, Error] {
  var env_map = world.env
  let minimal = minimal_env(world.home.display())
  env_map = env_map.set("PATH", minimal["PATH"])
  env_map = env_map.set("AGENT_MAIL_SESSION", session)
  let mail = mail_launcher().display()
  let argv = [mail] + args + ["--json"]
  let result = run_captured(argv, env_map, world.repo, world.root, 30s)?
  if result.exit_code != 0 {
    let detail = match result.stderr.utf8() { Ok(text) => text, Err(_) => "" }
    return Err(invalid(f"agent-mail failed: {detail}"))
  }
  Ok()
}

## Writes a file below the world repository.
export proc world_write(world: World, relative: Str, text: Str) -> Result[Path, Error] {
  let path = world.repo / relative
  path.write(text)?
  Ok(path)
}

proc line_list(text: Str) -> List[Str] {
  var out: List[Str] = []
  for line in text.lines() {
    if !line.is_empty() { out = out.push(line) }
  }
  out
}

## The bytes of every regular file under the world's state, cache and config directories.
export proc world_files(world: World) -> Result[Map[Bytes], Error] {
  var found: Map[Bytes] = {}
  for top in [".local/state", ".cache", ".config"] {
    let base = world.home / top
    if base.exists()? {
      let entries = fs.walk(base, hidden: true)?.collect()?
      for entry in entries {
        if entry.kind != "file" {
          continue
        }
        let data = entry.path.read_bytes()?
        let relative = entry.path.relative_to(world.home).display()
        found = found.set(relative, data)
      }
    }
  }
  Ok(found)
}

## Hub requests observed through the counting proxy.
export proc world_requests(world: World) -> Int {
  if let hub = world.hub {
    let text = match hub.proxy.count_file.read_text() {
      Ok(value) => value
      Err(_) => "0"
    }
    match text.trim().parse_int() {
      Ok(value) => value
      Err(_) => 0
    }
  } else {
    0
  }
}

## Shell argv for a command string.
export proc shell_argv(command: Str) -> List[Str] {
  ["/bin/sh", "-c", command]
}

## Runs a command capturing bytes and child CPU time.
export proc execute_outcome(argv: List[Str], stdin: Bytes, env: Map[Str], cwd: Path) -> Result[Outcome, Error] {
  let exec_dir = cwd.parent() / ".exec"
  if !(exec_dir.exists()?) {
    let _ = exec_dir.mkdir(parents: true)
  }
  let pid = process.current_pid() ?? 0
  let mono = time.monotonic() ?? 0
  let out_file = exec_dir / f"{pid}-{mono}.out"
  let err_file = exec_dir / f"{pid}-{mono}.err"
  let cmd = process.command_argv(argv[0], argv, cwd: cwd, env: env_to_bytes(env), env_clear: true, stdin: stdin, stdout: out_file, stderr: err_file, timeout: 30s)
  let measured = time.measure(cmd)
  let out = match out_file.read_bytes() { Ok(data) => data, Err(_) => b"" }
  let err = match err_file.read_bytes() { Ok(data) => data, Err(_) => b"" }
  let _ = out_file.remove()
  let _ = err_file.remove()
  match measured {
    Ok(record) => {
      let code = if record.status.signaled() { 0 - (record.status.signal_number() ?? 0) } else { record.status.exit_code() ?? -1 }
      Ok(Outcome(exit_code: code, stdout: out, stderr: err, wall: record.wall_ns.float() / 1000000000.0, cpu: (record.user_ns + record.system_ns).float() / 1000000000.0))
    }
    Err(error) => Err(invalid(error.message))
  }
}
