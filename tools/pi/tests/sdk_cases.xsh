##! The SDK protocol, provider switch and extension loader cases, driven through sdk_host.xsh over the installed Pi runtime.

use sdk_host
use xsh_test

type PiExtensions = {extensions: List[Str]}
type PiManifest = {pi: PiExtensions}
type WireReply = {id: Int?, result: Any?, ms: Float?, error: Str?, event: Str?, channel: Str?, data: Any?}
type Waited = {result: Any, events: List[Any], requests: List[Any]}
type Transcript = {events: List[Any], requests: List[Any]}
type Exchange = {next_id: Int, reply: Any, transcript: Transcript}
type Opened = {extensions: Int, active: List[Str]}
type SpawnDetails = {asyncId: Str?, runId: Str?}
type SpawnData = {details: SpawnDetails}
type SpawnReply = {success: Bool, data: SpawnData}
type NamedReply = {success: Bool}
type Completion = {id: Str?, runId: Str?, success: Bool?, results: Any?}
type RequestBody = {model: Str}
type ModelEntry = {id: Str, name: Str, reasoning: Bool, contextWindow: Int, maxTokens: Int, input: List[Str], thinkingLevelMap: Map[Str]}
type ModelProvider = {baseUrl: Str, api: Str, apiKey: Str, models: List[ModelEntry]}
type ModelsDocument = {providers: Map[ModelProvider]}
type PlainModel = {id: Str, name: Str, reasoning: Bool, input: List[Str], contextWindow: Int, maxTokens: Int}
type PlainProvider = {baseUrl: Str, api: Str, apiKey: Str, models: List[PlainModel]}
type PlainModels = {providers: Map[PlainProvider]}
type ModelCatalog = {ids: List[Str], auth: Bool}

const PROOF = "PROOF: deterministic fixture completion"

proc extension_path(runtime: Path, name: Str) -> Result[Path, Error] {
  let package_root = runtime / "node_modules" / name
  let manifest = json.decode((package_root / "package.json").read_text()?)?
  let entry = manifest.require(PiManifest)?.pi.extensions[0]
  Ok(package_root / entry)
}

proc wait_message(host: sdk_host.Host, id: Int, channel: Str, seconds: Int, events: List[Any], requests: List[Any]) -> Result[Waited, Error] {
  var seen_events = events
  var seen_requests = requests
  var op_done = false
  var channel_done = channel == ""
  var result: Any = null
  let limit = time.monotonic()? + seconds * 1000000000
  while time.monotonic()? < limit and !(op_done and channel_done) {
    if let request = sdk_host.asked(host)? {
      seen_requests += [request.body]
      sdk_host.answer(request, sdk_host.Step(calls: [], text: PROOF), seen_requests.len())?
    }
    for line in sdk_host.arrived(host)? {
      let reply = line.require(WireReply)?
      if reply.event != null {
        seen_events += [line]
        if reply.event == "channel" and reply.channel != null and reply.channel == channel {
          result = reply.data
          channel_done = true
        }
        continue
      }
      if reply.id == id {
        if let refusal = reply.error { return Err(sdk_host.HostError.Refused(refusal)) }
        op_done = true
      }
    }
  }
  if !op_done { return Err(sdk_host.HostError.Expired(f"the Pi SDK host did not answer request {id} within {seconds} s")) }
  if !channel_done { return Err(sdk_host.HostError.Expired(f"no {channel} event arrived within {seconds} s")) }
  Ok(Waited(result: result, events: seen_events, requests: seen_requests))
}

proc listen(host: sdk_host.Host, next_id: Int, channel: Str, transcript: Transcript, seconds: Int = 20) -> Result[Exchange, Error] {
  sdk_host.send(host, next_id, "listen", {channel: channel})?
  let waited = wait_message(host, next_id, "", seconds, transcript.events, transcript.requests)?
  Ok(Exchange(next_id: next_id + 1, reply: waited.result, transcript: Transcript(events: waited.events, requests: waited.requests)))
}

proc rpc(host: sdk_host.Host, next_id: Int, request_id: Str, method: Str, params: Any, transcript: Transcript, seconds: Int = 20) -> Result[Exchange, Error] {
  let channel = f"subagents:rpc:v1:reply:{request_id}"
  let listened = listen(host, next_id, channel, transcript, seconds)?
  sdk_host.send(host, listened.next_id, "emit", {channel: "subagents:rpc:v1:request",
    data: {version: 1, requestId: request_id, method: method, params: params}})?
  let waited = wait_message(host, listened.next_id, channel, seconds, listened.transcript.events, listened.transcript.requests)?
  Ok(Exchange(next_id: listened.next_id + 1, reply: waited.result, transcript: Transcript(events: waited.events, requests: waited.requests)))
}

