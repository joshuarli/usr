##! Bridge-free reporting fixtures for XFX and XD durable sessions: `inspect`, `watch` and `campaign`
##! answer from `$FX_HOME/sessions/v2/<id>/child.json`, the XFX journal (`xfx observe --json`), and a
##! real XD store (`xd.lease` and `xd.worker` records created through the XD module) without any
##! `.work/worker-bridge` state. Skips when no XD source or XFX executable is available.

use bridge_checkout
use xsh_test

type Fixture = {
  repo: Path,
  base: Str,
  home: Path,
  fx: Path,
  xfx_state: Path,
  xd_state: Path,
  store: Path,
  tree_completed: Path,
  tree_running: Path,
  tree_cancelled: Path,
  tree_question: Path,
  tree_interrupted: Path,
  lease_completed: Str,
  lease_running: Str,
  lease_cancelled: Str,
  lease_question: Str,
  lease_interrupted: Str,
  worker_completed: Str,
  worker_running: Str,
  worker_cancelled: Str,
  worker_question: Str,
  worker_interrupted: Str,
  pid_running: Int,
  pid_cancelled: Int,
  pid_question: Int,
}

type BridgeLane = {root: Path, cwd: Path, directory: Path, base: Str}
type Background = {child: ProcessHandle, out: Path}

const CASES = [
  "watch-reports-xfx-states-and-exit-codes", "inspect-reports-xfx-and-xd-records",
  "campaign-lists-xfx-and-bridge-sessions", "campaign-ack-and-wait-cover-xfx-sessions",
  "missing-sources-fall-back-to-bridge-records", "no-worker-bridge-state-is-created",
]
const COMPLETED = "11111111111111111111111111111111"
const QUESTION = "22222222222222222222222222222222"
const CANCELLED = "33333333333333333333333333333333"
const RUNNING = "44444444444444444444444444444444"
const INTERRUPTED = "55555555555555555555555555555555"
const UNKNOWN = "ffffffffffffffffffffffffffffffff"
const PARENT = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
const QUESTION_ID = "q1234abcd"
const QUESTION_TEXT = "Proceed with lane two?"
const COMPLETED_TEXT = "child one done\nACCEPTANCE: met"

let source = p".".resolve()?
let scratch = fs.tempdir()?
defer { scratch.close()? }
let temp = scratch.host_path()?.resolve()?
let checkout = fp"{temp}/checkout"
let quick = fp"{temp}/quick"
let state_home = fp"{temp}/state"

proc env_text(name: Str) -> Str? {
  match env.get(name) {
    Ok(value) => if value.trim() == "" { null } else { value }
    Err(_) => null,
  }
}

proc skip(reason: Str) {
  io.write_stderr(f"skip bridge-sessions-xd: {reason}\n")?
  exit 0
}

let home_env = env.get_or("HOME", "") ?? ""
let explicit_artifact = env_text("XFX_REAL_ARTIFACT")
let default_archive = f"{home_env}/repos/xfx/out/xfx-darwin-arm64.tar.xz"
let explicit_xd = env_text("XD_SRC")
let explicit_xfx = env_text("XFX_EXEC")
let default_xd = f"{home_env}/repos/laputa-systems/xd"
let extracted = fp"{temp}/xfx-archive"

proc archive_present(location: Str) -> Bool {
  (fp"{location}".is_file() ?? false)
}

proc extract_archive(location: Str, destination: Path) -> Result[Bool, Error] {
  destination.mkdir(parents: true)?
  let ran = xsh_test.exec(["tar", "-xJf", location, "-C", destination.display()], temp, limit: 240s)?
  Ok(ran.code == 0 and ((destination / "xd/xd.xsh").is_file() ?? false))
}

var xd_src = ""
var xfx_exec = ""
var used_archive = false
if explicit_artifact != null and archive_present(explicit_artifact ?? "") {
  if extract_archive(explicit_artifact ?? "", extracted)? {
    used_archive = true
    if explicit_xd == null { xd_src = (extracted / "xd").display() }
    if explicit_xfx == null { xfx_exec = (extracted / "xfx").display() }
  }
}
if xd_src == "" and explicit_xd != null and ((fp"{explicit_xd}" / "xd.xsh").is_file() ?? false) and ((fp"{explicit_xd}" / "xd/runtime.xsh").is_file() ?? false) {
  xd_src = explicit_xd ?? ""
}
if explicit_xfx != null {
  match process.which(explicit_xfx) {
    Ok(found) => { xfx_exec = found.display() },
    Err(_) => skip(f"XFX_EXEC {explicit_xfx} is not an executable"),
  }
}
if xd_src == "" and ((fp"{default_xd}" / "xd.xsh").is_file() ?? false) and ((fp"{default_xd}" / "xd/runtime.xsh").is_file() ?? false) {
  xd_src = default_xd
}
if xd_src == "" and !used_archive and archive_present(default_archive) {
  if extract_archive(default_archive, extracted)? { xd_src = (extracted / "xd").display() }
}
if xd_src == "" {
  skip("the XD checkout or packaged XFX archive is required (set XD_SRC or XFX_REAL_ARTIFACT)")
}
if xfx_exec == "" {
  match process.which("xfx") {
    Ok(found) => { xfx_exec = found.display() },
    Err(_) => skip("no XFX executable (set XFX_EXEC, XFX_REAL_ARTIFACT, or put xfx on PATH)"),
  }
}

