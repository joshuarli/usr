use xsh_test

const HOST = "h_0123456789abcdef0123456789abcdef"
const TOKEN = "synthetic-token"
const DAY = 86400

let source = p".".resolve()?
let sender = fp"{source}/dotfiles/base/.local/bin/agent-admit-stats"
let admit = fp"{source}/dotfiles/base/.local/bin/agent-admit"
let tool = fp"{source}/tools/admission-stats"

# A home directory with a record, and a receiver that listens in it.
type Rig = {home: Path, state: Path, receiver: Path}
type Event = {atMs: Int, durationMs: Int, operation: Str, outcome: Str, work: Map[Int]}
type Request = {events: List[Any]}
type Failure = {code: Str}
type Failed = {error: Failure}

proc stamp(seconds_ago: Int) -> Result[Str, Error] {
  time.format_ms(time.now() - seconds_ago * 1000, "%Y-%m-%dT%H:%M:%SZ", utc: true)
}

# A line of the record, with the fields after the class.
proc job(seconds_ago: Int, rest: List[Str], class: Str = "bench") -> Result[Str, Error] {
  Ok([stamp(seconds_ago)?, class, @rest].join("\t") + "\n")
}

# A job of the given name that ran for two seconds and ended well.
proc fine(seconds_ago: Int, name: Str) -> Result[Str, Error] {
  job(seconds_ago, [name, "4096", "4096", "0", "2", "1024", "0"])
}

proc record(rig: Rig, text: Str) {
  (rig.state / "jobs.tsv").write(text)
}

proc append(rig: Rig, text: Str) {
  let file = rig.state / "jobs.tsv"
  file.write((if file.exists() { file.read_text()? } else { "" }) + text)
}

# What agent-admit does at 1 MiB.
proc rotate(rig: Rig) {
  (rig.state / "jobs.tsv").rename(to: rig.state / "jobs.tsv.1", overwrite: true)
}

proc configure(rig: Rig, port: Str) {
  let directory = rig.home / ".config/agent-admit"
  directory.mkdir()
  let token = directory / "stats-token"
  token.write(TOKEN, mode: 0o600)
  let config = {endpoint: f"http://127.0.0.1:{port}", service: "agent-admit", host: HOST, token_file: token.display()}
  (directory / "stats.json").write(json.encode(config)?, mode: 0o600)
}

proc send(rig: Rig, arguments: List[Str] = []) -> Result[xsh_test.Run, Error] {
  let cache = e"SYNC_XSH_CACHE" ?? f"{e"XDG_CACHE_HOME" ?? f"{e"HOME"?}/.cache"}/usr-xsh"
  let scene: Map[Str] = {HOME: rig.home.display(), PATH: "/usr/bin:/bin", SYNC_XSH_CACHE: cache}
  xsh_test.exec([sender.display(), @arguments], rig.home, overlay: scene, drop: ["XDG_CONFIG_HOME", "XDG_STATE_HOME"])
}

proc sends(rig: Rig, code: Int, out: Str, err: Str = "") {
  let ran = send(rig)?
  xsh_test.same("stderr", ran.err, if err == "" { "" } else { f"agent-admit-stats: {err}\n" })
  xsh_test.same("stdout", ran.out, out)
  xsh_test.same_int("exit", ran.code, code)
}

proc stored(rig: Rig) -> Result[Int, Error] {
  Ok([entry for entry in fs.children(rig.receiver / "stored")?].len())
}

proc requests(rig: Rig) -> Result[List[Str], Error] {
  let file = rig.receiver / "requests"
  if file.exists() { file.read_lines() } else { Ok([]) }
}

proc waits(file: Path) {
  for _ in range(400) {
    return when file.exists()
    time.sleep(25ms)
  }
  fail f"{file} never appeared"
}

proc help_is_shown_and_an_argument_is_refused(rig: Rig) {
  let shown = send(rig, ["--help"])?
  xsh_test.same_int("help", shown.code, 0)
  xsh_test.has("help", shown.out, "usage: agent-admit-stats")
  xsh_test.has("help", shown.out, "\nMaintained by Joshua Li: https://github.com/joshuarli/usr\n")
  xsh_test.same_int("argument", send(rig, ["now"])?.code, 2)
}

