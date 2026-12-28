##! xfx-telemetry consumer tests: calculations, unknowns, epochs, duplicates, refusals.

error TestError = Failed(message: Str)

type Run = {code: Int, out: Str, err: Str}

let root = Path(args[0])
let launcher = root / "tools/xfx-telemetry/run.sh"
let fixtures = root / "tools/xfx-telemetry/fixtures"
let usage_fixture = (fixtures / "usage-requests.json").display()
let golden_fixture = (fixtures / "session-golden.json").display()
let conflict_fixture = (fixtures / "duplicate-conflict.json").display()
let warm_fixture = (fixtures / "prefix-warm.json").display()
let compaction_fixture = (fixtures / "prefix-compaction.json").display()
let restart_fixture = (fixtures / "prefix-restart.json").display()
let resume_a_fixture = (fixtures / "prefix-resume-a.json").display()
let resume_same_fixture = (fixtures / "prefix-resume-same.json").display()
let resume_changed_fixture = (fixtures / "prefix-resume-changed.json").display()
let unknown_fixture = (fixtures / "prefix-unknown.json").display()
let xd_fixture = (fixtures / "xd-resume.json").display()
let xd_linked_fixture = (fixtures / "xd-resume-linked.json").display()

const HASH_A = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
const HASH_B = "fedcba9876543210fedcba9876543210fedcba9876543210fedcba9876543210"
const HASH_OTHER = "1111111111111111111111111111111111111111111111111111111111111111"

const EMPTY_DOC = r"""{"schema":"session.observe/v1","version":1,"session":{"id":"s","provenance":"xfx"},"usage":[]}"""
const VALID_ROW = r"""{"request_id":"x","model":"m","effort":"low","purpose":"primary","turn_id":1,"timestamp":null,"input_tokens":10,"output_tokens":2,"reasoning_tokens":1,"cache_read_tokens":0,"cache_write_tokens":0,"cache_epoch":"e","status":"completed","unknown":[]}"""

proc expect(condition: Bool, detail: Str) -> Result[Unit, Error] {
  return Err(TestError.Failed(detail)) when !condition
  Ok(())
}

proc tool(words: List[Str]) -> Result[Run, Error] {
  let ran = run.capture --text sh $launcher @words
  Ok(Run(code: ran.status.exit_code()?, out: ran.stdout, err: ran.stderr))
}

proc member(value: Any, key: Str) -> Any {
  if value is Map[Any] {
    match value.require(Map[Any]) {
      Ok(record) => { return record.get(key) ?? null }
      Err(_) => { return null }
    }
  }
  null
}

proc text_of(value: Any) -> Str? {
  if value is Str {
    match value.require(Str) {
      Ok(text) => text
      Err(_) => null
    }
  } else { null }
}

proc integer_of(value: Any) -> Int? {
  if value is Int {
    match value.require(Int) {
      Ok(number) => number
      Err(_) => null
    }
  } else { null }
}

proc number_of(value: Any) -> Float? {
  if value is Float {
    match value.require(Float) {
      Ok(number) => { return number }
      Err(_) => { return null }
    }
  }
  if value is Int {
    match value.require(Int) {
      Ok(number) => { return number.float() }
      Err(_) => { return null }
    }
  }
  null
}

proc elements(value: Any) -> List[Any] {
  if value is List[Any] {
    match value.require(List[Any]) {
      Ok(items) => items
      Err(_) => []
    }
  } else { [] }
}

proc at(value: Any, keys: List[Str]) -> Any {
  var current = value
  for key in keys { current = member(current, key) }
  current
}

proc at_int(value: Any, keys: List[Str]) -> Int? {
  integer_of(at(value, keys))
}

proc at_text(value: Any, keys: List[Str]) -> Str? {
  text_of(at(value, keys))
}

proc at_number(value: Any, keys: List[Str]) -> Float? {
  number_of(at(value, keys))
}

proc at_texts(value: Any, keys: List[Str]) -> Result[List[Str], Error] {
  var found: List[Str] = []
  for item in elements(at(value, keys)) {
    guard let text = text_of(item) else { return Err(TestError.Failed("expected a list of strings")) }
    found = found + [text]
  }
  Ok(found)
}

proc near(value: Float?, wanted: Float) -> Bool {
  guard let actual = value else { return false }
  let difference = actual - wanted
  let magnitude = if difference < 0.0 { -difference } else { difference }
  magnitude < 0.000001
}

proc decoded(executed: Run) -> Result[Any, Error] {
  expect(executed.code == 0, f"exit {executed.code}: {executed.err}")?
  json.decode(executed.out)
}

proc row_doc(row: Str) -> Str {
  r"""{"schema":"session.observe/v1","version":1,"session":{"id":"s","provenance":"xfx"},"usage":[""" + row + "]}"
}