proc settings(extra: Map[Str]) -> Map[Str] {
  let base: Map[Str] = {
    XDG_STATE_HOME: state_home.display(), WORKER_CAMPAIGN_ROOTS: "", PI_SUBAGENTS_TEMP_ROOT: f"{temp}/supervisor",
    HOME: (temp / "home").display(), TMPDIR: temp.display(),
  }
  {...base, ...extra}
}

proc bridge(argv: List[Str], extra: Map[Str] = {}, tree: Path = checkout) -> Result[xsh_test.Run, Error] {
  bridge_checkout.bridge(tree, argv, temp, settings(extra))
}

proc printed(argv: List[Str], code: Int, out: Str, extra: Map[Str] = {}) -> Result[Unit, Error] {
  let label = argv.join(" ")
  let ran = bridge(argv, extra)?
  xsh_test.same(f"{label} stderr", ran.err, "")?
  xsh_test.same(label, ran.out, out)?
  xsh_test.same_int(label, ran.code, code)
}

proc refused(argv: List[Str], code: Int, reason: Str, extra: Map[Str] = {}) -> Result[Unit, Error] {
  let label = argv.join(" ")
  let ran = bridge(argv, extra)?
  xsh_test.same_int(f"{label}: {ran.err}", ran.code, code)?
  xsh_test.same(f"{label} stdout", ran.out, "")?
  xsh_test.has(label, ran.err, reason)
}

proc background(argv: List[Str], out: Path, extra: Map[Str] = {}) -> Result[Background, Error] {
  let launcher = bridge_checkout.launcher(quick)
  let values: Map[Bytes] = {key: bytes.from_text(value) for {key, value} in settings(extra)}
  let child = spawn process.command_argv("/usr/bin/env", ["/usr/bin/env", @[word for name in bridge_checkout.MARKERS for word in ["-u", name]], launcher, @argv],
                                          cwd: temp, env: values, stdin: p"/dev/null", stdout: out, stderr: fp"{out}.err")?
  Ok(Background(child: child, out: out))
}

proc outcome(ran: Background) -> Result[Int, Error] {
  xsh_test.reaped([ran.child], 60s)?.exit_code()
}

proc gone() -> Result[Int, Error] {
  let child = spawn process.command_argv("true", ["true"])?
  let _ = xsh_test.reaped([child], 10s)?
  Ok(child.pid)
}

proc decoded(text: Str) -> Result[Any, Error] {
  json.decode(text)
}

proc at(value: Any, place: List[Any]) -> Str {
  let found = json.get(value, place, null)
  if found is Str { found } else if found == null { "" } else { json.encode(found) ?? "" }
}

proc int_at(value: Any, place: List[Any]) -> Int {
  let found = json.get(value, place, null)
  if found is Int { found } else { -1 }
}

proc list_at(value: Any, place: List[Any]) -> List[Any] {
  let found = json.get(value, place, null)
  if found is List[Any] { found } else { [] }
}

proc fact(label: Str, value: Any, place: List[Any], want: Any) -> Result[Unit, Error] {
  let shown = [if part is Str { part } else { json.encode(part) ?? "" } for part in place].join(".")
  xsh_test.same(f"{label} {shown}", json.encode(json.get(value, place, null))?, json.encode(want)?)
}

proc snapshot(argv: List[Str], extra: Map[Str] = {}) -> Result[Any, Error] {
  let ran = bridge(argv, extra)?
  xsh_test.same_int(f"{argv.join(" ")}: {ran.err}", ran.code, 0)?
  json.decode(ran.out)
}

proc write_child(fx: Path, id: Str, record: Map[Any]) -> Result[Unit, Error] {
  let directory = fx / f"sessions/v2/{id}"
  directory.mkdir(parents: true)?
  (directory / "child.json").write(json.encode(record)? + "\n", mode: 0o600)?
  Ok(())
}

