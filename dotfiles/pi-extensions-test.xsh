##! Tests the extensions that Pi loads, through tools/pi/extension-host.mjs. Needs Node, which Pi itself runs on.

use xsh_test

type Exec = {command: Str, args: List[Str], timeout: Int, maxBuffer: Int, signal: Bool}
type Notice = {text: Str, kind: Str}
type Seen = {value: Any, payload: Any, model: Any, exec: List[Exec], aborts: Int, notices: List[Notice]}
type Report = {events: List[Str], steps: List[Seen]}
type Call = {toolName: Str, input: Input}
type Input = {command: Str}
type Refusal = {block: Bool, reason: Str}

let source = p".".resolve()?
const NO_EDITOR = "export GIT_EDITOR=: GIT_SEQUENCE_EDITOR=: GIT_MERGE_AUTOEDIT=no\n"

proc host(extension: Path, steps: List[Any], overlay: Map[Str] = {}) -> Result[Report, Error] {
  let ran = xsh_test.exec(["node", f"{source}/tools/pi/extension-host.mjs", extension.display()], source, overlay: overlay, input: json.encode(steps)?)?
  xsh_test.same_int(f"{extension.name()} host exit ({ran.err})", ran.code, 0)?
  json.decode(ran.out)?.require(Report)
}

proc shipped(name: Str) -> Path { source / "dotfiles/base/.pi/agent/extensions" / name }

proc same(label: Str, got: Any, want: Any) -> Result[Unit, Error] {
  xsh_test.same(label, json.encode(got)?, json.encode(want)?)
}

pure call(tool: Str, command: Str) -> Any { {event: "tool_call", payload: {toolName: tool, input: {command: command}}} }

proc disk_pressure() -> Result[Unit, Error] {
  let failures: List[Any] = [
    {code: 2, stdout: "partial", killed: false, truncated: false},
    {code: 0, stdout: "partial", killed: true, truncated: false},
    {code: 0, stdout: "partial", killed: false, truncated: true},
    {error: "missing executable"},
  ]
  let quiet: Any = {code: 0, stdout: "", killed: false, truncated: false}
  let low: Any = {code: 0, stdout: "System disk pressure: fixture\n", killed: false, truncated: false}
  var steps: List[Any] = [{event: "before_agent_start", exec: quiet, env: {USR_SCOPED_WORKER: null}}, {event: "before_agent_start", exec: low}]
  for failure in failures { steps += [{event: "before_agent_start", exec: failure}] }
  steps += [{event: "before_agent_start", exec: low, env: {USR_SCOPED_WORKER: "1"}}]
  let seen = host(shipped("disk-pressure.js"), steps, overlay: {HOME: "/fixture-home"})?
  same("disk pressure events", seen.events, ["before_agent_start"])?
  same("a healthy disk", seen.steps[0].value, null)?
  same("the command", seen.steps[0].exec, [{command: "/fixture-home/.local/bin/agent-disk-pressure", args: ["notify"], timeout: 2000, maxBuffer: 4096, signal: true}])?
  same("a low disk", seen.steps[1].value, {message: {customType: "usr-disk-pressure", content: "System disk pressure: fixture", display: false}})?
  for i in range(failures.len()) {
    same(f"failed check {i}", seen.steps[2 + i].value, null)?
    xsh_test.same_int(f"failed check {i} ran", seen.steps[2 + i].exec.len(), 1)?
  }
  same("a scoped worker", seen.steps[-1].value, null)?
  xsh_test.same_int("a scoped worker runs no check", seen.steps[-1].exec.len(), 0)
}

proc git_guard() -> Result[Unit, Error] {
  let kept = ["echo hello", "cat .git/config"]
  let prefixed = ["git commit -m message", "cd repo && git rebase main", "sudo git push"]
  let refused = ["git commit --no-verify -m skip", "git -C repo push --no-verify"]
  let steps = [call("bash", command) for command in kept + prefixed + refused] + [call("read", "git commit -m test"), {event: "tool_call", payload: {toolName: "bash"}}]
  let seen = host(shipped("git-execution-guard.js"), steps)?
  same("git guard events", seen.events, ["tool_call"])?
  for i in range(kept.len() + prefixed.len()) {
    let command = (kept + prefixed)[i]
    same(f"{command} runs", seen.steps[i].value, null)?
    let want = if i < kept.len() { command } else { NO_EDITOR + command }
    xsh_test.same(f"{command} as run", seen.steps[i].payload.require(Call)?.input.command, want)?
  }
  for i in range(refused.len()) {
    let step = seen.steps[kept.len() + prefixed.len() + i]
    let refusal = step.value.require(Refusal)?
    xsh_test.expect(refusal.block, f"{refused[i]} is refused")?
    xsh_test.has("refusal", refusal.reason, "--no-verify")?
    xsh_test.same("a refused command is left alone", step.payload.require(Call)?.input.command, refused[i])?
  }
  same("another tool", seen.steps[-2].value, null)?
  xsh_test.same("another tool's input", seen.steps[-2].payload.require(Call)?.input.command, "git commit -m test")?
  same("a call without a command", seen.steps[-1].value, null)
}

