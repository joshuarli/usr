##! Starting, resuming and stopping Codex workers from a copied checkout, with a fake Codex command.

use bridge_checkout
use xsh_test

type Lab = {root: Path, checkout: Path, work: Path, args: Path}

const CASES = [
  "a-writer-runs-pinned-and-resumes", "a-scout-has-no-tools-but-its-server", "a-planned-run-records-its-pid", "switches-and-models-are-checked",
  "codex-sees-no-api-key", "a-silent-exit-fails", "a-stopped-codex-is-interrupted", "a-refusal-keeps-its-text", "a-scout-only-reads",
  "cancel-ends-the-whole-group", "cancel-needs-a-proven-process",
]
const PROBE = r"""use codex_run
use codex_worker
use host_admission as admission
use process_table

type Given = {directory: Str, prompt: Str, model: Str, effort: Str, read_only: Bool, resume: Str?, output: Str?}

let given = json.decode(args[1])?
match args[0] {
  "start" => {
    let asked = given.require(Given)?
    let planned = if let output = asked.output { admission.Planned(output:, errors: f"{output}.err", started_at: "2026-01-02T03:04:05.000Z") } else { null }
    match codex_worker.start(codex_worker.Request(directory: fp"{asked.directory}", logs: fp"{asked.directory}", prompt: asked.prompt, model: asked.model,
                                                  effort: asked.effort, read_only: asked.read_only, resume: asked.resume, planned:)) {
      Ok(ran) => print (json.encode(ran)?)
      Err(failure) => print (json.encode({refused: failure.message})?)
    }
  }
  "outcome" => print (json.encode(codex_run.outcome(given.require(process_table.Run)?))?)
  "cancel" => print (codex_worker.cancel(given.require(process_table.Run)?, fp"{args[2]}"))
  else => exit 2
}
"""
const STARTED = r"""{"type":"thread.started","thread_id":"thread-1"}"""

let source = p".".resolve()?
let scratch = fs.tempdir()?
defer { scratch.close()? }
let temp = scratch.host_path()?.resolve()?

# The text of a value inside decoded JSON; the JSON of anything but text, and nothing when it is missing.
proc at(value: Any, place: List[Any]) -> Str {
  let found = json.get(value, place, null)
  if found is Str { found } else if found == null { "" } else { json.encode(found) ?? "" }
}

proc fake(lab: Lab, script: Str) -> Result[Unit, Error] {
  xsh_test.write_exec(lab.root / "bin/codex", f"#!/bin/sh\nprintf '%s\\n' \"$@\" >'{lab.args}'\n{script}\n")
}

proc new_lab(name: Str) -> Result[Lab, Error] {
  let root = temp / name
  let lab = Lab(root:, checkout: root / "checkout", work: root / "work", args: root / "args")
  for directory in [lab.checkout, lab.work, root / "bin"] { directory.mkdir(parents: true)? }
  bridge_checkout.install(source, lab.checkout)?
  switched(lab, "codex", true)?
  switched(lab, "codex-bridge-worker", true)?
  (root / "probe.xsh").write(PROBE)?
  Ok(lab)
}

proc switched(lab: Lab, name: Str, value: Bool) -> Result[Unit, Error] {
  let location = lab.checkout / "harnesses.json"
  location.write(json.encode(json.set(json.read(location)?, [name], value)?)?)?
  Ok()
}

proc probe(lab: Lab, argv: List[Str], changes: Map[Str] = {}) -> Result[Str, Error] {
  let modules = f"{lab.checkout}/tools/subagent-bridge/src:{lab.checkout}/tools/policy"
  var overlay: Map[Str] = {PATH: f"{lab.root}/bin:{env.get("PATH")?}", USR_ADMISSION: "off"}
  for {key, value} in changes { overlay[key] = value }
  overlay["XSH_MODULE_PATH"] = modules
  let ran = xsh_test.exec([applet.current_exe()?.display(), f"{lab.root}/probe.xsh", @argv], lab.work, overlay:, drop: [name for name in bridge_checkout.MARKERS if name not in changes])?
  xsh_test.same_int(f"{argv[0]}: {ran.err}", ran.code, 0)?
  Ok(ran.out.trim())
}

proc start(lab: Lab, given: Map[Any] = {}, changes: Map[Str] = {}) -> Result[Str, Error] {
  var request: Map[Any] = {directory: lab.work.display(), prompt: "do work", model: "gpt-6.1-terra", effort: "high", read_only: false, resume: null, output: null}
  for {key, value} in given { request[key] = value }
  probe(lab, ["start", json.encode(request)?], changes:)
}