proc write_journal(fx: Path, id: Str, workspace: Str, text: Str) -> Result[Unit, Error] {
  let directory = fx / f"sessions/v2/{id}"
  directory.mkdir(parents: true)?
  let row: Map[Any] = {
    request_id: "req-1", model: "deepseek-v4.1-flash", effort: "high", purpose: "primary", turn_id: 1, timestamp: 1767225650000,
    input_tokens: 120, output_tokens: 30, reasoning_tokens: 5, cache_read_tokens: 40, cache_write_tokens: 0, cache_epoch: "e1",
    status: "completed", unknown: [],
  }
  let lines = [
    json.encode({kind: "session_created", id: id, workspace: workspace, provider: "opencode-go", model: "deepseek-v4.1-flash", effort: "high", ts: 1767225600000})?,
    json.encode({kind: "turn_committed", turn: 1, ts: 1767225660000, messages: [{role: "user", content: "task"}, {role: "assistant", content: text}], usage: [row]})?,
  ]
  (directory / "log.jsonl").write(lines.join(separator: "\n") + "\n", mode: 0o600)?
  Ok(())
}

proc base_child(repo: Path, base: Str, state: Str, worktree: Path, extra: Map[Any]) -> Map[Any] {
  var record: Map[Any] = {
    v: 1, parent: PARENT, owner: PARENT, owner_history: [], workspace: repo.display(), prompt: "lane task",
    created_at: 1767225600000, updated_at: 1767225660000, model: "deepseek-v4.1-flash", effort: "high", state: state,
    mode: "background", attempts: 1, run: null, last_run: null, result: null, error: null, question: null, answer: null,
    steers: [], delivered: [], steer_count: 0, cancel_requested: false, worktree: worktree.display(), branch: null,
    base_revision: base, writable_paths: ["src"], attempt_limit: 1, acceptance_proof: "fixture", stop_on: "scope violation",
    lease: null, lease_epoch: null, worker: null, route: {provider: "opencode-go", model: "deepseek-v4.1-flash", effort: "high"},
    route_status: "selected", routes_tried: [], fallback_detail: null,
  }
  for {key, value} in extra { record[key] = value }
  record
}

proc worktree(root: Path, name: Str) -> Result[Path, Error] {
  let cwd = fp"{root}/.work/wt/{name}"
  cwd.parent().mkdir(parents: true)?
  let _ = bridge_checkout.git(root, ["worktree", "add", "-qb", f"lane-{name}", cwd.display()])?
  Ok(cwd)
}

