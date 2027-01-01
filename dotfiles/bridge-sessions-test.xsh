use bridge_checkout
use xsh_test

type Lane = {root: Path, cwd: Path, directory: Path, base: Str}
type Background = {child: ProcessHandle, out: Path}

const CASES = [
  "inspect-reads-a-session-from-any-worktree-of-its-repository", "unknown-sessions-are-refused", "watch-keeps-its-exit-codes",
  "watch-state-prints-one-word", "wrong-arguments-print-usage", "watch-reports-a-pending-question",
  "watch-backs-off-until-the-session-changes", "watch-tells-about-a-running-tool-at-once", "ended-sessions-release-only-their-own-lease",
  "removed-worktrees-are-still-reported", "a-pi-session-ends-with-its-host", "git-reads-only-the-worktrees-it-needs",
  "campaign-lists-sessions-of-every-root", "campaign-acknowledges-sessions", "campaign-keeps-every-acknowledgement-made-at-once", "campaign-honours-its-timeout",
  "campaign-refuses-wrong-arguments", "campaign-waits-for-the-next-end", "campaign-snapshots-mark-missing-evidence",
  "campaign-reports-scope-facts-and-partial-work", "the-bridge-switch-stops-only-campaign",
  "watch-ends-early-with-a-resource-warning", "watch-outlasts-one-wait",
]
const NONE = "usrw_01234567-89ab-cdef-0123-4567890000ff"
const PI_ID = "ses_0123456789abcdef0123456789abcdef"
const QUESTION = "5f0d3b3e-5f9a-4d8d-8a3e-1f4a8b5c9d01"
const USAGE_WATCH = "usage: subagent-bridge watch [--state] ROOT SESSION_ID [IDLE_MINUTES]\n"
const USAGE_CAMPAIGN = "usage: subagent-bridge campaign wait"

let source = p".".resolve()?
let scratch = fs.tempdir()?
defer { scratch.close()? }
let temp = scratch.host_path()?.resolve()?
let checkout = fp"{temp}/checkout"
let paced = fp"{temp}/paced"
let quick = fp"{temp}/quick"
let state_home = fp"{temp}/state"

proc settings(extra: Map[Str]) -> Map[Str] {
  let base: Map[Str] = {XDG_STATE_HOME: state_home.display(), WORKER_CAMPAIGN_ROOTS: "", PI_SUBAGENTS_TEMP_ROOT: f"{temp}/supervisor"}
  {...base, ...extra}
}

proc bridge(argv: List[Str], extra: Map[Str] = {}) -> Result[xsh_test.Run, Error] {
  bridge_checkout.bridge(checkout, argv, temp, settings(extra))
}

proc printed(argv: List[Str], code: Int, out: Str, extra: Map[Str] = {}) -> Result[Unit, Error] {
  let label = argv.join(" ")
  let ran = bridge(argv, extra)?
  xsh_test.same(f"{label} stderr", ran.err, "")?
  xsh_test.same(label, ran.out, out)?
  xsh_test.same_int(label, ran.code, code)
}

proc refused(argv: List[Str], code: Int, reason: Str) -> Result[Unit, Error] {
  let label = argv.join(" ")
  let ran = bridge(argv)?
  xsh_test.same_int(f"{label}: {ran.err}", ran.code, code)?
  xsh_test.same(f"{label} stdout", ran.out, "")?
  xsh_test.has(label, ran.err, reason)
}

proc background(from: Path, argv: List[Str], out: Path, extra: Map[Str] = {}) -> Result[Background, Error] {
  let launcher = bridge_checkout.launcher(from)
  let values: Map[Bytes] = {key: bytes.from_text(value) for {key, value} in settings(extra)}
  let child = spawn process.command_argv("/usr/bin/env", ["/usr/bin/env", @[word for name in bridge_checkout.MARKERS for word in ["-u", name]], launcher, @argv],
                                          cwd: temp, env: values, stdin: p"/dev/null", stdout: out, stderr: fp"{out}.err")?
  Ok(Background(child:, out:))
}

proc outcome(ran: Background) -> Result[Int, Error] {
  xsh_test.reaped([ran.child], 60s)?.exit_code()
}

proc appears(location: Path, text: Str) -> Result[Unit, Error] {
  for _ in range(600) {
    return Ok() when location.exists()? and text in location.read_text()?
    time.sleep(50ms)?
  }
  xsh_test.has("background output", location.read_text()?, text)
}

proc snapshot(argv: List[Str]) -> Result[Any, Error] {
  let ran = bridge(argv)?
  xsh_test.same_int(f"{argv.join(" ")}: {ran.err}", ran.code, 0)?
  json.decode(ran.out)
}

proc has_facts(label: Str, value: Any, facts: List[List[Str]]) -> Result[Unit, Error] {
  for fact in facts { xsh_test.same(f"{label} {fact[0]}", json.encode(json.get(value, [fact[0]])?)?, fact[1])? }
  Ok()
}

proc gone() -> Result[Int, Error] {
  let child = spawn process.command_argv("true", ["true"])?
  let _ = xsh_test.reaped([child], 10s)?
  Ok(child.pid)
}

