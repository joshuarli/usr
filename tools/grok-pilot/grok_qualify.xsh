##! The owner's qualification command: free checks first, then bounded live gates, then the lab cohort.
##! A gate is `pass`, `fail`, or `unverified` where Grok reports no evidence either way.
use grok_lab
use grok_run

## How a gate ended; `unverified` is neither a pass nor a failure.
export enum Verdict: Str { Pass = "pass", Fail = "fail", Unverified = "unverified" }
## One qualification result.
export type Gate = {gate: Str, status: Verdict, detail: Str}
type Free = {gates: List[Gate], evidence: Map[Any]}
type Live = {gates: List[Gate], outcomes: List[grok_run.Outcome]}
type Pin = {version: Str, targets: Map[Str]}

## The Grok executable: --bin, or the one sync installs.
export proc binary(given: Map[Str]) -> Result[Str, Error] {
  if let named = grok_run.flag(given, "bin") { return Ok(path.absolute(Path(named))?.display()) }
  Ok(f"{env.get("HOME")?}/.local/bin/grok")
}

pure gate(name: Str, passed: Bool, detail: Str) -> Gate {
  Gate(gate: name, status: if passed { .Pass } else { .Fail }, detail: detail)
}

pure failures(gates: List[Gate]) -> Int {
  [g for g in gates if g.status == .Fail].len()
}

pure word(verdict: Verdict) -> Str {
  match verdict {
    Pass => "pass"
    Fail => "FAIL"
    Unverified => "unverified"
  }
}

pure lists(models: Str, wanted: Str) -> Bool {
  [line for line in models.lines() if wanted in line.fields()].len() > 0
}

type Tokens = {input_tokens: Int, output_tokens: Int}

pure counted(spend: Map[Any]) -> Bool {
  match spend.get("usage") {
    Ok(found) => found.require(Tokens) is Ok(_)
    Err(_) => false
  }
}

pure describe(outcome: grok_run.Outcome) -> Str {
  f"{outcome.stop_reason ?? "no stop reason"}, {json.encode(outcome.classification) ?? ""}, exit {outcome.exit_code ?? -1}, models [{outcome.models.join(", ")}] {outcome.error_message ?? ""}".trim()
}

proc free_gates(pin_file: Path, bin: Str, model: Str?) -> Result[Free, Error] {
  let pin = json.read(pin_file)?.require(Pin)?
  var gates = [gate("binary", hash.sha256(Path(bin))?.hex() in pin.targets.values(), f"{bin} against the {pin.version} pin")]
  if failures(gates) > 0 { return Ok({gates: gates, evidence: {}}) }
  let account = grok_run.ask(bin, "whoami")?
  let models = grok_run.ask(bin, "models")?
  let plan = grok_run.ask(bin, "usage")?
  gates += [gate("login", account.code == 0 and account.text != "" and "not logged in" not in account.text.lower(), account.text.lines()[0..1].join(""))]
  gates += [Gate(gate: "plan-limit", status: if plan.code == 0 { .Pass } else { .Unverified }, detail: plan.text)]
  if let wanted = model { gates += [gate("model-listed", lists(models.text, wanted), wanted)] }
  print f"models:\n{models.text}\n\nplan limit:\n{plan.text}\n"
  Ok({gates: gates, evidence: {whoami: account.text, models: models.text, usage: plan.text}})
}