proc usage_report() -> Result[Unit, Error] {
  let json_run = tool(["--json", usage_fixture])?
  let report = decoded(json_run)?
  expect(at_text(report, ["schema"]) == "xfx.telemetry/v1", "report schema")?
  expect(at_text(report, ["session", "id"]) == "0123456789abcdef0123456789abcdef", "session id")?
  expect(at_text(report, ["session", "provenance"]) == "xfx", "provenance")?
  expect(at_text(report, ["session", "cwd"]) == "/work/tree", "cwd")?
  expect(at(report, ["session", "parent_id"]) == null and at(report, ["session", "relation"]) == null, "lineage null")?
  expect(at_int(report, ["duplicates", "rows_collapsed"]) == 1, "duplicate rows collapsed")?
  expect(at_texts(report, ["duplicates", "request_ids"])? == ["r-primary-2"], "duplicate ids")?
  expect(at_int(report, ["without_request_id"]) == 1, "without request_id")?

  let requests = elements(at(report, ["requests"]))
  expect(requests.len() == 8, f"request count {requests.len()}")?
  expect(at_texts(report, ["requests"]) is Err(_), "requests are objects, not strings")?
  let expected_ids: List[Str?] = ["r-primary-1", "r-primary-2", "r-aux-1", "r-compact-1", "r-primary-3", "r-abort-1", "r-interrupt-1", null]
  let ids = [at_text(item, ["request_id"]) for item in requests]
  expect(ids == expected_ids, "request ids differ")?
  expect(at(requests[7], ["request_id"]) == null, "last request has no request_id")?
  let purposes = [at_text(item, ["purpose"]) ?? "" for item in requests]
  expect(purposes == ["primary", "primary", "auxiliary", "compaction", "primary", "aborted", "interrupted", "primary"], f"purposes {purposes.join(separator: ",")}")?
  let statuses = [at_text(item, ["status"]) ?? "" for item in requests]
  expect(statuses == ["completed", "completed", "completed", "completed", "completed", "aborted", "interrupted", "completed"], "row statuses")?
  let epochs = [at_text(item, ["cache_epoch"]) ?? "?" for item in requests]
  expect(epochs == ["epoch-a", "epoch-a", "epoch-a", "epoch-b", "epoch-b", "epoch-b", "epoch-b", "?"], f"row epochs {epochs.join(separator: ",")}")?
  expect(at_int(requests[0], ["input_tokens"]) == 100 and at_int(requests[0], ["cache_read_tokens"]) == 0, "row tokens")?
  expect(at_int(requests[0], ["prompt_tokens"]) == 100 and at_int(requests[1], ["prompt_tokens"]) == 200, "row prompt totals")?
  expect(at_text(requests[0], ["model_observed"]) == "plan-model" and at(requests[0], ["effort_observed"]) == null, "observed identity passthrough")?
  expect(at_int(requests[6], ["cache_read_tokens"]) == null and "cache_read_tokens" in elements(at(requests[6], ["unknown"])), "unknown cache field listed")?
  expect(at(requests[0], ["prefix_hash"]) == null and "\"timestamp\":null" in json.encode(requests[0])?, "row prefix_hash absent stays null and timestamp carried")?
  let legacy_audit = ["prefix_audit"]
  expect(at_int(report, legacy_audit + ["requests"]) == 6 and at_int(report, legacy_audit + ["cold_requests"]) == 1, "legacy prefix cold count")?
  expect(at_int(report, legacy_audit + ["unknown_requests"]) == 5 and at_int(report, legacy_audit + ["reuse_requests"]) == 0, "legacy prefix unknown count")?
  expect(at_int(report, legacy_audit + ["miss_reasons", "cold_start"]) == 1 and at_int(report, legacy_audit + ["miss_reasons", "prefix_unknown"]) == 5, "legacy prefix miss reasons")?
  expect(at_text(report, legacy_audit + ["resume", "outcome"]) == "not_resumed" and at(report, legacy_audit + ["resume", "linked"]) == false, "legacy resume not resumed")?
  let legacy_transitions = elements(at(report, legacy_audit + ["transitions"]))
  expect(legacy_transitions.len() == 6 and at_text(legacy_transitions[0], ["outcome"]) == "cold" and at_text(legacy_transitions[0], ["proof"]) == "unknown", "legacy first transition unknown proof")?
  expect(at_text(legacy_transitions[1], ["outcome"]) == "unknown" and at_text(legacy_transitions[1], ["miss_reason"]) == "prefix_unknown", "legacy second transition unknown prefix")?
  expect(at_int(report, legacy_audit + ["xd_recovery", "tasks"]) == 0 and at_int(report, legacy_audit + ["unrecorded_epoch_requests"]) == 1, "legacy xd and unrecorded epoch")?

  expect(at_int(report, ["statuses", "completed"]) == 6, "completed count")?
  expect(at_int(report, ["statuses", "aborted"]) == 1, "aborted status count")?
  expect(at_int(report, ["statuses", "interrupted"]) == 1, "interrupted status count")?
  expect(at_int(report, ["statuses", "failed"]) == 0, "failed status count")?
  expect(at_int(report, ["totals", "requests"]) == 8, "total requests")?
  expect(at_int(report, ["totals", "input_tokens", "known_sum"]) == 867 and at_int(report, ["totals", "input_tokens", "unknown_rows"]) == 0, "total input")?
  expect(at_int(report, ["totals", "output_tokens", "known_sum"]) == 88 and at_int(report, ["totals", "output_tokens", "unknown_rows"]) == 1, "total output")?
  expect(at_int(report, ["totals", "reasoning_tokens", "known_sum"]) == 10 and at_int(report, ["totals", "reasoning_tokens", "unknown_rows"]) == 4, "total reasoning")?
  expect(at_int(report, ["totals", "cache_read_tokens", "known_sum"]) == 960 and at_int(report, ["totals", "cache_read_tokens", "unknown_rows"]) == 2, "total cache read")?
  expect(at_int(report, ["totals", "cache_write_tokens", "known_sum"]) == 220 and at_int(report, ["totals", "cache_write_tokens", "unknown_rows"]) == 2, "total cache write")?

  let primary = ["by_purpose", "primary"]
  expect(at_int(report, primary + ["requests"]) == 4, "primary requests")?
  expect(at_int(report, primary + ["input_tokens", "known_sum"]) == 197, "primary input")?
  expect(at_int(report, primary + ["cache_read_tokens", "known_sum"]) == 560 and at_int(report, primary + ["cache_read_tokens", "unknown_rows"]) == 1, "primary cache read")?
  expect(at_int(report, primary + ["cache_write_tokens", "known_sum"]) == 80 and at_int(report, primary + ["cache_write_tokens", "unknown_rows"]) == 1, "primary cache write")?
  expect(at_int(report, primary + ["output_tokens", "known_sum"]) == 50 and at_int(report, primary + ["reasoning_tokens", "known_sum"]) == 10, "primary output and reasoning")?
  expect(at_int(report, primary + ["reasoning_tokens", "unknown_rows"]) == 1, "primary reasoning unknown")?
  let auxiliary = ["by_purpose", "auxiliary"]
  expect(at_int(report, auxiliary + ["requests"]) == 1 and at_int(report, auxiliary + ["input_tokens", "known_sum"]) == 60, "auxiliary input")?
  expect(at(report, auxiliary + ["reasoning_tokens", "known_sum"]) == null and at_int(report, auxiliary + ["reasoning_tokens", "unknown_rows"]) == 1, "auxiliary reasoning unknown is not zero")?
  expect(at_int(report, auxiliary + ["cache_read_tokens", "known_sum"]) == 0 and at_int(report, auxiliary + ["cache_read_tokens", "unknown_rows"]) == 0, "auxiliary known zero cache read")?
  expect(at_int(report, auxiliary + ["cache_write_tokens", "known_sum"]) == 40, "auxiliary cache write")?
  let compaction = ["by_purpose", "compaction"]
  expect(at_int(report, compaction + ["requests"]) == 1 and at_int(report, compaction + ["input_tokens", "known_sum"]) == 500, "compaction input")?
  expect(at_int(report, compaction + ["cache_write_tokens", "known_sum"]) == 100, "compaction cache write")?
  expect(at_int(report, compaction + ["reasoning_tokens", "known_sum"]) == 0 and at_int(report, compaction + ["reasoning_tokens", "unknown_rows"]) == 0, "compaction known zero reasoning")?
  let aborted = ["by_purpose", "aborted"]
  expect(at_int(report, aborted + ["requests"]) == 1 and at_int(report, aborted + ["input_tokens", "known_sum"]) == 50, "aborted input included")?
  expect(at_int(report, aborted + ["cache_read_tokens", "known_sum"]) == 400, "aborted cache read included")?
  expect(at(report, aborted + ["reasoning_tokens", "known_sum"]) == null and at_int(report, aborted + ["reasoning_tokens", "unknown_rows"]) == 1, "aborted reasoning unknown")?
  let interrupted = ["by_purpose", "interrupted"]
  expect(at_int(report, interrupted + ["requests"]) == 1 and at_int(report, interrupted + ["input_tokens", "known_sum"]) == 60, "interrupted input included")?
  expect(at(report, interrupted + ["output_tokens", "known_sum"]) == null and at_int(report, interrupted + ["output_tokens", "unknown_rows"]) == 1, "interrupted output unknown")?
  expect(at(report, interrupted + ["cache_read_tokens", "known_sum"]) == null and at_int(report, interrupted + ["cache_read_tokens", "unknown_rows"]) == 1, "interrupted cache read unknown")?
  expect(at(report, interrupted + ["cache_write_tokens", "known_sum"]) == null and at_int(report, interrupted + ["cache_write_tokens", "unknown_rows"]) == 1, "interrupted cache write unknown")?

  let reuse = ["cache_reuse"]
  expect(at_int(report, reuse + ["cache_read_tokens"]) == 960 and at_int(report, reuse + ["input_tokens"]) == 795, "cache reuse sums")?
  expect(at_int(report, reuse + ["requests"]) == 6 and at_int(report, reuse + ["excluded_unknown_requests"]) == 2, "cache reuse counts")?
  expect(near(at_number(report, reuse + ["ratio"]), 960.0 / 1755.0), "cache reuse ratio is token-weighted")?

  let eligible = ["eligible_prefix_reuse"]
  expect(at_texts(report, eligible + ["eligible_purposes"])? == ["primary", "aborted", "interrupted"], "eligible purposes")?
  expect(at_int(report, eligible + ["cache_read_tokens"]) == 560 and at_int(report, eligible + ["input_tokens"]) == 90, "eligible reuse sums")?
  expect(at_int(report, eligible + ["warm_requests"]) == 3 and at_int(report, eligible + ["warm_known_requests"]) == 2, "eligible warm counts")?
  expect(at_int(report, eligible + ["warm_unknown_requests"]) == 1 and at_int(report, eligible + ["cold_requests"]) == 2, "eligible cold and unknown")?
  expect(at_int(report, eligible + ["epoch_boundaries"]) == 1 and at_int(report, eligible + ["unrecorded_epoch_requests"]) == 1, "epoch boundaries and unrecorded")?
  expect(near(at_number(report, eligible + ["ratio"]), 560.0 / 650.0), "eligible reuse ratio")?
  let epoch_rows = elements(at(report, eligible + ["epochs"]))
  expect(epoch_rows.len() == 2, "two epochs")?
  expect(at_text(epoch_rows[0], ["epoch"]) == "epoch-a" and at_text(epoch_rows[1], ["epoch"]) == "epoch-b", "epoch order")?
  expect(at_int(epoch_rows[0], ["eligible_requests"]) == 2 and at_int(epoch_rows[0], ["cold_requests"]) == 1 and at_int(epoch_rows[0], ["warm_requests"]) == 1, "epoch-a counts")?
  expect(at_int(epoch_rows[0], ["cache_read_tokens"]) == 160 and at_int(epoch_rows[0], ["input_tokens"]) == 40, "epoch-a sums")?
  expect(near(at_number(epoch_rows[0], ["ratio"]), 0.8), "epoch-a ratio")?
  expect(at_int(epoch_rows[1], ["eligible_requests"]) == 3 and at_int(epoch_rows[1], ["cold_requests"]) == 1 and at_int(epoch_rows[1], ["warm_known_requests"]) == 1 and at_int(epoch_rows[1], ["warm_unknown_requests"]) == 1, "epoch-b counts")?
  expect(at_int(epoch_rows[1], ["cache_read_tokens"]) == 400 and at_int(epoch_rows[1], ["input_tokens"]) == 50, "epoch-b sums")?
  expect(near(at_number(epoch_rows[1], ["ratio"]), 400.0 / 450.0), "epoch-b ratio")?

  let text = tool([usage_fixture])?
  expect(text.code == 0, f"text exit {text.code}: {text.err}")?
  for needle in [
    "session 0123456789abcdef0123456789abcdef (xfx) cwd /work/tree",
    "r-primary-1",
    "r-interrupt-1",
    "statuses completed=6 aborted=1 interrupted=1 failed=0",
    "duplicates 1 identical row(s) collapsed (request_id r-primary-2); 1 without request_id",
    "cache reuse 960 / 1755 = 54.7% over 6 requests (2 excluded: unknown tokens)",
    "eligible prefix reuse 560 / 650 = 86.2% over 2 of 3 warm requests (1 unknown; 2 cold; 2 epochs, 1 boundary; 1 without cache_epoch)",
    "epoch-a 160 / 200 = 80.0% (1 cold, 1 warm)",
    "epoch-b 400 / 450 = 88.9% (1 cold, 2 warm, 1 unknown)",
    "prefix audit reuse=0 cold=1 boundary=0 unknown=5 miss_reasons cold_start=1 prefix_changed=0 prefix_unknown=5 resume_unlinked=0",
    "prefix resume not resumed",
    "xd recovery tasks=0 restarts=0 attempts=0 unresolved=0 effects pending=0 applied=0 rejected=0 not_applied=0 doubt=0 unknown=0 resolved=0 other=0",
    "unknown (1)",
    "? means unknown (null); it is never zero",
  ] {
    expect(needle in text.out, f"text output lacks {needle}: {text.out}")?
  }
  Ok(())
}

