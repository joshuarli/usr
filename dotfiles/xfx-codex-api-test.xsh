use xfx_launcher
use xsh_test

let source = p".".resolve()?
let launcher = fp"{env.get_or("XFX_CODEX_API_SOURCE_ROOT", f"{source}")?}/dotfiles/base/.local/bin/xfx-codex-api"

proc manifest(rig: xfx_launcher.Rig) -> Result[Map[Any], Error] {
  let capture = xfx_launcher.captured(rig)?
  let path = (capture.get("key_path") ?? "").require(Str)?
  xsh_test.expect(!fp"{path}".exists()?, "the private key file was kept")?
  let _ = path
  Ok(capture)
}

proc direct_key_isolation(rig: xfx_launcher.Rig) -> Result[Unit, Error] {
  let result = xfx_launcher.invoke(rig, launcher, ["--", "@literal", "prompt", "--model", "is just text"], {OSC7577_TOKEN: "fixture-osc7577-token-0123456789"})?
  xsh_test.same_int(result.err, result.code, 0)?
  let capture = manifest(rig)?
  xsh_test.same("prompt", (capture.get("argv") ?? []).require(List[Str])?[-1], "@literal prompt --model is just text")?
  xsh_test.lacks("output", result.out + result.err, xfx_launcher.secret())?
  xsh_test.lacks("argv", json.encode(capture["argv"])?, xfx_launcher.secret())?
  xsh_test.lacks("env", json.encode(capture["env"])?, xfx_launcher.secret())?
  let child_env = capture["env"].require(Map[Any])?
  for name in ["OPENAI_API_KEY", "CODEX_API_KEY", "PI_CODING_AGENT_DIR", "FX_MODEL", "FX_PROVIDER", "XFX_BROKER_KEY", "NODE_OPTIONS", "NODE_PATH"] {
    xsh_test.expect(name not in child_env, f"{name} reached the job")?
  }
  xsh_test.expect((child_env.keys() |> sort-by .) == ["FX_HOME", "XFX_STATE_HOME"], f"unexpected child environment names: {json.encode(child_env)?}")?
  xsh_test.expect(child_env["FX_HOME"].require(Str)? == capture["key_path"].require(Str)?.replace("/.openai-api-key", with: ""), "FX_HOME is not the private job home")?
  xsh_test.same_int("key mode", capture["key_mode"].require(Int)?, 0o600)?
  xsh_test.same_int("settings mode", capture["settings_mode"].require(Int)?, 0o600)?
  xsh_test.same_int("home mode", capture["home_mode"].require(Int)?, 0o700)?
  xsh_test.expect(capture["key_in_home"] == true, "the key file is outside the private home")?
  xsh_test.same("key content", capture["key_text"].require(Str)?, xfx_launcher.secret())?
  xsh_test.same("provider", capture["settings_provider"].require(Str)?, "openai")?
  xsh_test.same("protocol", capture["settings_protocol"].require(Str)?, "openai-responses")?
  xsh_test.same("base url", capture["settings_base_url"].require(Str)?, "https://api.openai.com/v1")?
  xsh_test.same("default model", capture["settings_default_model"].require(Str)?, "gpt-6.2-sol")?
  xsh_test.same("effort", capture["settings_effort"].require(Str)?, "medium")?
  xsh_test.expect(capture["settings_interactive"] == false, "the batch profile must not be interactive")?
  let models = [name for name in capture["settings_models"].require(List[Str])?] |> sort-by .
  xsh_test.same("models", models.join(" "), "gpt-6-luna gpt-6.2-sol")?
  let permission = capture["settings_permission"].require(Map[Any])?
  xsh_test.same("edit permission", permission["edit"].require(Str)?, "allow")?
  xsh_test.same("shell permission", permission["shell"].require(Str)?, "allow")?
  xsh_test.same("subagent permission", permission["subagent"].require(Str)?, "allow")?
  xsh_test.same("subagent model", capture["settings_subagent"].require(Map[Any])?["model"].require(Str)?, "gpt-6.2-sol")?
  xsh_test.same("subagent effort", capture["settings_subagent"].require(Map[Any])?["effort"].require(Str)?, "medium")?
  xsh_test.same("subagent route", capture["settings_subagent"].require(Map[Any])?["routes"].require(List[Any])?[0].require(Map[Any])?["provider"].require(Str)?, "openai")?
  xsh_test.same("argv", (capture["argv"].require(List[Str])?).join(" "),
    "ask --json --no-save --model gpt-6.2-sol --effort medium --timeout 300 --config max_agent_steps=200 -- @literal prompt --model is just text")?
  xsh_test.has("report", result.out, "completed |")?
  xsh_test.has("tokens", result.out, "reported tokens: input=100 output=7 cacheRead=80 cacheWrite=0")?
  xsh_test.has("billing", result.out, "XFX direct API usage; actual charges: see API billing")?
  let logs = xfx_launcher.logs(rig)?
  xsh_test.same_int("logs", logs.len(), 1)?
  xsh_test.same_int("log mode", xfx_launcher.permissions(logs[0])?, 0o600)?
  xsh_test.same_int("log directory mode", xfx_launcher.permissions(logs[0].parent())?, 0o700)?
  xsh_test.lacks("log", logs[0].read_text()?, xfx_launcher.secret())?
  xsh_test.expect(!(fp"{rig.home}/wrong-fx".exists() ?? false) and !(fp"{rig.home}/wrong-state".exists() ?? false), "an inherited FX path was used")?
  xsh_test.same("git status", xsh_test.exec(["git", "status", "--porcelain"], rig.repo)?.out, "")
}