proc shell_rule(extension: Path) -> Result[Unit, Error] {
  tempdir home {
    fp"{home}/.local/bin".mkdir(parents: true)?
    let steps = [call("bash", "grep x f"), call("bash", "rg x f"), call("read", "grep x f")]
    let absent = host(extension, steps, overlay: {HOME: home.display()})?
    same("shell rule events", absent.events, ["tool_call"])?
    for step in absent.steps { same("without the hook program", step.value, null)? }
    xsh_test.write_exec(fp"{home}/.local/bin/usr-hook", r"""#!/bin/sh
[ "$1" = shellrule ] || exit 9
read -r event
case $event in *grep*) printf '%s\n' '{"hookSpecificOutput":{"permissionDecision":"deny","permissionDecisionReason":"Use rg"}}' ;; esac
""")?
    let seen = host(extension, steps, overlay: {HOME: home.display()})?
    same("a denied command", seen.steps[0].value, {block: true, reason: "Use rg"})?
    same("an allowed command", seen.steps[1].value, null)?
    same("a read", seen.steps[2].value, null)?
    xsh_test.write_exec(fp"{home}/.local/bin/usr-hook", "#!/bin/sh\nexit 1\n")?
    same("a failed hook", host(extension, steps, overlay: {HOME: home.display()})?.steps[0].value, null)?
  }
}

pure board(pi: Bool, go: Bool, devin: Bool) -> Any { {pi: pi, "opencode-go": go, devin: devin, "subagent-bridge": false} }

pure selected(config: Str, event: Str, provider: Str, payload: Any, switches: Str) -> Any {
  {event: event, payload: payload, ctx: {model: {provider: provider}, hasUI: true}, files: xsh_test.single(config, switches)}
}

# Pi reads the installed symlink; the switches are those of the checkout that it points into.
proc provider_switches() -> Result[Unit, Error] {
  tempdir scratch {
    let checkout = scratch.resolve()? / "usr"
    let extension = checkout / "dotfiles/base/.pi/agent/extensions/provider-switches.js"
    extension.parent().mkdir(parents: true)?
    shipped("provider-switches.js").copy(to: extension)?
    let installed = scratch / "provider-switches.js"
    installed.symlink(to: extension)?
    let config = f"{checkout}/harnesses.json"
    let on = json.encode(board(true, true, true))?
    let go_off = json.encode(board(true, false, true))?
    let events = ["input", "session_start", "before_agent_start", "before_provider_request", "session_before_compact", "cache_warming_decision"]
    let answers: List[Any] = [{action: "handled"}, null, null, null, {cancel: true}, {action: "stop"}]
    var steps: List[Any] = []
    for event in events { steps += [selected(config, event, "opencode-go", {}, on)] }
    for event in events { steps += [selected(config, event, "opencode-go", {}, go_off)] }
    let last = [
      selected(config, "input", "devin", {}, on),
      selected(config, "model_select", "devin", {model: {provider: "opencode-go"}}, go_off),
      selected(config, "input", "devin", {}, json.encode(board(true, true, false))?),
      selected(config, "input", "opencode-go", {}, "bad switchboard"),
      selected(config, "input", "opencode-go", {}, "{\"pi\": true}"),
      selected(config, "input", "opencode-go", {}, json.encode(board(false, true, true))?),
      selected(config, "input", "custom-provider", {}, go_off),
    ]
    let seen = host(installed, steps + last)?
    same("provider events", seen.events |> sort(), [@events, "model_select"] |> sort())?
    for i in range(events.len()) {
      same(f"{events[i]} with an enabled provider", seen.steps[i].value, null)?
      xsh_test.same_int(f"{events[i]} does not abort", seen.steps[i].aborts, 0)?
      let blocked = seen.steps[events.len() + i]
      same(f"{events[i]} with a disabled provider", blocked.value, answers[i])?
      xsh_test.same_int(f"{events[i]} aborts", blocked.aborts, 1)?
      xsh_test.has(f"{events[i]} reason", blocked.notices[0].text, "'opencode-go' is disabled")?
      xsh_test.same(f"{events[i]} notice", blocked.notices[0].kind, "error")?
    }
    let rest = seen.steps[2 * events.len()..]
    let reasons = ["'devin' is disabled", "'opencode-go' is disabled", "'devin' is disabled", "bad switchboard", "opencode-go must be a boolean", "Pi is disabled"]
    for i in range(reasons.len()) {
      xsh_test.same_int(f"{reasons[i]} aborts", rest[i].aborts, 1)?
      xsh_test.has("reason", rest[i].notices[0].text, reasons[i])?
    }
    same("the guard never substitutes a model", rest[1].model, {provider: "devin"})?
    same("a provider without a switch", rest[-1].value, null)?
    xsh_test.same_int("a provider without a switch does not abort", rest[-1].aborts, 0)?
  }
}

disk_pressure()?
git_guard()?
shell_rule(shipped("shell-rule.js"))?
shell_rule(source / "dotfiles/base/.omp/agent/extensions/shell-rule.js")?
provider_switches()?
print "pi extensions: disk pressure, Git guard, shell rule and provider switches passed"
