##! Starting, resuming, steering and stopping Pi workers from a copied checkout, with a fake Node that stands in for the Pi SDK process.

use bridge_checkout
use bridge_pi
use xsh_test

type Lab = {root: Path, checkout: Path, work: Path, state: Path}

const CASES = [
  "a-worker-runs-and-resumes", "a-worker-gets-only-its-providers-key", "only-approved-pins-with-credentials-are-available", "without-pi-nothing-is-available",
  "a-steer-waits-for-its-receipt", "a-steer-needs-a-running-worker", "cancel-ends-detached-children", "cancel-needs-a-proven-process",
  "a-recorded-survivor-is-ended-later", "an-interrupted-start-may-be-live", "a-foreign-record-is-refused", "a-session-file-elsewhere-is-refused",
]
const PROBE = r"""use lane_git
use pi_run
use pi_worker
use process_table
use session_record

type Given = {cwd: Str, provider: Str, model: Str, effort: Str, read_only: Bool, text: Str, wait_ms: Int}

let given = json.decode(args[1])?.require(Given)?
let target = session_record.Target(executor: .Pi, provider: given.provider, model: given.model, effort: given.effort, runtime: null)
let id = if args.len() > 2 { args[2] } else { "" }

proc act() -> Result[Str, Error] {
  match args[0] {
    "start" => pi_worker.start(pi_worker.Request(lane: lane_git.worker_lane(given.cwd)?, title: "Lane", target:, read_only: given.read_only, prompt: given.text), null)
    "resume" => {
      pi_worker.preflight_resume(given.cwd, id, target)?
      pi_worker.resume(given.cwd, id, target, given.text, null)?
      Ok("resumed")
    }
    "status" => {
      let status = pi_run.status(given.cwd, id, target, null)?
      Ok(f"{status.state} {status.text ?? "-"}")
    }
    "steer" => {
      let receipt = pi_worker.steer(given.cwd, id, target, given.text, time.now() + given.wait_ms)?
      Ok(f"{receipt.accepted} {receipt.request_id} {json.encode(receipt.answer)?}")
    }
    "receipt" => {
      let took = pi_worker.steer_receipt(lane_git.worker_lane(given.cwd)?.state_directory, id, given.text)
      Ok(if took == null { "none" } else { f"{took}" })
    }
    "cancel" => Ok(f"{pi_worker.cancel(given.cwd, id, target)?}")
    "began" => Ok(process_table.start_time(given.text.parse_int()?) ?? "")
    "live" => Ok(f"{pi_worker.may_be_live(lane_git.worker_lane(given.cwd)?.state_directory, given.cwd)?}")
    "available" => {
      let asked = [session_record.Target(executor: .Pi, provider: word.split(" ")[0], model: word.split(" ")[1], effort: word.split(" ")[2], runtime: null)
                   for word in given.text.split(",")]
      Ok([f"{answer}" for answer in pi_worker.available(asked)].join(" "))
    }
    else => exit 2
  }
}

match act() {
  Ok(said) => print (said)
  Err(failure) => print f"refused{if failure is pi_worker.WorkerError.Uncertain { " uncertain" } else { "" }}: {failure.message}"
}
"""
const FAKE = r"""printf '%s\n' "$setup" >"$here/setup"
env >"$here/env"
if [ "$(cat "$here/mode")" = elsewhere ]; then ready /etc/one.jsonl; else ready; fi
begin_run
printf '%s\n' "$dispatched" >"$here/dispatched"
admit
case $(cat "$here/mode") in
  finish|elsewhere) finish true '"done\nACCEPTANCE: met"' null ;;
  tree)
    stubborn='trap "" TERM; echo $$ >"$1"; while :; do sleep 1; done'
    if command -v setsid >/dev/null; then setsid sh -c "$stubborn" sh "$here/child" & else set -m; sh -c "$stubborn" sh "$here/child" & fi ;;
  answer) take_steer; answer '{"delivery":"now"}' ;;
  reject) take_steer; refuse "no such run" ;;
esac
while take; do :; done
"""
const GO = "deepseek-v4.1-flash"
const CHECKPOINT = "deepseek/deepseek-v4.1-flash-1214"
const ROUTER_KEY = "sk-or-v1-fixture"

let source = p".".resolve()?
let scratch = fs.tempdir()?
defer { scratch.close()? }
let temp = scratch.host_path()?.resolve()?

proc put(lab: Lab, name: Str, text: Str) -> Result[Unit, Error] {
  (lab.root / name).write(text)?
  Ok()
}

