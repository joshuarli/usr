use xsh_test

let source = p".".resolve()?
let base = fp"{source}/dotfiles/base"
let hook = fp"{base}/.local/bin/agent-instructions"
let normal = fp"{base}/.agents/instructions/AGENTS.md"
let lean = fp"{base}/.agents/instructions/lean.md"
let child = fp"{base}/.agents/instructions/child.claude.md"
let bootstrap = fp"{base}/.agents/instructions/bootstrap.md"
let lean_budget_bytes = 9350
let child_budget_bytes = 2048
type Broken = {harness: Str, model: Str, relative: Str}
type Variant = {model: Str, profile: Str}
type Adapter = {harness: Str, relative: Str}
type Rule = {owner: Str, text: Str}
type Models = {claude: Str, codex: Str}
let models = Models(claude: "claude-opus-5-6", codex: "gpt-6.3-astra")

proc xsh_cache() -> Str {
  let given = env.get("SYNC_XSH_CACHE") ?? ""
  if given != "" { return given }
  let xdg = env.get("XDG_CACHE_HOME") ?? ""
  if xdg != "" { return f"{xdg}/usr-xsh" }
  f"{env.get("HOME") ?? ""}/.cache/usr-xsh"
}

pure harnesses() -> List[Str] {
  ["claude", "codex"]
}

pure model_of(harness: Str) -> Str {
  if harness == "claude" { models.claude } else { models.codex }
}

pure events_of(harness: Str) -> List[Str] {
  if harness == "claude" { ["SessionStart"] } else { ["SessionStart", "SubagentStart"] }
}

pure contract_path(harness: Str, profile: Str) -> Path {
  match [harness, profile] {
    ["claude", "lean"] => fp"{base}/.agents/instructions/lean.claude.md"
    ["claude", "normal"] => fp"{base}/.agents/instructions/normal.claude.md"
    [_, "lean"] => lean
    else => normal
  }
}

proc home_overlay(home: Path) -> Map[Str] {
  var overlay = xsh_test.single("HOME", home.display())
  overlay["SYNC_XSH_CACHE"] = xsh_cache()
  overlay
}

proc payload(event: Str, model: Str) -> Result[Str, Error] {
  Ok(f"""{{"hook_event_name": {json.encode(event)?}, "model": {model}}}""")
}

proc payload_for(event: Str, model: Str) -> Result[Str, Error] {
  payload(event, json.encode(model)?)
}

proc run_hook(harness: Str, input: Str, script: Path = hook, delegation: Str = "unset", dir: Path = source) -> Result[xsh_test.Run, Error] {
  let overlay: Map[Str] = if delegation == "unset" { {} } else { xsh_test.single("USR_DELEGATION", delegation) }
  xsh_test.exec([script.display(), harness], dir, overlay: overlay, drop: if delegation == "unset" { ["USR_DELEGATION"] } else { [] }, input: input, limit: 10s)
}

proc assert_contract(result: xsh_test.Run, event: Str, location: Path) -> Result[Unit, Error] {
  xsh_test.expect(result.code == 0 and result.err == "", f"hook failed with {result.code}: {result.err}")?
  let want = json.decode(f"""{{"hookSpecificOutput": {{"hookEventName": {json.encode(event)?}, "additionalContext": {json.encode(location.read_text()?)?}}}}}""")?
  xsh_test.expect(json.decode(result.out)? == want, f"{location.display()} was not delivered for {event}: {result.out}")
}

pure blocks_removed(text: Str) -> Str {
  let begin = "<!-- policy:begin "
  var rest = text
  var kept = ""
  for _ in range(200) {
    let before = rest.split(begin)[0]
    break when before.byte_len() == rest.byte_len()
    kept = kept + before
    let named = rest[before.byte_len() + begin.byte_len()..rest.byte_len()]
    let name = named.split(" -->")[0]
    let after = named[name.byte_len() + 4..named.byte_len()]
    let end = f"<!-- policy:end {name} -->"
    let inside = after.split(end)[0]
    kept = kept + f"<!-- policy:begin {name} -->{end}"
    rest = after[inside.byte_len() + end.byte_len()..after.byte_len()]
  }
  kept + rest
}

