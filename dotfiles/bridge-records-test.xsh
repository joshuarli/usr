##! What the bridge says about session, FX and Pi records with any one member missing or of another shape. "record" rewrites the expectations.

use bridge_checkout
use xsh_test

type Lane = {root: Path, cwd: Path, directory: Path, base: Str}
type Damage = {label: Str, path: List[Any], junk: Any}

const CASES = ["session-records", "codex-runs", "fx-runs-over-cli", "fx-runs-over-acp", "pi-sessions", "pi-questions"]
const EXPECTED = "tools/subagent-bridge/test/session-records-expected.json"
const CODEX_PIN = {model: "gpt-6.1-terra", effort: "high"}
const PI_MODEL = {providerID: "opencode-go", id: "deepseek-v4.1-flash", variant: "high"}
const FX_PIN = {model: "fx-model", effort: "high", provider: "opencode-go", runtimeVersion: "0.0.20"}
const GATEWAY_PIN = {model: "fx-model", effort: "high", provider: "gateway", runtimeVersion: "0.0.20"}
const REMOVED = "(removed)"
let JUNK: List[Any] = [REMOVED, null, 0, -1, "", " ", "x", [], {}]
const STARTED = "2026-11-09T00:00:00.000Z"
# What changes from run to run, or names the host.
const VOLATILE = ["observed_at", "id", "base_revision", "head", "last_activity", "pid", "tool"]
const LONG_TEXT = 200
const SESSION_ID = rx"usrw_[0-9a-f-]{36}"

let source = p".".resolve()?
let scratch = fs.tempdir()?
defer { scratch.close()? }
let temp = scratch.host_path()?.resolve()?
let checkout = fp"{temp}/checkout"
# Git runs here for the damaged session whose worktree path is empty, and its answer must not depend on TMPDIR.
let _ = bridge_checkout.git(temp, ["init", "-q"])?
var serial = 0

proc uuid() -> Str {
  serial += 1
  f"00000000-0000-4000-8000-{f"000000000000{serial}"[-12..]}"
}

proc new_lane(name: Str) -> Result[Lane, Error] {
  let root = fp"{temp}/{name}"
  root.mkdir()?
  let _ = bridge_checkout.git(root, ["init", "-q"])?
  fp"{root}/README".write("original\n")?
  let _ = bridge_checkout.git(root, ["add", "README"])?
  let _ = bridge_checkout.git(root, ["commit", "-qm", "init"])?
  fp"{root}/.git/info/exclude".write("/.work/\n")?
  let cwd = fp"{root}/.work/wt/a"
  cwd.parent().mkdir()?
  let _ = bridge_checkout.git(root, ["worktree", "add", "-qb", "lane-a", cwd.display()])?
  let directory = fp"{root}/.work/worker-bridge"
  directory.mkdir()?
  Ok(Lane(root:, cwd:, directory:, base: bridge_checkout.git(cwd, ["rev-parse", "HEAD"])?))
}

proc gone() -> Result[Int, Error] {
  let child = spawn process.command_argv("true", ["true"])?
  let _ = xsh_test.reaped([child], 10s)?
  Ok(child.pid)
}

# The kernel's start time of a process as session records hold it.
proc started_at(pid: Int) -> Result[Str, Error] {
  if p"/proc/self/stat".exists()? { return Ok(fp"/proc/{pid}/stat".read_text()?.split(")")[-1].fields()[19]) }
  Ok(xsh_test.exec(["ps", "-o", "lstart=", "-p", f"{pid}"], p"/")?.out.trim())
}

pure repeated(text: Str, times: Int) -> Str {
  bytes.from_text(text).repeat(times).decode_lossy()
}

proc plain(value: Any) -> Result[Any, Error] {
  json.decode(json.encode(value)?)
}

proc merged(value: Any, changes: Any) -> Result[Any, Error] {
  let whole: Map[Any] = {...value.require(Map[Any])?, ...changes.require(Map[Any])?}
  Ok(whole)
}

pure members(value: Any, path: List[Any]) -> List[List[Any]] {
  let below: List[List[Any]] = if value is Map[Any] {
    [found for {key, value: member} in value for found in members(member, path + [key])]
  } else if value is List[Any] {
    [found for index in range(value.len()) for found in members(value[index], path + [index])]
  } else {
    []
  }
  if path == [] { below } else { [path] + below }
}

