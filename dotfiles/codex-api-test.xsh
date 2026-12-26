use xsh_test

type Capture = {argv: List[Str], env: Map[Str], stdin: Str, pid: Int, role_path: Str, role_contents: Str, role_mode: Int}
type Rig = {work: Path, repo: Path, bin: Path, home: Path, auth: Path, capture: Path, events: Path, vault_calls: Path,
            editor_args: Path, child_stopped: Path, descendant_stopped: Path, base: Map[Str]}
type Restart = {env: Map[Str], status: Int}
type EventCase = {text: Str, exit: Str, status: Int}

let source = p".".resolve()?
let launcher = fp"{source}/dotfiles/base/.local/bin/codex-api"
let python = process.which("python3")?
let xsh_cache = cache_root()
let secret = "dummy-vault-key-not-a-real-secret"
let success = """{"type": "thread.started", "thread_id": "fixture-thread"}
{"type": "item.started", "item": {"type": "command_execution", "command": "printf proof"}}
{"type": "item.completed", "item": {"type": "agent_message", "text": "Fixture completed."}}
{"type": "turn.completed", "usage": {"input_tokens": 100, "cached_input_tokens": 80, "output_tokens": 7}}
"""
let completed = """{"type": "turn.completed", "usage": {"input_tokens": 100, "cached_input_tokens": 80, "output_tokens": 7}}
"""
let vault_source = r"""
import json
import os
from pathlib import Path
import sys

with Path(os.environ["FIXTURE_VAULT_CALLS"]).open("a") as stream:
    stream.write(json.dumps(sys.argv[1:]) + "\n")
if sys.argv[1:] == ["ls"]:
    if os.environ.get("FIXTURE_KEY_MISSING") != "1":
        print("CODEX_API_KEY")
    sys.exit(int(os.environ.get("FIXTURE_VAULT_EXIT", "0")))
if sys.argv[1:] != ["get", "CODEX_API_KEY"]:
    sys.exit(64)
assert "CODEX_API_KEY" not in os.environ, "inherited key reached vault"
if os.environ.get("FIXTURE_REQUIRE_TTY") == "1":
    with open("/dev/tty", "rb") as tty:
        assert os.tcgetpgrp(tty.fileno()) == os.getpgrp(), "vault lost foreground terminal access"
if os.environ.get("FIXTURE_GET_EXIT"):
    sys.exit(int(os.environ["FIXTURE_GET_EXIT"]))
print(os.environ.get("FIXTURE_KEY", "dummy-vault-key-not-a-real-secret"))
"""
let codex_source = r"""
import json
import os
from pathlib import Path
import signal
import subprocess
import sys
import tomllib

if sys.argv[1:] == ["--version"]:
    print(os.environ.get("FIXTURE_CODEX_VERSION", "codex-cli 0.173.0"))
    sys.exit(0)

def settings():
    args = sys.argv[1:]
    return [args[i + 1] for i, value in enumerate(args[:-1]) if value == "-c"]

if "app-server" in sys.argv:
    configs = [tomllib.loads(setting) for setting in settings()]
    state = next(config["hooks"]["state"] for config in configs if "state" in config.get("hooks", {}))
    definition = next(config["hooks"]["PreToolUse"][0] for config in configs if "PreToolUse" in config.get("hooks", {}))
    key, state_item = next(iter(state.items()))
    assert key == "/<session-flags>/config.toml:pre_tool_use:0:0"
    hook = {"key": key, "enabled": os.environ.get("FIXTURE_HOOK_DISABLED") != "1",
            "trustStatus": "untrusted" if os.environ.get("FIXTURE_HOOK_UNTRUSTED") == "1" else "trusted",
            "currentHash": "sha256:bad" if os.environ.get("FIXTURE_HOOK_BAD_HASH") == "1" else state_item["trusted_hash"],
            "eventName": "preToolUse", "source": "sessionFlags",
            "command": definition["hooks"][0]["command"], "matcher": definition["matcher"]}
    for line in sys.stdin:
        request = json.loads(line)
        if request.get("method") == "initialize":
            print(json.dumps({"jsonrpc": "2.0", "id": request["id"], "result": {}}), flush=True)
        elif request.get("method") == "hooks/list":
            if os.environ.get("FIXTURE_HOOK_INVALID_JSON") == "1":
                print("{", flush=True)
                break
            print(json.dumps({"jsonrpc": "2.0", "id": request["id"],
                              "result": {"data": [{"cwd": os.getcwd(), "hooks": [] if
                                         os.environ.get("FIXTURE_HOOK_MISSING") == "1" else [hook]}]}}), flush=True)
            break
    sys.exit(0)

if sys.argv[1:] == ["fixture-descendant"]:
    def finish(signum, frame):
        Path(os.environ["FIXTURE_DESCENDANT_STOPPED"]).write_text("stopped")
        sys.exit(0)
    signal.signal(signal.SIGTERM, finish)
    os.write(int(os.environ["FIXTURE_READY_FD"]), b"R")
    os.close(int(os.environ["FIXTURE_READY_FD"]))
    signal.pause()
    sys.exit(0)

role_setting = next(setting for setting in settings() if setting.startswith("agents.default.config_file="))
role = Path(tomllib.loads(role_setting)["agents"]["default"]["config_file"])
capture = {"argv": sys.argv[1:], "env": dict(os.environ), "stdin": sys.stdin.read(), "pid": os.getpid(),
           "role_path": str(role), "role_contents": role.read_text(), "role_mode": role.stat().st_mode & 0o777}
Path(os.environ["FIXTURE_CAPTURE"]).write_text(json.dumps(capture))
if os.environ.get("FIXTURE_BLOCK") == "1":
    def finish(signum, frame):
        Path(os.environ["FIXTURE_CHILD_STOPPED"]).write_text("stopped")
        child.wait(timeout=3)
        sys.exit(0)
    signal.signal(signal.SIGTERM, finish)
    read_fd, write_fd = os.pipe()
    env = dict(os.environ, FIXTURE_READY_FD=str(write_fd))
    child = subprocess.Popen([sys.executable, __file__, "fixture-descendant"], env=env, pass_fds=(write_fd,))
    os.close(write_fd)
    assert os.read(read_fd, 1) == b"R"
    os.close(read_fd)
    print(json.dumps({"type": "item.started", "item": {"type": "command_execution", "command": "fixture-ready"}}), flush=True)
    signal.pause()
else:
    sys.stdout.write(Path(os.environ["FIXTURE_EVENTS"]).read_text())
    sys.stdout.flush()
    sys.exit(int(os.environ.get("FIXTURE_CODEX_EXIT", "0")))
"""
let editor_source = r"""
import json
import os
from pathlib import Path
import sys

Path(os.environ["FIXTURE_EDITOR_ARGS"]).write_text(json.dumps(sys.argv[1:]))
Path(sys.argv[-1]).write_text(os.environ.get("FIXTURE_EDITOR_PROMPT", ""))
sys.exit(int(os.environ.get("FIXTURE_EDITOR_EXIT", "0")))
"""
let inherited_names = ["CODEX_API_KEY", "CODEX_ACCESS_TOKEN", "OPENAI_API_KEY", "OPENAI_BASE_URL", "OPENAI_IDENTITY_TOKEN_FILE",
                       "OPENAI_IDENTITY_TOKEN_SOURCE", "OPENAI_FEDERATION_RULE_ID", "OPENAI_SPIFFE_AUDIENCE", "OPENAI_SPIFFE_ID",
                       "OPENAI_WORKLOAD_IDENTITY_CONTEXT"]

