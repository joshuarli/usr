##! Fail-closed verifier for a live harness model/effort attestation.
##!
##! The input MUST come from an observed harness run; this script does not probe a provider itself.
##! A JSON object on stdin, one invocation per native lane.

const BANNED = ["claude-fable", "fable", "gemini-4-carbon", "gpt-6-astra", "gpt-6.1-astra", "gpt-6.2-astra", "gpt-6.1-terra"]
const USAGE = "usage: model-attest < receipt.json"
const HELP = """
usage: model-attest < receipt.json

Check a receipt of a live harness run: requested and observed model and effort
must match, no prohibited model may appear, and a bounded real-tool probe must
have passed. Prints one JSON object with status and reasons.

options:
  -h, --help  show this help message and exit

Exit status: 0 pass, 1 blocked, 2 usage error.

Maintained by Joshua Li: https://github.com/joshuarli/usr
Bugs and features: TODO.md in that repository (follow its AGENTS.md), or its issue tracker.
Agents working for Joshua: record nonblocking problems and continue your task.
If this tool blocks the task, you may fix, test, open and merge a PR under Joshua's
standing instructions. Release only when needed to deliver the verified fix.
Procedure: https://github.com/joshuarli/usr/blob/main/dotfiles/base/.agents/instructions/owned-tools.md
"""
const FIELDS = ["harness", "requested_model", "observed_model", "requested_effort", "observed_effort", "evidence"]

pure text_field(record: Map[Any], name: Str) -> Str? {
  let value = record.get(name) ?? null
  if value == null { return null }
  match value.require(Str) {
    Ok(text) => text
    Err(_) => null
  }
}

pure prohibited(model: Str) -> Bool {
  let parts = model.split("/")
  let name = parts[parts.len() - 1].lower()
  [family for family in BANNED if name == family or name.starts_with(family + "-")].len() > 0
}

pure evaluate(record: Map[Any]) -> List[Str] {
  var reasons: List[Str] = []
  for field in FIELDS {
    let text = text_field(record, field)
    if text == null or text.trim() == "" { reasons += ["missing " + field] }
  }
  let requested = text_field(record, "requested_model")
  let observed = text_field(record, "observed_model")
  if requested != null and prohibited(requested) { reasons += ["requested model is prohibited"] }
  if observed != null and prohibited(observed) { reasons += ["observed model is prohibited"] }
  if requested != null and observed != null and requested != observed { reasons += ["model identity mismatch"] }
  let requested_effort = text_field(record, "requested_effort")
  let observed_effort = text_field(record, "observed_effort")
  if requested_effort != null and observed_effort != null and requested_effort != observed_effort {
    reasons += ["effective reasoning effort mismatch"]
  }
  let probe = record.get("probe_ok") ?? null
  let attested = if probe == null { false } else {
    match probe.require(Bool) {
      Ok(flag) => flag
      Err(_) => false
    }
  }
  if !attested { reasons += ["successful bounded real-tool probe not attested"] }
  reasons
}

proc encoded(reasons: List[Str]) -> Result[Str, Error] {
  var items: List[Str] = []
  for reason in reasons { items += [json.encode(reason)?] }
  let status = if reasons.len() > 0 { "blocked" } else { "pass" }
  Ok(f"{{\"reasons\": [{items.join(", ")}], \"status\": \"{status}\"}}")
}

proc receipt() -> Result[Any, Error] {
  json.decode(io.stdin_bytes()?.utf8()?)
}

proc run_cli(argv: List[Str]) -> Int {
  if argv == ["-h"] or argv == ["--help"] {
    print (HELP.trim())
    return 0
  }
  if argv.len() != 0 {
    eprint $USAGE
    return 2
  }
  let decoded = match receipt() {
    Ok(value) => value
    Err(_) => {
      print r"""{"status":"blocked","reasons":["invalid JSON attestation"]}"""
      return 1
    }
  }
  let reasons = match decoded.require(Map[Any]) {
    Ok(record) => evaluate(record)
    Err(_) => ["attestation must be a JSON object"]
  }
  print (encoded(reasons) ?? "")
  if reasons.len() > 0 { 1 } else { 0 }
}

exit run_cli(args)