# Every member of a record, each replaced by every junk value.
proc damages(record: Any, junks: List[Any]) -> Result[List[Damage], Error] {
  var found: List[Damage] = []
  for path in members(record, []) {
    let name = [if part is Str { part } else { json.encode(part)? } for part in path].join(".")
    for junk in junks { found += [Damage(label: f"{name}={json.encode(junk)?}", path:, junk:)] }
  }
  Ok(found)
}

proc damaged(record: Any, damage: Damage) -> Result[Any, Error] {
  if damage.junk == REMOVED { json.remove(record, damage.path) } else { json.set(record, damage.path, damage.junk) }
}

proc add(lane: Lane, record: Any) -> Result[Str, Error] {
  let id = f"usrw_{uuid()}"
  let own = if json.get(record, ["id"], null) == "own" { json.set(record, ["id"], id)? } else { record }
  (lane.directory / f"{id}.json").write(json.encode(own)?)?
  Ok(id)
}

proc session(lane: Lane, execution: Any, changes: Any = {}) -> Result[Any, Error] {
  let base = plain({
    schema_version: 5, id: "own", cwd: lane.cwd.display(), title: "Lane", task: "Do the task", tier: "worker",
    scope: {base_revision: lane.base, writable_paths: ["README"], acceptance_proof: "Run the check", attempt_limit: 2, stop_on: ["Scope change", "New dependency"]},
    plan: {kind: "codex-last", pi: [PI_MODEL], codex: CODEX_PIN, fx: FX_PIN, terminal: {providerID: "openrouter", id: "paid", variant: "low"}},
    attempts: 1, execution,
  })?
  merged(base, plain(changes)?)
}

proc new_run(lane: Lane, pid: Int) -> Result[Any, Error] {
  let output = f"{lane.directory}/{uuid()}.ndjson"
  plain({pid, output, errors: f"{output}.stderr", started_at: STARTED})
}

proc output_of(run_record: Any) -> Result[Str, Error] {
  json.get(run_record, ["output"])?.require(Str)
}

pure lines(events: List[Any]) -> Result[Str, Error] {
  Ok([if event is Str { event } else { json.encode(event)? } for event in events].join("\n") + "\n")
}

proc codex(lane: Lane, seen: Map[Str], label: Str, pid: Int, log: Str?, changes: Any = {}, extra: Any = {}, exit: Any = null) -> Result[Map[Str], Error] {
  let run_record = merged(new_run(lane, pid)?, plain(extra)?)?
  let output = output_of(run_record)?
  if log != null { fp"{output}".write(log)? }
  if exit != null { fp"{output}.exit.json".write(json.encode(exit)?)? }
  let id = add(lane, session(lane, {kind: "process", executor: "codex", selection: CODEX_PIN, run: run_record}, changes)?)?
  Ok(seen.set(id, label))
}

proc transform(text: Str, names: Map[Str]) -> Str {
  var clean = text
  for {key, value} in names { clean = clean.replace(key, with: value) }
  SESSION_ID.replace(clean, with: "$ID")
}

proc comparable(entry: Any, names: Map[Str]) -> Result[Map[Any], Error] {
  var kept: Map[Any] = {}
  for {key, value} in entry.require(Map[Any])? {
    continue when key in VOLATILE
    let text = if value is Str { transform(value, names) } else { null }
    let short: Any = if text == null { value } else if text.count_chars() > LONG_TEXT and key != "reason" and key != "error" {
      f"{text.count_chars()} characters, {bytes.from_text(text).sha256().hex()}"
    } else { text }
    kept = kept.set(key, short)
  }
  if json.get(entry, ["usage", "wall_ms"], null) != null { kept["usage"] = json.set(kept["usage"], ["wall_ms"], "measured")? }
  Ok(json.decode(transform(json.encode(kept)?, names))?.require(Map[Any])?)
}