proc nothing_happens_without_a_configuration(rig: Rig) {
  (rig.home / ".config/agent-admit/stats.json").remove()
  record(rig, fine(5, "a")?)
  sends(rig, 0, "")
  xsh_test.same("files", json.encode([entry.name for entry in fs.children(rig.state)?])?, "[\"jobs.tsv\"]")
  xsh_test.same_int("requests", requests(rig)?.len(), 0)
}

proc each_kind_of_end_has_its_own_code_and_no_name_is_sent(rig: Rig) {
  let ends = [
    job(70, ["secret-leaf", "4096", "8192", "3", "2", "1024", "0", "11", "5000000002"], class: "agent")?,
    job(60, ["secret-leaf", "4096", "4096", "0", "2", "1024", "7", "-", "-"])?,
    job(50, ["secret-leaf", "4096", "4096", "0", "2", "4096", "137"])?,
    job(40, ["secret-leaf", "4096", "4096", "0", "2", "1024", "137"])?,
    job(30, ["secret-leaf", "4096", "4096", "600", "0", "-", "refused"], class: "qualification")?,
    job(20, ["secret-leaf", "4096", "4096", "0", "2", "-", "-"])?,
    job(10, ["secret-leaf", "4096", "4096", "0", f"{2 * DAY}", "1024", "0"])?,
  ]
  record(rig, ends.join(""))
  sends(rig, 0, "7 stored, 0 already known\n")
  let sent = requests(rig)?
  xsh_test.same_int("requests", sent.len(), 1)
  for private in ["secret-leaf", TOKEN, rig.home.display()] { xsh_test.lacks("request", sent[0], private) }
  let events = json.decode(sent[0])?.require(Request)?.events
  let said = collect {
    for event in events {
      let one = event.require(Event)?
      let code = if one.outcome == "ok" { "-" } else { event.require(Failed)?.error.code }
      yield f"{one.operation} {one.outcome} {code} {one.durationMs} {json.encode(one.work)?}"
    }
  }
  let expected = [
    r"""job.agent ok - 2000 {"exit_code":0,"granted_bytes":8192,"peak_bytes":1024,"read_bytes":11,"requested_bytes":4096,"waited_ms":3000,"written_bytes":5000000002}""",
    r"""job.bench failed exit.nonzero 2000 {"exit_code":7,"granted_bytes":4096,"peak_bytes":1024,"requested_bytes":4096,"waited_ms":0}""",
    r"""job.bench failed exit.memory_limit 2000 {"exit_code":137,"granted_bytes":4096,"peak_bytes":4096,"requested_bytes":4096,"waited_ms":0}""",
    r"""job.bench failed exit.signal 2000 {"exit_code":137,"granted_bytes":4096,"peak_bytes":1024,"requested_bytes":4096,"waited_ms":0}""",
    r"""job.qualification failed admission.refused 0 {"granted_bytes":4096,"requested_bytes":4096,"waited_ms":600000}""",
    r"""job.bench lost exit.unrecorded 2000 {"granted_bytes":4096,"requested_bytes":4096,"waited_ms":0}""",
    r"""job.bench ok - 0 {"duration_unknown":1,"exit_code":0,"granted_bytes":4096,"peak_bytes":1024,"requested_bytes":4096,"waited_ms":0}""",
  ]
  xsh_test.same("events", said.join("\n"), expected.join("\n"))
  xsh_test.same("time", time.format_ms(events[0].require(Event)?.atMs, "%Y-%m-%dT%H:%M:%SZ", utc: true)?, ends[0].split("\t")[0])
}