proc models_file(host: sdk_host.Host) -> Result[Str, Error] {
  var providers: Map[ModelProvider] = {}
  providers["opencode-go"] = ModelProvider(baseUrl: f"http://127.0.0.1:{host.listener.port}/v1", api: "openai-completions", apiKey: "fixture-only",
    models: [ModelEntry(id: "deepseek-v4.1-flash", name: "Fixture of pinned worker", reasoning: true, contextWindow: 64000, maxTokens: 4096,
      input: ["text"], thinkingLevelMap: {high: "high", max: "max"})])
  json.encode(ModelsDocument(providers: providers))
}

proc plain_models_file(host: sdk_host.Host) -> Result[Str, Error] {
  var providers: Map[PlainProvider] = {}
  let model = PlainModel(id: "fixture", name: "Fixture", reasoning: false, input: ["text"], contextWindow: 64000, maxTokens: 1024)
  for provider in ["opencode-go", "devin"] {
    providers[provider] = PlainProvider(baseUrl: f"http://127.0.0.1:{host.listener.port}/v1", api: "openai-completions", apiKey: "fixture-only", models: [model])
  }
  json.encode(PlainModels(providers: providers))
}

proc fake_command(path: Path, marker: Path) -> Result[Unit, Error] {
  xsh_test.write_exec(path, f"#!/bin/sh\nprintf called > \"{marker}\"\nexit 99\n")
}

## Runs the scoped subagents extension through the SDK host's event RPC and scripted loopback model: ping, spawn a detached worker, answer its model requests and check the completion.
export proc test_sdk_protocol(root: Path, runtime: Path) -> Result[Unit, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let dir = scratch.host_path()?
  let agent = dir / "agent"
  let cwd = dir / "workspace"
  (agent / "agents").mkdir(parents: true)?
  cwd.mkdir()?
  (dir / "bin").mkdir()?
  (dir / "sessions").mkdir()?
  for command in ["npm", "npx"] {
    fake_command(dir / "bin" / command, dir / f"{command}.called")?
  }
  let overlay: Map[Str] = {HOME: dir.display(), XDG_CONFIG_HOME: f"{dir}/config", XDG_DATA_HOME: f"{dir}/data",
    PI_CODING_AGENT_DIR: agent.display(), PI_OFFLINE: "1", PI_SKIP_VERSION_CHECK: "1", OPENCODE_API_KEY: "fixture-only",
    PI_SUBAGENT_MAX_DEPTH: "2", npm_config_registry: "http://127.0.0.1:9",
    PATH: f"{dir}/bin:{env.get_or("PATH", "")?}"}
  let host = sdk_host.start(root, runtime, dir, overlay)?
  var completed = false
  var run_id = ""
  var clean_next_id = 10000
  var clean_events: List[Any] = []
  var clean_requests: List[Any] = []
  defer {
    if run_id != "" and !completed {
      let _ = rpc(host, clean_next_id, "cleanup-stop", "stop", {id: run_id}, Transcript(events: clean_events, requests: clean_requests), 20)
    }
    let _ = sdk_host.stop(host)
  }
  (agent / "models.json").write(models_file(host)?)?
  (agent / "settings.json").write("{\"packages\": [], \"subagents\": {\"async\": true}}")?
  (agent / "agents/worker.md").write("---\nname: worker\ndescription: local protocol fixture\nmodel: opencode-go/deepseek-v4.1-flash\nthinking: high\ntools: read\n---\nReturn the requested proof.\n")?
  let extension = extension_path(runtime, "pi-subagents")?
  let opened = sdk_host.ask(host, "open", {cwd: cwd.display(), agentDir: agent.display(), selected: ["opencode-go", "deepseek-v4.1-flash"],
    thinkingLevel: "high", settings: {retry: {enabled: false}, compaction: {enabled: false}}, extensions: [extension.display()],
    noTools: "builtin", sessionDir: f"{dir}/sessions"}, plan: [])?
  let open_result = opened.result.require(Opened)?
  xsh_test.same_int("Scoped SDK fixture must load only subagents and its RPC adapter", open_result.extensions, 2)?
  var next_id = 10
  var transcript = Transcript(events: opened.events, requests: opened.requests)
  let listened = listen(host, next_id, "subagent:async-complete", transcript)?
  next_id = listened.next_id
  transcript = listened.transcript
  var calls = 0
  let ping = rpc(host, next_id, f"fixture-{calls}", "ping", {}, transcript)?
  next_id = ping.next_id
  transcript = ping.transcript
  calls += 1
  xsh_test.expect(ping.reply.require(NamedReply)?.success == true, f"ping reply: {json.encode(ping.reply)?}")?
  let spawned = rpc(host, next_id, f"fixture-{calls}", "spawn", {agent: "worker", task: "Return the deterministic fixture proof.",
    async: true, cwd: cwd.display(), worktree: false, model: "opencode-go/deepseek-v4.1-flash:high", options: {agentScope: "user"}}, transcript)?
  next_id = spawned.next_id
  transcript = spawned.transcript
  calls += 1
  let spawn_reply = spawned.reply.require(SpawnReply)?
  xsh_test.expect(spawn_reply.success, f"spawn reply: {json.encode(spawned.reply)?}")?
  let id = spawn_reply.data.details.asyncId ?? (spawn_reply.data.details.runId ?? "")
  run_id = id
  xsh_test.expect(!id.is_empty(), f"spawn returned no run id: {json.encode(spawned.reply)?}")?
  let deadline = time.monotonic()? + 30 * 1000000000
  var completion: Completion? = null
  var status: Any = null
  while time.monotonic()? < deadline and completion == null {
    let polled = rpc(host, next_id, f"fixture-{calls}", "status", {id: id}, transcript)?
    next_id = polled.next_id
    transcript = polled.transcript
    calls += 1
    status = polled.reply
    for event in transcript.events {
      let line = event.require(WireReply)?
      if line.event == "channel" and line.channel == "subagent:async-complete" {
        let payload: Any = line.data ?? null
        let record = payload.require(Completion)?
        if (record.id ?? "") == id or (record.runId ?? "") == id {
          completion = record
        }
      }
    }
    if completion == null { time.sleep(100ms)? }
  }
  xsh_test.expect(transcript.requests.len() > 0, f"fixture model was never asked: {json.encode(status)?}")?
  for request in transcript.requests {
    let body = request.require(RequestBody)?
    xsh_test.same("fixture model", body.model, "deepseek-v4.1-flash")?
  }
  if completion == null { return Err(xsh_test.TestError.Failed(f"no completion for {id}: {json.encode(status)?}")) }
  let found = completion ?? Completion(id: null, runId: null, success: null, results: null)
  xsh_test.expect(found.success ?? false, f"completion: {json.encode(found)?}")?
  let results: Any = found.results ?? null
  xsh_test.has("completion results", json.encode(results)?, PROOF)?
  for command in ["npm", "npx"] {
    xsh_test.expect(!(dir / f"{command}.called").exists()?, f"{command} was invoked")?
  }
  completed = true
  print "ok: actual SDK RPC and detached child completed through a local pinned-model fixture"
  Ok(())
}