# One lane in full, and for the others only what differs from it, by answer.
proc summary(lane: Lane, seen: Map[Str], whole: Str, extra: Map[Str]) -> Result[Any, Error] {
  let ran = bridge_checkout.bridge(checkout, ["campaign", "list", "--json", lane.root.display()], temp, {
    XDG_STATE_HOME: f"{temp}/state", WORKER_CAMPAIGN_ROOTS: "", PI_SUBAGENTS_TEMP_ROOT: f"{temp}/supervisor", ...extra,
  })?
  xsh_test.same_int(f"campaign list: {ran.err}", ran.code, 0)?
  let listed = json.decode(ran.out)?.require(List[Any])?
  let names: Map[Str] = {[lane.root.display()]: "$ROOT", [temp.display()]: "$TEMP", [lane.base]: "$BASE"}
  var told: Map[Map[Any]] = {}
  for entry in listed {
    let id = json.get(entry, ["id"])?.require(Str)?
    told = told.set(seen.get(id)?, comparable(entry, names)?)
  }
  xsh_test.same_int("the lanes listed", told.len(), seen.len())?
  let model = told.get(whole)?
  var answers: Map[List[Str]] = {}
  for {key: label, value: facts} in told {
    var changes: Map[Any] = {}
    for {key, value} in facts { if key not in model or model[key] != value { changes = changes.set(key, value) } }
    for {key, value: _} in model { if key not in facts { changes = changes.set(key, REMOVED) } }
    let answer = json.encode(changes)?
    answers = answers.set(answer, (answers.get(answer) ?? []) + [label])
  }
  plain({whole: model, answers: [{lanes: answers[answer] |> sort(), changes: json.decode(answer)?} for answer in [key for {key, value: _} in answers] |> sort()]})
}

proc said(text: Str) -> Any {
  {type: "item.completed", item: {type: "agent_message", text}}
}

proc finished(text: Str?, usage: Any = null) -> List[Any] {
  let opening: List[Any] = [{type: "thread.started", thread_id: "codex-session-1"}]
  opening + (if text == null { [] } else { [said(text)] }) + [{type: "turn.completed", usage}]
}

proc session_records() -> Result[Any, Error] {
  let lane = new_lane("session")?
  let run_record = merged(new_run(lane, gone()?)?, {proc_start: "1"})?
  fp"{output_of(run_record)?}".write(lines(finished("proof\nACCEPTANCE: met"))?)?
  let steer = {note: "focus", requested_at: "2026-01-01T00:00:00Z"}
  let full = session(lane, {kind: "process", executor: "codex", selection: CODEX_PIN, run: run_record}, {
    lane_branch: "lane", owner: {owner_id: uuid(), owner_generation: 2}, admitting_parent: "claude:one", fallback_reason: "Moved.", fallback_detail: "429",
    continuations: 1, steers: 2, cancel_requested: false, attempt_extensions: [{added: 1, reason: "more", at: "now"}],
    last_steer: {...steer, outcome: "completed", at: "later"},
    pending_steer: {...steer, phase: "signaling", caller_pid: 4, previous_output: null, request_id: "r", planned_run: {output: "o", errors: "e", started_at: "s"}},
  })?
  var seen: Map[Str] = {}
  seen = seen.set(add(lane, full)?, "whole")
  for damage in damages(full, JUNK)? { seen = seen.set(add(lane, damaged(full, damage)?)?, damage.label) }
  let plans = [
    plain({kind: "leaf", target: {executor: "codex", selection: CODEX_PIN}})?,
    plain({kind: "fx-fallback", fx: FX_PIN, fxGateway: GATEWAY_PIN, codex: CODEX_PIN, pi: [PI_MODEL]})?,
    plain({kind: "codex-last", pi: [PI_MODEL], codex: CODEX_PIN, fxGateway: GATEWAY_PIN, command: 1})?,
  ]
  for plan in plans {
    let record = json.set(full, ["plan"], plan)?
    let kind = json.get(plan, ["kind"])?.require(Str)?
    for damage in damages(plan, JUNK)? { seen = seen.set(add(lane, json.set(full, ["plan"], damaged(plan, damage)?)?)?, f"{kind}: {damage.label}") }
    for version in [1, 2, 3, 4, 5, 6] { seen = seen.set(add(lane, json.set(record, ["schema_version"], version)?)?, f"{kind} of schema {version}") }
  }
  for tier in ["scout", "mechanic", "worker", "expert", "god"] {
    for paths in [[], ["README"], ["a", "a"], ["../a"], ["a/"], ["/a"], ["a*"], [".git/x"]] {
      let scope = merged(json.get(full, ["scope"])?, plain({writable_paths: paths, network: true})?)?
      seen = seen.set(add(lane, merged(full, {tier, scope})?)?, f"{tier} with {json.encode(paths)?}")
    }
  }
  for model in ["fable", "openai/gpt-6-astra-high", repeated("x", 513)] {
    seen = seen.set(add(lane, json.set(full, ["execution", "selection"], plain({model, effort: "high"})?)?)?, f"model {model[..30]}")
  }
  for text in ["", "{", "null", "[]", "7", "{\"id\":1}"] {
    let id = f"usrw_{uuid()}"
    (lane.directory / f"{id}.json").write(text)?
    seen = seen.set(id, f"text {text}")
  }
  summary(lane, seen, "whole", {})
}

