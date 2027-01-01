##! The bridge's Pi worker on the installed Pi SDK and pi-subagents. A loopback server stands in for the model, so it needs no login or network.

use api_job
use bridge_checkout
use codex_cases
use bridge_pi
use pi_access
use pi_profile
use policy_data as data
use process_table
use sdk_cases
use sdk_host
use xsh_test

type Setup = {provider: Str, model: Str, thinking: Str, models: Path?, variable: Str}

const GO = "deepseek-v4.1-flash"
const CHECKPOINT = "deepseek/deepseek-v4.1-flash-1214"
const PROOF = "proof\nACCEPTANCE: met"
const LIMIT = 120
const REJECTIONS: Map[Str] = {rejected: "429 Too Many Requests", revoked: "401 Unauthorized", forbidden: "403 Forbidden", exhausted: "429 in the stream"}
const REFUSED = r"""data: {"type":"error","error":{"type":"insufficient_quota","message":"You have no credits remaining."}}""" + "\n\n"

let source = fp"{args[0]}"
let runtime = sdk_cases.runtime_for(source, if args.len() > 1 { args[1] } else { "" })?
let scratch = fs.tempdir()?
defer { scratch.close()? }
let root = scratch.host_path()?.resolve()?
let checkout = root / "checkout"
let programs = checkout / "tools/subagent-bridge/src"
let agent = root / ".pi/agent"

proc variables() -> Result[Map[Bytes], Error] {
  var given = {[entry.name.utf8()?]: entry.value for entry in env.entries()? if entry.name.utf8()? not in bridge_checkout.MARKERS}
  let changes: Map[Str] = {
    HOME: root.display(), PI_CODING_AGENT_DIR: agent.display(), PI_OFFLINE: "1", PI_SKIP_VERSION_CHECK: "1", PI_SUBAGENT_MAX_DEPTH: "2",
    OPENCODE_API_KEY: "fixture-only", OPENROUTER_API_KEY: "sk-or-v1-fixture", AI_GATEWAY_API_KEY: "token-pass-fixture", VERCEL_TOKEN_PASS_API_KEY: "token-pass-fixture",
    OTHER_KEY: "another-fixture", NODE_OPTIONS: f"--import {source}/tools/pi/loopback-only.mjs", XSH_MODULE_PATH: f"{programs}:{checkout}/tools/policy:{checkout}/tools/api-launchers",
    SYNC_XSH_CACHE: env.get("SYNC_XSH_CACHE") ?? f"{env.get("XDG_CACHE_HOME") ?? f"{env.get("HOME")?}/.cache"}/usr-xsh",
  }
  for {key, value} in changes { given[key] = bytes.from_text(value) }
  Ok(given)
}

# What the SDK process says about a session with this pin before its input ends.
proc opened(setup: Setup) -> Result[Str, Error] {
  let auth: Any = if setup.variable == "" { null } else { {origin: "https://ai-gateway.vercel.sh", variable: setup.variable} }
  let line = json.encode({
    version: 1, cwd: root.display(), sessionDir: f"{root}/sessions", priorSessionFile: null, provider: setup.provider, model: setup.model, thinking: setup.thinking,
    modelsPath: setup.models?.display(), auth,
    childExtensions: [{id: "guard", path: f"{programs}/child-guard.mjs"}],
  })?
  let ran = process.capture(process.command_argv("node", ["node", f"{programs}/sdk-worker.mjs"], env: variables()?, env_clear: true, stdin: bytes.from_text(line + "\n"), timeout: 60s))?
  let said = json.decode(ran.stdout.utf8()?.lines()[-1])?
  let kind = json.get(said, ["type"], null).require(Str)?
  if kind == "error" { json.get(said, ["message"], null).require(Str) } else { Ok(kind) }
}