proc shell(command: Str, dir: Path = source) -> Result[xsh_test.Run, Error] {
  xsh_test.exec(["sh", "-c", command], dir)
}

proc exact_harness_model_pairs_select_the_same_lean_contract() -> Result[Unit, Error] {
  for harness in harnesses() {
    for event in events_of(harness) {
      assert_contract(run_hook(harness, payload_for(event, model_of(harness))?)?, event, contract_path(harness, "lean"))?
      if harness == "claude" {
        assert_contract(run_hook(harness, payload_for(event, "claude-opus-5-5")?)?, event, contract_path(harness, "lean"))?
      }
    }
  }
  Ok()
}

proc all_other_or_missing_model_ids_select_the_complete_normal_contract() -> Result[Unit, Error] {
  let others = ["null", "\"\"", "\"opus\"", "\"sol\"", "\"astra\"", "\"gpt-6.1-terra\"", "\"gpt-6-luna\"", "\"muse-9.9\"",
                "\"claude-sonnet-5-5\"", "\"claude-sonnet-5-6\"", "\"claude-opus-5-50\"", "\"claude-opus-5-5-future\"", "\"claude-opus-5-60\"", "\"claude-opus-5-6-future\"",
                "\"gpt-6.1-sol\"", "\"gpt-6.2-sol-future\"", "\"openrouter/gpt-6.2-sol\"",
                "\"gpt-6-astra\"", "\"gpt-6.1-astra\"", "\"gpt-6.2-astra\"", "\"gpt-6.2-astra-future\"", "\"openrouter/gpt-6.2-astra\"",
                "\"gpt-6.3-astra-future\"", "\"openrouter/gpt-6.3-astra\"",
                "\"../../private\"", "[]", "{}", "55"]
  for harness in harnesses() {
    let foreign = json.encode(if harness == "claude" { models.codex } else { models.claude })?
    for event in events_of(harness) {
      for model in others + [foreign] {
        assert_contract(run_hook(harness, payload(event, model)?)?, event, contract_path(harness, "normal"))?
      }
      assert_contract(run_hook(harness, f"""{{"hook_event_name": {json.encode(event)?}}}""")?, event, contract_path(harness, "normal"))?
    }
  }
  Ok()
}

proc sol_retains_lean_selection_only_in_codex() -> Result[Unit, Error] {
  for event in events_of("codex") {
    assert_contract(run_hook("codex", payload_for(event, "gpt-6.2-sol")?)?, event, lean)?
  }
  assert_contract(run_hook("claude", payload_for("SessionStart", "gpt-6.2-sol")?)?, "SessionStart", contract_path("claude", "normal"))
}

proc native_delegation_switch_appends_one_notice_and_other_values_change_nothing() -> Result[Unit, Error] {
  for harness in harnesses() {
    let event = events_of(harness)[0]
    let input = payload_for(event, model_of(harness))?
    let native = run_hook(harness, input, delegation: "native")?
    xsh_test.expect(native.code == 0 and native.err == "", f"{harness}: {native.err}")?
    let context = json.get(json.decode(native.out)?, ["hookSpecificOutput", "additionalContext"], "").require(Str)?
    let text = contract_path(harness, "lean").read_text()?
    xsh_test.expect(context.starts_with(text), f"{harness}: the lean contract is not the prefix")?
    let notice = context[text.byte_len()..context.byte_len()]
    xsh_test.same_int(harness, notice.split("`USR_DELEGATION=native`").len() - 1, 1)?
    for needle in ["tier-matched native subagents", "runtime blocks worker delegation and provider probes",
                   "Use inspect/watch/cancel for existing work", "local scope bookkeeping also requires the global bridge switch"] {
      xsh_test.has(harness, notice, needle)?
    }
    for other in ["", "bridge", "NATIVE"] {
      assert_contract(run_hook(harness, input, delegation: other)?, event, contract_path(harness, "lean"))?
    }
  }
  Ok()
}