proc codex_runs() -> Result[Any, Error] {
  let lane = new_lane("codex")?
  let ended = gone()?
  let worker = xsh_test.hold("600")?
  let build = plain({type: "event", event: {type: "tool_queued", toolName: "shell_command", input: {description: "Build"}}})?
  let working = lines([build])?
  let done = lines(finished("proof\nACCEPTANCE: met"))?
  var seen: Map[Str] = {}
  seen = codex(lane, seen, "whole", ended, done)?
  seen = codex(lane, seen, "a live run", worker.pid, working)?
  seen = codex(lane, seen, "a reused PID", worker.pid, working, {}, {proc_start: "1"})?
  seen = codex(lane, seen, "no log", ended, null)?
  seen = codex(lane, seen, "cancelled", ended, "", {cancel_requested: true})?
  let long = repeated("é😀", 4000)
  let ends: Map[List[Any]] = {
    "with usage": finished("proof\nACCEPTANCE: met", {input_tokens: 4, cached_input_tokens: 1, output_tokens: 2}),
    "without text": finished(null),
    "a listed stop": finished("half\n`STOPPED_ON:` scope  change\n**ACCEPTANCE: not met**"),
    "an unlisted stop": finished("STOPPED_ON: weather\nACCEPTANCE: not met"),
    "no stop": finished("ACCEPTANCE: not met"),
    "a long text": finished(long),
    "no session": [{type: "thread.started", thread_id: ""}, {type: "turn.completed"}],
    "a used-up provider": [{type: "turn.failed", error: {message: "429 Too Many Requests"}}],
    "an unknown model": [{type: "turn.failed", error: "unknown model"}],
    "a failure": [{type: "turn.failed", error: "boom"}],
    "the turn limit": [{type: "turn.failed", error: "turn limit reached"}],
  }
  for {key, value} in ends {
    seen = codex(lane, seen, key, ended, lines([build] + value)?)?
    seen = codex(lane, seen, f"{key}, cancelled", ended, lines(value)?, {cancel_requested: true, fallback_blocked: "Blocked."})?
  }
  let hostile: List[Any] = ["", "{", "null", "7", "\"turn.completed\"", "[]", {type: 1}, {type: "event", event: 7}, {type: "event", event: {type: "tool_queued"}},
                            "{\"type\":\"event\",\"event\":{\"type\":\"tool_queued\",\"toolName\":\"x\",\"input\":{\"command\":[\"a\",1]}}}"]
  seen = codex(lane, seen, "hostile lines", ended, lines(hostile + finished("ok"))? + "{\"type\":\"turn.comp")?
  let filler = json.encode({type: "item.completed", item: {type: "reasoning", text: repeated("x", 1000)}})? + "\n"
  let flood = repeated(filler, 1500)
  seen = codex(lane, seen, "a log beyond the read limit", ended, lines(finished("old"))? + flood + lines(finished("new"))?)?
  for code in [1, 129, 130, 137, 143, 134] { seen = codex(lane, seen, f"exit {code}", ended, "", {}, {}, {pid: ended, code, signal: null})? }
  for signal in ["SIGSEGV", "SIGTERM"] { seen = codex(lane, seen, f"exit {signal}", ended, "", {}, {}, {pid: ended, code: null, signal})? }
  seen = codex(lane, seen, "an exit without a cause", ended, "", {}, {}, {pid: ended, code: null, signal: null})?
  seen = codex(lane, seen, "an exit code that is no integer", ended, "", {}, {}, {pid: ended, code: 1.5, signal: null})?
  seen = codex(lane, seen, "the exit of another process", ended, "", {}, {}, {pid: 1, code: 1, signal: null})?
  for executor in ["codex", "fx", "pi"] {
    for admitting in [true, false] {
      let selection: Any = if executor == "fx" { FX_PIN } else if executor == "pi" { PI_MODEL } else { CODEX_PIN }
      let id = add(lane, session(lane, {kind: "transition", to: {executor, selection, admitting}}, {fallback_reason: "Moved."})?)?
      seen = seen.set(id, f"a transition to {executor}{if admitting { ", admitting" } else { "" }}")
    }
  }
  let owners: Map[Any] = {
    "a live owner": {}, "an owner that is gone": {pid: ended}, "an owner with another start": {proc_start: "1"}, "an owner without a start": {proc_start: null},
    "an owner without a process": {pid: 0}, "an owner of a text generation": {owner_generation: "3"}, "an owner of another name": {owner_id: "other"}, "no owner record": null,
  }
  (lane.directory / "owner").mkdir()?
  for {key, value} in owners {
    let owner_id = uuid()
    if value != null {
      let known = {owner_id, owner_generation: 3, pid: worker.pid, proc_start: started_at(worker.pid)?}
      (lane.directory / "owner" / f"{owner_id}.json").write(json.encode(merged(plain(known)?, value)?)?)?
    }
    seen = codex(lane, seen, key, ended, done, {owner: {owner_id, owner_generation: 3}})?
  }
  fp"{lane.cwd}/README".write("changed\n")?
  let _ = bridge_checkout.git(lane.cwd, ["commit", "-qam", "change"])?
  fp"{lane.cwd}/stray".write("")?
  for branch in ["lane-a", "other"] { seen = codex(lane, seen, f"on {branch}", ended, done, {lane_branch: branch})? }
  seen = codex(lane, seen, "a scout", ended, done, {tier: "scout", scope: {base_revision: lane.base, writable_paths: [], acceptance_proof: "Run the check", attempt_limit: 2, stop_on: "x"}})?
  seen = codex(lane, seen, "no worktree", ended, done, {cwd: f"{temp}/absent"})?
  summary(lane, seen, "whole", {})
}

