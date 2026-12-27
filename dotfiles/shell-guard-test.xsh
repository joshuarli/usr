use xsh_test

const MIN_CORPUS = 400
const NO_VERIFY_REASON = "Git hook bypass (--no-verify) is not allowed; fix the hook failure instead."

let source = p".".resolve()?
let fixture = fp"{source}/tools/subagent-bridge/test/shell-guard-corpus.json"
let module_path = fp"{source}/tools/subagent-bridge/src"
let xsh = applet.current_exe()?
let scratch = fs.tempdir()?
defer { let _ = scratch.close() }
let root = scratch.host_path()?

let adapter_text = r"""use shell_guard

type Outcome = {ok: Bool, value: Str?, error: Str?}

proc shell_outcome(command: Str) -> Outcome {
  match shell_guard.shell_rule(command) {
    Ok(value) => Outcome(ok: true, value: value, error: null)
    Err(failure) => Outcome(ok: false, value: null, error: failure.message)
  }
}

pure agent_outcome(command: Str) -> Outcome {
  match shell_guard.agent_command(command) {
    Ok(value) => Outcome(ok: true, value: value, error: null)
    Err(failure) => Outcome(ok: false, value: null, error: failure.message)
  }
}

proc git_outcome(command: Str) -> Outcome {
  match shell_guard.git_rule(command) {
    Ok(value) => Outcome(ok: true, value: value, error: null)
    Err(failure) => Outcome(ok: false, value: null, error: failure.message)
  }
}

if args[0] == "corpus" {
  let cases = json.decode(fp"{args[1]}".read_text()?)?.require(List[Any])?
  var shell_results: List[Outcome] = []
  var git_results: List[Outcome] = []
  for item in cases {
    let table = item.require(Map[Any])?
    let command = (table.get("command") ?? null).require(Str)?
    shell_results += [shell_outcome(command)]
    git_results += [git_outcome(command)]
  }
  print (json.encode({shell: shell_results, git: git_results})?)
} else if args[0] == "requests" {
  let items = json.decode(fp"{args[1]}".read_text()?)?.require(List[Any])?
  var outcomes: List[Outcome] = []
  for item in items {
    let table = item.require(Map[Any])?
    let command = (table.get("command") ?? null).require(Str)?
    let function = (table.get("function") ?? null).require(Str)?
    if function == "shell" {
      outcomes += [shell_outcome(command)]
    } else if function == "git" {
      outcomes += [git_outcome(command)]
    } else if function == "agent" {
      outcomes += [agent_outcome(command)]
    } else {
      eprint "unknown adapter function"
      exit 2
    }
  }
  print (json.encode(outcomes)?)
} else {
  eprint "unknown adapter mode"
  exit 2
}
"""
let adapter = fp"{root}/shell-guard-adapter.xsh"
adapter.write(adapter_text)?

proc is_file(location: Path) -> Bool {
  match fs.stat(location, follow_symlinks: true) {
    Ok(found) => found.kind == "file"
    Err(_) => false
  }
}

proc resolve_hook() -> Result[Path, Error] {
  let given = env.get("USR_HOOK_BIN") ?? ""
  if given != "" { return Ok(fp"{given}") }
  let home = env.get("HOME") ?? ""
  if home != "" {
    let installed = fp"{home}/.local/bin/usr-hook"
    if is_file(installed) { return Ok(installed) }
  }
  match process.which("usr-hook") {
    Ok(found) => Ok(found)
    Err(_) => Err(xsh_test.TestError.Failed("usr-hook is not installed; run sh sync tools usr-hook"))
  }
}

proc run_adapter(mode: Str, target: Str, home: Str, limit: Duration) -> Result[xsh_test.Run, Error] {
  let ran = xsh_test.exec([xsh.display(), adapter.display(), mode, target], source,
                          overlay: {XSH_MODULE_PATH: module_path.display(), HOME: home}, limit: limit)?
  xsh_test.same_int(f"adapter {mode} exited {ran.code}: {ran.err}", ran.code, 0)?
  Ok(ran)
}

pure item(function: Str, command: Str) -> Map[Any] {
  let row: Map[Any] = {function: function, command: command}
  row
}

proc fake_home(name: Str, script: Str) -> Result[Path, Error] {
  let home = fp"{root}/homes/{name}"
  let hook = fp"{home}/.local/bin/usr-hook"
  hook.parent().mkdir(parents: true)?
  xsh_test.write_exec(hook, script)?
  Ok(home)
}

proc bare_home(name: Str) -> Result[Path, Error] {
  let home = fp"{root}/homes/{name}"
  home.mkdir(parents: true)?
  Ok(home)
}

