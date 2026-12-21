use xsh_test

type Capture = {argv: List[Str], pid: Int, stdin: Str, env: Map[Str]}
type Rig = {home: Path, bin: Path, shims: Path, capture: Path, config: Path, pi_settings: Path, scene: Map[Str]}
type Alias = {name: Str, canonical: Str}

let source = p".".resolve()?
let python = process.which("python3")?
let shim_source = fp"{source}/dotfiles/base/.local/lib/harness-shims"
let names = ["codex", "claude", "copilot", "pi", "opencode", "devin", "agy", "fx", "muse", "dsh"]
let switch_ids = ["claude", "codex", "pi", "opencode", "opencode-go", "openrouter", "devin", "antigravity", "copilot", "fx", "fx-worker", "muse", "deepseek",
                  "subagent-bridge", "devin-free", "codex-bridge-worker", "vercel-token-pass"]
let policy_env = ["CLAUDE_CODE_ENABLE_CFC", "DO_NOT_TRACK"]
let fake = r"""
import json, os, sys
from pathlib import Path
keys = json.loads(os.environ["HARNESS_TEST_ENV_KEYS"])
record = {"argv": sys.argv[1:], "pid": os.getpid(), "stdin": sys.stdin.read(),
          "env": {key: os.environ[key] for key in keys if key in os.environ}}
Path(os.environ["HARNESS_TEST_CAPTURE"]).write_text(json.dumps(record))
sys.stdout.write("upstream stdout\n")
sys.stderr.write("upstream stderr\n")
sys.exit(int(os.environ.get("HARNESS_TEST_STATUS", "0")))
"""

proc xsh_cache() -> Str {
  let given = env.get("SYNC_XSH_CACHE") ?? ""
  if given != "" { return given }
  let xdg = env.get("XDG_CACHE_HOME") ?? ""
  if xdg != "" { return f"{xdg}/usr-xsh" }
  f"{env.get("HOME") ?? ""}/.cache/usr-xsh"
}

pure env_argv(scene: Map[Str]) -> List[Str] {
  ["/usr/bin/env", "-i"] + [f"{key}={value}" for {key, value} in scene]
}

pure with_env(scene: Map[Str], extra: Map[Str]) -> Map[Str] {
  var all = scene
  for {key, value} in extra {
    all[key] = value
  }
  all
}

proc with_keys(scene: Map[Str], keys: List[Str]) -> Result[Map[Str], Error] {
  Ok(with_env(scene, xsh_test.single("HARNESS_TEST_ENV_KEYS", json.encode(keys)?)))
}

proc shell(command: Str, dir: Path = source) -> Result[xsh_test.Run, Error] {
  xsh_test.exec(["sh", "-c", command], dir)
}

proc switches_text(switches: Map[Bool]) -> Str {
  "{" + [f"\"{key}\": {if value { "true" } else { "false" }}" for {key, value} in switches].join(", ") + "}"
}

proc save(rig: Rig, switches: Map[Bool]) -> Result[Unit, Error] {
  rig.config.write(switches_text(switches))?
  Ok()
}

proc build(work: Path) -> Result[Rig, Error] {
  let home = fp"{work}/harness lean-"
  let bin = fp"{home}/.local/bin"
  let shims = fp"{home}/.local/lib/harness-shims"
  let repo = fp"{home}/usr"
  bin.mkdir(parents: true)?
  shims.mkdir(parents: true)?
  let helper = fp"{repo}/dotfiles/base/.local/bin/harness-enabled"
  helper.parent().mkdir(parents: true)?
  xsh_test.write_exec(helper, fp"{source}/dotfiles/base/.local/bin/harness-enabled".read_text()?)?
  for file in ["tools/sync/harness_enabled.xsh", "tools/sync/harnesses.xsh", "bootstrap/xsh-run", "bootstrap/xsh-runtime.lock"] {
    let copy = fp"{repo}/{file}"
    copy.parent().mkdir(parents: true)?
    copy.write(fp"{source}/{file}".read_text()?)?
  }
  var switches: Map[Bool] = {}
  for id in switch_ids {
    switches[id] = true
  }
  let config = fp"{repo}/harnesses.json"
  let pi_settings = fp"{home}/.pi/agent/settings.json"
  pi_settings.parent().mkdir(parents: true)?
  pi_settings.write("{\"defaultProvider\": \"opencode-go\", \"defaultModel\": \"fixture\"}")?
  let client = fp"{home}/fake.py"
  client.write(fake)?
  var links = f"ln -s '{helper}' '{bin}/harness-enabled'"
  for name in names {
    links += f" && ln -s '{shim_source}/{name}' '{shims}/{name}'"
    xsh_test.write_exec(fp"{bin}/{name}", f"#!/bin/sh\nexec '{python}' -I -S '{client}' \"$@\"\n")?
  }
  xsh_test.write_exec(fp"{bin}/agent-admit", fp"{source}/dotfiles/base/.local/bin/agent-admit".read_text()?)?
  let linked = shell(links)?
  xsh_test.same_int(linked.err, linked.code, 0)?
  var scene: Map[Str] = {
    HOME: home.display(), PATH: f"{shims}:{shims}:{bin}:/usr/bin:/bin", SYNC_XSH_CACHE: xsh_cache(), HARNESS_TEST_CAPTURE: f"{home}/capture.json",
    HARNESS_TEST_KEEP: "ordinary inherited value", USR_ADMISSION_TREE: f"{home}/no-admission-tree",
  }
  for name in policy_env {
    scene[name] = "inherited"
  }
  scene["HARNESS_TEST_ENV_KEYS"] = json.encode(policy_env + ["HARNESS_TEST_KEEP"])?
  let rig = Rig(home: home, bin: bin, shims: shims, capture: fp"{home}/capture.json", config: config, pi_settings: pi_settings, scene: scene)
  save(rig, switches)?
  Ok(rig)
}