proc golden_document() -> Result[Unit, Error] {
  let json_run = tool(["--json", golden_fixture])?
  let report = decoded(json_run)?
  expect(at_text(report, ["session", "id"]) == "fedcba9876543210fedcba9876543210", "golden session id")?
  expect(at_text(report, ["session", "cwd"]) == "/work/tree", "golden cwd")?
  expect(at_text(report, ["session", "parent_id"]) == "parent-session", "golden parent")?
  expect(at_text(report, ["session", "relation"]) == "subagent", "golden relation")?
  expect(at_text(report, ["session", "resumed_from"]) == "prior-session", "golden resumed_from")?
  expect(elements(at(report, ["requests"])).len() == 2, "golden request count")?
  expect(at_int(report, ["totals", "input_tokens", "known_sum"]) == 28, "golden total input")?
  expect(at_int(report, ["totals", "output_tokens", "known_sum"]) == 7, "golden total output")?
  expect(at_int(report, ["totals", "reasoning_tokens", "known_sum"]) == 2 and at_int(report, ["totals", "reasoning_tokens", "unknown_rows"]) == 1, "golden reasoning")?
  expect(at_int(report, ["totals", "cache_read_tokens", "known_sum"]) == 0 and at_int(report, ["totals", "cache_read_tokens", "unknown_rows"]) == 1, "golden cache read")?
  expect(at_int(report, ["totals", "cache_write_tokens", "known_sum"]) == 10 and at_int(report, ["totals", "cache_write_tokens", "unknown_rows"]) == 1, "golden cache write")?
  expect(at(elements(at(report, ["requests"]))[0], ["prefix_hash"]) == null, "golden prefix_hash unknown")?
  expect(at_int(report, ["prefix_audit", "cold_requests"]) == 0 and at_int(report, ["prefix_audit", "unknown_requests"]) == 1, "golden prefix audit unlinked resume")?
  expect(at_text(report, ["prefix_audit", "resume", "outcome"]) == "resume_unlinked" and at_int(report, ["prefix_audit", "miss_reasons", "resume_unlinked"]) == 1, "golden prefix resume unlinked")?
  expect(at_text(elements(at(report, ["prefix_audit", "transitions"]))[0], ["proof"]) == "unknown", "golden prefix proof unknown when hash absent")?
  expect(at_int(report, ["cache_reuse", "requests"]) == 1 and at_int(report, ["cache_reuse", "excluded_unknown_requests"]) == 1, "golden reuse counts")?
  expect(near(at_number(report, ["cache_reuse", "ratio"]), 0.0), "golden reuse ratio")?
  let eligible = ["eligible_prefix_reuse"]
  expect(at_int(report, eligible + ["cold_requests"]) == 1 and at_int(report, eligible + ["warm_requests"]) == 0, "golden cold start")?
  expect(at(report, eligible + ["ratio"]) == null and at(report, eligible + ["cache_read_tokens"]) == null, "golden eligible ratio unknown")?
  let epoch_rows = elements(at(report, eligible + ["epochs"]))
  expect(epoch_rows.len() == 1 and at_text(epoch_rows[0], ["epoch"]) == "g-1", "golden epoch")?
  expect(at(epoch_rows[0], ["ratio"]) == null and at(epoch_rows[0], ["cache_read_tokens"]) == null, "golden epoch ratio unknown")?
  let probes = ["PROMPT-MARKER-DO-NOT-PRINT", "TOKEN-LEAK-MARKER-9f3", "SECRET-ARG-MARKER", "ARG-MARKER-HIDDEN", "RESULT-MARKER-HIDDEN"]
  for marker in probes { expect(!(marker in json_run.out), f"telemetry leaked {marker}")? }
  let text = tool([golden_fixture])?
  expect(text.code == 0, f"golden text exit {text.code}: {text.err}")?
  expect("lineage parent=parent-session relation=subagent resumed_from=prior-session" in text.out, "golden text lineage")?
  for marker in probes { expect(!(marker in text.out), f"text output leaked {marker}")? }
  Ok(())
}

