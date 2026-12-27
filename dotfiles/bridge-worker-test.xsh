##! The life of a worker session through the launcher: start, status, correction, steering, end and recovery, with a fake Codex as the only route.

use bridge_checkout
use bridge_lab
use xsh_test

const CASES = [
  "a-correction-goes-on-in-the-same-session",
  "a-parent-can-add-two-attempts",
  "a-bad-start-leaves-nothing-behind",
  "no-route-leaves-the-worktree-free",
  "work-outside-the-scope-stops-the-session",
  "a-worker-may-commit-on-its-lane",
  "a-used-up-provider-blocks-the-session-and-the-next-start",
  "a-used-up-provider-keeps-partial-work",
  "quota-in-a-report-is-not-a-provider-error",
  "an-end-without-a-verdict-goes-on-for-free-twice",
  "a-stop-without-cause-goes-on-by-itself",
  "a-listed-stop-is-an-end",
  "a-steer-ends-the-turn-and-goes-on-with-the-note",
  "a-steer-has-its-limits",
  "a-steer-that-was-cut-off-is-settled",
  "cancel-ends-the-worker-and-frees-the-worktree",
  "a-killed-worker-is-not-replaced",
  "a-switch-stops-new-turns-but-not-the-end",
  "a-removed-worktree-still-has-a-status",
  "a-session-changes-owner-once-the-old-one-is-gone",
  "a-full-host-costs-no-attempt",
  "one-worktree-takes-one-worker",
  "a-session-lock-is-respected",
]

const OWNER = "11111111-1111-4111-8111-111111111111"
const NEXT_OWNER = "22222222-2222-4222-8222-222222222222"

let source = p".".resolve()?
let scratch = fs.tempdir()?
defer { scratch.close()? }
let temp = scratch.host_path()?.resolve()?

proc new_lab(name: Str) -> Result[bridge_lab.Lab, Error] {
  bridge_lab.create(source, temp, name)
}

proc words(lab: bridge_lab.Lab, turn: Int) -> Result[Str, Error] {
  bridge_lab.written(lab, f"codex.{turn}.args")
}

proc correction() -> Result[Unit, Error] {
  let lab = new_lab("correction")?
  let answer = bridge_lab.ask(lab, bridge_lab.start_words(lab, lab.work, scope: {attempt_limit: 2})?, changes: {USR_BRIDGE_PARENT_ID: "parent-1"})?
  let id = bridge_lab.at(answer, ["session_id"])
  bridge_lab.shows("the admission", answer, {status: "admitted", backend: "codex", watch: f"subagent-bridge watch \"{lab.repository}\" {id}", fallback_reason: "", run_deadline_ms: ""})?
  let done = bridge_lab.ended(lab, id)?
  bridge_lab.shows("the end", done, {
    state: "succeeded", attention: "finished", acceptance_claim: "met", acceptance_blocked: "false", changed_paths: "[]", head_unchanged: "true",
    head_on_lane: "true", last_assistant_text: "proof\nACCEPTANCE: met", tier: "worker", error: "",
  })?
  let record = json.read(lab.state / f"{id}.json")?
  bridge_lab.shows("the record", record, {admitting_parent: "parent-1", lane_branch: "lane-a", title: "Lane", task: "build the thing\n", attempts: "1"})?
  let first = words(lab, 1)?
  let model = bridge_lab.at(done, ["model"])
  for text in [f"Use only worktree {lab.work} at base revision", "Writable paths: src/", "Required acceptance proof: make check exits 0", "Stop on: scope expansion; new dependency",
               f"Co-Authored-By: openai/{model}", "build the thing", "call create_goal", "do not amend or rewrite commits"] {
    xsh_test.has("the first prompt", first, text)?
  }
  let _ = bridge_lab.ask(lab, bridge_lab.about(lab, "resume", id, text: "also fix the edge case")?)?
  let _ = bridge_lab.ended(lab, id)?
  let second = words(lab, 2)?
  xsh_test.has("the later turn", second, "resume\nthread-1\n")?
  xsh_test.has("the later turn", second, "Required acceptance proof: make check exits 0")?
  xsh_test.has("the later turn", second, "SAME-SCOPE CORRECTION ONLY: also fix the edge case")?
  bridge_lab.refuses(lab, "a third attempt", bridge_lab.about(lab, "resume", id, text: "more")?, "Task attempt limit reached")?
  xsh_test.same_int("the turns", bridge_lab.turns(lab, "codex"), 2)?
  let _ = bridge_lab.start(lab)?
}