proc a_line_counts_once_even_without_the_mark(rig: Rig) {
  record(rig, fine(9, "a")? + fine(8, "b")?)
  sends(rig, 0, "2 stored, 0 already known\n")
  sends(rig, 0, "0 stored, 0 already known\n")
  xsh_test.same_int("requests", requests(rig)?.len(), 1)
  append(rig, fine(7, "c")?)
  sends(rig, 0, "1 stored, 0 already known\n")
  (rig.state / "stats-sent.json").remove()
  sends(rig, 0, "0 stored, 3 already known\n")
  xsh_test.same_int("stored", stored(rig)?, 3)
}

proc identical_lines_are_separate_jobs(rig: Rig) {
  let line = fine(9, "a")?
  record(rig, line + line)
  sends(rig, 0, "2 stored, 0 already known\n")
  append(rig, line)
  sends(rig, 0, "1 stored, 0 already known\n")
}

proc a_half_written_line_waits_for_its_end(rig: Rig) {
  let line = fine(8, "b")?
  record(rig, fine(9, "a")? + line[..30])
  sends(rig, 0, "1 stored, 0 already known\n")
  append(rig, line[30..])
  sends(rig, 0, "1 stored, 0 already known\n")
}

proc a_line_that_is_no_record_is_dropped(rig: Rig) {
  let half = fine(9, "a")?[..30]
  record(rig, half + fine(8, "b")? + "\n" + fine(7, "c")? + fine(6, "d")?.replace("\t1024\t", with: "\tmany\t"))
  sends(rig, 0, "1 stored, 0 already known\n3 dropped: unreadable\n")
  sends(rig, 0, "0 stored, 0 already known\n")
}

proc a_rotated_record_is_finished_first(rig: Rig) {
  record(rig, fine(9, "a")?)
  sends(rig, 0, "1 stored, 0 already known\n")
  append(rig, fine(8, "b")?)
  rotate(rig)
  sends(rig, 0, "1 stored, 0 already known\n")
  append(rig, fine(7, "c")?)
  sends(rig, 0, "1 stored, 0 already known\n")
  rotate(rig)
  append(rig, fine(6, "d")?)
  sends(rig, 0, "1 stored, 0 already known\n")
  # Two rotations between two runs: the marked file is gone, and the two that are left are sent whole.
  rotate(rig)
  append(rig, fine(5, "e")?)
  rotate(rig)
  append(rig, fine(4, "f")?)
  sends(rig, 0, "2 stored, 0 already known\n")
  xsh_test.same_int("stored", stored(rig)?, 6)
}

proc an_old_line_is_dropped_before_it_spoils_a_batch(rig: Rig) {
  record(rig, fine(8 * DAY, "a")? + fine(9, "b")?)
  sends(rig, 0, "1 stored, 0 already known\n1 dropped: expired_event\n")
  xsh_test.same_int("requests", requests(rig)?.len(), 1)
}

proc a_refused_event_does_not_hold_up_the_others(rig: Rig) {
  var lines = [fine(400 - index, f"job-{index}")? for index in range(300)]
  lines[150] = job(250, ["odd", "4242", "4096", "0", "2", "1024", "0"])?
  record(rig, lines.join(""))
  (rig.receiver / "code").write("expired_event")
  (rig.receiver / "refuse").write("\"requested_bytes\":4242")
  sends(rig, 0, "299 stored, 0 already known\n1 dropped: expired_event\n")
  sends(rig, 0, "0 stored, 0 already known\n")
}

proc a_line_stored_with_other_content_is_left_alone(rig: Rig) {
  record(rig, fine(9, "a")?)
  sends(rig, 0, "1 stored, 0 already known\n")
  let kept = [entry.path for entry in fs.children(rig.receiver / "stored")?][0]
  kept.write("{\"eventId\":\"other\"}")
  (rig.state / "stats-sent.json").remove()
  append(rig, fine(8, "b")?)
  sends(rig, 0, "1 stored, 0 already known\n1 dropped: event_conflict\n")
  xsh_test.same("kept", kept.read_text()?, "{\"eventId\":\"other\"}")
}