proc invoke(rig: Rig, scene: Map[Str], name: Str, args: List[Str], status: Int = 0) -> Result[Capture, Error] {
  if rig.capture.exists()? { rig.capture.remove()? }
  let launched = xsh_test.exec_launched(env_argv(with_env(scene, xsh_test.single("HARNESS_TEST_STATUS", f"{status}"))) + [f"{rig.shims}/{name}"] + args,
                                        rig.home, input: "input unchanged\n", limit: 5s)?
  xsh_test.same_int(f"{name} {json.encode(args)?} {launched.run.err}", launched.run.code, status)?
  xsh_test.same(f"{name} stdout", launched.run.out, "upstream stdout\n")?
  xsh_test.same(f"{name} stderr", launched.run.err, "upstream stderr\n")?
  let record = json.decode(rig.capture.read_text()?)?.require(Capture)?
  xsh_test.same_int(f"{name}: the shim must exec, not supervise the client", record.pid, launched.pid)?
  xsh_test.same(f"{name} stdin", record.stdin, "input unchanged\n")?
  xsh_test.same(f"{name} HARNESS_TEST_KEEP", record.env.get("HARNESS_TEST_KEEP")?, "ordinary inherited value")?
  Ok(record)
}

proc call(rig: Rig, scene: Map[Str], argv: List[Str]) -> Result[xsh_test.Run, Error] {
  xsh_test.exec(env_argv(scene) + argv, rig.home, limit: 5s)
}

proc same_args(label: Str, got: List[Str], want: List[Str]) -> Result[Unit, Error] {
  xsh_test.expect(got == want, f"{label}: expected {json.encode(want)?}, got {json.encode(got)?}")
}

proc forwarded(rig: Rig, scene: Map[Str], name: Str, args: List[Str], want: List[Str]) -> Result[Unit, Error] {
  same_args(f"{name} {json.encode(args)?}", invoke(rig, scene, name, args)?.argv, want)
}

proc refused(rig: Rig, scene: Map[Str], name: Str, args: List[Str], status: Int = 1) -> Result[xsh_test.Run, Error] {
  if rig.capture.exists()? { rig.capture.remove()? }
  let result = call(rig, scene, [f"{rig.shims}/{name}"] + args)?
  xsh_test.same_int(f"{name} {json.encode(args)?} {result.err}", result.code, status)?
  xsh_test.expect(!rig.capture.exists()?, f"{name} {json.encode(args)?}: the blocked client was launched")?
  Ok(result)
}

proc helper_run(rig: Rig, scene: Map[Str], args: List[Str]) -> Result[xsh_test.Run, Error] {
  call(rig, scene, [f"{rig.bin}/harness-enabled"] + args)
}

proc native_parent_markers_are_sticky_and_do_not_block_scoped_workers(rig: Rig) -> Result[Unit, Error] {
  var scene = with_keys(rig.scene, ["HARNESS_TEST_KEEP", "USR_NATIVE_PARENT", "USR_SCOPED_WORKER"])?
  let markers = [Alias(name: "opencode", canonical: "opencode"), Alias(name: "devin", canonical: "devin"),
                 Alias(name: "agy", canonical: "antigravity"), Alias(name: "copilot", canonical: "copilot")]
  for entry in markers {
    for inherited in ["<unset>", ""] + [item.canonical for item in markers] + ["unknown-parent"] {
      let launch = if inherited == "<unset>" { scene } else { with_env(scene, xsh_test.single("USR_NATIVE_PARENT", inherited)) }
      let record = invoke(rig, launch, entry.name, [])?
      let want = if inherited == "<unset>" or inherited == "" { entry.canonical } else { inherited }
      xsh_test.same(f"{entry.name} inherited {inherited}", record.env.get("USR_NATIVE_PARENT")?, want)?
    }
  }
  scene = with_env(scene, xsh_test.single("USR_SCOPED_WORKER", "1"))
  let record = invoke(rig, scene, "agy", ["-p", "worker prompt"])?
  same_args("worker argv", record.argv, ["-p", "worker prompt"])?
  xsh_test.same("native parent", record.env.get("USR_NATIVE_PARENT")?, "antigravity")?
  xsh_test.same("scoped worker", record.env.get("USR_SCOPED_WORKER")?, "1")
}

