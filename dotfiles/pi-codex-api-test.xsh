use pi_launcher
use xsh_test

type Capture = {argv: List[Str], env: Map[Str], prompt: Str, lane: List[Str], profile: Str, profile_mode: Int, setup_mode: Int}

let source = p".".resolve()?
let launcher = fp"{source}/dotfiles/base/.local/bin/pi-codex-api"
let node_source = r"""
import json
import os
from pathlib import Path
import signal
import subprocess
import sys

if sys.argv[1:] != ["descendant"]:
    setup = json.loads(Path(sys.argv[2]).read_text())
    lane = [setup["parent"]["model"], setup["parent"]["thinking"]]

if "--check" in sys.argv:
    assert "OPENAI_API_KEY" not in os.environ
    assert "CODEX_API_KEY" not in os.environ
    assert "PI_CODEX_API_KEY_FD" not in os.environ
    if os.environ.get("FIXTURE_PREFLIGHT") == "fail":
        print("fixture guard rejected", file=sys.stderr)
        sys.exit(1)
    if os.environ.get("FIXTURE_PREFLIGHT") == "invalid":
        print('{"type":"pi_api.ready","model":"astra"}')
        sys.exit(0)
    if os.environ.get("FIXTURE_PREFLIGHT") == "refuse":
        print(json.dumps({"type":"pi_api.error", "message":"fixture refuses " + lane[0]}))
        sys.exit(1)
    model, effort = ("gpt-6.2-sol", "medium") if os.environ.get("FIXTURE_PREFLIGHT") == "other" else lane
    print(json.dumps({"type":"pi_api.ready", "provider":"openai", "model":model, "effort":effort}))
    sys.exit(0)

if sys.argv[1:] == ["descendant"]:
    assert "OPENAI_API_KEY" not in os.environ
    assert "PI_CODEX_API_KEY_FD" not in os.environ
    def stopped(signum, frame):
        Path(os.environ["FIXTURE_DESCENDANT_STOPPED"]).write_text("stopped")
        sys.exit(0)
    signal.signal(signal.SIGTERM, stopped)
    os.write(int(os.environ["FIXTURE_READY_FD"]), b"R")
    os.close(int(os.environ["FIXTURE_READY_FD"]))
    signal.pause()
    sys.exit(0)

assert "OPENAI_API_KEY" not in os.environ
assert "OSC7577_TOKEN" not in os.environ
descriptor = int(os.environ.pop("PI_CODEX_API_KEY_FD"))
with os.fdopen(descriptor, "rb") as secret_pipe:
    key = secret_pipe.read().decode("ascii")
assert key == "sk-fixture-vault-key-not-real"
try:
    os.fstat(descriptor)
except OSError:
    pass
else:
    raise AssertionError("credential descriptor still open")
profile = Path(setup["profile"])
capture = {"argv":sys.argv[1:], "env":dict(os.environ), "prompt":setup["prompt"], "lane":lane,
           "profile":str(profile), "profile_mode":profile.stat().st_mode & 0o777, "setup_mode":Path(sys.argv[2]).stat().st_mode & 0o777}
Path(os.environ["FIXTURE_CAPTURE"]).write_text(json.dumps(capture))
mode = os.environ.get("FIXTURE_MODE", "success")
if mode == "block":
    def stopped(signum, frame):
        Path(os.environ["FIXTURE_CHILD_STOPPED"]).write_text("stopped")
        descendant.wait(timeout=3)
        sys.exit(0)
    signal.signal(signal.SIGTERM, stopped)
    read_fd, write_fd = os.pipe()
    env = dict(os.environ, FIXTURE_READY_FD=str(write_fd))
    descendant = subprocess.Popen([sys.executable, __file__, "descendant"], env=env, pass_fds=(write_fd,))
    os.close(write_fd)
    assert os.read(read_fd, 1) == b"R"
    os.close(read_fd)
    print(json.dumps({"type":"tool_execution_start", "toolName":"bash", "args":{"command":"fixture-ready"}}), flush=True)
    signal.pause()
    sys.exit(1)
if mode == "badjson":
    print("not json")
    sys.exit(0)
if mode == "empty":
    sys.exit(0)
if mode == "error":
    print(json.dumps({"type":"pi_api.error", "message":"fixture provider rejected request"}))
if mode == "secret":
    print(key, file=sys.stderr)
text = key if mode == "secret" else "Fixture completed."
print(json.dumps({"type":"message_end", "message":{"role":"assistant", "content":[{"type":"text", "text":text}]}}))
print(json.dumps({"type":"pi_api.result", "success":mode != "failure", "usage":{"input":100,"output":7,"cacheRead":80,"cacheWrite":0}, "cost":0.00017}))
if mode == "trailing":
    print(json.dumps({"type":"message_end", "message":{"role":"assistant", "content":[]}}))
sys.exit(7 if mode == "nonzero" else 0)
"""
let unlock_names = ["OPENAI_API_KEY", "PI_CODEX_API_KEY_FD", "CODEX_API_KEY", "OPENAI_BASE_URL", "OPENAI_PROJECT_ID", "OPENAI_ORG_ID",
                    "OPENAI_IDENTITY_TOKEN_FILE", "NODE_OPTIONS", "NODE_PATH", "PI_SUBAGENT_DEPTH", "PI_SUBAGENTS_EXTRA_AGENT_DIRS",
                    "OSC7577_TOKEN"]