proc selected_model_effort_and_role(rig: xfx_launcher.Rig) -> Result[Unit, Error] {
  let result = xfx_launcher.invoke(rig, launcher, ["--model", "gpt-6-luna", "--effort", "low", "--role", "mechanic", "task"])?
  xsh_test.same_int(result.err, result.code, 0)?
  var capture = manifest(rig)?
  xsh_test.same("mechanic model", capture["settings_default_model"].require(Str)?, "gpt-6-luna")?
  xsh_test.same("mechanic effort", capture["settings_effort"].require(Str)?, "low")?
  xsh_test.same("mechanic subagent model", capture["settings_subagent"].require(Map[Any])?["model"].require(Str)?, "gpt-6-luna")?
  xsh_test.same("mechanic subagent effort", capture["settings_subagent"].require(Map[Any])?["effort"].require(Str)?, "low")?
  xsh_test.expect(capture["argv"].require(List[Str])?[3..7] == ["--model", "gpt-6-luna", "--effort", "low"], "model/effort flags did not reach xfx")?
  let scout = xfx_launcher.invoke(rig, launcher, ["--role", "scout", "read"])?
  xsh_test.same_int(scout.err, scout.code, 0)?
  capture = manifest(rig)?
  xsh_test.same("scout tools", (capture["settings_tools"].require(List[Str])?).join(" "), "read_file")?
  xsh_test.same("scout edit", capture["settings_permission"].require(Map[Any])?["edit"].require(Str)?, "deny")?
  xsh_test.same("scout shell", capture["settings_permission"].require(Map[Any])?["shell"].require(Str)?, "deny")?
  xsh_test.expect(capture["settings_subagent"] == null, "the scout role kept a subagent pin")?
  xsh_test.same("scout default model", capture["settings_default_model"].require(Str)?, "gpt-6-luna")?
  let expert = xfx_launcher.invoke(rig, launcher, ["--role", "expert", "--model", "gpt-6.3-astra", "review"])?
  xsh_test.same_int(expert.err, expert.code, 0)?
  capture = manifest(rig)?
  let models = [name for name in capture["settings_models"].require(List[Str])?] |> sort-by .
  xsh_test.same("expert models", models.join(" "), "gpt-6-luna gpt-6.2-sol gpt-6.3-astra")?
  xsh_test.same("expert model", capture["settings_default_model"].require(Str)?, "gpt-6.3-astra")?
  xsh_test.same("expert subagent model", capture["settings_subagent"].require(Map[Any])?["model"].require(Str)?, "gpt-6.3-astra")?
  let equals = xfx_launcher.invoke(rig, launcher, ["--model=gpt-6.2-sol", "task"])?
  xsh_test.same_int(equals.err, equals.code, 0)?
  Ok()
}

proc refused_selection_before_vault(rig: xfx_launcher.Rig) -> Result[Unit, Error] {
  let cases: List[List[Str]] = [
    ["--model", "gpt-6.3-astra", "task"],
    ["--role", "worker", "--model", "gpt-6.3-astra", "task"],
    ["--role", "expert", "--model", "gpt-6.3-astra", "--effort", "high", "task"],
    ["--role", "expert", "--model", "gpt-6.3-astra", "--effort", "low", "task"],
    ["--model", "gpt-6.2-astra", "task"],
    ["--model", "gpt-6-astra", "task"],
    ["--model", "gpt-6.1-astra", "task"],
    ["--model", "claude-fable-5-2", "task"],
    ["--model", "gemini-4-carbon", "task"],
    ["--model", "gpt-5", "task"],
  ]
  for argv in cases {
    let refused = xfx_launcher.invoke(rig, launcher, argv)?
    xsh_test.same_int(f"{json.encode(argv)?} {refused.err}", refused.code, 1)?
    xsh_test.expect(refused.err.trim() != "", f"{json.encode(argv)?}: no refusal message")?
  }
  xfx_launcher.no_vault("refused selections", rig)?
  xsh_test.expect(!fp"{rig.root}/capture.json".exists()?, "xfx ran for a refused selection")?
  let astra = xfx_launcher.invoke(rig, launcher, ["--role", "worker", "--model", "gpt-6.3-astra", "task"])?
  xsh_test.has("astra message", astra.err, "expert")?
  let banned = xfx_launcher.invoke(rig, launcher, ["--model", "gpt-6.2-astra", "task"])?
  xsh_test.has("banned message", banned.err, "prohibited model family")?
  let unknown = xfx_launcher.invoke(rig, launcher, ["--model", "gpt-5", "task"])?
  xsh_test.has("unknown message", unknown.err, "allowlist")?
  Ok()
}

