##! Which provider a worker session runs on: the order of routes, what passes a task on and what keeps it, with fake Codex and FX commands.

use bridge_checkout
use bridge_lab
use xsh_test

const CASES = [
  "the-first-route-that-serves-takes-the-worker",
  "a-used-up-fx-provider-passes-the-task-on",
  "no-route-takes-over-edited-work",
  "a-failed-codex-goes-on-fx",
  "fx-comes-first-when-it-is-on",
  "a-worktree-stays-leased-while-an-fx-process-runs",
  "an-expert-is-blocked-without-an-enabled-route",
]
const FX_ROUTES = ["fx", "fx-worker", "opencode-go"]
const CODEX_ROUTES = ["codex", "codex-bridge-worker"]

let source = p".".resolve()?
let scratch = fs.tempdir()?
defer { scratch.close()? }
let temp = scratch.host_path()?.resolve()?

const TOKEN_PASS: Map[Str] = {VERCEL_TOKEN_PASS_API_KEY: "token-pass-fixture"}

proc new_lab(name: Str, enabled: List[Str]) -> Result[bridge_lab.Lab, Error] {
  let lab = bridge_lab.create(source, temp, name)?
  bridge_lab.routes(lab, enabled)?
  Ok(lab)
}

proc in_order() -> Result[Unit, Error] {
  let lab = new_lab("in-order", ["opencode-go", "vercel-token-pass", "fx", "fx-worker", "codex", "codex-bridge-worker"])?
  let checked = bridge_lab.ask(lab, ["model-check", lab.work.display(), "worker"], changes: TOKEN_PASS)?
  xsh_test.same("the primary", bridge_lab.at(checked, ["primary", "backend"]), "fx")?
  xsh_test.same("the primary provider", bridge_lab.at(checked, ["primary", "provider"]), "opencode-go")?
  xsh_test.same("the fallback", bridge_lab.at(checked, ["fallback", "backend"]), "fx")?
  xsh_test.same("the fallback provider", bridge_lab.at(checked, ["fallback", "provider"]), "gateway")?
  xsh_test.same("Codex", bridge_lab.at(checked, ["codex", "available"]), "true")?
  bridge_lab.step(lab, "fx", "end-turn")?
  let done = bridge_lab.ended(lab, bridge_lab.start(lab, changes: TOKEN_PASS)?, changes: TOKEN_PASS)?
  bridge_lab.shows("the end", done, {state: "succeeded", backend: "fx", fallback_reason: "", acceptance_claim: "met"})?
  let codex = new_lab("codex-order", [@CODEX_ROUTES, "opencode-go"])?
  let on_codex = bridge_lab.ended(codex, bridge_lab.start(codex)?)?
  bridge_lab.shows("the end on Codex", on_codex, {state: "succeeded", backend: "codex", fallback_reason: ""})
}

proc fx_fallback() -> Result[Unit, Error] {
  let lab = new_lab("fx-fallback", [@FX_ROUTES, @CODEX_ROUTES])?
  bridge_lab.step(lab, "fx", "quota-refused")?
  let id = bridge_lab.start(lab)?
  let done = bridge_lab.ended(lab, id)?
  bridge_lab.shows("the end", done, {state: "succeeded", backend: "codex", error: "", fallback_reason: "FX provider/model exhausted or unavailable; continued on Codex before edits."})?
  xsh_test.has("the first failure", bridge_lab.at(done, ["fallback_detail"]), "")
  xsh_test.same_int("the FX turns", bridge_lab.turns(lab, "fx"), 1)?
  let next = bridge_lab.start(lab)?
  bridge_lab.shows("the next session", bridge_lab.ended(lab, next)?, {backend: "codex", state: "succeeded"})?
  xsh_test.same_int("the FX turns", bridge_lab.turns(lab, "fx"), 1)
}

proc edited() -> Result[Unit, Error] {
  let lab = new_lab("edited", [@CODEX_ROUTES, "opencode-go"])?
  bridge_lab.step(lab, "codex", f"mkdir -p '{lab.work}/src' && echo x >'{lab.work}/src/half'\nfail '{bridge_lab.QUOTA}'")?
  let id = bridge_lab.start(lab)?
  bridge_lab.shows("the block", bridge_lab.ended(lab, id)?, {state: "blocked_partial_work", backend: "codex"})?
  xsh_test.same_int("the FX turns", bridge_lab.turns(lab, "fx"), 0)?
  let commit = "git add src && git -c user.name=t -c user.email=t@example.invalid commit -qm 'feat: half'"
  let other = new_lab("committed", [@CODEX_ROUTES, "opencode-go"])?
  bridge_lab.step(other, "codex", f"cd '{other.work}' && mkdir -p src && echo x >src/half && {commit}\nfail '{bridge_lab.QUOTA}'")?
  bridge_lab.shows("a commit", bridge_lab.ended(other, bridge_lab.start(other)?)?, {state: "blocked_partial_work", commits_since_base: "1"})?
  xsh_test.same_int("the FX turns", bridge_lab.turns(other, "fx"), 0)
}