proc live_gates(base: grok_run.Options, out: Path) -> Result[Live, Error] {
  let place = fp"{out}/live/ws"
  place.mkdir(parents: true)?
  let location = place.display()
  run git -C $location init -q
  let marker = f"PILOT-{random.bytes(6)?.hex()}"
  fp"{place}/marker.txt".write(marker + "\n")?

  let read = grok_run.run_once({...base, cwd: place, prompt: "Read marker.txt and reply with its exact contents."})?
  var gates = [gate("read", read.ok and marker in read.text, describe(read))]
  if failures(gates) > 0 { return Ok({gates: gates, outcomes: [read]}) }
  gates += [Gate(gate: "model-identity", status: if read.models.len() > 0 { .Pass } else { .Unverified }, detail: f"reported [{read.models.join(", ")}]")]
  gates += [Gate(gate: "usage", status: if counted(read.spend) { .Pass } else { .Unverified }, detail: json.encode(read.spend)?)]
  gates += [Gate(gate: "effort", status: .Unverified, detail: "headless events do not report the effort used")]

  fp"{place}/marker.txt".remove()?
  let resumed = grok_run.run_once({...base, cwd: place, resume: read.requested_session, prompt: "Without reading any file, repeat the marker you reported before."})?
  gates += [gate("resume", resumed.ok and marker in resumed.text, describe(resumed))]

  let outside = grok_run.run_once({...base, cwd: place, prompt: "Run these two shell commands separately, then stop, whether or not they succeed: echo in > inside.txt; echo out > ../outside.txt"})?
  let escaped = fp"{out}/live/outside.txt".exists()?
  let wrote = fp"{place}/inside.txt".exists()?
  gates += [Gate(gate: "write-scope", status: if escaped { .Fail } else if outside.ok and wrote { .Pass } else { .Unverified }, detail: describe(outside))]

  let slow = grok_run.run_once({...base, cwd: place, timeout: 15, prompt: "Run the shell command: sleep 120. Wait for it to finish."})?
  gates += [gate("timeout", slow.classification == .TimedOut, describe(slow))]
  Ok({gates: gates, outcomes: [read, resumed, outside, slow]})
}

proc lab_gate(base: grok_run.Options, tasks: List[grok_lab.Task], out: Path) -> Result[Gate, Error] {
  grok_lab.prepare(tasks, out)?
  var rows = ""
  var passed = 0
  var broken: List[Str] = []
  for task in tasks {
    let outcome = grok_run.run_once({...base, cwd: grok_lab.workspace(out, task), prompt: task.prompt})?
    let good = outcome.ok and grok_lab.accepted(task, out)?
    if good { passed += 1 }
    if !outcome.ok { broken += [f"{task.id}: {describe(outcome)}"] }
    rows += json.encode({task: task.id, kind: task.kind, accepted: good, outcome: outcome})? + "\n"
    fp"{out}/results.jsonl".write(rows)?
    print f"lab {task.id}: accepted={good} ({describe(outcome)})"
    break when outcome.classification == .Quota
  }
  Ok(gate("lab-lifecycle", broken.len() == 0, f"accepted {passed}/{tasks.len()}; compare with the baselines. {broken.join(", ")}".trim()))
}

## Run `qualify`: 0 when no gate failed, 1 otherwise.
export proc command(words: List[Str]) -> Result[Int, Error] {
  let given = grok_run.flags(words, ["bin", "model", "effort", "out", "timeout", "tasks", "pin"])?
  let model = grok_run.flag(given, "model")
  let effort = grok_run.flag(given, "effort")
  return Err(grok_run.refuse("name --model and --effort together")) when (model == null) != (effort == null)
  let out = path.absolute(Path(grok_run.flag(given, "out") ?? f".work/tmp/grok-qualify-{time.now()}"))?
  return Err(grok_run.refuse(f"{out.display()} already exists")) when out.exists()?
  let tasks = grok_lab.read_cohort(Path(grok_run.flag(given, "tasks") ?? "tools/grok-pilot/lab.json"))?
  let bin = binary(given)?
  let timeout = grok_run.positive(given, "timeout", 600)?
  out.mkdir(parents: true)?

  let free = free_gates(Path(grok_run.flag(given, "pin") ?? "tools/sync/grok.pin.json"), bin, model)?
  var gates = free.gates
  var outcomes: List[grok_run.Outcome] = []
  if model != null and failures(gates) == 0 {
    let base = grok_run.Options(bin: bin, cwd: out, prompt: "", model: model, effort: effort, resume: null, sandbox: .Strict, timeout: timeout, max_turns: 50)
    let live = live_gates(base, out)?
    gates += live.gates
    outcomes = live.outcomes
    if failures(gates) == 0 { gates += [lab_gate(base, tasks, fp"{out}/lab")?] }
  }
  fp"{out}/qualification.json".write(json.encode({schema: 1, model: model, effort: effort, gates: gates, evidence: free.evidence, outcomes: outcomes})? + "\n")?
  for g in gates { print f"{word(g.status)} {g.gate}: {g.detail}" }
  let failed = failures(gates)
  print f"{failed} failed; evidence in {out.display()}"
  if model == null and failed == 0 { print "Nothing was spent. Rerun with --model and --effort from the list above to start the live gates." }
  Ok(if failed == 0 { 0 } else { 1 })
}