proc refusals_and_errors() -> Result[Unit, Error] {
  let conflict = tool(["--json", conflict_fixture])?
  expect(conflict.code == 2 and conflict.out == "", f"conflict exit {conflict.code} out {conflict.out}")?
  expect("conflicting duplicate request_id dup-1" in conflict.err, "conflict diagnostic: " + conflict.err)?

  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let directory = scratch.host_path()?
  let base = fp"{directory}/doc.json"
  let cases = [
    {name: "malformed", text: "{", needle: "invalid JSON"},
    {name: "schema", text: EMPTY_DOC.replace("session.observe/v1", with: "other/v1"), needle: "unsupported schema"},
    {name: "version", text: EMPTY_DOC.replace("\"version\":1", with: "\"version\":2"), needle: "unsupported session.observe major version"},
    {name: "missing-usage", text: r"""{"schema":"session.observe/v1","version":1,"session":{"id":"s","provenance":"xfx"}}""", needle: "invalid session.observe/v1 document"},
    {name: "purpose", text: row_doc(VALID_ROW.replace("primary", with: "side")), needle: "unsupported purpose"},
    {name: "status", text: row_doc(VALID_ROW.replace("completed", with: "finished")), needle: "unsupported status"},
    {name: "negative", text: row_doc(VALID_ROW.replace("\"input_tokens\":10", with: "\"input_tokens\":-1")), needle: "negative"},
    {name: "empty-id", text: row_doc(VALID_ROW.replace("\"request_id\":\"x\"", with: "\"request_id\":\"\"")), needle: "request_id is empty"},
    {name: "missing-unknown", text: row_doc(VALID_ROW.replace(",\"unknown\":[]", with: "")), needle: "unknown"},
    {name: "prompt-mismatch", text: row_doc(VALID_ROW.replace("\"input_tokens\":10", with: "\"input_tokens\":10,\"prompt_tokens\":7")), needle: "prompt_tokens 7 != input_tokens 10 + cache_read_tokens 0"},
    {name: "negative-prompt", text: row_doc(VALID_ROW.replace("\"input_tokens\":10", with: "\"input_tokens\":10,\"prompt_tokens\":-2")), needle: "prompt_tokens is negative"},
    {name: "short-prefix-hash", text: row_doc(VALID_ROW.replace("\"status\":\"completed\"", with: "\"prefix_hash\":\"abc\",\"status\":\"completed\"")), needle: "prefix_hash is not 64 lowercase hex digits"},
    {name: "uppercase-prefix-hash", text: row_doc(VALID_ROW.replace("\"status\":\"completed\"", with: "\"prefix_hash\":\"0123456789ABCDEF0123456789ABCDEF0123456789ABCDEF0123456789ABCDEF\",\"status\":\"completed\"")), needle: "prefix_hash is not 64 lowercase hex digits"},
    {name: "non-string-prefix-hash", text: row_doc(VALID_ROW.replace("\"status\":\"completed\"", with: "\"prefix_hash\":5,\"status\":\"completed\"")), needle: "not a valid v1 usage record"},
  ]
  for case in cases {
    base.write(case.text)?
    let ran = tool(["--json", base.display()])?
    expect(ran.code == 2 and ran.out == "", f"{case.name}: exit {ran.code} out {ran.out}")?
    expect(case.needle in ran.err, f"{case.name}: missing {case.needle} in {ran.err}")?
  }
  let help = tool(["--help"])?
  expect(help.code == 0 and "usage: xfx-telemetry" in help.out, "help output")?
  let missing = tool([])?
  expect(missing.code == 2 and "missing FILE" in missing.err, "missing FILE usage")?
  let unknown = tool(["--nope", usage_fixture])?
  expect(unknown.code == 2 and "unrecognized option" in unknown.err, "unknown option")?
  let extra = tool([usage_fixture, usage_fixture])?
  expect(extra.code == 2 and "expected one FILE" in extra.err, "extra argument")?
  let absent = tool([fp"{directory}/absent.json".display()])?
  expect(absent.code == 2 and "cannot read" in absent.err, "missing file")?
  let duplicate_lineage = tool(["--json", "--lineage", usage_fixture, usage_fixture])?
  expect(duplicate_lineage.code == 2 and "duplicate session id" in duplicate_lineage.err, "duplicate lineage session")?
  let missing_lineage = tool(["--lineage"])?
  expect(missing_lineage.code == 2 and "missing FILE" in missing_lineage.err, "lineage missing FILE")?
  Ok(())
}