proc from_codex() -> Result[Unit, Error] {
  for each in [["quota", f"fail '{bridge_lab.QUOTA}'"], ["silent", "exit 1"]] {
    let lab = new_lab(f"from-codex-{each[0]}", [@CODEX_ROUTES, "opencode-go"])?
    bridge_lab.step(lab, "codex", "while [ ! -f \"$here/go\" ]; do sleep 0.05; done\n" + each[1])?
    let id = bridge_lab.start(lab)?
    bridge_lab.routes(lab, [@FX_ROUTES, @CODEX_ROUTES])?
    bridge_lab.step(lab, "fx", "end-turn")?
    (lab.root / "go").write("")?
    let done = bridge_lab.ended(lab, id)?
    bridge_lab.shows(each[0], done, {state: "succeeded", backend: "fx", fallback_reason: "Codex provider/model unavailable; continued on FX before edits."})?
    xsh_test.same_int("the Codex turns", bridge_lab.turns(lab, "codex"), 1)?
  }
  Ok()
}

proc fx_first() -> Result[Unit, Error] {
  let lab = new_lab("fx-first", [@FX_ROUTES, @CODEX_ROUTES])?
  bridge_lab.step(lab, "fx", "end-turn")?
  let done = bridge_lab.ended(lab, bridge_lab.start(lab)?)?
  bridge_lab.shows("the end", done, {state: "succeeded", backend: "fx", last_assistant_text: "PROOF fixture\nACCEPTANCE: met"})?
  xsh_test.expect(bridge_lab.at(done, ["run_deadline_ms"]) != "" and bridge_lab.at(done, ["run_step_limit"]) != "", "the budgets of FX are not shown")?
  bridge_lab.step(lab, "fx", "hold", turn: 2)?
  let held = bridge_lab.start(lab)?
  let _ = bridge_lab.written(lab, "fx.2.pid")?
  let _ = bridge_lab.ask(lab, bridge_lab.about(lab, "steer", held, text: "look here")?)?
  bridge_lab.shows("a steered worker", bridge_lab.ended(lab, held)?, {state: "succeeded", backend: "fx", steers: "1"})?
  bridge_lab.step(lab, "fx", "quota-refused")?
  let passed = bridge_lab.ended(lab, bridge_lab.start(lab)?)?
  bridge_lab.shows("the end on Codex", passed, {state: "succeeded", backend: "codex", fallback_reason: "FX provider/model exhausted or unavailable; continued on Codex before edits."})
}

proc fx_left() -> Result[Unit, Error] {
  let lab = new_lab("fx-left", FX_ROUTES)?
  bridge_lab.step(lab, "fx", "quota-refused")?
  let id = bridge_lab.start(lab)?
  (lab.work / "src").mkdir()?
  (lab.work / "src/half").write("x\n")?
  let status = bridge_lab.ended(lab, id)?
  bridge_lab.shows("the block", status, {state: "blocked_partial_work", backend: "fx"})?
  let output = json.get(json.read(lab.state / f"{id}.json")?, ["execution", "run", "output"])?.require(Str)?
  let left = spawn process.command_argv("sh", ["sh", "-c", "sleep 60; :", "sh", output], stdin: p"/dev/null", stdout: p"/dev/null", stderr: p"/dev/null", new_session: true)?
  defer { let _ = process.kill_group(left.pid, signal: "KILL") }
  let kept = bridge_lab.ask(lab, bridge_lab.about(lab, "cancel", id)?)?
  bridge_lab.shows("the first release", kept, {released: "false"})?
  xsh_test.has("the reason", bridge_lab.at(kept, ["note"]), "FX process tree is live")?
  xsh_test.expect(bridge_lab.leased(lab)?, "a running process lost the lease")?
  process.kill_group(left.pid, signal: "KILL")?
  let _ = xsh_test.reaped([left], 10s)?
  bridge_lab.shows("the second release", bridge_lab.ask(lab, bridge_lab.about(lab, "cancel", id)?)?, {released: "true"})
}

proc expert_blocked() -> Result[Unit, Error] {
  let lab = new_lab("expert", ["opencode-go", "vercel-token-pass", "codex", "codex-bridge-worker"])?
  bridge_lab.refuses(lab, "no expert route", bridge_lab.start_words(lab, lab.work, tier: "expert")?, "No enabled routes for this tier in harnesses.json", changes: TOKEN_PASS)?
  xsh_test.expect(bridge_lab.records(lab)? == [] and !(lab.root / "logins").exists()?, "an expert asked Codex or left a record")
}

proc run_case(name: Str) -> Result[Unit, Error] {
  match name {
    "the-first-route-that-serves-takes-the-worker" => in_order()
    "a-used-up-fx-provider-passes-the-task-on" => fx_fallback()
    "no-route-takes-over-edited-work" => edited()
    "a-failed-codex-goes-on-fx" => from_codex()
    "fx-comes-first-when-it-is-on" => fx_first()
    "a-worktree-stays-leased-while-an-fx-process-runs" => fx_left()
    "an-expert-is-blocked-without-an-enabled-route" => expert_blocked()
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
