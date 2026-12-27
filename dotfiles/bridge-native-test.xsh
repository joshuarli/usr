##! The whole life of a bridge worker on a host without a JavaScript runtime: every command that could start one is a trap.

use bridge_checkout
use bridge_lab
use xsh_test

const TRAPS = ["node", "nodejs", "bun", "bunx", "npm", "npx", "deno", "tsx", "tsrs"]
const CASES = ["codex-works-without-javascript", "fx-works-without-javascript", "only-pi-reaches-the-trap"]
const ROUTES: Map[List[Str]] = {codex: ["codex", "codex-bridge-worker"], fx: ["fx", "fx-worker", "opencode-go"]}
const DONE: Map[Str] = {codex: "say 'proof\\nACCEPTANCE: met'", fx: "end-turn"}

let source = p".".resolve()?
let scratch = fs.tempdir()?
defer { scratch.close()? }
let temp = scratch.host_path()?.resolve()?

proc new_lab(name: Str, runner: Str) -> Result[bridge_lab.Lab, Error] {
  let lab = bridge_lab.create(source, temp, name)?
  (lab.checkout / "tools/subagent-bridge/node_modules").rename(to: lab.root / "pi")?
  for name in TRAPS { xsh_test.write_exec(lab.root / ".local/bin" / name, f"#!/bin/sh\necho \"${{0##*/}} $*\" >>'{lab.root}/trapped'\nexit 97\n")? }
  bridge_lab.routes(lab, ROUTES[runner])?
  bridge_lab.step(lab, runner, DONE[runner])?
  bridge_lab.step(lab, runner, "hold", turn: 1)?
  Ok(lab)
}

# Asks a tool server started for this one call.
proc tool(lab: bridge_lab.Lab, name: Str, given: Map[Any]) -> Result[Any, Error] {
  let messages: List[Any] = [
    {jsonrpc: "2.0", id: 1, method: "initialize", params: {protocolVersion: "2026-06-18", capabilities: {}, clientInfo: {name: "test", version: "1"}}},
    {jsonrpc: "2.0", id: 2, method: "tools/list", params: {}},
    {jsonrpc: "2.0", id: 3, method: "tools/call", params: {name, arguments: given}},
  ]
  let ran = bridge_lab.run_bridge(lab, ["mcp"], input: [json.encode(message)? for message in messages].join("\n") + "\n")?
  xsh_test.same_int(f"mcp {name}: {ran.err}", ran.code, 0)?
  for line in ran.out.lines() {
    let answer = json.decode(line)?.require(Map[Any])?
    if (answer.get("id") ?? null) == 3 {
      xsh_test.lacks(name, line, "\"isError\":true")?
      return json.decode(bridge_lab.at(answer, ["result", "content", 0, "text"]))
    }
  }
  Err(xsh_test.TestError.Failed(f"no answer from {name}: {ran.out}{ran.err}"))
}

