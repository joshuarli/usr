use xfx_launcher
use xsh_test

type Capture = {
  argv: List[Str], settings_provider: Str, settings_protocol: Str, settings_base_url: Str, settings_models: List[Str],
  settings_default_model: Str, settings_effort: Str, settings_tools: List[Str], settings_permission: Map[Any], settings_subagent: Map[Any]?,
  settings_interactive: Bool, key_path: Str, key_text: Str, key_mode: Int, settings_mode: Int, home_mode: Int, key_in_home: Bool,
  env: Map[Any], command: Str,
}

let source = p".".resolve()?
let launcher = fp"{env.get_or("XFX_CODEX_API_INTERACTIVE_SOURCE_ROOT", f"{source}")?}/dotfiles/base/.local/bin/xfx-codex-api-interactive"


proc captured(rig: xfx_launcher.Rig) -> Result[Capture, Error] {
  json.decode(fp"{rig.root}/capture.json".read_text()?)?.require(Capture)
}

proc state_base(rig: xfx_launcher.Rig) -> Path {
  rig.home / "state/xfx-codex-api"
}

proc no_vault(label: Str, rig: xfx_launcher.Rig) -> Result[Unit, Error] {
  xsh_test.expect(!fp"{rig.root}/vault-call.log".exists()?, f"{label}: the vault was unlocked")
}

proc print_mode_uses_private_profile(rig: xfx_launcher.Rig) -> Result[Unit, Error] {
  let result = xfx_launcher.invoke(rig, launcher, ["--print", "fixture", "prompt"])?
  xsh_test.same_int(result.err, result.code, 0)?
  xsh_test.has("output", result.out, "Fixture completed.")?
  xsh_test.lacks("output", result.out + result.err, xfx_launcher.secret())?
  let capture = captured(rig)?
  xsh_test.same("argv", capture.argv.join(" "), "ask --json --model gpt-6.2-sol --effort medium --timeout 300 --config max_agent_steps=200 -- fixture prompt")?
  xsh_test.same("provider", capture.settings_provider, "openai")?
  xsh_test.same("protocol", capture.settings_protocol, "openai-responses")?
  xsh_test.same("base url", capture.settings_base_url, "https://api.openai.com/v1")?
  xsh_test.expect(capture.settings_interactive, "the interactive profile must be interactive")?
  xsh_test.expect(([name for name in capture.settings_models] |> sort-by .) == ["gpt-6-luna", "gpt-6.2-sol"], "the interactive profile must omit Astra")?
  xsh_test.same_int("key mode", capture.key_mode, 0o600)?
  xsh_test.same_int("settings mode", capture.settings_mode, 0o600)?
  xsh_test.same_int("home mode", capture.home_mode, 0o700)?
  xsh_test.same("key content", capture.key_text, xfx_launcher.secret())?
  xsh_test.expect(!fp"{capture.key_path}".exists()?, "the private key file was kept")?
  xsh_test.expect(!(state_base(rig) / "settings.json").exists()?, "the private settings file was kept")?
  xsh_test.expect(state_base(rig).is_dir() ?? false, "the state directory disappeared")?
  xsh_test.expect("OPENAI_API_KEY" not in capture.env and "CODEX_API_KEY" not in capture.env and "FX_MODEL" not in capture.env, "an inherited credential or FX setting reached the job")?
  let log = fp"{rig.root}/vault-call.log".read_text()?
  xsh_test.same("vault arguments", log.trim(), "get CODEX_API_KEY")?
  Ok()
}