proc help_options_and_list_models_offline(rig: xfx_launcher.Rig) -> Result[Unit, Error] {
  for option in ["--help", "-h"] {
    let help = xfx_launcher.invoke(rig, launcher, [option])?
    xsh_test.same_int(option, help.code, 0)?
    xsh_test.has(option, help.out, "xfx-codex-api")?
    xsh_test.has(option, help.out, "Maintained by Joshua Li: https://github.com/joshuarli/usr")?
  }
  let listed = xfx_launcher.invoke(rig, launcher, ["--list-models"])?
  xsh_test.same_int("list-models", listed.code, 0)?
  for model in ["openai/gpt-6-luna low, medium, high", "openai/gpt-6.2-sol low, medium, high", "openai/gpt-6.3-astra medium (expert role only)"] {
    xsh_test.has("list-models", listed.out, model)?
  }
  for argv in [["--model"], ["--model", "", "task"], ["--effort", "extreme", "task"], ["--effort", "max", "task"],
               ["--role", "god", "task"], ["--unknown", "task"], ["--model", "a", "--model", "b", "task"], ["--help", "--model", "x"]] {
    let result = xfx_launcher.invoke(rig, launcher, argv)?
    xsh_test.same_int(f"{json.encode(argv)?} {result.err}", result.code, if "--help" in argv { 0 } else { 2 })?
  }
  let empty = xfx_launcher.invoke(rig, launcher, ["  "], {EDITOR: f"{rig.bin}/missing-editor"})?
  xsh_test.expect(empty.code == 2 or empty.code == 1, "a whitespace prompt was accepted")?
  xfx_launcher.no_vault("offline options", rig)
}

proc guard_checks_before_vault(rig: xfx_launcher.Rig) -> Result[Unit, Error] {
  fp"{rig.repo}/untracked".write("keep")?
  let dirty = xfx_launcher.invoke(rig, launcher, ["task"])?
  xsh_test.same_int("dirty tree", dirty.code, 1)?
  xsh_test.has("dirty message", dirty.err, "not clean")?
  fp"{rig.repo}/untracked".remove()?
  let missing = xfx_launcher.invoke(rig, launcher, ["task"], {USR_XFX_EXEC: "/nonexistent/xfx"})?
  xsh_test.same_int("missing xfx", missing.code, 1)?
  let wrong = xfx_launcher.invoke(rig, launcher, ["task"], {FIXTURE_VERSION: "9.9.9"})?
  xsh_test.same_int("wrong xfx version", wrong.code, 1)?
  xsh_test.has("pinned message", wrong.err, "pinned XFX")?
  let remote = xfx_launcher.invoke(rig, launcher, ["task"], {USR_XFX_DIRECT_BASE_URL: "https://evil.example/v1"})?
  xsh_test.same_int("remote base url", remote.code, 1)?
  xsh_test.has("base url message", remote.err, "loopback")?
  xfx_launcher.no_vault("guard checks", rig)?
  let loopback = xfx_launcher.invoke(rig, launcher, ["task"], {USR_XFX_DIRECT_BASE_URL: "http://127.0.0.1:4101/v1"})?
  xsh_test.same_int(loopback.err, loopback.code, 0)?
  let capture = manifest(rig)?
  xsh_test.same("loopback base url", capture["settings_base_url"].require(Str)?, "http://127.0.0.1:4101/v1")?
  Ok()
}

proc vault_failure_and_invalid_keys(rig: xfx_launcher.Rig) -> Result[Unit, Error] {
  let failed = xfx_launcher.invoke(rig, launcher, ["task"], {FIXTURE_VAULT_EXIT: "7"})?
  xsh_test.same_int("vault failure", failed.code, 1)?
  xsh_test.has("vault message", failed.err, "exit 7")?
  let long = "sk-" + ["a" for _ in range(4096)].join("")
  for key in ["", "sk-", "oauth-token", "sk-invalid key", "sk-invalid\nkey", long] {
    let result = xfx_launcher.invoke(rig, launcher, ["task"], {FIXTURE_KEY: key})?
    xsh_test.same_int(f"key {json.encode(key)?} {result.err}", result.code, 1)?
  }
  xsh_test.expect(!fp"{rig.root}/capture.json".exists()?, "xfx ran with a rejected key")?
  Ok()
}