proc prepare() -> Result[Fixture, Error] {
  let home = fp"{temp}/home"
  let fx = fp"{temp}/fx-home"
  let xfx_state = fp"{temp}/xfx-state"
  let xd_state = fp"{temp}/xd-state"
  let store = xd_state / "fleet.sqlite"
  let repo = fp"{temp}/repo"
  for directory in [home, fx, xfx_state, xd_state, repo] { directory.mkdir(parents: true)? }
  let _ = bridge_checkout.git(repo, ["init", "-q"])?
  fp"{repo}/README".write("original\n")?
  let _ = bridge_checkout.git(repo, ["add", "README"])?
  let _ = bridge_checkout.git(repo, ["commit", "-qm", "init"])?
  fp"{repo}/.git/info/exclude".write("/.work/\n")?
  let base = bridge_checkout.git(repo, ["rev-parse", "HEAD"])?
  let tree_completed = worktree(repo, "completed")?
  let tree_running = worktree(repo, "running")?
  let tree_cancelled = worktree(repo, "cancelled")?
  let tree_question = worktree(repo, "question")?
  let tree_interrupted = worktree(repo, "interrupted")?
  let xsh = applet.current_exe()?
  let maker = (source / "tools/subagent-bridge/test/make_xd_records.xsh").display()
  let ran = xsh_test.exec([xsh.display(), maker, store.display(), base, repo.display(),
    tree_completed.display(), COMPLETED, tree_running.display(), RUNNING, tree_cancelled.display(), CANCELLED,
    tree_question.display(), QUESTION, tree_interrupted.display(), INTERRUPTED], temp,
    overlay: {HOME: home.display(), XSH_MODULE_PATH: xd_src, XSH_PREPARED_CACHE: "off"},
    drop: ["XFX_XD_STORE", "XD_STATE_HOME", "XDG_STATE_HOME", "XD_SRC", "XFX_STATE_HOME", "FX_HOME"], limit: 180s)?
  if ran.code != 0 {
    return Err(xsh_test.TestError.Failed(f"make_xd_records.xsh failed ({ran.code}): {ran.out}{ran.err}"))
  }
  let summary = json.decode(ran.out.trim())?
  let lease_completed = at(summary, ["leases", "completed"])
  let lease_running = at(summary, ["leases", "running"])
  let lease_cancelled = at(summary, ["leases", "cancelled"])
  let lease_question = at(summary, ["leases", "question"])
  let lease_interrupted = at(summary, ["leases", "interrupted"])
  let worker_completed = at(summary, ["workers", "completed"])
  let worker_running = at(summary, ["workers", "running"])
  let worker_cancelled = at(summary, ["workers", "cancelled"])
  let worker_question = at(summary, ["workers", "question"])
  let worker_interrupted = at(summary, ["workers", "interrupted"])
  let pid_running = int_at(summary, ["pids", "running"])
  let pid_cancelled = int_at(summary, ["pids", "cancelled"])
  let pid_question = int_at(summary, ["pids", "question"])
  write_child(fx, COMPLETED, base_child(repo, base, "completed", tree_completed, {
    prompt: "Lane completed", result: {text: COMPLETED_TEXT, truncated: false, steps: 2, inputs: 200, outputs: 50},
    lease_epoch: 1, worker: worker_completed, last_run: {pid: 12345, start: "fixture", start_ms: 1767225600000},
  }))? 
  write_child(fx, QUESTION, base_child(repo, base, "question", tree_question, {
    prompt: "Lane question", question: {id: QUESTION_ID, text: QUESTION_TEXT, asked_at: 1767225700000, answered_at: null},
    updated_at: 1767225700000, lease: lease_question, lease_epoch: 1, worker: worker_question,
  }))? 
  write_child(fx, CANCELLED, base_child(repo, base, "cancelled", tree_cancelled, {
    prompt: "Lane cancelled", cancel_requested: true, lease_epoch: 1, worker: worker_cancelled,
  }))? 
  write_child(fx, RUNNING, base_child(repo, base, "running", tree_running, {
    prompt: "Lane running", lease: lease_running, lease_epoch: 1, worker: worker_running,
  }))? 
  write_child(fx, INTERRUPTED, base_child(repo, base, "running", tree_interrupted, {
    prompt: "Lane interrupted", lease_epoch: 1, worker: worker_interrupted,
  }))? 
  write_journal(fx, COMPLETED, repo.display(), COMPLETED_TEXT)?
  write_journal(fx, QUESTION, repo.display(), "child two asked a question")?
  write_journal(fx, CANCELLED, repo.display(), "child three cancelled")?
  write_journal(fx, RUNNING, repo.display(), "child four started")?
  write_journal(fx, INTERRUPTED, repo.display(), "child five started")?
  Ok(Fixture(
    repo: repo, base: base, home: home, fx: fx, xfx_state: xfx_state, xd_state: xd_state, store: store,
    tree_completed: tree_completed, tree_running: tree_running, tree_cancelled: tree_cancelled, tree_question: tree_question,
    tree_interrupted: tree_interrupted, lease_completed: lease_completed, lease_running: lease_running, lease_cancelled: lease_cancelled,
    lease_question: lease_question, lease_interrupted: lease_interrupted, worker_completed: worker_completed, worker_running: worker_running,
    worker_cancelled: worker_cancelled, worker_question: worker_question, worker_interrupted: worker_interrupted,
    pid_running: pid_running, pid_cancelled: pid_cancelled, pid_question: pid_question,
  ))
}

let fixture = prepare()?
defer {
  for pid in [fixture.pid_running, fixture.pid_cancelled, fixture.pid_question] {
    if pid > 0 { let _ = process.kill_group(pid, signal: "KILL") }
  }
}
let fixture_env_full: Map[Str] = {
  HOME: fixture.home.display(), FX_HOME: fixture.fx.display(), XFX_STATE_HOME: fixture.xfx_state.display(),
  XD_STATE_HOME: fixture.xd_state.display(), XFX_XD_STORE: fixture.store.display(), XD_SRC: xd_src, XFX_EXEC: xfx_exec,
}
let root = fixture.repo.display()

proc merged(base: Map[Str], extra: Map[Str]) -> Map[Str] {
  {...base, ...extra}
}

proc watch_reports_xfx_states_and_exit_codes() -> Result[Unit, Error] {
  for item in [[COMPLETED, "succeeded"], [QUESTION, "running"], [CANCELLED, "cancelled"], [RUNNING, "running"], [INTERRUPTED, "interrupted"], [UNKNOWN, "unknown"], ["bad", "unknown"]] {
    printed(["watch", "--state", root, item[0]], 0, item[1] + "\n", fixture_env_full)?
  }
  printed(["watch", root, COMPLETED], 0, "finished: succeeded\nchild one done\nACCEPTANCE: met\n", fixture_env_full)?
  printed(["watch", root, CANCELLED], 0, "finished: cancelled\nchild three cancelled\n", fixture_env_full)?
  let gone_ran = bridge(["watch", root, INTERRUPTED], fixture_env_full)?
  xsh_test.same_int("interrupted exit", gone_ran.code, 3)?
  xsh_test.same("interrupted stderr", gone_ran.err, "")?
  xsh_test.expect(gone_ran.out.starts_with("exited without terminal result (pid ") and
                  gone_ran.out.ends_with("; last event: message: child five started\n"), f"interrupted output: {json.encode(gone_ran.out)?}")?
  printed(["watch", root, QUESTION], 5, f"pending question {QUESTION_ID} (question): {QUESTION_TEXT}\n"
          + f"answer: xfx subagent action=answer session={QUESTION} question={QUESTION_ID} text=TEXT\n", fixture_env_full)?
  printed(["watch", root, RUNNING, "0"], 2, "stalled: no executor output for 0 min; last event: message: child four started\n", fixture_env_full)?
  Ok(())
}