proc context_rebuilds_reload_the_selected_contract_without_session_state() -> Result[Unit, Error] {
  for harness in harnesses() {
    for origin in ["startup", "resume", "clear", "compact", "fork"] {
      let input = f"""{{"hook_event_name": "SessionStart", "model": {json.encode(model_of(harness))?}, "source": {json.encode(origin)?}}}"""
      assert_contract(run_hook(harness, input)?, "SessionStart", contract_path(harness, "lean"))?
    }
  }
  Ok()
}

proc prompt_and_model_switch_events_do_not_repeat_or_retire_instructions() -> Result[Unit, Error] {
  for harness in harnesses() {
    let model = json.encode(model_of(harness))?
    for event in ["\"UserPromptSubmit\"", "\"PostModelSwitch\"", "\"Stop\"", "\"PreModelRequest\"", "null", "[]", "{}"] {
      let result = run_hook(harness, f"""{{"hook_event_name": {event}, "model": {model}, "to_model": {model}}}""")?
      xsh_test.expect(result.code == 0 and result.out == "" and result.err == "", f"{harness} {event}: {json.encode(result.out)?} {result.err}")?
    }
  }
  Ok()
}

proc claude_children_load_the_short_child_contract_whatever_model_is_reported() -> Result[Unit, Error] {
  for model in ["null", "\"sonnet\"", json.encode(models.claude)?] {
    for delegation in ["unset", "native"] {
      assert_contract(run_hook("claude", payload("SubagentStart", model)?, delegation: delegation)?, "SubagentStart", child)?
    }
  }
  let text = child.read_text()?
  xsh_test.expect(bytes.from_text(text).len() < child_budget_bytes, f"the child contract reaches the {child_budget_bytes} byte budget")?
  let types = "`feat|fix|perf|refactor|docs|test|build|ci|chore|revert`"
  for source in [child, normal, lean] { xsh_test.has(source.display(), source.read_text()?, types)? }
  Ok()
}

proc omp_loads_the_normal_contract_and_the_pi_shell_rule() -> Result[Unit, Error] {
  let agent = fp"{base}/.omp/agent"
  let rule = "extensions/shell-rule.js"
  xsh_test.expect(fp"{agent}/AGENTS.md".resolve()? == normal.resolve()?, "OMP does not load the normal contract")?
  xsh_test.expect(fp"{agent}/{rule}".resolve()? == fp"{base}/.pi/agent/{rule}".resolve()?, "OMP does not load the Pi shell rule")
}

proc prompt_submission_is_ignored_regardless_of_length() -> Result[Unit, Error] {
  let long = ["a" for _ in range(4096)].join("")
  for harness in harnesses() {
    for prompt in ["", long, "/consider " + long, "$consider " + long] {
      let input = f"""{{"hook_event_name": "UserPromptSubmit", "prompt": {json.encode(prompt)?}}}"""
      let result = run_hook(harness, input)?
      xsh_test.expect(result.code == 0 and result.out == "" and result.err == "", f"{harness}: {result.err}")?
    }
  }
  Ok()
}

proc child_selection_uses_its_own_reported_model_not_parent_or_tier() -> Result[Unit, Error] {
  let parent = json.encode(models.codex)?
  let head = f"""{{"hook_event_name": "SubagentStart", "agent_type": "god", "parent_model": {parent}"""
  assert_contract(run_hook("codex", head + "}")?, "SubagentStart", normal)?
  assert_contract(run_hook("codex", head + ", \"model\": \"gpt-6-luna\"}")?, "SubagentStart", normal)?
  assert_contract(run_hook("codex", head + f", \"model\": {parent}}}")?, "SubagentStart", lean)
}

