##! One turn of a Pi worker with a fake Node for the Pi SDK process, and the rules for its agents, their subagents and its result.

use bridge_checkout
use bridge_pi
use xsh_test

type Lab = {root: Path, checkout: Path, work: Path, sessions: Path}
type Turn = {code: Int, result: Any}
type Refusal = {label: Str, model: Map[Any], read_only: Bool, changes: Map[Str], reason: Str}

const CASES = [
  "a-new-turn-carries-its-pin", "a-correction-continues-the-native-run", "the-gateway-turn-names-its-only-credential", "a-refused-turn-starts-no-node",
  "a-run-ends-by-event-status-or-files", "an-ended-sdk-process-leaves-the-truth", "steers-are-passed-on-once", "long-messages-do-not-block",
  "direct-api-profiles-are-private-leaves", "a-guard-keeps-the-tier-lattice", "a-guard-without-its-agent-fails", "changed-agents-are-refused", "providers-that-are-off-have-no-agents",
  "outcomes-need-one-proven-child", "files-of-a-run-count-only-for-it", "a-failed-run-keeps-its-last-notes", "openrouter-models-forbid-retention",
]
const GO = "deepseek-v4.1-flash"
const CHECKPOINT = "deepseek/deepseek-v4.1-flash-1214"
const DEADLINE = 14400000
const FAKE = r"""printf '%s\n' "$setup" >"$here/setup"
. "$here/mode"
while take; do :; done
"""
const PROBE = r"""use pi_access
use pi_profile
use pi_result
use policy_data as data

let given = json.decode(io.stdin_bytes()?.utf8()?)?
match args[0] {
  "events" => print (json.encode([pi_result.of_event(event) for event in given.require(List[Map[Any]])?])?)
  "statuses" => print (json.encode([pi_result.of_status(answer) for answer in given.require(List[Map[Any]])?])?)
  "files" => print (json.encode(pi_result.of_artifacts(fp"{args[1]}", if args[2] == "" { null } else { args[2] }, args[3]))?)
  "tiers" => print (json.encode([if pi_profile.provider_of(words[0]) == null { null } else { pi_profile.tier_of(pi_profile.provider_of(words[0]) ?? data.GoProvider, words[1], words[2], words[3] == "read") } for words in given.require(List[List[Str]])?])?)
  "direct" => {
    let switches = data.parse_switches(fp"{args[2]}".read_text()?)?
    match pi_profile.write_direct_api(fp"{args[1]}", args[3], switches) {
      Ok(_) => print "created"
      Err(failure) => print (failure.message)
    }
  }
  "check" => {
    let switches = data.parse_switches(fp"{args[2]}".read_text()?)?
    match pi_profile.check(fp"{args[1]}", switches, pi_profile.provider_of(args[3]) ?? data.GoProvider) {
      Ok(_) => print "approved"
      Err(failure) => print (failure.message)
    }
  }
  "models" => {
    match pi_access.write_openrouter_models(fp"{args[1]}", fp"{args[1]}") {
      Ok(file) => print (file.read_text()?)
      Err(failure) => print (failure.message)
    }
  }
  else => exit 2
}
"""

let source = p".".resolve()?
let scratch = fs.tempdir()?
defer { scratch.close()? }
let temp = scratch.host_path()?.resolve()?

proc new_lab(name: Str) -> Result[Lab, Error] {
  let root = temp / name
  let lab = Lab(root:, checkout: root / "checkout", work: root / "work", sessions: root / "sessions")
  for directory in [lab.checkout, lab.work, lab.sessions, root / ".local/bin"] { directory.mkdir(parents: true)? }
  bridge_checkout.install(source, lab.checkout)?
  bridge_pi.install(source, root)?
  xsh_test.write_exec(root / ".local/bin/node", f"#!/bin/sh\nhere='{root}'\n" + bridge_pi.FAKE + FAKE)?
  for tool in ["vault", "opencode"] { xsh_test.write_exec(root / ".local/bin" / tool, "#!/bin/sh\nexit 1\n")? }
  (root / "probe.xsh").write(PROBE)?
  Ok(lab)
}

proc run_program(lab: Lab, argv: List[Str], changes: Map[Str] = {}, input: Str = "") -> Result[xsh_test.Run, Error] {
  var overlay: Map[Str] = {
    HOME: lab.root.display(), PATH: f"{lab.root}/.local/bin:/usr/bin:/bin:{env.get("PATH")?}",
    XSH_MODULE_PATH: f"{lab.checkout}/tools/subagent-bridge/src:{lab.checkout}/tools/policy:{lab.checkout}/tools/api-launchers",
    SYNC_XSH_CACHE: env.get("SYNC_XSH_CACHE") ?? f"{env.get("XDG_CACHE_HOME") ?? f"{env.get("HOME")?}/.cache"}/usr-xsh",
  }
  for {key, value} in changes { overlay[key] = value }
  let secrets = ["OPENROUTER_API_KEY", "VERCEL_TOKEN_PASS_API_KEY", "AI_GATEWAY_API_KEY", "OPENCODE_API_KEY", "USR_BRIDGE_PI_AGENT", "PI_CODING_AGENT_DIR"]
  xsh_test.exec(argv, lab.work, overlay:, drop: [name for name in [@bridge_checkout.MARKERS, @secrets] if name not in changes], input:)
}