proc other_shims_preserve_inherited_native_parent(rig: Rig) -> Result[Unit, Error] {
  var scene = with_keys(rig.scene, ["HARNESS_TEST_KEEP", "USR_NATIVE_PARENT"])?
  scene = with_env(scene, xsh_test.single("USR_NATIVE_PARENT", "opencode"))
  for name in ["codex", "claude", "pi", "fx", "muse", "dsh"] {
    xsh_test.same(name, invoke(rig, scene, name, [])?.env.get("USR_NATIVE_PARENT")?, "opencode")?
  }
  Ok()
}

proc arguments_and_stdio_survive_symlinked_launch(rig: Rig) -> Result[Unit, Error] {
  let args = ["two words", "", "line\nbreak", "'quoted'", "$(not executed)", "*", "--", "--remote"]
  for name in names {
    let record = invoke(rig, rig.scene, name, args, status: 23)?
    let want = if name == "codex" {
      ["--no-daemon"] + args
    } else if name == "copilot" {
      ["--no-auto-update", "--disable-client-telemetry", "--sync-session=off"] + args
    } else {
      args
    }
    same_args(name, record.argv, want)?
  }
  Ok()
}

proc shared_shell_selects_shims_before_managed_binaries(rig: Rig) -> Result[Unit, Error] {
  let config = fp"{source}/dotfiles/base/.config/sh/config.sh"
  let scene = with_env(rig.scene, xsh_test.single("PATH", f"{rig.bin}:/usr/bin:/bin"))
  let result = call(rig, scene, ["/bin/sh", "-c", ". \"$1\"; . \"$1\"; shift; for name; do command -v \"$name\"; done", "sh", config.display()] + names)?
  xsh_test.same_int(result.err, result.code, 0)?
  same_args("selected commands", result.out.lines(), [f"{rig.shims}/{name}" for name in names])
}

proc codex_local_modes_get_one_no_daemon_flag(rig: Rig) -> Result[Unit, Error] {
  for args in [[], ["resume", "session id"], ["fork", "--last"], ["exec", "--json", "prompt with spaces"], ["app-server"], ["--help"], ["login"], ["mcp", "list"]] {
    forwarded(rig, rig.scene, "codex", args, ["--no-daemon"] + args)?
  }
  Ok()
}

proc codex_explicit_no_daemon_is_not_duplicated(rig: Rig) -> Result[Unit, Error] {
  for args in [["--no-daemon"], ["resume", "--no-daemon", "--last"], ["--no-daemon", "--", "--no-daemon"]] {
    forwarded(rig, rig.scene, "codex", args, args)?
  }
  Ok()
}

proc codex_explicit_remote_is_preserved(rig: Rig) -> Result[Unit, Error] {
  for args in [["--remote", "ssh://example", "prompt"], ["resume", "--remote=ssh://example", "--last"],
               ["--remote", "ssh://example", "--", "--no-daemon"], ["--no-daemon", "--remote=ssh://example"]] {
    forwarded(rig, rig.scene, "codex", args, args)?
  }
  Ok()
}

proc codex_option_boundary_and_similar_text_are_not_options(rig: Rig) -> Result[Unit, Error] {
  for args in [["--", "--no-daemon"], ["--", "--remote", "ssh://example"], ["--", "--remote=ssh://example"],
               ["explain --remote and --no-daemon"], ["--remote-like"]] {
    forwarded(rig, rig.scene, "codex", args, ["--no-daemon"] + args)?
  }
  Ok()
}

proc claude_environment_only_leaves_all_arguments_intact(rig: Rig) -> Result[Unit, Error] {
  let scene = with_keys(rig.scene, policy_env + ["HARNESS_TEST_KEEP"])?
  for args in [[], ["--chrome"], ["auth", "login"], ["update"], ["mcp", "list"], ["-p", "--output-format", "stream-json", "prompt"]] {
    let record = invoke(rig, scene, "claude", args)?
    same_args(json.encode(args)?, record.argv, args)?
    xsh_test.same("CLAUDE_CODE_ENABLE_CFC", record.env.get("CLAUDE_CODE_ENABLE_CFC")?, "0")?
    for key in policy_env[1..policy_env.len()] {
      xsh_test.same(key, record.env.get(key)?, "inherited")?
    }
  }
  Ok()
}

proc devin_free_forces_the_native_model_and_clears_inherited_fallbacks(rig: Rig) -> Result[Unit, Error] {
  var scene = with_env(rig.scene, {DEVIN_MODEL: "opus", DEVIN_REFUSAL_FALLBACK: "opus,fusion"})
  scene = with_keys(scene, policy_env + ["HARNESS_TEST_KEEP", "DEVIN_MODEL", "DEVIN_REFUSAL_FALLBACK"])?
  for args in [[], ["--model", "swe-2-1-max"], ["--model=swe-2-1-max"], ["acp", "--model", "swe-2-1-max"], ["--continue"],
               ["--resume", "session-id"], ["--print", "repair this"]] {
    let record = invoke(rig, scene, "devin", args)?
    same_args(json.encode(args)?, record.argv, args)?
    xsh_test.same("DEVIN_MODEL", record.env.get("DEVIN_MODEL")?, "swe-2-1-max")?
    xsh_test.expect("DEVIN_REFUSAL_FALLBACK" not in record.env, f"{json.encode(args)?}: the inherited fallback reached Devin")?
  }
  Ok()
}