proc new_lab(name: Str) -> Result[Lab, Error] {
  let root = temp / name
  let repository = root / "repository"
  let lab = Lab(root:, checkout: root / "checkout", work: repository / ".work/wt/a", state: repository / ".work/worker-bridge")
  for directory in [lab.checkout, repository, root / ".local/bin"] { directory.mkdir(parents: true)? }
  bridge_checkout.install(source, lab.checkout)?
  bridge_pi.install(source, root)?
  bridge_pi.logins(root, {"opencode-go": "go-fixture"})?
  let package = lab.checkout / "tools/subagent-bridge/node_modules/@earendil-works/pi-coding-agent"
  package.mkdir(parents: true)?
  (package / "package.json").write("{}")?
  xsh_test.write_exec(root / ".local/bin/node", f"#!/bin/sh\nhere='{root}'\n" + bridge_pi.FAKE + FAKE)?
  for tool in ["vault", "opencode"] { xsh_test.write_exec(root / ".local/bin" / tool, "#!/bin/sh\nexit 1\n")? }
  let _ = bridge_checkout.git(repository, ["init", "-q", "."])?
  (repository / ".gitignore").write(".work/\n")?
  let _ = bridge_checkout.git(repository, ["add", "."])?
  let _ = bridge_checkout.git(repository, ["commit", "-qm", "init"])?
  let _ = bridge_checkout.git(repository, ["worktree", "add", "-qb", "lane", lab.work.display()])?
  lab.state.mkdir(parents: true)?
  (root / "probe.xsh").write(PROBE)?
  put(lab, "mode", "finish")?
  Ok(lab)
}

proc probe(lab: Lab, operation: Str, text: Str = "", id: Str = "", given: Map[Any] = {}, changes: Map[Str] = {}) -> Result[Str, Error] {
  var request: Map[Any] = {cwd: lab.work.display(), provider: "opencode-go", model: GO, effort: "high", read_only: false, text, wait_ms: 5000}
  for {key, value} in given { request[key] = value }
  var overlay: Map[Str] = {
    HOME: lab.root.display(), PATH: f"{lab.root}/.local/bin:/usr/bin:/bin:{env.get("PATH")?}", USR_ADMISSION: "off",
    XSH_MODULE_PATH: f"{lab.checkout}/tools/subagent-bridge/src:{lab.checkout}/tools/policy",
  }
  for {key, value} in changes { overlay[key] = value }
  let words = [applet.current_exe()?.display(), f"{lab.root}/probe.xsh", operation, json.encode(request)?]
  let secrets = ["OPENROUTER_API_KEY", "VERCEL_TOKEN_PASS_API_KEY", "AI_GATEWAY_API_KEY", "OPENCODE_API_KEY"]
  let done = xsh_test.exec(if id == "" { words } else { [@words, id] }, lab.work, overlay:, drop: [name for name in [@bridge_checkout.MARKERS, @secrets] if name not in changes])?
  xsh_test.same_int(f"{operation}: {done.err}", done.code, 0)?
  Ok(done.out.trim())
}

proc started(lab: Lab, mode: Str, given: Map[Any] = {}, changes: Map[Str] = {}) -> Result[Str, Error] {
  put(lab, "mode", mode)?
  let id = probe(lab, "start", text: "do work", given:, changes:)?
  xsh_test.expect(id.starts_with("ses_"), id)?
  Ok(id)
}

proc record(lab: Lab, id: Str) -> Result[Map[Any], Error] {
  json.read(lab.state / f"{id}.pi.json")?.require(Map[Any])
}

proc at(value: Any, place: List[Any]) -> Str {
  json.get(value, place, null).require(Str) ?? ""
}

proc ended(lab: Lab, id: Str, given: Map[Any] = {}) -> Result[Str, Error] {
  for _ in range(200) {
    let status = probe(lab, "status", id:, given:)?
    return Ok(status) when !status.starts_with("running")
    time.sleep(20ms)?
  }
  Err(xsh_test.TestError.Failed("the worker did not end"))
}

proc written(location: Path) -> Result[Str, Error] {
  for _ in range(500) {
    let text = (location.read_text() ?? "").trim()
    return Ok(text) when text != ""
    time.sleep(20ms)?
  }
  Err(xsh_test.TestError.Failed(f"{location} did not appear"))
}

proc alive(pid: Str) -> Result[Bool, Error] {
  let wanted = pid.parse_int()?
  Ok(process.list()? |> any { |entry| entry.pid == wanted and !entry.status.starts_with("Z") })
}