proc ended(lab: Lab, ran: Str) -> Result[Any, Error] {
  for _ in range(200) {
    let outcome = json.decode(probe(lab, ["outcome", ran])?)?
    return Ok(outcome) when at(outcome, ["state"]) != "running"
    time.sleep(20ms)?
  }
  Err(xsh_test.TestError.Failed("the worker did not end"))
}

proc eventually(location: Path) -> Result[Str, Error] {
  for _ in range(300) {
    let text = location.read_text() ?? ""
    return Ok(text) when text != ""
    time.sleep(10ms)?
  }
  Err(xsh_test.TestError.Failed(f"{location} did not appear"))
}

proc writer() -> Result[Unit, Error] {
  let lab = new_lab("writer")?
  fake(lab, f"cat <<'EVENTS'\n{STARTED}\n" + r"""{"type":"item.completed","item":{"type":"agent_message","text":"proof"}}
{"type":"turn.completed","usage":{"input_tokens":3}}
EVENTS""")?
  let outcome = ended(lab, start(lab)?)?
  xsh_test.same("the outcome", json.encode(outcome)?, r"""{"error":null,"state":"succeeded","text":"proof","usage":{"input_tokens":3}}""")?
  let common = "exec\n--json\n--enable\ngoals\n-c\nagents.enabled=false\n--disable\nmulti_agent\n-c\nmodel_provider=\"openai\"\n-c\nmodel_reasoning_effort=\"high\"\n-c\napproval_policy=\"never\"\n--sandbox\ndanger-full-access\n--model\n"
  xsh_test.same("the first turn", lab.args.read_text()?, common + "gpt-6.1-terra\ndo work\n")?
  let _ = ended(lab, start(lab, given: {prompt: "correction", resume: "thread-1", model: "fixture-historical-codex"})?)?
  xsh_test.same("the resumed turn", lab.args.read_text()?, common + "fixture-historical-codex\nresume\nthread-1\ncorrection\n")
}

proc scout() -> Result[Unit, Error] {
  let lab = new_lab("scout")?
  fake(lab, "")?
  let _ = ended(lab, start(lab, given: {read_only: true})?)?
  let listed = lab.args.read_text()?.lines()
  xsh_test.expect("--ignore-user-config" in listed and "goals" not in listed, "a scout loads the user's config")?
  let disabled = [listed[index + 1] for index in range(listed.len() - 1) if listed[index] == "--disable"]
  xsh_test.same("the disabled features", disabled.join(" "), "multi_agent shell_tool unified_exec computer_use browser_use in_app_browser")?
  let command = [json.decode(line.split("=")[1..].join("="))? for line in listed if line.starts_with("mcp_servers.bridge_scout.")]
  let answer = xsh_test.exec([command[0].require(Str)?, @command[1].require(List[Str])?], lab.work, input: r"""{"jsonrpc":"2.0","id":7,"method":"ping"}""" + "\n")?
  xsh_test.same("the scout's own server", answer.out.trim(), r"""{"id":7,"jsonrpc":"2.0","result":{}}""")
}

proc planned() -> Result[Unit, Error] {
  let lab = new_lab("planned")?
  fake(lab, "")?
  let ran = json.decode(start(lab, given: {output: f"{lab.work}/planned.ndjson"})?)?
  xsh_test.expect(at(ran, ["output"]) == f"{lab.work}/planned.ndjson" and at(ran, ["started_at"]) == "2026-01-02T03:04:05.000Z", "the planned run was not used")?
  xsh_test.same("the recorded PID", eventually(lab.work / "planned.ndjson.pid")?.trim(), at(ran, ["pid"]))
}

proc checked() -> Result[Unit, Error] {
  let lab = new_lab("checked")?
  fake(lab, "")?
  for model in ["gemini-4-carbon-xhigh", "google/gemini-4-carbon-high", "openai/gpt-6.1-astra-xhigh", "gpt-6.2-astra-high"] {
    xsh_test.same(model, start(lab, given: {model})?, json.encode({refused: f"Prohibited Codex model: {model}"})?)?
  }
  xsh_test.expect("disables bridge delegation" in start(lab, changes: {USR_DELEGATION: "native"})?, "a native session started a worker")?
  switched(lab, "codex-bridge-worker", false)?
  xsh_test.expect("Codex bridge worker is disabled" in start(lab)?, "the worker switch was ignored")?
  switched(lab, "codex", false)?
  xsh_test.expect("Codex is disabled" in start(lab)?, "the Codex switch was ignored")?
  xsh_test.same("the files of refused starts", [entry.name for entry in fs.children(lab.work)?].join(" "), "")?
  xsh_test.expect(!lab.args.exists()?, "a refused worker ran")
}