proc devin_marks_both_modes_even_when_another_agent_set_ai_agent(rig: Rig) -> Result[Unit, Error] {
  var scene = with_env(rig.scene, xsh_test.single("AI_AGENT", "codex_1.0_agent"))
  scene = with_keys(scene, ["HARNESS_TEST_KEEP", "AI_AGENT", "USR_DEVIN_NATIVE"])?
  var switches = current(rig)?
  for free in [true, false] {
    switches["devin-free"] = free
    save(rig, switches)?
    let record = invoke(rig, scene, "devin", [])?
    xsh_test.same(f"free {free} AI_AGENT", record.env.get("AI_AGENT")?, "codex_1.0_agent")?
    xsh_test.same(f"free {free} USR_DEVIN_NATIVE", record.env.get("USR_DEVIN_NATIVE")?, "1")?
  }
  Ok()
}

proc current(rig: Rig) -> Result[Map[Bool], Error] {
  json.decode(rig.config.read_text()?)?.require(Map[Bool])
}

proc devin_free_rejects_paid_and_unpinned_launches_before_the_client(rig: Rig) -> Result[Unit, Error] {
  for args in [["--model", "opus"], ["--model=fusion"], ["--model", "opus", "--model", "swe-2-1-max"], ["--model", "swe-2-1-max", "--model=opus"],
               ["acp", "--model", "opus"], ["--cloud"], ["cloud"], ["--model=swe-2-1-max", "cloud"], ["acp", "--cloud"],
               ["--config", "alternate.json"], ["--config=alternate.json"], ["acp", "--refusal-fallback", "opus"],
               ["acp", "--refusal-fallback=swe-2-1-max,opus"]] {
    let result = refused(rig, rig.scene, "devin", args)?
    xsh_test.same(json.encode(args)?, result.out, "")?
    xsh_test.has(json.encode(args)?, result.err, "Devin free mode")?
    xsh_test.has(json.encode(args)?, result.err, "toggle-devin-free")?
  }
  Ok()
}

proc devin_launch_parser_preserves_prompt_values_and_option_boundaries(rig: Rig) -> Result[Unit, Error] {
  for args in [["--", "--model", "opus", "--cloud"], ["--print", "explain --model opus and --cloud"], ["--print=--cloud"], ["--print", "cloud"],
               ["--prompt-file", "cloud"], ["--prompt-file", "--cloud"], ["--resume", "cloud"], ["--export", "cloud"],
               ["--permission-mode", "--model", "opus"], ["acp", "--refusal-fallback", "swe-2-1-max"],
               ["acp", "--refusal-fallback=swe-2-1-max,swe-2-1-max"]] {
    forwarded(rig, rig.scene, "devin", args, args)?
  }
  Ok()
}

proc devin_free_preserves_help_and_maintenance(rig: Rig) -> Result[Unit, Error] {
  for args in [["--help"], ["--model=opus", "--help"], ["--help", "--model=opus", "task"], ["--version"], ["auth", "status"],
               ["models", "list", "--format", "json"], ["--config", "alternate.json", "models", "list"], ["mcp", "list"], ["doctor"],
               ["update"], ["help", "acp"]] {
    forwarded(rig, rig.scene, "devin", args, args)?
  }
  var switches = current(rig)?
  switches["devin"] = false
  save(rig, switches)?
  for args in [["--help"], ["auth", "status"], ["models", "list"]] {
    let result = refused(rig, rig.scene, "devin", args)?
    xsh_test.same(json.encode(args)?, result.out, "")?
    xsh_test.has(json.encode(args)?, result.err, "devin is disabled")?
  }
  Ok()
}

proc devin_fusion_defaults_to_native_family_and_preserves_explicit_choices(rig: Rig) -> Result[Unit, Error] {
  var switches = current(rig)?
  switches["devin-free"] = false
  save(rig, switches)?
  var scene = with_env(rig.scene, {DEVIN_MODEL: "swe-2-1-max", DEVIN_REFUSAL_FALLBACK: "opus"})
  scene = with_keys(scene, policy_env + ["HARNESS_TEST_KEEP", "DEVIN_MODEL", "DEVIN_REFUSAL_FALLBACK"])?
  for args in [[], ["--model", "opus"], ["--model=opus"], ["--config", "alternate.json"], ["acp", "--refusal-fallback", "opus"], ["--cloud"]] {
    let record = invoke(rig, scene, "devin", args)?
    same_args(json.encode(args)?, record.argv, args)?
    xsh_test.same("DEVIN_MODEL", record.env.get("DEVIN_MODEL")?, "fusion")?
    xsh_test.same("DEVIN_REFUSAL_FALLBACK", record.env.get("DEVIN_REFUSAL_FALLBACK")?, "opus")?
  }
  Ok()
}