proc extension() -> Result[Unit, Error] {
  let lab = new_lab("extension")?
  let id = bridge_lab.start(lab)?
  let _ = bridge_lab.ended(lab, id)?
  bridge_lab.refuses(lab, "a turn without a reason to add one", bridge_lab.about(lab, "resume", id, text: "more")?, "Task attempt limit reached")?
  let extended = bridge_lab.ask(lab, bridge_lab.about(lab, "resume", id, text: "more", more: ["--extend-attempts", "2", "--reason", "reviewed the diff"])?)?
  xsh_test.same("the extension", bridge_lab.at(extended, ["extension_used"]), "true")?
  bridge_lab.shows("the status", bridge_lab.ended(lab, id)?, {attempt_extensions: "2", continuations: "0"})?
  bridge_lab.refuses(lab, "a third added attempt", bridge_lab.about(lab, "resume", id, text: "more", more: ["--extend-attempts", "1", "--reason", "again"])?, "Attempt extension limit reached")?
  let _ = bridge_lab.ask(lab, bridge_lab.about(lab, "resume", id, text: "the second one")?)?
  let _ = bridge_lab.ended(lab, id)?
  bridge_lab.refuses(lab, "a fourth attempt", bridge_lab.about(lab, "resume", id, text: "more")?, "Task attempt limit reached")
}

proc refused_starts() -> Result[Unit, Error] {
  let lab = new_lab("refused")?
  let given = bridge_lab.start_words(lab, lab.work)?
  let primary = bridge_lab.start_words(lab, lab.repository)?
  bridge_lab.refuses(lab, "the primary checkout", primary, "worktree")?
  for tier in ["god", "genius"] { bridge_lab.refuses(lab, tier, [@given[..3], tier, @given[4..]], "tier")? }
  bridge_lab.refuses(lab, "a malformed parent", given, "USR_BRIDGE_PARENT_ID must be one line", changes: {USR_BRIDGE_PARENT_ID: "unknown"})?
  (lab.work / "stray").write("x")?
  bridge_lab.refuses(lab, "a dirty worktree", given, "Worker worktree must start clean")?
  (lab.work / "stray").remove()?
  bridge_lab.refuses(lab, "another revision", bridge_lab.start_words(lab, lab.work, scope: {base_revision: "0".repeat(40)?})?, "differs from HEAD")?
  bridge_lab.refuses(lab, "a native session", given, "delegation", changes: {USR_DELEGATION: "native"})?
  bridge_lab.routes(lab, [])?
  bridge_lab.refuses(lab, "no route", given, "No enabled routes for this tier in harnesses.json")?
  bridge_lab.routes(lab, ["codex"])?
  bridge_lab.refuses(lab, "Codex without its worker switch", given, "No enabled routes for this tier in harnesses.json")?
  bridge_checkout.set_bridge(lab.checkout, false)?
  bridge_lab.refuses(lab, "a bridge that is off", given, "disabled")?
  xsh_test.same("the records", bridge_lab.records(lab)?.join(" "), "")?
  xsh_test.same_int("the turns", bridge_lab.turns(lab, "codex"), 0)?
  xsh_test.expect(!(lab.root / "logins").exists()?, "a refused start asked Codex")
}

proc no_route() -> Result[Unit, Error] {
  let lab = new_lab("no-route")?
  (lab.root / "login").write("Not logged in\n")?
  bridge_lab.refuses(lab, "Codex without a login", bridge_lab.start_words(lab, lab.work)?, "No enabled route could take the worker, so none started: codex (unavailable)")?
  xsh_test.same("the records", bridge_lab.records(lab)?.join(" "), "")?
  (lab.root / "login").write("Logged in using ChatGPT\n")?
  let _ = bridge_lab.ended(lab, bridge_lab.start(lab)?)?
}

