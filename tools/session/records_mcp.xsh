##! Read-only MCP server for XFX and XD worker records: worker_list, worker_status and worker_receipts.
##!
##! Reads FX_HOME child records, XFX usage through `xfx observe --json` (validated by the observe
##! module's session.observe/v1 parser) and the XD store through `xd.xsh observe` and `xd.xsh show`.
##! It executes no worker, writes no state and reads no bridge state or harness switches.

use observe
use view
use xd_records

const SERVER_NAME = "usr-session-records"
const SERVER_VERSION = "0.1.0"
const PROTOCOL_VERSION = "2025-06-18"
const INVALID_PARAMS = -32602
const UNKNOWN_METHOD = -32601

enum ToolName: Str {
  ToolWorkerList = "worker_list",
  ToolWorkerStatus = "worker_status",
  ToolWorkerReceipts = "worker_receipts",
}

enum Method: Str {
  MethodInitialize = "initialize",
  MethodPing = "ping",
  MethodToolsList = "tools/list",
  MethodToolsCall = "tools/call",
  MethodNotificationsInitialized = "notifications/initialized",
}

enum ArgumentName: Str {
  ArgumentCwd = "cwd",
  ArgumentSessionId = "session_id",
}

proc workspace_of(given: Str?) -> Result[Path, Error] {
  let text = (given ?? "").trim()
  let raw = if text == "" {
    match fs.cwd() {
      Ok(found) => found,
      Err(error) => { return Err(xd_records.dependency("working directory", error.message)) },
    }
  } else {
    fp"{text}"
  }
  match raw.resolve() {
    Ok(found) => Ok(found),
    Err(error) => Err(xd_records.invalid("cwd", f"cannot resolve workspace {raw.display()}: {error.message}")),
  }
}

proc allowed_arguments(tool: ToolName) -> List[ArgumentName] {
  match tool {
    ToolWorkerList => [ArgumentCwd],
    ToolWorkerStatus => [ArgumentCwd, ArgumentSessionId],
    ToolWorkerReceipts => [ArgumentCwd, ArgumentSessionId],
  }
}

proc check_arguments(tool: ToolName, arguments: Map[Any]) -> Result[Unit, Error] {
  let allowed = allowed_arguments(tool)
  for {key} in arguments {
    let name = match key.require(ArgumentName) {
      Ok(found) => found,
      Err(_) => { return Err(xd_records.invalid("argument", f"unknown argument {key}")) },
    }
    if !(name in allowed) { return Err(xd_records.invalid("argument", f"{key} is not accepted by {f"{tool}"}")) }
  }
  Ok(())
}

proc text_argument(arguments: Map[Any], name: ArgumentName) -> Result[Str?, Error] {
  let key = f"{name}"
  if !(key in arguments) { return Ok(null) }
  if let text = view.string(arguments.get(key) ?? null) { return Ok(text) }
  Err(xd_records.invalid(key, "must be a string"))
}

proc required_session(arguments: Map[Any]) -> Result[Str, Error] {
  let given = text_argument(arguments, ArgumentSessionId)?
  let text = (given ?? "").trim()
  if text == "" { return Err(xd_records.invalid("session_id", "missing required argument")) }
  if !xd_records.SESSION_ID.matches(text) {
    return Err(xd_records.invalid("session_id", f"must match [A-Za-z0-9][A-Za-z0-9_-]{{0,127}}, got {json.encode(text)?}"))
  }
  Ok(text)
}

proc member_for_workspace(places: xd_records.Places, id: Str, workspace: Path) -> Result[xd_records.ChildRecord, Error] {
  let record = xd_records.load_child(places, id)?
  if record.workspace != workspace.display() {
    return Err(xd_records.missing("child session", id, f"not in workspace {workspace.display()}"))
  }
  Ok(record)
}