proc an_event_from_the_receivers_future_waits(rig: Rig) {
  record(rig, fine(9, "a")?)
  (rig.receiver / "code").write("future_event")
  (rig.receiver / "refuse").write("job.bench")
  sends(rig, 1, "0 stored, 0 already known\n", err: "the rest waits for the next run: future_event")
  (rig.receiver / "refuse").remove()
  sends(rig, 0, "1 stored, 0 already known\n")
}

proc nothing_is_lost_or_doubled_while_stats_does_not_answer(rig: Rig) {
  record(rig, fine(9, "a")? + fine(8, "b")?)
  for case in [["429", "rate_limited"], ["401", "planned"], ["503", "http_503"]] {
    (rig.receiver / "plan").write(case[0] + "\n")
    sends(rig, 1, "0 stored, 0 already known\n", err: f"the rest waits for the next run: {case[1]}")
  }
  xsh_test.expect(!(rig.state / "stats-sent.json").exists()?, "an unsettled run left a mark")
  let port = (rig.receiver / "port").read_text()?
  configure(rig, "1")
  sends(rig, 1, "0 stored, 0 already known\n", err: "the rest waits for the next run: connect")
  configure(rig, port)
  # The receiver stores both events, and its answer is lost.
  (rig.receiver / "plan").write("lose\n")
  sends(rig, 1, "0 stored, 0 already known\n", err: "the rest waits for the next run: network")
  sends(rig, 0, "0 stored, 2 already known\n")
  xsh_test.same_int("stored", stored(rig)?, 2)
}

proc a_configuration_that_others_can_read_is_an_error(rig: Rig) {
  record(rig, fine(9, "a")?)
  (rig.home / ".config/agent-admit/stats.json").chmod(0o644)
  let ran = send(rig)?
  xsh_test.same_int("exit", ran.code, 2)
  xsh_test.has("stderr", ran.err, "must belong to this user and be closed to everyone else")
  xsh_test.same_int("requests", requests(rig)?.len(), 0)
}

# The two programs agree on the record only as text, so this one reads what the real agent-admit writes.
proc the_lines_that_agent_admit_writes_are_understood(rig: Rig) {
  let tree = rig.home / "tree"
  (tree / "bench/leaf").mkdir()
  (tree / "bench/leaf/memory.peak").write("512\n")
  let registry = rig.home / "hosts.json"
  registry.write("{\"hosts\": [], \"kind\": \"usr-hosts\"}\n")
  let launcher = rig.home / "launcher"
  xsh_test.write_exec(launcher, r"""#!/bin/sh
[ -z "${FULL:-}" ] || exit 75
while [ "$1" != -- ]; do shift; done
shift
exec "$@"
""")
  let scene: Map[Str] = {
    HOME: rig.home.display(), PATH: "/usr/bin:/bin", XDG_RUNTIME_DIR: rig.home.display(), USR_ADMISSION_TREE: tree.display(),
    USR_ADMISSION_REGISTRY: registry.display(), USR_ADMISSION_LAUNCHER: launcher.display(),
  }
  let argv = [admit.display(), "--class", "bench", "--name", "leaf", "--memory-max", "4K", "--wait", "1s", "--", "/bin/sh", "-c", "exit 7"]
  xsh_test.same_int("job", xsh_test.exec(argv, rig.home, overlay: scene, drop: ["XDG_STATE_HOME"])?.code, 7)
  xsh_test.same_int("refused job", xsh_test.exec(argv, rig.home, overlay: {...scene, FULL: "1"}, drop: ["XDG_STATE_HOME"])?.code, 75)
  sends(rig, 0, "2 stored, 0 already known\n")
  let body = requests(rig)?[0]
  for part in ["\"code\":\"exit.nonzero\"", "\"code\":\"admission.refused\"", "\"peak_bytes\":512", "\"requested_bytes\":4096"] { xsh_test.has("request", body, part) }
}

proc the_stats_producer_is_the_pinned_copy(_: Rig) {
  let pin = (tool / "src/stats_producer.lock").read_text()?.fields()
  xsh_test.expect(pin.len() == 2 and rx"^[0-9a-f]{40}$".matches(pin[0]), "the lock holds no revision and digest")
  xsh_test.same("digest of src/stats_producer.xsh, which must be copied from Stats again", hash.sha256(tool / "src/stats_producer.xsh")?.hex(), pin[1])
}

