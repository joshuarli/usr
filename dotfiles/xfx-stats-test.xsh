use xsh_test

const HOST = "h_0123456789abcdef0123456789abcdef"
const TOKEN = "synthetic-token"
const SERVICE = "xfx"
const DAY = 86400
const MARKERS = ["PROMPT-MARKER-DO-NOT-PRINT", "ghp_markerhidden", "TOOL-ARG-MARKER-HIDDEN", "RESULT-MARKER-HIDDEN",
                 "XD-TASK-MARKER-HIDDEN", "XD-NOTE-MARKER-HIDDEN", "XD-PAYLOAD-MARKER-HIDDEN", "LIFECYCLE-MARKER-HIDDEN"]

let source = p".".resolve()?
let sender = fp"{source}/dotfiles/base/.local/bin/xfx-stats"
let tool = fp"{source}/tools/xfx-stats"
let fake = fp"{source}/tools/admission-stats/tests/fake_stats.xsh"

type Rig = {home: Path, receiver: Path, fix: Path, stubs: Path}
type Event = {schemaVersion: Int, eventId: Str, atMs: Int, operation: Str, outcome: Str, durationMs: Int, work: Map[Int],
              release: Str, service: Str, host: Str, error: Any?}
type Batch = {events: List[Any], producer: Map[Str]}
type Request = {events: List[Any]}
type Failure = {code: Str}
type Producer = {name: Str, version: Str}

const DOC_TEMPLATE = r"""{"schema":"session.observe/v1","version":1,"session":{"id":"@ID@","store_root":"/state/xfx","provenance":"xfx","workspace":{"cwd":"/repo","worktree":null},"lineage":{"parent_id":null,"relation":null,"resumed_from":@RESUMED@},"producer":{"harness":"xfx","version":"0.0.21"},"created_at":null,"updated_at":@UPDATED@},"entries":@ENTRIES@,"usage":[@USAGE@],"tool_calls":@TOOL_CALLS@,"skills":[],"lifecycle":@LIFECYCLE@,"xd":@XD@}"""

proc document(id: Str, resumed: Str, updated: Str, usage: List[Str], entries: Str = "[]", tool_calls: Str = "[]",
              lifecycle: Str = "[]", xd: Str = "[]") -> Str {
  (DOC_TEMPLATE
    .replace("@ID@", with: id)
    .replace("@RESUMED@", with: resumed)
    .replace("@UPDATED@", with: updated)
    .replace("@ENTRIES@", with: entries)
    .replace("@USAGE@", with: usage.join(separator: ","))
    .replace("@TOOL_CALLS@", with: tool_calls)
    .replace("@LIFECYCLE@", with: lifecycle)
    .replace("@XD@", with: xd))
}

proc row(id: Str, purpose: Str, status: Str, timestamp: Str, input: Str, prompt: Str, output: Str, reasoning: Str,
         cache_read: Str, cache_write: Str, unknown: List[Str]) -> Str {
  let unknown_text = "[" + ["\"" + name + "\"" for name in unknown].join(separator: ",") + "]"
  (r"""{"request_id":@ID@,"model":"plan-model","effort":"high","purpose":"@PURPOSE@","turn_id":1,"timestamp":@TIMESTAMP@,"input_tokens":@INPUT@,"prompt_tokens":@PROMPT@,"output_tokens":@OUTPUT@,"reasoning_tokens":@REASONING@,"cache_read_tokens":@CACHE_READ@,"cache_write_tokens":@CACHE_WRITE@,"cache_epoch":"e1-abc","prefix_hash":null,"status":"@STATUS@","unknown":@UNKNOWN@}"""
    .replace("@ID@", with: id)
    .replace("@PURPOSE@", with: purpose)
    .replace("@STATUS@", with: status)
    .replace("@TIMESTAMP@", with: timestamp)
    .replace("@INPUT@", with: input)
    .replace("@PROMPT@", with: prompt)
    .replace("@OUTPUT@", with: output)
    .replace("@REASONING@", with: reasoning)
    .replace("@CACHE_READ@", with: cache_read)
    .replace("@CACHE_WRITE@", with: cache_write)
    .replace("@UNKNOWN@", with: unknown_text))
}

proc quoted(text: Str) -> Str {
  "\"" + text + "\""
}