proc vault_called(rig: pi_launcher.Rig) -> Result[Bool, Error] {
  fp"{rig.root}/vault-call.json".exists()
}

proc captured(rig: pi_launcher.Rig) -> Result[Capture, Error] {
  json.decode(fp"{rig.root}/capture.json".read_text()?)?.require(Capture)
}

proc no_vault(label: Str, rig: pi_launcher.Rig) -> Result[Unit, Error] {
  xsh_test.expect(!vault_called(rig)?, f"{label}: the vault was unlocked")
}

proc direct_key_isolation(rig: pi_launcher.Rig) -> Result[Unit, Error] {
  let result = pi_launcher.invoke(rig, launcher, ["--", "@literal", "prompt", "--model", "is just text"],
                                  {OSC7577_TOKEN: "fixture-osc7577-token-0123456789"})?
  xsh_test.same_int(result.err, result.code, 0)?
  let capture = captured(rig)?
  xsh_test.expect(capture.prompt == "@literal prompt --model is just text", "prompt differs")?
  xsh_test.lacks("environment", json.encode(capture.env)?, pi_launcher.secret())?
  for name in unlock_names {
    xsh_test.expect(name not in capture.env, f"{name} reached the job")?
  }
  xsh_test.same("PI_OFFLINE", capture.env.get("PI_OFFLINE")?, "1")?
  xsh_test.same("PI_PROGRAM_STATUS", capture.env.get("PI_PROGRAM_STATUS")?, "1")?
  xsh_test.lacks("resume report", result.out + result.err, "\x1b]7577;")?
  xsh_test.same_int("profile mode", capture.profile_mode, 0o700)?
  xsh_test.same_int("setup mode", capture.setup_mode, 0o600)?
  xsh_test.expect(!Path(capture.profile).exists()?, "profile directory was kept")?
  xsh_test.lacks("argv", json.encode(capture.argv)?, pi_launcher.secret())?
  xsh_test.lacks("argv", json.encode(capture.argv)?, "@literal")?
  xsh_test.expect(capture.lane == ["gpt-6.2-sol", "medium"], f"default model and effort: {json.encode(capture.argv)?}")?
  xsh_test.has("stdout", result.out, "completed |")?
  xsh_test.has("usage", result.out, "input=100 output=7 cacheRead=80 cacheWrite=0")?
  xsh_test.has("cost", result.out, "$0.000170")?
  let logs = pi_launcher.logs(rig)?
  xsh_test.same_int("logs", logs.len(), 1)?
  xsh_test.same_int("log mode", pi_launcher.permissions(logs[0])?, 0o600)?
  xsh_test.same_int("log directory mode", pi_launcher.permissions(logs[0].parent())?, 0o700)?
  xsh_test.expect(!fp"{rig.home}/.pi".exists()?, "home gained a .pi directory")?
  xsh_test.same("git status", xsh_test.exec(["git", "status", "--porcelain"], rig.repo)?.out, "")
}

