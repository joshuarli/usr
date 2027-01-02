##! The worker bridge contract Boss parses (boss/boss/bridge.xsh): the Session and Report fields of campaign list --json
##! and status, the Release of cancel, campaign ack, the USR_BRIDGE_PARENT_ID admitting-parent key and the positional
##! verbs Boss runs. A later XFX-native control plane keeps this contract.

use bridge_checkout
use xsh_test

type Lane = {root: Path, cwd: Path, directory: Path, base: Str}

const CASES = [
  "campaign-list-json-carries-the-boss-session-fields", "status-json-carries-the-boss-report", "pending-questions-are-reported-as-boss-reads-them",
  "cancel-prints-the-boss-release", "campaign-ack-records-the-session", "boss-positional-verbs-reach-the-worker-commands",
]
const NONE = "usrw_01234567-89ab-cdef-0123-4567890000ff"
const QUESTION = "5f0d3b3e-5f9a-4d8d-8a3e-1f4a8b5c9d01"
const PI_ID = "ses_0123456789abcdef0123456789abcdef"
const BOSS_KEY = "boss-work-2026-01-02-7"
const SESSION = "usrw_01234567-89ab-cdef-0123-456789abcdef"
const SESSION_KEYS = ["id", "admitting_parent", "worktree", "base_revision"]
const REPORT_KEYS = ["state", "attention", "pending_questions", "last_assistant_text", "acceptance_claim", "stopped_on", "incomplete_reason",
                     "reason", "error", "changed_paths", "out_of_scope_paths", "commits_since_base"]

let source = p".".resolve()?
let scratch = fs.tempdir()?
defer { scratch.close()? }
let temp = scratch.host_path()?.resolve()?
let checkout = fp"{temp}/checkout"
let state_home = fp"{temp}/state"

proc settings(extra: Map[Str]) -> Map[Str] {
  let base: Map[Str] = {XDG_STATE_HOME: state_home.display(), WORKER_CAMPAIGN_ROOTS: "", PI_SUBAGENTS_TEMP_ROOT: f"{temp}/supervisor"}
  {...base, ...extra}
}

proc bridge(argv: List[Str], extra: Map[Str] = {}) -> Result[xsh_test.Run, Error] {
  bridge_checkout.bridge(checkout, argv, temp, settings(extra))
}

proc refused(argv: List[Str], code: Int, reason: Str) -> Result[Unit, Error] {
  let label = argv.join(" ")
  let ran = bridge(argv)?
  xsh_test.same_int(f"{label}: {ran.err}", ran.code, code)?
  xsh_test.same(f"{label} stdout", ran.out, "")?
  xsh_test.has(label, ran.err, reason)
}

proc decoded(argv: List[Str]) -> Result[Map[Any], Error] {
  let ran = bridge(argv)?
  xsh_test.same_int(f"{argv.join(" ")}: {ran.err}", ran.code, 0)?
  xsh_test.same(f"{argv.join(" ")} stderr", ran.err, "")?
  json.decode(ran.out)?.require(Map[Any])
}

proc snapshot(argv: List[Str]) -> Result[Any, Error] {
  let ran = bridge(argv)?
  xsh_test.same_int(f"{argv.join(" ")}: {ran.err}", ran.code, 0)?
  json.decode(ran.out)
}

proc has_keys(label: Str, value: Any, wanted: List[Str]) -> Result[Unit, Error] {
  let shown = json.encode(value)?
  xsh_test.expect(shown.starts_with("{"), f"{label}: not a JSON object: {shown}")?
  for key in wanted {
    xsh_test.has(f"{label} key {key}", shown, f"\"{key}\":")
  }
  Ok()
}

proc same_field(label: Str, value: Any, path: List[Any], expected: Any) -> Result[Unit, Error] {
  xsh_test.same(label, json.encode(json.get(value, path)?)?, json.encode(expected)?)
}

proc has_fact(label: Str, value: Any, path: List[Any], needle: Str) -> Result[Unit, Error] {
  let text = json.encode(json.get(value, path)?)?
  xsh_test.has(label, text, needle)
}

proc stop(child: ProcessHandle) -> Result[Unit, Error] {
  let _ = xsh_test.send_signal(child.pid, "KILL")?
  let _ = xsh_test.reaped([child], 10s)?
  Ok(())
}

proc claim(lane: Lane, id: Str) -> Result[Unit, Error] {
  let lease = lane.directory / f".active-worktree-{bytes.from_text(lane.cwd.display()).sha256().hex()}"
  lease.mkdir()
  (lease / "owner.json").write(json.encode({version: 1, cwd: lane.cwd.display(), session_id: id})?, mode: 0o600)?
  Ok(())
}