proc marker_extras() -> Result[List[Str], Error] {
  let entry = r"""{"turn_id":1,"index":0,"role":"user","kind":"message","text":"PROMPT-MARKER-DO-NOT-PRINT token=ghp_markerhidden","text_digest":null,"truncated":false,"timestamp":null,"committed":true,"origin":"model","tool":null,"call_id":null,"status":null}"""
  let call = r"""{"call_id":"call-1","tool":"shell","turn_id":1,"arguments_digest":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","arguments_text":"TOOL-ARG-MARKER-HIDDEN","result_digest":null,"result_text":"RESULT-MARKER-HIDDEN","result_status":"success","duration_ms":null,"permission":{"decision":"ask","resolution":"allow","outcome":"allowed","guard":"shell","timeout":false}}"""
  let lifecycle = r"""[{"kind":"stop","turn_id":1,"timestamp":null,"class":null,"detail":"LIFECYCLE-MARKER-HIDDEN"}]"""
  let xd = r"""[{"task_id":"XD-TASK-MARKER-HIDDEN","kind":"xfx.turn","version":1,"phase":"running","verdict":null,"wake_reason":null,"waiting":{"signals":[],"children":[],"deadline":null,"parked":false},"recovery":{"attempts":1,"restarts":0,"generation":1,"fence":1},"effects":[{"key":"EFFECT-MARKER-HIDDEN","operation":"provider.submit","state":"unknown","note":"XD-NOTE-MARKER-HIDDEN","resolution":null}],"revision":3,"checkpoint_digest":null,"payload":"XD-PAYLOAD-MARKER-HIDDEN"}]"""
  Ok([entry, call, lifecycle, xd])
}

proc xfx_session(rig: Rig, id: Str, doc: Str) -> Result[Unit, Error] {
  (rig.fix / "sessions").mkdir()
  fp"{rig.fix}/sessions/{id}.json".write(doc)
  fp"{rig.home}/.local/state/xfx/sessions/v2/{id}".mkdir()
  Ok(())
}

proc write_session(rig: Rig, id: Str, doc: Str) -> Result[Unit, Error] {
  fp"{rig.fix}/sessions/{id}.json".write(doc)
  Ok(())
}

proc install_xfx_stub(rig: Rig) -> Result[Unit, Error] {
  let body = r"""#!/bin/sh
id=""
while [ $# -gt 0 ]; do
  case "$1" in
    --session) shift; id="$1" ;;
  esac
  shift
done
file="@FIX@/sessions/$id.json"
if [ ! -f "$file" ]; then printf 'session not found: %s\n' "$id" >&2; exit 1; fi
cat "$file"
""".replace("@FIX@", with: rig.fix.display())
  xsh_test.write_exec(rig.stubs / "xfx", body)
}

proc configure(rig: Rig, port: Str) -> Result[Unit, Error] {
  let directory = rig.home / ".config/xfx-stats"
  directory.mkdir()
  let token = directory / "stats-token"
  token.write(TOKEN, mode: 0o600)?
  let config = {endpoint: f"http://127.0.0.1:{port}", service: SERVICE, host: HOST, token_file: token.display()}
  (directory / "stats.json").write(json.encode(config)?, mode: 0o600)
  Ok(())
}

proc send(rig: Rig, arguments: List[Str] = []) -> Result[xsh_test.Run, Error] {
  let cache = e"SYNC_XSH_CACHE" ?? f"{e"XDG_CACHE_HOME" ?? f"{e"HOME"?}/.cache"}/usr-xsh"
  let scene: Map[Str] = {HOME: rig.home.display(), PATH: f"{rig.stubs.display()}:/usr/sbin:/sbin:/usr/bin:/bin", SYNC_XSH_CACHE: cache}
  xsh_test.exec([sender.display(), @arguments], rig.home, overlay: scene,
                drop: ["XDG_CONFIG_HOME", "XDG_STATE_HOME", "XFX_STATE_HOME", "FX_HOME", "XD_STATE_HOME", "XFX_XD_DIR"])
}

proc sends(rig: Rig, code: Int, out: Str, err: Str = "") {
  let ran = send(rig)?
  xsh_test.same("stderr", ran.err, if err == "" { "" } else { f"xfx-stats: {err}\n" })
  xsh_test.same("stdout", ran.out, out)
  xsh_test.same_int("exit", ran.code, code)
}

proc stored(rig: Rig) -> Result[Int, Error] {
  let directory = rig.receiver / "stored"
  if !(directory.is_dir() ?? false) { return Ok(0) }
  Ok([entry for entry in fs.children(directory)?].len())
}