proc probe(lab: Lab, words: List[Str], input: Any = null) -> Result[Str, Error] {
  let ran = run_program(lab, [applet.current_exe()?.display(), f"{lab.root}/probe.xsh", @words], input: json.encode(input)?)?
  xsh_test.same_int(f"{words[0]}: {ran.err}", ran.code, 0)?
  Ok(ran.out.trim())
}

proc at(value: Any, place: List[Any]) -> Str {
  let found = json.get(value, place, null)
  if found is Str { found } else { json.encode(found) ?? "" }
}

pure pin(provider: Str = "opencode-go", id: Str = GO, variant: Str = "high") -> Map[Any] {
  {providerID: provider, id, variant}
}

# Runs one turn while the fake does what MODE says after it read the setup.
proc turn(lab: Lab, mode: Str, job: Map[Any] = {}, changes: Map[Str] = {}) -> Result[Turn, Error] {
  for name in ["setup", "dispatched", "a.result.json", "a.admission.json", "a.receipts"] {
    let old = lab.root / name
    if old.exists()? { old.remove()? }
  }
  (lab.root / "mode").write(mode)?
  if !(lab.root / "a.steer").exists()? { (lab.root / "a.steer").write("")? }
  var request: Map[Any] = {
    cwd: lab.work.display(), model: pin(), readOnly: false, prompt: "do work", sessionDir: lab.sessions.display(),
    resultPath: f"{lab.root}/a.result.json", controlPath: f"{lab.root}/a.steer", receiptPath: f"{lab.root}/a.receipts",
  }
  for {key, value} in job { request[key] = value }
  (lab.root / "a.job.json").write(json.encode(request)?)?
  let ran = run_program(lab, [applet.current_exe()?.display(), f"{lab.checkout}/tools/subagent-bridge/src/pi_host.xsh", f"{lab.root}/a.job.json"], changes:)?
  let result = json.read(lab.root / "a.result.json") ?? { |_| return Err(xsh_test.TestError.Failed(f"no result: {ran.err}")) }
  Ok(Turn(code: ran.code, result:))
}

proc ends(label: Str, ran: Turn, state: Str, detail: Str) -> Result[Unit, Error] {
  xsh_test.same(f"{label}: {json.encode(ran.result)?}", at(ran.result, ["state"]), state)?
  let shown = if state == "succeeded" { at(ran.result, ["text"]) } else { at(ran.result, ["error"]) }
  xsh_test.has(label, shown, detail)
}

const BEGIN = r"""ready
begin_run
printf '%s\n' "$dispatched" >"$here/dispatched"
"""
const DONE = BEGIN + r"""admit
finish true '"proof"' null
"""

proc fresh() -> Result[Unit, Error] {
  let lab = new_lab("fresh")?
  let ran = turn(lab, DONE)?
  ends("the turn", ran, "succeeded", "proof")?
  xsh_test.same_int("the exit", ran.code, 0)?
  xsh_test.same("the native identity", at(ran.result, ["runId"]) + " " + at(ran.result, ["sessionFile"]), f"run-1 {lab.sessions}/one.jsonl")?
  let setup = json.read(lab.root / "setup")?
  let named = [at(setup, [name]) for name in ["version", "provider", "model", "thinking", "cwd", "sessionDir", "priorSessionFile", "modelsPath", "auth"]].join(" ")
  xsh_test.same("the setup", named, f"1 opencode-go {GO} high {lab.work} {lab.sessions} null null null")?
  for index in range(3) {
    let extension = fp"{at(setup, ["childExtensions", index, "path"])}"
    xsh_test.expect((source / extension.display()[lab.checkout.display().byte_len() + 1..]).exists()?, f"{extension} does not exist")?
  }
  let params = json.get(json.read(lab.root / "dispatched")?, ["params"], null)
  xsh_test.same("the dispatch", json.encode(params)?, json.encode({
    agent: "worker", task: "do work", async: true, cwd: lab.work.display(), worktree: false, model: f"opencode-go/{GO}:high",
    options: {agentScope: "user"}, timeoutMs: DEADLINE,
  })?)?
  xsh_test.same("the admission", at(json.read(lab.root / "a.admission.json")?, ["runId"]), "run-1")?
  for name in ["a.result.json", "a.admission.json"] { xsh_test.same_int(name, fs.stat(lab.root / name)?.mode.bit_and(0o777), 0o600)? }
  xsh_test.same("the scout", at(json.read(lab.root / "dispatched")?, ["params", "agent"]), "worker")?
  let _ = turn(lab, DONE, job: {model: pin(variant: "low"), readOnly: true})?
  xsh_test.same("a read-only turn", at(json.read(lab.root / "dispatched")?, ["params", "agent"]), "scout")
}