proc gone() -> Result[Int, Error] {
  let child = spawn process.command_argv("true", ["true"])?
  let _ = xsh_test.reaped([child], 10s)?
  Ok(child.pid)
}

proc worktree(root: Path, name: Str) -> Result[Path, Error] {
  let cwd = fp"{root}/.work/wt/{name}"
  cwd.parent().mkdir()
  let _ = bridge_checkout.git(root, ["worktree", "add", "-qb", f"lane-{name}", cwd.display()])?
  Ok(cwd)
}

proc new_lane(name: Str) -> Result[Lane, Error] {
  let root = fp"{temp}/{name}"
  root.mkdir()
  let _ = bridge_checkout.git(root, ["init", "-q"])?
  fp"{root}/README".write("original\n")
  let _ = bridge_checkout.git(root, ["add", "README"])?
  let _ = bridge_checkout.git(root, ["commit", "-qm", "init"])?
  fp"{root}/.git/info/exclude".write("/.work/\n")
  let cwd = worktree(root, "a")?
  let directory = fp"{root}/.work/worker-bridge"
  directory.mkdir()
  Ok(Lane(root:, cwd:, directory:, base: bridge_checkout.git(cwd, ["rev-parse", "HEAD"])?))
}

pure id_of(n: Int) -> Str {
  f"usrw_01234567-89ab-cdef-0123-4567890000{n / 10}{n % 10}"
}

proc write_record(lane: Lane, n: Int, execution: Any, extra: Map[Any]) -> Result[Str, Error] {
  let pin = {model: "gpt-6.1-terra", effort: "high"}
  let pi = {providerID: "opencode-go", id: "deepseek-v4.1-flash", variant: "high"}
  var record = json.decode(json.encode({
    schema_version: 5, id: id_of(n), cwd: lane.cwd.display(), title: f"Lane {n}", task: "Do the task", tier: "worker",
    scope: {base_revision: lane.base, writable_paths: ["README"], acceptance_proof: "Run the check", attempt_limit: 2, stop_on: "Scope change"},
    plan: {kind: "codex-last", pi: [pi], codex: pin}, attempts: 1,
  })?)?
  record = json.set(record, ["execution"], execution)?
  for {key, value} in extra { record = json.set(record, [key], json.decode(json.encode(value)?)?)? }
  let whole = lane.directory / f"{id_of(n)}.new"
  whole.write(json.encode(record)?)?
  whole.rename(to: lane.directory / f"{id_of(n)}.json", overwrite: true)?
  Ok(id_of(n))
}

proc codex_run(lane: Lane, n: Int, pid: Int, extra: Map[Any] = {}) -> Result[Str, Error] {
  let run_record = {pid, output: f"{lane.directory}/lane-{n}.ndjson", errors: f"{lane.directory}/lane-{n}.stderr", started_at: "2026-11-09T00:00:00.000Z"}
  let execution = json.decode(json.encode({kind: "process", executor: "codex", selection: {model: "gpt-6.1-terra", effort: "high"}, run: run_record})?)?
  write_record(lane, n, execution, extra)
}

proc codex_lane(lane: Lane, n: Int, pid: Int, log: Str, extra: Map[Any] = {}) -> Result[Str, Error] {
  fp"{lane.directory}/lane-{n}.ndjson".write(log)?
  codex_run(lane, n, pid, extra)
}

proc tool(description: Str) -> Result[Str, Error] {
  Ok(json.encode({type: "event", event: {type: "tool_queued", toolName: "shell_command", input: {description}}})? + "\n")
}

proc said(text: Str) -> Result[Str, Error] {
  Ok("{\"type\":\"thread.started\",\"thread_id\":\"thread\"}\n" + json.encode({type: "item.completed", item: {type: "agent_message", text}})? + "\n")
}

proc succeeded(text: Str) -> Result[Str, Error] {
  Ok(said(text)? + "{\"type\":\"turn.completed\"}\n")
}

proc failed(text: Str, reason: Str) -> Result[Str, Error] {
  Ok(said(text)? + json.encode({type: "turn.failed", error: reason})? + "\n")
}