proc lines_of(file: Path) -> Result[List[Str], Error] {
  if !(file.exists() ?? false) { return Ok([]) }
  Ok([line for line in file.read_text()?.split("\n") if line != ""])
}

proc requests(rig: Rig) -> Result[List[Str], Error] {
  lines_of(rig.receiver / "requests")
}

proc wires(rig: Rig) -> Result[List[Str], Error] {
  lines_of(rig.receiver / "wire")
}

proc events_of(rig: Rig) -> Result[List[Event], Error] {
  var events: List[Event] = []
  for body in requests(rig)? {
    for raw in json.decode(body)?.require(Request)?.events {
      events = events + [raw.require(Event)?]
    }
  }
  Ok(events)
}

proc waits(file: Path) {
  for _ in range(400) {
    return when file.exists()
    time.sleep(25ms)
  }
  fail f"{file} never appeared"
}

proc event_work(event: Event) -> Str {
  json.encode(event.work)?
}

proc error_code(event: Event) -> Str {
  if let failure = event.error {
    match failure.require(Failure) {
      Ok(found) => { return found.code }
      Err(_) => { return "none" }
    }
  }
  "none"
}

proc help_is_shown_and_an_argument_is_refused(rig: Rig) {
  let shown = send(rig, ["--help"])?
  xsh_test.same_int("help", shown.code, 0)
  xsh_test.has("help", shown.out, "usage: xfx-stats")
  xsh_test.has("help footer", shown.out, "\nMaintained by Joshua Li: https://github.com/joshuarli/usr\n")
  xsh_test.same_int("argument", send(rig, ["now"])?.code, 2)
  xsh_test.same_int("requests", requests(rig)?.len(), 0)
}

proc nothing_happens_without_a_configuration(rig: Rig) {
  (rig.home / ".config/xfx-stats/stats.json").remove()
  let now = time.now()
  xfx_session(rig, "s-config", document("s-config", "null", f"{now}", [row("\"r-1\"", "primary", "completed", f"{now - 1000}", "1", "1", "1", "0", "0", "0", [])]))
  sends(rig, 0, "")
  xsh_test.same_int("requests", requests(rig)?.len(), 0)
  xsh_test.expect(!(rig.home / ".local/state/xfx-stats/stats-sent.json").exists()?, "a cursor was written without a configuration")
}

proc without_a_session_store_nothing_is_sent(rig: Rig) {
  sends(rig, 0, "0 stored, 0 already known\n")
  xsh_test.same_int("requests", requests(rig)?.len(), 0)
  xsh_test.expect(!(rig.home / ".local/state/xfx-stats/stats-sent.json").exists()?, "an idle run wrote a cursor")
}

proc a_missing_xfx_is_a_setup_error(rig: Rig) {
  (rig.stubs / "xfx").remove()
  fp"{rig.home}/.local/state/xfx/sessions/v2/s-missing".mkdir(parents: true)?
  sends(rig, 2, "", "xfx executable not found on PATH")
  xsh_test.same_int("requests", requests(rig)?.len(), 0)
}