proc stop(child: ProcessHandle) -> Result[Unit, Error] {
  xsh_test.send_signal(child.pid, "KILL")?
  let _ = xsh_test.reaped([child], 10s)?
  Ok()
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

proc worktree(root: Path, name: Str) -> Result[Path, Error] {
  let cwd = fp"{root}/.work/wt/{name}"
  cwd.parent().mkdir()
  let _ = bridge_checkout.git(root, ["worktree", "add", "-qb", f"lane-{name}", cwd.display()])?
  Ok(cwd)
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
  # A command that polls the records must not see a half-written one.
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

proc lease_of(lane: Lane) -> Path {
  lane.directory / f".active-worktree-{bytes.from_text(lane.cwd.display()).sha256().hex()}"
}

proc claim(lane: Lane, id: Str) -> Result[Unit, Error] {
  lease_of(lane).mkdir()?
  (lease_of(lane) / "owner.json").write(json.encode({version: 1, cwd: lane.cwd.display(), session_id: id})?, mode: 0o600)?
  Ok()
}

proc held(label: Str, lane: Lane, wanted: Bool) -> Result[Unit, Error] {
  xsh_test.expect(lease_of(lane).exists()? == wanted, f"{label}: the lease is {if wanted { "gone" } else { "still held" }}")
}

proc inspect_reads_a_session_from_any_worktree_of_its_repository() -> Result[Unit, Error] {
  let lane = new_lane("anywhere")?
  let id = codex_lane(lane, 1, gone()?, succeeded("report written")?, {title: "Done lane"})?
  for from in [lane.root, lane.cwd, worktree(lane.root, "other")?] {
    has_facts(from.display(), snapshot(["inspect", from.display(), id])?, [
      ["id", f"\"{id}\""], ["title", "\"Done lane\""], ["execution_state", "\"succeeded\""], ["last_assistant_text", "\"report written\""],
      ["worktree", json.encode(lane.cwd.display())?], ["head", f"\"{lane.base}\""], ["changed_paths", "[]"], ["head_unchanged", "true"],
    ])?
    printed(["watch", from.display(), id], 0, "finished: succeeded\nreport written\n")?
  }
  Ok()
}

proc unknown_sessions_are_refused() -> Result[Unit, Error] {
  let lane = new_lane("unknown")?
  let id = codex_lane(lane, 1, gone()?, succeeded("ok")?)?
  let other = new_lane("foreign")?
  let empty = new_lane("stateless")?
  empty.directory.remove_dir()
  let bogus = write_record(lane, 2, json.decode("{\"kind\":\"bogus\"}")?, {})?
  for item in [
    [lane.root.display(), NONE, "no session record at"], [other.root.display(), id, "no session record at"], [empty.root.display(), id, "no session record at"],
    [lane.root.display(), "bad", "not a worker session ID"],
  ] {
    refused(["inspect", item[0], item[1]], 1, "subagent-bridge: Error: ")?
    let watched = bridge(["watch", item[0], item[1]])?
    xsh_test.same_int(item[2], watched.code, 4)?
    xsh_test.has("watch", watched.out, f"{item[1]}: {item[2]}")?
    xsh_test.expect(watched.out.ends_with("; inspect worker_status\n"), watched.out)?
  }
  xsh_test.expect(!empty.directory.exists()?, "a lookup created the state directory")?
  printed(["watch", lane.root.display(), bogus], 4, f"{bogus}: Invalid persisted worker lifecycle; manual reconciliation required; inspect worker_status\n")
}

proc watch_keeps_its_exit_codes() -> Result[Unit, Error] {
  let lane = new_lane("codes")?
  let root = lane.root.display()
  let ended = gone()?
  let worker = xsh_test.hold("600")?
  let queued = tool("Download kernel")?
  printed(["watch", root, codex_lane(lane, 1, ended, queued + succeeded("report written")?)?], 0, "finished: succeeded\nreport written\n")?
  printed(["watch", root, codex_lane(lane, 2, ended, failed("ran out", "turn limit reached")?)?], 0, "finished: failed\nran out\n")?
  printed(["watch", root, codex_lane(lane, 3, ended, queued)?], 3, f"exited without terminal result (pid {ended}); last event: shell_command: Download kernel\n")?
  printed(["watch", root, codex_lane(lane, 4, worker.pid, queued)?, "0"], 2, "stalled: no executor output for 0 min; last event: shell_command: Download kernel\n")?
  let long = codex_lane(lane, 5, ended, succeeded("z".repeat(9000)?)?)?
  printed(["watch", root, long], 0, f"finished: succeeded\n{"z".repeat(2000)?}\n")
}

proc watch_state_prints_one_word() -> Result[Unit, Error] {
  let lane = new_lane("words")?
  let root = lane.root.display()
  let ended = gone()?
  let worker = xsh_test.hold("600")?
  let receipt = succeeded("Codex proof")?
  for item in [
    [codex_lane(lane, 1, ended, receipt)?, "succeeded"], [codex_lane(lane, 2, ended, tool("x")?)?, "interrupted"], [codex_lane(lane, 3, worker.pid, tool("x")?)?, "running"],
    [codex_lane(lane, 4, worker.pid, receipt)?, "running"], [write_record(lane, 5, json.decode("{\"kind\":\"bogus\"}")?, {})?, "unknown"], [NONE, "unknown"], ["bad", "unknown"],
  ] {
    printed(["watch", "--state", root, item[0]], 0, item[1] + "\n")?
  }
  Ok()
}

proc wrong_arguments_print_usage() -> Result[Unit, Error] {
  for argv in [[], ["a"], ["a", NONE, "soon"], ["a", NONE, "1", "2"], ["", NONE], ["--state", "a", NONE, "1"], ["a", NONE, "-1"]] {
    refused(["watch", @argv], 2, USAGE_WATCH)?
  }
  for argv in [[], ["a"], ["", NONE], ["a", NONE, "more"]] { refused(["inspect", @argv], 1, "usage: subagent-bridge inspect ")? }
  for command in ["inspect", "watch", "campaign"] {
    let help = bridge([command, "--help"])?
    xsh_test.same_int(f"{command} help: {help.err}", help.code, 0)?
    xsh_test.has("help", help.out, f"subagent-bridge {command}")?
  }
  Ok()
}

proc ask(question: Str, run_id: Str, root: Path = temp / "supervisor") -> Result[Unit, Error] {
  let requests = root / f"supervisor-channels/{run_id}-worker-0/requests"
  requests.mkdir()?
  (requests / f"{QUESTION}.json").write(json.encode({
    type: "subagent.supervisor.request", id: QUESTION, createdAt: time.now(), expiresAt: time.now() + 60000, reason: "need_decision",
    message: question, expectsReply: true,
  })?)?
  Ok()
}

proc watch_reports_a_pending_question() -> Result[Unit, Error] {
  let lane = new_lane("question")?
  let worker = xsh_test.hold("600")?
  let id = pi_lane(lane, 30, worker.pid)?
  fp"{lane.directory}/pi.admission.json".write("{\"runId\":\"run_q\",\"asyncDir\":null,\"admitted_at\":\"2026-12-25T01:39:29.258Z\"}")
  ask("  Choose the\n migration order. ", "run_q")?
  printed(["watch", lane.root.display(), id], 5, f"pending question {QUESTION} (need_decision): Choose the migration order.\n"
          + f"answer: subagent-bridge reply {json.encode(lane.cwd.display())?} {id} {QUESTION} REPLY_FILE\n")?
  xsh_test.same("questions", json.encode(json.get(snapshot(["inspect", lane.root.display(), id])?, ["pending_questions", 0, "id"])?)?, f"\"{QUESTION}\"")?
  let private = lane.directory / "pi-sessions/direct-runs"
  fp"{lane.directory}/pi.admission.json".write(json.encode({runId: "run_d", asyncDir: f"{private}/async-subagent-runs/run_d"})?)?
  xsh_test.same("another run's question", json.encode(json.get(snapshot(["inspect", lane.root.display(), id])?, ["pending_questions"])?)?, "[]")?
  ask("Skip the push?", "run_d", private)?
  xsh_test.same("a private channel", json.encode(json.get(snapshot(["inspect", lane.root.display(), id])?, ["pending_questions", 0, "id"])?)?, f"\"{QUESTION}\"")
}

proc watch_backs_off_until_the_session_changes() -> Result[Unit, Error] {
  let lane = new_lane("backoff")?
  let worker = xsh_test.hold("600")?
  let id = codex_lane(lane, 1, worker.pid, tool("first")?)?
  let record = lane.directory / f"{id}.json"
  let live = record.read_text()?
  let _ = codex_lane(lane, 1, gone()?, tool("first")?)?
  let ended = fp"{temp}/ended.json"
  record.rename(to: ended)?
  record.write(live)?
  let more = fp"{temp}/more.ndjson"
  more.write(succeeded("late proof")?)?
  let bin = fp"{temp}/nap-bin"
  bin.mkdir()
  let naps = fp"{temp}/naps"
  naps.write("")
  xsh_test.write_exec(bin / "nap", f"""#!/bin/sh
echo "$1" >> {naps}
case $(wc -l < {naps} | tr -d ' ') in
  4) cat {more} >> {lane.directory}/lane-1.ndjson ;;
  6) cp {ended} {record} ;;
esac
""")?
  let ran = background(paced, ["watch", lane.root.display(), id], fp"{temp}/backoff.out", {PATH: f"{bin}:{env.get("PATH")?}"})?
  xsh_test.same_int("watch", outcome(ran)?, 0)?
  xsh_test.same("output", ran.out.read_text()?, "finished: succeeded\nlate proof\n")?
  xsh_test.same("waits", naps.read_text()?, "15s\n30s\n1m\n1m\n15s\n30s\n")
}

proc watch_outlasts_one_wait() -> Result[Unit, Error] {
  let lane = new_lane("outlast")?
  let worker = xsh_test.hold("600")?
  let id = codex_lane(lane, 1, worker.pid, tool("Wait")?)?
  let ran = background(quick, ["watch", lane.root.display(), id], fp"{temp}/outlast.out")?
  time.sleep(3s)?
  let _ = codex_lane(lane, 1, gone()?, succeeded("late proof")?)?
  let code = outcome(ran)?
  xsh_test.same_int(f"watch: {fp"{ran.out}.err".read_text()?}", code, 0)?
  xsh_test.same("output", ran.out.read_text()?, "finished: succeeded\nlate proof\n")
}

proc watch_ends_early_with_a_resource_warning() -> Result[Unit, Error] {
  let lane = new_lane("resource")?
  let worker = xsh_test.hold("600")?
  let id = codex_lane(lane, 1, worker.pid, tool("Wait")?)?
  let home = fp"{temp}/resource-home"
  let hook = fp"{home}/.local/bin/usr-hook"
  hook.parent().mkdir()
  xsh_test.write_exec(hook, f"#!/bin/sh\n[ \"$*\" = 'lane {worker.pid}' ] && echo 'memory is growing'\n")?
  printed(["watch", lane.root.display(), id], 6, "memory is growing\nThe worker is still running. Watch it again after you act on this.\n", {HOME: home.display()})
}

proc watch_tells_about_a_running_tool_at_once() -> Result[Unit, Error] {
  let lane = new_lane("tool")?
  let ready = fp"{temp}/tool-pid"
  let worker = spawn process.command_argv("sh", ["sh", "-c", "sleep 600 & echo $! > \"$1\"; wait", "sh", ready.display()], stdin: p"/dev/null", stdout: p"/dev/null")?
  appears(ready, "\n")?
  let id = codex_lane(lane, 1, worker.pid, tool("Wait")?)?
  let notice = f"tool running for 0 min (pid {ready.read_text()?.trim()}): sleep 600\n"
  for item in [{signal: "TERM", number: 15}, {signal: "INT", number: 2}] {
    let ran = background(checkout, ["watch", lane.root.display(), id, "0"], fp"{temp}/tool-{item.signal}.out")?
    appears(ran.out, notice)?
    xsh_test.send_signal(ran.child.pid, item.signal)?
    xsh_test.killed_by(item.signal, xsh_test.reaped([ran.child], 60s)?, item.number)?
    xsh_test.same("notice", ran.out.read_text()?, notice)?
  }
  Ok()
}

proc ended_sessions_release_only_their_own_lease() -> Result[Unit, Error] {
  let lane = new_lane("lease")?
  let root = lane.root.display()
  let ended = gone()?
  let worker = xsh_test.hold("600")?
  let holder = codex_lane(lane, 1, ended, succeeded("holder")?)?
  let other = codex_lane(lane, 2, ended, succeeded("other")?)?
  let live = codex_lane(lane, 3, worker.pid, tool("Wait")?)?
  let crashed = codex_lane(lane, 5, ended, tool("Download")?)?
  let stopped = codex_lane(lane, 6, ended, failed("", "compile failed")?)?
  let unfinished = codex_lane(lane, 4, ended, succeeded("x\nACCEPTANCE: not met")?)?
  for command in [["inspect"], ["watch"], ["watch", "--state"]] {
    let label = command.join(" ")
    claim(lane, holder)?
    let _ = bridge([@command, root, other])?
    held(f"{label} of another session", lane, true)?
    let _ = bridge(["campaign", "list", root])?
    held("campaign list", lane, true)?
    xsh_test.same_int(label, bridge([@command, root, holder])?.code, 0)?
    held(label, lane, false)?
    for ended_too in [unfinished, crashed, stopped] {
      claim(lane, ended_too)?
      let _ = bridge([@command, root, ended_too])?
      held(f"{label} of {ended_too}", lane, false)?
    }
  }
  claim(lane, live)?
  for command in [["inspect", root, live], ["watch", "--state", root, live], ["watch", root, live, "0"]] {
    let _ = bridge(command)?
    held(command.join(" "), lane, true)?
  }
  Ok()
}

proc removed_worktrees_are_still_reported() -> Result[Unit, Error] {
  let lane = new_lane("removed")?
  let root = lane.root.display()
  let ended = gone()?
  let owner: Map[Any] = {title: "Stale lane", owner: {owner_id: "12345678-1234-1234-1234-1234567890ab", owner_generation: 1}}
  let plain = codex_lane(lane, 1, ended, succeeded("complete\nACCEPTANCE: met")?, {title: "Plain lane"})?
  let stale = codex_lane(lane, 2, ended, succeeded("stale proof")?, owner)?
  let survivor = Lane(root: lane.root, cwd: worktree(lane.root, "survivor")?, directory: lane.directory, base: lane.base)
  let healthy = codex_lane(survivor, 3, ended, succeeded("done")?, {...owner, title: "Healthy lane"})?
  xsh_test.same_int("rm", xsh_test.exec(["rm", "-r", lane.cwd.display()], temp)?.code, 0)?
  has_facts("removed", snapshot(["inspect", root, plain])?, [["execution_state", "\"succeeded\""], ["acceptance_claim", "\"met\""], ["changed_paths", "\"unknown\""]])?
  printed(["watch", root, plain], 0, "finished: succeeded\ncomplete\nACCEPTANCE: met\n")?
  let lines = [f"{plain} succeeded {lane.cwd} Plain lane\n", f"{stale} unknown {lane.cwd} Stale lane worktree-missing\n", f"{healthy} succeeded {survivor.cwd} Healthy lane\n"]
  printed(["campaign", "wait", root], 0, lines.join(""))?
  let listed = bridge(["campaign", "list", root])?
  xsh_test.expect(rx"(?m)^usrw_\S+02 unknown \d+[sm] \S+ worktree-missing$".matches(listed.out), listed.out)?
  xsh_test.same_int("marked sessions", listed.out.split("worktree-missing").len(), 2)?
  let entries = snapshot(["campaign", "list", "--json", root])?
  has_facts("stale", json.get(entries, [1])?, [["worktree_missing", "true"], ["execution_state", "\"unknown\""], ["worktree", json.encode(lane.cwd.display())?]])?
  xsh_test.lacks("healthy", json.encode(json.get(entries, [2])?)?, "worktree_missing")
}

proc a_pi_session_ends_with_its_host() -> Result[Unit, Error] {
  let lane = new_lane("pi")?
  let root = lane.root.display()
  let worker = xsh_test.hold("600")?
  let id = pi_lane(lane, 10, worker.pid, {title: "Pi lane"})?
  printed(["watch", "--state", root, id], 0, "running\n")?
  stop(worker)?
  printed(["watch", root, id], 0, "finished: succeeded\nSDK proof\nACCEPTANCE: met\n")?
  printed(["campaign", "wait", root], 0, f"{id} succeeded {lane.cwd} Pi lane\n")
}

proc git_reads_only_the_worktrees_it_needs() -> Result[Unit, Error] {
  let lane = new_lane("calls")?
  let root = lane.root.display()
  let worker = xsh_test.hold("600")?
  let live = codex_lane(lane, 1, worker.pid, tool("Wait")?)?
  let done = codex_lane(lane, 2, gone()?, succeeded("done")?)?
  let bin = fp"{temp}/git-bin"
  bin.mkdir()
  let calls = fp"{temp}/git-calls"
  xsh_test.write_exec(bin / "git", f"#!/bin/sh\necho \"$*\" >> {calls}\nPATH=$REAL_PATH exec git \"$@\"\n")?
  let traced: Map[Str] = {PATH: f"{bin}:{env.get("PATH")?}", REAL_PATH: env.get("PATH")?}
  for item in [
    {argv: ["watch", "--state", root, live], reads: 0}, {argv: ["watch", root, live, "0"], reads: 0}, {argv: ["watch", root, done], reads: 0},
    {argv: ["campaign", "list", root], reads: 0}, {argv: ["campaign", "wait", root], reads: 0}, {argv: ["inspect", root, done], reads: 1},
    {argv: ["campaign", "list", "--json", root], reads: 2},
  ] {
    calls.write("")
    let ran = bridge(item.argv, traced)?
    xsh_test.same(item.argv.join(" "), ran.err, "")?
    let seen = calls.read_text()?
    xsh_test.expect(seen != "", "the traced Git was not used")?
    xsh_test.same_int(f"{item.argv.join(" ")}: worktree reads in {seen}", [line for line in seen.lines() if "ls-files" in line or " status" in line].len(), item.reads)?
  }
  let empty = new_lane("untouched")?
  empty.directory.remove_dir()
  printed(["campaign", "list", empty.root.display()], 0, "")?
  printed(["campaign", "list", "--json", empty.root.display()], 0, "[]\n")?
  xsh_test.expect(!empty.directory.exists()?, "a listing created the state directory")
}

proc campaign_lists_sessions_of_every_root() -> Result[Unit, Error] {
  let first = new_lane("repo-a")?
  let second = new_lane("repo-b")?
  let ended = gone()?
  let worker = xsh_test.hold("600")?
  let alpha = codex_lane(first, 1, ended, succeeded("first done")?, {title: "Alpha\tlane\nx", continuations: 1, steers: 2})?
  let beta = codex_lane(first, 2, ended, failed("compile failed", "compile failed")?, {title: "Beta lane"})?
  let delta = codex_lane(first, 4, ended, tool("Download kernel")?, {title: "Delta lane"})?
  let epsilon = codex_lane(first, 5, worker.pid, tool("Still working")?, {title: "Epsilon running"})?
  let zeta = codex_lane(second, 6, ended, succeeded("second repo done")?, {title: "Zeta other repo"})?
  let ours = f"{alpha} succeeded {first.cwd} Alpha lane x\n{beta} failed {first.cwd} Beta lane\n{delta} interrupted {first.cwd} Delta lane\n"
  let theirs = f"{zeta} succeeded {second.cwd} Zeta other repo\n"
  printed(["campaign", "wait", first.root.display(), second.root.display()], 0, ours + theirs)?
  printed(["campaign", "wait", "repo-a", first.cwd.display()], 0, ours)?
  printed(["campaign", "wait"], 0, theirs + ours, {WORKER_CAMPAIGN_ROOTS: f"{second.root}::{first.root}"})?
  let old = first.directory / f"{beta}.json"
  let touched = xsh_test.exec(["touch", "-t", time.format((time.now() - (3 * 3600 + 5 * 60 + 20) * 1000) * 1000000, "%Y%m%d%H%M.%S", utc: true)?, old.display()], temp, overlay: {TZ: "UTC"})?
  xsh_test.same_int(touched.err, touched.code, 0)?
  let listed = bridge(["campaign", "list", first.root.display()])?
  xsh_test.same_int(listed.err, listed.code, 0)?
  let lines = listed.out.lines()
  xsh_test.same_int("lines", lines.len(), 4)?
  xsh_test.expect(rx"^\S+01 succeeded \d+[sm] \S+/repo-a/\.work/wt/a continuations=1 steers=2$".matches(lines[0]), lines[0])?
  xsh_test.same("age", lines[1], f"{beta} failed 3h5m {first.cwd}")?
  xsh_test.expect(lines[3].starts_with(f"{epsilon} running "), lines[3])
}

proc campaign_acknowledges_sessions() -> Result[Unit, Error] {
  let lane = new_lane("acknowledged")?
  let ended = gone()?
  let first = codex_lane(lane, 41, ended, succeeded("one")?)?
  let second = codex_lane(lane, 42, ended, failed("two", "two")?)?
  let third = codex_lane(lane, 43, ended, succeeded("three")?, {title: "Third"})?
  let home = fp"{temp}/fresh/state"
  let extra: Map[Str] = {XDG_STATE_HOME: home.display()}
  for _ in range(2) { printed(["campaign", "ack", second, first, second], 0, "", extra)? }
  let file = home / "worker-campaign" / "acked"
  xsh_test.same("acknowledged", file.read_text()?, f"{first}\n{second}\n")?
  for {name, want} in [{name: file, want: 0o600}, {name: file.parent(), want: 0o700}, {name: home, want: 0o700}] {
    xsh_test.same_int(f"mode of {name}", fs.stat(name)?.mode.bit_and(0o777), want)?
  }
  printed(["campaign", "wait", lane.root.display()], 0, f"{third} succeeded {lane.cwd} Third\n", extra)?
  xsh_test.same_int("listed", bridge(["campaign", "list", lane.root.display()], extra)?.out.lines().len(), 3)?
  let unset: Map[Str] = {XDG_STATE_HOME: "", HOME: f"{temp}/home"}
  printed(["campaign", "ack", third], 0, "", unset)?
  xsh_test.same("under HOME", fp"{temp}/home/.local/state/worker-campaign/acked".read_text()?, third + "\n")
}

proc campaign_keeps_every_acknowledgement_made_at_once() -> Result[Unit, Error] {
  let home = fp"{temp}/at-once"
  let ids = [f"session-{index}" for index in range(8)]
  let writers = [background(checkout, ["campaign", "ack", id], fp"{temp}/ack-{id}", {XDG_STATE_HOME: home.display()})? for id in ids]
  for writer in writers { xsh_test.same_int("acknowledged", outcome(writer)?, 0)? }
  xsh_test.same("every ID", (home / "worker-campaign" / "acked").read_text()?, ids.join("\n") + "\n")
}

proc campaign_honours_its_timeout() -> Result[Unit, Error] {
  let lane = new_lane("timeout")?
  let empty = new_lane("nothing")?
  let worker = xsh_test.hold("600")?
  let _ = codex_lane(lane, 9, worker.pid, tool("Waiting")?)?
  let started = time.now()
  printed(["campaign", "wait", "--timeout", "1s", lane.root.display()], 2, "tick: 1 running\n")?
  xsh_test.expect(time.now() - started >= 1000, "the wait ended early")?
  for flags in [["--timeout=1"], ["--timeout", "0m"], ["--timeout=0h", "--"]] {
    printed(["campaign", "wait", @flags, empty.root.display()], 2, "tick: 0 running\n")?
  }
  Ok()
}

proc campaign_refuses_wrong_arguments() -> Result[Unit, Error] {
  let lane = new_lane("refusals")?
  let root = lane.root.display()
  for argv in [[], ["frobnicate"], ["ack"], ["wait", "--other", root], ["wait", "--timeout"]] { refused(["campaign", @argv], 1, USAGE_CAMPAIGN)? }
  refused(["campaign", "wait", "no-such-repo"], 1, "no such root: no-such-repo\n")?
  refused(["campaign", "list", "/"], 1, "not a Git repository: /\n")?
  refused(["campaign", "list"], 1, "no ROOT given and WORKER_CAMPAIGN_ROOTS is empty\n")?
  for text in ["soon", "", "1d", "-1", "1.5"] { refused(["campaign", "wait", f"--timeout={text}", root], 1, f"invalid duration: {text}\n")? }
  Ok()
}

proc campaign_waits_for_the_next_end() -> Result[Unit, Error] {
  let lane = new_lane("live")?
  let root = lane.root.display()
  let crashing = xsh_test.hold("600")?
  let id = codex_lane(lane, 11, crashing.pid, tool("Working")?, {title: "Live lane"})?
  let first = background(paced, ["campaign", "wait", root], fp"{temp}/first.out")?
  xsh_test.running("campaign wait", first.child)?
  time.sleep(500ms)?
  xsh_test.running("campaign wait", first.child)?
  stop(crashing)?
  xsh_test.same_int("campaign wait", outcome(first)?, 0)?
  xsh_test.same("crashed", first.out.read_text()?, f"{id} interrupted {lane.cwd} Live lane\n")?
  let worker = xsh_test.hold("600")?
  let _ = codex_lane(lane, 11, worker.pid, tool("Working")?, {title: "Live lane"})?
  let second = background(paced, ["campaign", "wait", root], fp"{temp}/second.out")?
  time.sleep(500ms)?
  xsh_test.running("campaign wait", second.child)?
  fp"{lane.directory}/lane-11.ndjson".write(succeeded("finished")?)?
  time.sleep(200ms)?
  xsh_test.running("a receipt before the end of its process", second.child)?
  let _ = codex_run(lane, 11, gone()?, {title: "Live lane"})?
  xsh_test.same_int("campaign wait", outcome(second)?, 0)?
  xsh_test.same("finished", second.out.read_text()?, f"{id} succeeded {lane.cwd} Live lane\n")
}

proc campaign_snapshots_mark_missing_evidence() -> Result[Unit, Error] {
  let lane = new_lane("evidence")?
  let empty = new_lane("evidence-empty")?
  let known = codex_lane(lane, 20, gone()?, succeeded("proof\nACCEPTANCE: met")?, {title: "Snapshot lane", steers: 1})?
  let future = codex_run(lane, 21, 1, {schema_version: 6, title: "Future lane"})?
  let ran = bridge(["campaign", "list", "--json", lane.root.display(), empty.root.display()])?
  let entries = json.decode(ran.out)?.require(List[Map[Any]])?
  xsh_test.same_int("entries", entries.len(), 2)?
  let whole = json.decode(ran.out)?
  has_facts("known", json.get(whole, [0])?, [
    ["id", f"\"{known}\""], ["execution_state", "\"succeeded\""], ["acceptance_claim", "\"met\""], ["title", "\"Snapshot lane\""], ["backend", "\"codex\""],
    ["model", "\"gpt-6.1-terra\""], ["effort", "\"high\""], ["base_revision", f"\"{lane.base}\""], ["head", f"\"{lane.base}\""], ["changed_paths", "[]"],
    ["out_of_scope_paths", "[]"], ["steers", "1"], ["continuations", "0"], ["reason", "null"],
  ])?
  let unread = json.get(whole, [1])?
  has_facts("unread", unread, [["id", f"\"{future}\""], ["title", "\"Future lane\""], ["execution_state", "\"unknown\""]])?
  xsh_test.has("reason", json.encode(json.get(unread, ["reason"])?)?, "Unsupported worker session version")?
  for key in ["head", "model", "effort", "changed_paths", "out_of_scope_paths", "head_unchanged", "acceptance_claim", "continuations", "steers", "base_revision", "tier"] {
    has_facts("unread", unread, [[key, "\"unknown\""]])?
  }
  xsh_test.same("fields", json.encode([key for {key} in entries[0]] |> sort())?, json.encode([key for {key} in entries[1]] |> sort())?)
}

proc campaign_reports_scope_facts_and_partial_work() -> Result[Unit, Error] {
  let lane = new_lane("scoped")?
  let ended = gone()?
  let done = codex_lane(lane, 22, ended, succeeded("proof\nACCEPTANCE: met")?, {title: "Scoped lane"})?
  fp"{lane.cwd}/README".write("changed\n")
  fp"{lane.cwd}/stray.txt".write("outside\n")
  has_facts("scope", json.get(snapshot(["campaign", "list", "--json", lane.root.display()])?, [0])?, [
    ["execution_state", "\"succeeded\""], ["acceptance_claim", "\"met\""], ["changed_paths", "[\"README\",\"stray.txt\"]"],
    ["out_of_scope_paths", "[\"stray.txt\"]"], ["head_unchanged", "true"],
  ])?
  let blocked = codex_lane(lane, 30, ended, failed("", "quota exhausted")?, {title: "Blocked lane"})?
  printed(["campaign", "wait", lane.root.display()], 0, f"{done} succeeded {lane.cwd} Scoped lane\n{blocked} blocked_partial_work {lane.cwd} Blocked lane\n")
}

proc the_bridge_switch_stops_only_campaign() -> Result[Unit, Error] {
  let lane = new_lane("switch")?
  let root = lane.root.display()
  let id = codex_lane(lane, 1, gone()?, succeeded("ok")?)?
  bridge_checkout.set_bridge(checkout, false)?
  let checked = switched_off(root, id)
  bridge_checkout.set_bridge(checkout, true)?
  checked?
  let markers: List[Map[Str]] = [
    {USR_NATIVE_PARENT: "codex"}, {USR_NATIVE_PARENT: "opencode"}, {USR_NATIVE_PARENT: "unknown-parent", USR_SCOPED_WORKER: "1"},
    {USR_DEVIN_NATIVE: "1", AI_AGENT: "codex_1.0_agent"},
  ]
  for argv in [["inspect", root, id], ["inspect"], ["watch", root, id], ["watch"], ["campaign", "list", root]] {
    for marker in markers {
      let marked = bridge(argv, marker)?
      xsh_test.same_int("native parent", marked.code, 1)?
      xsh_test.same("native parent", marked.out, "")?
      xsh_test.has("native parent", marked.err, "sessions cannot use subagent-bridge")?
    }
  }
  let native: Map[Str] = {USR_DELEGATION: "native"}
  printed(["watch", "--state", root, id], 0, "succeeded\n", native)?
  printed(["campaign", "wait", root], 0, f"{id} succeeded {lane.cwd} Lane 1\n", native)
}

proc switched_off(root: Str, id: Str) -> Result[Unit, Error] {
  refused(["campaign", "list", root], 1, "subagent-bridge is disabled in harnesses.json")?
  has_facts("inspect", snapshot(["inspect", root, id])?, [["execution_state", "\"succeeded\""]])?
  printed(["watch", "--state", root, id], 0, "succeeded\n")
}

proc change_pace(name: Str, old: Str, next: Str, tree: Path = paced) -> Result[Unit, Error] {
  let location = fp"{tree}/tools/subagent-bridge/src/{name}"
  let text = location.read_text()?
  xsh_test.same_int(f"{old} in {name}", text.split(old).len(), 2)?
  location.write(text.replace(old, with: next))?
  Ok()
}

proc run_case(name: Str) -> Result[Unit, Error] {
  match name {
    "inspect-reads-a-session-from-any-worktree-of-its-repository" => inspect_reads_a_session_from_any_worktree_of_its_repository()
    "unknown-sessions-are-refused" => unknown_sessions_are_refused()
    "watch-keeps-its-exit-codes" => watch_keeps_its_exit_codes()
    "watch-state-prints-one-word" => watch_state_prints_one_word()
    "wrong-arguments-print-usage" => wrong_arguments_print_usage()
    "watch-reports-a-pending-question" => watch_reports_a_pending_question()
    "watch-backs-off-until-the-session-changes" => watch_backs_off_until_the_session_changes()
    "watch-ends-early-with-a-resource-warning" => watch_ends_early_with_a_resource_warning()
    "watch-outlasts-one-wait" => watch_outlasts_one_wait()
    "watch-tells-about-a-running-tool-at-once" => watch_tells_about_a_running_tool_at_once()
    "ended-sessions-release-only-their-own-lease" => ended_sessions_release_only_their_own_lease()
    "removed-worktrees-are-still-reported" => removed_worktrees_are_still_reported()
    "a-pi-session-ends-with-its-host" => a_pi_session_ends_with_its_host()
    "git-reads-only-the-worktrees-it-needs" => git_reads_only_the_worktrees_it_needs()
    "campaign-lists-sessions-of-every-root" => campaign_lists_sessions_of_every_root()
    "campaign-acknowledges-sessions" => campaign_acknowledges_sessions()
    "campaign-keeps-every-acknowledgement-made-at-once" => campaign_keeps_every_acknowledgement_made_at_once()
    "campaign-honours-its-timeout" => campaign_honours_its_timeout()
    "campaign-refuses-wrong-arguments" => campaign_refuses_wrong_arguments()
    "campaign-waits-for-the-next-end" => campaign_waits_for_the_next_end()
    "campaign-snapshots-mark-missing-evidence" => campaign_snapshots_mark_missing_evidence()
    "campaign-reports-scope-facts-and-partial-work" => campaign_reports_scope_facts_and_partial_work()
    "the-bridge-switch-stops-only-campaign" => the_bridge_switch_stops_only_campaign()
    else => Err(xsh_test.TestError.Failed(f"unknown case: {name}"))
  }
}

bridge_checkout.install(source, checkout)?
bridge_checkout.install(source, paced)?
change_pace("watch.xsh", "let news = pause(observation.pid, delay)?", "let news = \"\"\n    let _ = process.run(process.command_argv(\"nap\", [\"nap\", f\"{delay}\"]))?")?
bridge_checkout.install(source, quick)?
change_pace("watch.xsh", "const POLL = 15s", "const POLL = 150ms", quick)?
change_pace("watch.xsh", "const RESOURCE_POLL = 2s", "const RESOURCE_POLL = 100ms", quick)?
change_pace("campaign.xsh", "const POLL_MS = 10000", "const POLL_MS = 50")?
let cases = if args.len() > 0 { args } else { CASES }
var failures = 0
for name in cases {
  if !xsh_test.report(name, run_case(name)) { failures += 1 }
}
exit 1 when failures > 0
print f"{cases.len()} cases passed"