proc redaction_and_failure_modes(rig: xfx_launcher.Rig) -> Result[Unit, Error] {
  let secret = xfx_launcher.invoke(rig, launcher, ["task"], {FIXTURE_MODE: "secret"})?
  xsh_test.same_int(secret.err, secret.code, 0)?
  for text in [secret.out, secret.err, xfx_launcher.logs(rig)?[0].read_text()?] {
    xsh_test.lacks("secret", text, xfx_launcher.secret())?
  }
  xsh_test.has("redacted log", xfx_launcher.logs(rig)?[0].read_text()?, "[REDACTED]")?
  let failed = xfx_launcher.invoke(rig, launcher, ["task"], {FIXTURE_MODE: "error"})?
  xsh_test.same_int("receipt error", failed.code, 1)?
  xsh_test.has("failed report", failed.out, "failed |")?
  xsh_test.lacks("failed secret", failed.out + failed.err, xfx_launcher.secret())?
  xsh_test.has("failed redacted", failed.err, "[REDACTED]")?
  let nonzero = xfx_launcher.invoke(rig, launcher, ["task"], {FIXTURE_MODE: "nonzero"})?
  xsh_test.same_int("nonzero", nonzero.code, 7)?
  let empty = xfx_launcher.invoke(rig, launcher, ["task"], {FIXTURE_MODE: "empty"})?
  xsh_test.same_int("empty", empty.code, 1)?
  xsh_test.has("empty failed", empty.out, "failed |")?
  let logs = xfx_launcher.logs(rig)?
  for log in logs { xsh_test.lacks("log secret", log.read_text()?, xfx_launcher.secret())? }
  Ok()
}

proc interrupt_cleans_private_files(rig: xfx_launcher.Rig) -> Result[Unit, Error] {
  let marker = fp"{rig.root}/started"
  let command = process.command_argv("/bin/sh", ["/bin/sh", launcher.display(), "task"], cwd: rig.repo,
                                     env: {key: bytes.from_text(value) for {key, value} in xfx_launcher.environment(rig, {FIXTURE_MODE: "block", FIXTURE_STARTED: marker.display()})},
                                     stdin: p"/dev/null", stdout: fp"{rig.root}/job.out", stderr: fp"{rig.root}/job.err")
  let child = spawn command?
  defer { child.cancel("KILL")? }
  var ready = false
  for _ in range(400) {
    if marker.exists()? { ready = true; break }
    time.sleep(25ms)?
  }
  xsh_test.expect(ready, "the job did not start")?
  xsh_test.send_signal(child.pid, "INT")?
  let ended = xsh_test.reaped([child], 10s)?
  xsh_test.killed_by("launcher", ended, 2)?
  xsh_test.has("stderr", fp"{rig.root}/job.err".read_text()?, "interrupted")?
  let capture = xfx_launcher.captured(rig)?
  xsh_test.expect(!fp"{capture.get("key_path")?.require(Str) ?? ""}".exists()?, "the private key file was kept after a signal")?
  Ok()
}

proc run_case(name: Str) -> Result[Unit, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let rig = xfx_launcher.build(scratch.host_path()?)?
  match name {
    "direct-key-isolation-prompt-and-private-cleanup" => direct_key_isolation(rig)
    "selected-model-effort-and-role-reach-the-job" => selected_model_effort_and_role(rig)
    "refused-selection-says-why-before-vault" => refused_selection_before_vault(rig)
    "help-options-and-list-models-are-offline" => help_options_and_list_models_offline(rig)
    "guard-checks-stop-before-vault" => guard_checks_before_vault(rig)
    "vault-failure-and-invalid-keys" => vault_failure_and_invalid_keys(rig)
    "redaction-and-failure-modes" => redaction_and_failure_modes(rig)
    "interrupt-cleans-private-files" => interrupt_cleans_private_files(rig)
    else => Err(xsh_test.TestError.Failed(f"unknown case: {name}"))
  }
}

let cases = if args.len() > 0 { args } else {[
  "direct-key-isolation-prompt-and-private-cleanup", "selected-model-effort-and-role-reach-the-job",
  "refused-selection-says-why-before-vault", "help-options-and-list-models-are-offline", "guard-checks-stop-before-vault",
  "vault-failure-and-invalid-keys", "redaction-and-failure-modes", "interrupt-cleans-private-files",
]}
var failures = 0
for name in cases {
  if !xsh_test.report(name, run_case(name)) { failures += 1 }
}
exit 1 when failures > 0
print f"{cases.len()} cases passed"
