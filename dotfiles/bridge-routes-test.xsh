##! Which provider a worker session runs on: the order of routes, what passes a task on and what keeps it, with fake Codex, Pi and FX commands.

use bridge_checkout
use bridge_lab
use xsh_test

const CASES = [
  "the-first-route-that-serves-takes-the-worker",
  "a-used-up-pi-provider-passes-the-task-on",
  "no-route-takes-over-edited-work",
  "a-failed-codex-goes-on-pi",
  "fx-comes-first-when-it-is-on",
  "a-worktree-stays-leased-while-an-fx-process-runs",
  "an-expert-stays-on-its-pinned-routes",
  "openrouter-is-asked-last",
  "a-pi-worker-is-steered-and-corrected-in-its-session",
  "an-interrupted-pi-start-is-released-once-nothing-runs",
  "direct-api-session", "direct-api-pins", "direct-api-fallback",
]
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

proc pi_before_codex(name: Str, serving: List[Str]) -> Result[bridge_lab.Lab, Error] {
  let lab = new_lab(name, GO_AND_CODEX, serving)?
  bridge_lab.prefer(lab, ["pi:opencode-go", "pi:vercel-ai-gateway"])?
  Ok(lab)
}

proc provider(status: Any) -> Str {
  bridge_lab.at(status, ["model", "providerID"])
}

proc in_order() -> Result[Unit, Error] {
  let lab = pi_before_codex("in-order", ["opencode-go", "vercel-ai-gateway"])?
  let checked = bridge_lab.ask(lab, ["model-check", lab.work.display(), "worker"], changes: TOKEN_PASS)?
  let shown = [f"{bridge_lab.at(checked, [name, "model", "providerID"])}:{bridge_lab.at(checked, [name, "available"])}" for name in ["primary", "fallback", "terminal"]]
  xsh_test.same("the lanes", shown.join(" "), "opencode-go:true vercel-ai-gateway:true openrouter:false")?
  xsh_test.same("Codex", bridge_lab.at(checked, ["codex", "available"]), "true")?
  let done = bridge_lab.ended(lab, bridge_lab.start(lab, changes: TOKEN_PASS)?, changes: TOKEN_PASS)?
  bridge_lab.shows("the end", done, {state: "succeeded", backend: "pi", fallback_reason: "", acceptance_claim: "met"})?
  xsh_test.same("the provider", provider(done), "opencode-go")?
  bridge_lab.serve(lab, [])?
  let on_codex = bridge_lab.ended(lab, bridge_lab.start(lab, changes: TOKEN_PASS)?, changes: TOKEN_PASS)?
  bridge_lab.shows("the end on Codex", on_codex, {state: "succeeded", backend: "codex", fallback_reason: "Earlier enabled routes are unavailable; continued on Codex before edits."})
}

proc pi_providers(lab: bridge_lab.Lab) -> Result[Str, Error] {
  var routes = []
  for turn in range(1, bridge_lab.turns(lab, "pi") + 1) {
    let job = json.decode(bridge_lab.written(lab, f"pi.{turn}.job")?)?
    routes += [bridge_lab.at(job, ["params", "model"]).split("/")[0]]
  }
  Ok(routes.join(" "))
}

proc ladder() -> Result[Unit, Error] {
  let lab = pi_before_codex("ladder", ["opencode-go", "vercel-ai-gateway"])?
  bridge_lab.step(lab, "pi", f"fail '{bridge_lab.QUOTA}'")?
  let id = bridge_lab.start(lab, changes: TOKEN_PASS)?
  let done = bridge_lab.ended(lab, id, changes: TOKEN_PASS)?
  bridge_lab.shows("the end", done, {state: "succeeded", backend: "codex", error: "", fallback_reason: "Pi provider/model unavailable during execution; continued on Codex before edits."})?
  xsh_test.has("the first failure", bridge_lab.at(done, ["fallback_detail"]), "usage limit")?
  xsh_test.same_int("the Pi turns", bridge_lab.turns(lab, "pi"), 2)?
  xsh_test.same("the Pi providers", pi_providers(lab)?, "opencode-go vercel-ai-gateway")?
  let next = bridge_lab.start(lab, changes: TOKEN_PASS)?
  bridge_lab.shows("the next session", bridge_lab.ended(lab, next, changes: TOKEN_PASS)?, {backend: "codex", state: "succeeded"})?
  xsh_test.same_int("the Pi turns", bridge_lab.turns(lab, "pi"), 2)
}