type Shapes = {job: Any, receipt: Any, native: Any, log: Any, ledger: Any}

proc shapes(lane: Lane, transport: Str, pid: Int, run_record: Any) -> Result[Shapes, Error] {
  let output = output_of(run_record)?
  let nonce = uuid()
  let job = {transport, nonce, cwd: lane.cwd.display(), fxHome: f"{output}.fx-home", selection: FX_PIN, output, errors: f"{output}.stderr", wallMs: 1000, maxSteps: 9}
  let result = {exit_code: 0, model: "fx-model", session_id: "session_1", final_output: "proof\nACCEPTANCE: met", usage: {input_tokens: 3, cost: 0.25}}
  let receipt: Any = if transport == "acp" {
    {schema: 2, transport, nonce, supervisor_pid: pid, final_text: "proof\nACCEPTANCE: met", stderr: "", reason: "end_turn", termination: "verified", session_id: "session_1",
     usage: {input_tokens: 5}, inclusive_usage: {input_tokens: 9, output_tokens: 2}, usage_source: "events", stop_reason: "odd"}
  } else {
    {schema: 1, nonce, supervisor_pid: pid, stderr: "", reason: "exit", signal: null, code: 0, stdout: json.encode(result)?}
  }
  Ok(Shapes(job: plain(job)?, receipt: plain(receipt)?, native: plain({nonce, supervisor_pid: pid, session_id: "session_1", child_pid: null})?,
            log: plain({v: 1, kind: "session_created", id: "session_1", workspace: lane.cwd.display(), role: "root"})?, ledger: null))
}

proc fx(lane: Lane, transport: Str, run_record: Any, parts: Shapes, changes: Any = {}) -> Result[Str, Error] {
  let output = output_of(run_record)?
  let home = fp"{output}.fx-home/sessions/v2/session_1"
  home.mkdir()?
  (home / "log.jsonl").write(json.encode(parts.log)? + "\n{}\n")?
  if parts.ledger != null { fp"{output}.fx-home/children-ledger.json".write(json.encode(parts.ledger)?)? }
  fp"{output}.job.json".write(json.encode(parts.job)?)?
  if transport == "acp" { fp"{output}.native.json".write(json.encode(parts.native)?)? }
  fp"{output}".write(json.encode(parts.receipt)?)?
  add(lane, session(lane, {kind: "process", executor: "fx", selection: FX_PIN, run: run_record}, changes)?)
}