proc requests(name: Str, home: Str, items: List[Map[Any]]) -> Result[List[Any], Error] {
  let path = fp"{root}/requests-{name}.json"
  path.write(json.encode(items)?)?
  let ran = run_adapter("requests", path.display(), home, 60s)?
  json.decode(ran.out)?.require(List[Any])
}

proc check_actual(label: Str, raw: Any, expected: Any) -> Result[Unit, Error] {
  let outcome = raw.require(Map[Any])?
  let ok = (outcome.get("ok") ?? false).require(Bool) ?? false
  let error = (outcome.get("error") ?? null).require(Str) ?? ""
  xsh_test.expect(ok, f"{label}: returned error: {error}")?
  let value = outcome.get("value") ?? null
  xsh_test.same(label, json.encode(value)?, json.encode(expected)?)
}

proc check_error(label: Str, raw: Any) -> Result[Unit, Error] {
  let outcome = raw.require(Map[Any])?
  let ok = (outcome.get("ok") ?? false).require(Bool) ?? false
  xsh_test.expect(!ok, f"{label}: expected an error, got {json.encode(outcome)?}")?
  let error = (outcome.get("error") ?? "").require(Str) ?? ""
  xsh_test.expect(error != "", f"{label}: error message is empty")?
}

proc corpus_matches_js_decisions() -> Result[Unit, Error] {
  let loaded = json.decode(fixture.read_text()?)?.require(List[Any])?
  xsh_test.expect(loaded.len() >= MIN_CORPUS, f"corpus has {loaded.len()} commands, fewer than {MIN_CORPUS}")?
  let hook = resolve_hook()?
  let home = fp"{root}/corpus-home"
  fp"{home}/.local/bin".mkdir(parents: true)?
  fp"{home}/.local/bin/usr-hook".symlink(to: hook)?
  let ran = run_adapter("corpus", fixture.display(), home.display(), 300s)?
  let decoded = json.decode(ran.out)?.require(Map[Any])?
  let actual_shell = (decoded.get("shell") ?? null).require(List[Any])?
  let actual_git = (decoded.get("git") ?? null).require(List[Any])?
  xsh_test.same_int("shell outcomes", actual_shell.len(), loaded.len())?
  xsh_test.same_int("git outcomes", actual_git.len(), loaded.len())?
  var denied_shell = 0
  var denied_git = 0
  for index, item in loaded {
    let table = item.require(Map[Any])?
    let command = (table.get("command") ?? null).require(Str)?
    let want_shell = table.get("shell") ?? null
    let want_git = table.get("git") ?? null
    if want_shell != null { denied_shell += 1 }
    if want_git != null { denied_git += 1 }
    check_actual(f"shell[{index}] {json.encode(command)?}", actual_shell[index], want_shell)?
    check_actual(f"git[{index}] {json.encode(command)?}", actual_git[index], want_git)?
  }
  xsh_test.expect(denied_shell > 0, "corpus has no shell denials")?
  xsh_test.expect(denied_git > 0, "corpus has no git denials")
}

proc git_rule_matches_git_execution_guard() -> Result[Unit, Error] {
  let home = bare_home("git-contract")?
  let commands = ["echo hello", "cat .git/config", "git commit -m message", "cd repo && git rebase main",
                  "git commit --no-verify -m skip", "git -C repo push --no-verify", "git commit --no-verify", "git status"]
  let got = requests("git-contract", home.display(), [item("git", command) for command in commands])?
  check_actual("echo hello", got[0], null)?
  check_actual("cat .git/config", got[1], null)?
  check_actual("git commit -m message", got[2], null)?
  check_actual("cd repo && git rebase main", got[3], null)?
  check_actual("git commit --no-verify -m skip", got[4], NO_VERIFY_REASON)?
  check_actual("git -C repo push --no-verify", got[5], NO_VERIFY_REASON)?
  check_actual("git commit --no-verify", got[6], NO_VERIFY_REASON)?
  check_actual("git status", got[7], null)
}

pure emulated(command: Str) -> Str {
  "__usr_agent_cmd='" + command.replace("'", with: "'\\''") + r"""'; if [ -n "${ZSH_VERSION-}" ]; then emulate sh -c "unset __usr_agent_cmd; $__usr_agent_cmd"; else eval "unset __usr_agent_cmd; $__usr_agent_cmd"; fi"""
}

