##! Which provider a worker session runs on: the order of routes, what passes a task on and what keeps it, with fake direct-API, Codex and FX commands.

use bridge_checkout
use bridge_lab
use xsh_test

const CASES = [
  "the-first-route-that-serves-takes-the-worker",
  "no-route-takes-over-edited-work",
  "fx-comes-first-when-it-is-on",
  "a-worktree-stays-leased-while-an-fx-process-runs",
  "an-expert-is-blocked-without-an-enabled-route",
  "direct-api-session", "direct-api-pins", "direct-api-fallback",
]
const FX_ROUTES = ["fx", "fx-worker", "opencode-go"]
const CODEX_ROUTES = ["codex", "codex-bridge-worker"]
const ROUTER_URL = rx"OPENROUTER_URL = \x22[^\x22]*\x22"

let source = p".".resolve()?
let scratch = fs.tempdir()?
defer { scratch.close()? }
let temp = scratch.host_path()?.resolve()?

const TOKEN_PASS: Map[Str] = {VERCEL_TOKEN_PASS_API_KEY: "token-pass-fixture"}
const ROUTER_KEY = "sk-or-v1-fixture"
const VAULT = "#!/bin/sh\n[ \"$*\" = 'get CODEX_API_KEY' ] || exit 1\necho sk-direct-fixture\n"
const GO_AND_CODEX = ["opencode-go", "vercel-token-pass", "openrouter", "codex", "codex-bridge-worker"]

proc new_lab(name: Str, enabled: List[Str], serving: List[Str]) -> Result[bridge_lab.Lab, Error] {
  let lab = bridge_lab.create(source, temp, name)?
  bridge_lab.routes(lab, enabled)?
  bridge_lab.serve(lab, serving)?
  bridge_lab.step(lab, "pi", "say 'proof\\nACCEPTANCE: met'")?
  Ok(lab)
}

proc provider(status: Any) -> Str {
  bridge_lab.at(status, ["model", "providerID"])
}

proc in_order() -> Result[Unit, Error] {
  let lab = new_lab("in-order", ["opencode-go", "vercel-token-pass", "fx", "fx-worker", "codex", "codex-bridge-worker"], [])?
  let checked = bridge_lab.ask(lab, ["model-check", lab.work.display(), "worker"], changes: TOKEN_PASS)?
  xsh_test.same("the primary", bridge_lab.at(checked, ["primary", "backend"]), "fx")?
  xsh_test.same("the primary provider", bridge_lab.at(checked, ["primary", "provider"]), "opencode-go")?
  xsh_test.same("the fallback", bridge_lab.at(checked, ["fallback", "backend"]), "fx")?
  xsh_test.same("the fallback provider", bridge_lab.at(checked, ["fallback", "provider"]), "gateway")?
  xsh_test.same("Codex", bridge_lab.at(checked, ["codex", "available"]), "true")?
  bridge_lab.step(lab, "fx", "end-turn")?
  let done = bridge_lab.ended(lab, bridge_lab.start(lab, changes: TOKEN_PASS)?, changes: TOKEN_PASS)?
  bridge_lab.shows("the end", done, {state: "succeeded", backend: "fx", fallback_reason: "", acceptance_claim: "met"})?
  let codex = new_lab("codex-order", [@CODEX_ROUTES, "opencode-go"], [])?
  let on_codex = bridge_lab.ended(codex, bridge_lab.start(codex)?)?
  bridge_lab.shows("the end on Codex", on_codex, {state: "succeeded", backend: "codex", fallback_reason: ""})
}