proc drift() -> Result[Unit, Error] {
  let lab = new_lab("drift")?
  bridge_lab.step(lab, "codex", "mkdir -p src && echo x >src/fine && echo x >elsewhere\nsay 'proof\\nACCEPTANCE: met'")?
  let id = bridge_lab.start(lab, scope: {attempt_limit: 2})?
  bridge_lab.shows("the stray file", bridge_lab.ended(lab, id)?, {out_of_scope_paths: "[\"elsewhere\"]", changed_paths: "[\"elsewhere\",\"src/fine\"]", acceptance_blocked: "true"})?
  bridge_lab.refuses(lab, "a correction", bridge_lab.about(lab, "resume", id, text: "more")?, "out-of-scope: elsewhere")?
  (lab.work / "elsewhere").remove()?
  let _ = bridge_checkout.git(lab.work, ["switch", "-qc", "other"])?
  let _ = bridge_checkout.git(lab.work, ["add", "src"])?
  let _ = bridge_checkout.git(lab.work, ["commit", "-qm", "feat: fine"])?
  bridge_lab.shows("another branch", bridge_lab.status(lab, id)?, {head_on_lane: "false", acceptance_blocked: "true"})?
  bridge_lab.refuses(lab, "a correction off the lane", bridge_lab.about(lab, "resume", id, text: "more")?, "Cannot resume changed HEAD")?
  xsh_test.same_int("the turns", bridge_lab.turns(lab, "codex"), 1)
}

proc commits() -> Result[Unit, Error] {
  let lab = new_lab("commits")?
  bridge_lab.step(lab, "codex", "mkdir -p src && echo x >src/fine && git add src && git -c user.name=t -c user.email=t@example.invalid commit -qm 'feat: fine'\nsay 'proof\\nACCEPTANCE: met'", turn: 1)?
  let id = bridge_lab.start(lab, scope: {attempt_limit: 2})?
  bridge_lab.shows("the commit", bridge_lab.ended(lab, id)?, {commits_since_base: "1", head_unchanged: "false", head_on_lane: "true", acceptance_blocked: "false", changed_paths: "[\"src/fine\"]"})?
  let _ = bridge_lab.ask(lab, bridge_lab.about(lab, "resume", id, text: "more")?)?
  let _ = bridge_lab.ended(lab, id)?
  xsh_test.same_int("the turns", bridge_lab.turns(lab, "codex"), 2)
}

proc quota() -> Result[Unit, Error] {
  let lab = new_lab("quota")?
  bridge_lab.step(lab, "codex", f"fail '{bridge_lab.QUOTA}'")?
  let id = bridge_lab.start(lab)?
  let blocked = bridge_lab.ended(lab, id)?
  bridge_lab.shows("the block", blocked, {state: "blocked_fallback", attention: "needs_attention"})?
  bridge_lab.shows("a later look", bridge_lab.status(lab, id)?, {state: "blocked_fallback"})?
  xsh_test.same_int("the turns", bridge_lab.turns(lab, "codex"), 1)?
  bridge_lab.refuses(lab, "a turn of a blocked session", bridge_lab.about(lab, "resume", id, text: "more")?, "")?
  let lane = bridge_lab.at(bridge_lab.ask(lab, ["model-check", lab.repository.display(), "worker"])?, ["primary"])
  xsh_test.expect("exhausted until" in lane and "\"available\":false" in lane, lane)?
  bridge_lab.shows("the release", bridge_lab.ask(lab, bridge_lab.about(lab, "cancel", id)?)?, {released: "true", interrupted: "false"})?
  bridge_lab.refuses(lab, "the next start", bridge_lab.start_words(lab, lab.work)?, "codex (exhausted until")?
  xsh_test.same_int("the turns", bridge_lab.turns(lab, "codex"), 1)
}

proc partial() -> Result[Unit, Error] {
  let lab = new_lab("partial")?
  bridge_lab.step(lab, "codex", f"mkdir -p src && echo x >src/half\nfail '{bridge_lab.QUOTA}'")?
  let id = bridge_lab.start(lab)?
  bridge_lab.shows("the block", bridge_lab.ended(lab, id)?, {state: "blocked_partial_work", changed_paths: "[\"src/half\"]"})?
  xsh_test.expect(bridge_lab.leased(lab)?, "partial work lost its lease")?
  bridge_lab.shows("the release", bridge_lab.ask(lab, bridge_lab.about(lab, "cancel", id)?)?, {released: "true"})?
  xsh_test.same("the work", (lab.work / "src/half").read_text()?, "x\n")
}