proc corrected() -> Result[Unit, Error] {
  let lab = new_lab("corrected")?
  (lab.root / ".pi/agent/settings.json").write("{}")?
  let ran = turn(lab, DONE, job: {priorSessionFile: "/old/one.jsonl", priorRunId: "old-run", prompt: "fix it"})?
  ends("the correction", ran, "succeeded", "proof")?
  xsh_test.same("the session", at(json.read(lab.root / "setup")?, ["priorSessionFile"]), "/old/one.jsonl")?
  let dispatched = json.read(lab.root / "dispatched")?
  xsh_test.same("the call", at(dispatched, ["method"]) + " " + at(dispatched, ["params"]), r"""resume {"id":"old-run","message":"fix it","timeoutMs":14400000}""")
}

proc gateway() -> Result[Unit, Error] {
  let lab = new_lab("gateway")?
  let changes: Map[Str] = {VERCEL_TOKEN_PASS_API_KEY: "token-pass-fixture"}
  let ran = turn(lab, DONE, job: {model: pin("vercel-ai-gateway", CHECKPOINT, "max")}, changes:)?
  ends("the turn", ran, "succeeded", "proof")?
  let setup = json.read(lab.root / "setup")?
  xsh_test.same("the credential", at(setup, ["auth", "origin"]) + " " + at(setup, ["auth", "variable"]), "https://ai-gateway.vercel.sh VERCEL_TOKEN_PASS_API_KEY")?
  xsh_test.same("the agent", at(json.read(lab.root / "dispatched")?, ["params", "agent"]), "token-pass-expert")?
  for name in ["setup", "dispatched", "a.result.json"] { xsh_test.lacks(name, (lab.root / name).read_text()?, "token-pass-fixture")? }
  bridge_pi.logins(lab.root, {"vercel-ai-gateway": "metered-fixture"})?
  ends("another login", turn(lab, DONE, job: {model: pin("vercel-ai-gateway", CHECKPOINT, "max"), priorRunId: "old"}, changes:)?, "failed", "credential or endpoint")
}

proc refused() -> Result[Unit, Error] {
  let lab = new_lab("refused")?
  let gate = pin("vercel-ai-gateway", CHECKPOINT, "max")
  let refusals = [
    Refusal(label: "a parent with native agents", model: pin(), read_only: false, changes: {DEVIN_SESSION_ID: "x"}, reason: "Devin sessions cannot use subagent-bridge"),
    Refusal(label: "native delegation", model: pin(), read_only: false, changes: {USR_DELEGATION: "native"}, reason: "USR_DELEGATION=native"),
    Refusal(label: "another provider", model: pin("devin", "swe-2.1", "max"), read_only: false, changes: {}, reason: "Unapproved Pi provider"),
    Refusal(label: "another effort", model: pin(variant: "xhigh"), read_only: false, changes: {}, reason: "Unapproved Pi tier"),
    Refusal(label: "another model", model: pin(id: "deepseek-v4.1-pro"), read_only: false, changes: {}, reason: "Unapproved Pi tier"),
    Refusal(label: "a writer as a scout", model: pin(), read_only: true, changes: {}, reason: "Unapproved Pi tier"),
    Refusal(label: "no gateway key", model: gate, read_only: false, changes: {AI_GATEWAY_API_KEY: "metered"}, reason: "Token Pass credentials unavailable"),
    Refusal(label: "no OpenRouter key", model: pin("openrouter", CHECKPOINT, "max"), read_only: false, changes: {}, reason: "OpenRouter credentials are not configured"),
  ]
  for each in refusals {
    let ran = turn(lab, DONE, job: {model: each.model, readOnly: each.read_only}, changes: each.changes)?
    ends(each.label, ran, "failed", each.reason)?
    xsh_test.expect(ran.code == 1 and !(lab.root / "setup").exists()?, f"{each.label}: Node started")?
  }
  let agent = lab.root / ".pi/agent/agents/worker.md"
  let approved = agent.read_text()?
  agent.write(approved.replace("model: opencode-go", with: "model: openrouter"))?
  ends("a changed agent", turn(lab, DONE)?, "failed", "Unapproved Pi tier profile for worker")?
  agent.write(approved)?
  let switches = lab.checkout / "harnesses.json"
  for name in ["opencode-go", "subagent-bridge"] {
    let saved = json.read(switches)?
    switches.write(json.encode(json.set(saved, [name], false)?)?)?
    ends(name, turn(lab, DONE)?, "failed", "is disabled in harnesses.json")?
    switches.write(json.encode(saved)?)?
  }
  xsh_test.expect(!(lab.root / "setup").exists()?, "Node started")?
  (lab.root / "off.json").write(json.encode(json.set(json.read(switches)?, ["opencode-go"], false)?)?)?
  let late = f"ready\ntake\ncp '{lab.root}/off.json' '{switches}'\nanswer " + r"""'{"version":1}'
take
printf '%s\n' "$line" >"$here/dispatched"
"""
  ends("a provider switched off while Node started", turn(lab, late)?, "failed", "is disabled in harnesses.json")?
  xsh_test.expect(!(lab.root / "dispatched").exists()?, "the run was dispatched")
}

const FILES = r"""mkdir -p "$here/sessions/subagent-artifacts"
printf '{"runId":"run-1","exitCode":0,"usage":{"input":7}}' >"$here/sessions/subagent-artifacts/run-1_worker_meta.json"
printf 'proof in files' >"$here/sessions/subagent-artifacts/run-1_worker_output.md"
"""