proc pins_are_served() -> Result[Unit, Error] {
  let models = pi_access.write_openrouter_models(agent, root)?
  let setups = [
    [Setup(provider: "opencode-go", model: GO, thinking:, models: null, variable: "") for thinking in ["low", "high", "max"]],
    [Setup(provider: "openrouter", model: CHECKPOINT, thinking:, models:, variable: "") for thinking in ["off", "low", "high", "max"]],
    [Setup(provider: "vercel-ai-gateway", model: CHECKPOINT, thinking:, models: null, variable: "AI_GATEWAY_API_KEY") for thinking in ["off", "low", "high", "max"]],
  ]
  for setup in [each for group in setups for each in group] { xsh_test.same(f"{setup.provider} at {setup.thinking}", opened(setup)?, "ready")? }
  let gateway = Setup(provider: "vercel-ai-gateway", model: CHECKPOINT, thinking: "max", models: null, variable: "OTHER_KEY")
  xsh_test.has("another credential", opened(gateway)?, "another credential or endpoint")?
  xsh_test.has("an effort the model lacks", opened({...gateway, thinking: "medium", variable: ""})?, "changed or clamped")?
  xsh_test.has("a model Pi lacks", opened({...gateway, model: "deepseek/none"})?, "unavailable")
}

pure text_of(request: sdk_host.Request) -> Str {
  json.encode(json.get(request.body, ["messages"], null)) ?? ""
}

# The next request that the worker's model gets. The worker is a grandchild of the host, which may fail before it.
proc asked(host: sdk_host.Host, result: Path) -> Result[sdk_host.Request, Error] {
  let limit = time.now() + LIMIT * 1000
  while time.now() < limit {
    if let request = sdk_host.asked(host)? { return Ok(request) }
    if result.exists()? { return Err(xsh_test.TestError.Failed(f"the run ended early: {result.read_text()?} {host.log.read_text()?}")) }
  }
  Err(xsh_test.TestError.Failed(f"the model was not asked: {host.log.read_text()?}"))
}