proc empty_usage_report() -> Result[Unit, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let directory = scratch.host_path()?
  let file = fp"{directory}/empty.json"
  file.write(EMPTY_DOC)?
  let json_run = tool(["--json", file.display()])?
  let report = decoded(json_run)?
  expect(elements(at(report, ["requests"])).is_empty(), "no requests")?
  expect(at(report, ["totals", "input_tokens", "known_sum"]) == null and at_int(report, ["totals", "input_tokens", "unknown_rows"]) == 0, "empty input unknown stays null")?
  expect(at(report, ["totals", "cache_read_tokens", "known_sum"]) == null, "empty cache read stays null")?
  expect(at_int(report, ["cache_reuse", "requests"]) == 0 and at(report, ["cache_reuse", "ratio"]) == null and at(report, ["cache_reuse", "cache_read_tokens"]) == null, "empty cache reuse unknown")?
  expect(at_int(report, ["eligible_prefix_reuse", "cold_requests"]) == 0 and at(report, ["eligible_prefix_reuse", "ratio"]) == null, "empty eligible reuse unknown")?
  let text = tool([file.display()])?
  expect(text.code == 0, f"empty text exit {text.code}: {text.err}")?
  expect("cache reuse unknown" in text.out and "eligible prefix reuse unknown" in text.out, "empty text unknown lines")?
  Ok(())
}

proc stdin_input() -> Result[Unit, Error] {
  let ran = run.capture --text sh $launcher --json - < $usage_fixture
  expect(ran.status.exit_code()? == 0, f"stdin exit: {ran.stderr}")?
  let piped = decoded(Run(code: ran.status.exit_code()?, out: ran.stdout, err: ran.stderr))?
  let direct = decoded(tool(["--json", usage_fixture])?)?
  expect(json.encode(piped)? == json.encode(direct)?, "stdin matches file input")?
  Ok(())
}

proc prefix_warm() -> Result[Unit, Error] {
  let json_run = tool(["--json", warm_fixture])?
  let report = decoded(json_run)?
  expect(at_int(report, ["duplicates", "rows_collapsed"]) == 1, "warm duplicate row collapsed")?
  expect(at_texts(report, ["duplicates", "request_ids"])? == ["r-warm-1"], "warm duplicate id")?
  let requests = elements(at(report, ["requests"]))
  expect(requests.len() == 4, f"warm request count {requests.len()}")?
  expect(at_int(report, ["totals", "requests"]) == 4 and at_int(report, ["totals", "input_tokens", "known_sum"]) == 170, "warm totals exclude duplicate row")?
  expect(at_int(report, ["totals", "cache_read_tokens", "known_sum"]) == 280, "warm cache read total")?
  expect(at_text(requests[0], ["prefix_hash"]) == HASH_A and at_text(requests[3], ["prefix_hash"]) == HASH_A, "warm prefix_hash passthrough")?
  expect(at_text(requests[2], ["prefix_hash"]) == HASH_OTHER, "auxiliary row keeps its own prefix_hash")?
  let eligible = ["eligible_prefix_reuse"]
  expect(at_int(report, eligible + ["cold_requests"]) == 1 and at_int(report, eligible + ["warm_known_requests"]) == 2, "warm eligible counts")?
  expect(near(at_number(report, eligible + ["ratio"]), 280.0 / 340.0), "warm eligible ratio")?
  let audit = ["prefix_audit"]
  expect(at_int(report, audit + ["requests"]) == 3 and at_int(report, audit + ["reuse_requests"]) == 2, "warm prefix reuse count")?
  expect(at_int(report, audit + ["cold_requests"]) == 1 and at_int(report, audit + ["boundary_requests"]) == 0 and at_int(report, audit + ["unknown_requests"]) == 0, "warm prefix audit counts")?
  expect(at_int(report, audit + ["miss_reasons", "cold_start"]) == 1 and at_int(report, audit + ["miss_reasons", "prefix_changed"]) == 0, "warm miss reasons")?
  expect(at_text(report, audit + ["resume", "outcome"]) == "not_resumed" and at_int(report, audit + ["xd_recovery", "tasks"]) == 0, "warm resume and xd")?
  let steps = elements(at(report, audit + ["transitions"]))
  let outcomes = [at_text(item, ["outcome"]) ?? "" for item in steps]
  expect(outcomes == ["cold", "reuse", "reuse"], f"warm outcomes {outcomes.join(separator: ",")}")?
  let proofs = [at_text(item, ["proof"]) ?? "" for item in steps]
  expect(proofs == ["not_applicable", "proven_unchanged", "proven_unchanged"], "warm proofs")?
  expect(at_text(steps[0], ["miss_reason"]) == "cold_start" and at(steps[1], ["miss_reason"]) == null, "warm transition miss reasons")?
  expect(at_text(steps[1], ["previous_prefix_hash"]) == HASH_A and at_text(steps[2], ["request_id"]) == "r-warm-retry", "warm consecutive comparison over retry")?
  let text = tool([warm_fixture])?
  expect(text.code == 0, f"warm text exit {text.code}: {text.err}")?
  for needle in [
    "prefix audit reuse=2 cold=1 boundary=0 unknown=0 miss_reasons cold_start=1 prefix_changed=0 prefix_unknown=0 resume_unlinked=0",
    "prefix resume not resumed",
    "xd recovery tasks=0 restarts=0 attempts=0 unresolved=0",
  ] {
    expect(needle in text.out, f"warm text lacks {needle}: {text.out}")?
  }
  Ok(())
}