proc endings() -> Result[Unit, Error] {
  let lab = new_lab("endings")?
  ends("another run's event", turn(lab, BEGIN + r"""admit
printf '{"type":"complete","event":{"runId":"run-2","success":true,"results":[{"success":true,"output":"other"}]}}\n'
finish true '"proof"' null
""")?, "succeeded", "proof")?
  ends("a status", turn(lab, BEGIN + r"""admit
take
answer '{"details":{"state":"succeeded","results":[{"success":true,"output":"proof by status"}]}}'
""")?, "succeeded", "proof by status")?
  ends("the other form of a status", turn(lab, BEGIN + r"""admit
take
refuse "unknown id"
take
case $line in *'"runId":"run-1"'*) answer '{"details":{"state":"failed","error":"quota"}}' ;; esac
""")?, "failed", "quota")?
  ends("a refused dispatch", turn(lab, BEGIN + r"""refuse "agent not found"
""")?, "unknown_or_interrupted", "rejected spawn: agent not found")?
  ends("an unsafe identity", turn(lab, BEGIN + r"""answer '{"details":{"asyncId":"../escape"}}'
""")?, "unknown_or_interrupted", "identity")?
  let ran = turn(lab, BEGIN + "admit\n" + FILES)?
  ends("files alone", ran, "succeeded", "proof in files")?
  let both = turn(lab, DONE)?
  ends("an event beside files", both, "succeeded", "proof")?
  xsh_test.same("the usage of the files", at(both.result, ["usage", "input"]), "7")
}

proc ended() -> Result[Unit, Error] {
  let lab = new_lab("ended")?
  let early = turn(lab, r"""printf '{"type":"error","message":"model unavailable"}\n'
exit 1
""")?
  ends("an error before the session", early, "failed", "model unavailable")?
  xsh_test.same_int("the exit", early.code, 1)?
  ends("a silent end", turn(lab, "exit 1\n")?, "failed", "ended before the run did")?
  let old = lab.sessions / "subagent-artifacts"
  old.mkdir()?
  (old / "old_worker_meta.json").write(r"""{"runId":"old","exitCode":0}""")?
  (old / "old_worker_output.md").write("old proof")?
  let lost = turn(lab, BEGIN + "admit\nexit 1\n")?
  ends("an end during the run", lost, "unknown_or_interrupted", "ended before the run did")?
  xsh_test.same("the identity and text", at(lost.result, ["runId"]) + " " + at(lost.result, ["text"]), "run-1 null")?
  ends("an end after the run", turn(lab, BEGIN + "admit\n" + FILES + "exit 1\n")?, "succeeded", "proof in files")?
  ends("a process that only falls silent", turn(lab, "echo $$ >\"$here/pid\"\nexec sleep 60 >&-\n")?, "failed", "ended before the run did")?
  let pid = (lab.root / "pid").read_text()?.trim()
  xsh_test.expect(process.run(process.command_argv("kill", ["kill", "-0", pid]))?.exit_code()? != 0, "Node was left running")
}

proc steers() -> Result[Unit, Error] {
  let lab = new_lab("steers")?
  (lab.root / "a.steer").write(r"""{"id":"one","message":"first"}
not json
{"id":"two","message":"second"}
{"id":"three","message":"unfinished"}""")?
  let ran = turn(lab, BEGIN + r"""admit
take_steer
printf '%s\n' "$line" >"$here/steered"
answer '{"delivery":"now"}'
take_steer
refuse "no live run"
sleep 1
finish true '"proof"' null
""")?
  ends("the turn", ran, "succeeded", "proof")?
  xsh_test.same("the steer", at(json.read(lab.root / "steered")?, ["params"]), r"""{"id":"run-1","message":"first"}""")?
  let receipts = (lab.root / "a.receipts").read_text()?.trim().lines()
  xsh_test.same("the receipts", receipts.join(" "), r"""{"data":{"delivery":"now"},"id":"one","ok":true} {"error":"no live run","id":"two","ok":false}""")
}

proc long() -> Result[Unit, Error] {
  let lab = new_lab("long")?
  let ran = turn(lab, BEGIN + r"""admit
printf '{"type":"complete","event":{"runId":"other","text":"'
head -c 400000 /dev/zero | tr '\0' x
printf '"}}\n'
finish true '"proof"' null
""", job: {prompt: "word ".repeat(60000)?})?
  ends("the turn", ran, "succeeded", "proof")?
  xsh_test.same_int("the task", at(json.read(lab.root / "dispatched")?, ["params", "task"]).byte_len(), 300000)
}

proc asks(lab: Lab, agent: Str, question: Any) -> Result[xsh_test.Run, Error] {
  run_program(lab, [bridge_checkout.launcher(lab.checkout), "pi-child-guard"], changes: xsh_test.single("USR_BRIDGE_PI_AGENT", agent), input: json.encode(question)?)
}