## Loads the installed provider-switches extension and verifies blocked RPC and custom turns, live harness changes and the re-enabled provider make zero and one scripted model request.
export proc test_provider_switches(root: Path, runtime: Path) -> Result[Unit, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let dir = scratch.host_path()?
  let agent = dir / "agent"
  let cwd = dir / "workspace"
  agent.mkdir()?
  cwd.mkdir()?
  var harness: Any = json.decode((root / "harnesses.json").read_text()?)? 
  harness = json.set(harness, ["pi"], true)?
  harness = json.set(harness, ["opencode-go"], false)?
  harness = json.set(harness, ["devin"], true)?
  let config = dir / "harnesses.json"
  config.write(json.encode(harness)?)?
  let source = root / "dotfiles/base/.pi/agent/extensions/provider-switches.js"
  let copied = dir / "dotfiles/base/.pi/agent/extensions/provider-switches.js"
  copied.parent().mkdir(parents: true)?
  source.copy(to: copied)?
  (agent / "extensions").mkdir()?
  let installed = agent / "extensions/provider-switches.js"
  installed.symlink(to: copied)?
  let overlay: Map[Str] = {HOME: dir.display(), PI_CODING_AGENT_DIR: agent.display(), PI_OFFLINE: "1", PI_SKIP_VERSION_CHECK: "1"}
  let host = sdk_host.start(root, runtime, dir, overlay)?
  defer { let _ = sdk_host.stop(host) }
  (agent / "models.json").write(plain_models_file(host)?)?
  let opened = sdk_host.ask(host, "open", {cwd: cwd.display(), agentDir: agent.display(), selected: ["opencode-go", "fixture"],
    settings: {packages: [], retry: {enabled: false}, compaction: {enabled: false}, cacheWarming: "off"}, tools: [],
    extensions: [installed.display()], observe: false}, plan: [])?
  let open_result = opened.result.require(Opened)?
  xsh_test.same_int("provider switches", open_result.extensions, 1)?
  let _ = sdk_host.ask(host, "prompt", {text: "must be consumed", options: {source: "rpc"}}, plan: [])?
  let _ = sdk_host.ask(host, "custom", {message: {customType: "fixture", content: "blocked custom turn", display: false}, options: {triggerTurn: true}}, plan: [])?
  let _ = sdk_host.ask(host, "select", {selected: ["devin", "fixture"]}, plan: [])?
  let _ = sdk_host.ask(host, "prompt", {text: "enabled explicit selection"}, plan: [])?
  harness = json.set(harness, ["devin"], false)?
  config.write(json.encode(harness)?)?
  let _ = sdk_host.ask(host, "prompt", {text: "switch changed while session remained open"}, plan: [])?
  harness = json.set(harness, ["opencode-go"], true)?
  config.write(json.encode(harness)?)?
  let _ = sdk_host.ask(host, "select", {selected: ["opencode-go", "fixture"]}, plan: [])?
  let enabled = sdk_host.ask(host, "prompt", {text: "reenabled selection"}, plan: [sdk_host.Step(calls: [], text: "done")])?
  xsh_test.same_int("the re-enabled selection streams once", enabled.requests.len(), 1)?
  print "pi provider switches SDK: blocked RPC/custom turns, live changes and enabled selections; zero provider requests"
  Ok(())
}