proc worker_list(arguments: Map[Any]) -> Result[Any, Error] {
  check_arguments(ToolWorkerList, arguments)?
  let workspace = workspace_of(text_argument(arguments, ArgumentCwd)?)?
  let places = xd_records.places_of()?
  let _ = xd_records.child_store(places)?
  let store = xd_records.xd_store_of(places)?
  let xd = xd_records.xd_of()?
  xd_records.require_xfx()?
  let children = xd_records.list_children(places)?
  var wanted: List[Str] = []
  for child in children {
    if child.record.workspace != workspace.display() { continue }
    for name in xd_records.wanted_tasks(child.record)? { if !(name in wanted) { wanted += [name] } }
  }
  let tasks = if wanted.is_empty() { [] } else { xd_records.xd_observe(xd, store, wanted)? }
  var workers: List[Any] = []
  for child in children {
    let record = child.record
    if record.workspace != workspace.display() { continue }
    let links = xd_records.links_from(tasks, xd, store, record)?
    var worker_phase: xd_records.WorkerPhase? = null
    var worker_verdict: xd_records.Verdict? = null
    if let found = links.worker {
      worker_phase = found.phase
      worker_verdict = found.verdict
    }
    var totals: xd_records.Totals? = null
    if observe.has_session(places.root, child.id)? {
      let at = xd_records.At(resource: "XFX observation", path: child.id)
      totals = xd_records.totals_of(xd_records.usage_rows_of(at, xd_records.observe_document(places, child.id)?)?)
    }
    let row: Map[Any] = {
      session: child.id,
      state: record.state,
      owner: record.owner,
      parent: record.parent,
      owner_history: record.owner_history,
      worktree: record.worktree,
      branch: record.branch,
      lease: record.lease,
      lease_epoch: record.lease_epoch,
      worker: record.worker,
      route: record.route,
      worker_phase: worker_phase,
      worker_verdict: worker_verdict,
      totals: totals,
    }
    workers += [row]
  }
  Ok({workspace: workspace.display(), source: xd_records.source_map(places, store), workers: workers})
}

proc worker_status(arguments: Map[Any]) -> Result[Any, Error] {
  check_arguments(ToolWorkerStatus, arguments)?
  let workspace = workspace_of(text_argument(arguments, ArgumentCwd)?)?
  let id = required_session(arguments)?
  let places = xd_records.places_of()?
  let store = xd_records.xd_store_of(places)?
  let xd = xd_records.xd_of()?
  let record = member_for_workspace(places, id, workspace)?
  let links = xd_records.linked_records(xd, store, record)?
  Ok({
    session: id,
    workspace: record.workspace,
    state: record.state,
    owner: record.owner,
    parent: record.parent,
    owner_history: record.owner_history,
    lineage: {parent: record.parent, relation: "subagent"},
    pending_question: record.pending_question,
    steers: record.steer_count,
    pending_steers: record.pending_steers,
    route: record.route,
    route_status: record.route_status,
    worktree: record.worktree,
    branch: record.branch,
    lease: record.lease,
    lease_record: links.lease,
    worker: record.worker,
    worker_record: links.worker,
    source: xd_records.source_map(places, store),
  })
}

proc worker_receipts(arguments: Map[Any]) -> Result[Any, Error] {
  check_arguments(ToolWorkerReceipts, arguments)?
  let workspace = workspace_of(text_argument(arguments, ArgumentCwd)?)?
  let id = required_session(arguments)?
  let places = xd_records.places_of()?
  let _ = xd_records.child_store(places)?
  let store = xd_records.xd_store_of(places)?
  let xd = xd_records.xd_of()?
  xd_records.require_xfx()?
  let record = member_for_workspace(places, id, workspace)?
  let doc = xd_records.observe_document(places, id)?
  let at = xd_records.At(resource: "XFX observation", path: id)
  let rows = xd_records.usage_rows_of(at, doc)?
  let links = xd_records.linked_records(xd, store, record)?
  Ok({
    session: id,
    workspace: record.workspace,
    rows: [xd_records.row_json(row) for row in rows],
    totals: xd_records.totals_of(rows),
    xd: {store: store.display(), lease: links.lease, worker: links.worker},
    source: xd_records.source_map(places, store),
  })
}

proc perform(tool: ToolName, arguments: Map[Any]) -> Result[Any, Error] {
  match tool {
    ToolWorkerList => worker_list(arguments),
    ToolWorkerStatus => worker_status(arguments),
    ToolWorkerReceipts => worker_receipts(arguments),
  }
}

proc argument_schema(name: ArgumentName, description: Str) -> Map[Any] {
  {type: "string", description: description}
}

proc tool_definitions() -> List[Any] {
  [
    {
      name: f"{ToolWorkerList}",
      description: "Read-only: list the XFX child workers whose recorded workspace is cwd, with their XD worker phase and verdict and XFX usage totals. Reads FX_HOME child records and session observation, the XD store through xd.xsh observe and show, and runs no worker.",
      inputSchema: {
        type: "object",
        properties: {[f"{ArgumentCwd}"]: argument_schema(ArgumentCwd, "Workspace directory; defaults to the server's working directory.")},
        required: [],
        additionalProperties: false,
      },
    },
    {
      name: f"{ToolWorkerStatus}",
      description: "Read-only: report one child session's state, owner, lineage, pending question, steer counts, route, worktree, lease record and XD worker record (phase, pid, verdict, exit and effects).",
      inputSchema: {
        type: "object",
        properties: {
          [f"{ArgumentCwd}"]: argument_schema(ArgumentCwd, "Workspace directory; defaults to the server's working directory."),
          [f"{ArgumentSessionId}"]: argument_schema(ArgumentSessionId, "XFX child session id."),
        },
        required: [f"{ArgumentSessionId}"],
        additionalProperties: false,
      },
    },
    {
      name: f"{ToolWorkerReceipts}",
      description: "Read-only: report the XFX usage rows and totals for one child session (purpose, model, effort, input/output/reasoning/cache tokens, request_id, status), plus the XD worker record's exit status, verdict and effects when present.",
      inputSchema: {
        type: "object",
        properties: {
          [f"{ArgumentCwd}"]: argument_schema(ArgumentCwd, "Workspace directory; defaults to the server's working directory."),
          [f"{ArgumentSessionId}"]: argument_schema(ArgumentSessionId, "XFX child session id."),
        },
        required: [f"{ArgumentSessionId}"],
        additionalProperties: false,
      },
    },
  ]
}