proc cache_root() -> Str {
  let given = env.get("SYNC_XSH_CACHE") ?? ""
  if given != "" { return given }
  let xdg = env.get("XDG_CACHE_HOME") ?? ""
  if xdg != "" { return f"{xdg}/usr-xsh" }
  f"{env.get("HOME") ?? ""}/.cache/usr-xsh"
}

proc build(work: Path) -> Result[Rig, Error] {
  let repo = fp"{work}/repo"
  let bin = fp"{work}/bin"
  let home = fp"{work}/home"
  repo.mkdir()?
  bin.mkdir()?
  fp"{home}/.codex".mkdir(parents: true)?
  let auth = fp"{home}/.codex/auth.json"
  auth.write("{\"fixture\": \"existing-chatgpt-login\"}\n")?
  for entry in [["vault", vault_source], ["codex", codex_source], ["editor", editor_source]] {
    xsh_test.write_exec(fp"{bin}/{entry[0]}", f"#!{python.display()}\n" + entry[1])?
  }
  let base: Map[Str] = {
    PATH: f"{bin}:/usr/bin:/bin", HOME: home.display(), SYNC_XSH_CACHE: xsh_cache, CODEX_HOME: f"{home}/.codex", TMPDIR: work.display(),
    GIT_CONFIG_GLOBAL: "/dev/null", GIT_CONFIG_NOSYSTEM: "1", FIXTURE_CAPTURE: f"{work}/capture.json",
    FIXTURE_EVENTS: f"{work}/events.jsonl", FIXTURE_VAULT_CALLS: f"{work}/vault.jsonl",
    FIXTURE_EDITOR_ARGS: f"{work}/editor-args.json", FIXTURE_CHILD_STOPPED: f"{work}/child-stopped",
    FIXTURE_DESCENDANT_STOPPED: f"{work}/descendant-stopped",
  }
  let init = xsh_test.exec(["/usr/bin/env", "-i", f"PATH={bin}:/usr/bin:/bin", "GIT_CONFIG_GLOBAL=/dev/null", "GIT_CONFIG_NOSYSTEM=1",
                            "git", "init", "-q", repo.display()], work)?
  xsh_test.same_int(init.err, init.code, 0)?
  let rig = Rig(work: work, repo: repo, bin: bin, home: home, auth: auth, capture: fp"{work}/capture.json", events: fp"{work}/events.jsonl",
                vault_calls: fp"{work}/vault.jsonl", editor_args: fp"{work}/editor-args.json", child_stopped: fp"{work}/child-stopped",
                descendant_stopped: fp"{work}/descendant-stopped", base: base)
  rig.events.write(success)?
  Ok(rig)
}

