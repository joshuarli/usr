use pi_launcher
use xsh_test

type Options = {prompt: Str, print: Bool}
type Capture = {argv: List[Str], env: Map[Str], options: Options}

let source = p".".resolve()?
let launcher = fp"{env.get_or("PI_CODEX_API_SOURCE_ROOT", f"{source}")?}/dotfiles/base/.local/bin/pi-codex-api-interactive"
let node_source = r"""
import json, os, signal, sys
from pathlib import Path
assert "OPENAI_API_KEY" not in os.environ
assert "CODEX_API_KEY" not in os.environ
assert "NODE_OPTIONS" not in os.environ
if "--check" in sys.argv:
    assert "PI_CODEX_API_KEY_FD" not in os.environ
    if os.environ.get("FIXTURE_PREFLIGHT") == "fail":
        print("fixture guard rejected", file=sys.stderr); sys.exit(1)
    print(json.dumps({"type":"pi_api.ready"})); sys.exit(0)
options = json.loads(sys.argv[5])
if options.get("listModels"):
    assert "PI_CODEX_API_KEY_FD" not in os.environ
    print("openai/gpt-6.2-sol"); sys.exit(0)
fd = int(os.environ.pop("PI_CODEX_API_KEY_FD"))
with os.fdopen(fd, "rb") as pipe: key = pipe.read().decode()
assert key == "sk-fixture-vault-key-not-real"
assert key not in json.dumps(dict(os.environ))
Path(os.environ["FIXTURE_CAPTURE"]).write_text(json.dumps({"argv":sys.argv[1:], "env":dict(os.environ), "options":options}))
if os.environ.get("FIXTURE_WAIT"):
    print("ready", flush=True)
    signal.pause()
sys.exit(int(os.environ.get("FIXTURE_EXIT", "0")))
"""

proc vault_called(rig: pi_launcher.Rig) -> Result[Bool, Error] {
  fp"{rig.root}/vault-call.json".exists()
}

proc no_vault(label: Str, rig: pi_launcher.Rig) -> Result[Unit, Error] {
  xsh_test.expect(!vault_called(rig)?, f"{label}: the vault was unlocked")
}

proc print_credential_pipe_and_failure_status(rig: pi_launcher.Rig) -> Result[Unit, Error] {
  let result = pi_launcher.invoke(rig, launcher, ["--print", "fixture prompt"], {FIXTURE_EXIT: "7"})?
  xsh_test.same_int(result.err, result.code, 7)?
  let text = fp"{rig.root}/capture.json".read_text()?
  let capture = json.decode(text)?.require(Capture)?
  xsh_test.same("prompt", capture.options.prompt, "fixture prompt")?
  xsh_test.expect(capture.options.print, "print option was not set")?
  xsh_test.lacks("capture", text, pi_launcher.secret())?
  xsh_test.expect(json.decode(fp"{rig.root}/vault-call.json".read_text()?)?.require(List[Str])? == ["get", "CODEX_API_KEY"], "vault arguments differ")?
  xsh_test.expect(!Path(capture.argv[2]).exists()?, "profile directory was kept")?
  xsh_test.expect(Path(capture.argv[3]).is_dir()?, "work directory is missing")
}

proc preflight_failure_and_list_models_never_unlock(rig: pi_launcher.Rig) -> Result[Unit, Error] {
  let failed = pi_launcher.invoke(rig, launcher, ["--print", "fixture"], {FIXTURE_PREFLIGHT: "fail"})?
  xsh_test.same_int(failed.err, failed.code, 1)?
  no_vault("preflight failure", rig)?
  let listed = pi_launcher.invoke(rig, launcher, ["--list-models"])?
  xsh_test.same_int(listed.err, listed.code, 0)?
  xsh_test.has("models", listed.out, "openai/gpt-6.2-sol")?
  no_vault("list models", rig)
}

proc pipes_rejected_and_invalid_options_do_not_unlock(rig: pi_launcher.Rig) -> Result[Unit, Error] {
  for argv in [[], ["--print"], ["--print", "--resume", "fixture"], ["--model", "x", "--bad"],
               ["--list-models", "--list-models"], ["--model=a", "--model", "b"]] {
    let result = pi_launcher.invoke(rig, launcher, argv)?
    xsh_test.same_int(f"{json.encode(argv)?} {result.err}", result.code, 2)?
  }
  no_vault("invalid options", rig)
}