proc refuses(label: Str, said: Str, reason: Str) -> Result[Unit, Error] {
  xsh_test.expect(said.starts_with("refused"), f"{label}: {said}")?
  xsh_test.has(label, said, reason)
}

proc runs() -> Result[Unit, Error] {
  let lab = new_lab("runs")?
  let id = started(lab, "finish")?
  xsh_test.same("the end", ended(lab, id)?, "succeeded done\nACCEPTANCE: met")?
  let job = json.read(lab.root / "dispatched")?
  xsh_test.same("the prompt", at(job, ["params", "task"]), "do work")?
  xsh_test.same("the worktree", at(job, ["params", "cwd"]), lab.work.display())?
  xsh_test.same("a new run", at(job, ["method"]), "spawn")?
  let ran = record(lab, id)?["run"].require(Map[Any])?
  for name in ["output", "errors", "control", "receipts"] {
    let mode = fs.stat(fp"{ran[name].require(Str)?}")?.mode.bit_and(0o777)
    xsh_test.expect(name == "output" or mode == 0o600, f"{name} has mode {mode}")?
  }
  put(lab, "mode", "hold")?
  xsh_test.same("the resume", probe(lab, "resume", text: "fix it", id:)?, "resumed")?
  xsh_test.same("the running state", probe(lab, "status", id:)?, "running -")?
  refuses("an overlapping resume", probe(lab, "resume", text: "more", id:)?, "Worker is running")?
  for _ in range(500) {
    break when at(json.read(lab.root / "dispatched") ?? null, ["method"]) == "resume"
    time.sleep(20ms)?
  }
  let continued = json.read(lab.root / "dispatched")?
  xsh_test.same("the native run", at(continued, ["params", "id"]), "run-1")?
  xsh_test.same("the feedback", at(continued, ["params", "message"]), "Parent feedback (same scope and write boundaries):\nfix it")?
  xsh_test.same("the session", at(json.read(lab.root / "setup")?, ["priorSessionFile"]), f"{lab.state}/pi-sessions/one.jsonl")?
  xsh_test.same("the stop", probe(lab, "cancel", id:)?, "true")
}

proc keys() -> Result[Unit, Error] {
  let lab = new_lab("keys")?
  let changes: Map[Str] = {VERCEL_TOKEN_PASS_API_KEY: "token-pass-fixture", USR_BRIDGE_PARENT_ID: "parent"}
  let gateway: Map[Any] = {provider: "vercel-ai-gateway", model: CHECKPOINT}
  let id = started(lab, "finish", given: gateway, changes:)?
  xsh_test.same("gateway completion", ended(lab, id, given: gateway)?, "succeeded done\nACCEPTANCE: met")?
  let variables = written(lab.root / "env")?.lines()
  for line in ["AI_GATEWAY_API_KEY=token-pass-fixture", "PI_OFFLINE=1", "PI_SUBAGENT_MAX_DEPTH=2", "USR_SCOPED_WORKER=1", "USR_BRIDGE_PI_AGENT=token-pass-worker"] {
    xsh_test.expect(line in variables, f"missing {line}")?
  }
  for name in ["OPENROUTER_API_KEY=", "OPENCODE_API_KEY=", "USR_BRIDGE_PARENT_ID=", "XSH_MODULE_PATH="] {
    xsh_test.expect(!(variables |> any { |line| line.starts_with(name) }), f"unexpected {name}")?
  }
  for entry in fs.children(lab.state)? {
    continue when entry.kind != "file"
    xsh_test.lacks(entry.name, entry.path.read_text()?, "token-pass-fixture")?
  }
  refuses("a missing key", probe(lab, "start", text: "x", given: {provider: "vercel-ai-gateway", model: CHECKPOINT})?, "No credentials")
}