proc pi_lane(lane: Lane, n: Int, pid: Int, extra: Map[Any] = {}) -> Result[Str, Error] {
  let model = {providerID: "opencode-go", id: "deepseek-v4.1-flash", variant: "high"}
  let output = f"{lane.directory}/pi.result.json"
  fp"{lane.directory}/{PI_ID}.pi.json".write(json.encode({
    id: PI_ID, title: "usr-worker: Pi lane", cwd: lane.cwd.display(), model, metadata: {usr_worker_v1: {directory: lane.cwd.display(), model}},
    readOnly: false, run: {pid, output, errors: f"{lane.directory}/pi.stderr"},
  })?)?
  fp"{lane.directory}/pi.stderr".write("pi host log\n")?
  fp"{output}".write("{\"state\":\"succeeded\",\"text\":\"SDK proof\\nACCEPTANCE: met\",\"error\":null,\"usage\":null,\"sessionFile\":\"/tmp/pi-session.jsonl\",\"runId\":\"run-1\"}")?
  write_record(lane, n, json.decode(json.encode({kind: "pi", selection: model, session_id: PI_ID})?)?, extra)
}

proc ask(question: Str, run_id: Str, root: Path = temp / "supervisor") -> Result[Unit, Error] {
  let requests = root / f"supervisor-channels/{run_id}-worker-0/requests"
  requests.mkdir()?
  (requests / f"{QUESTION}.json").write(json.encode({
    type: "subagent.supervisor.request", id: QUESTION, createdAt: time.now(), expiresAt: time.now() + 60000, reason: "need_decision",
    message: question, expectsReply: true,
  })?)?
  Ok(())
}

## Boss's own predicates (boss/boss/bridge.xsh): a worker is busy when its attention is active and ended when it asks
## nothing and its attention is finished or gone.
pure boss_busy(report: Any) -> Bool {
  json.encode(json.get(report, ["attention"])?)? == "\"active\""
}

pure boss_ended(report: Any) -> Bool {
  let questions = json.get(report, ["pending_questions"])?
  let attention = json.encode(json.get(report, ["attention"])?)? ?? ""
  json.encode(questions)? == "[]" and attention in ["\"finished\"", "\"gone\""]
}

proc campaign_list_json_carries_the_boss_session_fields() -> Result[Unit, Error] {
  let lane = new_lane("boss-list")?
  let ended = gone()?
  let done = codex_lane(lane, 1, ended, succeeded("proof\nACCEPTANCE: met")?, {title: "Boss lane", admitting_parent: BOSS_KEY})?
  let worker = xsh_test.hold("600")?
  defer { let _ = stop(worker) }
  let running = codex_lane(lane, 2, worker.pid, tool("Working")?, {title: "Live lane"})?
  let entries = json.decode(bridge(["campaign", "list", "--json", lane.root.display()])?.out)?.require(List[Map[Any]])?
  xsh_test.same_int("entries", entries.len(), 2)?
  let whole = json.decode(bridge(["campaign", "list", "--json", lane.root.display()])?.out)?
  let first = json.get(whole, [0])?
  let second = json.get(whole, [1])?
  let listed_keys = [entry.key for entry in entries[0]]
  for key in SESSION_KEYS { xsh_test.expect(key in listed_keys, f"missing session key {key}")? }
  same_field("done id", first, ["id"], done)?
  same_field("done admitting_parent", first, ["admitting_parent"], BOSS_KEY)?
  same_field("done worktree", first, ["worktree"], lane.cwd.display())?
  same_field("done base_revision", first, ["base_revision"], lane.base)?
  same_field("done execution_state", first, ["execution_state"], "succeeded")?
  same_field("done attention", first, ["attention"], "finished")?
  xsh_test.expect(boss_ended(first), "a succeeded listing is ended for Boss")?
  same_field("running id", second, ["id"], running)?
  same_field("running attention", second, ["attention"], "active")?
  xsh_test.same("running not ended", json.encode(boss_ended(second))?, "false")?
  xsh_test.same("no session for an unknown id", json.encode([item for item in entries if json.get(item, ["id"])? == f"\"{NONE}\""].len())?, "0")?
  Ok(())
}

