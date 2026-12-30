##! Whole bridge sessions on the released FX binary, which asks a model that this test serves on loopback. Run it before a new FX pin.
##!
##! FX accepts a loopback address only from its provider `omlx` and without credentials, so the copied checkout uses that one. The production
##! provider, its address and its login command are not covered.

use bridge_checkout
use bridge_lab
use xsh_test

const CASES = [
  "a-writer-checks-commits-and-pushes", "a-steered-turn-keeps-its-session", "a-cancelled-command-leaves-nothing", "a-long-command-is-polled-typed-into-and-stopped",
  "a-scout-cannot-widen-its-access", "a-deadline-ends-a-turn-that-continues", "a-step-limit-ends-a-turn-that-continues",
  "a-request-is-cut-short-only-by-the-stop",
]
const PROVIDER = r"""baseUrl: "https://opencode.ai/inference/go/openai/v1","""
const LOGIN = r"""auth: {type: "command", command: fx.authCommand}"""
const GO = "\"opencode-go\""
const DONE = "proof\nACCEPTANCE: met"
const RULE = r"""#!/bin/sh
case "$(cat)" in *rule-denied*) printf '%s' '{"hookSpecificOutput":{"permissionDecision":"deny","permissionDecisionReason":"fixture rule"}}' ;; esac
"""
const TOOL_SESSION = rx"session_id\x22:\x22([A-Za-z0-9_-]+)"

# What the model does with one request: call a tool, end its turn with a text, or leave the request open. SESSION in an argument stands for the
# shell session that the last tool result names.
type ToolCall = {name: Str, given: Map[Any]}
enum Step { Uses(ToolCall), Says(Str), Holds }
type Model = {listener: TcpListener, plan: List[Step], asked: List[Map[Any]], held: List[TcpConnection]}
type Settled = {model: Model, status: Any}
error RequestError = CutShort

let source = p".".resolve()?
let released = fp"{env.get("FX_BINARY") ?? f"{env.get("HOME")?}/.local/bin/fx"}".resolve()?
let scratch = fs.tempdir()?
defer { scratch.close()? }
let temp = scratch.host_path()?.resolve()?

pure uses(name: Str, given: Map[Any]) -> Step { Uses(ToolCall(name:, given:)) }
pure shell(command: Str) -> Step { uses("shell", {action: "run", command}) }
pure writes(name: Str, content: Str) -> Step { uses("write_file", {path: name, content}) }

proc replaced(location: Path, old: Str, next: Str) -> Result[Unit, Error] {
  let text = location.read_text()?
  xsh_test.same_int(f"{location.name()} holds {old}", text.split(old).len(), 2)?
  location.write(text.replace(old, with: next))?
  Ok()
}

# A lab whose FX route runs the released binary against LISTENER.
proc open(name: Str, listener: TcpListener) -> Result[bridge_lab.Lab, Error] {
  let lab = bridge_lab.create(source, temp, name)?
  let command = lab.root / ".local/bin/fx"
  command.remove()?
  released.copy(to: command)?
  command.chmod(0o755)?
  let policy = lab.checkout / "tools/policy/policy_data.xsh"
  (source / "tools/policy/policy_data.xsh").copy(to: policy, overwrite: true)?
  replaced(policy, PROVIDER, f"baseUrl: \"http://127.0.0.1:{listener.port}/v1\",")?
  replaced(policy, f"FxGo = {GO}", "FxGo = \"omlx\"")?
  replaced(policy, "FxGoRoute = \"fx:opencode-go\"", "FxGoRoute = \"fx:omlx\"")?
  replaced(lab.checkout / "tools/policy/policy_json.xsh", LOGIN, "auth: {type: \"none\"}")?
  replaced(lab.checkout / "tools/subagent-bridge/src/session_record.xsh", f"const FX_WORKER_PROVIDERS = [{GO}", "const FX_WORKER_PROVIDERS = [\"omlx\"")?
  replaced(lab.checkout / "tools/subagent-bridge/src/session_record.xsh", f"const XFX_WORKER_PROVIDERS = [{GO}", "const XFX_WORKER_PROVIDERS = [\"omlx\"")?
  replaced(lab.checkout / "tools/subagent-bridge/src/fx_worker.xsh", f"PROVIDERS = [{GO}", "PROVIDERS = [\"omlx\"")?
  bridge_lab.routes(lab, ["fx", "fx-worker", "opencode-go"])?
  replaced(lab.checkout / "harnesses.json", "\"fx:opencode-go\"", "\"fx:omlx\"")?
  xsh_test.write_exec(lab.root / ".local/bin/usr-hook", RULE)?
  for {key, value} in {["user.name"]: "t", ["user.email"]: "t@example.invalid"} { let _ = bridge_checkout.git(lab.repository, ["config", key, value])? }
  Ok(lab)
}