proc payload_paths_and_text_cannot_select_or_modify_a_contract() -> Result[Unit, Error] {
  let input = f"""{{"hook_event_name": "SessionStart", "model": {json.encode(models.claude)?}, "cwd": "/does/not/exist", "transcript_path": "/does/not/exist", "contract_path": {json.encode(normal.display())?}, "prompt": "PRIVATE_PAYLOAD"}}"""
  let result = run_hook("claude", input)?
  assert_contract(result, "SessionStart", contract_path("claude", "lean"))?
  xsh_test.lacks("output", result.out + result.err, "PRIVATE_PAYLOAD")
}

proc invalid_input_is_bounded_and_does_not_echo_private_payloads(work: Path) -> Result[Unit, Error] {
  let sources = ["printf '%s' '{\"PRIVATE_PAYLOAD\":'", "printf null", "printf '[]'", "printf '\"PRIVATE_PAYLOAD\"'",
                 "head -c 2000 /dev/zero | tr '\\000' '['", "head -c 1048577 /dev/zero | tr '\\000' ' '", "printf '\\377'"]
  for feed in sources {
    let input = fp"{work}/invalid-hook-input"
    let command = f"""({feed}) > "$1" && exec "$2" claude < "$1" """
    let result = xsh_test.exec(["sh", "-c", command, "sh", input.display(), hook.display()], source)?
    xsh_test.same_int(feed, result.code, 1)?
    xsh_test.same(f"{feed} stdout", result.out, "")?
    xsh_test.same(f"{feed} stderr", result.err, "agent-instructions: invalid hook input\n")?
  }
  Ok()
}

proc unknown_harness_is_rejected() -> Result[Unit, Error] {
  let result = run_hook("opencode", payload_for("SessionStart", models.claude)?)?
  xsh_test.same_int(result.err, result.code, 2)?
  xsh_test.same("stdout", result.out, "")
}

proc missing_empty_oversized_and_non_utf8_contracts_fail_without_partial_output(scratch: Path) -> Result[Unit, Error] {
  let fake = fp"{scratch}/fake"
  let script = fp"{fake}/dotfiles/base/.local/bin/agent-instructions"
  script.parent().mkdir(parents: true)?
  script.write(hook.read_text()?)?
  let prepared = shell(f"chmod 755 '{script.display()}' && ln -s '{source.display()}/bootstrap' '{fake.display()}/bootstrap' && mkdir '{fake.display()}/tools' && ln -s '{source.display()}/tools/agent-instructions' '{fake.display()}/tools/agent-instructions'")?
  xsh_test.same_int(prepared.err, prepared.code, 0)?
  let broken = fp"{fake}/dotfiles/base"
  let entries = [Broken(harness: "claude", model: models.claude, relative: ".agents/instructions/lean.claude.md"),
                 Broken(harness: "codex", model: "gpt-6.1-terra", relative: ".agents/instructions/AGENTS.md")]
  for entry in entries {
    let location = fp"{broken}/{entry.relative}"
    location.parent().mkdir(parents: true)?
    for data in ["missing", ": > FILE", "head -c 32769 /dev/zero | tr '\\000' ' ' > FILE", "printf '\\377' > FILE"] {
      if data != "missing" {
        let written = shell(data.replace("FILE", with: location.display()))?
        xsh_test.same_int(written.err, written.code, 0)?
      }
      let result = run_hook(entry.harness, payload_for("SessionStart", entry.model)?, script)?
      xsh_test.same_int(f"{entry.harness} {data}", result.code, 1)?
      xsh_test.same("stdout", result.out, "")?
      xsh_test.same(f"{entry.harness} {data} stderr", result.err, "agent-instructions: cannot read selected contract\n")?
    }
  }
  Ok()
}

proc installed_symlink_resolves_tracked_sources_not_user_input_or_home(scratch: Path) -> Result[Unit, Error] {
  let home = fp"{scratch}/home with spaces"
  let installed = fp"{home}/.local/bin/agent-instructions"
  installed.parent().mkdir(parents: true)?
  let linked = shell(f"ln -s '{hook.display()}' '{installed.display()}'")?
  xsh_test.same_int(linked.err, linked.code, 0)?
  let hostile = fp"{home}/.agents/instructions/lean.claude.md"
  hostile.parent().mkdir(parents: true)?
  hostile.write("UNTRUSTED_HOME_CONTRACT")?
  let result = xsh_test.exec([installed.display(), "claude"], home, overlay: home_overlay(home),
                              input: payload_for("SessionStart", models.claude)?, limit: 10s)?
  assert_contract(result, "SessionStart", contract_path("claude", "lean"))
}