proc devin_launch_helper_prints_only_the_selected_model(rig: Rig) -> Result[Unit, Error] {
  var switches = current(rig)?
  for choice in [Alias(name: "true", canonical: "swe-2-1-max"), Alias(name: "false", canonical: "fusion")] {
    switches["devin-free"] = choice.name == "true"
    save(rig, switches)?
    for args in [[], ["--", "--model", "opus"], ["--help"]] {
      let result = helper_run(rig, rig.scene, ["devin", "--launch"] + args)?
      xsh_test.same_int(f"{choice.name} {json.encode(args)?} {result.err}", result.code, 0)?
      xsh_test.same("stdout", result.out, choice.canonical + "\n")?
      xsh_test.same("stderr", result.err, "")?
    }
  }
  xsh_test.expect(!rig.capture.exists()?, "launch checks must never start a client")
}

proc missing_upstream_fails_without_path_fallback(rig: Rig) -> Result[Unit, Error] {
  for name in names {
    fp"{rig.bin}/{name}".remove()?
    let result = call(rig, rig.scene, [f"{rig.shims}/{name}", "--help"])?
    xsh_test.same_int(f"{name} {result.err}", result.code, 127)?
    xsh_test.same(name, result.out, "")?
    xsh_test.has(name, result.err, f"{rig.bin}/{name}")?
  }
  Ok()
}

proc missing_upstream_fails_under_bash_as_well_as_dash(rig: Rig) -> Result[Unit, Error] {
  if !p"/bin/bash".exists()? {
    print "SKIP system bash is unavailable on this host"
    return Ok()
  }
  for name in names {
    fp"{rig.bin}/{name}".remove()?
    let result = call(rig, rig.scene, ["/bin/bash", f"{rig.shims}/{name}", "--help"])?
    xsh_test.same_int(f"{name} {result.err}", result.code, 127)?
    xsh_test.same(name, result.out, "")?
    xsh_test.has(name, result.err, f"{rig.bin}/{name}")?
  }
  Ok()
}

proc each_disabled_harness_stops_before_the_client_and_can_be_restored(rig: Rig) -> Result[Unit, Error] {
  let aliases: Map[Str] = {agy: "antigravity", dsh: "deepseek"}
  var switches = current(rig)?
  for name in names {
    let key = if name in aliases { aliases.get(name)? } else { name }
    switches[key] = false
    save(rig, switches)?
    let result = refused(rig, rig.scene, name, ["prompt"])?
    xsh_test.has(name, result.err, "is disabled")?
    switches[key] = true
    save(rig, switches)?
    let _ = invoke(rig, rig.scene, name, ["prompt"])?
  }
  Ok()
}

proc missing_or_malformed_switchboard_fails_closed(rig: Rig) -> Result[Unit, Error] {
  let loose = switches_text(current(rig)?).replace("\"pi\": true", with: "\"pi\": \"true\"")
  for data in ["<missing>", "{", "{\"agy\": true}", loose] {
    if data == "<missing>" {
      if rig.config.exists()? { rig.config.remove()? }
    } else {
      rig.config.write(data)?
    }
    let _ = refused(rig, rig.scene, "agy", ["prompt"], status: 2)?
  }
  Ok()
}

proc disabled_native_opencode_preserves_only_enabled_pi_go_auth_exports(rig: Rig) -> Result[Unit, Error] {
  var switches = current(rig)?
  switches["opencode"] = false
  save(rig, switches)?
  for args in [["auth", "export"], ["auth", "export", "opencode"]] {
    forwarded(rig, rig.scene, "opencode", args, args)?
  }
  for args in [["auth", "export", "other"], ["auth", "export", "opencode", "--extra"], ["auth", "login"], ["auth", "export", ""], ["prompt"]] {
    let _ = refused(rig, rig.scene, "opencode", args)?
  }
  for provider in ["pi", "opencode-go"] {
    switches[provider] = false
    save(rig, switches)?
    for args in [["auth", "export"], ["auth", "export", "opencode"]] {
      let _ = refused(rig, rig.scene, "opencode", args)?
    }
    switches[provider] = true
  }
  Ok()
}

proc pi_disabled_default_stops_before_native_start_and_accepts_explicit_enabled_provider(rig: Rig) -> Result[Unit, Error] {
  var switches = current(rig)?
  switches["opencode-go"] = false
  save(rig, switches)?
  for args in [[], ["prompt"], ["--model", "fixture"], ["--", "--provider", "devin", "--model", "fixture"],
               ["--system-prompt", "--provider", "devin", "--model", "fixture"]] {
    let result = refused(rig, rig.scene, "pi", args)?
    xsh_test.has(json.encode(args)?, result.err, "default provider 'opencode-go' is disabled")?
    xsh_test.has(json.encode(args)?, result.err, "--provider with --model")?
  }
  for args in [["--provider", "openrouter", "--model", "fixture", "prompt"], ["--model", "openrouter/fixture:high", "prompt"],
               ["--help"], ["--version"], ["--list-models"],
               ["auth", "login"]] {
    forwarded(rig, rig.scene, "pi", args, args)?
  }
  Ok()
}