pure merged(rig: Rig, extra: Map[Str]) -> Map[Str] {
  var all = rig.base
  for {key, value} in extra {
    all[key] = value
  }
  all
}

pure clean_argv(rig: Rig, extra: Map[Str], argv: List[Str]) -> List[Str] {
  ["/usr/bin/env", "-i"] + [f"{key}={value}" for {key, value} in merged(rig, extra)] + argv
}

proc invoke(rig: Rig, argv: List[Str], extra: Map[Str] = {}) -> Result[xsh_test.Run, Error] {
  xsh_test.exec(clean_argv(rig, extra, ["/bin/sh", launcher.display()] + argv), rig.repo, limit: 60s)
}

# A copy of the command in which two jobs both read the ignore rules before either of them adds its own.
proc held_launcher(rig: Rig) -> Result[Path, Error] {
  let checkout = fp"{rig.work}/checkout"
  let program = "tools/api-launchers/api_job.xsh"
  let programs = [f"tools/api-launchers/{entry.name}" for entry in fs.children(fp"{source}/tools/api-launchers")? if entry.kind == "file"]
  for name in ["dotfiles/base/.local/bin/codex-api", "bootstrap/xsh-run", "bootstrap/xsh-runtime.lock", "tools/policy/policy.generated.json"] + programs {
    fp"{checkout}/{name}".parent().mkdir(parents: true)?
    fp"{source}/{name}".copy(to: fp"{checkout}/{name}")?
  }
  let text = fp"{checkout}/{program}".read_text()?
  let reading = "  let existing = if entry_kind(exclude) == \"\" { \"\" } else { exclude.read_text()? }\n"
  xsh_test.has("where the rules are read", text, reading)?
  let hold = f"  fp\"{rig.work}/read-{{process.current_pid()?}}\".write(\"\")?\n  while !p\"{rig.work}/go\".exists()? {{ time.sleep(10ms)? }}\n"
  fp"{checkout}/{program}".write(text.replace(reading, with: reading + hold))?
  Ok(fp"{checkout}/dotfiles/base/.local/bin/codex-api")
}

proc jobs_started_together_keep_the_private_ignore_rules(rig: Rig) -> Result[Unit, Error] {
  let held = held_launcher(rig)?
  let exclude = fp"{rig.repo}/.git/info/exclude"
  exclude.write("secrets.env\nnotes/")?
  let jobs = [spawn process.command_argv("/usr/bin/env", clean_argv(rig, {}, ["/bin/sh", held.display(), f"job {index}"]), cwd: rig.repo,
                                         stdout: fp"{rig.work}/out-{index}", stderr: fp"{rig.work}/err-{index}")? for index in range(2)]
  for _ in range(1000) {
    break when rig.work.glob("read-*")?.len() == 2
    time.sleep(10ms)?
  }
  xsh_test.same_int("jobs that read the rules", rig.work.glob("read-*")?.len(), 2)?
  exclude.write(exclude.read_text()? + "\nadded-meanwhile\n")?
  fp"{rig.work}/go".write("")?
  for index in range(2) {
    xsh_test.same_int(f"job {index}: {fp"{rig.work}/err-{index}".read_text()?}", xsh_test.reaped([jobs[index]], 30s)?.exit_code()?, 0)?
  }
  let rules = [line for line in exclude.read_text()?.lines() if line != ""]
  for rule in ["secrets.env", "notes/", "added-meanwhile", ".work/"] {
    xsh_test.expect(rule in rules, f"{rule} is missing from the ignore rules: {rules.join(" ")}")?
  }
  let _ = invoke(rig, ["once more"])?
  xsh_test.same_int("rules after another job", [line for line in exclude.read_text()?.lines() if line != ""].len(), rules.len())
}

proc run_guard(rig: Rig, input: Str) -> Result[xsh_test.Run, Error] {
  xsh_test.exec(clean_argv(rig, {}, ["/bin/sh", launcher.display(), "--guard-spawn"]), rig.repo, input: input, limit: 30s)
}

proc no_provider(rig: Rig) -> Result[Unit, Error] {
  xsh_test.expect(!rig.capture.exists()?, "the provider started")?
  xsh_test.expect(!fp"{rig.repo}/.work".exists()?, "a work directory was created")
}

proc captured(rig: Rig) -> Result[Capture, Error] {
  json.decode(rig.capture.read_text()?)?.require(Capture)
}