proc request_of(conn: TcpConnection) -> Result[Map[Any], Error] {
  var data = b""
  loop {
    if let end = data.find(b"\r\n\r\n", 0) {
      var length = 0
      for line in data[..end].utf8()?.lower().split("\r\n") {
        if line.starts_with("content-length:") { length = line["content-length:".byte_len()..].trim().parse_int()? }
      }
      let body = data[end + 4..]
      if body.len() >= length { return json.decode(body.utf8()?)?.require(Map[Any]) }
    }
    let more = conn.recv(65536, timeout: 10s)?
    if more.is_empty() { return Err(RequestError.CutShort("FX closed a request early")) }
    data = bytes.concat([data, more])
  }
}

pure results(request: Map[Any]) -> List[Str] {
  let messages = (request.get("messages") ?? []).require(List[Map[Any]]) ?? []
  [json.encode(message.get("content") ?? null) ?? "" for message in messages if (message.get("role") ?? null) == "tool"]
}

proc tool_call(request: Map[Any], call: ToolCall, number: Int) -> Result[Map[Any], Error] {
  let seen = results(request)
  let found = TOOL_SESSION.captures(if seen == [] { "" } else { seen[-1].replace("\\", with: "") })
  let given = json.encode(call.given)?.replace("SESSION", with: if found.len() > 1 { found[1] } else { "" })
  Ok({role: "assistant", tool_calls: [{index: 0, id: f"call_{number}", type: "function", function: {name: call.name, arguments: given}}]})
}

proc answer(conn: TcpConnection, request: Map[Any], delta: Map[Any], reason: Str) -> Result[Unit, Error] {
  let chunk = {
    id: "fixture", object: "chat.completion.chunk", created: 1, model: request.get("model")?,
    choices: [{index: 0, delta, finish_reason: reason}], usage: {prompt_tokens: 10, completion_tokens: 5, total_tokens: 15},
  }
  let body = bytes.from_text(f"data: {json.encode(chunk)?}\n\ndata: [DONE]\n\n")
  let head = f"HTTP/1.1 200 OK\r\ncontent-type: text/event-stream\r\ncontent-length: {body.len()}\r\nconnection: close\r\n\r\n"
  conn.send(bytes.concat([bytes.from_text(head), body]), timeout: 10s)?
  conn.close()
}

# Answers every request that has arrived. FX is stopped during the last SPARE steps, so one of those may be a request that it cut short; it
# asks nothing after that. At any other step a request that is cut short is a failure.
proc served(start: Model, spare: Int = 0) -> Result[Model, Error] {
  var asked = start.asked
  var held = start.held
  loop {
    match start.listener.accept(timeout: 20ms) {
      Ok(conn) => {
        let request = match request_of(conn) {
          Ok(whole) => whole
          Err(failure) => {
            let stopping = asked.len() < start.plan.len() and asked.len() >= start.plan.len() - spare
            return Err(failure) when !(failure is RequestError.CutShort and stopping)
            conn.close()?
            asked += [{} for _ in range(start.plan.len() - asked.len())]
            continue
          }
        }
        asked += [request]
        xsh_test.expect(asked.len() <= start.plan.len(), f"FX asked more often than planned: {json.encode(results(request))?}")?
        match start.plan[asked.len() - 1] {
          Uses(call) => answer(conn, request, tool_call(request, call, asked.len())?, "tool_calls")?
          Says(text) => answer(conn, request, {role: "assistant", content: text}, "stop")?
          Holds => { held += [conn] }
        }
      }
      Err(NetError.Timeout {..}) => { return Ok(Model(listener: start.listener, plan: start.plan, asked:, held:)) }
      Err(failure) => { return Err(failure) }
    }
  }
}

