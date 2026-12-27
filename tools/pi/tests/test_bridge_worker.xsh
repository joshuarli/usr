##! The bridge's Pi worker on the installed Pi SDK and pi-subagents. A loopback server stands in for the model, so it needs no login or network.

use bridge_checkout
use bridge_pi
use pi_access
use sdk_cases
use sdk_host
use xsh_test

type Setup = {provider: Str, model: Str, thinking: Str, models: Path?, variable: Str}

const GO = "deepseek-v4.1-flash"
const CHECKPOINT = "deepseek/deepseek-v4.1-flash-1214"
const PROOF = "proof\nACCEPTANCE: met"
const LIMIT = 120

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
    OTHER_KEY: "another-fixture", NODE_OPTIONS: f"--import {source}/tools/pi/loopback-only.mjs", XSH_MODULE_PATH: f"{programs}:{checkout}/tools/policy",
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
  xsh_test.same(f"the resumed result: {(root / "later.log").read_text()?}", json.get(json.read(resumed)?, ["state"], null).require(Str)?, "succeeded")
}

for directory in [checkout, root / "sessions"] { directory.mkdir(parents: true)? }
bridge_checkout.install(source, checkout)?
bridge_pi.install(source, root)?
let extensions = "dotfiles/base/.pi/agent/extensions"
(checkout / extensions).mkdir(parents: true)?
for name in ["shell-rule.js", "git-execution-guard.js"] { (source / extensions / name).copy(to: checkout / extensions / name)? }
(checkout / "tools/subagent-bridge/node_modules").symlink(to: (runtime / "node_modules").resolve()?)?
var failures = 0
if !xsh_test.report("pi-serves-every-pin", pins_are_served()) { failures += 1 }
if !xsh_test.report("a-worker-runs-is-guarded-steered-and-resumed", a_worker_runs()) { failures += 1 }
exit 1 when failures > 0