proc edited() -> Result[Unit, Error] {
  let lab = pi_before_codex("edited", ["opencode-go"])?
  bridge_lab.step(lab, "pi", f"mkdir -p '{lab.work}/src' && echo x >'{lab.work}/src/half'\nfail '{bridge_lab.QUOTA}'")?
  let id = bridge_lab.start(lab)?
  bridge_lab.shows("the block", bridge_lab.ended(lab, id)?, {state: "blocked_partial_work", backend: "pi"})?
  xsh_test.same_int("the Codex turns", bridge_lab.turns(lab, "codex"), 0)?
  let commit = "git add src && git -c user.name=t -c user.email=t@example.invalid commit -qm 'feat: half'"
  let other = pi_before_codex("committed", ["opencode-go"])?
  bridge_lab.step(other, "pi", f"cd '{other.work}' && mkdir -p src && echo x >src/half && {commit}\nfail '{bridge_lab.QUOTA}'")?
  bridge_lab.shows("a commit", bridge_lab.ended(other, bridge_lab.start(other)?)?, {state: "blocked_partial_work", commits_since_base: "1"})?
  xsh_test.same_int("the Codex turns", bridge_lab.turns(other, "codex"), 0)
}

proc from_codex() -> Result[Unit, Error] {
  for each in [["quota", f"fail '{bridge_lab.QUOTA}'"], ["silent", "exit 1"]] {
    let lab = new_lab(f"from-codex-{each[0]}", GO_AND_CODEX, [])?
    bridge_lab.step(lab, "codex", "while [ ! -f \"$here/go\" ]; do sleep 0.05; done\n" + each[1])?
    let id = bridge_lab.start(lab)?
    bridge_lab.serve(lab, ["opencode-go"])?
    (lab.root / "go").write("")?
    let done = bridge_lab.ended(lab, id)?
    bridge_lab.shows(each[0], done, {state: "succeeded", backend: "pi", fallback_reason: "Codex provider/model unavailable; continued on an approved Pi provider before edits."})?
    xsh_test.same_int("the Codex turns", bridge_lab.turns(lab, "codex"), 1)?
  }
}