proc prose() -> Result[Unit, Error] {
  let lab = new_lab("prose")?
  bridge_lab.step(lab, "codex", "say 'The 429 rate limit quota code is fixed.\\nACCEPTANCE: met'")?
  bridge_lab.shows("the end", bridge_lab.ended(lab, bridge_lab.start(lab)?)?, {state: "succeeded", fallback_reason: ""})
}

proc unfinished() -> Result[Unit, Error] {
  let lab = new_lab("unfinished")?
  bridge_lab.step(lab, "codex", "say 'still working'")?
  let id = bridge_lab.start(lab)?
  bridge_lab.shows("the end", bridge_lab.ended(lab, id)?, {state: "incomplete", incomplete_reason: "turn ended without an acceptance line; last assistant text: still working"})?
  let free = bridge_lab.ask(lab, bridge_lab.about(lab, "resume", id, text: "go on", more: ["--extend-attempts", "1", "--reason", "just in case"])?)?
  bridge_lab.shows("the free turn", free, {extension_used: "false"})?
  let _ = bridge_lab.ended(lab, id)?
  xsh_test.has("the lead", words(lab, 2)?, "ENDED WITHOUT AN ACCEPTANCE LINE: go on")?
  let _ = bridge_lab.ask(lab, bridge_lab.about(lab, "resume", id, text: "go on")?)?
  bridge_lab.shows("both used", bridge_lab.ended(lab, id)?, {continuations: "2", attempt_extensions: "0"})?
  bridge_lab.refuses(lab, "a third free turn", bridge_lab.about(lab, "resume", id, text: "go on")?, "Task attempt limit reached")
}

proc invalid_stop() -> Result[Unit, Error] {
  let lab = new_lab("invalid-stop")?
  bridge_lab.step(lab, "codex", "say 'tired\\nACCEPTANCE: not met'")?
  let id = bridge_lab.start(lab)?
  for _ in range(200) {
    break when bridge_lab.at(bridge_lab.status(lab, id)?, ["continuations"]) == "2"
  }
  bridge_lab.shows("the end", bridge_lab.ended(lab, id)?, {state: "incomplete", continuations: "2", stop_condition_valid: "false", incomplete_reason: "stopped without a listed stop condition"})?
  xsh_test.same_int("the turns", bridge_lab.turns(lab, "codex"), 3)?
  let _ = bridge_lab.status(lab, id)?
  xsh_test.same_int("the turns after a look", bridge_lab.turns(lab, "codex"), 3)
}

proc valid_stop() -> Result[Unit, Error] {
  let lab = new_lab("valid-stop")?
  bridge_lab.step(lab, "codex", "say 'blocked\\nSTOPPED_ON: new dependency\\nACCEPTANCE: not met'")?
  let id = bridge_lab.start(lab)?
  bridge_lab.shows("a listed stop", bridge_lab.ended(lab, id)?, {continuations: "0", stopped_on: "new dependency", stop_condition_valid: "true", acceptance_claim: "not_met"})?
  bridge_lab.step(lab, "codex", "mkdir -p src && echo x >src/half\nsay 'tired\\nACCEPTANCE: not met'")?
  bridge_lab.shows("an unlisted stop after an edit", bridge_lab.ended(lab, bridge_lab.start(lab)?)?, {continuations: "0", state: "incomplete"})?
  xsh_test.same_int("the turns", bridge_lab.turns(lab, "codex"), 2)
}