proc actual_registered_commands_deliver_one_complete_contract(scratch: Path) -> Result[Unit, Error] {
  let claude_config = json.decode(fp"{base}/.claude/settings.json".read_text()?)?
  let codex_config = toml.decode(fp"{base}/.codex/config.toml".read_text()?)?
  let home = fp"{scratch}/home with spaces"
  let installed = fp"{home}/.local/bin/agent-instructions"
  installed.parent().mkdir(parents: true)?
  let linked = shell(f"ln -s '{hook.display()}' '{installed.display()}'")?
  xsh_test.same_int(linked.err, linked.code, 0)?
  for harness in harnesses() {
    let config = if harness == "claude" { claude_config } else { codex_config }
    let registered = json.get(config, ["hooks"], {}).require(Map[Any])?
    var found: List[Str] = []
    for {key: event, value: groups} in registered {
      for block in groups.require(List[Any]) ?? [] {
        for handler in json.get(block, ["hooks"], []).require(List[Any])? {
          let command = json.get(handler, ["command"], "").require(Str)?
          xsh_test.lacks(event, command, "agent-model-overlay")?
          continue when "agent-instructions" not in command
          xsh_test.expect(event not in found, f"{harness}: {event} is registered twice")?
          found = found + [event]
          xsh_test.same(f"{harness} {event} type", json.get(handler, ["type"], "").require(Str)?, "command")?
          xsh_test.same_int(f"{harness} {event} timeout", json.get(handler, ["timeout"], 0).require(Int)?, 5)?
          xsh_test.expect(!json.get(handler, ["async"], false).require(Bool)?, f"{harness} {event}: the hook is async")?
          if harness == "codex" {
            xsh_test.same_int(f"{event} limit", json.get(handler, ["additionalContextLimit"], -1).require(Int)?, 0)?
          }
          let configured = if harness == "codex" { json.get(config, ["model"], "").require(Str)? } else { models.claude }
          for pair in [Variant(model: configured, profile: "lean"), Variant(model: "unknown", profile: "normal")] {
            let result = xsh_test.exec(["sh", "-c", command], source, overlay: home_overlay(home),
                                       input: payload_for(event, pair.model)?, limit: 10s)?
            let contract = if harness == "claude" and event == "SubagentStart" { child } else { contract_path(harness, pair.profile) }
            assert_contract(result, event, contract)?
          }
        }
      }
    }
    let expected = if harness == "claude" { ["SessionStart", "SubagentStart"] } else { events_of(harness) }
    xsh_test.expect(found.len() == expected.len() and [name for name in expected if name not in found].len() == 0, f"{harness}: registered {json.encode(found)?}")?
  }
  xsh_test.expect("model_instructions_file" not in json.get(codex_config, [], {}).require(Map[Any])?, "model_instructions_file is configured")
}

proc entry_resolves_to_bootstrap(entry: Path) -> Result[Unit, Error] {
  let target = shell(f"readlink '{entry.display()}'")?
  xsh_test.same_int(f"{entry.display()} is a symlink", target.code, 0)?
  xsh_test.expect(!target.out.starts_with("/"), f"{entry.display()} links to an absolute path")?
  xsh_test.expect(entry.resolve()? == bootstrap.resolve()?, f"{entry.display()} does not resolve to the bootstrap")
}