proc keys() -> Result[Unit, Error] {
  let lab = new_lab("keys")?
  fake(lab, "env")?
  let ran = json.decode(start(lab, changes: {OPENAI_API_KEY: "secret-a", CODEX_API_KEY: "secret-b", USR_BRIDGE_PARENT_ID: "parent"})?)?
  let output = at(ran, ["output"])
  let _ = eventually(fp"{output}.exit.json")?
  let seen = Path(output).read_text()?
  xsh_test.expect("USR_SCOPED_WORKER=1" in seen, "the worker is not marked")?
  for name in ["OPENAI_API_KEY", "CODEX_API_KEY", "USR_BRIDGE_PARENT_ID", "XSH_MODULE_PATH"] { xsh_test.expect(name + "=" not in seen, f"Codex saw {name}")? }
  Ok()
}

proc silent() -> Result[Unit, Error] {
  let lab = new_lab("silent")?
  for each in [["exit 0", "0"], ["exit 1", "1"], ["exit 255", "255"], ["kill -ABRT $$", "134"]] {
    fake(lab, f"echo '{STARTED}'\n{each[0]}")?
    let outcome = ended(lab, start(lab)?)?
    xsh_test.expect(at(outcome, ["state"]) == "failed" and at(outcome, ["error"]) == f"Codex exited with status {each[1]} without a terminal event", f"{each[0]}: {json.encode(outcome)?}")?
  }
  Ok()
}

proc stopped() -> Result[Unit, Error] {
  let lab = new_lab("stopped")?
  for script in ["kill -HUP $$", "kill -INT $$", "kill -KILL $$", "kill -TERM $$", "exit 137"] {
    fake(lab, f"echo '{STARTED}'\n{script}")?
    let outcome = ended(lab, start(lab)?)?
    xsh_test.expect(at(outcome, ["state"]) == "interrupted" and at(outcome, ["error"]) == "", f"{script}: {json.encode(outcome)?}")?
  }
  Ok()
}

proc refusal() -> Result[Unit, Error] {
  let lab = new_lab("refusal")?
  fake(lab, f"cat <<'EVENTS'\n{STARTED}\n" + r"""{"type":"error","message":"flagged"}
{"type":"turn.failed","error":{"message":"This content was flagged"}}
EVENTS
exit 1""")?
  let outcome = ended(lab, start(lab)?)?
  xsh_test.expect(at(outcome, ["state"]) == "failed" and "This content was flagged" in at(outcome, ["error"]), json.encode(outcome)?)
}