proc status_json_carries_the_boss_report() -> Result[Unit, Error] {
  let lane = new_lane("boss-status")?
  let ended = gone()?
  let done = codex_lane(lane, 1, ended, succeeded("proof\nACCEPTANCE: met")?, {title: "Boss lane", admitting_parent: BOSS_KEY})?
  let worker = xsh_test.hold("600")?
  defer { let _ = stop(worker) }
  let running = codex_lane(lane, 2, worker.pid, tool("Working")?, {title: "Live lane"})?
  let report = decoded(["status", lane.cwd.display(), done])?
  has_keys("status report", report, REPORT_KEYS)?
  same_field("state", report, ["state"], "succeeded")?
  same_field("attention", report, ["attention"], "finished")?
  same_field("pending questions", report, ["pending_questions"], [])?
  has_fact("last assistant text", report, ["last_assistant_text"], "ACCEPTANCE: met")?
  same_field("acceptance claim", report, ["acceptance_claim"], "met")?
  same_field("changed paths", report, ["changed_paths"], [])?
  same_field("out of scope paths", report, ["out_of_scope_paths"], [])?
  xsh_test.expect(boss_ended(report), "a succeeded status is ended for Boss")?
  let busy = decoded(["status", lane.cwd.display(), running])?
  xsh_test.expect(boss_busy(busy), "a running status is busy for Boss")?
  same_field("running state", busy, ["state"], "running")?
  xsh_test.same("running not ended", json.encode(boss_ended(busy))?, "false")?
  refused(["status", lane.cwd.display(), NONE], 1, "no session record at")?
  Ok(())
}

proc pending_questions_are_reported_as_boss_reads_them() -> Result[Unit, Error] {
  let lane = new_lane("boss-question")?
  let worker = xsh_test.hold("600")?
  defer { let _ = stop(worker) }
  let id = pi_lane(lane, 30, worker.pid)?
  fp"{lane.directory}/pi.admission.json".write("{\"runId\":\"run_q\",\"asyncDir\":null,\"admitted_at\":\"2026-12-25T01:39:29.258Z\"}")
  ask("  Choose the\n migration order. ", "run_q")?
  let report = decoded(["status", lane.cwd.display(), id])?
  has_keys("pending report", report, REPORT_KEYS)?
  same_field("attention", report, ["attention"], "needs_attention")?
  let questions = json.get(report, ["pending_questions"])?
  xsh_test.same("one question", json.encode(json.get(questions, [0, "id"])?)?, f"\"{QUESTION}\"")?
  has_fact("body", report, ["pending_questions", 0, "body"], "Choose the")?
  has_keys("question", json.get(report, ["pending_questions", 0])?, ["id", "reason", "body"])?
  xsh_test.same("asking worker is not ended", json.encode(boss_ended(report))?, "false")?
  xsh_test.same("asking worker is not busy", json.encode(boss_busy(report))?, "false")?
  Ok(())
}

proc cancel_prints_the_boss_release() -> Result[Unit, Error] {
  let lane = new_lane("boss-cancel")?
  let ended = gone()?
  let blocked = codex_lane(lane, 2, ended, failed("", "quota exhausted")?, {title: "Blocked lane"})?
  claim(lane, blocked)?
  # Boss calls cancel for a lane held in a blocked state and requires the Release object back.
  let report = decoded(["status", lane.cwd.display(), blocked])?
  same_field("held state", report, ["state"], "blocked_fallback")?
  let drained = decoded(["cancel", lane.cwd.display(), blocked])?
  has_keys("cancel release", drained, ["released", "note"])?
  xsh_test.expect(json.get(drained, ["released"])? is Bool, "released is a Bool")?
  xsh_test.same("held lane released", json.encode(json.get(drained, ["released"])?)?, "true")?
  xsh_test.expect(json.get(drained, ["note"])? is Str, "the held release carries a note")?
  # Boss's stop() ignores the output of cancel on a worker that is still holding; it still answers JSON.
  let done = codex_lane(lane, 1, ended, succeeded("proof\nACCEPTANCE: met")?, {title: "Boss lane"})?
  let stopped = decoded(["cancel", lane.cwd.display(), done])?
  xsh_test.expect(json.get(stopped, ["note"])? is Str, "cancel on an ended lane carries a note")?
  Ok(())
}

proc campaign_ack_records_the_session() -> Result[Unit, Error] {
  let lane = new_lane("boss-ack")?
  state_home.mkdir()
  let id = codex_lane(lane, 1, gone()?, succeeded("ok")?)? 
  let ran = bridge(["campaign", "ack", id])?
  xsh_test.same_int(f"ack: {ran.err}", ran.code, 0)?
  xsh_test.same("ack output", ran.out, "")?
  let acked = fp"{state_home}/worker-campaign/acked"
  xsh_test.has("acked id", acked.read_text()?, id)?
  let source_text = fp"{checkout}/tools/subagent-bridge/src/worker_start.xsh".read_text()?
  xsh_test.has("the parent key Boss exports", source_text, "USR_BRIDGE_PARENT_ID")?
  Ok(())
}