proc a_worker_runs() -> Result[Unit, Error] {
  let listener = net.listen("127.0.0.1", 0)?
  defer { listener.close()? }
  let work = root / "work"
  work.mkdir()?
  (work / "note").write("a noted line\n")?
  let models = json.set(json.read(agent / "models.json")?, ["providers", "opencode-go"], {
    baseUrl: f"http://127.0.0.1:{listener.port}/v1", api: "openai-completions", apiKey: "fixture-only",
    models: [{id: GO, name: "Fixture", reasoning: true, contextWindow: 64000, maxTokens: 4096, input: ["text"], thinkingLevelMap: {high: "high"}}],
  })?
  (agent / "models.json").write(json.encode(models)?)?
  let stem = f"{root}/run"
  let steers = fp"{stem}.steer"
  let result = fp"{stem}.result.json"
  steers.write("")?
  let job = {
    cwd: work.display(), model: {providerID: "opencode-go", id: GO, variant: "high"}, readOnly: false, prompt: "FIXTURE TASK", sessionDir: f"{root}/sessions",
    resultPath: result.display(), controlPath: steers.display(), receiptPath: f"{stem}.receipts",
  }
  (fp"{stem}.job.json").write(json.encode(job)?)?
  let argv = [applet.current_exe()?.display(), f"{programs}/pi_host.xsh", f"{stem}.job.json"]
  let child = spawn process.command_argv(argv[0], argv, cwd: work, env: variables()?, env_clear: true, stdin: p"/dev/null", stdout: root / "host.out", stderr: root / "host.log")?
  defer { let _ = child.cancel() }
  let host = sdk_host.Host(child:, input: -1, output: -1, listener:, log: root / "host.log")
  let first = asked(host, result)?
  xsh_test.has("the task", text_of(first), "FIXTURE TASK")?
  let tools = [json.get(tool, ["function", "name"], null).require(Str)? for tool in json.get(first.body, ["tools"], null).require(List[Any])?]
  xsh_test.same("the tools", (tools |> sort()).join(" "), "bash contact_supervisor edit find grep ls read subagent subagent_supervisor write")?
  sdk_host.answer(first, sdk_host.Step(calls: [sdk_host.Call(name: "subagent", args: {agent: "expert", task: "escalate", options: {agentScope: "user"}})], text: ""), 1)?
  let second = asked(host, result)?
  xsh_test.has("the guard", text_of(second), "Tier worker cannot delegate to expert")?
  steers.write(json.encode({id: "steer-1", message: "LOOK HERE"})? + "\n")?
  for _ in range(LIMIT * 10) {
    break when (fp"{stem}.receipts").exists()?
    time.sleep(100ms)?
  }
  let receipt = json.read(fp"{stem}.receipts")?
  xsh_test.expect(json.get(receipt, ["ok"], null) == true and json.get(receipt, ["id"], null) == "steer-1", json.encode(receipt)?)?
  sdk_host.answer(second, sdk_host.Step(calls: [sdk_host.Call(name: "read", args: {path: "note"})], text: ""), 2)?
  let third = asked(host, result)?
  xsh_test.has("the file", text_of(third), "a noted line")?
  xsh_test.has("the steer", text_of(third), "LOOK HERE")?
  sdk_host.answer(third, sdk_host.Step(calls: [], text: PROOF), 3)?
  let ended = process.wait_timeout([child], 60s)?
  xsh_test.expect(ended != null, "the host did not end")?
  let said = json.read(result)?
  let shown = [json.get(said, [name], null).require(Str) ?? "null" for name in ["state", "error", "text"]].join(" ")
  xsh_test.same(f"the result: {(root / "host.log").read_text()?}", shown, f"succeeded null {PROOF}")?
  let later = f"{root}/later"
  let resumed = fp"{later}.result.json"
  (fp"{later}.steer").write("")?
  (fp"{later}.job.json").write(json.encode({
    ...job, prompt: "FIXTURE CORRECTION", resultPath: resumed.display(), controlPath: f"{later}.steer", receiptPath: f"{later}.receipts",
    priorSessionFile: json.get(said, ["sessionFile"], null), priorRunId: json.get(said, ["runId"], null),
  })?)?
  let again = [argv[0], argv[1], f"{later}.job.json"]
  let second_child = spawn process.command_argv(again[0], again, cwd: work, env: variables()?, env_clear: true, stdin: p"/dev/null", stdout: root / "later.out", stderr: root / "later.log")?
  defer { let _ = second_child.cancel() }
  let fourth = asked(sdk_host.Host(child: second_child, input: -1, output: -1, listener:, log: root / "later.log"), resumed)?
  xsh_test.has("the correction", text_of(fourth), "FIXTURE CORRECTION")?
  xsh_test.has("the earlier turn", text_of(fourth), "a noted line")?
  sdk_host.answer(fourth, sdk_host.Step(calls: [], text: PROOF), 4)?
  xsh_test.expect(process.wait_timeout([second_child], 60s)? != null, "the resumed host did not end")?
  xsh_test.same(f"the resumed result: {(root / "later.log").read_text()?}", json.get(json.read(resumed)?, ["state"], null).require(Str)?, "succeeded")?
  let lost = f"{root}/lost"
  let job_after = json.set(json.read(fp"{later}.job.json")?, ["prompt"], "KEEP BUSY")?
  let after_lost = json.set(json.set(job_after, ["resultPath"], f"{lost}.result.json")?, ["priorRunId"], json.get(json.read(resumed)?, ["runId"], null))?
  (fp"{lost}.job.json").write(json.encode(after_lost)?)?
  let third_child = spawn process.command_argv(argv[0], [argv[0], argv[1], f"{lost}.job.json"], cwd: work, env: variables()?, env_clear: true, stdin: p"/dev/null", stdout: root / "lost.out", stderr: root / "lost.log")?
  defer { let _ = third_child.cancel() }
  let fifth = asked(sdk_host.Host(child: third_child, input: -1, output: -1, listener:, log: root / "lost.log"), fp"{lost}.result.json")?
  sdk_host.answer(fifth, sdk_host.Step(calls: [sdk_host.Call(name: "bash", args: {command: "touch busy; sleep 291"})], text: ""), 5)?
  for _ in range(LIMIT * 10) {
    break when (work / "busy").exists()?
    time.sleep(100ms)?
  }
  let left = below(third_child.pid)
  xsh_test.expect(left.len() >= 3, f"the host has too few processes: {left.len()}")?
  xsh_test.send_signal(third_child.pid, "KILL")?
  for _ in range(200) {
    let alive = [entry.pid for entry in process_table.rows() if entry.pid in left]
    return Ok() when alive.is_empty()
    time.sleep(100ms)?
  }
  Err(xsh_test.TestError.Failed("the run outlived its killed host"))
}