proc only_reads() -> Result[Unit, Error] {
  let lab = new_lab("reads")?
  let fixture = lab.work / "fixture"
  fixture.write("first\nneedle\n")?
  (lab.work / "link").symlink(to: fixture)?
  fs.mkfifo(lab.work / "fifo", 0o600)?
  let calls: List[Any] = [
    {name: "read_file", arguments: {path: "link"}}, {name: "read_file", arguments: {path: fixture.display(), offset: 6}}, {name: "search_files", arguments: {pattern: "needle", path: "fixture"}},
    {name: "search_files", arguments: {pattern: "absent"}}, {name: "list_files", arguments: {}}, {name: "read_file", arguments: {path: "."}}, {name: "read_file", arguments: {path: "fifo"}}, {name: "read_file", arguments: {path: "missing"}},
    {name: "read_file", arguments: {path: "fixture", offset: -1}}, {name: "search_files", arguments: {pattern: "("}}, {name: "shell", arguments: {}}, {name: "read_file", arguments: {path: ""}}, {name: "list_files", arguments: {path: "--pre=sh"}},
  ]
  var lines = ["not json", "", r"""{"jsonrpc":"2.0","method":"notifications/initialized"}""", r"""{"jsonrpc":"2.0","id":"i","method":"initialize","params":{"protocolVersion":"2024-11-05"}}""",
               r"""{"jsonrpc":"2.0","id":"t","method":"tools/list"}""", r"""{"jsonrpc":"2.0","id":"u","method":"resources/list"}"""]
  for index in range(calls.len()) {
    lines = lines.push(json.encode({jsonrpc: "2.0", id: index, method: "tools/call", params: calls[index]})?)
  }
  let ran = xsh_test.exec([applet.current_exe()?.display(), f"{lab.checkout}/tools/subagent-bridge/src/codex_scout.xsh"], lab.work, input: lines.join("\n"))?
  xsh_test.same_int(ran.err, ran.code, 0)?
  let replies = [json.decode(line)? for line in ran.out.trim().lines()]
  xsh_test.same_int("the replies", replies.len(), 3 + calls.len())?
  xsh_test.expect(at(replies[0], ["result", "protocolVersion"]) == "2024-11-05", "the client's protocol version was not kept")?
  let tools = json.get(replies[1], ["result", "tools"])?.require(List[Any])?
  xsh_test.same("the tools", [at(tool, ["name"]) for tool in tools].join(" "), "read_file search_files list_files")?
  xsh_test.expect([tool for tool in tools if at(tool, ["annotations", "readOnlyHint"]) != "true"].is_empty(), "a tool is not marked read-only")?
  xsh_test.expect(at(replies[2], ["error", "code"]) == "-32601", "an unknown method was not refused")?
  var texts: List[Str] = []
  for reply in replies[3..] {
    texts = texts.push(if at(reply, ["result", "isError"]) == "true" { "error" } else { at(reply, ["result", "content", 0, "text"]) })
  }
  xsh_test.same("the reads", texts[..4].join("|"), "first\nneedle\n|needle\n|2:needle\n|")?
  xsh_test.expect("fixture" in texts[4], texts[4])?
  xsh_test.same("the refusals", texts[5..].join(" "), "error error error error error error error error")
}

const SLEEPER = "sleep 60 &\necho $! >'READY'\nwait"

proc sleeper(lab: Lab) -> Result[Str, Error] {
  let ready = lab.root / "ready"
  fake(lab, SLEEPER.replace("READY", with: ready.display()))?
  let ran = start(lab)?
  let _ = eventually(ready)?
  Ok(ran)
}

proc whole_group() -> Result[Unit, Error] {
  let lab = new_lab("cancel")?
  let ran = sleeper(lab)?
  xsh_test.same("the cancellation", probe(lab, ["cancel", ran, lab.work.display()])?, "true")?
  xsh_test.expect(at(ended(lab, ran)?, ["state"]) == "interrupted", "a cancelled run is not interrupted")?
  let child = (lab.root / "ready").read_text()?.trim().parse_int()?
  for _ in range(200) {
    return Ok() when process.kill(child, signal: "0") is Err(_)
    time.sleep(10ms)?
  }
  Err(xsh_test.TestError.Failed("a process of the worker survived"))
}

proc proven() -> Result[Unit, Error] {
  let lab = new_lab("proven")?
  let ran = sleeper(lab)?
  let record = json.decode(ran)?
  let unproven = [
    [json.encode(json.set(record, ["proc_start"], "another")?)?, lab.work.display()], [json.encode(json.set(record, ["proc_start"], null)?)?, lab.work.display()], [ran, lab.root.display()],
  ]
  for each in unproven { xsh_test.same("an unproven cancellation", probe(lab, ["cancel", each[0], each[1]])?, "false")? }
  xsh_test.expect(at(json.decode(probe(lab, ["outcome", ran])?)?, ["state"]) == "running", "an unproven process was signalled")?
  xsh_test.same("the cancellation", probe(lab, ["cancel", ran, lab.work.display()])?, "true")?
  let _ = ended(lab, ran)?
  xsh_test.same("a second cancellation", probe(lab, ["cancel", ran, lab.work.display()])?, "false")
}

proc run_case(name: Str) -> Result[Unit, Error] {
  match name {
    "a-writer-runs-pinned-and-resumes" => writer()
    "a-scout-has-no-tools-but-its-server" => scout()
    "a-planned-run-records-its-pid" => planned()
    "switches-and-models-are-checked" => checked()
    "codex-sees-no-api-key" => keys()
    "a-silent-exit-fails" => silent()
    "a-stopped-codex-is-interrupted" => stopped()
    "a-refusal-keeps-its-text" => refusal()
    "a-scout-only-reads" => only_reads()
    "cancel-ends-the-whole-group" => whole_group()
    "cancel-needs-a-proven-process" => proven()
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