proc after(argv: List[Str], flag: Str) -> Result[Str, Error] {
  for index in range(argv.len() - 1) {
    return Ok(argv[index + 1]) when argv[index] == flag
  }
  Err(xsh_test.TestError.Failed(f"{flag} is missing from {json.encode(argv)?}"))
}

proc logs(rig: Rig, pattern: Str = "*.jsonl") -> Result[List[Path], Error] {
  rig.repo.glob(f".work/logs/{pattern}")
}

proc mode_of(location: Path) -> Result[Int, Error] {
  Ok(location.metadata()?.mode % 512)
}

proc help_and_invalid_options_do_not_touch_vault(rig: Rig) -> Result[Unit, Error] {
  for flag in ["-h", "--help"] {
    let result = invoke(rig, [flag])?
    xsh_test.same_int(f"{flag} {result.err}", result.code, 0)?
    xsh_test.has(flag, result.out, "vault set CODEX_API_KEY")?
    xsh_test.has(flag, result.out, "Maintained by Joshua Li: https://github.com/joshuarli/usr")?
    xsh_test.has(flag, result.out, "default: gpt-6.2-sol")?
    xsh_test.same(f"{flag} stderr", result.err, "")?
  }
  for argv in [["--budget", "1", "test"], ["--effort", "bogus", "test"], ["--model"], ["--model", "", "test"], ["--unknown", "test"],
               ["--model", "gpt-6.2-sol", "--model=gpt-6.3-astra", "test"], ["--effort", "low", "--effort=high", "test"],
               ["--model", "gpt-6-astra", "test"], ["--model", "openai/gpt-6.1-astra-high", "test"], ["-é", "test"], ["--effort"],
               ["-h=x"]] {
    let result = invoke(rig, argv)?
    xsh_test.same_int(f"{json.encode(argv)?} {result.err}", result.code, 2)?
  }
  xsh_test.expect(!rig.vault_calls.exists()?, "the vault was touched")?
  no_provider(rig)
}

proc api_credentials_endpoint_and_private_log(rig: Rig) -> Result[Unit, Error] {
  let before = rig.auth.read_bytes()?
  let mtime = fs.stat(rig.auth)?.mtime_ns
  var extra: Map[Str] = {}
  for name in inherited_names {
    extra[name] = "inherited-do-not-use"
  }
  let result = invoke(rig, ["Review", "the", "parser"], extra)?
  xsh_test.same_int(result.err, result.code, 0)?
  let capture = captured(rig)?
  let argv = capture.argv
  xsh_test.expect(argv[0..3] == ["--no-daemon", "exec", "--json"], "leading arguments differ")?
  xsh_test.expect(argv[argv.len() - 2..argv.len()] == ["--", "Review the parser"], "trailing arguments differ")?
  xsh_test.same("model", after(argv, "--model")?, "gpt-6.2-sol")?
  for value in ["model_reasoning_effort=\"medium\"", "model_provider=\"openai\"", "openai_base_url=\"https://api.openai.com/v1\"",
                "service_tier=\"default\"", "cli_auth_credentials_store=\"ephemeral\"",
                "agents.default_subagent_model=\"gpt-6.2-sol\"", "agents.default_subagent_reasoning_effort=\"medium\""] {
    xsh_test.expect(value in argv, f"{value} is missing from the arguments")?
  }
  xsh_test.expect("--dangerously-bypass-approvals-and-sandbox" in argv, "sandbox bypass is missing")?
  xsh_test.same("key", capture.env.get("CODEX_API_KEY")?, secret)?
  xsh_test.same("CODEX_HOME", capture.env.get("CODEX_HOME")?, f"{rig.home}/.codex")?
  xsh_test.same("stdin", capture.stdin, "")?
  xsh_test.same_int("role mode", capture.role_mode, 0o600)?
  let role = toml.decode(capture.role_contents)?.require(Map[Any])?
  xsh_test.same("role name", json.get(role, ["name"], "").require(Str)?, "default")?
  xsh_test.expect("model" not in role, "the role pins a model")?
  xsh_test.expect(!Path(capture.role_path).exists()?, "the role file was kept")?
  for name in inherited_names {
    if name != "CODEX_API_KEY" {
      xsh_test.expect(name not in capture.env, f"{name} reached the provider")?
    }
  }
  xsh_test.expect(rig.auth.read_bytes()? == before, "auth.json changed")?
  xsh_test.same_int("auth mtime", fs.stat(rig.auth)?.mtime_ns, mtime)?
  let all = logs(rig, "codex-api-*.jsonl")?
  xsh_test.same_int("logs", all.len(), 1)?
  xsh_test.expect(all[0].read_bytes()? == rig.events.read_bytes()?, "the log differs from the events")?
  xsh_test.same_int("log mode", mode_of(all[0])?, 0o600)?
  xsh_test.same_int("log directory mode", mode_of(all[0].parent())?, 0o700)?
  xsh_test.has("log path", result.err, all[0].display())?
  xsh_test.has("message", result.out, "Fixture completed.")?
  xsh_test.has("command", result.out, "command_execution")?
  xsh_test.has("input", result.out, "input_tokens=100")?
  xsh_test.has("cached", result.out, "cached_input_tokens=80")?
  xsh_test.lacks("secret", result.out + result.err + argv.join(" "), secret)?
  xsh_test.same("git status", xsh_test.exec(["git", "status", "--porcelain"], rig.repo)?.out, "")
}