proc events_translate_rows_and_hide_private_data(rig: Rig) {
  let now = time.now()
  let updated = now - 30000
  let extras = marker_extras()?
  let rows = [
    row("\"r-primary-1\"", "primary", "completed", f"{now - 10000}", "100", "1000", "20", "5", "900", "80", []),
    row("\"r-primary-1\"", "primary", "completed", f"{now - 10000}", "100", "1000", "20", "5", "900", "80", []),
    row("\"r-primary-2\"", "primary", "completed", "null", "40", "200", "12", "2", "160", "0", []),
    row("\"r-aux-1\"", "auxiliary", "completed", f"{now - 9000}", "60", "60", "8", "null", "0", "40", ["reasoning_tokens"]),
    row("\"r-compact-1\"", "compaction", "completed", f"{now - 8000}", "500", "700", "30", "0", "200", "300", []),
    row("\"r-abort-1\"", "aborted", "aborted", f"{now - 7000}", "50", "450", "0", "null", "400", "0", ["reasoning_tokens"]),
    row("\"r-interrupt-1\"", "interrupted", "interrupted", f"{now - 6000}", "60", "60", "null", "3", "null", "null", ["output_tokens", "cache_read_tokens", "cache_write_tokens"]),
    row("\"r-failed-1\"", "primary", "failed", f"{now - 5000}", "null", "null", "null", "null", "null", "null", ["input_tokens", "prompt_tokens", "output_tokens", "reasoning_tokens", "cache_read_tokens", "cache_write_tokens"]),
    row("null", "primary", "completed", f"{now - 4000}", "7", "7", "2", "null", "null", "null", ["reasoning_tokens", "cache_read_tokens", "cache_write_tokens"]),
  ]
  xfx_session(rig, "s-main", document("s-main", "null", f"{updated}", rows, entries: "[" + extras[0] + "]", tool_calls: "[" + extras[1] + "]",
                                        lifecycle: extras[2], xd: extras[3]))
  sends(rig, 0, "8 stored, 0 already known\n")
  xsh_test.same_int("requests", requests(rig)?.len(), 1)
  let wire = wires(rig)?
  xsh_test.same("wire", wire[0], "POST /ingest/observe/v1/xfx/batches content-type=application/json authorization=Bearer synthetic-token")
  let body = requests(rig)?[0]
  xsh_test.expect(body.byte_len() <= 65536, "batch exceeds 64 KiB")
  let batch = json.decode(body)?.require(Batch)?
  xsh_test.same_int("events", batch.events.len(), 8)
  let producer = json.decode(json.encode(batch.producer)?)?.require(Producer)?
  xsh_test.same("producer name", producer.name, "stats-xsh")
  xsh_test.same("producer version", producer.version, "0.1.0")
  let events = events_of(rig)?
  xsh_test.same_int("stored events", events.len(), 8)
  for event in events {
    xsh_test.same_int("schemaVersion", event.schemaVersion, 1)
    xsh_test.expect(rx"^[0-9a-f]{64}$".matches(event.eventId), "eventId is not a SHA-256 hex digest")
    xsh_test.same_int("durationMs", event.durationMs, 0)
    xsh_test.same("release", event.release, "1")
    xsh_test.same("service", event.service, SERVICE)
    xsh_test.same("host", event.host, HOST)
    xsh_test.expect(event.work.len() <= 16, f"event work exceeds 16 keys: {event.work.len()}")
  }
  let expected_ids = [
    hash.sha256(bytes.from_text(f"{HOST}\nrequest:r-primary-1")).hex(),
    hash.sha256(bytes.from_text(f"{HOST}\nrequest:r-primary-2")).hex(),
    hash.sha256(bytes.from_text(f"{HOST}\nrequest:r-aux-1")).hex(),
    hash.sha256(bytes.from_text(f"{HOST}\nrequest:r-compact-1")).hex(),
    hash.sha256(bytes.from_text(f"{HOST}\nrequest:r-abort-1")).hex(),
    hash.sha256(bytes.from_text(f"{HOST}\nrequest:r-interrupt-1")).hex(),
    hash.sha256(bytes.from_text(f"{HOST}\nrequest:r-failed-1")).hex(),
  ]
  for index in range(expected_ids.len()) {
    xsh_test.same(f"event id {index}", events[index].eventId, expected_ids[index])
  }
  xsh_test.same("primary completed", f"{events[0].operation} {events[0].outcome} {event_work(events[0])}",
                r"""xfx.usage.primary ok {"cache_read_tokens":900,"cache_write_tokens":80,"duration_unknown":1,"input_tokens":100,"output_tokens":20,"prompt_tokens":1000,"reasoning_tokens":5}""")
  xsh_test.same_int("row timestamp wins", events[0].atMs, now - 10000)
  xsh_test.same("primary null timestamp", f"{events[1].operation} {events[1].outcome} {event_work(events[1])}",
                r"""xfx.usage.primary ok {"cache_read_tokens":160,"cache_write_tokens":0,"duration_unknown":1,"input_tokens":40,"output_tokens":12,"prompt_tokens":200,"reasoning_tokens":2,"time_unknown":1}""")
  xsh_test.same_int("session updated_at fallback", events[1].atMs, updated)
  xsh_test.same("auxiliary unknown", f"{events[2].operation} {events[2].outcome} {event_work(events[2])}",
                r"""xfx.usage.auxiliary ok {"cache_read_tokens":0,"cache_write_tokens":40,"duration_unknown":1,"input_tokens":60,"output_tokens":8,"prompt_tokens":60,"reasoning_tokens_unknown":1}""")
  xsh_test.same_int("explicit timestamp aux", events[2].atMs, now - 9000)
  xsh_test.same("compaction zero", f"{events[3].operation} {events[3].outcome} {event_work(events[3])}",
                r"""xfx.usage.compaction ok {"cache_read_tokens":200,"cache_write_tokens":300,"duration_unknown":1,"input_tokens":500,"output_tokens":30,"prompt_tokens":700,"reasoning_tokens":0}""")
  xsh_test.same("aborted", f"{events[4].operation} {events[4].outcome} {event_work(events[4])}",
                r"""xfx.usage.aborted aborted {"cache_read_tokens":400,"cache_write_tokens":0,"duration_unknown":1,"input_tokens":50,"output_tokens":0,"prompt_tokens":450,"reasoning_tokens_unknown":1}""")
  xsh_test.same("aborted error", error_code(events[4]), "request.aborted")
  xsh_test.same("interrupted", f"{events[5].operation} {events[5].outcome} {event_work(events[5])}",
                r"""xfx.usage.interrupted interrupted {"cache_read_tokens_unknown":1,"cache_write_tokens_unknown":1,"duration_unknown":1,"input_tokens":60,"output_tokens_unknown":1,"prompt_tokens":60,"reasoning_tokens":3}""")
  xsh_test.same("interrupted error", error_code(events[5]), "request.interrupted")
  xsh_test.same("failed", f"{events[6].operation} {events[6].outcome} {event_work(events[6])}",
                r"""xfx.usage.primary failed {"cache_read_tokens_unknown":1,"cache_write_tokens_unknown":1,"duration_unknown":1,"input_tokens_unknown":1,"output_tokens_unknown":1,"prompt_tokens_unknown":1,"reasoning_tokens_unknown":1}""")
  xsh_test.same("failed error", error_code(events[6]), "request.failed")
  xsh_test.same_int("failed timestamp", events[6].atMs, now - 5000)
  xsh_test.same("row without id", f"{events[7].operation} {events[7].outcome} {event_work(events[7])}",
                r"""xfx.usage.primary ok {"cache_read_tokens_unknown":1,"cache_write_tokens_unknown":1,"duration_unknown":1,"input_tokens":7,"output_tokens":2,"prompt_tokens":7,"reasoning_tokens_unknown":1}""")
  xsh_test.same_int("primary completed input sum", 100 + 40 + 7, (events[0].work.get("input_tokens") ?? 0) + (events[1].work.get("input_tokens") ?? 0) + (events[7].work.get("input_tokens") ?? 0))
  xsh_test.same_int("aborted cache read", 400, events[4].work.get("cache_read_tokens") ?? 0)
  xsh_test.same_int("compaction cache write", 300, events[3].work.get("cache_write_tokens") ?? 0)
  let again = send(rig)?
  xsh_test.same_int("idle rerun exit", again.code, 0)
  let all_text = (wires(rig)? + requests(rig)? + [again.out, again.err, (rig.home / ".local/state/xfx-stats/stats-sent.json").read_text()?]).join(separator: "\n")
  for marker in MARKERS { xsh_test.lacks(f"no {marker}", all_text, marker) }
  xsh_test.same_int("stored", stored(rig)?, 8)
}

