##! The worker bridge contract Boss parses (boss/boss/bridge.xsh): the Session and Report fields of campaign list --json
##! and status, the Release of cancel, campaign ack, the USR_BRIDGE_PARENT_ID admitting-parent key and the positional
##! verbs Boss runs. The thin Boss adapter serves it on the bridge-off candidate from XFX child records and XD
##! delegation records; fixture setup writes those records and extracts the pinned XFX release archive.

use bridge_checkout
use xfx_pin
use xsh_test

type Lane = {root: Path, cwd: Path, base: Str}

const CASES = [
  "campaign-list-json-carries-the-boss-session-fields", "status-json-carries-the-boss-report", "pending-questions-are-reported-as-boss-reads-them",
  "cancel-prints-the-boss-release", "campaign-ack-records-the-session", "boss-positional-verbs-reach-the-worker-commands",
  "start-admits-a-scoped-child-through-xfx",
]
const NONE = "ffffffffffffffffffffffffffffffff"
const SESSION = "0123456789abcdef0123456789abcdef"
const DONE = "11111111111111111111111111111111"
const RUNNING = "22222222222222222222222222222222"
const ASKED = "33333333333333333333333333333333"
const ACKED = "44444444444444444444444444444444"
const BLOCKED = "55555555555555555555555555555555"
const QUESTION = "5f0d3b3e"
const BOSS_KEY = "boss-work-2026-01-02-7"
const SESSION_KEYS = ["id", "admitting_parent", "worktree", "base_revision"]
const REPORT_KEYS = ["state", "attention", "pending_questions", "last_assistant_text", "acceptance_claim", "stopped_on", "incomplete_reason",
                     "reason", "error", "changed_paths", "out_of_scope_paths", "commits_since_base"]
const NOT_FOUND = "no session record at"

let source = p".".resolve()?
let scratch = fs.tempdir()?
defer { scratch.close()? }
let temp = scratch.host_path()?.resolve()?
let checkout = fp"{temp}/checkout"
let state_home = fp"{temp}/state"
let fx_home = fp"{temp}/fx"
let xfx_state = fp"{temp}/xfx-state"
let xd_state = fp"{temp}/xd-state"

let discovery = xfx_pin.discover(source)?
if !discovery.ready {
  io.write_stderr(f"skip bridge-boss-contract: {discovery.reason}\n")?
  exit 0
}
let install = temp / "install"

proc extract(archive: Str, destination: Path) -> Result[Unit, Error] {
  destination.mkdir(parents: true)?
  let ran = xsh_test.exec(["/usr/bin/tar", "-xf", archive, "-C", destination.display()], temp, limit: 240s)?
  if ran.code != 0 { return Err(xsh_test.TestError.Failed(f"cannot extract {archive}: {ran.err.trim()}")) }
  for required in ["bin/xsh", "xfx", "src/entry_subagent.xsh", "xd/xd.xsh", "integrations/xd/src/xd_delegate_cmd.xsh"] {
    if !((destination / required).exists() ?? false) {
      return Err(xsh_test.TestError.Failed(f"the pinned XFX archive lacks {required}"))
    }
  }
  Ok(())
}

extract(discovery.inputs.archive, install)?
fx_home.mkdir(parents: true)?

proc settings(extra: Map[Str]) -> Map[Str] {
  let base: Map[Str] = {
    XDG_STATE_HOME: state_home.display(),
    FX_HOME: fx_home.display(),
    XFX_STATE_HOME: xfx_state.display(),
    XD_STATE_HOME: xd_state.display(),
    XFX_EXEC: f"{install}/xfx",
    XD_SRC: f"{install}/xd",
    WORKER_CAMPAIGN_ROOTS: "",
  }
  {...base, ...extra}
}

proc bridge(argv: List[Str], extra: Map[Str] = {}) -> Result[xsh_test.Run, Error] {
  bridge_checkout.bridge(checkout, argv, temp, settings(extra))
}

proc refused(argv: List[Str], code: Int, reason: Str, extra: Map[Str] = {}) -> Result[Unit, Error] {
  let label = argv.join(" ")
  let ran = bridge(argv, extra)?
  xsh_test.same_int(f"{label}: {ran.err}", ran.code, code)?
  xsh_test.same(f"{label} stdout", ran.out, "")?
  xsh_test.has(label, ran.err, reason)
}