proc boss_positional_verbs_reach_the_worker_commands() -> Result[Unit, Error] {
  let stub = fp"{temp}/stub"
  bridge_checkout.install(source, stub)?
  fp"{stub}/tools/subagent-bridge/src/worker_command.xsh".write("##! Shows the command.\n\n## Returns it.\nexport proc perform(command: Map[Any]) -> Result[Map[Any], Error] { Ok(command) }\n")?
  let scope = json.encode({base_revision: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", writable_paths: ["src/"], acceptance_proof: "Run a check", attempt_limit: 2, stop_on: "Scope change"})?
  let files = fp"{temp}/boss-words"
  files.mkdir()
  (files / "scope.json").write(scope)?
  (files / "brief.md").write("Fix the thing well")?
  (files / "message.md").write("the answer body")?
  (files / "note.md").write("the steer note")?
  (files / "feedback.md").write("the feedback")?
  let tree = temp.display()
  let cases: Map[Str, List[Str]] = {
    start: ["start", tree, "Fix the thing", "worker", f"{files}/scope.json", f"{files}/brief.md"],
    status: ["status", tree, SESSION], reply: ["reply", tree, SESSION, "q-1", f"{files}/message.md"],
    steer: ["steer", tree, SESSION, f"{files}/note.md"], resume: ["resume", tree, SESSION, f"{files}/feedback.md"], cancel: ["cancel", tree, SESSION],
  }
  for {key: verb, value: argv} in cases {
    let ran = bridge_checkout.bridge(stub, argv, temp, settings({}))?
    xsh_test.same_int(f"{verb}: {ran.err}", ran.code, 0)?
    let shown = json.decode(ran.out)?.require(Map[Any])?
    xsh_test.same(f"{verb} command", json.encode(shown.get("name")?)?, json.encode(verb)?)
    xsh_test.same(f"{verb} cwd", json.encode(shown.get("cwd")?)?, json.encode(tree)?)
  }
  let started = json.decode(bridge_checkout.bridge(stub, cases["start"] ?? [], temp, settings({}))?.out)?
  xsh_test.same("start title", json.encode(json.get(started, ["title"])?)?, json.encode("Fix the thing")?)
  xsh_test.same("start tier", json.encode(json.get(started, ["tier"])?)?, json.encode("worker")?)
  xsh_test.same("start scope", json.encode(json.get(started, ["scope"])?)?, json.encode(json.decode(scope)?)?)
  xsh_test.same("start brief", json.encode(json.get(started, ["brief"])?)?, json.encode("Fix the thing well")?)
  let replied = json.decode(bridge_checkout.bridge(stub, cases["reply"] ?? [], temp, settings({}))?.out)?
  xsh_test.same("reply session", json.encode(json.get(replied, ["session_id"])?)?, json.encode(SESSION)?)
  xsh_test.same("reply question", json.encode(json.get(replied, ["question_id"])?)?, json.encode("q-1")?)
  xsh_test.same("reply message", json.encode(json.get(replied, ["message"])?)?, json.encode("the answer body")?)
  let steered = json.decode(bridge_checkout.bridge(stub, cases["steer"] ?? [], temp, settings({}))?.out)?
  xsh_test.same("steer note", json.encode(json.get(steered, ["note"])?)?, json.encode("the steer note")?)
  let resumed = json.decode(bridge_checkout.bridge(stub, cases["resume"] ?? [], temp, settings({}))?.out)?
  xsh_test.same("resume feedback", json.encode(json.get(resumed, ["feedback"])?)?, json.encode("the feedback")?)
  Ok(())
}

let cases = if args.len() > 0 { args } else { CASES }
var failures = 0
bridge_checkout.install(source, checkout)?
for name in cases {
  let result = match name {
    "campaign-list-json-carries-the-boss-session-fields" => campaign_list_json_carries_the_boss_session_fields()
    "status-json-carries-the-boss-report" => status_json_carries_the_boss_report()
    "pending-questions-are-reported-as-boss-reads-them" => pending_questions_are_reported_as_boss_reads_them()
    "cancel-prints-the-boss-release" => cancel_prints_the_boss_release()
    "campaign-ack-records-the-session" => campaign_ack_records_the_session()
    "boss-positional-verbs-reach-the-worker-commands" => boss_positional_verbs_reach_the_worker_commands()
    else => Err(xsh_test.TestError.Failed(f"unknown case: {name}"))
  }
  if !xsh_test.report(name, result) { failures += 1 }
}
exit 1 when failures > 0
print f"{cases.len()} cases passed"