proc rows_without_request_id_stay_separate(rig: Rig) {
  let now = time.now()
  let one = row("null", "primary", "completed", f"{now - 2000}", "3", "3", "1", "0", "0", "0", [])
  xfx_session(rig, "s-noid", document("s-noid", "null", f"{now}", [one, one]))?
  sends(rig, 0, "2 stored, 0 already known\n")
  let events = events_of(rig)?
  xsh_test.same_int("events", events.len(), 2)
  xsh_test.expect(events[0].eventId != events[1].eventId, "identical rows without request_id shared an event id")
  sends(rig, 0, "0 stored, 0 already known\n")
  xsh_test.same_int("requests", requests(rig)?.len(), 1)
  xsh_test.same_int("stored", stored(rig)?, 2)
}

proc cursor_resumes_without_duplicating(rig: Rig) {
  let now = time.now()
  let first = row("\"r-one\"", "primary", "completed", f"{now - 2000}", "10", "10", "2", "0", "0", "0", [])
  xfx_session(rig, "s-cursor", document("s-cursor", "null", f"{now - 1000}", [first]))?
  sends(rig, 0, "1 stored, 0 already known\n")
  sends(rig, 0, "0 stored, 0 already known\n")
  xsh_test.same_int("requests after idle run", requests(rig)?.len(), 1)
  let second = row("\"r-two\"", "primary", "completed", f"{now - 1500}", "20", "20", "4", "1", "0", "0", [])
  write_session(rig, "s-cursor", document("s-cursor", "null", f"{now - 500}", [first, second]))?
  sends(rig, 0, "1 stored, 0 already known\n")
  xsh_test.same_int("requests after append", requests(rig)?.len(), 2)
  let batch = json.decode(requests(rig)?[1])?.require(Request)?
  xsh_test.same_int("new batch events", batch.events.len(), 1)
  xsh_test.same_int("stored after append", stored(rig)?, 2)
  (rig.home / ".local/state/xfx-stats/stats-sent.json").remove()
  sends(rig, 0, "0 stored, 2 already known\n")
  xsh_test.same_int("requests after cursor loss", requests(rig)?.len(), 3)
  xsh_test.same_int("stored after cursor loss", stored(rig)?, 2)
  xsh_test.expect((rig.home / ".local/state/xfx-stats/stats-sent.json").exists()?, "cursor was not restored")
}