proc selected_model_and_effort_reach_the_job(rig: pi_launcher.Rig) -> Result[Unit, Error] {
  for argv in [["--model", "gpt-6-luna", "--effort", "low", "task"], ["task", "--effort=low", "--model=gpt-6-luna"]] {
    let result = pi_launcher.invoke(rig, launcher, argv)?
    xsh_test.same_int(result.err, result.code, 0)?
    let capture = captured(rig)?
    xsh_test.expect(capture.lane == ["gpt-6-luna", "low"], f"model and effort: {json.encode(capture.argv)?}")?
    xsh_test.expect(capture.prompt == "task", "prompt differs")?
  }
  Ok()
}

proc refused_selection_says_why_before_vault(rig: pi_launcher.Rig) -> Result[Unit, Error] {
  let refused = pi_launcher.invoke(rig, launcher, ["--model", "gpt-6.3-astra", "test"], {FIXTURE_PREFLIGHT: "refuse"})?
  xsh_test.same_int("refused", refused.code, 1)?
  xsh_test.has("stderr", refused.err, "fixture refuses gpt-6.3-astra")?
  xsh_test.same_int("another model", pi_launcher.invoke(rig, launcher, ["--model", "gpt-6-luna", "test"], {FIXTURE_PREFLIGHT: "other"})?.code, 1)?
  no_vault("refused selection", rig)
}

proc help_and_invalid_options(rig: pi_launcher.Rig) -> Result[Unit, Error] {
  for option in ["--help", "-h"] {
    let result = pi_launcher.invoke(rig, launcher, [option])?
    xsh_test.same_int(option, result.code, 0)?
    xsh_test.has(option, result.out, "pi-codex-api 'Review and fix the failing tests'")?
    xsh_test.has(option, result.out, "Maintained by Joshua Li: https://github.com/joshuarli/usr")?
  }
  for argv in [["--model"], ["--model", "", "task"], ["--effort", "extreme", "task"], ["--budget", "1"], ["--unknown"],
               ["--model", "gpt-6-luna", "--model", "gpt-6.2-sol", "task"], ["task", "--effort=none"], ["task", "--unknown"]] {
    let result = pi_launcher.invoke(rig, launcher, argv)?
    xsh_test.same_int(f"{json.encode(argv)?} {result.err}", result.code, 2)?
  }
  no_vault("options", rig)?
  xsh_test.expect(!fp"{rig.repo}/.work".exists()?, "invalid options created a work directory")
}

proc option_separator_preserves_literal_prompt_words(rig: pi_launcher.Rig) -> Result[Unit, Error] {
  let result = pi_launcher.invoke(rig, launcher, ["--", "--", "--model", "astra"])?
  xsh_test.same_int(result.err, result.code, 0)?
  xsh_test.expect(captured(rig)?.prompt == "-- --model astra", "prompt differs")
}

proc editor_arguments_and_empty_prompt(rig: pi_launcher.Rig) -> Result[Unit, Error] {
  xsh_test.write_exec(fp"{rig.bin}/editor", "#!/bin/sh\n[ \"$1\" = --fixture ] || exit 1\nprintf 'Editor prompt' > \"$2\"\n")?
  let result = pi_launcher.invoke(rig, launcher, [], {EDITOR: f"{rig.bin}/editor --fixture"})?
  xsh_test.same_int(result.err, result.code, 0)?
  xsh_test.expect(captured(rig)?.prompt == "Editor prompt", "prompt differs")?
  for text in ["", "  "] {
    xsh_test.same_int(f"prompt {json.encode(text)?}", pi_launcher.invoke(rig, launcher, [text], {EDITOR: f"{rig.bin}/editor --fixture"})?.code, 2)?
  }
  Ok()
}