# Every process below one, at any depth.
proc below(top: Int) -> List[Int] {
  let table = process_table.rows()
  var found: List[Int] = []
  var parents = [top]
  while !parents.is_empty() {
    parents = [entry.pid for entry in table if entry.parent in parents]
    found += parents
  }
  found
}

# Refuses a request for the account's rate, in the stream and then by status. OpenAI says when to send it again.
proc refuse_for_rate(listener: TcpListener) -> Result[Unit, Error] {
  let message = "Rate limit reached for the model on tokens per min (TPM): Limit 1000000, Used 953037, Requested 71141. Please try again in 15ms."
  let refusal = json.encode({type: "error", error: {type: "tokens", code: "rate_limit_exceeded", message}})?
  let answers = [{status: "200 OK", kind: "text/event-stream", body: "data: " + refusal + "\n\n"}, {status: "429 Too Many Requests", kind: "application/json", body: refusal}]
  for answer in answers {
    let conn = listener.accept(timeout: 15s)?
    let _ = codex_cases.read_http(conn)?
    codex_cases.send_http(conn, answer.status, ["content-type: " + answer.kind], answer.body)?
  }
}

# Checks the one request that the child may send and answers it.
proc answer_direct(name: Str, tier: Str, secret: Str, listener: TcpListener, out: Path, log: Path) -> Result[Unit, Error] {
  let conn = listener.accept(timeout: 15s) ?? { |failure| return Err(xsh_test.TestError.Failed(f"missing direct request {failure.message}: {out.read_text()?} {log.read_text()?}")) }
  let request = codex_cases.read_http(conn)?
  xsh_test.same("direct endpoint", request.method + " " + request.target, "POST /v1/responses")?
  xsh_test.same("pipe credential", request.auth, "Bearer " + secret)?
  xsh_test.expect(json.get(request.body, ["max_output_tokens"], null) == 256 and json.get(request.body, ["model"], null) == data.direct_api_pin(tier).id, "wrong budget or model")?
  let offered = [json.get(tool, ["name"], null) for tool in json.get(request.body, ["input", 0, "tools"], null).require(List[Any])?]
  let wanted = ["read", "grep", "find", "ls", @(if tier == "scout" { [] } else { ["bash", "edit", "write"] })]
  xsh_test.expect(wanted |> all { |tool| tool in offered }, f"missing tools: {json.encode(offered)?}")?
  for tool in ["subagent", @(if tier == "scout" { ["bash", "edit", "write"] } else { [] })] { xsh_test.expect(tool not in offered, f"{tier} was offered {tool}")? }
  xsh_test.has("child input", json.encode(request.body)?, "DIRECT TASK")?
  let created = "data: " + json.encode({type: "response.created", response: {id: "resp_1", status: "in_progress"}})? + "\n\n"
  let added = "data: " + json.encode({type: "response.output_item.added", output_index: 0, item: {type: "message", id: "msg_one", role: "assistant", status: "in_progress", content: []}})? + "\n\n"
  if name in ["exhausted", "cut-off"] {
    let begun = if name == "exhausted" { created } else { created + added }
    codex_cases.send_http(conn, "200 OK", ["content-type: text/event-stream"], begun + REFUSED)?
  } else if name in REJECTIONS {
    codex_cases.send_http(conn, REJECTIONS[name], ["content-type: application/json"], json.encode({error: {message: secret}})?)?
  } else {
    let limited = name == "limited"
    let item = if limited { codex_cases.function_item("fc_one", "call_one", "read", json.encode({path: "out"})?) } else { codex_cases.message_item("msg_one", PROOF) }
    codex_cases.send_http(conn, "200 OK", ["content-type: text/event-stream"], codex_cases.completion_sse(item, limited, 1, true)?)?
  }
}