proc steer() -> Result[Unit, Error] {
  let lab = new_lab("steer")?
  bridge_lab.step(lab, "codex", "hold", turn: 1)?
  let id = bridge_lab.start(lab)?
  let first = bridge_lab.written(lab, "codex.1.args")?
  let answer = bridge_lab.ask(lab, bridge_lab.about(lab, "steer", id, text: "look at the parser")?)?
  bridge_lab.shows("the steer", answer, {status: "steered", interrupted: "true", steers: "1", steer_limit: "2"})?
  xsh_test.expect(!bridge_lab.alive(bridge_lab.written(lab, "codex.1.pid")?.trim())?, "the steered turn still runs")?
  bridge_lab.shows("the end", bridge_lab.ended(lab, id)?, {state: "succeeded", steers: "1", pending_steer: "", continuations: "0"})?
  let second = words(lab, 2)?
  xsh_test.has("the later turn", second, "resume\nthread-1\n")?
  xsh_test.has("the later turn", second, "PARENT STEERING (same scope and write boundaries): look at the parser")?
  xsh_test.expect("PARENT STEERING" not in first, "the first turn was steered")?
  xsh_test.same("the attempts", bridge_lab.at(json.read(lab.state / f"{id}.json")?, ["attempts"]), "1")?
  bridge_lab.refuses(lab, "an ended session", bridge_lab.about(lab, "steer", id, text: "x")?, "use worker_resume for a finished session")
}

proc steer_limits() -> Result[Unit, Error] {
  let lab = new_lab("steer-limits")?
  bridge_lab.step(lab, "codex", "hold")?
  let id = bridge_lab.start(lab)?
  for turn in [1, 2] {
    let _ = bridge_lab.written(lab, f"codex.{turn}.args")?
    let _ = bridge_lab.ask(lab, bridge_lab.about(lab, "steer", id, text: "x")?)?
  }
  let _ = bridge_lab.written(lab, "codex.3.args")?
  bridge_lab.refuses(lab, "a third steer", bridge_lab.about(lab, "steer", id, text: "x")?, "Steer limit reached")?
  bridge_lab.rewrite(lab, id, {steers: 0})?
  (lab.work / "elsewhere").write("x")?
  bridge_lab.refuses(lab, "a steer after stray work", bridge_lab.about(lab, "steer", id, text: "x")?, "Cannot steer changed HEAD or out-of-scope work")?
  xsh_test.expect(bridge_lab.alive(bridge_lab.written(lab, "codex.3.pid")?.trim())?, "a refused steer ended the worker")?
  let _ = bridge_lab.ask(lab, bridge_lab.about(lab, "cancel", id)?)?
}

proc steer_recovery() -> Result[Unit, Error] {
  let lab = new_lab("steer-recovery")?
  bridge_lab.step(lab, "codex", "hold")?
  let id = bridge_lab.start(lab)?
  let _ = bridge_lab.written(lab, "codex.1.args")?
  let output = bridge_lab.at(json.read(lab.state / f"{id}.json")?, ["execution", "run", "output"])
  let pending: Map[Any] = {note: "x", requested_at: "2026-01-02T03:04:05.000Z", phase: "signaling", caller_pid: 1, previous_output: output}
  bridge_lab.rewrite(lab, id, {pending_steer: pending})?
  let cut_off = bridge_lab.status(lab, id)?
  bridge_lab.shows("a steer that did nothing", cut_off, {state: "running", steers: "0", pending_steer: ""})?
  xsh_test.same("its outcome", bridge_lab.at(cut_off, ["last_steer", "outcome"]), "failed")?
  let planned = f"{lab.state}/planned.ndjson"
  let pid = bridge_lab.written(lab, "codex.1.pid")?.trim()
  fp"{planned}.pid".write(pid)?
  fp"{planned}".write("{\"type\":\"thread.started\",\"thread_id\":\"thread-2\"}\n")?
  bridge_lab.rewrite(lab, id, {pending_steer: pending.set("phase", "relaunching").set("planned_run", {output: planned, errors: f"{planned}.stderr", started_at: "2026-01-02T03:04:05.000Z"})})?
  let adopted = bridge_lab.status(lab, id)?
  bridge_lab.shows("a steer that had relaunched", adopted, {state: "running", steers: "1", pid, pending_steer: ""})?
  xsh_test.same("the adopted run", bridge_lab.at(json.read(lab.state / f"{id}.json")?, ["execution", "run", "output"]), planned)?
  let _ = bridge_lab.ask(lab, bridge_lab.about(lab, "cancel", id)?)?
}