proc agent_command_sees_through_sh_emulation() -> Result[Unit, Error] {
  let home = bare_home("emulation")?
  let bypass = "git commit --no-verify -m 'skip'"
  let given = ["git status", " git status ", emulated("git commit -m 'fix: x'"), emulated(bypass), emulated(emulated(bypass)), emulated("git status") + "; " + bypass, "__usr_agent_cmd='x"]
  let got = requests("emulation", home.display(), [item("agent", command) for command in given])?
  check_actual("a plain command", got[0], "git status")?
  check_actual("a padded command", got[1], "git status")?
  check_actual("an emulated command", got[2], "git commit -m 'fix: x'")?
  check_actual("an emulated hook bypass", got[3], bypass)?
  check_actual("a doubly emulated hook bypass", got[4], bypass)?
  check_error("a command after the wrapper", got[5])?
  check_error("an unfinished wrapper", got[6])
}

proc shell_rule_returns_the_hook_deny_reason() -> Result[Unit, Error] {
  let script = r"""#!/bin/sh
read -r event
case $event in *grep*) printf '%s\n' '{"hookSpecificOutput":{"permissionDecision":"deny","permissionDecisionReason":"Use rg"}}' ;; esac
"""
  let home = fake_home("deny-grep", script)?
  let got = requests("deny-grep", home.display(), [item("shell", "grep x f"), item("shell", "rg x f")])?
  check_actual("deny grep", got[0], "Use rg")?
  check_actual("allow rg", got[1], null)
}

proc missing_hook_allows_the_command() -> Result[Unit, Error] {
  let home = bare_home("missing")?
  let got = requests("missing", home.display(), [item("shell", "grep x f"), item("shell", "grep x")])?
  check_actual("missing hook grep x f", got[0], null)?
  check_actual("missing hook grep x", got[1], null)
}

proc empty_home_uses_a_relative_missing_hook() -> Result[Unit, Error] {
  let path = fp"{root}/requests-empty-home.json"
  path.write(json.encode([item("shell", "grep x f")])?)?
  let ran = run_adapter("requests", path.display(), "", 60s)?
  let got = json.decode(ran.out)?.require(List[Any])?
  check_actual("empty home", got[0], null)
}

proc non_deny_and_empty_hook_outputs_allow() -> Result[Unit, Error] {
  let allow = fake_home("allow", r"""#!/bin/sh
cat >/dev/null
""")?
  let got_allow = requests("allow", allow.display(), [item("shell", "grep x f")])?
  check_actual("empty output", got_allow[0], null)?
  let spaced = fake_home("whitespace", "#!/bin/sh\ncat >/dev/null\nprintf '%s' ' \t\n\u{00a0}\u{2028}\u{feff}'\n")?
  let got_spaced = requests("whitespace", spaced.display(), [item("shell", "grep x f")])?
  check_actual("unicode whitespace output", got_spaced[0], null)?
  let allowed = fake_home("allow-decision", r"""#!/bin/sh
cat >/dev/null
printf '%s\n' '{"hookSpecificOutput":{"permissionDecision":"allow","permissionDecisionReason":"no"}}'
""")?
  let got_allowed = requests("allow-decision", allowed.display(), [item("shell", "grep x f")])?
  check_actual("allow decision", got_allowed[0], null)?
  let array = fake_home("array", r"""#!/bin/sh
cat >/dev/null
printf '%s\n' '[]'
""")?
  let got_array = requests("array", array.display(), [item("shell", "grep x f")])?
  check_actual("array output", got_array[0], null)
}

proc nonzero_hook_exit_allows_the_command() -> Result[Unit, Error] {
  let script = r"""#!/bin/sh
cat >/dev/null
printf '%s\n' '{"hookSpecificOutput":{"permissionDecision":"deny","permissionDecisionReason":"blocked"}}'
exit 1
"""
  let home = fake_home("nonzero", script)?
  let got = requests("nonzero", home.display(), [item("shell", "grep x f")])?
  check_actual("nonzero hook", got[0], null)
}

proc malformed_hook_outputs_are_errors() -> Result[Unit, Error] {
  let invalid = fake_home("invalid-json", r"""#!/bin/sh
cat >/dev/null
printf '%s' 'not-json'
""")?
  let got_invalid = requests("invalid-json", invalid.display(), [item("shell", "grep x f")])?
  check_error("invalid json", got_invalid[0])?
  let null_hook = fake_home("null-json", r"""#!/bin/sh
cat >/dev/null
printf '%s\n' 'null'
""")?
  let got_null = requests("null-json", null_hook.display(), [item("shell", "grep x f")])?
  check_error("null json", got_null[0])?
  let numeric = fake_home("non-string-reason", r"""#!/bin/sh
cat >/dev/null
printf '%s\n' '{"hookSpecificOutput":{"permissionDecision":"deny","permissionDecisionReason":7}}'
""")?
  let got_numeric = requests("non-string-reason", numeric.display(), [item("shell", "grep x f")])?
  check_error("non-string reason", got_numeric[0])
}