proc prefix_compaction() -> Result[Unit, Error] {
  let json_run = tool(["--json", compaction_fixture])?
  let report = decoded(json_run)?
  let eligible = ["eligible_prefix_reuse"]
  expect(at_int(report, eligible + ["cold_requests"]) == 2 and at_int(report, eligible + ["warm_known_requests"]) == 2, "compaction eligible warm/cold")?
  expect(at_int(report, eligible + ["epoch_boundaries"]) == 1, "compaction epoch boundary")?
  expect(at_int(report, eligible + ["cache_read_tokens"]) == 580 and at_int(report, eligible + ["input_tokens"]) == 70, "compaction warm sums")?
  expect(near(at_number(report, eligible + ["ratio"]), 580.0 / 650.0), "compaction eligible ratio")?
  let epochs = elements(at(report, eligible + ["epochs"]))
  expect(epochs.len() == 2 and at_text(epochs[0], ["epoch"]) == "e1-0123456789ab" and at_text(epochs[1], ["epoch"]) == "e1-fedcba987654", "compaction epoch list")?
  let audit = ["prefix_audit"]
  expect(at_int(report, audit + ["requests"]) == 4 and at_int(report, audit + ["cold_requests"]) == 1, "compaction audit requests/cold")?
  expect(at_int(report, audit + ["reuse_requests"]) == 2 and at_int(report, audit + ["boundary_requests"]) == 1 and at_int(report, audit + ["unknown_requests"]) == 0, "compaction audit counts")?
  expect(at_int(report, audit + ["miss_reasons", "prefix_changed"]) == 1 and at_int(report, audit + ["miss_reasons", "cold_start"]) == 1, "compaction miss reasons")?
  let steps = elements(at(report, audit + ["transitions"]))
  let outcomes = [at_text(item, ["outcome"]) ?? "" for item in steps]
  expect(outcomes == ["cold", "reuse", "miss", "reuse"], f"compaction outcomes {outcomes.join(separator: ",")}")?
  let reasons = [at_text(item, ["miss_reason"]) ?? "none" for item in steps]
  expect(reasons == ["cold_start", "none", "prefix_changed", "none"], "compaction transition miss reasons")?
  expect(at_text(steps[2], ["cache_epoch"]) == "e1-fedcba987654" and at_text(steps[2], ["prefix_hash"]) == HASH_B, "compaction boundary row epoch and hash")?
  expect(at_text(steps[2], ["previous_prefix_hash"]) == HASH_A and at_text(steps[2], ["proof"]) == "prefix_changed", "compaction boundary proof")?
  expect(at_text(steps[3], ["proof"]) == "proven_unchanged", "compaction warm proof after boundary")?
  let text = tool([compaction_fixture])?
  expect(text.code == 0, f"compaction text exit {text.code}: {text.err}")?
  expect("prefix audit reuse=2 cold=1 boundary=1 unknown=0 miss_reasons cold_start=1 prefix_changed=1 prefix_unknown=0 resume_unlinked=0" in text.out, f"compaction text audit: {text.out}")?
  Ok(())
}

proc prefix_restart() -> Result[Unit, Error] {
  let json_run = tool(["--json", restart_fixture])?
  let report = decoded(json_run)?
  let audit = ["prefix_audit"]
  expect(at_int(report, audit + ["requests"]) == 2 and at_int(report, audit + ["reuse_requests"]) == 1, "restart reuse count")?
  expect(at_int(report, audit + ["cold_requests"]) == 1 and at_int(report, audit + ["boundary_requests"]) == 0, "restart cold/boundary")?
  let steps = elements(at(report, audit + ["transitions"]))
  let proofs = [at_text(item, ["proof"]) ?? "" for item in steps]
  expect(proofs == ["not_applicable", "proven_unchanged"], f"restart proofs {proofs.join(separator: ",")}")?
  expect(at_text(report, audit + ["resume", "outcome"]) == "not_resumed", "restart keeps same session")?
  expect(at_int(report, audit + ["miss_reasons", "resume_unlinked"]) == 0 and at_int(report, audit + ["miss_reasons", "prefix_changed"]) == 0, "restart miss reasons")?
  Ok(())
}