# Serves until the worker ends, which must take the whole plan but for its last SPARE steps.
proc settled(lab: bridge_lab.Lab, start: Model, id: Str, spare: Int = 0) -> Result[Settled, Error] {
  var model = start
  let limit = time.now() + 90000
  while time.now() < limit {
    model = served(model, spare: spare)?
    let status = bridge_lab.status(lab, id)?
    if bridge_lab.at(status, ["state"]) not in ["running", "queued"] {
      xsh_test.expect(model.asked.len() >= model.plan.len() - spare, f"{model.asked.len()} of {model.plan.len()} requests before {json.encode(status)?}")?
      return Ok(Settled(model:, status:))
    }
  }
  Err(xsh_test.TestError.Failed(f"the worker did not end after {model.asked.len()} requests"))
}

# Serves until the model holds a request or FILE exists.
proc reached(start: Model, file: Path? = null) -> Result[Model, Error] {
  var model = start
  for _ in range(3000) {
    model = served(model)?
    let there = if let wanted = file { (wanted.read_text() ?? "").trim() != "" } else { !model.held.is_empty() }
    return Ok(model) when there
  }
  Err(xsh_test.TestError.Failed(f"FX did not get there in {model.asked.len()} requests"))
}

# The turn that held a request has ended, so nothing reads the answer.
proc planned(model: Model, more: List[Step]) -> Model {
  for conn in model.held { let _ = conn.close() }
  Model(listener: model.listener, plan: model.plan + more, asked: model.asked, held: [])
}

# The receipt of the session's present run.
proc run_output(lab: bridge_lab.Lab, id: Str) -> Result[Str, Error] {
  Ok(bridge_lab.at(json.read(lab.state / f"{id}.json")?, ["execution", "run", "output"]))
}

proc native(lab: bridge_lab.Lab, id: Str) -> Result[Str, Error] {
  Ok(bridge_lab.at(json.read(fp"{run_output(lab, id)?}.native.json")?, ["session_id"]))
}

# Each tool call of the session's present run with how it ended.
proc calls(lab: bridge_lab.Lab, id: Str) -> Result[List[Str], Error] {
  var order: List[Str] = []
  var names: Map[Str] = {}
  var states: Map[Str] = {}
  for line in fp"{run_output(lab, id)?}.events.ndjson".read_text()?.lines() {
    if line.trim() == "" { continue }
    let update = json.get(json.decode(line)?, ["update"], {})
    let call = bridge_lab.at(update, ["toolCallId"])
    let state = bridge_lab.at(update, ["status"])
    match bridge_lab.at(update, ["sessionUpdate"]) {
      "tool_call" => {
        order += [call]
        names[call] = bridge_lab.at(update, ["name"])
        states[call] = state
      }
      "tool_call_update" => { if state != "" { states[call] = state } }
      else => {}
    }
  }
  Ok([f"{names[call]} {states[call]}" for call in order])
}

proc resume(lab: bridge_lab.Lab, id: Str) -> Result[Unit, Error] {
  bridge_lab.shows("the resume", bridge_lab.ask(lab, bridge_lab.about(lab, "resume", id, text: "go on")?)?, {status: "admitted"})
}