proc cancelled() -> Result[Unit, Error] {
  let lab = new_lab("cancelled")?
  bridge_lab.step(lab, "codex", "hold", turn: 1)?
  let id = bridge_lab.start(lab)?
  let pid = bridge_lab.written(lab, "codex.1.pid")?.trim()
  bridge_lab.refuses(lab, "a second start", bridge_lab.start_words(lab, lab.work)?, f"Worktree already has active worker {id}")?
  bridge_lab.refuses(lab, "a turn of a running worker", bridge_lab.about(lab, "resume", id, text: "x")?, "Worker run not known complete (state running)")?
  bridge_lab.shows("the end", bridge_lab.ask(lab, bridge_lab.about(lab, "cancel", id)?)?, {interrupted: "true"})?
  bridge_lab.shows("the status", bridge_lab.ended(lab, id)?, {state: "cancelled", attention: "finished", error: ""})?
  xsh_test.expect(!bridge_lab.alive(pid)? and !bridge_lab.leased(lab)?, "a cancelled worker or its lease is left")?
  let _ = bridge_lab.ended(lab, bridge_lab.start(lab)?)?
  xsh_test.same_int("the turns", bridge_lab.turns(lab, "codex"), 2)
}

proc killed() -> Result[Unit, Error] {
  let lab = new_lab("killed")?
  bridge_lab.routes(lab, ["codex", "codex-bridge-worker", "opencode-go"])?
  bridge_lab.step(lab, "codex", "kill -KILL $$", turn: 1)?
  let id = bridge_lab.start(lab)?
  bridge_lab.serve(lab, ["opencode-go"])?
  bridge_lab.shows("the end", bridge_lab.ended(lab, id)?, {state: "interrupted", attention: "gone", backend: "codex"})?
  xsh_test.same_int("the Pi turns", bridge_lab.turns(lab, "pi"), 0)?
  bridge_lab.refuses(lab, "a later turn", bridge_lab.about(lab, "resume", id, text: "x")?, "state interrupted")?
  xsh_test.expect(!bridge_lab.leased(lab)?, "a dead worker keeps the worktree")
}

proc disabled() -> Result[Unit, Error] {
  let lab = new_lab("disabled")?
  bridge_lab.step(lab, "codex", "hold")?
  let id = bridge_lab.start(lab, scope: {attempt_limit: 2})?
  let pid = bridge_lab.written(lab, "codex.1.pid")?.trim()
  bridge_lab.routes(lab, [])?
  bridge_lab.refuses(lab, "a steer", bridge_lab.about(lab, "steer", id, text: "x")?, "codex is disabled in harnesses.json")?
  bridge_lab.shows("the status", bridge_lab.status(lab, id)?, {state: "running"})?
  xsh_test.expect(bridge_lab.alive(pid)?, "a refused steer ended the worker")?
  bridge_checkout.set_bridge(lab.checkout, false)?
  bridge_lab.refuses(lab, "a steer without a bridge", bridge_lab.about(lab, "steer", id, text: "x")?, "disabled")?
  bridge_lab.shows("the end", bridge_lab.ask(lab, bridge_lab.about(lab, "cancel", id)?)?, {interrupted: "true"})?
  bridge_checkout.set_bridge(lab.checkout, true)?
  let _ = bridge_lab.ended(lab, id)?
  bridge_lab.refuses(lab, "a correction", bridge_lab.about(lab, "resume", id, text: "x")?, "codex is disabled in harnesses.json")
}

proc removed() -> Result[Unit, Error] {
  let lab = new_lab("removed")?
  let id = bridge_lab.start(lab)?
  let _ = bridge_lab.ended(lab, id)?
  let _ = bridge_checkout.git(lab.repository, ["worktree", "remove", "--force", lab.work.display()])?
  bridge_lab.shows("the status", bridge_lab.status(lab, id)?, {state: "succeeded", acceptance_claim: "met", acceptance_blocked: "true", changed_paths: "unknown"})?
  bridge_lab.refuses(lab, "a turn", bridge_lab.about(lab, "resume", id, text: "x")?, "")
}

