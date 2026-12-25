##! Offline Pi Code Mode qualification against an installed runtime: pi_codemode.xsh RUNTIME ROOT. A scripted loopback model makes the tool calls.

use sdk_host
use xsh_test

type Named = {name: Str}
type Tool = {function: Named}
type Message = {role: Str, content: Any}
type Part = {text: Str?}
type Body = {tools: List[Tool]?, messages: List[Message]}
type Hook = {event: Str, name: Str?, parent: Str?}
type Probe = {tools: List[Str], mode: Str, code: Str, block: List[Any]}
type Seen = {offered: List[Str], result: Str, answers: Int, hooks: List[Hook]}

pure said(content: Any) -> Result[Str, Error] {
  match content.require(Str) {
    Ok(text) => Ok(text)
    Err(_) => Ok([part.text ?? "" for part in content.require(List[Part])?].join(""))
  }
}

proc probe(host: sdk_host.Host, dir: Path, spec: Probe) -> Result[Seen, Error] {
  let _ = sdk_host.ask(host, "open", {cwd: f"{dir}/workspace", agentDir: f"{dir}/agent", selected: ["fixture", "fixture-model"], tools: spec.tools,
    settings: {retry: {enabled: false}, compaction: {enabled: false}, codemode: {mode: spec.mode}}, builtin: ["codemode"], block: spec.block})?
  let script = sdk_host.Step(calls: [sdk_host.Call(name: "codemode", args: {code: spec.code})], text: "")
  let turn = sdk_host.ask(host, "prompt", {text: "Run the fixture script."}, plan: [script, sdk_host.Step(calls: [], text: "done")])?
  let _ = sdk_host.ask(host, "close")?
  let first = turn.requests[0].require(Body)?
  let answers = [message for message in turn.requests[1].require(Body)?.messages if message.role == "tool"]
  let hooks = [event.require(Hook)? for event in turn.events]
  Ok(Seen(offered: [tool.function.name for tool in first.tools ?? []] |> sort(), result: [said(answer.content)? for answer in answers].join("\n"),
    answers: answers.len(), hooks: [hook for hook in hooks if hook.event == "tool_call"]))
}

proc hybrid(host: sdk_host.Host, dir: Path) -> Result[Any, Error] {
  let seen = probe(host, dir, Probe(tools: ["read", "bash", "codemode"], mode: "on", block: [], code: """const [ok, missing] = await Promise.allSettled([tools.read({ path: 'alpha.txt' }), tools.read({ path: 'missing.txt' })]);
text(ok.status + ':' + ok.value.trim());
text(missing.status);
const echoed = await tools.bash({ command: 'printf nested-bash' });
return typeof echoed === 'string' ? echoed : JSON.stringify(echoed);"""))?
  xsh_test.same("a hybrid session offers the ordinary tools and codemode", seen.offered.join(" "), "bash codemode read")?
  xsh_test.same_int("nested results reach the model as one tool message", seen.answers, 1)?
  for part in ["fulfilled:alpha contents", "rejected", "nested-bash"] { xsh_test.has("the script's output", seen.result, part)? }
  let outer = [hook for hook in seen.hooks if hook.name == "codemode"]
  xsh_test.expect(outer.len() == 1 and outer[0].parent == null, f"codemode is one outer call: {json.encode(seen.hooks)?}")?
  let nested = [hook for hook in seen.hooks if hook.name != "codemode"]
  xsh_test.same("the nested calls", ([hook.name ?? "" for hook in nested] |> sort()).join(" "), "bash read read")?
  xsh_test.expect(nested |> all { .parent != null }, "nested tool_call hooks carry the call they belong to")?
  Ok({offered: seen.offered, nestedCalls: nested.len()})
}

proc hook_block(host: sdk_host.Host, dir: Path) -> Result[Any, Error] {
  let seen = probe(host, dir, Probe(tools: ["read", "bash", "codemode"], mode: "on", block: [{tool: "bash", reason: "fixture policy denies bash"}],
    code: """try { await tools.bash({ command: 'touch blocked-marker' }); text('ran'); }
catch (error) { text('blocked: ' + error.message); }"""))?
  let rest = seen.result.split("blocked: ")
  xsh_test.expect(rest.len() > 1 and "fixture policy denies bash" in rest[1], f"the hook's reason reaches the script: {seen.result}")?
  xsh_test.expect(!(dir / "workspace/blocked-marker").exists()?, "a blocked nested bash has no side effect")?
  Ok("nested bash blocked by tool_call hook; no side effect")
}

proc read_only(host: sdk_host.Host, dir: Path) -> Result[Any, Error] {
  let seen = probe(host, dir, Probe(tools: ["read", "codemode"], mode: "on", block: [],
    code: """const attempt = async call => { try { await call(); return 'ran'; } catch (error) { return error.message.split(' does not exist')[0] + ' missing'; } };
text(JSON.stringify([await attempt(() => tools.bash({ command: 'touch scout-marker' })),
  await attempt(() => tools.write({ path: 'scout-marker', content: 'x' }))]));
text(JSON.stringify(ALL_TOOLS.map(t => t.name)));"""))?
  xsh_test.same("a read-only session offers", seen.offered.join(" "), "codemode read")?
  xsh_test.has("bash and write are missing", seen.result, """["tools.bash missing","tools.write missing"]""")?
  xsh_test.has("scripts see only read", seen.result, """["read"]""")?
  xsh_test.expect(!(dir / "workspace/scout-marker").exists()?, "a read-only script writes nothing")?
  Ok("bash and write unreachable from a read+codemode loadout")
}

proc only(host: sdk_host.Host, dir: Path) -> Result[Any, Error] {
  let seen = probe(host, dir, Probe(tools: ["read", "bash", "codemode"], mode: "only", block: [],
    code: "return (await tools.read({ path: 'alpha.txt' })).trim();"))?
  xsh_test.same("only mode declares", seen.offered.join(" "), "codemode")?
  xsh_test.has("scripts still reach read", seen.result, "alpha contents")?
  Ok({offered: seen.offered})
}

proc qualify(runtime: Path, root: Path, dir: Path) -> Result[Map[Any], Error] {
  (dir / "workspace").mkdir()?
  (dir / "agent").mkdir()?
  (dir / "workspace/alpha.txt").write("alpha contents\n")?
  let host = sdk_host.start(root, runtime, dir, {HOME: dir.display(), XDG_CONFIG_HOME: f"{dir}/config", XDG_DATA_HOME: f"{dir}/data",
    PI_CODING_AGENT_DIR: f"{dir}/agent", PI_OFFLINE: "1", PI_SKIP_VERSION_CHECK: "1"})?
  (dir / "agent/models.json").write(sdk_host.models_json(host, "fixture", ["fixture-model"])?)?
  var results: Map[Any] = {}
  results["hybrid"] = hybrid(host, dir)?
  results["hookBlock"] = hook_block(host, dir)?
  results["readOnly"] = read_only(host, dir)?
  results["only"] = only(host, dir)?
  sdk_host.stop(host)?
  Ok(results)
}

let scratch = fs.tempdir()?
let results = qualify(Path(args[0]).resolve()?, Path(args[1]), scratch.host_path()?)
scratch.close()?
print (json.encode({ok: true, results: results?})?)