proc verdict(lab: Lab, agent: Str, input: Any, tool: Str = "subagent") -> Result[Str, Error] {
  let ran = asks(lab, agent, {event: "call", tool, input})?
  xsh_test.same_int(f"{agent}: {ran.err}", ran.code, 0)?
  Ok(at(json.decode(ran.out)?, ["reason"]))
}

pure start(agent: Str, changes: Map[Any] = {}) -> Map[Any] {
  var request: Map[Any] = {agent, task: "Read files", options: {agentScope: "user"}}
  for {key, value} in changes { request[key] = value }
  request
}

proc lattice() -> Result[Unit, Error] {
  let lab = new_lab("lattice")?
  let children: Map[Str] = {
    scout: "scout", mechanic: "scout mechanic", worker: "scout mechanic worker", expert: "scout mechanic worker expert",
    "openrouter-worker": "scout mechanic openrouter-worker", "token-pass-mechanic": "token-pass-scout token-pass-mechanic",
  }
  for {key: agent, value: allowed} in children {
    let ran = asks(lab, agent, {event: "session"})?
    xsh_test.same(f"the children of {agent}", ran.out.trim(), json.encode({allowedAgents: allowed.split(" ")})?)?
  }
  let allowed_calls: List[Any] = [start("scout"), start("worker"), {action: "status", id: "a"}, {action: "resume", id: "a"}, start("scout", {async: true})]
  for allowed in allowed_calls {
    xsh_test.same(json.encode(allowed)?, verdict(lab, "worker", allowed)?, "null")?
  }
  xsh_test.same("another tool", verdict(lab, "worker", {path: "README"}, tool: "read")?, "null")?
  xsh_test.has("a workflow script", verdict(lab, "worker", {agent: "worker"}, tool: "subagent_launch")?, "Nested workflow scripts")?
  let refusals: List[List[Any]] = [
    [start("expert"), "Tier worker cannot delegate to expert"], [start("god"), "cannot delegate to god"], [start("openrouter-worker"), "cannot delegate"],
    [{agent: "worker", task: "x"}, "options.agentScope=user"], [start("worker", {options: {agentScope: "project"}}), "options.agentScope=user"],
    [start("worker", {options: {agentScope: "user", model: "other"}}), "options.agentScope=user"], [start("worker", {task: ""}), "nonempty task"],
    [start("worker", {other: 1}), "accepts only"],
    [{action: "create"}, "only read/control actions"], [{action: "status", id: "a", task: "x"}, "only read/control actions"], [{action: null}, "only read/control actions"],
    ["text", "Malformed"], [null, "Malformed"], [[], "Malformed"],
  ]
  for each in refusals { xsh_test.has(json.encode(each[0])?[..80], verdict(lab, "worker", each[0])?, each[1].require(Str)?)? }
  for name in ["model", "cwd", "worktree", "tools", "skills", "runner", "machine", "script", "workflow", "tasks", "chain", "parallel", "count", "commands", "extensions"] {
    xsh_test.has(name, verdict(lab, "worker", json.set(start("worker"), [name], true)?)?, "cannot override")?
  }
  bridge_checkout.set_bridge(lab.checkout, false)?
  let blocked_calls: List[Any] = [start("scout"), {action: "resume", id: "a"}, {action: "steer", id: "a", message: "x"}]
  for blocked in blocked_calls {
    xsh_test.has("a bridge that is off", verdict(lab, "worker", blocked)?, "subagent-bridge is disabled")?
  }
  xsh_test.same("stopping while it is off", verdict(lab, "worker", {action: "stop", id: "a"})?, "null")?
  xsh_test.same("the children while it is off", asks(lab, "worker", {event: "session"})?.out.trim(), r"""{"allowedAgents":[]}""")?
  bridge_checkout.set_bridge(lab.checkout, true)?
  let switches = lab.checkout / "harnesses.json"
  switches.write(json.encode(json.set(json.read(switches)?, ["opencode-go"], false)?)?)?
  xsh_test.has("a provider that is off", verdict(lab, "worker", start("scout"))?, "disabled in harnesses.json")?
  xsh_test.has("its running child", verdict(lab, "worker", {action: "resume", id: "a"})?, "disabled in harnesses.json")
}

proc unnamed() -> Result[Unit, Error] {
  let lab = new_lab("unnamed")?
  for agent in ["", "god", "devin-worker", "openrouter-", "token-pass-god"] {
    xsh_test.same_int(f"the agent '{agent}'", asks(lab, agent, {event: "session"})?.code, 1)?
  }
  xsh_test.same_int("another event", asks(lab, "worker", {event: "x"})?.code, 1)?
  (lab.checkout / "harnesses.json").write("{}")?
  xsh_test.same_int("damaged switches", asks(lab, "worker", {event: "session"})?.code, 1)
}

proc checked(lab: Lab, needed: Str = "opencode-go") -> Result[Str, Error] {
  probe(lab, ["check", f"{lab.root}/.pi/agent", f"{lab.checkout}/harnesses.json", needed])
}