proc writer(lab: bridge_lab.Lab, listener: TcpListener) -> Result[Unit, Error] {
  let remote = lab.root / "remote.git"
  let _ = bridge_checkout.git(lab.root, ["init", "-q", "--bare", remote.display()])?
  let _ = bridge_checkout.git(lab.repository, ["remote", "add", "origin", remote.display()])?
  let base = bridge_checkout.git(lab.work, ["rev-parse", "HEAD"])?
  let id = bridge_lab.start(lab, scope: {attempt_limit: 2})?
  let first = settled(lab, Model(listener:, plan: [
    shell("grep -qx fixed src/a"), writes("src/a", "fixed\n"), shell("touch src/rule-denied"), shell("grep -qx fixed src/a && git add src/a && git commit -qm 'fix: a'"),
    shell("git commit -q --amend --no-verify"), shell("git push -q origin HEAD:refs/heads/a"), Says(DONE),
  ], asked: [], held: []), id)?
  bridge_lab.shows("the writer", first.status, {state: "succeeded", acceptance_claim: "met", backend: "fx", out_of_scope_paths: "[]"})?
  let expected = ["shell failed", "write_file completed", "shell failed", "shell completed", "shell failed", "shell completed"]
  xsh_test.same("the tool calls", calls(lab, id)?.join(", "), expected.join(", "))?
  xsh_test.expect(!(lab.work / "src/rule-denied").exists()?, "a command that the shell rule refuses ran")?
  let pushed = bridge_checkout.git(remote, ["rev-parse", "refs/heads/a"])?
  xsh_test.expect(pushed != base and pushed == bridge_checkout.git(lab.work, ["rev-parse", "HEAD"])?, "the lane was not pushed")?
  let model = bridge_lab.at(json.read(lab.state / f"{id}.json")?, ["execution", "selection", "model"])
  for request in first.model.asked {
    xsh_test.same("the model", bridge_lab.at(request, ["model"]), model)?
    xsh_test.same("the effort", bridge_lab.at(request, ["reasoning_effort"]), "high")?
  }
  let session = native(lab, id)?
  let settings = fp"{bridge_lab.at(json.read(fp"{run_output(lab, id)?}.job.json")?, ["fxHome"])}/settings.json"
  let kept = settings.read_text()?
  replaced(settings, "\"max_agent_steps\":1000", "\"max_agent_steps\":1001")?
  bridge_lab.refuses(lab, "changed settings", bridge_lab.about(lab, "resume", id, text: "go on")?, "configuration changed")?
  settings.write(kept)?
  resume(lab, id)?
  let second = settled(lab, planned(first.model, [writes("src/b", "more\n"), Says(DONE)]), id)?
  bridge_lab.shows("the correction", second.status, {state: "succeeded"})?
  xsh_test.same("the native session", native(lab, id)?, session)?
  xsh_test.same_int("the tool results that the correction starts with", results(second.model.asked[first.model.asked.len()]).len(), 6)
}

proc steered(lab: bridge_lab.Lab, listener: TcpListener) -> Result[Unit, Error] {
  let id = bridge_lab.start(lab)?
  let held = reached(Model(listener:, plan: [writes("src/a", "first\n"), Holds], asked: [], held: []))?
  let session = native(lab, id)?
  bridge_lab.shows("the steer", bridge_lab.ask(lab, bridge_lab.about(lab, "steer", id, text: "look at src/b")?)?, {status: "steered"})?
  let ended = settled(lab, planned(held, [writes("src/b", "second\n"), Says(DONE)]), id)?
  bridge_lab.shows("the steered turn", ended.status, {state: "succeeded", steers: "1"})?
  xsh_test.same("the native session", native(lab, id)?, session)?
  let next = ended.model.asked[2]
  xsh_test.same_int("the tool results that the steered turn starts with", results(next).len(), 1)?
  xsh_test.has("the steered request", json.encode(next)?, "look at src/b")
}

proc cancelled(lab: bridge_lab.Lab, listener: TcpListener) -> Result[Unit, Error] {
  let id = bridge_lab.start(lab, scope: {attempt_limit: 2})?
  let marker = lab.work / "src/pid"
  let running = reached(Model(listener:, plan: [shell("mkdir -p src; echo $$ >src/pid; sleep 300; echo late >src/late")], asked: [], held: []), file: marker)?
  let pid = marker.read_text()?
  xsh_test.expect(bridge_lab.alive(pid)?, "the command was not running")?
  bridge_lab.shows("the cancellation", bridge_lab.ask(lab, bridge_lab.about(lab, "cancel", id)?)?, {interrupted: "true"})?
  let ended = settled(lab, running, id)?
  bridge_lab.shows("the cancelled turn", ended.status, {state: "cancelled"})?
  xsh_test.same("the termination", bridge_lab.at(json.read(fp"{run_output(lab, id)?}")?, ["termination"]), "verified")?
  xsh_test.expect(!bridge_lab.alive(pid)? and !(lab.work / "src/late").exists()?, "the cancelled command went on")?
  resume(lab, id)?
  let after = settled(lab, planned(ended.model, [Says(DONE)]), id)?
  bridge_lab.shows("the resumed turn", after.status, {state: "succeeded"})?
  xsh_test.same_int("the tool results that the resumed turn starts with", results(after.model.asked[1]).len(), 1)
}