proc resumed_lineage_copies_count_once(rig: Rig) {
  let now = time.now()
  let shared = row("\"r-shared\"", "primary", "completed", f"{now - 3000}", "10", "10", "2", "0", "0", "0", [])
  let parent_only = row("\"r-parent\"", "primary", "completed", f"{now - 2500}", "20", "20", "4", "0", "0", "0", [])
  let resumed_only = row("\"r-resumed\"", "primary", "completed", f"{now - 2000}", "30", "30", "6", "0", "0", "0", [])
  xfx_session(rig, "s-parent", document("s-parent", "null", f"{now - 1000}", [shared, parent_only]))?
  xfx_session(rig, "s-resumed", document("s-resumed", quoted("s-parent"), f"{now - 900}", [shared, resumed_only]))?
  sends(rig, 0, "3 stored, 0 already known\n")
  xsh_test.same_int("stored", stored(rig)?, 3)
  sends(rig, 0, "0 stored, 0 already known\n")
  xsh_test.same_int("requests", requests(rig)?.len(), 1)
  (rig.home / ".local/state/xfx-stats/stats-sent.json").remove()
  sends(rig, 0, "0 stored, 3 already known\n")
  xsh_test.same_int("stored after cursor loss", stored(rig)?, 3)
}

proc conflicting_request_ids_are_refused(rig: Rig) {
  let now = time.now()
  let first = row("\"r-conflict\"", "primary", "completed", f"{now - 2000}", "10", "10", "2", "0", "0", "0", [])
  let second = row("\"r-conflict\"", "primary", "completed", f"{now - 2000}", "20", "20", "2", "0", "0", "0", [])
  xfx_session(rig, "s-a", document("s-a", "null", f"{now - 1000}", [first]))?
  xfx_session(rig, "s-b", document("s-b", "null", f"{now - 900}", [second]))?
  sends(rig, 2, "", "conflicting duplicate request_id r-conflict in XFX usage")
  xsh_test.same_int("requests", requests(rig)?.len(), 0)
  xsh_test.expect(!(rig.home / ".local/state/xfx-stats/stats-sent.json").exists()?, "a conflict wrote a cursor")
}

proc stats_conflict_halves_the_batch_and_drops_only_that_event(rig: Rig) {
  let now = time.now()
  let bad = row("\"r-conflict\"", "primary", "completed", f"{now - 2000}", "10", "10", "2", "0", "0", "0", [])
  let good = row("\"r-good\"", "primary", "completed", f"{now - 2000}", "20", "20", "4", "0", "0", "0", [])
  xfx_session(rig, "s-conflict", document("s-conflict", "null", f"{now - 1000}", [bad, good]))?
  let bad_id = hash.sha256(bytes.from_text(f"{HOST}\nrequest:r-conflict")).hex()
  let kept = fp"{rig.receiver}/stored/{bad_id}"
  kept.write("{\"eventId\":\"" + bad_id + "\",\"first\":true}")
  sends(rig, 0, "1 stored, 0 already known\n1 dropped: event_conflict\n")
  xsh_test.same("conflicting event kept first", kept.read_text()?, "{\"eventId\":\"" + bad_id + "\",\"first\":true}")
  let good_id = hash.sha256(bytes.from_text(f"{HOST}\nrequest:r-good")).hex()
  xsh_test.expect(fp"{rig.receiver}/stored/{good_id}".exists()?, "the good event was not stored")
  xsh_test.same_int("stored", stored(rig)?, 2)
  sends(rig, 0, "0 stored, 0 already known\n")
}