proc inspect_reports_xfx_and_xd_records() -> Result[Unit, Error] {
  let completed = snapshot(["inspect", root, COMPLETED], fixture_env_full)?
  fact("completed", completed, ["id"], COMPLETED)?
  fact("completed", completed, ["title"], "Lane completed")?
  fact("completed", completed, ["worktree"], fixture.tree_completed.display())?
  fact("completed", completed, ["backend"], "xd")?
  fact("completed", completed, ["model"], "deepseek-v4.1-flash")?
  fact("completed", completed, ["effort"], "high")?
  fact("completed", completed, ["execution_state"], "succeeded")?
  fact("completed", completed, ["attention"], "finished")?
  fact("completed", completed, ["last_assistant_text"], COMPLETED_TEXT)?
  fact("completed", completed, ["base_revision"], fixture.base)?
  fact("completed", completed, ["head"], fixture.base)?
  fact("completed", completed, ["changed_paths"], [])?
  fact("completed", completed, ["out_of_scope_paths"], [])?
  fact("completed", completed, ["head_unchanged"], true)?
  fact("completed", completed, ["acceptance_claim"], "met")?
  fact("completed", completed, ["stop_condition_valid"], false)?
  fact("completed", completed, ["incomplete_reason"], null)?
  fact("completed", completed, ["reason"], null)?
  fact("completed", completed, ["xd_lease", "task_id"], fixture.lease_completed)?
  fact("completed", completed, ["xd_lease", "state"], "free")?
  fact("completed", completed, ["xd_lease", "epoch"], 1)?
  fact("completed", completed, ["xd_worker", "task_id"], fixture.worker_completed)?
  fact("completed", completed, ["xd_worker", "phase"], "exited")?
  fact("completed", completed, ["xd_worker", "task_phase"], "done")?
  fact("completed", completed, ["xd_worker", "verdict"], "completed")?
  fact("completed", completed, ["xd_worker", "exit"], 0)?
  let from_lane = snapshot(["inspect", fixture.tree_completed.display(), COMPLETED], fixture_env_full)?
  fact("from lane", from_lane, ["id"], COMPLETED)?
  fact("from lane", from_lane, ["execution_state"], "succeeded")?

  let asked = snapshot(["inspect", root, QUESTION], fixture_env_full)?
  fact("question", asked, ["execution_state"], "running")?
  fact("question", asked, ["attention"], "needs_attention")?
  fact("question", asked, ["pending_questions", 0, "id"], QUESTION_ID)?
  fact("question", asked, ["pending_questions", 0, "reason"], "question")?
  fact("question", asked, ["pending_questions", 0, "body"], QUESTION_TEXT)?
  fact("question", asked, ["reason"], f"Worker question {QUESTION_ID} (question): {QUESTION_TEXT}")?
  fact("question", asked, ["xd_lease", "state"], "held")?
  fact("question", asked, ["xd_lease", "holder"], QUESTION)?
  fact("question", asked, ["xd_worker", "phase"], "running")?

  let gone = snapshot(["inspect", root, INTERRUPTED], fixture_env_full)?
  fact("interrupted", gone, ["execution_state"], "interrupted")?
  fact("interrupted", gone, ["attention"], "gone")?
  fact("interrupted", gone, ["xd_worker", "task_phase"], "done")?
  fact("interrupted", gone, ["xd_worker", "verdict"], "completed")?
  fact("interrupted", gone, ["xd_lease", "state"], "free")?
  xsh_test.expect(at(gone, ["error"]) != "", f"interrupted error: {json.encode(gone)?}")?

  let running = snapshot(["inspect", root, RUNNING], fixture_env_full)?
  fact("running", running, ["execution_state"], "running")?
  fact("running", running, ["attention"], "active")?
  fact("running", running, ["xd_lease", "state"], "held")?
  fact("running", running, ["xd_lease", "holder"], RUNNING)?
  fact("running", running, ["xd_worker", "phase"], "running")?
  fact("running", running, ["xd_worker", "task_phase"], "sleeping")?

  refused(["inspect", root, UNKNOWN], 1, "no record at", fixture_env_full)?
  refused(["inspect", root, "bad"], 1, "Invalid worker ID", fixture_env_full)?
  let other = fp"{temp}/other-repo"
  other.mkdir(parents: true)?
  let _ = bridge_checkout.git(other, ["init", "-q"])?
  let other_root = other.display()
  refused(["inspect", other_root, COMPLETED], 1, "belongs to a different repository", fixture_env_full)?
  Ok(())
}