## Loads the subagents and Muse extensions offline and checks their registration, bundled model catalog, no refresh and no package manager use.
export proc verify_extensions(root: Path, runtime: Path) -> Result[Unit, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let agent_dir = scratch.host_path()?
  let bin = agent_dir / "bin"
  bin.mkdir()?
  let muse_log = agent_dir / "muse.log"
  let muse = bin / "muse-fixture"
  xsh_test.write_exec(muse, f"#!/bin/sh\nprintf '%s\\n' \"$*\" >> \"{muse_log}\"\nexit 78\n")?
  for name in ["npm", "npx"] {
    let marker = agent_dir / f"{name}.called"
    fake_command(bin / name, marker)?
  }
  let overlay: Map[Str] = {HOME: agent_dir.display(), XDG_DATA_HOME: f"{agent_dir}/.local/share", XDG_CONFIG_HOME: f"{agent_dir}/.config",
    PI_CODING_AGENT_DIR: f"{agent_dir}/.pi/agent", PI_OFFLINE: "1", PI_SKIP_VERSION_CHECK: "1", USR_SCOPED_WORKER: "1",
    PI_MUSE_SDK_MUSE_PATH: muse.display(), npm_config_registry: "http://127.0.0.1:9",
    PATH: f"{bin}:{env.get_or("PATH", "")?}"}
  let host = sdk_host.start(root, runtime, agent_dir, overlay, drop: ["PI_SUBAGENT_CHILD", "USR_SCOPED_WORKER", "USR_REQUIRED_CHILD_EXTENSIONS_JSON"])?
  defer { let _ = sdk_host.stop(host) }
  let subagents = extension_path(runtime, "pi-subagents")?
  let muse_extension = extension_path(runtime, "pi-muse-subscription")?
  let opened = sdk_host.ask(host, "open", {cwd: f"{agent_dir}/project", agentDir: f"{agent_dir}/.pi/agent", credentialDir: agent_dir.display(),
    settings: {}, extensions: [subagents.display(), muse_extension.display()], noTools: "builtin", observe: false}, plan: [])?
  let open_result = opened.result.require(Opened)?
  xsh_test.same_int("Expected the subagents and Muse extensions", open_result.extensions, 2)?
  let before = sdk_host.ask(host, "models", {provider: "muse-sdk"})?
  let catalog = before.result.require(ModelCatalog)?
  xsh_test.expect("muse-spark-1.3" in catalog.ids and catalog.auth,
    "Muse provider did not register its bundled model catalog during extension binding")?
  time.sleep(250ms)?
  xsh_test.expect(!muse_log.exists()?, "Offline runtime attempted an automatic Muse catalog refresh")?
  let after = sdk_host.ask(host, "models", {provider: "muse-sdk"})?
  let bundled = after.result.require(ModelCatalog)?
  xsh_test.expect("muse-ember-1.0" in bundled.ids, "Bundled Muse catalog lacks muse-ember-1.0")?
  for name in ["npm", "npx"] {
    xsh_test.expect(!(agent_dir / f"{name}.called").exists()?, f"Runtime invoked {name}")?
  }
  print "ok: Pi SDK bound subagents and Muse; offline catalog policy and pinned Muse models verified; npm and npx were unused"
  Ok(())
}