proc direct_worker(name: Str, tier: Str) -> Result[Unit, Error] {
  let pin = data.direct_api_pin(tier)
  let worker = pi_profile.agent_name(.DirectApiProvider, tier)
  let home = root / name
  let private = home / "agent"
  (home / "sessions").mkdir(parents: true)?
  pi_profile.write_direct_api(private, tier, [{id: .SubagentBridge, on: true}, {id: .Pi, on: true}, {id: .DirectApi, on: true}])?
  let base = fp"{env.get("HOME")?}/.s"
  base.mkdir()?
  let sockets = base / f"usr-pi-test-{process.current_pid()?}-{name}"
  sockets.mkdir()?
  defer { sockets.remove()? }
  let listener = net.listen("127.0.0.1", 0)?
  defer { listener.close()? }
  let secret = "sk-fixture-only"
  let descriptor = api_job.key_descriptor(secret)?
  defer { api_job.close_fd(descriptor) }
  let overlay: Map[Str] = {
    PATH: env.get("PATH")?, HOME: home.display(), PI_CODING_AGENT_DIR: private.display(), PI_OFFLINE: "1", PI_SKIP_VERSION_CHECK: "1",
    USR_BRIDGE_PI_AGENT: worker, PI_CODEX_API_KEY_FD: f"{descriptor}", PI_SUBAGENTS_TEMP_ROOT: f"{home}/sessions/direct-runs",
    PI_FIXTURE_UNDICI: f"{runtime}/node_modules/undici/index.js", PI_FIXTURE_ORIGIN: f"http://127.0.0.1:{listener.port}",
    SYNC_XSH_CACHE: env.get("SYNC_XSH_CACHE") ?? f"{env.get("XDG_CACHE_HOME") ?? f"{env.get("HOME")?}/.cache"}/usr-xsh",
  }
  let input = api_job.open_fifo(home, "in")?
  defer { api_job.close_fd(input.reader); api_job.close_fd(input.holder) }
  let out = home / "out"
  let log = home / "log"
  let argv = ["node", "--import", f"{source}/tools/pi/tests/fixtures/tui-cold-start.mjs", f"{programs}/sdk-worker.mjs"]
  let child = spawn process.command_argv("node", argv, cwd: home, env_clear: true, env: {[key]: bytes.from_text(value) for {key, value} in overlay},
                                         stdin: input.location, stdout: out, stderr: log)?
  defer { let _ = child.cancel() }
  let setup = {
    version: 1, cwd: home.display(), sessionDir: f"{home}/sessions", provider: "openai", model: pin.id, thinking: pin.variant,
    directApi: {agentDir: private.display(), socketDir: sockets.display(), wireEffort: pin.variant,
                limits: {maxRequests: 1, maxOutputTokens: 256, maxRequestBytes: 262144}},
    childExtensions: [{id: "guard", path: f"{programs}/child-guard.mjs"}],
  }
  let rpc = {id: 1, method: "spawn", params: {
    agent: worker, task: "DIRECT TASK", async: true, cwd: home.display(), worktree: false,
    model: f"{data.pi_model(pin)}:{pin.variant}", options: {agentScope: "user"}, timeoutMs: 60000,
  }}
  unix.write_all_fd(input.holder, bytes.from_text(json.encode(setup)? + "\n" + json.encode(rpc)? + "\n"))?
  if name == "paced" { refuse_for_rate(listener)? }
  answer_direct(name, tier, secret, listener, out, log)?
  for _ in range(300) {
    let events = [json.decode(line)? for line in out.read_text()?.lines()]
    if events |> any { |event| json.get(event, ["type"], null) == "complete" } {
      let rejected = events |> any { |event| json.get(event, ["type"], null) == "directApiRejected" and json.get(event, ["status"], null) == ((REJECTIONS[name] ?? "").split(" ")[0].parse_int() ?? 0) }
      let text = out.read_text()? + log.read_text()?
      xsh_test.expect(rejected == (name in REJECTIONS) and secret not in text, "wrong rejection or exposed key")?
      if name == "limited" { xsh_test.has("request count", text, "Direct API request budget exhausted")? }
      if name in ["allowed", "paced"] { xsh_test.has("direct child output", text, "ACCEPTANCE: met")? }
      if name == "allowed" {
        let hosted = json.encode({model: pin.id, reasoning: {effort: pin.variant}, input: [{type: "additional_tools", tools: [{type: "web_search"}]}]})?
        let refused = process.capture(process.command_argv("curl", ["curl", "-sS", "--unix-socket", f"{sockets}/api", "-H", "authorization: Bearer sk-pi-codex-api-placeholder",
                                                                    "-H", "content-type: application/json", "--data", hosted, "http://localhost/v1/responses"], timeout: 20s))?
        xsh_test.has("a hosted tool", refused.stdout.utf8()?, "names a hosted tool")?
      }
      return Ok()
    }
    time.sleep(100ms)?
  }
  Err(xsh_test.TestError.Failed(f"direct child stalled: {out.read_text()?} {log.read_text()?}"))
}