proc a_reclassified_row_keeps_the_first_event(rig: Rig) {
  let now = time.now()
  let pending = row("\"r-pending\"", "interrupted", "interrupted", f"{now - 2000}", "10", "10", "null", "null", "null", "null", ["output_tokens", "reasoning_tokens", "cache_read_tokens", "cache_write_tokens"])
  xfx_session(rig, "s-reclass", document("s-reclass", "null", f"{now - 1000}", [pending]))?
  sends(rig, 0, "1 stored, 0 already known\n")
  let completed = row("\"r-pending\"", "primary", "completed", f"{now - 2000}", "10", "10", "2", "0", "0", "0", [])
  write_session(rig, "s-reclass", document("s-reclass", "null", f"{now - 500}", [completed]))?
  sends(rig, 0, "0 stored, 0 already known\n1 dropped: event_conflict\n")
  xsh_test.same_int("requests", requests(rig)?.len(), 1)
  xsh_test.same_int("stored", stored(rig)?, 1)
}

proc rate_limits_and_lost_answers_retry_without_duplicating(rig: Rig) {
  let now = time.now()
  xfx_session(rig, "s-retry", document("s-retry", "null", f"{now}", [row("\"r-retry\"", "primary", "completed", f"{now - 1000}", "10", "10", "2", "0", "0", "0", [])]))?
  (rig.receiver / "plan").write("429\n")
  sends(rig, 1, "0 stored, 0 already known\n", err: "the rest waits for the next run: rate_limited")
  xsh_test.expect(!(rig.home / ".local/state/xfx-stats/stats-sent.json").exists()?, "a rate-limited run wrote a cursor")
  sends(rig, 0, "1 stored, 0 already known\n")
  write_session(rig, "s-retry", document("s-retry", "null", f"{now}", [row("\"r-retry\"", "primary", "completed", f"{now - 1000}", "10", "10", "2", "0", "0", "0", []),
                                                                         row("\"r-retry-2\"", "primary", "completed", f"{now - 900}", "11", "11", "3", "0", "0", "0", [])]))?
  (rig.receiver / "plan").write("503\n")
  sends(rig, 1, "0 stored, 0 already known\n", err: "the rest waits for the next run: http_503")
  (rig.receiver / "plan").write("lose\n")
  sends(rig, 1, "0 stored, 0 already known\n", err: "the rest waits for the next run: network")
  sends(rig, 0, "0 stored, 1 already known\n")
  xsh_test.same_int("stored", stored(rig)?, 2)
}

proc expired_and_future_events_are_dropped_or_waited(rig: Rig) {
  let now = time.now()
  let old = row("\"r-old\"", "primary", "completed", f"{now - 8 * DAY * 1000}", "10", "10", "2", "0", "0", "0", [])
  xfx_session(rig, "s-old", document("s-old", "null", f"{now}", [old]))?
  sends(rig, 0, "0 stored, 0 already known\n1 dropped: expired_event\n")
  xsh_test.same_int("requests old", requests(rig)?.len(), 0)
  let future = row("\"r-future\"", "primary", "completed", f"{now + 10 * 60000}", "10", "10", "2", "0", "0", "0", [])
  xfx_session(rig, "s-future", document("s-future", "null", f"{now}", [future]))?
  sends(rig, 1, "0 stored, 0 already known\n", err: "the rest waits for the next run: future_event")
  xsh_test.same_int("requests future", requests(rig)?.len(), 0)
  let fixed = row("\"r-future\"", "primary", "completed", f"{now - 1000}", "10", "10", "2", "0", "0", "0", [])
  write_session(rig, "s-future", document("s-future", "null", f"{now}", [fixed]))?
  sends(rig, 0, "1 stored, 0 already known\n")
}

proc batches_respect_the_event_and_byte_limits(rig: Rig) {
  let now = time.now()
  var rows: List[Str] = []
  for index in range(140) {
    let id = "r-" + f"{index}"
    rows = rows + [row(quoted(id), "primary", "completed", f"{now - 1000}", "1", "1", "1", "0", "0", "0", [])]
  }
  xfx_session(rig, "s-many", document("s-many", "null", f"{now}", rows))?
  sends(rig, 0, "140 stored, 0 already known\n")
  let sent = requests(rig)?
  xsh_test.expect(sent.len() >= 2, f"140 events were sent in {sent.len()} batch(es)")
  var total = 0
  for body in sent {
    xsh_test.expect(body.byte_len() <= 65536, f"batch is {body.byte_len()} bytes")
    let events = json.decode(body)?.require(Request)?.events
    xsh_test.expect(events.len() <= 128, f"batch holds {events.len()} events")
    total += events.len()
  }
  xsh_test.same_int("total events", total, 140)
  xsh_test.same_int("stored", stored(rig)?, 140)
}