proc prefix_resume() -> Result[Unit, Error] {
  let single = decoded(tool(["--json", resume_same_fixture])?)?
  expect(at_text(single, ["prefix_audit", "resume", "outcome"]) == "resume_unlinked", "single resumed doc unlinked")?
  expect(at_text(single, ["prefix_audit", "resume", "miss_reason"]) == "resume_unlinked" and at(single, ["prefix_audit", "resume", "linked"]) == false, "single resumed doc miss reason")?
  expect(at_int(single, ["prefix_audit", "unknown_requests"]) == 1 and at_int(single, ["prefix_audit", "reuse_requests"]) == 1, "single resumed doc audit counts")?
  let single_steps = elements(at(single, ["prefix_audit", "transitions"]))
  expect(at_text(single_steps[0], ["outcome"]) == "unknown" and at_text(single_steps[0], ["miss_reason"]) == "resume_unlinked", "single resumed first transition unlinked")?
  expect(at_text(single_steps[1], ["proof"]) == "proven_unchanged", "single resumed second transition proven")?
  let single_text = tool([resume_same_fixture])?
  expect("prefix resume from dddddddddddddddddddddddddddddd01 unlinked (miss reason resume_unlinked)" in single_text.out, f"single resume text: {single_text.out}")?

  let same_run = tool(["--json", "--lineage", resume_a_fixture, resume_same_fixture])?
  let same = decoded(same_run)?
  expect(at_text(same, ["schema"]) == "xfx.telemetry/lineage/v1", "lineage schema")?
  let same_sessions = elements(at(same, ["sessions"]))
  expect(same_sessions.len() == 2, "lineage session count")?
  expect(at_text(same_sessions[0], ["session", "id"]) == "dddddddddddddddddddddddddddddd01" and at_text(same_sessions[1], ["session", "id"]) == "dddddddddddddddddddddddddddddd02", "lineage session order")?
  let same_links = elements(at(same, ["prefix_lineage", "links"]))
  expect(same_links.len() == 1, "lineage link count")?
  expect(at_text(same_links[0], ["session_id"]) == "dddddddddddddddddddddddddddddd02" and at_text(same_links[0], ["prior_session_id"]) == "dddddddddddddddddddddddddddddd01", "lineage link identities")?
  expect(at_text(same_links[0], ["outcome"]) == "prefix_unchanged" and at(same_links[0], ["miss_reason"]) == null, "lineage same outcome")?
  expect(at_text(same_links[0], ["prior_prefix_hash"]) == HASH_A and at_text(same_links[0], ["first_prefix_hash"]) == HASH_A, "lineage same hashes")?
  let same_chains = elements(at(same, ["prefix_lineage", "chains"]))
  expect(same_chains.len() == 1 and at_texts(same_chains[0], ["sessions"])? == ["dddddddddddddddddddddddddddddd01", "dddddddddddddddddddddddddddddd02"], "lineage chain order")?
  let resumed = same_sessions[1]
  expect(at(same_sessions[0], ["prefix_audit", "resume", "outcome"]) == "not_resumed", "lineage root resume state")?
  expect(at_text(resumed, ["prefix_audit", "resume", "outcome"]) == "prefix_unchanged" and at(resumed, ["prefix_audit", "resume", "linked"]) == true, "lineage resumed unchanged")?
  expect(at_text(resumed, ["prefix_audit", "resume", "linked_session"]) == "dddddddddddddddddddddddddddddd01", "lineage linked session")?
  let resumed_steps = elements(at(resumed, ["prefix_audit", "transitions"]))
  let resumed_outcomes = [at_text(item, ["outcome"]) ?? "" for item in resumed_steps]
  expect(resumed_outcomes == ["reuse", "reuse"], f"lineage resumed outcomes {resumed_outcomes.join(separator: ",")}")?
  expect(at_int(resumed, ["prefix_audit", "cold_requests"]) == 0 and at_int(resumed, ["prefix_audit", "reuse_requests"]) == 2, "lineage resumed counts")?

  let reversed = decoded(tool(["--json", "--lineage", resume_same_fixture, resume_a_fixture])?)?
  expect(at_texts(elements(at(reversed, ["prefix_lineage", "chains"]))[0], ["sessions"])? == ["dddddddddddddddddddddddddddddd01", "dddddddddddddddddddddddddddddd02"], "lineage orders by resumed_from")?
  expect(at_text(elements(at(reversed, ["prefix_lineage", "links"]))[0], ["outcome"]) == "prefix_unchanged", "reversed input link outcome")?

  let changed = decoded(tool(["--json", "--lineage", resume_a_fixture, resume_changed_fixture])?)?
  let changed_links = elements(at(changed, ["prefix_lineage", "links"]))
  expect(changed_links.len() == 1 and at_text(changed_links[0], ["outcome"]) == "prefix_changed" and at_text(changed_links[0], ["miss_reason"]) == "prefix_changed", "lineage changed outcome")?
  expect(at_text(changed_links[0], ["prior_prefix_hash"]) == HASH_A and at_text(changed_links[0], ["first_prefix_hash"]) == HASH_B, "lineage changed hashes")?
  let changed_session = elements(at(changed, ["sessions"]))[1]
  expect(at_text(changed_session, ["prefix_audit", "resume", "outcome"]) == "prefix_changed" and at_text(changed_session, ["prefix_audit", "resume", "miss_reason"]) == "prefix_changed", "lineage changed resume report")?
  let changed_steps = elements(at(changed_session, ["prefix_audit", "transitions"]))
  expect(at_text(changed_steps[0], ["outcome"]) == "miss" and at_text(changed_steps[0], ["miss_reason"]) == "prefix_changed" and at_text(changed_steps[0], ["proof"]) == "prefix_changed", "lineage changed transition")?
  expect(at_text(changed_steps[0], ["previous_prefix_hash"]) == HASH_A and at_int(changed_session, ["prefix_audit", "boundary_requests"]) == 1, "lineage changed boundary")?
  expect(at_int(changed_session, ["prefix_audit", "reuse_requests"]) == 0 and at_int(changed_session, ["prefix_audit", "cold_requests"]) == 0, "lineage changed no reuse/cold")?
  expect(at_int(changed_session, ["prefix_audit", "miss_reasons", "prefix_changed"]) == 1, "lineage changed miss reason count")?

  let lineage_text = tool(["--lineage", resume_a_fixture, resume_changed_fixture])?
  expect(lineage_text.code == 0, f"lineage text exit {lineage_text.code}: {lineage_text.err}")?
  for needle in [
    "prefix lineage sessions=2 links=1",
    "prefix link session=dddddddddddddddddddddddddddddd03 from=dddddddddddddddddddddddddddddd01 prior=dddddddddddddddddddddddddddddd01 outcome=prefix_changed miss_reason=prefix_changed",
    "prefix chain dddddddddddddddddddddddddddddd01 -> dddddddddddddddddddddddddddddd03",
  ] {
    expect(needle in lineage_text.out, f"lineage text lacks {needle}: {lineage_text.out}")?
  }

  let unlinked = decoded(tool(["--json", "--lineage", resume_same_fixture])?)?
  let unlinked_links = elements(at(unlinked, ["prefix_lineage", "links"]))
  expect(unlinked_links.len() == 1 and at_text(unlinked_links[0], ["outcome"]) == "resume_unlinked" and at_text(unlinked_links[0], ["miss_reason"]) == "resume_unlinked", "lineage unlinked prior")?

  let xd_linked = decoded(tool(["--json", "--lineage", resume_a_fixture, xd_linked_fixture])?)?
  let xd_links = elements(at(xd_linked, ["prefix_lineage", "links"]))
  expect(xd_links.len() == 1 and at_text(xd_links[0], ["outcome"]) == "prefix_unchanged", "xd resume link unchanged")?
  let xd_session = elements(at(xd_linked, ["sessions"]))[1]
  let xd_steps = elements(at(xd_session, ["prefix_audit", "transitions"]))
  expect(at_text(xd_steps[0], ["outcome"]) == "reuse" and at_text(xd_steps[0], ["proof"]) == "proven_unchanged", "xd resumed prefix proven unchanged")?
  expect(at_text(xd_steps[0], ["previous_prefix_hash"]) == HASH_A, "xd resumed previous hash")?
  let xd_recovery = ["prefix_audit", "xd_recovery"]
  expect(at_int(xd_session, xd_recovery + ["tasks"]) == 1 and at_int(xd_session, xd_recovery + ["restarts"]) == 1 and at_int(xd_session, xd_recovery + ["recovery_attempts"]) == 2, "xd resumed recovery counts")?
  expect(at_int(xd_session, xd_recovery + ["unresolved_effects"]) == 2 and at_int(xd_session, xd_recovery + ["effect_states", "applied"]) == 1, "xd resumed effect counts")?
  Ok(())
}