proc fx_runs(transport: Str) -> Result[Any, Error] {
  let lane = new_lane(f"fx-{transport}")?
  let ended = gone()?
  let worker = xsh_test.hold("600")?
  let absent = {cwd: f"{temp}/absent"}
  var seen: Map[Str] = {}
  let running = new_run(lane, worker.pid)?
  seen = seen.set(fx(lane, transport, running, shapes(lane, transport, worker.pid, running)?)?, "alive")
  let example_run = new_run(lane, ended)?
  let example = shapes(lane, transport, ended, example_run)?
  seen = seen.set(fx(lane, transport, example_run, example)?, "whole")
  for part in ["job", "receipt", "native", "log"] {
    continue when part == "native" and transport == "cli"
    let record = match part {
      "job" => example.job
      "receipt" => example.receipt
      "native" => example.native
      else => example.log
    }
    for damage in damages(record, JUNK)? {
      let run_record = new_run(lane, ended)?
      let own = shapes(lane, transport, ended, run_record)?
      let parts = match part {
        "job" => {...own, job: damaged(own.job, damage)?}
        "receipt" => {...own, receipt: damaged(own.receipt, damage)?}
        "native" => {...own, native: damaged(own.native, damage)?}
        else => {...own, log: damaged(own.log, damage)?}
      }
      seen = seen.set(fx(lane, transport, run_record, parts, if part == "log" { {} } else { absent })?, f"{part} {damage.label}")
    }
  }
  var receipts: Map[Any] = {}
  for reason in ["cancelled", "deadline", "exhausted", "step_limit", "permission", "policy", "pin_mismatch", "stream_error", "exit", "odd"] {
    receipts = receipts.set(f"reason {reason}", {reason, stream_error: "429", policy_violation: "web_fetch"})
  }
  let resets: List[Any] = ["2026-12-30T21:55:50.000Z", "2026-12-30", "soon", 7, null]
  for reset in resets {
    receipts = receipts.set(f"exhausted until {json.encode(reset)?}", {reason: "exhausted", quota_resets_at: reset})
  }
  if transport == "cli" {
    let result = json.decode(json.get(example.receipt, ["stdout"])?.require(Str)?)?
    let odd: List[Any] = [{tool_calls: [{name: "web_fetch"}]}, {final_output: " "}, {exit_code: 1}, {session_id: "x"}, {model: "x"}, {usage: 7}]
    for change in odd {
      receipts = receipts.set(f"result {json.encode(change)?}", {stdout: json.encode(merged(result, plain(change)?)?)?})
    }
  }
  for {key, value} in receipts {
    let run_record = new_run(lane, ended)?
    let own = shapes(lane, transport, ended, run_record)?
    seen = seen.set(fx(lane, transport, run_record, {...own, receipt: merged(own.receipt, plain(value)?)?})?, key)
  }
  for resume in ["session_1", "session_2"] {
    let run_record = new_run(lane, ended)?
    let own = shapes(lane, transport, ended, run_record)?
    seen = seen.set(fx(lane, transport, run_record, {...own, job: json.set(own.job, ["resume"], resume)?})?, f"resumed {resume}")
  }
  let ledgers: Map[Any] = {"an unreadable ledger": {schema: 2, children: []}, "an uncertain child": {schema: 1, children: [{child_id: "c", spawn: "uncertain", selection: FX_PIN}]}}
  for {key, value} in ledgers {
    let run_record = new_run(lane, ended)?
    let own = shapes(lane, transport, ended, run_record)?
    seen = seen.set(fx(lane, transport, run_record, {...own, ledger: value})?, key)
  }
  summary(lane, seen, "whole", {})
}

proc pi_success() -> Result[Any, Error] {
  plain({state: "succeeded", text: "proof\nACCEPTANCE: met", error: null, sessionFile: "/tmp/s", runId: "run-1",
         usage: {input: 4, output: 2, cacheRead: 9, cost: {total: 0.5}, totalFromProvider: true}})
}