proc bridge_lane(name: Str) -> Result[BridgeLane, Error] {
  let lane_root = fp"{temp}/{name}"
  lane_root.mkdir(parents: true)?
  let _ = bridge_checkout.git(lane_root, ["init", "-q"])?
  fp"{lane_root}/README".write("original\n")?
  let _ = bridge_checkout.git(lane_root, ["add", "README"])?
  let _ = bridge_checkout.git(lane_root, ["commit", "-qm", "init"])?
  fp"{lane_root}/.git/info/exclude".write("/.work/\n")?
  let cwd = worktree(lane_root, "a")?
  let directory = fp"{lane_root}/.work/worker-bridge"
  directory.mkdir(parents: true)?
  let base = bridge_checkout.git(cwd, ["rev-parse", "HEAD"])?
  let log = fp"{directory}/lane-1.ndjson"
  log.write("{\"type\":\"thread.started\",\"thread_id\":\"thread\"}\n{\"type\":\"item.completed\",\"item\":{\"type\":\"agent_message\",\"text\":\"bridge done\"}}\n{\"type\":\"turn.completed\"}\n")?
  let pin = {model: "gpt-6.1-terra", effort: "high"}
  let pi = {providerID: "opencode-go", id: "deepseek-v4.1-flash", variant: "high"}
  let dead = gone()?
  let record: Map[Any] = {
    schema_version: 5, id: "usrw_01234567-89ab-cdef-0123-456789000001", cwd: cwd.display(), title: "Bridge lane", task: "Do the task", tier: "worker",
    scope: {base_revision: base, writable_paths: ["README"], acceptance_proof: "Run the check", attempt_limit: 2, stop_on: "Scope change"},
    plan: {kind: "codex-last", pi: [pi], codex: pin}, attempts: 1,
    execution: {kind: "process", executor: "codex", selection: pin, run: {pid: dead, output: log.display(), errors: f"{directory}/lane-1.stderr", started_at: "2026-11-09T00:00:00.000Z"}},
  }
  (directory / "usrw_01234567-89ab-cdef-0123-456789000001.json").write(json.encode(record)?)?
  Ok(BridgeLane(root: lane_root, cwd: cwd, directory: directory, base: base))
}

proc campaign_lists_xfx_and_bridge_sessions() -> Result[Unit, Error] {
  let listed = bridge(["campaign", "list", root], fixture_env_full)?
  xsh_test.same_int(f"campaign list: {listed.err}", listed.code, 0)?
  xsh_test.same("campaign list stderr", listed.err, "")?
  let lines = listed.out.lines()
  xsh_test.same_int("campaign list lines", lines.len(), 5)?
  let expected = [
    [COMPLETED, "succeeded", fixture.tree_completed.display()], [QUESTION, "running", fixture.tree_question.display()],
    [CANCELLED, "cancelled", fixture.tree_cancelled.display()], [RUNNING, "running", fixture.tree_running.display()],
    [INTERRUPTED, "interrupted", fixture.tree_interrupted.display()],
  ]
  for index in range(5) {
    let words = lines[index].split(" ")
    xsh_test.expect(words.len() >= 4 and words[0] == expected[index][0] and words[1] == expected[index][1] and words[3] == expected[index][2],
                    f"campaign list line {index}: {json.encode(lines[index])?}")?
  }

  let entries = snapshot(["campaign", "list", "--json", root], fixture_env_full)?.require(List[Any])?
  xsh_test.same_int("campaign json entries", entries.len(), 5)?
  let completed = entries[0]
  fact("json completed", completed, ["id"], COMPLETED)?
  fact("json completed", completed, ["execution_state"], "succeeded")?
  fact("json completed", completed, ["attention"], "finished")?
  fact("json completed", completed, ["backend"], "xd")?
  fact("json completed", completed, ["title"], "Lane completed")?
  fact("json completed", completed, ["worktree"], fixture.tree_completed.display())?
  fact("json completed", completed, ["acceptance_claim"], "met")?
  fact("json completed", completed, ["changed_paths"], [])?
  fact("json completed", completed, ["xd_worker", "verdict"], "completed")?
  fact("json completed", completed, ["xd_lease", "state"], "free")?
  let asked = entries[1]
  fact("json question", asked, ["execution_state"], "running")?
  fact("json question", asked, ["attention"], "needs_attention")?
  fact("json question", asked, ["pending_questions", 0, "id"], QUESTION_ID)?
  fact("json question", asked, ["xd_lease", "state"], "held")?
  let cancelled = entries[2]
  fact("json cancelled", cancelled, ["execution_state"], "cancelled")?
  fact("json cancelled", cancelled, ["attention"], "finished")?
  fact("json cancelled", cancelled, ["xd_worker", "verdict"], "cancelled")?
  let running = entries[3]
  fact("json running", running, ["execution_state"], "running")?
  fact("json running", running, ["attention"], "active")?
  fact("json running", running, ["xd_lease", "state"], "held")?
  let gone = entries[4]
  fact("json interrupted", gone, ["execution_state"], "interrupted")?
  fact("json interrupted", gone, ["attention"], "gone")?

  printed(["campaign", "wait", root], 0,
          f"{COMPLETED} succeeded {fixture.tree_completed.display()} Lane completed\n"
          + f"{QUESTION} running {fixture.tree_question.display()} Lane question\n"
          + f"{CANCELLED} cancelled {fixture.tree_cancelled.display()} Lane cancelled\n"
          + f"{INTERRUPTED} interrupted {fixture.tree_interrupted.display()} Lane interrupted\n", fixture_env_full)?

  let lane = bridge_lane("mixed")?
  let lane_root = lane.root.display()
  let both_ran = bridge(["campaign", "list", "--json", root, lane_root], fixture_env_full)?
  xsh_test.same_int(f"mixed list: {both_ran.err}", both_ran.code, 0)?
  let mixed = json.decode(both_ran.out)?.require(List[Any])?
  xsh_test.same_int("mixed entries", mixed.len(), 6)?
  fact("mixed bridge", mixed[5], ["title"], "Bridge lane")?
  fact("mixed bridge", mixed[5], ["execution_state"], "succeeded")?
  let by_env = snapshot(["campaign", "list", "--json"], merged(fixture_env_full, {WORKER_CAMPAIGN_ROOTS: f"{lane_root}:{root}"}))?.require(List[Any])?
  xsh_test.same_int("env roots", by_env.len(), 6)?
  Ok(())
}