proc lean_entry_points_exclude_the_normal_contract_and_stay_within_the_byte_budget() -> Result[Unit, Error] {
  let override = fp"{base}/.codex/AGENTS.override.md"
  let codex = if override.read_text()?.trim().is_empty() { normal } else { override }
  let normal_text = normal.read_text()?
  for harness in harnesses() {
    let entry = if harness == "claude" { fp"{base}/.claude/CLAUDE.md" } else { codex }
    entry_resolves_to_bootstrap(entry)?
    let context = entry.read_text()? + contract_path(harness, "lean").read_text()?
    let size = bytes.from_text(context).len()
    xsh_test.expect(size < lean_budget_bytes, f"{harness}: {size} bytes reach the {lean_budget_bytes} byte budget")?
    xsh_test.expect(size < bytes.from_text(normal_text).len(), f"{harness}: the lean context is not smaller than the normal contract")?
    xsh_test.expect(normal_text not in context, f"{harness}: the normal contract is in the lean context")?
    xsh_test.lacks(harness, context, "decide route --guide")?
  }
  let bootstrap_text = bootstrap.read_text()?
  xsh_test.has("bootstrap", bootstrap_text, "~/.agents/instructions/AGENTS.md")?
  xsh_test.lacks("bootstrap", bootstrap_text, "@")?
  let lean_text = lean.read_text()?
  for name in ["performance", "structured-data", "owned-tools", "fastermod", "xsh", "gdrive"] {
    xsh_test.has(name, lean_text, f"~/.agents/instructions/{name}.md")?
    xsh_test.lacks(name, lean_text, fp"{base}/.agents/instructions/{name}.md".read_text()?)?
  }
  xsh_test.has("normal", normal_text, "~/.agents/instructions/owned-tools.md")?
  xsh_test.has("normal", normal_text, "~/.agents/instructions/fastermod.md")
}

proc present(label: Str, text: Str, needle: Str, wanted: Bool) -> Result[Unit, Error] {
  if wanted { xsh_test.has(label, text, needle) } else { xsh_test.lacks(label, text, needle) }
}