proc explicit_model_effort_and_literal_prompt(rig: Rig) -> Result[Unit, Error] {
  let result = invoke(rig, ["--model=gpt-6.2-sol", "--effort=high", "--", "--help", r"$skill", r"literal ; $()"])?
  xsh_test.same_int(result.err, result.code, 0)?
  let argv = captured(rig)?.argv
  xsh_test.same("model", after(argv, "--model")?, "gpt-6.2-sol")?
  xsh_test.expect("model_reasoning_effort=\"high\"" in argv, "the effort override is missing")?
  xsh_test.same("prompt", argv[argv.len() - 1], r"--help $skill literal ; $()")
}

proc guard_role_supports_unicode_temporary_paths(rig: Rig) -> Result[Unit, Error] {
  let directory = fp"{rig.work}/temporary-🧪"
  directory.mkdir()?
  let result = invoke(rig, ["test"], {TMPDIR: directory.display()})?
  xsh_test.same_int(result.err, result.code, 0)?
  let role = Path(captured(rig)?.role_path)
  xsh_test.expect(role.starts_with(directory), f"role path {role} is outside {directory}")?
  xsh_test.expect(!role.exists()?, "the role file was kept")
}

proc spawn_guard_allows_safe_calls_and_denies_unsafe_calls(rig: Rig) -> Result[Unit, Error] {
  for arguments in ["{}", r"""{"agent_type": ""}""", r"""{"agent_type": "default"}""", r"""{"model": "gpt-6.2-sol"}""",
                    r"""{"agent_type": "default", "model": "provider/worker"}"""] {
    let result = run_guard(rig, f"""{{"tool_input": {arguments}}}""")?
    xsh_test.same_int(f"{arguments} {result.err}", result.code, 0)?
  }
  for arguments in [r"""{"model": "GPT-6.2-ASTRA"}""", r"""{"model": "provider/Gpt-6.2-Astra-high"}""", r"""{"model": "GPT-6.3-ASTRA"}""",
                    r"""{"model": "provider/Gpt-6.3-Astra-high"}""", r"""{"model": "claude-fable-latest"}""",
                    r"""{"model": "provider/gemini-4-carbon-preview"}""", r"""{"agent_type": "explorer"}""", r"""{"agent_type": []}""",
                    r"""{"model": ""}""", r"""{"model": 12}""", r"""{"model": []}"""] {
    let result = run_guard(rig, f"""{{"tool_input": {arguments}}}""")?
    xsh_test.same_int(f"{arguments} {result.err}", result.code, 2)?
    xsh_test.has(arguments, result.err, "spawn denied")?
  }
  for invalid in ["", "{", "[]", "{}", r"""{"tool_input": []}"""] {
    let result = run_guard(rig, invalid)?
    xsh_test.same_int(f"{invalid} {result.err}", result.code, 2)?
  }
  xsh_test.expect(!rig.vault_calls.exists()?, "the vault was touched")?
  no_provider(rig)
}

proc unsupported_codex_version_prevents_vault_and_provider(rig: Rig) -> Result[Unit, Error] {
  for version in ["codex-cli 0.172.0", "codex-cli 0.173.0-beta", "unknown"] {
    let result = invoke(rig, ["test"], {FIXTURE_CODEX_VERSION: version})?
    xsh_test.same_int(f"{version} {result.err}", result.code, 1)?
    xsh_test.has(version, result.err, "0.173.0+")?
    xsh_test.expect(!rig.vault_calls.exists()?, f"{version}: the vault was touched")?
    no_provider(rig)?
  }
  Ok()
}

proc unverified_spawn_hook_prevents_key_and_provider(rig: Rig) -> Result[Unit, Error] {
  for flag in ["FIXTURE_HOOK_BAD_HASH", "FIXTURE_HOOK_UNTRUSTED", "FIXTURE_HOOK_DISABLED", "FIXTURE_HOOK_MISSING", "FIXTURE_HOOK_INVALID_JSON"] {
    rig.vault_calls.remove()?
    let result = invoke(rig, ["test"], xsh_test.single(flag, "1"))?
    xsh_test.same_int(f"{flag} {result.err}", result.code, 1)?
    if rig.vault_calls.exists()? {
      for line in rig.vault_calls.read_text()?.lines() {
        xsh_test.expect(json.decode(line)?.require(List[Str])? != ["get", "CODEX_API_KEY"], f"{flag}: the key was requested")?
      }
    }
    no_provider(rig)?
  }
  Ok()
}