proc direct_profiles() -> Result[Unit, Error] {
  let lab = new_lab("direct")?
  let switches = lab.checkout / "harnesses.json"
  let dir = lab.root / "profile"
  let base = ["direct", dir.display(), switches.display()]
  switches.write(json.encode(json.set(json.read(switches)?, ["pi-codex-api"], false)?)?)?
  xsh_test.has("switch off", probe(lab, [@base, "worker"])?, "disabled")?
  switches.write(json.encode(json.set(json.read(switches)?, ["pi-codex-api"], true)?)?)?
  xsh_test.has("god", probe(lab, [@base, "god"])?, "Unapproved")?
  xsh_test.expect(!dir.exists()?, "refused jobs left a profile")?
  let pins = [
    ["openai", "gpt-6-luna", "medium", "read"], ["openai", "gpt-6-luna", "high", "write"],
    ["openai", "gpt-6.1-terra", "high", "write"], ["openai", "gpt-6.3-astra", "medium", "write"],
    ["openai", "gpt-6.3-astra", "high", "write"], ["openai", "gpt-6-luna", "medium", "write"],
    ["openai", "gpt-6.2-astra", "medium", "write"], ["openai", "gpt-6.1-terra", "high", "read"],
  ]
  xsh_test.same("direct tier lookup", probe(lab, ["tiers"], pins)?, r"""["scout","mechanic","worker","expert",null,null,null,null]""")?
  let tiers = ["scout", "mechanic", "worker", "expert"]
  for index in range(tiers.len()) {
    let tier = tiers[index]
    let name = f"pi-codex-api-{tier}"
    let directory = lab.root / tier
    let words = ["direct", directory.display(), switches.display(), tier]
    xsh_test.same(tier, probe(lab, words)?, "created")?
    xsh_test.expect(probe(lab, words)? != "created", "existing profile was accepted")?
    let agent = (directory / "agents" / f"{name}.md").read_text()?
    let profile = yaml.decode(agent.split("---")[1])?
    let settings = json.read(directory / "settings.json")?
    let model = f"openai/{pins[index][1]}"
    xsh_test.same(name, at(profile, ["model"]), model)?
    xsh_test.same(name, at(profile, ["thinking"]), pins[index][2])?
    xsh_test.same(name, at(profile, ["allowNestedSubagents"]), "false")?
    xsh_test.same(name, at(profile, ["tools"]), if index == 0 { r"""["read","grep","find","ls"]""" } else { r"""["read","bash","edit","write","grep","find","ls"]""" })?
    xsh_test.has(name, agent, "\nallowedAgents:\n---\n")?
    xsh_test.same(name, at(settings, ["subagents", "modelScope", "allow"]), json.encode([model])?)?
    xsh_test.same(name, at(settings, ["compaction", "reserveTokens"]), "122000")?
    xsh_test.same(name, at(settings, ["subagents", "agentOverrides", name, "thinking"]), pins[index][2])?
    xsh_test.expect(!(directory / "auth.json").exists()? and !(directory / "models.json").exists()?, "private profile copied credentials or model overrides")?
  }
  Ok()
}

proc changed() -> Result[Unit, Error] {
  let lab = new_lab("changed")?
  for provider in ["opencode-go", "openrouter", "vercel-ai-gateway"] { xsh_test.same(provider, checked(lab, needed: provider)?, "approved")? }
  let agent = lab.root / ".pi/agent/agents/openrouter-scout.md"
  let approved = agent.read_text()?
  let edits = [
    ["maxSubagentDepth: 2", "maxSubagentDepth: 3", "Unapproved"], ["allowedAgents:", "allowedAgents:\n  - god", "allowlist"],
    ["tools:", "tools:\n  - unrestricted_shell", "allowlist"], ["thinking: off", "thinking: low", "Unapproved"], ["timeoutMs: 14400000\n", "", "Unapproved"],
    ["allowNestedSubagents: true", "allowNestedSubagents: false", "Unapproved"], ["name: openrouter-scout", "name: scout", "Unapproved"],
    ["tools:", "extensions: [x]\ntools:", "Unapproved Pi agent profile setting"], ["thinking: off", "thinking: off\nthinking: off", "Invalid Pi agent YAML"],
    ["---\n", "", "frontmatter"],
  ]
  for each in edits {
    agent.write(approved.replace(each[0], with: each[1]))?
    xsh_test.has(each[1], checked(lab)?, each[2])?
  }
  agent.write(approved)?
  let settings = lab.root / ".pi/agent/settings.json"
  let original = json.read(settings)?
  let scope = ["subagents", "modelScope"]
  let places: List[List[Any]] = [
    [[@scope, "allow"], ["openrouter/other"], "allowlist"], [[@scope, "strict"], false, "must be enforced"], [[@scope, "agents", "worker", "allow"], [], "allowlist"],
    [["subagents", "agentOverrides", "worker", "thinking"], "max", "Unapproved Pi model override"],
    [["subagents", "agentOverrides", "god"], {model: "x"}, "Unapproved additional"],
  ]
  for each in places {
    settings.write(json.encode(json.set(original, each[0].require(List[Any])?, each[1])?)?)?
    xsh_test.has(json.encode(each[0])?, checked(lab)?, each[2].require(Str)?)?
  }
  settings.write(json.encode(original)?)?
  (lab.root / ".pi/agent/extensions/subagent/config.json").write(r"""{"maxSubagentDepth":3}""")?
  xsh_test.has("a greater depth", checked(lab)?, "must be enforced")?
  let pins = [["opencode-go", GO, "high", "write"], ["opencode-go", GO, "low", "read"], ["opencode-go", GO, "low", "write"], ["opencode-go", GO, "max", "write"],
              ["openrouter", CHECKPOINT, "off", "read"], ["openrouter", CHECKPOINT, "medium", "write"], ["openrouter", CHECKPOINT + ":free", "max", "write"],
              ["vercel-ai-gateway", CHECKPOINT, "low", "write"], ["vercel-ai-gateway", CHECKPOINT, "low", "read"], ["devin", "swe-2.1", "max", "write"]]
  xsh_test.same("the tiers", probe(lab, ["tiers"], pins)?, r"""["worker","scout",null,"expert","scout",null,null,"mechanic",null,null]""")
}