proc edited() -> Result[Unit, Error] {
  let lab = new_lab("edited", [@CODEX_ROUTES, "opencode-go"], [])?
  bridge_lab.step(lab, "codex", f"mkdir -p '{lab.work}/src' && echo x >'{lab.work}/src/half'\nfail '{bridge_lab.QUOTA}'")?
  let id = bridge_lab.start(lab)?
  bridge_lab.shows("the block", bridge_lab.ended(lab, id)?, {state: "blocked_partial_work", backend: "codex"})?
  xsh_test.same_int("the FX turns", bridge_lab.turns(lab, "fx"), 0)?
  let commit = "git add src && git -c user.name=t -c user.email=t@example.invalid commit -qm 'feat: half'"
  let other = new_lab("committed", [@CODEX_ROUTES, "opencode-go"], [])?
  bridge_lab.step(other, "codex", f"cd '{other.work}' && mkdir -p src && echo x >src/half && {commit}\nfail '{bridge_lab.QUOTA}'")?
  bridge_lab.shows("a commit", bridge_lab.ended(other, bridge_lab.start(other)?)?, {state: "blocked_partial_work", commits_since_base: "1"})?
  xsh_test.same_int("the FX turns", bridge_lab.turns(other, "fx"), 0)
}

proc fx_first() -> Result[Unit, Error] {
  let lab = new_lab("fx-first", [@FX_ROUTES, @CODEX_ROUTES], [])?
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
  let lab = new_lab("fx-left", FX_ROUTES, [])?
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
  let lab = new_lab("expert", ["opencode-go", "vercel-token-pass", "codex", "codex-bridge-worker"], [])?
  bridge_lab.refuses(lab, "no expert route", bridge_lab.start_words(lab, lab.work, tier: "expert")?, "No enabled routes for this tier in harnesses.json", changes: TOKEN_PASS)?
  xsh_test.expect(bridge_lab.records(lab)? == [] and fs.stat(lab.root / "logins") is Err(_), "an expert asked Codex or left a record")
}

proc pi_session(lab: bridge_lab.Lab) -> Result[Unit, Error] {
  bridge_lab.step(lab, "pi", "take_steer\nanswer '{\"delivery\":\"now\"}'\nsay 'proof\\nACCEPTANCE: met'", turn: 1)?
  bridge_lab.step(lab, "pi", "hold", turn: 3)?
  let id = bridge_lab.start(lab, scope: {attempt_limit: 2})?
  bridge_lab.refuses(lab, "an answer to no question", [@bridge_lab.about(lab, "reply", id)?, "question-1", (lab.root / "brief.txt").display()], "")?
  let answer = bridge_lab.ask(lab, bridge_lab.about(lab, "steer", id, text: "look here")?)?
  bridge_lab.shows("the steer", answer, {status: "steered", interrupted: "false", steers: "1", backend: "pi"})?
  bridge_lab.shows("the end", bridge_lab.ended(lab, id)?, {state: "succeeded", steers: "1"})?
  let _ = bridge_lab.ask(lab, bridge_lab.about(lab, "resume", id, text: "fix it")?)?
  let _ = bridge_lab.ended(lab, id)?
  let job = json.decode(bridge_lab.written(lab, "pi.2.job")?)?
  xsh_test.same("the native run", bridge_lab.at(job, ["params", "id"]), "run-1")?
  xsh_test.has("the correction", bridge_lab.at(job, ["params", "message"]), "SAME-SCOPE CORRECTION ONLY: fix it")?
  xsh_test.same_int("the turns", bridge_lab.turns(lab, "pi"), 2)?
  let held = bridge_lab.start(lab)?
  let pid = bridge_lab.written(lab, "pi.3.pid")?.trim()
  xsh_test.same("the tool of a worker that runs none", bridge_lab.at(bridge_lab.status(lab, held)?, ["tool"]), "")?
  bridge_lab.shows("the cancellation", bridge_lab.ask(lab, bridge_lab.about(lab, "cancel", held)?)?, {interrupted: "true"})?
  bridge_lab.shows("a worker that left no result", bridge_lab.ended(lab, held)?, {state: "unknown_or_interrupted", attention: "gone"})?
  xsh_test.expect(!bridge_lab.alive(pid)? and bridge_lab.leased(lab)?, "the worker runs, or its worktree was freed without a look")?
  (lab.work / "stray").write("x")?
  bridge_lab.shows("unsaved work", bridge_lab.ask(lab, bridge_lab.about(lab, "cancel", held)?)?, {released: "false"})?
  (lab.work / "stray").remove()?
  bridge_lab.shows("the release", bridge_lab.ask(lab, bridge_lab.about(lab, "cancel", held)?)?, {released: "true"})
}