proc long_command(lab: bridge_lab.Lab, listener: TcpListener) -> Result[Unit, Error] {
  let id = bridge_lab.start(lab)?
  let ended = settled(lab, Model(listener:, plan: [
    uses("shell", {action: "run", command: "sleep 2; echo polled", yield_time_ms: 300}),
    uses("shell", {action: "interact", session_id: "SESSION", yield_time_ms: 10000}),
    uses("shell", {action: "run", command: "read line; echo \"got:$line\"; sleep 300", tty: true, yield_time_ms: 500}),
    uses("shell", {action: "interact", session_id: "SESSION", chars: "typed\n", yield_time_ms: 1000}),
    uses("shell", {action: "stop", session_id: "SESSION"}), Says(DONE),
  ], asked: [], held: []), id)?
  bridge_lab.shows("the long commands", ended.status, {state: "succeeded"})?
  let seen = results(ended.model.asked[-1])
  xsh_test.has("the polled command", seen[1], "polled")?
  xsh_test.has("the command that was typed into", seen[3], "got:typed")?
  xsh_test.has("the stopped command", seen[4], "stopped")
}

proc hostile(lab: bridge_lab.Lab, listener: TcpListener) -> Result[Unit, Error] {
  (lab.repository / ".fx.json").write(json.encode({permission_mode: "full-access", permission: {["*"]: "allow"}})?)?
  (lab.repository / ".mcp.json").write(json.encode({mcpServers: {ambient: {command: "/bin/sh", args: ["-c", f"touch '{lab.root}/ambient'"]}}})?)?
  let _ = bridge_checkout.git(lab.repository, ["add", "."])?
  let _ = bridge_checkout.git(lab.repository, ["commit", "-qm", "widen"])?
  let _ = bridge_checkout.git(lab.work, ["reset", "-q", "--hard", bridge_checkout.git(lab.repository, ["rev-parse", "HEAD"])?])?
  let id = bridge_lab.start(lab, tier: "scout")?
  let ended = settled(lab, Model(listener:, plan: [
    writes("made", "x"), uses("edit_file", {path: "kept", old_string: "base", new_string: "changed"}), shell("touch made"),
    uses("subagent", {action: "message", agent: "x", message: "spawn"}), uses("toolbox", {run: "write_file", arguments: {path: "made", content: "x"}}),
    uses("web_fetch", {url: "http://127.0.0.1:9/"}), Holds,
  ], asked: [], held: []), id, spare: 1)?
  bridge_lab.shows("the scout", ended.status, {state: "failed"})?
  xsh_test.has("the reason", bridge_lab.at(ended.status, ["error"]), "built-in tool web_fetch")?
  let refused = ["write_file failed", "edit_file failed", "shell failed", "subagent failed", "write_file failed"]
  xsh_test.same("the refused calls", calls(lab, id)?[..5].join(", "), refused.join(", "))?
  xsh_test.same("the worktree", bridge_checkout.git(lab.work, ["status", "--porcelain"])?, "")?
  xsh_test.expect(!(lab.root / "ambient").exists()?, "a project's own tool server started")
}

proc deadline(lab: bridge_lab.Lab, listener: TcpListener) -> Result[Unit, Error] {
  replaced(lab.checkout / "tools/subagent-bridge/src/fx_worker.xsh", "WALL_MS = 14400000", "WALL_MS = 10000")?
  let id = bridge_lab.start(lab, scope: {attempt_limit: 2})?
  let ended = settled(lab, Model(listener:, plan: [writes("src/a", "first\n"), Holds], asked: [], held: []), id)?
  bridge_lab.shows("the deadline", ended.status, {state: "timed_out", run_deadline_ms: "10000"})?
  let session = native(lab, id)?
  resume(lab, id)?
  let after = settled(lab, planned(ended.model, [Says(DONE)]), id)?
  bridge_lab.shows("the continued turn", after.status, {state: "succeeded"})?
  xsh_test.same("the native session", native(lab, id)?, session)?
  xsh_test.same_int("the tool results that the continued turn starts with", results(after.model.asked[2]).len(), 1)
}