proc tui_pty_resume_and_cleanup(rig: xfx_launcher.Rig) -> Result[Unit, Error] {
  let base = state_base(rig)
  let id = "0123456789abcdef0123456789abcdef"
  (base / "sessions/v2" / id).mkdir(parents: true)?
  let pty = unix.open_pty()?
  defer { unix.close_fd(pty.master)? }
  let command = process.command_argv("/bin/sh", ["/bin/sh", launcher.display(), "--resume", id], cwd: rig.repo,
                                     env: {key: bytes.from_text(value) for {key, value} in xfx_launcher.environment(rig, {FIXTURE_EXIT: "3", OSC7577_TOKEN: "fixture-osc7577-token-0123456789"})})
  let child = unix.spawn_with_tty(command, pty.name)?
  unix.close_fd(pty.replica)?
  let rest = xsh_test.pty_read(pty.master, "", 300)?
  xsh_test.expect(rest.closed, "the launcher never closed its terminal")?
  var ended: List[xsh_test.Reaped] = []
  for _ in range(400) {
    ended = [event for event in unix.reap_child_events()? if event.pid == child.pid]
    break when ended.len() > 0
    time.sleep(25ms)?
  }
  xsh_test.same_int("reaped", ended.len(), 1)?
  xsh_test.same_int("status", ended[0].status.exit_code()?, 3)?
  xsh_test.has("terminal backstop", rest.text, "\u{1b}[?25h")?
  xsh_test.has("resume hint", rest.text, "Resume this API profile with: xfx-codex-api-interactive --continue")?
  xsh_test.lacks("terminal output", rest.text, xfx_launcher.secret())?
  xsh_test.lacks("resume token", rest.text, "fixture-osc7577-token-0123456789")?
  let capture = captured(rig)?
  xsh_test.same("argv", capture.argv.join(" "), f"tui --model gpt-6.2-sol --effort medium --resume {id}")?
  xsh_test.expect("OPENAI_API_KEY" not in capture.env and "CODEX_API_KEY" not in capture.env, "a credential reached the TUI")?
  xsh_test.expect(!fp"{capture.key_path}".exists()?, "the private key file was kept")?
  xsh_test.expect(!(base / "settings.json").exists()?, "the private settings file was kept")?
  xsh_test.expect((base / "sessions/v2" / id).is_dir() ?? false, "the saved session directory disappeared")?
  Ok()
}

proc resume_refusals_before_vault(rig: xfx_launcher.Rig) -> Result[Unit, Error] {
  for argv in [["--resume", "not-a-session"], ["--resume", "0123456789abcdef0123456789abcdef"],
               ["--resume", "../../foreign"], ["--continue", "--resume", "0123456789abcdef0123456789abcdef"], ["-c", "--resume", "0123456789abcdef0123456789abcdef"]] {
    let refused = xfx_launcher.invoke(rig, launcher, argv)?
    xsh_test.same_int(f"{json.encode(argv)?} {refused.err}", refused.code, if "--continue" in argv or "-c" in argv { 2 } else { 1 })?
  }
  no_vault("resume refusals", rig)?
  Ok()
}

proc pipes_help_and_list_models_offline(rig: xfx_launcher.Rig) -> Result[Unit, Error] {
  let pipe = xfx_launcher.invoke(rig, launcher, [])?
  xsh_test.same_int("no tty", pipe.code, 2)?
  xsh_test.has("pipe message", pipe.err, "requires a terminal")?
  let help = xfx_launcher.invoke(rig, launcher, ["--help"])?
  xsh_test.same_int("help", help.code, 0)?
  xsh_test.has("help text", help.out, "xfx-codex-api-interactive")?
  xsh_test.has("help footer", help.out, "Maintained by Joshua Li: https://github.com/joshuarli/usr")?
  let listed = xfx_launcher.invoke(rig, launcher, ["--list-models"])?
  xsh_test.same_int("list-models", listed.code, 0)?
  xsh_test.has("list", listed.out, "openai/gpt-6.2-sol low, medium, high")?
  let version = xfx_launcher.invoke(rig, launcher, ["--version"])?
  xsh_test.same_int(version.err, version.code, 0)?
  xsh_test.has("version", version.out, "XFX 0.0.21")?
  let bad = xfx_launcher.invoke(rig, launcher, ["--unknown"])?
  xsh_test.same_int("bad option", bad.code, 2)?
  no_vault("offline interactive options", rig)?
  Ok()
}