proc direct_lab(name: Str) -> Result[bridge_lab.Lab, Error] {
  let lab = new_lab(name, ["opencode-go", "pi-codex-api", "openrouter"], [])?
  xsh_test.write_exec(lab.root / ".local/bin/vault", VAULT)?
  Ok(lab)
}

proc direct_pins() -> Result[Unit, Error] {
  let lab = direct_lab("direct-pins")?
  let changes: Map[Str] = {CODEX_API_KEY: "sk-inherited", OPENAI_API_KEY: "sk-unrelated", NODE_OPTIONS: "--trace-warnings"}
  bridge_lab.step(lab, "pi", r"""printf '%s\n' "$setup" >"$here/setup"
printf '%s\n' '{"type":"complete","event":{"runId":"run-1","state":"stopped","usage":{"input":4,"output":3,"cost":{"total":0.01}}}}'
while take; do :; done""", turn: 1)?
  let id = bridge_lab.start(lab, tier: "expert", scope: {attempt_limit: 2}, changes:)?
  let stopped = bridge_lab.ended(lab, id)?
  bridge_lab.shows("a confirmed interruption", stopped, {state: "cancelled", tier: "expert", effort: "medium"})?
  xsh_test.same("usage", bridge_lab.at(stopped, ["usage", "tokens", "input_tokens"]), "4")?
  xsh_test.same("cost source", bridge_lab.at(stopped, ["usage", "cost", "kind"]), "estimated")?
  let record = json.read(lab.state / f"{id}.json")?
  let native = lab.state / f"{bridge_lab.at(record, ["pi_id"])}.pi.json"
  let saved = json.read(native)?
  let pin = json.get(stopped, ["model"])?
  bridge_lab.shows("the direct pin", pin, {providerID: "openai", id: "gpt-6.3-astra", variant: "medium", credentialClass: "openai-api:CODEX_API_KEY"})?
  for persisted in [json.get(record, ["plan", "directApi"])?, json.get(record, ["execution", "selection"])?, json.get(saved, ["model"])?] {
    xsh_test.same("the persisted pin", json.encode(persisted)?, json.encode(pin)?)?
  }
  let startup = bridge_lab.written(lab, "pi.1.env")?
  xsh_test.has("a credential descriptor", startup, "PI_CODEX_API_KEY_FD=")?
  for variable in ["NODE_OPTIONS=", "CODEX_API_KEY=", "OPENAI_API_KEY=", "sk-direct-fixture", f"HOME={lab.root}\n"] {
    xsh_test.expect(!(variable in startup), f"private Node environment leaked {variable}")?
  }
  for entry in fs.children(lab.state)? {
    continue when entry.kind != "file"
    xsh_test.expect(!("sk-direct-fixture" in entry.path.read_text()?), f"a key leaked in {entry.name}")?
  }
  let resume = bridge_lab.about(lab, "resume", id, text: "continue")?
  bridge_lab.routes(lab, [])?
  bridge_lab.refuses(lab, "disabled resume", resume, "disabled")?
  bridge_lab.routes(lab, ["pi-codex-api"])?
  bridge_lab.rewrite(lab, id, {tier: "worker"})?
  bridge_lab.refuses(lab, "tier mismatch", resume, "Direct API pin does not match")?
  bridge_lab.rewrite(lab, id, {tier: "expert"})?
  native.write(json.encode(json.set(saved, ["model", "credentialClass"], "subscription")?)?)?
  bridge_lab.refuses(lab, "credential mismatch", resume, "")?
  native.write(json.encode(saved)?)?
  xsh_test.same_int("no unintended resume", bridge_lab.turns(lab, "pi"), 1)?
  bridge_lab.step(lab, "pi", "printf '%s\\n' \"$setup\" >\"$here/setup\"\nsay 'proof\\nACCEPTANCE: met'")?
  let _ = bridge_lab.ask(lab, resume)?
  bridge_lab.shows("the resumed run", bridge_lab.ended(lab, id)?, {state: "succeeded"})?
  xsh_test.same("the native session", bridge_lab.at(json.read(lab.root / "setup")?, ["priorSessionFile"]), f"{lab.state}/pi-sessions/one.jsonl")?
  xsh_test.same("the native run", bridge_lab.at(json.read(lab.root / "pi.2.job")?, ["params", "id"]), "run-1")
}