proc editor_composition_and_cleanup(rig: Rig) -> Result[Unit, Error] {
  let result = invoke(rig, [], {EDITOR: f"{rig.bin}/editor --wait", FIXTURE_EDITOR_PROMPT: "First line\nSecond line"})?
  xsh_test.same_int(result.err, result.code, 0)?
  let argv = captured(rig)?.argv
  xsh_test.same("prompt", argv[argv.len() - 1], "First line\nSecond line")?
  let editor = json.decode(rig.editor_args.read_text()?)?.require(List[Str])?
  xsh_test.same("editor flag", editor[0], "--wait")?
  xsh_test.expect(!Path(editor[editor.len() - 1]).exists()?, "the prompt file was kept")
}

proc editor_case(rig: Rig, argv: List[Str], extra: Map[Str]) -> Result[Unit, Error] {
  let result = invoke(rig, argv, extra)?
  xsh_test.same_int(f"{json.encode(argv)?} {result.err}", result.code, 2)?
  no_provider(rig)?
  if rig.editor_args.exists()? {
    let editor = json.decode(rig.editor_args.read_text()?)?.require(List[Str])?
    xsh_test.expect(!Path(editor[editor.len() - 1]).exists()?, "the prompt file was kept")?
  }
  Ok()
}

proc missing_empty_and_failed_editor_never_start_provider(rig: Rig) -> Result[Unit, Error] {
  editor_case(rig, [], {})?
  editor_case(rig, [""], {})?
  editor_case(rig, [], {EDITOR: f"{rig.bin}/editor"})?
  editor_case(rig, [], {EDITOR: "'unterminated"})?
  editor_case(rig, [], {EDITOR: f"{rig.bin}/editor", FIXTURE_EDITOR_EXIT: "3"})
}

proc missing_key_vault_failure_and_dirty_tree_prevent_launch(rig: Rig) -> Result[Unit, Error] {
  for extra in [xsh_test.single("FIXTURE_KEY_MISSING", "1"), xsh_test.single("FIXTURE_VAULT_EXIT", "9"), xsh_test.single("FIXTURE_GET_EXIT", "7"), xsh_test.single("FIXTURE_KEY", "")] {
    let result = invoke(rig, ["test"], extra)?
    xsh_test.expect(result.code != 0, f"{json.encode(extra)?}: expected a failure")?
    no_provider(rig)?
  }
  fp"{rig.repo}/untracked.txt".write("protect existing work")?
  let result = invoke(rig, ["test"])?
  xsh_test.same_int("dirty tree", result.code, 1)?
  xsh_test.has("stderr", result.err, "not clean")?
  no_provider(rig)
}

proc vault_unlock_retains_controlling_terminal(rig: Rig) -> Result[Unit, Error] {
  let pty = unix.open_pty()?
  defer { unix.close_fd(pty.master)? }
  let words = clean_argv(rig, {FIXTURE_REQUIRE_TTY: "1"}, ["/bin/sh", launcher.display(), "test"])
  let child = unix.spawn_with_tty(process.command_argv(words[0], words, cwd: rig.repo), pty.name)?
  unix.close_fd(pty.replica)?
  let output = xsh_test.pty_read(pty.master, "", 400)?
  xsh_test.expect(output.closed, "the launcher never closed its terminal")?
  var ended: List[xsh_test.Reaped] = []
  for _ in range(400) {
    ended = [event for event in unix.reap_child_events()? if event.pid == child.pid]
    break when ended.len() > 0
    time.sleep(25ms)?
  }
  xsh_test.same_int("reaped", ended.len(), 1)?
  xsh_test.same_int(output.text, ended[0].status.exit_code()?, 0)?
  xsh_test.has("output", output.text, "Fixture completed.")?
  xsh_test.lacks("output", output.text, secret)
}

proc failure_events_truncation_and_process_exit_cannot_look_successful(rig: Rig) -> Result[Unit, Error] {
  let cases = [
    EventCase(text: success, exit: "23", status: 23),
    EventCase(text: """{"type":"turn.failed","error":{"message":"fixture failure"}}
""", exit: "0", status: 1),
    EventCase(text: """{"type":"thread.started","thread_id":"partial"}
""", exit: "0", status: 1),
    EventCase(text: """{"type":"turn.completed","usage":{}}
{"type":"error","message":"late failure"}
""", exit: "0", status: 1),
    EventCase(text: """{"type":"turn.completed","usage":{}}
{"type":"turn.started"}
""", exit: "0", status: 1),
    EventCase(text: "not json\n", exit: "0", status: 1),
    EventCase(text: "[]\n", exit: "0", status: 1),
  ]
  for entry in cases {
    rig.events.write(entry.text)?
    let result = invoke(rig, ["test"], {FIXTURE_CODEX_EXIT: entry.exit})?
    xsh_test.same_int(f"{json.encode(entry.text)?} {result.err}", result.code, entry.status)?
    xsh_test.lacks("stderr", result.err, "Traceback")?
  }
  Ok()
}