proc print_selection_and_redaction(rig: xfx_launcher.Rig) -> Result[Unit, Error] {
  let astra = xfx_launcher.invoke(rig, launcher, ["--print", "--model", "gpt-6.3-astra", "task"])?
  xsh_test.same_int("astra outside expert", astra.code, 1)?
  xsh_test.has("astra message", astra.err, "expert")?
  let expert = xfx_launcher.invoke(rig, launcher, ["--print", "--role", "expert", "--model", "gpt-6.3-astra", "review"])?
  xsh_test.same_int(expert.err, expert.code, 0)?
  let capture = captured(rig)?
  xsh_test.expect("gpt-6.3-astra" in capture.settings_models, "the expert profile omits Astra")?
  xsh_test.same("interactive flag", capture.argv[0], "ask")?
  let bad_effort = xfx_launcher.invoke(rig, launcher, ["--print", "--effort", "max", "task"])?
  xsh_test.same_int("bad effort", bad_effort.code, 2)?
  xsh_test.same_int("missing prompt", xfx_launcher.invoke(rig, launcher, ["--print"])?.code, 2)?
  let secret = xfx_launcher.invoke(rig, launcher, ["--print", "task"], {FIXTURE_MODE: "secret"})?
  xsh_test.same_int(secret.err, secret.code, 0)?
  xsh_test.has("redacted", secret.out, "[REDACTED]")?
  xsh_test.lacks("secret", secret.out + secret.err, xfx_launcher.secret())?
  let failed = xfx_launcher.invoke(rig, launcher, ["--print", "task"], {FIXTURE_MODE: "error"})?
  xsh_test.same_int("failed", failed.code, 1)?
  xsh_test.lacks("failed secret", failed.out + failed.err, xfx_launcher.secret())?
  xsh_test.has("failed redacted", failed.err, "[REDACTED]")?
  Ok()
}

proc sigint_cleans_private_settings(rig: xfx_launcher.Rig) -> Result[Unit, Error] {
  let pty = unix.open_pty()?
  defer { unix.close_fd(pty.master)? }
  let command = process.command_argv("/bin/sh", ["/bin/sh", launcher.display()], cwd: rig.repo,
                                     env: {key: bytes.from_text(value) for {key, value} in xfx_launcher.environment(rig, {FIXTURE_MODE: "block"})})
  let child = unix.spawn_with_tty(command, pty.name)?
  unix.close_fd(pty.replica)?
  let ready = xsh_test.pty_read(pty.master, "ready", 300)?
  xsh_test.has("ready", ready.text, "ready")?
  xsh_test.send_signal(child.pid, "INT")?
  let rest = xsh_test.pty_read(pty.master, "", 300, before: ready.text)?
  xsh_test.expect(rest.closed, "the launcher never closed its terminal")?
  var ended: List[xsh_test.Reaped] = []
  for _ in range(400) {
    ended = [event for event in unix.reap_child_events()? if event.pid == child.pid]
    break when ended.len() > 0
    time.sleep(25ms)?
  }
  xsh_test.same_int("reaped", ended.len(), 1)?
  xsh_test.killed_by("launcher", ended[0].status, 2)?
  xsh_test.has("interrupt notice", rest.text, "interrupted")?
  let capture = captured(rig)?
  xsh_test.expect(!fp"{capture.key_path}".exists()?, "the private key file was kept after a signal")?
  xsh_test.expect(!(state_base(rig) / "settings.json").exists()?, "the private settings file was kept after a signal")?
  Ok()
}

proc run_case(name: Str) -> Result[Unit, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let rig = xfx_launcher.build(scratch.host_path()?)?
  match name {
    "print-mode-uses-private-profile-and-keeps-sessions" => print_mode_uses_private_profile(rig)
    "tui-pty-resume-and-cleanup" => tui_pty_resume_and_cleanup(rig)
    "resume-refusals-before-vault" => resume_refusals_before_vault(rig)
    "pipes-help-and-list-models-are-offline" => pipes_help_and_list_models_offline(rig)
    "print-selection-and-redaction" => print_selection_and_redaction(rig)
    "sigint-cleans-private-settings" => sigint_cleans_private_settings(rig)
    else => Err(xsh_test.TestError.Failed(f"unknown case: {name}"))
  }
}

let cases = if args.len() > 0 { args } else {[
  "print-mode-uses-private-profile-and-keeps-sessions", "tui-pty-resume-and-cleanup", "resume-refusals-before-vault",
  "pipes-help-and-list-models-are-offline", "print-selection-and-redaction", "sigint-cleans-private-settings",
]}
var failures = 0
for name in cases {
  if !xsh_test.report(name, run_case(name)) { failures += 1 }
}
exit 1 when failures > 0
print f"{cases.len()} cases passed"