proc pi_disabled_explicit_provider_and_extension_bypass_are_refused(rig: Rig) -> Result[Unit, Error] {
  var switches = current(rig)?
  switches["devin"] = false
  save(rig, switches)?
  for args in [["--provider", "devin", "--model", "fixture"], ["--model", "devin/fixture:high"],
               ["--provider", "opencode-go", "--provider", "DEVIN", "--model", "fixture"], ["--provider", "opencode-go", "--model", "devin/fixture"],
               ["--no-extensions"], ["-ne", "--model", "opencode-go/fixture"]] {
    let _ = refused(rig, rig.scene, "pi", args)?
  }
  forwarded(rig, rig.scene, "pi", ["prompt"], ["prompt"])
}

proc pi_reads_current_settings_without_an_environment_enable_override(rig: Rig) -> Result[Unit, Error] {
  var switches = current(rig)?
  switches["devin"] = false
  save(rig, switches)?
  rig.pi_settings.write("{\"defaultProvider\": \"devin\", \"defaultModel\": \"fixture\"}")?
  let _ = refused(rig, with_env(rig.scene, xsh_test.single("USR_ENABLE_DEVIN", "1")), "pi", ["prompt"])?
  switches["devin"] = true
  save(rig, switches)?
  let _ = refused(rig, rig.scene, "pi", ["prompt"])?
  Ok()
}

proc switch_helper_bare_and_harness_help_share_full_config_independent_help(rig: Rig) -> Result[Unit, Error] {
  rig.config.remove()?
  var outputs: List[Str] = []
  for args in [[], ["-h"], ["--help"], ["agy", "-h"], ["pi", "--help"], ["--auth-export", "-h"]] {
    let result = helper_run(rig, rig.scene, args)?
    xsh_test.same_int(f"{json.encode(args)?} {result.err}", result.code, 0)?
    xsh_test.same(json.encode(args)?, result.err, "")?
    outputs = outputs + [result.out]
  }
  for output in outputs {
    xsh_test.expect(output == outputs[0], "the help texts differ")?
  }
  for detail in ["--auth-export", "--launch", "--version", "agy = antigravity", "dsh = deepseek", "Exit status:", "Examples:",
                 "HOME", "PI_CODING_AGENT_DIR", "harnesses.json", ".pi/settings.json"] {
    xsh_test.has("help", outputs[0], detail)?
  }
  let result = helper_run(rig, rig.scene, ["--version"])?
  xsh_test.same_int(result.err, result.code, 0)?
  xsh_test.same("version", result.out, "harness-enabled 1.0\n")?
  xsh_test.same("version stderr", result.err, "")
}

proc switch_helper_parser_rejects_usage_errors_and_preserves_launch_help(rig: Rig) -> Result[Unit, Error] {
  for args in [["missing"], ["--auth-export"], ["agy", "--launch"], ["pi", "--auth-export"], ["opencode", "--auth-export", "extra"],
               ["pi", "--la"], ["pi", "--bad", "--launch", "--"], ["-é"], ["pi", "-é"]] {
    let result = helper_run(rig, rig.scene, args)?
    xsh_test.same_int(json.encode(args)?, result.code, 2)?
    xsh_test.has(json.encode(args)?, result.err, "usage: harness-enabled")?
  }
  var switches = current(rig)?
  switches["pi"] = false
  save(rig, switches)?
  for flag in ["--help", "-h", "--version"] {
    let result = helper_run(rig, rig.scene, ["pi", "--launch", flag])?
    xsh_test.same_int(flag, result.code, 1)?
    xsh_test.same(flag, result.out, "")?
    xsh_test.has(flag, result.err, "pi is disabled")?
  }
  Ok()
}

proc switch_helper_aliases_keep_guard_and_configuration_exit_statuses(rig: Rig) -> Result[Unit, Error] {
  var switches = current(rig)?
  for entry in [Alias(name: "agy", canonical: "antigravity"), Alias(name: "dsh", canonical: "deepseek")] {
    switches[entry.canonical] = false
    save(rig, switches)?
    for name in [entry.name, entry.canonical] {
      let result = helper_run(rig, rig.scene, [name])?
      xsh_test.same_int(name, result.code, 1)?
      xsh_test.has(name, result.err, f"enable '{entry.canonical}'")?
    }
  }
  for data in ["<missing>", "not JSON"] {
    if data == "<missing>" {
      rig.config.remove()?
    } else {
      rig.config.write(data)?
    }
    let result = helper_run(rig, rig.scene, ["pi", "--launch", "--help"])?
    xsh_test.same_int(data, result.code, 2)?
    xsh_test.same(data, result.out, "")?
  }
  xsh_test.expect(!rig.capture.exists()?, "helper checks must never launch a client")
}