proc availability() -> Result[Unit, Error] {
  let lab = new_lab("availability")?
  let all = [f"opencode-go {GO} high", f"opencode-go {GO} medium", f"vercel-ai-gateway {CHECKPOINT} max", f"openrouter {CHECKPOINT} max", "devin swe high"].join(",")
  let changes: Map[Str] = {VERCEL_TOKEN_PASS_API_KEY: "token-pass-fixture", OPENROUTER_API_KEY: ROUTER_KEY}
  xsh_test.same("every key", probe(lab, "available", text: all, changes:)?, "true false true true false")?
  xsh_test.same("without keys", probe(lab, "available", text: all)?, "true false false false false")?
  bridge_pi.logins(lab.root, {})?
  xsh_test.same("without a login", probe(lab, "available", text: all)?, "false false false false false")?
  xsh_test.same("with a key", probe(lab, "available", text: all, changes: {OPENCODE_API_KEY: "go-fixture"})?, "true false false false false")?
  bridge_pi.logins(lab.root, {"vercel-ai-gateway": "metered-fixture"})?
  xsh_test.same("another gateway login", probe(lab, "available", text: all, changes:)?, "false false false true false")?
  bridge_pi.logins(lab.root, {"vercel-ai-gateway": "token-pass-fixture"})?
  xsh_test.same("the same gateway login", probe(lab, "available", text: all, changes:)?, "false false true true false")?
  let models = lab.root / ".pi/agent/models.json"
  let approved = json.read(models)?
  models.write(json.encode(json.set(approved, ["providers", "vercel-ai-gateway", "baseUrl"], "https://example.invalid")?)?)?
  xsh_test.same("another gateway endpoint", probe(lab, "available", text: all, changes:)?, "false false false true false")?
  models.write("not json")?
  xsh_test.same("damaged definitions", probe(lab, "available", text: all, changes:)?, "false false false true false")?
  models.write(json.encode(approved)?)?
  let worker = lab.root / ".pi/agent/agents/token-pass-worker.md"
  worker.write(worker.read_text()?.replace("maxSubagentDepth: 2", with: "maxSubagentDepth: 3"))?
  xsh_test.same("a changed agent", probe(lab, "available", text: all, changes:)?, "false false false true false")
}

proc absent() -> Result[Unit, Error] {
  let lab = new_lab("absent")?
  (lab.checkout / "tools/subagent-bridge/node_modules").remove()?
  xsh_test.same("without Pi", probe(lab, "available", text: f"opencode-go {GO} high")?, "false")
}

proc steered() -> Result[Unit, Error] {
  let lab = new_lab("steered")?
  let taking = started(lab, "answer")?
  let said = probe(lab, "steer", text: "look here", id: taking)?
  xsh_test.expect(said.starts_with("true ") and said.ends_with(r"""{"delivery":"now"}"""), said)?
  let sent = fp"{record(lab, taking)?["run"].require(Map[Any])?["control"].require(Str)?}".read_text()?
  xsh_test.has("the note", sent, "PARENT STEERING (same scope and write boundaries):\\nlook here")?
  xsh_test.same("the stop", probe(lab, "cancel", id: taking)?, "true")?
  let refusing = started(lab, "reject")?
  refuses("a rejected steer", probe(lab, "steer", text: "x", id: refusing)?, "rejected steer: no such run")?
  xsh_test.same("the stop", probe(lab, "cancel", id: refusing)?, "true")?
  let silent = started(lab, "hold")?
  let late = probe(lab, "steer", text: "x", id: silent, given: {wait_ms: 200})?
  xsh_test.expect(late.starts_with("false ") and "pending" in late, late)?
  let request = late.split(" ")[1]
  xsh_test.same("no receipt", probe(lab, "receipt", text: request, id: silent)?, "none")?
  let receipts = fp"{record(lab, silent)?["run"].require(Map[Any])?["receipts"].require(Str)?}"
  receipts.write(json.encode({id: request, ok: true})? + "\n")?
  xsh_test.same("a late receipt", probe(lab, "receipt", text: request, id: silent)?, "true")?
  xsh_test.same("the stop", probe(lab, "cancel", id: silent)?, "true")
}

proc unsteerable() -> Result[Unit, Error] {
  let lab = new_lab("unsteerable")?
  let id = started(lab, "finish")?
  let _ = ended(lab, id)?
  refuses("an ended worker", probe(lab, "steer", text: "x", id:)?, "not running")
}

proc tree() -> Result[Unit, Error] {
  let lab = new_lab("tree")?
  let id = started(lab, "tree")?
  let child = written(lab.root / "child")?
  let host = record(lab, id)?["run"].require(Map[Any])?["pid"].require(Int)?
  xsh_test.same("the cancellation", probe(lab, "cancel", id:)?, "true")?
  xsh_test.expect(!alive(child)?, "the detached child survived")?
  xsh_test.expect(!alive(f"{host}")?, "the worker survived")?
  xsh_test.expect("tree" not in record(lab, id)?["run"].require(Map[Any])?, "an ended tree stayed recorded")?
  xsh_test.same("a second cancellation", probe(lab, "cancel", id:)?, "false")
}

