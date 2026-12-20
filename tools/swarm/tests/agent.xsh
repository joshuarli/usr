##! An agent without a model: it makes the tool calls that its task spells out, one JSON object to a line, and reports
##! them as Claude Code does. A line "fail" or "hang" ends it, or keeps it, before it finishes.

type Server = {command: Str, args: List[Str], env: Map[Str]}
type Config = {mcpServers: Map[Server]}

proc value_after(name: Str) -> Str {
  for i in range(args.len() - 1) { if args[i] == name { return args[i + 1] } }
  ""
}

proc emit(event: Map[Any]) -> Result[Unit, Error] {
  io.write_stdout(json.encode(event)? + "\n")?
  io.flush_stdout()
}

let server = json.read(Path(value_after("--mcp-config")))?.require(Config)?.mcpServers["environment"]
let lines = io.stdin_text()?.lines()
let calls = [line for line in lines if line.starts_with("{")]

proc request(id: Int, method: Str, params: Any) -> Result[Str, Error] {
  json.encode({jsonrpc: "2.0", id: id, method: method, params: params})
}

var requests = [request(0, "initialize", {protocolVersion: "2025-06-18"})?, request(1, "tools/list", {})?]
for i in range(calls.len()) { requests += [request(i + 2, "tools/call", json.decode(calls[i])?)?] }
let words = server.args
let answers = env (server.env) {
  tempdir scratch {
    fp"{scratch}/requests".write(requests.join("\n") + "\n")?
    run.text $server.command @words < fp"{scratch}/requests"
  }?
}?.lines()

type Tool = {name: Str}
type Tools = {tools: List[Tool]}
type Listed = {result: Tools}
let tools = json.decode(answers[1])?.require(Listed)?.result.tools
emit({type: "system", subtype: "init", session_id: "scripted", model: value_after("--model"), tools: [f"mcp__environment__{tool.name}" for tool in tools]})?
for answer in answers[2..] { emit({type: "user", message: json.decode(answer)?})? }
if "hang" in lines { time.sleep(600s)? }
exit 1 if "fail" in lines
emit({type: "result", subtype: "success", is_error: false, result: "made every call", session_id: "scripted"})?