let fake_launcher = r"""#!/bin/sh
printf '%s\n' "$@" >>"$HARNESS_TEST_LAUNCHES"
if [ -n "${HARNESS_TEST_REFUSE:-}" ]; then
  echo "launcher: fixture budget is full" >&2
  exit 75
fi
while [ "$1" != -- ]; do shift; done
shift
exec "$@"
"""

proc admission_scene(rig: Rig) -> Result[Map[Str], Error] {
  let tree = fp"{rig.home}/experimental"
  fp"{tree}/agent".mkdir(parents: true)?
  let launcher = fp"{rig.home}/launcher"
  xsh_test.write_exec(launcher, fake_launcher)?
  Ok(with_env(rig.scene, {USR_ADMISSION_TREE: tree.display(), USR_ADMISSION_LAUNCHER: launcher.display(),
                          HARNESS_TEST_LAUNCHES: f"{rig.home}/launches"}))
}

proc agent_sessions_start_in_their_own_budgeted_leaf(rig: Rig) -> Result[Unit, Error] {
  let scene = admission_scene(rig)?
  let launches = fp"{rig.home}/launches"
  for name in ["claude", "codex", "pi"] {
    if launches.exists()? { launches.remove()? }
    let args = ["two words", "--", "$(not executed)"]
    let launched = xsh_test.exec_launched(env_argv(scene) + [f"{rig.shims}/{name}"] + args, rig.home, input: "input unchanged\n", limit: 5s)?
    xsh_test.same_int(f"{name} {launched.run.err}", launched.run.code, 0)?
    let record = json.decode(rig.capture.read_text()?)?.require(Capture)?
    xsh_test.same_int(f"{name}: admission must keep the client's process ID", record.pid, launched.pid)?
    same_args(name, record.argv, if name == "codex" { ["--no-daemon"] + args } else { args })?
    xsh_test.same(f"{name} stdin", record.stdin, "input unchanged\n")?
    xsh_test.same(f"{name} HARNESS_TEST_KEEP", record.env.get("HARNESS_TEST_KEEP")?, "ordinary inherited value")?
    let budget = launches.read_text()?.lines()
    same_args(f"{name} budget", budget[0..7], ["--cgroup", f"{scene.get("USR_ADMISSION_TREE")?}/agent/{name}-{launched.pid}",
                                               "--memory-max", "6G", "--pids-max", "8192", "--"])?
  }
  Ok()
}

proc a_full_budget_refuses_the_session_and_the_opt_out_runs_it_unbudgeted(rig: Rig) -> Result[Unit, Error] {
  let scene = admission_scene(rig)?
  let busy = refused(rig, with_env(scene, xsh_test.single("HARNESS_TEST_REFUSE", "1")), "claude", ["prompt"], status: 75)?
  xsh_test.has("busy", busy.err, "fixture budget is full")?
  let direct = call(rig, with_env(scene, xsh_test.single("USR_ADMISSION", "off")), [f"{rig.shims}/claude", "prompt"])?
  xsh_test.same_int(direct.err, direct.code, 0)?
  xsh_test.has("opt-out warning", direct.err, "USR_ADMISSION=off")?
  xsh_test.expect(rig.capture.exists()?, "the opt-out did not launch the client")?
  var calls = 0
  for line in fp"{rig.home}/launches".read_text()?.lines() {
    if line == "--cgroup" { calls += 1 }
  }
  xsh_test.same_int("launcher calls, counting only the refused one", calls, 1)
}