proc switched() -> Result[Unit, Error] {
  let lab = new_lab("switched")?
  let switches = lab.checkout / "harnesses.json"
  let all = json.read(switches)?
  switches.write(json.encode(json.set(all, ["openrouter"], false)?)?)?
  xsh_test.has("agents of a provider that went off", checked(lab)?, "allowlist")?
  bridge_pi.project(source, lab.checkout, lab.root)?
  xsh_test.same("without them", checked(lab)?, "approved")?
  switches.write(json.encode(all)?)?
  xsh_test.same("a host without them yet", checked(lab)?, "approved")?
  xsh_test.has("which needs them now", checked(lab, needed: "openrouter")?, "are not synced")?
  let settings = lab.root / ".pi/agent/settings.json"
  let current = json.read(settings)?
  let allow = json.get(current, ["subagents", "modelScope", "allow"], null).require(List[Str])?
  settings.write(json.encode(json.set(current, ["subagents", "modelScope", "allow"], [@allow, f"openrouter/{CHECKPOINT}"])?)?)?
  xsh_test.has("a partial sync", checked(lab)?, "Unapproved Pi model override")
}

pure shown(outcomes: Any) -> Result[Str, Error] {
  Ok([f"{records_text(each, "state")}:{records_text(each, "error")}" for each in outcomes.require(List[Any])?].join(" | "))
}

pure records_text(value: Any, name: Str) -> Str {
  json.get(value, [name], null).require(Str) ?? "-"
}

proc outcomes() -> Result[Unit, Error] {
  let lab = new_lab("outcomes")?
  let usage = {input: 11, output: 7, cost: 0.4}
  let events: List[Any] = [
    {success: true, results: [{success: true, output: "test: exit 0", usage}]}, {success: true, summary: "good", results: [{success: true}]},
    {success: true, results: [{success: true, output: "a"}, {success: true, output: "b"}]}, {success: false, results: [{success: false, error: "quota"}]},
    {state: "stopped", results: [{stopped: true}]}, {success: false, summary: "quota", results: [{success: false}]},
    {timedOut: true, success: false, results: [{success: false, output: "half"}]}, {success: false, results: [{success: false, error: "Subagent timed out after 4ms."}]},
    {success: true, results: [{success: true, output: "x"}], totalTokens: {input: 300, output: 150, total: 450}, totalCost: {inputTokens: 300, costUsd: 0.25}},
  ]
  let found = json.decode(probe(lab, ["events"], events)?)?
  xsh_test.same("the events", shown(found)?, [
    "succeeded:-", "failed:Native subagent completed without a proof record", "failed:Native subagent failed", "failed:quota", "cancelled:Native subagent stopped",
    "failed:Native subagent failed", "timed_out:Subagent timed out after the run deadline", "timed_out:Subagent timed out after 4ms.", "succeeded:-",
  ].join(" | "))?
  xsh_test.same("a direct usage", at(found, [0, "usage"]), json.encode(usage)?)?
  xsh_test.same("a summed usage", at(found, [8, "usage"]), r"""{"cost":0.25,"input":300,"output":150,"totalTokens":450}""")?
  xsh_test.same("the text of a late run", at(found, [6, "text"]), "half")?
  let statuses: List[Any] = [
    {details: {state: "running"}}, {details: {state: "succeeded", results: [{success: true, output: "proof", usage}]}}, {state: "completed", text: "proof"},
    {details: {state: "succeeded", results: [{success: false}]}}, {details: {state: "canceled"}}, {details: {state: "failed", timedOut: true}}, {details: {state: "error", error: "x"}},
  ]
  let answers = json.decode(probe(lab, ["statuses"], statuses)?)?
  xsh_test.same("the answers", shown(answers)?, [
    "-:-", "succeeded:-", "succeeded:-", "failed:Native subagent failed", "cancelled:Native subagent stopped", "timed_out:Subagent timed out after the run deadline", "failed:x",
  ].join(" | "))
}

