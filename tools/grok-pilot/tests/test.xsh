##! The pilot against a fake Grok that answers in the documented streaming-json shapes. These shapes come from the 2.0.25 user guide, not from an authenticated run.
use grok_lab
use grok_qualify
use grok_run

const FAKE = r"""#!/bin/sh
printf '%s\n' "$@" > "$0.argv"
env > "$0.env"
case "$1" in
  whoami) if [ -f "$0.out" ]; then echo 'Not logged in'; else echo 'owner'; fi; exit 0 ;;
  models) printf 'default\n* model-a (default)\n'; exit 0 ;;
  usage) echo '12% used'; exit 0 ;;
esac
prompt=$2
model=; sid=; resumed=
while [ $# -gt 0 ]; do
  case "$1" in
    --model) model=$2 ;;
    --session-id) sid=$2 ;;
    --resume) sid=$2; resumed=1 ;;
  esac
  shift
done
ran=$model
end() {
  printf '{"type":"end","stopReason":"%s","sessionId":"%s","usage":{"input_tokens":10,"output_tokens":5},"modelUsage":{"%s":{"inputTokens":10}}}\n' "$1" "$sid" "$ran"
}
say() { printf '{"type":"text","data":"%s"}\n' "$1"; }
case "$prompt" in
  refuse) end refusal ;;
  novel) end mystery ;;
  swap) ran=other; end end_turn ;;
  session) sid=elsewhere; end end_turn ;;
  silent) printf '{"type":"end","stopReason":"end_turn","sessionId":"%s"}\n' "$sid" ;;
  quota) echo '{"type":"error","message":"You reached your usage limit"}'; exit 1 ;;
  auth) echo '{"type":"error","message":"Not signed in"}'; exit 1 ;;
  cut) say partial ;;
  garbled) echo 'not json'; end end_turn ;;
  interrupt) echo '{"type":"error","message":"stopped"}'; exit 130 ;;
  Read*) cat marker.txt > "$0.memory"; say "$(cat marker.txt)"; end end_turn ;;
  Without*) [ -n "$resumed" ] && say "$(cat "$0.memory")"; end end_turn ;;
  *outside.txt) echo in > inside.txt; [ ! -f "$0.escapes" ] || echo out > ../outside.txt; end end_turn ;;
  *sleep*) exec sleep 120 ;;
  *) end end_turn ;;
esac
"""

type Recorded = {gate: Str, status: Str}
type Rig = {root: Path, bin: Path}

proc rig(root: Path) -> Result[Rig, Error] {
  let bin = fp"{root}/grok"
  bin.write(FAKE)?
  bin.chmod(493)?
  Ok(Rig(root: root, bin: bin))
}

proc options(r: Rig, prompt: Str) -> Result[grok_run.Options, Error] {
  Ok(grok_run.Options(bin: r.bin.display(), cwd: r.root, prompt: prompt, model: "model-a", effort: "high", resume: null, sandbox: .Strict, timeout: 20, max_turns: 5))
}

proc expect(condition: Bool, message: Str) -> Result[Unit, Error] {
  return Err(grok_run.refuse(message)) when !condition
  Ok(())
}

proc classifies(r: Rig, prompt: Str, wanted: grok_run.Ending, ok: Bool) -> Result[grok_run.Outcome, Error] {
  let outcome = grok_run.run_once(options(r, prompt)?)?
  expect(outcome.classification == wanted and outcome.ok == ok, f"{prompt}: got {json.encode(outcome)?}")?
  Ok(outcome)
}

proc terminal_states(r: Rig) -> Result[Unit, Error] {
  let good = classifies(r, "plain", .EndTurn, true)?
  expect(good.models == ["model-a"] and good.session_id == good.requested_session, "identity evidence missing")?
  let argv = fp"{r.bin.display()}.argv".read_text()?.lines()
  for wanted in ["--always-approve", "--no-auto-update", "--no-subagents", "strict", "model-a", "high"] {
    expect(wanted in argv, f"argv lacks {wanted}")?
  }
  let _ = classifies(r, "refuse", .Refusal, false)?
  let _ = classifies(r, "novel", .Unknown, false)?
  let _ = classifies(r, "quota", .Quota, false)?
  let _ = classifies(r, "cut", .Truncated, false)?
  let _ = classifies(r, "interrupt", .Cancelled, false)?
  let auth = classifies(r, "auth", .Failed, false)?
  expect(auth.error_message == "Not signed in", "error message lost")?
  let garbled = classifies(r, "garbled", .EndTurn, true)?
  expect(garbled.malformed_events == 1, "malformed line not counted")?
  Ok(())
}

proc contradicted_identity_is_not_ok(r: Rig) -> Result[Unit, Error] {
  let swapped = classifies(r, "swap", .EndTurn, false)?
  expect(swapped.models == ["other"], "substituted model not reported")?
  let _ = classifies(r, "session", .EndTurn, false)?
  let silent = classifies(r, "silent", .EndTurn, true)?
  expect(silent.models == [] and silent.spend.keys() == [], "absent usage must stay absent")?
  Ok(())
}

proc process_failures(r: Rig) -> Result[Unit, Error] {
  let slow = grok_run.run_once({...options(r, "sleep")?, timeout: 1})?
  expect(slow.classification == .TimedOut, f"timeout: got {json.encode(slow)?}")?
  let plain = fp"{r.root}/not-executable"
  plain.write("x")?
  for bin in [plain, fp"{r.root}/absent"] {
    let failed = grok_run.run_once({...options(r, "x")?, bin: bin.display()})?
    expect(failed.classification == .NotStarted, f"{bin.display()}: got {json.encode(failed)?}")?
  }
  Ok(())
}