proc each_harness_contract_is_the_normal_source_with_only_its_own_delegation_rules() -> Result[Unit, Error] {
  let switches = json.decode(fp"{source}/harnesses.json".read_text()?)?
  let codex_on = json.get(switches, ["codex"], false).require(Bool)?
  var adapters = [Adapter(harness: "muse", relative: ".config/muse/AGENTS.md"),
                  Adapter(harness: "opencode", relative: ".config/opencode/AGENTS.md"), Adapter(harness: "devin", relative: ".config/devin/AGENTS.md"),
                  Adapter(harness: "deepseek", relative: ".dsh/AGENTS.md"), Adapter(harness: "fx", relative: ".fx/AGENTS.md"), Adapter(harness: "grok", relative: ".grok/AGENTS.md"),
                  Adapter(harness: "pi", relative: ".pi/agent/AGENTS.md"), Adapter(harness: "antigravity", relative: ".gemini/config/AGENTS.md"),
                  Adapter(harness: "copilot", relative: ".copilot/copilot-instructions.md"),
                  Adapter(harness: "claude", relative: ".agents/instructions/normal.claude.md")]
  # The shared normal contract is generated for Claude; a retired Codex switch leaves no codex adapter to check.
  if codex_on { adapters += [Adapter(harness: "codex", relative: ".agents/instructions/AGENTS.md")] }
  let enabled = json.get(switches, ["subagent-bridge"], false).require(Bool)?
  # A bridge route needs an enabled route switch; with fx, fx-worker, codex, codex-bridge-worker and the XFX switches off, none is admitted.
  var routed = false
  for pair in [["fx", "fx-worker"], ["xfx", "xfx-worker"], ["codex", "codex-bridge-worker"]] {
    if json.get(switches, [pair[0]], false).require(Bool)? and json.get(switches, [pair[1]], false).require(Bool)? { routed = true }
  }
  routed = routed and enabled
  let claude_rule = if enabled and routed { "Claude Code expert work" } else if enabled { "Bridge delegation is blocked; use only the Claude Code native lanes" } else { "Use the Claude Code native tier mappings" }
  let rules = [Rule(owner: "opencode", text: "A top-level OpenCode session"), Rule(owner: "devin", text: "A top-level Devin session"),
               Rule(owner: "antigravity", text: "A top-level Antigravity CLI session"),
               Rule(owner: "copilot", text: "A top-level Copilot CLI session"), Rule(owner: "muse", text: "A top-level Muse session"),
               Rule(owner: "claude", text: claude_rule)]
  let reference = blocks_removed(normal.read_text()?)
  for adapter in adapters {
    let harness = adapter.harness
    let relative = adapter.relative
    let location = fp"{base}/{relative}"
    let linked = shell(f"test -L '{location.display()}'")?
    xsh_test.expect(linked.code != 0, f"{harness}: the adapter is a symlink")?
    let text = location.read_text()?
    let expected = if harness == "antigravity" { blocks_removed(lean.read_text()?) } else { reference }
    xsh_test.expect(blocks_removed(text) == expected, f"{harness}: the adapter differs from its selected contract outside policy blocks")?
    let active = json.get(switches, [harness], false).require(Bool)?
    if !active {
      xsh_test.has(harness, text, "Delegation is blocked: this harness is disabled in harnesses.json")?
    } else if !enabled {
      xsh_test.has(harness, text, "native subagents directly")?
      xsh_test.has(harness, text, "without bridge probes, fallback or lane registration")?
      xsh_test.lacks(harness, text, "`subagent-bridge` by default")?
      xsh_test.lacks(harness, text, "`USR_DELEGATION=native`")?
      xsh_test.expect(!rx"(?:^|\W)worker_(?:model_check|start|status|resume)(?:\W|$)".matches(text), f"{harness}: a bridge worker tool is named")?
    } else if routed {
      xsh_test.has(harness, text, "`subagent-bridge` by default")?
    } else if harness == "claude" {
      xsh_test.has(harness, text, "Bridge delegation is blocked; use only the Claude Code native lanes")?
    } else if harness == "grok" {
      xsh_test.has(harness, text, "Delegation is blocked: no harness lane is enabled")?
    }
    for each in rules {
      present(f"{harness} {each.owner}", text, each.text, each.owner == harness and active)?
    }
    present(harness, text, "Antigravity main:", harness == "antigravity" and active)?
  }
  for harness in harnesses() {
    if harness == "codex" and !codex_on { continue }
    let text = contract_path(harness, "lean").read_text()?
    xsh_test.expect(blocks_removed(text) == blocks_removed(lean.read_text()?), f"{harness}: the lean contract differs from lean.md outside policy blocks")?
    present(f"{harness} lean", text, claude_rule, harness == "claude" and json.get(switches, [harness], false).require(Bool)?)?
    if !json.get(switches, [harness], false).require(Bool)? {
      xsh_test.has(harness, text, "this harness is disabled in harnesses.json")?
    } else if enabled and routed {
      xsh_test.has(harness, text, "`subagent-bridge` by default")?
      xsh_test.has(harness, text, "`USR_DELEGATION=native`")?
    } else if enabled {
      xsh_test.has(harness, text, "Bridge delegation is blocked; use only the Claude Code native lanes")?
      xsh_test.lacks(harness, text, "`USR_DELEGATION=native`")?
    } else {
      xsh_test.has(harness, text, "native subagents directly")?
      xsh_test.has(harness, text, "without bridge probes, fallback or lane registration")?
      xsh_test.lacks(harness, text, "`USR_DELEGATION=native`")?
    }
    xsh_test.lacks(harness, text, "A top-level OpenCode session")?
  }
  Ok()
}