proc run_case(name: Str) -> Result[Unit, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let rig = build(scratch.host_path()?)?
  match name {
    "native-parent-markers-are-sticky-and-do-not-block-scoped-workers" => native_parent_markers_are_sticky_and_do_not_block_scoped_workers(rig)
    "other-shims-preserve-inherited-native-parent" => other_shims_preserve_inherited_native_parent(rig)
    "arguments-and-stdio-survive-symlinked-launch" => arguments_and_stdio_survive_symlinked_launch(rig)
    "shared-shell-selects-shims-before-managed-binaries" => shared_shell_selects_shims_before_managed_binaries(rig)
    "codex-local-modes-get-one-no-daemon-flag" => codex_local_modes_get_one_no_daemon_flag(rig)
    "codex-explicit-no-daemon-is-not-duplicated" => codex_explicit_no_daemon_is_not_duplicated(rig)
    "codex-explicit-remote-is-preserved" => codex_explicit_remote_is_preserved(rig)
    "codex-option-boundary-and-similar-text-are-not-options" => codex_option_boundary_and_similar_text_are_not_options(rig)
    "claude-environment-only-leaves-all-arguments-intact" => claude_environment_only_leaves_all_arguments_intact(rig)
    "devin-free-forces-the-native-model-and-clears-inherited-fallbacks" => devin_free_forces_the_native_model_and_clears_inherited_fallbacks(rig)
    "devin-marks-both-modes-even-when-another-agent-set-ai-agent" => devin_marks_both_modes_even_when_another_agent_set_ai_agent(rig)
    "devin-free-rejects-paid-and-unpinned-launches-before-the-client" => devin_free_rejects_paid_and_unpinned_launches_before_the_client(rig)
    "devin-launch-parser-preserves-prompt-values-and-option-boundaries" => devin_launch_parser_preserves_prompt_values_and_option_boundaries(rig)
    "devin-free-preserves-help-and-maintenance" => devin_free_preserves_help_and_maintenance(rig)
    "devin-fusion-defaults-to-native-family-and-preserves-explicit-choices" => devin_fusion_defaults_to_native_family_and_preserves_explicit_choices(rig)
    "devin-launch-helper-prints-only-the-selected-model" => devin_launch_helper_prints_only_the_selected_model(rig)
    "missing-upstream-fails-without-path-fallback" => missing_upstream_fails_without_path_fallback(rig)
    "missing-upstream-fails-under-bash-as-well-as-dash" => missing_upstream_fails_under_bash_as_well_as_dash(rig)
    "each-disabled-harness-stops-before-the-client-and-can-be-restored" => each_disabled_harness_stops_before_the_client_and_can_be_restored(rig)
    "missing-or-malformed-switchboard-fails-closed" => missing_or_malformed_switchboard_fails_closed(rig)
    "disabled-native-opencode-preserves-only-enabled-pi-go-auth-exports" => disabled_native_opencode_preserves_only_enabled_pi_go_auth_exports(rig)
    "pi-disabled-default-stops-before-native-start-and-accepts-explicit-enabled-provider" => pi_disabled_default_stops_before_native_start_and_accepts_explicit_enabled_provider(rig)
    "pi-disabled-explicit-provider-and-extension-bypass-are-refused" => pi_disabled_explicit_provider_and_extension_bypass_are_refused(rig)
    "pi-reads-current-settings-without-an-environment-enable-override" => pi_reads_current_settings_without_an_environment_enable_override(rig)
    "switch-helper-bare-and-harness-help-share-full-config-independent-help" => switch_helper_bare_and_harness_help_share_full_config_independent_help(rig)
    "switch-helper-parser-rejects-usage-errors-and-preserves-launch-help" => switch_helper_parser_rejects_usage_errors_and_preserves_launch_help(rig)
    "switch-helper-aliases-keep-guard-and-configuration-exit-statuses" => switch_helper_aliases_keep_guard_and_configuration_exit_statuses(rig)
    "agent-sessions-start-in-their-own-budgeted-leaf" => agent_sessions_start_in_their_own_budgeted_leaf(rig)
    "a-full-budget-refuses-the-session-and-the-opt-out-runs-it-unbudgeted" => a_full_budget_refuses_the_session_and_the_opt_out_runs_it_unbudgeted(rig)
    else => Err(xsh_test.TestError.Failed(f"unknown case: {name}"))
  }
}

let cases = if args.len() > 0 { args } else {[
  "native-parent-markers-are-sticky-and-do-not-block-scoped-workers", "other-shims-preserve-inherited-native-parent",
  "arguments-and-stdio-survive-symlinked-launch", "shared-shell-selects-shims-before-managed-binaries",
  "codex-local-modes-get-one-no-daemon-flag", "codex-explicit-no-daemon-is-not-duplicated", "codex-explicit-remote-is-preserved",
  "codex-option-boundary-and-similar-text-are-not-options", "claude-environment-only-leaves-all-arguments-intact",
  "devin-free-forces-the-native-model-and-clears-inherited-fallbacks",
  "devin-marks-both-modes-even-when-another-agent-set-ai-agent", "devin-free-rejects-paid-and-unpinned-launches-before-the-client",
  "devin-launch-parser-preserves-prompt-values-and-option-boundaries", "devin-free-preserves-help-and-maintenance",
  "devin-fusion-defaults-to-native-family-and-preserves-explicit-choices", "devin-launch-helper-prints-only-the-selected-model",
  "missing-upstream-fails-without-path-fallback", "missing-upstream-fails-under-bash-as-well-as-dash",
  "each-disabled-harness-stops-before-the-client-and-can-be-restored", "missing-or-malformed-switchboard-fails-closed",
  "disabled-native-opencode-preserves-only-enabled-pi-go-auth-exports",
  "pi-disabled-default-stops-before-native-start-and-accepts-explicit-enabled-provider",
  "pi-disabled-explicit-provider-and-extension-bypass-are-refused", "pi-reads-current-settings-without-an-environment-enable-override",
  "switch-helper-bare-and-harness-help-share-full-config-independent-help",
  "switch-helper-parser-rejects-usage-errors-and-preserves-launch-help",
  "switch-helper-aliases-keep-guard-and-configuration-exit-statuses",
  "agent-sessions-start-in-their-own-budgeted-leaf", "a-full-budget-refuses-the-session-and-the-opt-out-runs-it-unbudgeted",
]}
var failures = 0
for name in cases {
  if !xsh_test.report(name, run_case(name)) { failures += 1 }
}
exit 1 when failures > 0
print f"{cases.len()} cases passed"