proc prefix_unknown_fixture() -> Result[Unit, Error] {
  let json_run = tool(["--json", unknown_fixture])?
  let report = decoded(json_run)?
  let requests = elements(at(report, ["requests"]))
  expect(requests.len() == 5 and at(requests[0], ["prefix_hash"]) == null and at(requests[4], ["prefix_hash"]) == null, "unknown prefix hashes stay null")?
  let audit = ["prefix_audit"]
  expect(at_int(report, audit + ["requests"]) == 5 and at_int(report, audit + ["cold_requests"]) == 1, "unknown audit requests/cold")?
  expect(at_int(report, audit + ["reuse_requests"]) == 1 and at_int(report, audit + ["unknown_requests"]) == 3 and at_int(report, audit + ["boundary_requests"]) == 0, "unknown audit counts")?
  expect(at_int(report, audit + ["unrecorded_epoch_requests"]) == 1, "unknown unrecorded epoch")?
  expect(at_int(report, audit + ["miss_reasons", "cold_start"]) == 1 and at_int(report, audit + ["miss_reasons", "prefix_unknown"]) == 3, "unknown miss reasons")?
  let steps = elements(at(report, audit + ["transitions"]))
  let outcomes = [at_text(item, ["outcome"]) ?? "" for item in steps]
  expect(outcomes == ["cold", "unknown", "unknown", "reuse", "unknown"], f"unknown outcomes {outcomes.join(separator: ",")}")?
  let reasons = [at_text(item, ["miss_reason"]) ?? "none" for item in steps]
  expect(reasons == ["cold_start", "prefix_unknown", "prefix_unknown", "none", "prefix_unknown"], "unknown transition reasons")?
  expect(at_text(steps[0], ["proof"]) == "unknown" and at_text(steps[3], ["proof"]) == "proven_unchanged" and at_text(steps[4], ["proof"]) == "unknown", "unknown proofs")?
  let eligible = ["eligible_prefix_reuse"]
  expect(at_int(report, eligible + ["cold_requests"]) == 1 and at_int(report, eligible + ["warm_known_requests"]) == 3 and at_int(report, eligible + ["unrecorded_epoch_requests"]) == 1, "unknown keeps epoch-only eligible reuse")?
  expect(near(at_number(report, eligible + ["ratio"]), 570.0 / 670.0), "unknown eligible ratio")?
  let text = tool([unknown_fixture])?
  expect(text.code == 0, f"unknown text exit {text.code}: {text.err}")?
  expect("prefix audit reuse=1 cold=1 boundary=0 unknown=3 miss_reasons cold_start=1 prefix_changed=0 prefix_unknown=3 resume_unlinked=0" in text.out, f"unknown text audit: {text.out}")?
  Ok(())
}

proc xd_resume_fixture() -> Result[Unit, Error] {
  let json_run = tool(["--json", xd_fixture])?
  let report = decoded(json_run)?
  let audit = ["prefix_audit"]
  expect(at_int(report, audit + ["reuse_requests"]) == 1 and at_int(report, audit + ["cold_requests"]) == 1, "xd prefix reuse across recovery")?
  let steps = elements(at(report, audit + ["transitions"]))
  expect(at_text(steps[1], ["proof"]) == "proven_unchanged", "xd prefix proven unchanged")?
  let xd = audit + ["xd_recovery"]
  expect(at_int(report, xd + ["tasks"]) == 2 and at_int(report, xd + ["restarts"]) == 1 and at_int(report, xd + ["recovery_attempts"]) == 3, "xd recovery counts")?
  expect(at_int(report, xd + ["unresolved_effects"]) == 2, "xd unresolved effects")?
  for name in ["pending", "applied", "rejected", "not_applied", "doubt", "unknown", "resolved"] {
    expect(at_int(report, xd + ["effect_states", name]) == 1, f"xd effect state {name}")?
  }
  expect(at_int(report, xd + ["effect_states", "other"]) == 0, "xd other effect state")?
  let probes = ["task-marker-WAIT-9f3", "EFFECT-KEY-MARKER-A", "XD-NOTE-MARKER-HIDDEN"]
  for marker in probes { expect(!(marker in json_run.out), f"xd telemetry leaked {marker}")? }
  let text = tool([xd_fixture])?
  expect(text.code == 0, f"xd text exit {text.code}: {text.err}")?
  expect("xd recovery tasks=2 restarts=1 attempts=3 unresolved=2 effects pending=1 applied=1 rejected=1 not_applied=1 doubt=1 unknown=1 resolved=1 other=0" in text.out, f"xd text recovery: {text.out}")?
  for marker in probes { expect(!(marker in text.out), f"xd text leaked {marker}")? }
  Ok(())
}

proc timestamp_passthrough() -> Result[Unit, Error] {
  let json_run = tool(["--json", (fixtures / "timestamp.json").display()])?
  let report = decoded(json_run)?
  let requests = elements(at(report, ["requests"]))
  expect(requests.len() == 3, "timestamp request count")?
  expect(at_int(requests[0], ["timestamp"]) == 1798279202000, "millisecond timestamp passthrough")?
  expect(at_text(requests[1], ["timestamp"]) == "2026-01-01T00:00:00Z", "text timestamp passthrough")?
  expect(requests[2] != null and "\"timestamp\":null" in json.encode(requests[2])?, "null timestamp stays explicit")?
  Ok(())
}

for test in ["usage", "golden", "refusals", "empty", "stdin", "prefix-warm", "prefix-compaction", "prefix-restart", "prefix-resume", "prefix-unknown", "xd-resume", "timestamp"] {
  match test {
    "usage" => usage_report()?
    "golden" => golden_document()?
    "refusals" => refusals_and_errors()?
    "empty" => empty_usage_report()?
    "prefix-warm" => prefix_warm()?
    "prefix-compaction" => prefix_compaction()?
    "prefix-restart" => prefix_restart()?
    "prefix-resume" => prefix_resume()?
    "prefix-unknown" => prefix_unknown_fixture()?
    "xd-resume" => xd_resume_fixture()?
    "timestamp" => timestamp_passthrough()?
    else => stdin_input()?
  }
  print f"PASS {test}"
}