type Child = {id: Str, output: Path, record: Any}

proc pi_child(lane: Lane, pid: Int) -> Result[Child, Error] {
  let id = f"ses_{bytes.from_text(uuid()).sha256().hex()[..32]}"
  let output = lane.directory / f"{id}.result.json"
  let errors = lane.directory / f"{id}.stderr"
  errors.write("first\nlast  \n")?
  let record = plain({id, title: "Pi", cwd: lane.cwd.display(), model: PI_MODEL, readOnly: false, run: {pid, output: output.display(), errors: errors.display(), started_at: STARTED}})?
  Ok(Child(id:, output:, record:))
}

proc pi(lane: Lane, child: Child, result: Str?, changes: Any = {}) -> Result[Str, Error] {
  (lane.directory / f"{child.id}.pi.json").write(json.encode(child.record)?)?
  if result != null { child.output.write(result)? }
  add(lane, session(lane, {kind: "pi", selection: PI_MODEL, session_id: child.id}, changes)?)
}

proc pi_sessions() -> Result[Any, Error] {
  let lane = new_lane("pi")?
  let ended = gone()?
  let worker = xsh_test.hold("600")?
  let few: List[Any] = [REMOVED, null, 7, "x"]
  let success = pi_success()?
  let whole = json.encode(success)?
  var seen: Map[Str] = {}
  let model = pi_child(lane, ended)?
  seen = seen.set(pi(lane, model, whole)?, "whole")
  for damage in damages(model.record, few)? {
    continue when damage.label.starts_with("run.pid=") and damage.junk != REMOVED
    let child = pi_child(lane, ended)?
    seen = seen.set(pi(lane, {...child, record: damaged(child.record, damage)?}, whole)?, f"record {damage.label}")
  }
  for damage in damages(success, few)? { seen = seen.set(pi(lane, pi_child(lane, ended)?, json.encode(damaged(success, damage)?)?)?, f"result {damage.label}") }
  seen = seen.set(pi(lane, pi_child(lane, ended)?, null)?, "no result")
  for text in ["", "{", "null"] { seen = seen.set(pi(lane, pi_child(lane, ended)?, text)?, f"result text {text}") }
  seen = seen.set(pi(lane, pi_child(lane, ended)?, "{\"state\":\"succeeded\",\"text\":\"cut \\ud83d\",\"error\":null,\"sessionFile\":\"s\",\"runId\":\"r\",\"usage\":null}")?, "a text cut inside a character")
  for state in ["failed", "cancelled", "timed_out"] {
    seen = seen.set(pi(lane, pi_child(lane, ended)?, json.encode(merged(success, {state, error: "429 quota"})?)?, {fallback_reason: "Moved."})?, state)
  }
  let usages: List[Any] = [{cost: 0.5}, {cost: 1, totalFromProvider: true}, {cost: {total: 2, totalFromProvider: true}}, {tokens: {input: 1}}]
  for usage in usages {
    seen = seen.set(pi(lane, pi_child(lane, ended)?, json.encode(json.set(success, ["usage"], plain(usage)?)?)?)?, f"usage {json.encode(usage)?}")
  }
  let admitting = pi_child(lane, ended)?
  seen = seen.set(pi(lane, {...admitting, record: json.set(admitting.record, ["admitting"], true)?}, whole)?, "admitting")
  let survivors: List[Any] = [null, 7, {pid: worker.pid, proc_start: started_at(worker.pid)?}]
  let trees: Map[Any] = {
    "a survivor of a cancellation": survivors,
    "a reused survivor": [{pid: worker.pid, proc_start: "1"}],
  }
  for {key, value} in trees {
    let child = pi_child(lane, ended)?
    seen = seen.set(pi(lane, {...child, record: json.set(child.record, ["run", "tree"], plain(value)?)?}, whole)?, key)
  }
  seen = seen.set(pi(lane, pi_child(lane, ended)?, whole, {cwd: lane.root.display()})?, "the primary worktree")
  seen = seen.set(pi(lane, pi_child(lane, ended)?, whole, {cwd: f"{temp}/absent"})?, "no worktree")
  seen = seen.set(add(lane, session(lane, {kind: "pi", selection: PI_MODEL, session_id: "../x"})?)?, "a bad Pi ID")
  seen = seen.set(add(lane, session(lane, {kind: "pi", selection: PI_MODEL, session_id: "ses_ffffffffffffffffffffffffffffffff"})?)?, "no Pi record")
  summary(lane, seen, "whole", {})
}