proc preflight_and_integrity_failure_happen_before_vault(rig: pi_launcher.Rig) -> Result[Unit, Error] {
  for mode in ["fail", "invalid"] {
    xsh_test.same_int(mode, pi_launcher.invoke(rig, launcher, ["test"], {FIXTURE_PREFLIGHT: mode})?.code, 1)?
    no_vault(mode, rig)?
  }
  fp"{rig.runtime}/fixture".write("modified")?
  let result = pi_launcher.invoke(rig, launcher, ["test"])?
  xsh_test.same_int("modified runtime", result.code, 1)?
  xsh_test.has("stderr", result.err, "missing or modified")?
  no_vault("modified runtime", rig)
}

proc dirty_tree_stops_before_unlock(rig: pi_launcher.Rig) -> Result[Unit, Error] {
  fp"{rig.repo}/untracked".write("keep")?
  let result = pi_launcher.invoke(rig, launcher, ["test"])?
  xsh_test.same_int("exit", result.code, 1)?
  xsh_test.has("stderr", result.err, "not clean")?
  no_vault("dirty tree", rig)
}

proc saved_oauth_tokens_and_invalid_keys_are_rejected(rig: pi_launcher.Rig) -> Result[Unit, Error] {
  let long = "sk-" + ["a" for _ in range(4096)].join("")
  for key in ["", "sk-", "oauth-token", "sk-invalid key", "sk-invalid\nkey", long] {
    let result = pi_launcher.invoke(rig, launcher, ["test"], {FIXTURE_KEY: key})?
    xsh_test.same_int(f"key {json.encode(key)?} {result.err}", result.code, 1)?
    xsh_test.expect(!fp"{rig.root}/capture.json".exists()?, "the job started with a rejected key")?
  }
  let result = pi_launcher.invoke(rig, launcher, ["test"], {FIXTURE_VAULT_EXIT: "7"})?
  xsh_test.same_int("vault failure", result.code, 1)?
  xsh_test.has("stderr", result.err, "exit 7")
}

proc success_record_never_hides_runtime_or_protocol_failures(rig: pi_launcher.Rig) -> Result[Unit, Error] {
  for mode in ["empty", "badjson", "error", "failure", "nonzero", "trailing"] {
    let result = pi_launcher.invoke(rig, launcher, ["test"], {FIXTURE_MODE: mode})?
    xsh_test.same_int(f"{mode} {result.err}", result.code, if mode == "nonzero" { 7 } else { 1 })?
    xsh_test.lacks(mode, result.out, "completed |")?
  }
  Ok()
}

proc key_is_redacted_from_both_streams_and_log(rig: pi_launcher.Rig) -> Result[Unit, Error] {
  let result = pi_launcher.invoke(rig, launcher, ["test"], {FIXTURE_MODE: "secret"})?
  xsh_test.same_int(result.err, result.code, 0)?
  for text in [result.out, result.err, pi_launcher.logs(rig)?[0].read_text()?] {
    xsh_test.lacks("output", text, pi_launcher.secret())?
    xsh_test.has("output", text, "[REDACTED]")?
  }
  Ok()
}

proc git_summary_failure_does_not_report_completed(rig: pi_launcher.Rig) -> Result[Unit, Error] {
  let git = process.which("git")?
  xsh_test.write_exec(fp"{rig.bin}/git", "#!/bin/sh\nfor arg in \"$@\"; do [ \"$arg\" != --short ] || exit 8; done\nexec " + git.display() + " \"$@\"\n")?
  let result = pi_launcher.invoke(rig, launcher, ["test"])?
  xsh_test.same_int(result.err, result.code, 1)?
  xsh_test.has("stderr", result.err, "final Git summary failed")?
  xsh_test.lacks("stdout", result.out, "completed |")
}