for directory in [checkout, root / "sessions"] { directory.mkdir(parents: true)? }
bridge_checkout.install(source, checkout)?
bridge_pi.install(source, root)?
let extensions = "dotfiles/base/.pi/agent/extensions"
(checkout / extensions).mkdir(parents: true)?
for name in ["shell-rule.js", "git-execution-guard.js"] { (source / extensions / name).copy(to: checkout / extensions / name)? }
(checkout / "tools/subagent-bridge/node_modules").symlink(to: (runtime / "node_modules").resolve()?)?
var failures = 0
if !xsh_test.report("direct-astra", direct_worker("allowed", "expert")) { failures += 1 }
if !xsh_test.report("direct-terra-budget", direct_worker("limited", "worker")) { failures += 1 }
if !xsh_test.report("direct-scout-read-only", direct_worker("read-only", "scout")) { failures += 1 }
if !xsh_test.report("direct-luna-429", direct_worker("rejected", "mechanic")) { failures += 1 }
if !xsh_test.report("direct-luna-401", direct_worker("revoked", "mechanic")) { failures += 1 }
if !xsh_test.report("direct-luna-403", direct_worker("forbidden", "mechanic")) { failures += 1 }
if !xsh_test.report("direct-luna-refused-in-stream", direct_worker("exhausted", "mechanic")) { failures += 1 }
if !xsh_test.report("direct-luna-waits-for-the-rate-limit", direct_worker("paced", "mechanic")) { failures += 1 }
if !xsh_test.report("direct-luna-cut-off-after-output", direct_worker("cut-off", "mechanic")) { failures += 1 }
if !xsh_test.report("pi-serves-every-pin", pins_are_served()) { failures += 1 }
if !xsh_test.report("a-worker-is-guarded-steered-resumed-and-ends-with-its-host", a_worker_runs()) { failures += 1 }
exit 1 when failures > 0