proc deny_reason_preserves_empty_and_missing_values() -> Result[Unit, Error] {
  let empty = fake_home("empty-reason", r"""#!/bin/sh
cat >/dev/null
printf '%s\n' '{"hookSpecificOutput":{"permissionDecision":"deny","permissionDecisionReason":""}}'
""")?
  let got_empty = requests("empty-reason", empty.display(), [item("shell", "grep x f")])?
  check_actual("empty deny reason", got_empty[0], "")?
  let missing = fake_home("missing-reason", r"""#!/bin/sh
cat >/dev/null
printf '%s\n' '{"hookSpecificOutput":{"permissionDecision":"deny"}}'
""")?
  let got_missing = requests("missing-reason", missing.display(), [item("shell", "grep x f")])?
  check_actual("missing deny reason", got_missing[0], null)
}

proc hook_input_is_the_javascript_event_json() -> Result[Unit, Error] {
  let log = fp"{root}/hook-event.json"
  let script = "#!/bin/sh\ncat > \"" + log.display() + "\"\nprintf '%s\\n' '{\"hookSpecificOutput\":{\"permissionDecision\":\"deny\",\"permissionDecisionReason\":\"logged\"}}'\n"
  let home = fake_home("event", script)?
  let command = "echo \"tab\there\"\nnext\\line\u{00a0}é"
  let got = requests("event", home.display(), [item("shell", command)])?
  check_actual("event hook", got[0], "logged")?
  let raw = log.read_text()?
  let expected = "{\"tool_name\":\"bash\",\"tool_input\":{\"command\":\"echo \\\"tab\\there\\\"\\nnext\\\\line\u{00a0}é\"}}"
  xsh_test.same("event bytes", raw, expected)?
  let decoded = json.decode(raw)?.require(Map[Any])?
  let input = (decoded.get("tool_input") ?? null).require(Map[Any])?
  xsh_test.same("event tool_name", (decoded.get("tool_name") ?? "").require(Str) ?? "", "bash")?
  xsh_test.same("event command", (input.get("command") ?? "").require(Str) ?? "", command)
}

proc timed_out_hook_allows_and_the_child_stops() -> Result[Unit, Error] {
  let pidfile = fp"{root}/timeout-hook.pid"
  let script = "#!/bin/sh\ncat >/dev/null\necho $$ > \"" + pidfile.display() + "\"\nsleep 30\n"
  let home = fake_home("timeout", script)?
  let got = requests("timeout", home.display(), [item("shell", "grep x f")])?
  check_actual("timeout hook", got[0], null)?
  let pid_text = pidfile.read_text()?.trim()
  xsh_test.expect(pid_text != "", "timeout hook wrote no pid")?
  let pid = pid_text.parse_int()?
  let alive = xsh_test.exec(["sh", "-c", f"kill -0 {pid} 2>/dev/null"], source)?
  xsh_test.expect(alive.code != 0, f"timed-out hook process {pid} still runs")
}

type Case = {name: Str, check: proc() -> Result[Unit, Error]}
let cases: List[Case] = [
  {name: "corpus-matches-js-decisions", check: corpus_matches_js_decisions},
  {name: "git-rule-matches-git-execution-guard", check: git_rule_matches_git_execution_guard},
  {name: "agent-command-sees-through-sh-emulation", check: agent_command_sees_through_sh_emulation},
  {name: "shell-rule-returns-the-hook-deny-reason", check: shell_rule_returns_the_hook_deny_reason},
  {name: "missing-hook-allows-the-command", check: missing_hook_allows_the_command},
  {name: "empty-home-uses-a-relative-missing-hook", check: empty_home_uses_a_relative_missing_hook},
  {name: "non-deny-and-empty-hook-outputs-allow", check: non_deny_and_empty_hook_outputs_allow},
  {name: "nonzero-hook-exit-allows-the-command", check: nonzero_hook_exit_allows_the_command},
  {name: "malformed-hook-outputs-are-errors", check: malformed_hook_outputs_are_errors},
  {name: "deny-reason-preserves-empty-and-missing-values", check: deny_reason_preserves_empty_and_missing_values},
  {name: "hook-input-is-the-javascript-event-json", check: hook_input_is_the_javascript_event_json},
  {name: "timed-out-hook-allows-and-the-child-stops", check: timed_out_hook_allows_and_the_child_stops},
]

var failures = 0
for entry in cases {
  if !xsh_test.report(entry.name, entry.check()) { failures += 1 }
}
exit 1 when failures > 0
print f"{cases.len()} cases passed"