proc fx_first() -> Result[Unit, Error] {
  let lab = new_lab("fx-first", ["fx", "fx-worker", "opencode-go", "codex", "codex-bridge-worker"], [])?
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
  let lab = new_lab("fx-left", ["fx", "fx-worker", "opencode-go"], [])?
  bridge_lab.step(lab, "fx", "quota-refused")?
  let id = bridge_lab.start(lab)?
  (lab.work / "src").mkdir()?
  (lab.work / "src/half").write("x\n")?
  bridge_lab.shows("the block", bridge_lab.ended(lab, id)?, {state: "blocked_partial_work", backend: "fx"})?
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

proc expert() -> Result[Unit, Error] {
  let lab = new_lab("expert", GO_AND_CODEX, [])?
  bridge_lab.refuses(lab, "no expert route", bridge_lab.start_words(lab, lab.work, tier: "expert")?, "Expert admission blocked: no pinned lane could be admitted", changes: TOKEN_PASS)?
  xsh_test.expect(bridge_lab.records(lab)? == [] and !(lab.root / "logins").exists()?, "an expert asked Codex or left a record")?
  bridge_lab.serve(lab, ["vercel-ai-gateway"])?
  bridge_lab.step(lab, "pi", f"fail '{bridge_lab.QUOTA}'")?
  let id = bridge_lab.start(lab, tier: "expert", changes: TOKEN_PASS)?
  let failed = bridge_lab.ended(lab, id, changes: TOKEN_PASS)?
  bridge_lab.shows("the end", failed, {backend: "pi", effort: "max"})?
  xsh_test.same("the provider", provider(failed), "vercel-ai-gateway")?
  xsh_test.same_int("the turns", bridge_lab.turns(lab, "pi") + bridge_lab.turns(lab, "codex"), 1)
}

proc head_of(conn: TcpConnection) -> Result[Str, Error] {
  var head = b""
  while !head.decode_lossy().ends_with("\r\n\r\n") {
    let more = conn.recv(8192, timeout: 10s)?
    return Err(xsh_test.TestError.Failed("a request ended early")) when more.is_empty()
    head = bytes.concat([head, more])
  }
  head.utf8()
}

# Runs a start or a fallback while a server answers for OpenRouter until the Pi turn of this number runs, and returns the paths it was asked for.
proc gated_start(lab: bridge_lab.Lab, changes: Map[Str], turn: Int, failed: Str? = null) -> Result[List[Str], Error] {
  let listener = net.listen("127.0.0.1", 0)?
  defer { listener.close()? }
  let access = lab.checkout / "tools/subagent-bridge/src/provider_access.xsh"
  access.write(ROUTER_URL.replace(access.read_text()?, with: f"OPENROUTER_URL = \"http://127.0.0.1:{listener.port}/api/v1\""))?
  let unset = [word for name in bridge_lab.hidden(changes:) for word in ["-u", name]]
  let words = if failed == null { bridge_lab.start_words(lab, lab.work)? } else { bridge_lab.about(lab, "status", failed)? }
  let argv = ["/usr/bin/env", @unset, bridge_checkout.launcher(lab.checkout), @words]
  let variables = {name: bytes.from_text(value) for {key: name, value} in bridge_lab.environment(lab, changes:)?}
  let child = spawn process.command_argv(argv[0], argv, cwd: lab.repository, env: variables, stdin: p"/dev/null", stdout: lab.root / "gated.out", stderr: lab.root / "gated.err")?
  let zdr = json.encode({data: [{model_id: "deepseek/deepseek-v4.1-flash-1214", safety_retention: false}]})?
  let budget = json.encode({data: {is_management_key: false, is_provisioning_key: false, expires_at: "2099-01-15T00:00:00.000Z", limit_remaining: 10, effective_budget: {remaining_usd: 2.5}}})?
  var seen: List[Str] = []
  var started = false
  for _ in range(3000) {
    match listener.accept(timeout: 20ms) {
      Ok(conn) => {
        let asked = head_of(conn)?.split(" ")[1]
        let body = bytes.from_text(if asked.ends_with("/zdr") { zdr } else { budget })
        conn.send(bytes.concat([bytes.from_text(f"HTTP/1.1 200 OK\r\ncontent-type: application/json\r\ncontent-length: {body.len()}\r\nconnection: close\r\n\r\n"), body]), timeout: 10s)?
        conn.close()?
        seen += [asked]
      }
      Err(NetError.Timeout {..}) => {}
      Err(failure) => { return Err(failure) }
    }
    if !started {
      if let ended = process.wait_timeout([child], 1ms)? {
        xsh_test.same_int((lab.root / "gated.err").read_text()?, ended.status.exit_code()?, 0)?
        started = true
      }
    }
    return Ok(seen) when started and bridge_lab.turns(lab, "pi") >= turn
  }
  Err(xsh_test.TestError.Failed(f"the Pi turn did not start after {seen.join(" ")}: {(lab.root / "gated.out").read_text()?}"))
}

proc terminal() -> Result[Unit, Error] {
  let lab = new_lab("terminal", GO_AND_CODEX, [])?
  (lab.root / "login").write("Not logged in\n")?
  bridge_lab.refuses(lab, "no OpenRouter key", bridge_lab.start_words(lab, lab.work)?, "OpenRouter credentials are not configured in this worker")?
  xsh_test.same_int("the turns", bridge_lab.turns(lab, "pi"), 0)?
  let changes: Map[Str] = {OPENROUTER_API_KEY: ROUTER_KEY}
  bridge_lab.serve(lab, ["opencode-go", "openrouter"])?
  xsh_test.same("the requests while an included route serves", gated_start(lab, changes, 1)?.join(" "), "")?
  let first = bridge_lab.at(json.decode((lab.root / "gated.out").read_text()?)?, ["session_id"])
  xsh_test.same("the included route", provider(bridge_lab.ended(lab, first, changes:)?), "opencode-go")?
  bridge_lab.serve(lab, ["openrouter"])?
  let gate = "/api/v1/endpoints/zdr /api/v1/auth/key"
  xsh_test.same("the gate, for the route and again for the turn", gated_start(lab, changes, 2)?.join(" "), f"{gate} {gate}")?
  let second = bridge_lab.at(json.decode((lab.root / "gated.out").read_text()?)?, ["session_id"])
  let done = bridge_lab.ended(lab, second, changes:)?
  bridge_lab.shows("the terminal route", done, {state: "succeeded", backend: "pi", fallback_reason: "Earlier enabled routes are unavailable; continued on the terminal OpenRouter route before edits."})?
  xsh_test.same("the provider", provider(done), "openrouter")?
  xsh_test.has("the worker's key", bridge_lab.written(lab, "pi.2.env")?, f"OPENROUTER_API_KEY={ROUTER_KEY}\n")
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

proc pi_transition() -> Result[Unit, Error] {
  let lab = new_lab("pi-transition", ["opencode-go"], ["opencode-go"])?
  bridge_lab.step(lab, "pi", "hold")?
  let id = bridge_lab.start(lab)?
  let pid = bridge_lab.written(lab, "pi.1.pid")?.trim()
  let execution = json.read(lab.state / f"{id}.json")?.require(Map[Any])?["execution"].require(Map[Any])?
  bridge_lab.rewrite(lab, id, {execution: {kind: "transition", to: {executor: "pi", selection: execution["selection"]}}})?
  bridge_lab.shows("the status", bridge_lab.status(lab, id)?, {state: "blocked_admission", attention: "needs_attention"})?
  bridge_lab.refuses(lab, "a live worker", bridge_lab.about(lab, "cancel", id)?, "A Pi run is live or was interrupted while launching")?
  xsh_test.send_signal(pid.parse_int()?, "KILL")?
  for _ in range(200) {
    break when !bridge_lab.alive(pid)?
    time.sleep(20ms)?
  }
  bridge_lab.shows("the release", bridge_lab.ask(lab, bridge_lab.about(lab, "cancel", id)?)?, {released: "true"})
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
  let lab = direct_lab("direct-limit")?
  bridge_lab.step(lab, "pi", rejected, turn: 1)?
  let id = bridge_lab.start(lab)?
  let changes: Map[Str] = {OPENROUTER_API_KEY: ROUTER_KEY}
  let gate = "/api/v1/endpoints/zdr /api/v1/auth/key"
  for _ in range(100) {
    break when fs.children(lab.state)? |> any { |entry| entry.name.ends_with(".result.json") }
    time.sleep(20ms)?
  }
  xsh_test.same("terminal admission and turn", gated_start(lab, changes, 2, failed: id)?.join(" "), f"{gate} {gate}")?
  xsh_test.same("confirmed rejection", provider(bridge_lab.ended(lab, id, changes:)?), "openrouter")?
  let expert = new_lab("direct-expert", ["opencode-go", "vercel-token-pass", "pi-codex-api"], ["opencode-go", "vercel-ai-gateway"])?
  xsh_test.write_exec(expert.root / ".local/bin/vault", VAULT)?
  bridge_lab.step(expert, "pi", revoked, turn: 1)?
  bridge_lab.step(expert, "pi", f"fail '{bridge_lab.QUOTA}'", turn: 2)?
  let laddered = bridge_lab.start(expert, tier: "expert", changes: TOKEN_PASS)?
  let finished = bridge_lab.ended(expert, laddered, changes: TOKEN_PASS)?
  bridge_lab.shows("the final gateway turn", finished, {state: "succeeded", backend: "pi"})?
  xsh_test.same("the final gateway provider", provider(finished), "vercel-ai-gateway")?
  xsh_test.same("the expert's routes", pi_providers(expert)?, "openai opencode-go vercel-ai-gateway")?
  let edited = direct_lab("direct-edit")?
  bridge_lab.step(edited, "pi", f"echo partial >'{edited.work}/partial'\n{rejected}")?
  bridge_lab.shows("no replay after edits", bridge_lab.ended(edited, bridge_lab.start(edited)?)?, {state: "blocked_partial_work"})?
  xsh_test.expect(bridge_lab.leased(edited)?, "partial work lost its lease")?
  let uncertain = direct_lab("direct-uncertain")?
  bridge_lab.step(uncertain, "pi", "fail '429 usage limit'")?
  let failed = bridge_lab.start(uncertain)?
  let ended = bridge_lab.ended(uncertain, failed)?
  bridge_lab.shows("no replay on a textual 429", ended, {state: "failed"})?
  xsh_test.same("the uncertain route", provider(ended), "openai")?
  xsh_test.same_int("the uncertain turns", bridge_lab.turns(uncertain, "pi"), 1)?
  xsh_test.expect(json.get(json.read(uncertain.state / f"{failed}.json")?, ["fallback_blocked"], null) == null, "ambiguous turn attempted fallback")
}

proc run_case(name: Str) -> Result[Unit, Error] {
  match name {
    "the-first-route-that-serves-takes-the-worker" => in_order()
    "a-used-up-pi-provider-passes-the-task-on" => ladder()
    "no-route-takes-over-edited-work" => edited()
    "a-failed-codex-goes-on-pi" => from_codex()
    "fx-comes-first-when-it-is-on" => fx_first()
    "a-worktree-stays-leased-while-an-fx-process-runs" => fx_left()
    "an-expert-stays-on-its-pinned-routes" => expert()
    "openrouter-is-asked-last" => terminal()
    "a-pi-worker-is-steered-and-corrected-in-its-session" => pi_session(new_lab("pi-session", ["opencode-go"], ["opencode-go"])?)
    "direct-api-session" => pi_session(direct_lab("direct-session")?)
    "direct-api-pins" => direct_pins()
    "direct-api-fallback" => direct_fallback()
    "an-interrupted-pi-start-is-released-once-nothing-runs" => pi_transition()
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