proc run_case(name: Str) -> Result[Unit, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close() }
  let home = scratch.host_path()?
  let rig = Rig(home:, state: home / ".local/state/agent-admit", receiver: home / "receiver")
  rig.state.mkdir()
  rig.receiver.mkdir()
  let out = home / "receiver.log"
  let xsh = applet.current_exe()?.display()
  let receiver = spawn process.command_argv(xsh, [xsh, (tool / "tests/fake_stats.xsh").display(), "--", rig.receiver.display()], stdin: p"/dev/null", stdout: out, stderr: out)?
  defer { let _ = receiver.cancel(signal: "TERM", kill_after: 1s) }
  waits(rig.receiver / "port")
  configure(rig, (rig.receiver / "port").read_text()?)
  match name {
    "help-is-shown-and-an-argument-is-refused" => help_is_shown_and_an_argument_is_refused(rig)
    "nothing-happens-without-a-configuration" => nothing_happens_without_a_configuration(rig)
    "each-kind-of-end-has-its-own-code-and-no-name-is-sent" => each_kind_of_end_has_its_own_code_and_no_name_is_sent(rig)
    "a-line-counts-once-even-without-the-mark" => a_line_counts_once_even_without_the_mark(rig)
    "identical-lines-are-separate-jobs" => identical_lines_are_separate_jobs(rig)
    "a-half-written-line-waits-for-its-end" => a_half_written_line_waits_for_its_end(rig)
    "a-line-that-is-no-record-is-dropped" => a_line_that_is_no_record_is_dropped(rig)
    "a-rotated-record-is-finished-first" => a_rotated_record_is_finished_first(rig)
    "an-old-line-is-dropped-before-it-spoils-a-batch" => an_old_line_is_dropped_before_it_spoils_a_batch(rig)
    "a-refused-event-does-not-hold-up-the-others" => a_refused_event_does_not_hold_up_the_others(rig)
    "a-line-stored-with-other-content-is-left-alone" => a_line_stored_with_other_content_is_left_alone(rig)
    "an-event-from-the-receivers-future-waits" => an_event_from_the_receivers_future_waits(rig)
    "nothing-is-lost-or-doubled-while-stats-does-not-answer" => nothing_is_lost_or_doubled_while_stats_does_not_answer(rig)
    "a-configuration-that-others-can-read-is-an-error" => a_configuration_that_others_can_read_is_an_error(rig)
    "the-lines-that-agent-admit-writes-are-understood" => the_lines_that_agent_admit_writes_are_understood(rig)
    "the-stats-producer-is-the-pinned-copy" => the_stats_producer_is_the_pinned_copy(rig)
    else => Err(xsh_test.TestError.Failed(f"unknown case: {name}"))
  }
}

let cases = if !args.is_empty() { args } else { [
  "help-is-shown-and-an-argument-is-refused",
  "nothing-happens-without-a-configuration",
  "each-kind-of-end-has-its-own-code-and-no-name-is-sent",
  "a-line-counts-once-even-without-the-mark",
  "identical-lines-are-separate-jobs",
  "a-half-written-line-waits-for-its-end",
  "a-line-that-is-no-record-is-dropped",
  "a-rotated-record-is-finished-first",
  "an-old-line-is-dropped-before-it-spoils-a-batch",
  "a-refused-event-does-not-hold-up-the-others",
  "a-line-stored-with-other-content-is-left-alone",
  "an-event-from-the-receivers-future-waits",
  "nothing-is-lost-or-doubled-while-stats-does-not-answer",
  "a-configuration-that-others-can-read-is-an-error",
  "the-lines-that-agent-admit-writes-are-understood",
  "the-stats-producer-is-the-pinned-copy",
] }
var failures = 0
for name in cases {
  if !xsh_test.report(name, run_case(name)) { failures += 1 }
}
exit 1 when failures > 0
print f"{cases.len()} cases passed"