proc pi_questions() -> Result[Any, Error] {
  let lane = new_lane("questions")?
  let worker = xsh_test.hold("600")?
  let child = pi_child(lane, worker.pid)?
  (lane.directory / f"{child.id}.admission.json").write("{\"runId\":\"run_q\"}")?
  let requests = fp"{temp}/supervisor/supervisor-channels/run_q-worker-0/requests"
  requests.mkdir()?
  let request = plain({type: "subagent.supervisor.request", id: "q0", reason: "need_decision", message: "Which  order?\n", createdAt: 1780000000000.5,
                       expiresAt: 4000000000000, expectsReply: true})?
  (requests / "q0.json").write(json.encode(request)?)?
  var index = 0
  for damage in damages(request, JUNK)? {
    index += 1
    let record = damaged(request, damage)?
    let own = if json.get(record, ["id"], null) == "q0" { json.set(record, ["id"], f"q{index}")? } else { record }
    (requests / f"q{index}.json").write(json.encode(own)?)?
  }
  let replies = requests.parent() / "replies"
  replies.mkdir()?
  (replies / "q9.json").write("{}")?
  let seen: Map[Str] = {[pi(lane, child, null)?]: "asking"}
  let asked = summary(lane, seen, "asking", {})?
  let hidden = new_lane("hidden")?
  let ended = gone()?
  var beside: Map[Str] = {}
  beside = beside.set(pi(hidden, pi_child(hidden, ended)?, json.encode(pi_success()?)?)?, "Pi beside a damaged Pi record")
  beside = codex(hidden, beside, "Codex beside a damaged Pi record", ended, lines(finished("ACCEPTANCE: met"))?)?
  (hidden.directory / "ses_eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee.pi.json").write("{")?
  plain({asked, beside: summary(hidden, beside, "Codex beside a damaged Pi record", {})?})
}

proc observed(name: Str) -> Result[Any, Error] {
  match name {
    "session-records" => session_records()
    "codex-runs" => codex_runs()
    "fx-runs-over-cli" => fx_runs("cli")
    "fx-runs-over-acp" => fx_runs("acp")
    "pi-sessions" => pi_sessions()
    "pi-questions" => pi_questions()
    else => Err(xsh_test.TestError.Failed(f"unknown case: {name}"))
  }
}

proc differs(path: Str, got: Any, want: Any) -> Result[Str?, Error] {
  return Ok(null) when got == want
  if got is Map[Any] and want is Map[Any] {
    for {key, value} in want {
      let found = differs(f"{path}.{key}", got.get(key) ?? null, value)?
      return Ok(found) when found != null
    }
  }
  if got is List[Any] and want is List[Any] {
    for index in range(if got.len() < want.len() { got.len() } else { want.len() }) {
      let found = differs(f"{path}[{index}]", got[index], want[index])?
      return Ok(found) when found != null
    }
  }
  Ok(f"{path}: {json.encode(got)?[..600]}, not {json.encode(want)?[..600]}")
}

proc run_case(name: Str, expected: Map[Any]) -> Result[Unit, Error] {
  let difference = differs(name, observed(name)?, expected[name])?
  xsh_test.expect(difference == null, if difference == null { "" } else { difference })
}

bridge_checkout.install(source, checkout)?
if args == ["record"] {
  var answers: Map[Any] = {}
  for name in CASES { answers = answers.set(name, observed(name)?) }
  # One answer a line, so that a changed answer is a changed line.
  let encoded = json.encode(answers)?.replace("{\"changes\":", with: "\n{\"changes\":")
  fp"{source}/{EXPECTED}".write(encoded + "\n")?
  exit 0
}
let expected = json.read(fp"{source}/{EXPECTED}")?.require(Map[Any])?
let cases = if args.len() > 0 { args } else { CASES }
var failures = 0
for name in cases {
  if !xsh_test.report(name, run_case(name, expected)) { failures += 1 }
}
exit 1 when failures > 0
print f"{cases.len()} cases passed"