proc campaign_ack_and_wait_cover_xfx_sessions() -> Result[Unit, Error] {
  let ack_state = fp"{temp}/ack-state"
  let acked_env = merged(fixture_env_full, {XDG_STATE_HOME: ack_state.display()})
  printed(["campaign", "ack", COMPLETED, QUESTION, CANCELLED, INTERRUPTED], 0, "", acked_env)?
  let file = ack_state / "worker-campaign" / "acked"
  let ids = ([COMPLETED, QUESTION, CANCELLED, INTERRUPTED] |> sort())
  xsh_test.same("ack file", file.read_text()?, ids.join("\n") + "\n")?
  xsh_test.same_int(f"mode {file}", fs.stat(file)?.mode.bit_and(0o777), 0o600)?
  xsh_test.same_int(f"mode {file.parent()}", fs.stat(file.parent())?.mode.bit_and(0o777), 0o700)?
  xsh_test.same_int(f"mode {ack_state}", fs.stat(ack_state)?.mode.bit_and(0o777), 0o700)?
  let started = time.now()
  printed(["campaign", "wait", "--timeout", "1s", root], 2, "tick: 1 running\n", acked_env)?
  xsh_test.expect(time.now() - started >= 1000, "the ack timeout ended early")?

  let waiting = background(["campaign", "wait", root], fp"{temp}/wait.out", acked_env)?
  time.sleep(500ms)?
  xsh_test.running("campaign wait", waiting.child)?
  # Complete the running child's durable record.
  let path = fixture.fx / f"sessions/v2/{RUNNING}/child.json"
  let record = json.decode(path.read_text()?)?.require(Map[Any])?
  var updated = record
  updated["state"] = "completed"
  updated["result"] = {text: "child four done\nACCEPTANCE: met", truncated: false, steps: 1, inputs: 10, outputs: 5}
  updated["lease"] = null
  updated["updated_at"] = time.now()
  let staged = path.parent() / "child.json.new"
  staged.write(json.encode(updated)? + "\n", mode: 0o600)?
  staged.rename(to: path, overwrite: true)?
  xsh_test.same_int("campaign wait", outcome(waiting)?, 0)?
  xsh_test.same("campaign wait output", waiting.out.read_text()?, f"{RUNNING} succeeded {fixture.tree_running.display()} Lane running\n")?
  printed(["campaign", "wait", root], 0, f"{RUNNING} succeeded {fixture.tree_running.display()} Lane running\n", acked_env)?
  printed(["campaign", "ack", RUNNING], 0, "", acked_env)?
  printed(["campaign", "wait", "--timeout", "1s", root], 2, "tick: 0 running\n", acked_env)?
  # Listing still includes acknowledged sessions, like the bridge's campaign list.
  let entries = snapshot(["campaign", "list", "--json", root], acked_env)?.require(List[Any])?
  xsh_test.same_int("acked still listed", entries.len(), 5)?
  Ok(())
}