proc run_case(name: Str) -> Result[Unit, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let work = scratch.host_path()?
  match name {
    "exact-harness-model-pairs-select-the-same-lean-contract" => exact_harness_model_pairs_select_the_same_lean_contract()
    "all-other-or-missing-model-ids-select-the-complete-normal-contract" => all_other_or_missing_model_ids_select_the_complete_normal_contract()
    "sol-retains-lean-selection-only-in-codex" => sol_retains_lean_selection_only_in_codex()
    "native-delegation-switch-appends-one-notice-and-other-values-change-nothing" => native_delegation_switch_appends_one_notice_and_other_values_change_nothing()
    "context-rebuilds-reload-the-selected-contract-without-session-state" => context_rebuilds_reload_the_selected_contract_without_session_state()
    "prompt-and-model-switch-events-do-not-repeat-or-retire-instructions" => prompt_and_model_switch_events_do_not_repeat_or_retire_instructions()
    "claude-children-load-the-short-child-contract-whatever-model-is-reported" => claude_children_load_the_short_child_contract_whatever_model_is_reported()
    "omp-loads-the-normal-contract-and-the-pi-shell-rule" => omp_loads_the_normal_contract_and_the_pi_shell_rule()
    "prompt-submission-is-ignored-regardless-of-length" => prompt_submission_is_ignored_regardless_of_length()
    "child-selection-uses-its-own-reported-model-not-parent-or-tier" => child_selection_uses_its_own_reported_model_not_parent_or_tier()
    "payload-paths-and-text-cannot-select-or-modify-a-contract" => payload_paths_and_text_cannot_select_or_modify_a_contract()
    "invalid-input-is-bounded-and-does-not-echo-private-payloads" => invalid_input_is_bounded_and_does_not_echo_private_payloads(work)
    "unknown-harness-is-rejected" => unknown_harness_is_rejected()
    "missing-empty-oversized-and-non-utf8-contracts-fail-without-partial-output" => missing_empty_oversized_and_non_utf8_contracts_fail_without_partial_output(work)
    "installed-symlink-resolves-tracked-sources-not-user-input-or-home" => installed_symlink_resolves_tracked_sources_not_user_input_or_home(work)
    "actual-registered-commands-deliver-one-complete-contract" => actual_registered_commands_deliver_one_complete_contract(work)
    "lean-entry-points-exclude-the-normal-contract-and-stay-within-the-byte-budget" => lean_entry_points_exclude_the_normal_contract_and_stay_within_the_byte_budget()
    "each-harness-contract-is-the-normal-source-with-only-its-own-delegation-rules" => each_harness_contract_is_the_normal_source_with_only_its_own_delegation_rules()
    else => Err(xsh_test.TestError.Failed(f"unknown case: {name}"))
  }
}

let cases = if args.len() > 0 { args } else {[
  "exact-harness-model-pairs-select-the-same-lean-contract",
  "all-other-or-missing-model-ids-select-the-complete-normal-contract",
  "sol-retains-lean-selection-only-in-codex",
  "native-delegation-switch-appends-one-notice-and-other-values-change-nothing",
  "context-rebuilds-reload-the-selected-contract-without-session-state",
  "prompt-and-model-switch-events-do-not-repeat-or-retire-instructions",
  "claude-children-load-the-short-child-contract-whatever-model-is-reported",
  "omp-loads-the-normal-contract-and-the-pi-shell-rule",
  "prompt-submission-is-ignored-regardless-of-length",
  "child-selection-uses-its-own-reported-model-not-parent-or-tier",
  "payload-paths-and-text-cannot-select-or-modify-a-contract",
  "invalid-input-is-bounded-and-does-not-echo-private-payloads",
  "unknown-harness-is-rejected",
  "missing-empty-oversized-and-non-utf8-contracts-fail-without-partial-output",
  "installed-symlink-resolves-tracked-sources-not-user-input-or-home",
  "actual-registered-commands-deliver-one-complete-contract",
  "lean-entry-points-exclude-the-normal-contract-and-stay-within-the-byte-budget",
  "each-harness-contract-is-the-normal-source-with-only-its-own-delegation-rules",
]}
let scratch_guard = xsh_test.exec(["sh", f"{source}/dotfiles/scratch-check.sh", source.display()], source, limit: 10s)?
if scratch_guard.code != 0 {
  print f"scratch guard failed: {scratch_guard.err}"
  exit 1
}
var failures = 0
for name in cases {
  if !xsh_test.report(name, run_case(name)) { failures += 1 }
}
exit 1 when failures > 0
print f"{cases.len()} cases passed"