proc handoff() -> Result[Unit, Error] {
  let lab = new_lab("handoff")?
  let owner: Map[Str] = {USR_BRIDGE_OWNER_ID: OWNER, USR_BRIDGE_OWNER_GENERATION: "1"}
  let id = bridge_lab.start(lab, changes: owner)?
  let _ = bridge_lab.ended(lab, id)?
  let asked = bridge_lab.about(lab, "handoff", id)?
  bridge_lab.refuses(lab, "no owner", asked, "No current owner identity is available")?
  bridge_lab.shows("the same owner", bridge_lab.ask(lab, asked, changes: owner)?, {changed: "false"})?
  let live = lab.state / "owner"
  live.mkdir(parents: true)?
  (live / f"{OWNER}.json").write(json.encode({owner_id: OWNER, owner_generation: 1, pid: process.current_pid()?, proc_start: null})?)?
  let next: Map[Str] = {USR_BRIDGE_OWNER_ID: NEXT_OWNER, USR_BRIDGE_OWNER_GENERATION: "3"}
  bridge_lab.refuses(lab, "a live owner", asked, "The recorded owner process is still running", changes: next)?
  (live / f"{OWNER}.json").remove()?
  let moved = bridge_lab.ask(lab, asked, changes: next)?
  bridge_lab.shows("the handoff", moved, {changed: "true", verification: "recorded owner process is gone"})?
  bridge_lab.shows("the status", bridge_lab.status(lab, id)?, {owner_id: NEXT_OWNER, owner_generation: "3", state: "succeeded"})
}

proc busy() -> Result[Unit, Error] {
  let lab = new_lab("busy")?
  let limits = lab.checkout / "tools/subagent-bridge/src/host_admission.xsh"
  limits.write(limits.read_text()?.replace("BUDGET_WINDOW_MS = 45000", with: "BUDGET_WINDOW_MS = 1500").replace("BUDGET_RETRY_MS = 5000", with: "BUDGET_RETRY_MS = 200"))?
  let admit = lab.checkout / "dotfiles/base/.local/bin/agent-admit"
  xsh_test.write_exec(admit, f"""#!/bin/sh
echo asked >>'{lab.root}/admissions'
[ ! -f '{lab.root}/full' ] || {{ echo 'agent-admit: host budget is full' >&2; exit 75; }}
while [ "$1" != -- ]; do [ "$1" != --ready ] || : >"$2"; shift; done
shift
exec "$@"
""")?
  let tree = lab.root / "tree"
  tree.mkdir(parents: true)?
  let changes: Map[Str] = {USR_ADMISSION: "", USR_ADMISSION_TREE: tree.display()}
  let full = lab.root / "full"
  full.write("")?
  bridge_lab.refuses(lab, "a start on a full host", bridge_lab.start_words(lab, lab.work, scope: {attempt_limit: 2})?, "host budget busy", changes:)?
  xsh_test.same("the records", bridge_lab.records(lab)?.join(" "), "")?
  xsh_test.expect((lab.root / "admissions").read_text()?.lines().len() > 2, "a full host was asked only once")?
  full.remove()?
  let id = bridge_lab.start(lab, scope: {attempt_limit: 2}, changes:)?
  let _ = bridge_lab.ended(lab, id, changes:)?
  full.write("")?
  let again = bridge_lab.about(lab, "resume", id, text: "more")?
  bridge_lab.refuses(lab, "a turn on a full host", again, "host budget busy", changes:)?
  let kept = json.read(lab.state / f"{id}.json")?
  bridge_lab.shows("the record", kept, {attempts: "1"})?
  bridge_lab.shows("the session", bridge_lab.status(lab, id, changes:)?, {state: "succeeded"})?
  xsh_test.expect(!bridge_lab.leased(lab)?, "a refused turn kept the worktree")?
  full.remove()?
  let _ = bridge_lab.ask(lab, again, changes:)?
  let _ = bridge_lab.ended(lab, id, changes:)?
  xsh_test.same_int("the turns", bridge_lab.turns(lab, "codex"), 2)
}