proc interrupt_keeps_vault_foreground_and_stops_owned_descendants(rig: pi_launcher.Rig) -> Result[Unit, Error] {
  let pty = unix.open_pty()?
  defer { unix.close_fd(pty.master)? }
  let command = process.command_argv("/bin/sh", ["/bin/sh", launcher.display(), "test"], cwd: rig.repo,
                                     env: {key: bytes.from_text(value) for {key, value} in pi_launcher.environment(rig, {FIXTURE_MODE: "block", FIXTURE_REQUIRE_TTY: "1"})})
  let child = unix.spawn_with_tty(command, pty.name)?
  unix.close_fd(pty.replica)?
  let ready = xsh_test.pty_read(pty.master, "fixture-ready", 300)?
  xsh_test.has("ready", ready.text, "fixture-ready")?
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
  xsh_test.has("output", rest.text, "interrupted")?
  xsh_test.expect(fp"{rig.root}/child-stopped".exists()?, "the job process was not stopped")?
  xsh_test.expect(fp"{rig.root}/descendant-stopped".exists()?, "the job's descendant was not stopped")?
  xsh_test.expect(!Path(captured(rig)?.profile).exists()?, "profile directory was kept")?
  xsh_test.same_int("logs", pi_launcher.logs(rig)?.len(), 1)
}

proc run_case(name: Str) -> Result[Unit, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let rig = pi_launcher.build(scratch.host_path()?, node_source)?
  match name {
    "direct-key-isolation-prompt-and-private-cleanup" => direct_key_isolation(rig)
    "selected-model-and-effort-reach-the-job" => selected_model_and_effort_reach_the_job(rig)
    "refused-selection-says-why-before-vault" => refused_selection_says_why_before_vault(rig)
    "help-and-invalid-options-have-no-side-effects" => help_and_invalid_options(rig)
    "option-separator-preserves-literal-prompt-words" => option_separator_preserves_literal_prompt_words(rig)
    "editor-arguments-and-empty-prompt" => editor_arguments_and_empty_prompt(rig)
    "preflight-and-integrity-failure-happen-before-vault" => preflight_and_integrity_failure_happen_before_vault(rig)
    "dirty-tree-stops-before-unlock" => dirty_tree_stops_before_unlock(rig)
    "saved-oauth-tokens-and-invalid-keys-are-rejected" => saved_oauth_tokens_and_invalid_keys_are_rejected(rig)
    "success-record-never-hides-runtime-or-protocol-failures" => success_record_never_hides_runtime_or_protocol_failures(rig)
    "key-is-redacted-from-both-streams-and-log" => key_is_redacted_from_both_streams_and_log(rig)
    "git-summary-failure-does-not-report-completed" => git_summary_failure_does_not_report_completed(rig)
    "interrupt-keeps-vault-foreground-and-stops-owned-descendants" => interrupt_keeps_vault_foreground_and_stops_owned_descendants(rig)
    else => Err(xsh_test.TestError.Failed(f"unknown case: {name}"))
  }
}

let cases = if args.len() > 0 { args } else {[
  "direct-key-isolation-prompt-and-private-cleanup", "selected-model-and-effort-reach-the-job",
  "refused-selection-says-why-before-vault", "help-and-invalid-options-have-no-side-effects",
  "option-separator-preserves-literal-prompt-words", "editor-arguments-and-empty-prompt",
  "preflight-and-integrity-failure-happen-before-vault", "dirty-tree-stops-before-unlock",
  "saved-oauth-tokens-and-invalid-keys-are-rejected", "success-record-never-hides-runtime-or-protocol-failures",
  "key-is-redacted-from-both-streams-and-log", "git-summary-failure-does-not-report-completed",
  "interrupt-keeps-vault-foreground-and-stops-owned-descendants",
]}
var failures = 0
for name in cases {
  if !xsh_test.report(name, run_case(name)) { failures += 1 }
}
exit 1 when failures > 0
print f"{cases.len()} cases passed"