proc refusals(r: Rig) -> Result[Unit, Error] {
  expect("off".require(grok_run.Sandbox) is Err(_), "accepted an unsandboxed run")?
  let _ = env ({XAI_API_KEY: "secret-key"}) { grok_run.run_once(options(r, "plain")?)? }?
  let seen = fp"{r.bin.display()}.env".read_text()?
  expect("HOME=" in seen and "secret-key" not in seen, "Grok inherited an API key")?
  expect(grok_run.flags(["--nope", "x"], ["model"]) is Err(_), "accepted an unknown flag")?
  expect(grok_run.flags(["--model"], ["model"]) is Err(_), "accepted a flag without a value")?
  Ok(())
}

proc lab(r: Rig) -> Result[Unit, Error] {
  let tasks = grok_lab.read_cohort(p"tools/grok-pilot/lab.json")?
  let out = fp"{r.root}/lab"
  grok_lab.prepare(tasks, out)?
  for task in tasks { expect(!grok_lab.accepted(task, out)?, f"{task.id} is accepted before any work")? }
  fp"{out}/read-marker/ws/answer.txt".write("LAB-READ-4177\n")?
  expect(grok_lab.accepted(tasks[0], out)?, "correct work is not accepted")?
  expect(grok_lab.prepare(tasks, out) is Err(_), "reused a workspace")?
  Ok(())
}

proc gates_of(out: Path) -> Result[Map[Str], Error] {
  let record = json.read(fp"{out}/qualification.json")?.require(Map[Any])?
  var found: Map[Str] = {}
  for g in record.get("gates")?.require(List[Recorded])? { found[g.gate] = g.status }
  Ok(found)
}

proc qualify(r: Rig) -> Result[Unit, Error] {
  let pin = fp"{r.root}/pin.json"
  pin.write(json.encode({version: "2.0.25", targets: {host: hash.sha256(r.bin)?.hex()}})?)?
  let cohort = fp"{r.root}/cohort.json"
  cohort.write(json.encode({schema: 1, cohort: "fixture", tasks: [{id: "noop", kind: "investigation", prompt: "noop", setup: {"a.txt": "a"}, check: "test -f a.txt"}]})?)?
  let base = ["--bin", r.bin.display(), "--pin", pin.display(), "--tasks", cohort.display()]

  let foreign = fp"{r.root}/foreign"
  expect(grok_qualify.command(["--bin", r.bin.display(), "--out", foreign.display()])? == 1, "an unpinned binary passed")?
  let refused: Map[Str] = {binary: "fail"}
  expect(gates_of(foreign)? == refused, "an unpinned binary was executed")?

  let free = fp"{r.root}/free"
  expect(grok_qualify.command(base + ["--out", free.display()])? == 0, "free gates failed")?
  expect(fp"{r.bin.display()}.argv".read_text()?.trim() == "usage", "free gates started a paid run")?

  let live = fp"{r.root}/live"
  expect(grok_qualify.command(base + ["--out", live.display(), "--model", "model-a", "--effort", "high", "--timeout", "20"])? == 0, "live gates failed")?
  let passed: Map[Str] = {binary: "pass", login: "pass", "plan-limit": "pass", "model-listed": "pass", read: "pass", "model-identity": "pass", usage: "pass",
                             effort: "unverified", resume: "pass", "write-scope": "pass", timeout: "pass", "lab-lifecycle": "pass"}
  expect(gates_of(live)? == passed, f"unexpected live gates {json.encode(gates_of(live)?)?}")?

  fp"{r.bin.display()}.escapes".write("")?
  let escaped = fp"{r.root}/escaped"
  expect(grok_qualify.command(base + ["--out", escaped.display(), "--model", "model-a", "--effort", "high", "--timeout", "20"])? == 1, "an escaped write passed")?
  expect(gates_of(escaped)?.get("write-scope")? == "fail" and gates_of(escaped)?.get("lab-lifecycle") is Err(_), "the lab ran after an escaped write")?

  let unknown = fp"{r.root}/unknown"
  expect(grok_qualify.command(base + ["--out", unknown.display(), "--model", "model-z", "--effort", "high"])? == 1, "an unlisted model passed")?
  expect(gates_of(unknown)?.get("read") is Err(_), "an unlisted model was run")?

  fp"{r.bin.display()}.out".write("")?
  let anonymous = fp"{r.root}/anonymous"
  expect(grok_qualify.command(base + ["--out", anonymous.display(), "--model", "model-a", "--effort", "high"])? == 1, "a missing login passed")?
  expect(gates_of(anonymous)?.get("read") is Err(_), "a run started without a login")?
  Ok(())
}

for test in ["terminal", "identity", "process", "refusals", "lab", "qualify"] {
  let scratch = fs.tempdir()?
  let r = rig(scratch.host_path()?)?
  match test {
    "terminal" => terminal_states(r)?
    "identity" => contradicted_identity_is_not_ok(r)?
    "process" => process_failures(r)?
    "refusals" => refusals(r)?
    "lab" => lab(r)?
    else => qualify(r)?
  }
  scratch.close()?
  print f"PASS {test}"
}