proc a_configuration_that_others_can_read_is_an_error(rig: Rig) {
  (rig.home / ".config/xfx-stats/stats.json").chmod(0o644)
  let ran = send(rig)?
  xsh_test.same_int("exit", ran.code, 2)
  xsh_test.has("stderr", ran.err, "must belong to this user and be closed to everyone else")
  xsh_test.same_int("requests", requests(rig)?.len(), 0)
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
  let rig = Rig(home:, receiver: home / "receiver", fix: home / "fix", stubs: home / "stubs")
  rig.receiver.mkdir()
  rig.fix.mkdir()
  rig.stubs.mkdir()
  install_xfx_stub(rig)?
  let out = home / "receiver.log"
  let xsh = applet.current_exe()?.display()
  let receiver = spawn process.command_argv(xsh, [xsh, fake.display(), "--", rig.receiver.display()], stdin: p"/dev/null", stdout: out, stderr: out)?
  defer { let _ = receiver.cancel(signal: "TERM", kill_after: 1s) }
  waits(rig.receiver / "port")
  configure(rig, (rig.receiver / "port").read_text()?)?
  match name {
    "help-is-shown-and-an-argument-is-refused" => help_is_shown_and_an_argument_is_refused(rig)
    "nothing-happens-without-a-configuration" => nothing_happens_without_a_configuration(rig)
    "without-a-session-store-nothing-is-sent" => without_a_session_store_nothing_is_sent(rig)
    "a-missing-xfx-is-a-setup-error" => a_missing_xfx_is_a_setup_error(rig)
    "events-translate-rows-and-hide-private-data" => events_translate_rows_and_hide_private_data(rig)
    "rows-without-request-id-stay-separate" => rows_without_request_id_stay_separate(rig)
    "cursor-resumes-without-duplicating" => cursor_resumes_without_duplicating(rig)
    "resumed-lineage-copies-count-once" => resumed_lineage_copies_count_once(rig)
    "conflicting-request-ids-are-refused" => conflicting_request_ids_are_refused(rig)
    "stats-conflict-halves-the-batch-and-drops-only-that-event" => stats_conflict_halves_the_batch_and_drops_only_that_event(rig)
    "a-reclassified-row-keeps-the-first-event" => a_reclassified_row_keeps_the_first_event(rig)
    "rate-limits-and-lost-answers-retry-without-duplicating" => rate_limits_and_lost_answers_retry_without_duplicating(rig)
    "expired-and-future-events-are-dropped-or-waited" => expired_and_future_events_are_dropped_or_waited(rig)
    "batches-respect-the-event-and-byte-limits" => batches_respect_the_event_and_byte_limits(rig)
    "a-configuration-that-others-can-read-is-an-error" => a_configuration_that_others_can_read_is_an_error(rig)
    "the-stats-producer-is-the-pinned-copy" => the_stats_producer_is_the_pinned_copy(rig)
    else => Err(xsh_test.TestError.Failed(f"unknown case: {name}"))
  }
}

let cases = if !args.is_empty() { args } else { [
  "help-is-shown-and-an-argument-is-refused",
  "nothing-happens-without-a-configuration",
  "without-a-session-store-nothing-is-sent",
  "a-missing-xfx-is-a-setup-error",
  "events-translate-rows-and-hide-private-data",
  "rows-without-request-id-stay-separate",
  "cursor-resumes-without-duplicating",
  "resumed-lineage-copies-count-once",
  "conflicting-request-ids-are-refused",
  "stats-conflict-halves-the-batch-and-drops-only-that-event",
  "a-reclassified-row-keeps-the-first-event",
  "rate-limits-and-lost-answers-retry-without-duplicating",
  "expired-and-future-events-are-dropped-or-waited",
  "batches-respect-the-event-and-byte-limits",
  "a-configuration-that-others-can-read-is-an-error",
  "the-stats-producer-is-the-pinned-copy",
] }
var failures = 0
for name in cases {
  if !xsh_test.report(name, run_case(name)) { failures += 1 }
}
exit 1 when failures > 0
print f"{cases.len()} cases passed"