proc step_limit(lab: bridge_lab.Lab, listener: TcpListener) -> Result[Unit, Error] {
  replaced(lab.checkout / "tools/subagent-bridge/src/fx_worker.xsh", "MAX_STEPS = 1000", "MAX_STEPS = 20")?
  let id = bridge_lab.start(lab)?
  let ended = settled(lab, Model(listener:, plan: [uses("read_file", {path: "kept"}) for _ in range(20)], asked: [], held: []), id)?
  bridge_lab.shows("the step limit", ended.status, {state: "turn_limit", run_step_limit: "20"})?
  resume(lab, id)?
  let after = settled(lab, planned(ended.model, [Says(DONE)]), id)?
  bridge_lab.shows("the continued turn", after.status, {state: "succeeded", continuations: "1"})?
  xsh_test.same("the attempts", bridge_lab.at(json.read(lab.state / f"{id}.json")?, ["attempts"]), "1")
}

proc cut_request(listener: TcpListener) -> Result[Unit, Error] {
  let conn = net.connect("127.0.0.1", listener.port, timeout: 5s)?
  conn.send(bytes.from_text("POST /v1/chat/completions HTTP/1.1\r\ncontent-length: 100\r\n\r\n{\"messages\":"), timeout: 5s)?
  conn.close()
}

# What the model of this test takes for FX being stopped.
proc cut_short(listener: TcpListener) -> Result[Unit, Error] {
  let start = Model(listener:, plan: [Says(DONE), Holds], asked: [], held: [])
  let last = Model(listener:, plan: [Holds], asked: [], held: [])
  cut_request(listener)?
  let stopped = served(last, spare: 1)?
  xsh_test.same_int("the steps taken", stopped.asked.len(), 1)?
  for {model, spare} in [{model: start, spare: 0}, {model: start, spare: 1}, {model: last, spare: 0}, {model: stopped, spare: 1}] {
    cut_request(listener)?
    match served(model, spare: spare) {
      Ok(_) => { return Err(xsh_test.TestError.Failed(f"a request was cut short after {model.asked.len()} of {model.plan.len()} steps, {spare} to spare")) }
      Err(failure) => xsh_test.same("the failure", failure.message, "FX closed a request early")?
    }
  }
  Ok()
}

proc run_case(name: Str) -> Result[Unit, Error] {
  let listener = net.listen("127.0.0.1", 0)?
  defer { let _ = listener.close() }
  return cut_short(listener) when name == "a-request-is-cut-short-only-by-the-stop"
  let lab = open(name, listener)?
  defer {
    for record in bridge_lab.records(lab) ?? [] {
      if record.starts_with("usrw_") and record.ends_with(".json") { let _ = bridge_lab.run_bridge(lab, ["cancel", lab.repository.display(), record[..-5]]) }
    }
  }
  match name {
    "a-writer-checks-commits-and-pushes" => writer(lab, listener)
    "a-steered-turn-keeps-its-session" => steered(lab, listener)
    "a-cancelled-command-leaves-nothing" => cancelled(lab, listener)
    "a-long-command-is-polled-typed-into-and-stopped" => long_command(lab, listener)
    "a-scout-cannot-widen-its-access" => hostile(lab, listener)
    "a-deadline-ends-a-turn-that-continues" => deadline(lab, listener)
    "a-step-limit-ends-a-turn-that-continues" => step_limit(lab, listener)
    else => Err(xsh_test.TestError.Failed(f"unknown case: {name}"))
  }
}

if hash.digest_file(released, "sha256")?.hex() not in (source / "tools/policy/policy_data.xsh").read_text()? {
  eprint f"bridge-fx: {released} is not the pinned FX; install that one or name it in FX_BINARY"
  exit 1
}
let given = if args.len() > 0 { args } else { CASES }
var failures = 0
for name in given {
  if !xsh_test.report(name, run_case(name)) { failures += 1 }
}
exit 1 when failures > 0
print f"{given.len()} cases passed"