proc journey(runner: Str) -> Result[Unit, Error] {
  let lab = new_lab(runner, runner)?
  let policy = xsh_test.exec([bridge_checkout.launcher(source), "policy"], lab.root, overlay: bridge_lab.environment(lab)?, drop: bridge_lab.hidden())?
  xsh_test.same_int(f"policy: {policy.err}", policy.code, 0)?
  let checked = tool(lab, "worker_model_check", {cwd: lab.repository.display(), tier: "worker"})?
  xsh_test.has("the routes", json.encode(checked)?, runner)?
  let words = bridge_lab.start_words(lab, lab.work, scope: {attempt_limit: 2})?
  let begun = tool(lab, "worker_start", {
    cwd: lab.work.display(), title: "Lane", tier: "worker", brief: "build the thing", scope: json.read(fp"{words[4]}")?,
  })?
  bridge_lab.shows("the admission", begun, {status: "admitted", backend: runner})?
  let id = bridge_lab.at(begun, ["session_id"])
  let held = bridge_lab.written(lab, f"{runner}.1.pid")?.trim()
  bridge_lab.shows("a running worker", bridge_lab.status(lab, id)?, {state: "running", backend: runner})?
  let steered = bridge_lab.ask(lab, bridge_lab.about(lab, "steer", id, text: "look here")?)?
  bridge_lab.shows("the steer", steered, {status: "steered", steers: "1"})?
  bridge_lab.shows("the end", bridge_lab.ended(lab, id)?, {state: "succeeded", acceptance_claim: "met", steers: "1", head_unchanged: "true"})?
  xsh_test.expect(!bridge_lab.alive(held)?, "the steered turn still runs")?
  let watched = bridge_lab.run_bridge(lab, ["watch", lab.repository.display(), id])?
  xsh_test.same_int(f"watch: {watched.err}", watched.code, 0)?
  xsh_test.same("the session", bridge_lab.at(bridge_lab.ask(lab, ["inspect", lab.repository.display(), id])?, ["execution_state"]), "succeeded")?
  xsh_test.has("the campaign", json.encode(bridge_lab.ask(lab, ["campaign", "list", "--json", lab.repository.display()])?)?, id)?
  let _ = bridge_lab.ask(lab, bridge_lab.about(lab, "resume", id, text: "fix the edge case")?)?
  bridge_lab.shows("the correction", bridge_lab.ended(lab, id)?, {state: "succeeded"})?
  xsh_test.expect(!bridge_lab.leased(lab)?, "an ended worker keeps its worktree")?
  bridge_lab.step(lab, runner, "hold")?
  let last = bridge_lab.start(lab)?
  let pid = bridge_lab.written(lab, f"{runner}.4.pid")?.trim()
  bridge_lab.shows("the cancellation", bridge_lab.ask(lab, bridge_lab.about(lab, "cancel", last)?)?, {interrupted: "true"})?
  let _ = bridge_lab.ended(lab, last)?
  xsh_test.expect(!bridge_lab.alive(pid)? and !bridge_lab.leased(lab)?, "a cancelled worker or its lease is left")?
  let lane = bridge_lab.run_bridge(lab, ["scope-check", lab.work.display(), words[4]])?
  xsh_test.same_int(f"scope-check: {lane.out}{lane.err}", lane.code, 0)?
  let guarded = bridge_lab.run_bridge(lab, ["claude-agent-guard"], input: json.encode({tool_name: "Agent", tool_input: {model: "opus", prompt: "x"}})?)?
  xsh_test.same_int(f"the agent guard: {guarded.err}", guarded.code, 0)?
  xsh_test.same("the JavaScript commands that ran", (lab.root / "trapped").read_text() ?? "", "")
}

# A trap that nothing could reach would prove nothing.
proc trapped() -> Result[Unit, Error] {
  let lab = new_lab("trapped", "codex")?
  bridge_lab.routes(lab, ["opencode-go"])?
  bridge_lab.serve(lab, ["opencode-go"])?
  bridge_lab.refuses(lab, "a Pi route without Pi", bridge_lab.start_words(lab, lab.work)?, "No enabled route could take the worker")?
  (lab.root / "pi").rename(to: lab.checkout / "tools/subagent-bridge/node_modules")?
  bridge_lab.shows("a Pi route on a trap", bridge_lab.ended(lab, bridge_lab.start(lab)?)?, {state: "failed", backend: "pi"})?
  xsh_test.has("the trap", (lab.root / "trapped").read_text()?, "node ")
}

proc run_case(name: Str) -> Result[Unit, Error] {
  match name {
    "codex-works-without-javascript" => journey("codex")
    "fx-works-without-javascript" => journey("fx")
    "only-pi-reaches-the-trap" => trapped()
    else => Err(xsh_test.TestError.Failed(f"unknown case: {name}"))
  }
}

let given = if args.len() > 0 { args } else { CASES }
var failures = 0
for name in given {
  if !xsh_test.report(name, run_case(name)) { failures += 1 }
}
exit 1 when failures > 0
print f"{given.len()} cases passed"