proc send_line(value: Map[Any]) -> Result[Unit, Error] {
  match json.encode(value) {
    Ok(text) => {
      io.write_stdout(text + "\n")?
      io.flush_stdout()
      Ok(())
    }
    Err(error) => Err(xd_records.dependency("MCP output", error.message)),
  }
}

proc reply_result(id: Any, result: Any) -> Result[Unit, Error] {
  send_line({jsonrpc: "2.0", id: id, result: result})
}

proc reply_error(id: Any, code: Int, message: Str) -> Result[Unit, Error] {
  send_line({jsonrpc: "2.0", id: id, error: {code: code, message: message}})
}

proc reply_tool_error(id: Any, message: Str) -> Result[Unit, Error] {
  reply_result(id, {content: [{type: "text", text: f"Error: {message}"}], isError: true})
}

proc tools_call(id: Any, message: Map[Any]) -> Result[Unit, Error] {
  let params = view.fields(message.get("params") ?? null) ?? {}
  let name_text = view.text_member(params, "name") ?? ""
  let tool = match name_text.require(ToolName) {
    Ok(found) => found,
    Err(_) => { return reply_error(id, INVALID_PARAMS, "Unknown tool") },
  }
  var arguments: Map[Any] = {}
  let raw = params.get("arguments") ?? null
  if raw != null {
    guard let given = view.fields(raw) else { return reply_tool_error(id, "invalid arguments: must be an object") }
    arguments = given
  }
  match perform(tool, arguments) {
    Ok(result) => match json.encode(result) {
      Ok(text) => reply_result(id, {content: [{type: "text", text: text}]}),
      Err(error) => reply_tool_error(id, xd_records.rendered(xd_records.dependency("MCP output", error.message))),
    },
    Err(failure) => reply_tool_error(id, xd_records.rendered(failure)),
  }
}

proc answer_line(line: Str) -> Result[Unit, Error] {
  let decoded = match json.decode(line) {
    Ok(value) => value,
    Err(_) => { eprint "usr-session-records: invalid MCP JSON"; return Ok(()) },
  }
  guard let message = view.fields(decoded) else {
    eprint "usr-session-records: ignored non-object MCP message"
    return Ok(())
  }
  if !("id" in message) { return Ok(()) }
  let id = message.get("id") ?? null
  let method_text = view.text_member(message, "method") ?? ""
  let method = match method_text.require(Method) {
    Ok(found) => found,
    Err(_) => { return reply_error(id, UNKNOWN_METHOD, f"Method not found: {method_text}") },
  }
  match method {
    MethodInitialize => reply_result(id, {
      protocolVersion: PROTOCOL_VERSION,
      capabilities: {tools: {listChanged: false}},
      serverInfo: {name: SERVER_NAME, version: SERVER_VERSION},
    }),
    MethodPing => reply_result(id, {}),
    MethodToolsList => reply_result(id, {tools: tool_definitions()}),
    MethodToolsCall => tools_call(id, message),
    MethodNotificationsInitialized => Ok(()),
  }
}

proc serve() -> Result[Unit, Error] {
  loop {
    let line = match io.stdin_line() {
      Ok(found) => found,
      Err(error) => { return Err(xd_records.dependency("standard input", error.message)) },
    }
    if line == "" { return Ok(()) }
    let trimmed = line.trim()
    if trimmed == "" { continue }
    answer_line(trimmed)?
  }
  Ok(())
}

proc main() -> Result[Unit, Error] {
  if args != [] {
    return Err(xd_records.invalid("arguments", "usage: sh tools/session/records-mcp.sh (serves MCP over stdin and stdout, no arguments)"))
  }
  serve()
}

match main() {
  Ok(_) => exit 0
  Err(failure) => {
    eprint f"usr-session-records: {xd_records.rendered(failure)}"
    exit 1
  }
}