proc direct_fallback() -> Result[Unit, Error] {
  let rejected = "printf '%s\\n' '{\"type\":\"directApiRejected\",\"status\":429}'\nfail '429 usage limit'"
  let revoked = "printf '%s\\n' '{\"type\":\"directApiRejected\",\"status\":401}'\nfail '401 invalid_api_key'"
  # The direct route is first. When it is refused, no route follows: Pi's non-direct lanes are retired and
  # the bridge no longer admits an XFX worker lane, so the session blocks without starting another worker.
  let lab = direct_lab("direct-limit")?
  bridge_lab.routes(lab, ["opencode-go", "vercel-token-pass", "openrouter", "pi-codex-api", "xfx", "xfx-worker"])?
  bridge_lab.step(lab, "pi", rejected, turn: 1)?
  let id = bridge_lab.start(lab, changes: TOKEN_PASS)?
  let ended = bridge_lab.ended(lab, id, changes: TOKEN_PASS)?
  bridge_lab.shows("the end", ended, {state: "failed", fallback_reason: ""})?
  xsh_test.has("the fallback notice", bridge_lab.at(ended, ["fallback_notice"]), "Fallback blocked: no approved route remains")?
  let record = json.read(lab.state / f"{id}.json")?
  xsh_test.has("the fallback block", bridge_lab.at(record, ["fallback_blocked"]), "Fallback blocked: no approved route remains")?
  xsh_test.same_int("the turns", bridge_lab.turns(lab, "pi"), 1)?
  let edited = direct_lab("direct-edit")?
  bridge_lab.step(edited, "pi", f"echo partial >'{edited.work}/partial'\n{rejected}")?
  bridge_lab.shows("no replay after edits", bridge_lab.ended(edited, bridge_lab.start(edited)?)?, {state: "blocked_partial_work"})?
  xsh_test.expect(bridge_lab.leased(edited)?, "partial work lost its lease")?
  let uncertain = direct_lab("direct-uncertain")?
  bridge_lab.step(uncertain, "pi", "fail '429 usage limit'")?
  let failed = bridge_lab.start(uncertain)?
  let ended_uncertain = bridge_lab.ended(uncertain, failed)?
  bridge_lab.shows("no replay on a textual 429", ended_uncertain, {state: "failed"})?
  xsh_test.same("the uncertain route", provider(ended_uncertain), "openai")?
  xsh_test.same_int("the uncertain turns", bridge_lab.turns(uncertain, "pi"), 1)?
  xsh_test.expect(json.get(json.read(uncertain.state / f"{failed}.json")?, ["fallback_blocked"], null) == null, "ambiguous turn attempted fallback")
}

proc run_case(name: Str) -> Result[Unit, Error] {
  match name {
    "the-first-route-that-serves-takes-the-worker" => in_order()
    "no-route-takes-over-edited-work" => edited()
    "fx-comes-first-when-it-is-on" => fx_first()
    "a-worktree-stays-leased-while-an-fx-process-runs" => fx_left()
    "an-expert-is-blocked-without-an-enabled-route" => expert_blocked()
    "direct-api-session" => pi_session(direct_lab("direct-session")?)
    "direct-api-pins" => direct_pins()
    "direct-api-fallback" => direct_fallback()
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