proc decoded(argv: List[Str], extra: Map[Str] = {}) -> Result[Map[Any], Error] {
  let ran = bridge(argv, extra)?
  xsh_test.same_int(f"{argv.join(" ")}: {ran.err}", ran.code, 0)?
  xsh_test.same(f"{argv.join(" ")} stderr", ran.err, "")?
  json.decode(ran.out)?.require(Map[Any])
}

proc snapshot(argv: List[Str], extra: Map[Str] = {}) -> Result[Any, Error] {
  let ran = bridge(argv, extra)?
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

proc same_child_field(label: Str, record: Map[Any], key: Str, expected: Any) -> Result[Unit, Error] {
  xsh_test.same(label, json.encode(json.get(record, [key])?)?, json.encode(expected)?)
}

proc has_fact(label: Str, value: Any, path: List[Any], needle: Str) -> Result[Unit, Error] {
  let text = json.encode(json.get(value, path)?)?
  xsh_test.has(label, text, needle)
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
  fp"{root}/README".write("original\n")?
  let _ = bridge_checkout.git(root, ["add", "README"])?
  let _ = bridge_checkout.git(root, ["commit", "-qm", "init"])?
  fp"{root}/.git/info/exclude".write("/.work/\n")?
  let cwd = worktree(root, "a")?
  Ok(Lane(root: root, cwd: cwd, base: bridge_checkout.git(cwd, ["rev-parse", "HEAD"])?))
}

proc write_child(id: Str, lane: Lane, tree: Path, state: Str, extra: Map[Any]) -> Result[Str, Error] {
  let directory = fx_home / f"sessions/v2/{id}"
  directory.mkdir(parents: true)?
  var record: Map[Any] = {
    v: 1, parent: BOSS_KEY, owner: BOSS_KEY, workspace: lane.root.display(), prompt: "Lane",
    created_at: 1767225600000, updated_at: 1767225660000, model: "deepseek-v4.1-flash", effort: "high", state: state,
    mode: "background", attempts: 1, run: null, last_run: null, result: null, error: null, question: null, answer: null,
    steers: [], delivered: [], steer_count: 0, cancel_requested: false, owner_history: [], worktree: tree.display(),
    branch: null, base_revision: lane.base, writable_paths: ["README"], attempt_limit: 2,
    acceptance_proof: "Run the check", stop_on: "Scope change", lease: null, lease_epoch: null, worker: null,
    route: {provider: "opencode-go", model: "deepseek-v4.1-flash", effort: "high"}, route_status: "selected",
    routes_tried: ["opencode-go/deepseek-v4.1-flash@high"], fallback_detail: null,
  }
  for {key, value} in extra { record[key] = value }
  (directory / "child.json").write(json.encode(record)? + "\n", mode: 0o600)?
  Ok(id)
}

proc accepted(text: Str) -> Map[Any] {
  {text: text, truncated: false, steps: 1, inputs: 0, outputs: 0}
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
  let done = write_child(DONE, lane, lane.cwd, "completed", {prompt: "Boss lane", result: accepted("proof\nACCEPTANCE: met")})?
  let running = write_child(RUNNING, lane, lane.cwd, "running", {prompt: "Live lane"})?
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
  let done = write_child(DONE, lane, lane.cwd, "completed", {prompt: "Boss lane", result: accepted("proof\nACCEPTANCE: met")})?
  let running = write_child(RUNNING, lane, lane.cwd, "running", {prompt: "Live lane"})?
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
  refused(["status", lane.cwd.display(), NONE], 1, NOT_FOUND)?
  Ok(())
}

proc pending_questions_are_reported_as_boss_reads_them() -> Result[Unit, Error] {
  let lane = new_lane("boss-question")?
  let id = write_child(ASKED, lane, lane.cwd, "question", {
    question: {id: QUESTION, text: "  Choose the\n migration order. ", asked_at: 1767225700000, answered_at: null},
  })?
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

proc xd_fixture(lane: Lane, tree_a: Path, tree_b: Path) -> Result[Map[Any], Error] {
  let store = xd_state / "fleet.sqlite"
  xd_state.mkdir(parents: true)?
  let xsh = applet.current_exe()?
  let helper = source / "tools/xfx-adoption-witness-mcp/make_store.xsh"
  let ran = xsh_test.exec([xsh.display(), helper.display(), store.display(), tree_a.display(), DONE, tree_b.display(), BLOCKED], temp,
                          overlay: {HOME: temp.display(), XSH_MODULE_PATH: f"{install}/xd", XSH_PREPARED_CACHE: "off"},
                          drop: ["XFX_XD_STORE", "XD_STATE_HOME", "XDG_STATE_HOME", "XD_SRC", "FX_HOME"], limit: 120s)?
  if ran.code != 0 { return Err(xsh_test.TestError.Failed(f"make_store.xsh failed ({ran.code}): {ran.out}{ran.err}")) }
  json.decode(ran.out)?.require(Map[Any])
}

proc cancel_prints_the_boss_release() -> Result[Unit, Error] {
  let lane = new_lane("boss-cancel")?
  let tree_b = worktree(lane.root, "b")?
  let fixture = xd_fixture(lane, lane.cwd, tree_b)?
  let lease_one = json.get(fixture, ["lease1"])?.require(Str)?
  let lease_two = json.get(fixture, ["lease2"])?.require(Str)?
  let extra: Map[Str] = {XFX_XD_STORE: (xd_state / "fleet.sqlite").display()}
  let done = write_child(DONE, lane, lane.cwd, "completed", {
    prompt: "Boss lane", branch: "lane-a", result: accepted("proof\nACCEPTANCE: met"), worker: f"{lease_one}/w1", lease_epoch: 1,
  })?
  let blocked = write_child(BLOCKED, lane, tree_b, "failed", {
    prompt: "Blocked lane", branch: "lane-b", error: "quota exhausted", route_status: "exhausted",
    fallback_detail: "all subagent routes are exhausted", worker: f"{lease_two}/w1", lease_epoch: 2,
  })?
  # Boss calls cancel for a lane held in a blocked state and requires the Release object back.
  let report = decoded(["status", lane.cwd.display(), blocked], extra)?
  same_field("held state", report, ["state"], "blocked_fallback")?
  let drained = decoded(["cancel", lane.cwd.display(), blocked], extra)?
  has_keys("cancel release", drained, ["released", "note"])?
  xsh_test.expect(json.get(drained, ["released"])? is Bool, "released is a Bool")?
  xsh_test.same("held lane released", json.encode(json.get(drained, ["released"])?)?, "true")?
  xsh_test.expect(json.get(drained, ["note"])? is Str, "the held release carries a note")?
  # Boss's stop() ignores the output of cancel on a worker that is still holding; it still answers JSON.
  let stopped = decoded(["cancel", lane.cwd.display(), done], extra)?
  xsh_test.expect(json.get(stopped, ["note"])? is Str, "cancel on an ended lane carries a note")?
  Ok(())
}

proc campaign_ack_records_the_session() -> Result[Unit, Error] {
  let lane = new_lane("boss-ack")?
  state_home.mkdir()
  let id = write_child(ACKED, lane, lane.cwd, "completed", {result: accepted("ok"), prompt: "Acked lane"})?
  let ran = bridge(["campaign", "ack", id])?
  xsh_test.same_int(f"ack: {ran.err}", ran.code, 0)?
  xsh_test.same("ack output", ran.out, "")?
  let acked = fp"{state_home}/worker-campaign/acked"
  xsh_test.has("acked id", acked.read_text()?, id)?
  let source_text = fp"{checkout}/tools/session/boss_command.xsh".read_text()?
  xsh_test.has("the parent key Boss exports", source_text, "USR_BRIDGE_PARENT_ID")?
  Ok(())
}

proc boss_positional_verbs_reach_the_worker_commands() -> Result[Unit, Error] {
  let stub = fp"{temp}/stub"
  bridge_checkout.install(source, stub)?
  bridge_checkout.set_bridge(stub, false)?
  fp"{stub}/tools/session/boss_command.xsh".write("##! Shows the command.\n\n## Returns it.\nexport proc perform(command: Map[Any]) -> Result[Any, Error] { Ok(command) }\n")?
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
    let extra: Map[Str] = if verb == "start" { {USR_BRIDGE_PARENT_ID: BOSS_KEY} } else { {} }
    let ran = bridge_checkout.bridge(stub, argv, temp, settings(extra))?
    xsh_test.same_int(f"{verb}: {ran.err}", ran.code, 0)?
    let shown = json.decode(ran.out)?.require(Map[Any])?
    xsh_test.same(f"{verb} command", json.encode(shown.get("name")?)?, json.encode(verb)?)
    xsh_test.same(f"{verb} cwd", json.encode(shown.get("cwd")?)?, json.encode(tree)?)
  }
  let started = json.decode(bridge_checkout.bridge(stub, cases["start"] ?? [], temp, settings({USR_BRIDGE_PARENT_ID: BOSS_KEY}))?.out)?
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

proc start_admits_a_scoped_child_through_xfx() -> Result[Unit, Error] {
  let lane = new_lane("boss-start")?
  let profile_dir = fx_home / "profiles/worker"
  profile_dir.mkdir(parents: true)?
  let profile = json.decode((source / "dotfiles/base/.fx/profiles/worker/settings.json").read_text()?)?
  let closed = json.set(profile, ["providers", "opencode-go", "base_url"], "http://127.0.0.1:1/v1")?
  (profile_dir / "settings.json").write(json.encode(closed)?, mode: 0o600)?
  let files = fp"{temp}/boss-start-words"
  files.mkdir(parents: true)?
  let scope = {base_revision: lane.base, writable_paths: ["README"], acceptance_proof: "README says done", attempt_limit: 2, stop_on: "Scope change"}
  (files / "scope.json").write(json.encode(scope)?)?
  (files / "brief.md").write("Fix the README well")?
  let ran = bridge(["start", lane.cwd.display(), "Fix the README", "worker", f"{files}/scope.json", f"{files}/brief.md"],
                   {USR_BRIDGE_PARENT_ID: BOSS_KEY})?
  xsh_test.same_int(f"start: {ran.err}", ran.code, 0)?
  let started = json.decode(ran.out)?.require(Map[Any])?
  let id = json.get(started, ["session"])?.require(Str)?
  let record_path = fx_home / f"sessions/v2/{id}/child.json"
  for _ in range(200) {
    if record_path.exists() ?? false { break }
    time.sleep(25ms)?
  }
  let record = json.decode(record_path.read_text()?)?.require(Map[Any])?
  same_child_field("start child parent", record, "parent", BOSS_KEY)?
  same_child_field("start child workspace", record, "workspace", lane.root.display())?
  same_child_field("start child worktree", record, "worktree", lane.cwd.display())?
  same_child_field("start child base_revision", record, "base_revision", lane.base)?
  same_child_field("start child writable_paths", record, "writable_paths", ["README"])?
  same_child_field("start child attempt_limit", record, "attempt_limit", 2)?
  same_child_field("start child acceptance_proof", record, "acceptance_proof", "README says done")?
  same_child_field("start child stop_on", record, "stop_on", "Scope change")?
  same_child_field("start child model", record, "model", "deepseek-v4.1-flash")?
  same_child_field("start child effort", record, "effort", "high")?
  same_child_field("start child prompt", record, "prompt", "Fix the README\n\nFix the README well")?
  for _ in range(200) {
    let current = json.decode(record_path.read_text()?)?.require(Map[Any])?
    let state = json.encode(json.get(current, ["state"])?)? ?? ""
    if state in ["\"failed\"", "\"completed\"", "\"cancelled\""] { break }
    time.sleep(25ms)?
  }
  Ok(())
}

let cases = if args.len() > 0 { args } else { CASES }
var failures = 0
bridge_checkout.install(source, checkout)?
bridge_checkout.set_bridge(checkout, false)?
for name in cases {
  let result = match name {
    "campaign-list-json-carries-the-boss-session-fields" => campaign_list_json_carries_the_boss_session_fields()
    "status-json-carries-the-boss-report" => status_json_carries_the_boss_report()
    "pending-questions-are-reported-as-boss-reads-them" => pending_questions_are_reported_as_boss_reads_them()
    "cancel-prints-the-boss-release" => cancel_prints_the_boss_release()
    "campaign-ack-records-the-session" => campaign_ack_records_the_session()
    "boss-positional-verbs-reach-the-worker-commands" => boss_positional_verbs_reach_the_worker_commands()
    "start-admits-a-scoped-child-through-xfx" => start_admits_a_scoped_child_through_xfx()
    else => Err(xsh_test.TestError.Failed(f"unknown case: {name}"))
  }
  if !xsh_test.report(name, result) { failures += 1 }
}
exit 1 when failures > 0
print f"{cases.len()} cases passed"