proc rewritten(lab: Lab, id: Str, name: Str, value: Any) -> Result[Unit, Error] {
  let current = record(lab, id)?
  (lab.state / f"{id}.pi.json").write(json.encode(json.set(current, ["run", name], value)?)?)?
  Ok()
}

proc unproven() -> Result[Unit, Error] {
  let lab = new_lab("unproven")?
  let id = started(lab, "tree")?
  let child = written(lab.root / "child")?
  let began = record(lab, id)?["run"].require(Map[Any])?["proc_start"]
  rewritten(lab, id, "proc_start", "another start")?
  xsh_test.same("a reused PID", probe(lab, "cancel", id:)?, "false")?
  xsh_test.expect(alive(child)?, "an unproven process was signalled")?
  rewritten(lab, id, "proc_start", began)?
  xsh_test.same("the proven run", probe(lab, "cancel", id:)?, "true")
}

proc survivor() -> Result[Unit, Error] {
  let lab = new_lab("survivor")?
  let id = started(lab, "tree")?
  let child = written(lab.root / "child")?
  let host = record(lab, id)?["run"].require(Map[Any])?["pid"].require(Int)?
  let began = probe(lab, "began", text: child)?
  xsh_test.expect(began != "", "the child's start time is unknown")?
  rewritten(lab, id, "tree", [{pid: child.parse_int()?, proc_start: began}])?
  let _ = process.kill(host, signal: "KILL")?
  for _ in range(200) {
    break when !alive(f"{host}")?
    time.sleep(10ms)?
  }
  xsh_test.same("while the survivor runs", probe(lab, "status", id:)?, "running -")?
  xsh_test.same("the cancellation", probe(lab, "cancel", id:)?, "true")?
  xsh_test.expect(!alive(child)?, "the survivor was not ended")
}

proc interrupted() -> Result[Unit, Error] {
  let lab = new_lab("interrupted")?
  (lab.state / "pi-sessions").write("")?
  let said = probe(lab, "start", text: "x")?
  xsh_test.expect(said.starts_with("refused uncertain: Pi session ses_"), said)?
  xsh_test.same("a refused start", probe(lab, "live")?, "false")?
  let id = said.split(" ")[4]
  let current = record(lab, id)?
  (lab.state / f"{id}.pi.json").write(json.encode(current.set("admitting", true))?)?
  xsh_test.same("a start cut off", probe(lab, "live")?, "true")?
  xsh_test.same("its state", probe(lab, "status", id:)?, "blocked_transition -")
}

proc foreign() -> Result[Unit, Error] {
  let lab = new_lab("foreign")?
  let id = started(lab, "finish")?
  let _ = ended(lab, id)?
  for operation in ["resume", "steer", "cancel"] {
    refuses(operation, probe(lab, operation, text: "x", id:, given: {effort: "max"})?, "model mismatch")?
    refuses(operation, probe(lab, operation, text: "x", id:, given: {cwd: (lab.root / "repository").display()})?, "Refusing the primary worktree")?
    refuses(operation, probe(lab, operation, text: "x", id: "../x")?, "Invalid Pi session ID")?
  }
}

proc elsewhere() -> Result[Unit, Error] {
  let lab = new_lab("elsewhere")?
  let id = started(lab, "elsewhere")?
  xsh_test.same("the end", ended(lab, id)?, "succeeded done\nACCEPTANCE: met")?
  refuses("the resume", probe(lab, "resume", text: "x", id:)?, "outside the owned state directory")
}

proc run_case(name: Str) -> Result[Unit, Error] {
  match name {
    "a-worker-runs-and-resumes" => runs()
    "a-worker-gets-only-its-providers-key" => keys()
    "only-approved-pins-with-credentials-are-available" => availability()
    "without-pi-nothing-is-available" => absent()
    "a-steer-waits-for-its-receipt" => steered()
    "a-steer-needs-a-running-worker" => unsteerable()
    "cancel-ends-detached-children" => tree()
    "cancel-needs-a-proven-process" => unproven()
    "a-recorded-survivor-is-ended-later" => survivor()
    "an-interrupted-start-may-be-live" => interrupted()
    "a-foreign-record-is-refused" => foreign()
    "a-session-file-elsewhere-is-refused" => elsewhere()
    else => Err(xsh_test.TestError.Failed(f"unknown case: {name}"))
  }
}

let cases = if args.len() > 0 { args } else { CASES }
var failures = 0
for name in cases {
  if !xsh_test.report(name, run_case(name)) { failures += 1 }
}
exit 1 when failures > 0
print f"{cases.len()} cases passed"