proc sigint_cleans_profile_and_retains_signal_death(rig: pi_launcher.Rig) -> Result[Unit, Error] {
  let output = fp"{rig.root}/job-out"
  let errors = fp"{rig.root}/job-err"
  let command = process.command_argv("/bin/sh", ["/bin/sh", launcher.display(), "--print", "fixture"], cwd: rig.repo,
                                     env: {key: bytes.from_text(value) for {key, value} in pi_launcher.environment(rig, {FIXTURE_WAIT: "1"})},
                                     stdin: p"/dev/null", stdout: output, stderr: errors)
  let child = spawn command?
  defer { child.cancel("KILL")? }
  var ready = false
  for _ in range(200) {
    if output.exists()? and output.read_text()?.trim() == "ready" {
      ready = true
      break
    }
    time.sleep(50ms)?
  }
  xsh_test.expect(ready, "the job did not start")?
  xsh_test.send_signal(child.pid, "INT")?
  xsh_test.killed_by("launcher", xsh_test.reaped([child], 10s)?, 2)?
  xsh_test.has("stderr", errors.read_text()?, "interrupted")?
  xsh_test.lacks("output", output.read_text()? + errors.read_text()?, pi_launcher.secret())?
  let capture = json.decode(fp"{rig.root}/capture.json".read_text()?)?.require(Capture)?
  xsh_test.expect(!Path(capture.argv[2]).exists()?, "profile directory was kept")
}

proc terminal_session_restores_the_terminal_and_hints_resume(rig: pi_launcher.Rig) -> Result[Unit, Error] {
  let pty = unix.open_pty()?
  defer { unix.close_fd(pty.master)? }
  let command = process.command_argv("/bin/sh", ["/bin/sh", launcher.display()], cwd: rig.repo,
                                     env: {key: bytes.from_text(value) for {key, value} in pi_launcher.environment(rig, {FIXTURE_EXIT: "3"})})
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
  xsh_test.has("resume hint", rest.text, "Resume this API profile with: pi-codex-api-interactive --continue")?
  xsh_test.lacks("terminal output", rest.text, pi_launcher.secret())?
  let capture = json.decode(fp"{rig.root}/capture.json".read_text()?)?.require(Capture)?
  xsh_test.expect(!capture.options.print, "print option was set")
}

proc help_and_version_are_offline_and_do_not_unlock(rig: pi_launcher.Rig) -> Result[Unit, Error] {
  let help = pi_launcher.invoke(rig, launcher, ["--help"])?
  xsh_test.same_int(help.err, help.code, 0)?
  xsh_test.has("maintainer", help.out, "Maintained by Joshua Li: https://github.com/joshuarli/usr")?
  xsh_test.has("signals", help.out, "OS INT/TERM/HUP/QUIT")?
  let version = pi_launcher.invoke(rig, launcher, ["--version"])?
  xsh_test.same_int(version.err, version.code, 0)?
  let expected = regex.compile("Pi " + pi_launcher.pin_version()?.replace(".", with: "\\.") + "; pi-build [0-9a-f]{40}")?
  xsh_test.expect(expected.find(version.out).len() > 0, f"version output: {version.out}")?
  xsh_test.lacks("version", version.out, "Maintained by")?
  no_vault("help and version", rig)
}

proc run_case(name: Str) -> Result[Unit, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let rig = pi_launcher.build(scratch.host_path()?, node_source)?
  match name {
    "print-credential-pipe-and-failure-status" => print_credential_pipe_and_failure_status(rig)
    "preflight-failure-and-list-models-never-unlock" => preflight_failure_and_list_models_never_unlock(rig)
    "pipes-rejected-and-invalid-options-do-not-unlock" => pipes_rejected_and_invalid_options_do_not_unlock(rig)
    "sigint-cleans-profile-and-retains-signal-death" => sigint_cleans_profile_and_retains_signal_death(rig)
    "terminal-session-restores-the-terminal-and-hints-resume" => terminal_session_restores_the_terminal_and_hints_resume(rig)
    "help-and-version-are-offline-and-do-not-unlock" => help_and_version_are_offline_and_do_not_unlock(rig)
    else => Err(xsh_test.TestError.Failed(f"unknown case: {name}"))
  }
}

let cases = if args.len() > 0 { args } else {[
  "print-credential-pipe-and-failure-status", "preflight-failure-and-list-models-never-unlock",
  "pipes-rejected-and-invalid-options-do-not-unlock", "sigint-cleans-profile-and-retains-signal-death",
  "terminal-session-restores-the-terminal-and-hints-resume", "help-and-version-are-offline-and-do-not-unlock",
]}
var failures = 0
for name in cases {
  if !xsh_test.report(name, run_case(name)) { failures += 1 }
}
exit 1 when failures > 0
print f"{cases.len()} cases passed"