proc missing_sources_fall_back_to_bridge_records() -> Result[Unit, Error] {
  let empty_fx = fp"{temp}/empty-fx"
  let missing_env = merged(fixture_env_full, {FX_HOME: empty_fx.display()})
  printed(["watch", "--state", root, COMPLETED], 0, "unknown\n", missing_env)?
  let watched = bridge(["watch", root, COMPLETED], missing_env)?
  xsh_test.same_int("missing fx watch exit", watched.code, 4)?
  xsh_test.expect(watched.out.starts_with(f"{COMPLETED}: "), f"missing fx watch: {json.encode(watched.out)?}")?
  xsh_test.has("missing fx watch", watched.out, "FX_HOME session store is missing")?
  xsh_test.expect(watched.out.ends_with("; inspect worker_status\n"), watched.out)?
  refused(["inspect", root, COMPLETED], 1, "FX_HOME session store is missing", missing_env)?
  printed(["campaign", "list", "--json", root], 0, "[]\n", missing_env)?
  let lane = bridge_lane("fallback")?
  let lane_root = lane.root.display()
  let listed = bridge(["campaign", "list", lane_root], missing_env)?
  xsh_test.same_int(f"bridge-only list: {listed.err}", listed.code, 0)?
  xsh_test.expect("usrw_01234567-89ab-cdef-0123-456789000001 succeeded" in listed.out and lane.cwd.display() in listed.out,
                  f"bridge-only list: {json.encode(listed.out)?}")?

  let broken_xd = merged(fixture_env_full, {XFX_XD_STORE: (temp / "missing.sqlite").display(), XD_STATE_HOME: (temp / "empty-xd").display()})
  printed(["watch", "--state", root, INTERRUPTED], 0, "unknown\n", broken_xd)?
  let interrupted = bridge(["watch", root, INTERRUPTED], broken_xd)?
  xsh_test.same_int("missing xd watch exit", interrupted.code, 4)?
  xsh_test.has("missing xd watch", interrupted.out, "XD store is missing")?
  refused(["inspect", root, INTERRUPTED], 1, "XD store is missing", broken_xd)?
  Ok(())
}

proc no_worker_bridge_state_is_created() -> Result[Unit, Error] {
  xsh_test.expect(!((fixture.repo / ".work/worker-bridge").exists() ?? false), "the XFX repository has .work/worker-bridge")?
  for tree in [fixture.tree_completed, fixture.tree_running, fixture.tree_cancelled, fixture.tree_question, fixture.tree_interrupted] {
    xsh_test.expect(!((tree / ".work/worker-bridge").exists() ?? false), f"{tree} has .work/worker-bridge")?
  }
  xsh_test.expect(!((fixture.home / "worker-bridge").exists() ?? false), "HOME has worker-bridge state")?
  let names = [entry.name for entry in fs.children(fixture.fx / "sessions/v2")?] |> sort()
  let expected = ([COMPLETED, QUESTION, CANCELLED, RUNNING, INTERRUPTED] |> sort())
  xsh_test.same("child records", json.encode(names)?, json.encode(expected)?)?
  Ok(())
}

proc run_case(name: Str) -> Result[Unit, Error] {
  match name {
    "watch-reports-xfx-states-and-exit-codes" => watch_reports_xfx_states_and_exit_codes()
    "inspect-reports-xfx-and-xd-records" => inspect_reports_xfx_and_xd_records()
    "campaign-lists-xfx-and-bridge-sessions" => campaign_lists_xfx_and_bridge_sessions()
    "campaign-ack-and-wait-cover-xfx-sessions" => campaign_ack_and_wait_cover_xfx_sessions()
    "missing-sources-fall-back-to-bridge-records" => missing_sources_fall_back_to_bridge_records()
    "no-worker-bridge-state-is-created" => no_worker_bridge_state_is_created()
    else => Err(xsh_test.TestError.Failed(f"unknown case: {name}")),
  }
}

bridge_checkout.install(source, checkout)?
bridge_checkout.install(source, quick)?
let pace_file = fp"{quick}/tools/subagent-bridge/src/campaign.xsh"
let pace_text = pace_file.read_text()?
xsh_test.same_int("campaign poll", pace_text.split("const POLL_MS = 10000").len(), 2)?
pace_file.write(pace_text.replace("const POLL_MS = 10000", with: "const POLL_MS = 50"))?
let cases = if args.len() > 0 { args } else { CASES }
var failures = 0
for name in cases {
  if !xsh_test.report(name, run_case(name)) { failures += 1 }
}
exit 1 when failures > 0
print f"{cases.len()} cases passed"