proc usage_is_last_snapshot_and_unknown_events_are_retained(rig: Rig) -> Result[Unit, Error] {
  rig.events.write(completed + """{"type": "future.event", "value": "kept"}
{"type": "turn.completed", "usage": {"input_tokens": 150, "output_tokens": 9}}
""")?
  let result = invoke(rig, ["test"])?
  xsh_test.same_int(result.err, result.code, 0)?
  xsh_test.has("usage", result.out, "input_tokens=150")?
  xsh_test.lacks("usage", result.out, "input_tokens=250")?
  xsh_test.lacks("usage", result.out, "cached_input_tokens=0")?
  xsh_test.expect(logs(rig)?[0].read_bytes()? == rig.events.read_bytes()?, "the log differs from the events")
}

proc late_error_preserves_last_usage_snapshot(rig: Rig) -> Result[Unit, Error] {
  rig.events.write("""{"type": "turn.completed", "usage": {"input_tokens": 150, "output_tokens": 9}}
{"type": "error", "message": "late failure"}
""")?
  let result = invoke(rig, ["test"])?
  xsh_test.same_int(result.err, result.code, 1)?
  xsh_test.has("usage", result.out, "input_tokens=150")?
  xsh_test.has("usage", result.out, "output_tokens=9")
}

proc subscription_credit_restriction_is_readable_and_not_repeated(rig: Rig) -> Result[Unit, Error] {
  let message = "This organization cannot be used for Codex usage because it is enrolled in the monthly API Credits benefit with ChatGPT subscriptions."
  let api_error = json.encode({type: "error", status: 400, error: {message: message, type: "invalid_request_error", code: "codex_byok_restricted_by_api_credit_promo"}})?
  let first = json.encode({type: "error", message: api_error})?
  let second = json.encode({type: "turn.failed", error: {message: api_error}})?
  rig.events.write(first + "\n" + second + "\n")?
  let result = invoke(rig, ["test"], {FIXTURE_CODEX_EXIT: "1"})?
  xsh_test.same_int(result.err, result.code, 1)?
  xsh_test.same_int("code mentions", result.err.split("codex_byok_restricted_by_api_credit_promo").len() - 1, 1)?
  xsh_test.has("stderr", result.err, "excludes Codex")?
  xsh_test.has("stderr", result.err, "forfeits its unused promotional credits")?
  xsh_test.lacks("stderr", result.err, "\\\"type\\\"")?
  xsh_test.lacks("stdout", result.out, "\ncompleted |")?
  xsh_test.expect(logs(rig)?[0].read_bytes()? == rig.events.read_bytes()?, "the log differs from the events")
}

proc final_git_failure_is_reported_without_losing_codex_status(rig: Rig) -> Result[Unit, Error] {
  let real = process.which("git")?
  xsh_test.write_exec(fp"{rig.bin}/git", "#!/bin/sh\nprev=\nlast=\nfor arg do prev=$last; last=$arg; done\n[ \"$prev\" = status ] && [ \"$last\" = --short ] && exit 42\nexec " + real.display() + " \"$@\"\n")?
  for entry in [Restart(env: {FIXTURE_CODEX_EXIT: "0"}, status: 1), Restart(env: {FIXTURE_CODEX_EXIT: "23"}, status: 23)] {
    let result = invoke(rig, ["test"], entry.env)?
    xsh_test.same_int(result.err, result.code, entry.status)?
    xsh_test.has("stderr", result.err, "status --short")?
    xsh_test.lacks("stdout", result.out, "\ncompleted |")?
  }
  Ok()
}

proc interrupted(rig: Rig, name: Str, number: Int) -> Result[Unit, Error] {
  rig.child_stopped.remove()?
  rig.descendant_stopped.remove()?
  rig.capture.remove()?
  let output = fp"{rig.work}/job-out"
  let errors = fp"{rig.work}/job-err"
  let words = clean_argv(rig, {FIXTURE_BLOCK: "1"}, ["/bin/sh", launcher.display(), "test"])
  let child = spawn process.command_argv(words[0], words, cwd: rig.repo, stdin: p"/dev/null", stdout: output, stderr: errors)?
  defer {
    child.cancel("KILL")?
    if rig.capture.exists()? {
      let _ = process.run(process.command_argv("sh", ["sh", "-c", f"kill -KILL -- -{captured(rig)?.pid} 2>/dev/null"], accept: [0, 1, 2]))?
    }
  }
  var ready = false
  for _ in range(200) {
    if output.exists()? and "fixture-ready" in output.read_text()? {
      ready = true
      break
    }
    time.sleep(50ms)?
  }
  xsh_test.expect(ready, f"{name}: the fixture did not become ready")?
  xsh_test.send_signal(child.pid, name)?
  xsh_test.killed_by(name, xsh_test.reaped([child], 10s)?, number)?
  let stderr = errors.read_text()?
  xsh_test.has(name, stderr, "interrupted")?
  xsh_test.expect(rig.child_stopped.exists()?, f"{name}: the job process was not stopped")?
  xsh_test.expect(rig.descendant_stopped.exists()?, f"{name}: the descendant was not stopped")?
  xsh_test.lacks(name, stderr, "Traceback")?
  xsh_test.expect([entry for entry in logs(rig)? if "fixture-ready" in entry.read_text()?].len() > 0, f"{name}: no partial log")
}