proc files() -> Result[Unit, Error] {
  let lab = new_lab("files")?
  let artifacts = lab.sessions / "subagent-artifacts"
  let running = lab.root / "running"
  for directory in [artifacts, running] { directory.mkdir()? }
  let look = ["files", lab.sessions.display(), running.display(), "run-x"]
  let meta = artifacts / "run-x_worker_meta.json"
  (artifacts / "run-x_worker_output.md").write("half the fix")?
  let cases = [
    [r"""{"runId":"old","exitCode":0}""", "null"], ["not json", "null"], [r"""{"runId":"run-x"}""", "null"], [r"""{"runId":"run-x","exitCode":0}""", "succeeded"],
    [r"""{"runId":"run-x","exitCode":1,"error":"Subagent timed out after 14400000ms."}""", "timed_out"], [r"""{"runId":"run-x","exitCode":1,"error":"429 quota"}""", "failed"],
  ]
  for each in cases {
    meta.write(each[0])?
    xsh_test.has(each[0], probe(lab, look)?, each[1])?
  }
  (running / "status.json").write(r"""{"runId":"run-x","timedOut":true}""")?
  let late = probe(lab, look)?
  xsh_test.has("a late runner", late, "timed_out")?
  xsh_test.has("its text", late, "half the fix")?
  xsh_test.same("no identity", probe(lab, ["files", lab.sessions.display(), "", ""])?, "null")?
  xsh_test.same("an unsafe identity", probe(lab, ["files", lab.sessions.display(), "", "../run-x"])?, "null")
}

proc said(content: List[Any]) -> Result[Str, Error] {
  json.encode({recordType: "message", role: "assistant", message: {content}})
}

proc notes() -> Result[Unit, Error] {
  let lab = new_lab("notes")?
  let artifacts = lab.sessions / "subagent-artifacts"
  artifacts.mkdir()?
  (artifacts / "run-1_worker_transcript.jsonl").write([
    said([{type: "text", text: "dropped " + "x".repeat(6000)?}])?, said([{type: "thinking", thinking: "Finding 1"}, {type: "toolCall", name: "bash"}])?,
    r"""{"recordType":"message","role":"toolResult","text":"tool output"}""", said([{type: "text", text: "Finding 2"}])?, said([])?, "not json",
  ].join("\n"))?
  let failed = turn(lab, BEGIN + "admit\nfinish false '\"nothing\"' '\"quota\"'\n")?
  let text = at(failed.result, ["text"])
  xsh_test.expect(text.starts_with("nothing\n\nPartial work before the run ended (3 assistant turns;"), text)?
  xsh_test.expect(text.ends_with("Finding 1\n\nFinding 2"), text)?
  for word in ["dropped", "tool output"] { xsh_test.lacks("the notes", text, word)? }
  xsh_test.same("a success", at(turn(lab, DONE)?.result, ["text"]), "proof")
}

proc retention() -> Result[Unit, Error] {
  let lab = new_lab("retention")?
  let models = lab.root / ".pi/agent/models.json"
  models.write(json.encode({providers: {anthropic: {models: [{id: "keep-me"}]}, openrouter: {models: [{id: CHECKPOINT, name: "stale"}, {id: "other/model"}]}}})?)?
  let ask = ["models", models.parent().display()]
  let merged = json.decode(probe(lab, ask)?)?
  xsh_test.same("another provider", at(merged, ["providers", "anthropic", "models", 0, "id"]), "keep-me")?
  let entries = json.get(merged, ["providers", "openrouter", "models"], null).require(List[Any])?
  xsh_test.same("the models", [at(entry, ["id"]) for entry in entries].join(" "), f"other/model {CHECKPOINT}")?
  xsh_test.same("the routing", at(entries[1], ["compat", "openRouterRouting"]), json.encode({
    zdr: true, data_collection: "deny", require_parameters: true, allow_fallbacks: false, max_price: {prompt: "0.15", completion: "0.60"},
  })?)?
  xsh_test.same("the efforts", at(entries[1], ["thinkingLevelMap"]), r"""{"high":"high","low":"low","max":"max","medium":null,"minimal":null,"off":"none","xhigh":null}""")?
  models.remove()?
  xsh_test.has("a host without definitions", probe(lab, ask)?, CHECKPOINT)?
  models.write("not json")?
  xsh_test.has("damaged definitions", probe(lab, ask)?, "admission refused")
}

proc run_case(name: Str) -> Result[Unit, Error] {
  match name {
    "a-new-turn-carries-its-pin" => fresh()
    "a-correction-continues-the-native-run" => corrected()
    "the-gateway-turn-names-its-only-credential" => gateway()
    "a-refused-turn-starts-no-node" => refused()
    "a-run-ends-by-event-status-or-files" => endings()
    "an-ended-sdk-process-leaves-the-truth" => ended()
    "steers-are-passed-on-once" => steers()
    "long-messages-do-not-block" => long()
    "a-guard-keeps-the-tier-lattice" => lattice()
    "a-guard-without-its-agent-fails" => unnamed()
    "direct-api-profiles-are-private-leaves" => direct_profiles()
    "changed-agents-are-refused" => changed()
    "providers-that-are-off-have-no-agents" => switched()
    "outcomes-need-one-proven-child" => outcomes()
    "files-of-a-run-count-only-for-it" => files()
    "a-failed-run-keeps-its-last-notes" => notes()
    "openrouter-models-forbid-retention" => retention()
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
