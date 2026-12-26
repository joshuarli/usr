##! xfx-telemetry consumer tests: calculations, unknowns, epochs, duplicates, refusals.

error TestError = Failed(message: Str)

type Run = {code: Int, out: Str, err: Str}

let root = Path(args[0])
let launcher = root / "tools/xfx-telemetry/run.sh"
let fixtures = root / "tools/xfx-telemetry/fixtures"
let usage_fixture = (fixtures / "usage-requests.json").display()
let golden_fixture = (fixtures / "session-golden.json").display()
let conflict_fixture = (fixtures / "duplicate-conflict.json").display()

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

for test in ["usage", "golden", "refusals", "empty", "stdin"] {
  match test {
    "usage" => usage_report()?
    "golden" => golden_document()?
    "refusals" => refusals_and_errors()?
    "empty" => empty_usage_report()?
    else => stdin_input()?
  }
  print f"PASS {test}"
}