proc interrupt_stops_child_and_descendant_and_keeps_partial_log(rig: Rig) -> Result[Unit, Error] {
  interrupted(rig, "INT", 2)?
  interrupted(rig, "TERM", 15)
}

proc run_case(name: Str) -> Result[Unit, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let rig = build(scratch.host_path()?)?
  match name {
    "help-and-invalid-options-do-not-touch-vault" => help_and_invalid_options_do_not_touch_vault(rig)
    "api-credentials-endpoint-and-private-log" => api_credentials_endpoint_and_private_log(rig)
    "explicit-model-effort-and-literal-prompt" => explicit_model_effort_and_literal_prompt(rig)
    "guard-role-supports-unicode-temporary-paths" => guard_role_supports_unicode_temporary_paths(rig)
    "spawn-guard-allows-safe-calls-and-denies-unsafe-calls" => spawn_guard_allows_safe_calls_and_denies_unsafe_calls(rig)
    "unsupported-codex-version-prevents-vault-and-provider" => unsupported_codex_version_prevents_vault_and_provider(rig)
    "unverified-spawn-hook-prevents-key-and-provider" => unverified_spawn_hook_prevents_key_and_provider(rig)
    "editor-composition-and-cleanup" => editor_composition_and_cleanup(rig)
    "missing-empty-and-failed-editor-never-start-provider" => missing_empty_and_failed_editor_never_start_provider(rig)
    "missing-key-vault-failure-and-dirty-tree-prevent-launch" => missing_key_vault_failure_and_dirty_tree_prevent_launch(rig)
    "vault-unlock-retains-controlling-terminal" => vault_unlock_retains_controlling_terminal(rig)
    "failure-events-truncation-and-process-exit-cannot-look-successful" => failure_events_truncation_and_process_exit_cannot_look_successful(rig)
    "usage-is-last-snapshot-and-unknown-events-are-retained" => usage_is_last_snapshot_and_unknown_events_are_retained(rig)
    "late-error-preserves-last-usage-snapshot" => late_error_preserves_last_usage_snapshot(rig)
    "subscription-credit-restriction-is-readable-and-not-repeated" => subscription_credit_restriction_is_readable_and_not_repeated(rig)
    "final-git-failure-is-reported-without-losing-codex-status" => final_git_failure_is_reported_without_losing_codex_status(rig)
    "jobs-started-together-keep-the-private-ignore-rules" => jobs_started_together_keep_the_private_ignore_rules(rig)
    "interrupt-stops-child-and-descendant-and-keeps-partial-log" => interrupt_stops_child_and_descendant_and_keeps_partial_log(rig)
    else => Err(xsh_test.TestError.Failed(f"unknown case: {name}"))
  }
}

let cases = if args.len() > 0 { args } else {[
  "help-and-invalid-options-do-not-touch-vault", "api-credentials-endpoint-and-private-log",
  "explicit-model-effort-and-literal-prompt", "guard-role-supports-unicode-temporary-paths",
  "spawn-guard-allows-safe-calls-and-denies-unsafe-calls", "unsupported-codex-version-prevents-vault-and-provider",
  "unverified-spawn-hook-prevents-key-and-provider", "editor-composition-and-cleanup",
  "missing-empty-and-failed-editor-never-start-provider", "missing-key-vault-failure-and-dirty-tree-prevent-launch",
  "vault-unlock-retains-controlling-terminal", "failure-events-truncation-and-process-exit-cannot-look-successful",
  "usage-is-last-snapshot-and-unknown-events-are-retained", "late-error-preserves-last-usage-snapshot",
  "subscription-credit-restriction-is-readable-and-not-repeated", "final-git-failure-is-reported-without-losing-codex-status",
  "interrupt-stops-child-and-descendant-and-keeps-partial-log", "jobs-started-together-keep-the-private-ignore-rules",
]}
var failures = 0
for name in cases {
  if !xsh_test.report(name, run_case(name)) { failures += 1 }
}
exit 1 when failures > 0
print f"{cases.len()} cases passed"