proc overlap() -> Result[Unit, Error] {
  let lab = new_lab("overlap")?
  bridge_lab.step(lab, "codex", "hold")?
  let unset = [word for name in bridge_lab.hidden() for word in ["-u", name]]
  let argv = ["/usr/bin/env", @unset, bridge_checkout.launcher(lab.checkout), @bridge_lab.start_words(lab, lab.work)?]
  let variables = {name: bytes.from_text(value) for {key: name, value} in bridge_lab.environment(lab)?}
  var starts: List[ProcessHandle] = []
  for index in range(3) {
    starts += [spawn process.command_argv(argv[0], argv, cwd: lab.repository, env: variables, stdin: p"/dev/null", stdout: lab.root / f"start.{index}.out",
                                          stderr: lab.root / f"start.{index}.err")?]
  }
  var codes: List[Int] = []
  for child in starts {
    let status = xsh_test.reaped([child], 60s)?
    codes += [status.exit_code()?]
  }
  xsh_test.same("the exits", ([f"{code}" for code in codes] |> sort).join(" "), "0 1 1")?
  let _ = bridge_lab.written(lab, "codex.1.pid")?
  let other = bridge_lab.add_lane(lab, "b")?
  let second = bridge_lab.at(bridge_lab.ask(lab, bridge_lab.start_words(lab, other)?)?, ["session_id"])?
  for name in bridge_lab.records(lab)? {
    if name.starts_with("usrw_") { let _ = bridge_lab.ask(lab, bridge_lab.about(lab, "cancel", name.replace(".json", with: ""))?)? }
  }
  bridge_lab.shows("the other worktree", bridge_lab.ended(lab, second)?, {state: "cancelled"})?
  xsh_test.same_int("the turns", bridge_lab.turns(lab, "codex"), 2)
}

proc locks() -> Result[Unit, Error] {
  let lab = new_lab("locks")?
  let id = bridge_lab.start(lab, scope: {attempt_limit: 2})?
  let _ = bridge_lab.ended(lab, id)?
  let lock = lab.state / f"{id}.json.lock"
  let again = bridge_lab.about(lab, "resume", id, text: "x")?
  lock.write("")?
  bridge_lab.refuses(lab, "a lock without a holder", again, "Worker session lock has no recorded holder")?
  xsh_test.expect(lock.exists()?, "an unproven lock was taken")?
  lock.write(json.encode({pid: process.current_pid()?, proc_start: null, token: "other"})?)?
  bridge_lab.refuses(lab, "a live holder", again, "Worker session transition in progress")?
  bridge_lab.rewrite(lab, id, {pending_steer: {note: "x", requested_at: "2026-01-02T03:04:05.000Z", phase: "signaling", caller_pid: 1, previous_output: null}})?
  bridge_lab.refuses(lab, "a live steer", bridge_lab.about(lab, "steer", id, text: "x")?, "A steer is already pending for this session")?
  bridge_lab.shows("a look at a steered session", bridge_lab.status(lab, id)?, {state: "succeeded"})?
  lock.write(json.encode({pid: 2147480000, proc_start: null, token: "gone"})?)?
  let _ = bridge_lab.ask(lab, again)?
  xsh_test.expect(!lock.exists()?, "the lock is left")?
  let _ = bridge_lab.ended(lab, id)?
}

proc run_case(name: Str) -> Result[Unit, Error] {
  match name {
    "a-correction-goes-on-in-the-same-session" => correction()
    "a-parent-can-add-two-attempts" => extension()
    "a-bad-start-leaves-nothing-behind" => refused_starts()
    "no-route-leaves-the-worktree-free" => no_route()
    "work-outside-the-scope-stops-the-session" => drift()
    "a-worker-may-commit-on-its-lane" => commits()
    "a-used-up-provider-blocks-the-session-and-the-next-start" => quota()
    "a-used-up-provider-keeps-partial-work" => partial()
    "quota-in-a-report-is-not-a-provider-error" => prose()
    "an-end-without-a-verdict-goes-on-for-free-twice" => unfinished()
    "a-stop-without-cause-goes-on-by-itself" => invalid_stop()
    "a-listed-stop-is-an-end" => valid_stop()
    "a-steer-ends-the-turn-and-goes-on-with-the-note" => steer()
    "a-steer-has-its-limits" => steer_limits()
    "a-steer-that-was-cut-off-is-settled" => steer_recovery()
    "cancel-ends-the-worker-and-frees-the-worktree" => cancelled()
    "a-killed-worker-is-not-replaced" => killed()
    "a-switch-stops-new-turns-but-not-the-end" => disabled()
    "a-removed-worktree-still-has-a-status" => removed()
    "a-session-changes-owner-once-the-old-one-is-gone" => handoff()
    "a-full-host-costs-no-attempt" => busy()
    "one-worktree-takes-one-worker" => overlap()
    "a-session-lock-is-respected" => locks()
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
